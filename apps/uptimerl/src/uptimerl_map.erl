-module(uptimerl_map).

-export([render_region_map/3]).

-spec render_region_map(atom(), atom(), uptimerl_render:opts()) -> iodata().
render_region_map(CurrentRoom, Region, #{theme := Theme, width := Width}) ->
    Rooms = [
        begin
            {ok, Meta} = uptimerl_room:info(Id),
            Meta
        end
        || {Id, _Pid, Reg} <- uptimerl_registry:all_rooms(), Reg =:= Region
    ],
    Sorted = lists:sort(fun(A, B) -> maps:get(id, A) =< maps:get(id, B) end, Rooms),
    Lines = [format_room_node(R, CurrentRoom, Theme) || R <- Sorted],
    [
        uptimerl_render:rule(Width, Theme),
        uptimerl_render:style(title, io_lib:format("LIVE TOPOLOGY MAP :: ~p", [Region]), Theme), "\r\n",
        uptimerl_render:style(dim, "  (generated live from active room processes)", Theme), "\r\n",
        Lines,
        uptimerl_render:rule(Width, Theme)
    ].

format_room_node(#{id := Id, title := Title, exits := Exits}, CurrentRoom, Theme) ->
    Marker =
        case Id =:= CurrentRoom of
            true -> "[YOU] ";
            false -> "      "
        end,
    ExitList = [
        io_lib:format("~p->~p", [Dir, Dest])
        || {Dir, Dest} <- lists:sort(maps:to_list(Exits))
    ],
    ExitStr = string:join(ExitList, ", "),
    Role =
        case Id =:= CurrentRoom of
            true -> title;
            false -> normal
        end,
    [
        uptimerl_render:style(Role,
            io_lib:format("  ~s~-18s (~s) :: ~s", [Marker, atom_to_list(Id), Title, ExitStr]),
            Theme),
        "\r\n"
    ].
