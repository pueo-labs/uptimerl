-module(uptimerl_cert).

-export([server_tls_opts/0]).

%% Returns OTP ssl server certificate options using either operator-supplied
%% certfile/keyfile or a freshly generated pure-Erlang ECDSA P-256 / SHA-256
%% X.509v3 certificate via OTP public_key (zero external tools or ports).
-spec server_tls_opts() -> [ssl:tls_server_option()].
server_tls_opts() ->
    CertFile = application:get_env(uptimerl, tls_certfile, undefined),
    KeyFile = application:get_env(uptimerl, tls_keyfile, undefined),
    case {CertFile, KeyFile} of
        {C, K} when is_list(C), is_list(K) ->
            [{certfile, C}, {keyfile, K}];
        _ ->
            generate_ephemeral_opts()
    end.

generate_ephemeral_opts() ->
    #{server_config := ServerConf} = public_key:pkix_test_data(#{
        server_chain => #{
            root => [{key, {namedCurve, secp256r1}}, {digest, sha256}],
            intermediates => [],
            peer => [{key, {namedCurve, secp256r1}}, {digest, sha256}]
        },
        client_chain => #{
            root => [{key, {namedCurve, secp256r1}}, {digest, sha256}],
            intermediates => [],
            peer => [{key, {namedCurve, secp256r1}}, {digest, sha256}]
        }
    }),
    ServerConf.
