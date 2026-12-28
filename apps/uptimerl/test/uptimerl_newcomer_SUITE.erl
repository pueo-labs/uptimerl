-module(uptimerl_newcomer_SUITE).

%% A first visit: what a new player is shown, by eye or by ear.

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-export([all/0, init_per_testcase/2, end_per_testcase/2]).
-export([
    t_hints_lead_to_a_real_restart/1,
    t_hints_start_from_any_room/1,
    t_hints_alone_finish_every_quest/1,
    t_plain_phrases_work/1,
    t_basic_help_is_short_and_plain/1,
    t_a_refused_name_gets_an_idea/1,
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
    [Walk] = quoted(cmd(Sock, <<"hint">>)),
    [Break] = quoted(cmd(Sock, Walk)),
    Before = golem_line(cmd(Sock, <<"loom">>)),
    ok = gen_tcp:send(Sock, [Break, "\r\n"]),
    %% The explanation comes by itself, right after the crash.
    Told = recv_until(Sock, <<"for a quest.">>, 5000),
    {Crash, _} = binary:match(Told, <<"reconstructed by the Loom">>),
    {Why, _} = binary:match(Told, <<"That was real">>),
    ?assert(Crash < Why),
    ?assertEqual([<<"loom">>, <<"hint">>], quoted(Told)),
    After = golem_line(cmd(Sock, <<"loom">>)),
    ?assertNotEqual(Before, After),
    ?assertMatch({{_, _}, {_, _}}, {binary:match(Before, <<"inc #1">>), binary:match(After, <<"inc #2">>)}),
    %% Same person, same connection, and the world wrote it down.
    ?assertMatch({ok, #{pid := Session}}, uptimerl_registry:lookup_session(<<"Newcomer">>)),
    ?assertMatch({_, _}, binary:match(cmd(Sock, <<"chronicle">>), <<"golem">>)),
    Typed = [<<"Newcomer">>, <<"hint">>, Walk, Break],
    ct:pal("commands from the name prompt to an explained restart: ~p", [length(Typed)]),
    ?assertEqual(4, length(Typed)).

%% The way there is worked out from wherever the player is standing.
t_hints_start_from_any_room(Config) ->
    {ok, Sock} = connect_and_login(?config(port, Config), <<"Wanderer">>),
    _ = cmd(Sock, <<"s">>),
    ?assertEqual([<<"w">>], quoted(cmd(Sock, <<"hint">>))),
    _ = cmd(Sock, <<"e">>),
    ?assertEqual([<<"w; w">>], quoted(cmd(Sock, <<"hint">>))),
    ?assertEqual([<<"poke golem">>], quoted(cmd(Sock, <<"w; w">>))),
    %% Said once on arrival, not on every visit.
    ?assertEqual(nomatch, binary:match(cmd(Sock, <<"e; w">>), <<"Hint: ">>)).

%% Doing only what hints quote finishes every quest, whatever room they start in.
t_hints_alone_finish_every_quest(Config) ->
    {ok, Sock} = connect_and_login(?config(port, Config), <<"Follower">>),
    Said = follow_hints(Sock, 14),
    ct:pal("~ts", [lists:join("\n", Said)]),
    Quests = cmd(Sock, <<"quests">>),
    ?assertEqual(nomatch, binary:match(Quests, [<<"not_started">>, <<"active">>])),
    has(cmd(Sock, <<"deeds">>), <<"[x] Law Attuner">>),
    has(lists:last(Said), <<"explore every corner">>),
    ?assertEqual(low_g, law_gravity:profile()).

follow_hints(Sock, Left) ->
    Out = cmd(Sock, <<"hint">>),
    [_, After] = binary:split(Out, <<"Hint: ">>),
    %% Longer hints are wrapped, so join the lines before reading them.
    [Hint | _] = binary:split(binary:replace(After, <<"\r\n">>, <<" ">>, [global]), <<" [vigor">>),
    case {re:run(Hint, "'([a-z_; ]+)'", [global, {capture, all_but_first, binary}]), binary:match(Hint, <<"every corner">>)} of
        {{match, Found}, nomatch} when Left > 0 ->
            Quoted = [Q || [Q] <- Found, Q =/= <<"feint">>, Q =/= <<"brace">>],
            Do = case binary:match(Hint, <<"To walk there">>) of
                nomatch -> Quoted;
                _ -> [lists:last(Quoted) | lists:droplast(Quoted)]
            end,
            Got = [cmd(Sock, C) || C <- Do],
            [?assertEqual({C, nomatch}, {C, binary:match(G, <<"There is no exit">>)}) || {C, G} <- lists:zip(Do, Got)],
            %% The golem comes back a moment after it breaks.
            _ = [timer:sleep(1500) || C <- Do, C =:= <<"poke golem">>],
            [Hint | follow_hints(Sock, Left - 1)];
        _ ->
            [Hint]
    end.

%% Phrasings that visitors tried, and what each should do.
t_plain_phrases_work(Config) ->
    {ok, Sock} = connect_and_login(?config(port, Config), <<"Plain">>),
    Tries = [
        {<<"look at the monolith">>, <<"UPTIME">>},
        {<<"examine board">>, <<"NOTICEBOARD">>},
        {<<"pick up the copper dagger">>, <<"You pick up copper dagger">>},
        {<<"inspect law_combat brutal">>, <<"Known presets">>},
        {<<"s; w; talk to vex">>, <<"soldering iron">>},
        {<<"ask vex about the harmonic key">>, <<"Harmonic Key">>},
        {<<"ask vex harmonic key">>, <<"Harmonic Key">>},
        {<<"ask tinkerer vex about golem">>, <<"olem">>},
        {<<"get iron wrench; craft resonance spanner">>, <<"You still need: ember shard.">>},
        {<<"look at">>, <<"Workshop">>},
        {<<"examine ground">>, <<"Workshop">>},
        {<<"n">>, <<"From here you can go: east.">>},
        {<<"ask golem">>, <<"DIVIDE">>},
        {<<"ask craft">>, <<"pats the workbench">>},
        {<<"what is this key for?">>, <<"Harmonic Key">>},
        {<<"paradox golem">>, <<"incarnation">>},
        {<<"workbench">>, <<"RECIPES">>},
        {<<"talk to mara">>, <<"Here with you: ">>},
        {<<"can i buy bread">>, <<"Nobody heard that. To say it aloud, type: say">>},
        {<<"hlep">>, <<"help?">>},
        {<<"read #1">>, <<"Notice #1">>},
        {<<"read board #1">>, <<"Notice #1">>},
        {<<"talk to vex about golem">>, <<"olem">>},
        {<<"talk vex: harmonic key?">>, <<"Harmonic Key">>},
        {<<"talk wren">>, <<"Archivist Wren is usually in The Law Hall.">>},
        {<<"what is this place?">>, <<"there is a town inside it now">>},
        {<<"what's the deal with this place, anyway?">>, <<"To leave, type: quit">>},
        {<<"what is this">>, <<"told it never to stop">>},
        {<<"help">>, <<"New here? Type: hint">>},
        {<<"help all">>, <<"extinguish <item>">>},
        {<<"help swordplay">>, <<"There is no help on that.">>}
    ],
    [?assertMatch({T, _, {_, _}}, {T, Out, binary:match(Out, W)}) || {T, W} <- Tries, Out <- [cmd(Sock, T)]],
    %% A greeting is spoken, and speech comes back through the room.
    ok = gen_tcp:send(Sock, <<"hello\r\n">>),
    _ = recv_until(Sock, <<"\"hello\"">>, 3000),
    %% A sentence that was not heard can be said with one word, right away only.
    has(cmd(Sock, <<"does anyone know the way?">>), <<"Nobody heard that">>),
    has(cmd(Sock, <<"look; say">>), <<"Say what?">>),
    ok = gen_tcp:send(Sock, <<"does anyone know the way?\r\nsay\r\n">>),
    _ = recv_until(Sock, <<"\"does anyone know the way?\"">>, 3000),
    has(cmd(Sock, <<"say">>), <<"Say what?">>),
    %% Another player is not a creature with topics.
    {ok, Other} = connect_and_login(?config(port, Config), <<"Rowan">>),
    _ = cmd(Other, <<"s; w">>),
    ?assertMatch({_, _}, binary:match(cmd(Sock, <<"ask Rowan what is this place?">>), <<"tell Rowan <words>">>)).

%% A first page that fits a screen and holds no words from the workshop.
t_basic_help_is_short_and_plain(_Config) ->
    Text = uptimerl_world_data:help_text(<<>>),
    ?assert(length(binary:split(Text, <<"\r\n">>, [global, trim])) =< 18),
    ?assertEqual(nomatch, re:run(Text, "OTP|BEAM|Erlang|process|module|loom|preset|ANSI", [caseless])).

t_a_refused_name_gets_an_idea(Config) ->
    {ok, Sock} = gen_tcp:connect({127, 0, 0, 1}, ?config(port, Config), [binary, {active, false}]),
    _ = recv_until(Sock, <<"or -): ">>, 5000),
    Say = fun(T) -> ok = gen_tcp:send(Sock, [T, "\r\n"]), recv_until(Sock, <<"your name: ">>, 5000) end,
    ?assertMatch({_, _}, binary:match(Say("Marta the librarian"), <<"For example: Marta\r\n">>)),
    ?assertEqual(nomatch, binary:match(Say("\e[31m!!"), <<"\e">>)),
    ?assertEqual(nomatch, binary:match(Say("***"), <<"For example">>)).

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
        "leave mind the gap", "look", "erase", "propose gravity low_g", "vote", "withdraw",
        "help", "help all", "help agents", "help laws", "help quests", "help journal", "help welcome", "help host", "mode", "nonsense",
        "say hello", "shout hello", "get copper dagger", "equip dagger", "status", "s", "w", "attack golem", "poke golem",
        "review", "review back", "review newer", "review 1", "review all"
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
    %% A prompt may still be in front of it.
    [_, After | _] = binary:split(Text, <<"Hint: ">>, [global]),
    [Hint | _] = binary:split(After, <<"\r\n">>),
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

has(Text, Part) -> ?assertMatch({Part, _, {_, _}}, {Part, Text, binary:match(Text, Part)}).
