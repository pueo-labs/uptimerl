-module(uptimerl_registry).

-behaviour(gen_server).

-export([
    start_link/0,
    register_room/3,
    register_mob/5,
    update_mob_room/2,
    register_session/3,
    register_session/4,
    takeover_session/4,
    update_session_room/2,
    update_session_meta/2,
    unregister_session/1,
    lookup_room/1,
    lookup_mob/1,
    lookup_session/1,
    all_rooms/0,
    all_mobs/0,
    who/0,
    occupants_of_room/1,
    record_exit/3,
    recorded_exits/1,
    region_processes/1,
    broadcast_all/1,
    broadcast_room/2,
    broadcast_region/2,
    broadcast_region/3,
    notify_all_sessions/1,
    notify_room_sessions/2
]).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(TAB, uptimerl_registry_ets).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec register_room(atom(), atom(), pid()) -> {ok, pos_integer(), boolean()}.
register_room(RoomId, Region, Pid) ->
    gen_server:call(?MODULE, {register_room, RoomId, Region, Pid}).

-spec register_mob(atom(), binary(), atom(), atom(), pid()) -> {ok, pos_integer(), boolean()}.
register_mob(MobId, Name, Region, RoomId, Pid) ->
    gen_server:call(?MODULE, {register_mob, MobId, Name, Region, RoomId, Pid}).

-spec update_mob_room(atom(), atom()) -> ok.
update_mob_room(MobId, RoomId) ->
    gen_server:call(?MODULE, {update_mob_room, MobId, RoomId}).

-spec register_session(binary(), atom(), pid()) -> ok | {error, name_taken | journal_open}.
register_session(Name, RoomId, Pid) ->
    register_session(Name, RoomId, Pid, #{}).

-spec register_session(binary(), atom(), pid(), map()) -> ok | {error, name_taken | journal_open}.
register_session(Name, RoomId, Pid, Meta) ->
    gen_server:call(?MODULE, {register_session, Name, RoomId, Pid, Meta}).

%% Replaces any dead or dying session holding the same name or journal subject
%% during line recovery or authenticated TLS session resume.
-spec takeover_session(binary(), atom(), pid(), map()) -> ok.
takeover_session(Name, RoomId, Pid, Meta) ->
    gen_server:call(?MODULE, {takeover_session, Name, RoomId, Pid, Meta}).

-spec update_session_room(binary(), atom()) -> ok.
update_session_room(Name, RoomId) ->
    gen_server:call(?MODULE, {update_session_room, Name, RoomId}).

-spec update_session_meta(binary(), map()) -> ok.
update_session_meta(Name, Meta) ->
    gen_server:call(?MODULE, {update_session_meta, Name, Meta}).

-spec unregister_session(binary()) -> ok.
unregister_session(Name) ->
    gen_server:call(?MODULE, {unregister_session, Name}).

-spec lookup_room(atom()) -> {ok, pid()} | error.
lookup_room(RoomId) ->
    case ets:whereis(?TAB) of
        undefined ->
            error;
        _ ->
            case ets:lookup(?TAB, {room, RoomId}) of
                [{{room, RoomId}, #{pid := Pid}}] -> {ok, Pid};
                [] -> error
            end
    end.

-spec lookup_mob(atom()) -> {ok, pid()} | error.
lookup_mob(MobId) ->
    case ets:whereis(?TAB) of
        undefined ->
            error;
        _ ->
            case ets:lookup(?TAB, {mob, MobId}) of
                [{{mob, MobId}, #{pid := Pid}}] -> {ok, Pid};
                [] -> error
            end
    end.

-spec lookup_session(binary()) -> {ok, #{name := binary(), room := atom(), pid := pid()}} | error.
lookup_session(Name) ->
    case ets:whereis(?TAB) of
        undefined ->
            error;
        _ ->
            Key = string:lowercase(string:trim(Name)),
            case ets:lookup(?TAB, {session, Key}) of
                [{{session, Key}, Info}] -> {ok, Info};
                [] -> error
            end
    end.

-spec all_rooms() -> [{atom(), pid(), atom()}].
all_rooms() ->
    case ets:whereis(?TAB) of
        undefined ->
            [];
        _ ->
            ets:foldl(
                fun
                    ({{room, Id}, #{pid := Pid, region := Reg}}, Acc) -> [{Id, Pid, Reg} | Acc];
                    (_, Acc) -> Acc
                end,
                [],
                ?TAB
            )
    end.

-spec all_mobs() -> [{atom(), pid(), atom()}].
all_mobs() ->
    case ets:whereis(?TAB) of
        undefined ->
            [];
        _ ->
            ets:foldl(
                fun
                    ({{mob, Id}, #{pid := Pid, region := Reg}}, Acc) -> [{Id, Pid, Reg} | Acc];
                    (_, Acc) -> Acc
                end,
                [],
                ?TAB
            )
    end.

-spec who() -> [#{name := binary(), room := atom(), pid := pid(), subject => uptimerl_store:subject(), atom() => term()}].
who() ->
    case ets:whereis(?TAB) of
        undefined ->
            [];
        _ ->
            List = ets:foldl(
                fun
                    ({{session, _Key}, Info}, Acc) -> [Info | Acc];
                    (_, Acc) -> Acc
                end,
                [],
                ?TAB
            ),
            lists:sort(fun(A, B) -> maps:get(name, A) =< maps:get(name, B) end, List)
    end.

-spec occupants_of_room(atom()) -> {#{binary() => pid()}, #{atom() => binary()}}.
occupants_of_room(RoomId) ->
    case ets:whereis(?TAB) of
        undefined ->
            {#{}, #{}};
        _ ->
            ets:foldl(
                fun
                    ({{session, _Key}, #{name := Name, room := R, pid := Pid}}, {Players, Mobs}) when R =:= RoomId ->
                        {maps:put(Name, Pid, Players), Mobs};
                    ({{mob, MobId}, #{name := Name, room := R}}, {Players, Mobs}) when R =:= RoomId ->
                        {Players, maps:put(MobId, Name, Mobs)};
                    (_, Acc) ->
                        Acc
                end,
                {#{}, #{}},
                ?TAB
            )
    end.

%% Exits opened while the world runs are kept here so a restarted room still has them.
-spec record_exit(atom(), atom(), atom()) -> ok.
record_exit(RoomId, Dir, DestRoom) ->
    gen_server:call(?MODULE, {record_exit, RoomId, Dir, DestRoom}).

-spec recorded_exits(atom()) -> #{atom() => atom()}.
recorded_exits(RoomId) ->
    case ets:whereis(?TAB) of
        undefined ->
            #{};
        _ ->
            maps:from_list([{Dir, Dest} || [Dir, Dest] <- ets:match(?TAB, {{exit, RoomId, '$1'}, '$2'})])
    end.

-spec region_processes(atom()) -> [map()].
region_processes(Region) ->
    case ets:whereis(?TAB) of
        undefined ->
            [];
        _ ->
            Entries = ets:foldl(
                fun
                    ({{room, Id}, #{pid := Pid, region := Reg}}, Acc) when Reg =:= Region ->
                        [proc_summary(room, Id, Pid) | Acc];
                    ({{mob, Id}, #{pid := Pid, region := Reg}}, Acc) when Reg =:= Region ->
                        [proc_summary(mob, Id, Pid) | Acc];
                    (_, Acc) ->
                        Acc
                end,
                [],
                ?TAB
            ),
            lists:sort(fun(A, B) -> {maps:get(kind, A), maps:get(id, A)} =< {maps:get(kind, B), maps:get(id, B)} end, Entries)
    end.

proc_summary(Kind, Id, Pid) ->
    QLen =
        case erlang:process_info(Pid, message_queue_len) of
            {message_queue_len, Q} -> Q;
            undefined -> 0
        end,
    Inc = uptimerl_chronicle:incarnation(Kind, Id),
    #{kind => Kind, id => Id, pid => Pid, incarnation => Inc, queue_len => QLen}.

-spec broadcast_all(binary()) -> ok.
broadcast_all(Msg) ->
    lists:foreach(
        fun(#{pid := Pid}) -> Pid ! {world_msg, alert, Msg} end,
        who()
    ),
    ok.

-spec notify_all_sessions(term()) -> ok.
notify_all_sessions(Event) ->
    lists:foreach(
        fun(#{pid := Pid}) -> Pid ! Event end,
        who()
    ),
    ok.

-spec notify_room_sessions(atom(), term()) -> ok.
notify_room_sessions(RoomId, Event) ->
    lists:foreach(
        fun(#{pid := Pid, room := R}) when R =:= RoomId ->
                Pid ! Event;
           (_) ->
                ok
        end,
        who()
    ),
    ok.

-spec broadcast_room(atom(), binary()) -> ok.
broadcast_room(RoomId, Msg) ->
    lists:foreach(
        fun(#{pid := Pid, room := R}) when R =:= RoomId ->
                Pid ! {world_msg, alert, Msg};
           (_) ->
                ok
        end,
        who()
    ),
    ok.

-spec broadcast_region(atom(), binary()) -> ok.
broadcast_region(Region, Msg) ->
    send_region(Region, {world_msg, accent, Msg}).

%% Something a player did, which whoever muted them does not hear.
-spec broadcast_region(atom(), binary(), binary()) -> ok.
broadcast_region(Region, Player, Msg) ->
    send_region(Region, {chat, accent, Player, Msg}).

send_region(Region, Event) ->
    RegionRooms = [Id || {Id, _Pid, Reg} <- all_rooms(), Reg =:= Region],
    lists:foreach(
        fun(#{pid := Pid, room := R}) ->
            case lists:member(R, RegionRooms) of
                true -> Pid ! Event;
                false -> ok
            end
        end,
        who()
    ),
    ok.

init([]) ->
    case uptimerl_keeper:admit_start(?MODULE) of
        budget_exhausted ->
            ignore;
        {ok, Inc, Restarted} ->
            HeirOpt = uptimerl_keeper:heir_opt(),
            case uptimerl_keeper:claim_registry_table(self()) of
                {ok, transferred} ->
                    receive
                        {'ETS-TRANSFER', ?TAB, _, registry_table} -> ok
                    after 5000 ->
                        error(registry_table_transfer_timeout)
                    end,
                    _ = [ets:setopts(?TAB, HeirOpt) || HeirOpt =/= []],
                    ok;
                {ok, create_new} ->
                    _ = ets:new(?TAB, [named_table, set, protected, {read_concurrency, true} | HeirOpt]),
                    ok
            end,
            Mons = rebuild_monitors(),
            _ = [self() ! {announce_service_restart, Inc} || Restarted],
            {ok, #{monitors => Mons}}
    end.

handle_call({register_room, RoomId, Region, Pid}, _From, #{monitors := Mons} = State) ->
    MRef = erlang:monitor(process, Pid),
    ets:insert(?TAB, {{room, RoomId}, #{pid => Pid, region => Region}}),
    {ok, Inc, Restarted} = uptimerl_chronicle:record_entity_start(room, RoomId, Region),
    case Restarted of
        true ->
            #{restarts := Total} = uptimerl_chronicle:stats(),
            Msg = iolist_to_binary(io_lib:format(
                "A seam of phosphor light ripples across the walls. Room ~p has been reconstructed by the Loom [incarnation #~p, restarts: ~p].",
                [RoomId, Inc, Total]
            )),
            broadcast_region(Region, Msg),
            send_region(Region, {world_event, #{type => room_restart, room => RoomId, region => Region, incarnation => Inc}}),
            notify_all_sessions({seam_witnessed, room, RoomId, Inc});
        false ->
            ok
    end,
    NewMons = maps:put(MRef, {room, RoomId, Region, Pid}, Mons),
    {reply, {ok, Inc, Restarted}, State#{monitors := NewMons}};

handle_call({register_mob, MobId, Name, Region, RoomId, Pid}, _From, #{monitors := Mons} = State) ->
    MRef = erlang:monitor(process, Pid),
    ets:insert(?TAB, {{mob, MobId}, #{pid => Pid, name => Name, region => Region, room => RoomId}}),
    {ok, Inc, Restarted} = uptimerl_chronicle:record_entity_start(mob, MobId, Region),
    case Restarted of
        true ->
            #{restarts := Total} = uptimerl_chronicle:stats(),
            Msg = iolist_to_binary(io_lib:format(
                "A seam of phosphor static tears the air! ~s shatters and is reconstructed by the Loom [incarnation #~p, restarts: ~p].",
                [Name, Inc, Total]
            )),
            broadcast_room(RoomId, Msg),
            notify_room_sessions(RoomId, {world_event, #{type => mob_restart, room => RoomId, mob => MobId, incarnation => Inc}}),
            notify_all_sessions({seam_witnessed, mob, MobId, Inc});
        false ->
            ok
    end,
    NewMons = maps:put(MRef, {mob, MobId, Region, Pid}, Mons),
    {reply, {ok, Inc, Restarted}, State#{monitors := NewMons}};

handle_call({record_exit, RoomId, Dir, DestRoom}, _From, State) ->
    ets:insert(?TAB, {{exit, RoomId, Dir}, DestRoom}),
    {reply, ok, State};

handle_call({update_mob_room, MobId, RoomId}, _From, State) ->
    case ets:lookup(?TAB, {mob, MobId}) of
        [{{mob, MobId}, Info}] ->
            ets:insert(?TAB, {{mob, MobId}, Info#{room := RoomId}});
        [] ->
            ok
    end,
    {reply, ok, State};

handle_call({register_session, Name, RoomId, Pid, Meta}, _From, #{monitors := Mons} = State) ->
    Key = string:lowercase(Name),
    case ets:lookup(?TAB, {session, Key}) of
        [{_, _}] ->
            {reply, {error, name_taken}, State};
        [] ->
            case journal_open(maps:get(subject, Meta, guest)) of
                true ->
                    {reply, {error, journal_open}, State};
                false ->
                    MRef = erlang:monitor(process, Pid),
                    Entry = Meta#{name => Name, room => RoomId, pid => Pid},
                    ets:insert(?TAB, {{session, Key}, Entry}),
                    NewMons = maps:put(MRef, {session, Key, Name, Pid}, Mons),
                    {reply, ok, State#{monitors := NewMons}}
            end
    end;

handle_call({takeover_session, Name, RoomId, Pid, Meta}, _From, #{monitors := Mons} = State) ->
    Key = string:lowercase(Name),
    Subject = maps:get(subject, Meta, guest),
    evict_matching_sessions(Key, Subject, Pid),
    MRef = erlang:monitor(process, Pid),
    Entry = Meta#{name => Name, room => RoomId, pid => Pid},
    ets:insert(?TAB, {{session, Key}, Entry}),
    NewMons = maps:put(MRef, {session, Key, Name, Pid}, Mons),
    {reply, ok, State#{monitors := NewMons}};

handle_call({update_session_room, Name, RoomId}, _From, State) ->
    Key = string:lowercase(Name),
    case ets:lookup(?TAB, {session, Key}) of
        [{{session, Key}, Info}] ->
            ets:insert(?TAB, {{session, Key}, Info#{room := RoomId}});
        [] ->
            ok
    end,
    {reply, ok, State};

handle_call({update_session_meta, Name, Meta}, _From, State) ->
    Key = string:lowercase(Name),
    case ets:lookup(?TAB, {session, Key}) of
        [{{session, Key}, Info}] ->
            ets:insert(?TAB, {{session, Key}, maps:merge(Info, Meta)});
        [] ->
            ok
    end,
    {reply, ok, State};

handle_call({unregister_session, Name}, _From, State) ->
    Key = string:lowercase(Name),
    ets:delete(?TAB, {session, Key}),
    {reply, ok, State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info({'DOWN', MRef, process, Pid, Reason}, #{monitors := Mons} = State) ->
    case maps:take(MRef, Mons) of
        {{room, RoomId, Region, Pid}, RestMons} ->
            case ets:lookup(?TAB, {room, RoomId}) of
                [{{room, RoomId}, #{pid := Pid}}] -> ets:delete(?TAB, {room, RoomId});
                _ -> ok
            end,
            record_if_abnormal(room, RoomId, Region, Reason),
            {noreply, State#{monitors := RestMons}};
        {{mob, MobId, Region, Pid}, RestMons} ->
            case ets:lookup(?TAB, {mob, MobId}) of
                [{{mob, MobId}, #{pid := Pid}}] -> ets:delete(?TAB, {mob, MobId});
                _ -> ok
            end,
            record_if_abnormal(mob, MobId, Region, Reason),
            {noreply, State#{monitors := RestMons}};
        {{session, Key, _Name, Pid}, RestMons} ->
            case ets:lookup(?TAB, {session, Key}) of
                [{{session, Key}, #{pid := Pid}}] -> ets:delete(?TAB, {session, Key});
                _ -> ok
            end,
            {noreply, State#{monitors := RestMons}};
        error ->
            {noreply, State}
    end;
handle_info({announce_service_restart, Inc}, State) ->
    ok = uptimerl_keeper:announce_service_restart(?MODULE, Inc),
    {noreply, State};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

code_change({down, _Vsn}, State, _Extra) ->
    _ = case ets:whereis(?TAB) of
        undefined -> ok;
        _ -> ets:setopts(?TAB, [{heir, none}])
    end,
    {ok, State};
code_change(_OldVsn, State, _Extra) ->
    _ = case {ets:whereis(?TAB), uptimerl_keeper:heir_opt()} of
        {undefined, _} -> ok;
        {_, []} -> ok;
        {_, HeirOpt} -> ets:setopts(?TAB, HeirOpt)
    end,
    {ok, State}.

rebuild_monitors() ->
    Rows = ets:tab2list(?TAB),
    lists:foldl(fun rebuild_row/2, #{}, Rows).

rebuild_row({{room, RoomId} = Key, #{pid := Pid, region := Region}}, Mons) ->
    case is_process_alive(Pid) of
        true ->
            MRef = erlang:monitor(process, Pid),
            maps:put(MRef, {room, RoomId, Region, Pid}, Mons);
        false ->
            ets:delete(?TAB, Key),
            Mons
    end;
rebuild_row({{mob, MobId} = Key, #{pid := Pid, region := Region}}, Mons) ->
    case is_process_alive(Pid) of
        true ->
            MRef = erlang:monitor(process, Pid),
            maps:put(MRef, {mob, MobId, Region, Pid}, Mons);
        false ->
            ets:delete(?TAB, Key),
            Mons
    end;
rebuild_row({{session, SKey} = Key, #{name := Name, pid := Pid}}, Mons) ->
    case is_process_alive(Pid) of
        true ->
            MRef = erlang:monitor(process, Pid),
            maps:put(MRef, {session, SKey, Name, Pid}, Mons);
        false ->
            ets:delete(?TAB, Key),
            Mons
    end;
rebuild_row(_, Mons) ->
    Mons.

%% One journal has at most one live session, so two copies cannot diverge.
journal_open({journal, _} = Subject) ->
    lists:any(fun(Info) -> maps:get(subject, Info, guest) =:= Subject end, who());
journal_open(_) ->
    false.

evict_matching_sessions(Key, Subject, NewPid) ->
    Rows = ets:tab2list(?TAB),
    lists:foreach(
        fun
            ({{session, SKey}, #{pid := OldPid} = Info}) when OldPid =/= NewPid ->
                SameName = (SKey =:= Key),
                SameJournal =
                    case Subject of
                        {journal, _} -> maps:get(subject, Info, guest) =:= Subject;
                        _ -> false
                    end,
                case SameName orelse SameJournal of
                    true ->
                        ets:delete(?TAB, {session, SKey}),
                        _ = case is_process_alive(OldPid) of
                            true -> OldPid ! place_taken;
                            false -> ok
                        end,
                        ok;
                    false ->
                        ok
                end;
            (_) ->
                ok
        end,
        Rows
    ),
    ok.

record_if_abnormal(_Kind, _Id, _Region, normal) ->
    ok;
record_if_abnormal(_Kind, _Id, _Region, shutdown) ->
    ok;
record_if_abnormal(_Kind, _Id, _Region, {shutdown, _}) ->
    ok;
record_if_abnormal(Kind, Id, Region, _Reason) ->
    ok = uptimerl_chronicle:record_entity_crash(Kind, Id, Region).
