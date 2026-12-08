#!/usr/bin/env escript
%%! -noshell

%% Pure Erlang/OTP 29 Quantum-Resistant Telnet-over-TLS 1.3 client for uptimerl.
%% Connects using OTP ssl prioritizing x25519mlkem768 (ML-KEM-768 + X25519).
%% Usage:
%%   escript tools/client/pqtelnet.escript [host] [port] [--pq-only]

-mode(compile).

main(Args) ->
    {Host, Port, PqOnly} = parse_args(Args),
    {ok, _} = application:ensure_all_started(ssl),
    Avail = ssl:groups(default),
    PqGroups = [G || G <- Avail, string:find(atom_to_list(G), "mlkem") =/= nomatch],
    Groups =
        case {PqOnly, PqGroups} of
            {true, []} ->
                io:format(standard_error, "Error: local OpenSSL/OTP build does not advertise ML-KEM groups (available: ~p).~n", [Avail]),
                halt(2);
            {true, Pqs} ->
                Pqs;
            {false, _} ->
                Pref = [G || G <- [x25519mlkem768, x25519, secp256r1], lists:member(G, Avail)],
                case Pref of [] -> Avail; _ -> Pref end
        end,
    Opts = [
        binary,
        {packet, raw},
        {active, true},
        {versions, ['tlsv1.3']},
        {supported_groups, Groups},
        {verify, verify_none}
    ],
    case ssl:connect(Host, Port, Opts, 5000) of
        {ok, Sock} ->
            {ok, Info} = ssl:connection_information(Sock, [protocol, selected_cipher_suite, selected_group]),
            Proto = proplists:get_value(protocol, Info, 'tlsv1.3'),
            Group = proplists:get_value(selected_group, Info, unknown),
            Cipher =
                case proplists:get_value(selected_cipher_suite, Info, #{}) of
                    #{cipher := C} -> C;
                    _ -> unknown
                end,
            io:format("Connected via ~p | group: ~p | cipher: ~p~n", [Proto, Group, Cipher]),
            Self = self(),
            _ = spawn_link(fun() -> stdin_loop(Self) end),
            net_loop(Sock);
        {error, Reason} ->
            io:format(standard_error, "Connection failed (~s:~p): ~p~n", [Host, Port, Reason]),
            halt(1)
    end.

parse_args(Args) ->
    PqOnly = lists:member("--pq-only", Args),
    Clean = [A || A <- Args, A =/= "--pq-only"],
    case Clean of
        [] -> {"127.0.0.1", 4000, PqOnly};
        [H] -> {H, 4000, PqOnly};
        [H, P | _] -> {H, list_to_integer(P), PqOnly}
    end.

stdin_loop(Parent) ->
    case io:get_line("") of
        eof ->
            Parent ! stdin_eof;
        {error, _} ->
            Parent ! stdin_eof;
        Line ->
            Parent ! {stdin_line, list_to_binary(Line)},
            stdin_loop(Parent)
    end.

net_loop(Sock) ->
    receive
        {ssl, Sock, Data} ->
            io:put_chars(strip_iac(Data)),
            net_loop(Sock);
        {stdin_line, Bin} ->
            ok = ssl:send(Sock, Bin),
            net_loop(Sock);
        stdin_eof ->
            _ = ssl:close(Sock),
            halt(0);
        {ssl_closed, Sock} ->
            io:format("~nConnection closed.~n"),
            halt(0);
        {ssl_error, Sock, Reason} ->
            io:format(standard_error, "~nTLS error: ~p~n", [Reason]),
            halt(1)
    end.

strip_iac(<<>>) -> <<>>;
strip_iac(<<255, Opt, _, Rest/binary>>) when Opt >= 251, Opt =< 254 -> strip_iac(Rest);
strip_iac(<<255, 250, Rest/binary>>) -> strip_iac(skip_se(Rest));
strip_iac(<<255, _, Rest/binary>>) -> strip_iac(Rest);
strip_iac(<<C, Rest/binary>>) -> <<C, (strip_iac(Rest))/binary>>.

skip_se(<<>>) -> <<>>;
skip_se(<<255, 240, Rest/binary>>) -> Rest;
skip_se(<<_, Rest/binary>>) -> skip_se(Rest).
