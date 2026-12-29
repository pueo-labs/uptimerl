-module(uptimerl_session_sup).

-behaviour(supervisor).

-export([start_link/0, start_session/2, start_session/3, restore_session/5, init/1]).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

-spec start_session(uptimerl_transport:mode(), uptimerl_transport:socket()) -> {ok, pid()} | {error, term()}.
start_session(Mode, Socket) ->
    supervisor:start_child(?MODULE, [Mode, Socket]).

-spec start_session(uptimerl_transport:mode(), uptimerl_transport:socket(), pid()) -> {ok, pid()} | {error, term()}.
start_session(Mode, Socket, LinePid) ->
    supervisor:start_child(?MODULE, [Mode, Socket, LinePid]).

-spec restore_session(
    uptimerl_transport:mode(),
    uptimerl_transport:socket(),
    uptimerl_transport:conn_info(),
    pid(),
    map()
) -> {ok, pid()} | {error, term()}.
restore_session(Mode, Socket, ConnInfo, LinePid, Snapshot) ->
    supervisor:start_child(?MODULE, [Mode, Socket, ConnInfo, LinePid, Snapshot]).

-spec init([]) -> {ok, {supervisor:sup_flags(), [supervisor:child_spec()]}}.
init([]) ->
    SupFlags = #{
        strategy => simple_one_for_one,
        intensity => 20,
        period => 30
    },
    %% Line processes own abnormal session recovery; quit and host kicks exit normal.
    ChildSpec = #{
        id => uptimerl_session,
        start => {uptimerl_session, start_link, []},
        restart => temporary,
        shutdown => 5000,
        type => worker,
        modules => [uptimerl_session]
    },
    {ok, {SupFlags, [ChildSpec]}}.
