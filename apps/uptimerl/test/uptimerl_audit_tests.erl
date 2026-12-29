-module(uptimerl_audit_tests).

-include_lib("eunit/include/eunit.hrl").

%% The timeouts only catch a hung auditor. A healthy run takes about a second,
%% or more than ten on a saturated machine.
-define(HANG_MS, 60000).

audit_passes_on_repo_test_() ->
    {timeout, 70, fun() ->
        {Status, Out} = run_auditor(repo_root()),
        ?assertEqual(0, Status),
        ?assertNotEqual(nomatch, string:find(Out, "audit: PASS"))
    end}.

audit_rejects_planted_violations_test_() ->
    Planted = [
        fun planted_nif/1,
        fun planted_ports/1,
        fun planted_law_code/1,
        fun planted_deps_and_files/1,
        fun planted_ip_and_purge/1,
        fun planted_distribution/1,
        fun planted_network/1,
        fun planted_ssh_boundaries/1
    ],
    {inparallel, [{timeout, 70, fun() -> with_tmp_dir(Case) end} || Case <- Planted]}.

with_tmp_dir(Case) ->
    TmpBase = make_tmp_dir("uptimerl_audit_test"),
    try
        Case(TmpBase)
    after
        _ = file:del_dir_r(TmpBase)
    end.

%% Planted erlang:load_nif
planted_nif(TmpBase) ->
    Dir = setup_clean_fixture(filename:join(TmpBase, "v_nif")),
    write_src(Dir, "bad_nif.erl",
        "-module(bad_nif).\n"
        "-export([f/0]).\n"
        "f() -> erlang:load_nif(\"x\", 0).\n"),
    {Status, Out} = run_auditor(Dir),
    ?assertEqual(1, Status),
    ?assertNotEqual(nomatch, string:find(Out, "erlang:load_nif")).

%% Planted open_port and os:cmd
planted_ports(TmpBase) ->
    Dir = setup_clean_fixture(filename:join(TmpBase, "v_port")),
    write_src(Dir, "bad_port.erl",
        "-module(bad_port).\n"
        "-export([f/0, g/0]).\n"
        "f() -> open_port({spawn, \"echo\"}, []).\n"
        "g() -> os:cmd(\"ls\").\n"),
    {Status, Out} = run_auditor(Dir),
    ?assertEqual(1, Status),
    ?assertNotEqual(nomatch, string:find(Out, "open_port")),
    ?assertNotEqual(nomatch, string:find(Out, "os:cmd")).

%% Planted code:purge and fun law_* capture
planted_law_code(TmpBase) ->
    Dir = setup_clean_fixture(filename:join(TmpBase, "v_law")),
    write_src(Dir, "bad_law.erl",
        "-module(bad_law).\n"
        "-export([f/0, g/0, h/0]).\n"
        "f() -> code:purge(law_gravity).\n"
        "g() -> fun law_gravity:fall_damage/2.\n"
        "h() -> law_gravity:max_carry().\n"),
    {Status, Out} = run_auditor(Dir),
    ?assertEqual(1, Status),
    ?assertNotEqual(nomatch, string:find(Out, "code:purge")),
    ?assertNotEqual(nomatch, string:find(Out, "fun law_gravity:fall_damage/2")),
    ?assertNotEqual(nomatch, string:find(Out, "law_gravity:max_carry through uptimerl_law")).

%% Planted non-empty deps and forbidden .c file
planted_deps_and_files(TmpBase) ->
    Dir = setup_clean_fixture(filename:join(TmpBase, "v_deps")),
    ok = file:write_file(filename:join(Dir, "rebar.config"),
        "{deps, [{cowboy, \"2.12.0\"}]}.\n"),
    write_src(Dir, "evil.c", "int main() { return 0; }\n"),
    {Status, Out} = run_auditor(Dir),
    ?assertEqual(1, Status),
    ?assertNotEqual(nomatch, string:find(Out, "non-empty deps")),
    ?assertNotEqual(nomatch, string:find(Out, "forbidden file")).

%% Planted non-loopback sys.config default and brutal_purge appup
planted_ip_and_purge(TmpBase) ->
    Dir = setup_clean_fixture(filename:join(TmpBase, "v_ip")),
    ok = file:write_file(filename:join([Dir, "config", "sys.config"]),
        "[{uptimerl, [{listen_ip, {0, 0, 0, 0}}]}].\n"),
    write_src(Dir, "uptimerl.appup.src",
        "{\"0.1.0\", [{\"0.0.9\", [{load_module, foo, brutal_purge, soft_purge, []}]}], []}.\n"),
    {Status, Out} = run_auditor(Dir),
    ?assertEqual(1, Status),
    ?assertNotEqual(nomatch, string:find(Out, "listen_ip")),
    ?assertNotEqual(nomatch, string:find(Out, "brutal_purge")).

%% Planted distribution flags, which would open epmd and a second listener
planted_distribution(TmpBase) ->
    Dir = setup_clean_fixture(filename:join(TmpBase, "v_dist")),
    ok = file:write_file(filename:join([Dir, "config", "vm.args"]),
        "-sname world\n-setcookie public\n"),
    {Status, Out} = run_auditor(Dir),
    ?assertEqual(1, Status),
    ?assertNotEqual(nomatch, string:find(Out, "-sname")),
    ?assertNotEqual(nomatch, string:find(Out, "-setcookie")).

%% Planted unencrypted default, second listener and outbound connection
planted_network(TmpBase) ->
    Dir = setup_clean_fixture(filename:join(TmpBase, "v_net")),
    ok = file:write_file(filename:join([Dir, "config", "sys.config"]),
        "[{uptimerl, [{listen_ip, {127, 0, 0, 1}}, {profile, retro}]}].\n"),
    write_src(Dir, "bad_net.erl",
        "-module(bad_net).\n"
        "-export([f/0, g/0, h/0]).\n"
        "h() -> {gen_udp:open(0), httpc:request(\"x\"), net_kernel:start([a])}.\n"
        "f() -> gen_tcp:listen(4001, []).\n"
        "g() -> gen_tcp:connect(\"example.invalid\", 80, []).\n"),
    {Status, Out} = run_auditor(Dir),
    ?assertEqual(1, Status),
    ?assertNotEqual(nomatch, string:find(Out, "must ship the secure profile")),
    ?assertNotEqual(nomatch, string:find(Out, "only uptimerl_transport may open a listener")),
    [?assertNotEqual({Call, nomatch}, {Call, string:find(Out, Call)})
     || Call <- ["gen_udp:open", "httpc:request", "net_kernel:start"]],
    ?assertNotEqual(nomatch, string:find(Out, "forbidden outbound connection")).

%% Planted ssh:daemon outside uptimerl_ssh, ssh:connect and ssh_sftp inside
%% uptimerl_ssh, and ssh as default profile in sys.config must all fail.
planted_ssh_boundaries(TmpBase) ->
    Dir = setup_clean_fixture(filename:join(TmpBase, "v_ssh")),
    ok = file:write_file(filename:join([Dir, "config", "sys.config"]),
        "[{uptimerl, [{listen_ip, {127, 0, 0, 1}}, {profile, ssh}]}].\n"),
    write_src(Dir, "bad_ssh.erl",
        "-module(bad_ssh).\n"
        "-export([f/0]).\n"
        "f() -> ssh:daemon(4000, []).\n"),
    write_src(Dir, "uptimerl_ssh.erl",
        "-module(uptimerl_ssh).\n"
        "-export([f/0, g/0]).\n"
        "f() -> ssh:connect(\"127.0.0.1\", 22, []).\n"
        "g() -> ssh_sftp:start_channel(undefined).\n"),
    {Status, Out} = run_auditor(Dir),
    ?assertEqual(1, Status),
    ?assertNotEqual(nomatch, string:find(Out, "must ship the secure profile")),
    ?assertNotEqual(nomatch, string:find(Out, "bad_ssh.erl:3 forbidden network call ssh:daemon")),
    ?assertNotEqual(nomatch, string:find(Out, "uptimerl_ssh.erl:3 forbidden network call ssh:connect")),
    ?assertNotEqual(nomatch, string:find(Out, "uptimerl_ssh.erl:4 forbidden network call ssh_sftp:start_channel")).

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
    after ?HANG_MS ->
        port_close(Port),
        {timeout, ""}
    end.
