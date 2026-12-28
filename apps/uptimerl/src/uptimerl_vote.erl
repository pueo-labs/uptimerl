-module(uptimerl_vote).

-behaviour(gen_server).

%% One question at a time, for the people standing in the Law Hall: shall a law
%% change to a preset that ships? Players never supply code.
%%
%% A ballot is a moment in the game. Votes are held as process ids until it
%% ends and then dropped. Nothing about who proposed, voted or how is recorded;
%% if a proposal passes, the chronicle has the law change like any other.

-export([start_link/0, enabled/0, propose/3, vote/1, withdraw/1, standing/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(HALL, archive_hall).
-define(OPEN_MS, 60000).
-define(REST_MS, 60000).
-define(SETTLE_MS, 60000).
%% Short enough that a person leaving is noticed, cheap enough not to matter.
-define(LOOK_MS, 500).
-define(TRIES, 5).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

%% Read for every proposal, so an operator can switch votes off while running.
-spec enabled() -> boolean().
enabled() ->
    persistent_term:get({uptimerl, law_votes}, application:get_env(uptimerl, law_votes, true)).

%% The caller is the proposer and is counted as agreeing.
-spec propose(binary(), atom(), atom()) ->
    ok | {error, off | open | alone | same | {resting | changed, pos_integer()} | unavailable | term()}.
propose(Name, Mod, Preset) ->
    call({propose, Name, Mod, Preset}).

-spec vote(yes | no) -> ok | {error, none | unavailable}.
vote(Choice) ->
    call({vote, Choice}).

%% The proposer can take a proposal back, and a host can end any.
-spec withdraw(uptimerl_gate:role()) -> ok | {error, none | not_yours | unavailable}.
withdraw(Role) ->
    call({withdraw, Role}).

-spec standing() -> none | {open, binary(), non_neg_integer()} | {error, unavailable}.
standing() ->
    call(standing).

%% A proposal waits for the comparison, which the law manager makes.
call(Request) ->
    try
        gen_server:call(?MODULE, Request, 20000)
    catch
        exit:_ -> {error, unavailable}
    end.

init([]) ->
    {ok, #{proposal => none, resting => #{}, changed => now_ms() - settle_ms(), told => now_ms() - rest_ms()}}.

handle_call({propose, Name, Mod, Preset}, {Pid, _}, #{proposal := none} = State0) ->
    #{resting := Resting, changed := Changed} = State = rested(State0),
    Checks = [
        fun() -> enabled() orelse off end,
        fun() -> not is_map_key(Pid, Resting) orelse {resting, seconds(map_get(Pid, Resting) - now_ms())} end,
        %% However many connections one person has, a law stands for a while.
        fun() -> now_ms() >= Changed + settle_ms() orelse {changed, seconds(Changed + settle_ms() - now_ms())} end,
        fun() -> length(present()) >= 2 orelse alone end,
        fun() -> Mod:profile() =/= Preset orelse same end
    ],
    maybe
        ok ?= first_problem(Checks),
        {ok, Lines} ?= uptimerl_law_mgr:preview(Mod, Preset),
        What = iolist_to_binary(io_lib:format("~s ~s", [short(Mod), Preset])),
        tell([Name, " proposes a change of law: ", What, ". ", lists:join(" ", Lines),
            " Type 'vote yes' or 'vote no'. You have ", integer_to_binary(seconds(open_ms())), " seconds."]),
        Event = {world_event, #{type => vote_opened, room => ?HALL, law => Mod, preset => Preset}},
        ok = uptimerl_registry:notify_room_sessions(?HALL, Event),
        Told = tell_the_others(What, Event, State),
        Id = make_ref(),
        Proposal = #{id => Id, law => Mod, preset => Preset, what => What, by => Pid, votes => #{Pid => yes}, ends => now_ms() + open_ms(), tries => ?TRIES},
        _ = erlang:send_after(?LOOK_MS, self(), {look, Id}),
        {reply, ok, State#{proposal := Proposal, told := Told}}
    else
        {error, _} = Err -> {reply, Err, State}
    end;
handle_call({propose, _, _, _}, _From, State) ->
    {reply, {error, open}, State};
handle_call(standing, _From, #{proposal := none} = State) ->
    {reply, none, State};
handle_call(standing, _From, #{proposal := #{what := What, ends := Ends}} = State) ->
    {reply, {open, What, seconds(Ends - now_ms())}, State};
handle_call(_, _From, #{proposal := none} = State) ->
    {reply, {error, none}, State};
handle_call({vote, Choice}, {Pid, _}, #{proposal := #{votes := Votes} = P} = State) ->
    {reply, ok, State#{proposal := P#{votes := Votes#{Pid => Choice}}}};
handle_call({withdraw, Role}, {Pid, _}, #{proposal := #{by := By}} = State) when Pid =:= By; Role =:= host ->
    {reply, ok, close("The proposal was withdrawn. Nothing changed.", withdrawn, State)};
handle_call({withdraw, _}, _From, State) ->
    {reply, {error, not_yours}, State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

%% Named after the proposal, so a withdrawn one leaves no second timer behind.
handle_info({look, Id}, #{proposal := #{id := Id}} = State) ->
    case look(State) of
        #{proposal := none} = Closed ->
            {noreply, Closed};
        Open ->
            _ = erlang:send_after(?LOOK_MS, self(), {look, Id}),
            {noreply, Open}
    end;
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

%% Only people still in the hall count, so leaving takes a vote away. It closes
%% when everyone here has voted or time is up. Idle people do not block it.
look(#{proposal := #{votes := Votes, ends := Ends}} = State) ->
    Here = present(),
    Counted = maps:with(Here, Votes),
    Yes = length([V || V <- maps:values(Counted), V =:= yes]),
    No = map_size(Counted) - Yes,
    Tally = [" (", integer_to_binary(Yes), " for, ", integer_to_binary(No), " against)"],
    Everyone = length(Here) >= 2 andalso map_size(Counted) =:= length(Here),
    case {enabled(), Everyone orelse now_ms() >= Ends} of
        {false, _} -> close("Votes were switched off. Nothing changed.", disabled, State);
        {true, false} -> State;
        {true, true} when Yes >= 2, Yes > No -> change(Tally, State);
        {true, true} when No > 0 -> close(["The proposal was turned down", Tally, ". Nothing changed."], rejected, State);
        {true, true} -> close("The proposal lapsed, because it needs at least two people who agree. Nothing changed.", expired, State)
    end.

%% The change itself is the ordinary safe upgrade, probation included. The law
%% manager may be restarting, and asking again for the same preset is harmless.
change(Tally, #{proposal := #{law := Mod, preset := Preset, what := What, tries := Tries} = P} = State) ->
    case uptimerl:shift_law(Mod, Preset) of
        {ok, _} ->
            tell(["The vote carried", Tally, ": ", What, ". Live with it for a while. After that, anyone here can propose the way back."]),
            ok = uptimerl_registry:notify_room_sessions(?HALL, {world_event, #{type => vote_closed, room => ?HALL, law => Mod, preset => Preset, outcome => carried}}),
            State#{proposal := none, changed := now_ms()};
        {error, interrupted} when Tries > 1 ->
            State#{proposal := P#{tries := Tries - 1}};
        {error, _} ->
            close(["The vote carried", Tally, ", but the change was refused because it was not safe. Nothing changed."], refused, State)
    end.

%% A proposal that led nowhere gives its proposer a rest, and everyone else room.
close(Text, Outcome, #{proposal := #{by := By, law := Mod, preset := Preset}, resting := Resting} = State) ->
    tell(Text),
    ok = uptimerl_registry:notify_room_sessions(?HALL, {world_event, #{type => vote_closed, room => ?HALL, law => Mod, preset => Preset, outcome => Outcome}}),
    State#{proposal := none, resting := Resting#{By => now_ms() + rest_ms()}}.

rested(#{resting := Resting} = State) ->
    Now = now_ms(),
    State#{resting := maps:filter(fun(_, Until) -> Until > Now end, Resting)}.

first_problem([]) ->
    ok;
first_problem([Check | Rest]) ->
    case Check() of
        true -> first_problem(Rest);
        Problem -> {error, Problem}
    end.

present() ->
    [Pid || #{pid := Pid, room := ?HALL} <- uptimerl_registry:who()].

tell(Text) ->
    _ = uptimerl_room:broadcast(?HALL, iolist_to_binary(Text)),
    ok.

%% Said once, so that people in other rooms can come and have a say, and not
%% again for a while, so that proposals cannot be used to flood the world.
tell_the_others(What, Event, #{told := Told}) ->
    Now = now_ms(),
    case Now >= Told + rest_ms() of
        true ->
            Text = <<"People in the Law Hall, east of the Brass Gate, are voting on ", What/binary, ". Join them to have a say.">>,
            lists:foreach(
                fun(#{pid := Pid, room := Room}) when Room =/= ?HALL ->
                        Pid ! {world_msg, dim, Text},
                        Pid ! Event;
                   (_) ->
                        ok
                end,
                uptimerl_registry:who()
            ),
            Now;
        false ->
            Told
    end.

short(Mod) ->
    <<"law_", Name/binary>> = atom_to_binary(Mod),
    Name.

seconds(Ms) -> max(1, (Ms + 999) div 1000).

open_ms() -> application:get_env(uptimerl, law_vote_ms, ?OPEN_MS).

rest_ms() -> application:get_env(uptimerl, law_vote_rest_ms, ?REST_MS).

%% How long a law that was voted in stands before the next proposal.
settle_ms() -> application:get_env(uptimerl, law_vote_settle_ms, ?SETTLE_MS).

now_ms() -> erlang:monotonic_time(millisecond).
