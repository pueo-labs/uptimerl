-module(uptimerl_review_SUITE).

%% Bounded per-session review of past structured world facts and personal
%% outcomes on busy scenes, rapid restarts, room travel, and expired votes.

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-import(uptimerl_test_client, [
    start_world/1, stop_world/0, connect_and_login/2, send_cmd/2, quit_client/1,
    recv_until/3, wait_until/1, wait_new_mob_pid/3
]).

-export([all/0, init_per_testcase/2, end_per_testcase/2]).
-export([
    t_busy_scene_reduces_words_traversed/1,
    t_two_rapid_restarts_travel_and_expired_vote/1,
    t_review_never_replays_actions_or_changes_votes/1,
    t_review_excludes_private_text_and_clears_on_exit/1
]).

all() ->
    [F || {F, 1} <- ?MODULE:module_info(exports), lists:prefix("t_", atom_to_list(F))].

init_per_testcase(t_two_rapid_restarts_travel_and_expired_vote, Config) ->
    [{port, start_world([{law_vote_ms, 1200}])} | Config];
init_per_testcase(t_review_excludes_private_text_and_clears_on_exit, Config) ->
    Dir = filename:join(?config(priv_dir, Config), "review_persist"),
    [{port, start_world([{persist_dir, Dir}, {trust_local_names, true}])} | Config];
init_per_testcase(_TC, Config) ->
    [{port, start_world([])} | Config].

end_per_testcase(_TC, _Config) ->
    stop_world().

%% Busy scene: player pokes the golem, three guests enter and fill the room
%% with movement and chatter, and a vote starts in the Law Hall. Review lets
%% the player recover the golem incarnation with >=10x fewer words traversed
%% than searching the busy reader-mode transcript, and changes nothing another
%% guest sees.
t_busy_scene_reduces_words_traversed(Config) ->
    Port = ?config(port, Config),
    {ok, Player} = connect_and_login(Port, <<"Listener">>),
    _ = cmd(Player, <<"mode reader">>),
    _ = cmd(Player, <<"s; w">>),

    %% Two voters wait in the Law Hall so a real vote can open mid-scene.
    {ok, VoterA} = connect_and_login(Port, <<"VoterA">>),
    {ok, VoterB} = connect_and_login(Port, <<"VoterB">>),
    _ = cmd(VoterA, <<"e">>),
    _ = cmd(VoterB, <<"e">>),
    wait_until(fun() -> in_room(<<"VoterA">>, archive_hall) andalso in_room(<<"VoterB">>, archive_hall) end),

    {ok, OldGolem} = uptimerl_registry:lookup_mob(paradox_golem),
    ok = send_cmd(Player, <<"poke golem">>),
    _ = wait_new_mob_pid(paradox_golem, OldGolem, 60),
    BeforeNoise = recv_until(Player, <<"incarnation #2">>, 5000),

    %% Three scripted guests enter, talk, emote, move, and a vote starts.
    Guests = [
        begin
            {ok, S} = connect_and_login(Port, Name),
            _ = cmd(S, <<"s; w">>),
            S
        end
        || Name <- [<<"ChatterA">>, <<"ChatterB">>, <<"ChatterC">>]
    ],
    [GA, GB, GC] = Guests,
    ok = send_cmd(VoterA, <<"propose gravity low_g">>),
    wait_until(fun() -> uptimerl_vote:standing() =/= none end),

    Lines = [
        <<"say did anyone see where the brass wrench went before the afternoon shift started">>,
        <<"emote checks every shelf along the workbench and mutters about loose relays">>,
        <<"say remember the foundry ladder gets slick whenever the weather turns misty outside">>,
        <<"say I brought extra copper coins for lamp oil and phosphor ale back at the tavern">>,
        <<"emote leans against the bench and taps a steady rhythm on the copper casing">>,
        <<"say the noticeboard by the gate has three new notes about the sunken cistern today">>
    ],
    lists:foreach(
        fun(Round) ->
            lists:foreach(
                fun({S, Line}) ->
                    ok = send_cmd(S, <<Line/binary, " round ", (integer_to_binary(Round))/binary>>)
                end,
                lists:zip([GA, GB, GC], lists:sublist(Lines, 3))
            ),
            ok = send_cmd(GB, <<"e">>),
            ok = send_cmd(GB, <<"w">>),
            lists:foreach(
                fun({S, Line}) ->
                    _ = cmd(S, <<Line/binary, " wave ", (integer_to_binary(Round))/binary>>)
                end,
                lists:zip([GC, GA, GB], lists:nthtail(3, Lines))
            )
        end,
        [1, 2, 3]
    ),
    _ = cmd(GA, <<"say final busy tavern marker">>),
    BusyStream = recv_until(Player, <<"final busy tavern marker">>, 5000),
    ExtraBusy = drain_tcp(Player),
    TranscriptWords = word_count(<<BeforeNoise/binary, "\r\n", BusyStream/binary, "\r\n", ExtraBusy/binary>>),

    %% Drain guest socket before Player runs review to prove guests see nothing.
    _ = drain_tcp(GA),

    %% Player uses review and review back to recover the golem incarnation.
    Step1 = cmd(Player, <<"review">>),
    has(Step1, <<"Past 1 of">>),
    has(Step1, <<"vote opened for gravity low_g">>),
    Step2 = cmd(Player, <<"review back">>),
    has(Step2, <<"Past 2 of">>),
    has(Step2, <<"The Tinker's Workshop: Paradox Golem restarted, incarnation 2.">>),
    R1 = clean_cmd(Step1),
    R2 = clean_cmd(Step2),
    ReviewWords = word_count(R1) + word_count(R2),

    ct:pal("Issue #50 measurement: busy transcript words=~p, review words=~p, ratio=~.2fx~nStep1: ~s~nStep2: ~s",
        [TranscriptWords, ReviewWords, TranscriptWords / max(1, ReviewWords), R1, R2]),
    ?assert(TranscriptWords >= ReviewWords * 10),

    %% Another guest sees zero output caused by review.
    ?assertEqual(<<>>, drain_tcp(GA)),

    lists:foreach(fun uptimerl_test_client:quit_client/1, [Player, VoterA, VoterB | Guests]).

%% Two rapid restarts, travel to another room, an expired vote, strict order
%% preservation, past-tense labelling, and 8-entry cap.
t_two_rapid_restarts_travel_and_expired_vote(Config) ->
    Port = ?config(port, Config),
    {ok, Player} = connect_and_login(Port, <<"Traveler">>),
    _ = cmd(Player, <<"mode reader">>),
    _ = cmd(Player, <<"s; w">>),

    %% First real restart via poke golem.
    {ok, G1} = uptimerl_registry:lookup_mob(paradox_golem),
    ok = send_cmd(Player, <<"poke golem">>),
    G2 = wait_new_mob_pid(paradox_golem, G1, 60),
    _ = recv_until(Player, <<"incarnation #2">>, 5000),

    %% Second rapid restart while player is still in Tinker's Workshop.
    ok = uptimerl:poke_crash(paradox_golem),
    _G3 = wait_new_mob_pid(paradox_golem, G2, 60),
    _ = recv_until(Player, <<"incarnation #3">>, 5000),

    %% Travel to another room (Law Hall) so past Workshop events retain their room.
    _ = cmd(Player, <<"e">>),
    _ = cmd(Player, <<"n">>),
    _ = cmd(Player, <<"e">>),
    wait_until(fun() -> in_room(<<"Traveler">>, archive_hall) end),

    %% Open a vote with a partner and let it expire without a second yes vote.
    {ok, Partner} = connect_and_login(Port, <<"Partner">>),
    _ = cmd(Partner, <<"e">>),
    wait_until(fun() -> in_room(<<"Partner">>, archive_hall) end),
    ok = send_cmd(Partner, <<"propose gravity low_g">>),
    _ = recv_until(Player, <<"The proposal lapsed">>, 5000),
    ?assertEqual(none, uptimerl_vote:standing()),
    ?assertEqual(normal, law_gravity:profile()),

    All = cmd(Player, <<"review all">>),
    has(All, <<"Past review (8 of 8 max, newest first):">>),
    %% Verify strict newest-first order: expired vote -> vote opened -> moves -> inc 3 -> inc 2.
    {PExpired, _} = binary:match(All, <<"The Law Hall: vote expired, nothing changed for gravity low_g.">>),
    {POpened, _} = binary:match(All, <<"The Law Hall: vote opened for gravity low_g.">>),
    {PMovedHall, _} = binary:match(All, <<"Moved east to The Law Hall.">>),
    {PInc3, _} = binary:match(All, <<"The Tinker's Workshop: Paradox Golem restarted, incarnation 3.">>),
    {PInc2, _} = binary:match(All, <<"The Tinker's Workshop: Paradox Golem restarted, incarnation 2.">>),
    ?assert(PExpired < POpened),
    ?assert(POpened < PMovedHall),
    ?assert(PMovedHall < PInc3),
    ?assert(PInc3 < PInc2),

    %% Stepping back, newer, direct index, and bounds check (> 8).
    has(cmd(Player, <<"review 1">>), <<"Past 1 of 8: The Law Hall: vote expired">>),
    has(cmd(Player, <<"review back">>), <<"Past 2 of 8: The Law Hall: vote opened">>),
    has(cmd(Player, <<"review newer">>), <<"Past 1 of 8: The Law Hall: vote expired">>),
    has(cmd(Player, <<"review newer">>), <<"Already at the latest entry.">>),
    has(cmd(Player, <<"review 8">>), <<"Past 8 of 8:">>),
    has(cmd(Player, <<"review back">>), <<"No older entries. Oldest is 8 of 8.">>),
    has(cmd(Player, <<"review 9">>), <<"Review holds at most 8 entries.">>),

    %% Verify session state list is strictly bounded at 8.
    {ok, #{pid := Pid}} = uptimerl_registry:lookup_session(<<"Traveler">>),
    #{review := RevList} = sys:get_state(Pid),
    ?assertEqual(8, length(RevList)),

    ok = quit_client(Partner),
    ok = quit_client(Player).

%% Review must never replay an action (like poking the golem or moving) or
%% cast/change a vote.
t_review_never_replays_actions_or_changes_votes(Config) ->
    Port = ?config(port, Config),
    {ok, Player} = connect_and_login(Port, <<"Safe">>),
    {ok, Partner} = connect_and_login(Port, <<"Ally">>),

    _ = cmd(Player, <<"s; w">>),
    {ok, G1} = uptimerl_registry:lookup_mob(paradox_golem),
    ok = send_cmd(Player, <<"poke golem">>),
    G2 = wait_new_mob_pid(paradox_golem, G1, 60),
    _ = recv_until(Player, <<"incarnation #2">>, 5000),

    _ = cmd(Player, <<"e; n; e">>),
    _ = cmd(Partner, <<"e">>),
    wait_until(fun() -> in_room(<<"Safe">>, archive_hall) andalso in_room(<<"Ally">>, archive_hall) end),

    ok = send_cmd(Partner, <<"propose gravity low_g">>),
    wait_until(fun() -> uptimerl_vote:standing() =/= none end),
    _ = recv_until(Player, <<"You have ">>, 5000),

    %% Snapshot world, golem, vote, and session state before running review commands.
    StatsBefore = uptimerl_chronicle:stats(),
    VoteStateBefore = sys:get_state(uptimerl_vote),
    {ok, GolemBefore} = uptimerl_registry:lookup_mob(paradox_golem),
    ?assertEqual(G2, GolemBefore),
    {ok, #{pid := SPid}} = uptimerl_registry:lookup_session(<<"Safe">>),
    #{room := RoomBefore, coins := CoinsBefore, inventory := InvBefore} = sys:get_state(SPid),

    %% Run every form of review plus !! right after review.
    lists:foreach(
        fun(C) -> _ = cmd(Player, C) end,
        [<<"review">>, <<"review back">>, <<"review back">>, <<"review newer">>, <<"review 2">>, <<"review all">>, <<"!!">>]
    ),

    %% Nothing replayed, no extra restart, no vote cast or changed.
    ?assertEqual(GolemBefore, element(2, uptimerl_registry:lookup_mob(paradox_golem))),
    ?assertEqual(maps:get(restarts, StatsBefore), maps:get(restarts, uptimerl_chronicle:stats())),
    ?assertEqual(maps:get(law_upgrades, StatsBefore), maps:get(law_upgrades, uptimerl_chronicle:stats())),
    ?assertEqual(normal, law_gravity:profile()),
    VoteStateAfter = sys:get_state(uptimerl_vote),
    ?assertEqual(
        maps:get(votes, maps:get(proposal, VoteStateBefore)),
        maps:get(votes, maps:get(proposal, VoteStateAfter))
    ),
    #{room := RoomAfter, coins := CoinsAfter, inventory := InvAfter} = sys:get_state(SPid),
    ?assertEqual({RoomBefore, CoinsBefore, InvBefore}, {RoomAfter, CoinsAfter, InvAfter}),

    ok = quit_client(Partner),
    ok = quit_client(Player).

%% Private text (speech, emotes, shouts, tells, notices, marks, notes, raw
%% command text) must never appear in review; nothing is saved to journal or
%% chronicle; buffer clears on session exit.
t_review_excludes_private_text_and_clears_on_exit(Config) ->
    Port = ?config(port, Config),
    {ok, Player} = connect_and_login(Port, <<"Private">>),
    {ok, Friend} = connect_and_login(Port, <<"Friend">>),

    %% Generate a real world event so review is non-empty, plus every private source.
    _ = cmd(Player, <<"w">>),
    _ = cmd(Player, <<"e">>),
    _ = cmd(Player, <<"say CANARY_SPEECH_99">>),
    _ = cmd(Player, <<"emote CANARY_EMOTE_99">>),
    _ = cmd(Player, <<"shout CANARY_SHOUT_99">>),
    _ = cmd(Friend, <<"tell Private CANARY_TELL_99">>),
    _ = recv_until(Player, <<"CANARY_TELL_99">>, 3000),
    _ = cmd(Player, <<"post CANARY_NOTICE_TITLE | CANARY_NOTICE_BODY">>),
    _ = cmd(Player, <<"leave CANARY_MARK_99">>),
    _ = cmd(Player, <<"note CANARY_NOTE_99">>),
    _ = cmd(Player, <<"CANARY_RAW_CMD_99">>),

    All = cmd(Player, <<"review all">>),
    has(All, <<"Moved east to The Brass Gate.">>),
    Canaries = [
        <<"CANARY_SPEECH_99">>,
        <<"CANARY_EMOTE_99">>,
        <<"CANARY_SHOUT_99">>,
        <<"CANARY_TELL_99">>,
        <<"CANARY_NOTICE_TITLE">>,
        <<"CANARY_NOTICE_BODY">>,
        <<"CANARY_MARK_99">>,
        <<"CANARY_NOTE_99">>,
        <<"CANARY_RAW_CMD_99">>
    ],
    {ok, #{pid := Pid}} = uptimerl_registry:lookup_session(<<"Private">>),
    #{review := RevEntries} = sys:get_state(Pid),
    RevDump = iolist_to_binary(io_lib:format("~p", [RevEntries])),
    lists:foreach(
        fun(Canary) ->
            ?assertEqual({all, Canary, nomatch}, {all, Canary, binary:match(All, Canary)}),
            ?assertEqual({state, Canary, nomatch}, {state, Canary, binary:match(RevDump, Canary)})
        end,
        Canaries
    ),

    %% Nothing about review is recorded in the chronicle.
    ChronicleDump = iolist_to_binary(io_lib:format("~p", [uptimerl_chronicle:recent_events(100)])),
    ?assertEqual(nomatch, binary:match(ChronicleDump, <<"review">>)),

    %% Exit cleanly so the journal is persisted, then verify journal has no review key.
    ok = quit_client(Player),
    wait_until(fun() -> uptimerl_registry:lookup_session(<<"Private">>) =:= error end),
    {ok, SavedJournal} = uptimerl_store:load_journal({local_name, <<"Private">>}),
    ?assertNot(maps:is_key(review, SavedJournal)),
    ?assertNot(maps:is_key(review_idx, SavedJournal)),

    %% Reconnect with the same saved journal: review buffer must start empty.
    {ok, Again} = connect_and_login(Port, <<"Private">>),
    has(cmd(Again, <<"review">>), <<"Nothing in review yet.">>),

    ok = quit_client(Friend),
    ok = quit_client(Again).

%% --- Helpers ---

cmd(Sock, Cmd) ->
    ok = gen_tcp:send(Sock, [Cmd, "\r\nzzmarker\r\n"]),
    recv_until(Sock, <<"zzmarker">>, 5000).

clean_cmd(Out) ->
    case binary:split(Out, <<"Unknown command">>) of
        [Before, _] -> Before;
        [Only] -> Only
    end.

word_count(Bin) ->
    Plain = uptimerl_render:strip_ansi(Bin),
    length(string:lexemes(Plain, " \t\r\n")).

drain_tcp(Sock) ->
    drain_tcp(Sock, <<>>).

drain_tcp(Sock, Acc) ->
    case gen_tcp:recv(Sock, 0, 150) of
        {ok, Chunk} -> drain_tcp(Sock, <<Acc/binary, Chunk/binary>>);
        {error, timeout} -> Acc;
        {error, closed} -> Acc
    end.

in_room(Name, Room) ->
    case uptimerl_registry:lookup_session(Name) of
        {ok, #{room := Room}} -> true;
        _ -> false
    end.

has(Text, Part) ->
    ?assertMatch({Part, _, {_, _}}, {Part, Text, binary:match(Text, Part)}).
