-module(uptimerl_listener).

-behaviour(gen_server).

-include("uptimerl.hrl").

-export([start_link/0, listen_addr/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec listen_addr() -> {ok, {inet:ip_address(), inet:port_number()}} | {error, term()}.
listen_addr() ->
    gen_server:call(?MODULE, listen_addr).

init([]) ->
    %% Default bind is strictly loopback {127,0,0,1}. Non-loopback is opt-in only.
    Ip = application:get_env(uptimerl, listen_ip, {127, 0, 0, 1}),
    Port = application:get_env(uptimerl, listen_port, ?DEFAULT_LISTEN_PORT),
    Opts = [
        binary,
        {ip, Ip},
        {packet, raw},
        {active, false},
        {reuseaddr, true},
        {nodelay, true}
    ],
    case gen_tcp:listen(Port, Opts) of
        {ok, ListenSock} ->
            {ok, BoundAddr} = inet:sockname(ListenSock),
            Acceptor = spawn_link(fun() -> accept_loop(ListenSock) end),
            {ok, #{socket => ListenSock, addr => BoundAddr, acceptor => Acceptor}};
        {error, Reason} ->
            {stop, Reason}
    end.

handle_call(listen_addr, _From, #{addr := Addr} = State) ->
    {reply, {ok, Addr}, State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, #{socket := ListenSock}) ->
    _ = gen_tcp:close(ListenSock),
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

accept_loop(ListenSock) ->
    case gen_tcp:accept(ListenSock) of
        {ok, ClientSock} ->
            MaxSessions = application:get_env(uptimerl, max_sessions, 128),
            Current = length(supervisor:which_children(uptimerl_session_sup)),
            case Current >= MaxSessions of
                true ->
                    _ = gen_tcp:send(ClientSock, <<"Server full. Try again later.\r\n">>),
                    _ = gen_tcp:close(ClientSock);
                false ->
                    start_accepted_session(ClientSock)
            end,
            accept_loop(ListenSock);
        {error, closed} ->
            ok;
        {error, _Reason} ->
            accept_loop(ListenSock)
    end.

start_accepted_session(ClientSock) ->
    case uptimerl_session_sup:start_session(ClientSock) of
        {ok, Pid} ->
            case gen_tcp:controlling_process(ClientSock, Pid) of
                ok ->
                    ok = uptimerl_session:activate(Pid);
                {error, _} ->
                    _ = gen_tcp:close(ClientSock),
                    ok = uptimerl_session:activate(Pid)
            end;
        {error, _} ->
            _ = gen_tcp:close(ClientSock)
    end.
