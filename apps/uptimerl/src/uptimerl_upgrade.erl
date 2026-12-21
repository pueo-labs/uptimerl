-module(uptimerl_upgrade).

%% Moves a running installation to another release without ending a session, or
%% refuses and changes nothing. OTP's release handler does the work. This module
%% refuses what would end connections, and keeps the operator's config.

-export([install/1]).

-type refusal() ::
    not_a_release
    | {no_package, file:filename()}
    | {no_live_path, From :: string(), To :: string()}
    | {needs_restart, From :: string(), To :: string()}
    | {lingering_processes, module()}
    | {unpack | config | install | permanent, term()}.
-export_type([refusal/0]).

%% The package must be releases/VSN/uptimerl.tar.gz, unless this release was
%% installed here before.
-spec install(string()) -> {ok, #{from := string(), to := string()}} | {error, refusal()}.
install(Vsn) ->
    maybe
        {ok, From} ?= running(),
        ok ?= unpack(Vsn),
        ok ?= live_path(From, Vsn),
        ok ?= keep_config(Vsn),
        ok ?= install_release(Vsn),
        ok ?= permanent(Vsn),
        ok = uptimerl_chronicle:record_event(iolist_to_binary(
            ["The world moved from release ", From, " to ", Vsn, " while running."])),
        {ok, #{from => From, to => Vsn}}
    end.

running() ->
    try
        [Vsn] = [V || {_, V, _, permanent} <- release_handler:which_releases()],
        {ok, Vsn}
    catch
        _:_ -> {error, not_a_release}
    end.

unpack(Vsn) ->
    Name = Vsn ++ "/uptimerl",
    Package = filename:join(releases_dir(), Name ++ ".tar.gz"),
    Known = lists:any(fun({_, V, _, _}) -> V =:= Vsn end, release_handler:which_releases()),
    case Known orelse filelib:is_regular(Package) of
        true when Known ->
            ok;
        true ->
            case release_handler:unpack_release(Name) of
                {ok, Vsn} -> ok;
                Other -> {error, {unpack, Other}}
            end;
        false ->
            {error, {no_package, Package}}
    end.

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
                    case file:copy(File, Target) of
                        {ok, _} -> ok;
                        {error, Reason} -> {error, {config, Reason}}
                    end
            end;
        Other ->
            {error, {config, Other}}
    end.

install_release(Vsn) ->
    case release_handler:install_release(Vsn) of
        {ok, _, _} -> ok;
        {error, {old_processes, Mod}} -> {error, {lingering_processes, Mod}};
        Other -> {error, {install, Other}}
    end.

permanent(Vsn) ->
    case release_handler:make_permanent(Vsn) of
        ok -> ok;
        {error, Reason} -> {error, {permanent, Reason}}
    end.

releases_dir() ->
    filename:join(code:root_dir(), "releases").
