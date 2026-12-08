-module(uptimerl_session_sup).

-behaviour(supervisor).

-export([start_link/0, start_session/1, init/1]).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

-spec start_session(gen_tcp:socket()) -> {ok, pid()} | {error, term()}.
start_session(Socket) ->
    supervisor:start_child(?MODULE, [Socket]).

-spec init([]) -> {ok, {supervisor:sup_flags(), [supervisor:child_spec()]}}.
init([]) ->
    SupFlags = #{
        strategy => simple_one_for_one,
        intensity => 10,
        period => 30
    },
    %% Sessions MUST be transient: 'quit' exits normal and is never restarted.
    ChildSpec = #{
        id => uptimerl_session,
        start => {uptimerl_session, start_link, []},
        restart => transient,
        shutdown => 5000,
        type => worker,
        modules => [uptimerl_session]
    },
    {ok, {SupFlags, [ChildSpec]}}.
