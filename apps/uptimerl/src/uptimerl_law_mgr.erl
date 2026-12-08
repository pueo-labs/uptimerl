-module(uptimerl_law_mgr).

-behaviour(gen_server).

-export([
    start_link/0,
    law_modules/0,
    list_laws/0,
    inspect_law/1,
    upgrade_law/1,
    shift_law/2
]).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(LAWS, [
    law_gravity,
    law_weather,
    law_combat,
    law_economy,
    law_speech,
    law_time
]).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec law_modules() -> [atom()].
law_modules() ->
    ?LAWS.

-spec list_laws() -> [map()].
list_laws() ->
    [law_info(M) || M <- ?LAWS].

-spec inspect_law(atom()) -> {ok, map()} | {error, unknown_law}.
inspect_law(Mod) ->
    case lists:member(Mod, ?LAWS) of
        true -> {ok, law_info(Mod)};
        false -> {error, unknown_law}
    end.

-spec upgrade_law(atom()) -> {ok, #{module := atom(), from := pos_integer(), to := pos_integer(), profile := atom()}} | {error, term()}.
upgrade_law(Mod) ->
    gen_server:call(?MODULE, {upgrade_law, Mod}).

-spec shift_law(atom(), atom()) -> {ok, #{module := atom(), from := pos_integer(), to := pos_integer(), profile := atom()}} | {error, term()}.
shift_law(Mod, Preset) ->
    gen_server:call(?MODULE, {shift_law, Mod, Preset}).

init([]) ->
    %% Ensure all law modules are loaded on startup
    lists:foreach(fun(M) -> _ = code:ensure_loaded(M) end, ?LAWS),
    {ok, #{}}.

handle_call({upgrade_law, Mod}, _From, State) ->
    Reply = do_upgrade_from_disk(Mod),
    {reply, Reply, State};
handle_call({shift_law, Mod, Preset}, _From, State) ->
    Reply = do_shift_law(Mod, Preset),
    {reply, Reply, State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

law_info(Mod) ->
    #{
        module => Mod,
        vsn => Mod:vsn(),
        profile => Mod:profile(),
        describe => Mod:describe(),
        presets => uptimerl_law_compiler:presets(Mod)
    }.

is_law_module(Mod) when is_atom(Mod) ->
    lists:prefix("law_", atom_to_list(Mod));
is_law_module(_) ->
    false.

do_upgrade_from_disk(Mod) ->
    case is_law_module(Mod) of
        false ->
            {error, {not_a_law_module, Mod}};
        true ->
            OldVsn = safe_vsn(Mod),
            case ensure_soft_purge(Mod) of
                ok ->
                    case code:load_file(Mod) of
                        {module, Mod} ->
                            finish_upgrade(Mod, OldVsn);
                        {error, Reason} ->
                            {error, {load_failed, Mod, Reason}}
                    end;
                {error, _} = Err ->
                    Err
            end
    end.

do_shift_law(Mod, Preset) ->
    case is_law_module(Mod) of
        false ->
            {error, {not_a_law_module, Mod}};
        true ->
            OldVsn = safe_vsn(Mod),
            NextVsn = OldVsn + 1,
            case uptimerl_law_compiler:compile_preset(Mod, NextVsn, Preset) of
                {ok, Bin} ->
                    case ensure_soft_purge(Mod) of
                        ok ->
                            FileName = atom_to_list(Mod) ++ ".beam",
                            case code:load_binary(Mod, FileName, Bin) of
                                {module, Mod} ->
                                    finish_upgrade(Mod, OldVsn);
                                {error, Reason} ->
                                    {error, {load_failed, Mod, Reason}}
                            end;
                        {error, _} = Err ->
                            Err
                    end;
                {error, _} = Err ->
                    Err
            end
    end.

ensure_soft_purge(Mod) ->
    case code:soft_purge(Mod) of
        true ->
            ok;
        false ->
            Lingering = find_lingering(Mod),
            {error, {lingering_processes, Lingering}}
    end.

find_lingering(Mod) ->
    [Pid || Pid <- erlang:processes(), erlang:check_process_code(Pid, Mod) =:= true].

safe_vsn(Mod) ->
    case erlang:function_exported(Mod, vsn, 0) of
        true -> Mod:vsn();
        false -> 0
    end.

finish_upgrade(Mod, OldVsn) ->
    NewVsn = Mod:vsn(),
    Profile = Mod:profile(),
    Ann = Mod:announcement(),
    ok = uptimerl_chronicle:record_law_upgrade(Mod, OldVsn, NewVsn, Profile),
    ok = uptimerl_registry:broadcast_all(Ann),
    ok = uptimerl_registry:notify_all_sessions({seam_witnessed, law, Mod, NewVsn}),
    lists:foreach(
        fun({_MobId, Pid, _Reg}) ->
            Pid ! {law_upgraded, Mod, NewVsn, Profile}
        end,
        uptimerl_registry:all_mobs()
    ),
    {ok, #{module => Mod, from => OldVsn, to => NewVsn, profile => Profile}}.
