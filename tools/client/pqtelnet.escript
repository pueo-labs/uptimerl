#!/usr/bin/env escript
%%! -noshell

%% Terminal client for uptimerl over authenticated hybrid TLS 1.3.
%%
%% Usage: pqtelnet.escript [host] [port] [--ca FILE] [--name SERVER_NAME] [--auth-policy any|pq_only]
%%
%% The server's certificate and name are always verified, and the key exchange
%% must be x25519mlkem768. There is no option to relax either. For localhost the
%% trust anchor is the one made by the setup step. For any other host it is the
%% system trust store unless --ca names a file. --name is for connecting by an
%% address that differs from the name in the certificate. --auth-policy pq_only
%% requires a post-quantum ML-DSA server certificate and refuses classical certs.

-mode(compile).

-include_lib("public_key/include/public_key.hrl").

-define(GROUP, x25519mlkem768).
-define(DRAIN_MS, 10000).

main(Args) ->
    #{host := Host, port := Port, auth_policy := AuthPolicy} = Opts =
        parse(Args, #{host => "localhost", port => 4000, auth_policy => any}, []),
    {ok, _} = application:ensure_all_started(ssl),
    lists:member(?GROUP, ssl:groups(default)) orelse
        fail(2, "This Erlang build cannot negotiate x25519mlkem768. Use Erlang/OTP 29 with OpenSSL 3.5 or newer.", []),
    AuthOpts = auth_opts(AuthPolicy),
    {TrustLabel, Trust} = trust(Host, Opts),
    Name = maps:get(name, Opts, Host),
    TlsOpts = [
        binary,
        {packet, raw},
        {active, true},
        {versions, ['tlsv1.3']},
        {supported_groups, [?GROUP]},
        {verify, verify_peer},
        {log_level, none},
        Trust
        | AuthOpts ++ [{server_name_indication, Name} || is_map_key(name, Opts)]
    ],
    case ssl:connect(Host, Port, TlsOpts, 10000) of
        {ok, Sock} ->
            {ok, Info} = ssl:connection_information(Sock, [protocol, selected_group]),
            {PeerAlg, PeerClass} = peer_cert_summary(Sock),
            io:format("Verified ~ts using ~ts.~n"
                      "Encrypted with ~p, key exchange ~p (post-quantum hybrid).~n"
                      "Peer certificate: ~p (~s, auth policy: ~p).~n",
                [Name, TrustLabel,
                 proplists:get_value(protocol, Info),
                 proplists:get_value(selected_group, Info),
                 PeerAlg, PeerClass, AuthPolicy]),
            Self = self(),
            _ = spawn_link(fun() -> read_stdin(Self) end),
            loop(Sock, <<>>, infinity);
        {error, Reason} ->
            fail(1, "Not connected to ~ts:~p. ~ts~nNothing was sent.", [Host, Port, explain(Reason, AuthPolicy)])
    end.

parse(["--ca", File | Rest], Opts, Pos) -> parse(Rest, Opts#{ca => File}, Pos);
parse(["--name", Name | Rest], Opts, Pos) -> parse(Rest, Opts#{name => Name}, Pos);
parse(["--auth-policy", "any" | Rest], Opts, Pos) -> parse(Rest, Opts#{auth_policy := any}, Pos);
parse(["--auth-policy", "pq_only" | Rest], Opts, Pos) -> parse(Rest, Opts#{auth_policy := pq_only}, Pos);
parse(["--auth-policy", Other | _], _Opts, _Pos) ->
    fail(2, "Auth policy must be any or pq_only, not ~ts", [Other]);
parse(["--" ++ _ = Flag | _], _Opts, _Pos) -> fail(2, "Unknown or incomplete option ~ts", [Flag]);
parse([Arg | Rest], Opts, Pos) -> parse(Rest, Opts, Pos ++ [Arg]);
parse([], Opts, []) -> Opts;
parse([], Opts, [Host]) -> Opts#{host := Host};
parse([], Opts, [Host, Port]) ->
    try Opts#{host := Host, port := list_to_integer(Port)}
    catch error:badarg -> fail(2, "Port must be a number, not ~ts", [Port])
    end;
parse([], _, _) -> fail(2, "Usage: pqtelnet.escript [host] [port] [--ca FILE] [--name SERVER_NAME] [--auth-policy any|pq_only]", []).

auth_opts(any) ->
    [];
auth_opts(pq_only) ->
    Algs = [A || A <- [mldsa87, mldsa65, mldsa44], lists:member(A, ssl:signature_algs(default, 'tlsv1.3'))],
    Algs =/= [] orelse
        fail(2, "This Erlang build cannot require ML-DSA peer authentication. Use Erlang/OTP 29 with OpenSSL 3.5 or newer.", []),
    [{signature_algs, Algs}, {signature_algs_cert, Algs}].

peer_cert_summary(Sock) ->
    case ssl:peercert(Sock) of
        {ok, Der} ->
            #'OTPCertificate'{
                tbsCertificate = #'OTPTBSCertificate'{
                    subjectPublicKeyInfo = #'OTPSubjectPublicKeyInfo'{
                        algorithm = #'PublicKeyAlgorithm'{algorithm = KeyOid, parameters = Params}
                    }
                }
            } = public_key:pkix_decode_cert(Der, otp),
            Alg = cert_key_alg(KeyOid, Params),
            Class =
                case lists:prefix("mldsa", atom_to_list(Alg)) orelse lists:prefix("slh_dsa", atom_to_list(Alg)) of
                    true -> "post-quantum";
                    false -> "classical"
                end,
            {Alg, Class};
        {error, _} ->
            {unknown, "unknown"}
    end.

cert_key_alg(?'id-ml-dsa-87', _) -> mldsa87;
cert_key_alg(?'id-ml-dsa-65', _) -> mldsa65;
cert_key_alg(?'id-ml-dsa-44', _) -> mldsa44;
cert_key_alg(?'id-ecPublicKey', {namedCurve, ?'secp256r1'}) -> ecdsa_p256;
cert_key_alg(?'id-ecPublicKey', {namedCurve, ?'secp384r1'}) -> ecdsa_p384;
cert_key_alg(?'id-ecPublicKey', {namedCurve, ?'secp521r1'}) -> ecdsa_p521;
cert_key_alg(?'id-ecPublicKey', _) -> ecdsa;
cert_key_alg(?'id-Ed25519', _) -> ed25519;
cert_key_alg(?'id-Ed448', _) -> ed448;
cert_key_alg(?'rsaEncryption', _) -> rsa;
cert_key_alg(_, _) -> unknown.

trust(_Host, #{ca := File}) ->
    filelib:is_regular(File) orelse fail(1, "No trust anchor at ~ts", [File]),
    {File, {cacertfile, File}};
trust(Host, _Opts) when Host =:= "localhost"; Host =:= "127.0.0.1"; Host =:= "::1" ->
    Script = filename:dirname(filename:absname(escript:script_name())),
    Dirs = [".", filename:join(Script, ".."), filename:join(Script, "../..")],
    case [F || D <- Dirs, F <- [filename:join(D, "data/identity/ca.pem")], filelib:is_regular(F)] of
        [File | _] -> {"this machine's trust anchor", {cacertfile, File}};
        [] -> fail(1, "No local trust anchor found. Create the server identity first, or pass --ca FILE.", [])
    end;
trust(_Host, _Opts) ->
    {"the system trust store", {cacerts, public_key:cacerts_get()}}.

explain({tls_alert, {unknown_ca, _}}, _Policy) ->
    "The server's certificate was not issued by an authority you trust.";
explain({tls_alert, {bad_certificate, Text}}, _Policy) ->
    case string:find(Text, "hostname_check_failed") of
        nomatch -> "The server's certificate is not valid.";
        _ -> "The server's certificate is for a different name."
    end;
explain({tls_alert, {certificate_expired, _}}, _Policy) ->
    "The server's certificate has expired.";
explain({tls_alert, {Alert, _}}, pq_only) when Alert =:= insufficient_security; Alert =:= handshake_failure ->
    "The server did not satisfy the required post-quantum key exchange and certificate authentication policy (pq_only).";
explain({tls_alert, {Alert, _}}, _Policy) when Alert =:= insufficient_security; Alert =:= handshake_failure ->
    "The server does not offer the required key exchange.";
explain({tls_alert, {Alert, _}}, _Policy) ->
    io_lib:format("The TLS handshake failed (~p).", [Alert]);
explain(econnrefused, _Policy) ->
    "No server is listening there.";
explain(Reason, _Policy) ->
    io_lib:format("~p. If the server runs the retro profile, use a telnet client on that machine.", [Reason]).

read_stdin(Parent) ->
    case io:get_line("") of
        Line when is_list(Line); is_binary(Line) ->
            Parent ! {line, unicode:characters_to_binary(Line)},
            read_stdin(Parent);
        _ ->
            Parent ! eof
    end.

%% After end of input, replies to piped commands still arrive, so wait for the
%% server to close or go quiet.
loop(Sock, Held, Wait) ->
    receive
        {ssl, Sock, Data} ->
            {Text, Rest} = strip(<<Held/binary, Data/binary>>, <<>>),
            io:put_chars(Text),
            loop(Sock, Rest, Wait);
        {line, Line} ->
            _ = ssl:send(Sock, Line),
            loop(Sock, Held, Wait);
        eof ->
            loop(Sock, Held, ?DRAIN_MS);
        {ssl_closed, Sock} ->
            io:format("~nConnection closed.~n"),
            halt(0);
        {ssl_error, Sock, Reason} ->
            fail(1, "~nConnection lost: ~p", [Reason])
    after Wait ->
        halt(0)
    end.

%% Removes telnet negotiation. An unfinished sequence is held for the next read.
strip(<<255, 250, Rest/binary>> = All, Acc) ->
    case binary:split(Rest, <<255, 240>>) of
        [_, After] -> strip(After, Acc);
        [_] -> {Acc, All}
    end;
strip(<<255, 255, Rest/binary>>, Acc) -> strip(Rest, <<Acc/binary, 255>>);
strip(<<255, Cmd, _Opt, Rest/binary>>, Acc) when Cmd >= 251 -> strip(Rest, Acc);
strip(<<255, Cmd, Rest/binary>>, Acc) when Cmd < 250 -> strip(Rest, Acc);
strip(<<255, _/binary>> = All, Acc) -> {Acc, All};
strip(<<C, Rest/binary>>, Acc) -> strip(Rest, <<Acc/binary, C>>);
strip(<<>>, Acc) -> {Acc, <<>>}.

fail(Code, Fmt, Args) ->
    io:format(standard_error, Fmt ++ "~n", Args),
    halt(Code).
