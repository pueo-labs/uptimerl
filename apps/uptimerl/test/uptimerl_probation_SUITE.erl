-module(uptimerl_probation_SUITE).

%% New laws that are wrong: refused before they load, or undone once by their
%% first failure. Each is planted as a real beam file, as an operator would.

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-import(uptimerl_test_client, [
    start_world/1, stop_world/0, connect_and_login/2, send_cmd/2, recv_until/3, wait_until/1
]).

-export([all/0, init_per_testcase/2, end_per_testcase/2]).
-export([
    t_shipped_laws_keep_their_promises/1,
    t_bad_laws_are_refused/1,
    t_a_refusal_changes_nothing/1,
    t_failure_on_probation_goes_back/1,
    t_many_failures_go_back_once/1,
    t_manager_restart_keeps_the_way_back/1,
    t_interrupted_return_is_finished/1,
    t_no_safe_way_back_is_said_once/1,
    t_probation_ends/1,
    t_version_numbers_are_not_reused/1
]).

all() ->
    [F || {F, 1} <- ?MODULE:module_info(exports), lists:prefix("t_", atom_to_list(F))].

init_per_testcase(TC, Config) ->
    Dir = filename:join(?config(priv_dir, Config), atom_to_list(TC)),
    ok = filelib:ensure_path(Dir),
    true = code:add_patha(Dir),
    Env = case TC of t_probation_ends -> [{law_probation_ms, 0}]; _ -> [] end,
    %% The manager writes its first records just after the world starts.
    Port = start_world(Env),
    _ = sys:get_state(uptimerl_law_mgr),
    [{port, Port}, {dir, Dir} | Config].

end_per_testcase(_TC, Config) ->
    _ = code:del_path(?config(dir, Config)),
    stop_world().

t_shipped_laws_keep_their_promises(_Config) ->
    [begin
        {Mod, Bin, _} = code:get_object_code(Mod),
        ?assertEqual({Mod, ok}, {Mod, uptimerl_law:check(Mod, Bin)}),
        [begin
            {ok, B} = uptimerl_law_compiler:compile_preset(Mod, 9, P),
            ?assertEqual({Mod, P, ok}, {Mod, P, uptimerl_law:check(Mod, B)})
         end || P <- uptimerl_law_compiler:presets(Mod)]
     end || Mod <- uptimerl_law_mgr:law_modules()],
    ?assertEqual(false, code:is_loaded(uptimerl_law_candidate)).

t_bad_laws_are_refused(Config) ->
    Cases = [
        {law_gravity, "max_carry() -> error(boom).", "max_carry() crashed"},
        {law_gravity, "max_carry() -> plenty.", "something of the wrong kind"},
        {law_gravity, "multiplier() -> -1.0.", "multiplier() answered -1.0"},
        {law_gravity, "max_carry() -> max_carry().", "did not answer in time"},
        {law_gravity, "max_carry() -> length(lists:seq(1, 1000000000)).", "stopped the check"},
        {law_gravity, "max_carry() -> exit({checked, ok}).", "max_carry() crashed"},
        {law_gravity, "max_carry() -> law_gravity:vsn() - 7.", "max_carry() answered -5"},
        {law_combat, "resolve_strike(A, D, _, _) -> {hit, A - D}.", "answered -"},
        {law_economy, "buy_price(P) -> P div 2.", "buy_price(0) answered 0"},
        {law_time, "phase(_) -> noon.", "wrong kind"},
        {law_speech, "format_speech(_, T, _) -> T.", "format_speech answered"},
        {law_weather, "announcement() -> <<27, \"[2J\">>.", "announcement() answered"}
    ],
    [begin
        plant(Config, Mod, 2, [Text]),
        {error, {refused, Why}} = uptimerl:upgrade_law(Mod),
        ?assertMatch({Text, _, {_, _}}, {Text, Why, binary:match(Why, list_to_binary(Said))}),
        ?assertEqual(1, Mod:vsn())
     end || {Mod, Text, Said} <- Cases],
    plant(Config, law_gravity, 2, [], [strip]),
    ?assertMatch({error, {refused, <<"it was compiled without debug_info", _/binary>>}}, uptimerl:upgrade_law(law_gravity)),
    ?assertMatch(#{law_upgrades := 0}, uptimerl_chronicle:stats()).

t_a_refusal_changes_nothing(Config) ->
    {A, B, Pids} = two(Config),
    Ledger = uptimerl_chronicle:law_ledger(),
    plant(Config, law_gravity, 2, ["max_carry() -> 0."]),
    {error, {refused, _}} = uptimerl:upgrade_law(law_gravity),
    ?assertEqual(Ledger, uptimerl_chronicle:law_ledger()),
    ?assertEqual(1, count("refused before it took effect")),
    still_playing(A, B, Pids, 1).

%% Each of these passes the questions and fails on a weight nobody asked about.
t_failure_on_probation_goes_back(Config) ->
    {A, B, Pids} = two(Config),
    Bad = [
        "apparent_weight(W) when W < 3; W > 20 -> W.",
        "apparent_weight(W) when W < 3; W > 20 -> W; apparent_weight(5) -> 5; apparent_weight(_) -> heavy.",
        "apparent_weight(W) when W < 3; W > 20 -> W; apparent_weight(5) -> 5; apparent_weight(W) -> -W."
    ],
    %% The first form must also survive the question about five stones.
    Bad1 = ["apparent_weight(5) -> 5; " ++ hd(Bad) | tl(Bad)],
    lists:foreach(
        fun({N, Text}) ->
            plant(Config, law_gravity, N + 1, [Text]),
            {ok, #{from := 1, to := To}} = uptimerl:upgrade_law(law_gravity),
            {ok, #{probation_ms := Left}} = uptimerl_law_mgr:inspect_law(law_gravity),
            ?assert(Left > 0),
            ?assertEqual(To, law_gravity:vsn()),
            ok = send_cmd(A, <<"weigh wrench">>),
            Told = recv_until(A, <<"did not hold, so the world has gone back to version 1 (normal)">>, 3000),
            ?assertMatch({_, _}, binary:match(Told, <<"law_gravity v1">>)),
            _ = recv_until(B, <<"gone back to version 1 (normal)">>, 3000),
            ?assertEqual({N, N}, {count("failed on probation"), count("Law law_gravity returned: v")}),
            still_playing(A, B, Pids, 1)
        end,
        lists:enumerate(Bad1)
    ).

t_many_failures_go_back_once(Config) ->
    plant(Config, law_gravity, 2, [bad_at_seven()]),
    {ok, _} = uptimerl:upgrade_law(law_gravity),
    Me = self(),
    [spawn_link(fun() -> Me ! {weight, uptimerl_law:call(law_gravity, apparent_weight, [7])} end) || _ <- lists:seq(1, 60)],
    [receive {weight, W} -> ?assertEqual(7, W) after 10000 -> ct:fail(no_answer) end || _ <- lists:seq(1, 60)],
    ?assertEqual({1, 1}, {count("failed on probation"), count("returned: v2 -> v1")}).

t_manager_restart_keeps_the_way_back(Config) ->
    plant(Config, law_gravity, 2, [bad_at_seven()]),
    {ok, _} = uptimerl:upgrade_law(law_gravity),
    restart_manager(),
    ?assertEqual(7, uptimerl_law:call(law_gravity, apparent_weight, [7])),
    ?assertEqual(1, law_gravity:vsn()),
    ?assertEqual(1, count("returned: v2 -> v1")).

%% The manager stops after the good code is back and before it is written down.
t_interrupted_return_is_finished(Config) ->
    {module, law_gravity} = code:ensure_loaded(law_gravity),
    {law_gravity, Good, _} = code:get_object_code(law_gravity),
    plant(Config, law_gravity, 2, [bad_at_seven()]),
    {ok, _} = uptimerl:upgrade_law(law_gravity),
    true = code:soft_purge(law_gravity),
    {module, law_gravity} = code:load_binary(law_gravity, "law_gravity.beam", Good),
    restart_manager(),
    wait_until(fun() -> count("returned: v2 -> v1") =:= 1 end),
    {ok, #{probation_ms := 0, vsn := 1}} = uptimerl_law_mgr:inspect_law(law_gravity),
    restart_manager(),
    ?assertEqual(1, count("returned: v2 -> v1")).

%% A process still inside the version before it. Going back would kill it.
t_no_safe_way_back_is_said_once(Config) ->
    Hold = "hold() -> receive stop -> ok after 100 -> hold() end.",
    plant(Config, law_gravity, 2, [Hold]),
    {ok, _} = uptimerl:upgrade_law(law_gravity),
    Linger = spawn(law_gravity, hold, []),
    plant(Config, law_gravity, 3, [bad_at_seven()]),
    {ok, _} = uptimerl:upgrade_law(law_gravity),
    [?assertError(function_clause, uptimerl_law:call(law_gravity, apparent_weight, [7])) || _ <- [1, 2, 3]],
    ?assertEqual(3, law_gravity:vsn()),
    ?assert(is_process_alive(Linger)),
    ?assertEqual({1, 0}, {count("because the version before it is still in use"), count("returned: v")}),
    Ref = monitor(process, Linger),
    Linger ! stop,
    receive {'DOWN', Ref, _, _, _} -> ok after 3000 -> ct:fail(linger) end.

t_probation_ends(Config) ->
    {A, B, Pids} = two(Config),
    Clock = whereis(uptimerl_clock),
    Supervisor = whereis(uptimerl_session_sup),
    plant(Config, law_time, 2, ["phase(20) -> error(late_fault); phase(_) -> dawn."]),
    {ok, _} = uptimerl:upgrade_law(law_time),
    {ok, #{probation_ms := 0}} = uptimerl_law_mgr:inspect_law(law_time),
    [ok = uptimerl_clock:tick_now() || _ <- lists:seq(1, 21)],
    ?assertEqual(day, uptimerl_clock:current_phase()),
    ?assertEqual(Clock, whereis(uptimerl_clock)),
    ?assertEqual(Supervisor, whereis(uptimerl_session_sup)),
    ?assertEqual({1, 1}, {law_time:vsn(), count("failed after probation")}),
    still_playing(A, B, Pids, 1).

t_version_numbers_are_not_reused(Config) ->
    plant(Config, law_gravity, 2, [bad_at_seven()]),
    {ok, _} = uptimerl:upgrade_law(law_gravity),
    7 = uptimerl_law:call(law_gravity, apparent_weight, [7]),
    1 = law_gravity:vsn(),
    restart_manager(),
    ?assertMatch({ok, #{from := 1, to := 3}}, uptimerl:shift_law(law_gravity, low_g)).

%% --- Helpers ---

bad_at_seven() ->
    "apparent_weight(W) when W =/= 7 -> W.".

two(Config) ->
    {ok, A} = connect_and_login(?config(port, Config), <<"Ada">>),
    {ok, B} = connect_and_login(?config(port, Config), <<"Bo">>),
    {A, B, pids()}.

pids() ->
    [begin {ok, #{pid := P}} = uptimerl_registry:lookup_session(N), P end || N <- [<<"Ada">>, <<"Bo">>]].

still_playing(A, B, Pids, Vsn) ->
    ?assertEqual(Pids, pids()),
    ?assertEqual(Vsn, law_gravity:vsn()),
    ok = send_cmd(A, <<"say still here">>),
    _ = recv_until(B, <<"Ada says: \"still here\"">>, 3000),
    ?assertMatch(#{restarts := 0}, uptimerl_chronicle:stats()).

count(Text) ->
    length([E || E <- uptimerl_chronicle:recent_events(50), string:find(E, Text) =/= nomatch]).

restart_manager() ->
    Old = whereis(uptimerl_law_mgr),
    exit(Old, kill),
    wait_until(fun() -> P = whereis(uptimerl_law_mgr), is_pid(P) andalso P =/= Old end),
    %% Answers only once it has caught up.
    _ = sys:get_state(uptimerl_law_mgr),
    ok.

plant(Config, Mod, Vsn, Texts) ->
    plant(Config, Mod, Vsn, Texts, [debug_info]).

%% The shipped law with some functions replaced or added.
plant(Config, Mod, Vsn, Texts, Opts) ->
    Ship = filename:join([code:lib_dir(uptimerl), "ebin", atom_to_list(Mod) ++ ".beam"]),
    {ok, {Mod, [{abstract_code, {raw_abstract_v1, Forms}}]}} = beam_lib:chunks(Ship, [abstract_code]),
    New = [form(T) || T <- [io_lib:format("vsn() -> ~b.", [Vsn]) | Texts]],
    Names = [{N, A} || {function, _, N, A, _} <- New],
    Kept = [F || F <- Forms, element(1, F) =/= eof, not lists:member(name(F), Names), not is_spec(F, Names)],
    {Head, Body} = lists:splitwith(fun(F) -> element(1, F) =:= attribute end, Kept),
    {ok, Mod, Bin} = compile:forms(Head ++ [{attribute, 1, export, Names}] ++ Body ++ New, Opts -- [strip]),
    ok = file:write_file(filename:join(?config(dir, Config), atom_to_list(Mod) ++ ".beam"), Bin).

name({function, _, N, A, _}) -> {N, A};
name(_) -> none.

is_spec({attribute, _, spec, {NA, _}}, Names) -> lists:member(NA, Names);
is_spec(_, _) -> false.

form(Text) ->
    {ok, Tokens, _} = erl_scan:string(lists:flatten(Text)),
    {ok, Form} = erl_parse:parse_form(Tokens),
    Form.
