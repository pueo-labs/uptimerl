-module(uptimerl_continuity_SUITE).

%% Session crash continuity, finality, TLS one-time resume across node restarts,
%% and systemd LISTEN_FDS socket adoption (#41).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-import(uptimerl_test_client, [
    start_world/0, start_world/1, stop_world/0, connect_and_login/2,
    send_cmd/2, quit_client/1, recv_until/3, ssl_recv_until/3,
    remote_world/2, persist/2, client_opts/1,
    enter/2, cmd/2, leave/1, wait_until/1
]).

-export([all/0, init_per_suite/1, end_per_suite/1, end_per_testcase/2]).
-export([
    t_session_crash_keeps_socket_room_and_state/1,
    t_session_sup_crash_keeps_all_players_connected/1,
    t_line_crash_cleans_up_session_without_zombies/1,
    t_session_crash_preserves_invite_seat_kick_and_revoke/1,
    t_revoke_while_disconnected_invalidates_resume_token/1,
    t_session_crash_preserves_per_address_limit/1,
    t_quit_and_kick_are_final_no_restart/1,
    t_crash_budget_stops_infinite_restart_loop/1,
    t_tls_resume_across_full_node_restart/1,
    t_pqtelnet_auto_reconnects_across_node_restart/1,
    t_pqtelnet_fails_closed_on_untrusted_cert_after_restart/1,
    t_plaintext_refuses_resume_session/1,
    t_adopted_listen_fd_env_parsing/1,
    t_socket_activation_adopts_real_fd_and_queued_clients/1
]).

all() ->
    [
        t_session_crash_keeps_socket_room_and_state,
        t_session_sup_crash_keeps_all_players_connected,
        t_line_crash_cleans_up_session_without_zombies,
        t_session_crash_preserves_invite_seat_kick_and_revoke,
        t_revoke_while_disconnected_invalidates_resume_token,
        t_session_crash_preserves_per_address_limit,
        t_quit_and_kick_are_final_no_restart,
        t_crash_budget_stops_infinite_restart_loop,
        t_tls_resume_across_full_node_restart,
        t_pqtelnet_auto_reconnects_across_node_restart,
        t_pqtelnet_fails_closed_on_untrusted_cert_after_restart,
        t_plaintext_refuses_resume_session,
        t_adopted_listen_fd_env_parsing,
        t_socket_activation_adopts_real_fd_and_queued_clients
    ].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(ssl),
    Dir = filename:join(?config(priv_dir, Config), "continuity_identity"),
    {ok, Files} = uptimerl_identity:create(Dir),
    [{identity, Dir}, {files, Files} | Config].

end_per_suite(_Config) ->
    ok.

end_per_testcase(_TC, _Config) ->
    _ = os:unsetenv("LISTEN_PID"),
    _ = os:unsetenv("LISTEN_FDS"),
    stop_world().

%% Layer 1: a killed session keeps its TCP socket, room, notes, theme, and brief flag.
t_session_crash_keeps_socket_room_and_state(_Config) ->
    Port = start_world(),
    {ok, Alice} = connect_and_login(Port, <<"Alice">>),
    {ok, Bob} = connect_and_login(Port, <<"Bob">>),
    ok = send_cmd(Alice, <<"w">>),
    _ = recv_until(Alice, <<"The Hearth and Relay Tavern">>, 3000),
    ok = send_cmd(Alice, <<"theme amber">>),
    _ = recv_until(Alice, <<"amber">>, 3000),
    ok = send_cmd(Alice, <<"brief">>),
    _ = recv_until(Alice, <<"Auto-brief mode toggled: true">>, 3000),
    ok = send_cmd(Alice, <<"note brass key">>),
    _ = recv_until(Alice, <<"Saved note: brass key">>, 3000),

    OldPid = session_pid(<<"Alice">>),
    LinePid = line_pid(OldPid),
    RestartsBefore = maps:get(restarts, uptimerl_chronicle:stats()),

    exit(OldPid, kill),
    NewPid = wait_recovered_pid(<<"Alice">>, OldPid),
    ?assertEqual(LinePid, line_pid(NewPid)),
    ?assert(is_process_alive(LinePid)),

    Notice = recv_until(Alice, <<"reconstructed by the Loom">>, 3000),
    ?assertMatch({_, _}, binary:match(Notice, <<"[session restarts: 1]">>)),

    ok = send_cmd(Alice, <<"look">>),
    _ = recv_until(Alice, <<"The Hearth and Relay Tavern">>, 3000),
    ok = send_cmd(Alice, <<"notes">>),
    _ = recv_until(Alice, <<"brass key">>, 3000),
    ok = send_cmd(Alice, <<"uptime">>),
    _ = recv_until(Alice, <<"UPTIME BADGE">>, 3000),
    ?assertMatch(#{theme := amber, brief := true, room := hearth_tavern}, sys:get_state(NewPid)),
    wait_until(fun() -> maps:get(restarts, uptimerl_chronicle:stats()) > RestartsBefore end),

    ok = send_cmd(Bob, <<"w">>),
    _ = recv_until(Bob, <<"The Hearth and Relay Tavern">>, 3000),
    ok = send_cmd(Alice, <<"say still connected">>),
    _ = recv_until(Bob, <<"Alice says: \"still connected\"">>, 3000),
    ok = quit_client(Alice),
    ok = quit_client(Bob).

%% Layer 1: killing uptimerl_session_sup keeps all connected players on their original sockets.
t_session_sup_crash_keeps_all_players_connected(_Config) ->
    Port = start_world(),
    Players = [
        begin
            Name = <<"Line", (integer_to_binary(I))/binary>>,
            {ok, Sock} = connect_and_login(Port, Name),
            case I rem 2 of
                0 ->
                    ok = send_cmd(Sock, <<"w">>),
                    _ = recv_until(Sock, <<"The Hearth and Relay Tavern">>, 3000);
                1 ->
                    ok
            end,
            Pid = session_pid(Name),
            {Name, Sock, Pid, line_pid(Pid), case I rem 2 of 0 -> hearth_tavern; 1 -> switchyard_gate end}
        end
        || I <- lists:seq(1, 4)
    ],

    OldSup = whereis(uptimerl_session_sup),
    exit(OldSup, kill),
    wait_until(fun() ->
        NewSup = whereis(uptimerl_session_sup),
        is_pid(NewSup) andalso NewSup =/= OldSup
    end),

    lists:foreach(
        fun({Name, Sock, OldPid, LinePid, ExpectedRoom}) ->
            NewPid = wait_recovered_pid(Name, OldPid),
            ?assertEqual(LinePid, line_pid(NewPid)),
            ?assertMatch({ok, #{room := ExpectedRoom}}, uptimerl_registry:lookup_session(Name)),
            ok = send_cmd(Sock, <<"uptime">>),
            _ = recv_until(Sock, <<"UPTIME BADGE">>, 3000),
            ok = quit_client(Sock)
        end,
        Players
    ).

%% Assumption 4 (finality): quit and host kick stop the line cleanly and revoke TLS resume tokens.
t_quit_and_kick_are_final_no_restart(Config) ->
    Port = remote_world(Config, [persist(Config, "finality")]),
    HostCode = read_host_code(Config),
    Host = connect_with_code(Config, Port, HostCode, <<"Ada">>),
    {ok, #{code := Code1}} = uptimerl:invite(guest, 1, 1),
    {ok, #{code := Code2}} = uptimerl:invite(guest, 1, 1),

    {Bea, BeaTok} = login_and_capture_token(Config, Port, Code1, <<"Bea">>),
    {Cam, CamTok} = login_and_capture_token(Config, Port, Code2, <<"Cam">>),
    ?assert(is_binary(BeaTok) andalso byte_size(BeaTok) >= 32),
    ?assert(is_binary(CamTok) andalso byte_size(CamTok) >= 32),

    BeaLine = line_pid(session_pid(<<"Bea">>)),
    CamLine = line_pid(session_pid(<<"Cam">>)),
    BeaMon = monitor(process, BeaLine),
    CamMon = monitor(process, CamLine),

    %% Quit is final: line exits normally and token is revoked.
    leave(Bea),
    receive {'DOWN', BeaMon, process, BeaLine, normal} -> ok after 5000 -> ct:fail(bea_line_did_not_stop) end,
    ?assertEqual(error, uptimerl_registry:lookup_session(<<"Bea">>)),
    assert_resume_refused(Config, Port, BeaTok),

    %% Host kick is final: line exits normally and token is revoked.
    _ = cmd(Host, <<"kick Cam">>),
    receive {'DOWN', CamMon, process, CamLine, normal} -> ok after 5000 -> ct:fail(cam_line_did_not_stop) end,
    wait_until(fun() -> ssl:recv(Cam, 0, 100) =:= {error, closed} end),
    ?assertEqual(error, uptimerl_registry:lookup_session(<<"Cam">>)),
    assert_resume_refused(Config, Port, CamTok),

    leave(Host).

%% Layer 1: repeated crashes beyond the 5-in-30s budget end the line cleanly instead of looping.
t_crash_budget_stops_infinite_restart_loop(_Config) ->
    Port = start_world(),
    {ok, Sock} = connect_and_login(Port, <<"Looper">>),
    LinePid = line_pid(session_pid(<<"Looper">>)),
    LineMon = monitor(process, LinePid),
    crash_until_budget_exhausted(<<"Looper">>, LineMon, 8),
    wait_until(fun() ->
        supervisor:which_children(uptimerl_session_sup) =:= [] andalso
            supervisor:which_children(uptimerl_line_sup) =:= []
    end),
    _ = gen_tcp:close(Sock).

%% Layer 2: one-time TLS resume survives a full node restart (even on invite-only remote profile),
%% keeps room, journal, notes, and theme, never stores the raw token on disk, and refuses replay.
t_tls_resume_across_full_node_restart(Config) ->
    Persist = persist(Config, "tls_resume"),
    {persist_dir, PersistDir} = Persist,
    Port1 = remote_world(Config, [Persist]),
    {ok, #{code := Code}} = uptimerl:invite(guest, 1, 1),
    {Bea, Tok1} = login_and_capture_token(Config, Port1, Code, <<"Bea">>),
    ?assert(is_binary(Tok1) andalso byte_size(Tok1) >= 32),

    _ = cmd(Bea, <<"w">>),
    _ = cmd(Bea, <<"theme amber">>),
    _ = cmd(Bea, <<"journal keep">>),
    _ = cmd(Bea, <<"note survives node restart">>),

    %% Raw token must never appear on disk (only its SHA-256 hash).
    ResumeFile = filename:join(PersistDir, "uptimerl_resume.dat"),
    wait_until(fun() -> filelib:is_regular(ResumeFile) end),
    {ok, DiskBin} = file:read_file(ResumeFile),
    ?assertEqual(nomatch, binary:match(DiskBin, Tok1)),

    %% Full node restart on a brand-new invite-only world with the same persist_dir.
    _ = ssl:close(Bea),
    stop_world(),
    Port2 = remote_world(Config, [Persist]),

    %% Reconnect directly at the invitation prompt with resume-session <Tok1>.
    {ok, Bea2} = ssl:connect("localhost", Port2, client_opts(Config), 5000),
    _ = ssl_recv_until(Bea2, <<"Invitation code: ">>, 5000),
    ok = ssl:send(Bea2, <<"resume-session ", Tok1/binary, "\r\n">>),
    ResumedOut = ssl_recv_until(Bea2, <<"> ">>, 5000),
    ?assertMatch({_, _}, binary:match(ResumedOut, <<"Your session resumed">>)),
    ?assertMatch({_, _}, binary:match(ResumedOut, <<"The Hearth and Relay Tavern">>)),
    Tok2 = extract_resume_token(ResumedOut),
    ?assert(is_binary(Tok2) andalso Tok2 =/= Tok1),

    Notes = cmd(Bea2, <<"notes">>),
    ?assertMatch({_, _}, binary:match(Notes, <<"survives node restart">>)),
    ?assertMatch({ok, #{room := hearth_tavern}}, uptimerl_registry:lookup_session(<<"Bea">>)),
    ?assertMatch(#{theme := amber}, sys:get_state(session_pid(<<"Bea">>))),

    %% Single-use negative control: replaying Tok1 must be refused.
    assert_resume_refused(Config, Port2, Tok1),
    %% Unknown token negative control.
    assert_resume_refused(Config, Port2, <<"00000000000000000000000000000000">>),

    leave(Bea2).

%% Layer 2 end-to-end: pqtelnet.escript automatically reconnects and resumes across a node restart
%% without ever printing the resume token to stdout.
t_pqtelnet_auto_reconnects_across_node_restart(Config) ->
    Persist = persist(Config, "pqtelnet_resume"),
    IdDir = ?config(identity, Config),
    Ca = maps:get(ca, ?config(files, Config)),
    Port = free_port(),
    _ = start_world([{profile, secure}, {identity_dir, IdDir}, {listen_port, Port}, Persist]),

    ClientPath = filename:join(repo_root(code:lib_dir(uptimerl)), "tools/client/pqtelnet.escript"),
    ClientPort = open_port({spawn_executable, os:find_executable("escript")}, [
        {args, [ClientPath, "localhost", integer_to_list(Port), "--ca", Ca, "--resume-timeout", "15"]},
        stderr_to_stdout,
        exit_status,
        binary,
        {env, [{"ERL_LIBS", filename:dirname(code:lib_dir(uptimerl))}]}
    ]),

    {ok, Out1} = port_recv_until(ClientPort, <<"Enter your name">>, 10000, <<>>),
    ?assertEqual(nomatch, binary:match(Out1, <<"RESUME:">>)),
    true = port_command(ClientPort, <<"Reconnector\n">>),
    {ok, Out2} = port_recv_until(ClientPort, <<"> ">>, 10000, <<>>),
    ?assertEqual(nomatch, binary:match(Out2, <<"RESUME:">>)),
    true = port_command(ClientPort, <<"w\n">>),
    {ok, Out3} = port_recv_until(ClientPort, <<"The Hearth and Relay Tavern">>, 10000, <<>>),
    {ok, Out3b} = port_recv_until(ClientPort, <<"> ">>, 10000, Out3),
    ?assertEqual(nomatch, binary:match(Out3b, <<"RESUME:">>)),

    %% Full node restart on the same port.
    stop_world(),
    _ = start_world([{profile, secure}, {identity_dir, IdDir}, {listen_port, Port}, Persist]),

    {ok, Out4} = port_recv_until(ClientPort, <<"Your session resumed">>, 15000, <<>>),
    ?assertMatch({_, _}, binary:match(Out4, <<"Connection interrupted. Reconnecting...">>)),
    ?assertEqual(nomatch, binary:match(Out4, <<"RESUME:">>)),

    true = port_command(ClientPort, <<"look\n">>),
    {ok, Out5} = port_recv_until(ClientPort, <<"The Hearth and Relay Tavern">>, 10000, <<>>),
    ?assertEqual(nomatch, binary:match(Out5, <<"RESUME:">>)),

    true = port_command(ClientPort, <<"quit\n">>),
    {0, FinalOut} = collect_port_exit(ClientPort, <<>>),
    ?assertMatch({_, _}, binary:match(FinalOut, <<"Goodbye, Reconnector">>)),
    ?assertEqual(nomatch, binary:match(FinalOut, <<"RESUME:">>)).

%% Layer 2 security boundary: plaintext retro profile never issues or accepts resume-session.
t_plaintext_refuses_resume_session(_Config) ->
    Port = start_world(),
    {ok, Sock} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {packet, raw}, {active, false}], 3000),
    _ = recv_until(Sock, <<"Enter your name">>, 3000),
    ok = send_cmd(Sock, <<"resume-session 0123456789abcdef0123456789abcdef">>),
    Out = recv_until(Sock, <<"encrypted TLS connection">>, 3000),
    ?assertMatch({_, _}, binary:match(Out, <<"encrypted TLS connection">>)),
    ok = send_cmd(Sock, <<"PlainGuest">>),
    Welcome = recv_until(Sock, <<"> ">>, 3000),
    ?assertEqual(nomatch, binary:match(Welcome, <<"RESUME:">>)),
    ok = quit_client(Sock).

%% Layer 3: systemd LISTEN_FDS / LISTEN_PID environment adoption logic.
t_adopted_listen_fd_env_parsing(_Config) ->
    _ = os:unsetenv("LISTEN_PID"),
    _ = os:unsetenv("LISTEN_FDS"),
    ?assertEqual(none, uptimerl_transport:adopted_listen_fd()),

    %% Wrong PID is ignored.
    true = os:putenv("LISTEN_PID", "99999999"),
    true = os:putenv("LISTEN_FDS", "1"),
    ?assertEqual(none, uptimerl_transport:adopted_listen_fd()),

    %% Zero FDs is ignored.
    true = os:putenv("LISTEN_PID", os:getpid()),
    true = os:putenv("LISTEN_FDS", "0"),
    ?assertEqual(none, uptimerl_transport:adopted_listen_fd()),

    %% Matching PID + LISTEN_FDS >= 1 returns {ok, 3} once and clears the env vars.
    true = os:putenv("LISTEN_PID", os:getpid()),
    true = os:putenv("LISTEN_FDS", "1"),
    ?assertEqual({ok, 3}, uptimerl_transport:adopted_listen_fd()),
    ?assertEqual(false, os:getenv("LISTEN_PID")),
    ?assertEqual(false, os:getenv("LISTEN_FDS")),
    ?assertEqual(none, uptimerl_transport:adopted_listen_fd()).

%% Killing uptimerl_line cleans up its paired uptimerl_session immediately without
%% leaving a zombie session, while keeping the one-time TLS resume token valid.
t_line_crash_cleans_up_session_without_zombies(Config) ->
    Persist = persist(Config, "line_crash"),
    IdDir = ?config(identity, Config),
    Port = start_world([{profile, secure}, {identity_dir, IdDir}, Persist]),
    {ok, Sock} = ssl:connect("localhost", Port, client_opts(Config), 5000),
    _ = ssl_recv_until(Sock, <<"Enter your name">>, 5000),
    ok = ssl:send(Sock, <<"OrphanCheck\r\n">>),
    Out = ssl_recv_until(Sock, <<"> ">>, 5000),
    Tok = extract_resume_token(Out),
    ?assert(is_binary(Tok) andalso byte_size(Tok) >= 32),

    _ = cmd(Sock, <<"w">>),
    SessionPid = session_pid(<<"OrphanCheck">>),
    LinePid = line_pid(SessionPid),
    SessionMon = monitor(process, SessionPid),

    exit(LinePid, kill),
    receive
        {'DOWN', SessionMon, process, SessionPid, normal} -> ok
    after 3000 ->
        ct:fail(orphaned_session_after_line_crash)
    end,
    wait_until(fun() ->
        uptimerl_registry:who() =:= [] andalso
        supervisor:which_children(uptimerl_session_sup) =:= [] andalso
        supervisor:which_children(uptimerl_line_sup) =:= []
    end),
    _ = ssl:close(Sock),

    %% Token stays valid after abnormal line crash so the client can resume in the same room.
    {ok, Sock2} = ssl:connect("localhost", Port, client_opts(Config), 5000),
    _ = ssl_recv_until(Sock2, <<"Enter your name">>, 5000),
    ok = ssl:send(Sock2, <<"resume-session ", Tok/binary, "\r\n">>),
    Resumed = ssl_recv_until(Sock2, <<"> ">>, 5000),
    ?assertMatch({_, _}, binary:match(Resumed, <<"Your session resumed">>)),
    ?assertMatch({_, _}, binary:match(Resumed, <<"The Hearth and Relay Tavern">>)),
    leave(Sock2).

%% Session crash recovery must preserve uptimerl_gate invitation seat tracking so
%% host kick withdraws single-seat invites and host revoke removes recovered guests.
t_session_crash_preserves_invite_seat_kick_and_revoke(Config) ->
    Port = remote_world(Config, [persist(Config, "invite_seat_crash")]),
    HostCode = read_host_code(Config),
    Host = connect_with_code(Config, Port, HostCode, <<"Ada">>),
    {ok, #{id := Id1, code := Code1}} = uptimerl:invite(guest, 1, 1),
    {ok, #{id := Id2, code := Code2}} = uptimerl:invite(guest, 1, 1),

    {Bea, BeaTok} = login_and_capture_token(Config, Port, Code1, <<"Bea">>),
    {Cam, CamTok} = login_and_capture_token(Config, Port, Code2, <<"Cam">>),

    BeaOld = session_pid(<<"Bea">>),
    CamOld = session_pid(<<"Cam">>),
    BeaLine = line_pid(BeaOld),
    CamLine = line_pid(CamOld),

    exit(BeaOld, kill),
    exit(CamOld, kill),
    BeaNew = wait_recovered_pid(<<"Bea">>, BeaOld),
    CamNew = wait_recovered_pid(<<"Cam">>, CamOld),
    ?assertEqual(BeaLine, line_pid(BeaNew)),
    ?assertEqual(CamLine, line_pid(CamNew)),

    %% Gate must still show both guests seated under their invitations.
    wait_until(fun() ->
        InvMap = maps:from_list([{Id, In} || #{id := Id, inside := In} <- uptimerl_gate:invites()]),
        maps:get(Id1, InvMap, 0) =:= 1 andalso maps:get(Id2, InvMap, 0) =:= 1
    end),

    %% Kicking recovered Bea must withdraw Bea's single-seat invitation and invalidate BeaTok.
    KickOut = cmd(Host, <<"kick Bea">>),
    ?assertMatch({_, _}, binary:match(KickOut, <<"invitation withdrawn">>)),
    wait_until(fun() -> uptimerl_registry:lookup_session(<<"Bea">>) =:= error end),
    assert_resume_refused(Config, Port, BeaTok),
    {ok, RetrySock} = ssl:connect("localhost", Port, client_opts(Config), 5000),
    _ = ssl_recv_until(RetrySock, <<"Invitation code: ">>, 5000),
    ok = ssl:send(RetrySock, <<Code1/binary, "\r\n">>),
    _ = ssl_recv_until(RetrySock, <<"not valid">>, 5000),
    _ = ssl:close(RetrySock),

    %% Revoking Id2 must remove recovered Cam and invalidate CamTok.
    RevokeOut = cmd(Host, <<"revoke ", (integer_to_binary(Id2))/binary>>),
    ?assertMatch({_, _}, binary:match(RevokeOut, <<"1 removed">>)),
    wait_until(fun() -> uptimerl_registry:lookup_session(<<"Cam">>) =:= error end),
    assert_resume_refused(Config, Port, CamTok),

    _ = ssl:close(Bea),
    _ = ssl:close(Cam),
    leave(Host).

%% Revoking an invitation while a guest is disconnected must immediately invalidate
%% their outstanding TLS resume token so they cannot reconnect via resume-session.
t_revoke_while_disconnected_invalidates_resume_token(Config) ->
    Port = remote_world(Config, [persist(Config, "revoke_disconnected")]),
    HostCode = read_host_code(Config),
    Host = connect_with_code(Config, Port, HostCode, <<"Ada">>),
    {ok, #{id := Id1, code := Code1}} = uptimerl:invite(guest, 1, 1),

    {Bea, BeaTok} = login_and_capture_token(Config, Port, Code1, <<"Bea">>),
    ?assert(is_binary(BeaTok) andalso byte_size(BeaTok) >= 32),

    %% Abnormal close leaves BeaTok active until the host revokes the invitation.
    ok = ssl:close(Bea),
    wait_until(fun() -> uptimerl_registry:lookup_session(<<"Bea">>) =:= error end),

    RevokeOut = cmd(Host, <<"revoke ", (integer_to_binary(Id1))/binary>>),
    ?assertMatch({_, _}, binary:match(RevokeOut, <<"withdrawn">>)),

    assert_resume_refused(Config, Port, BeaTok),
    leave(Host).

%% Per-address limits must remain enforced after a session crashes and recovers on its line.
t_session_crash_preserves_per_address_limit(Config) ->
    Port = remote_world(Config, [{max_per_address, 1}]),
    HostCode = read_host_code(Config),
    Ada = connect_with_code(Config, Port, HostCode, <<"Ada">>),
    OldPid = session_pid(<<"Ada">>),
    LinePid = line_pid(OldPid),

    exit(OldPid, kill),
    NewPid = wait_recovered_pid(<<"Ada">>, OldPid),
    ?assertEqual(LinePid, line_pid(NewPid)),

    %% A second connection from the same address must still be refused by max_per_address=1.
    case ssl:connect("localhost", Port, client_opts(Config), 2000) of
        {error, _} ->
            ok;
        {ok, Extra} ->
            ?assertMatch({error, _}, ssl:recv(Extra, 0, 1000)),
            _ = ssl:close(Extra)
    end,

    %% Once Ada leaves cleanly, the address slot is free again.
    leave(Ada),
    wait_until(fun() -> supervisor:which_children(uptimerl_line_sup) =:= [] end),
    Ada2 = connect_with_code(Config, Port, HostCode, <<"Ada">>),
    leave(Ada2).

%% If the server restarts with an untrusted certificate, pqtelnet must fail closed
%% immediately instead of retrying until timeout or sending the resume token.
t_pqtelnet_fails_closed_on_untrusted_cert_after_restart(Config) ->
    Persist = persist(Config, "pqtelnet_fail_closed"),
    IdDirA = ?config(identity, Config),
    CaA = maps:get(ca, ?config(files, Config)),
    IdDirB = filename:join(?config(priv_dir, Config), "untrusted_identity_b"),
    {ok, _} = uptimerl_identity:create(IdDirB),
    Port = free_port(),
    _ = start_world([{profile, secure}, {identity_dir, IdDirA}, {listen_port, Port}, Persist]),

    ClientPath = filename:join(repo_root(code:lib_dir(uptimerl)), "tools/client/pqtelnet.escript"),
    ClientPort = open_port({spawn_executable, os:find_executable("escript")}, [
        {args, [ClientPath, "localhost", integer_to_list(Port), "--ca", CaA, "--resume-timeout", "15"]},
        stderr_to_stdout,
        exit_status,
        binary,
        {env, [{"ERL_LIBS", filename:dirname(code:lib_dir(uptimerl))}]}
    ]),

    {ok, _} = port_recv_until(ClientPort, <<"Enter your name">>, 10000, <<>>),
    true = port_command(ClientPort, <<"StrictClient\n">>),
    {ok, _} = port_recv_until(ClientPort, <<"> ">>, 10000, <<>>),

    %% Restart the server on the same port with a completely different CA (IdDirB).
    stop_world(),
    StartMs = erlang:monotonic_time(millisecond),
    _ = start_world([{profile, secure}, {identity_dir, IdDirB}, {listen_port, Port}, Persist]),

    {Status, Out} = collect_port_exit(ClientPort, <<>>),
    ElapsedMs = erlang:monotonic_time(millisecond) - StartMs,
    ?assertEqual(1, Status),
    ?assert(ElapsedMs < 8000),
    ?assertMatch({_, _}, binary:match(Out, <<"Reconnect refused:">>)),
    ?assertMatch({_, _}, binary:match(Out, <<"authority you trust">>)),
    ?assertMatch({_, _}, binary:match(Out, <<"Nothing was sent.">>)),
    ?assertEqual(nomatch, binary:match(Out, <<"RESUME:">>)),
    ?assertEqual([], uptimerl_registry:who()).

%% Layer 3 end-to-end: real OS fd 3 socket activation via LISTEN_PID + LISTEN_FDS=1
%% accepts clients already queued in the kernel backlog on TCP, PQ-TLS 1.3, and IPv6.
t_socket_activation_adopts_real_fd_and_queued_clients(Config) ->
    case os:find_executable("python3") of
        false ->
            {skip, "python3 not available for fd 3 socket-activation harness"};
        Python ->
            EbinDir = filename:dirname(code:which(uptimerl_config)),
            ErlBin = os:find_executable("erl"),
            true = is_list(ErlBin),

            %% 1. Retro TCP IPv4 with client queued before BEAM boots.
            verify_fd3_tcp(Python, ErlBin, EbinDir, ipv4),

            %% 2. Secure PQ-TLS 1.3 (x25519mlkem768) over adopted fd 3.
            verify_fd3_pq_tls(Python, ErlBin, EbinDir, Config),

            %% 3. Retro TCP IPv6 [::1] over adopted fd 3 (when IPv6 loopback is enabled).
            case gen_tcp:listen(0, [inet6, {ip, {0, 0, 0, 0, 0, 0, 0, 1}}, {reuseaddr, true}]) of
                {ok, Probe} ->
                    ok = gen_tcp:close(Probe),
                    verify_fd3_tcp(Python, ErlBin, EbinDir, ipv6);
                {error, _} ->
                    ok
            end
    end.

verify_fd3_tcp(Python, ErlBin, EbinDir, Family) ->
    {PyFam, BindHost, ConnectAddr, IpTerm, ConnectOpts} =
        case Family of
            ipv4 ->
                {"AF_INET", "127.0.0.1", {127, 0, 0, 1}, "{127,0,0,1}", []};
            ipv6 ->
                {"AF_INET6", "::1", {0, 0, 0, 0, 0, 0, 0, 1}, "{0,0,0,0,0,0,0,1}", [inet6]}
        end,
    Eval = lists:flatten(io_lib:format(
        "application:load(uptimerl), "
        "application:set_env(uptimerl, profile, retro), "
        "application:set_env(uptimerl, listen_ip, ~s), "
        "application:set_env(uptimerl, listen_port, 0), "
        "application:set_env(uptimerl, persist_dir, undefined), "
        "{ok, _} = application:ensure_all_started(uptimerl), "
        "io:format(\"READY~n\"), "
        "receive stop -> ok end.",
        [IpTerm]
    )),
    {PortProc, BoundPort} = spawn_fd3_beam(Python, ErlBin, EbinDir, PyFam, BindHost, Eval),
    try
        %% Connect immediately into the kernel listen backlog while BEAM is still booting.
        {ok, Sock} = gen_tcp:connect(ConnectAddr, BoundPort, [binary, {packet, raw}, {active, false} | ConnectOpts], 5000),
        _ = recv_until(Sock, <<"Enter your name">>, 10000),
        ok = send_cmd(Sock, <<"Activated">>),
        _ = recv_until(Sock, <<"> ">>, 5000),
        ok = send_cmd(Sock, <<"uptime">>),
        _ = recv_until(Sock, <<"UPTIME BADGE">>, 5000),
        ok = quit_client(Sock)
    after
        stop_port_proc(PortProc)
    end.

verify_fd3_pq_tls(Python, ErlBin, EbinDir, Config) ->
    IdDir = ?config(identity, Config),
    Eval = lists:flatten(io_lib:format(
        "application:load(uptimerl), "
        "application:set_env(uptimerl, profile, secure), "
        "application:set_env(uptimerl, listen_ip, {127,0,0,1}), "
        "application:set_env(uptimerl, listen_port, 0), "
        "application:set_env(uptimerl, identity_dir, ~p), "
        "application:set_env(uptimerl, persist_dir, undefined), "
        "{ok, _} = application:ensure_all_started(uptimerl), "
        "io:format(\"READY~n\"), "
        "receive stop -> ok end.",
        [IdDir]
    )),
    {PortProc, BoundPort} = spawn_fd3_beam(Python, ErlBin, EbinDir, "AF_INET", "127.0.0.1", Eval),
    try
        {ok, _} = port_recv_until(PortProc, <<"READY">>, 10000, <<>>),
        {ok, Sock} = ssl:connect("localhost", BoundPort, client_opts(Config), 5000),
        {ok, [{selected_group, Group}]} = ssl:connection_information(Sock, [selected_group]),
        ?assertEqual(x25519mlkem768, Group),
        _ = ssl_recv_until(Sock, <<"Enter your name">>, 5000),
        ok = ssl:send(Sock, <<"ActivatedTls\r\n">>),
        _ = ssl_recv_until(Sock, <<"> ">>, 5000),
        leave(Sock)
    after
        stop_port_proc(PortProc)
    end.

spawn_fd3_beam(Python, ErlBin, EbinDir, PyFam, BindHost, Eval) ->
    PyCode =
        "import os, socket, sys\n"
        "fam = getattr(socket, sys.argv[1])\n"
        "host = sys.argv[2]\n"
        "erl = sys.argv[3]\n"
        "ebin = sys.argv[4]\n"
        "expr = sys.argv[5]\n"
        "s = socket.socket(fam, socket.SOCK_STREAM)\n"
        "s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)\n"
        "s.bind((host, 0))\n"
        "s.listen(16)\n"
        "port = s.getsockname()[1]\n"
        "if s.fileno() == 3:\n"
        "    s.detach()\n"
        "else:\n"
        "    os.dup2(s.fileno(), 3)\n"
        "    s.close()\n"
        "os.set_inheritable(3, True)\n"
        "os.environ['LISTEN_PID'] = str(os.getpid())\n"
        "os.environ['LISTEN_FDS'] = '1'\n"
        "sys.stdout.write(f'FD3_PORT:{port}\\n')\n"
        "sys.stdout.flush()\n"
        "os.execv(erl, [erl, '-noshell', '-pa', ebin, '-eval', expr])\n",
    PortProc = open_port({spawn_executable, Python}, [
        {args, ["-c", PyCode, PyFam, BindHost, ErlBin, EbinDir, Eval]},
        stderr_to_stdout,
        exit_status,
        binary
    ]),
    {ok, Out} = port_recv_until(PortProc, <<"\n">>, 5000, <<>>),
    {match, [PortBin]} = re:run(Out, <<"FD3_PORT:([0-9]+)">>, [{capture, [1], binary}]),
    {PortProc, binary_to_integer(PortBin)}.

stop_port_proc(PortProc) ->
    case erlang:port_info(PortProc, os_pid) of
        {os_pid, OsPid} ->
            _ = open_port({spawn_executable, "/bin/kill"}, [{args, ["-TERM", integer_to_list(OsPid)]}]),
            ok;
        undefined ->
            ok
    end,
    try erlang:port_close(PortProc) catch _:_ -> ok end,
    ok.

%% --- Helpers ---

session_pid(Name) ->
    {ok, #{pid := Pid}} = uptimerl_registry:lookup_session(Name),
    Pid.

line_pid(SessionPid) ->
    #{line := LinePid} = sys:get_state(SessionPid),
    LinePid.

wait_recovered_pid(Name, OldPid) ->
    wait_until(fun() ->
        case uptimerl_registry:lookup_session(Name) of
            {ok, #{pid := NewPid}} -> NewPid =/= OldPid andalso is_process_alive(NewPid);
            _ -> false
        end
    end),
    session_pid(Name).

crash_until_budget_exhausted(_Name, _LineMon, 0) ->
    ct:fail(crash_budget_never_exhausted);
crash_until_budget_exhausted(Name, LineMon, Left) ->
    receive
        {'DOWN', LineMon, process, _, _} -> ok
    after 0 ->
        case uptimerl_registry:lookup_session(Name) of
            {ok, #{pid := Pid}} ->
                exit(Pid, crash),
                wait_next_or_line_down(Name, Pid, LineMon, 50),
                crash_until_budget_exhausted(Name, LineMon, Left - 1);
            error ->
                receive
                    {'DOWN', LineMon, process, _, _} -> ok
                after 50 ->
                    crash_until_budget_exhausted(Name, LineMon, Left)
                end
        end
    end.

wait_next_or_line_down(_Name, _OldPid, _LineMon, 0) ->
    ok;
wait_next_or_line_down(Name, OldPid, LineMon, Tries) ->
    receive
        {'DOWN', LineMon, process, Pid, Reason} ->
            self() ! {'DOWN', LineMon, process, Pid, Reason},
            ok
    after 0 ->
        case uptimerl_registry:lookup_session(Name) of
            {ok, #{pid := NewPid}} when NewPid =/= OldPid ->
                ok;
            _ ->
                timer:sleep(20),
                wait_next_or_line_down(Name, OldPid, LineMon, Tries - 1)
        end
    end.

read_host_code(Config) ->
    {ok, Bin} = file:read_file(uptimerl_test_client:host_file(Config)),
    string:trim(Bin).

connect_with_code(Config, Port, Code, Name) ->
    {ok, Sock} = ssl:connect("localhost", Port, client_opts(Config), 5000),
    _ = ssl_recv_until(Sock, <<"Invitation code: ">>, 5000),
    _ = enter(Sock, Code),
    ok = ssl:send(Sock, <<Name/binary, "\r\n">>),
    _ = ssl_recv_until(Sock, <<"> ">>, 5000),
    Sock.

login_and_capture_token(Config, Port, Code, Name) ->
    {ok, Sock} = ssl:connect("localhost", Port, client_opts(Config), 5000),
    _ = ssl_recv_until(Sock, <<"Invitation code: ">>, 5000),
    _ = enter(Sock, Code),
    ok = ssl:send(Sock, <<Name/binary, "\r\n">>),
    Out = ssl_recv_until(Sock, <<"> ">>, 5000),
    {Sock, extract_resume_token(Out)}.

extract_resume_token(Bin) ->
    case binary:split(Bin, <<255, 250, 200, "RESUME:">>) of
        [_, Rest] ->
            case binary:split(Rest, <<255, 240>>) of
                [Tok, _] -> Tok;
                _ -> undefined
            end;
        _ ->
            undefined
    end.

assert_resume_refused(Config, Port, Token) ->
    {ok, Sock} = ssl:connect("localhost", Port, client_opts(Config), 5000),
    _ = ssl_recv_until(Sock, [<<"Invitation code: ">>, <<"Enter your name">>], 5000),
    ok = ssl:send(Sock, <<"resume-session ", Token/binary, "\r\n">>),
    Out = ssl_recv_until(Sock, <<"cannot be resumed">>, 5000),
    ?assertMatch({_, _}, binary:match(Out, <<"cannot be resumed">>)),
    _ = ssl:close(Sock),
    ok.

free_port() ->
    {ok, S} = gen_tcp:listen(0, [{ip, {127, 0, 0, 1}}, {reuseaddr, true}]),
    {ok, Port} = inet:port(S),
    ok = gen_tcp:close(S),
    Port.

port_recv_until(Port, Needle, TimeoutMs, Acc) ->
    Deadline = erlang:monotonic_time(millisecond) + TimeoutMs,
    port_recv_loop(Port, Needle, Deadline, Acc).

port_recv_loop(Port, Needle, Deadline, Acc) ->
    case binary:match(Acc, Needle) of
        {_, _} ->
            {ok, Acc};
        nomatch ->
            Rem = Deadline - erlang:monotonic_time(millisecond),
            case Rem =< 0 of
                true ->
                    ct:fail({port_timeout, Needle, got, Acc});
                false ->
                    receive
                        {Port, {data, Data}} ->
                            port_recv_loop(Port, Needle, Deadline, <<Acc/binary, Data/binary>>);
                        {Port, {exit_status, Status}} ->
                            ct:fail({port_exited_early, Status, waiting_for, Needle, got, Acc})
                    after min(Rem, 500) ->
                        port_recv_loop(Port, Needle, Deadline, Acc)
                    end
            end
    end.

collect_port_exit(Port, Acc) ->
    receive
        {Port, {data, Data}} ->
            collect_port_exit(Port, <<Acc/binary, Data/binary>>);
        {Port, {exit_status, Status}} ->
            {Status, Acc}
    after 15000 ->
        ct:fail({port_exit_timeout, Acc})
    end.

repo_root(Start) ->
    Src = proplists:get_value(source, uptimerl_config:module_info(compile), Start),
    find_root(filename:dirname(Src)).

find_root(Dir) ->
    case filelib:is_regular(filename:join(Dir, "tools/identity.escript")) of
        true -> Dir;
        false ->
            Parent = filename:dirname(Dir),
            Parent =/= Dir orelse ct:fail(repository_not_found),
            find_root(Parent)
    end.
