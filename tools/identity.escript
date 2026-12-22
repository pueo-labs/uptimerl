#!/usr/bin/env escript
%%! -noshell

%% Creates the local server identity used by the default secure profile, or with
%% 'ssh' the host key for the ssh profile.
%% Usage: escript tools/identity.escript [directory [ssh]]    (default data/identity)
%% Run once per machine, after 'rebar3 compile'. It never replaces an identity.

main([]) ->
    main(["data/identity"]);
main([Dir]) ->
    main(Dir, fun create/1);
main([Dir, "ssh"]) ->
    main(Dir, fun create_ssh/1);
main(_) ->
    fail("Usage: identity.escript [directory [ssh]]", []).

main(Dir, Create) ->
    Root = filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    Ebins =
        filelib:wildcard(filename:join(Root, "lib/uptimerl-*/ebin")) ++
        filelib:wildcard(filename:join(Root, "_build/default/lib/uptimerl/ebin")),
    ok = code:add_pathsz(Ebins),
    {ok, _} = application:ensure_all_started(public_key),
    case code:ensure_loaded(uptimerl_identity) of
        {module, _} -> Create(Dir);
        {error, _} -> fail("Run 'rebar3 compile' first.", [])
    end.

create(Dir) ->
    case uptimerl_identity:create(Dir) of
        {ok, #{ca := Ca, key := Key}} ->
            io:format("Created a server identity for localhost.~n"
                      "  Trust anchor: ~ts~n  Private key:  ~ts (keep this private)~n", [Ca, Key]);
        {error, {already_exists, File}} ->
            fail("~ts already exists, so nothing was changed. To start over, delete the directory yourself. "
                 "Every client must then be given the new ca.pem.", [File]);
        {error, Reason} ->
            fail("Cannot write to ~ts: ~ts", [Dir, file:format_error(Reason)])
    end.

create_ssh(Dir) ->
    case uptimerl_identity:create_ssh(Dir) of
        {ok, #{key := Key, pub := Pub}} ->
            io:format("Created an SSH host key.~n  Fingerprint: ~ts~n  Public key:  ~ts~n"
                      "  Private key: ~ts (keep this private)~n"
                      "Put the fingerprint in your invitations.~n", [fingerprint(Dir), Pub, Key]);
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

fail(Fmt, Args) ->
    io:format(standard_error, Fmt ++ "~n", Args),
    halt(1).
