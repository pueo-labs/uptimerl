-module(uptimerl_keeper).

%% Holds ETS table ownership across core-service restarts, remembers the clock
%% tick and chronicle state within one run, and tracks per-service restart
%% budgets so one failing service stops alone instead of stopping the town.

-behaviour(gen_server).

-export([
    start_link/0,
    child_spec/0,
    claim_registry_table/1,
    heir_opt/0,
    admit_start/1,
    announce_service_restart/2,
    get_clock_tick/0,
    set_clock_tick/1,
    save_chronicle_snapshot/2,
    load_chronicle_snapshot/1,
    attach_upgrade/0,
    detach_downgrade/0
]).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(KEEPER_TAB, uptimerl_keeper_ets).
-define(REG_TAB, uptimerl_registry_ets).
-define(BUDGET_MAX_RESTARTS, 5).
-define(BUDGET_PERIOD_MS, 30000).
-define(CORE_SERVICES, [
    uptimerl_store,
    uptimerl_chronicle,
    uptimerl_registry,
    uptimerl_clock,
    uptimerl_gate,
    uptimerl_listener,
    uptimerl_traces,
    uptimerl_vote,
    uptimerl_law_mgr,
    uptimerl_director,
    uptimerl_resume
]).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec child_spec() -> supervisor:child_spec().
child_spec() ->
    #{
        id => ?MODULE,
        start => {?MODULE, start_link, []},
        restart => permanent,
        shutdown => 5000,
        type => worker,
        modules => [?MODULE]
    }.

-spec claim_registry_table(pid()) -> {ok, transferred | create_new}.
claim_registry_table(NewOwner) when is_pid(NewOwner) ->
    case whereis(?MODULE) of
        undefined ->
            {ok, create_new};
        _ ->
            gen_server:call(?MODULE, {claim_registry_table, NewOwner})
    end.

-spec heir_opt() -> [{heir, pid(), registry_table}].
heir_opt() ->
    case whereis(?MODULE) of
        Pid when is_pid(Pid) -> [{heir, Pid, registry_table}];
        undefined -> []
    end.

-spec admit_start(atom()) -> {ok, pos_integer(), boolean()} | budget_exhausted.
admit_start(Service) when is_atom(Service) ->
    case whereis(?MODULE) of
        undefined ->
            {ok, 1, false};
        _ ->
            gen_server:call(?MODULE, {admit_start, Service})
    end.

-spec announce_service_restart(atom(), pos_integer()) -> ok.
announce_service_restart(Service, Inc) when is_atom(Service), is_integer(Inc) ->
    Total =
        try uptimerl_chronicle:record_service_restart(Service, Inc) of
            {ok, N} -> N
        catch
            _:_ -> Inc - 1
        end,
    Msg = iolist_to_binary(io_lib:format(
        "A seam of phosphor static flickers through the Loom! Core service ~p has been reconstructed [incarnation #~p, restarts: ~p].",
        [Service, Inc, Total]
    )),
    _ = try uptimerl_registry:broadcast_all(Msg) catch _:_ -> ok end,
    ok.

-spec get_clock_tick() -> non_neg_integer().
get_clock_tick() ->
    case ets:whereis(?KEEPER_TAB) of
        undefined ->
            0;
        _ ->
            case ets:lookup(?KEEPER_TAB, clock_tick) of
                [{clock_tick, Tick}] when is_integer(Tick), Tick >= 0 -> Tick;
                _ -> 0
            end
    end.

-spec set_clock_tick(non_neg_integer()) -> ok.
set_clock_tick(Tick) when is_integer(Tick), Tick >= 0 ->
    case ets:whereis(?KEEPER_TAB) of
        undefined -> ok;
        _ ->
            _ = try ets:insert(?KEEPER_TAB, {clock_tick, Tick}) catch error:badarg -> ok end,
            ok
    end.

-spec save_chronicle_snapshot(binary(), map()) -> ok.
save_chronicle_snapshot(Boot, Snapshot) when is_binary(Boot), is_map(Snapshot) ->
    case ets:whereis(?KEEPER_TAB) of
        undefined -> ok;
        _ ->
            _ = try ets:insert(?KEEPER_TAB, {chronicle_snapshot, Boot, Snapshot}) catch error:badarg -> ok end,
            ok
    end.

-spec load_chronicle_snapshot(binary()) -> {ok, map()} | none.
load_chronicle_snapshot(Boot) when is_binary(Boot) ->
    case ets:whereis(?KEEPER_TAB) of
        undefined ->
            none;
        _ ->
            case ets:lookup(?KEEPER_TAB, chronicle_snapshot) of
                [{chronicle_snapshot, Boot, Snapshot}] when is_map(Snapshot) -> {ok, Snapshot};
                _ -> none
            end
    end.

%% Called from uptimerl.appup during live upgrade from a release without keeper.
-spec attach_upgrade() -> ok.
attach_upgrade() ->
    _ =
        case whereis(?MODULE) of
            undefined ->
                case supervisor:start_child(uptimerl_sup, child_spec()) of
                    {ok, _} -> ok;
                    {error, {already_started, _}} -> ok;
                    {error, already_present} ->
                        _ = supervisor:restart_child(uptimerl_sup, ?MODULE),
                        ok
                end;
            _ ->
                ok
        end,
    _ = seed_running_services(),
    ok.

%% Called from uptimerl.appup during live downgrade to a release without keeper.
-spec detach_downgrade() -> ok.
detach_downgrade() ->
    _ = supervisor:terminate_child(uptimerl_sup, ?MODULE),
    _ = supervisor:delete_child(uptimerl_sup, ?MODULE),
    ok.

seed_running_services() ->
    case ets:whereis(?KEEPER_TAB) of
        undefined ->
            ok;
        _ ->
            lists:foreach(
                fun(Mod) ->
                    case whereis(Mod) of
                        Pid when is_pid(Pid) ->
                            _ = ets:insert_new(?KEEPER_TAB, {{service_starts, Mod}, #{inc => 1, recent => []}}),
                            ok;
                        undefined ->
                            ok
                    end
                end,
                ?CORE_SERVICES
            )
    end.

init([]) ->
    _ = ets:new(?KEEPER_TAB, [named_table, set, public, {read_concurrency, true}]),
    {ok, #{}}.

handle_call({claim_registry_table, NewOwner}, _From, State) ->
    Self = self(),
    Reply =
        case ets:info(?REG_TAB, owner) of
            undefined ->
                {ok, create_new};
            Self ->
                ets:give_away(?REG_TAB, NewOwner, registry_table),
                {ok, transferred};
            Other when is_pid(Other) ->
                case is_process_alive(Other) of
                    false ->
                        receive
                            {'ETS-TRANSFER', ?REG_TAB, _, registry_table} ->
                                ets:give_away(?REG_TAB, NewOwner, registry_table),
                                {ok, transferred}
                        after 1000 ->
                            {ok, create_new}
                        end;
                    true ->
                        {ok, create_new}
                end
        end,
    {reply, Reply, State};

handle_call({admit_start, Service}, _From, State) ->
    Now = erlang:monotonic_time(millisecond),
    Key = {service_starts, Service},
    Reply =
        case ets:lookup(?KEEPER_TAB, Key) of
            [] ->
                ets:insert(?KEEPER_TAB, {Key, #{inc => 1, recent => []}}),
                {ok, 1, false};
            [{Key, #{inc := Inc, recent := Recent}}] ->
                Pruned = [Ts || Ts <- Recent, Now - Ts =< ?BUDGET_PERIOD_MS],
                NextRecent = [Now | Pruned],
                case length(NextRecent) > ?BUDGET_MAX_RESTARTS of
                    true ->
                        ets:insert(?KEEPER_TAB, {Key, #{inc => Inc, recent => NextRecent, stopped => true}}),
                        notify_budget_exhausted(Service),
                        budget_exhausted;
                    false ->
                        NextInc = Inc + 1,
                        ets:insert(?KEEPER_TAB, {Key, #{inc => NextInc, recent => NextRecent}}),
                        {ok, NextInc, true}
                end
        end,
    {reply, Reply, State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info({'ETS-TRANSFER', ?REG_TAB, _FromPid, registry_table}, State) ->
    {noreply, State};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

notify_budget_exhausted(Service) ->
    logger:error("core service ~p exhausted its restart budget and stopped; the rest of the town keeps running", [Service]),
    _ = spawn(fun() ->
        Msg = iolist_to_binary(io_lib:format(
            "Core service ~p exhausted its restart budget and stopped. The town keeps running without it.",
            [Service]
        )),
        _ = try uptimerl_chronicle:record_event(Msg) catch _:_ -> ok end,
        _ = try uptimerl_registry:broadcast_all(Msg) catch _:_ -> ok end,
        ok
    end),
    ok.
