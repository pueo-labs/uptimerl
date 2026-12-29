-module(uptimerl_director_policy).

%% Pure, deterministic drama-manager policy for uptimerl_director (#44).
%% Reads only the supplied world snapshot and policy state; never reads wall
%% clock time, process state, or external randomness, so any seeded session
%% replays identically.

-export([
    init_state/1,
    init_state/2,
    choose/2,
    acknowledge_region/2,
    region_for_event/1,
    event_for_region/1,
    rotation_choose/2,
    check_trace/2
]).

-export_type([region/0, event/0, curve_phase/0, player_snapshot/0, snapshot/0, state/0, decision/0]).

-type region() :: switchyard | foundry | cinder_vaults.
-type event() :: relay_chime | static_surge | dragon_rumble.
-type curve_phase() :: lull | build | incident | recovery.
-type player_snapshot() :: #{
    name := binary(),
    region := region(),
    room := atom(),
    active := boolean(),
    quiet := boolean(),
    departing := boolean()
}.
-type snapshot() :: #{
    tick := non_neg_integer(),
    players := [player_snapshot()],
    restarts := non_neg_integer()
}.
-type state() :: #{
    seed := non_neg_integer(),
    curve := curve_phase(),
    cooldown_ticks := pos_integer(),
    quiet_backoff_ticks := pos_integer(),
    region_last_beat := #{region() => integer()},
    region_unacked := #{region() => non_neg_integer()},
    beat_count := non_neg_integer()
}.
-type decision() :: none | {beat, region(), event()}.

-define(REGIONS, [switchyard, foundry, cinder_vaults]).
-define(DEFAULT_COOLDOWN_TICKS, 12).
-define(DEFAULT_QUIET_BACKOFF_TICKS, 18).

-spec init_state(non_neg_integer()) -> state().
init_state(Seed) ->
    init_state(Seed, #{}).

-spec init_state(non_neg_integer(), map()) -> state().
init_state(Seed, Opts) when is_integer(Seed), Seed >= 0, is_map(Opts) ->
    #{
        seed => Seed band 16#ffffffffffffffff,
        curve => maps:get(curve, Opts, lull),
        cooldown_ticks => maps:get(cooldown_ticks, Opts, ?DEFAULT_COOLDOWN_TICKS),
        quiet_backoff_ticks => maps:get(quiet_backoff_ticks, Opts, ?DEFAULT_QUIET_BACKOFF_TICKS),
        region_last_beat => #{},
        region_unacked => #{},
        beat_count => 0
    }.

-spec region_for_event(event()) -> region().
region_for_event(relay_chime) -> switchyard;
region_for_event(static_surge) -> foundry;
region_for_event(dragon_rumble) -> cinder_vaults.

-spec event_for_region(region()) -> event().
event_for_region(switchyard) -> relay_chime;
event_for_region(foundry) -> static_surge;
event_for_region(cinder_vaults) -> dragon_rumble.

-spec acknowledge_region(region(), state()) -> state().
acknowledge_region(Region, #{region_unacked := Unacked} = State) ->
    State#{region_unacked := Unacked#{Region => 0}}.

%% Chooses the next beat from who is present and willing to engage.
%% Respects five invariants:
%%   1. Never fires into an empty region.
%%   2. Never piles up beats within a region's cooldown.
%%   3. Never interrupts a region whose occupants are all in a quiet turn or
%%      intensifies activity when an earlier beat went unacknowledged.
%%   4. Never targets departing players.
%%   5. Purely deterministic from Seed and Snapshot (no wall-clock reads).
-spec choose(snapshot(), state()) -> {decision(), state()}.
choose(#{tick := Tick, players := Players}, State0) ->
    #{
        seed := Seed0,
        curve := Curve,
        cooldown_ticks := Cooldown,
        quiet_backoff_ticks := QuietBackoff,
        region_last_beat := LastMap,
        region_unacked := UnackedMap,
        beat_count := BeatCount
    } = State0,
    Present = [P || P = #{departing := false} <- Players],
    case Present of
        [] ->
            {none, State0#{curve := relax_curve(Curve)}};
        _ ->
            Candidates = eligible_regions(Tick, Present, Curve, Cooldown, QuietBackoff, LastMap, UnackedMap),
            case Candidates of
                [] ->
                    {none, State0#{curve := relax_curve(Curve)}};
                _ ->
                    {Roll, Seed1} = next_rand(Seed0),
                    ChosenRegion = pick_region(Candidates, LastMap, Roll),
                    Event = event_for_region(ChosenRegion),
                    PrevUnacked = maps:get(ChosenRegion, UnackedMap, 0),
                    NextState = State0#{
                        seed := Seed1,
                        curve := advance_curve(Curve),
                        region_last_beat := LastMap#{ChosenRegion => Tick},
                        region_unacked := UnackedMap#{ChosenRegion => PrevUnacked + 1},
                        beat_count := BeatCount + 1
                    },
                    {{beat, ChosenRegion, Event}, NextState}
            end
    end.

%% Baseline fixed rotation matching uptimerl_clock's original metronome.
-spec rotation_choose(snapshot(), state()) -> {decision(), state()}.
rotation_choose(#{tick := Tick}, State) ->
    Events = [relay_chime, static_surge, dragon_rumble],
    Idx = ((Tick div 6) rem length(Events)) + 1,
    Event = lists:nth(Idx, Events),
    Region = region_for_event(Event),
    {{beat, Region, Event}, State#{beat_count := maps:get(beat_count, State, 0) + 1}}.

%% Deterministic matched-trace evaluator (#44 + quiet-respect criteria).
%% Runs ChooseFun(Snapshot, State) across TraceSteps and reports both
%% invariant violations and separate engagement/quiet-window metrics.
-spec check_trace([map()], fun((snapshot(), state()) -> {decision(), state()})) ->
    #{ok := boolean(), violations := [term()], metrics := map(), beats := [{non_neg_integer(), region(), event()}]}.
check_trace(TraceSteps, ChooseFun) ->
    Init = init_state(42),
    Acc0 = #{
        policy => Init,
        beats => [],
        last_beat_by_region => #{},
        violations => [],
        beats_fired => 0,
        beats_landed => 0,
        empty_room_beats => 0,
        pileups => 0,
        quiet_interruptions => 0,
        post_departure_beats => 0,
        ignored_beats => 0,
        uninterrupted_quiet_ticks => 0,
        first_interaction_tick => none
    },
    Final = lists:foldl(fun(Step, Acc) -> eval_step(Step, ChooseFun, Acc) end, Acc0, TraceSteps),
    Violations = lists:reverse(maps:get(violations, Final)),
    Metrics = maps:with([
        beats_fired,
        beats_landed,
        empty_room_beats,
        pileups,
        quiet_interruptions,
        post_departure_beats,
        ignored_beats,
        uninterrupted_quiet_ticks,
        first_interaction_tick
    ], Final),
    #{
        ok => Violations =:= [],
        violations => Violations,
        metrics => Metrics,
        beats => lists:reverse(maps:get(beats, Final))
    }.

eval_step(Step, ChooseFun, Acc0) ->
    #{tick := Tick, players := Players} = Step,
    Snapshot = #{
        tick => Tick,
        players => Players,
        restarts => maps:get(restarts, Step, 0)
    },
    AckRegions = maps:get(ack_regions, Step, []),
    Policy0 = lists:foldl(fun acknowledge_region/2, maps:get(policy, Acc0), AckRegions),
    {Decision, Policy1} = ChooseFun(Snapshot, Policy0),
    Acc1 = Acc0#{policy := Policy1},
    QuietRegions = [
        R || R <- ?REGIONS,
        has_only_quiet_present(R, Players)
    ],
    case Decision of
        none ->
            AddQuiet = case QuietRegions of [] -> 0; _ -> 1 end,
            Acc1#{uninterrupted_quiet_ticks := maps:get(uninterrupted_quiet_ticks, Acc1) + AddQuiet};
        {beat, Region, Event} ->
            PresentInRegion = [P || P = #{region := R, departing := false} <- Players, R =:= Region],
            DepartingInRegion = [P || P = #{region := R, departing := true} <- Players, R =:= Region],
            LastMap = maps:get(last_beat_by_region, Acc1),
            Cooldown = maps:get(cooldown_ticks, Policy1, ?DEFAULT_COOLDOWN_TICKS),

            V0 = maps:get(violations, Acc1),
            {EmptyAdd, V1} =
                case PresentInRegion of
                    [] -> {1, [{empty_region_beat, Tick, Region, Event} | V0]};
                    _ -> {0, V0}
                end,
            {DepartAdd, V2} =
                case {PresentInRegion, DepartingInRegion} of
                    {[], [_ | _]} -> {1, [{post_departure_beat, Tick, Region, Event} | V1]};
                    _ -> {0, V1}
                end,
            {PileupAdd, V3} =
                case maps:find(Region, LastMap) of
                    {ok, PrevTick} when Tick - PrevTick < Cooldown ->
                        {1, [{pileup_beat, Tick, Region, Event, Tick - PrevTick} | V2]};
                    _ ->
                        {0, V2}
                end,
            {QuietIntAdd, V4} =
                case lists:member(Region, QuietRegions) of
                    true -> {1, [{quiet_interruption, Tick, Region, Event} | V3]};
                    false -> {0, V3}
                end,
            LandedAdd = case PresentInRegion of [] -> 0; _ -> 1 end,
            HasActive = lists:any(fun(#{active := A, quiet := Q}) -> A andalso not Q end, PresentInRegion),
            IgnoredAdd = case {PresentInRegion, HasActive} of {[_ | _], false} -> 1; _ -> 0 end,
            FirstInt =
                case {maps:get(first_interaction_tick, Acc1), HasActive} of
                    {none, true} -> Tick;
                    {Prev, _} -> Prev
                end,
            AddQuiet =
                case QuietRegions -- [Region] of
                    [] -> 0;
                    _ -> 1
                end,
            Acc1#{
                beats := [{Tick, Region, Event} | maps:get(beats, Acc1)],
                last_beat_by_region := LastMap#{Region => Tick},
                violations := V4,
                beats_fired := maps:get(beats_fired, Acc1) + 1,
                beats_landed := maps:get(beats_landed, Acc1) + LandedAdd,
                empty_room_beats := maps:get(empty_room_beats, Acc1) + EmptyAdd,
                pileups := maps:get(pileups, Acc1) + PileupAdd,
                quiet_interruptions := maps:get(quiet_interruptions, Acc1) + QuietIntAdd,
                post_departure_beats := maps:get(post_departure_beats, Acc1) + DepartAdd,
                ignored_beats := maps:get(ignored_beats, Acc1) + IgnoredAdd,
                uninterrupted_quiet_ticks := maps:get(uninterrupted_quiet_ticks, Acc1) + AddQuiet,
                first_interaction_tick := FirstInt
            }
    end.

eligible_regions(Tick, Present, Curve, Cooldown, QuietBackoff, LastMap, UnackedMap) ->
    EffectiveCooldown =
        case Curve of
            recovery -> Cooldown + 6;
            _ -> Cooldown
        end,
    [
        Region
        || Region <- ?REGIONS,
           InRegion <- [[P || P = #{region := R} <- Present, R =:= Region]],
           InRegion =/= [],
           not all_quiet(InRegion),
           cooldown_clear(Tick, Region, EffectiveCooldown, QuietBackoff, LastMap, UnackedMap)
    ].

all_quiet(Players) ->
    lists:all(fun(#{quiet := Q}) -> Q =:= true end, Players).

has_only_quiet_present(Region, Players) ->
    InRegion = [P || P = #{region := R, departing := false} <- Players, R =:= Region],
    InRegion =/= [] andalso all_quiet(InRegion).

cooldown_clear(Tick, Region, Cooldown, QuietBackoff, LastMap, UnackedMap) ->
    case maps:find(Region, LastMap) of
        error ->
            true;
        {ok, LastTick} ->
            Elapsed = Tick - LastTick,
            MinGap =
                case maps:get(Region, UnackedMap, 0) of
                    0 -> Cooldown;
                    _ -> max(Cooldown, QuietBackoff)
                end,
            Elapsed >= MinGap
    end.

pick_region([Only], _LastMap, _Roll) ->
    Only;
pick_region(Regions, LastMap, Roll) ->
    Scored = [{maps:get(R, LastMap, -1000000), R} || R <- Regions],
    MinTick = lists:min([T || {T, _} <- Scored]),
    Oldest = [R || {T, R} <- Scored, T =:= MinTick],
    lists:nth((Roll rem length(Oldest)) + 1, Oldest).

advance_curve(lull) -> build;
advance_curve(build) -> incident;
advance_curve(incident) -> recovery;
advance_curve(recovery) -> lull.

relax_curve(incident) -> recovery;
relax_curve(recovery) -> lull;
relax_curve(build) -> lull;
relax_curve(lull) -> lull.

next_rand(Seed) ->
    Next = (Seed * 6364136223846793005 + 1442695040888963407) band 16#ffffffffffffffff,
    {(Next bsr 33) band 16#7fffffff, Next}.
