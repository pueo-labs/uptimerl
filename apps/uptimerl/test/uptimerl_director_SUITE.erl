-module(uptimerl_director_SUITE).

%% Tests for the plain-OTP town director (#44):
%%   1. Never fires a beat into an empty region (plus known-bad refusal).
%%   2. No pile-ups within per-region cooldown (plus known-bad refusal).
%%   3. Choice is final: zero nudges after quit / departure.
%%   4. Seeded deterministic replay (plus known-bad wall-clock rejection).
%%   5. Matched deterministic trace comparing rotation, director, and a
%%      known-bad quiet-path-interrupting policy.
%%   6. Contained live crash (`uptimerl:poke_crash(director)`) keeps all
%%      connected sessions, resets director plans on new incarnation, and
%%      falls back to rotation when the director is offline.

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-import(uptimerl_test_client, [
    start_world/1, stop_world/0, connect_and_login/2, recv_until/3, wait_until/1
]).

-export([all/0, end_per_testcase/2]).
-export([
    t_promise_never_empty_room/1,
    t_promise_no_pileups_and_quiet_backoff/1,
    t_promise_choice_is_final/1,
    t_promise_deterministic_seeded_replay/1,
    t_matched_trace_rotation_vs_director_and_bad_quiet_policy/1,
    t_live_director_targets_occupied_region_and_respects_quiet/1,
    t_live_director_crash_contained_and_clock_fallback/1
]).

all() ->
    [
        t_promise_never_empty_room,
        t_promise_no_pileups_and_quiet_backoff,
        t_promise_choice_is_final,
        t_promise_deterministic_seeded_replay,
        t_matched_trace_rotation_vs_director_and_bad_quiet_policy,
        t_live_director_targets_occupied_region_and_respects_quiet,
        t_live_director_crash_contained_and_clock_fallback
    ].

end_per_testcase(_TC, _Config) ->
    stop_world().

%% Promise 1: Never to an empty room (plus known-bad policy firing dragon_rumble
%% in Cinder Vaults while the only player is in the Tavern).
t_promise_never_empty_room(_Config) ->
    S0 = uptimerl_director_policy:init_state(100),
    EmptySnap = #{tick => 6, players => [], restarts => 0},
    ?assertMatch({none, _}, uptimerl_director_policy:choose(EmptySnap, S0)),

    TavernOnly = [#{
        tick => 6,
        players => [player(<<"Ada">>, switchyard, hearth_tavern, true, false, false)]
    }],
    GoodRes = uptimerl_director_policy:check_trace(TavernOnly, fun uptimerl_director_policy:choose/2),
    ?assertEqual(true, maps:get(ok, GoodRes)),
    ?assertEqual([{6, switchyard, relay_chime}], maps:get(beats, GoodRes)),

    %% Known-bad: fires dragon_rumble into empty cinder_vaults while Ada is in Tavern.
    BadEmptyPolicy = fun(_Snap, St) -> {{beat, cinder_vaults, dragon_rumble}, St} end,
    BadRes = uptimerl_director_policy:check_trace(TavernOnly, BadEmptyPolicy),
    ?assertEqual(false, maps:get(ok, BadRes)),
    ?assertMatch(#{empty_room_beats := 1}, maps:get(metrics, BadRes)).

%% Promise 2: No pile-ups within cooldown, and no intensification on unacked beats.
t_promise_no_pileups_and_quiet_backoff(_Config) ->
    Newcomer = [player(<<"New">>, cinder_vaults, obsidian_stairs, true, false, false)],
    Steps = [
        #{tick => 6, players => Newcomer},
        #{tick => 12, players => Newcomer},
        #{tick => 18, players => Newcomer},
        #{tick => 24, players => Newcomer}
    ],
    GoodRes = uptimerl_director_policy:check_trace(Steps, fun uptimerl_director_policy:choose/2),
    ?assertEqual(true, maps:get(ok, GoodRes)),
    ?assertMatch(#{pileups := 0, beats_fired := 2}, maps:get(metrics, GoodRes)),
    ?assertEqual([{6, cinder_vaults, dragon_rumble}, {24, cinder_vaults, dragon_rumble}], maps:get(beats, GoodRes)),

    %% Known-bad: fires two rumbles in a row inside cooldown.
    BadPileupPolicy = fun(_Snap, St) -> {{beat, cinder_vaults, dragon_rumble}, St} end,
    BadRes = uptimerl_director_policy:check_trace(Steps, BadPileupPolicy),
    ?assertEqual(false, maps:get(ok, BadRes)),
    ?assert(maps:get(pileups, maps:get(metrics, BadRes)) >= 1).

%% Promise 3: Choice is final (departing players receive zero beats).
t_promise_choice_is_final(_Config) ->
    DepartingTrace = [
        #{tick => 6, players => [player(<<"Leaver">>, switchyard, switchyard_gate, false, false, true)]},
        #{tick => 12, players => []}
    ],
    GoodRes = uptimerl_director_policy:check_trace(DepartingTrace, fun uptimerl_director_policy:choose/2),
    ?assertEqual(true, maps:get(ok, GoodRes)),
    ?assertEqual([], maps:get(beats, GoodRes)),
    ?assertMatch(#{post_departure_beats := 0}, maps:get(metrics, GoodRes)),

    %% Known-bad: nudges the departing player.
    BadNudgePolicy = fun(_Snap, St) -> {{beat, switchyard, relay_chime}, St} end,
    BadRes = uptimerl_director_policy:check_trace(DepartingTrace, BadNudgePolicy),
    ?assertEqual(false, maps:get(ok, BadRes)),
    ?assertMatch(#{post_departure_beats := 1}, maps:get(metrics, BadRes)).

%% Promise 4: Replayable (same seed + snapshots give identical beat sequence;
%% known-bad wall-clock policy diverges across runs).
t_promise_deterministic_seeded_replay(_Config) ->
    Trace = [
        #{tick => 6, players => [
            player(<<"Ada">>, switchyard, switchyard_gate, true, false, false),
            player(<<"Bea">>, foundry, clockwork_alley, true, false, false)
        ]},
        #{tick => 12, players => [
            player(<<"Ada">>, switchyard, switchyard_gate, true, false, false),
            player(<<"Bea">>, foundry, clockwork_alley, true, false, false)
        ]},
        #{tick => 18, players => [
            player(<<"Ada">>, switchyard, switchyard_gate, true, false, false),
            player(<<"Bea">>, foundry, clockwork_alley, true, false, false),
            player(<<"Cal">>, cinder_vaults, obsidian_stairs, true, false, false)
        ], ack_regions => [switchyard, foundry]}
    ],
    Run1 = uptimerl_director_policy:check_trace(Trace, fun uptimerl_director_policy:choose/2),
    Run2 = uptimerl_director_policy:check_trace(Trace, fun uptimerl_director_policy:choose/2),
    ?assertEqual(maps:get(beats, Run1), maps:get(beats, Run2)),
    ?assertEqual(true, maps:get(ok, Run1)),

    %% Known-bad: depends on an external counter / wall clock outside the snapshot.
    %% With 3 steps and 2 regions, consecutive calls are guaranteed to diverge.
    BadClockPolicy = fun(_Snap, St) ->
        Regions = [switchyard, foundry],
        R = lists:nth((erlang:unique_integer([positive, monotonic]) rem 2) + 1, Regions),
        {{beat, R, uptimerl_director_policy:event_for_region(R)}, St}
    end,
    BadRun1 = maps:get(beats, uptimerl_director_policy:check_trace(Trace, BadClockPolicy)),
    BadRun2 = maps:get(beats, uptimerl_director_policy:check_trace(Trace, BadClockPolicy)),
    ?assertNotEqual(BadRun1, BadRun2).

%% Matched deterministic trace: compares baseline rotation, director, and a
%% known-bad policy that hits 100% beat landing by interrupting the quiet turn.
t_matched_trace_rotation_vs_director_and_bad_quiet_policy(_Config) ->
    %% Player A explicitly takes quiet turns in Switchyard; Player B explores
    %% Foundry then departs.
    Trace = [
        #{tick => 6, players => [
            player(<<"QuietA">>, switchyard, hearth_tavern, false, true, false),
            player(<<"ExplorerB">>, foundry, clockwork_alley, true, false, false)
        ]},
        #{tick => 12, players => [
            player(<<"QuietA">>, switchyard, hearth_tavern, false, true, false),
            player(<<"ExplorerB">>, foundry, tinker_workshop, true, false, false)
        ], ack_regions => [foundry]},
        #{tick => 18, players => [
            player(<<"QuietA">>, switchyard, hearth_tavern, false, true, false),
            player(<<"ExplorerB">>, foundry, market_arcade, true, false, false)
        ], ack_regions => [foundry]},
        #{tick => 24, players => [
            player(<<"QuietA">>, switchyard, hearth_tavern, false, true, false),
            player(<<"ExplorerB">>, foundry, market_arcade, false, false, true)
        ]},
        #{tick => 30, players => [
            player(<<"QuietA">>, switchyard, hearth_tavern, false, true, false)
        ]}
    ],
    RotRes = uptimerl_director_policy:check_trace(Trace, fun uptimerl_director_policy:rotation_choose/2),
    DirRes = uptimerl_director_policy:check_trace(Trace, fun uptimerl_director_policy:choose/2),

    %% Rotation fires into empty Cinder Vaults and interrupts QuietA in Switchyard.
    ?assertEqual(false, maps:get(ok, RotRes)),
    ?assert(maps:get(empty_room_beats, maps:get(metrics, RotRes)) >= 1),

    %% Director has zero violations, respects QuietA's uninterrupted quiet ticks,
    %% lands 100% of fired beats on active ExplorerB, and sends zero post-departure beats.
    ?assertEqual(true, maps:get(ok, DirRes)),
    DirMetrics = maps:get(metrics, DirRes),
    ?assertEqual(0, maps:get(empty_room_beats, DirMetrics)),
    ?assertEqual(0, maps:get(pileups, DirMetrics)),
    ?assertEqual(0, maps:get(quiet_interruptions, DirMetrics)),
    ?assertEqual(0, maps:get(post_departure_beats, DirMetrics)),
    ?assert(maps:get(beats_landed, DirMetrics) >= 2),
    ?assertEqual(maps:get(beats_fired, DirMetrics), maps:get(beats_landed, DirMetrics)),
    ?assert(maps:get(uninterrupted_quiet_ticks, DirMetrics) >= 3),
    ?assertEqual(6, maps:get(first_interaction_tick, DirMetrics)),

    %% Known-bad: maximizes beat landing ratio to 100% by interrupting QuietA.
    BadQuietInterrupter = fun(#{players := Ps}, St) ->
        case [R || #{region := R, departing := false} <- Ps] of
            [R | _] -> {{beat, R, uptimerl_director_policy:event_for_region(R)}, St};
            [] -> {none, St}
        end
    end,
    BadRes = uptimerl_director_policy:check_trace(Trace, BadQuietInterrupter),
    ?assertEqual(false, maps:get(ok, BadRes)),
    ?assert(maps:get(quiet_interruptions, maps:get(metrics, BadRes)) >= 1).

%% Live integration: director targets the occupied Foundry region instead of
%% blind rotation, and stops firing when the sole occupant switches to quiet reading.
t_live_director_targets_occupied_region_and_respects_quiet(_Config) ->
    Port = start_world([{director_seed, 77}, {director_cooldown_ticks, 6}]),
    {ok, Sock} = connect_and_login(Port, <<"Scout">>),
    %% Move from switchyard_gate south into clockwork_alley (foundry).
    ok = gen_tcp:send(Sock, <<"s\r\n">>),
    _ = recv_until(Sock, <<"Clockwork Alley">>, 5000),

    %% Advance 6 ticks so the director fires its first beat in foundry (static_surge).
    [ok = uptimerl_clock:tick_now() || _ <- lists:seq(1, 6)],
    _ = recv_until(Sock, <<"Static jumps the gutter in Clockwork Alley">>, 5000),
    ?assertMatch(#{beat_count := 1}, uptimerl_director:status()),

    %% Scout takes a quiet turn reading help; next beat tick must NOT fire.
    ok = gen_tcp:send(Sock, <<"help\r\n">>),
    _ = recv_until(Sock, <<"> ">>, 5000),
    _ = sys:get_state(uptimerl_director),
    [ok = uptimerl_clock:tick_now() || _ <- lists:seq(1, 6)],
    ?assertMatch(#{beat_count := 1}, uptimerl_director:status()),

    _ = gen_tcp:close(Sock),
    stop_world().

%% Promise 5: Contained under supervision, poke_crash(director) drops 0 of 16
%% connected players, new incarnation resets plans, and clock falls back to
%% rotation when director is down.
t_live_director_crash_contained_and_clock_fallback(_Config) ->
    Port = start_world([{director_seed, 123}]),
    Clients = [
        begin
            Name = <<"DirP", (integer_to_binary(I))/binary>>,
            {ok, S} = connect_and_login(Port, Name),
            {ok, #{pid := Pid}} = uptimerl_registry:lookup_session(Name),
            {Name, S, Pid}
        end
        || I <- lists:seq(1, 16)
    ],
    %% Fire one beat so beat_count becomes 1 before crashing the director.
    [ok = uptimerl_clock:tick_now() || _ <- lists:seq(1, 6)],
    ?assertMatch(#{beat_count := 1, incarnation := 1}, uptimerl_director:status()),

    OldDir = whereis(uptimerl_director),
    true = is_pid(OldDir),
    ok = uptimerl:poke_crash(director),
    wait_until(fun() ->
        New = whereis(uptimerl_director),
        is_pid(New) andalso New =/= OldDir
    end),
    %% New incarnation forgot its plans (beat_count reset to 0, incarnation 2).
    ?assertMatch(#{beat_count := 0, incarnation := 2}, uptimerl_director:status()),
    wait_until(fun() -> maps:get(restarts, uptimerl_chronicle:stats()) >= 1 end),

    %% All 16 players keep their original session pid and still answer uptime.
    lists:foreach(
        fun({Name, Sock, OrigPid}) ->
            ?assert(is_process_alive(OrigPid)),
            ?assertMatch({ok, #{pid := OrigPid}}, uptimerl_registry:lookup_session(Name)),
            ok = gen_tcp:send(Sock, <<"uptime\r\n">>),
            _ = recv_until(Sock, <<"UPTIME BADGE">>, 5000)
        end,
        Clients
    ),

    %% When director is terminated, clock falls back to rotation without crashing.
    ok = supervisor:terminate_child(uptimerl_sup, uptimerl_director),
    ?assertEqual(fallback, uptimerl_director:next_beat(12)),
    [ok = uptimerl_clock:tick_now() || _ <- lists:seq(1, 6)],
    ?assert(is_pid(whereis(uptimerl_clock))),

    lists:foreach(fun({_, Sock, _}) -> _ = gen_tcp:close(Sock) end, Clients),
    stop_world().

player(Name, Region, Room, Active, Quiet, Departing) ->
    #{
        name => Name,
        region => Region,
        room => Room,
        active => Active,
        quiet => Quiet,
        departing => Departing
    }.
