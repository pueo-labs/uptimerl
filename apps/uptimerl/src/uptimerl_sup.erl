-module(uptimerl_sup).

-behaviour(supervisor).

-export([start_link/0, init/1]).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

-spec init([]) -> {ok, {supervisor:sup_flags(), [supervisor:child_spec()]}}.
init([]) ->
    SupFlags = #{
        strategy => rest_for_one,
        intensity => 5,
        period => 30
    },
    Children = [
        worker(uptimerl_store),
        worker(uptimerl_chronicle),
        worker(uptimerl_registry),
        #{
            id => uptimerl_world_sup,
            start => {uptimerl_world_sup, start_link, []},
            restart => permanent,
            shutdown => infinity,
            type => supervisor,
            modules => [uptimerl_world_sup]
        },
        %% Not a process: puts remembered laws and passages back, then steps aside.
        worker(uptimerl_memory),
        worker(uptimerl_clock),
        #{
            id => uptimerl_session_sup,
            start => {uptimerl_session_sup, start_link, []},
            restart => permanent,
            shutdown => infinity,
            type => supervisor,
            modules => [uptimerl_session_sup]
        },
        %% After the sessions, so losing it withdraws invitations but removes nobody.
        worker(uptimerl_gate),
        worker(uptimerl_listener),
        worker(uptimerl_traces),
        worker(uptimerl_vote),
        %% Last, so an interrupted law upgrade restarts only the law manager and
        %% never the sessions, rooms or listener started before it.
        worker(uptimerl_law_mgr)
    ],
    {ok, {SupFlags, Children}}.

worker(Mod) ->
    #{
        id => Mod,
        start => {Mod, start_link, []},
        restart => permanent,
        shutdown => 5000,
        type => worker,
        modules => [Mod]
    }.
