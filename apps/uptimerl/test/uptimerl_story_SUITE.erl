-module(uptimerl_story_SUITE).

%% The residents: what they remember, what they forget, and the off switch.

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-export([all/0, init_per_testcase/2, end_per_testcase/2]).
-export([
    t_giving_the_key_back_is_noticed/1,
    t_the_switch_really_stops_something/1,
    t_the_switch_cannot_wear_out_a_region/1,
    t_nothing_turns_without_a_key/1,
    t_residents_remember_until_rebuilt/1,
    t_rebuilt_residents_speak_for_themselves/1,
    t_every_topic_has_an_answer/1,
    t_every_quoted_command_is_real/1,
    t_everything_said_is_plain_text/1,
    t_new_words_reach_a_running_world/1
]).

-import(uptimerl_test_client, [start_world/0, stop_world/0, connect_and_login/2, recv_until/3, wait_until/1, wait_new_mob_pid/3]).

-define(DOWN_TO_THE_DRAGON, <<"s; e; s; d; s; s">>).

all() ->
    [F || {F, 1} <- ?MODULE:module_info(exports), lists:prefix("t_", atom_to_list(F))].

init_per_testcase(_TC, Config) ->
    [{port, start_world()} | Config].

end_per_testcase(_TC, _Config) ->
    stop_world().

%% The key is an off switch, and each of them has a view on what was done with it.
t_giving_the_key_back_is_noticed(Config) ->
    {Sock, _} = visitor(Config, <<"Giver">>),
    hold(<<"Giver">>, [harmonic_key]),
    has(cmd(Sock, <<"examine key">>), <<"OFF">>),
    _ = cmd(Sock, ?DOWN_TO_THE_DRAGON),
    Offer = cmd(Sock, <<"talk vaelith">>),
    has(Offer, <<"give key vaelith">>),
    has(Offer, <<"Or you could turn it">>),
    has(cmd(Sock, <<"ask vaelith key">>), <<"turns the Kiln off">>),
    {ok, Dragon} = uptimerl_registry:lookup_mob(vaelith),
    Given = cmd(Sock, <<"give key vaelith">>),
    has(Given, <<"That was the off switch, Giver">>),
    has(Given, <<"Title earned: Keeper of the Loom">>),
    ?assertEqual({ok, Dragon}, uptimerl_registry:lookup_mob(vaelith)),
    has(cmd(Sock, <<"n; n; u; n; w; w; talk vex">>), <<"I made the OFF SWITCH?">>),
    has(cmd(Sock, <<"e; n; w; talk mara">>), <<"I could have had a WEEKEND.">>).

%% One process stops, another takes over, and the time in between was measured.
t_the_switch_really_stops_something(Config) ->
    {Sock, Session} = visitor(Config, <<"Tryer">>),
    {Witness, _} = visitor(Config, <<"Witness">>),
    hold(<<"Tryer">>, [harmonic_key]),
    has(cmd(Sock, <<"use key">>), <<"doesn't fit anything here">>),
    _ = cmd(Sock, ?DOWN_TO_THE_DRAGON),
    {ok, Dragon} = uptimerl_registry:lookup_mob(vaelith),
    Out = cmd(Sock, <<"turn key">>),
    has(Out, <<"The Kiln stops.">>),
    {match, [Ms]} = re:run(Out, "It was off for less than ([0-9]+) ms", [{capture, all_but_first, binary}]),
    ?assert(binary_to_integer(Ms) =< 1000),
    has(Out, <<"Title earned: The One Who Tried the Switch">>),
    ?assertNotEqual({ok, Dragon}, uptimerl_registry:lookup_mob(vaelith)),
    ?assertEqual(2, uptimerl_chronicle:incarnation(mob, vaelith)),
    ?assertMatch({ok, #{pid := Session}}, uptimerl_registry:lookup_session(<<"Tryer">>)),
    _ = recv_until(Witness, <<"Tryer is standing next to it">>, 3000),
    has(cmd(Sock, <<"chronicle">>), <<"Tryer switched the Kiln off.">>),
    ?assertEqual(nomatch, binary:match(cmd(Sock, <<"inventory">>), <<"harmonic key">>)),
    %% The quest is still there for whoever brings the next key back.
    ?assertEqual(nomatch, binary:match(cmd(Sock, <<"quests">>), <<"Vaelith):           completed">>)),
    has(cmd(Sock, <<"talk vaelith">>), <<"this one tried the switch">>).

t_the_switch_cannot_wear_out_a_region(Config) ->
    {Sock, _} = visitor(Config, <<"Hoarder">>),
    hold(<<"Hoarder">>, lists:duplicate(12, harmonic_key)),
    Region = whereis(uptimerl_region_sup_cinder_vaults),
    _ = cmd(Sock, ?DOWN_TO_THE_DRAGON),
    [_ = cmd(Sock, <<"turn key">>) || _ <- lists:seq(1, 11)],
    has(cmd(Sock, <<"turn key">>), <<"The lock is still warm">>),
    ?assertEqual(Region, whereis(uptimerl_region_sup_cinder_vaults)),
    ?assertEqual(2, uptimerl_chronicle:incarnation(mob, vaelith)).

t_nothing_turns_without_a_key(Config) ->
    {Sock, _} = visitor(Config, <<"Empty">>),
    has(cmd(Sock, <<"turn key">>), <<"nothing to turn here">>),
    _ = cmd(Sock, ?DOWN_TO_THE_DRAGON),
    has(cmd(Sock, <<"turn key">>), <<"you haven't got one">>),
    has(cmd(Sock, <<"turn valve">>), <<"Turn what?">>),
    ?assertEqual({error, no_switch}, uptimerl_mob:switch_off(mara, <<"Empty">>)),
    ?assertEqual(1, uptimerl_chronicle:incarnation(mob, vaelith)).

%% The same question gets another answer, until the one who heard it is replaced.
t_residents_remember_until_rebuilt(_Config) ->
    Talk = fun(Who) -> {ok, Said, _} = uptimerl_mob:talk(vex, Who, #{}), Said end,
    First = Talk(<<"Ada">>),
    Second = Talk(<<"Ada">>),
    ?assertNotEqual(First, Second),
    ?assertEqual(First, Talk(<<"Bo">>)),
    %% More visitors than anyone could remember.
    _ = [Talk(integer_to_binary(N)) || N <- lists:seq(1, 1000)],
    {ok, Vex} = uptimerl_registry:lookup_mob(vex),
    {_, #{met := Met}} = sys:get_state(Vex),
    ?assert(map_size(Met) =< 200),
    _ = Talk(<<"Ada">>),
    ok = uptimerl:poke_crash(vex),
    _ = wait_new_mob_pid(vex, Vex, 40),
    ?assertEqual(First, Talk(<<"Ada">>)).

t_rebuilt_residents_speak_for_themselves(Config) ->
    {Sock, _} = visitor(Config, <<"Reader">>),
    _ = cmd(Sock, <<"e">>),
    ok = uptimerl:poke_crash(wren),
    _ = recv_until(Sock, <<"Did I MISS it?">>, 3000),
    _ = cmd(Sock, <<"w; s; w">>),
    ok = gen_tcp:send(Sock, <<"poke golem\r\n">>),
    Out = recv_until(Sock, <<"HELLO">>, 3000),
    has(Out, <<"ONE DIVIDED BY ZERO. EASY. IT IS">>),
    has(Out, <<"reconstructed by the Loom [incarnation #2">>),
    has(cmd(Sock, <<"ask golem number">>), <<"MY SCORE IS 2">>).

t_every_topic_has_an_answer(_Config) ->
    [begin
        ?assertMatch({Id, T, {ok, _}}, {Id, T, uptimerl_mob:ask(Id, T)}),
        ?assertMatch({Id, T, {ok, _}}, {Id, T, uptimerl_mob:ask(Id, <<"about the ", T/binary, "?">>)})
     end || #{id := Id} <- uptimerl_world_data:mobs(), T <- uptimerl_story:topics(Id), T =/= <<"old code">>],
    ?assertMatch({ok, _}, uptimerl_mob:ask(vaelith, <<"old code">>)),
    ?assertMatch({ok, <<"There's a pause", _/binary>>}, uptimerl_mob:ask(vaelith, <<"how are you?">>)),
    ?assertMatch({unknown_topic, [_ | _]}, uptimerl_mob:ask(mara, <<"pizza">>)).

%% Whoever tells a player what to type has to be right.
t_every_quoted_command_is_real(_Config) ->
    Told = [Text || {_, Text} <- everything()],
    Found = [C || Text <- Told, {match, Cs} <- [re:run(Text, "(?:'|poke |type: |Type |\\()((?:poke|give|get|buy|light|turn|ring|use|rest|attack|ask|drop|weigh|attune|recipes|laws|hint|help)(?: [a-z]+){0,2})", [global, {capture, all_but_first, binary}])], [C] <- Cs],
    %% The pattern has to be finding them for the check to mean anything.
    ?assertEqual([], [<<"poke golem">>, <<"give coil vex">>, <<"turn key">>, <<"light lantern">>, <<"use oil">>, <<"hint">>] -- Found),
    [?assertNotMatch({C, {unknown, _, _}}, {C, uptimerl_cmd:parse(C, #{})}) || C <- Found].

%% It is read aloud, drawn in 40 columns and sent over plain Telnet.
t_everything_said_is_plain_text(_Config) ->
    [begin
        ?assertEqual({From, []}, {From, [C || <<C>> <= Text, C < 32 orelse C > 126]}),
        ?assertMatch({From, true}, {From, byte_size(Text) < 760})
     end || {From, Text} <- everything()].

%% Rooms and creatures were started with the old words, and must not keep them.
t_new_words_reach_a_running_world(_Config) ->
    {ok, Room} = uptimerl_registry:lookup_room(hearth_tavern),
    {ok, Mara} = uptimerl_registry:lookup_mob(mara),
    _ = sys:replace_state(Room, fun(S) -> S#{desc := <<"words from an earlier release">>} end),
    _ = sys:replace_state(Mara, fun({Name, D}) -> {Name, D#{desc := <<"words from an earlier release">>}} end),
    {ok, #{desc := RoomNow}} = uptimerl_world_data:room_spec(hearth_tavern),
    {ok, #{desc := MaraNow}} = uptimerl_world_data:mob_spec(mara),
    ?assertMatch({ok, #{desc := RoomNow}}, uptimerl_room:look(hearth_tavern, false)),
    ?assertMatch({ok, #{desc := MaraNow}}, uptimerl_mob:info(mara)).

%% --- Helpers ---

%% Everything a resident can say, in every situation that changes what they say.
everything() ->
    Mobs = [Id || #{id := Id} <- uptimerl_world_data:mobs()],
    Situations = [
        #{player => <<"Ada">>, visits => V, incarnation => Inc, tavern => T, seam => S, crown => C,
          witnessed_seam => W, deeds => D, title => Title, has_key => Key, has_coil => Coil}
        || V <- [1, 2, 3, 4, 9], Inc <- [1, 7], T <- [not_started, active, completed], S <- [not_started, active, completed],
           C <- [not_started, active, completed], W <- [true, false], D <- [[], [dragon_friend], [dragon_slayer]],
           Title <- [<<"Traveler">>, uptimerl_story:title(keeper), uptimerl_story:title(switched_off)],
           {Key, Coil} <- [{false, false}, {true, false}, {false, true}]
    ],
    Talk = [{{talk, M}, uptimerl_story:talk(M, F)} || M <- Mobs, F <- Situations],
    Ask = [{{ask, M, T}, element(2, {ok, _} = uptimerl_story:ask(M, T))} || M <- Mobs, T <- uptimerl_story:topics(M)],
    Alone = [{{F, M, N}, Line} || M <- Mobs, F <- [returned, idle], N <- lists:seq(1, 8), Line <- [uptimerl_story:F(M, N)], Line =/= none],
    Laws = [{{law, M, Mod, P}, Line} || M <- Mobs, Mod <- [law_gravity, law_weather, law_combat, law_economy, law_speech, law_time],
        P <- uptimerl_law_compiler:presets(Mod), Line <- [uptimerl_story:law_changed(M, Mod, 3, P)], Line =/= none],
    Notices = [{{notice, T}, B} || #{title := T, body := B} <- uptimerl_story:first_notices()],
    World = [{Id, D} || #{id := Id, desc := D} <- uptimerl_world_data:rooms() ++ uptimerl_world_data:mobs() ++ maps:values(uptimerl_world_data:items())],
    Heckles = [{{heckle, N}, uptimerl_story:heckle(N)} || N <- lists:seq(0, 5)],
    lists:usort(Talk) ++ Ask ++ Alone ++ Laws ++ Notices ++ World ++ Heckles.

visitor(Config, Name) ->
    {ok, Sock} = connect_and_login(?config(port, Config), Name),
    {ok, #{pid := Session}} = uptimerl_registry:lookup_session(Name),
    {Sock, Session}.

%% Puts things in a pack without the walk for them.
hold(Name, Items) ->
    {ok, #{pid := Session}} = uptimerl_registry:lookup_session(Name),
    [Session ! {receive_item, <<"A friend">>, I} || I <- Items],
    wait_until(fun() -> length(maps:get(inventory, sys:get_state(Session))) >= length(Items) end).

cmd(Sock, Line) ->
    ok = gen_tcp:send(Sock, [Line, "\r\nzzmarker\r\n"]),
    binary:replace(recv_until(Sock, <<"zzmarker">>, 8000), <<"\r\n">>, <<" ">>, [global]).

has(Out, Words) ->
    ?assertMatch({Words, _, {_, _}}, {Words, Out, binary:match(Out, Words)}).
