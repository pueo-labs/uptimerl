#!/usr/bin/env escript
%%! -noshell

%% Creates the local server identity used by the default secure profile.
%% Usage: escript tools/identity.escript [directory]    (default data/identity)
%% Run once per machine, after 'rebar3 compile'. It never replaces an identity.

main([]) ->
    main(["data/identity"]);
main([Dir]) ->
    Root = filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    Ebins =
        filelib:wildcard(filename:join(Root, "lib/uptimerl-*/ebin")) ++
        filelib:wildcard(filename:join(Root, "_build/default/lib/uptimerl/ebin")),
    ok = code:add_pathsz(Ebins),
    {ok, _} = application:ensure_all_started(public_key),
    case code:ensure_loaded(uptimerl_identity) of
        {module, _} -> create(Dir);
        {error, _} -> fail("Run 'rebar3 compile' first.", [])
    end;
main(_) ->
    fail("Usage: identity.escript [directory]", []).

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

fail(Fmt, Args) ->
    io:format(standard_error, Fmt ++ "~n", Args),
    halt(1).
