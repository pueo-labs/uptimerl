-module(uptimerl_gate).

-behaviour(gen_server).

%% Who may enter an invite-only world, and what players have reported.
%%
%% Everything here lives in memory. A restart withdraws every invitation and
%% makes a new host code, so an old code never works by accident. Codes are kept
%% only as hashes, and are hashed before they enter a message.

-export([
    start_link/0,
    required/0,
    invite/3,
    redeem/1,
    reattach/1,
    invites/0,
    revoke/1,
    kick/1,
    party/0,
    may_keep/0,
    kept/0,
    report/3,
    reports/0
]).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-export_type([role/0]).
-type role() :: guest | host.

-define(MAX_INVITES, 200).
-define(MAX_REVOKED, 512).
-define(JOURNALS_A_SEAT, 3).
-define(MAX_REPORTS, 50).
-define(MAX_REPORTS_EACH, 5).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec required() -> boolean().
required() ->
    uptimerl_config:invites().

%% Returns the code once. Seats is how many may be inside at the same time.
-spec invite(role(), pos_integer(), pos_integer()) ->
    {ok, #{id := pos_integer(), code := binary()}} | {error, not_required | too_many | unavailable}.
invite(Role, Seats, Hours) ->
    Code = new_code(),
    case call({invite, Role, Seats, Hours, hash(Code)}) of
        {ok, Id} -> {ok, #{id => Id, code => Code}};
        {error, _} = Err -> Err
    end.

%% Called by a session. A kick or process exit frees the seat. A code for one
%% person moves to their newest connection, so a dropped line locks nobody out.
-spec redeem(binary()) -> {ok, #{id := pos_integer(), role := role()}} | {error, invalid | full | unavailable}.
redeem(Code) ->
    call({redeem, self(), hash(Code)}).

%% Restores seat tracking when a session is rebuilt by uptimerl_line or resumes
%% on the same running node. Refuses if the invitation was revoked or withdrawn.
-spec reattach(pos_integer()) -> ok | {error, revoked | unknown | unavailable}.
reattach(Id) when is_integer(Id) ->
    call({reattach, self(), Id}).

-spec invites() -> [map()].
invites() ->
    list(call(invites)).

%% Withdraws an invitation and removes everyone who used it.
-spec revoke(pos_integer()) -> {ok, Removed :: non_neg_integer()} | {error, unknown | unavailable}.
revoke(Id) ->
    call({revoke, Id}).

%% Removes one player. Their invitation goes too, unless it is for several people.
-spec kick(pid()) -> {ok, withdrawn | {shared, pos_integer()} | no_invitation} | {error, unavailable}.
kick(Pid) ->
    call({kick, Pid}).

%% What stays the same when the calling session comes back: its invitation.
-spec party() -> host | {invitation, pos_integer()} | pid() | {error, unavailable}.
party() ->
    call(party).

%% One code must not fill the disk with journals by coming back again and again.
-spec may_keep() -> boolean() | {error, unavailable}.
may_keep() ->
    call(may_keep).

-spec kept() -> ok.
kept() ->
    gen_server:cast(?MODULE, {kept, self()}).

-spec report(binary(), binary(), binary()) -> ok | {error, too_many | unavailable}.
report(From, About, Reason) ->
    call({report, From, About, Reason}).

-spec reports() -> [map()].
reports() ->
    list(call(reports)).

call(Request) ->
    try
        gen_server:call(?MODULE, Request)
    catch
        exit:_ -> {error, unavailable}
    end.

list(L) when is_list(L) -> L;
list({error, _}) -> [].

init([]) ->
    State = #{next => 1, invites => #{}, seats => #{}, reports => [], revoked => #{}},
    case required() of
        true -> {ok, host_invite(State)};
        false -> {ok, State}
    end.

%% The first host has nobody to ask, so their code goes to a private file.
host_invite(State) ->
    Code = new_code(),
    File = application:get_env(uptimerl, host_invite_file, "data/host-invite.txt"),
    Written =
        maybe
            ok ?= filelib:ensure_dir(File),
            ok ?= file:write_file(File, <<>>),
            ok ?= file:change_mode(File, 8#600),
            file:write_file(File, [Code, "\n"])
        end,
    case Written of
        ok ->
            {_, Next} = add(host, 2, infinity, hash(Code), State),
            logger:notice("This world is invite-only. The host's code is in ~ts", [File]),
            Next;
        {error, Reason} ->
            logger:error("cannot write the host's code to ~ts: ~ts", [File, file:format_error(Reason)]),
            State
    end.

handle_call({invite, Role, Seats, Hours, Hash}, _From, #{invites := Invites} = State0) ->
    State = #{invites := Live} = State0#{invites := maps:filter(fun(_, I) -> usable(I, State0) end, Invites)},
    case {required(), map_size(Live) < ?MAX_INVITES} of
        {false, _} ->
            {reply, {error, not_required}, State};
        {true, false} ->
            {reply, {error, too_many}, State};
        {true, true} ->
            {Id, Next} = add(Role, Seats, now_s() + Hours * 3600, Hash, State),
            {reply, {ok, Id}, Next}
    end;
handle_call({redeem, Pid, Hash}, _From, #{invites := Invites, seats := Taken} = State) ->
    case maps:to_list(maps:filter(fun(_, #{hash := H} = I) -> H =:= Hash andalso not expired(I) end, Invites)) of
        [{Id, #{seats := Seats, role := Role}}] ->
            Admit = fun(Others) ->
                Ref = erlang:monitor(process, Pid),
                {reply, {ok, #{id => Id, role => Role}}, State#{seats := Others#{Ref => {Pid, Id}}}}
            end,
            case inside(Id, State) of
                Pids when length(Pids) < Seats ->
                    Admit(Taken);
                [Earlier] ->
                    Earlier ! place_taken,
                    Admit(maps:filter(
                        fun(Ref, {_, I}) -> I =/= Id orelse not erlang:demonitor(Ref, [flush]) end, Taken));
                _ ->
                    {reply, {error, full}, State}
            end;
        [] ->
            {reply, {error, invalid}, State}
    end;
handle_call({reattach, Pid, Id}, _From, #{invites := Invites, seats := Taken} = State) ->
    Revoked = maps:get(revoked, State, #{}),
    case maps:is_key(Id, Revoked) of
        true ->
            {reply, {error, revoked}, State};
        false ->
            case maps:is_key(Id, Invites) of
                true ->
                    AlreadySeated = lists:any(
                        fun({P, I}) -> P =:= Pid andalso I =:= Id end,
                        maps:values(Taken)
                    ),
                    case AlreadySeated of
                        true ->
                            {reply, ok, State};
                        false ->
                            Ref = erlang:monitor(process, Pid),
                            {reply, ok, State#{seats := Taken#{Ref => {Pid, Id}}}}
                    end;
                false ->
                    {reply, {error, unknown}, State}
            end
    end;
handle_call(invites, _From, #{invites := Invites} = State) ->
    List = [
        #{id => Id, role => Role, seats => Seats, inside => length(inside(Id, State)), hours_left => hours_left(Exp)}
        || {Id, #{role := Role, seats := Seats, expires := Exp} = I} <- lists:sort(maps:to_list(Invites)), usable(I, State)
    ],
    {reply, List, State};
handle_call({revoke, Id}, _From, #{invites := Invites} = State) ->
    case maps:take(Id, Invites) of
        {_, Rest} ->
            Pids = inside(Id, State),
            lists:foreach(fun remove/1, Pids),
            ok = uptimerl_resume:revoke_invite(Id),
            {reply, {ok, length(Pids)}, mark_revoked(Id, State#{invites := Rest})};
        error ->
            {reply, {error, unknown}, State}
    end;
handle_call({kick, Pid}, _From, #{invites := Invites, seats := Taken} = State) ->
    ok = remove(Pid),
    case [Id || {P, Id} <- maps:values(Taken), P =:= Pid] of
        [] ->
            {reply, {ok, no_invitation}, State};
        [Id | _] ->
            %% Shutdown is asynchronous. Complete the removal before replying.
            Remaining = maps:filter(fun
                (Ref, {P, _}) when P =:= Pid -> erlang:demonitor(Ref, [flush]), false;
                (_, _) -> true
            end, Taken),
            Released = State#{seats := Remaining},
            case Invites of
                #{Id := #{seats := Seats}} when Seats > 1 ->
                    {reply, {ok, {shared, Id}}, Released};
                _ ->
                    ok = uptimerl_resume:revoke_invite(Id),
                    {reply, {ok, withdrawn}, mark_revoked(Id, Released#{invites := maps:remove(Id, Invites)})}
            end
    end;
handle_call(party, {Pid, _}, State) ->
    Party = case invitation(Pid, State) of
        {_, #{role := host}} -> host;
        {Id, _} -> {invitation, Id};
        none -> Pid
    end,
    {reply, Party, State};
handle_call(may_keep, {Pid, _}, State) ->
    May = case invitation(Pid, State) of
        {_, #{role := guest, seats := Seats} = Invite} -> maps:get(kept, Invite, 0) < Seats * ?JOURNALS_A_SEAT;
        _ -> true
    end,
    {reply, May, State};
handle_call({report, From, About, Reason}, {Pid, _}, #{reports := Reports} = State) ->
    case length([R || #{pid := P} = R <- Reports, P =:= Pid]) < ?MAX_REPORTS_EACH of
        true ->
            %% Everyone using one invitation shares one allowance.
            By = case [Id || {P, Id} <- maps:values(maps:get(seats, State)), P =:= Pid] of [Id | _] -> Id; [] -> Pid end,
            Report = #{from => From, about => About, reason => Reason, at => now_s(), pid => Pid, by => By},
            {reply, ok, State#{reports := make_room([Report | Reports])}};
        false ->
            {reply, {error, too_many}, State}
    end;
handle_call(reports, _From, #{reports := Reports} = State) ->
    Now = now_s(),
    {reply, [maps:put(minutes_ago, (Now - At) div 60, maps:without([at, pid, by], R)) || #{at := At} = R <- Reports], State}.

handle_cast({kept, Pid}, #{invites := Invites} = State) ->
    case invitation(Pid, State) of
        {Id, Invite} -> {noreply, State#{invites := Invites#{Id := Invite#{kept => maps:get(kept, Invite, 0) + 1}}}};
        none -> {noreply, State}
    end;
handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info({'DOWN', Ref, process, _Pid, _Reason}, #{seats := Taken} = State) ->
    {noreply, State#{seats := maps:remove(Ref, Taken)}};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

code_change({down, _Vsn}, State, _Extra) ->
    {ok, maps:without([revoked], State)};
code_change(_OldVsn, State, _Extra) ->
    {ok, maps:merge(#{revoked => #{}}, State)}.

mark_revoked(Id, State) ->
    Rev0 = maps:get(revoked, State, #{}),
    Rev1 =
        case map_size(Rev0) >= ?MAX_REVOKED of
            true -> maps:remove(lists:min(maps:keys(Rev0)), Rev0);
            false -> Rev0
        end,
    State#{revoked => Rev1#{Id => true}}.

add(Role, Seats, Expires, Hash, #{next := Id, invites := Invites} = State) ->
    Invite = #{role => Role, seats => Seats, expires => Expires, hash => Hash},
    {Id, State#{next := Id + 1, invites := Invites#{Id => Invite}}}.

invitation(Pid, #{invites := Invites, seats := Taken}) ->
    case [{Id, I} || {P, Id} <- maps:values(Taken), P =:= Pid, #{Id := I} <- [Invites]] of
        [Found | _] -> Found;
        [] -> none
    end.

inside(Id, #{seats := Taken}) ->
    [Pid || {Pid, I} <- maps:values(Taken), I =:= Id].

%% When full, the busiest connection on the busiest invitation loses its oldest,
%% so sending many reports, even by coming back, does not push out other people's.
make_room(Reports) when length(Reports) =< ?MAX_REPORTS ->
    Reports;
make_room(Reports) ->
    [#{pid := Busiest} | _] = largest(pid, largest(by, Reports)),
    {Older, [_ | Newer]} = lists:splitwith(fun(#{pid := Pid}) -> Pid =/= Busiest end, lists:reverse(Reports)),
    lists:reverse(Older ++ Newer).

largest(Key, Reports) ->
    Groups = maps:values(maps:groups_from_list(fun(R) -> maps:get(Key, R) end, Reports)),
    {_, Largest} = lists:max([{length(G), G} || G <- Groups]),
    Largest.

%% An expired invitation admits nobody new, but its guests may finish.
usable(#{hash := _} = Invite, #{invites := Invites} = State) ->
    not expired(Invite) orelse
        lists:any(fun({Id, I}) -> I =:= Invite andalso inside(Id, State) =/= [] end, maps:to_list(Invites)).

expired(#{expires := infinity}) -> false;
expired(#{expires := At}) -> now_s() >= At.

hours_left(infinity) -> infinity;
hours_left(At) -> max(0, (At - now_s() + 3599) div 3600).

remove(Pid) ->
    Subjects = [S || #{pid := P, subject := S} <- uptimerl_registry:who(), P =:= Pid, S =/= guest],
    ok = uptimerl_traces:forget(Pid, Subjects),
    ok = uptimerl_chronicle:forget(Pid),
    Pid ! removed_by_host,
    ok.

now_s() ->
    erlang:monotonic_time(second).

%% 80 random bits, grouped so a person can read it out.
new_code() ->
    Hex = binary:encode_hex(crypto:strong_rand_bytes(10), lowercase),
    iolist_to_binary(lists:join(<<"-">>, [binary:part(Hex, At, 5) || At <- [0, 5, 10, 15]])).

hash(Code) ->
    Plain = << <<C>> || <<C>> <= string:lowercase(Code), C =/= $-, C =/= $\s >>,
    crypto:hash(sha256, Plain).
