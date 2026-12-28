-module(uptimerl_law_mgr).

-behaviour(gen_server).

-export([
    start_link/0,
    law_modules/0,
    list_laws/0,
    inspect_law/1,
    upgrade_law/1,
    shift_law/2,
    preview/2,
    law_failed/3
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

%% How long inspect marks a new law as being on probation.
-define(PROBATION_MS, 60000).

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

%% What a preset would change, in sentences. Nothing is loaded into the world.
-spec preview(atom(), atom()) -> {ok, [binary()]} | {error, term()}.
preview(Mod, Preset) ->
    call({preview, Mod, Preset}).

%% Called by uptimerl_law when a law in force crashes or breaks a promise.
%% `returned' means a different version is loaded now, so trying again makes sense.
-spec law_failed(atom(), binary(), binary()) -> returned | kept.
law_failed(Mod, Md5, What) ->
    case call({law_failed, Mod, Md5, What}) of
        returned -> returned;
        _ -> kept
    end.

call(Req) ->
    try gen_server:call(?MODULE, Req, 15000)
    catch exit:_ -> {error, interrupted}
    end.

init([]) ->
    lists:foreach(fun(M) -> _ = code:ensure_loaded(M) end, ?LAWS),
    %% Read now, before anyone can replace the shipped files.
    {ok, #{known => #{M => known(M, loaded_id(M)) || M <- ?LAWS}}, {continue, reconcile}}.

%% Runs at boot and after every restart of this process.
handle_continue(reconcile, State) ->
    Ledger = uptimerl_chronicle:law_ledger(),
    Mods = [M || M <- lists:usort(?LAWS ++ maps:keys(Ledger)), loaded_id(M) =/= undefined],
    Next = lists:foldl(
        fun(Mod, Acc) ->
            Recorded = maps:get(Mod, Ledger, undefined),
            Id = in_force(Mod, Acc),
            Highest = case Recorded of undefined -> highest(Id); _ -> max(highest(Id), highest(Recorded)) end,
            ok = reconcile(Mod, Id#{highest := Highest}, Recorded),
            remember(Mod, Id#{highest := Highest}, Acc)
        end,
        State,
        Mods
    ),
    %% The chronicle also knows numbers used before the last restart.
    Used = uptimerl_chronicle:law_ledger(),
    Known = maps:map(
        fun(Mod, #{highest := H} = Id) -> Id#{highest := max(H, highest(maps:get(Mod, Used, Id)))} end,
        maps:get(known, Next)
    ),
    {noreply, Next#{known := Known}}.

handle_call({upgrade_law, Mod}, _From, State) ->
    upgraded(Mod, do_upgrade_from_disk(Mod, State), State);
handle_call({shift_law, Mod, Preset}, _From, State) ->
    upgraded(Mod, do_shift_law(Mod, Preset, State), State);
handle_call({preview, Mod, Preset}, _From, State) ->
    Reply =
        case uptimerl_law_compiler:compile_preset(Mod, safe_vsn(Mod) + 1, Preset) of
            {ok, Bin} -> uptimerl_law:preview(Mod, Bin);
            {error, _} = Err -> Err
        end,
    {reply, Reply, State};
handle_call({law_failed, Mod, Md5, What}, _From, State) ->
    case go_back(Mod, Md5, What) of
        {returned, Id} -> {reply, returned, remember(Mod, Id, State)};
        Answer -> {reply, Answer, State}
    end.

upgraded(Mod, {done, Reply, Id}, State) -> {reply, {ok, Reply}, remember(Mod, Id, State)};
upgraded(_Mod, Reply, State) -> {reply, Reply, State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

code_change({down, _Vsn}, _State, _Extra) ->
    {ok, #{}};
code_change(_OldVsn, State, _Extra) ->
    {ok, maps:merge(#{known => #{}}, State)}.

%% What is kept about the code in force: enough to return to it later, and the
%% highest version so far, so that a return never leads to a number used twice.
remember(Mod, Id, #{known := Known} = State) ->
    State#{known := Known#{Mod => known(Mod, Id)}}.

known(Mod, #{vsn := Vsn} = Entry) ->
    Id = maps:with([vsn, profile, md5], Entry),
    Bin = case Entry of #{bin := B} -> B; _ -> code_of(Mod, Id) end,
    Id#{bin => Bin, highest => max(Vsn, maps:get(highest, Entry, 0))}.

%% The binary of a version we did not load ourselves: the shipped file, or a
%% preset, whose code is the same every time it is compiled.
code_of(Mod, #{vsn := Vsn, profile := Profile, md5 := Md5}) ->
    Sources = [
        fun() -> case code:get_object_code(Mod) of {Mod, Bin, _File} -> Bin; error -> <<>> end end,
        fun() -> case uptimerl_law_compiler:compile_preset(Mod, Vsn, Profile) of {ok, Bin} -> Bin; _ -> <<>> end end
    ],
    first_match(Md5, Sources).

first_match(_Md5, []) ->
    undefined;
first_match(Md5, [Source | Rest]) ->
    case Source() of
        Bin when Bin =/= <<>> ->
            case code:module_md5(Bin) of
                Md5 -> Bin;
                _ -> first_match(Md5, Rest)
            end;
        <<>> ->
            first_match(Md5, Rest)
    end.

in_force(Mod, #{known := Known}) ->
    case {loaded_id(Mod), Known} of
        {#{md5 := Md5}, #{Mod := #{md5 := Md5} = Id}} -> Id;
        {undefined, _} -> undefined;
        {Id, _} -> known(Mod, Id)
    end.

%% The loaded module is the truth. A recorded version that lags it means an
%% upgrade was interrupted and is about to be reconciled.
reconcile(Mod, Id, undefined) ->
    ok = uptimerl_chronicle:record_law_baseline(Mod, Id);
reconcile(_Mod, #{md5 := Md5}, #{md5 := Md5, announced := true}) ->
    ok;
reconcile(Mod, #{md5 := Md5}, #{md5 := Md5, announced := false}) ->
    %% Recorded, but some travelers may have missed the notice. Repeat it as a
    %% repeat, not as a second upgrade.
    ok = uptimerl_registry:broadcast_all(<<"[Notice repeated] ", (Mod:announcement())/binary>>),
    ok = uptimerl_chronicle:mark_law_announced(Mod);
reconcile(Mod, #{md5 := Md5} = Id, #{vsn := RecordedVsn} = Recorded) ->
    case Recorded of
        #{previous := #{md5 := Md5}} ->
            %% Stopped on the way back, which must not start a new probation.
            publish(Mod, RecordedVsn, Id, returned);
        _ ->
            publish(Mod, RecordedVsn, on_probation(Id, known(Mod, Recorded)), recovered)
    end.

highest(#{vsn := Vsn} = Entry) -> max(Vsn, maps:get(highest, Entry, 0)).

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
        presets => uptimerl_law_compiler:presets(Mod),
        probation_ms => probation_left(maps:get(Mod, Ledger, #{}), Loaded)
    }.

is_law_module(Mod) when is_atom(Mod) ->
    lists:prefix("law_", atom_to_list(Mod));
is_law_module(_) ->
    false.

do_upgrade_from_disk(Mod, State) ->
    case is_law_module(Mod) of
        false ->
            {error, {not_a_law_module, Mod}};
        true ->
            Loaded = loaded_md5(Mod),
            case {ensure_soft_purge(Mod), code:get_object_code(Mod)} of
                {{error, _} = Err, _} ->
                    Err;
                {ok, error} ->
                    {error, {load_failed, Mod, nofile}};
                {ok, {Mod, Bin, File}} ->
                    case code:module_md5(Bin) of
                        Loaded -> unchanged(Mod);
                        _ -> replace(Mod, File, Bin, State)
                    end
            end
    end.

do_shift_law(Mod, Preset, State) ->
    case is_law_module(Mod) of
        false ->
            {error, {not_a_law_module, Mod}};
        true ->
            case current_profile(Mod) =:= Preset of
                true ->
                    unchanged(Mod);
                false ->
                    Highest = case in_force(Mod, State) of undefined -> 0; #{highest := H} -> H end,
                    case uptimerl_law_compiler:compile_preset(Mod, Highest + 1, Preset) of
                        {ok, Bin} ->
                            case ensure_soft_purge(Mod) of
                                ok -> replace(Mod, atom_to_list(Mod) ++ ".beam", Bin, State);
                                {error, _} = Err -> Err
                            end;
                        {error, _} = Err ->
                            Err
                    end
            end
    end.

%% The only way new law code comes into force. Old code is already gone here.
replace(Mod, File, Bin, State) ->
    case uptimerl_law:check(Mod, Bin) of
        ok ->
            Previous = in_force(Mod, State),
            case code:load_binary(Mod, File, Bin) of
                {module, Mod} -> finish_upgrade(Mod, Bin, Previous);
                {error, Reason} -> {error, {load_failed, Mod, Reason}}
            end;
        {error, Why} ->
            ok = uptimerl_chronicle:record_event(<<"A new ", (atom_to_binary(Mod))/binary, " was refused before it took effect: ", Why/binary, ".">>),
            {error, {refused, Why}}
    end.

%% Once at most: whatever happens here, this version leaves probation first.
go_back(Mod, Md5, What) ->
    Entry = maps:get(Mod, uptimerl_chronicle:law_ledger(), #{}),
    case {loaded_md5(Mod), Entry} of
        {Other, _} when Other =/= Md5 ->
            %% Someone else reported it first and it is already replaced.
            returned;
        {Md5, #{md5 := Md5, vsn := Vsn, until := _, previous := #{bin := Bin} = Previous}} when is_binary(Bin) ->
            %% Expiry changes the notice. Removing until consumes the one
            %% rollback attempt, even when a busy process prevents a purge.
            When = case probation_left(Entry, Md5) of
                0 -> <<"after probation">>;
                _ -> <<"on probation">>
            end,
            ok = uptimerl_chronicle:end_law_probation(Mod),
            Name = atom_to_binary(Mod),
            case ensure_soft_purge(Mod) of
                ok ->
                    {module, Mod} = code:load_binary(Mod, atom_to_list(Mod) ++ ".beam", Bin),
                    Id = Previous#{highest => highest(Entry)},
                    ok = uptimerl_chronicle:record_event(<<"The new ", Name/binary, " failed ", When/binary, ": ", What/binary, ".">>),
                    ok = publish(Mod, Vsn, Id, returned),
                    {returned, Id};
                {error, _} ->
                    ok = uptimerl_chronicle:record_event(<<"The new ", Name/binary, " failed ", When/binary, ": ", What/binary,
                        ". It stays, because the version before it is still in use.">>),
                    kept
            end;
        _ ->
            kept
    end.

on_probation(Id, #{bin := Bin} = Previous) when is_binary(Bin) ->
    Id#{previous => Previous, until => now_ms() + application:get_env(uptimerl, law_probation_ms, ?PROBATION_MS)};
on_probation(Id, _) ->
    Id.

probation_left(#{md5 := Md5, until := Until}, Md5) -> max(0, Until - now_ms());
probation_left(_, _) -> 0.

now_ms() -> erlang:monotonic_time(millisecond).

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

finish_upgrade(Mod, Bin, Previous) ->
    #{vsn := NewVsn, profile := Profile} = Loaded = loaded_id(Mod),
    {OldVsn, Highest} = case Previous of undefined -> {0, 0}; #{vsn := V, highest := H} -> {V, H} end,
    Id = Loaded#{bin => Bin, highest => max(NewVsn, Highest)},
    ok = publish(Mod, OldVsn, on_probation(Id, Previous), live),
    {done, #{module => Mod, from => OldVsn, to => NewVsn, profile => Profile}, Id}.

notice(Mod, Vsn, Profile, returned) ->
    iolist_to_binary(io_lib:format("The new ~s did not hold, so the world has gone back to version ~p (~p).", [Mod, Vsn, Profile]));
notice(Mod, _Vsn, _Profile, _Origin) ->
    Mod:announcement().

%% Record first, notify second, then mark the notice as delivered. A crash
%% between any two of these is picked up by reconcile/3.
publish(Mod, OldVsn, #{vsn := NewVsn, profile := Profile} = Id, Origin) ->
    _ = uptimerl_chronicle:record_law_upgrade(Mod, OldVsn, Id, Origin),
    ok = uptimerl_registry:broadcast_all(notice(Mod, NewVsn, Profile, Origin)),
    ok = uptimerl_registry:notify_all_sessions({world_event, #{type => law_changed, law => Mod, version => NewVsn, profile => Profile, origin => Origin}}),
    ok = uptimerl_registry:notify_all_sessions({seam_witnessed, law, Mod, NewVsn}),
    lists:foreach(
        fun({_MobId, Pid, _Reg}) ->
            Pid ! {law_upgraded, Mod, NewVsn, Profile}
        end,
        uptimerl_registry:all_mobs()
    ),
    ok = uptimerl_chronicle:mark_law_announced(Mod).
