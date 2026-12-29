-module(uptimerl_upgrade_tests).

-include_lib("eunit/include/eunit.hrl").

-define(HANG_MS, 60000).

releases_dir_precedence_test() ->
    OrigEnv = application:get_env(sasl, releases_dir),
    OrigOs = os:getenv("RELDIR"),
    try
        application:unset_env(sasl, releases_dir),
        os:unsetenv("RELDIR"),
        ?assertEqual(filename:join(code:root_dir(), "releases"), uptimerl_upgrade:releases_dir()),

        os:putenv("RELDIR", "/tmp/uptimerl-reldir-env"),
        ?assertEqual("/tmp/uptimerl-reldir-env", uptimerl_upgrade:releases_dir()),

        application:set_env(sasl, releases_dir, "/tmp/uptimerl-reldir-sasl"),
        ?assertEqual("/tmp/uptimerl-reldir-sasl", uptimerl_upgrade:releases_dir())
    after
        restore_app_env(sasl, releases_dir, OrigEnv),
        restore_os_env("RELDIR", OrigOs)
    end.

release_root_precedence_test() ->
    OrigEnv = application:get_env(uptimerl, release_root),
    OrigOs = os:getenv("UPTIMERL_RELEASE_ROOT"),
    try
        application:unset_env(uptimerl, release_root),
        os:unsetenv("UPTIMERL_RELEASE_ROOT"),
        ?assertEqual(undefined, uptimerl_upgrade:release_root()),

        os:putenv("UPTIMERL_RELEASE_ROOT", "/opt/uptimerl-releases"),
        ?assertEqual("/opt/uptimerl-releases", uptimerl_upgrade:release_root()),

        application:set_env(uptimerl, release_root, "/srv/uptimerl-releases"),
        ?assertEqual("/srv/uptimerl-releases", uptimerl_upgrade:release_root())
    after
        restore_app_env(uptimerl, release_root, OrigEnv),
        restore_os_env("UPTIMERL_RELEASE_ROOT", OrigOs)
    end.

beam_digests_verify_and_refuse_tampering_test() ->
    with_tmp_dir("beam_digests", fun(Tmp) ->
        Ebin = filename:join(Tmp, "ebin"),
        ok = filelib:ensure_dir(filename:join(Ebin, "x")),
        ok = file:write_file(filename:join(Ebin, "a.beam"), <<"beam-a-v1">>),
        ok = file:write_file(filename:join(Ebin, "b.beam"), <<"beam-b-v1">>),
        ok = file:write_file(filename:join(Ebin, "uptimerl.app"), <<"ignored">>),

        {ok, Pairs} = uptimerl_upgrade:beam_digests(Ebin),
        ?assertEqual(2, length(Pairs)),
        DigestFile = filename:join(Tmp, "beam.sha256"),
        ok = file:write_file(DigestFile, uptimerl_upgrade:format_beam_digests(Pairs)),
        ?assertEqual(ok, uptimerl_upgrade:verify_beam_digests(Ebin, DigestFile)),

        %% Single-byte tamper must be refused.
        ok = file:write_file(filename:join(Ebin, "b.beam"), <<"beam-b-v2">>),
        ?assertEqual(
            {error, {digest_mismatch, {mismatch, "b.beam"}}},
            uptimerl_upgrade:verify_beam_digests(Ebin, DigestFile)
        ),

        %% Restore and add an unexpected extra .beam file.
        ok = file:write_file(filename:join(Ebin, "b.beam"), <<"beam-b-v1">>),
        ok = file:write_file(filename:join(Ebin, "c.beam"), <<"unexpected">>),
        ?assertEqual(
            {error, {digest_mismatch, {unexpected, "c.beam"}}},
            uptimerl_upgrade:verify_beam_digests(Ebin, DigestFile)
        ),

        %% Remove extra and delete an expected .beam file.
        ok = file:delete(filename:join(Ebin, "c.beam")),
        ok = file:delete(filename:join(Ebin, "a.beam")),
        ?assertEqual(
            {error, {digest_mismatch, {missing, "a.beam"}}},
            uptimerl_upgrade:verify_beam_digests(Ebin, DigestFile)
        ),

        %% Reject path traversal inside a digest manifest.
        EvilHex = binary:copy(<<"a">>, 64),
        ok = file:write_file(DigestFile, [EvilHex, "  ../evil.beam\n"]),
        ?assertMatch(
            {error, {digest_mismatch, {invalid_manifest, {invalid_entry, _}}}},
            uptimerl_upgrade:verify_beam_digests(Ebin, DigestFile)
        )
    end).

write_boot_script_uses_boot_var_test() ->
    with_tmp_dir("boot_script", fun(Tmp) ->
        Stage = filename:join(Tmp, "stage"),
        TargetRel = filename:join(Tmp, "rel"),
        Vsn = "0.8.99",
        Ebin = filename:join([Stage, "lib", "uptimerl-" ++ Vsn, "ebin"]),
        ok = filelib:ensure_dir(filename:join(Ebin, "x")),
        ok = filelib:ensure_dir(filename:join(TargetRel, "x")),

        AppBin = iolist_to_binary([
            "{application, uptimerl, [\n",
            "  {description, \"test\"},\n",
            "  {vsn, \"", Vsn, "\"},\n",
            "  {modules, []},\n",
            "  {registered, []},\n",
            "  {applications, [kernel, stdlib, sasl]}\n",
            "]}.\n"
        ]),
        ok = file:write_file(filename:join(Ebin, "uptimerl.app"), AppBin),

        ErtsVsn = erlang:system_info(version),
        KernelVsn = app_vsn(kernel),
        StdlibVsn = app_vsn(stdlib),
        SaslVsn = app_vsn(sasl),
        RelBin = iolist_to_binary(io_lib:format(
            "{release, {\"uptimerl\", ~p}, {erts, ~p}, [\n"
            "  {kernel, ~p},\n"
            "  {stdlib, ~p},\n"
            "  {sasl, ~p},\n"
            "  {uptimerl, ~p}\n"
            "]}.\n",
            [Vsn, ErtsVsn, KernelVsn, StdlibVsn, SaslVsn, Vsn]
        )),
        ok = file:write_file(filename:join(TargetRel, "uptimerl.rel"), RelBin),

        ?assertEqual(ok, uptimerl_upgrade:write_boot_script(TargetRel, Vsn, Stage)),
        {ok, BootBin} = file:read_file(filename:join(TargetRel, "start.boot")),
        {script, {"uptimerl", Vsn}, Instrs} = binary_to_term(BootBin),
        ExpectedPath = "$UPTIMERL_LIB/lib/uptimerl-" ++ Vsn ++ "/ebin",
        AllPaths = lists:append([P || {path, P} <- Instrs]),
        ?assert(lists:member(ExpectedPath, AllPaths)),
        {ok, CodeRootBin} = file:read_file(filename:join(TargetRel, "code_root")),
        ?assertEqual(filename:absname(Stage), string:trim(binary_to_list(CodeRootBin)))
    end).

release_state_escript_lifecycle_test_() ->
    {timeout, 70, fun() ->
        with_tmp_dir("release_state", fun(Tmp) ->
            Root = filename:join(Tmp, "root"),
            RelDir = filename:join(Tmp, "state_releases"),
            Stage = filename:join(Tmp, "stage_0_8_1"),
            Erts = "17.1.2",

            make_fake_root(Root, Erts, "0.8.0"),
            make_fake_stage(Stage, "0.8.1"),

            %% 1. First boot seeds RELDIR from ROOT/releases.
            {0, Out1} = run_release_state(["resolve", Root, RelDir]),
            ?assertEqual([Erts, "0.8.0"], lines(Out1)),
            ?assert(filelib:is_regular(filename:join(RelDir, "RELEASES"))),
            ?assert(filelib:is_regular(filename:join(RelDir, "start_erl.data"))),

            %% 2. Simulated live upgrade to 0.8.1 in read-only Stage.
            Vsn1Dir = filename:join(RelDir, "0.8.1"),
            ok = filelib:ensure_dir(filename:join(Vsn1Dir, "x")),
            ok = file:write_file(filename:join(RelDir, "start_erl.data"), Erts ++ " 0.8.1"),
            write_releases_file(RelDir, "0.8.1", Erts),
            write_boot_file(filename:join(Vsn1Dir, "start.boot"), "0.8.1"),
            ok = file:write_file(filename:join(Vsn1Dir, "code_root"), Stage ++ "\n"),
            {0, _} = run_release_state([
                "digest",
                filename:join([Stage, "lib", "uptimerl-0.8.1", "ebin"]),
                filename:join(Vsn1Dir, "beam.sha256")
            ]),
            {0, Out2} = run_release_state(["resolve", Root, RelDir]),
            ?assertEqual([Erts, "0.8.1", Stage], lines(Out2)),

            %% 3. Mismatched start.boot must refuse to start.
            write_boot_file(filename:join(Vsn1Dir, "start.boot"), "0.8.0"),
            {1, ErrBoot} = run_release_state(["resolve", Root, RelDir]),
            ?assertNotEqual(nomatch, string:find(ErrBoot, "boot file")),
            write_boot_file(filename:join(Vsn1Dir, "start.boot"), "0.8.1"),

            %% 4. Mismatched RELEASES vs start_erl.data must refuse to start.
            write_releases_file(RelDir, "0.8.0", Erts),
            {1, ErrRel} = run_release_state(["resolve", Root, RelDir]),
            ?assertNotEqual(nomatch, string:find(ErrRel, "disagrees with start_erl.data")),
            write_releases_file(RelDir, "0.8.1", Erts),

            %% 5. Tampered .beam in external stage must refuse at boot.
            BeamPath = filename:join([Stage, "lib", "uptimerl-0.8.1", "ebin", "mod.beam"]),
            ok = file:write_file(BeamPath, <<"tampered">>),
            {1, ErrDigest} = run_release_state(["resolve", Root, RelDir]),
            ?assertNotEqual(nomatch, string:find(ErrDigest, "digest mismatch")),
            ok = file:write_file(BeamPath, <<"beam-0.8.1">>),
            {0, _} = run_release_state(["resolve", Root, RelDir]),

            %% 6. Newer base image (0.9.0) must override older upgraded state (0.8.1).
            NewRoot = filename:join(Tmp, "root_0_9_0"),
            make_fake_root(NewRoot, Erts, "0.9.0"),
            {0, OutNew} = run_release_state(["resolve", NewRoot, RelDir]),
            ?assertEqual([Erts, "0.9.0"], lines(OutNew))
        end)
    end}.

%%--------------------------------------------------------------------
%% Helpers
%%--------------------------------------------------------------------

make_fake_root(Root, Erts, Vsn) ->
    RelVsnDir = filename:join([Root, "releases", Vsn]),
    EbinDir = filename:join([Root, "lib", "uptimerl-" ++ Vsn, "ebin"]),
    ok = filelib:ensure_dir(filename:join(RelVsnDir, "x")),
    ok = filelib:ensure_dir(filename:join(EbinDir, "x")),
    ok = file:write_file(filename:join([Root, "releases", "start_erl.data"]), Erts ++ " " ++ Vsn),
    write_releases_file(filename:join(Root, "releases"), Vsn, Erts),
    write_boot_file(filename:join(RelVsnDir, "start.boot"), Vsn),
    ok = file:write_file(filename:join(EbinDir, "mod.beam"), <<"beam-", (list_to_binary(Vsn))/binary>>).

make_fake_stage(Stage, Vsn) ->
    EbinDir = filename:join([Stage, "lib", "uptimerl-" ++ Vsn, "ebin"]),
    ok = filelib:ensure_dir(filename:join(EbinDir, "x")),
    ok = file:write_file(filename:join(EbinDir, "mod.beam"), <<"beam-", (list_to_binary(Vsn))/binary>>).

write_releases_file(Dir, Vsn, Erts) ->
    Term = [{release, "uptimerl", Vsn, Erts, [{uptimerl, Vsn, "./lib/uptimerl-" ++ Vsn}], permanent}],
    ok = file:write_file(filename:join(Dir, "RELEASES"), io_lib:format("~p.~n", [Term])).

write_boot_file(Path, Vsn) ->
    ok = file:write_file(Path, term_to_binary({script, {"uptimerl", Vsn}, []})).

lines(Str) ->
    [string:trim(L) || L <- string:split(Str, "\n", all), string:trim(L) =/= ""].

app_vsn(App) ->
    _ = application:load(App),
    {ok, Vsn} = application:get_key(App, vsn),
    Vsn.

restore_app_env(App, Key, undefined) ->
    application:unset_env(App, Key);
restore_app_env(App, Key, {ok, Val}) ->
    application:set_env(App, Key, Val).

restore_os_env(Key, false) ->
    os:unsetenv(Key);
restore_os_env(Key, Val) ->
    os:putenv(Key, Val).

with_tmp_dir(Prefix, Fun) ->
    Unique = integer_to_list(erlang:unique_integer([positive, monotonic])),
    Dir = filename:join([repo_root(), "_build", "test", "uptimerl_upgrade_" ++ Prefix ++ "_" ++ Unique]),
    ok = filelib:ensure_dir(filename:join(Dir, "x")),
    try
        Fun(Dir)
    after
        _ = file:del_dir_r(Dir)
    end.

repo_root() ->
    {ok, Cwd} = file:get_cwd(),
    find_root(Cwd).

find_root(Dir) ->
    Script = filename:join([Dir, "tools", "release_state.escript"]),
    case filelib:is_file(Script) of
        true -> Dir;
        false ->
            Parent = filename:dirname(Dir),
            case Parent =:= Dir of
                true -> error(repo_root_not_found);
                false -> find_root(Parent)
            end
    end.

run_release_state(Args) ->
    Escript = os:find_executable("escript"),
    Script = filename:join([repo_root(), "tools", "release_state.escript"]),
    Port = open_port(
        {spawn_executable, Escript},
        [{args, [Script | Args]}, stderr_to_stdout, exit_status, binary]
    ),
    collect_port(Port, []).

collect_port(Port, Acc) ->
    receive
        {Port, {data, Bin}} ->
            collect_port(Port, [Bin | Acc]);
        {Port, {exit_status, Status}} ->
            {Status, binary_to_list(iolist_to_binary(lists:reverse(Acc)))}
    after ?HANG_MS ->
        port_close(Port),
        {timeout, ""}
    end.
