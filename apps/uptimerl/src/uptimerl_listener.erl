-module(uptimerl_listener).

-behaviour(gen_server).

-export([start_link/0, listen_addr/0, transport_mode/0, profile/0]).
-export([accept_loop/3]).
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
    %% operator chose the remote profile, or an address for the ssh profile.
    case uptimerl_config:load() of
        {ok, #{transport := Mode, profile := Profile} = Config} ->
            case uptimerl_transport:listen(Mode, Config) of
                {ok, ListenSock} ->
                    ok = announce(Mode),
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

%% Players compare this with what their client shows on the first visit.
announce(ssh) ->
    logger:notice("SSH host key fingerprint, for your invitations: ~ts", [uptimerl_ssh:fingerprint()]);
announce(_) ->
    ok.

start_acceptor(Mode, ListenSock) ->
    spawn_link(?MODULE, accept_loop, [Mode, ListenSock, #{}]).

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
%% Origins maps each session this loop started to where it came from.
-spec accept_loop(uptimerl_transport:mode(), uptimerl_transport:socket(), #{pid() => term()}) -> ok.
accept_loop(Mode, ListenSock, Origins) ->
    case uptimerl_transport:accept(Mode, ListenSock, 1000) of
        {ok, ClientSock} ->
            Live = maps:filter(fun(Pid, _) -> is_process_alive(Pid) end, Origins),
            ?MODULE:accept_loop(Mode, ListenSock, admit(Mode, ClientSock, Live));
        {error, closed} ->
            ok;
        {error, timeout} ->
            ?MODULE:accept_loop(Mode, ListenSock, Origins);
        {error, _Reason} ->
            %% Usually out of file descriptors. Do not spin while it lasts.
            timer:sleep(200),
            ?MODULE:accept_loop(Mode, ListenSock, Origins)
    end.

admit(Mode, ClientSock, Origins) ->
    #{per_address := PerAddress} = uptimerl_config:limits(),
    MaxSessions = application:get_env(uptimerl, max_sessions, 128),
    Origin = uptimerl_transport:origin(Mode, ClientSock),
    From = fun(Pid) -> maps:get(Pid, Origins, unknown) end,
    FromHere = length([Pid || {Pid, O} <- maps:to_list(Origins), O =:= Origin]),
    Lines = [Pid || {_, Pid, _, _} <- supervisor:which_children(uptimerl_line_sup), is_pid(Pid)],
    Who = uptimerl_registry:who(),
    PlayingLines = [L || #{line := L} <- Who, is_pid(L)],
    PlayingSessions = [P || #{pid := P} <- Who],
    Outside = [L || L <- Lines, not lists:member(L, PlayingLines), not lists:member(L, PlayingSessions)],
    Doorway = maps:with(Outside, doorway()),
    Leaving = [Pid || {Pid, leaving} <- maps:to_list(Doorway)],
    Waiting = [{From(Pid), maps:get(Pid, Doorway, 0), Pid} || Pid <- Outside -- Leaving],
    %% An ssh connection has no line before its shell opens, but it takes a place.
    Current = max(map_size(Origins), length(Lines)),
    Full = Current - length(Leaving) >= MaxSessions,
    Choice =
        case FromHere >= PerAddress orelse Current >= 2 * MaxSessions of
            true -> none;
            false when Full -> least_welcome(Origin, Waiting);
            false -> nobody
        end,
    case Choice of
        none ->
            ok = reject_full(Mode, ClientSock),
            Origins;
        nobody ->
            seat(Mode, ClientSock, Origin, Origins, Doorway);
        Pid ->
            Pid ! make_room,
            seat(Mode, ClientSock, Origin, Origins, Doorway#{Pid => leaving})
    end.

%% When each connection outside the game arrived, or that it was asked to leave.
%% Kept beside the loop's argument, which 0.6.0 also reads after a downgrade.
doorway() ->
    case get(doorway) of
        undefined -> #{};
        Known -> Known
    end.

%% Connections that have not started to play hold a place only until someone
%% needs it. The address with the most of them gives up its oldest. Unless that
%% is a crowd, the oldest first gets a few seconds to come in, so that whoever
%% knocks fastest does not win.
least_welcome(_Origin, []) ->
    none;
least_welcome(Origin, Waiting) ->
    Groups = maps:groups_from_list(fun({From, _, _}) -> From end, Waiting),
    Most = lists:max([length(G) || G <- maps:values(Groups)]),
    {Since, Pid} = lists:min([{At, P} || G <- maps:values(Groups), length(G) =:= Most, {_, At, P} <- G]),
    Crowd = Most >= length(maps:get(Origin, Groups, [])) + 2,
    Patience = application:get_env(uptimerl, doorway_ms, 5000),
    case Crowd orelse Since =:= 0 orelse now_ms() - Since >= Patience of
        true -> Pid;
        false -> none
    end.

seat(Mode, ClientSock, Origin, Origins, Doorway) ->
    case start_accepted_session(Mode, ClientSock) of
        {ok, Pid} ->
            _ = put(doorway, Doorway#{Pid => now_ms()}),
            Origins#{Pid => Origin};
        error ->
            _ = put(doorway, Doorway),
            Origins
    end.

now_ms() ->
    erlang:monotonic_time(millisecond).

reject_full(tcp, ClientSock) ->
    _ = gen_tcp:send(ClientSock, <<"Server full. Try again later.\r\n">>),
    _ = gen_tcp:close(ClientSock),
    ok;
reject_full(Mode, ClientSock) ->
    uptimerl_transport:discard(Mode, ClientSock).

start_accepted_session(ssh, ClientSock) ->
    uptimerl_ssh:admit(ClientSock);
start_accepted_session(Mode, ClientSock) ->
    case uptimerl_line_sup:start_line(Mode, ClientSock) of
        {ok, LinePid} ->
            case uptimerl_transport:controlling_process(Mode, ClientSock, LinePid) of
                ok ->
                    ok = uptimerl_line:activate(LinePid),
                    {ok, LinePid};
                {error, _} ->
                    _ = uptimerl_transport:discard(Mode, ClientSock),
                    exit(LinePid, shutdown),
                    error
            end;
        {error, _} ->
            ok = uptimerl_transport:discard(Mode, ClientSock),
            error
    end.
