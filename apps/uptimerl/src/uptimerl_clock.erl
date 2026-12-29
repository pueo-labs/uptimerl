-module(uptimerl_clock).

-behaviour(gen_server).

-export([start_link/0, tick_now/0, replenish_now/0, trigger_event/1, current_phase/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec tick_now() -> ok.
tick_now() ->
    gen_server:call(?MODULE, tick_now).

-spec replenish_now() -> ok.
replenish_now() ->
    gen_server:call(?MODULE, replenish_now).

-spec trigger_event(relay_chime | static_surge | dragon_rumble) -> ok | {error, unknown_event}.
trigger_event(Event) ->
    gen_server:call(?MODULE, {trigger_event, Event}).

-spec current_phase() -> atom().
current_phase() ->
    gen_server:call(?MODULE, current_phase).

init([]) ->
    case uptimerl_keeper:admit_start(?MODULE) of
        budget_exhausted ->
            ignore;
        {ok, Inc, Restarted} ->
            TickMs = application:get_env(uptimerl, tick_ms, 15000),
            Tick = uptimerl_keeper:get_clock_tick(),
            TimerRef = schedule(TickMs),
            _ = [self() ! {announce_service_restart, Inc} || Restarted],
            {ok, #{tick => Tick, tick_ms => TickMs, timer => TimerRef}}
    end.

handle_call(tick_now, _From, State) ->
    NewState = do_tick(State),
    {reply, ok, NewState};
handle_call(replenish_now, _From, State) ->
    do_replenish(),
    {reply, ok, State};
handle_call({trigger_event, Event}, _From, State) ->
    Reply = fire_world_event(Event),
    {reply, Reply, State};
handle_call(current_phase, _From, #{tick := Tick} = State) ->
    {reply, uptimerl_law:call(law_time, phase, [Tick]), State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(world_tick, #{tick_ms := TickMs} = State) ->
    NewState = do_tick(State),
    TimerRef = schedule(TickMs),
    {noreply, NewState#{timer := TimerRef}};
handle_info({announce_service_restart, Inc}, State) ->
    ok = uptimerl_keeper:announce_service_restart(?MODULE, Inc),
    {noreply, State};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, #{timer := Ref}) ->
    _ = erlang:cancel_timer(Ref),
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

schedule(TickMs) when is_integer(TickMs), TickMs > 0 ->
    erlang:send_after(TickMs, self(), world_tick);
schedule(_) ->
    make_ref().

do_tick(#{tick := Tick0} = State) ->
    Tick = Tick0 + 1,
    ok = uptimerl_keeper:set_clock_tick(Tick),
    Burn = uptimerl_law:call(law_time, lantern_burn, []),
    uptimerl_registry:notify_all_sessions({clock_tick, Tick, uptimerl_law:call(law_time, phase, [Tick]), Burn}),
    lists:foreach(
        fun({MobId, _Pid, _Reg}) -> uptimerl_mob:tick(MobId) end,
        uptimerl_registry:all_mobs()
    ),
    case Tick rem 3 of
        0 ->
            Line = uptimerl_law:call(law_weather, ambient_line, []),
            lists:foreach(
                fun({RoomId, _Pid, _Reg}) -> uptimerl_room:ambient_weather(RoomId, Line) end,
                uptimerl_registry:all_rooms()
            );
        _ ->
            ok
    end,
    case Tick rem 4 of
        0 -> do_replenish();
        _ -> ok
    end,
    case Tick rem 6 of
        0 ->
            case uptimerl_director:next_beat(Tick) of
                {beat, Event} ->
                    _ = fire_world_event(Event),
                    ok;
                none ->
                    ok;
                fallback ->
                    Events = [relay_chime, static_surge, dragon_rumble],
                    Pick = lists:nth(((Tick div 6) rem length(Events)) + 1, Events),
                    _ = fire_world_event(Pick),
                    ok
            end;
        _ ->
            ok
    end,
    State#{tick := Tick}.

fire_world_event(relay_chime) ->
    Msg = <<"The relay chimes. Nobody knows who put it in or how to turn it down. Everyone feels a bit better (+3 vigor).">>,
    ok = uptimerl_registry:broadcast_region(switchyard, Msg),
    ok = uptimerl_registry:notify_all_sessions({region_heal, switchyard, 3}),
    ok = uptimerl_chronicle:record_event(<<"The relay chimed in the Switchyard. Everyone felt a bit better.">>),
    ok;
fire_world_event(static_surge) ->
    Msg = <<"Static jumps the gutter in Clockwork Alley and leaves an ember shard on the cobbles. The Brass Automaton was facing the other way.">>,
    _ = uptimerl_room:add_item(clockwork_alley, ember_shard),
    ok = uptimerl_registry:broadcast_region(foundry, Msg),
    ok = uptimerl_chronicle:record_event(<<"Static left an ember shard in Clockwork Alley. No arrests.">>),
    ok;
fire_world_event(dragon_rumble) ->
    Msg = <<"The floor shakes, and dust comes down. Vaelith has turned over.">>,
    ok = uptimerl_registry:broadcast_region(cinder_vaults, Msg),
    ok = uptimerl_chronicle:record_event(<<"Vaelith turned over. The Cinder Vaults noticed.">>),
    ok;
fire_world_event(_) ->
    {error, unknown_event}.

do_replenish() ->
    lists:foreach(
        fun({RoomId, _Pid, _Reg}) -> uptimerl_room:replenish(RoomId) end,
        uptimerl_registry:all_rooms()
    ).
