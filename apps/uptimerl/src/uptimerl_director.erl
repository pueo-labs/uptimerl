-module(uptimerl_director).

%% Plain-OTP town director (#44).
%% Chooses the town's next world beat from who is present and active instead of
%% a blind metronome, using only existing town state and world events. Placed
%% last under uptimerl_sup so its crash restarts nothing else; if it is down,
%% uptimerl_clock falls back to its built-in rotation.

-behaviour(gen_server).

-export([
    start_link/0,
    child_spec/0,
    next_beat/1,
    note_activity/2,
    note_quiet/2,
    note_departure/1,
    status/0,
    poke_crash/0,
    attach_upgrade/0,
    detach_downgrade/0
]).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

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

%% Called by uptimerl_clock on beat ticks. Returns `fallback` when the director
%% is down or busy so the clock reverts to its built-in rotation.
-spec next_beat(non_neg_integer()) ->
    {beat, relay_chime | static_surge | dragon_rumble} | none | fallback.
next_beat(Tick) when is_integer(Tick), Tick >= 0 ->
    try
        gen_server:call(?MODULE, {next_beat, Tick}, 1000)
    catch
        exit:_ -> fallback
    end.

-spec note_activity(binary(), atom()) -> ok.
note_activity(Name, RoomId) when is_binary(Name), is_atom(RoomId) ->
    gen_server:cast(?MODULE, {activity, Name, RoomId}).

-spec note_quiet(binary(), atom()) -> ok.
note_quiet(Name, RoomId) when is_binary(Name), is_atom(RoomId) ->
    gen_server:cast(?MODULE, {quiet, Name, RoomId}).

-spec note_departure(binary()) -> ok.
note_departure(Name) when is_binary(Name) ->
    gen_server:cast(?MODULE, {departure, Name}).

-spec status() -> map() | unavailable.
status() ->
    try
        gen_server:call(?MODULE, status, 1000)
    catch
        exit:_ -> unavailable
    end.

%% Triggers a real supervised crash of the director so operators and tests can
%% verify containment and plan reset.
-spec poke_crash() -> ok | {error, not_found}.
poke_crash() ->
    case whereis(?MODULE) of
        undefined ->
            {error, not_found};
        Pid ->
            Pid ! poke_crash,
            ok
    end.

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
    ok.

-spec detach_downgrade() -> ok.
detach_downgrade() ->
    _ = supervisor:terminate_child(uptimerl_sup, ?MODULE),
    _ = supervisor:delete_child(uptimerl_sup, ?MODULE),
    ok.

init([]) ->
    case uptimerl_keeper:admit_start(?MODULE) of
        budget_exhausted ->
            ignore;
        {ok, Inc, Restarted} ->
            Seed = application:get_env(uptimerl, director_seed, 1959),
            Cooldown = application:get_env(uptimerl, director_cooldown_ticks, 12),
            QuietBackoff = application:get_env(uptimerl, director_quiet_backoff_ticks, 18),
            Policy = uptimerl_director_policy:init_state(Seed, #{
                cooldown_ticks => Cooldown,
                quiet_backoff_ticks => QuietBackoff
            }),
            _ = [self() ! {announce_service_restart, Inc} || Restarted],
            {ok, #{
                incarnation => Inc,
                policy => Policy,
                quiet_players => #{},
                active_players => #{},
                departing => #{}
            }}
    end.

handle_call({next_beat, Tick}, _From, #{policy := Policy0} = State0) ->
    State1 = prune_absent(State0),
    Snapshot = build_snapshot(Tick, State1),
    case uptimerl_director_policy:choose(Snapshot, Policy0) of
        {none, Policy1} ->
            {reply, none, State1#{policy := Policy1}};
        {{beat, _Region, Event}, Policy1} ->
            {reply, {beat, Event}, State1#{policy := Policy1}}
    end;

handle_call(status, _From, #{incarnation := Inc, policy := Policy} = State) ->
    Reply = #{
        incarnation => Inc,
        curve => maps:get(curve, Policy),
        seed => maps:get(seed, Policy),
        beat_count => maps:get(beat_count, Policy),
        cooldown_ticks => maps:get(cooldown_ticks, Policy),
        quiet_backoff_ticks => maps:get(quiet_backoff_ticks, Policy),
        region_last_beat => maps:get(region_last_beat, Policy)
    },
    {reply, Reply, State}.

handle_cast({activity, Name, RoomId}, #{policy := Policy0, quiet_players := Quiet, active_players := Active, departing := Dep} = State) ->
    Key = string:lowercase(Name),
    Policy1 =
        case room_region(RoomId) of
            {ok, Region} -> uptimerl_director_policy:acknowledge_region(Region, Policy0);
            error -> Policy0
        end,
    {noreply, State#{
        policy := Policy1,
        quiet_players := maps:remove(Key, Quiet),
        active_players := Active#{Key => true},
        departing := maps:remove(Key, Dep)
    }};

handle_cast({quiet, Name, _RoomId}, #{quiet_players := Quiet, active_players := Active} = State) ->
    Key = string:lowercase(Name),
    {noreply, State#{
        quiet_players := Quiet#{Key => true},
        active_players := maps:remove(Key, Active)
    }};

handle_cast({departure, Name}, #{quiet_players := Quiet, active_players := Active, departing := Dep} = State) ->
    Key = string:lowercase(Name),
    {noreply, State#{
        quiet_players := maps:remove(Key, Quiet),
        active_players := maps:remove(Key, Active),
        departing := Dep#{Key => true}
    }};

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(poke_crash, _State) ->
    error(director_poked);
handle_info({announce_service_restart, Inc}, State) ->
    ok = uptimerl_keeper:announce_service_restart(?MODULE, Inc),
    {noreply, State};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

prune_absent(#{quiet_players := Quiet, active_players := Active, departing := Dep} = State) ->
    PresentKeys = maps:from_list([{string:lowercase(Name), true} || #{name := Name} <- uptimerl_registry:who()]),
    State#{
        quiet_players := maps:with(maps:keys(PresentKeys), Quiet),
        active_players := maps:with(maps:keys(PresentKeys), Active),
        departing := maps:with(maps:keys(PresentKeys), Dep)
    }.

build_snapshot(Tick, #{quiet_players := Quiet, active_players := Active, departing := Dep}) ->
    RoomRegions = maps:from_list([{Id, Reg} || {Id, _Pid, Reg} <- uptimerl_registry:all_rooms()]),
    Players = lists:filtermap(
        fun(#{name := Name, room := RoomId}) ->
            case maps:find(RoomId, RoomRegions) of
                {ok, Region} when Region =:= switchyard; Region =:= foundry; Region =:= cinder_vaults ->
                    Key = string:lowercase(Name),
                    {true, #{
                        name => Name,
                        region => Region,
                        room => RoomId,
                        active => maps:get(Key, Active, true),
                        quiet => maps:get(Key, Quiet, false),
                        departing => maps:get(Key, Dep, false)
                    }};
                _ ->
                    false
            end
        end,
        uptimerl_registry:who()
    ),
    Restarts =
        try maps:get(restarts, uptimerl_chronicle:stats(), 0)
        catch _:_ -> 0
        end,
    #{
        tick => Tick,
        players => Players,
        restarts => Restarts
    }.

room_region(RoomId) ->
    case [Reg || {Id, _Pid, Reg} <- uptimerl_registry:all_rooms(), Id =:= RoomId] of
        [Reg | _] when Reg =:= switchyard; Reg =:= foundry; Reg =:= cinder_vaults ->
            {ok, Reg};
        _ ->
            error
    end.
