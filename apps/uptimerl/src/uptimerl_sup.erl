-module(uptimerl_sup).

-behaviour(supervisor).

-export([start_link/0, init/1]).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

-spec init([]) -> {ok, {supervisor:sup_flags(), [supervisor:child_spec()]}}.
init([]) ->
    %% one_for_one isolates core-service crashes from live sessions and rooms;
    %% per-service restart budgets are enforced by uptimerl_keeper so a single
    %% failing service stops alone without taking down the application.
    SupFlags = #{
        strategy => one_for_one,
        intensity => 60,
        period => 30
    },
    Children = [
        uptimerl_keeper:child_spec(),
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
        uptimerl_resume:child_spec(),
        uptimerl_line_sup:child_spec(),
        #{
            id => uptimerl_session_sup,
            start => {uptimerl_session_sup, start_link, []},
            restart => permanent,
            shutdown => infinity,
            type => supervisor,
            modules => [uptimerl_session_sup]
        },
        worker(uptimerl_gate),
        worker(uptimerl_listener),
        worker(uptimerl_traces),
        worker(uptimerl_vote),
        worker(uptimerl_law_mgr),
        uptimerl_director:child_spec()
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
