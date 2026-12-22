-module(uptimerl_abuse_SUITE).

%% What one player, or a crowd of connections, can take from everybody else.

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-import(uptimerl_test_client, [
    start_world/1, stop_world/0, persist/2, secure_world/2, remote_world/2, host_file/1, client_opts/1,
    enter/2, login/3, cmd/2, leave/1, ssl_recv_until/3, wait_until/1
]).

-export([all/0, init_per_suite/1, end_per_suite/1, end_per_testcase/2]).
-export([
    t_one_player_cannot_fill_the_board/1,
    t_a_crowd_cannot_clear_the_board/1,
    t_coming_back_gives_no_more_notices/1,
    t_a_full_board_drops_from_whoever_has_most/1,
    t_restarts_do_not_fill_the_history/1,
    t_a_stuck_disk_stops_nobody/1,
    t_a_stuck_chronicle_costs_one_command/1,
    t_a_host_takes_notices_down/1,
    t_a_kick_takes_notices_down/1,
    t_waiting_connections_make_room/1,
    t_the_biggest_crowd_makes_room/1,
    t_knocking_fast_does_not_win/1,
    t_players_keep_their_places/1,
    t_a_floor_fills_up/1,
    t_falling_in_the_tavern/1,
    t_one_code_keeps_few_journals/1,
    t_marks_follow_their_owner/1,
    t_mute_covers_bells_and_followers/1,
    t_a_short_name_gets_its_gift/1
]).

all() ->
    [F || {F, 1} <- ?MODULE:module_info(exports), lists:prefix("t_", atom_to_list(F))].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(ssl),
    Dir = filename:join(?config(priv_dir, Config), "abuse"),
    {ok, Files} = uptimerl_identity:create(Dir),
    [{identity, Dir}, {files, Files} | Config].

end_per_suite(_Config) ->
    ok.

end_per_testcase(_TC, _Config) ->
    stop_world().

t_one_player_cannot_fill_the_board(Config) ->
    Port = secure_world(Config, []),
    Mal = login(Config, Port, <<"Mal">>),
    Before = uptimerl_chronicle:list_board(),
    [has(cmd(Mal, <<"post Hello">>), <<"Posted notice #">>) || _ <- [1, 2, 3]],
    has(cmd(Mal, <<"post Hello">>), <<"You can post again in 60 minutes">>),
    ?assertEqual(length(Before) + 3, length(uptimerl_chronicle:list_board())).

%% Every post here comes from a new process, as if from a new connection.
t_a_crowd_cannot_clear_the_board(_Config) ->
    _ = start_world([]),
    ok = uptimerl_chronicle:record_event(<<"Something worth remembering.">>),
    Before = uptimerl_chronicle:list_board(),
    Results = [from_someone_new(<<"Hello">>) || _ <- lists:seq(1, 150)],
    ?assertEqual(20, length([Id || {ok, Id} <- Results])),
    ?assertEqual([{error, busy}], lists:usort(lists:nthtail(20, Results))),
    ?assertEqual(Before, lists:sublist(uptimerl_chronicle:list_board(), length(Before))),
    Events = uptimerl_chronicle:recent_events(50),
    ?assert(lists:member(<<"Something worth remembering.">>, Events)),
    ?assertEqual(5, length([E || E <- Events, binary:match(E, <<" posted notice #">>) =/= nomatch])),
    %% The newest are the ones kept.
    {ok, Last} = lists:nth(20, Results),
    ?assertMatch({_, _}, binary:match(hd(Events), <<"#", (integer_to_binary(Last))/binary, ":">>)).

t_coming_back_gives_no_more_notices(Config) ->
    Port = remote_world(Config, []),
    Host = host(Config, Port, <<"Hana">>),
    Code = code(cmd(Host, <<"invite">>)),
    Visit = fun() ->
        Mal = login_code(Config, Port, Code, <<"Mal">>),
        Said = [cmd(Mal, <<"post Hello">>) || _ <- [1, 2, 3]],
        leave(Mal),
        wait_until(fun() -> uptimerl_registry:lookup_session(<<"Mal">>) =:= error end),
        Said
    end,
    [has(S, <<"Posted notice #">>) || S <- Visit() ++ Visit()],
    %% Taking them down does not give the allowance back.
    [has(cmd(Host, <<"unpost ", (integer_to_binary(Id))/binary>>), <<"is gone">>)
     || #{id := Id, author := <<"Mal">>} <- uptimerl_chronicle:list_board()],
    [has(S, <<"You can post again in">>) || S <- Visit()],
    %% The host is never kept from the board.
    [has(cmd(Host, <<"post Supper">>), <<"Posted notice #">>) || _ <- lists:seq(1, 25)].

t_a_full_board_drops_from_whoever_has_most(_Config) ->
    _ = start_world([]),
    {ok, Ada} = uptimerl_chronicle:post_board(<<"Ada">>, <<"Lost: one glove">>, <<"x">>),
    Before = uptimerl_chronicle:list_board(),
    [{ok, _} = uptimerl_chronicle:post_board(<<"Hana">>, <<"Hello">>, <<"x">>, host) || _ <- lists:seq(1, 120)],
    Board = uptimerl_chronicle:list_board(),
    ?assertEqual(100, length(Board)),
    ?assertEqual(Before, lists:sublist(Board, length(Before))),
    ?assertMatch({ok, _}, uptimerl_chronicle:read_board(Ada)).

t_restarts_do_not_fill_the_history(_Config) ->
    _ = start_world([]),
    ok = uptimerl_chronicle:record_event(<<"Something worth remembering.">>),
    [begin
        ok = uptimerl_chronicle:record_entity_crash(mob, vaelith, cinder_vaults),
        {ok, _, true} = uptimerl_chronicle:record_entity_start(mob, vaelith, cinder_vaults)
     end || _ <- lists:seq(1, 60)],
    Events = uptimerl_chronicle:recent_events(50),
    ?assert(lists:member(<<"Something worth remembering.">>, Events)),
    ?assertEqual(20, length([E || E <- Events, binary:match(E, <<"Supervisor reconstructed">>) =/= nomatch])).

%% The chronicle used to wait for the disk, and every player for the chronicle.
t_a_stuck_disk_stops_nobody(Config) ->
    Port = secure_world(Config, [persist(Config, "stuck")]),
    Ada = login(Config, Port, <<"Ada">>),
    ok = sys:suspend(uptimerl_store),
    ok = uptimerl_chronicle:record_event(<<"Written later.">>),
    timer:sleep(1000),
    {Micros, Said} = timer:tc(fun() -> cmd(Ada, <<"uptime">>) end),
    has(Said, <<"ptime">>),
    ?assert(Micros < 1500000),
    ok = sys:resume(uptimerl_store),
    ok = uptimerl_chronicle:record_event(<<"Written after that.">>),
    Saved = fun() ->
        {ok, #{events := Events}} = uptimerl_store:load_world(),
        [] =:= [<<"Written later.">>, <<"Written after that.">>] -- Events
    end,
    wait_until(Saved).

t_a_stuck_chronicle_costs_one_command(Config) ->
    Port = secure_world(Config, []),
    Ada = login(Config, Port, <<"Ada">>),
    ok = sys:suspend(uptimerl_chronicle),
    ok = ssl:send(Ada, <<"board\r\n">>),
    has(ssl_recv_until(Ada, <<"Try again in a moment">>, 9000), <<"that did not work">>),
    ok = sys:resume(uptimerl_chronicle),
    has(cmd(Ada, <<"board">>), <<"NOTICEBOARD">>).

t_a_host_takes_notices_down(Config) ->
    Port = remote_world(Config, [persist(Config, "unpost")]),
    Host = host(Config, Port, <<"Hana">>),
    Mal = guest(Config, Port, Host, <<"invite">>, <<"Mal">>),
    {match, [Id]} = re:run(cmd(Mal, <<"post Awful words | and more">>), "notice #(\\d+)", [{capture, all_but_first, binary}]),
    has(cmd(Mal, <<"unpost ", Id/binary>>), <<"Only a host">>),
    has(cmd(Host, <<"board">>), <<"Awful words">>),
    has(cmd(Host, <<"unpost nine">>), <<"Usage: unpost">>),
    has(cmd(Host, <<"unpost 999">>), <<"No notice with that number">>),
    has(cmd(Host, <<"unpost ", Id/binary>>), <<"The notice is gone">>),
    lacks(cmd(Host, <<"board">>), <<"Awful words">>),
    lacks(cmd(Host, <<"chronicle">>), <<"Awful words">>),
    ?assertEqual([], uptimerl_store:load_board()).

t_a_kick_takes_notices_down(Config) ->
    Port = remote_world(Config, [persist(Config, "kicked")]),
    Host = host(Config, Port, <<"Hana">>),
    Mal = guest(Config, Port, Host, <<"invite">>, <<"Mal">>),
    _ = cmd(Host, <<"post Supper at eight">>),
    _ = cmd(Mal, <<"post Awful words">>),
    {ok, #{pid := Pid}} = uptimerl_registry:lookup_session(<<"Mal">>),
    has(cmd(Host, <<"kick Mal">>), <<"has been removed">>),
    Board = cmd(Host, <<"board">>),
    has(Board, <<"Supper at eight">>),
    lacks(Board, <<"Awful words">>),
    ?assertMatch([#{title := <<"Supper at eight">>}], uptimerl_store:load_board()),
    %% Nothing they had already typed arrives afterwards.
    #{posters := Posters} = sys:get_state(uptimerl_chronicle),
    ?assert(lists:any(fun({Id, P, _, _}) -> Id =:= 0 andalso P =:= Pid end, Posters)).

%% Someone who holds places without coming in does not keep a player out.
t_waiting_connections_make_room(_Config) ->
    Port = start_world([{max_sessions, 3}, {doorway_ms, 0}]),
    [First, Second, Third] = [idle(Port) || _ <- [1, 2, 3]],
    {ok, Ada} = uptimerl_test_client:connect_and_login(Port, <<"Ada">>),
    has(uptimerl_test_client:recv_until(First, <<"try again later">>, 3000), <<"at the door">>),
    [?assertEqual({error, timeout}, gen_tcp:recv(S, 0, 100)) || S <- [Second, Third]],
    ok = uptimerl_test_client:quit_client(Ada).

%% Loopback has many addresses, which is as near as one machine gets to a crowd.
t_the_biggest_crowd_makes_room(_Config) ->
    Port = start_world([{max_sessions, 4}, {doorway_ms, 0}]),
    case gen_tcp:connect({127, 0, 0, 1}, Port, [{ip, {127, 0, 0, 2}}, binary, {active, false}], 1000) of
        {ok, Lone} ->
            _ = uptimerl_test_client:recv_until(Lone, <<"name">>, 3000),
            Crowd = [idle(Port) || _ <- [1, 2, 3]],
            _ = idle(Port),
            has(uptimerl_test_client:recv_until(hd(Crowd), <<"try again later">>, 3000), <<"at the door">>),
            ?assertEqual({error, timeout}, gen_tcp:recv(Lone, 0, 100));
        {error, _} ->
            {skip, "this machine has one loopback address"}
    end.

%% With one place left, whoever is at the door gets a moment to come in.
t_knocking_fast_does_not_win(_Config) ->
    Port = start_world([{max_sessions, 2}]),
    {ok, Ada} = uptimerl_test_client:connect_and_login(Port, <<"Ada">>),
    Bea = idle(Port),
    [begin
        {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}], 3000),
        has(uptimerl_test_client:recv_until(S, <<"Server full">>, 3000), <<"Server full">>)
     end || _ <- lists:seq(1, 5)],
    ok = gen_tcp:send(Bea, <<"Bea\r\n">>),
    has(uptimerl_test_client:recv_until(Bea, <<"> ">>, 3000), <<"> ">>),
    ?assertMatch({ok, _}, uptimerl_registry:lookup_session(<<"Bea">>)),
    [ok = uptimerl_test_client:quit_client(S) || S <- [Ada, Bea]].

t_players_keep_their_places(_Config) ->
    Port = start_world([{max_sessions, 2}]),
    Socks = [begin {ok, S} = uptimerl_test_client:connect_and_login(Port, N), S end || N <- [<<"Ada">>, <<"Bea">>]],
    [begin
        {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}], 3000),
        has(uptimerl_test_client:recv_until(S, <<"Server full">>, 3000), <<"Server full">>)
     end || _ <- lists:seq(1, 5)],
    [ok = uptimerl_test_client:quit_client(S) || S <- Socks].

t_a_floor_fills_up(_Config) ->
    _ = start_world([]),
    Seeds = things(tinker_workshop),
    ok = uptimerl_room:drop_item(tinker_workshop, brass_lantern),
    [ok = uptimerl_room:drop_item(tinker_workshop, phosphor_ale) || _ <- lists:seq(1, 200)],
    ok = uptimerl_room:add_item(tinker_workshop, brass_lantern),
    Now = things(tinker_workshop),
    ?assertEqual(length(Seeds) + 30, length(Now)),
    ?assertEqual([], Seeds -- Now),
    %% A floor from an older release can be much fuller. One drop settles it.
    {ok, Room} = uptimerl_registry:lookup_room(tinker_workshop),
    _ = sys:replace_state(Room, fun(#{items := I} = S) -> S#{items := I ++ lists:duplicate(300, tin_whistle)} end),
    ok = uptimerl_room:drop_item(tinker_workshop, phosphor_ale),
    ?assertEqual(length(Seeds) + 30, length(things(tinker_workshop))),
    ?assertEqual([], Seeds -- things(tinker_workshop)).

%% Losing a fight in the tavern puts a player back in the tavern.
t_falling_in_the_tavern(_Config) ->
    _ = start_world([]),
    Name = <<"Ada">>,
    ok = uptimerl_registry:register_session(Name, hearth_tavern, self()),
    {ok, _} = uptimerl_room:enter(hearth_tavern, Name, self()),
    {ok, #{id := hearth_tavern}} = uptimerl_presence:move(Name, hearth_tavern, hearth_tavern),
    {ok, #{players := Players}} = uptimerl_room:look(hearth_tavern, true),
    ?assertEqual([Name], Players),
    ok = uptimerl_room:broadcast(hearth_tavern, <<"Last orders.">>),
    receive {world_msg, _, <<"Last orders.">>} -> ok after 2000 -> ct:fail(not_heard) end.

t_one_code_keeps_few_journals(Config) ->
    Port = remote_world(Config, [persist(Config, "journals")]),
    Host = host(Config, Port, <<"Hana">>),
    Code = code(cmd(Host, <<"invite">>)),
    Keep = fun() ->
        Mal = login_code(Config, Port, Code, <<"Mal">>),
        Said = cmd(Mal, <<"journal keep">>),
        leave(Mal),
        wait_until(fun() -> uptimerl_registry:lookup_session(<<"Mal">>) =:= error end),
        Said
    end,
    [has(Keep(), <<"shown once">>) || _ <- [1, 2, 3]],
    has(Keep(), <<"as many saved journals as it allows">>),
    %% Other people's invitations have their own allowance, and a host has no limit.
    Ada = guest(Config, Port, Host, <<"invite">>, <<"Ada">>),
    has(cmd(Ada, <<"journal keep">>), <<"shown once">>),
    has(cmd(Host, <<"journal keep">>), <<"shown once">>).

t_marks_follow_their_owner(Config) ->
    Port = secure_world(Config, [persist(Config, "marks"), {mark_wait_ms, 0}]),
    Ada = login(Config, Port, <<"Ada">>),
    has(cmd(Ada, <<"leave mind the step">>), <<"You leave a mark">>),
    has(cmd(Ada, <<"journal keep">>), <<"shown once">>),
    has(cmd(Ada, <<"leave mind both steps">>), <<"takes the place">>),
    has(cmd(Ada, <<"journal forget">>), <<"is deleted">>),
    has(cmd(Ada, <<"erase">>), <<"The mark is gone">>),
    ?assertEqual([], uptimerl_traces:here(switchyard_gate)).

t_mute_covers_bells_and_followers(Config) ->
    Port = secure_world(Config, []),
    [Ada, Mal] = [login(Config, Port, N) || N <- [<<"Ada">>, <<"Mal">>]],
    [cmd(S, <<"w">>) || S <- [Ada, Mal]],
    _ = cmd(Ada, <<"mode compact">>),
    _ = cmd(Mal, <<"ring bell">>),
    has(ssl_recv_until(Ada, <<"Tavern Bell">>, 3000), <<"CHAT: CLANG! Mal">>),
    _ = cmd(Ada, <<"mute Mal">>),
    _ = cmd(Mal, <<"ring bell; follow Ada">>),
    Heard = cmd(Ada, <<"look">>),
    lacks(Heard, <<"CLANG">>),
    lacks(Heard, <<"following you">>).

t_a_short_name_gets_its_gift(Config) ->
    Port = secure_world(Config, []),
    [Ada, Tin] = [login(Config, Port, N) || N <- [<<"Ada">>, <<"Tin">>]],
    [cmd(S, <<"s; w">>) || S <- [Ada, Tin]],
    has(cmd(Ada, <<"give ale tin">>), <<" to Tin.">>),
    has(ssl_recv_until(Tin, <<"hands you">>, 3000), <<"Ada hands you">>),
    %% Part of a creature's name still finds the creature.
    has(cmd(Tin, <<"give ale tinker">>), <<"give it back">>).

%% --- Helpers ---

from_someone_new(Title) ->
    Me = self(),
    {_, Ref} = spawn_monitor(fun() -> Me ! {posted, uptimerl_chronicle:post_board(<<"Mal">>, Title, <<"x">>)} end),
    receive {'DOWN', Ref, process, _, normal} -> receive {posted, Result} -> Result end end.

idle(Port) ->
    {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}], 3000),
    _ = uptimerl_test_client:recv_until(S, <<"name">>, 3000),
    _ = gen_tcp:recv(S, 0, 100),
    S.

things(RoomId) ->
    {ok, #{items := Items}} = uptimerl_room:look(RoomId, true),
    Items.

host(Config, Port, Name) ->
    {ok, Code} = file:read_file(host_file(Config)),
    login_code(Config, Port, string:trim(Code), Name).

guest(Config, Port, Host, Invite, Name) ->
    login_code(Config, Port, code(cmd(Host, Invite)), Name).

login_code(Config, Port, Code, Name) ->
    {ok, Sock} = ssl:connect("localhost", Port, client_opts(Config), 5000),
    _ = ssl_recv_until(Sock, <<"Invitation code: ">>, 5000),
    _ = enter(Sock, Code),
    ok = ssl:send(Sock, [Name, "\r\n"]),
    _ = ssl_recv_until(Sock, <<"> ">>, 5000),
    Sock.

code(Text) ->
    {match, [Code]} = re:run(Text, "[0-9a-f]{5}(-[0-9a-f]{5}){3}", [{capture, first, binary}]),
    Code.

has(Text, Part) ->
    ?assertMatch({Part, _, {_, _}}, {Part, Text, binary:match(Text, Part)}).

lacks(Text, Part) ->
    ?assertMatch({Part, _, nomatch}, {Part, Text, binary:match(Text, Part)}).
