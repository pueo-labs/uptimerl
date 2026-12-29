-module(uptimerl_ssh).

%% The opt-in ssh profile: players join with an ordinary SSH client.
%%
%% OTP's ssh application does the protocol. This module decides what it may do.
%% One connection carries one channel, and a channel can only hold a game
%% session. There is no Erlang shell, command, subsystem or forwarding to reach.
%%
%%   door    one plain process per connection. Runs the handshake, closes a
%%           connection that never starts to play, and ends it afterwards.
%%   bridge  the channel process inside ssh. Hands input to the line process,
%%           one piece at a time. The line writes to the channel itself and
%%           keeps the SSH connection open across abnormal session crashes.

-include("uptimerl.hrl").

-behaviour(ssh_server_channel).
-behaviour(ssh_server_key_api).

-export([ready/1, fingerprint/0, fingerprint/1, known_hosts_line/3, admit/1]).
-export([open/1, next/1, send/2, connection_info/1, owner/1]).
-export([new/0, terminal/2, feed/2]).
-export([door/0, door_open/3]).
-export([connected/3, any_guest/2, no_log/1, skip/2]).
-export([host_key/2, is_auth_key/3]).
-export([init/1, handle_msg/2, handle_ssh_msg/2, terminate/2]).

-export_type([link/0, terminal/0]).
-type link() :: {ssh, Connection :: ssh:connection_ref(), ssh:channel_id(), Bridge :: pid(), Door :: pid()}.
-type terminal() :: #{
    pty := boolean(),
    width := pos_integer(),
    height := pos_integer(),
    ttype := binary(),
    line := binary(),
    cr := boolean(),
    escape := none | escape | csi | ss3
}.

-define(KEX, 'mlkem768x25519-sha256').
%% The name a player connects as to offer a key for their journal.
-define(JOURNAL_USER, "journal").
%% From connecting to the end of the login. OpenSSH may be waiting for the
%% player to compare the host key, so this is not shorter.
-define(LOGIN_MS, 60000).
%% From login to asking for a session, and from leaving to hanging up.
-define(START_MS, 10000).
-define(LEAVE_MS, 3000).
-define(SEND_MS, 5000).

%% --- Setup ---

%% Whether this build and this directory can serve the profile, or what to fix.
-spec ready(file:filename()) -> ok | {error, binary()}.
ready(Dir) ->
    case code:ensure_loaded(ssh) of
        {module, _} ->
            case lists:member(?KEX, proplists:get_value(kex, ssh:default_algorithms(), [])) of
                true ->
                    case fingerprint(Dir) of
                        {ok, _} ->
                            ok;
                        {error, _} ->
                            {error, unicode:characters_to_binary(io_lib:format(
                                "No usable SSH host key in ~ts. Create one with 'bin/uptimerl setup ssh' in a release, "
                                "or 'escript tools/identity.escript data/identity ssh' in a checkout.", [Dir]))}
                    end;
                false ->
                    {error, <<"This Erlang build cannot negotiate mlkem768x25519-sha256. Install Erlang/OTP 29 with OpenSSL 3.5 or newer. The server will not fall back to a weaker key exchange.">>}
            end;
        {error, _} ->
            {error, <<"This Erlang installation has no ssh application.">>}
    end.

-spec fingerprint() -> string().
fingerprint() ->
    {ok, Fingerprint} = fingerprint(dir()),
    Fingerprint.

%% The form OpenSSH shows, such as SHA256:0Vv...
-spec fingerprint(file:filename()) -> {ok, string()} | {error, term()}.
fingerprint(Dir) ->
    maybe
        {ok, Private} ?= host_key('ssh-ed25519', [{system_dir, Dir}]),
        {ok, ssh:hostkey_fingerprint(sha256, uptimerl_identity:public(Private))}
    end.

%% A ready-to-verify known_hosts line so guests can authenticate the host on
%% first use without trusting on first sight.
-spec known_hosts_line(file:filename(), string(), inet:port_number()) -> {ok, string()} | {error, term()}.
known_hosts_line(Dir, Host, Port) ->
    maybe
        {ok, Private} ?= host_key('ssh-ed25519', [{system_dir, Dir}]),
        Pub = uptimerl_identity:public(Private),
        Encoded = string:trim(binary_to_list(ssh_file:encode([{Pub, []}], openssh_key))),
        HostSpec =
            case Port of
                22 -> Host;
                _ -> lists:flatten(io_lib:format("[~s]:~p", [Host, Port]))
            end,
        {ok, HostSpec ++ " " ++ Encoded}
    end.

dir() ->
    application:get_env(uptimerl, identity_dir, "data/identity").

options(Door) ->
    [
        {id_string, "uptimerl"},
        {preferred_algorithms, [
            {kex, [?KEX]},
            {public_key, ['ssh-ed25519', 'ecdsa-sha2-nistp256', 'ecdsa-sha2-nistp384', 'ecdsa-sha2-nistp521',
                          'rsa-sha2-512', 'rsa-sha2-256']},
            {cipher, ['chacha20-poly1305@openssh.com', 'aes256-gcm@openssh.com', 'aes128-gcm@openssh.com']},
            {mac, ['hmac-sha2-256-etm@openssh.com', 'hmac-sha2-512-etm@openssh.com']},
            {compression, [none]}
        ]},
        {system_dir, dir()},
        {key_cb, {?MODULE, []}},
        {auth_methods, "publickey,keyboard-interactive"},
        {auth_method_kb_interactive_data,
            {"", "This world has no accounts and never asks for a password.", "Press Enter to come in as a guest: ", false}},
        {pwdfun, fun ?MODULE:any_guest/2},
        {connectfun, fun ?MODULE:connected/3},
        {disconnectfun, fun ?MODULE:no_log/1},
        {unexpectedfun, fun ?MODULE:skip/2},
        {ssh_cli, {?MODULE, [Door]}},
        {shell, disabled},
        {exec, disabled},
        {subsystems, []},
        {tcpip_tunnel_in, false},
        {tcpip_tunnel_out, false},
        {max_channels, 1},
        {minimal_remote_max_packet_size, 4096},
        {hello_timeout, min(10000, login_ms())},
        {negotiation_timeout, login_ms()},
        {max_initial_idle_time, start_ms()},
        {idle_time, ?LEAVE_MS}
    ].

login_ms() ->
    application:get_env(uptimerl, ssh_login_ms, ?LOGIN_MS).

start_ms() ->
    min(?START_MS, login_ms()).

%% --- Who is at the door ---

%% Anyone may come in as a guest. What they typed is not looked at.
-spec any_guest(string(), term()) -> true.
any_guest(_User, _Typed) ->
    true.

-spec host_key(ssh:pubkey_alg(), list()) -> {ok, public_key:private_key()} | {error, term()}.
host_key('ssh-ed25519', Opts) ->
    maybe
        {ok, Key} ?= ssh_file:host_key('ssh-ed25519', Opts),
        {ok, uptimerl_identity:complete(Key)}
    end;
host_key(_, _) ->
    {error, no_host_key}.

%% OTP asks this about keys a client only offers, and again about the key it
%% signs with, and does not say which. So for one connection the answer is yes
%% to one key only, the first. OTP logs a client in with 'publickey' only after
%% checking a signature by a key that got a yes, so that is the proven key.
%%
%% Clients offer keys without being asked. Unless the player connected as
%% 'journal', the answer is no and nothing about the key is kept, even here.
%% This runs in the connection's own process, whose dictionary ends with it.
-spec is_auth_key(public_key:public_key(), string(), list()) -> boolean().
is_auth_key(Key, ?JOURNAL_USER, _Opts) ->
    Id = key_id(Key),
    case get({?MODULE, offered}) of
        undefined ->
            _ = put({?MODULE, offered}, Id),
            true;
        First ->
            First =:= Id
    end;
is_auth_key(_Key, _User, _Opts) ->
    false.

%% Called once, when a login has succeeded.
-spec connected(string(), term(), string()) -> ok.
connected(_User, _Peer, "publickey") ->
    _ = put({?MODULE, proven}, get({?MODULE, offered})),
    ok;
connected(_User, _Peer, _Method) ->
    ok.

%% A public key is not a secret and may be published elsewhere, so the hash is
%% made for this purpose alone. The dash keeps it apart from typed journal keys.
key_id(Key) ->
    Blob = ssh_file:encode(Key, ssh2_pubkey),
    Hash = crypto:hash(sha256, [<<"uptimerl journal owner by ssh key, v1", 0>>, Blob]),
    <<"ssh-", (binary:encode_hex(Hash, lowercase))/binary>>.

%% The journal id for the key this connection proved.
-spec owner(link()) -> {ok, binary()} | none.
owner({ssh, Conn, _, _, _}) ->
    case process_info(Conn, {dictionary, {?MODULE, proven}}) of
        {_, Id} when is_binary(Id) -> {ok, Id};
        _ -> none
    end.

%% ssh would log text a client chose. Any answer but void means it need not.
-spec no_log(term()) -> hidden.
no_log(_Reason) ->
    hidden.

-spec skip(term(), term()) -> skip.
skip(_Message, _Peer) ->
    skip.

%% --- The door: one process per connection ---

-spec admit(gen_tcp:socket()) -> {ok, pid()}.
admit(Socket) ->
    Door = proc_lib:spawn(?MODULE, door, []),
    _ = gen_tcp:controlling_process(Socket, Door),
    Door ! {socket, Socket},
    {ok, Door}.

-spec door() -> ok.
door() ->
    receive
        {socket, Socket} ->
            case handshake(Socket, 5) of
                {ok, Conn} ->
                    Closed = inet:monitor(Socket),
                    wait(Conn, Closed, erlang:send_after(start_ms(), self(), never_played));
                {error, _} ->
                    _ = gen_tcp:close(Socket),
                    ok
            end
    after ?SEND_MS ->
        ok
    end.

%% ssh groups connections under a supervisor that ends with the last of them,
%% and two that start together race to create it. Until ssh has taken the socket
%% this process still owns it and can simply ask again.
handshake(Socket, Tries) ->
    case ssh:daemon(Socket, options(self())) of
        {ok, Conn} ->
            {ok, Conn};
        {error, _} = Err ->
            case Tries > 0 andalso erlang:port_info(Socket, connected) =:= {connected, self()} of
                true ->
                    timer:sleep(50),
                    _ = application:ensure_all_started(ssh),
                    handshake(Socket, Tries - 1);
                false ->
                    Err
            end
    end.

%% Hibernating leaves no trace of this module on the stack, so a connection
%% that lasts for weeks never holds up an upgrade.
wait(Conn, Closed, Timer) ->
    proc_lib:hibernate(?MODULE, door_open, [Conn, Closed, Timer]).

%% Closed is the monitor on the socket, which goes when the connection does.
-spec door_open(ssh:daemon_ref(), reference(), reference()) -> ok.
door_open(Conn, Closed, Timer) ->
    receive
        {visit, LinePid} ->
            _ = erlang:cancel_timer(Timer),
            _ = erlang:monitor(process, LinePid),
            wait(Conn, Closed, Timer);
        {'DOWN', Closed, _, _, _} ->
            ok;
        {'DOWN', _, process, _LinePid, _} ->
            %% The client normally hangs up by itself.
            receive
                {'DOWN', Closed, _, _, _} -> ok
            after ?LEAVE_MS ->
                ssh:close(Conn)
            end;
        Reason when Reason =:= never_played; Reason =:= not_reading ->
            ssh:close(Conn);
        _ ->
            wait(Conn, Closed, Timer)
    end.

%% --- The bridge: callbacks for the channel ---

-spec init([pid()]) -> {ok, map()}.
init([Door]) ->
    {ok, #{door => Door, line => undefined, ready => false, terminal => #{pty => false}}}.

-spec handle_msg(term(), map()) -> {ok, map()} | {stop, ssh:channel_id(), map()}.
handle_msg({ssh_channel_up, Channel, Conn}, #{door := Door} = State) ->
    {ok, State#{link => {ssh, Conn, Channel, self(), Door}}};
handle_msg({next, LinePid}, #{line := LinePid} = State) ->
    {ok, State#{ready := true}};
handle_msg({'DOWN', _, process, LinePid, Reason}, #{line := LinePid, link := {ssh, Conn, Channel, _, _}} = State) ->
    _ = ssh_connection:exit_status(Conn, Channel, case Reason of normal -> 0; _ -> 1 end),
    {stop, Channel, State};
handle_msg({'EXIT', _, _}, #{link := {ssh, _, Channel, _, _}} = State) ->
    {stop, Channel, State};
handle_msg(_, State) ->
    {ok, State}.

-spec handle_ssh_msg(ssh_connection:event(), map()) -> {ok, map()} | {stop, ssh:channel_id(), map()}.
handle_ssh_msg({ssh_cm, Conn, {pty, Channel, Want, {Term, Width, Height, _, _, _}}}, #{line := undefined} = State) ->
    ok = ssh_connection:reply_request(Conn, Want, success, Channel),
    {ok, State#{terminal := #{pty => true, term => Term, width => Width, height => Height}}};
handle_ssh_msg({ssh_cm, Conn, {shell, Channel, Want}}, #{line := undefined} = State) ->
    ok = ssh_connection:reply_request(Conn, Want, success, Channel),
    start_line(State);
handle_ssh_msg({ssh_cm, Conn, {exec, Channel, Want, _Command}}, State) ->
    _ = ssh_connection:send(Conn, Channel, 1, "This is a game world. It runs no commands for you. Connect without one.\r\n"),
    ok = ssh_connection:reply_request(Conn, Want, failure, Channel),
    {stop, Channel, State};
handle_ssh_msg({ssh_cm, Conn, {Request, Channel, Want, _}}, State) when Request =:= pty ->
    ok = ssh_connection:reply_request(Conn, Want, failure, Channel),
    {ok, State};
handle_ssh_msg({ssh_cm, Conn, {shell, Channel, Want}}, State) ->
    ok = ssh_connection:reply_request(Conn, Want, failure, Channel),
    {ok, State};
handle_ssh_msg({ssh_cm, Conn, {env, Channel, Want, _, _}}, State) ->
    ok = ssh_connection:reply_request(Conn, Want, failure, Channel),
    {ok, State};
handle_ssh_msg({ssh_cm, _, {window_change, _, Width, Height, _, _}}, #{line := LinePid, link := Link} = State)
  when is_pid(LinePid) ->
    LinePid ! {ssh_terminal, Link, #{width => Width, height => Height}},
    {ok, State};
handle_ssh_msg({ssh_cm, _, {data, _, 0, Data}}, #{line := LinePid} = State) when is_pid(LinePid) ->
    {ok, hand_over(Data, State)};
handle_ssh_msg({ssh_cm, _, {eof, _}}, #{line := LinePid} = State) when is_pid(LinePid) ->
    {ok, hand_over(eof, State)};
handle_ssh_msg(_, State) ->
    {ok, State}.

-spec terminate(term(), map()) -> ok.
terminate(_Reason, _State) ->
    ok.

start_line(#{door := Door, link := {ssh, _, Channel, _, _} = Link, terminal := Terminal} = State) ->
    Started = try uptimerl_line_sup:start_line(ssh, Link) catch exit:_ -> {error, stopped} end,
    case Started of
        {ok, LinePid} ->
            _ = erlang:monitor(process, LinePid),
            Door ! {visit, LinePid},
            LinePid ! {ssh_terminal, Link, Terminal},
            ok = uptimerl_line:activate(LinePid),
            {ok, State#{line := LinePid}};
        {error, _} ->
            {stop, Channel, State}
    end.

%% ssh opens the client's window again only when this returns, so a client that
%% sends faster than its session reads has to wait, as it would over TCP.
hand_over(Input, #{line := LinePid, link := Link, ready := true} = State) ->
    LinePid ! {ssh, Link, Input},
    State#{ready := false};
hand_over(Input, #{line := LinePid} = State) ->
    receive
        {next, LinePid} ->
            hand_over(Input, State#{ready := true});
        {'DOWN', _, process, LinePid, _} = Down ->
            self() ! Down,
            State;
        {'EXIT', _, _} = Exit ->
            self() ! Exit,
            State
    end.

%% --- Used by the line and session, through uptimerl_transport ---

%% The line ends when its bridge does, however that happens.
-spec open(link()) -> {ok, link()}.
open({ssh, _, _, Bridge, _} = Link) ->
    _ = erlang:monitor(process, Bridge, [{tag, {ssh_closed, Link}}]),
    {ok, Link}.

%% Asks for the next piece of input.
-spec next(link()) -> ok.
next({ssh, _, _, Bridge, _}) ->
    Bridge ! {next, self()},
    ok.

%% The timeout ssh_connection:send/4 takes does not end the wait for a client
%% that stopped reading, so the door hangs up on it, which does.
-spec send(link(), iodata()) -> ok | {error, term()}.
send({ssh, Conn, Channel, _, Door}, Data) ->
    Timer = erlang:send_after(?SEND_MS, Door, not_reading),
    Sent = ssh_connection:send(Conn, Channel, Data),
    _ = erlang:cancel_timer(Timer),
    Sent.

-spec connection_info(link()) -> #{group := binary(), cipher := binary(), pq := boolean()}.
connection_info({ssh, Conn, _, _, _}) ->
    Used =
        case ssh:connection_info(Conn, [algorithms]) of
            [{algorithms, List}] -> List;
            _ -> []
        end,
    Kex = proplists:get_value(kex, Used, unknown),
    #{
        group => atom_to_binary(Kex),
        cipher => atom_to_binary(proplists:get_value(encrypt, Used, unknown)),
        pq => Kex =:= ?KEX
    }.

%% --- Terminal input ---
%%
%% With a terminal, OpenSSH sends every key as it is pressed and shows nothing
%% itself, so the world edits the line and echoes it. With 'ssh -T' the player's
%% own terminal or program does that, and lines arrive whole. Neither side of an
%% ssh connection speaks Telnet, so byte 255 means nothing here.

-spec new() -> terminal().
new() ->
    #{
        pty => false,
        width => ?DEFAULT_COLS,
        height => ?DEFAULT_ROWS,
        ttype => <<"unknown">>,
        line => <<>>,
        cr => false,
        escape => none
    }.

-spec terminal(map(), terminal()) -> terminal().
terminal(What, Terminal) ->
    maps:fold(
        fun
            (pty, Pty, T) -> T#{pty := Pty};
            (width, W, T) -> T#{width := clamp(W, ?DEFAULT_COLS, 40, 160)};
            (height, H, T) -> T#{height := clamp(H, ?DEFAULT_ROWS, 12, 80)};
            (term, "", T) -> T;
            (term, Name, T) -> T#{ttype := << <<C>> || C <- lists:sublist(Name, 32), C > 32, C < 127 >>};
            (_, _, T) -> T
        end,
        Terminal,
        What
    ).

clamp(0, Default, _, _) -> Default;
clamp(N, _, Min, Max) -> max(Min, min(Max, N)).

%% Returns what the player did, and what to echo.
-spec feed(binary() | eof, terminal()) -> {[{line, binary()} | hangup], iodata(), terminal()}.
feed(eof, Terminal) ->
    {[hangup], <<>>, Terminal};
feed(Bin, #{pty := Pty} = Terminal) ->
    {Events, Echo, Next} = keys(Bin, Terminal, [], []),
    {lists:reverse(Events), case Pty of true -> iolist_to_binary(lists:reverse(Echo)); false -> <<>> end, Next}.

keys(<<>>, T, Events, Echo) ->
    {Events, Echo, T};
%% Arrow and function keys, which would otherwise leave letters in the line.
keys(<<C, Rest/binary>>, #{escape := escape} = T, Events, Echo) ->
    keys(Rest, T#{escape := case C of $[ -> csi; $O -> ss3; _ -> none end}, Events, Echo);
keys(<<C, Rest/binary>>, #{escape := csi} = T, Events, Echo) when C < 16#40; C > 16#7E ->
    keys(Rest, T, Events, Echo);
keys(<<_, Rest/binary>>, #{escape := Escape} = T, Events, Echo) when Escape =/= none ->
    keys(Rest, T#{escape := none}, Events, Echo);
keys(<<$\n, Rest/binary>>, #{cr := true} = T, Events, Echo) ->
    keys(Rest, T#{cr := false}, Events, Echo);
keys(<<C, Rest/binary>>, #{line := Line} = T, Events, Echo) when C =:= $\r; C =:= $\n ->
    keys(Rest, T#{line := <<>>, cr := C =:= $\r}, [{line, Line} | Events], ["\r\n" | Echo]);
%% Ctrl-C and Ctrl-D leave. Without a terminal they are never sent as keys.
keys(<<C, _/binary>>, #{pty := true} = T, Events, Echo) when C =:= 3; C =:= 4 ->
    {[hangup | Events], ["\r\n" | Echo], T#{line := <<>>}};
keys(<<27, Rest/binary>>, T, Events, Echo) ->
    keys(Rest, T#{escape := escape, cr := false}, Events, Echo);
keys(<<C, Rest/binary>>, #{line := Line} = T, Events, Echo) when C =:= 8; C =:= 127 ->
    Keep = max(0, byte_size(Line) - 1),
    keys(Rest, T#{line := binary:part(Line, 0, Keep), cr := false}, Events, [rub_out(byte_size(Line) - Keep) | Echo]);
%% Ctrl-U clears the line.
keys(<<21, Rest/binary>>, #{line := Line} = T, Events, Echo) ->
    keys(Rest, T#{line := <<>>, cr := false}, Events, [rub_out(byte_size(Line)) | Echo]);
keys(<<$\t, Rest/binary>>, T, Events, Echo) ->
    keys(<<$\s, Rest/binary>>, T, Events, Echo);
keys(<<C, Rest/binary>>, #{line := Line} = T, Events, Echo) when C >= 32, C =< 126, byte_size(Line) < ?MAX_LINE_BYTES ->
    keys(Rest, T#{line := <<Line/binary, C>>, cr := false}, Events, [C | Echo]);
keys(<<_, Rest/binary>>, T, Events, Echo) ->
    keys(Rest, T#{cr := false}, Events, Echo).

rub_out(N) ->
    lists:duplicate(N, "\b \b").
