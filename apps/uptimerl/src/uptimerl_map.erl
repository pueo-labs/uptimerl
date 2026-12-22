-module(uptimerl_map).

-export([
    render_region_map/3,
    render_world_map/2
]).

-spec render_region_map(atom(), atom(), uptimerl_render:opts()) -> iodata().
render_region_map(CurrentRoom, Region, #{mode := reader}) ->
    Rooms = lists:sort([
        {Id =/= CurrentRoom, Title, Exits}
        || {RoomId, _Pid, Reg} <- uptimerl_registry:all_rooms(), Reg =:= Region,
           {ok, #{id := Id, title := Title, exits := Exits}} <- [uptimerl_room:info(RoomId)]
    ]),
    [
        [Title, case Elsewhere of true -> ": "; false -> ", where you are: " end,
         lists:join(", ", [[atom_to_list(Dir), " to ", title(Dest)] || {Dir, Dest} <- lists:sort(maps:to_list(Exits))]),
         ".\r\n"]
        || {Elsewhere, Title, Exits} <- Rooms
    ];
render_region_map(CurrentRoom, Region, #{theme := Theme, width := Width}) ->
    Rooms = [
        begin
            {ok, Meta} = uptimerl_room:info(Id),
            Meta
        end
        || {Id, _Pid, Reg} <- uptimerl_registry:all_rooms(), Reg =:= Region
    ],
    Sorted = lists:sort(fun(A, B) -> maps:get(id, A) =< maps:get(id, B) end, Rooms),
    Grid = render_spatial_grid(Sorted, CurrentRoom, Theme),
    Lines = [format_room_node(R, CurrentRoom, Theme) || R <- Sorted],
    [
        uptimerl_render:rule(Width, Theme),
        uptimerl_render:style(title, io_lib:format("LIVE TOPOLOGY MAP :: ~p", [Region]), Theme), "\r\n",
        uptimerl_render:style(dim, "  (generated live from active room processes and exits)", Theme), "\r\n",
        Grid,
        "\r\n",
        Lines,
        uptimerl_render:rule(Width, Theme)
    ].

-spec render_world_map(atom(), uptimerl_render:opts()) -> iodata().
render_world_map(CurrentRoom, #{mode := reader}) ->
    Here = fun(Id) ->
        [N || #{room := R, name := N} <- lists:sort(uptimerl_registry:who()), R =:= Id]
    end,
    [
        [Name, ". Restart budget ", integer_to_list(Int), " in ", integer_to_list(Per), " seconds.\r\n",
         [
             [title(Id), case Id of CurrentRoom -> ", where you are"; _ -> "" end,
              [[". Players: ", lists:join(", ", Here(Id))] || Here(Id) =/= []], ".\r\n"]
             || {Id, _Pid, R} <- lists:sort(uptimerl_registry:all_rooms()), R =:= RegId
         ]]
        || #{id := RegId, name := Name, intensity := Int, period := Per} <- uptimerl_world_data:regions()
    ];
render_world_map(CurrentRoom, #{theme := Theme, width := Width}) ->
    Players = uptimerl_registry:who(),
    ByRoom = lists:foldl(
        fun(#{room := R, name := N}, Acc) ->
            maps:update_with(R, fun(L) -> [N | L] end, [N], Acc)
        end,
        #{},
        Players
    ),
    RegSections = [
        render_world_region(RegSpec, CurrentRoom, ByRoom, Theme)
        || RegSpec <- uptimerl_world_data:regions()
    ],
    [
        uptimerl_render:rule(Width, Theme),
        uptimerl_render:style(title, "WORLD ATLAS :: The Kiln and the Loom", Theme), "\r\n",
        uptimerl_render:style(dim, "  All supervised regions, live rooms, and active players:", Theme), "\r\n",
        RegSections,
        uptimerl_render:rule(Width, Theme)
    ].

render_world_region(#{id := RegId, name := RegName, intensity := Int, period := Per}, CurrentRoom, ByRoom, Theme) ->
    Rooms = lists:sort([
        Id || {Id, _Pid, R} <- uptimerl_registry:all_rooms(), R =:= RegId
    ]),
    RoomLines = [
        begin
            Marker = case Id =:= CurrentRoom of true -> "* "; false -> "  " end,
            Here = maps:get(Id, ByRoom, []),
            WhoStr =
                case Here of
                    [] -> "";
                    _ -> "  [players: " ++ string:join([binary_to_list(N) || N <- lists:sort(Here)], ", ") ++ "]"
                end,
            Role = case Id =:= CurrentRoom of true -> title; false -> normal end,
            [uptimerl_render:style(Role, io_lib:format("    ~s~-18s~s", [Marker, atom_to_list(Id), WhoStr]), Theme), "\r\n"]
        end
        || Id <- Rooms
    ],
    [
        "\r\n",
        uptimerl_render:style(accent,
            io_lib:format("  ~s (~p | budget ~p/~ps | ~p live rooms)",
                [RegName, RegId, Int, Per, length(Rooms)]),
            Theme),
        "\r\n",
        RoomLines
    ].

title(RoomId) ->
    case uptimerl_room:info(RoomId) of
        {ok, #{title := Title}} -> Title;
        {error, _} -> atom_to_list(RoomId)
    end.

%% Build a 2D spatial ASCII grid grouped by elevation Z
render_spatial_grid([], _CurrentRoom, _Theme) ->
    [];
render_spatial_grid(Rooms, CurrentRoom, Theme) ->
    Zs = lists:reverse(lists:usort([Z || #{coords := {_, _, Z}} <- Rooms])),
    [render_level(Z, [R || R = #{coords := {_, _, RZ}} <- Rooms, RZ =:= Z], CurrentRoom, Theme) || Z <- Zs].

render_level(Z, LevelRooms, CurrentRoom, Theme) ->
    Xs = [X || #{coords := {X, _, _}} <- LevelRooms],
    Ys = [Y || #{coords := {_, Y, _}} <- LevelRooms],
    MinX = lists:min(Xs),
    MaxX = lists:max(Xs),
    MinY = lists:min(Ys),
    MaxY = lists:max(Ys),
    ByXY = maps:from_list([{{X, Y}, R} || R = #{coords := {X, Y, _}} <- LevelRooms]),
    LevelLabel =
        case Z of
            0 -> "level 0 (ground)";
            N when N > 0 -> io_lib:format("level +~p (upper)", [N]);
            N -> io_lib:format("level ~p (below)", [N])
        end,
    Rows = lists:flatmap(
        fun(Y) ->
            RoomRow = render_grid_row(Y, MinX, MaxX, ByXY, CurrentRoom),
            ConnRow =
                case Y < MaxY of
                    true -> [render_vert_row(Y, MinX, MaxX, ByXY)];
                    false -> []
                end,
            [RoomRow | ConnRow]
        end,
        lists:seq(MinY, MaxY)
    ),
    NonBlank = [R || R <- Rows, string:trim(iolist_to_binary(R)) =/= <<>>],
    [
        uptimerl_render:style(dim, io_lib:format("  [~s]", [LevelLabel]), Theme), "\r\n",
        [[uptimerl_render:style(accent, ["  ", R], Theme), "\r\n"] || R <- NonBlank]
    ].

render_grid_row(Y, MinX, MaxX, ByXY, CurrentRoom) ->
    Cells = [
        begin
            Box =
                case maps:find({X, Y}, ByXY) of
                    {ok, #{id := Id, exits := Exits}} ->
                        Tag = short_tag(Id, Id =:= CurrentRoom, Exits),
                        io_lib:format("~-18s", [Tag]);
                    error ->
                        "                  "
                end,
            Link =
                case X < MaxX of
                    true -> horiz_link({X, Y}, {X + 1, Y}, ByXY);
                    false -> ""
                end,
            [Box, Link]
        end
        || X <- lists:seq(MinX, MaxX)
    ],
    Cells.

horiz_link(PosA, PosB, ByXY) ->
    case {maps:find(PosA, ByXY), maps:find(PosB, ByXY)} of
        {{ok, #{exits := ExA}}, {ok, #{id := IdB}}} ->
            case maps:get(east, ExA, undefined) of
                IdB -> "---";
                _ -> "   "
            end;
        _ ->
            "   "
    end.

render_vert_row(Y, MinX, MaxX, ByXY) ->
    [
        begin
            Conn =
                case {maps:find({X, Y}, ByXY), maps:find({X, Y + 1}, ByXY)} of
                    {{ok, #{exits := ExA}}, {ok, #{id := IdB}}} ->
                        case maps:get(south, ExA, undefined) of
                            IdB -> "      |           ";
                            _ -> "                  "
                        end;
                    _ ->
                        "                  "
                end,
            Pad = case X < MaxX of true -> "   "; false -> "" end,
            [Conn, Pad]
        end
        || X <- lists:seq(MinX, MaxX)
    ].

short_tag(Id, IsHere, Exits) ->
    Name = atom_to_list(Id),
    Base = case length(Name) > 13 of true -> lists:sublist(Name, 12) ++ "."; false -> Name end,
    Elev =
        case {maps:is_key(up, Exits), maps:is_key(down, Exits)} of
            {true, true} -> "^v";
            {true, false} -> "^";
            {false, true} -> "v";
            {false, false} -> ""
        end,
    case IsHere of
        true -> "[" ++ Base ++ "*]" ++ Elev;
        false -> "[" ++ Base ++ "]" ++ Elev
    end.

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
