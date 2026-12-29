#!/usr/bin/env escript
%%! -noshell

%% Language-rule and repository-gate auditor for uptimerl.
%% Pure Erlang/OTP AST inspection: verifies zero external deps, allowed file
%% extensions under apps/, no NIF/port/os:cmd/code:purge calls, no fun law_*
%% captures, no brutal_purge in appup, one listener module, no outbound
%% connections, and secure loopback defaults.

-mode(compile).

main([]) ->
    run_audit(".");
main([RootDir]) ->
    run_audit(RootDir);
main(_) ->
    io:format(standard_error, "Usage: escript tools/audit/audit.escript [root_dir]~n", []),
    halt(2).

run_audit(RootDir) ->
    Violations =
        check_rebar_config(RootDir) ++
        check_sys_config(RootDir) ++
        check_vm_args(RootDir) ++
        check_apps_tree(RootDir),
    case Violations of
        [] ->
            io:format("audit: PASS (0 violations in ~s)~n", [RootDir]),
            halt(0);
        _ ->
            io:format(standard_error, "audit: FAIL (~p violation(s) in ~s)~n", [length(Violations), RootDir]),
            lists:foreach(
                fun(Msg) -> io:format(standard_error, "  - ~s~n", [Msg]) end,
                Violations
            ),
            halt(1)
    end.

check_rebar_config(RootDir) ->
    Path = filename:join(RootDir, "rebar.config"),
    case file:consult(Path) of
        {ok, Terms} ->
            case proplists:get_value(deps, Terms, []) of
                [] ->
                    [];
                Deps ->
                    [io_lib:format("rebar.config declares non-empty deps: ~p", [Deps])]
            end;
        {error, enoent} ->
            ["missing rebar.config"];
        {error, Reason} ->
            [io_lib:format("cannot consult rebar.config: ~p", [Reason])]
    end.

check_sys_config(RootDir) ->
    Path = filename:join([RootDir, "config", "sys.config"]),
    case file:consult(Path) of
        {ok, [ConfigList]} when is_list(ConfigList) ->
            AppCfg = proplists:get_value(uptimerl, ConfigList, []),
            [
                io_lib:format("config/sys.config listen_ip default must be {127,0,0,1}, got ~p", [Ip])
                || Ip <- [proplists:get_value(listen_ip, AppCfg)], Ip =/= {127, 0, 0, 1}
            ] ++ check_profile("config/sys.config", AppCfg);
        {error, enoent} ->
            [];
        {error, Reason} ->
            [io_lib:format("cannot consult config/sys.config: ~p", [Reason])]
    end.

%% An absent profile means secure, so only an explicit other value is wrong.
check_profile(Where, Env) ->
    [
        io_lib:format("~s must ship the secure profile, got ~p", [Where, P])
        || P <- [proplists:get_value(profile, Env, secure)], P =/= secure
    ].

%% Erlang distribution opens epmd and a second listener, and a cookie in this
%% repository would be public. Either one breaks the one-socket gate.
check_vm_args(RootDir) ->
    Path = filename:join([RootDir, "config", "vm.args"]),
    case file:read_file(Path) of
        {ok, Bin} ->
            Tokens = string:lexemes(binary_to_list(Bin), " \t\r\n"),
            [
                io_lib:format("config/vm.args must not enable distribution, found ~s", [T])
                || T <- Tokens, lists:member(T, ["-name", "-sname", "-setcookie", "-remsh"])
            ];
        {error, enoent} ->
            [];
        {error, Reason} ->
            [io_lib:format("cannot read config/vm.args: ~p", [Reason])]
    end.

check_apps_tree(RootDir) ->
    AppsDir = filename:join(RootDir, "apps"),
    case filelib:is_dir(AppsDir) of
        false ->
            ["missing apps/ directory"];
        true ->
            Files = walk_files(AppsDir),
            lists:flatmap(fun(File) -> check_app_file(AppsDir, File) end, Files)
    end.

walk_files(Dir) ->
    case file:list_dir(Dir) of
        {ok, Entries} ->
            lists:flatmap(
                fun(Entry) ->
                    Full = filename:join(Dir, Entry),
                    case filelib:is_dir(Full) of
                        true -> walk_files(Full);
                        false -> [Full]
                    end
                end,
                lists:sort(Entries)
            );
        {error, _} ->
            []
    end.

check_app_file(AppsDir, File) ->
    Rel = rel_path(AppsDir, File),
    IsTest = is_test_path(Rel),
    ExtViolation = check_extension(Rel, IsTest),
    ContentViolations =
        case {IsTest, filename:extension(File)} of
            {false, ".erl"} ->
                check_erl_source(File, Rel);
            {false, ".src"} ->
                check_src_meta(File, Rel);
            _ ->
                []
        end,
    ExtViolation ++ ContentViolations.

rel_path(Base, Path) ->
    BaseParts = filename:split(Base),
    PathParts = filename:split(Path),
    Drop = length(BaseParts),
    filename:join(lists:nthtail(Drop, PathParts)).

is_test_path(Rel) ->
    lists:member("test", filename:split(Rel)).

check_extension(Rel, IsTest) ->
    Base = filename:basename(Rel),
    Ext = filename:extension(Base),
    Allowed =
        case IsTest of
            true ->
                lists:member(Ext, [".erl", ".hrl", ".config", ".txt"]);
            false ->
                lists:member(Ext, [".erl", ".hrl", ".config"]) orelse
                lists:suffix(".app.src", Base) orelse
                lists:suffix(".appup.src", Base)
        end,
    case Allowed of
        true -> [];
        false -> [io_lib:format("forbidden file in apps/: ~s", [Rel])]
    end.

check_src_meta(File, Rel) ->
    Base = filename:basename(File),
    case lists:suffix(".appup.src", Base) of
        true ->
            case file:consult(File) of
                {ok, Terms} ->
                    case contains_atom(Terms, brutal_purge) of
                        true -> [io_lib:format("~s uses brutal_purge (only soft_purge is allowed)", [Rel])];
                        false -> []
                    end;
                {error, Reason} ->
                    [io_lib:format("cannot consult ~s: ~p", [Rel, Reason])]
            end;
        false ->
            case lists:suffix(".app.src", Base) of
                true ->
                    case file:consult(File) of
                        {ok, [{application, uptimerl, Props}]} ->
                            Env = proplists:get_value(env, Props, []),
                            [
                                io_lib:format("~s listen_ip default must be {127,0,0,1}, got ~p", [Rel, Ip])
                                || Ip <- [proplists:get_value(listen_ip, Env, {127, 0, 0, 1})], Ip =/= {127, 0, 0, 1}
                            ] ++ check_profile(Rel, Env);
                        _ ->
                            []
                    end;
                false ->
                    []
            end
    end.

contains_atom(Atom, Target) when is_atom(Atom) ->
    Atom =:= Target;
contains_atom(List, Target) when is_list(List) ->
    lists:any(fun(E) -> contains_atom(E, Target) end, List);
contains_atom(Tuple, Target) when is_tuple(Tuple) ->
    contains_atom(tuple_to_list(Tuple), Target);
contains_atom(Map, Target) when is_map(Map) ->
    contains_atom(maps:to_list(Map), Target);
contains_atom(_, _) ->
    false.

check_erl_source(File, Rel) ->
    IncDir = filename:join([filename:dirname(filename:dirname(File)), "include"]),
    Opts = [{includes, [IncDir, filename:dirname(File)]}],
    case epp:parse_file(File, Opts) of
        {ok, Forms} ->
            ListenerCheck = check_listener_default(File, Rel, Forms),
            AstViolations = lists:flatmap(fun(Form) -> walk_form(Rel, Form) end, Forms),
            ListenerCheck ++ AstViolations;
        {error, Reason} ->
            [io_lib:format("cannot parse ~s: ~p", [Rel, Reason])]
    end.

check_listener_default(File, Rel, Forms) ->
    case filename:basename(File) of
        "uptimerl_config.erl" ->
            case has_loopback_tuple(Forms) of
                true -> [];
                false -> [io_lib:format("~s must default listen IP to {127,0,0,1}", [Rel])]
            end;
        _ ->
            []
    end.

has_loopback_tuple({tuple, _, [{integer, _, 127}, {integer, _, 0}, {integer, _, 0}, {integer, _, 1}]}) ->
    true;
has_loopback_tuple(List) when is_list(List) ->
    lists:any(fun has_loopback_tuple/1, List);
has_loopback_tuple(Tuple) when is_tuple(Tuple) ->
    has_loopback_tuple(tuple_to_list(Tuple));
has_loopback_tuple(_) ->
    false.

check_call(Rel, Line, Mod, Fun) ->
    case {Mod, Fun} of
        {erlang, load_nif} ->
            [io_lib:format("~s:~p forbidden call erlang:load_nif", [Rel, Line])];
        {erlang, open_port} ->
            [io_lib:format("~s:~p forbidden call erlang:open_port", [Rel, Line])];
        {os, cmd} ->
            [io_lib:format("~s:~p forbidden call os:cmd", [Rel, Line])];
        {_, listen} when Mod =:= gen_tcp; Mod =:= ssl ->
            case filename:basename(Rel) of
                "uptimerl_transport.erl" -> [];
                _ -> [io_lib:format("~s:~p only uptimerl_transport may open a listener", [Rel, Line])]
            end;
        {_, connect} when Mod =:= gen_tcp; Mod =:= ssl ->
            [io_lib:format("~s:~p forbidden outbound connection ~p:connect", [Rel, Line, Mod])];
        {code, purge} ->
            [io_lib:format("~s:~p forbidden call code:purge (use code:soft_purge)", [Rel, Line])];
        _ ->
            check_law_call(Rel, Line, Mod, Fun)
    end.

%% A law that fails must be able to give way to the version before it, so the
%% world asks through uptimerl_law. Only what a law says about itself is direct.
check_law_call(Rel, Line, Mod, Fun) ->
    Labels = [vsn, profile, describe, announcement, condition, module_info],
    case lists:prefix("law_", atom_to_list(Mod)) andalso not lists:member(Fun, Labels) of
        true -> [io_lib:format("~s:~p call ~p:~p through uptimerl_law:call/3", [Rel, Line, Mod, Fun])];
        false -> []
    end.

walk_form(Rel, Node) when is_tuple(Node) ->
    Direct = check_node(Rel, Node),
    Direct ++ lists:flatmap(fun(E) -> walk_form(Rel, E) end, tuple_to_list(Node));
walk_form(Rel, List) when is_list(List) ->
    lists:flatmap(fun(E) -> walk_form(Rel, E) end, List);
walk_form(_Rel, _Other) ->
    [].

check_node(Rel, {call, Anno, {remote, _, {atom, _, Mod}, {atom, _, Fun}}, _Args}) ->
    Line = erl_anno:line(Anno),
    Networked = [httpc, httpd, inets, ftp, tftp, ssh_sftp, net_kernel, erl_boot_server, gen_udp, gen_sctp, socket, rpc, erpc],
    SshViolation =
        case Mod of
            ssh ->
                case allowed_ssh(filename:basename(Rel), Fun) of
                    true -> [];
                    false -> [io_lib:format("~s:~p forbidden network call ~p:~p", [Rel, Line, Mod, Fun])]
                end;
            _ ->
                []
        end,
    [io_lib:format("~s:~p forbidden network call ~p:~p", [Rel, Line, Mod, Fun]) || lists:member(Mod, Networked)]
        ++ SshViolation
        ++ check_call(Rel, Line, Mod, Fun);
check_node(Rel, {call, Anno, {atom, _, Fun}, _Args}) ->
    Line = erl_anno:line(Anno),
    case Fun of
        open_port ->
            [io_lib:format("~s:~p forbidden call open_port", [Rel, Line])];
        load_nif ->
            [io_lib:format("~s:~p forbidden call load_nif", [Rel, Line])];
        _ ->
            []
    end;
check_node(Rel, {'fun', Anno, {function, {atom, _, Mod}, {atom, _, Fun}, {integer, _, Arity}}}) ->
    Line = erl_anno:line(Anno),
    case lists:prefix("law_", atom_to_list(Mod)) of
        true ->
            [io_lib:format("~s:~p forbidden law fun capture fun ~p:~p/~p", [Rel, Line, Mod, Fun, Arity])];
        false ->
            []
    end;
check_node(_Rel, _Other) ->
    [].

%% Only the opt-in ssh transport module may call these server-side ssh APIs.
%% Outbound ssh:connect, ssh_sftp, and every ssh call elsewhere stay forbidden.
allowed_ssh("uptimerl_ssh.erl", Fun) ->
    lists:member(Fun, [daemon, close, connection_info, default_algorithms, hostkey_fingerprint]);
allowed_ssh(_, _) ->
    false.
