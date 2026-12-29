#!/usr/bin/env escript
%%! -noshell

%% Release state helper for read-only program installations.
%% Pure Erlang/OTP: seeds and verifies RELDIR against the base installation,
%% refuses to boot when RELEASES, start_erl.data and start.boot disagree,
%% prefers a newer base image when replaced, and computes .beam SHA-256 lists.

-mode(compile).

main(["digest", EbinDir, OutFile]) ->
    case write_digests(EbinDir, OutFile) of
        ok -> halt(0);
        {error, Msg} -> fail(Msg)
    end;
main(["resolve", RootDir, RelDir]) ->
    case resolve(RootDir, RelDir) of
        {ok, Erts, Vsn, CodeRoot} ->
            io:format("~s~n~s~n~s~n", [Erts, Vsn, CodeRoot]),
            halt(0);
        {error, Msg} ->
            fail(Msg)
    end;
main(["write-req", RelDir, ReqId, Vsn]) ->
    case write_req(RelDir, ReqId, Vsn, undefined) of
        ok -> halt(0);
        {error, Msg} -> fail(Msg)
    end;
main(["write-req", RelDir, ReqId, Vsn, CodeDir]) ->
    case write_req(RelDir, ReqId, Vsn, CodeDir) of
        ok -> halt(0);
        {error, Msg} -> fail(Msg)
    end;
main(["wait-res", RelDir, ReqId, TimeoutStr]) ->
    Timeout = list_to_integer(TimeoutStr),
    case wait_res(RelDir, ReqId, Timeout) of
        {ok, Reply} ->
            io:format("~p~n", [Reply]),
            case Reply of
                {ok, _} -> halt(0);
                _ -> halt(1)
            end;
        {error, Msg} ->
            fail(Msg)
    end;
main(_) ->
    fail("Usage: release_state.escript digest|resolve|write-req|wait-res ...").

fail(Msg) ->
    io:format(standard_error, "uptimerl release state error: ~ts~n", [Msg]),
    halt(1).

%%--------------------------------------------------------------------
%% Digest generation and verification
%%--------------------------------------------------------------------

write_digests(EbinDir, OutFile) ->
    case compute_beam_digests(EbinDir) of
        {ok, []} ->
            {error, io_lib:format("no .beam files found in ~s", [EbinDir])};
        {ok, Pairs} ->
            Lines = [[Hex, "  ", Name, "\n"] || {Name, Hex} <- Pairs],
            case filelib:ensure_dir(OutFile) of
                ok ->
                    case file:write_file(OutFile, Lines) of
                        ok -> ok;
                        {error, Reason} ->
                            {error, io_lib:format("cannot write ~s: ~p", [OutFile, Reason])}
                    end;
                {error, Reason} ->
                    {error, io_lib:format("cannot create parent directory for ~s: ~p", [OutFile, Reason])}
            end;
        {error, Reason} ->
            {error, io_lib:format("cannot read ~s: ~p", [EbinDir, Reason])}
    end.

compute_beam_digests(EbinDir) ->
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
            Hex = lower_hex(crypto:hash(sha256, Bin)),
            hash_beams(Dir, Rest, [{Name, Hex} | Acc]);
        {error, Reason} ->
            {error, {read, Path, Reason}}
    end.

lower_hex(Bin) ->
    string:lowercase(binary:encode_hex(Bin)).

verify_beam_digests(EbinDir, DigestFile) ->
    case file:read_file(DigestFile) of
        {ok, Bin} ->
            case parse_digests(Bin) of
                {ok, Expected} ->
                    case compute_beam_digests(EbinDir) of
                        {ok, Actual} ->
                            compare_digests(Expected, Actual);
                        {error, Reason} ->
                            {error, io_lib:format("cannot hash ~s: ~p", [EbinDir, Reason])}
                    end;
                {error, Reason} ->
                    {error, io_lib:format("invalid digest manifest ~s: ~p", [DigestFile, Reason])}
            end;
        {error, Reason} ->
            {error, io_lib:format("cannot read digest manifest ~s: ~p", [DigestFile, Reason])}
    end.

parse_digests(Bin) ->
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
    lists:all(fun is_lower_hex/1, binary_to_list(Bin));
valid_hex64(_) ->
    false.

is_lower_hex(C) ->
    (C >= $0 andalso C =< $9) orelse (C >= $a andalso C =< $f).

valid_beam_name(Name) ->
    filename:basename(Name) =:= Name
        andalso Name =/= "."
        andalso Name =/= ".."
        andalso filename:extension(Name) =:= ".beam"
        andalso not lists:member($/, Name)
        andalso not lists:member($\\, Name).

compare_digests([], []) ->
    ok;
compare_digests([{Name, _} | _], []) ->
    {error, io_lib:format("missing beam file ~s", [Name])};
compare_digests([], [{Name, _} | _]) ->
    {error, io_lib:format("unexpected beam file ~s", [Name])};
compare_digests([{N, H1} | R1], [{N, H2} | R2]) ->
    case H1 =:= H2 of
        true -> compare_digests(R1, R2);
        false -> {error, io_lib:format("beam digest mismatch for ~s", [N])}
    end;
compare_digests([{N1, _} | _], [{N2, _} | _]) when N1 < N2 ->
    {error, io_lib:format("missing beam file ~s", [N1])};
compare_digests([{_N1, _} | _], [{N2, _} | _]) ->
    {error, io_lib:format("unexpected beam file ~s", [N2])}.

%%--------------------------------------------------------------------
%% RELDIR resolution, seeding, newer-image preference, and validation
%%--------------------------------------------------------------------

resolve(RootDir, RelDir) ->
    RootRelDir = filename:join(RootDir, "releases"),
    case read_start_erl(filename:join(RootRelDir, "start_erl.data")) of
        {ok, RootErts, RootVsn} ->
            StartFile = filename:join(RelDir, "start_erl.data"),
            ReleasesFile = filename:join(RelDir, "RELEASES"),
            HasStart = filelib:is_regular(StartFile),
            HasReleases = filelib:is_regular(ReleasesFile),
            case {HasStart, HasReleases} of
                {false, false} ->
                    case seed_reldir(RootRelDir, RelDir, RootVsn) of
                        ok ->
                            verify_and_return(RootDir, RelDir, RootErts, RootVsn);
                        {error, Reason} ->
                            {error, Reason}
                    end;
                {true, false} ->
                    {error, io_lib:format("~s exists without ~s", [StartFile, ReleasesFile])};
                {false, true} ->
                    {error, io_lib:format("~s exists without ~s", [ReleasesFile, StartFile])};
                {true, true} ->
                    resolve_existing(RootDir, RootRelDir, RelDir, RootErts, RootVsn)
            end;
        {error, Msg} ->
            {error, Msg}
    end.

resolve_existing(RootDir, RootRelDir, RelDir, RootErts, RootVsn) ->
    case read_start_erl(filename:join(RelDir, "start_erl.data")) of
        {ok, StateErts, StateVsn} ->
            case RootErts =/= StateErts orelse vsn_gt(RootVsn, StateVsn) of
                true ->
                    %% Newer base installation or runtime (e.g. recreated container image):
                    %% prefer the newer image over an older state record.
                    case seed_reldir(RootRelDir, RelDir, RootVsn) of
                        ok ->
                            verify_and_return(RootDir, RelDir, RootErts, RootVsn);
                        {error, Reason} ->
                            {error, Reason}
                    end;
                false ->
                    verify_and_return(RootDir, RelDir, StateErts, StateVsn)
            end;
        {error, Msg} ->
            {error, Msg}
    end.

seed_reldir(RootRelDir, RelDir, Vsn) ->
    TargetVsnDir = filename:join(RelDir, Vsn),
    case filelib:ensure_dir(filename:join(TargetVsnDir, "placeholder")) of
        ok ->
            SrcStart = filename:join(RootRelDir, "start_erl.data"),
            SrcReleases = filename:join(RootRelDir, "RELEASES"),
            SrcVsnDir = filename:join(RootRelDir, Vsn),
            _ = file:delete(filename:join(TargetVsnDir, "code_root")),
            case copy_regular(SrcStart, filename:join(RelDir, "start_erl.data")) of
                ok ->
                    case copy_regular(SrcReleases, filename:join(RelDir, "RELEASES")) of
                        ok -> copy_dir_files(SrcVsnDir, TargetVsnDir);
                        Err -> Err
                    end;
                Err ->
                    Err
            end;
        {error, Reason} ->
            {error, io_lib:format("cannot create ~s: ~p", [TargetVsnDir, Reason])}
    end.

copy_regular(Src, Dst) ->
    _ = file:delete(Dst),
    case file:copy(Src, Dst) of
        {ok, _} -> ok;
        {error, Reason} -> {error, io_lib:format("cannot copy ~s to ~s: ~p", [Src, Dst, Reason])}
    end.

copy_dir_files(SrcDir, DstDir) ->
    case file:list_dir(SrcDir) of
        {ok, Entries} ->
            copy_entries(SrcDir, DstDir, lists:sort(Entries));
        {error, Reason} ->
            {error, io_lib:format("cannot list ~s: ~p", [SrcDir, Reason])}
    end.

copy_entries(_SrcDir, _DstDir, []) ->
    ok;
copy_entries(SrcDir, DstDir, [Name | Rest]) ->
    Src = filename:join(SrcDir, Name),
    Dst = filename:join(DstDir, Name),
    case filelib:is_regular(Src) of
        true ->
            case copy_regular(Src, Dst) of
                ok -> copy_entries(SrcDir, DstDir, Rest);
                Err -> Err
            end;
        false ->
            copy_entries(SrcDir, DstDir, Rest)
    end.

verify_and_return(RootDir, RelDir, Erts, Vsn) ->
    ReleasesFile = filename:join(RelDir, "RELEASES"),
    BootFile = filename:join([RelDir, Vsn, "start.boot"]),
    case read_permanent_release(ReleasesFile) of
        {ok, PermVsn, PermErts} ->
            if
                PermVsn =/= Vsn ->
                    {error, io_lib:format(
                        "RELEASES permanent release (~s) disagrees with start_erl.data (~s)",
                        [PermVsn, Vsn])};
                PermErts =/= Erts ->
                    {error, io_lib:format(
                        "RELEASES permanent ERTS (~s) disagrees with start_erl.data (~s)",
                        [PermErts, Erts])};
                true ->
                    verify_boot_and_code(RootDir, RelDir, Erts, Vsn, BootFile)
            end;
        {error, Msg} ->
            {error, Msg}
    end.

verify_boot_and_code(RootDir, RelDir, Erts, Vsn, BootFile) ->
    case read_boot_vsn(BootFile) of
        {ok, BootVsn} when BootVsn =:= Vsn ->
            CodeRootFile = filename:join([RelDir, Vsn, "code_root"]),
            {CodeRoot, EbinDir} =
                case filelib:is_regular(CodeRootFile) of
                    true ->
                        case read_trimmed_line(CodeRootFile) of
                            {ok, Dir} when Dir =/= "" ->
                                {Dir, filename:join([Dir, "lib", "uptimerl-" ++ Vsn, "ebin"])};
                            _ ->
                                {invalid, ""}
                        end;
                    false ->
                        {"", filename:join([RootDir, "lib", "uptimerl-" ++ Vsn, "ebin"])}
                end,
            case CodeRoot of
                invalid ->
                    {error, io_lib:format("empty or unreadable code_root file ~s", [CodeRootFile])};
                _ ->
                    case filelib:is_dir(EbinDir) of
                        false ->
                            {error, io_lib:format("release code directory missing: ~s", [EbinDir])};
                        true ->
                            case verify_optional_digests(RelDir, Vsn, CodeRoot, EbinDir) of
                                ok -> {ok, Erts, Vsn, CodeRoot};
                                {error, Msg} -> {error, Msg}
                            end
                    end
            end;
        {ok, BootVsn} ->
            {error, io_lib:format(
                "boot file ~s is for release ~s, but RELEASES and start_erl.data name ~s",
                [BootFile, BootVsn, Vsn])};
        {error, Msg} ->
            {error, Msg}
    end.

verify_optional_digests(RelDir, Vsn, CodeRoot, EbinDir) ->
    RelDigest = filename:join([RelDir, Vsn, "beam.sha256"]),
    CodeDigest = case CodeRoot of
        "" -> "";
        _ -> filename:join([CodeRoot, "releases", Vsn, "beam.sha256"])
    end,
    case filelib:is_regular(RelDigest) of
        true ->
            verify_beam_digests(EbinDir, RelDigest);
        false ->
            case CodeDigest =/= "" andalso filelib:is_regular(CodeDigest) of
                true -> verify_beam_digests(EbinDir, CodeDigest);
                false -> ok
            end
    end.

read_start_erl(Path) ->
    case file:read_file(Path) of
        {ok, Bin} ->
            case string:lexemes(binary_to_list(Bin), " \t\r\n") of
                [Erts, Vsn] -> {ok, Erts, Vsn};
                _ -> {error, io_lib:format("malformed start_erl.data: ~s", [Path])}
            end;
        {error, Reason} ->
            {error, io_lib:format("cannot read ~s: ~p", [Path, Reason])}
    end.

read_permanent_release(Path) ->
    case file:consult(Path) of
        {ok, [Releases]} when is_list(Releases) ->
            case [{V, E} || {release, _, V, E, _, permanent} <- Releases] of
                [{Vsn, Erts}] ->
                    {ok, Vsn, Erts};
                [] ->
                    {error, io_lib:format("no permanent release in ~s", [Path])};
                Many ->
                    {error, io_lib:format("multiple permanent releases in ~s: ~p", [Path, Many])}
            end;
        {ok, Other} ->
            {error, io_lib:format("unexpected RELEASES format in ~s: ~p", [Path, Other])};
        {error, Reason} ->
            {error, io_lib:format("cannot consult ~s: ~p", [Path, Reason])}
    end.

read_boot_vsn(BootFile) ->
    case file:read_file(BootFile) of
        {ok, Bin} ->
            try binary_to_term(Bin) of
                {script, {_Name, Vsn}, _Instrs} when is_list(Vsn) ->
                    {ok, Vsn};
                _ ->
                    {error, io_lib:format("invalid boot script structure in ~s", [BootFile])}
            catch
                _:_ ->
                    {error, io_lib:format("corrupt boot script in ~s", [BootFile])}
            end;
        {error, Reason} ->
            {error, io_lib:format("cannot read boot script ~s: ~p", [BootFile, Reason])}
    end.

read_trimmed_line(Path) ->
    case file:read_file(Path) of
        {ok, Bin} -> {ok, string:trim(binary_to_list(Bin))};
        {error, Reason} -> {error, Reason}
    end.

%% Version ordering: compare numeric dot-separated core first, then suffix.
%% Examples: 0.8.1 > 0.8.0-next > 0.8.0; 0.10.0 > 0.9.0.
vsn_gt(A, B) ->
    vsn_key(A) > vsn_key(B).

vsn_key(Vsn) ->
    case string:split(Vsn, "-", leading) of
        [Core, Suffix] ->
            {parse_nums(Core), 1, Suffix};
        [Core] ->
            {parse_nums(Core), 0, ""}
    end.

parse_nums(Core) ->
    [case string:to_integer(Part) of
         {Int, ""} -> {0, Int};
         _ -> {1, Part}
     end || Part <- string:split(Core, ".", all)].

%%--------------------------------------------------------------------
%% Upgrade request/response files (for SIGHUP live upgrade in services/containers)
%%--------------------------------------------------------------------

write_req(RelDir, ReqId, Vsn, CodeDir) ->
    ReqFile = filename:join(RelDir, "upgrade.req"),
    TmpFile = ReqFile ++ ".tmp." ++ ReqId,
    Term = {ReqId, Vsn, CodeDir},
    Content = io_lib:format("~p.~n", [Term]),
    case filelib:ensure_dir(ReqFile) of
        ok ->
            case file:write_file(TmpFile, Content) of
                ok ->
                    case file:rename(TmpFile, ReqFile) of
                        ok -> ok;
                        {error, Reason} ->
                            _ = file:delete(TmpFile),
                            {error, io_lib:format("cannot install ~s: ~p", [ReqFile, Reason])}
                    end;
                {error, Reason} ->
                    {error, io_lib:format("cannot write ~s: ~p", [TmpFile, Reason])}
            end;
        {error, Reason} ->
            {error, io_lib:format("cannot prepare ~s: ~p", [RelDir, Reason])}
    end.

wait_res(RelDir, ReqId, TimeoutMs) ->
    ResFile = filename:join(RelDir, "upgrade.res"),
    Deadline = erlang:monotonic_time(millisecond) + TimeoutMs,
    wait_res_loop(ResFile, ReqId, Deadline).

wait_res_loop(ResFile, ReqId, Deadline) ->
    case file:consult(ResFile) of
        {ok, [{ReqId, Reply}]} ->
            {ok, Reply};
        _ ->
            case erlang:monotonic_time(millisecond) >= Deadline of
                true ->
                    {error, io_lib:format("timed out waiting for upgrade result in ~s", [ResFile])};
                false ->
                    timer:sleep(100),
                    wait_res_loop(ResFile, ReqId, Deadline)
            end
    end.
