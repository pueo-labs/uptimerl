-module(uptimerl_line).

%% Small per-connection process owning the transport socket.
%% Keeps the connection open across abnormal uptimerl_session crashes (and
%% uptimerl_session_sup restarts) by rebuilding the session from its latest
%% non-chat snapshot. Normal exits (quit, host kick, timeout, disconnect) close
%% the socket and end this process normally so choice stays final.

-behaviour(gen_server).

-export([
    start_link/2,
    activate/1,
    session_pid/1,
    send/2,
    ready/1,
    sync/2
]).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3, format_status/1]).

-define(MAX_SESSION_RESTARTS, 5).
-define(RESTART_WINDOW_MS, 30000).
-define(REBUILD_RETRIES, 20).
-define(REBUILD_RETRY_MS, 50).

-spec start_link(uptimerl_transport:mode(), uptimerl_transport:socket()) ->
    {ok, pid()} | {error, term()}.
start_link(Transport, Socket) ->
    gen_server:start_link(?MODULE, {Transport, Socket}, []).

-spec activate(pid()) -> ok.
activate(LinePid) when is_pid(LinePid) ->
    gen_server:cast(LinePid, activate).

-spec session_pid(pid()) -> pid() | undefined.
session_pid(LinePid) when is_pid(LinePid) ->
    gen_server:call(LinePid, session_pid).

-spec send(pid(), iodata()) -> ok | {error, term()}.
send(LinePid, Data) when is_pid(LinePid) ->
    try gen_server:call(LinePid, {send, Data}, 5000)
    catch exit:_ -> {error, closed}
    end.

-spec ready(pid()) -> ok.
ready(LinePid) when is_pid(LinePid) ->
    gen_server:cast(LinePid, ready).

-spec sync(pid(), map()) -> ok.
sync(LinePid, Snapshot) when is_pid(LinePid), is_map(Snapshot) ->
    gen_server:cast(LinePid, {sync, Snapshot}).

init({Transport, RawSock}) ->
    _ = process_flag(trap_exit, true),
    case uptimerl_session_sup:start_session(Transport, RawSock, self()) of
        {ok, SessionPid} ->
            Mon = erlang:monitor(process, SessionPid),
            {ok, #{
                transport => Transport,
                socket => RawSock,
                handshaked => false,
                conn_info => undefined,
                terminal => undefined,
                session => SessionPid,
                session_mon => Mon,
                snapshot => undefined,
                restart_times => [],
                restart_count => 0
            }};
        {error, Reason} ->
            {stop, Reason}
    end.

format_status(Status) ->
    maps:map(
        fun
            (state, #{} = S) -> maps:with([transport, handshaked, restart_count], S);
            (message, _) -> redacted;
            (log, _) -> [];
            (_, V) -> V
        end,
        Status
    ).

handle_call(session_pid, _From, #{session := SessionPid} = State) ->
    {reply, SessionPid, State};
handle_call({send, Data}, _From, #{transport := Transport, socket := Socket, handshaked := true} = State) ->
    case uptimerl_transport:send(Transport, Socket, Data) of
        ok ->
            {reply, ok, State};
        {error, _} = Err ->
            {stop, normal, Err, State}
    end;
handle_call({send, _Data}, _From, State) ->
    {reply, {error, not_ready}, State};
handle_call(_Req, _From, State) ->
    {reply, ok, State}.

handle_cast(activate, #{transport := Transport, socket := RawSock, session := SessionPid} = State)
  when is_pid(SessionPid) ->
    case uptimerl_transport:handshake(Transport, RawSock) of
        {ok, Socket} ->
            ConnInfo = uptimerl_transport:connection_info(Transport, Socket),
            State1 = State#{socket := Socket, handshaked := true, conn_info := ConnInfo},
            case uptimerl_transport:setopts(Transport, Socket, [binary, {packet, raw}, {active, once}]) of
                ok ->
                    ok = uptimerl_session:attached(SessionPid, Socket, ConnInfo),
                    {noreply, State1};
                {error, _} ->
                    notify_session_closed(SessionPid),
                    {stop, normal, State1}
            end;
        {error, _} ->
            notify_session_closed(SessionPid),
            {stop, normal, State}
    end;
handle_cast(activate, State) ->
    {stop, normal, State};

handle_cast(ready, #{transport := Transport, socket := Socket, handshaked := true} = State) ->
    case uptimerl_transport:setopts(Transport, Socket, [{active, once}]) of
        ok -> {noreply, State};
        {error, _} -> {stop, normal, State}
    end;
handle_cast(ready, State) ->
    {noreply, State};

handle_cast({sync, Snapshot}, State) ->
    {noreply, State#{snapshot := Snapshot}};

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info({tcp, Socket, Data}, #{transport := tcp, socket := Socket, session := SessionPid} = State)
  when is_pid(SessionPid) ->
    SessionPid ! {line_data, Data},
    {noreply, State};
handle_info({ssl, Socket, Data}, #{socket := Socket, session := SessionPid} = State)
  when is_pid(SessionPid) ->
    SessionPid ! {line_data, Data},
    {noreply, State};
handle_info({ssh, Socket, Data}, #{socket := Socket, session := SessionPid} = State)
  when is_pid(SessionPid) ->
    SessionPid ! {line_data, Data},
    {noreply, State};
handle_info({ssh_terminal, Socket, What}, #{socket := Socket, session := SessionPid} = State) ->
    Merged =
        case maps:get(terminal, State, undefined) of
            undefined -> What;
            Prev -> maps:merge(Prev, What)
        end,
    _ = case is_pid(SessionPid) of
        true -> SessionPid ! {line_terminal, What};
        false -> ok
    end,
    {noreply, State#{terminal => Merged}};
handle_info({{ssh_closed, Socket}, _, _, _, _}, #{socket := Socket, session := SessionPid} = State) ->
    notify_session_closed(SessionPid),
    {stop, normal, State};

handle_info({tcp_closed, Socket}, #{socket := Socket, session := SessionPid} = State) ->
    notify_session_closed(SessionPid),
    {stop, normal, State};
handle_info({ssl_closed, Socket}, #{socket := Socket, session := SessionPid} = State) ->
    notify_session_closed(SessionPid),
    {stop, normal, State};
handle_info({tcp_error, Socket, _Reason}, #{socket := Socket, session := SessionPid} = State) ->
    notify_session_closed(SessionPid),
    {stop, normal, State};
handle_info({ssl_error, Socket, _Reason}, #{socket := Socket, session := SessionPid} = State) ->
    notify_session_closed(SessionPid),
    {stop, normal, State};

handle_info({'DOWN', Mon, process, SessionPid, Reason}, #{session_mon := Mon, session := SessionPid} = State) ->
    case should_recover(Reason, State) of
        {yes, Now, Recent} ->
            recover_session(Now, Recent, State#{session := undefined, session_mon := undefined});
        no ->
            {stop, normal, State#{session := undefined, session_mon := undefined}}
    end;

handle_info({retry_recover, Left}, #{session := undefined} = State) ->
    try_restore(Left, State);

handle_info(make_room, #{session := SessionPid} = State) when is_pid(SessionPid) ->
    SessionPid ! make_room,
    {noreply, State};

handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, #{transport := Transport, socket := Socket, handshaked := Handshaked}) ->
    case Handshaked of
        true -> ok = uptimerl_transport:close(Transport, Socket);
        false -> ok = uptimerl_transport:discard(Transport, Socket)
    end,
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

notify_session_closed(SessionPid) when is_pid(SessionPid) ->
    SessionPid ! line_closed,
    ok;
notify_session_closed(_) ->
    ok.

should_recover(normal, _State) ->
    no;
should_recover(shutdown, _State) ->
    no;
should_recover({shutdown, _}, _State) ->
    no;
should_recover(_Reason, #{handshaked := true, snapshot := #{phase := playing}, restart_times := Times}) ->
    Now = erlang:monotonic_time(millisecond),
    Recent = [T || T <- Times, Now - T =< ?RESTART_WINDOW_MS],
    case length(Recent) < ?MAX_SESSION_RESTARTS of
        true -> {yes, Now, [Now | Recent]};
        false -> no
    end;
should_recover(_Reason, _State) ->
    no.

recover_session(Now, Recent, #{restart_count := Count} = State) ->
    _ = Now,
    NextCount = Count + 1,
    try_restore(?REBUILD_RETRIES, State#{restart_times := Recent, restart_count := NextCount}).

try_restore(0, #{transport := Transport, socket := Socket} = State) ->
    _ = uptimerl_transport:send(Transport, Socket,
        "\r\nThe Loom could not rebuild your session right now. Disconnecting.\r\n"),
    {stop, normal, State};
try_restore(Left, #{
    transport := Transport,
    socket := Socket,
    conn_info := ConnInfo,
    snapshot := Snapshot,
    restart_count := Count
} = State) ->
    case start_restored_session(Transport, Socket, ConnInfo, Snapshot, Count) of
        {ok, NewPid} ->
            Mon = erlang:monitor(process, NewPid),
            _ = case {Transport, maps:get(terminal, State, undefined)} of
                {ssh, #{} = Terminal} -> NewPid ! {line_terminal, Terminal};
                _ -> ok
            end,
            _ = uptimerl_transport:setopts(Transport, Socket, [{active, once}]),
            {noreply, State#{session := NewPid, session_mon := Mon}};
        retry ->
            _ = erlang:send_after(?REBUILD_RETRY_MS, self(), {retry_recover, Left - 1}),
            {noreply, State}
    end.

start_restored_session(Transport, Socket, ConnInfo, Snapshot, Count) ->
    try uptimerl_session_sup:restore_session(Transport, Socket, ConnInfo, self(), Snapshot#{session_restarts => Count}) of
        {ok, NewPid} -> {ok, NewPid};
        {error, _} -> retry
    catch
        exit:{noproc, _} -> retry;
        exit:{shutdown, _} -> retry;
        exit:_ -> retry
    end.
