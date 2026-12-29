-module(uptimerl).

-export([
    status/0,
    beam_stats/0,
    listen_addr/0,
    transport_mode/0,
    reload_identity/0,
    invite/3,
    upgrade_release/1,
    upgrade_release/2,
    laws/0,
    upgrade_law/1,
    shift_law/2,
    votes/1,
    poke_crash/1,
    add_room/1,
    link_rooms/3,
    open_loom_sanctum/0,
    trigger_event/1,
    inspect_world/0
]).

-spec status() -> map().
status() ->
    Stats = uptimerl_chronicle:stats(),
    {ok, Addr} = uptimerl_listener:listen_addr(),
    Stats#{
        listen_addr => Addr,
        profile => uptimerl_listener:profile(),
        transport => uptimerl_listener:transport_mode(),
        laws => uptimerl_law_mgr:list_laws(),
        players => [maps:get(name, P) || P <- uptimerl_registry:who()]
    }.

-spec beam_stats() -> map().
beam_stats() ->
    Mem = erlang:memory(),
    {TotalReds, _} = erlang:statistics(reductions),
    {NumGCs, WordsReclaimed, _} = erlang:statistics(garbage_collection),
    #{
        otp_release => list_to_binary(erlang:system_info(otp_release)),
        erts_version => list_to_binary(erlang:system_info(version)),
        schedulers => erlang:system_info(schedulers_online),
        process_count => erlang:system_info(process_count),
        process_limit => erlang:system_info(process_limit),
        mem_total_kb => proplists:get_value(total, Mem, 0) div 1024,
        mem_processes_kb => proplists:get_value(processes, Mem, 0) div 1024,
        mem_ets_kb => proplists:get_value(ets, Mem, 0) div 1024,
        mem_code_kb => proplists:get_value(code, Mem, 0) div 1024,
        mem_binary_kb => proplists:get_value(binary, Mem, 0) div 1024,
        reductions => TotalReds,
        gc_count => NumGCs,
        gc_words_reclaimed => WordsReclaimed
    }.

-spec listen_addr() -> {ok, {inet:ip_address(), inet:port_number()}} | {error, term()}.
listen_addr() ->
    uptimerl_listener:listen_addr().

-spec transport_mode() -> uptimerl_transport:mode().
transport_mode() ->
    uptimerl_listener:transport_mode().

%% After replacing the certificate files, new connections use them at once.
%% Connected players are not affected.
-spec reload_identity() -> ok.
reload_identity() ->
    ssl:clear_pem_cache().

%% For the operator's console. Hosts can do the same inside the world.
-spec invite(guest | host, Seats :: pos_integer(), Hours :: pos_integer()) -> {ok, map()} | {error, term()}.
invite(Role, Seats, Hours) ->
    uptimerl_gate:invite(Role, Seats, Hours).

%% Moves this running installation to another release, or refuses unchanged.
-spec upgrade_release(string()) -> {ok, map()} | {error, uptimerl_upgrade:refusal()}.
upgrade_release(Vsn) ->
    uptimerl_upgrade:install(Vsn).

%% Moves to a release already unpacked by the operator in a read-only directory.
-spec upgrade_release(string(), file:filename()) -> {ok, map()} | {error, uptimerl_upgrade:refusal()}.
upgrade_release(Vsn, Dir) ->
    uptimerl_upgrade:install(Vsn, Dir).

-spec laws() -> [map()].
laws() ->
    uptimerl_law_mgr:list_laws().

-spec upgrade_law(atom()) -> {ok, map()} | {error, term()}.
upgrade_law(Mod) ->
    uptimerl_law_mgr:upgrade_law(Mod).

-spec shift_law(atom(), atom()) -> {ok, map()} | {error, term()}.
shift_law(Mod, Preset) ->
    uptimerl_law_mgr:shift_law(Mod, Preset).

%% Lets players vote on laws in the Law Hall, or stops that at once, including a
%% vote that is open. This holds until the world stops, also
%% through a live upgrade. The setting `law_votes` decides it when it starts.
-spec votes(boolean()) -> ok.
votes(Allowed) when is_boolean(Allowed) ->
    persistent_term:put({uptimerl, law_votes}, Allowed).

-spec poke_crash(atom()) -> ok | {error, term()}.
poke_crash(director) ->
    uptimerl_director:poke_crash();
poke_crash(MobId) ->
    uptimerl_mob:poke_crash(MobId).

-spec add_room(map()) -> {ok, pid()} | {error, term()}.
add_room(#{id := Id, region := Region} = Spec) ->
    case uptimerl_region_sup:add_room(Region, Spec) of
        {ok, Pid} ->
            ok = uptimerl_chronicle:record_event(iolist_to_binary(io_lib:format(
                "New room ~p spawned live under region ~p.", [Id, Region]))),
            {ok, Pid};
        Error ->
            Error
    end.

-spec link_rooms(atom(), north | south | east | west | up | down, atom()) -> ok | {error, term()}.
link_rooms(RoomA, Dir, RoomB) ->
    Rev = reverse_dir(Dir),
    case uptimerl_room:add_exit(RoomA, Dir, RoomB) of
        ok ->
            uptimerl_room:add_exit(RoomB, Rev, RoomA);
        Error ->
            Error
    end.

%% The hidden room behind the Whispering Valve. Once open it stays open, also
%% after a restart when the world is being saved.
-spec open_loom_sanctum() -> ok | {error, term()}.
open_loom_sanctum() ->
    Spec = uptimerl_world_data:loom_sanctum_spec(),
    maybe
        {ok, _Pid} ?= add_room(Spec),
        ok ?= link_rooms(sunken_cistern, north, loom_sanctum),
        uptimerl_chronicle:passage_opened(loom_sanctum)
    end.

-spec trigger_event(relay_chime | static_surge | dragon_rumble) -> ok | {error, unknown_event}.
trigger_event(Event) ->
    uptimerl_clock:trigger_event(Event).

-spec inspect_world() -> map().
inspect_world() ->
    #{
        status => status(),
        beam => beam_stats(),
        room_count => length(uptimerl_registry:all_rooms()),
        mob_count => length(uptimerl_registry:all_mobs()),
        sessions => uptimerl_registry:who()
    }.

reverse_dir(north) -> south;
reverse_dir(south) -> north;
reverse_dir(east) -> west;
reverse_dir(west) -> east;
reverse_dir(up) -> down;
reverse_dir(down) -> up.
