-module(uptimerl_mob).

-behaviour(gen_statem).

-export([
    start_link/1,
    talk/3,
    ask/2,
    give/3,
    shop_list/1,
    buy_from/2,
    attack/4,
    attack/5,
    poke/2,
    poke_crash/1,
    switch_off/2,
    tick/1,
    info/1,
    find_in_room/2,
    called/2,
    who_knows/2
]).

-export([
    callback_mode/0,
    init/1,
    terminate/3,
    code_change/4,
    idle/3,
    patrolling/3,
    fighting/3,
    slumbering/3,
    roused/3,
    breathing/3,
    yielding/3
]).

%% At most three mobs share a region, and the tightest budget is six restarts in thirty
%% seconds, so each may restart at most twice in that time.
-define(REST_MS, 20000).
-define(REMEMBERED, 200).
%% Ticks between one resident's small doings.
-define(BUSINESS_TICKS, 12).

-spec start_link(map()) -> {ok, pid()} | {error, term()}.
start_link(Spec) ->
    gen_statem:start_link(?MODULE, Spec, []).

-spec find_in_room(atom(), binary()) -> {ok, atom()} | error.
find_in_room(RoomId, Query0) ->
    Query = string:lowercase(string:trim(Query0)),
    MobsHere = uptimerl_room:mobs_here(RoomId),
    Matches = [
        MobId || {MobId, MobName} <- MobsHere,
        matches_mob(MobId, MobName, Query)
    ],
    case Matches of
        [First | _] -> {ok, First};
        [] -> error
    end.

%% Whether someone here goes by exactly this name.
-spec called(atom(), binary()) -> boolean().
called(RoomId, Name) ->
    lists:any(
        fun({MobId, MobName}) ->
            {ok, #{keywords := Keywords}} = uptimerl_world_data:mob_spec(MobId),
            lists:member(Name, [string:lowercase(MobName) | Keywords])
        end,
        uptimerl_room:mobs_here(RoomId)
    ).

%% The first one here with something to say about any of these words.
-spec who_knows(atom(), [binary()]) -> {ok, atom(), binary()} | error.
who_knows(RoomId, Words) ->
    Known = [{MobId, T} || {MobId, _} <- uptimerl_room:mobs_here(RoomId), T <- uptimerl_story:topics(MobId), lists:member(T, Words)],
    case Known of
        [{MobId, Topic} | _] -> {ok, MobId, Topic};
        [] -> error
    end.

matches_mob(MobId, MobName, Query) ->
    LowName = string:lowercase(MobName),
    Kws =
        case uptimerl_world_data:mob_spec(MobId) of
            {ok, #{keywords := Ks}} -> Ks;
            error -> []
        end,
    Query =:= LowName orelse
    Query =:= atom_to_binary(MobId, utf8) orelse
    lists:member(Query, Kws) orelse
    string:find(LowName, Query) =/= nomatch.

-spec talk(atom(), binary(), map()) -> {ok, binary(), map()} | {error, term()}.
talk(MobId, PlayerName, QuestCtx) ->
    call_mob(MobId, {talk, PlayerName, QuestCtx}).

-spec ask(atom(), binary()) -> {ok, binary()} | {unknown_topic, [binary()]} | {error, term()}.
ask(MobId, Topic) ->
    call_mob(MobId, {ask, Topic}).

-spec give(atom(), binary(), atom()) -> {ok, binary(), map()} | {error, term()}.
give(MobId, PlayerName, ItemId) ->
    call_mob(MobId, {give, PlayerName, ItemId}).

-spec shop_list(atom()) -> {ok, [map()]} | {error, term()}.
shop_list(MobId) ->
    call_mob(MobId, shop_list).

-spec buy_from(atom(), binary()) -> {ok, atom(), pos_integer()} | {error, term()}.
buy_from(MobId, Query) ->
    call_mob(MobId, {buy, Query}).

-spec attack(atom(), binary(), non_neg_integer(), non_neg_integer()) -> {ok, map()} | {error, term()}.
attack(MobId, PlayerName, AttackPower, Armor) ->
    attack(MobId, PlayerName, AttackPower, Armor, #{}).

-spec attack(atom(), binary(), non_neg_integer(), non_neg_integer(), map()) -> {ok, map()} | {error, term()}.
attack(MobId, PlayerName, AttackPower, Armor, Opts) ->
    call_mob(MobId, {attack, PlayerName, AttackPower, Armor, Opts}).

-spec poke(atom(), binary()) -> {ok, binary()} | {error, term()}.
poke(MobId, PlayerName) ->
    call_mob(MobId, {poke, PlayerName}).

%% Turns the off switch that is wired through the dragon. Her process really stops.
-spec switch_off(atom(), binary()) -> ok | {error, term()}.
switch_off(MobId, PlayerName) ->
    call_mob(MobId, {switch_off, PlayerName}).

-spec poke_crash(atom()) -> ok | {error, term()}.
poke_crash(MobId) ->
    case uptimerl_registry:lookup_mob(MobId) of
        {ok, Pid} ->
            gen_statem:cast(Pid, deliberate_crash),
            ok;
        error ->
            {error, no_such_mob}
    end.

-spec tick(atom()) -> ok.
tick(MobId) ->
    case uptimerl_registry:lookup_mob(MobId) of
        {ok, Pid} -> gen_statem:cast(Pid, tick);
        error -> ok
    end.

-spec info(atom()) -> {ok, map()} | {error, term()}.
info(MobId) ->
    call_mob(MobId, info).

call_mob(MobId, Req) ->
    case uptimerl_registry:lookup_mob(MobId) of
        {ok, Pid} ->
            try gen_statem:call(Pid, Req, 5000)
            catch exit:_ -> {error, mob_reconstructing}
            end;
        error ->
            {error, no_such_mob}
    end.

callback_mode() ->
    [state_functions, state_enter].

init(Spec) ->
    Id = maps:get(id, Spec),
    Name = maps:get(name, Spec),
    Region = maps:get(region, Spec),
    Home = maps:get(home, Spec),
    {ok, Incarnation, Restarted} = uptimerl_registry:register_mob(Id, Name, Region, Home, self()),
    case Restarted of
        true -> ok = uptimerl_room:mob_enter_silent(Home, Id, Name);
        false -> ok = uptimerl_room:mob_enter(Home, Id, Name)
    end,
    ok = overheard(Home, case Restarted of true -> uptimerl_story:returned(Id, Incarnation); false -> none end),
    InitState =
        case maps:get(role, Spec) of
            dragon -> slumbering;
            patrol -> patrolling;
            hostile -> patrolling;
            _ -> idle
        end,
    Data = #{
        schema_vsn => 1,
        id => Id,
        name => Name,
        region => Region,
        room => Home,
        home => Home,
        patrol => maps:get(patrol, Spec, []),
        role => maps:get(role, Spec),
        resting_until => erlang:monotonic_time(millisecond) + case Restarted of true -> ?REST_MS; false -> 0 end,
        hostile => maps:get(hostile, Spec, false),
        hp => maps:get(max_hp, Spec),
        max_hp => maps:get(max_hp, Spec),
        attack => maps:get(attack, Spec),
        armor => maps:get(armor, Spec),
        loot => maps:get(loot, Spec, undefined),
        shop => maps:get(shop, Spec, []),
        greeting => maps:get(greeting, Spec),
        desc => maps:get(desc, Spec),
        incarnation => Incarnation,
        exposed => false,
        turn => 0
    },
    {ok, InitState, Data}.

idle(enter, _OldState, _Data) ->
    keep_state_and_data;
idle(EventType, EventContent, Data) ->
    handle_common(idle, EventType, EventContent, Data).

patrolling(enter, _OldState, _Data) ->
    keep_state_and_data;
patrolling(cast, tick, #{patrol := [_, _ | _] = Route, room := CurRoom, id := Id, name := Name} = Data) ->
    NextRoom = next_patrol_room(CurRoom, Route),
    %% Commit first: a room that is restarting rebuilds its mobs from the registry.
    ok = uptimerl_registry:update_mob_room(Id, NextRoom),
    ok = uptimerl_room:mob_leave(CurRoom, Id),
    ok = uptimerl_room:mob_enter(NextRoom, Id, Name),
    {keep_state, small_business(Data#{room := NextRoom})};
patrolling(EventType, EventContent, Data) ->
    handle_common(patrolling, EventType, EventContent, Data).

fighting(enter, _OldState, _Data) ->
    keep_state_and_data;
fighting(cast, tick, #{hp := Hp, max_hp := MaxHp} = Data) ->
    NewHp = min(MaxHp, Hp + 2),
    {keep_state, Data#{hp := NewHp}};
fighting(EventType, EventContent, Data) ->
    handle_common(fighting, EventType, EventContent, Data).

slumbering(enter, _OldState, _Data) ->
    keep_state_and_data;
slumbering({call, From}, {talk, PlayerName, QuestCtx}, Data) ->
    {Reply, NextData} = handle_talk(PlayerName, QuestCtx, Data),
    {next_state, roused, NextData, [{reply, From, Reply}]};
slumbering(EventType, EventContent, Data) ->
    handle_common(slumbering, EventType, EventContent, Data).

roused(enter, _OldState, _Data) ->
    keep_state_and_data;
roused(EventType, EventContent, Data) ->
    handle_common(roused, EventType, EventContent, Data).

breathing(enter, _OldState, #{room := Room} = _Data) ->
    ok = uptimerl_room:broadcast(Room,
        <<"Vaelith breathes in, and the whole room leans toward her. You have a moment. ('brace' or 'flee'!)">>),
    keep_state_and_data;
breathing(EventType, EventContent, Data) ->
    handle_common(breathing, EventType, EventContent, Data).

yielding(enter, _OldState, _Data) ->
    keep_state_and_data;
yielding(EventType, EventContent, Data) ->
    handle_common(yielding, EventType, EventContent, Data).

handle_common(StateName, {call, From}, info, Data) ->
    Info = #{
        id => maps:get(id, Data),
        name => maps:get(name, Data),
        state => StateName,
        room => maps:get(room, Data),
        hp => maps:get(hp, Data),
        max_hp => maps:get(max_hp, Data),
        incarnation => maps:get(incarnation, Data),
        desc => described(Data),
        schema_vsn => maps:get(schema_vsn, Data)
    },
    {keep_state, Data, [{reply, From, {ok, Info}}]};

handle_common(_StateName, {call, From}, {talk, PlayerName, QuestCtx}, Data) ->
    {Reply, NextData} = handle_talk(PlayerName, QuestCtx, Data),
    {keep_state, NextData, [{reply, From, Reply}]};

handle_common(_StateName, {call, From}, {ask, Topic}, #{id := Id} = Data) ->
    Reply = uptimerl_story:ask(Id, Topic),
    {keep_state, Data, [{reply, From, Reply}]};

handle_common(_StateName, {call, From}, {give, PlayerName, ItemId}, #{role := tinker, room := Room} = Data) ->
    case ItemId of
        resonant_coil ->
            Making = <<"Vex drops the Resonant Coil into a mold and hits it twice. The humming stops. A few streets away, a barkeep sits down.">>,
            ok = uptimerl_room:broadcast_except(Room, PlayerName, Making),
            Msg = <<Making/binary, " 'One Harmonic Key, ", PlayerName/binary, ",' says Vex. It's stamped OFF. 'That's the maker,' he says. You ask who the maker is. 'Me.' "
                    "He turns it over, and back. 'Take it to Vaelith in the Furnace Crown. She collects them.'">>,
            {keep_state, Data, [{reply, From, {ok, Msg, #{grant_item => harmonic_key, quest_complete => tavern}}}]};
        _ ->
            {keep_state, Data, [{reply, From, {error, not_interested}}]}
    end;

handle_common(_StateName, {call, From}, {give, PlayerName, ItemId}, #{role := dragon, room := Room, incarnation := Inc} = Data) ->
    case ItemId of
        harmonic_key ->
            ok = uptimerl_room:broadcast_except(Room, PlayerName, iolist_to_binary(io_lib:format(
                "Vaelith (incarnation #~p) takes the Harmonic Key from ~s and drops it in a drawer. It lands on a great many other keys.",
                [Inc, PlayerName]
            ))),
            ok = uptimerl_chronicle:record_event(<<PlayerName/binary, " had the off switch and gave it to Vaelith.">>),
            Msg = <<"Vaelith takes the key and drops it in a drawer, where it lands on a great many others. 'That was the off switch, ", PlayerName/binary, ",' says Vaelith. 'For everything. Vex never asked, and Mara would have used it. "
                    "You carried it all the way down here and gave it up. That's the whole job. The town is still on because people keep doing that.' "
                    "She hands you the Signet of Uptime. 'Keeper of the Loom. There's no pay.'">>,
            {next_state, yielding, Data, [{reply, From, {ok, Msg, #{
                grant_item => signet_of_uptime,
                quest_complete => crown,
                grant_title => uptimerl_story:title(keeper)
            }}}]};
        _ ->
            {keep_state, Data, [{reply, From, {error, not_interested}}]}
    end;

handle_common(_StateName, {call, From}, {give, _PlayerName, _ItemId}, Data) ->
    {keep_state, Data, [{reply, From, {error, not_interested}}]};

handle_common(_StateName, {call, From}, shop_list, #{shop := []} = Data) ->
    {keep_state, Data, [{reply, From, {error, not_a_merchant}}]};
handle_common(_StateName, {call, From}, shop_list, #{shop := ShopItems} = Data) ->
    Listing = [
        begin
            {ok, #{name := Name, value := Base, desc := Desc}} = uptimerl_world_data:item_spec(ItemId),
            #{id => ItemId, name => Name, price => uptimerl_law:call(law_economy, buy_price, [Base]), desc => Desc}
        end
        || ItemId <- ShopItems
    ],
    {keep_state, Data, [{reply, From, {ok, Listing}}]};

handle_common(_StateName, {call, From}, {buy, _Query}, #{shop := []} = Data) ->
    {keep_state, Data, [{reply, From, {error, not_a_merchant}}]};
handle_common(_StateName, {call, From}, {buy, Query}, #{shop := ShopItems} = Data) ->
    case uptimerl_world_data:find_item_id(Query) of
        {ok, ItemId} ->
            case lists:member(ItemId, ShopItems) of
                true ->
                    {ok, #{value := Base}} = uptimerl_world_data:item_spec(ItemId),
                    Price = uptimerl_law:call(law_economy, buy_price, [Base]),
                    {keep_state, Data, [{reply, From, {ok, ItemId, Price}}]};
                false ->
                    {keep_state, Data, [{reply, From, {error, not_sold_here}}]}
            end;
        error ->
            {keep_state, Data, [{reply, From, {error, unknown_item}}]}
    end;

handle_common(StateName, {call, From}, {attack, PlayerName, AttackPower, PlayerArmor, Opts}, Data) ->
    case resting(Data) of
        true -> {keep_state, Data, [{reply, From, {error, resting}}]};
        false -> handle_attack(StateName, From, PlayerName, AttackPower, PlayerArmor, Opts, Data)
    end;

handle_common(_StateName, {call, From}, {poke, PlayerName}, #{role := golem, room := Room} = Data) ->
    case resting(Data) of
        true ->
            {keep_state, Data, [{reply, From, {ok, <<"The Paradox Golem is still being put together. It waves with the arm it has. Give it a moment.">>}}]};
        false ->
            poke_golem(From, PlayerName, Room)
    end;

handle_common(_StateName, {call, From}, {poke, _PlayerName}, #{name := Name} = Data) ->
    {keep_state, Data, [{reply, From, {ok, <<Name/binary, " looks at your finger, and then at you.">>}}]};

handle_common(_StateName, {call, From}, {switch_off, PlayerName}, #{role := dragon} = Data) ->
    case resting(Data) of
        true -> {keep_state, Data, [{reply, From, {error, resting}}]};
        false -> {stop_and_reply, {switched_off_by, PlayerName}, [{reply, From, ok}], Data}
    end;
handle_common(_StateName, {call, From}, {switch_off, _PlayerName}, Data) ->
    {keep_state, Data, [{reply, From, {error, no_switch}}]};

handle_common(_StateName, cast, deliberate_crash, #{name := Name, room := Room}) ->
    ok = uptimerl_room:broadcast(Room, <<Name/binary, " shudders with an injected fault!">>),
    trigger_paradox();

handle_common(_StateName, cast, tick, Data) ->
    {keep_state, small_business(Data)};

handle_common(_StateName, info, {law_upgraded, Mod, NewVsn, Profile}, Data) ->
    ok = overheard(maps:get(room, Data), uptimerl_story:law_changed(maps:get(id, Data), Mod, NewVsn, Profile)),
    {keep_state, Data};

handle_common(_StateName, _EventType, _EventContent, Data) ->
    {keep_state, Data}.

terminate(normal, _StateName, #{id := Id, room := Room}) ->
    ok = uptimerl_room:mob_leave(Room, Id),
    ok;
terminate(shutdown, _StateName, #{id := Id, room := Room}) ->
    ok = uptimerl_room:mob_leave(Room, Id),
    ok;
terminate(_AbnormalReason, _StateName, #{id := Id, room := Room}) ->
    ok = uptimerl_room:mob_leave_silent(Room, Id),
    ok.

code_change({down, _Vsn}, StateName, #{schema_vsn := 2} = Data, _Extra) ->
    {ok, StateName, maps:remove(mood_tag, Data#{schema_vsn := 1})};
code_change(_OldVsn, StateName, #{schema_vsn := 1} = Data, v2) ->
    {ok, StateName, Data#{schema_vsn := 2, mood_tag => steady}};
code_change(_OldVsn, StateName, Data, _Extra) ->
    {ok, StateName, Data}.

%% What talking does is decided here. What is said is in uptimerl_story.
handle_talk(PlayerName, QuestCtx, #{id := Id, incarnation := Inc} = Data0) ->
    Defaults = #{tavern => not_started, seam => not_started, crown => not_started, witnessed_seam => false,
                 deeds => [], title => <<>>, has_key => false, has_coil => false},
    Facts = (maps:merge(Defaults, QuestCtx))#{player => PlayerName, visits => 1, incarnation => Inc},
    {Visits, Data} = met(PlayerName, uptimerl_story:situation(Id, Facts), Data0),
    Said = uptimerl_story:talk(Id, Facts#{visits := Visits}),
    {{ok, Said, talk_rewards(maps:get(role, Data), Facts)}, Data}.

talk_rewards(archivist, #{seam := completed}) -> #{};
talk_rewards(archivist, #{witnessed_seam := true}) -> #{grant_item => uptime_scroll, quest_complete => seam};
talk_rewards(archivist, _) -> #{quest_start => seam};
talk_rewards(merchant, #{tavern := not_started}) -> #{quest_start => tavern};
talk_rewards(dragon, #{crown := not_started}) -> #{quest_start => crown};
talk_rewards(_, _) -> #{}.

%% How often this player has talked to this process about the same thing. A world
%% that never stops meets a great many names, so a long list starts afresh.
met(PlayerName, Situation, Data) ->
    Met0 = maps:get(met, Data, #{}),
    Met = case map_size(Met0) >= ?REMEMBERED andalso not is_map_key(PlayerName, Met0) of true -> #{}; false -> Met0 end,
    Before = maps:get(PlayerName, Met, #{}),
    Visits = maps:get(Situation, Before, 0) + 1,
    {Visits, Data#{met => Met#{PlayerName => Before#{Situation => Visits}}}}.

handle_attack(StateName, From, PlayerName, AttackPower, PlayerArmor, Opts, Data) ->
    #{
        name := Name,
        room := Room,
        hp := Hp,
        attack := MobAtk,
        armor := MobArmor,
        role := Role,
        loot := Loot,
        turn := Turn0,
        exposed := WasExposed,
        incarnation := Inc
    } = Data,
    Turn = Turn0 + 1,
    IsFeint = maps:get(feint, Opts, false),
    IsBraced = maps:get(braced, Opts, false),
    BonusAtk = case WasExposed of true -> 4; false -> 0 end,
    Roll0 = (erlang:unique_integer([positive]) rem 20) + 1,
    Roll = case IsFeint of true -> max(1, Roll0); false -> Roll0 end,
    {Outcome, Dmg0} = uptimerl_law:call(law_combat, resolve_strike, [AttackPower + BonusAtk, MobArmor, Roll, Turn]),
    Dmg = case IsFeint of true -> max(1, Dmg0 - 1); false -> Dmg0 end,
    NewHp = max(0, Hp - Dmg),
    case NewHp of
        0 ->
            LootMsg =
                case Loot of
                    undefined -> <<>>;
                    LootId ->
                        ok = uptimerl_room:add_item(Room, LootId),
                        {ok, #{name := LName}} = uptimerl_world_data:item_spec(LootId),
                        <<" Drops: ", LName/binary, ".">>
                end,
            Msg = iolist_to_binary(io_lib:format(
                "You land a decisive ~p (~p dmg) on ~s!~s~s [law_combat v~p]",
                [Outcome, Dmg, Name, spaced(uptimerl_story:last_words(maps:get(id, Data))), LootMsg, law_combat:vsn()]
            )),
            ok = uptimerl_room:broadcast(Room, <<PlayerName/binary, " defeats ", Name/binary, "!">>),
            Extra =
                case Role of
                    dragon ->
                        ok = uptimerl_chronicle:record_event(<<PlayerName/binary, " beat Vaelith (incarnation #", (integer_to_binary(Inc))/binary, "). She was back almost at once.">>),
                        #{quest_complete => crown, grant_title => uptimerl_story:title(keeper), grant_item => signet_of_uptime};
                    _ ->
                        #{}
                end,
            gen_statem:reply(From, {ok, #{
                message => Msg,
                mob_hp => 0,
                player_dmg => 0,
                defeated => true,
                rewards => Extra
            }}),
            %% Exit abnormally so the supervisor visibly reconstructs the mob!
            {stop, {defeated_by, PlayerName}, Data#{hp := 0}};
        _ ->
            {RawRetDmg, RetKind} =
                case {Role, StateName} of
                    {dragon, breathing} ->
                        {uptimerl_law:call(law_combat, dragon_breath_damage, [PlayerArmor]), <<"breathes out: fire,">>};
                    _ ->
                        RetRoll = (erlang:unique_integer([positive]) rem 20) + 1,
                        {_ROut, RDmg} = uptimerl_law:call(law_combat, resolve_strike, [MobAtk, PlayerArmor, RetRoll, Turn]),
                        {RDmg, <<"counters">>}
                end,
            RetaliationDmg =
                case IsBraced of
                    true -> max(1, RawRetDmg div 2);
                    false -> RawRetDmg
                end,
            BraceNote =
                case IsBraced of
                    true -> <<" (braced: halved!)">>;
                    false -> <<>>
                end,
            FeintNote =
                case IsFeint of
                    true -> <<" Target exposed (+4 next attack)!">>;
                    false -> <<>>
                end,
            Msg = iolist_to_binary(io_lib:format(
                "You ~s ~s (~p, ~p dmg; ~p/~p HP left).~s ~s ~s for ~p dmg!~s~s [law_combat v~p]",
                [
                    case IsFeint of true -> "feint against"; false -> "strike" end,
                    Name, Outcome, Dmg, NewHp, maps:get(max_hp, Data),
                    FeintNote, Name, RetKind, RetaliationDmg, BraceNote, spaced(heckle(Role, Turn)), law_combat:vsn()
                ]
            )),
            Reply = {ok, #{
                message => Msg,
                mob_hp => NewHp,
                player_dmg => RetaliationDmg,
                defeated => false,
                rewards => #{}
            }},
            NextState =
                case {Role, StateName} of
                    {dragon, breathing} -> roused;
                    {dragon, _} when (Turn rem 2) =:= 1 -> breathing;
                    {dragon, _} -> roused;
                    _ -> fighting
                end,
            {next_state, NextState, Data#{hp := NewHp, turn := Turn, exposed := IsFeint}, [{reply, From, Reply}]}
    end.

next_patrol_room(Cur, Route) ->
    case lists:dropwhile(fun(R) -> R =/= Cur end, Route) of
        [Cur, Next | _] -> Next;
        _ -> hd(Route)
    end.

%% Every other exchange, or it stops being funny.
heckle(hostile, Turn) when Turn rem 2 =:= 1 -> uptimerl_story:heckle(Turn div 2);
heckle(_, _) -> none.

spaced(none) -> <<>>;
spaced(Line) -> <<" ", Line/binary>>.

overheard(_Room, none) -> ok;
overheard(Room, Line) -> uptimerl_room:broadcast(Room, Line).

small_business(#{id := Id, room := Room} = Data) ->
    Ticks = maps:get(ticks, Data, 0) + 1,
    case Ticks rem ?BUSINESS_TICKS of
        0 -> ok = overheard(Room, uptimerl_story:idle(Id, Ticks div ?BUSINESS_TICKS));
        _ -> ok
    end,
    Data#{ticks => Ticks}.

%% Read from the world data each time, so a live upgrade reaches everyone at once.
described(#{id := Id, desc := Desc}) ->
    case uptimerl_world_data:mob_spec(Id) of
        {ok, #{desc := Current}} -> Current;
        error -> Desc
    end.

%% Players restart a mob by defeating or poking it. Without a rest in between,
%% one player could use up the region's restart budget, then the world's, and
%% disconnect everyone.
resting(Data) ->
    erlang:monotonic_time(millisecond) < maps:get(resting_until, Data, 0).

-spec poke_golem(gen_statem:from(), binary(), atom()) -> no_return().
poke_golem(From, PlayerName, Room) ->
    Trying = <<" the Paradox Golem. 'FINALLY,' it says. 'ONE DIVIDED BY ZERO. EASY. IT IS'">>,
    ok = uptimerl_room:broadcast_except(Room, PlayerName, <<PlayerName/binary, " pokes", Trying/binary>>),
    gen_statem:reply(From, {ok, <<"You poke", Trying/binary>>}),
    %% Deliberate genuine BEAM arithmetic exception so the Foundry supervisor reconstructs it!
    trigger_paradox().

-spec trigger_paradox() -> no_return().
trigger_paradox() ->
    erlang:error(badarith).
