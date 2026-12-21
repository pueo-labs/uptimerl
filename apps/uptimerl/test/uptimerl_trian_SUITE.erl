-module(uptimerl_trian_SUITE).

%% #4: a player can see what a proposed rule would do, and looking changes
%% nothing anywhere in the running world.

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-import(uptimerl_test_client, [connect_and_login/2, send_cmd/2, quit_client/1, recv_until/3]).

-export([all/0, init_per_testcase/2, end_per_testcase/2]).
-export([t_looking_changes_nothing/1, t_rule_stays_unapplied/1]).

all() ->
    [t_looking_changes_nothing, t_rule_stays_unapplied].

init_per_testcase(_TC, Config) ->
    [{port, uptimerl_test_client:start_world()} | Config].

end_per_testcase(_TC, _Config) ->
    uptimerl_test_client:stop_world().

t_looking_changes_nothing(Config) ->
    Port = ?config(port, Config),
    {ok, Reader} = connect_and_login(Port, <<"Reader">>),
    {ok, Bystander} = connect_and_login(Port, <<"Bystander">>),
    %% Let the arrival notices drain, then watch for silence.
    _ = recv_until(Reader, <<"Bystander">>, 3000),
    _ = gen_tcp:recv(Bystander, 0, 200),
    Before = world(),
    ok = send_cmd(Reader, <<"trian">>),
    Out = recv_until(Reader, <<"Nothing was changed">>, 3000),
    ?assertEqual(Before, world()),
    ?assertEqual({error, timeout}, gen_tcp:recv(Bystander, 0, 300)),
    [?assertMatch({T, {_, _}}, {T, binary:match(Out, T)})
     || T <- [<<"DIFFERENT">>, <<"the climb is steep">>, <<"SAME">>]],
    ok = quit_client(Reader),
    ok = quit_client(Bystander).

%% The proposed rule would refuse this climb. The real one still allows it.
t_rule_stays_unapplied(Config) ->
    {ok, Sock} = connect_and_login(?config(port, Config), <<"Climber">>),
    ok = send_cmd(Sock, <<"trian">>),
    _ = recv_until(Sock, <<"Nothing was changed">>, 3000),
    {ok, #{pid := Pid}} = uptimerl_registry:lookup_session(<<"Climber">>),
    Limit = law_gravity:max_carry(),
    _ = sys:replace_state(Pid, fun(S) -> S#{inventory := lists:duplicate(Limit div 2 + 1, light_item())} end),
    ok = send_cmd(Sock, <<"up">>),
    _ = recv_until(Sock, <<"Relay Tower">>, 3000),
    ok = quit_client(Sock).

light_item() ->
    %% Unknown items count as one stone each.
    test_pebble.

%% Everything a command could disturb. Typing anything at all changes the
%% typist's own history, parser and rate limit, so only those are left out.
world() ->
    Servers = [uptimerl_chronicle, uptimerl_store, uptimerl_law_mgr, uptimerl_clock, uptimerl_registry],
    #{
        servers => [{S, sys:get_state(S)} || S <- Servers],
        rooms => [{Id, sys:get_state(room(Id))} || #{id := Id} <- uptimerl_world_data:rooms()],
        mobs => [{Id, uptimerl_registry:lookup_mob(Id)} || #{id := Id} <- uptimerl_world_data:mobs()],
        laws => [{M, M:module_info(md5)} || M <- uptimerl_law_mgr:law_modules()],
        sessions => lists:sort([player(Name) || #{name := Name} <- uptimerl_registry:who()]),
        who => lists:sort(uptimerl_registry:who())
    }.

room(Id) ->
    {ok, Pid} = uptimerl_registry:lookup_room(Id),
    Pid.

player(Name) ->
    {ok, #{pid := Pid}} = uptimerl_registry:lookup_session(Name),
    {Name, Pid, maps:without([history, telnet, tokens, refilled_at, last_input_at], sys:get_state(Pid))}.
