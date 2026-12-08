-module(uptimerl_clock).

-behaviour(gen_server).

-export([start_link/0, tick_now/0, current_phase/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec tick_now() -> ok.
tick_now() ->
    gen_server:call(?MODULE, tick_now).

-spec current_phase() -> atom().
current_phase() ->
    gen_server:call(?MODULE, current_phase).

init([]) ->
    TickMs = application:get_env(uptimerl, tick_ms, 15000),
    TimerRef = schedule(TickMs),
    {ok, #{tick => 0, tick_ms => TickMs, timer => TimerRef}}.

handle_call(tick_now, _From, State) ->
    NewState = do_tick(State),
    {reply, ok, NewState};
handle_call(current_phase, _From, #{tick := Tick} = State) ->
    {reply, law_time:phase(Tick), State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(world_tick, #{tick_ms := TickMs} = State) ->
    NewState = do_tick(State),
    TimerRef = schedule(TickMs),
    {noreply, NewState#{timer := TimerRef}};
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
    Burn = law_time:lantern_burn(),
    uptimerl_registry:notify_all_sessions({clock_tick, Tick, law_time:phase(Tick), Burn}),
    lists:foreach(
        fun({MobId, _Pid, _Reg}) -> uptimerl_mob:tick(MobId) end,
        uptimerl_registry:all_mobs()
    ),
    case Tick rem 3 of
        0 ->
            Line = law_weather:ambient_line(),
            lists:foreach(
                fun({RoomId, _Pid, _Reg}) -> uptimerl_room:ambient_weather(RoomId, Line) end,
                uptimerl_registry:all_rooms()
            );
        _ ->
            ok
    end,
    State#{tick := Tick}.
