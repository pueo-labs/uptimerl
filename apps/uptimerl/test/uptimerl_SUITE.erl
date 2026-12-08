-module(uptimerl_SUITE).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-export([
    all/0,
    init_per_suite/1,
    end_per_suite/1,
    init_per_testcase/2,
    end_per_testcase/2
]).

-export([
    t_loopback_bind_and_chat/1,
    t_quit_is_not_restarted/1,
    t_supervised_crash_and_counter/1,
    t_live_law_upgrades_and_lingering_refusal/1,
    t_stateful_code_change_keeps_sessions/1,
    t_agent_plays_full_quests_over_telnet/1,
    t_dets_persistence_honest_uptime/1,
    t_room_crash_reattaches_occupants/1,
    t_parapet_drop_and_live_combat/1,
    t_max_sessions_enforced/1,
    t_dynamic_room_spawn_and_loom_sanctum/1,
    t_social_tell_follow_and_player_give/1,
    t_crafting_compare_deeds_and_keeper_attune/1,
    t_lore_fixtures_hint_and_hall/1,
    t_tactical_combat_and_dragon_breath/1,
    t_replenish_and_chaos_resilience/1,
    t_pq_tls_13_x25519mlkem768_session/1,
    t_hud_brief_notes_library_and_events/1
]).

all() ->
    [
        t_loopback_bind_and_chat,
        t_quit_is_not_restarted,
        t_supervised_crash_and_counter,
        t_live_law_upgrades_and_lingering_refusal,
        t_stateful_code_change_keeps_sessions,
        t_agent_plays_full_quests_over_telnet,
        t_dets_persistence_honest_uptime,
        t_room_crash_reattaches_occupants,
        t_parapet_drop_and_live_combat,
        t_max_sessions_enforced,
        t_dynamic_room_spawn_and_loom_sanctum,
        t_social_tell_follow_and_player_give,
        t_crafting_compare_deeds_and_keeper_attune,
        t_lore_fixtures_hint_and_hall,
        t_tactical_combat_and_dragon_breath,
        t_replenish_and_chaos_resilience,
        t_pq_tls_13_x25519mlkem768_session,
        t_hud_brief_notes_library_and_events
    ].

init_per_suite(Config) ->
    Config.

end_per_suite(_Config) ->
    ok.

init_per_testcase(t_dets_persistence_honest_uptime, Config) ->
    _ = application:stop(uptimerl),
    Config;
init_per_testcase(t_pq_tls_13_x25519mlkem768_session, Config) ->
    _ = application:stop(uptimerl),
    Config;
init_per_testcase(_TC, Config) ->
    _ = application:stop(uptimerl),
    _ = application:load(uptimerl),
    application:set_env(uptimerl, listen_ip, {127, 0, 0, 1}),
    application:set_env(uptimerl, listen_port, 0),
    application:set_env(uptimerl, transport, tcp),
    application:set_env(uptimerl, tick_ms, 60000),
    application:set_env(uptimerl, persist_dir, undefined),
    {ok, _} = application:ensure_all_started(uptimerl),
    {ok, {{127, 0, 0, 1}, Port}} = uptimerl:listen_addr(),
    [{port, Port} | Config].

end_per_testcase(_TC, _Config) ->
    _ = application:stop(uptimerl),
    application:set_env(uptimerl, max_sessions, 128),
    application:set_env(uptimerl, transport, tcp),
    %% Restore base law modules from disk if shifted during test
    lists:foreach(
        fun(Mod) ->
            _ = code:soft_purge(Mod),
            _ = code:load_file(Mod)
        end,
        [law_gravity, law_economy, law_combat, law_speech]
    ),
    ok.

%% Wave 2: loopback bind, RFC 854/1073 NAWS, two-client chat, themes, ergonomics
t_loopback_bind_and_chat(Config) ->
    Port = proplists:get_value(port, Config),
    {ok, {Ip, BoundPort}} = uptimerl:listen_addr(),
    ?assertEqual({127, 0, 0, 1}, Ip),
    ?assertEqual(Port, BoundPort),

    {ok, S1} = connect_and_login(Port, <<"Alice">>),
    {ok, S2} = connect_and_login(Port, <<"Bob">>),

    %% Send RFC 1073 NAWS resize (100x30) + IAC NOP noise from Alice
    ok = gen_tcp:send(S1, <<255, 250, 31, 0, 100, 0, 30, 255, 240, 255, 241, "status\r\n">>),
    StatusOut = recv_until(S1, <<"Terminal: 100x30">>, 3000),
    ?assertNotEqual(nomatch, binary:match(StatusOut, <<"Terminal: 100x30">>)),

    %% Alice speaks, Bob hears
    ok = send_cmd(S1, <<"say hello from 1993">>),
    BobHeard = recv_until(S2, <<"hello from 1993">>, 3000),
    ?assertNotEqual(nomatch, binary:match(BobHeard, <<"Alice says: \"hello from 1993\"">>)),

    %% Theme switching: green uses green SGR, plain has zero ANSI
    ok = send_cmd(S1, <<"theme green">>),
    GreenOut = recv_until(S1, <<"green phosphor">>, 3000),
    ?assertNotEqual(nomatch, binary:match(GreenOut, <<"\e[">>)),
    ok = send_cmd(S1, <<"theme plain">>),
    _ = recv_until(S1, <<"zero ANSI">>, 3000),
    ok = send_cmd(S1, <<"who">>),
    WhoOut = recv_until(S1, <<"Bob">>, 3000),
    ?assertEqual(nomatch, binary:match(WhoOut, <<27>>)),

    %% Typo suggestion
    ok = send_cmd(S1, <<"exmine monolith">>),
    TypoOut = recv_until(S1, <<"Did you mean">>, 3000),
    ?assertNotEqual(nomatch, binary:match(TypoOut, <<"examine">>)),

    %% Noticeboard post and read
    ok = send_cmd(S1, <<"post First Run | The Loom holds">>),
    _ = recv_until(S1, <<"Posted notice #2">>, 3000),
    ok = send_cmd(S2, <<"read 2">>),
    BoardOut = recv_until(S2, <<"The Loom holds">>, 3000),
    ?assertNotEqual(nomatch, binary:match(BoardOut, <<"First Run">>)),

    ok = quit_client(S1),
    ok = quit_client(S2).

%% Wave 2: quit exits normal and session is NEVER restarted
t_quit_is_not_restarted(Config) ->
    Port = proplists:get_value(port, Config),
    {ok, Sock} = connect_and_login(Port, <<"Leaver">>),

    [#{name := <<"Leaver">>, pid := SessPid}] = uptimerl_registry:who(),
    MRef = erlang:monitor(process, SessPid),

    ok = send_cmd(Sock, <<"quit">>),
    _ = recv_until(Sock, <<"Goodbye">>, 3000),

    receive
        {'DOWN', MRef, process, SessPid, Reason} ->
            ?assertEqual(normal, Reason)
    after 3000 ->
        ct:fail("session did not terminate on quit")
    end,

    timer:sleep(150),
    ?assertEqual([], supervisor:which_children(uptimerl_session_sup)),
    ?assertEqual([], uptimerl_registry:who()),
    _ = gen_tcp:close(Sock).

%% Wave 3: kill a mob 3 times; each restart announced, region survives, counter reads 3
t_supervised_crash_and_counter(Config) ->
    Port = proplists:get_value(port, Config),
    {ok, Sock} = connect_and_login(Port, <<"Watcher">>),

    %% Walk to tinker_workshop (south -> clockwork_alley, west -> tinker_workshop)
    ok = send_cmd(Sock, <<"s; w">>),
    _ = recv_until(Sock, <<"Tinker's Workshop">>, 3000),

    %% Check map and loom (Process Sight)
    ok = send_cmd(Sock, <<"map">>),
    MapOut = recv_until(Sock, <<"[YOU]">>, 3000),
    ?assertNotEqual(nomatch, binary:match(MapOut, <<"tinker_workshop">>)),

    ok = send_cmd(Sock, <<"loom">>),
    LoomOut = recv_until(Sock, <<"paradox_golem">>, 3000),
    ?assertNotEqual(nomatch, binary:match(LoomOut, <<"PROCESS SIGHT">>)),

    #{restarts := StartRestarts} = uptimerl_chronicle:stats(),
    ?assertEqual(0, StartRestarts),

    %% Crash #1 via in-world 'poke golem'
    {ok, Pid1} = uptimerl_registry:lookup_mob(paradox_golem),
    ok = send_cmd(Sock, <<"poke golem">>),
    Ann1 = recv_until(Sock, <<"incarnation #2">>, 3000),
    ?assertNotEqual(nomatch, binary:match(Ann1, <<"reconstructed by the Loom">>)),
    Pid2 = wait_new_mob_pid(paradox_golem, Pid1, 20),
    ?assertNotEqual(Pid1, Pid2),

    %% Crash #2 via sysop uptimerl:poke_crash/1
    ok = uptimerl:poke_crash(paradox_golem),
    Ann2 = recv_until(Sock, <<"incarnation #3">>, 3000),
    ?assertNotEqual(nomatch, binary:match(Ann2, <<"restarts: 2">>)),
    Pid3 = wait_new_mob_pid(paradox_golem, Pid2, 20),
    ?assertNotEqual(Pid2, Pid3),

    %% Crash #3 via direct exit(Pid, crash)
    exit(Pid3, crash),
    Ann3 = recv_until(Sock, <<"incarnation #4">>, 3000),
    ?assertNotEqual(nomatch, binary:match(Ann3, <<"restarts: 3">>)),
    Pid4 = wait_new_mob_pid(paradox_golem, Pid3, 20),
    ?assert(is_process_alive(Pid4)),

    %% Verify chronicle counters and region survival
    #{restarts := FinalRestarts, region_restarts := RegCounts} = uptimerl_chronicle:stats(),
    ?assertEqual(3, FinalRestarts),
    ?assertEqual(3, maps:get(foundry, RegCounts)),
    ?assertEqual(0, maps:get(switchyard, RegCounts)),
    ?assert(is_process_alive(whereis(uptimerl_region_sup_foundry))),

    ok = quit_client(Sock).

%% Wave 4: 3 consecutive live upgrades + lingering process refusal instead of kill
t_live_law_upgrades_and_lingering_refusal(Config) ->
    Port = proplists:get_value(port, Config),
    {ok, Sock} = connect_and_login(Port, <<"Physicist">>),

    %% 3 consecutive live upgrades of law_gravity with player connected
    {ok, #{from := 1, to := 2, profile := low_g}} = uptimerl:shift_law(law_gravity, low_g),
    Ann1 = recv_until(Sock, <<"version 2 (low_g)">>, 3000),
    ?assertNotEqual(nomatch, binary:match(Ann1, <<"lighter">>)),

    ok = send_cmd(Sock, <<"weigh blade">>),
    LowW = recv_until(Sock, <<"law_gravity v2 low_g">>, 3000),
    ?assertNotEqual(nomatch, binary:match(LowW, <<"apparent weight 2 stones">>)),

    {ok, #{from := 2, to := 3, profile := heavy_g}} = uptimerl:shift_law(law_gravity, heavy_g),
    Ann2 = recv_until(Sock, <<"version 3 (heavy_g)">>, 3000),
    ?assertNotEqual(nomatch, binary:match(Ann2, <<"version 3">>)),

    ok = send_cmd(Sock, <<"weigh blade">>),
    HeavyW = recv_until(Sock, <<"law_gravity v3 heavy_g">>, 3000),
    ?assertNotEqual(nomatch, binary:match(HeavyW, <<"apparent weight 10 stones">>)),

    {ok, #{from := 3, to := 4, profile := normal}} = uptimerl:shift_law(law_gravity, normal),
    _ = recv_until(Sock, <<"version 4 (normal)">>, 3000),
    ?assertEqual(4, law_gravity:vsn()),

    #{law_upgrades := Upgrades} = uptimerl_chronicle:stats(),
    ?assertEqual(3, Upgrades),

    %% Plant a lingering process in old code of a test law module and prove upgrade REFUSES
    Mod = law_test_linger,
    compile_and_load_linger_mod(Mod, 1),
    Self = self(),
    LingerPid = spawn(fun() ->
        Self ! linger_ready,
        Mod:hold()
    end),
    receive linger_ready -> ok after 2000 -> ct:fail("linger proc did not start") end,

    %% Load v2 directly so v1 becomes OLD code while LingerPid stays in v1
    compile_and_load_linger_mod(Mod, 2),
    ?assertEqual(2, Mod:vsn()),
    ?assert(is_process_alive(LingerPid)),

    %% Now ask uptimerl:upgrade_law/1 to upgrade again: MUST REFUSE and NOT kill LingerPid!
    {error, {lingering_processes, Pids}} = uptimerl:upgrade_law(Mod),
    ?assert(lists:member(LingerPid, Pids)),
    ?assert(is_process_alive(LingerPid)),

    %% Clean up planted linger process
    LingerPid ! stop,
    timer:sleep(50),
    ?assertNot(is_process_alive(LingerPid)),
    true = code:soft_purge(Mod),
    _ = code:delete(Mod),
    _ = code:soft_purge(Mod),

    ok = quit_client(Sock).

%% Wave 5: live stateful code_change/3 on rooms with connected telnet sessions surviving
t_stateful_code_change_keeps_sessions(Config) ->
    Port = proplists:get_value(port, Config),
    {ok, S1} = connect_and_login(Port, <<"MigratorA">>),
    {ok, S2} = connect_and_login(Port, <<"MigratorB">>),

    {ok, GatePid} = uptimerl_registry:lookup_room(switchyard_gate),
    {ok, #{schema_vsn := 1}} = uptimerl_room:info(switchyard_gate),

    %% Live OTP suspend -> code_change (v1 -> v2) -> resume while sessions stay connected!
    ok = sys:suspend(GatePid),
    ok = sys:change_code(GatePid, uptimerl_room, "0.1.0", v2),
    ok = sys:resume(GatePid),

    {ok, #{schema_vsn := 2, ambience := <<"steady phosphor hum">>}} = uptimerl_room:info(switchyard_gate),

    %% Connected sessions survived without dropping and see v2 room state
    ok = send_cmd(S1, <<"where">>),
    WhereOut = recv_until(S1, <<"room schema v2">>, 3000),
    ?assertNotEqual(nomatch, binary:match(WhereOut, <<"room schema v2">>)),

    ok = send_cmd(S1, <<"say still connected after code_change">>),
    Heard = recv_until(S2, <<"still connected after code_change">>, 3000),
    ?assertNotEqual(nomatch, binary:match(Heard, <<"MigratorA">>)),

    %% Downgrade back to v1 cleanly
    ok = sys:suspend(GatePid),
    ok = sys:change_code(GatePid, uptimerl_room, {down, "0.1.0"}, v1),
    ok = sys:resume(GatePid),
    {ok, #{schema_vsn := 1}} = uptimerl_room:info(switchyard_gate),

    ok = quit_client(S1),
    ok = quit_client(S2).

%% Wave 5: scripted plain-text agent completes Tavern Quest, Witness the Seam, and Furnace Crown
t_agent_plays_full_quests_over_telnet(Config) ->
    Port = proplists:get_value(port, Config),
    {ok, Sock} = connect_and_login(Port, <<"AgentZero">>),

    %% Switch to plain compact mode and read help agents
    ok = send_cmd(Sock, <<"theme plain; mode compact; help agents">>),
    HelpOut = recv_until(Sock, <<"AGENTS GUIDE">>, 3000),
    ?assertNotEqual(nomatch, binary:match(HelpOut, <<"Tavern Quest">>)),
    ?assertEqual(nomatch, binary:match(HelpOut, <<27>>)),

    %% Quest 1: Tavern Quest -> buy lantern, light it, fetch Resonant Coil from dark Sunken Cistern
    ok = send_cmd(Sock, <<"w; talk mara; buy lantern; light lantern">>),
    _ = recv_until(Sock, <<"light the brass lantern">>, 3000),

    ok = send_cmd(Sock, <<"e; s; d">>),
    CisternOut = recv_until(Sock, <<"resonant coil">>, 3000),
    ?assertNotEqual(nomatch, binary:match(CisternOut, <<"Sunken Cistern">>)),

    ok = send_cmd(Sock, <<"get coil; u; w; give coil vex">>),
    KeyOut = recv_until(Sock, <<"Quest completed: tavern">>, 3000),
    ?assertNotEqual(nomatch, binary:match(KeyOut, <<"harmonic key">>)),

    %% Quest 2: Witness the Seam -> talk to Wren, poke golem in workshop, report to Wren
    ok = send_cmd(Sock, <<"e; n; e; talk wren">>),
    _ = recv_until(Sock, <<"Quest started: seam">>, 3000),

    ok = send_cmd(Sock, <<"w; s; w; poke golem">>),
    _ = recv_until(Sock, <<"reconstructed by the Loom">>, 3000),

    ok = send_cmd(Sock, <<"e; n; e; talk wren">>),
    ScrollOut = recv_until(Sock, <<"Quest completed: seam">>, 3000),
    ?assertNotEqual(nomatch, binary:match(ScrollOut, <<"uptime scroll">>)),

    %% Quest 3: Furnace Crown -> descend to Vaelith and appease with Harmonic Key
    ok = send_cmd(Sock, <<"w; s; e; s; d; s; s">>),
    _ = recv_until(Sock, <<"Furnace Crown">>, 3000),

    ok = send_cmd(Sock, <<"give key vaelith">>),
    CrownOut = recv_until(Sock, <<"Title earned: Keeper of the Loom">>, 3000),
    ?assertNotEqual(nomatch, binary:match(CrownOut, <<"signet of uptime">>)),

    %% Verify all 3 quests completed and exit cleanly
    ok = send_cmd(Sock, <<"quests">>),
    QOut = recv_until(Sock, <<"Vaelith):           completed">>, 3000),
    ?assertNotEqual(nomatch, binary:match(QOut, <<"Tavern Quest): completed">>)),
    ?assertNotEqual(nomatch, binary:match(QOut, <<"Archivist Wren):     completed">>)),
    ?assertNotEqual(nomatch, binary:match(QOut, <<"Vaelith):           completed">>)),

    ok = quit_client(Sock).

%% Wave 5: optional DETS persistence keeps noticeboard across restart while uptime resets honestly
t_dets_persistence_honest_uptime(Config) ->
    PrivDir = proplists:get_value(priv_dir, Config),
    PersistDir = filename:join(PrivDir, "persist_data"),
    _ = application:load(uptimerl),
    application:set_env(uptimerl, listen_ip, {127, 0, 0, 1}),
    application:set_env(uptimerl, listen_port, 0),
    application:set_env(uptimerl, tick_ms, 60000),
    application:set_env(uptimerl, persist_dir, PersistDir),

    {ok, _} = application:ensure_all_started(uptimerl),
    {ok, PostId} = uptimerl_chronicle:post_board(<<"Archivist">>, <<"Persist Test">>, <<"Still here after host reboot">>),
    timer:sleep(120),
    #{uptime_ms := Up1} = uptimerl_chronicle:stats(),
    ?assert(Up1 >= 100),

    ok = application:stop(uptimerl),
    {ok, _} = application:ensure_all_started(uptimerl),

    {ok, #{title := <<"Persist Test">>, body := <<"Still here after host reboot">>}} =
        uptimerl_chronicle:read_board(PostId),
    #{uptime_ms := Up2} = uptimerl_chronicle:stats(),
    ?assert(Up2 < Up1),
    ok = application:stop(uptimerl).

%% Bug-hunt regression: killing a room process re-attaches live players and mobs seamlessly
t_room_crash_reattaches_occupants(Config) ->
    Port = proplists:get_value(port, Config),
    {ok, S1} = connect_and_login(Port, <<"OccupantA">>),
    {ok, S2} = connect_and_login(Port, <<"OccupantB">>),

    %% Both walk into hearth_tavern (where Barkeep Mara lives)
    ok = send_cmd(S1, <<"w">>),
    _ = recv_until(S1, <<"Hearth and Relay Tavern">>, 3000),
    ok = send_cmd(S2, <<"w">>),
    _ = recv_until(S2, <<"Hearth and Relay Tavern">>, 3000),

    %% Kill hearth_tavern room process underneath live players and Mara!
    {ok, RoomPid1} = uptimerl_registry:lookup_room(hearth_tavern),
    exit(RoomPid1, crash),

    Ann = recv_until(S1, <<"reconstructed by the Loom">>, 3000),
    ?assertNotEqual(nomatch, binary:match(Ann, <<"hearth_tavern">>)),
    RoomPid2 = wait_new_room_pid(hearth_tavern, RoomPid1, 20),
    ?assertNotEqual(RoomPid1, RoomPid2),

    %% Players and Mara are still seamlessly attached to the restarted room!
    ok = send_cmd(S1, <<"look">>),
    LookOut = recv_until(S1, <<"Barkeep Mara">>, 3000),
    ?assertNotEqual(nomatch, binary:match(LookOut, <<"OccupantB">>)),

    ok = send_cmd(S1, <<"say room restarted and we are still here">>),
    Heard = recv_until(S2, <<"room restarted and we are still here">>, 3000),
    ?assertNotEqual(nomatch, binary:match(Heard, <<"OccupantA">>)),

    ok = quit_client(S1),
    ok = quit_client(S2).

%% Gameplay & laws: parapet drop under live gravity + live combat under law_combat
t_parapet_drop_and_live_combat(Config) ->
    Port = proplists:get_value(port, Config),
    {ok, SGround} = connect_and_login(Port, <<"Spotter">>),
    {ok, STower} = connect_and_login(Port, <<"Dropper">>),

    %% Dropper climbs to relay_tower, grabs rations, shifts gravity to heavy_g, drops over parapet
    ok = send_cmd(STower, <<"u; get rations">>),
    _ = recv_until(STower, <<"copper rations">>, 3000),

    {ok, #{to := 2, profile := heavy_g}} = uptimerl:shift_law(law_gravity, heavy_g),
    _ = recv_until(STower, <<"version 2 (heavy_g)">>, 3000),

    ok = send_cmd(STower, <<"drop rations parapet">>),
    Landed = recv_until(SGround, <<"plummets from the Relay Tower">>, 3000),
    ?assertNotEqual(nomatch, binary:match(Landed, <<"impact 24 under gravity v2">>)),

    %% Live weather & exits QoL commands
    ok = send_cmd(SGround, <<"weather; exits">>),
    WxOut = recv_until(SGround, <<"Exits:">>, 3000),
    ?assertNotEqual(nomatch, binary:match(WxOut, <<"Time phase:">>)),

    %% Live combat: gear up with dagger, shift law_combat to brutal, strike Cinder Wisp
    ok = send_cmd(SGround, <<"get dagger; equip dagger; s; e; s; d">>),
    _ = recv_until(SGround, <<"Obsidian Span">>, 3000),

    {ok, #{to := 2, profile := brutal}} = uptimerl:shift_law(law_combat, brutal),
    _ = recv_until(SGround, <<"version 2 (brutal)">>, 3000),

    ok = send_cmd(SGround, <<"attack wisp">>),
    FightOut = recv_until(SGround, <<"law_combat v2">>, 3000),
    ?assertNotEqual(nomatch, binary:match(FightOut, <<"Cinder Wisp">>)),

    ok = quit_client(SGround),
    ok = quit_client(STower).

%% Security: max_sessions cap refuses excess connections cleanly
t_max_sessions_enforced(Config) ->
    Port = proplists:get_value(port, Config),
    application:set_env(uptimerl, max_sessions, 1),
    {ok, S1} = connect_and_login(Port, <<"OnlyOne">>),

    {ok, S2} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {packet, raw}, {active, false}], 3000),
    FullOut = recv_until(S2, <<"Server full">>, 3000),
    ?assertNotEqual(nomatch, binary:match(FullOut, <<"Server full">>)),
    _ = gen_tcp:close(S2),

    ok = quit_client(S1).

%% Wave 7: dynamic OTP room spawning via Whispering Valve and sysop add_room/link_rooms
t_dynamic_room_spawn_and_loom_sanctum(Config) ->
    Port = proplists:get_value(port, Config),
    {ok, Sock} = connect_and_login(Port, <<"Explorer">>),

    %% loom_sanctum does not exist until discovered
    ?assertEqual(error, uptimerl_registry:lookup_room(loom_sanctum)),

    %% Walk down to sunken_cistern and turn the Whispering Valve
    ok = send_cmd(Sock, <<"s; d; turn valve">>),
    ValveOut = recv_until(Sock, <<"loom_sanctum">>, 3000),
    ?assertNotEqual(nomatch, binary:match(ValveOut, <<"Whispering Valve unlocks">>)),

    %% Verify loom_sanctum is now a live supervised room process
    {ok, SanctumPid} = uptimerl_registry:lookup_room(loom_sanctum),
    ?assert(is_process_alive(SanctumPid)),

    %% Walk north into the newly spawned room, inspect observatory, grab prism, view 2D map & world atlas
    ok = send_cmd(Sock, <<"n; get prism; read observatory">>),
    ObsOut = recv_until(Sock, <<"BEAM OBSERVATORY">>, 3000),
    ?assertNotEqual(nomatch, binary:match(ObsOut, <<"The Loom Sanctum">>)),
    ?assertNotEqual(nomatch, binary:match(ObsOut, <<"prism of two versions">>)),

    ok = send_cmd(Sock, <<"map; map world">>),
    MapOut = recv_until(Sock, <<"WORLD ATLAS">>, 3000),
    ?assertNotEqual(nomatch, binary:match(MapOut, <<"loom_sanctum">>)),
    ?assertNotEqual(nomatch, binary:match(MapOut, <<"level -1">>)),

    %% Sysop live room expansion via uptimerl:add_room/1 + link_rooms/3
    CustomSpec = #{
        id => signal_alcove,
        region => switchyard,
        title => <<"The Signal Alcove">>,
        desc => <<"A newly welded brass alcove attached live to the Switchyard.">>,
        exits => #{},
        outdoor => false,
        dark => false,
        tags => [safe],
        fixtures => [],
        items => [],
        coords => {0, -1, 0}
    },
    {ok, AlcovePid} = uptimerl:add_room(CustomSpec),
    ?assert(is_process_alive(AlcovePid)),
    ok = uptimerl:link_rooms(switchyard_gate, north, signal_alcove),
    ?assertEqual(signal_alcove, maps:get(north, uptimerl_room:exits(switchyard_gate))),

    ok = quit_client(Sock).

%% Wave 7: private tell/reply, follow/unfollow, and player-to-player give
t_social_tell_follow_and_player_give(Config) ->
    Port = proplists:get_value(port, Config),
    {ok, SLead} = connect_and_login(Port, <<"Leader">>),
    {ok, SComp} = connect_and_login(Port, <<"Companion">>),

    %% Companion follows Leader; Leader moves s -> clockwork_alley -> w -> tinker_workshop
    ok = send_cmd(SComp, <<"follow Leader">>),
    _ = recv_until(SComp, <<"begin following Leader">>, 3000),

    ok = send_cmd(SLead, <<"s">>),
    _ = recv_until(SLead, <<"Clockwork Alley">>, 3000),
    FollowOut = recv_until(SComp, <<"Clockwork Alley">>, 3000),
    ?assertNotEqual(nomatch, binary:match(FollowOut, <<"You follow Leader south">>)),

    %% Player-to-player item transfer in the same room
    ok = send_cmd(SLead, <<"give ale Companion">>),
    _ = recv_until(SLead, <<"You hand phosphor ale to Companion">>, 3000),
    RecvItem = recv_until(SComp, <<"Leader hands you phosphor ale">>, 3000),
    ?assertNotEqual(nomatch, binary:match(RecvItem, <<"phosphor ale">>)),

    %% Unfollow and move apart, then test private tell & reply across rooms
    ok = send_cmd(SComp, <<"unfollow">>),
    _ = recv_until(SComp, <<"stop following Leader">>, 3000),
    ok = send_cmd(SLead, <<"w">>),
    _ = recv_until(SLead, <<"Tinker's Workshop">>, 3000),

    ok = send_cmd(SLead, <<"tell Companion meet me in the workshop">>),
    TellIn = recv_until(SComp, <<"meet me in the workshop">>, 3000),
    ?assertNotEqual(nomatch, binary:match(TellIn, <<"[Tell from Leader]">>)),

    ok = send_cmd(SComp, <<"reply on my way">>),
    ReplyIn = recv_until(SLead, <<"on my way">>, 3000),
    ?assertNotEqual(nomatch, binary:match(ReplyIn, <<"[Tell from Companion]">>)),

    ok = quit_client(SLead),
    ok = quit_client(SComp).

%% Wave 7: RFC 1091 TTYPE, compare, workbench crafting, deeds, and Keeper of the Loom law attuning
t_crafting_compare_deeds_and_keeper_attune(Config) ->
    Port = proplists:get_value(port, Config),
    {ok, Sock} = connect_and_login(Port, <<"Artisan">>),

    %% Send RFC 1091 TTYPE subnegotiation ("xterm-256color") and verify status shows it
    ok = gen_tcp:send(Sock, <<255, 250, 24, 0, "xterm-256color", 255, 240, "status\r\n">>),
    StatOut = recv_until(Sock, <<"xterm-256color">>, 3000),
    ?assertNotEqual(nomatch, binary:match(StatOut, <<"Deeds:">>)),

    %% Compare items against empty slot
    ok = send_cmd(Sock, <<"compare wrench">>),
    CmpOut = recv_until(Sock, <<"delta +8">>, 3000),
    ?assertNotEqual(nomatch, binary:match(CmpOut, <<"iron wrench">>)),

    %% Without Signet of Uptime, attune in archive_hall is refused
    ok = send_cmd(Sock, <<"e; attune gravity low_g">>),
    RefuseOut = recv_until(Sock, <<"Signet of Uptime">>, 3000),
    ?assertNotEqual(nomatch, binary:match(RefuseOut, <<"Keeper of the Loom">>)),

    %% Buy lantern + oil, craft overcharged lantern at tinker_workshop, and complete Tavern + Crown quests
    ok = send_cmd(Sock, <<"w; w; buy lantern; buy oil; light lantern">>),
    _ = recv_until(Sock, <<"light the brass lantern">>, 3000),

    ok = send_cmd(Sock, <<"e; s; w; recipes; craft lantern">>),
    CraftOut = recv_until(Sock, <<"overcharged to 40 oil">>, 3000),
    ?assertNotEqual(nomatch, binary:match(CraftOut, <<"WORKBENCH RECIPES">>)),

    %% Fetch coil, forge Harmonic Key, appease Vaelith for Signet of Uptime
    ok = send_cmd(Sock, <<"e; d; get coil; u; w; give coil vex">>),
    _ = recv_until(Sock, <<"Quest completed: tavern">>, 3000),
    ok = send_cmd(Sock, <<"e; e; s; d; s; s; give key vaelith">>),
    _ = recv_until(Sock, <<"Title earned: Keeper of the Loom">>, 3000),

    %% Return to archive_hall with Signet of Uptime and attune law_gravity live!
    ok = send_cmd(Sock, <<"n; n; u; n; w; n; e; attune gravity low_g">>),
    AttuneOut = recv_until(Sock, <<"Codex Pedestal resonates">>, 3000),
    ?assertNotEqual(nomatch, binary:match(AttuneOut, <<"law_gravity shifted live v1 -> v2 (low_g)">>)),
    ?assertEqual(2, law_gravity:vsn()),

    %% Verify deeds tracked across session
    ok = send_cmd(Sock, <<"deeds; beam">>),
    DeedOut = recv_until(Sock, <<"BEAM OBSERVATORY">>, 3000),
    ?assertNotEqual(nomatch, binary:match(DeedOut, <<"[x] Artisan">>)),
    ?assertNotEqual(nomatch, binary:match(DeedOut, <<"[x] Dragon Friend">>)),
    ?assertNotEqual(nomatch, binary:match(DeedOut, <<"[x] Law Attuner">>)),

    ok = quit_client(Sock).

%% Wave 8: deep NPC topic lore, interactive room fixtures, context hints, and Hall of Keepers
t_lore_fixtures_hint_and_hall(Config) ->
    Port = proplists:get_value(port, Config),
    {ok, Sock} = connect_and_login(Port, <<"Scholar">>),

    %% Context-aware hint suggests Hearth Tavern first
    ok = send_cmd(Sock, <<"hint">>),
    Hint1 = recv_until(Sock, <<"Hearth Tavern">>, 3000),
    ?assertNotEqual(nomatch, binary:match(Hint1, <<"Hint:">>)),

    %% Examine fixtures in Hearth Tavern (bell, hearth) and ask Mara about prices
    ok = send_cmd(Sock, <<"w; ex bell; ex hearth; ask mara about prices">>),
    TavOut = recv_until(Sock, <<"law_economy">>, 3000),
    ?assertNotEqual(nomatch, binary:match(TavOut, <<"Switchyard relay bell">>)),
    ?assertNotEqual(nomatch, binary:match(TavOut, <<"cedar embers">>)),

    %% Visit Law Hall and ask Wren about purge & unknown topic
    ok = send_cmd(Sock, <<"e; e; ask wren about purge; ask wren about unknown">>),
    WrenOut = recv_until(Sock, <<"Try asking about:">>, 3000),
    ?assertNotEqual(nomatch, binary:match(WrenOut, <<"code:soft_purge">>)),

    %% Trigger a golem crash and law upgrade, then verify Hall of Keepers ledger
    ok = uptimerl:poke_crash(paradox_golem),
    timer:sleep(120),
    {ok, _} = uptimerl:shift_law(law_gravity, low_g),
    _ = recv_until(Sock, <<"version 2 (low_g)">>, 3000),

    ok = send_cmd(Sock, <<"hall">>),
    HallOut = recv_until(Sock, <<"v1 -> v2 (low_g)">>, 3000),
    ?assertNotEqual(nomatch, binary:match(HallOut, <<"HALL OF KEEPERS">>)),
    ?assertNotEqual(nomatch, binary:match(HallOut, <<"paradox_golem">>)),

    ok = quit_client(Sock).

%% Wave 8: tactical combat (feint, dragon breath telegraph, and brace halving breath damage)
t_tactical_combat_and_dragon_breath(Config) ->
    Port = proplists:get_value(port, Config),
    {ok, Sock} = connect_and_login(Port, <<"Knight">>),

    %% Grab brass vest (ash_stair) and relay blade (ember_antechamber), enter dragon_lair
    ok = send_cmd(Sock, <<"s; e; s; get vest; equip vest">>),
    _ = recv_until(Sock, <<"Equipped brass vest">>, 3000),
    ok = send_cmd(Sock, <<"d; s; get blade; equip blade; s">>),
    _ = recv_until(Sock, <<"Furnace Crown">>, 3000),

    %% Turn 1: feint exposes Vaelith and triggers her breathing state telegraph!
    ok = send_cmd(Sock, <<"feint vaelith">>),
    FeintOut = recv_until(Sock, <<"brace' or 'flee">>, 3000),
    ?assertNotEqual(nomatch, binary:match(FeintOut, <<"Target exposed (+4 next attack)">>)),

    %% Turn 2: brace + attack halves Vaelith's phosphor breath!
    ok = send_cmd(Sock, <<"brace; attack vaelith">>),
    BraceOut = recv_until(Sock, <<"(braced: halved!)">>, 3000),
    ?assertNotEqual(nomatch, binary:match(BraceOut, <<"unleashes phosphor breath">>)),

    ok = quit_client(Sock).

%% Wave 8: seed-item replenishment + chaos resilience (room crash + mob crash + 2 live law shifts)
t_replenish_and_chaos_resilience(Config) ->
    Port = proplists:get_value(port, Config),
    {ok, S1} = connect_and_login(Port, <<"ChaosA">>),
    {ok, S2} = connect_and_login(Port, <<"ChaosB">>),

    %% Take copper dagger, trigger replenish, verify a fresh copper dagger spawns for future players
    ok = send_cmd(S1, <<"get dagger">>),
    _ = recv_until(S1, <<"You pick up copper dagger">>, 3000),
    ok = uptimerl_clock:replenish_now(),
    RepOut = recv_until(S2, <<"fresh copper dagger">>, 3000),
    ?assertNotEqual(nomatch, binary:match(RepOut, <<"Loom's stores">>)),

    %% Chaos burst: kill room + kill mob + shift 2 laws concurrently while S1 & S2 stay connected
    {ok, GatePid} = uptimerl_registry:lookup_room(switchyard_gate),
    exit(GatePid, chaos_crash),
    ok = uptimerl:poke_crash(paradox_golem),
    {ok, _} = uptimerl:shift_law(law_gravity, low_g),
    {ok, _} = uptimerl:shift_law(law_speech, cavern_echo),

    _ = wait_new_room_pid(switchyard_gate, GatePid, 20),

    %% Dynamic low_g ambience shows up in look, and both sessions survive and chat with cavern_echo!
    ok = send_cmd(S1, <<"look">>),
    LookOut = recv_until(S1, <<"dust motes drift">>, 3000),
    ?assertNotEqual(nomatch, binary:match(LookOut, <<"The Brass Gate">>)),

    ok = send_cmd(S1, <<"say chaos survived">>),
    EchoOut = recv_until(S2, <<"(... chaos survived ...)">>, 3000),
    ?assertNotEqual(nomatch, binary:match(EchoOut, <<"ChaosA echoes">>)),

    ok = quit_client(S1),
    ok = quit_client(S2).

%% Wave 9: native Erlang/OTP 29 Telnet-over-TLS 1.3 (x25519mlkem768 PQ-hybrid on OpenSSL 3.5+, fail-closed on pq_tls if unavailable)
t_pq_tls_13_x25519mlkem768_session(_Config) ->
    _ = application:load(uptimerl),
    {ok, _} = application:ensure_all_started(ssl),
    HasPQ = uptimerl_transport:pq_supported(),
    Mode = case HasPQ of true -> pq_tls; false -> tls end,

    %% When host OpenSSL lacks ML-KEM (< 3.5), strict pq_tls MUST fail closed instead of downgrading!
    case HasPQ of
        false ->
            ?assertMatch({error, {pq_groups_unavailable, _}},
                uptimerl_transport:listen(pq_tls, {127, 0, 0, 1}, 0));
        true ->
            ok
    end,

    application:set_env(uptimerl, listen_ip, {127, 0, 0, 1}),
    application:set_env(uptimerl, listen_port, 0),
    application:set_env(uptimerl, transport, Mode),
    application:set_env(uptimerl, tick_ms, 60000),
    application:set_env(uptimerl, persist_dir, undefined),
    {ok, _} = application:ensure_all_started(uptimerl),

    ?assertEqual(Mode, uptimerl:transport_mode()),
    {ok, {{127, 0, 0, 1}, Port}} = uptimerl:listen_addr(),

    %% When strict pq_tls is active (OpenSSL 3.5+), classical-only TLS 1.3 client is refused!
    case HasPQ of
        true ->
            ?assertMatch({error, _}, ssl:connect({127, 0, 0, 1}, Port, [
                binary, {packet, raw}, {active, false},
                {versions, ['tlsv1.3']},
                {supported_groups, [x25519]},
                {verify, verify_none}
            ], 3000));
        false ->
            ok
    end,

    ClientGroups =
        case HasPQ of
            true -> [x25519mlkem768];
            false -> [x25519, secp256r1]
        end,
    {ok, SS} = ssl:connect({127, 0, 0, 1}, Port, [
        binary, {packet, raw}, {active, false},
        {versions, ['tlsv1.3']},
        {supported_groups, ClientGroups},
        {verify, verify_none}
    ], 3000),
    {ok, ConnInfo} = ssl:connection_information(SS, [protocol, selected_group]),
    ?assertEqual('tlsv1.3', proplists:get_value(protocol, ConnInfo)),
    case HasPQ of
        true -> ?assertEqual(x25519mlkem768, proplists:get_value(selected_group, ConnInfo));
        false -> ?assertEqual(x25519, proplists:get_value(selected_group, ConnInfo))
    end,

    Banner = ssl_recv_until(SS, <<"Enter your name">>, 3000),
    ?assertNotEqual(nomatch, binary:match(Banner, <<"tlsv1.3">>)),
    case HasPQ of
        true -> ?assertNotEqual(nomatch, binary:match(Banner, <<"x25519mlkem768 (post-quantum hybrid)">>));
        false -> ok
    end,

    ok = ssl:send(SS, <<"QuantumPlayer\r\n">>),
    _ = ssl_recv_until(SS, <<"> ">>, 3000),

    ok = ssl:send(SS, <<"status; who; hud on\r\n">>),
    Out = ssl_recv_until(SS, <<"Phosphor HUD bar enabled">>, 3000),
    ExpectedBadge = case HasPQ of true -> <<"[PQ-TLS]">>; false -> <<"[TLS]">> end,
    ?assertNotEqual(nomatch, binary:match(Out, ExpectedBadge)),

    %% Verify quit exits normal and is never restarted over TLS 1.3
    [#{name := <<"QuantumPlayer">>, pid := SessPid}] = uptimerl_registry:who(),
    MRef = erlang:monitor(process, SessPid),
    ok = ssl:send(SS, <<"quit\r\n">>),
    _ = ssl_recv_until(SS, <<"Goodbye">>, 3000),
    receive
        {'DOWN', MRef, process, SessPid, Reason} -> ?assertEqual(normal, Reason)
    after 3000 ->
        ct:fail("TLS 1.3 session did not exit normal on quit")
    end,
    _ = ssl:close(SS),
    ok = application:stop(uptimerl).

%% Wave 9: HUD bar, brief travel mode, Law Hall lore volumes, personal notes, and living world events
t_hud_brief_notes_library_and_events(Config) ->
    Port = proplists:get_value(port, Config),
    {ok, Sock} = connect_and_login(Port, <<"Chronicler">>),

    %% Toggle HUD on and verify HUD bar appears on prompt
    ok = send_cmd(Sock, <<"hud on">>),
    HudOut = recv_until(Sock, <<"g:v1">>, 3000),
    ?assertNotEqual(nomatch, binary:match(HudOut, <<"[switchyard_gate | hp 30/30">>)),

    %% Read Law Hall archive volumes
    ok = send_cmd(Sock, <<"library; read volume 1; read volume 2; read volume 3">>),
    LibOut = recv_until(Sock, <<"Field Notes on the Furnace Dragon">>, 3000),
    ?assertNotEqual(nomatch, binary:match(LibOut, <<"On the Switch That Refused to Sleep">>)),
    ?assertNotEqual(nomatch, binary:match(LibOut, <<"The Law of Two Versions">>)),

    %% Explorer notes
    ok = send_cmd(Sock, <<"note check valve in cistern; notes">>),
    NoteOut = recv_until(Sock, <<"EXPLORER NOTES">>, 3000),
    ?assertNotEqual(nomatch, binary:match(NoteOut, <<"check valve in cistern">>)),
    ok = send_cmd(Sock, <<"note clear; notes">>),
    ClearOut = recv_until(Sock, <<"notebook is empty">>, 3000),
    ?assertNotEqual(nomatch, binary:match(ClearOut, <<"Cleared your explorer notebook">>)),

    %% Auto-brief mode on revisited room
    ok = send_cmd(Sock, <<"brief on; w; e">>),
    BriefOut = recv_until(Sock, <<"The Brass Gate  [exits:">>, 3000),
    ?assertNotEqual(nomatch, binary:match(BriefOut, <<"Auto-brief mode enabled">>)),

    %% Living world micro-events
    ok = uptimerl:trigger_event(relay_chime),
    ChimeOut = recv_until(Sock, <<"harmonic relay chime">>, 3000),
    ?assertNotEqual(nomatch, binary:match(ChimeOut, <<"+3 vigor">>)),
    ok = uptimerl:trigger_event(static_surge),
    ok = uptimerl:trigger_event(dragon_rumble),
    #{room_count := RC, mob_count := MC} = uptimerl:inspect_world(),
    ?assert(RC >= 12),
    ?assert(MC >= 7),

    ok = quit_client(Sock).

%% Test helpers
connect_and_login(Port, Name) ->
    {ok, Sock} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {packet, raw}, {active, false}], 3000),
    _ = recv_until(Sock, <<"Enter your name">>, 3000),
    ok = gen_tcp:send(Sock, <<Name/binary, "\r\n">>),
    _ = recv_until(Sock, <<"> ">>, 3000),
    {ok, Sock}.

send_cmd(Sock, Cmd) ->
    gen_tcp:send(Sock, <<Cmd/binary, "\r\n">>).

quit_client(Sock) ->
    ok = send_cmd(Sock, <<"quit">>),
    _ = recv_until(Sock, <<"Goodbye">>, 3000),
    _ = gen_tcp:close(Sock),
    ok.

recv_until(Sock, Needle, TimeoutMs) ->
    Deadline = erlang:monotonic_time(millisecond) + TimeoutMs,
    recv_loop(Sock, Needle, Deadline, <<>>).

recv_loop(Sock, Needle, Deadline, Acc) ->
    case binary:match(Acc, Needle) of
        nomatch ->
            Rem = Deadline - erlang:monotonic_time(millisecond),
            case Rem =< 0 of
                true ->
                    ct:fail({timeout_waiting_for, Needle, got, Acc});
                false ->
                    case gen_tcp:recv(Sock, 0, min(Rem, 500)) of
                        {ok, Chunk} ->
                            recv_loop(Sock, Needle, Deadline, <<Acc/binary, Chunk/binary>>);
                        {error, timeout} ->
                            recv_loop(Sock, Needle, Deadline, Acc);
                        {error, closed} ->
                            Acc
                    end
            end;
        _ ->
            Acc
    end.

ssl_recv_until(Sock, Needle, TimeoutMs) ->
    Deadline = erlang:monotonic_time(millisecond) + TimeoutMs,
    ssl_recv_loop(Sock, Needle, Deadline, <<>>).

ssl_recv_loop(Sock, Needle, Deadline, Acc) ->
    case binary:match(Acc, Needle) of
        nomatch ->
            Rem = Deadline - erlang:monotonic_time(millisecond),
            case Rem =< 0 of
                true ->
                    ct:fail({timeout_waiting_for_ssl, Needle, got, Acc});
                false ->
                    case ssl:recv(Sock, 0, min(Rem, 500)) of
                        {ok, Chunk} ->
                            ssl_recv_loop(Sock, Needle, Deadline, <<Acc/binary, Chunk/binary>>);
                        {error, timeout} ->
                            ssl_recv_loop(Sock, Needle, Deadline, Acc);
                        {error, closed} ->
                            Acc
                    end
            end;
        _ ->
            Acc
    end.

wait_new_mob_pid(MobId, OldPid, 0) ->
    ct:fail({mob_did_not_restart, MobId, OldPid});
wait_new_mob_pid(MobId, OldPid, Attempts) ->
    case uptimerl_registry:lookup_mob(MobId) of
        {ok, NewPid} when NewPid =/= OldPid ->
            NewPid;
        _ ->
            timer:sleep(50),
            wait_new_mob_pid(MobId, OldPid, Attempts - 1)
    end.

wait_new_room_pid(RoomId, OldPid, 0) ->
    ct:fail({room_did_not_restart, RoomId, OldPid});
wait_new_room_pid(RoomId, OldPid, Attempts) ->
    case uptimerl_registry:lookup_room(RoomId) of
        {ok, NewPid} when NewPid =/= OldPid ->
            NewPid;
        _ ->
            timer:sleep(50),
            wait_new_room_pid(RoomId, OldPid, Attempts - 1)
    end.

compile_and_load_linger_mod(Mod, Vsn) ->
    Src = io_lib:format(
        "-module(~p).\n"
        "-export([vsn/0, profile/0, describe/0, announcement/0, hold/0]).\n"
        "vsn() -> ~p.\n"
        "profile() -> linger.\n"
        "describe() -> <<\"test\">>.\n"
        "announcement() -> <<\"test\">>.\n"
        "hold() -> receive stop -> ok after 100 -> hold() end.\n",
        [Mod, Vsn]
    ),
    {ok, Toks, _} = erl_scan:string(lists:flatten(Src)),
    Forms = parse_forms(Toks, [], []),
    {ok, Mod, Bin} = compile:forms(Forms, []),
    {module, Mod} = code:load_binary(Mod, atom_to_list(Mod) ++ ".beam", Bin),
    ok.

parse_forms([], [], Acc) ->
    lists:reverse(Acc);
parse_forms([{dot, _} = Dot | Rest], Cur, Acc) ->
    {ok, Form} = erl_parse:parse_form(lists:reverse([Dot | Cur])),
    parse_forms(Rest, [], [Form | Acc]);
parse_forms([Tok | Rest], Cur, Acc) ->
    parse_forms(Rest, [Tok | Cur], Acc).
