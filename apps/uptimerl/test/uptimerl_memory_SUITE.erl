-module(uptimerl_memory_SUITE).

%% The same world after the machine stops. The first test ends a whole Erlang
%% node without warning; the others stop and start the world inside this one.

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-import(uptimerl_test_client, [
    start_world/1, stop_world/0, persist/2, connect_and_login/2, send_cmd/2, recv_until/3, wait_until/1
]).

-export([all/0, end_per_testcase/2]).
-export([
    t_killed_node_comes_back_as_the_same_world/1,
    t_clean_stop_loses_nothing/1,
    t_nothing_is_kept_unless_asked/1,
    t_damaged_file_is_kept_aside/1,
    t_unreadable_memory_is_not_overwritten/1,
    t_newer_file_is_left_alone/1,
    t_names_from_another_release/1,
    t_chronicle_crash_is_not_an_interruption/1,
    t_a_failed_save_keeps_the_old_file/1,
    t_moving_between_releases/1,
    t_a_crash_does_not_bring_old_laws_back/1,
    t_a_newer_shipped_law_is_used/1,
    t_a_start_that_failed_is_not_counted/1,
    t_an_opened_room_returns_with_its_region/1,
    t_elapsed_words/1
]).

all() ->
    [F || {F, 1} <- ?MODULE:module_info(exports), lists:prefix("t_", atom_to_list(F))].

end_per_testcase(_TC, _Config) ->
    stop_world().

t_killed_node_comes_back_as_the_same_world(Config) ->
    Env = [persist(Config, "memory_killed")],
    First = node_with_world(Env),
    {ok, _} = peer:call(First, uptimerl, shift_law, [law_gravity, low_g]),
    {ok, _} = peer:call(First, uptimerl, shift_law, [law_gravity, heavy_g]),
    {ok, _} = peer:call(First, uptimerl, shift_law, [law_time, twilight]),
    ok = peer:call(First, uptimerl, open_loom_sanctum, []),
    {ok, _} = peer:call(First, uptimerl_mob, poke, [paradox_golem, <<"Ada">>]),
    wait_until(fun() -> maps:get(restarts, peer:call(First, uptimerl_chronicle, stats, [])) =:= 1 end),
    #{world := #{interruptions := 0, remembered := true}} = peer:call(First, uptimerl_chronicle, stats, []),
    timer:sleep(1200),
    %% Gone at once: nothing gets to tidy up.
    kill(First),

    Second = node_with_world(Env),
    #{world := W, uptime_ms := Up, restarts := 1, law_upgrades := 3} = peer:call(Second, uptimerl_chronicle, stats, []),
    ?assertMatch(#{interruptions := 1, remembered := true}, W),
    ?assert(Up < 5000),
    ?assertEqual({3, heavy_g, 14}, {
        peer:call(Second, law_gravity, vsn, []), peer:call(Second, law_gravity, profile, []), peer:call(Second, law_gravity, max_carry, [])}),
    ?assertEqual({2, twilight}, {peer:call(Second, law_time, vsn, []), peer:call(Second, law_time, profile, [])}),
    ?assertMatch(#{north := loom_sanctum}, peer:call(Second, uptimerl_room, exits, [sunken_cistern])),
    ?assertMatch(#{south := sunken_cistern}, peer:call(Second, uptimerl_room, exits, [loom_sanctum])),
    Events = peer:call(Second, uptimerl_chronicle, recent_events, [50]),
    ?assertEqual(1, count(Events, "The Loom was dark for about less than a minute. Interruption 1 since this world began. It stopped without warning")),
    ?assertEqual(1, count(Events, "Law law_time upgraded live: v1 -> v2 (twilight)")),
    ?assertEqual(1, count(Events, "reconstructed mob paradox_golem")),
    ?assertEqual(0, count(Events, "could not be put back")),
    %% Numbers go on where they stopped.
    {ok, #{from := 3, to := 4}} = peer:call(Second, uptimerl, shift_law, [law_gravity, normal]),
    kill(Second).

t_clean_stop_loses_nothing(Config) ->
    Env = [persist(Config, "memory_clean")],
    Port = start_world(Env),
    {ok, Sock} = connect_and_login(Port, <<"Ada">>),
    ok = send_cmd(Sock, <<"uptime">>),
    _ = recv_until(Sock, <<"World age:          less than a minute, never interrupted.">>, 3000),
    settled(),
    {ok, _} = uptimerl:shift_law(law_weather, amber_fog),
    %% Stopped before the change was due to be written.
    stop_world(),
    clear = law_weather:profile(),
    Port2 = start_world(Env),
    ?assertEqual({2, amber_fog}, {law_weather:vsn(), law_weather:profile()}),
    {ok, Again} = connect_and_login(Port2, <<"Ada">>),
    ok = send_cmd(Again, <<"uptime">>),
    _ = recv_until(Again, <<"interrupted once, dark for less than a minute in all.">>, 3000),
    Events = uptimerl_chronicle:recent_events(50),
    ?assertEqual({1, 0}, {count(Events, "Interruption 1 since"), count(Events, "without warning")}),
    stop_world(),
    _ = start_world(Env),
    ?assertMatch(#{world := #{interruptions := 2}}, uptimerl_chronicle:stats()).

t_nothing_is_kept_unless_asked(_Config) ->
    Port = start_world([]),
    {ok, Sock} = connect_and_login(Port, <<"Ada">>),
    ok = send_cmd(Sock, <<"uptime">>),
    _ = recv_until(Sock, <<"It is not being saved, so it ends with the node.">>, 3000),
    {ok, _} = uptimerl:shift_law(law_weather, amber_fog),
    stop_world(),
    _ = start_world([]),
    ?assertMatch(#{law_upgrades := 0, world := #{interruptions := 0, remembered := false}}, uptimerl_chronicle:stats()).

t_damaged_file_is_kept_aside(Config) ->
    {_, Dir} = Persist = persist(Config, "memory_damaged"),
    File = made(Persist),
    {ok, Good} = file:read_file(File),
    Half = byte_size(Good) div 2,
    <<Front:Half/binary, B, Back/binary>> = Good,
    Forged = forge(Good, fun(W) -> W#{restarts := -4} end),
    Broken = [<<>>, <<"hello">>, Front, <<Front/binary, (B bxor 1), Back/binary>>, Forged],
    lists:foreach(
        fun({N, Bad}) ->
            ok = file:write_file(File, Bad),
            _ = start_world([Persist]),
            ?assertMatch(#{law_upgrades := 0, world := #{interruptions := 0, remembered := true}}, uptimerl_chronicle:stats()),
            ?assertEqual(1, count(uptimerl_chronicle:recent_events(50), "could not be read. It was kept aside")),
            stop_world(),
            Kept = filelib:wildcard(File ++ ".damaged-*"),
            ?assertEqual(N, length(Kept)),
            ?assert(lists:member({ok, Bad}, [file:read_file(K) || K <- Kept]))
        end,
        lists:enumerate(Broken)
    ),
    ?assertEqual([], filelib:wildcard(filename:join(Dir, "*.new"))).

%% A directory in its place stands for any file that cannot be read.
t_unreadable_memory_is_not_overwritten(Config) ->
    {_, Dir} = Persist = persist(Config, "memory_unreadable"),
    File = filename:join(Dir, "uptimerl_world.dat"),
    ok = filelib:ensure_path(File),
    _ = start_world([Persist]),
    ?assertMatch(#{world := #{remembered := false}}, uptimerl_chronicle:stats()),
    ?assertEqual(1, count(uptimerl_chronicle:recent_events(50), "nothing about this run will be remembered")),
    stop_world(),
    ?assert(filelib:is_dir(File)).

t_newer_file_is_left_alone(Config) ->
    {_, Dir} = Persist = persist(Config, "memory_newer"),
    File = filename:join(Dir, "uptimerl_world.dat"),
    ok = filelib:ensure_dir(File),
    Newer = <<"UPTIMERL WORLD 2\nsomething we cannot know">>,
    ok = file:write_file(File, Newer),
    _ = start_world([Persist]),
    ?assertMatch(#{world := #{remembered := false}}, uptimerl_chronicle:stats()),
    stop_world(),
    ?assertEqual({ok, Newer}, file:read_file(File)).

%% A law, preset, region or passage this release does not have.
t_names_from_another_release(Config) ->
    Persist = persist(Config, "memory_names"),
    File = made(Persist),
    {ok, Good} = file:read_file(File),
    Strange = forge(Good, fun(W) ->
        W#{
            laws := #{<<"law_magic">> => #{profile => <<"wild">>, vsn => 3, highest => 3},
                      <<"law_gravity">> => #{profile => <<"sideways">>, vsn => 7, highest => 7},
                      <<"law_weather">> => #{profile => <<"static_storm">>, vsn => 5, highest => 6}},
            passages := [<<"door_never_built">>, <<"loom_sanctum">>],
            region_restarts := #{<<"atlantis">> => 4, <<"foundry">> => 2}
        }
    end),
    ok = file:write_file(File, Strange),
    _ = start_world([Persist]),
    ?assertEqual({1, normal}, {law_gravity:vsn(), law_gravity:profile()}),
    ?assertEqual({5, static_storm}, {law_weather:vsn(), law_weather:profile()}),
    ?assertEqual(1, count(uptimerl_chronicle:recent_events(50), "law_gravity could not be put back as it was")),
    ?assertMatch(#{region_restarts := #{foundry := 2}}, uptimerl_chronicle:stats()),
    ?assertMatch(#{north := loom_sanctum}, uptimerl_room:exits(sunken_cistern)),
    settled(),
    {ok, #{to := 7}} = uptimerl:shift_law(law_weather, clear),
    {ok, #{to := 8}} = uptimerl:shift_law(law_gravity, low_g).

t_chronicle_crash_is_not_an_interruption(Config) ->
    _ = start_world([persist(Config, "memory_crash")]),
    settled(),
    {ok, _} = uptimerl:shift_law(law_gravity, low_g),
    ok = uptimerl:open_loom_sanctum(),
    timer:sleep(700),
    #{uptime_ms := Before} = uptimerl_chronicle:stats(),
    Old = whereis(uptimerl_chronicle),
    exit(Old, kill),
    wait_until(fun() -> P = whereis(uptimerl_law_mgr), Q = whereis(uptimerl_chronicle), is_pid(P) andalso is_pid(Q) andalso Q =/= Old end),
    settled(),
    #{uptime_ms := After, law_upgrades := 1, world := World} = uptimerl_chronicle:stats(),
    ?assert(After >= Before),
    ?assertMatch(#{interruptions := 0}, World),
    ?assertMatch({ok, #{vsn := 2, profile := low_g, recorded := true}}, uptimerl_law_mgr:inspect_law(law_gravity)),
    ?assertMatch(#{north := loom_sanctum}, uptimerl_room:exits(sunken_cistern)),
    {ok, #{to := 3}} = uptimerl:shift_law(law_gravity, normal).

%% The new copy cannot be written, so the old one must stay whole.
t_a_failed_save_keeps_the_old_file(Config) ->
    Persist = persist(Config, "memory_full"),
    File = made(Persist),
    {ok, Good} = file:read_file(File),
    _ = start_world([Persist]),
    settled(),
    timer:sleep(700),
    {ok, Before} = file:read_file(File),
    ?assertNotEqual(Good, Before),
    ok = file:make_dir(File ++ ".new"),
    {ok, _} = uptimerl:shift_law(law_gravity, heavy_g),
    wait_until(fun() -> maps:get(remembered, maps:get(world, uptimerl_chronicle:stats())) =:= false end),
    ?assertEqual({ok, Before}, file:read_file(File)),
    %% Room again: the next change is written.
    ok = file:del_dir(File ++ ".new"),
    ok = uptimerl_chronicle:record_event(<<"room again">>),
    wait_until(fun() -> maps:get(remembered, maps:get(world, uptimerl_chronicle:stats())) end),
    stop_world(),
    _ = start_world([Persist]),
    ?assertEqual(heavy_g, law_gravity:profile()).

%% Laws are put back at the start of a run only. A crash inside the run starts
%% the same steps again, and must keep what changed since.
t_a_crash_does_not_bring_old_laws_back(Config) ->
    Persist = persist(Config, "memory_old_laws"),
    _ = start_world([Persist]),
    settled(),
    {ok, _} = uptimerl:shift_law(law_gravity, heavy_g),
    stop_world(),
    _ = start_world([Persist]),
    settled(),
    ?assertEqual(heavy_g, law_gravity:profile()),
    {ok, _} = uptimerl:shift_law(law_gravity, low_g),
    killed(uptimerl_registry),
    wait_until(fun() -> is_pid(whereis(uptimerl_law_mgr)) end),
    settled(),
    ?assertEqual({3, low_g}, {law_gravity:vsn(), law_gravity:profile()}),
    ?assertMatch(#{laws := #{law_gravity := {3, low_g}}}, uptimerl_chronicle:place()).

t_a_newer_shipped_law_is_used(Config) ->
    Shipped = fun(Vsn) ->
        {ok, Bin} = uptimerl_law_compiler:compile_preset(law_economy, Vsn, steady),
        true = code:soft_purge(law_economy),
        {module, law_economy} = code:load_binary(law_economy, "law_economy.beam", Bin)
    end,
    Again = fun(Vsn) ->
        ok = application:stop(uptimerl),
        Shipped(Vsn),
        ok = application:start(uptimerl),
        settled(),
        {law_economy:vsn(), law_economy:profile()}
    end,
    _ = start_world([persist(Config, "memory_shipped")]),
    settled(),
    ?assertEqual({9, steady}, Again(9)),
    %% One that players changed stays changed, with a number not used before.
    {ok, #{to := 10}} = uptimerl:shift_law(law_economy, boom),
    ?assertEqual({10, boom}, Again(9)),
    ?assertEqual({21, boom}, Again(20)).

t_a_start_that_failed_is_not_counted(Config) ->
    Persist = persist(Config, "memory_port"),
    _ = made(Persist),
    {ok, Busy} = gen_tcp:listen(0, [{ip, {127, 0, 0, 1}}]),
    {ok, Port} = inet:port(Busy),
    [?assertMatch({error, _}, uptimerl_test_client:try_start_world([Persist, {listen_port, Port}])) || _ <- [1, 2, 3]],
    ok = gen_tcp:close(Busy),
    _ = start_world([Persist]),
    ?assertMatch(#{world := #{interruptions := 1, remembered := true}}, uptimerl_chronicle:stats()),
    ?assertEqual(amber_fog, law_weather:profile()).

t_an_opened_room_returns_with_its_region(_Config) ->
    _ = start_world([]),
    ok = uptimerl:open_loom_sanctum(),
    [{_, Room, foundry}] = [R || {loom_sanctum, _, _} = R <- uptimerl_registry:all_rooms()],
    killed(uptimerl_region_sup_foundry),
    wait_until(fun() ->
        case uptimerl_registry:lookup_room(loom_sanctum) of {ok, New} -> New =/= Room; _ -> false end
    end),
    ?assertMatch(#{south := sunken_cistern}, uptimerl_room:exits(loom_sanctum)),
    wait_until(fun() -> try uptimerl_room:exits(sunken_cistern) of E -> is_map_key(north, E) catch exit:_ -> false end end).

%% What a live move from a release without a memory finds, first and later.
t_moving_between_releases(Config) ->
    {_, Dir} = Persist = persist(Config, "memory_moving"),
    File = filename:join(Dir, "uptimerl_world.dat"),
    _ = start_world([Persist]),
    settled(),
    ok = uptimerl:open_loom_sanctum(),
    {ok, _} = uptimerl:shift_law(law_gravity, low_g),
    move(down),
    ?assertNot(is_map_key(world, sys:get_state(uptimerl_chronicle))),
    %% What had just changed was written on the way down, not a little later.
    {ok, #{passages := [loom_sanctum], laws := #{law_gravity := #{profile := low_g}}}} = uptimerl_memory:load(Dir),
    ok = file:delete(File),
    move(up),
    ?assertMatch(#{world := #{interruptions := 0, remembered := true}}, uptimerl_chronicle:stats()),
    stop_world(),
    %% The law and the room that were there before the move are remembered.
    _ = start_world([Persist]),
    ?assertEqual(low_g, law_gravity:profile()),
    ?assertMatch(#{north := loom_sanctum}, uptimerl_room:exits(sunken_cistern)),
    #{began := Began} = uptimerl_chronicle:place(),
    timer:sleep(1100),
    %% Down and up again is the same world, not a new one.
    move(down),
    move(up),
    ?assertMatch(#{began := Began, interruptions := 1}, uptimerl_chronicle:place()),
    %% A file this release cannot read is still never written over.
    move(down),
    Newer = <<"UPTIMERL WORLD 2\nsomething we cannot know">>,
    ok = file:write_file(File, Newer),
    move(up),
    ?assertMatch(#{world := #{remembered := false}}, uptimerl_chronicle:stats()),
    stop_world(),
    ?assertEqual({ok, Newer}, file:read_file(File)).

t_elapsed_words(_Config) ->
    Words = fun(S) -> iolist_to_binary(uptimerl_memory:elapsed(S)) end,
    ?assertEqual(
        [<<"less than a minute">>, <<"1 minute">>, <<"4 minutes">>, <<"1 hour">>, <<"2 hours and 5 minutes">>, <<"1 day">>, <<"12 days and 1 hour">>],
        [Words(S) || S <- [59, 60, 299, 3600, 7500, 86400, 12 * 86400 + 3700]]
    ).

%% --- Helpers ---

%% A second node over standard input and output. Nothing listens and nothing is
%% named, so this keeps the rule against Erlang distribution.
node_with_world(Env) ->
    {ok, Peer, _} = peer:start(#{connection => standard_io, args => ["-pa" | code:get_path()], wait_boot => 60000}),
    Port = peer:call(Peer, uptimerl_test_client, start_world, [Env], 30000),
    true = is_integer(Port),
    _ = peer:call(Peer, sys, get_state, [uptimerl_law_mgr]),
    Peer.

%% The runtime ends where it stands, as after a power cut.
kill(Peer) ->
    Ref = monitor(process, Peer),
    _ = unlink(Peer),
    ok = peer:cast(Peer, erlang, halt, [137, [{flush, false}]]),
    receive {'DOWN', Ref, _, _, _} -> ok after 10000 -> ct:fail(still_running) end.

%% One short run with a memory. Returns its file.
made({persist_dir, Dir} = Persist) ->
    _ = start_world([Persist]),
    settled(),
    {ok, _} = uptimerl:shift_law(law_weather, amber_fog),
    stop_world(),
    File = filename:join(Dir, "uptimerl_world.dat"),
    true = filelib:is_regular(File),
    File.

%% As the release handler does it, going to 0.5.0 and coming from it.
move(Way) ->
    Vsn = case Way of up -> "0.5.0"; down -> {down, "0.6.0"} end,
    ok = sys:suspend(uptimerl_chronicle),
    ok = sys:change_code(uptimerl_chronicle, uptimerl_chronicle, Vsn, []),
    ok = sys:resume(uptimerl_chronicle).

killed(Name) ->
    Old = whereis(Name),
    exit(Old, kill),
    wait_until(fun() -> is_pid(whereis(Name)) andalso whereis(Name) =/= Old end).

settled() ->
    _ = sys:get_state(uptimerl_law_mgr),
    ok.

%% A whole file with a correct checksum around changed facts.
forge(<<Magic:17/binary, _:32/binary, Body/binary>>, Change) ->
    New = term_to_binary(Change(binary_to_term(Body))),
    <<Magic/binary, (crypto:hash(sha256, New))/binary, New/binary>>.

count(Events, Text) ->
    length([E || E <- Events, string:find(E, Text) =/= nomatch]).
