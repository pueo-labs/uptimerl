-module(uptimerl).

-export([
    status/0,
    listen_addr/0,
    laws/0,
    upgrade_law/1,
    shift_law/2,
    poke_crash/1
]).

-spec status() -> map().
status() ->
    Stats = uptimerl_chronicle:stats(),
    {ok, Addr} = uptimerl_listener:listen_addr(),
    Stats#{
        listen_addr => Addr,
        laws => uptimerl_law_mgr:list_laws(),
        players => [maps:get(name, P) || P <- uptimerl_registry:who()]
    }.

-spec listen_addr() -> {ok, {inet:ip_address(), inet:port_number()}} | {error, term()}.
listen_addr() ->
    uptimerl_listener:listen_addr().

-spec laws() -> [map()].
laws() ->
    uptimerl_law_mgr:list_laws().

-spec upgrade_law(atom()) -> {ok, map()} | {error, term()}.
upgrade_law(Mod) ->
    uptimerl_law_mgr:upgrade_law(Mod).

-spec shift_law(atom(), atom()) -> {ok, map()} | {error, term()}.
shift_law(Mod, Preset) ->
    uptimerl_law_mgr:shift_law(Mod, Preset).

-spec poke_crash(atom()) -> ok | {error, term()}.
poke_crash(MobId) ->
    uptimerl_mob:poke_crash(MobId).
