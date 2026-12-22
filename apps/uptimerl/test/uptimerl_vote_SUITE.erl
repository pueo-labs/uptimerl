-module(uptimerl_vote_SUITE).

%% Votes in the Law Hall, played by real sessions over real sockets.

-include_lib("stdlib/include/assert.hrl").

-import(uptimerl_test_client, [
    start_world/1, stop_world/0, connect_and_login/2, send_cmd/2, recv_until/3, quit_client/1, wait_until/1
]).

-export([all/0, init_per_testcase/2, end_per_testcase/2]).
-export([
    t_three_people_change_a_law/1,
    t_more_against_than_for/1,
    t_nobody_answers/1,
    t_leaving_takes_the_vote_along/1,
    t_disconnecting_takes_the_vote_along/1,
    t_two_must_agree/1,
    t_law_manager_restart_mid_vote/1,
    t_vote_process_restart_cancels/1,
    t_switched_off/1,
    t_withdraw/1,
    t_refusals_say_what_works/1,
    t_nothing_is_written_down/1,
    t_the_world_is_told_once/1,
    t_switching_off_outlives_the_config/1,
    t_every_preset_can_be_previewed/1
]).

all() ->
    [F || {F, 1} <- ?MODULE:module_info(exports), lists:prefix("t_", atom_to_list(F))].

init_per_testcase(TC, Config) ->
    Env =
        case lists:member(TC, [t_nobody_answers, t_leaving_takes_the_vote_along, t_disconnecting_takes_the_vote_along]) of
            true -> [{law_vote_ms, 1500}];
            false -> []
        end,
    [{port, start_world(Env)} | Config].

end_per_testcase(_TC, _Config) ->
    stop_world().

t_three_people_change_a_law(Config) ->
    [A, B, C] = hall(Config, [<<"Ada">>, <<"Bo">>, <<"Cy">>]),
    ok = send_cmd(C, <<"mode reader">>),
    {ok, Elsewhere} = connect_and_login(proplists:get_value(port, Config), <<"Di">>),
    say(A, <<"propose gravity low_g">>),
    [begin
        Shown = recv_until(S, <<"You have 60 seconds.">>, 5000),
        has(Shown, <<"Ada proposes a change of law: gravity low_g.">>),
        has(Shown, <<"Stones you can carry: 24 now, 48 after.">>)
     end || S <- [B, C]],
    _ = recv_until(Elsewhere, <<"are voting on gravity low_g. Join them">>, 3000),
    ?assertEqual(1, law_gravity:vsn()),
    say(B, <<"vote no">>),
    _ = recv_until(B, <<"You vote no.">>, 3000),
    say(C, <<"vote yes">>),
    [has(recv_until(S, <<"propose the way back">>, 5000), <<"The vote carried (2 for, 1 against): gravity low_g.">>)
     || S <- [A, B, C]],
    ?assertEqual({2, low_g}, {law_gravity:vsn(), law_gravity:profile()}),
    ?assertMatch(#{law_upgrades := 1}, uptimerl_chronicle:stats()),
    %% However many connections one person has, laws cannot be flipped quickly.
    say(B, <<"propose gravity normal">>),
    _ = recv_until(B, <<"A law has only just changed. Live with it for 60 seconds first.">>, 3000),
    %% After that the way back is open to anyone.
    application:set_env(uptimerl, law_vote_settle_ms, 0),
    say(B, <<"propose gravity normal">>),
    _ = recv_until(A, <<"You have 60 seconds.">>, 5000),
    say(A, <<"vote yes">>),
    say(C, <<"vote yes">>),
    _ = recv_until(A, <<"The vote carried (3 for, 0 against)">>, 5000),
    ?assertEqual(normal, law_gravity:profile()).

t_more_against_than_for(Config) ->
    [A, B] = hall(Config, [<<"Ada">>, <<"Bo">>]),
    open(A, B),
    say(B, <<"vote yes">>),
    _ = recv_until(A, <<"The vote carried">>, 5000),
    application:set_env(uptimerl, law_vote_settle_ms, 0),
    say(A, <<"propose weather amber_fog">>),
    _ = recv_until(B, <<"You have 60 seconds.">>, 5000),
    say(B, <<"vote no">>),
    _ = recv_until(A, <<"turned down (1 for, 1 against). Nothing changed.">>, 5000),
    ?assertEqual(1, law_weather:vsn()),
    say(A, <<"propose weather amber_fog">>),
    _ = recv_until(A, <<"Let others go first">>, 3000),
    say(B, <<"propose weather amber_fog">>),
    _ = recv_until(A, <<"Bo proposes">>, 5000).

t_nobody_answers(Config) ->
    [A, B] = hall(Config, [<<"Ada">>, <<"Bo">>]),
    open(A, B),
    _ = recv_until(B, <<"The proposal lapsed">>, 5000),
    unchanged().

t_leaving_takes_the_vote_along(Config) ->
    [A, B, _C] = hall(Config, [<<"Ada">>, <<"Bo">>, <<"Cy">>]),
    open(A, B),
    say(B, <<"vote yes">>),
    _ = recv_until(B, <<"You vote yes">>, 3000),
    say(B, <<"west">>),
    _ = recv_until(A, <<"The proposal lapsed">>, 5000),
    unchanged().

t_disconnecting_takes_the_vote_along(Config) ->
    [A, B, _C] = hall(Config, [<<"Ada">>, <<"Bo">>, <<"Cy">>]),
    open(A, B),
    say(B, <<"vote yes">>),
    _ = recv_until(B, <<"You vote yes">>, 3000),
    quit_client(B),
    _ = recv_until(A, <<"The proposal lapsed">>, 5000),
    unchanged().

%% The proposer cannot win alone when everyone else walks out.
t_two_must_agree(Config) ->
    [A, B] = hall(Config, [<<"Ada">>, <<"Bo">>]),
    open(A, B),
    say(B, <<"west">>),
    _ = recv_until(B, <<"Brass Gate">>, 3000),
    say(A, <<"vote yes">>),
    timer:sleep(1200),
    ?assertMatch({open, _, _}, uptimerl_vote:standing()),
    unchanged().

t_law_manager_restart_mid_vote(Config) ->
    [A, B] = hall(Config, [<<"Ada">>, <<"Bo">>]),
    open(A, B),
    Old = whereis(uptimerl_law_mgr),
    exit(Old, kill),
    say(B, <<"vote yes">>),
    _ = recv_until(A, <<"The vote carried">>, 8000),
    ?assertEqual(low_g, law_gravity:profile()),
    ?assertNotEqual(Old, whereis(uptimerl_law_mgr)).

t_vote_process_restart_cancels(Config) ->
    [A, B] = hall(Config, [<<"Ada">>, <<"Bo">>]),
    open(A, B),
    Old = whereis(uptimerl_vote),
    exit(Old, kill),
    wait_until(fun() -> is_pid(whereis(uptimerl_vote)) andalso whereis(uptimerl_vote) =/= Old end),
    say(B, <<"vote yes">>),
    _ = recv_until(B, <<"Nothing is being voted on">>, 3000),
    unchanged(),
    open(A, B).

t_switched_off(Config) ->
    [A, B] = hall(Config, [<<"Ada">>, <<"Bo">>]),
    open(A, B),
    ok = uptimerl:votes(false),
    _ = recv_until(B, <<"Votes were switched off">>, 3000),
    say(B, <<"propose gravity low_g">>),
    _ = recv_until(B, <<"switched off in this world">>, 3000),
    unchanged(),
    ok = uptimerl:votes(true),
    open(B, A).

t_withdraw(Config) ->
    [A, B] = hall(Config, [<<"Ada">>, <<"Bo">>]),
    open(A, B),
    ?assertEqual({error, not_yours}, uptimerl_vote:withdraw(guest)),
    say(A, <<"withdraw">>),
    _ = recv_until(B, <<"The proposal was withdrawn">>, 3000),
    open(B, A),
    ?assertEqual(ok, uptimerl_vote:withdraw(host)),
    unchanged().

t_refusals_say_what_works(Config) ->
    {ok, A} = connect_and_login(proplists:get_value(port, Config), <<"Ada">>),
    say(A, <<"propose gravity low_g">>),
    _ = recv_until(A, <<"in the Law Hall, east of the Brass Gate">>, 3000),
    say(A, <<"east">>),
    _ = recv_until(A, <<"Exits">>, 3000),
    [begin say(A, Line), _ = recv_until(A, Said, 3000) end || {Line, Said} <- [
        {<<"propose">>, <<"Example: propose gravity low_g">>},
        {<<"propose gravity">>, <<"Example: propose gravity low_g">>},
        {<<"propose moon cheese">>, <<"Example: propose gravity low_g">>},
        {<<"propose gravity low_g">>, <<"at least two people">>},
        {<<"vote">>, <<"Nothing is being voted on">>},
        {<<"vote yes">>, <<"Nothing is being voted on">>},
        {<<"withdraw">>, <<"Nothing is being voted on">>}
    ]],
    [B] = hall(Config, [<<"Bo">>]),
    say(A, <<"propose gravity normal">>),
    _ = recv_until(A, <<"That is the law already">>, 3000),
    open(A, B),
    say(B, <<"propose weather amber_fog">>),
    _ = recv_until(B, <<"One proposal at a time">>, 3000),
    say(B, <<"west">>),
    _ = recv_until(B, <<"Exits">>, 3000),
    say(B, <<"vote yes">>),
    _ = recv_until(B, <<"The Law Hall is voting on gravity low_g">>, 3000).

%% The record has the change, and nothing about the people or the count.
t_nothing_is_written_down(Config) ->
    [A, B] = hall(Config, [<<"Ada">>, <<"Bo">>]),
    open(A, B),
    say(B, <<"vote yes">>),
    _ = recv_until(A, <<"The vote carried">>, 5000),
    Written = iolist_to_binary(io_lib:format("~p", [[uptimerl_chronicle:recent_events(100), uptimerl_chronicle:law_ledger()]])),
    [?assertEqual({Word, nomatch}, {Word, re:run(Written, Word, [caseless])}) || Word <- ["propos", "vote", "ballot"]],
    ?assertMatch(#{proposal := none}, sys:get_state(uptimerl_vote)).

%% Coming back under new names to propose again does not flood other rooms.
t_the_world_is_told_once(Config) ->
    [A, B] = hall(Config, [<<"Ada">>, <<"Bo">>]),
    {ok, Elsewhere} = connect_and_login(proplists:get_value(port, Config), <<"Di">>),
    open(A, B),
    _ = recv_until(Elsewhere, <<"are voting on">>, 3000),
    say(A, <<"withdraw">>),
    _ = recv_until(B, <<"withdrawn">>, 3000),
    say(B, <<"propose gravity low_g">>),
    _ = recv_until(A, <<"Bo proposes">>, 3000),
    say(Elsewhere, <<"zzmarker">>),
    ?assertEqual(nomatch, binary:match(recv_until(Elsewhere, <<"zzmarker">>, 3000), <<"are voting on">>)).

%% A live upgrade reads the settings from the config again.
t_switching_off_outlives_the_config(_Config) ->
    ok = uptimerl:votes(false),
    application:unset_env(uptimerl, law_votes),
    ?assertNot(uptimerl_vote:enabled()),
    %% The next start asks the config again.
    _ = start_world([]),
    ?assert(uptimerl_vote:enabled()).

t_every_preset_can_be_previewed(_Config) ->
    [begin
        {ok, Lines} = uptimerl_law_mgr:preview(Mod, P),
        ct:pal("~s ~s: ~s", [Mod, P, lists:join(" ", Lines)]),
        case Mod:profile() of
            P -> ?assertEqual({Mod, P, [<<"Nothing differs in the examples tried.">>]}, {Mod, P, Lines});
            _ -> [?assertMatch({_, _}, binary:match(L, <<" now, ">>)) || L <- Lines]
        end
     end || Mod <- uptimerl_law_mgr:law_modules(), P <- uptimerl_law_compiler:presets(Mod)],
    ?assertEqual(false, code:is_loaded(uptimerl_law_candidate)).

%% --- Helpers ---

hall(Config, Names) ->
    [begin
        {ok, S} = connect_and_login(proplists:get_value(port, Config), Name),
        say(S, <<"east">>),
        _ = recv_until(S, <<"Exits">>, 3000),
        wait_until(fun() ->
            lists:any(fun(#{name := N, room := R}) -> N =:= Name andalso R =:= archive_hall end, uptimerl_registry:who())
        end),
        S
     end || Name <- Names].

open(Proposer, Other) ->
    say(Proposer, <<"propose gravity low_g">>),
    wait_until(fun() -> uptimerl_vote:standing() =/= none end),
    _ = recv_until(Other, <<"You have ">>, 5000),
    ok.

say(S, Line) -> ok = send_cmd(S, Line).

unchanged() -> ?assertEqual({1, normal}, {law_gravity:vsn(), law_gravity:profile()}).

has(Text, Part) -> ?assertMatch({Part, _, {_, _}}, {Part, Text, binary:match(Text, Part)}).
