-module(uptimerl_listener).

-behaviour(gen_server).

-export([start_link/0, listen_addr/0, transport_mode/0, profile/0]).
-export([accept_loop/2]).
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

-spec profile() -> uptimerl_config:profile().
profile() ->
    gen_server:call(?MODULE, profile).

init([]) ->
    %% The profile check allows only loopback, default {127,0,0,1}, unless the
    %% operator chose the remote profile.
    case uptimerl_config:load() of
        {ok, #{transport := Mode, profile := Profile} = Config} ->
            case uptimerl_transport:listen(Mode, Config) of
                {ok, ListenSock} ->
                    {ok, BoundAddr} = uptimerl_transport:sockname(Mode, ListenSock),
                    {ok, #{
                        mode => Mode,
                        profile => Profile,
                        socket => ListenSock,
                        addr => BoundAddr,
                        acceptor => start_acceptor(Mode, ListenSock)
                    }};
                {error, Reason} ->
                    {stop, Reason}
            end;
        {error, Msg} ->
            {stop, {setup, Msg}}
    end.

start_acceptor(Mode, ListenSock) ->
    spawn_link(?MODULE, accept_loop, [Mode, ListenSock]).

handle_call(listen_addr, _From, #{addr := Addr} = State) ->
    {reply, {ok, Addr}, State};
handle_call(transport_mode, _From, #{mode := Mode} = State) ->
    {reply, Mode, State};
handle_call(profile, _From, State) ->
    {reply, maps:get(profile, State, retro), State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, #{mode := Mode, socket := ListenSock}) ->
    ok = uptimerl_transport:close(Mode, ListenSock),
    ok.

%% The 0.4 acceptor loops inside its own version of this module and would block
%% the next upgrade, so hand the listening socket to a new one. Sessions are
%% separate processes and are not touched.
code_change(_OldVsn, #{mode := Mode, socket := ListenSock, acceptor := Old} = State, _Extra) ->
    true = unlink(Old),
    exit(Old, shutdown),
    {ok, State#{acceptor := start_acceptor(Mode, ListenSock)}}.

%% Returns to this module by a fully qualified call at least once a second, so
%% it always moves to new code and never lingers in the old version.
-spec accept_loop(uptimerl_transport:mode(), uptimerl_transport:socket()) -> ok.
accept_loop(Mode, ListenSock) ->
    case uptimerl_transport:accept(Mode, ListenSock, 1000) of
        {ok, ClientSock} ->
            MaxSessions = application:get_env(uptimerl, max_sessions, 128),
            Current = length(supervisor:which_children(uptimerl_session_sup)),
            case Current >= MaxSessions of
                true ->
                    reject_full(Mode, ClientSock);
                false ->
                    start_accepted_session(Mode, ClientSock)
            end,
            ?MODULE:accept_loop(Mode, ListenSock);
        {error, closed} ->
            ok;
        {error, timeout} ->
            ?MODULE:accept_loop(Mode, ListenSock);
        {error, _Reason} ->
            %% Usually out of file descriptors. Do not spin while it lasts.
            timer:sleep(200),
            ?MODULE:accept_loop(Mode, ListenSock)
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
