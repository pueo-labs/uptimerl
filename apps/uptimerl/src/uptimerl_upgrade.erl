-module(uptimerl_upgrade).

%% Moves a running installation to another release without ending a session, or
%% refuses and changes nothing. OTP's release handler does the work. This module
%% refuses what would end connections, verifies .beam digests when present, keeps
%% the operator's config, and supports read-only program roots via RELDIR and
%% pre-unpacked read-only release directories.

-behaviour(gen_event).

-export([
    install/1,
    install/2,
    releases_dir/0,
    release_root/0,
    beam_digests/1,
    format_beam_digests/1,
    parse_beam_digests/1,
    verify_beam_digests/2,
    write_boot_script/3,
    install_signal_handler/0,
    uninstall_signal_handler/0,
    handle_upgrade_request/0
]).

%% gen_event callbacks for erl_signal_server (SIGHUP).
-export([
    init/1,
    handle_event/2,
    handle_call/2,
    handle_info/2,
    terminate/2,
    code_change/3
]).

-type refusal() ::
    not_a_release
    | {no_package, file:filename()}
    | {missing_digests, file:filename()}
    | {digest_mismatch, term()}
    | {no_live_path, From :: string(), To :: string()}
    | {needs_restart, From :: string(), To :: string()}
    | {lingering_processes, module()}
    | {unpack | boot_script | config | install | permanent, term()}.
-export_type([refusal/0]).

%% Moves to Vsn from a known release, a pre-unpacked read-only release directory
%% (under UPTIMERL_RELEASE_ROOT or RELDIR/VSN/lib), or RELDIR/VSN/uptimerl.tar.gz.
-spec install(string()) -> {ok, #{from := string(), to := string()}} | {error, refusal()}.
install(Vsn) ->
    do_install(Vsn, undefined).

%% Moves to Vsn using an explicit read-only directory where the operator unpacked
%% the release (containing lib/uptimerl-VSN/ebin and releases/VSN/).
-spec install(string(), file:filename()) ->
    {ok, #{from := string(), to := string()}} | {error, refusal()}.
install(Vsn, StageDir) ->
    do_install(Vsn, filename:absname(StageDir)).

do_install(Vsn, ExplicitStageDir) ->
    maybe
        {ok, From} ?= running(),
        ok ?= prepare_release(Vsn, ExplicitStageDir),
        ok ?= verify_release_digests(Vsn, ExplicitStageDir),
        ok ?= live_path(From, Vsn),
        ok ?= keep_config(Vsn),
        ok ?= install_release(Vsn),
        ok ?= permanent(Vsn),
        ok = uptimerl_chronicle:record_event(iolist_to_binary(
            ["The world moved from release ", From, " to ", Vsn, " while running."])),
        {ok, #{from => From, to => Vsn}}
    end.

%% Respects OTP's standard SASL release directory order:
%% {sasl, releases_dir}, then RELDIR, then $ROOT/releases.
-spec releases_dir() -> file:filename().
releases_dir() ->
    case application:get_env(sasl, releases_dir) of
        {ok, Dir} when is_list(Dir), Dir =/= [] ->
            Dir;
        _ ->
            case os:getenv("RELDIR") of
                Dir when is_list(Dir), Dir =/= [] ->
                    Dir;
                _ ->
                    filename:join(code:root_dir(), "releases")
            end
    end.

%% Optional parent directory holding operator-unpacked read-only releases.
-spec release_root() -> file:filename() | undefined.
release_root() ->
    case application:get_env(uptimerl, release_root) of
        {ok, Dir} when is_list(Dir), Dir =/= [] ->
            Dir;
        _ ->
            case os:getenv("UPTIMERL_RELEASE_ROOT") of
                Dir when is_list(Dir), Dir =/= [] ->
                    Dir;
                _ ->
                    undefined
            end
    end.

running() ->
    try
        [Vsn] = [V || {_, V, _, permanent} <- release_handler:which_releases()],
        {ok, Vsn}
    catch
        _:_ -> {error, not_a_release}
    end.

prepare_release(Vsn, ExplicitStageDir) ->
    Known = lists:any(fun({_, V, _, _}) -> V =:= Vsn end, release_handler:which_releases()),
    case {Known, ExplicitStageDir} of
        {true, undefined} ->
            ok;
        {true, StageDir} ->
            %% Re-verify explicit stage dir against its digest before continuing.
            verify_staged_digests(Vsn, StageDir);
        {false, undefined} ->
            case find_preunpacked(Vsn) of
                {ok, StageDir} ->
                    register_preunpacked(Vsn, StageDir);
                none ->
                    unpack_tarball(Vsn)
            end;
        {false, StageDir} ->
            register_preunpacked(Vsn, StageDir)
    end.

find_preunpacked(Vsn) ->
    Candidates =
        case release_root() of
            undefined -> [];
            Root -> [filename:join(Root, Vsn)]
        end ++ [filename:join(releases_dir(), Vsn)],
    find_first_stage(Vsn, Candidates).

find_first_stage(_Vsn, []) ->
    none;
find_first_stage(Vsn, [Dir | Rest]) ->
    Ebin = stage_ebin(Dir, Vsn),
    case filelib:is_dir(Ebin) of
        true -> {ok, filename:absname(Dir)};
        false -> find_first_stage(Vsn, Rest)
    end.

unpack_tarball(Vsn) ->
    Name = Vsn ++ "/uptimerl",
    Package = filename:join(releases_dir(), Name ++ ".tar.gz"),
    case filelib:is_regular(Package) of
        true ->
            case release_handler:unpack_release(Name) of
                {ok, Vsn} -> ok;
                Other -> {error, {unpack, Other}}
            end;
        false ->
            {error, {no_package, Package}}
    end.

register_preunpacked(Vsn, StageDir) ->
    AppLibDir = filename:join(StageDir, "lib"),
    AppEbin = stage_ebin(StageDir, Vsn),
    case filelib:is_dir(AppEbin) of
        false ->
            {error, {no_package, AppEbin}};
        true ->
            case find_stage_rel_dir(StageDir, Vsn) of
                {error, Missing} ->
                    {error, {no_package, Missing}};
                {ok, StageRelDir} ->
                    maybe
                        ok ?= verify_staged_digests(Vsn, StageDir),
                        TargetRelDir = filename:join(releases_dir(), Vsn),
                        ok ?= copy_release_metadata(StageRelDir, TargetRelDir),
                        ok ?= write_boot_script(TargetRelDir, Vsn, StageDir),
                        RelFile = filename:join(TargetRelDir, "uptimerl.rel"),
                        case release_handler:set_unpacked(RelFile, [{uptimerl, Vsn, AppLibDir}]) of
                            {ok, Vsn} -> ok;
                            Other -> {error, {unpack, Other}}
                        end
                    end
            end
    end.

stage_ebin(StageDir, Vsn) ->
    filename:join([StageDir, "lib", "uptimerl-" ++ Vsn, "ebin"]).

find_stage_rel_dir(StageDir, Vsn) ->
    Nested = filename:join([StageDir, "releases", Vsn]),
    case has_release_meta(Nested) of
        true ->
            {ok, Nested};
        false ->
            case has_release_meta(StageDir) of
                true -> {ok, StageDir};
                false -> {error, filename:join(Nested, "uptimerl.rel")}
            end
    end.

has_release_meta(Dir) ->
    filelib:is_regular(filename:join(Dir, "uptimerl.rel"))
        andalso filelib:is_regular(filename:join(Dir, "relup")).

copy_release_metadata(SrcDir, DstDir) ->
    case filename:absname(SrcDir) =:= filename:absname(DstDir) of
        true ->
            ok;
        false ->
            case filelib:ensure_dir(filename:join(DstDir, "placeholder")) of
                ok ->
                    Files = ["uptimerl.rel", "relup", "sys.config", "vm.args", "beam.sha256"],
                    copy_meta_files(SrcDir, DstDir, Files);
                {error, Reason} ->
                    {error, {unpack, {mkdir, DstDir, Reason}}}
            end
    end.

copy_meta_files(_SrcDir, _DstDir, []) ->
    ok;
copy_meta_files(SrcDir, DstDir, [Name | Rest]) ->
    Src = filename:join(SrcDir, Name),
    Dst = filename:join(DstDir, Name),
    case filelib:is_regular(Src) of
        true ->
            _ = file:delete(Dst),
            case file:copy(Src, Dst) of
                {ok, _} -> copy_meta_files(SrcDir, DstDir, Rest);
                {error, Reason} -> {error, {unpack, {copy, Name, Reason}}}
            end;
        false ->
            copy_meta_files(SrcDir, DstDir, Rest)
    end.

%% Generates start.boot with $UPTIMERL_LIB pointing at StageDir so restarts boot
%% the upgraded release while keeping OTP applications on $ROOT/lib.
-spec write_boot_script(file:filename(), string(), file:filename()) ->
    ok | {error, {boot_script, term()}}.
write_boot_script(TargetRelDir, Vsn, StageDir0) ->
    StageDir = filename:absname(StageDir0),
    EbinDir = stage_ebin(StageDir, Vsn),
    RootLibWildcard = filename:join([code:root_dir(), "lib", "*", "ebin"]),
    RelBase = filename:join(TargetRelDir, "uptimerl"),
    Opts = [
        {path, [EbinDir, RootLibWildcard]},
        {variables, [{"UPTIMERL_LIB", StageDir}]},
        {outdir, TargetRelDir},
        silent
    ],
    case systools:make_script(RelBase, Opts) of
        {ok, _, _} ->
            GenBoot = filename:join(TargetRelDir, "uptimerl.boot"),
            GenScript = filename:join(TargetRelDir, "uptimerl.script"),
            StartBoot = filename:join(TargetRelDir, "start.boot"),
            CodeRootFile = filename:join(TargetRelDir, "code_root"),
            _ = file:delete(GenScript),
            _ = file:delete(StartBoot),
            case file:rename(GenBoot, StartBoot) of
                ok ->
                    case file:write_file(CodeRootFile, [StageDir, "\n"]) of
                        ok -> ok;
                        {error, Reason} -> {error, {boot_script, {code_root, Reason}}}
                    end;
                {error, Reason} ->
                    {error, {boot_script, {rename, Reason}}}
            end;
        Error ->
            {error, {boot_script, Error}}
    end.

%%--------------------------------------------------------------------
%% .beam SHA-256 verification
%%--------------------------------------------------------------------

verify_staged_digests(Vsn, StageDir) ->
    AppEbin = stage_ebin(StageDir, Vsn),
    NestedDigest = filename:join([StageDir, "releases", Vsn, "beam.sha256"]),
    FlatDigest = filename:join(StageDir, "beam.sha256"),
    RelDigest = filename:join([releases_dir(), Vsn, "beam.sha256"]),
    DigestFile =
        case filelib:is_regular(NestedDigest) of
            true -> NestedDigest;
            false ->
                case filelib:is_regular(FlatDigest) of
                    true -> FlatDigest;
                    false -> RelDigest
                end
        end,
    case filelib:is_regular(DigestFile) of
        true ->
            verify_beam_digests(AppEbin, DigestFile);
        false ->
            {error, {missing_digests, NestedDigest}}
    end.

verify_release_digests(Vsn, ExplicitStageDir) ->
    RelDigest = filename:join([releases_dir(), Vsn, "beam.sha256"]),
    case filelib:is_regular(RelDigest) of
        true ->
            EbinDir = resolve_release_ebin(Vsn, ExplicitStageDir),
            verify_beam_digests(EbinDir, RelDigest);
        false ->
            ok
    end.

resolve_release_ebin(Vsn, StageDir) when is_list(StageDir) ->
    stage_ebin(StageDir, Vsn);
resolve_release_ebin(Vsn, undefined) ->
    CodeRootFile = filename:join([releases_dir(), Vsn, "code_root"]),
    case file:read_file(CodeRootFile) of
        {ok, Bin} ->
            Dir = string:trim(binary_to_list(Bin)),
            stage_ebin(Dir, Vsn);
        {error, _} ->
            filename:join([code:root_dir(), "lib", "uptimerl-" ++ Vsn, "ebin"])
    end.

-spec beam_digests(file:filename()) -> {ok, [{string(), binary()}]} | {error, term()}.
beam_digests(EbinDir) ->
    case file:list_dir(EbinDir) of
        {ok, Entries} ->
            Beams = lists:sort([E || E <- Entries, filename:extension(E) =:= ".beam"]),
            hash_beams(EbinDir, Beams, []);
        {error, Reason} ->
            {error, Reason}
    end.

hash_beams(_Dir, [], Acc) ->
    {ok, lists:reverse(Acc)};
hash_beams(Dir, [Name | Rest], Acc) ->
    Path = filename:join(Dir, Name),
    case file:read_file(Path) of
        {ok, Bin} ->
            Hex = string:lowercase(binary:encode_hex(crypto:hash(sha256, Bin))),
            hash_beams(Dir, Rest, [{Name, Hex} | Acc]);
        {error, Reason} ->
            {error, {read, Path, Reason}}
    end.

-spec format_beam_digests([{string(), binary()}]) -> iodata().
format_beam_digests(Pairs) ->
    [[Hex, "  ", Name, "\n"] || {Name, Hex} <- lists:sort(Pairs)].

-spec parse_beam_digests(binary()) -> {ok, [{string(), binary()}]} | {error, term()}.
parse_beam_digests(Bin) ->
    Lines = [string:trim(L) || L <- string:split(binary_to_list(Bin), "\n", all)],
    NonEmpty = [L || L <- Lines, L =/= ""],
    parse_digest_lines(NonEmpty, #{}).

parse_digest_lines([], Map) when map_size(Map) =:= 0 ->
    {error, empty_manifest};
parse_digest_lines([], Map) ->
    {ok, lists:sort(maps:to_list(Map))};
parse_digest_lines([Line | Rest], Map) ->
    case string:lexemes(Line, " \t") of
        [HexStr, Name] ->
            Hex = list_to_binary(string:lowercase(HexStr)),
            case valid_hex64(Hex) andalso valid_beam_name(Name) of
                true ->
                    case maps:is_key(Name, Map) of
                        true -> {error, {duplicate_entry, Name}};
                        false -> parse_digest_lines(Rest, Map#{Name => Hex})
                    end;
                false ->
                    {error, {invalid_entry, Line}}
            end;
        _ ->
            {error, {invalid_line, Line}}
    end.

valid_hex64(Bin) when byte_size(Bin) =:= 64 ->
    lists:all(
        fun(C) -> (C >= $0 andalso C =< $9) orelse (C >= $a andalso C =< $f) end,
        binary_to_list(Bin)
    );
valid_hex64(_) ->
    false.

valid_beam_name(Name) ->
    filename:basename(Name) =:= Name
        andalso Name =/= "."
        andalso Name =/= ".."
        andalso filename:extension(Name) =:= ".beam"
        andalso not lists:member($/, Name)
        andalso not lists:member($\\, Name).

-spec verify_beam_digests(file:filename(), file:filename()) ->
    ok | {error, {digest_mismatch, term()}}.
verify_beam_digests(EbinDir, DigestFile) ->
    case file:read_file(DigestFile) of
        {ok, Bin} ->
            case parse_beam_digests(Bin) of
                {ok, Expected} ->
                    case beam_digests(EbinDir) of
                        {ok, Actual} ->
                            compare_digests(Expected, Actual);
                        {error, Reason} ->
                            {error, {digest_mismatch, {read_ebin, Reason}}}
                    end;
                {error, Reason} ->
                    {error, {digest_mismatch, {invalid_manifest, Reason}}}
            end;
        {error, Reason} ->
            {error, {digest_mismatch, {read_manifest, Reason}}}
    end.

compare_digests([], []) ->
    ok;
compare_digests([{Name, _} | _], []) ->
    {error, {digest_mismatch, {missing, Name}}};
compare_digests([], [{Name, _} | _]) ->
    {error, {digest_mismatch, {unexpected, Name}}};
compare_digests([{Name, H1} | R1], [{Name, H2} | R2]) ->
    case H1 =:= H2 of
        true -> compare_digests(R1, R2);
        false -> {error, {digest_mismatch, {mismatch, Name}}}
    end;
compare_digests([{N1, _} | _], [{N2, _} | _]) when N1 < N2 ->
    {error, {digest_mismatch, {missing, N1}}};
compare_digests([{_N1, _} | _], [{N2, _} | _]) ->
    {error, {digest_mismatch, {unexpected, N2}}}.

%%--------------------------------------------------------------------
%% Relup path, config preservation, install, and permanent
%%--------------------------------------------------------------------

%% Instructions for going up are in the new release, and for going down in the
%% one that is running.
live_path(From, To) ->
    Up = [S || {_, Ups, _} <- relup(To), {V, _, S} <- Ups, V =:= From],
    Down = [S || {_, _, Downs} <- relup(From), {V, _, S} <- Downs, V =:= To],
    case Up ++ Down of
        [Script | _] ->
            Ends = [I || I <- Script, I =:= restart_emulator orelse I =:= restart_new_emulator],
            case Ends of
                [] -> ok;
                _ -> {error, {needs_restart, From, To}}
            end;
        [] ->
            {error, {no_live_path, From, To}}
    end.

relup(Vsn) ->
    case file:consult(filename:join([releases_dir(), Vsn, "relup"])) of
        {ok, Terms} -> Terms;
        {error, _} -> []
    end.

%% The release handler applies the config file inside the new release. Without
%% this copy, an operator's own settings would silently be replaced.
keep_config(Vsn) ->
    Target = filename:join([releases_dir(), Vsn, "sys.config"]),
    case init:get_argument(config) of
        {ok, [[Arg]]} ->
            %% After one upgrade OTP names the file without its extension.
            File = case filelib:is_regular(Arg) of true -> Arg; false -> Arg ++ ".config" end,
            case filename:absname(File) =:= filename:absname(Target) of
                true ->
                    ok;
                false ->
                    _ = file:delete(Target),
                    case file:copy(File, Target) of
                        {ok, _} -> ok;
                        {error, Reason} -> {error, {config, Reason}}
                    end
            end;
        Other ->
            {error, {config, Other}}
    end.

install_release(Vsn) ->
    case release_handler:install_release(Vsn, [{update_paths, true}]) of
        {ok, _, _} -> ok;
        {error, {old_processes, Mod}} -> {error, {lingering_processes, Mod}};
        Other -> {error, {install, Other}}
    end.

permanent(Vsn) ->
    case release_handler:make_permanent(Vsn) of
        ok -> ok;
        {error, Reason} -> {error, {permanent, Reason}}
    end.

%%--------------------------------------------------------------------
%% SIGHUP live upgrade trigger for foreground services and containers
%%--------------------------------------------------------------------

-spec install_signal_handler() -> ok.
install_signal_handler() ->
    case os:type() of
        {unix, _} ->
            case whereis(erl_signal_server) of
                undefined ->
                    ok;
                _Pid ->
                    _ = os:set_signal(sighup, handle),
                    Handlers = gen_event:which_handlers(erl_signal_server),
                    case lists:member(?MODULE, Handlers) of
                        true -> ok;
                        false ->
                            ok = gen_event:add_handler(erl_signal_server, ?MODULE, [])
                    end
            end;
        _ ->
            ok
    end.

-spec uninstall_signal_handler() -> ok.
uninstall_signal_handler() ->
    case whereis(erl_signal_server) of
        undefined ->
            ok;
        _Pid ->
            _ = gen_event:delete_handler(erl_signal_server, ?MODULE, uninstall),
            ok
    end.

-spec handle_upgrade_request() -> ok.
handle_upgrade_request() ->
    RelDir = releases_dir(),
    ReqFile = filename:join(RelDir, "upgrade.req"),
    case file:consult(ReqFile) of
        {ok, [{ReqId, Vsn, CodeDir}]} when is_list(ReqId), is_list(Vsn) ->
            _ = file:delete(ReqFile),
            Reply =
                case CodeDir of
                    undefined -> install(Vsn);
                    Dir when is_list(Dir) -> install(Vsn, Dir);
                    _ -> {error, {unpack, invalid_code_dir}}
                end,
            write_upgrade_result(RelDir, ReqId, Reply),
            _ = logger:notice("uptimerl live upgrade request ~s (~s): ~p", [ReqId, Vsn, Reply]),
            ok;
        {error, enoent} ->
            ok;
        {error, Reason} ->
            _ = logger:warning("uptimerl ignored unreadable upgrade request ~s: ~p", [ReqFile, Reason]),
            ok;
        {ok, Other} ->
            _ = file:delete(ReqFile),
            _ = logger:warning("uptimerl ignored malformed upgrade request ~s: ~p", [ReqFile, Other]),
            ok
    end.

write_upgrade_result(RelDir, ReqId, Reply) ->
    ResFile = filename:join(RelDir, "upgrade.res"),
    TmpFile = ResFile ++ ".tmp." ++ ReqId,
    Content = io_lib:format("~p.~n", [{ReqId, Reply}]),
    case file:write_file(TmpFile, Content) of
        ok ->
            _ = file:rename(TmpFile, ResFile),
            ok;
        {error, _} ->
            ok
    end.

init([]) ->
    {ok, #{}}.

handle_event(sighup, State) ->
    _ = spawn(fun() -> handle_upgrade_request() end),
    {ok, State};
handle_event(_Event, State) ->
    {ok, State}.

handle_call(_Request, State) ->
    {ok, ok, State}.

handle_info(_Info, State) ->
    {ok, State}.

terminate(_Reason, _State) ->
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.
