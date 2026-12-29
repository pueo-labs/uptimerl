-module(uptimerl_survival_SUITE).

%% Fault-survival campaign and ratchet (#39).
%% Starts a loopback world on the retro profile with connected players, injects
%% one fault per class, judges survival by counted uptime answers and original
%% session process identity, prints "survived N of M", and fails CI if any
%% class listed in survival_ratchet.config drops.

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-import(uptimerl_test_client, [
    start_world/1, stop_world/0, connect_and_login/2,
    wait_until/1, wait_new_mob_pid/3, wait_new_room_pid/3
]).

-define(PLAYERS, 16).
-define(CORE_SERVICES, [
    {service_law_mgr, uptimerl_law_mgr},
    {service_vote, uptimerl_vote},
    {service_traces, uptimerl_traces},
    {service_gate, uptimerl_gate},
    {service_resume, uptimerl_resume},
    {service_listener, uptimerl_listener},
    {service_clock, uptimerl_clock},
    {service_registry, uptimerl_registry},
    {service_chronicle, uptimerl_chronicle},
    {service_store, uptimerl_store}
]).

-export([all/0, init_per_testcase/2, end_per_testcase/2]).
-export([
    t_fault_survival_campaign_and_ratchet/1,
    t_ratchet_detects_drop/1,
    t_registry_restart_keeps_who_rooms_and_monitors/1,
    t_clock_restart_preserves_tick_and_announces/1,
    t_traces_budget_exhaustion_keeps_app_and_uptime/1
]).

all() ->
    [
        t_fault_survival_campaign_and_ratchet,
        t_ratchet_detects_drop,
        t_registry_restart_keeps_who_rooms_and_monitors,
        t_clock_restart_preserves_tick_and_announces,
        t_traces_budget_exhaustion_keeps_app_and_uptime
    ].

init_per_testcase(_TC, Config) ->
    Config.

end_per_testcase(_TC, _Config) ->
    stop_world().

t_fault_survival_campaign_and_ratchet(Config) ->
    StartMs = erlang:monotonic_time(millisecond),
    Classes = fault_classes(),
    Results = [run_class(Class, Config) || Class <- Classes],
    ElapsedMs = erlang:monotonic_time(millisecond) - StartMs,

    Survived = [Class || #{class := Class, survived := true} <- Results],
    CoreNames = [C || {C, _} <- ?CORE_SERVICES],
    CoreSurvived = [Class || #{class := Class, survived := true} <- Results, lists:member(Class, CoreNames)],

    Report = format_report(Results, length(Survived), length(Results), length(CoreSurvived), length(CoreNames), ElapsedMs),
    ct:pal("~s", [Report]),
    ok = write_report(Config, Report),

    Ratchet = load_ratchet(),
    ok = assert_ratchet(Ratchet, Results).

t_ratchet_detects_drop(_Config) ->
    Results = [
        #{class => service_law_mgr, survived => true, kept => 16, expected => 16},
        #{class => service_vote, survived => false, kept => 0, expected => 16}
    ],
    ?assertEqual(ok, check_ratchet([service_law_mgr], Results)),
    ?assertEqual({regression, [service_vote]}, check_ratchet([service_law_mgr, service_vote], Results)),
    ?assertEqual({missing_classes, [unknown_class]}, check_ratchet([unknown_class], Results)).

t_registry_restart_keeps_who_rooms_and_monitors(_Config) ->
    Port = start_world([]),
    Clients = login_players(Port, 4),
    BeforeWho = [N || #{name := N} <- uptimerl_registry:who()],
    BeforeRooms = length(uptimerl_registry:all_rooms()),
    ?assertEqual(4, length(BeforeWho)),
    ?assertEqual(12, BeforeRooms),
    OldReg = whereis(uptimerl_registry),
    exit(OldReg, kill),
    wait_service_restarted(uptimerl_registry, OldReg),
    ?assertEqual(BeforeWho, [N || #{name := N} <- uptimerl_registry:who()]),
    ?assertEqual(BeforeRooms, length(uptimerl_registry:all_rooms())),
    [{FirstName, FirstSock, FirstPid, _FirstLine} | Rest] = Clients,
    ok = gen_tcp:send(FirstSock, <<"look\r\n">>),
    LookOut = uptimerl_test_client:recv_until(FirstSock, <<"The Brass Gate">>, 5000),
    ?assertEqual(nomatch, binary:match(LookOut, <<"shimmers">>)),
    %% Rebuilt monitors must still remove a session that exits after registry restart.
    MRef = monitor(process, FirstPid),
    ok = gen_tcp:send(FirstSock, <<"quit\r\n">>),
    receive {'DOWN', MRef, process, FirstPid, _} -> ok after 5000 -> ct:fail(quit_hung) end,
    _ = gen_tcp:close(FirstSock),
    wait_until(fun() -> uptimerl_registry:lookup_session(FirstName) =:= error end),
    ?assertEqual(3, length(uptimerl_registry:who())),
    close_clients(Rest),
    stop_world().

t_clock_restart_preserves_tick_and_announces(_Config) ->
    Port = start_world([]),
    Clients = login_players(Port, 2),
    %% Advance past dawn (ticks 1..3 are dawn; tick 4 enters day).
    [ok = uptimerl_clock:tick_now() || _ <- lists:seq(1, 5)],
    PhaseBefore = uptimerl_clock:current_phase(),
    ?assertNotEqual(dawn, PhaseBefore),
    OldClock = whereis(uptimerl_clock),
    exit(OldClock, kill),
    wait_service_restarted(uptimerl_clock, OldClock),
    ?assertEqual(PhaseBefore, uptimerl_clock:current_phase()),
    wait_until(fun() -> maps:get(restarts, uptimerl_chronicle:stats()) >= 1 end),
    Res = measure(service_clock, Clients, 2),
    ?assertMatch(#{survived := true, kept := 2}, Res),
    close_clients(Clients),
    stop_world().

t_traces_budget_exhaustion_keeps_app_and_uptime(_Config) ->
    Port = start_world([]),
    Clients = login_players(Port, 4),
    SupPid = whereis(uptimerl_sup),
    #{uptime_ms := UptimeBefore} = uptimerl_chronicle:stats(),
    MRef = monitor(process, SupPid),
    exhaust_restart_budget(SupPid, MRef, 10),
    ?assertEqual(SupPid, whereis(uptimerl_sup)),
    ?assertEqual(undefined, whereis(uptimerl_traces)),
    #{uptime_ms := UptimeAfter} = uptimerl_chronicle:stats(),
    ?assert(UptimeAfter >= UptimeBefore),
    Res = measure(restart_budget_exhausted, Clients, 4),
    ?assertMatch(#{survived := true, kept := 4}, Res),
    [{_, Sock, _, _} | _] = Clients,
    ok = gen_tcp:send(Sock, <<"look\r\n">>),
    _ = uptimerl_test_client:recv_until(Sock, <<"The Brass Gate">>, 5000),
    close_clients(Clients),
    stop_world().

%% --- Fault classes ---

fault_classes() ->
    [
        {service, Class, Name} || {Class, Name} <- ?CORE_SERVICES
    ] ++ [
        {sup_region, sup_region_switchyard, uptimerl_region_sup_switchyard, switchyard_gate},
        {sup_top, sup_world, uptimerl_world_sup},
        {sup_top, sup_session, uptimerl_session_sup},
        {room, room_crash, switchyard_gate},
        {mob, mob_crash, paradox_golem},
        {session, single_session_crash},
        {law_after_probation, law_fault_after_probation},
        {budget, restart_budget_exhausted}
    ].

run_class({service, Class, RegName}, _Config) ->
    Port = start_world([]),
    _ = sys:get_state(uptimerl_law_mgr),
    Clients = login_players(Port, ?PLAYERS),
    Target = whereis(RegName),
    true = is_pid(Target),
    exit(Target, kill),
    wait_service_restarted(RegName, Target),
    Res = measure(Class, Clients, ?PLAYERS),
    close_clients(Clients),
    stop_world(),
    Res;

run_class({sup_region, Class, SupName, RoomId}, _Config) ->
    Port = start_world([]),
    Clients = login_players(Port, ?PLAYERS),
    OldSup = whereis(SupName),
    {ok, OldRoom} = uptimerl_registry:lookup_room(RoomId),
    true = is_pid(OldSup),
    exit(OldSup, kill),
    wait_until(fun() ->
        NewSup = whereis(SupName),
        is_pid(NewSup) andalso NewSup =/= OldSup
    end),
    _ = wait_new_room_pid(RoomId, OldRoom, 100),
    Res = measure(Class, Clients, ?PLAYERS),
    close_clients(Clients),
    stop_world(),
    Res;

run_class({sup_top, sup_session, uptimerl_session_sup}, _Config) ->
    Port = start_world([]),
    _ = sys:get_state(uptimerl_law_mgr),
    Clients = login_players(Port, ?PLAYERS),
    Target = whereis(uptimerl_session_sup),
    true = is_pid(Target),
    exit(Target, kill),
    wait_until(fun() ->
        NewSup = whereis(uptimerl_session_sup),
        is_pid(NewSup) andalso NewSup =/= Target
    end),
    wait_all_recovered(Clients),
    Res = measure_recovered(sup_session, Clients, ?PLAYERS),
    close_clients(Clients),
    stop_world(),
    Res;

run_class({sup_top, Class, SupName}, _Config) ->
    Port = start_world([]),
    _ = sys:get_state(uptimerl_law_mgr),
    Clients = login_players(Port, ?PLAYERS),
    OldRoom =
        case SupName of
            uptimerl_world_sup ->
                {ok, R} = uptimerl_registry:lookup_room(switchyard_gate),
                R;
            _ ->
                undefined
        end,
    Target = whereis(SupName),
    true = is_pid(Target),
    exit(Target, kill),
    wait_until(fun() ->
        NewSup = whereis(SupName),
        is_pid(NewSup) andalso NewSup =/= Target
    end),
    _ = case OldRoom of
        undefined -> ok;
        _ -> wait_new_room_pid(switchyard_gate, OldRoom, 100)
    end,
    Res = measure(Class, Clients, ?PLAYERS),
    close_clients(Clients),
    stop_world(),
    Res;

run_class({room, Class, RoomId}, _Config) ->
    Port = start_world([]),
    Clients = login_players(Port, ?PLAYERS),
    {ok, OldRoom} = uptimerl_registry:lookup_room(RoomId),
    exit(OldRoom, kill),
    _ = wait_new_room_pid(RoomId, OldRoom, 100),
    Res = measure(Class, Clients, ?PLAYERS),
    close_clients(Clients),
    stop_world(),
    Res;

run_class({mob, Class, MobId}, _Config) ->
    Port = start_world([]),
    Clients = login_players(Port, ?PLAYERS),
    {ok, OldMob} = uptimerl_registry:lookup_mob(MobId),
    exit(OldMob, kill),
    _ = wait_new_mob_pid(MobId, OldMob, 100),
    Res = measure(Class, Clients, ?PLAYERS),
    close_clients(Clients),
    stop_world(),
    Res;

run_class({session, Class}, _Config) ->
    Port = start_world([]),
    Clients = login_players(Port, ?PLAYERS),
    [{VictimName, VictimSock, VictimPid, VictimLine} | Rest] = Clients,
    MRef = monitor(process, VictimPid),
    exit(VictimPid, kill),
    receive {'DOWN', MRef, process, VictimPid, _} -> ok after 3000 -> ct:fail(victim_alive) end,
    wait_all_recovered([{VictimName, VictimSock, VictimPid, VictimLine}]),
    VictimOk = probe_recovered_client(VictimName, VictimSock, VictimPid, VictimLine),
    RestRes = measure(Class, Rest, length(Rest)),
    Kept = maps:get(kept, RestRes) + case VictimOk of true -> 1; false -> 0 end,
    Res = #{
        class => Class,
        kept => Kept,
        expected => ?PLAYERS,
        survived => (Kept =:= ?PLAYERS)
    },
    close_clients(Clients),
    stop_world(),
    Res;

run_class({law_after_probation, Class}, Config) ->
    Dir = filename:join(?config(priv_dir, Config), "survival_law_fault"),
    ok = filelib:ensure_path(Dir),
    true = code:add_patha(Dir),
    try
        Port = start_world([{law_probation_ms, 0}]),
        _ = sys:get_state(uptimerl_law_mgr),
        Clients = login_players(Port, ?PLAYERS),
        plant_law(Dir, law_time, 2, ["phase(20) -> error(late_fault); phase(_) -> dawn."]),
        {ok, _} = uptimerl:upgrade_law(law_time),
        {ok, #{probation_ms := 0}} = uptimerl_law_mgr:inspect_law(law_time),
        [ok = uptimerl_clock:tick_now() || _ <- lists:seq(1, 21)],
        Res = measure(Class, Clients, ?PLAYERS),
        close_clients(Clients),
        Res
    after
        _ = code:del_path(Dir),
        stop_world()
    end;

run_class({budget, Class}, _Config) ->
    Port = start_world([]),
    Clients = login_players(Port, ?PLAYERS),
    SupPid = whereis(uptimerl_sup),
    MRef = monitor(process, SupPid),
    exhaust_restart_budget(SupPid, MRef, 10),
    Res = measure(Class, Clients, ?PLAYERS),
    close_clients(Clients),
    stop_world(),
    Res.

%% --- Helpers ---

wait_service_restarted(RegName, OldPid) ->
    wait_until(fun() ->
        P = whereis(RegName),
        is_pid(P) andalso P =/= OldPid andalso
            try
                _ = sys:get_state(P, 2000),
                true
            catch
                _:_ -> false
            end
    end),
    ok.

exhaust_restart_budget(_SupPid, _MRef, 0) ->
    ct:fail(budget_not_exhausted);
exhaust_restart_budget(SupPid, MRef, Left) ->
    receive
        {'DOWN', MRef, process, SupPid, _} ->
            ok
    after 0 ->
        case whereis(uptimerl_traces) of
            Pid when is_pid(Pid) ->
                exit(Pid, kill),
                case wait_traces_restarted_or_stopped(Pid, SupPid, MRef, 50) of
                    stopped -> ok;
                    restarted -> exhaust_restart_budget(SupPid, MRef, Left - 1)
                end;
            undefined ->
                case child_stopped(uptimerl_traces) of
                    true ->
                        ok;
                    false ->
                        receive
                            {'DOWN', MRef, process, SupPid, _} -> ok
                        after 20 ->
                            exhaust_restart_budget(SupPid, MRef, Left)
                        end
                end
        end
    end.

wait_traces_restarted_or_stopped(_Old, _SupPid, _MRef, 0) ->
    stopped;
wait_traces_restarted_or_stopped(Old, SupPid, MRef, Tries) ->
    receive
        {'DOWN', MRef, process, SupPid, _} ->
            self() ! {'DOWN', MRef, process, SupPid, down},
            stopped
    after 0 ->
        case whereis(uptimerl_traces) of
            New when is_pid(New), New =/= Old ->
                restarted;
            undefined ->
                case child_stopped(uptimerl_traces) of
                    true ->
                        stopped;
                    false ->
                        timer:sleep(10),
                        wait_traces_restarted_or_stopped(Old, SupPid, MRef, Tries - 1)
                end;
            _ ->
                timer:sleep(10),
                wait_traces_restarted_or_stopped(Old, SupPid, MRef, Tries - 1)
        end
    end.

child_stopped(ChildId) ->
    try supervisor:which_children(uptimerl_sup) of
        Children ->
            case lists:keyfind(ChildId, 1, Children) of
                {ChildId, undefined, _, _} -> true;
                _ -> false
            end
    catch
        _:_ -> true
    end.

login_players(Port, Count) ->
    %% Log in sequentially so loopback connections never burst past the
    %% listener's default TCP backlog (5) on small Linux CI runners.
    [
        begin
            Name = <<"Surv", (integer_to_binary(I))/binary>>,
            {ok, Sock} = connect_and_login(Port, Name),
            {ok, #{pid := Pid}} = uptimerl_registry:lookup_session(Name),
            #{line := LinePid} = sys:get_state(Pid),
            {Name, Sock, Pid, LinePid}
        end
        || I <- lists:seq(1, Count)
    ].

measure(Class, Clients, Expected) ->
    Parent = self(),
    Refs = [
        begin
            Ref = make_ref(),
            spawn_link(fun() ->
                Parent ! {probe, Ref, probe_client(Name, Sock, OrigPid)}
            end),
            Ref
        end
        || {Name, Sock, OrigPid, _LinePid} <- Clients
    ],
    Answers = [receive {probe, Ref, Ok} -> Ok after 8000 -> false end || Ref <- Refs],
    Kept = length([ok || true <- Answers]),
    #{
        class => Class,
        kept => Kept,
        expected => Expected,
        survived => (Kept =:= Expected)
    }.

measure_recovered(Class, Clients, Expected) ->
    Parent = self(),
    Refs = [
        begin
            Ref = make_ref(),
            spawn_link(fun() ->
                Parent ! {probe, Ref, probe_recovered_client(Name, Sock, OrigPid, LinePid)}
            end),
            Ref
        end
        || {Name, Sock, OrigPid, LinePid} <- Clients
    ],
    Answers = [receive {probe, Ref, Ok} -> Ok after 8000 -> false end || Ref <- Refs],
    Kept = length([ok || true <- Answers]),
    #{
        class => Class,
        kept => Kept,
        expected => Expected,
        survived => (Kept =:= Expected)
    }.

wait_all_recovered(Clients) ->
    wait_until(fun() ->
        lists:all(
            fun({Name, _Sock, OrigPid, LinePid}) ->
                is_process_alive(LinePid) andalso
                    case uptimerl_registry:lookup_session(Name) of
                        {ok, #{pid := NewPid}} when NewPid =/= OrigPid ->
                            is_process_alive(NewPid);
                        _ ->
                            false
                    end
            end,
            Clients
        )
    end).

probe_recovered_client(Name, Sock, OrigPid, LinePid) ->
    case is_process_alive(LinePid) andalso recovered_registered_pid(Name, OrigPid, LinePid) of
        false ->
            false;
        true ->
            case gen_tcp:send(Sock, <<"uptime\r\n">>) of
                ok ->
                    recv_uptime(Sock, erlang:monotonic_time(millisecond) + 5000, <<>>) andalso
                        is_process_alive(LinePid) andalso
                        recovered_registered_pid(Name, OrigPid, LinePid);
                {error, _} ->
                    false
            end
    end.

recovered_registered_pid(Name, OrigPid, LinePid) ->
    try uptimerl_registry:lookup_session(Name) of
        {ok, #{pid := NewPid}} when NewPid =/= OrigPid ->
            is_process_alive(NewPid) andalso
                (maps:get(line, sys:get_state(NewPid, 2000), undefined) =:= LinePid);
        _ ->
            false
    catch
        _:_ -> false
    end.

probe_client(Name, Sock, OrigPid) ->
    case is_process_alive(OrigPid) andalso same_registered_pid(Name, OrigPid) of
        false ->
            false;
        true ->
            case gen_tcp:send(Sock, <<"uptime\r\n">>) of
                ok ->
                    recv_uptime(Sock, erlang:monotonic_time(millisecond) + 5000, <<>>) andalso
                        is_process_alive(OrigPid) andalso
                        same_registered_pid(Name, OrigPid);
                {error, _} ->
                    false
            end
    end.

same_registered_pid(Name, OrigPid) ->
    try uptimerl_registry:lookup_session(Name) of
        {ok, #{pid := OrigPid}} -> true;
        _ -> false
    catch
        _:_ -> false
    end.

recv_uptime(Sock, Deadline, Acc) ->
    case binary:match(Acc, <<"UPTIME BADGE">>) of
        {_, _} ->
            true;
        nomatch ->
            Rem = Deadline - erlang:monotonic_time(millisecond),
            case Rem =< 0 of
                true ->
                    false;
                false ->
                    case gen_tcp:recv(Sock, 0, min(Rem, 250)) of
                        {ok, Chunk} -> recv_uptime(Sock, Deadline, <<Acc/binary, Chunk/binary>>);
                        {error, timeout} -> recv_uptime(Sock, Deadline, Acc);
                        {error, _} -> false
                    end
            end
    end.

close_clients(Clients) ->
    lists:foreach(fun({_Name, Sock, _Pid, _LinePid}) -> _ = gen_tcp:close(Sock) end, Clients).

load_ratchet() ->
    Beam = code:which(?MODULE),
    Candidates = [
        filename:join(filename:dirname(Beam), "survival_ratchet.config"),
        filename:join(["apps", "uptimerl", "test", "survival_ratchet.config"])
    ],
    case [P || P <- Candidates, filelib:is_regular(P)] of
        [Path | _] ->
            {ok, Terms} = file:consult(Path),
            proplists:get_value(must_survive, Terms, []);
        [] ->
            ct:fail({missing_ratchet_file, Candidates})
    end.

assert_ratchet(MustSurvive, Results) ->
    case check_ratchet(MustSurvive, Results) of
        ok -> ok;
        Reason -> ct:fail({survival_ratchet_failed, Reason})
    end.

check_ratchet(MustSurvive, Results) ->
    ByClass = maps:from_list([{C, S} || #{class := C, survived := S} <- Results]),
    Missing = [C || C <- MustSurvive, not maps:is_key(C, ByClass)],
    case Missing of
        [_ | _] ->
            {missing_classes, Missing};
        [] ->
            Dropped = [C || C <- MustSurvive, maps:get(C, ByClass) =/= true],
            case Dropped of
                [] -> ok;
                _ -> {regression, Dropped}
            end
    end.

format_report(Results, SurvivedN, TotalM, CoreN, CoreM, ElapsedMs) ->
    Header = io_lib:format(
        "survived ~p of ~p (core services: ~p of ~p, ~p players/class, ~.2fs)~n",
        [SurvivedN, TotalM, CoreN, CoreM, ?PLAYERS, ElapsedMs / 1000]
    ),
    Rows = [
        io_lib:format("  ~-28s ~s (~p/~p)~n", [
            Class,
            case Ok of true -> "SURVIVED"; false -> "LOST" end,
            Kept,
            Expected
        ])
        || #{class := Class, survived := Ok, kept := Kept, expected := Expected} <- Results
    ],
    lists:flatten([Header | Rows]).

write_report(Config, Report) ->
    PrivPath = filename:join(?config(priv_dir, Config), "survival_score.txt"),
    ok = file:write_file(PrivPath, Report),
    case os:getenv("UPTIMERL_SURVIVAL_REPORT") of
        false -> ok;
        "" -> ok;
        OutPath ->
            ok = filelib:ensure_dir(OutPath),
            file:write_file(OutPath, Report)
    end.

plant_law(Dir, Mod, Vsn, Texts) ->
    Ship = filename:join([code:lib_dir(uptimerl), "ebin", atom_to_list(Mod) ++ ".beam"]),
    {ok, {Mod, [{abstract_code, {raw_abstract_v1, Forms}}]}} = beam_lib:chunks(Ship, [abstract_code]),
    New = [form(T) || T <- [io_lib:format("vsn() -> ~b.", [Vsn]) | Texts]],
    Names = [{N, A} || {function, _, N, A, _} <- New],
    Kept = [F || F <- Forms, element(1, F) =/= eof, not lists:member(name(F), Names), not is_spec(F, Names)],
    {Head, Body} = lists:splitwith(fun(F) -> element(1, F) =:= attribute end, Kept),
    {ok, Mod, Bin} = compile:forms(Head ++ [{attribute, 1, export, Names}] ++ Body ++ New, [debug_info]),
    ok = file:write_file(filename:join(Dir, atom_to_list(Mod) ++ ".beam"), Bin).

name({function, _, N, A, _}) -> {N, A};
name(_) -> none.

is_spec({attribute, _, spec, {NA, _}}, Names) -> lists:member(NA, Names);
is_spec(_, _) -> false.

form(Text) ->
    {ok, Tokens, _} = erl_scan:string(lists:flatten(Text)),
    {ok, Form} = erl_parse:parse_form(Tokens),
    Form.
