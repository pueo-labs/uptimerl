-module(uptimerl_region_sup).

-behaviour(supervisor).

-export([start_link/1, add_room/2, init/1]).

-spec start_link(map()) -> {ok, pid()} | {error, term()}.
start_link(#{id := RegionId} = RegionSpec) ->
    SupName = region_sup_name(RegionId),
    supervisor:start_link({local, SupName}, ?MODULE, RegionSpec).

-spec add_room(atom(), map()) -> {ok, pid()} | {error, term()}.
add_room(RegionId, RoomSpec) ->
    SupName = region_sup_name(RegionId),
    case whereis(SupName) of
        undefined ->
            {error, {unknown_region, RegionId}};
        _Pid ->
            ChildSpec = #{
                id => {room, maps:get(id, RoomSpec)},
                start => {uptimerl_room, start_link, [RoomSpec]},
                restart => permanent,
                shutdown => 5000,
                type => worker,
                modules => [uptimerl_room]
            },
            case supervisor:start_child(SupName, ChildSpec) of
                {ok, ChildPid} -> {ok, ChildPid};
                {error, {already_started, ChildPid}} -> {ok, ChildPid};
                {error, Reason} -> {error, Reason}
            end
    end.

-spec init(map()) -> {ok, {supervisor:sup_flags(), [supervisor:child_spec()]}}.
init(#{id := RegionId, intensity := Intensity, period := Period}) ->
    SupFlags = #{
        strategy => one_for_one,
        intensity => Intensity,
        period => Period
    },
    RoomChildren = [
        #{
            id => {room, maps:get(id, Spec)},
            start => {uptimerl_room, start_link, [Spec]},
            restart => permanent,
            shutdown => 5000,
            type => worker,
            modules => [uptimerl_room]
        }
        || Spec <- uptimerl_world_data:rooms_in_region(RegionId) ++ opened_rooms(RegionId)
    ],
    MobChildren = [
        #{
            id => {mob, maps:get(id, Spec)},
            start => {uptimerl_mob, start_link, [Spec]},
            restart => permanent,
            shutdown => 5000,
            type => worker,
            modules => [uptimerl_mob]
        }
        || Spec <- uptimerl_world_data:mobs_in_region(RegionId)
    ],
    {ok, {SupFlags, RoomChildren ++ MobChildren}}.

%% A room that players opened comes back with its region.
opened_rooms(RegionId) ->
    Open = uptimerl_chronicle:passages(),
    [Spec || #{id := Id, region := R} = Spec <- [uptimerl_world_data:loom_sanctum_spec()], R =:= RegionId, lists:member(Id, Open)].

region_sup_name(RegionId) ->
    list_to_atom("uptimerl_region_sup_" ++ atom_to_list(RegionId)).
