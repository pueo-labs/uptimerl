-module(uptimerl_traces).

-behaviour(gen_server).

%% What a visitor leaves for whoever comes next: a few words in a room, and the
%% time somebody last left. No names are kept with either.
%%
%% Marks are in memory, and on disk only when the operator turned saving on.
%% The owner of a mark is a journal or a live connection. Neither is saved, so
%% after a restart a mark belongs to nobody and only a host can remove it early.

-export([start_link/0, arrived/0, leave/3, here/1, erase/3, erase/1, forget/2, adopt/2, last_left/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3, format_status/1]).

-define(FILE_NAME, "uptimerl_marks.dat").
-define(MAGIC, "UPTIMERL MARKS 1\n").
-define(MAX_CHARS, 80).
-define(PLACES, 5).
-define(HOURS, 168).
-define(WAIT_MS, 20000).
-define(KEEP_S, 3600).
-define(SWEEP_MS, 60000).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

%% Called by a session that starts to play, to notice when it ends.
-spec arrived() -> ok.
arrived() ->
    gen_server:cast(?MODULE, {arrived, self()}).

%% One mark for each owner and room. When places run out the oldest gives way,
%% but not in its first hour, so nobody can clear a room by coming back often.
-spec leave(atom(), uptimerl_store:subject(), binary()) ->
    {ok, new | replaced} | {error, off | full | too_long | {wait, pos_integer()} | unavailable}.
leave(Room, Subject, Text) ->
    call({leave, Room, owner(Subject), Text}, {error, unavailable}).

%% Newest first.
-spec here(atom()) -> [#{id := pos_integer(), text := binary(), age_s := non_neg_integer()}].
here(Room) ->
    call({here, Room}, []).

%% A player removes their own mark, and a host any.
-spec erase(pos_integer(), uptimerl_store:subject(), uptimerl_gate:role()) -> ok | {error, unknown | not_yours | unavailable}.
erase(Id, Subject, Role) ->
    call({erase, Id, owner(Subject), Role}, {error, unavailable}).

%% For the operator's console.
-spec erase(pos_integer() | all) -> ok | {error, unknown | unavailable}.
erase(all) ->
    call(erase_all, {error, unavailable});
erase(Id) ->
    erase(Id, guest, host).

%% Someone was removed by a host, so what they left goes too, also from earlier
%% visits with the same journal. They leave nothing more on their way out.
-spec forget(pid(), [uptimerl_store:subject()]) -> ok.
forget(Pid, Subjects) ->
    gen_server:cast(?MODULE, {forget, Pid, Subjects}).

%% A player's own marks stay theirs when they start or stop keeping a journal.
-spec adopt(uptimerl_store:subject(), uptimerl_store:subject()) -> ok.
adopt(Before, After) ->
    gen_server:cast(?MODULE, {adopt, self(), owner(Before), owner(After)}).

%% Seconds since the last person left, if anybody has.
-spec last_left() -> none | non_neg_integer().
last_left() ->
    call(last_left, none).

%% Traces are never worth a player's session or a long wait.
call(Request, Otherwise) ->
    try
        gen_server:call(?MODULE, Request, 2000)
    catch
        exit:_ -> Otherwise
    end.

owner(guest) -> self();
owner(Subject) -> Subject.

init([]) ->
    case uptimerl_keeper:admit_start(?MODULE) of
        budget_exhausted ->
            ignore;
        {ok, Inc, Restarted} ->
            _ = process_flag(trap_exit, true),
            _ = erlang:send_after(?SWEEP_MS, self(), sweep),
            State = #{marks => [], next => 1, last_left => none, present => #{}, waiting => #{}, removed => #{}, saving => off},
            Known = lists:foldl(fun(#{pid := Pid}, S) -> watch(Pid, S) end, State, uptimerl_registry:who()),
            _ = [self() ! {announce_service_restart, Inc} || Restarted],
            {ok, recall(application:get_env(uptimerl, persist_dir, undefined), Known)}
    end.

handle_call({leave, _, _, _}, {Pid, _}, #{removed := Removed} = State) when is_map_key(Pid, Removed) ->
    {reply, {error, unavailable}, State};
handle_call({leave, Room, Owner, Text}, {Pid, _}, State0) ->
    State = #{marks := Marks, next := Id, waiting := Waiting} = sweep(State0),
    Now = now_ms(),
    Mine = [M || #{room := R, owner := O} = M <- Marks, R =:= Room, O =:= Owner],
    {InRoom, Elsewhere} = lists:partition(fun(#{room := R}) -> R =:= Room end, Marks -- Mine),
    Young = [M || #{at := At} = M <- InRoom, At > now_s() - keep_s()],
    Places = places(),
    Checks = {Places > 0, string:length(Text) =< ?MAX_CHARS, maps:get(Pid, Waiting, Now) - Now},
    case Checks of
        {false, _, _} ->
            {reply, {error, off}, State};
        {_, false, _} ->
            {reply, {error, too_long}, State};
        {_, _, Ms} when Ms > 0 ->
            {reply, {error, {wait, (Ms + 999) div 1000}}, State};
        _ when length(Young) >= Places ->
            {reply, {error, full}, State};
        _ ->
            Mark = #{id => Id, room => Room, text => Text, at => now_s(), owner => Owner, pid => Pid},
            Said = case Mine of [] -> new; _ -> replaced end,
            Kept = lists:sublist([Mark | InRoom], Places) ++ Elsewhere,
            {reply, {ok, Said}, save(State#{marks := Kept, next := Id + 1, waiting := Waiting#{Pid => Now + wait_ms()}})}
    end;
handle_call({here, Room}, _From, State0) ->
    #{marks := Marks} = State = sweep(State0),
    Now = now_s(),
    {reply, [#{id => Id, text => T, age_s => max(0, Now - At)} || #{room := R, id := Id, text := T, at := At} <- Marks, R =:= Room], State};
handle_call({erase, Id, Owner, Role}, _From, #{marks := Marks} = State) ->
    case lists:partition(fun(#{id := I}) -> I =:= Id end, Marks) of
        {[#{owner := O}], Rest} when O =:= Owner; Role =:= host -> {reply, ok, save(State#{marks := Rest})};
        {[], _} -> {reply, {error, unknown}, State};
        {[_], _} -> {reply, {error, not_yours}, State}
    end;
handle_call(erase_all, _From, State) ->
    {reply, ok, save(State#{marks := []})};
handle_call(last_left, _From, #{last_left := none} = State) ->
    {reply, none, State};
handle_call(last_left, _From, #{last_left := At} = State) ->
    {reply, max(0, now_s() - At), State}.

handle_cast({arrived, Pid}, State) ->
    {noreply, watch(Pid, State)};
handle_cast({adopt, Pid, Before, After}, #{marks := Marks} = State) ->
    {noreply, State#{marks := [
        case M of #{owner := Before} -> M#{owner := After, pid := Pid}; _ -> M end || M <- Marks]}};
handle_cast({forget, Pid, Subjects}, State0) when is_pid(Pid) ->
    #{marks := Marks, removed := Removed} = State1 = watch(Pid, State0),
    State = State1#{removed := Removed#{Pid => true}},
    Owners = [Pid | Subjects] ++ [O || #{pid := P, owner := O} <- Marks, P =:= Pid],
    case [M || #{owner := O} = M <- Marks, not lists:member(O, Owners)] of
        Marks -> {noreply, State};
        Rest -> {noreply, save(State#{marks := Rest})}
    end;
handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info({'DOWN', Ref, process, Pid, _Reason}, #{present := Present, waiting := Waiting, removed := Removed} = State) when is_map_key(Ref, Present) ->
    {noreply, save(State#{present := maps:remove(Ref, Present), waiting := maps:remove(Pid, Waiting), removed := maps:remove(Pid, Removed), last_left := now_s()})};
handle_info(sweep, State) ->
    _ = erlang:send_after(?SWEEP_MS, self(), sweep),
    {noreply, sweep(State)};
handle_info({announce_service_restart, Inc}, State) ->
    ok = uptimerl_keeper:announce_service_restart(?MODULE, Inc),
    {noreply, State};
handle_info(_Info, State) ->
    {noreply, State}.

%% Whoever is here when the world stops leaves with it.
terminate(_Reason, #{present := Present} = State) ->
    _ = [save(State#{last_left := now_s()}) || map_size(Present) > 0],
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

%% Players' words do not belong in a log.
format_status(Status) ->
    maps:map(fun(message, _) -> redacted; (state, _) -> redacted; (reason, _) -> redacted; (log, _) -> []; (_, V) -> V end, Status).

watch(Pid, #{present := Present} = State) ->
    case lists:member(Pid, maps:values(Present)) of
        true -> State;
        false -> State#{present := Present#{erlang:monitor(process, Pid) => Pid}}
    end.

%% Expired marks go from memory and from the file, whether or not anyone looks.
sweep(#{marks := Marks} = State) ->
    Oldest = now_s() - lifetime_s(),
    case [M || #{at := At} = M <- Marks, At > Oldest] of
        Marks -> State;
        Rest -> save(State#{marks := Rest})
    end.

recall(undefined, State) ->
    State;
recall(Dir, State) ->
    case uptimerl_memory:read_file(Dir, ?FILE_NAME, <<?MAGIC>>, fun from_stored/1) of
        none ->
            State#{saving := on};
        {ok, #{marks := Marks, last_left := Left}} ->
            Next = lists:max([0 | [Id || #{id := Id} <- Marks]]) + 1,
            sweep(State#{marks := Marks, next := Next, last_left := Left, saving := on});
        {damaged, _} ->
            State#{saving := on};
        {error, unavailable} ->
            logger:error("the marks players left cannot be read, so that file is left alone and new ones are not saved", []),
            State
    end.

from_stored(#{marks := Marks, last_left := Left}) when is_list(Marks), Left =:= none orelse is_integer(Left) ->
    Rooms = [{atom_to_binary(Id), Id} || #{id := Id} <- uptimerl_world_data:rooms()],
    true = lists:all(
        fun(#{id := Id, room := R, text := T, at := At}) ->
            is_integer(Id) andalso is_binary(R) andalso is_binary(T) andalso is_integer(At)
        end, Marks),
    %% A mark in a room that this release does not have is dropped.
    #{last_left => Left, marks => [
        M#{room := Room, owner => nobody, pid => nobody} || #{room := R} = M <- Marks, {Known, Room} <- Rooms, Known =:= R
    ]}.

%% A failed write is reported once and tried again at the next change.
save(#{saving := off} = State) ->
    State;
save(#{saving := Saving, marks := Marks, last_left := Left} = State) ->
    Stored = #{last_left => Left, marks => [
        #{id => Id, room => atom_to_binary(R), text => T, at => At} || #{id := Id, room := R, text := T, at := At} <- Marks
    ]},
    case uptimerl_memory:write_file(application:get_env(uptimerl, persist_dir, "data"), ?FILE_NAME, <<?MAGIC>>, Stored) of
        ok ->
            State#{saving := on};
        {error, _} ->
            _ = [logger:error("the marks players left could not be saved", []) || Saving =:= on],
            State#{saving := failing}
    end.

places() -> application:get_env(uptimerl, mark_places, ?PLACES).

lifetime_s() -> application:get_env(uptimerl, mark_hours, ?HOURS) * 3600.

%% How long a mark is safe from newer ones.
keep_s() -> application:get_env(uptimerl, mark_keep_s, ?KEEP_S).

wait_ms() -> application:get_env(uptimerl, mark_wait_ms, ?WAIT_MS).

now_s() -> erlang:system_time(second).

now_ms() -> erlang:monotonic_time(millisecond).
