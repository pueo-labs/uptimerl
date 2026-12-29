-module(uptimerl_recovery_SUITE).

%% Movement and law upgrades that are interrupted partway. Rooms and the law
%% manager are stopped at chosen points, never by racing a timer.

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-import(uptimerl_test_client, [
    connect_and_login/2, send_cmd/2, quit_client/1, recv_until/3, wait_until/1
]).

-export([all/0, init_per_testcase/2, end_per_testcase/2]).
-export([
    t_move_while_destination_down/1,
    t_move_survives_room_crash_at_every_step/1,
    t_follow_while_destination_down/1,
    t_commands_while_own_room_down/1,
    t_reconstruction_without_waiting/1,
    t_old_session_exit_keeps_new_namesake/1,
    t_opened_passage_survives_restart/1,
    t_crashed_session_frees_its_slot/1,
    t_upgrade_interrupted_before_record/1,
    t_upgrade_interrupted_while_recording/1,
    t_refused_upgrade_changes_nothing/1,
    t_retry_does_not_reapply/1
]).

all() ->
    [F || {F, 1} <- ?MODULE:module_info(exports), lists:prefix("t_", atom_to_list(F))].

init_per_testcase(_TC, Config) ->
    [{port, uptimerl_test_client:start_world()} | Config].

end_per_testcase(_TC, _Config) ->
    uptimerl_test_client:stop_world().

%% #2: refusal keeps the session, its socket and its one membership.
t_move_while_destination_down(Config) ->
    {ok, Sock} = connect_and_login(?config(port, Config), <<"Walker">>),
    Pid = session_pid(<<"Walker">>),
    stop_room(switchyard, hearth_tavern),

    ok = send_cmd(Sock, <<"w">>),
    _ = recv_until(Sock, <<"still where you were">>, 3000),
    ?assertEqual([switchyard_gate], located(<<"Walker">>)),
    ?assertEqual(Pid, session_pid(<<"Walker">>)),

    start_room(switchyard, hearth_tavern),
    ok = send_cmd(Sock, <<"w">>),
    _ = recv_until(Sock, <<"The Hearth and Relay Tavern">>, 3000),
    ?assertEqual([hearth_tavern], located(<<"Walker">>)),
    ?assertEqual(Pid, session_pid(<<"Walker">>)),
    ok = quit_client(Sock).

%% #2: crash either room at every boundary. This process plays the session.
t_move_survives_room_crash_at_every_step(_Config) ->
    From = switchyard_gate,
    Dest = hearth_tavern,
    Cases = [{Step, Room} || Step <- [probed, committed, entered, left], Room <- [From, Dest]],
    lists:foreach(
        fun({{Step, Room}, N}) ->
            Name = <<"Mover", (integer_to_binary(N))/binary>>,
            ok = uptimerl_registry:register_session(Name, From, self()),
            {ok, _} = uptimerl_room:enter(From, Name, self()),
            {ok, _} = uptimerl_presence:move(Name, From, Dest, fun
                (S) when S =:= Step -> crash_room(Room);
                (_) -> ok
            end),
            lists:foreach(fun wait_room/1, [From, Dest]),
            ?assertEqual({Step, Room, [Dest]}, {Step, Room, located(Name)}),
            ok = uptimerl_room:leave(Dest, Name),
            ok = uptimerl_registry:unregister_session(Name)
        end,
        lists:zip(Cases, lists:seq(1, length(Cases)))
    ).

%% #2: a follower gets one notice per committed move and none for a refusal.
t_follow_while_destination_down(Config) ->
    Port = ?config(port, Config),
    {ok, Lead} = connect_and_login(Port, <<"Lead">>),
    {ok, Tail} = connect_and_login(Port, <<"Tail">>),
    ok = send_cmd(Tail, <<"follow Lead">>),
    _ = recv_until(Tail, <<"begin following Lead">>, 3000),

    stop_room(switchyard, hearth_tavern),
    ok = send_cmd(Lead, <<"w">>),
    _ = recv_until(Lead, <<"still where you were">>, 3000),
    start_room(switchyard, hearth_tavern),
    ok = send_cmd(Lead, <<"w">>),
    _ = recv_until(Lead, <<"The Hearth and Relay Tavern">>, 3000),

    Out = recv_until(Tail, <<"PLAYERS">>, 3000, <<"You follow Lead west">>),
    ?assertEqual(1, length(binary:matches(Out, <<"You follow Lead west">>))),
    ?assertEqual([hearth_tavern], located(<<"Tail">>)),
    ok = quit_client(Lead),
    ok = quit_client(Tail).

%% #2: ordinary commands during the outage answer instead of ending the session.
t_commands_while_own_room_down(Config) ->
    {ok, Sock} = connect_and_login(?config(port, Config), <<"Patient">>),
    Pid = session_pid(<<"Patient">>),
    stop_room(switchyard, switchyard_gate),
    Cmds = [<<"say hi">>, <<"emote waits">>, <<"shout hey">>, <<"where">>, <<"drop ale">>, <<"n">>],
    lists:foreach(
        fun(Cmd) ->
            ok = send_cmd(Sock, Cmd),
            _ = recv_until(Sock, <<"You are still here">>, 3000)
        end,
        Cmds
    ),
    start_room(switchyard, switchyard_gate),
    ?assertEqual(Pid, session_pid(<<"Patient">>)),
    ?assertEqual([switchyard_gate], located(<<"Patient">>)),
    ok = send_cmd(Sock, <<"i">>),
    _ = recv_until(Sock, <<"phosphor ale">>, 3000),
    ok = quit_client(Sock).

%% #2: a real crash with the next command already on its way.
t_reconstruction_without_waiting(Config) ->
    {ok, Sock} = connect_and_login(?config(port, Config), <<"Hasty">>),
    {ok, Room} = uptimerl_registry:lookup_room(switchyard_gate),
    exit(Room, crash),
    ok = send_cmd(Sock, <<"say no pause">>),
    _ = recv_until(Sock, <<"reconstructed by the Loom">>, 3000),
    ok = send_cmd(Sock, <<"w">>),
    _ = recv_until(Sock, <<"The Hearth and Relay Tavern">>, 3000),
    ?assertEqual([hearth_tavern], located(<<"Hasty">>)),
    ok = quit_client(Sock).

%% A room once kept watching sessions that had left, so an old session's exit
%% could evict a newer player who had taken the same name.
t_old_session_exit_keeps_new_namesake(_Config) ->
    Parent = self(),
    Old = spawn(fun() ->
        {ok, _} = uptimerl_room:enter(switchyard_gate, <<"Sam">>, self()),
        ok = uptimerl_room:leave(switchyard_gate, <<"Sam">>),
        Parent ! left,
        receive stop -> ok end
    end),
    receive left -> ok after 3000 -> ct:fail(no_leave) end,
    {ok, _} = uptimerl_room:enter(switchyard_gate, <<"Sam">>, self()),
    MRef = monitor(process, Old),
    Old ! stop,
    receive {'DOWN', MRef, _, _, _} -> ok after 3000 -> ct:fail(no_exit) end,
    ?assert(lists:member(<<"Sam">>, players(switchyard_gate))).

t_opened_passage_survives_restart(Config) ->
    {ok, Sock} = connect_and_login(?config(port, Config), <<"Plumber">>),
    ok = send_cmd(Sock, <<"s; d; turn valve">>),
    _ = recv_until(Sock, <<"There is now a room to the north">>, 3000),
    crash_room(sunken_cistern),
    wait_room(sunken_cistern),
    ok = send_cmd(Sock, <<"n">>),
    _ = recv_until(Sock, <<"The Loom Sanctum">>, 3000),
    ok = quit_client(Sock).

t_crashed_session_frees_its_slot(Config) ->
    application:set_env(uptimerl, activate_ms, 100),
    {ok, Sock} = connect_and_login(?config(port, Config), <<"Crasher">>),
    OldPid = session_pid(<<"Crasher">>),
    exit(OldPid, crash),
    wait_until(fun() ->
        case uptimerl_registry:lookup_session(<<"Crasher">>) of
            {ok, #{pid := NewPid}} -> NewPid =/= OldPid andalso is_process_alive(NewPid);
            _ -> false
        end
    end),
    ok = send_cmd(Sock, <<"look">>),
    _ = recv_until(Sock, <<"The Brass Gate">>, 3000),
    ok = gen_tcp:close(Sock),
    wait_until(fun() ->
        supervisor:which_children(uptimerl_session_sup) =:= [] andalso
            supervisor:which_children(uptimerl_line_sup) =:= []
    end).

%% #3: new code is in force, and nothing was recorded or announced.
t_upgrade_interrupted_before_record(Config) ->
    {S1, S2} = two_sessions(Config),
    {ok, Bin} = uptimerl_law_compiler:compile_preset(law_gravity, 2, low_g),
    true = code:soft_purge(law_gravity),
    {module, law_gravity} = code:load_binary(law_gravity, "law_gravity.beam", Bin),
    ?assertMatch({ok, #{vsn := 2, recorded := false}}, uptimerl_law_mgr:inspect_law(law_gravity)),
    ?assertMatch(#{law_upgrades := 0}, uptimerl_chronicle:stats()),

    kill_law_mgr(),
    wait_until(fun() -> law_settled(law_gravity) end),
    assert_one_transition(S1, S2).

%% #3: the manager dies after the load, while its record is still in flight.
t_upgrade_interrupted_while_recording(Config) ->
    {S1, S2} = two_sessions(Config),
    ok = sys:suspend(uptimerl_chronicle),
    Parent = self(),
    _ = spawn(fun() -> Parent ! {result, uptimerl:shift_law(law_gravity, low_g)} end),
    wait_until(fun() -> law_gravity:vsn() =:= 2 end),
    kill_law_mgr(),
    ok = sys:resume(uptimerl_chronicle),
    receive {result, R} -> ?assertEqual({error, interrupted}, R) after 5000 -> ct:fail(no_reply) end,
    wait_until(fun() -> law_settled(law_gravity) end),
    assert_one_transition(S1, S2).

%% #3: refusal before the load leaves version, ledger and notices alone.
t_refused_upgrade_changes_nothing(Config) ->
    {ok, Sock} = connect_and_login(?config(port, Config), <<"Quiet">>),
    Mod = law_test_linger,
    uptimerl_test_client:compile_and_load_linger_mod(Mod, 1),
    Linger = spawn(Mod, hold, []),
    uptimerl_test_client:compile_and_load_linger_mod(Mod, 2),
    Ledger = uptimerl_chronicle:law_ledger(),
    Events = uptimerl_chronicle:recent_events(50),
    {error, {lingering_processes, [Linger]}} = uptimerl:upgrade_law(Mod),
    ?assertEqual(2, Mod:vsn()),
    ?assertEqual(Ledger, uptimerl_chronicle:law_ledger()),
    ?assertEqual(Events, uptimerl_chronicle:recent_events(50)),
    ok = send_cmd(Sock, <<"i">>),
    ?assertEqual(nomatch, binary:match(recv_until(Sock, <<"Pack:">>, 3000), <<"test">>)),
    MRef = monitor(process, Linger),
    Linger ! stop,
    receive {'DOWN', MRef, _, _, _} -> ok after 3000 -> ct:fail(linger) end,
    true = code:soft_purge(Mod),
    true = code:delete(Mod),
    true = code:soft_purge(Mod),
    ok = quit_client(Sock).

t_retry_does_not_reapply(_Config) ->
    {ok, #{from := 1, to := 2}} = uptimerl:shift_law(law_gravity, low_g),
    ?assertMatch({ok, #{to := 2, unchanged := true}}, uptimerl:shift_law(law_gravity, low_g)),
    ?assertMatch({ok, #{to := 1, unchanged := true}}, uptimerl:upgrade_law(law_weather)),
    ?assertMatch(#{law_upgrades := 1}, uptimerl_chronicle:stats()).

%% Helpers
two_sessions(Config) ->
    Port = ?config(port, Config),
    {ok, S1} = connect_and_login(Port, <<"WitnessA">>),
    {ok, S2} = connect_and_login(Port, <<"WitnessB">>),
    {S1, S2}.

assert_one_transition(S1, S2) ->
    #{law_upgrades := 1, law_history := [Entry]} = uptimerl_chronicle:stats(),
    ?assertMatch(#{module := law_gravity, from := 1, to := 2, profile := low_g}, Entry),
    _ = recv_until(S1, <<"Gravity is now version 2 (low_g)">>, 3000),
    _ = recv_until(S2, <<"Gravity is now version 2 (low_g)">>, 3000),
    %% A gameplay action and the law listing agree on the version in force.
    ok = send_cmd(S1, <<"weigh blade">>),
    _ = recv_until(S1, <<"law_gravity v2 low_g">>, 3000),
    ok = send_cmd(S2, <<"laws">>),
    Laws = recv_until(S2, <<"law_time">>, 3000),
    ?assertNotEqual(nomatch, re:run(Laws, "law_gravity +v2")),
    ?assertEqual(nomatch, binary:match(Laws, <<"not yet in the chronicle">>)),
    %% A second restart and a retry add nothing.
    kill_law_mgr(),
    wait_until(fun() -> law_settled(law_gravity) end),
    ?assertMatch({ok, #{unchanged := true}}, uptimerl:shift_law(law_gravity, low_g)),
    ?assertMatch(#{law_upgrades := 1}, uptimerl_chronicle:stats()),
    ok = send_cmd(S1, <<"say still here">>),
    _ = recv_until(S2, <<"WitnessA says: \"still here\"">>, 3000),
    ok = quit_client(S1),
    ok = quit_client(S2).

law_settled(Mod) ->
    Md5 = Mod:module_info(md5),
    is_pid(whereis(uptimerl_law_mgr)) andalso
        case uptimerl_chronicle:law_ledger() of
            #{Mod := #{md5 := Md5, announced := true}} -> true;
            _ -> false
        end.

kill_law_mgr() ->
    Pid = whereis(uptimerl_law_mgr),
    exit(Pid, kill),
    wait_until(fun() ->
        New = whereis(uptimerl_law_mgr),
        is_pid(New) andalso New =/= Pid
    end).

session_pid(Name) ->
    {ok, #{pid := Pid}} = uptimerl_registry:lookup_session(Name),
    Pid.

players(Room) ->
    {ok, #{players := Players}} = uptimerl_room:look(Room, true),
    Players.

%% Every room that lists the name, checked against the registry.
located(Name) ->
    {ok, #{room := Registered}} = uptimerl_registry:lookup_session(Name),
    Rooms = [Id || {Id, _, _} <- uptimerl_registry:all_rooms(), lists:member(Name, players(Id))],
    ?assertEqual([Registered], Rooms),
    Rooms.

region_sup(Region) ->
    list_to_existing_atom("uptimerl_region_sup_" ++ atom_to_list(Region)).

stop_room(Region, Room) ->
    ok = supervisor:terminate_child(region_sup(Region), {room, Room}),
    wait_until(fun() -> uptimerl_registry:lookup_room(Room) =:= error end).

start_room(Region, Room) ->
    {ok, _} = supervisor:restart_child(region_sup(Region), {room, Room}).

crash_room(Room) ->
    {ok, Pid} = uptimerl_registry:lookup_room(Room),
    MRef = monitor(process, Pid),
    exit(Pid, crash),
    receive {'DOWN', MRef, _, _, _} -> ok after 3000 -> ct:fail({no_crash, Room}) end.

wait_room(Room) ->
    wait_until(fun() -> element(1, uptimerl_room:info(Room)) =:= ok end).

%% Reads until Needle, then keeps reading until Then has also appeared.
recv_until(Sock, Then, Timeout, Needle) ->
    First = recv_until(Sock, Needle, Timeout),
    case binary:match(First, Then) of
        nomatch ->
            case gen_tcp:recv(Sock, 0, 300) of
                {ok, More} -> <<First/binary, More/binary>>;
                {error, timeout} -> First
            end;
        _ ->
            First
    end.
