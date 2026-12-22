-module(uptimerl_room).

-behaviour(gen_server).

%% How many things may lie about besides what belongs here. Everyone arrives with
%% something to drop, so without a limit a floor only ever fills up.
-define(MAX_LEFT, 30).

-export([
    start_link/1,
    enter/3,
    leave/2,
    look/2,
    say/3,
    emote/3,
    shout/3,
    take_item/2,
    drop_item/2,
    add_item/2,
    parapet_drop/3,
    mob_enter/3,
    mob_enter_silent/3,
    mob_leave/2,
    mob_leave_silent/2,
    mobs_here/1,
    exits/1,
    add_exit/3,
    replenish/1,
    info/1,
    broadcast/2,
    broadcast_except/3,
    ambient_weather/2
]).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-spec start_link(map()) -> {ok, pid()} | {error, term()}.
start_link(Spec) ->
    gen_server:start_link(?MODULE, Spec, []).

-spec enter(atom(), binary(), pid()) -> {ok, map()} | {error, term()}.
enter(RoomId, PlayerName, SessionPid) ->
    call_room(RoomId, {enter, PlayerName, SessionPid}).

-spec leave(atom(), binary()) -> ok.
leave(RoomId, PlayerName) ->
    case uptimerl_registry:lookup_room(RoomId) of
        {ok, Pid} ->
            %% A room that dies here rebuilds its players from the registry.
            try gen_server:call(Pid, {leave, PlayerName, self()})
            catch exit:_ -> ok
            end;
        error ->
            ok
    end.

-spec look(atom(), boolean()) -> {ok, map()} | {error, term()}.
look(RoomId, HasLight) ->
    call_room(RoomId, {look, HasLight}).

-spec say(atom(), binary(), binary()) -> ok | {error, term()}.
say(RoomId, PlayerName, Text) ->
    call_room(RoomId, {say, PlayerName, Text}).

-spec emote(atom(), binary(), binary()) -> ok | {error, term()}.
emote(RoomId, PlayerName, Action) ->
    call_room(RoomId, {emote, PlayerName, Action}).

-spec shout(atom(), binary(), binary()) -> ok | {error, term()}.
shout(RoomId, PlayerName, Text) ->
    call_room(RoomId, {shout, PlayerName, Text}).

-spec take_item(atom(), binary()) -> {ok, atom()} | {error, term()}.
take_item(RoomId, Query) ->
    call_room(RoomId, {take_item, Query}).

-spec drop_item(atom(), atom()) -> ok | {error, term()}.
drop_item(RoomId, ItemId) ->
    call_room(RoomId, {drop_item, ItemId}).

-spec add_item(atom(), atom()) -> ok | {error, term()}.
add_item(RoomId, ItemId) ->
    call_room(RoomId, {add_item, ItemId}).

-spec parapet_drop(atom(), binary(), atom()) -> {ok, non_neg_integer(), atom()} | {error, term()}.
parapet_drop(RoomId, PlayerName, ItemId) ->
    call_room(RoomId, {parapet_drop, PlayerName, ItemId}).

-spec mob_enter(atom(), atom(), binary()) -> ok.
mob_enter(RoomId, MobId, MobName) ->
    case uptimerl_registry:lookup_room(RoomId) of
        {ok, Pid} -> gen_server:cast(Pid, {mob_enter, MobId, MobName, true});
        error -> ok
    end.

-spec mob_enter_silent(atom(), atom(), binary()) -> ok.
mob_enter_silent(RoomId, MobId, MobName) ->
    case uptimerl_registry:lookup_room(RoomId) of
        {ok, Pid} -> gen_server:cast(Pid, {mob_enter, MobId, MobName, false});
        error -> ok
    end.

-spec mob_leave(atom(), atom()) -> ok.
mob_leave(RoomId, MobId) ->
    case uptimerl_registry:lookup_room(RoomId) of
        {ok, Pid} -> gen_server:cast(Pid, {mob_leave, MobId, true});
        error -> ok
    end.

-spec mob_leave_silent(atom(), atom()) -> ok.
mob_leave_silent(RoomId, MobId) ->
    case uptimerl_registry:lookup_room(RoomId) of
        {ok, Pid} -> gen_server:cast(Pid, {mob_leave, MobId, false});
        error -> ok
    end.

-spec replenish(atom()) -> ok.
replenish(RoomId) ->
    case uptimerl_registry:lookup_room(RoomId) of
        {ok, Pid} -> gen_server:cast(Pid, replenish);
        error -> ok
    end.

-spec mobs_here(atom()) -> [{atom(), binary()}].
mobs_here(RoomId) ->
    case call_room(RoomId, mobs_here) of
        {ok, List} -> List;
        {error, _} -> []
    end.

-spec exits(atom()) -> #{atom() => atom()}.
exits(RoomId) ->
    case call_room(RoomId, exits) of
        {ok, Exits} -> Exits;
        {error, _} -> #{}
    end.

-spec add_exit(atom(), atom(), atom()) -> ok | {error, term()}.
add_exit(RoomId, Dir, DestRoom) ->
    call_room(RoomId, {add_exit, Dir, DestRoom}).

-spec info(atom()) -> {ok, map()} | {error, term()}.
info(RoomId) ->
    call_room(RoomId, info).

-spec broadcast(atom(), binary()) -> ok.
broadcast(RoomId, Msg) ->
    case uptimerl_registry:lookup_room(RoomId) of
        {ok, Pid} -> gen_server:cast(Pid, {broadcast, normal, Msg});
        error -> ok
    end.

overhear(RoomId, Speaker, Msg) ->
    case uptimerl_registry:lookup_room(RoomId) of
        {ok, Pid} -> gen_server:cast(Pid, {overhear, Speaker, Msg});
        error -> ok
    end.

-spec broadcast_except(atom(), binary(), binary()) -> ok.
broadcast_except(RoomId, ExcludeName, Msg) ->
    case uptimerl_registry:lookup_room(RoomId) of
        {ok, Pid} -> gen_server:cast(Pid, {broadcast_except, ExcludeName, normal, Msg});
        error -> ok
    end.

-spec ambient_weather(atom(), binary()) -> ok.
ambient_weather(RoomId, Line) ->
    case uptimerl_registry:lookup_room(RoomId) of
        {ok, Pid} -> gen_server:cast(Pid, {ambient_weather, Line});
        error -> ok
    end.

call_room(RoomId, Req) ->
    case uptimerl_registry:lookup_room(RoomId) of
        {ok, Pid} ->
            try gen_server:call(Pid, Req)
            catch exit:_ -> {error, room_restarting}
            end;
        error ->
            {error, no_such_room}
    end.

init(Spec) ->
    Id = maps:get(id, Spec),
    Region = maps:get(region, Spec),
    {ok, Incarnation, _Restarted} = uptimerl_registry:register_room(Id, Region, self()),
    {ExistingPlayers, ExistingMobs} = uptimerl_registry:occupants_of_room(Id),
    Monitors = maps:fold(
        fun(Name, Pid, Acc) ->
            MRef = erlang:monitor(process, Pid),
            maps:put(MRef, Name, Acc)
        end,
        #{},
        ExistingPlayers
    ),
    State = #{
        schema_vsn => 1,
        id => Id,
        region => Region,
        incarnation => Incarnation,
        title => maps:get(title, Spec),
        desc => maps:get(desc, Spec),
        exits => maps:merge(maps:get(exits, Spec, #{}), uptimerl_registry:recorded_exits(Id)),
        outdoor => maps:get(outdoor, Spec, false),
        dark => maps:get(dark, Spec, false),
        tags => maps:get(tags, Spec, []),
        fixtures => maps:get(fixtures, Spec, []),
        items => maps:get(items, Spec, []),
        seed_items => maps:get(items, Spec, []),
        coords => maps:get(coords, Spec, {0, 0, 0}),
        players => ExistingPlayers,
        monitors => Monitors,
        mobs => ExistingMobs
    },
    {ok, State}.

handle_call({enter, Name, SessionPid}, _From, #{players := Players} = State)
  when map_get(Name, Players) =:= SessionPid ->
    {reply, {ok, room_meta(State)}, State};
handle_call({enter, Name, SessionPid}, _From, #{players := Players, monitors := Mons} = State) ->
    notify_players(maps:remove(Name, Players), dim, <<Name/binary, " arrives.">>),
    MRef = erlang:monitor(process, SessionPid),
    NewPlayers = maps:put(Name, SessionPid, Players),
    NewMons = maps:put(MRef, Name, Mons),
    NewState0 = State#{players := NewPlayers, monitors := NewMons},
    NewState = maybe_inc_visits(NewState0),
    {reply, {ok, room_meta(NewState)}, NewState};

handle_call({leave, Name, SessionPid}, _From, #{players := Players, monitors := Mons} = State) ->
    case Players of
        #{Name := SessionPid} ->
            NewPlayers = maps:remove(Name, Players),
            notify_players(NewPlayers, dim, <<Name/binary, " leaves.">>),
            {reply, ok, State#{players := NewPlayers, monitors := drop_monitors(Name, Mons)}};
        _ ->
            {reply, ok, State}
    end;

handle_call({look, HasLight}, _From, State) ->
    View = build_view(State, HasLight),
    {reply, {ok, View}, State};

handle_call({say, Speaker, Text}, _From, #{players := Players, tags := Tags} = State) ->
    Formatted = uptimerl_law:call(law_speech, format_speech, [Speaker, Text, Tags]),
    notify_chat(Players, normal, Speaker, Formatted),
    {reply, ok, State};

handle_call({emote, Speaker, Action}, _From, #{players := Players} = State) ->
    Formatted = <<Speaker/binary, " ", Action/binary>>,
    notify_chat(Players, accent, Speaker, Formatted),
    {reply, ok, State};

handle_call({shout, Speaker, Text}, _From, #{players := Players, exits := Exits, title := Title} = State) ->
    Msg = <<Speaker/binary, " shouts: \"", Text/binary, "\"">>,
    notify_chat(Players, alert, Speaker, Msg),
    case uptimerl_law:call(law_speech, shout_reaches_adjacent, []) of
        true ->
            AdjMsg = <<"From ", Title/binary, ", ", Speaker/binary, " shouts: \"", Text/binary, "\"">>,
            lists:foreach(
                fun(AdjId) -> overhear(AdjId, Speaker, AdjMsg) end,
                maps:values(Exits)
            );
        false ->
            ok
    end,
    {reply, ok, State};

handle_call({take_item, Query}, _From, #{items := Items} = State) ->
    case match_ground_item(Query, Items) of
        {ok, ItemId, RestItems} ->
            {reply, {ok, ItemId}, State#{items := RestItems}};
        error ->
            {reply, {error, not_found}, State}
    end;

handle_call({drop_item, ItemId}, _From, State) ->
    {reply, ok, put_down(ItemId, State)};

handle_call({add_item, ItemId}, _From, State) ->
    {reply, ok, put_down(ItemId, State)};

handle_call({parapet_drop, PlayerName, ItemId}, _From, #{tags := Tags, exits := Exits, players := Players} = State) ->
    case lists:member(parapet, Tags) of
        false ->
            {reply, {error, no_parapet}, State};
        true ->
            Dest = maps:get(down, Exits, switchyard_gate),
            {ok, #{name := ItemName, weight := Mass}} = uptimerl_world_data:item_spec(ItemId),
            Impact = uptimerl_law:call(law_gravity, fall_damage, [12, Mass]),
            ok = add_item(Dest, ItemId),
            DropMsg = iolist_to_binary(io_lib:format(
                "~s drops ~s over the parapet (gravity v~p: impact ~p).",
                [PlayerName, ItemName, law_gravity:vsn(), Impact]
            )),
            notify_players(Players, accent, DropMsg),
            LandMsg = iolist_to_binary(io_lib:format(
                "A ~s plummets from the Relay Tower above and strikes the flagstones (impact ~p under gravity v~p)!",
                [ItemName, Impact, law_gravity:vsn()]
            )),
            broadcast(Dest, LandMsg),
            {reply, {ok, Impact, Dest}, State}
    end;

handle_call(mobs_here, _From, #{mobs := Mobs} = State) ->
    {reply, {ok, maps:to_list(Mobs)}, State};

handle_call(exits, _From, #{exits := Exits} = State) ->
    {reply, {ok, Exits}, State};

handle_call({add_exit, Dir, DestRoom}, _From, #{id := Id, exits := Exits, players := Players} = State) ->
    ok = uptimerl_registry:record_exit(Id, Dir, DestRoom),
    NewExits = maps:put(Dir, DestRoom, Exits),
    Msg = iolist_to_binary(io_lib:format(
        "A hidden passage grinds open to the ~p (~p)!", [Dir, DestRoom])),
    notify_players(Players, accent, Msg),
    {reply, ok, State#{exits := NewExits}};

handle_call(info, _From, State) ->
    {reply, {ok, room_meta(State)}, State}.

handle_cast({mob_enter, MobId, MobName, Announce}, #{mobs := Mobs, players := Players} = State) ->
    case maps:is_key(MobId, Mobs) of
        true ->
            {noreply, State};
        false ->
            case Announce of
                true -> notify_players(Players, dim, <<MobName/binary, " enters.">>);
                false -> ok
            end,
            {noreply, State#{mobs := maps:put(MobId, MobName, Mobs)}}
    end;

handle_cast({mob_leave, MobId, Announce}, #{mobs := Mobs, players := Players} = State) ->
    case maps:take(MobId, Mobs) of
        {MobName, Rest} ->
            case Announce of
                true -> notify_players(Players, dim, <<MobName/binary, " departs.">>);
                false -> ok
            end,
            {noreply, State#{mobs := Rest}};
        error ->
            {noreply, State}
    end;

handle_cast(replenish, #{items := Items, seed_items := Seeds, players := Players} = State) ->
    Missing = [S || S <- Seeds, not lists:member(S, Items)],
    case Missing of
        [] ->
            {noreply, State};
        _ ->
            lists:foreach(
                fun(ItemId) ->
                    IName = item_name(ItemId),
                    notify_players(Players, dim, <<"A fresh ", IName/binary, " settles onto the floor from the Loom's stores.">>)
                end,
                Missing
            ),
            {noreply, State#{items := Items ++ Missing}}
    end;

handle_cast({overhear, Speaker, Msg}, #{players := Players} = State) ->
    notify_chat(Players, normal, Speaker, Msg),
    {noreply, State};

handle_cast({broadcast, Role, Msg}, #{players := Players} = State) ->
    notify_players(Players, Role, Msg),
    {noreply, State};

handle_cast({broadcast_except, ExcludeName, Role, Msg}, #{players := Players} = State) ->
    notify_players(maps:remove(ExcludeName, Players), Role, Msg),
    {noreply, State};

handle_cast({ambient_weather, Line}, #{outdoor := true, players := Players} = State) ->
    notify_players(Players, dim, Line),
    {noreply, State};
handle_cast({ambient_weather, _Line}, State) ->
    {noreply, State}.

handle_info({'DOWN', MRef, process, Pid, _Reason}, #{monitors := Mons, players := Players} = State) ->
    case maps:take(MRef, Mons) of
        {Name, RestMons} ->
            %% The name may already belong to a newer session.
            NewPlayers =
                case Players of
                    #{Name := Pid} -> maps:remove(Name, Players);
                    _ -> Players
                end,
            {noreply, State#{monitors := RestMons, players := NewPlayers}};
        error ->
            {noreply, State}
    end;
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

%% Live stateful migration (schema v1 <-> v2) without dropping connected players
code_change({down, _Vsn}, #{schema_vsn := 2} = State, _Extra) ->
    State1 = maps:without([ambience, visit_count], State),
    {ok, State1#{schema_vsn := 1}};
code_change(_OldVsn, #{schema_vsn := 1} = State, v2) ->
    {ok, State#{
        schema_vsn => 2,
        ambience => <<"steady phosphor hum">>,
        visit_count => map_size(maps:get(players, State, #{}))
    }};
code_change(_OldVsn, #{schema_vsn := 2} = State, v1) ->
    State1 = maps:without([ambience, visit_count], State),
    {ok, State1#{schema_vsn := 1}};
code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

%% Newest first, so the last thing that does not belong here has lain longest.
put_down(ItemId, #{items := Items, seed_items := Seeds, players := Players} = State) ->
    Now = [ItemId | Items],
    Left = lists:reverse(Now) -- Seeds,
    case lists:sublist(Left, max(0, length(Left) - ?MAX_LEFT)) of
        [] ->
            State#{items := Now};
        Swept ->
            What = case Swept of [One] -> item_name(One); _ -> <<"a whole heap of things">> end,
            notify_players(Players, dim, <<"The floor is full, so whatever has been there longest is swept away: ", What/binary, ".">>),
            State#{items := lists:reverse(lists:reverse(Now) -- Swept)}
    end.

drop_monitors(Name, Mons) ->
    maps:filter(
        fun
            (MRef, N) when N =:= Name -> not erlang:demonitor(MRef, [flush]);
            (_MRef, _N) -> true
        end,
        Mons
    ).

maybe_inc_visits(#{schema_vsn := 2, visit_count := C} = State) ->
    State#{visit_count := C + 1};
maybe_inc_visits(State) ->
    State.

room_meta(State) ->
    Base = #{
        id => maps:get(id, State),
        region => maps:get(region, State),
        title => maps:get(title, State),
        exits => maps:get(exits, State),
        tags => maps:get(tags, State),
        fixtures => as_written(fixtures, State),
        coords => maps:get(coords, State),
        incarnation => maps:get(incarnation, State),
        schema_vsn => maps:get(schema_vsn, State),
        player_count => map_size(maps:get(players, State))
    },
    case maps:get(schema_vsn, State) of
        2 -> Base#{ambience => maps:get(ambience, State), visit_count => maps:get(visit_count, State)};
        _ -> Base
    end.

build_view(State, HasLight) ->
    IsDark = maps:get(dark, State, false) andalso (not HasLight),
    Items =
        case IsDark of
            true -> [];
            false -> [item_name(Id) || Id <- maps:get(items, State)]
        end,
    Weather = uptimerl_world_data:dynamic_ambience(
        maps:get(outdoor, State, false),
        maps:get(tags, State, [])
    ),
    MobLabels = lists:sort([
        format_mob_presence(MobId, MobName)
        || {MobId, MobName} <- maps:to_list(maps:get(mobs, State))
    ]),
    #{
        id => maps:get(id, State),
        region => maps:get(region, State),
        title => maps:get(title, State),
        desc => as_written(desc, State),
        exits => maps:get(exits, State),
        fixtures => as_written(fixtures, State),
        items => Items,
        mobs => MobLabels,
        players => lists:sort(maps:keys(maps:get(players, State))),
        weather => Weather,
        dark => IsDark,
        incarnation => maps:get(incarnation, State)
    }.

%% Read from the world data each time, so a live upgrade reaches every room at once.
as_written(Field, #{id := Id} = State) ->
    Written = case Id of
        loom_sanctum -> {ok, uptimerl_world_data:loom_sanctum_spec()};
        _ -> uptimerl_world_data:room_spec(Id)
    end,
    case Written of
        {ok, #{Field := Current}} -> Current;
        error -> maps:get(Field, State)
    end.

format_mob_presence(MobId, MobName) ->
    Inc = uptimerl_chronicle:incarnation(mob, MobId),
    case Inc > 1 of
        true ->
            iolist_to_binary(io_lib:format("~s [inc #~p]", [MobName, Inc]));
        false ->
            MobName
    end.

item_name(ItemId) ->
    case uptimerl_world_data:item_spec(ItemId) of
        {ok, #{name := Name}} -> Name;
        error -> atom_to_binary(ItemId, utf8)
    end.

match_ground_item(Query, Items) ->
    case uptimerl_world_data:best_item(Query, Items) of
        {ok, ItemId} -> {ok, ItemId, lists:delete(ItemId, Items)};
        error -> error
    end.

%% What a player said, kept apart from what the world says so that it can be
%% labelled and muted.
notify_chat(Players, Role, Speaker, Msg) ->
    maps:foreach(
        fun(_Name, Pid) -> Pid ! {chat, Role, Speaker, Msg} end,
        Players
    ).

notify_players(Players, Role, Msg) ->
    maps:foreach(
        fun(_Name, Pid) -> Pid ! {world_msg, Role, Msg} end,
        Players
    ).
