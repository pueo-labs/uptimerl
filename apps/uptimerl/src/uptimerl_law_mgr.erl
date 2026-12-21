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

-export([init/1, handle_continue/2, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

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
    Ledger = uptimerl_chronicle:law_ledger(),
    [law_info(M, Ledger) || M <- ?LAWS].

-spec inspect_law(atom()) -> {ok, map()} | {error, unknown_law}.
inspect_law(Mod) ->
    case lists:member(Mod, ?LAWS) of
        true -> {ok, law_info(Mod, uptimerl_chronicle:law_ledger())};
        false -> {error, unknown_law}
    end.

%% Asking for the code that is already loaded changes nothing and returns
%% `unchanged => true', so a caller can safely retry after an interruption.
-spec upgrade_law(atom()) -> {ok, map()} | {error, term()}.
upgrade_law(Mod) ->
    call({upgrade_law, Mod}).

-spec shift_law(atom(), atom()) -> {ok, map()} | {error, term()}.
shift_law(Mod, Preset) ->
    call({shift_law, Mod, Preset}).

call(Req) ->
    try gen_server:call(?MODULE, Req, 15000)
    catch exit:_ -> {error, interrupted}
    end.

init([]) ->
    lists:foreach(fun(M) -> _ = code:ensure_loaded(M) end, ?LAWS),
    {ok, #{}, {continue, reconcile}}.

%% Runs at boot and after every restart of this process.
handle_continue(reconcile, State) ->
    Ledger = uptimerl_chronicle:law_ledger(),
    lists:foreach(
        fun(Mod) -> reconcile(Mod, loaded_id(Mod), maps:get(Mod, Ledger, undefined)) end,
        lists:usort(?LAWS ++ maps:keys(Ledger))
    ),
    {noreply, State}.

handle_call({upgrade_law, Mod}, _From, State) ->
    {reply, do_upgrade_from_disk(Mod), State};
handle_call({shift_law, Mod, Preset}, _From, State) ->
    {reply, do_shift_law(Mod, Preset), State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

%% The loaded module is the truth. A recorded version that lags it means an
%% upgrade was interrupted and is about to be reconciled.
reconcile(_Mod, undefined, _Recorded) ->
    ok;
reconcile(Mod, Id, undefined) ->
    ok = uptimerl_chronicle:record_law_baseline(Mod, Id);
reconcile(_Mod, #{md5 := Md5}, #{md5 := Md5, announced := true}) ->
    ok;
reconcile(Mod, #{md5 := Md5}, #{md5 := Md5, announced := false}) ->
    %% Recorded, but some travelers may have missed the notice. Repeat it as a
    %% repeat, not as a second upgrade.
    ok = uptimerl_registry:broadcast_all(<<"[Notice repeated] ", (Mod:announcement())/binary>>),
    ok = uptimerl_chronicle:mark_law_announced(Mod);
reconcile(Mod, Id, #{vsn := RecordedVsn}) ->
    publish(Mod, RecordedVsn, Id, recovered).

loaded_id(Mod) ->
    case erlang:function_exported(Mod, vsn, 0) of
        true -> #{vsn => Mod:vsn(), profile => Mod:profile(), md5 => Mod:module_info(md5)};
        false -> undefined
    end.

law_info(Mod, Ledger) ->
    Loaded = Mod:module_info(md5),
    Recorded = case Ledger of #{Mod := #{md5 := Loaded}} -> true; _ -> false end,
    #{
        recorded => Recorded,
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
                    case disk_md5(Mod) =:= loaded_md5(Mod) of
                        true ->
                            unchanged(Mod);
                        false ->
                            case code:load_file(Mod) of
                                {module, Mod} -> finish_upgrade(Mod, OldVsn);
                                {error, Reason} -> {error, {load_failed, Mod, Reason}}
                            end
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
            case current_profile(Mod) =:= Preset of
                true -> unchanged(Mod);
                false -> do_shift_law(Mod, Preset, OldVsn, NextVsn)
            end
    end.

do_shift_law(Mod, Preset, OldVsn, NextVsn) ->
    case uptimerl_law_compiler:compile_preset(Mod, NextVsn, Preset) of
        {ok, Bin} ->
            case ensure_soft_purge(Mod) of
                ok ->
                    case code:load_binary(Mod, atom_to_list(Mod) ++ ".beam", Bin) of
                        {module, Mod} -> finish_upgrade(Mod, OldVsn);
                        {error, Reason} -> {error, {load_failed, Mod, Reason}}
                    end;
                {error, _} = Err ->
                    Err
            end;
        {error, _} = Err ->
            Err
    end.

unchanged(Mod) ->
    Vsn = safe_vsn(Mod),
    {ok, #{module => Mod, from => Vsn, to => Vsn, profile => current_profile(Mod), unchanged => true}}.

current_profile(Mod) ->
    case erlang:function_exported(Mod, profile, 0) of
        true -> Mod:profile();
        false -> undefined
    end.

loaded_md5(Mod) ->
    case erlang:module_loaded(Mod) of
        true -> Mod:module_info(md5);
        false -> not_loaded
    end.

disk_md5(Mod) ->
    case code:get_object_code(Mod) of
        {Mod, Bin, _File} -> code:module_md5(Bin);
        error -> not_on_disk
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
    #{vsn := NewVsn, profile := Profile} = Id = loaded_id(Mod),
    ok = publish(Mod, OldVsn, Id, live),
    {ok, #{module => Mod, from => OldVsn, to => NewVsn, profile => Profile}}.

%% Record first, notify second, then mark the notice as delivered. A crash
%% between any two of these is picked up by reconcile/3.
publish(Mod, OldVsn, #{vsn := NewVsn, profile := Profile} = Id, Origin) ->
    _ = uptimerl_chronicle:record_law_upgrade(Mod, OldVsn, Id, Origin),
    ok = uptimerl_registry:broadcast_all(Mod:announcement()),
    ok = uptimerl_registry:notify_all_sessions({seam_witnessed, law, Mod, NewVsn}),
    lists:foreach(
        fun({_MobId, Pid, _Reg}) ->
            Pid ! {law_upgraded, Mod, NewVsn, Profile}
        end,
        uptimerl_registry:all_mobs()
    ),
    ok = uptimerl_chronicle:mark_law_announced(Mod).
