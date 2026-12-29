-module(uptimerl_config).

%% Turns the application environment into one checked profile, or into one
%% sentence that says what to fix. Nothing here falls back to a weaker mode.
%%
%%   secure  (default) authenticated hybrid TLS 1.3 on loopback
%%   retro   unencrypted Telnet on loopback, chosen explicitly
%%   remote  authenticated hybrid TLS 1.3 on an address the operator picks

-include("uptimerl.hrl").

-export([load/0, limits/0, invites/0]).
-export_type([config/0, profile/0]).

-type profile() :: secure | retro | remote.
-type config() :: #{
    profile := profile(),
    transport := uptimerl_transport:mode(),
    auth_policy := uptimerl_identity:auth_policy(),
    ip := inet:ip_address(),
    port := inet:port_number(),
    tls := [ssl:tls_server_option()]
}.

-spec load() -> {ok, config()} | {error, binary()}.
load() ->
    Profile = env(profile, secure),
    AuthPolicy = env(tls_auth_policy, any),
    Ip = env(listen_ip, ?DEFAULT_LISTEN_IP),
    Checks = [
        fun() -> check_legacy(env(transport, undefined)) end,
        fun() -> check_profile(Profile) end,
        fun() -> check_address(Profile, Ip) end,
        fun() -> check_local_names(Profile, env(trust_local_names, false)) end,
        fun() -> check_invites(Profile, env(invites, Profile =:= remote)) end,
        fun() -> check_groups(Profile) end,
        fun() -> check_auth_policy(Profile, AuthPolicy) end
    ],
    case first_error(Checks) of
        ok ->
            case tls_options(Profile, AuthPolicy) of
                {ok, Tls} ->
                    {ok, #{
                        profile => Profile,
                        transport => transport(Profile),
                        auth_policy => AuthPolicy,
                        ip => Ip,
                        port => env(listen_port, ?DEFAULT_LISTEN_PORT),
                        tls => Tls
                    }};
                {error, Msg} ->
                    {error, Msg}
            end;
        {error, Msg} ->
            {error, Msg}
    end.

%% Whether players need an invitation. Always true for a remote world.
-spec invites() -> boolean().
invites() ->
    env(invites, env(profile, secure) =:= remote).

%% Strangers can reach a remote world, so one address may not hold every place
%% and an idle player gives theirs up. Integers sort below the atom infinity,
%% so callers can compare with either.
-spec limits() -> #{per_address := timeout(), idle_ms := timeout()}.
limits() ->
    {PerAddress, IdleMs} =
        case env(profile, secure) of
            remote -> {16, 30 * 60 * 1000};
            _ -> {infinity, infinity}
        end,
    #{per_address => env(max_per_address, PerAddress), idle_ms => env(idle_ms, IdleMs)}.

transport(retro) -> tcp;
transport(_) -> pq_tls.

first_error([]) -> ok;
first_error([Check | Rest]) ->
    case Check() of
        ok -> first_error(Rest);
        {error, _} = Err -> Err
    end.

%% A 0.4 config names a transport. Guessing its intent could expose a world or
%% weaken it, so the operator picks a profile instead.
check_legacy(undefined) ->
    ok;
check_legacy(_) ->
    {error, <<"The 'transport' setting was replaced in 0.5.0. Remove it and set 'profile' to secure, retro or remote. See docs/operations.md.">>}.

check_profile(P) when P =:= secure; P =:= retro; P =:= remote -> ok;
check_profile(P) -> err("Unknown profile ~p. Use secure, retro or remote.", [P]).

check_address(remote, Ip) ->
    case inet:is_ip_address(Ip) of
        true -> ok;
        false -> err("listen_ip ~p is not an IP address tuple.", [Ip])
    end;
check_address(Profile, Ip) ->
    case is_loopback(Ip) of
        true -> ok;
        false -> err("The ~p profile listens on loopback only, not ~p. Use the remote profile to accept other machines.", [Profile, Ip])
    end.

check_local_names(remote, true) ->
    {error, <<"trust_local_names lets anyone open a journal by typing its name, so the remote profile refuses it. Players keep journals with 'journal keep' instead.">>};
check_local_names(_, _) ->
    ok.

check_invites(remote, false) ->
    {error, <<"A remote world is always invite-only. Remove the 'invites' setting.">>};
check_invites(retro, true) ->
    {error, <<"Invitation codes would travel unencrypted in the retro profile. Use secure or remote for an invite-only world.">>};
check_invites(_, Invites) when is_boolean(Invites) ->
    ok;
check_invites(_, Other) ->
    err("invites must be true or false, not ~p.", [Other]).

check_groups(retro) ->
    ok;
check_groups(_) ->
    case uptimerl_transport:pq_supported() of
        true -> ok;
        false -> {error, <<"This Erlang build cannot negotiate x25519mlkem768. Install Erlang/OTP 29 with OpenSSL 3.5 or newer. The server will not fall back to a weaker key exchange.">>}
    end.

check_auth_policy(_Profile, any) ->
    ok;
check_auth_policy(retro, pq_only) ->
    {error, <<"tls_auth_policy pq_only requires the secure or remote profile.">>};
check_auth_policy(_Profile, pq_only) ->
    case uptimerl_transport:pq_auth_supported() of
        true -> ok;
        false -> {error, <<"This Erlang build cannot negotiate ML-DSA-87 server authentication. Install Erlang/OTP 29 with OpenSSL 3.5 or newer. The server will not downgrade.">>}
    end;
check_auth_policy(_Profile, Other) ->
    err("tls_auth_policy must be any or pq_only, not ~p.", [Other]).

tls_options(retro, _AuthPolicy) ->
    {ok, []};
tls_options(Profile, AuthPolicy) ->
    case {env(tls_certfile, undefined), env(tls_keyfile, undefined), Profile} of
        {undefined, undefined, remote} ->
            {error, <<"The remote profile needs tls_certfile and tls_keyfile for the name your players connect to. See docs/operations.md.">>};
        {undefined, undefined, secure} ->
            #{cert := Cert, key := Key} = uptimerl_identity:files(env(identity_dir, "data/identity")),
            identity_files(Cert, Key, AuthPolicy);
        {Cert, Key, _} when is_list(Cert), is_list(Key) ->
            identity_files(Cert, Key, AuthPolicy);
        _ ->
            {error, <<"Set tls_certfile and tls_keyfile together.">>}
    end.

identity_files(Cert, Key, AuthPolicy) ->
    case [F || F <- [Cert, Key], not filelib:is_regular(F)] of
        [] ->
            check_cert_policy(Cert, Key, AuthPolicy);
        [Missing | _] ->
            err("No server identity at ~ts. Create a local one with 'bin/uptimerl setup' in a release, or 'escript tools/identity.escript' in a checkout.", [Missing])
    end.

check_cert_policy(Cert, Key, any) ->
    {ok, [{certfile, Cert}, {keyfile, Key}]};
check_cert_policy(Cert, Key, pq_only) ->
    case uptimerl_identity:inspect_cert(Cert) of
        {ok, #{post_quantum := true}} ->
            {ok, [{certfile, Cert}, {keyfile, Key}]};
        {ok, #{key_algorithm := Alg}} ->
            err("tls_auth_policy pq_only requires a post-quantum server certificate (for example ML-DSA-87), got ~p. The server will not downgrade.", [Alg]);
        {error, Reason} ->
            err("Cannot inspect server certificate ~ts: ~p.", [Cert, Reason])
    end.

is_loopback({127, _, _, _}) -> true;
is_loopback({0, 0, 0, 0, 0, 0, 0, 1}) -> true;
is_loopback(_) -> false.

env(Key, Default) ->
    application:get_env(uptimerl, Key, Default).

err(Fmt, Args) ->
    {error, unicode:characters_to_binary(io_lib:format(Fmt, Args))}.
