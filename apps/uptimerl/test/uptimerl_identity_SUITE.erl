-module(uptimerl_identity_SUITE).

%% Who the server is, who the player is, and what happens when either is not
%% proven. Every refusal here is followed by a check that nothing was exposed.

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("public_key/include/public_key.hrl").

-export([all/0, init_per_suite/1, end_per_suite/1, end_per_testcase/2]).
-export([
    t_verified_hybrid_session/1,
    t_unproven_connections_refused/1,
    t_plaintext_gets_nothing_on_secure_port/1,
    t_bad_setup_opens_no_listener/1,
    t_identity_is_never_replaced/1,
    t_identity_satisfies_strict_clients/1,
    t_certificate_rotation_keeps_players/1,
    t_pq_identity_inventory_and_mldsa87_handshake/1,
    t_pq_strict_policy_refuses_classical_downgrade/1,
    t_staged_ecdsa_to_mldsa87_rollover_and_rollback/1,
    t_shipped_scripts_play/1,
    t_guests_share_nothing/1,
    t_journal_key_restores_only_its_own/1,
    t_journal_has_one_live_session/1,
    t_key_guessing_is_bounded/1,
    t_forgotten_journal_stays_forgotten/1,
    t_old_name_journals_need_local_trust/1,
    t_retro_never_takes_or_gives_keys/1,
    t_remote_profile_serves/1,
    t_refused_connections_leave_nothing/1,
    t_one_address_cannot_take_every_place/1,
    t_idle_remote_player_gives_up_place/1,
    t_flood_is_slowed_and_slow_reader_dropped/1,
    t_server_stop_saves_journals/1,
    t_reconnect_race_keeps_newest_journal/1,
    t_store_outage_is_survivable/1,
    t_failed_disk_costs_only_saving/1,
    t_crash_reports_hold_no_secrets/1,
    t_journals_are_limited/1,
    t_keeping_ends_name_ownership/1,
    t_reply_never_reaches_a_namesake/1,
    t_session_from_0_4_carries_over/1
]).

-import(uptimerl_test_client, [
    start_world/1, try_start_world/1, stop_world/0, ssl_recv_until/3, recv_until/3, wait_until/1,
    secure_world/2, remote_world/2, persist/2, client_opts/1, connect/2, login/3, login_with/3, cmd/2, leave/1
]).

all() ->
    [
        t_verified_hybrid_session,
        t_unproven_connections_refused,
        t_plaintext_gets_nothing_on_secure_port,
        t_bad_setup_opens_no_listener,
        t_identity_is_never_replaced,
        t_identity_satisfies_strict_clients,
        t_certificate_rotation_keeps_players,
        t_pq_identity_inventory_and_mldsa87_handshake,
        t_pq_strict_policy_refuses_classical_downgrade,
        t_staged_ecdsa_to_mldsa87_rollover_and_rollback,
        t_shipped_scripts_play,
        t_guests_share_nothing,
        t_journal_key_restores_only_its_own,
        t_journal_has_one_live_session,
        t_key_guessing_is_bounded,
        t_forgotten_journal_stays_forgotten,
        t_old_name_journals_need_local_trust,
        t_retro_never_takes_or_gives_keys,
        t_remote_profile_serves,
        t_refused_connections_leave_nothing,
        t_one_address_cannot_take_every_place,
        t_idle_remote_player_gives_up_place,
        t_flood_is_slowed_and_slow_reader_dropped,
        t_server_stop_saves_journals,
        t_reconnect_race_keeps_newest_journal,
        t_store_outage_is_survivable,
        t_failed_disk_costs_only_saving,
        t_crash_reports_hold_no_secrets,
        t_journals_are_limited,
        t_keeping_ends_name_ownership,
        t_reply_never_reaches_a_namesake,
        t_session_from_0_4_carries_over
    ].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(ssl),
    Dir = filename:join(?config(priv_dir, Config), "identity"),
    {ok, Files} = uptimerl_identity:create(Dir),
    [{identity, Dir}, {files, Files} | Config].

end_per_suite(_Config) ->
    ok.

end_per_testcase(_TC, _Config) ->
    stop_world().

%% --- The server proves itself ---

t_verified_hybrid_session(Config) ->
    Port = secure_world(Config, []),
    ?assertMatch({ok, {{127, 0, 0, 1}, Port}}, uptimerl:listen_addr()),
    ?assertMatch(#{profile := secure, transport := pq_tls}, uptimerl:status()),
    Sock = login(Config, Port, <<"Ada">>),
    {ok, Info} = ssl:connection_information(Sock, [protocol, selected_group]),
    ?assertEqual('tlsv1.3', proplists:get_value(protocol, Info)),
    ?assertEqual(x25519mlkem768, proplists:get_value(selected_group, Info)),
    ?assertMatch({_, _}, binary:match(cmd(Sock, <<"who">>), <<"[PQ-TLS]">>)).

t_unproven_connections_refused(Config) ->
    Port = secure_world(Config, []),
    Other = filename:join(?config(priv_dir, Config), "stranger"),
    {ok, #{ca := OtherCa}} = uptimerl_identity:create(Other),
    Good = client_opts(Config),
    Refused = [
        {wrong_name, [{server_name_indication, "world.example"} | Good]},
        {unknown_authority, lists:keyreplace(cacertfile, 1, Good, {cacertfile, OtherCa})},
        {classical_only, lists:keyreplace(supported_groups, 1, Good, {supported_groups, [x25519, secp256r1]})},
        {old_tls, [{versions, ['tlsv1.2']} | proplists:delete(supported_groups, proplists:delete(versions, Good))]}
    ],
    [?assertMatch({Why, {error, _}}, {Why, ssl:connect("localhost", Port, Opts, 5000)}) || {Why, Opts} <- Refused],
    ?assertEqual([], uptimerl_registry:who()),
    _ = login(Config, Port, <<"Ada">>).

t_plaintext_gets_nothing_on_secure_port(Config) ->
    Port = secure_world(Config, []),
    {ok, Sock} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}]),
    ok = gen_tcp:send(Sock, <<"Ada\r\nlook\r\n">>),
    %% At most a TLS alert record (type 21) comes back, never game text.
    case gen_tcp:recv(Sock, 0, 5000) of
        {ok, <<21, _/binary>>} -> ok;
        {error, Reason} -> ?assert(lists:member(Reason, [closed, econnreset, econnaborted]))
    end,
    ?assertEqual([], uptimerl_registry:who()).

t_bad_setup_opens_no_listener(Config) ->
    #{cert := Cert, key := Key} = ?config(files, Config),
    Id = {identity_dir, ?config(identity, Config)},
    Any = {listen_ip, {0, 0, 0, 0}},
    Remote = [{profile, remote}, Any, {tls_certfile, Cert}, {tls_keyfile, Key}],
    Bad = [
        {"No server identity", [{profile, secure}, {identity_dir, filename:join(?config(priv_dir, Config), "none")}]},
        {"loopback only", [{profile, secure}, Id, Any]},
        {"loopback only", [{profile, retro}, Any]},
        {"needs tls_certfile", [{profile, remote}, Any]},
        {"together", [{profile, remote}, Any, {tls_certfile, Cert}]},
        {"trust_local_names", [{trust_local_names, true} | Remote]},
        {"always invite-only", [{invites, false} | Remote]},
        {"unencrypted in the retro", [{profile, retro}, {invites, true}]},
        {"must be true or false", [{profile, secure}, Id, {invites, maybe_later}]},
        {"Unknown profile", [{profile, plain}, Id]},
        {"was replaced", [{transport, tcp}]},
        {"was replaced", [{transport, tcp}, {profile, retro}]}
    ],
    Port = free_port(),
    lists:foreach(
        fun({Why, Env}) ->
            {error, {uptimerl, {{setup, Msg}, _}}} = try_start_world([{listen_port, Port} | Env]),
            ?assertMatch({Why, _, {_, _}}, {Why, Msg, binary:match(Msg, list_to_binary(Why))}),
            %% Windows retries a refused loopback connection, so it may time out.
            ?assertMatch({error, _}, gen_tcp:connect({127, 0, 0, 1}, Port, [], 1000))
        end,
        Bad
    ).

t_identity_is_never_replaced(Config) ->
    #{ca := Ca, key := Key} = ?config(files, Config),
    {ok, Before} = file:read_file(Ca),
    ?assertMatch({error, {already_exists, _}}, uptimerl_identity:create(?config(identity, Config))),
    ?assertEqual({ok, Before}, file:read_file(Ca)),
    {ok, Pem} = file:read_file(Ca),
    ?assertMatch([{'Certificate', _, not_encrypted}], public_key:pem_decode(Pem)),
    case os:type() of
        {unix, _} ->
            {ok, Info} = file:read_file_info(Key),
            ?assertEqual(8#600, element(8, Info) band 8#777);
        _ ->
            ok
    end.

%% Some clients, Python's among them, refuse a certificate that does not name
%% the key that signed it.
t_identity_satisfies_strict_clients(Config) ->
    #{ca := Ca, cert := Cert} = ?config(files, Config),
    [Anchor, Server] = [begin
        {ok, Pem} = file:read_file(F),
        [{'Certificate', Der, _}] = public_key:pem_decode(Pem),
        #'OTPCertificate'{tbsCertificate = #'OTPTBSCertificate'{extensions = Exts}} = public_key:pkix_decode_cert(Der, otp),
        #{Id => Value || #'Extension'{extnID = Id, extnValue = Value} <- Exts}
    end || F <- [Ca, Cert]],
    #{?'id-ce-subjectKeyIdentifier' := AnchorKey} = Anchor,
    #{?'id-ce-subjectKeyIdentifier' := ServerKey} = Server,
    ?assertEqual({20, 20}, {byte_size(AnchorKey), byte_size(ServerKey)}),
    ?assertNotEqual(AnchorKey, ServerKey),
    [?assertMatch(#{?'id-ce-authorityKeyIdentifier' := #'AuthorityKeyIdentifier'{keyIdentifier = AnchorKey}}, E) || E <- [Anchor, Server]].

t_certificate_rotation_keeps_players(Config) ->
    Live = filename:join(?config(priv_dir, Config), "live"),
    New = filename:join(?config(priv_dir, Config), "new"),
    {ok, #{ca := OldCa}} = uptimerl_identity:create(Live),
    {ok, #{ca := NewCa}} = uptimerl_identity:create(New),
    Port = start_world([{profile, secure}, {identity_dir, Live}]),
    With = fun(Ca) -> lists:keyreplace(cacertfile, 1, client_opts(Config), {cacertfile, Ca}) end,
    %% Distribute both anchors before switching the live certificate.
    Bundle = filename:join(?config(priv_dir, Config), "overlap.pem"),
    {ok, First} = file:read_file(OldCa),
    {ok, Second} = file:read_file(NewCa),
    ok = file:write_file(Bundle, [First, "\n", Second]),
    ?assertMatch({error, _}, ssl:connect("localhost", Port, With(NewCa), 5000)),
    Old = login_with(With(OldCa), Port, <<"Ada">>),
    Before = login_with(With(Bundle), Port, <<"Cam">>),
    [{ok, _} = file:copy(filename:join(New, F), filename:join(Live, F)) || F <- ["server.pem", "server-key.pem"]],
    ok = uptimerl:reload_identity(),
    ?assertMatch({error, _}, ssl:connect("localhost", Port, With(OldCa), 5000)),
    _ = login_with(With(Bundle), Port, <<"Dot">>),
    _ = login_with(With(NewCa), Port, <<"Bea">>),
    ?assertMatch({_, _}, binary:match(cmd(Before, <<"who">>), <<"Dot">>)),
    ?assertMatch({_, _}, binary:match(cmd(Old, <<"who">>), <<"Bea">>)).

t_pq_identity_inventory_and_mldsa87_handshake(Config) ->
    Inv = uptimerl_identity:inventory(),
    ?assert(lists:member(x25519mlkem768, maps:get(hybrid_kex_default, Inv))),
    ?assert(lists:member(mldsa87, maps:get(pq_signature_algs, Inv))),
    ?assertEqual(false, maps:get(composite_x509_supported, Inv)),
    ?assertEqual(ecdsa_p256, maps:get(default_identity_algorithm, Inv)),
    ?assert(lists:member(mldsa87, maps:get(supported_identity_algorithms, Inv))),

    Dir = filename:join(?config(priv_dir, Config), "pq_mldsa87"),
    {0, Made} = escript("tools/identity.escript", [Dir, "--pq"], []),
    ?assertMatch({_, _}, binary:match(Made, <<"mldsa87">>)),
    ?assertMatch({_, _}, binary:match(Made, <<"CA SHA-256:">>)),

    #{ca := Ca, cert := Cert} = uptimerl_identity:files(Dir),
    {ok, CaInfo} = uptimerl_identity:inspect_cert(Ca),
    {ok, CertInfo} = uptimerl_identity:inspect_cert(Cert),
    ?assertMatch(#{key_algorithm := mldsa87, signature_algorithm := mldsa87, post_quantum := true}, CaInfo),
    ?assertMatch(#{key_algorithm := mldsa87, signature_algorithm := mldsa87, post_quantum := true}, CertInfo),
    ?assertEqual(64, byte_size(maps:get(sha256_fingerprint, CaInfo))),
    ?assertNotEqual(maps:get(sha256_fingerprint, CaInfo), maps:get(sha256_fingerprint, CertInfo)),

    Port = start_world([{profile, secure}, {identity_dir, Dir}, {tls_auth_policy, pq_only}]),
    PqOpts = pq_client_opts(Ca),
    Sock = login_with(PqOpts, Port, <<"Ada">>),
    {ok, Info} = ssl:connection_information(Sock, [protocol, selected_group]),
    ?assertEqual('tlsv1.3', proplists:get_value(protocol, Info)),
    ?assertEqual(x25519mlkem768, proplists:get_value(selected_group, Info)),
    ?assertMatch(
        {ok, #{key_algorithm := mldsa87, signature_algorithm := mldsa87, post_quantum := true}},
        uptimerl_transport:peer_auth_info(Sock)
    ),
    leave(Sock),

    PortStr = integer_to_list(Port),
    {0, Played} = escript(
        "tools/client/pqtelnet.escript",
        ["localhost", PortStr, "--ca", Ca, "--auth-policy", "pq_only"],
        [<<"PqPlayer\n">>, <<"look\n">>, <<"quit\n">>]
    ),
    [?assertMatch({T, {_, _}}, {T, binary:match(Played, T)})
     || T <- [
         <<"x25519mlkem768">>,
         <<"Peer certificate: mldsa87 (post-quantum, auth policy: pq_only)">>,
         <<"Goodbye, PqPlayer">>
     ]].

t_pq_strict_policy_refuses_classical_downgrade(Config) ->
    Id = {identity_dir, ?config(identity, Config)},
    Port = free_port(),
    BadConfigs = [
        {"will not downgrade", [{profile, secure}, Id, {tls_auth_policy, pq_only}]},
        {"requires the secure or remote", [{profile, retro}, {tls_auth_policy, pq_only}]},
        {"must be any or pq_only", [{profile, secure}, Id, {tls_auth_policy, strict_unknown}]}
    ],
    lists:foreach(
        fun({Why, Env}) ->
            {error, {uptimerl, {{setup, Msg}, _}}} = try_start_world([{listen_port, Port} | Env]),
            ?assertMatch({Why, _, {_, _}}, {Why, Msg, binary:match(Msg, list_to_binary(Why))}),
            ?assertMatch({error, _}, gen_tcp:connect({127, 0, 0, 1}, Port, [], 1000))
        end,
        BadConfigs
    ),

    %% Strict pq_only client refuses an ECDSA server without sending anything.
    EcPort = secure_world(Config, []),
    EcCa = maps:get(ca, ?config(files, Config)),
    {1, RefusedEc} = escript(
        "tools/client/pqtelnet.escript",
        ["localhost", integer_to_list(EcPort), "--ca", EcCa, "--auth-policy", "pq_only"],
        []
    ),
    ?assertMatch({_, _}, binary:match(RefusedEc, <<"Nothing was sent">>)),
    ?assertMatch({_, _}, binary:match(RefusedEc, <<"pq_only">>)),
    ?assertEqual([], uptimerl_registry:who()),
    stop_world(),

    %% Strict pq_only ML-DSA-87 server refuses classical sigs, classical KEX, TLS 1.2, wrong host, and wrong CA.
    PqDir = filename:join(?config(priv_dir, Config), "pq_strict"),
    OtherPqDir = filename:join(?config(priv_dir, Config), "pq_stranger"),
    {ok, #{ca := PqCa}} = uptimerl_identity:create(PqDir, #{algorithm => mldsa87}),
    {ok, #{ca := OtherPqCa}} = uptimerl_identity:create(OtherPqDir, #{algorithm => mldsa87}),
    PqPort = start_world([{profile, secure}, {identity_dir, PqDir}, {tls_auth_policy, pq_only}]),
    BasePq = pq_client_opts(PqCa),
    Refused = [
        {classical_sig_only,
            lists:keyreplace(signature_algs_cert, 1,
                lists:keyreplace(signature_algs, 1, BasePq, {signature_algs, [ecdsa_secp256r1_sha256]}),
                {signature_algs_cert, [ecdsa_secp256r1_sha256]})},
        {classical_kex_only, lists:keyreplace(supported_groups, 1, BasePq, {supported_groups, [x25519, secp256r1]})},
        {old_tls, [{versions, ['tlsv1.2']} | proplists:delete(supported_groups, proplists:delete(versions, BasePq))]},
        {wrong_host, [{server_name_indication, "world.example"} | BasePq]},
        {unknown_pq_ca, lists:keyreplace(cacertfile, 1, BasePq, {cacertfile, OtherPqCa})}
    ],
    [?assertMatch({Why, {error, _}}, {Why, ssl:connect("localhost", PqPort, Opts, 5000)}) || {Why, Opts} <- Refused],
    ?assertEqual([], uptimerl_registry:who()),
    stop_world(),

    %% Expired ML-DSA-87 server certificate is rejected by verify_peer.
    ExpDir = filename:join(?config(priv_dir, Config), "pq_expired"),
    {ok, #{ca := ExpCa}} = write_expired_mldsa87_identity(ExpDir),
    ExpPort = start_world([{profile, secure}, {identity_dir, ExpDir}, {tls_auth_policy, pq_only}]),
    ?assertMatch({error, _}, ssl:connect("localhost", ExpPort, pq_client_opts(ExpCa), 5000)),
    ?assertEqual([], uptimerl_registry:who()).

t_staged_ecdsa_to_mldsa87_rollover_and_rollback(Config) ->
    OldDir = filename:join(?config(priv_dir, Config), "roll_ecdsa"),
    NewDir = filename:join(?config(priv_dir, Config), "roll_mldsa87"),
    LiveDir = filename:join(?config(priv_dir, Config), "roll_live"),
    Persist = persist(Config, "roll_world"),
    {ok, #{ca := OldCa}} = uptimerl_identity:create(OldDir, #{algorithm => ecdsa_p256}),
    {ok, #{ca := NewCa}} = uptimerl_identity:create(NewDir, #{algorithm => mldsa87}),
    ok = filelib:ensure_path(LiveDir),
    copy_identity(OldDir, LiveDir),

    BadPem = filename:join(?config(priv_dir, Config), "not_a_ca.pem"),
    ok = file:write_file(BadPem, <<"not a certificate">>),
    Bundle = filename:join(?config(priv_dir, Config), "roll_overlap.pem"),
    ?assertMatch({error, {no_certificate_in_pem, _}}, uptimerl_identity:write_overlap_bundle(BadPem, NewCa, Bundle)),
    ok = uptimerl_identity:write_overlap_bundle(OldCa, NewCa, Bundle),

    WithAny = fun(Ca) -> lists:keyreplace(cacertfile, 1, client_opts(Config), {cacertfile, Ca}) end,

    %% Phase 1: Serving ECDSA; OldCa and Overlap succeed, NewCa-only and pq_only fail.
    Port = start_world([{profile, secure}, {identity_dir, LiveDir}, Persist]),
    ?assertMatch({error, _}, ssl:connect("localhost", Port, WithAny(NewCa), 5000)),
    ?assertMatch({error, _}, ssl:connect("localhost", Port, pq_client_opts(Bundle), 5000)),
    Ada = login_with(WithAny(OldCa), Port, <<"Ada">>),
    KeyAda = keep(Ada, <<"kept before pq rollover">>),
    Cam = login_with(WithAny(Bundle), Port, <<"Cam">>),
    ?assertMatch({ok, #{key_algorithm := ecdsa_p256, post_quantum := false}}, uptimerl_transport:peer_auth_info(Cam)),

    %% Phase 2: Switch server identity live to ML-DSA-87. Existing players stay connected.
    copy_server_pair(NewDir, LiveDir),
    ok = uptimerl:reload_identity(),
    ?assertMatch({error, _}, ssl:connect("localhost", Port, WithAny(OldCa), 5000)),
    Dot = login_with(WithAny(Bundle), Port, <<"Dot">>),
    Bea = login_with(pq_client_opts(NewCa), Port, <<"Bea">>),
    ?assertMatch({ok, #{key_algorithm := mldsa87, post_quantum := true}}, uptimerl_transport:peer_auth_info(Dot)),
    ?assertMatch({ok, #{key_algorithm := mldsa87, post_quantum := true}}, uptimerl_transport:peer_auth_info(Bea)),
    ?assertMatch({_, _}, binary:match(cmd(Ada, <<"who">>), <<"Bea">>)),
    ?assertMatch({_, _}, binary:match(cmd(Cam, <<"who">>), <<"Dot">>)),

    %% Phase 3: Clean rollback back to ECDSA without dropping live sessions or downgrading strict clients.
    copy_server_pair(OldDir, LiveDir),
    ok = uptimerl:reload_identity(),
    ?assertMatch({error, _}, ssl:connect("localhost", Port, WithAny(NewCa), 5000)),
    ?assertMatch({error, _}, ssl:connect("localhost", Port, pq_client_opts(Bundle), 5000)),
    Eve = login_with(WithAny(OldCa), Port, <<"Eve">>),
    ?assertMatch({ok, #{key_algorithm := ecdsa_p256, post_quantum := false}}, uptimerl_transport:peer_auth_info(Eve)),
    ?assertMatch({_, _}, binary:match(cmd(Bea, <<"who">>), <<"Eve">>)),
    leave(Ada),
    leave(Cam),
    leave(Dot),
    leave(Bea),
    leave(Eve),

    %% Phase 4: Complete cutover to ML-DSA-87 with strict pq_only and reconnect against persistent world state.
    copy_identity(NewDir, LiveDir),
    Port2 = start_world([{profile, secure}, {identity_dir, LiveDir}, {tls_auth_policy, pq_only}, Persist]),
    Ada2 = login_with(pq_client_opts(NewCa), Port2, <<"resume ", KeyAda/binary>>),
    ?assertMatch({ok, #{key_algorithm := mldsa87, post_quantum := true}}, uptimerl_transport:peer_auth_info(Ada2)),
    ?assertMatch({_, _}, binary:match(cmd(Ada2, <<"notes">>), <<"kept before pq rollover">>)),
    leave(Ada2).

t_shipped_scripts_play(Config) ->
    Dir = filename:join(?config(priv_dir, Config), "scripted"),
    {0, Made} = escript("tools/identity.escript", [Dir], []),
    ?assertMatch({_, _}, binary:match(Made, <<"Created a server identity">>)),
    {1, Again} = escript("tools/identity.escript", [Dir], []),
    ?assertMatch({_, _}, binary:match(Again, <<"nothing was changed">>)),
    Port = integer_to_list(start_world([{profile, secure}, {identity_dir, Dir}])),
    Ca = maps:get(ca, uptimerl_identity:files(Dir)),
    Client = "tools/client/pqtelnet.escript",
    {0, Played} = escript(Client, ["localhost", Port, "--ca", Ca], [<<"Scripted\n">>, <<"look\n">>, <<"quit\n">>]),
    [?assertMatch({T, {_, _}}, {T, binary:match(Played, T)})
     || T <- [<<"x25519mlkem768">>, <<"The Brass Gate">>, <<"Goodbye, Scripted">>]],
    {1, Stranger} = escript(Client, ["localhost", Port, "--ca", maps:get(ca, ?config(files, Config))], []),
    ?assertMatch({_, _}, binary:match(Stranger, <<"Nothing was sent">>)),
    {1, WrongName} = escript(Client, ["localhost", Port, "--ca", Ca, "--name", "world.example"], []),
    ?assertMatch({_, _}, binary:match(WrongName, <<"different name">>)).

%% --- The player proves which journal is theirs ---

t_guests_share_nothing(Config) ->
    Port = secure_world(Config, [persist(Config, "guests")]),
    A = login(Config, Port, <<"Ada">>),
    _ = cmd(A, <<"note the valve turns left">>),
    leave(A),
    B = login(Config, Port, <<"Ada">>),
    ?assertEqual(nomatch, binary:match(cmd(B, <<"notes">>), <<"valve">>)),
    ?assertMatch({_, _}, binary:match(cmd(B, <<"journal">>), <<"guest">>)).

t_journal_key_restores_only_its_own(Config) ->
    Env = [persist(Config, "keys")],
    Port = secure_world(Config, Env),
    A = login(Config, Port, <<"Ada">>),
    KeyA = keep(A, <<"alpha secret">>),
    B = login(Config, Port, <<"Bea">>),
    KeyB = keep(B, <<"beta secret">>),
    ?assertNotEqual(KeyA, KeyB),
    leave(A),
    leave(B),
    %% The key itself is nowhere on disk, only its hash.
    {persist_dir, Dir} = hd(Env),
    {ok, Raw} = file:read_file(filename:join(Dir, "uptimerl_journals.dets")),
    [_, Secret] = binary:split(KeyA, <<"-">>),
    ?assertEqual(nomatch, binary:match(Raw, Secret)),
    %% A new process, a new display name, and the other name already taken.
    Port2 = secure_world(Config, Env),
    _ = login(Config, Port2, <<"Ada">>),
    Back = login(Config, Port2, <<"resume ", KeyA/binary, " Adeline">>),
    Notes = cmd(Back, <<"notes">>),
    ?assertMatch({_, _}, binary:match(Notes, <<"alpha secret">>)),
    ?assertEqual(nomatch, binary:match(Notes, <<"beta secret">>)),
    ?assertMatch({_, _}, binary:match(cmd(Back, <<"who">>), <<"Adeline">>)).

t_journal_has_one_live_session(Config) ->
    Port = secure_world(Config, [persist(Config, "live")]),
    A = login(Config, Port, <<"Ada">>),
    Key = keep(A, <<"mine">>),
    B = connect(Config, Port),
    ok = ssl:send(B, <<"resume ", Key/binary, " Bea\r\n">>),
    _ = ssl_recv_until(B, <<"already open in another session">>, 5000),
    %% The refused attempt leaves an ordinary guest prompt, not the journal.
    ok = ssl:send(B, <<"Bea\r\n">>),
    _ = ssl_recv_until(B, <<"> ">>, 5000),
    ?assertEqual(nomatch, binary:match(cmd(B, <<"notes">>), <<"mine">>)),
    leave(A),
    _ = login(Config, Port, <<"resume ", Key/binary>>).

t_key_guessing_is_bounded(Config) ->
    Port = secure_world(Config, [persist(Config, "guess")]),
    Sock = connect(Config, Port),
    [ok = ssl:send(Sock, <<"resume 0123456789abcdef-", (integer_to_binary(N))/binary, "\r\n">>) || N <- lists:seq(1, 5)],
    _ = ssl_recv_until(Sock, <<"Too many failed attempts">>, 5000),
    wait_until(fun() -> ssl:recv(Sock, 0, 100) =:= {error, closed} end).

t_forgotten_journal_stays_forgotten(Config) ->
    Port = secure_world(Config, [persist(Config, "forget")]),
    A = login(Config, Port, <<"Ada">>),
    Key = keep(A, <<"gone">>),
    _ = cmd(A, <<"journal forget">>),
    leave(A),
    ?assertEqual({error, unknown_key}, uptimerl_store:open_journal(Key)).

t_old_name_journals_need_local_trust(Config) ->
    Env = [persist(Config, "legacy")],
    Local = [{profile, retro}, {trust_local_names, true} | Env],
    Port = start_world(Local),
    A = tcp_login(Port, <<"Ada">>),
    _ = tcp_cmd(A, <<"note old secret">>),
    ok = uptimerl_test_client:quit_client(A),
    %% The secure profile neither reads nor changes a journal owned by a name.
    Secure = secure_world(Config, Env),
    B = login(Config, Secure, <<"Ada">>),
    ?assertEqual(nomatch, binary:match(cmd(B, <<"notes">>), <<"old secret">>)),
    _ = cmd(B, <<"note new text">>),
    leave(B),
    Port3 = start_world(Local),
    Notes = tcp_cmd(tcp_login(Port3, <<"Ada">>), <<"notes">>),
    ?assertMatch({_, _}, binary:match(Notes, <<"old secret">>)),
    ?assertEqual(nomatch, binary:match(Notes, <<"new text">>)).

t_retro_never_takes_or_gives_keys(Config) ->
    Port = start_world([{profile, retro}, persist(Config, "retro")]),
    {ok, Sock} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}]),
    Banner = recv_until(Sock, <<"Enter your name">>, 5000),
    ?assertMatch({_, _}, binary:match(Banner, <<"UNENCRYPTED">>)),
    ok = gen_tcp:send(Sock, <<"resume 0123456789abcdef-00\r\n">>),
    _ = recv_until(Sock, <<"not accepted on an unencrypted connection">>, 5000),
    ok = gen_tcp:send(Sock, <<"Ada\r\n">>),
    _ = recv_until(Sock, <<"> ">>, 5000),
    ?assertMatch({_, _}, binary:match(tcp_cmd(Sock, <<"journal keep">>), <<"need an encrypted connection">>)).

%% --- Regressions from an independent review ---

t_remote_profile_serves(Config) ->
    Port = remote_world(Config, []),
    ?assertMatch(#{profile := remote}, uptimerl:status()),
    _ = login(Config, Port, <<"Ada">>).

%% ssl:close/1 does nothing before the handshake, so refusals used to leak.
t_refused_connections_leave_nothing(Config) ->
    Port = secure_world(Config, [{max_sessions, 1}]),
    _ = login(Config, Port, <<"Ada">>),
    Before = erlang:system_info(process_count),
    [begin
        {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}]),
        _ = gen_tcp:recv(S, 0, 2000),
        gen_tcp:close(S)
     end || _ <- lists:seq(1, 40)],
    wait_until(fun() -> erlang:system_info(process_count) =< Before + 5 end).

t_one_address_cannot_take_every_place(Config) ->
    Port = remote_world(Config, [{max_per_address, 2}]),
    A = login(Config, Port, <<"Ada">>),
    _ = login(Config, Port, <<"Bea">>),
    %% The handshake may win the race with the refusal, but nothing follows it.
    case ssl:connect("localhost", Port, client_opts(Config), 3000) of
        {error, _} -> ok;
        {ok, Third} -> ?assertMatch({error, _}, ssl:recv(Third, 0, 3000))
    end,
    leave(A),
    _ = login(Config, Port, <<"Cal">>).

t_idle_remote_player_gives_up_place(Config) ->
    Port = remote_world(Config, [{idle_ms, 300}, {housekeeping_ms, 100}]),
    Sock = login(Config, Port, <<"Ada">>),
    _ = ssl_recv_until(Sock, <<"your place is free">>, 5000),
    wait_until(fun() -> uptimerl_registry:who() =:= [] end).

t_flood_is_slowed_and_slow_reader_dropped(Config) ->
    Port = secure_world(Config, []),
    Flooder = login(Config, Port, <<"Ada">>),
    Start = erlang:monotonic_time(millisecond),
    ok = ssl:send(Flooder, [binary:copy(<<"uptime\r\n">>, 80), "zzmarker\r\n"]),
    _ = ssl_recv_until(Flooder, <<"zzmarker">>, 15000),
    %% 81 commands: 40 at once, then 20 a second.
    ?assert(erlang:monotonic_time(millisecond) - Start >= 1500),
    _ = login(Config, Port, <<"Slow">>),
    {ok, #{pid := Pid}} = uptimerl_registry:lookup_session(<<"Slow">>),
    ok = sys:suspend(Pid),
    [Pid ! {world_msg, dim, <<"noise">>} || _ <- lists:seq(1, 6000)],
    Ref = monitor(process, Pid),
    ok = sys:resume(Pid, infinity),
    receive {'DOWN', Ref, process, Pid, Reason} -> ?assertEqual(normal, Reason)
    after 5000 -> ct:fail(slow_reader_kept)
    end.

t_server_stop_saves_journals(Config) ->
    Env = [persist(Config, "stop")],
    Port = secure_world(Config, Env),
    A = login(Config, Port, <<"Ada">>),
    Key = keep(A, <<"before keeping">>),
    _ = cmd(A, <<"note after keeping">>),
    Port2 = secure_world(Config, Env),
    B = login(Config, Port2, <<"resume ", Key/binary>>),
    ?assertMatch({_, _}, binary:match(cmd(B, <<"notes">>), <<"after keeping">>)).

%% The key is proven while the old session lives, then the old session saves.
t_reconnect_race_keeps_newest_journal(Config) ->
    Port = secure_world(Config, [persist(Config, "race")]),
    Old = login(Config, Port, <<"Ada">>),
    Key = keep(Old, <<"first">>),
    New = connect(Config, Port),
    ok = ssl:send(New, [<<"resume ">>, Key, "\r\n"]),
    _ = ssl_recv_until(New, <<"already connected">>, 5000),
    _ = cmd(Old, <<"note second">>),
    leave(Old),
    ok = ssl:send(New, <<"Ada\r\n">>),
    _ = ssl_recv_until(New, <<"> ">>, 5000),
    ?assertMatch({_, _}, binary:match(cmd(New, <<"notes">>), <<"second">>)).

t_store_outage_is_survivable(Config) ->
    Port = secure_world(Config, [persist(Config, "outage"), {housekeeping_ms, 100}]),
    A = login(Config, Port, <<"Ada">>),
    Key = keep(A, <<"one">>),
    Pid = whereis(uptimerl_store),
    ok = sys:suspend(Pid),
    B = connect(Config, Port),
    ok = ssl:send(B, [<<"resume ">>, Key, "\r\n"]),
    _ = ssl_recv_until(B, <<"cannot be read right now">>, 9000),
    ok = ssl:send(A, <<"post Hello | everyone\r\n">>),
    _ = ssl_recv_until(A, <<"Posted notice">>, 9000),
    ok = sys:resume(Pid),
    %% Both players are still here, and saving picks up where it left off.
    _ = cmd(A, <<"note two">>),
    [Id, _] = binary:split(Key, <<"-">>),
    wait_until(fun() ->
        {ok, #{notes := Notes}} = uptimerl_store:load_journal({journal, Id}),
        lists:member(<<"two">>, Notes)
    end).

%% Pull the files out from under both tables, then block reopening one.
t_failed_disk_costs_only_saving(Config) ->
    {persist_dir, Dir} = Persist = persist(Config, "disk"),
    Port = secure_world(Config, [Persist, {housekeeping_ms, 100}]),
    A = login(Config, Port, <<"Ada">>),
    Guest = login(Config, Port, <<"Bea">>),
    Key = keep(A, <<"one">>),
    [Id, _] = binary:split(Key, <<"-">>),
    Store = whereis(uptimerl_store),
    %% Only the owner can close a table, so ask from inside it.
    _ = sys:replace_state(Store, fun(S) ->
        [ok = dets:close(maps:get(T, S)) || T <- [board, journals]],
        S
    end),
    File = filename:join(Dir, "uptimerl_journals.dets"),
    Aside = File ++ ".aside",
    ok = file:rename(File, Aside),
    ok = file:make_dir(File),
    _ = cmd(A, <<"note two">>),
    _ = cmd(Guest, <<"post Hello | everyone">>),
    wait_until(fun() -> uptimerl_store:load_journal({journal, Id}) =:= {error, unavailable} end),
    ?assertMatch({_, _}, binary:match(cmd(Guest, <<"journal keep">>), <<"could not be saved">>)),
    ?assertEqual(Store, whereis(uptimerl_store)),
    %% The disk comes back, and the waiting note is written.
    ok = file:del_dir(File),
    ok = file:rename(Aside, File),
    wait_until(fun() ->
        case uptimerl_store:load_journal({journal, Id}) of
            {ok, #{notes := Notes}} -> lists:member(<<"two">>, Notes);
            _ -> false
        end
    end).

%% Crash a session while it handles a key and holds a note and unread chat.
t_crash_reports_hold_no_secrets(Config) ->
    Port = secure_world(Config, [persist(Config, "crash")]),
    Sock = login(Config, Port, <<"Ada">>),
    Key = keep(Sock, <<"private-note">>),
    {ok, #{pid := Pid}} = uptimerl_registry:lookup_session(<<"Ada">>),
    Log = filename:join(?config(priv_dir, Config), "crash.log"),
    ok = logger:add_handler(crash_log, logger_std_h, #{level => all, config => #{file => Log}}),
    try
        Ref = monitor(process, Pid),
        ok = sys:suspend(Pid),
        %% clock_tick with a bad burn rate crashes inside the handler.
        _ = sys:replace_state(Pid, fun(S) -> S#{lantern_lit := true, history := [Key]} end),
        Pid ! {clock_tick, 1, dawn, Key},
        Pid ! {private_tell, <<"Bea">>, self(), <<"private-chat">>},
        ok = sys:resume(Pid),
        receive {'DOWN', Ref, process, Pid, Reason} -> ?assertMatch({crashed, _}, Reason)
        after 5000 -> ct:fail(session_did_not_crash)
        end,
        timer:sleep(200),
        ok = logger_std_h:filesync(crash_log)
    after
        logger:remove_handler(crash_log)
    end,
    {ok, Text} = file:read_file(Log),
    ?assertMatch({_, _}, binary:match(Text, <<"session crashed">>)),
    [?assertEqual({T, nomatch}, {T, binary:match(Text, T)}) || T <- [Key, <<"private-note">>, <<"private-chat">>]].

t_journals_are_limited(Config) ->
    Port = secure_world(Config, [persist(Config, "limit"), {max_journals, 1}]),
    A = login(Config, Port, <<"Ada">>),
    _ = keep(A, <<"mine">>),
    B = login(Config, Port, <<"Bea">>),
    ?assertMatch({_, _}, binary:match(cmd(B, <<"journal keep">>), <<"no room for more">>)),
    ?assertMatch({_, _}, binary:match(cmd(B, <<"journal">>), <<"guest">>)).

t_keeping_ends_name_ownership(Config) ->
    Port = secure_world(Config, [persist(Config, "both"), {trust_local_names, true}]),
    A = login(Config, Port, <<"Ada">>),
    _ = cmd(A, <<"note by name">>),
    leave(A),
    A2 = login(Config, Port, <<"Ada">>),
    ?assertMatch({_, _}, binary:match(cmd(A2, <<"notes">>), <<"by name">>)),
    _ = keep(A2, <<"by key">>),
    leave(A2),
    A3 = login(Config, Port, <<"Ada">>),
    ?assertEqual(nomatch, binary:match(cmd(A3, <<"notes">>), <<"by ">>)).

t_reply_never_reaches_a_namesake(Config) ->
    Port = secure_world(Config, []),
    Ada = login(Config, Port, <<"Ada">>),
    Bob = login(Config, Port, <<"Bob">>),
    _ = cmd(Bob, <<"tell Ada hello">>),
    _ = ssl_recv_until(Ada, <<"Tell from Bob">>, 5000),
    leave(Bob),
    _ = login(Config, Port, <<"Bob">>),
    ?assertMatch({_, _}, binary:match(cmd(Ada, <<"reply for the first Bob">>), <<"was not sent">>)).

%% A session's own state change on a live upgrade. Upgrading a whole release
%% is a separate test (#12).
t_session_from_0_4_carries_over(Config) ->
    Port = secure_world(Config, [persist(Config, "carry")]),
    Sock = login(Config, Port, <<"Ada">>),
    {ok, #{pid := Pid}} = uptimerl_registry:lookup_session(<<"Ada">>),
    New = [role, muted, subject, resuming, failures, saved, pending, tokens, refilled_at, last_input_at],
    ok = sys:suspend(Pid),
    _ = sys:replace_state(Pid, fun(S) -> (maps:without(New, S))#{last_tell_from := <<"Bob">>} end),
    ok = sys:change_code(Pid, uptimerl_session, "0.4.0", []),
    ok = sys:resume(Pid),
    ?assertMatch({_, _}, binary:match(cmd(Sock, <<"journal">>), <<"guest">>)),
    ?assertMatch({_, _}, binary:match(cmd(Sock, <<"reply hi">>), <<"Nobody has sent">>)),
    _ = keep(Sock, <<"still here">>),
    leave(Sock).

%% --- Helpers ---

keep(Sock, Note) ->
    _ = cmd(Sock, <<"note ", Note/binary>>),
    {match, [Key]} = re:run(cmd(Sock, <<"journal keep">>), "[0-9a-f]{16}-[0-9a-f]{32}", [{capture, first, binary}]),
    Key.

tcp_login(Port, Name) ->
    {ok, Sock} = uptimerl_test_client:connect_and_login(Port, Name),
    Sock.

tcp_cmd(Sock, Cmd) ->
    ok = gen_tcp:send(Sock, [Cmd, "\r\nzzmarker\r\n"]),
    recv_until(Sock, <<"zzmarker">>, 5000).

free_port() ->
    {ok, L} = gen_tcp:listen(0, [{ip, {127, 0, 0, 1}}]),
    {ok, Port} = inet:port(L),
    ok = gen_tcp:close(L),
    Port.

pq_client_opts(CaFile) ->
    Algs = uptimerl_identity:pq_signature_algs(),
    [
        binary,
        {active, false},
        {versions, ['tlsv1.3']},
        {supported_groups, [x25519mlkem768]},
        {verify, verify_peer},
        {cacertfile, CaFile},
        {signature_algs, Algs},
        {signature_algs_cert, Algs},
        {log_level, none}
    ].

copy_identity(SrcDir, DstDir) ->
    [{ok, _} = file:copy(filename:join(SrcDir, F), filename:join(DstDir, F)) || F <- ["ca.pem", "server.pem", "server-key.pem"]],
    ok.

copy_server_pair(SrcDir, DstDir) ->
    [{ok, _} = file:copy(filename:join(SrcDir, F), filename:join(DstDir, F)) || F <- ["server.pem", "server-key.pem"]],
    ok.

write_expired_mldsa87_identity(Dir) ->
    ok = filelib:ensure_path(Dir),
    {CaPub, CaPriv} = public_key:generate_key(mldsa87),
    {SrvPub, SrvPriv} = public_key:generate_key(mldsa87),
    CaName = {rdnSequence, [[#'AttributeTypeAndValue'{type = ?'id-at-commonName', value = {utf8String, "uptimerl expired test ca"}}]]},
    SrvName = {rdnSequence, [[#'AttributeTypeAndValue'{type = ?'id-at-commonName', value = {utf8String, "localhost"}}]]},
    CaDer = sign_mldsa_test_cert(CaName, CaName, CaPub, CaPub, CaPriv, "200101000000Z", "300101000000Z", [
        #'Extension'{extnID = ?'id-ce-basicConstraints', critical = true, extnValue = #'BasicConstraints'{cA = true, pathLenConstraint = 0}},
        #'Extension'{extnID = ?'id-ce-keyUsage', critical = true, extnValue = [keyCertSign]}
    ]),
    SrvDer = sign_mldsa_test_cert(SrvName, CaName, SrvPub, CaPub, CaPriv, "200101000000Z", "210101000000Z", [
        #'Extension'{extnID = ?'id-ce-basicConstraints', critical = true, extnValue = #'BasicConstraints'{cA = false}},
        #'Extension'{extnID = ?'id-ce-keyUsage', critical = true, extnValue = [digitalSignature]},
        #'Extension'{extnID = ?'id-ce-extKeyUsage', critical = false, extnValue = [?'id-kp-serverAuth']},
        #'Extension'{extnID = ?'id-ce-subjectAltName', critical = false, extnValue = [{dNSName, "localhost"}, {iPAddress, <<127, 0, 0, 1>>}]}
    ]),
    #{ca := Ca, cert := Cert, key := Key} = Files = uptimerl_identity:files(Dir),
    ok = file:write_file(Ca, public_key:pem_encode([{'Certificate', CaDer, not_encrypted}])),
    ok = file:write_file(Cert, public_key:pem_encode([{'Certificate', SrvDer, not_encrypted}])),
    ok = file:write_file(Key, public_key:pem_encode([public_key:pem_entry_encode('PrivateKeyInfo', SrvPriv)])),
    {ok, Files}.

sign_mldsa_test_cert(Subject, Issuer, #'ML-DSAPublicKey'{key = PubBytes} = Pub, #'ML-DSAPublicKey'{key = IssBytes}, IssPriv, NotBefore, NotAfter, Exts) ->
    public_key:pkix_sign(
        #'OTPTBSCertificate'{
            version = v3,
            serialNumber = binary:decode_unsigned(crypto:strong_rand_bytes(8)) + 1,
            signature = #'SignatureAlgorithm'{algorithm = ?'id-ml-dsa-87', parameters = asn1_NOVALUE},
            issuer = Issuer,
            validity = #'Validity'{notBefore = {utcTime, NotBefore}, notAfter = {utcTime, NotAfter}},
            subject = Subject,
            subjectPublicKeyInfo = #'OTPSubjectPublicKeyInfo'{
                algorithm = #'PublicKeyAlgorithm'{algorithm = ?'id-ml-dsa-87', parameters = asn1_NOVALUE},
                subjectPublicKey = Pub
            },
            extensions = [
                #'Extension'{extnID = ?'id-ce-subjectKeyIdentifier', critical = false, extnValue = binary:part(crypto:hash(sha256, PubBytes), 0, 20)},
                #'Extension'{extnID = ?'id-ce-authorityKeyIdentifier', critical = false, extnValue = #'AuthorityKeyIdentifier'{keyIdentifier = binary:part(crypto:hash(sha256, IssBytes), 0, 20)}}
                | Exts
            ]
        },
        IssPriv
    ).

escript(Script, Args, Lines) ->
    Path = filename:join(repo_root(code:lib_dir(uptimerl)), Script),
    Port = open_port({spawn_executable, os:find_executable("escript")}, [
        {args, [Path | Args]}, stderr_to_stdout, exit_status, binary,
        {env, [{"ERL_LIBS", filename:dirname(code:lib_dir(uptimerl))}]}
    ]),
    [port_command(Port, L) || L <- Lines],
    collect(Port, <<>>).

collect(Port, Acc) ->
    receive
        {Port, {data, D}} -> collect(Port, <<Acc/binary, D/binary>>);
        {Port, {exit_status, S}} -> {S, Acc}
    after 60000 ->
        ct:fail({script_hung, Acc})
    end.

repo_root(Start) ->
    %% The build directory may be elsewhere, so follow the source path instead.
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
