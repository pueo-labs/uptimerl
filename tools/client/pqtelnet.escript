#!/usr/bin/env escript
%%! -noshell

%% Terminal client for uptimerl over authenticated hybrid TLS 1.3.
%%
%% Usage: pqtelnet.escript [host] [port] [--ca FILE] [--name SERVER_NAME]
%%
%% The server's certificate and name are always verified, and the key exchange
%% must be x25519mlkem768. There is no option to relax either. For localhost the
%% trust anchor is the one made by the setup step. For any other host it is the
%% system trust store unless --ca names a file. --name is for connecting by an
%% address that differs from the name in the certificate.

-mode(compile).

-define(GROUP, x25519mlkem768).
-define(DRAIN_MS, 10000).

main(Args) ->
    #{host := Host, port := Port} = Opts = parse(Args, #{host => "localhost", port => 4000}, []),
    {ok, _} = application:ensure_all_started(ssl),
    lists:member(?GROUP, ssl:groups(default)) orelse
        fail(2, "This Erlang build cannot negotiate x25519mlkem768. Use Erlang/OTP 29 with OpenSSL 3.5 or newer.", []),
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
        | [{server_name_indication, Name} || is_map_key(name, Opts)]
    ],
    case ssl:connect(Host, Port, TlsOpts, 10000) of
        {ok, Sock} ->
            {ok, Info} = ssl:connection_information(Sock, [protocol, selected_group]),
            io:format("Verified ~ts using ~ts.~nEncrypted with ~p, key exchange ~p (post-quantum hybrid).~n",
                [Name, TrustLabel, proplists:get_value(protocol, Info), proplists:get_value(selected_group, Info)]),
            Self = self(),
            _ = spawn_link(fun() -> read_stdin(Self) end),
            loop(Sock, <<>>, infinity);
        {error, Reason} ->
            fail(1, "Not connected to ~ts:~p. ~ts~nNothing was sent.", [Host, Port, explain(Reason)])
    end.

parse(["--ca", File | Rest], Opts, Pos) -> parse(Rest, Opts#{ca => File}, Pos);
parse(["--name", Name | Rest], Opts, Pos) -> parse(Rest, Opts#{name => Name}, Pos);
parse(["--" ++ _ = Flag | _], _Opts, _Pos) -> fail(2, "Unknown or incomplete option ~ts", [Flag]);
parse([Arg | Rest], Opts, Pos) -> parse(Rest, Opts, Pos ++ [Arg]);
parse([], Opts, []) -> Opts;
parse([], Opts, [Host]) -> Opts#{host := Host};
parse([], Opts, [Host, Port]) ->
    try Opts#{host := Host, port := list_to_integer(Port)}
    catch error:badarg -> fail(2, "Port must be a number, not ~ts", [Port])
    end;
parse([], _, _) -> fail(2, "Usage: pqtelnet.escript [host] [port] [--ca FILE] [--name SERVER_NAME]", []).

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

explain({tls_alert, {unknown_ca, _}}) ->
    "The server's certificate was not issued by an authority you trust.";
explain({tls_alert, {bad_certificate, Text}}) ->
    case string:find(Text, "hostname_check_failed") of
        nomatch -> "The server's certificate is not valid.";
        _ -> "The server's certificate is for a different name."
    end;
explain({tls_alert, {certificate_expired, _}}) ->
    "The server's certificate has expired.";
explain({tls_alert, {Alert, _}}) when Alert =:= insufficient_security; Alert =:= handshake_failure ->
    "The server does not offer the required key exchange.";
explain({tls_alert, {Alert, _}}) ->
    io_lib:format("The TLS handshake failed (~p).", [Alert]);
explain(econnrefused) ->
    "No server is listening there.";
explain(Reason) ->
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
