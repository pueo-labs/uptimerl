-module(uptimerl_listener).

-behaviour(gen_server).

-include("uptimerl.hrl").

-export([start_link/0, listen_addr/0, transport_mode/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec listen_addr() -> {ok, {inet:ip_address(), inet:port_number()}} | {error, term()}.
listen_addr() ->
    gen_server:call(?MODULE, listen_addr).

-spec transport_mode() -> uptimerl_transport:mode().
transport_mode() ->
    gen_server:call(?MODULE, transport_mode).

init([]) ->
    %% Default bind is strictly loopback {127,0,0,1}. Non-loopback is opt-in only.
    Ip = application:get_env(uptimerl, listen_ip, {127, 0, 0, 1}),
    Port = application:get_env(uptimerl, listen_port, ?DEFAULT_LISTEN_PORT),
    Mode = uptimerl_transport:mode(),
    case uptimerl_transport:listen(Mode, Ip, Port) of
        {ok, ListenSock} ->
            {ok, BoundAddr} = uptimerl_transport:sockname(Mode, ListenSock),
            Acceptor = spawn_link(fun() -> accept_loop(Mode, ListenSock) end),
            {ok, #{mode => Mode, socket => ListenSock, addr => BoundAddr, acceptor => Acceptor}};
        {error, Reason} ->
            {stop, Reason}
    end.

handle_call(listen_addr, _From, #{addr := Addr} = State) ->
    {reply, {ok, Addr}, State};
handle_call(transport_mode, _From, #{mode := Mode} = State) ->
    {reply, Mode, State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, #{mode := Mode, socket := ListenSock}) ->
    ok = uptimerl_transport:close(Mode, ListenSock),
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

accept_loop(Mode, ListenSock) ->
    case uptimerl_transport:accept(Mode, ListenSock) of
        {ok, ClientSock} ->
            MaxSessions = application:get_env(uptimerl, max_sessions, 128),
            Current = length(supervisor:which_children(uptimerl_session_sup)),
            case Current >= MaxSessions of
                true ->
                    reject_full(Mode, ClientSock);
                false ->
                    start_accepted_session(Mode, ClientSock)
            end,
            accept_loop(Mode, ListenSock);
        {error, closed} ->
            ok;
        {error, _Reason} ->
            accept_loop(Mode, ListenSock)
    end.

reject_full(tcp, ClientSock) ->
    _ = gen_tcp:send(ClientSock, <<"Server full. Try again later.\r\n">>),
    _ = gen_tcp:close(ClientSock),
    ok;
reject_full(Mode, ClientSock) ->
    ok = uptimerl_transport:close(Mode, ClientSock).

start_accepted_session(Mode, ClientSock) ->
    case uptimerl_session_sup:start_session(Mode, ClientSock) of
        {ok, Pid} ->
            case uptimerl_transport:controlling_process(Mode, ClientSock, Pid) of
                ok ->
                    ok = uptimerl_session:activate(Pid);
                {error, _} ->
                    ok = uptimerl_transport:close(Mode, ClientSock),
                    ok = uptimerl_session:activate(Pid)
            end;
        {error, _} ->
            ok = uptimerl_transport:close(Mode, ClientSock)
    end.
