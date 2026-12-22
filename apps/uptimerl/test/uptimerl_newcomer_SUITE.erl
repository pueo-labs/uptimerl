-module(uptimerl_newcomer_SUITE).

%% A first visit: what a new player is shown, by eye or by ear.

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-export([all/0, init_per_testcase/2, end_per_testcase/2]).
-export([
    t_hints_lead_to_a_real_restart/1,
    t_hints_do_not_nag/1,
    t_reader_mode_draws_nothing/1,
    t_reader_mode_keeps_the_facts/1,
    t_reader_mode_starts_at_the_door/1,
    t_map_labels_are_whole/1
]).

-import(uptimerl_test_client, [start_world/0, stop_world/0, connect_and_login/2, recv_until/3]).

all() ->
    [F || {F, 1} <- ?MODULE:module_info(exports), lists:prefix("t_", atom_to_list(F))].

init_per_testcase(_TC, Config) ->
    [{port, start_world()} | Config].

end_per_testcase(_TC, _Config) ->
    stop_world().

%% Types only what the hints quote, and counts it.
t_hints_lead_to_a_real_restart(Config) ->
    {ok, Sock} = connect_and_login(?config(port, Config), <<"Newcomer">>),
    {ok, #{pid := Session}} = uptimerl_registry:lookup_session(<<"Newcomer">>),
    First = cmd(Sock, <<"hint">>),
    [Walk, <<"hint">>] = quoted(First),
    _ = cmd(Sock, Walk),
    Second = cmd(Sock, <<"hint">>),
    [<<"loom">>, <<"inc">>, Break, <<"hint">>] = quoted(Second),
    Before = golem_line(cmd(Sock, <<"loom">>)),
    ok = gen_tcp:send(Sock, [Break, "\r\n"]),
    _ = recv_until(Sock, <<"reconstructed by the Loom">>, 5000),
    Third = cmd(Sock, <<"hint">>),
    ?assertMatch({_, _}, binary:match(Third, <<"That was real">>)),
    After = golem_line(cmd(Sock, <<"loom">>)),
    ?assertNotEqual(Before, After),
    ?assertMatch({{_, _}, {_, _}}, {binary:match(Before, <<"inc #1">>), binary:match(After, <<"inc #2">>)}),
    %% Same person, same connection, and the world wrote it down.
    ?assertMatch({ok, #{pid := Session}}, uptimerl_registry:lookup_session(<<"Newcomer">>)),
    ?assertMatch({_, _}, binary:match(cmd(Sock, <<"chronicle">>), <<"golem">>)),
    Typed = [<<"Newcomer">>, <<"hint">>, Walk, <<"hint">>, <<"loom">>, Break, <<"hint">>, <<"loom">>],
    ct:pal("commands from the name prompt to a proven restart: ~p", [length(Typed)]),
    ?assert(length(Typed) =< 10).

t_hints_do_not_nag(Config) ->
    {ok, Sock} = connect_and_login(?config(port, Config), <<"Busy">>),
    _ = cmd(Sock, <<"w; talk mara">>),
    _ = cmd(Sock, <<"e">>),
    ?assertEqual(nomatch, binary:match(cmd(Sock, <<"hint">>), <<"breaks and repairs">>)).

t_reader_mode_draws_nothing(Config) ->
    {ok, Sock} = connect_and_login(?config(port, Config), <<"Ria">>),
    _ = cmd(Sock, <<"theme green">>),
    _ = cmd(Sock, <<"hud on">>),
    _ = cmd(Sock, <<"mode reader">>),
    Commands = [
        "look", "l monolith", "exits", "where", "map", "map world", "weather", "time", "who", "uptime", "chronicle",
        "hall", "laws", "trian gravity low_g", "inspect gravity", "loom", "beam", "inventory", "status", "quests", "deeds",
        "hint", "board", "read 1", "library", "read volume 1", "read monolith", "read observatory", "note remember this",
        "notes", "journal", "alias z look", "alias", "history", "recipes", "mute", "brief on", "e", "w", "brief off",
        "w", "talk mara", "list", "ask mara loom", "buy lantern", "compare lantern dagger", "e", "read codex", "read plaque",
        "help", "help agents", "help laws", "help quests", "help journal", "help welcome", "help host", "mode", "nonsense",
        "say hello", "shout hello", "get copper dagger", "equip dagger", "status", "s", "w", "attack golem", "poke golem"
    ],
    Bad = lists:flatmap(
        fun(C) ->
            Out = cmd(Sock, list_to_binary(C)),
            [{C, Why, Out} || {Why, Re} <- [
                {colour, "\e"}, {drawing, "[-=+_~*]{3,}"}, {padding, "[^\r\n]  +"}, {indent, "\n +\\S"}, {bars, "  \\|"}, {arrow, "->"}, {bracket, " \\)"}
            ], re:run(Out, Re) =/= nomatch]
        end,
        Commands
    ),
    ?assertEqual([], Bad),
    %% The setting is nobody else's business.
    {ok, Other} = connect_and_login(?config(port, Config), <<"Otto">>),
    ?assertEqual(nomatch, binary:match(cmd(Other, <<"who">>), <<"reader">>)).

%% Every word a sighted player gets from these commands is also spoken.
t_reader_mode_keeps_the_facts(Config) ->
    Port = ?config(port, Config),
    {ok, Eye} = connect_and_login(Port, <<"Pat">>),
    {ok, Ear} = connect_and_login(Port, <<"Ria">>),
    _ = cmd(Ear, <<"mode reader">>),
    _ = cmd(Eye, <<"look">>),
    Same = [
        <<"exits">>, <<"where">>, <<"who">>, <<"hall">>, <<"laws">>, <<"trian gravity low_g">>, <<"inspect gravity">>,
        <<"uptime">>, <<"beam">>, <<"loom">>, <<"quests">>, <<"deeds">>, <<"board">>, <<"library">>, <<"recipes">>, <<"help">>
    ],
    [?assertEqual({C, []}, {C, words(cmd(Eye, C)) -- words(cmd(Ear, C))}) || C <- Same],
    %% Rooms and maps are worded differently, so check what they are about.
    {ok, #{title := Title, desc := Desc, exits := Exits, items := Items, fixtures := Fixtures}} =
        uptimerl_room:look(switchyard_gate, true),
    Look = cmd(Ear, <<"look">>),
    [?assertMatch({F, {_, _}}, {F, binary:match(Look, F)})
     || F <- [Title, Desc, <<"Pat">>, <<"switchyard">> | Fixtures ++ Items ++ [atom_to_binary(D) || D <- maps:keys(Exits)]]],
    Map = cmd(Ear, <<"map">>),
    [?assertMatch({T, {_, _}}, {T, binary:match(Map, T)})
     || T <- [<<"The Brass Gate, where you are: ">>, <<"up to The Relay Tower">>, <<"east to The Law Hall">>, <<"The Hearth and Relay Tavern: east to">>]],
    World = cmd(Ear, <<"map world">>),
    [?assertMatch({Id, {_, _}}, {Id, binary:match(World, room_title(Id))}) || {Id, _, _} <- uptimerl_registry:all_rooms()].

t_reader_mode_starts_at_the_door(Config) ->
    Port = ?config(port, Config),
    %% By command, before giving a name.
    {ok, A} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}]),
    Banner = recv_until(A, <<"Enter your name">>, 5000),
    {Tip, _} = binary:match(Banner, <<"mode reader">>),
    {Box, _} = binary:match(Banner, <<"+---">>),
    ?assert(Tip < Box),
    ok = gen_tcp:send(A, <<"mode reader\r\n">>),
    _ = recv_until(A, <<"Reader mode is on">>, 5000),
    ok = gen_tcp:send(A, <<"Ria\r\n">>),
    ?assertEqual(nomatch, binary:match(recv_until(A, <<"Region switchyard">>, 5000), <<"---">>)),
    %% By the client, as MTTS bit 64.
    {ok, B} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}]),
    _ = recv_until(B, <<"Enter your name">>, 5000),
    Is = fun(T) -> <<255, 250, 24, 0, T/binary, 255, 240>> end,
    ok = gen_tcp:send(B, [<<255, 251, 24>>, Is(<<"CLIENT">>), Is(<<"XTERM">>), Is(<<"MTTS 64">>), "Sam\r\n"]),
    ?assertEqual(nomatch, binary:match(recv_until(B, <<"Region switchyard">>, 5000), <<"---">>)),
    %% It can still be turned off.
    ?assertMatch({_, _}, binary:match(cmd(B, <<"mode standard; look">>), <<"---">>)).

t_map_labels_are_whole(Config) ->
    {ok, Sock} = connect_and_login(?config(port, Config), <<"Mapper">>),
    Map = cmd(Sock, <<"map">>),
    [?assertMatch({L, {_, _}}, {L, binary:match(Map, L)}) || L <- [<<"[relay_tower]v">>, <<"[hearth_tavern]">>, <<"[archive_hall]">>]],
    Width = lists:max([byte_size(L) || L <- binary:split(Map, <<"\r\n">>, [global]), binary:match(L, <<"---[">>) =/= nomatch]),
    ?assert(Width =< 72).

%% --- Helpers ---

cmd(Sock, Cmd) ->
    ok = gen_tcp:send(Sock, [Cmd, "\r\nzzmarker\r\n"]),
    recv_until(Sock, <<"zzmarker">>, 5000).

quoted(Text) ->
    [Hint] = [L || <<"Hint: ", _/binary>> = L <- binary:split(Text, <<"\r\n">>, [global])],
    {match, Found} = re:run(Hint, "'([a-z; ]+)'", [global, {capture, all_but_first, binary}]),
    [Q || [Q] <- Found].

golem_line(Loom) ->
    [Line] = [L || L <- binary:split(Loom, <<"\r\n">>, [global]), binary:match(L, <<"paradox_golem">>) =/= nomatch],
    Line.

words(Text) ->
    case re:run(Text, "[A-Za-z][A-Za-z_']{2,}", [global, {capture, first, binary}]) of
        {match, Found} -> lists:usort([W || [W] <- Found, W =/= <<"vigor">>]);
        nomatch -> []
    end.

room_title(Id) ->
    {ok, #{title := Title}} = uptimerl_room:info(Id),
    Title.
