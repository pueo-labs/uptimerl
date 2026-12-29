-module(uptimerl_ssh_SUITE).

%% The opt-in ssh profile, driven by OTP's own SSH client and (when OpenSSH 9.9+
%% is installed) by the stock ssh binary: players meet, a key can own a journal,
%% session crashes survive over the same SSH connection, and nothing but the
%% game can be reached.

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("public_key/include/public_key.hrl").

-export([all/0, init_per_suite/1, end_per_suite/1, end_per_testcase/2]).
-export([user_key/2, is_host_key/4, add_host_key/3]).
-export([
    t_two_sessions_meet_and_talk/1,
    t_leaving_is_final/1,
    t_input_that_ends_is_finished_first/1,
    t_terminal_is_edited_and_sized/1,
    t_no_telnet_bytes/1,
    t_session_crash_survives_over_ssh/1,
    t_only_the_game_answers/1,
    t_forwarding_is_refused/1,
    t_classical_key_exchange_is_refused/1,
    t_unfinished_logins_end/1,
    t_places_are_limited/1,
    t_invitations_apply/1,
    t_open_worlds_get_remote_limits/1,
    t_missing_host_key_stops_the_start/1,
    t_host_key_is_private_and_kept/1,
    t_key_owns_a_journal/1,
    t_key_must_be_proved/1,
    t_typed_journal_key_still_works/1,
    t_slow_reader_does_not_hold_others/1,
    t_flood_waits_its_turn/1,
    t_logs_hold_nothing_of_the_player/1,
    t_tls_profiles_do_not_start_ssh/1,
    t_openssh_client_end_to_end/1
]).

-import(uptimerl_test_client, [start_world/1, try_start_world/1, stop_world/0, wait_until/1, persist/2, host_file/1]).

-define(KEX, 'mlkem768x25519-sha256').

all() ->
    [F || {F, 1} <- ?MODULE:module_info(exports), lists:prefix("t_", atom_to_list(F))].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(ssh),
    Dir = filename:join(?config(priv_dir, Config), "ssh_identity"),
    {ok, _} = uptimerl_identity:create_ssh(Dir),
    [{identity, Dir} | Config].

end_per_suite(_Config) ->
    _ = application:stop(ssh),
    ok.

end_per_testcase(_TC, _Config) ->
    stop_world().

%% --- Playing ---

t_two_sessions_meet_and_talk(Config) ->
    Port = world(Config, []),
    ?assertEqual(ssh, uptimerl:transport_mode()),
    [Ada, Bot] = [login(Port, N, Pty) || {N, Pty} <- [{<<"Ada">>, true}, {<<"Bot">>, false}]],
    type(Ada, <<"say Shall we see the tavern?">>),
    _ = see(Bot, <<"Ada says: \"Shall we see the tavern?\"">>),
    type(Bot, <<"say Lead on.">>),
    _ = see(Ada, <<"Bot says: \"Lead on.\"">>),
    type(Bot, <<"follow Ada">>),
    _ = see(Bot, <<"> ">>),
    type(Ada, <<"w">>),
    _ = see(Bot, <<"You follow Ada west">>),
    type(Ada, <<"status">>),
    Status = see(Ada, <<"Cipher: ">>),
    ?assertMatch({_, _}, binary:match(Status, <<"[PQ-SSH]">>)),
    ?assertMatch({_, _}, binary:match(Status, atom_to_binary(?KEX))).

t_leaving_is_final(Config) ->
    Port = world(Config, []),
    Leave = [
        fun(P) -> type(P, <<"quit">>), see(P, <<"Goodbye">>) end,
        fun(P) -> raw(P, <<3>>), see(P, <<"Goodbye">>) end,
        fun(P) -> raw(P, <<4>>), see(P, <<"Goodbye">>) end,
        fun({C, Ch}) -> ok = ssh_connection:send_eof(C, Ch), see({C, Ch}, <<"Goodbye">>) end
    ],
    lists:foreach(fun(Go) ->
        {C, Ch} = Player = login(Port, <<"Ada">>, true),
        Session = pid(<<"Ada">>),
        Ref = monitor(process, Session),
        _ = Go(Player),
        receive {'DOWN', Ref, process, Session, Why} -> ?assertEqual(normal, Why) after 5000 -> ct:fail(still_playing) end,
        receive {ssh_cm, C, {exit_status, Ch, Status}} -> ?assertEqual(0, Status) after 5000 -> ct:fail(no_exit_status) end,
        receive {ssh_cm, C, {closed, Ch}} -> ok after 5000 -> ct:fail(channel_open) end,
        %% A client that stays on the line is hung up on.
        gone(C),
        ?assertEqual([], uptimerl_registry:who()),
        ?assertEqual([], supervisor:which_children(uptimerl_session_sup)),
        ?assertEqual([], supervisor:which_children(uptimerl_line_sup))
    end, Leave),
    %% Losing the connection, or the channel, ends a session just the same.
    lists:foreach(fun(Drop) ->
        Player = login(Port, <<"Ada">>, true),
        Drop(Player),
        wait_until(fun() ->
            supervisor:which_children(uptimerl_session_sup) =:= [] andalso
            supervisor:which_children(uptimerl_line_sup) =:= []
        end)
    end, [fun({C, _}) -> exit(C, kill) end, fun({C, Ch}) -> ssh_connection:close(C, Ch) end]),
    ?assertEqual(0, maps:get(restarts, uptimerl_chronicle:stats())).

%% What 'ssh -T world < commands' does.
t_input_that_ends_is_finished_first(Config) ->
    Port = world(Config, []),
    {C, Ch} = Player = shell(connect(Port, []), false),
    raw(Player, <<"Ada\nlook\nsay one last thing\n">>),
    ok = ssh_connection:send_eof(C, Ch),
    Seen = see(Player, <<"Goodbye, Ada">>),
    ?assertMatch({_, _}, binary:match(Seen, <<"one last thing">>)).

t_terminal_is_edited_and_sized(Config) ->
    Port = world(Config, []),
    {C, Ch} = Player = shell(connect(Port, []), {60, 30}),
    _ = see(Player, <<"Enter your name">>),
    %% A wrong letter, an arrow key and a cleared line leave no trace.
    raw(Player, <<"oops", 21, "Adx", 127, "a\e[A\eOB\r">>),
    Echo = see(Player, <<"Welcome, Ada.">>),
    ?assertMatch({_, _}, binary:match(Echo, <<"Adx\b \ba\r\n">>)),
    type(Player, <<"status">>),
    _ = see(Player, <<"Terminal: 60x30 (xterm)">>),
    ok = ssh_connection:window_change(C, Ch, 100, 40),
    type(Player, <<"status">>),
    _ = see(Player, <<"Terminal: 100x40">>),
    %% Without a terminal the player's side has already shown the line.
    Plain = login(Port, <<"Bot">>, false),
    raw(Plain, <<"xyzzy\r\n">>),
    ?assertEqual(nomatch, binary:match(see(Plain, <<"> ">>), <<"xyzzy\r\n">>)).

%% Byte 255 starts every Telnet command.
t_no_telnet_bytes(Config) ->
    Port = world(Config, []),
    lists:foreach(fun(Pty) ->
        Player = shell(connect(Port, []), Pty),
        Greeting = see(Player, <<"Enter your name">>),
        %% These would make a Telnet server answer.
        raw(Player, <<255, 251, 24, 255, 253, 1, 255, 250, 24, 0, "xterm", 255, 240>>),
        raw(Player, <<21, "\r\n">>),
        Rest = see(Player, <<"name">>),
        type(Player, <<"Ada">>),
        Entered = see(Player, <<"Welcome, Ada">>),
        type(Player, <<"quit">>),
        All = <<Greeting/binary, Rest/binary, Entered/binary, (see(Player, <<"Goodbye">>))/binary>>,
        ?assertEqual(nomatch, binary:match(All, <<255>>)),
        wait_until(fun() -> uptimerl_registry:who() =:= [] end)
    end, [true, false]).

%% An abnormal session crash is rebuilt by uptimerl_line without dropping SSH.
t_session_crash_survives_over_ssh(Config) ->
    Port = world(Config, []),
    Player = shell(connect(Port, []), {72, 28}),
    _ = see(Player, <<"Enter your name">>),
    type(Player, <<"Ada">>),
    _ = see(Player, <<"Welcome, Ada">>),
    _ = see(Player, <<"> ">>),
    type(Player, <<"w">>),
    _ = see(Player, <<"The Hearth and Relay Tavern">>),
    OldPid = pid(<<"Ada">>),
    exit(OldPid, kill),
    _ = see(Player, <<"session was reconstructed by the Loom">>),
    wait_until(fun() ->
        case uptimerl_registry:lookup_session(<<"Ada">>) of
            {ok, #{pid := NewPid}} -> NewPid =/= OldPid;
            _ -> false
        end
    end),
    type(Player, <<"status">>),
    Status = see(Player, <<"Terminal: 72x28">>),
    ?assertMatch({_, _}, binary:match(Status, <<"[PQ-SSH]">>)),
    leave(Player).

%% --- What is refused ---

t_only_the_game_answers(Config) ->
    Port = world(Config, []),
    %% Commands, and Erlang to evaluate.
    [
        begin
            C = connect(Port, []),
            {ok, Ch} = ssh_connection:session_channel(C, 5000),
            ?assertEqual({Cmd, failure}, {Cmd, ssh_connection:exec(C, Ch, Cmd, 5000)}),
            _ = see({C, Ch}, <<"runs no commands">>),
            gone(C)
        end
     || Cmd <- ["id", "init:stop().", "lists:seq(1,3)."]
    ],
    [
        begin
            C = connect(Port, []),
            {ok, Ch} = ssh_connection:session_channel(C, 5000),
            ?assertEqual({Sub, failure}, {Sub, ssh_connection:subsystem(C, Ch, Sub, 5000)}),
            ok = ssh:close(C)
        end
     || Sub <- ["sftp", "netconf"]
    ],
    ?assertMatch({error, _}, ssh_sftp:start_channel(connect(Port, []), [{timeout, 5000}])),
    {C1, Ch1} = Player = login(Port, <<"Ada">>, true),
    %% Once playing, the channel takes no other request, and there is only one.
    ?assertEqual(failure, ssh_connection_handler:request(C1, self(), Ch1, "shell", true, <<>>, 5000)),
    ?assertEqual(failure, ssh_connection:setenv(C1, Ch1, "LD_PRELOAD", "x", 5000)),
    ?assertEqual(failure, ssh_connection:subsystem(C1, Ch1, "sftp", 5000)),
    ?assertMatch({open_error, _, _, _}, ssh_connection:session_channel(C1, 5000)),
    %% Things that would mean something to a shell mean nothing here.
    Nodes = length(uptimerl_registry:who()),
    [
        begin
            type(Player, Line),
            Got = see(Player, <<"> ">>),
            ?assertEqual({Line, nomatch}, {Line, binary:match(Got, <<"ESCAPED">>)})
        end
     || Line <- [<<"io:put_chars(\"ESC\" ++ \"APED\").">>, <<"!echo ESC''APED">>, <<"$(echo ESC''APED)">>, <<7, "x">>, <<26>>, <<28>>]
    ],
    ?assertEqual(Nodes, length(uptimerl_registry:who())).

t_forwarding_is_refused(Config) ->
    Port = world(Config, []),
    {C, _} = Ada = login(Port, <<"Ada">>, true),
    {ok, Target} = gen_tcp:listen(0, [{ip, {127, 0, 0, 1}}, {active, false}]),
    {ok, TargetPort} = inet:port(Target),
    %% The client asks the world to listen.
    ?assertMatch({error, _}, ssh:tcpip_tunnel_from_server(C, {127, 0, 0, 1}, 0, {127, 0, 0, 1}, TargetPort, 5000)),
    %% The client asks the world to connect.
    {ok, Local} = ssh:tcpip_tunnel_to_server(C, {127, 0, 0, 1}, 0, "127.0.0.1", TargetPort, 5000),
    _ = gen_tcp:connect({127, 0, 0, 1}, Local, [{active, false}], 5000),
    ?assertEqual({error, timeout}, gen_tcp:accept(Target, 1000)),
    type(Ada, <<"look">>),
    _ = see(Ada, <<"Brass Gate">>).

t_classical_key_exchange_is_refused(Config) ->
    Port = world(Config, []),
    Classical = [K || K <- proplists:get_value(kex, ssh:default_algorithms()), K =/= ?KEX],
    ?assertNotEqual([], Classical),
    [
        ?assertMatch({K, {error, _}}, {K, try_connect(Port, [{preferred_algorithms, [{kex, [K]}]}])})
     || K <- Classical
    ],
    %% The same client gets in when it may use the hybrid.
    C = connect(Port, [{preferred_algorithms, [{kex, [hd(Classical), ?KEX]}]}]),
    [{algorithms, Used}] = ssh:connection_info(C, [algorithms]),
    ?assertEqual(?KEX, proplists:get_value(kex, Used)).

t_unfinished_logins_end(Config) ->
    Port = world(Config, [{ssh_login_ms, 700}]),
    %% Silence, half a login, a login that asks for nothing, and a channel that does.
    [
        begin
            {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}]),
            ok = gen_tcp:send(S, Hello),
            closes(S)
        end
     || Hello <- [<<>>, <<"SSH-2.0-slow\r\n">>]
    ],
    gone(connect(Port, [])),
    C = connect(Port, []),
    {ok, _} = ssh_connection:session_channel(C, 5000),
    gone(C),
    %% Someone who is playing is not affected.
    Ada = login(Port, <<"Ada">>, true),
    timer:sleep(1500),
    type(Ada, <<"look">>),
    _ = see(Ada, <<"Brass Gate">>).

t_places_are_limited(Config) ->
    Port = world(Config, [{max_sessions, 2}]),
    [Ada, _Bot] = [login(Port, N, true) || N <- [<<"Ada">>, <<"Bot">>]],
    ?assertMatch({error, _}, try_connect(Port, [])),
    type(Ada, <<"quit">>),
    wait_until(fun() -> case try_connect(Port, []) of {ok, _} -> true; _ -> false end end),
    Port2 = world(Config, [{max_per_address, 1}]),
    _ = login(Port2, <<"Ada">>, true),
    ?assertMatch({error, _}, try_connect(Port2, [])),
    %% Connections that have not logged in take a place too.
    Port3 = world(Config, [{max_sessions, 1}]),
    {ok, _Silent} = gen_tcp:connect({127, 0, 0, 1}, Port3, []),
    timer:sleep(200),
    ?assertMatch({error, _}, try_connect(Port3, [])).

t_invitations_apply(Config) ->
    Port = world(Config, [{invites, true}, {host_invite_file, host_file(Config)}]),
    Player = shell(connect(Port, []), true),
    _ = see(Player, <<"Invitation code: ">>),
    type(Player, <<"Ada">>),
    _ = see(Player, <<"not valid">>),
    {ok, #{code := Code}} = uptimerl:invite(guest, 1, 1),
    type(Player, Code),
    _ = see(Player, <<"Enter your name">>),
    type(Player, <<"Ada">>),
    _ = see(Player, <<"Welcome, Ada">>).

%% Only the settings are read. Nothing here listens to other machines.
t_open_worlds_get_remote_limits(Config) ->
    _ = application:load(uptimerl),
    Set = fun(Env) -> [application:set_env(uptimerl, K, V) || {K, V} <- Env] end,
    Set([{profile, ssh}, {identity_dir, ?config(identity, Config)}]),
    ?assertMatch({ok, #{ip := {127, 0, 0, 1}, transport := ssh}}, uptimerl_config:load()),
    ?assertNot(uptimerl_config:invites()),
    ?assertMatch(#{per_address := infinity, idle_ms := infinity}, uptimerl_config:limits()),
    Set([{listen_ip, {192, 0, 2, 1}}]),
    ?assertMatch({ok, _}, uptimerl_config:load()),
    ?assert(uptimerl_config:invites()),
    ?assertMatch(#{per_address := 16, idle_ms := 1800000}, uptimerl_config:limits()),
    [
        begin
            Set([{K, V}]),
            ?assertMatch({K, {error, _}}, {K, uptimerl_config:load()}),
            application:unset_env(uptimerl, K)
        end
     || {K, V} <- [{invites, false}, {trust_local_names, true}, {tls_auth_policy, pq_only}]
    ].

t_missing_host_key_stops_the_start(Config) ->
    Empty = filename:join(?config(priv_dir, Config), "no_identity"),
    ok = filelib:ensure_path(Empty),
    {error, Reason} = try_start_world([{profile, ssh}, {identity_dir, Empty}]),
    ?assertMatch({_, _}, binary:match(iolist_to_binary(io_lib:format("~0p", [Reason])), <<"No usable SSH host key">>)).

t_host_key_is_private_and_kept(Config) ->
    Dir = filename:join(?config(priv_dir, Config), "fresh_identity"),
    {ok, #{key := Key, pub := Pub}} = uptimerl_identity:create_ssh(Dir),
    {ok, Before} = file:read_file(Key),
    ?assertMatch({error, {already_exists, _}}, uptimerl_identity:create_ssh(Dir)),
    ?assertEqual({ok, Before}, file:read_file(Key)),
    case os:type() of
        {unix, _} ->
            {ok, Info} = file:read_file_info(Key),
            ?assertEqual(8#600, element(8, Info) band 8#777);
        _ ->
            ok
    end,
    %% The fingerprint and known_hosts line match the public file and served key.
    {ok, PubText} = file:read_file(Pub),
    [{PubKey, _}] = ssh_file:decode(PubText, public_key),
    Expected = ssh:hostkey_fingerprint(sha256, PubKey),
    ?assertEqual({ok, Expected}, uptimerl_ssh:fingerprint(Dir)),
    {ok, KnownLine} = uptimerl_ssh:known_hosts_line(Dir, "127.0.0.1", 4000),
    ?assertNotEqual(nomatch, string:find(KnownLine, "[127.0.0.1]:4000 ssh-ed25519 ")),
    Port = world(Config, [{identity_dir, Dir}]),
    Self = self(),
    {ok, _} = try_connect(Port, [{silently_accept_hosts, {sha256, fun(_Peer, FP) -> Self ! {served, FP}, true end}}]),
    receive {served, FP} -> ?assertEqual(Expected, FP) after 5000 -> ct:fail(no_fingerprint) end.

%% --- Journals ---

t_key_owns_a_journal(Config) ->
    {persist_dir, Dir} = Persist = persist(Config, "ssh_journals"),
    Port = world(Config, [Persist]),
    [Mine, Other] = [key(), key()],
    Ada = login(connect(Port, holding(Mine)), <<"Ada">>),
    type(Ada, <<"note remember the seam">>),
    _ = see(Ada, <<"Saved note">>),
    %% Holding a key saves nothing until the player asks.
    ?assertEqual([], journals()),
    type(Ada, <<"journal keep">>),
    Kept = see(Ada, <<"Only a hash">>),
    ?assertMatch({_, _}, binary:match(Kept, <<"belongs to the SSH key">>)),
    type(Ada, <<"journal keep">>),
    _ = see(Ada, <<"already kept by your SSH key">>),
    leave(Ada),
    [{{journal, <<"ssh-", _/binary>> = Id}, _}] = journals(),
    %% Neither the key nor a plain hash of it is in the file.
    Blob = ssh_file:encode(uptimerl_identity:public(Mine), ssh2_pubkey),
    {ok, File} = file:read_file(filename:join(Dir, "uptimerl_journals.dets")),
    [
        ?assertEqual(nomatch, binary:match(File, B))
     || B <- [Blob, binary:part(Blob, byte_size(Blob) - 32, 32), base64:encode(Blob), crypto:hash(sha256, Blob)]
    ],
    %% The same key opens it, in a world started again.
    Port2 = world(Config, [Persist]),
    Back = shell(connect(Port2, holding(Mine)), true),
    _ = see(Back, <<"type only: resume">>),
    _ = see(Back, <<"Enter your name">>),
    type(Back, <<"resume">>),
    _ = see(Back, <<"Welcome, Ada">>),
    type(Back, <<"notes">>),
    _ = see(Back, <<"remember the seam">>),
    leave(Back),
    %% Someone else's key, a guest, and anyone who types the stored id do not.
    refused(shell(connect(Port2, holding(Other)), true), <<"resume">>, <<"keeps no journal here">>),
    refused(shell(connect(Port2, []), true), <<"resume">>, <<"connect as journal@">>),
    [
        refused(shell(connect(Port2, []), true), <<"resume ", K/binary>>, <<"does not open a journal">>)
     || K <- [Id, <<Id/binary, "-">>, <<"ssh-x">>]
    ],
    %% A second visit cannot replace what the key already keeps.
    New = login(connect(Port2, holding(Mine)), <<"Newcomer">>),
    type(New, <<"journal keep">>),
    _ = see(New, <<"already keeps a journal here">>),
    ?assertMatch([{_, #{journal := #{name := <<"Ada">>}}}], journals()),
    leave(New),
    Last = shell(connect(Port2, holding(Mine)), true),
    _ = see(Last, <<"Enter your name">>),
    type(Last, <<"resume">>),
    _ = see(Last, <<"Welcome, Ada">>),
    type(Last, <<"journal forget">>),
    _ = see(Last, <<"is deleted">>),
    ?assertEqual([], journals()).

%% A public key is public. Offering one, or signing for it badly, proves nothing.
t_key_must_be_proved(Config) ->
    Port = world(Config, [persist(Config, "ssh_proof")]),
    [Victim, Mallory] = [key(), key()],
    Owner = login(connect(Port, holding(Victim)), <<"Vic">>),
    type(Owner, <<"journal keep">>),
    _ = see(Owner, <<"belongs to the SSH key">>),
    leave(Owner),
    [{{journal, VictimId}, _}] = journals(),
    Fake = Mallory#'ECPrivateKey'{publicKey = Victim#'ECPrivateKey'.publicKey},
    %% The victim's key with a signature by another, alone and before a good key.
    Second = public_key:generate_key({namedCurve, secp256r1}),
    [
        begin
            Player = shell(connect(Port, Keys), true),
            Greeting = see(Player, <<"Enter your name">>),
            ?assertEqual(nomatch, binary:match(Greeting, <<"type only: resume">>)),
            %% The victim's key really was put forward, so this test means something.
            [{_, Session, _, _}] = supervisor:which_children(uptimerl_session_sup),
            {ssh, Conn, _, _, _} = maps:get(socket, sys:get_state(Session)),
            ?assertEqual({{dictionary, {uptimerl_ssh, offered}}, VictimId}, process_info(Conn, {dictionary, {uptimerl_ssh, offered}})),
            refused(Player, <<"resume">>, <<"connect as journal@">>),
            wait_until(fun() -> supervisor:which_children(uptimerl_session_sup) =:= [] end)
        end
     || Keys <- [holding(Fake), holding(Fake, Second)]
    ],
    %% The good key works when it is the only one, or the first.
    [
        refused(shell(connect(Port, holding(K1, K2)), true), <<"resume">>, <<"keeps no journal here">>)
     || {K1, K2} <- [{Mallory, Second}, {none, Second}]
    ],
    %% Under any other name a key is not even considered.
    Guest = shell(connect(Port, lists:keyreplace(user, 1, holding(Victim), {user, "guest"})), true),
    refused(Guest, <<"resume">>, <<"connect as journal@">>),
    %% The rule itself: one key for each connection, and only a real login counts.
    Self = self(),
    Run = fun(Steps) ->
        Pid = spawn(fun() ->
            Self ! {answers, self(), [case S of
                {offer, User, K} -> uptimerl_ssh:is_auth_key(uptimerl_identity:public(K), User, []);
                {login, How} -> uptimerl_ssh:connected("journal", peer, How)
            end || S <- Steps]},
            receive stop -> ok end
        end),
        Answers = receive {answers, Pid, L} -> L after 5000 -> ct:fail(no_answer) end,
        Result = {Answers, uptimerl_ssh:owner({ssh, Pid, 0, Pid, Pid})},
        Pid ! stop,
        Result
    end,
    {[true, true, ok], {ok, MalloryId}} = Run([{offer, "journal", Mallory}, {offer, "journal", Mallory}, {login, "publickey"}]),
    ?assertMatch({[true, false, true, ok], {ok, MalloryId}},
        Run([{offer, "journal", Mallory}, {offer, "journal", Victim}, {offer, "journal", Mallory}, {login, "publickey"}])),
    ?assertEqual({[true, ok], none}, Run([{offer, "journal", Victim}, {login, "keyboard-interactive"}])),
    ?assertEqual({[false], none}, Run([{offer, "guest", Victim}])).

t_typed_journal_key_still_works(Config) ->
    Port = world(Config, [persist(Config, "ssh_typed")]),
    Ada = login(Port, <<"Ada">>, true),
    type(Ada, <<"journal keep">>),
    Text = see(Ada, <<"at the name prompt">>),
    {match, [Key]} = re:run(Text, "[0-9a-f]{16}-[0-9a-f]{32}", [{capture, first, binary}]),
    leave(Ada),
    Back = shell(connect(Port, []), true),
    _ = see(Back, <<"Enter your name">>),
    type(Back, <<"resume ", Key/binary>>),
    _ = see(Back, <<"Welcome, Ada">>).

%% --- Bounds ---

t_slow_reader_does_not_hold_others(Config) ->
    Port = world(Config, []),
    Ada = login(Port, <<"Ada">>, true),
    %% A client that opens no window reads nothing.
    C = connect(Port, []),
    {ok, Ch} = ssh_connection:session_channel(C, 1, 32768, 5000),
    ok = ssh_connection:shell(C, Ch),
    wait_until(fun() -> length(supervisor:which_children(uptimerl_session_sup)) =:= 2 end),
    type(Ada, <<"look">>),
    _ = see(Ada, <<"Brass Gate">>),
    Deadline = erlang:monotonic_time(millisecond) + 15000,
    gone(C, Deadline),
    wait_until(fun() -> length(supervisor:which_children(uptimerl_session_sup)) =:= 1 end).

t_flood_waits_its_turn(Config) ->
    Port = world(Config, []),
    {C, Ch} = Mal = login(Port, <<"Mal">>, false),
    Ada = login(Port, <<"Ada">>, true),
    Sender = spawn_link(fun() -> _ = ssh_connection:send(C, Ch, binary:copy(<<"brief\n">>, 500000), 3000), ok end),
    timer:sleep(1000),
    {message_queue_len, Queue} = process_info(pid(<<"Mal">>), message_queue_len),
    ?assert(Queue < 100),
    type(Ada, <<"look">>),
    _ = see(Ada, <<"Brass Gate">>),
    unlink(Sender),
    ok = ssh:close(element(1, Mal)),
    wait_until(fun() -> length(uptimerl_registry:who()) =:= 1 end).

%% The most talkative level, and every kind of failure on the way in and out.
t_logs_hold_nothing_of_the_player(Config) ->
    Log = filename:join(?config(priv_dir, Config), "ssh.log"),
    Port = world(Config, [persist(Config, "ssh_logs"), {ssh_login_ms, 1000}]),
    #{level := Level} = logger:get_primary_config(),
    ok = logger:set_primary_config(level, all),
    ok = logger:add_handler(ssh_log, logger_std_h, #{level => all, config => #{file => Log}}),
    Key = key(),
    try
        Ada = login(connect(Port, holding(Key)), <<"Zebra-name">>),
        type(Ada, <<"say zebra-say">>),
        _ = see(Ada, <<"zebra-say">>),
        type(Ada, <<"journal keep">>),
        _ = see(Ada, <<"belongs to the SSH key">>),
        _ = connect(Port, [{user, "zebra-user"}]),
        {error, _} = try_connect(Port, [{user, "zebra-user"}, {id_string, "zebra-client"}, {preferred_algorithms, [{kex, ['curve25519-sha256']}]}]),
        Exec = connect(Port, [{user, "zebra-user"}]),
        {ok, Ch} = ssh_connection:session_channel(Exec, 5000),
        failure = ssh_connection:exec(Exec, Ch, "zebra-exec", 5000),
        [
            begin
                {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}]),
                ok = gen_tcp:send(S, Junk),
                closes(S)
            end
         || Junk <- [<<"zebra-hello\r\n\r\n">>, <<"SSH-2.0-zebra\r\n", 0, 0, 0, 40, 4, "zebra-packet-zebra-packet-zebra-packet-zebra">>]
        ],
        %% Crash the server's side of a connection with words still in it.
        _ = login(Port, <<"Zebra-other">>, true),
        [{ssh, Conn, _, _, _}, {ssh, _, _, Other, _}] =
            [maps:get(socket, sys:get_state(pid(N))) || N <- [<<"Zebra-name">>, <<"Zebra-other">>]],
        [
            begin
                Ref = monitor(process, Pid),
                _ = sys:replace_state(Pid, Spoil),
                Pid ! {ssh_cm, x, {data, 0, 0, <<"zebra-unread">>}},
                receive {'DOWN', Ref, process, Pid, _} -> ok after 5000 -> ct:fail({did_not_crash, Pid}) end
            end
         || {Pid, Spoil} <- [
            {Conn, fun({Name, Data}) -> {Name, {<<"zebra-state">>, Data}} end},
            {Other, fun(S) -> {<<"zebra-state">>, S} end}
        ]
        ],
        timer:sleep(1500),
        ok = logger_std_h:filesync(ssh_log)
    after
        logger:remove_handler(ssh_log),
        logger:set_primary_config(level, Level)
    end,
    {ok, Text} = file:read_file(Log),
    %% The reports are there, and say which process failed.
    [?assertMatch({T, {_, _}}, {T, binary:match(Text, T)}) || T <- [<<"details hidden">>, <<"crasher">>, <<"ssh_client_channel">>]],
    Blob = ssh_file:encode(uptimerl_identity:public(Key), ssh2_pubkey),
    [{{journal, Id}, _}] = journals(),
    Lower = string:lowercase(Text),
    %% The client side of this test logs too, so look at what names the server.
    [?assertEqual({W, nomatch}, {W, binary:match(T, W)}) || {T, W} <- [
        {Lower, <<"zebra">>}, {Text, base64:encode(Blob)}, {Text, binary:part(Id, 4, 64)}
    ]].

t_tls_profiles_do_not_start_ssh(Config) ->
    stop_world(),
    ok = application:stop(ssh),
    try
        _ = start_world([]),
        ?assertNot(lists:keymember(ssh, 1, application:which_applications())),
        %% The profile starts it by itself, from inside the application's start.
        Port = world(Config, []),
        ?assert(lists:keymember(ssh, 1, application:which_applications())),
        _ = login(Port, <<"Ada">>, true)
    after
        {ok, _} = application:ensure_all_started(ssh)
    end.

%% Real stock OpenSSH client end-to-end checks (when OpenSSH >= 9.9 is present).
t_openssh_client_end_to_end(Config) ->
    case find_pq_openssh() of
        skip ->
            {skip, "OpenSSH 9.9+ client not installed on this host"};
        {ok, SshBin, Version} ->
            ct:pal("Testing with stock OpenSSH: ~s", [Version]),
            Dir = ?config(identity, Config),
            Port = world(Config, []),
            Priv = ?config(priv_dir, Config),
            KnownHosts = filename:join(Priv, "known_hosts"),
            {ok, KnownLine} = uptimerl_ssh:known_hosts_line(Dir, "127.0.0.1", Port),
            ok = file:write_file(KnownHosts, [KnownLine, "\n"]),
            WrongDir = filename:join(Priv, "wrong_ssh_id"),
            {ok, _} = uptimerl_identity:create_ssh(WrongDir),
            WrongKnown = filename:join(Priv, "wrong_known_hosts"),
            {ok, WrongLine} = uptimerl_ssh:known_hosts_line(WrongDir, "127.0.0.1", Port),
            ok = file:write_file(WrongKnown, [WrongLine, "\n"]),
            Askpass = filename:join(Priv, "empty_askpass.sh"),
            ok = file:write_file(Askpass, "#!/bin/sh\nprintf '\\n'\n"),
            ok = file:change_mode(Askpass, 8#700),
            BaseArgs = [
                "-F", "none",
                "-o", "IdentitiesOnly=yes",
                "-o", "IdentityFile=none",
                "-o", "PreferredAuthentications=keyboard-interactive",
                "-o", "StrictHostKeyChecking=yes",
                "-o", "ConnectTimeout=5",
                "-p", integer_to_list(Port)
            ],
            Env = [{"SSH_ASKPASS", Askpass}, {"SSH_ASKPASS_REQUIRE", "force"}, {"DISPLAY", "none"}],

            %% 1. Verified host key + PQ hybrid KEX + real interactive text in/out.
            {0, GoodOut} = run_openssh(
                SshBin,
                ["-v", "-T", "-o", "UserKnownHostsFile=" ++ KnownHosts | BaseArgs] ++ ["guest@127.0.0.1"],
                Env,
                <<"OpenSshGuest\nlook\nstatus\nquit\n">>
            ),
            ?assertNotEqual(nomatch, string:find(GoodOut, "kex: algorithm: mlkem768x25519-sha256")),
            ?assertNotEqual(nomatch, string:find(GoodOut, "Welcome, OpenSshGuest")),
            ?assertNotEqual(nomatch, string:find(GoodOut, "The Brass Gate")),
            ?assertNotEqual(nomatch, string:find(GoodOut, "[PQ-SSH]")),
            ?assertNotEqual(nomatch, string:find(GoodOut, "Goodbye, OpenSshGuest")),

            %% 2. Wrong known_hosts key is refused on first use (no TOFU).
            {WrongRc, WrongOut} = run_openssh(
                SshBin,
                ["-T", "-o", "UserKnownHostsFile=" ++ WrongKnown | BaseArgs] ++ ["guest@127.0.0.1"],
                Env,
                <<"ShouldNotJoin\nquit\n">>
            ),
            ?assertNotEqual(0, WrongRc),
            ?assertEqual(nomatch, string:find(WrongOut, "Welcome")),

            %% 3. Classical-only KEX client is refused.
            {ClassRc, ClassOut} = run_openssh(
                SshBin,
                ["-T", "-o", "KexAlgorithms=curve25519-sha256", "-o", "UserKnownHostsFile=" ++ KnownHosts | BaseArgs] ++ ["guest@127.0.0.1"],
                Env,
                <<"Classical\nquit\n">>
            ),
            ?assertNotEqual(0, ClassRc),
            ?assertEqual(nomatch, string:find(ClassOut, "Welcome")),

            %% 4. Remote exec command is refused cleanly.
            {ExecRc, ExecOut} = run_openssh(
                SshBin,
                ["-T", "-o", "UserKnownHostsFile=" ++ KnownHosts | BaseArgs] ++ ["guest@127.0.0.1", "id"],
                Env,
                <<>>
            ),
            ?assertNotEqual(0, ExecRc),
            ?assertNotEqual(nomatch, string:find(ExecOut, "runs no commands")),
            ?assertEqual(nomatch, string:find(ExecOut, "uid="))
    end.

%% --- Client key callback: no files, and accepts the test server's key ---

user_key(Algorithm, Opts) ->
    Keys = proplists:get_value(keys, proplists:get_value(key_cb_private, Opts, []), #{}),
    case Keys of
        #{Algorithm := Key} when Key =/= none -> {ok, Key};
        _ -> {error, enoent}
    end.

is_host_key(_Key, _Host, _Algorithm, _Opts) -> false.

add_host_key(_Host, _Key, _Opts) -> ok.

key() ->
    public_key:generate_key({namedCurve, ed25519}).

holding(Key) ->
    holding(Key, none).

%% The client tries its keys in this order.
holding(Ed25519, Ecdsa) ->
    [
        {user, "journal"},
        {auth_methods, "publickey,keyboard-interactive"},
        {pref_public_key_algs, ['ssh-ed25519', 'ecdsa-sha2-nistp256']},
        {key_cb, {?MODULE, [{keys, #{'ssh-ed25519' => Ed25519, 'ecdsa-sha2-nistp256' => Ecdsa}}]}}
    ].

%% --- Helpers ---

world(Config, Env) ->
    start_world([{profile, ssh}, {identity_dir, ?config(identity, Config)} | Env]).

try_connect(Port, Opts) ->
    Defaults = [
        {user, "guest"},
        {password, "not looked at"},
        {auth_methods, "keyboard-interactive"},
        {key_cb, {?MODULE, []}},
        {silently_accept_hosts, true},
        {user_interaction, false},
        {connect_timeout, 5000}
    ],
    ssh:connect({127, 0, 0, 1}, Port, Opts ++ [D || {K, _} = D <- Defaults, not lists:keymember(K, 1, Opts)], 5000).

connect(Port, Opts) ->
    {ok, C} = try_connect(Port, Opts),
    C.

shell(C, Pty) ->
    {ok, Ch} = ssh_connection:session_channel(C, 5000),
    case Pty of
        false -> ok;
        true -> success = ssh_connection:ptty_alloc(C, Ch, [{term, "xterm"}, {width, 80}, {height, 24}], 5000);
        {W, H} -> success = ssh_connection:ptty_alloc(C, Ch, [{term, "xterm"}, {width, W}, {height, H}], 5000)
    end,
    ok = ssh_connection:shell(C, Ch),
    {C, Ch}.

login(C, Name) ->
    Player = shell(C, true),
    _ = see(Player, <<"Enter your name">>),
    type(Player, Name),
    _ = see(Player, <<"Welcome, ", Name/binary>>),
    _ = see(Player, <<"> ">>),
    Player.

login(Port, Name, Pty) ->
    Player = shell(connect(Port, []), Pty),
    _ = see(Player, <<"Enter your name">>),
    type(Player, Name),
    _ = see(Player, <<"Welcome, ", Name/binary>>),
    _ = see(Player, <<"> ">>),
    Player.

leave({C, _} = Player) ->
    type(Player, <<"quit">>),
    _ = see(Player, <<"Goodbye">>),
    gone(C).

type(Player, Line) ->
    raw(Player, <<Line/binary, "\r">>).

raw({C, Ch}, Bytes) ->
    ok = ssh_connection:send(C, Ch, Bytes, 5000).

refused(Player, Line, Why) ->
    type(Player, Line),
    _ = see(Player, Why),
    ok = ssh:close(element(1, Player)).

%% Everything up to and including Text. The rest is kept for the next look.
see({C, Ch} = Player, Text) ->
    Got = case get(Player) of undefined -> <<>>; Kept -> Kept end,
    case binary:match(Got, Text) of
        {At, Len} ->
            _ = put(Player, binary:part(Got, At + Len, byte_size(Got) - At - Len)),
            binary:part(Got, 0, At + Len);
        nomatch ->
            receive
                {ssh_cm, C, {data, Ch, _, Data}} ->
                    ok = ssh_connection:adjust_window(C, Ch, byte_size(Data)),
                    _ = put(Player, <<Got/binary, Data/binary>>),
                    see(Player, Text)
            after 7000 ->
                ct:fail({never_saw, Text, got, Got})
            end
    end.

pid(Name) ->
    {ok, #{pid := Pid}} = uptimerl_registry:lookup_session(Name),
    Pid.

journals() ->
    lists:sort(dets:foldl(fun(Row, Acc) -> [Row | Acc] end, [], uptimerl_journals_dets)).

gone(C) ->
    gone(C, erlang:monotonic_time(millisecond) + 8000).

gone(C, Deadline) ->
    Ref = monitor(process, C),
    receive {'DOWN', Ref, process, C, _} -> ok
    after max(0, Deadline - erlang:monotonic_time(millisecond)) -> ct:fail(connection_still_open)
    end.

closes(S) ->
    case gen_tcp:recv(S, 0, 5000) of
        {ok, _} -> closes(S);
        {error, timeout} -> ct:fail(still_open);
        {error, _} -> ok
    end.

find_pq_openssh() ->
    case {os:type(), os:find_executable("ssh")} of
        {{unix, _}, SshBin} when is_list(SshBin) ->
            {_Rc, VerText} = run_port(SshBin, ["-V"], [], <<>>),
            case re:run(VerText, "OpenSSH_([0-9]+)\\.([0-9]+)", [{capture, [1, 2], list}]) of
                {match, [MajStr, MinStr]} ->
                    Maj = list_to_integer(MajStr),
                    Min = list_to_integer(MinStr),
                    case Maj > 9 orelse (Maj =:= 9 andalso Min >= 9) of
                        true -> {ok, SshBin, string:trim(VerText)};
                        false -> skip
                    end;
                nomatch ->
                    skip
            end;
        _ ->
            skip
    end.

run_openssh(SshBin, Args, Env, Input) ->
    %% Use /bin/sh to pipe Input cleanly and close stdin EOF so ssh -T exits after quit.
    Quoted = string:join([sh_quote(A) || A <- [SshBin | Args]], " "),
    Cmd = case Input of
        <<>> -> Quoted ++ " </dev/null";
        _ -> "printf '%s' " ++ sh_quote(binary_to_list(Input)) ++ " | " ++ Quoted
    end,
    run_port("/bin/sh", ["-c", Cmd], Env, <<>>).

sh_quote(S) ->
    "'" ++ lists:flatten([case C of $' -> "'\\''"; _ -> [C] end || C <- S]) ++ "'".

run_port(Exe, Args, Env, _Input) ->
    Port = open_port(
        {spawn_executable, Exe},
        [{args, Args}, {env, Env}, stderr_to_stdout, exit_status, binary]
    ),
    collect_port(Port, []).

collect_port(Port, Acc) ->
    receive
        {Port, {data, Bin}} ->
            collect_port(Port, [Bin | Acc]);
        {Port, {exit_status, Status}} ->
            {Status, binary_to_list(iolist_to_binary(lists:reverse(Acc)))}
    after 15000 ->
        port_close(Port),
        {timeout, binary_to_list(iolist_to_binary(lists:reverse(Acc)))}
    end.
