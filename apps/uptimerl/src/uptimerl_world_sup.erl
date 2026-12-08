-module(uptimerl_world_sup).

-behaviour(supervisor).

-export([start_link/0, init/1]).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

-spec init([]) -> {ok, {supervisor:sup_flags(), [supervisor:child_spec()]}}.
init([]) ->
    SupFlags = #{
        strategy => one_for_one,
        intensity => 5,
        period => 60
    },
    Children = [
        #{
            id => {region, maps:get(id, RegSpec)},
            start => {uptimerl_region_sup, start_link, [RegSpec]},
            restart => permanent,
            shutdown => infinity,
            type => supervisor,
            modules => [uptimerl_region_sup]
        }
        || RegSpec <- uptimerl_world_data:regions()
    ],
    {ok, {SupFlags, Children}}.
