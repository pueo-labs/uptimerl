-module(uptimerl_audit_tests).

-include_lib("eunit/include/eunit.hrl").

audit_passes_on_repo_test_() ->
    {timeout, 20, fun() ->
        {Status, Out} = run_auditor(repo_root()),
        ?assertEqual(0, Status),
        ?assertNotEqual(nomatch, string:find(Out, "audit: PASS"))
    end}.

audit_rejects_planted_violations_test_() ->
    {timeout, 45, fun() ->
        run_planted_violations()
    end}.

run_planted_violations() ->
    TmpBase = make_tmp_dir("uptimerl_audit_test"),
    try
        %% 1. Planted erlang:load_nif
        Dir1 = setup_clean_fixture(filename:join(TmpBase, "v_nif")),
        write_src(Dir1, "bad_nif.erl",
            "-module(bad_nif).\n"
            "-export([f/0]).\n"
            "f() -> erlang:load_nif(\"x\", 0).\n"),
        {S1, O1} = run_auditor(Dir1),
        ?assertEqual(1, S1),
        ?assertNotEqual(nomatch, string:find(O1, "erlang:load_nif")),

        %% 2. Planted open_port and os:cmd
        Dir2 = setup_clean_fixture(filename:join(TmpBase, "v_port")),
        write_src(Dir2, "bad_port.erl",
            "-module(bad_port).\n"
            "-export([f/0, g/0]).\n"
            "f() -> open_port({spawn, \"echo\"}, []).\n"
            "g() -> os:cmd(\"ls\").\n"),
        {S2, O2} = run_auditor(Dir2),
        ?assertEqual(1, S2),
        ?assertNotEqual(nomatch, string:find(O2, "open_port")),
        ?assertNotEqual(nomatch, string:find(O2, "os:cmd")),

        %% 3. Planted code:purge and fun law_* capture
        Dir3 = setup_clean_fixture(filename:join(TmpBase, "v_law")),
        write_src(Dir3, "bad_law.erl",
            "-module(bad_law).\n"
            "-export([f/0, g/0]).\n"
            "f() -> code:purge(law_gravity).\n"
            "g() -> fun law_gravity:fall_damage/2.\n"),
        {S3, O3} = run_auditor(Dir3),
        ?assertEqual(1, S3),
        ?assertNotEqual(nomatch, string:find(O3, "code:purge")),
        ?assertNotEqual(nomatch, string:find(O3, "fun law_gravity:fall_damage/2")),

        %% 4. Planted non-empty deps and forbidden .c file
        Dir4 = setup_clean_fixture(filename:join(TmpBase, "v_deps")),
        ok = file:write_file(filename:join(Dir4, "rebar.config"),
            "{deps, [{cowboy, \"2.12.0\"}]}.\n"),
        write_src(Dir4, "evil.c", "int main() { return 0; }\n"),
        {S4, O4} = run_auditor(Dir4),
        ?assertEqual(1, S4),
        ?assertNotEqual(nomatch, string:find(O4, "non-empty deps")),
        ?assertNotEqual(nomatch, string:find(O4, "forbidden file")),

        %% 5. Planted non-loopback sys.config default and brutal_purge appup
        Dir5 = setup_clean_fixture(filename:join(TmpBase, "v_ip")),
        ok = file:write_file(filename:join([Dir5, "config", "sys.config"]),
            "[{uptimerl, [{listen_ip, {0, 0, 0, 0}}]}].\n"),
        write_src(Dir5, "uptimerl.appup.src",
            "{\"0.1.0\", [{\"0.0.9\", [{load_module, foo, brutal_purge, soft_purge, []}]}], []}.\n"),
        {S5, O5} = run_auditor(Dir5),
        ?assertEqual(1, S5),
        ?assertNotEqual(nomatch, string:find(O5, "listen_ip")),
        ?assertNotEqual(nomatch, string:find(O5, "brutal_purge")),

        %% 6. Planted distribution flags, which would open epmd and a second listener
        Dir6 = setup_clean_fixture(filename:join(TmpBase, "v_dist")),
        ok = file:write_file(filename:join([Dir6, "config", "vm.args"]),
            "-sname world\n-setcookie public\n"),
        {S6, O6} = run_auditor(Dir6),
        ?assertEqual(1, S6),
        ?assertNotEqual(nomatch, string:find(O6, "-sname")),
        ?assertNotEqual(nomatch, string:find(O6, "-setcookie"))
    after
        _ = file:del_dir_r(TmpBase)
    end.

repo_root() ->
    {ok, Cwd} = file:get_cwd(),
    find_root(Cwd).

find_root(Dir) ->
    Script = filename:join([Dir, "tools", "audit", "audit.escript"]),
    case filelib:is_file(Script) of
        true -> Dir;
        false ->
            Parent = filename:dirname(Dir),
            case Parent =:= Dir of
                true -> error(repo_root_not_found);
                false -> find_root(Parent)
            end
    end.

setup_clean_fixture(Dir) ->
    SrcDir = filename:join([Dir, "apps", "uptimerl", "src"]),
    CfgDir = filename:join(Dir, "config"),
    ok = filelib:ensure_dir(filename:join(SrcDir, "dummy")),
    ok = filelib:ensure_dir(filename:join(CfgDir, "dummy")),
    ok = file:write_file(filename:join(Dir, "rebar.config"), "{deps, []}.\n"),
    ok = file:write_file(filename:join(CfgDir, "sys.config"),
        "[{uptimerl, [{listen_ip, {127, 0, 0, 1}}]}].\n"),
    write_src(Dir, "ok_mod.erl", "-module(ok_mod).\n-export([ok/0]).\nok() -> ok.\n"),
    Dir.

write_src(Dir, Name, Content) ->
    Path = filename:join([Dir, "apps", "uptimerl", "src", Name]),
    ok = file:write_file(Path, Content).

make_tmp_dir(Prefix) ->
    Unique = integer_to_list(erlang:unique_integer([positive, monotonic])),
    Base = filename:join([repo_root(), "_build", "test", Prefix ++ "_" ++ Unique]),
    ok = filelib:ensure_dir(filename:join(Base, "dummy")),
    Base.

run_auditor(TargetDir) ->
    Escript = os:find_executable("escript"),
    Script = filename:join([repo_root(), "tools", "audit", "audit.escript"]),
    Port = open_port(
        {spawn_executable, Escript},
        [{args, [Script, TargetDir]}, stderr_to_stdout, exit_status, binary]
    ),
    collect_port(Port, []).

collect_port(Port, Acc) ->
    receive
        {Port, {data, Bin}} ->
            collect_port(Port, [Bin | Acc]);
        {Port, {exit_status, Status}} ->
            {Status, binary_to_list(iolist_to_binary(lists:reverse(Acc)))}
    after 15000 ->
        port_close(Port),
        {timeout, ""}
    end.
