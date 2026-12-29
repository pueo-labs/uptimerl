#!/usr/bin/env escript
%%! -noshell

%% Creates the local server identity used by the default secure profile, or with
%% 'ssh' the host key for the opt-in ssh profile.
%% Usage:
%%   escript tools/identity.escript [directory] [--pq | --algorithm ecdsa_p256|mldsa87]
%%   escript tools/identity.escript [directory] ssh
%% Default directory is data/identity; default algorithm is ecdsa_p256.
%% Run once per machine, after 'rebar3 compile'. It never replaces an identity.

main(Args) ->
    Opts = parse(Args, #{dir => "data/identity", mode => tls, algorithm => ecdsa_p256}, []),
    Root = filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    Ebins =
        filelib:wildcard(filename:join(Root, "lib/uptimerl-*/ebin")) ++
        filelib:wildcard(filename:join(Root, "_build/default/lib/uptimerl/ebin")),
    ok = code:add_pathsz(Ebins),
    {ok, _} = application:ensure_all_started(ssl),
    case code:ensure_loaded(uptimerl_identity) of
        {module, _} -> run(Opts);
        {error, _} -> fail("Run 'rebar3 compile' first.", [])
    end.

run(#{mode := ssh, dir := Dir}) ->
    create_ssh(Dir);
run(#{mode := tls, dir := Dir, algorithm := Alg}) ->
    create(Dir, Alg).

parse(["ssh" | Rest], Opts, Pos) ->
    parse(Rest, Opts#{mode := ssh}, Pos);
parse(["--pq" | Rest], Opts, Pos) ->
    parse(Rest, Opts#{algorithm := mldsa87}, Pos);
parse(["--algorithm", "mldsa87" | Rest], Opts, Pos) ->
    parse(Rest, Opts#{algorithm := mldsa87}, Pos);
parse(["--algorithm", "ecdsa_p256" | Rest], Opts, Pos) ->
    parse(Rest, Opts#{algorithm := ecdsa_p256}, Pos);
parse(["--algorithm", Other | _], _Opts, _Pos) ->
    fail("Unsupported algorithm ~ts. Use ecdsa_p256 or mldsa87.", [Other]);
parse(["--" ++ _ = Flag | _], _Opts, _Pos) ->
    fail("Unknown or incomplete option ~ts", [Flag]);
parse([Arg | Rest], Opts, Pos) ->
    parse(Rest, Opts, Pos ++ [Arg]);
parse([], Opts, []) ->
    Opts;
parse([], Opts, [Dir]) ->
    Opts#{dir := Dir};
parse([], _, _) ->
    fail("Usage: identity.escript [directory] [ssh | --pq | --algorithm ecdsa_p256|mldsa87]", []).

create(Dir, Alg) ->
    case uptimerl_identity:create(Dir, #{algorithm => Alg}) of
        {ok, #{ca := Ca, key := Key}} ->
            FpLine =
                case uptimerl_identity:inspect_cert(Ca) of
                    {ok, #{sha256_fingerprint := Fp}} ->
                        io_lib:format("  CA SHA-256:   ~s~n", [Fp]);
                    _ ->
                        ""
                end,
            io:format("Created a server identity for localhost (~p).~n"
                      "  Trust anchor: ~ts~n~s"
                      "  Private key:  ~ts (keep this private)~n", [Alg, Ca, FpLine, Key]);
        {error, {already_exists, File}} ->
            fail("~ts already exists, so nothing was changed. To start over, delete the directory yourself. "
                 "Every client must then be given the new ca.pem.", [File]);
        {error, pq_auth_unsupported} ->
            fail("This Erlang build cannot create ML-DSA-87 identities. Use Erlang/OTP 29 with OpenSSL 3.5 or newer.", []);
        {error, Reason} ->
            fail("Cannot write to ~ts: ~ts", [Dir, file:format_error(Reason)])
    end.

create_ssh(Dir) ->
    case uptimerl_identity:create_ssh(Dir) of
        {ok, #{key := Key, pub := Pub}} ->
            KnownLine = known_hosts_line(Dir),
            io:format("Created an SSH host key.~n"
                      "  Fingerprint:  ~ts~n"
                      "  known_hosts:  ~ts~n"
                      "  Public key:   ~ts~n"
                      "  Private key:  ~ts (keep this private)~n"
                      "Share the known_hosts line with players so they verify the host on first use,~n"
                      "and join as a guest without offering personal keys:~n"
                      "  ssh -o IdentitiesOnly=yes -o IdentityFile=none -o StrictHostKeyChecking=yes "
                      "-o UserKnownHostsFile=<known_hosts> -p 4000 guest@localhost~n",
                      [fingerprint(Dir), KnownLine, Pub, Key]);
        {error, {already_exists, File}} ->
            fail("~ts already exists, so nothing was changed. Its fingerprint is ~ts", [File, fingerprint(Dir)]);
        {error, Reason} ->
            fail("Cannot write to ~ts: ~ts", [Dir, file:format_error(Reason)])
    end.

fingerprint(Dir) ->
    case uptimerl_ssh:fingerprint(Dir) of
        {ok, Fingerprint} -> Fingerprint;
        {error, _} -> "unreadable"
    end.

known_hosts_line(Dir) ->
    case uptimerl_ssh:known_hosts_line(Dir, "localhost", 4000) of
        {ok, Line} -> Line;
        {error, _} -> "unreadable"
    end.

fail(Fmt, Args) ->
    io:format(standard_error, Fmt ++ "~n", Args),
    halt(1).
