-module(uptimerl_test_client).

%% Shared helpers for the Common Test suites: a small telnet client, world
%% start and stop, and waiting on supervised restarts.

-include_lib("common_test/include/ct.hrl").

-export([
    start_world/0,
    start_world/1,
    try_start_world/1,
    stop_world/0,
    connect_and_login/2,
    send_cmd/2,
    quit_client/1,
    recv_until/3,
    ssl_recv_until/3,
    wait_until/1,
    wait_new_mob_pid/3,
    wait_new_room_pid/3,
    compile_and_load_linger_mod/2
]).

start_world() ->
    start_world([]).

%% Starts a fresh loopback world on a free port. Env overrides the defaults.
start_world(Env) ->
    {ok, _} = try_start_world(Env),
    {ok, {_Ip, Port}} = uptimerl:listen_addr(),
    Port.

try_start_world(Env) ->
    stop_world(),
    _ = application:load(uptimerl),
    Defaults = [
        {listen_ip, {127, 0, 0, 1}},
        {listen_port, 0},
        {profile, retro},
        {tick_ms, 60000}
    ],
    [application:set_env(uptimerl, K, V) || {K, V} <- Defaults ++ Env],
    application:ensure_all_started(uptimerl).

%% Stops the world, drops every setting and reloads the law modules from disk.
stop_world() ->
    _ = application:stop(uptimerl),
    _ = application:unload(uptimerl),
    [application:unset_env(uptimerl, K) || {K, _} <- application:get_all_env(uptimerl)],
    lists:foreach(
        fun(Mod) ->
            _ = code:soft_purge(Mod),
            _ = code:load_file(Mod)
        end,
        uptimerl_law_mgr:law_modules()
    ).

%% Polls for up to five seconds.
wait_until(Fun) ->
    wait_until(Fun, 250).

wait_until(_Fun, 0) ->
    ct:fail(condition_not_reached);
wait_until(Fun, N) ->
    case Fun() of
        true -> ok;
        _ -> timer:sleep(20), wait_until(Fun, N - 1)
    end.

connect_and_login(Port, Name) ->
    {ok, Sock} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {packet, raw}, {active, false}], 3000),
    _ = recv_until(Sock, <<"Enter your name">>, 3000),
    ok = gen_tcp:send(Sock, <<Name/binary, "\r\n">>),
    _ = recv_until(Sock, <<"> ">>, 3000),
    {ok, Sock}.

send_cmd(Sock, Cmd) ->
    gen_tcp:send(Sock, <<Cmd/binary, "\r\n">>).

quit_client(Sock) ->
    ok = send_cmd(Sock, <<"quit">>),
    _ = recv_until(Sock, <<"Goodbye">>, 3000),
    _ = gen_tcp:close(Sock),
    ok.

recv_until(Sock, Needle, TimeoutMs) ->
    Deadline = erlang:monotonic_time(millisecond) + TimeoutMs,
    recv_loop(Sock, Needle, Deadline, <<>>).

recv_loop(Sock, Needle, Deadline, Acc) ->
    case binary:match(Acc, Needle) of
        nomatch ->
            Rem = Deadline - erlang:monotonic_time(millisecond),
            case Rem =< 0 of
                true ->
                    ct:fail({timeout_waiting_for, Needle, got, Acc});
                false ->
                    case gen_tcp:recv(Sock, 0, min(Rem, 500)) of
                        {ok, Chunk} ->
                            recv_loop(Sock, Needle, Deadline, <<Acc/binary, Chunk/binary>>);
                        {error, timeout} ->
                            recv_loop(Sock, Needle, Deadline, Acc);
                        {error, closed} ->
                            Acc
                    end
            end;
        _ ->
            Acc
    end.

ssl_recv_until(Sock, Needle, TimeoutMs) ->
    Deadline = erlang:monotonic_time(millisecond) + TimeoutMs,
    ssl_recv_loop(Sock, Needle, Deadline, <<>>).

ssl_recv_loop(Sock, Needle, Deadline, Acc) ->
    case binary:match(Acc, Needle) of
        nomatch ->
            Rem = Deadline - erlang:monotonic_time(millisecond),
            case Rem =< 0 of
                true ->
                    ct:fail({timeout_waiting_for_ssl, Needle, got, Acc});
                false ->
                    case ssl:recv(Sock, 0, min(Rem, 500)) of
                        {ok, Chunk} ->
                            ssl_recv_loop(Sock, Needle, Deadline, <<Acc/binary, Chunk/binary>>);
                        {error, timeout} ->
                            ssl_recv_loop(Sock, Needle, Deadline, Acc);
                        {error, closed} ->
                            Acc
                    end
            end;
        _ ->
            Acc
    end.

wait_new_mob_pid(MobId, OldPid, 0) ->
    ct:fail({mob_did_not_restart, MobId, OldPid});
wait_new_mob_pid(MobId, OldPid, Attempts) ->
    case uptimerl_registry:lookup_mob(MobId) of
        {ok, NewPid} when NewPid =/= OldPid ->
            NewPid;
        _ ->
            timer:sleep(50),
            wait_new_mob_pid(MobId, OldPid, Attempts - 1)
    end.

wait_new_room_pid(RoomId, OldPid, 0) ->
    ct:fail({room_did_not_restart, RoomId, OldPid});
wait_new_room_pid(RoomId, OldPid, Attempts) ->
    case uptimerl_registry:lookup_room(RoomId) of
        {ok, NewPid} when NewPid =/= OldPid ->
            NewPid;
        _ ->
            timer:sleep(50),
            wait_new_room_pid(RoomId, OldPid, Attempts - 1)
    end.

compile_and_load_linger_mod(Mod, Vsn) ->
    Src = io_lib:format(
        "-module(~p).\n"
        "-export([vsn/0, profile/0, describe/0, announcement/0, hold/0]).\n"
        "vsn() -> ~p.\n"
        "profile() -> linger.\n"
        "describe() -> <<\"test\">>.\n"
        "announcement() -> <<\"test\">>.\n"
        "hold() -> receive stop -> ok after 100 -> hold() end.\n",
        [Mod, Vsn]
    ),
    {ok, Toks, _} = erl_scan:string(lists:flatten(Src)),
    Forms = parse_forms(Toks, [], []),
    {ok, Mod, Bin} = compile:forms(Forms, []),
    {module, Mod} = code:load_binary(Mod, atom_to_list(Mod) ++ ".beam", Bin),
    ok.

parse_forms([], [], Acc) ->
    lists:reverse(Acc);
parse_forms([{dot, _} = Dot | Rest], Cur, Acc) ->
    {ok, Form} = erl_parse:parse_form(lists:reverse([Dot | Cur])),
    parse_forms(Rest, [], [Form | Acc]);
parse_forms([Tok | Rest], Cur, Acc) ->
    parse_forms(Rest, [Tok | Cur], Acc).
