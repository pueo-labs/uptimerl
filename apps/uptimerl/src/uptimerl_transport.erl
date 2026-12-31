-module(uptimerl_transport).

-export([
    pq_supported/0,
    pq_auth_supported/0,
    peer_auth_info/1,
    listen/2,
    adopted_listen_fd/0,
    discard/2,
    origin/2,
    accept/3,
    handshake/2,
    controlling_process/3,
    setopts/3,
    send/3,
    close/2,
    sockname/2,
    connection_info/2,
    journal_owner/2
]).

-export_type([mode/0, socket/0, conn_info/0]).

-define(GROUP, x25519mlkem768).

%% tls is only seen on sessions opened by 0.4 and carried through a live upgrade.
%% With ssh, a socket is a TCP connection until the login and a link after it.
-type mode() :: tcp | tls | pq_tls | ssh.
-type socket() :: gen_tcp:socket() | ssl:sslsocket() | uptimerl_ssh:link().
-type conn_info() :: #{
    transport := mode(),
    protocol := binary(),
    group := binary(),
    cipher := binary(),
    pq := boolean(),
    badge := binary()
}.

-spec pq_supported() -> boolean().
pq_supported() ->
    lists:member(?GROUP, ssl:groups(default)).

-spec pq_auth_supported() -> boolean().
pq_auth_supported() ->
    uptimerl_identity:pq_auth_supported().

-spec peer_auth_info(ssl:sslsocket()) -> {ok, uptimerl_identity:cert_info()} | {error, term()}.
peer_auth_info(Sock) ->
    case ssl:peercert(Sock) of
        {ok, Der} -> uptimerl_identity:inspect_cert_der(Der);
        {error, _} = Err -> Err
    end.

-spec listen(tcp | pq_tls | ssh, uptimerl_config:config()) -> {ok, socket()} | {error, term()}.
listen(tcp, #{ip := Ip, port := Port}) ->
    case adopted_listen_fd() of
        {ok, Fd} ->
            gen_tcp:listen(0, [{fd, Fd} | adopted_socket_opts(Ip)]);
        none ->
            gen_tcp:listen(Port, socket_opts(Ip))
    end;
listen(ssh, #{ip := Ip, port := Port}) ->
    maybe
        {ok, _} ?= application:ensure_all_started(ssh),
        %% The ssh application reads the first line of a connection as a list.
        case adopted_listen_fd() of
            {ok, Fd} ->
                gen_tcp:listen(0, [{fd, Fd}, list | adopted_socket_opts(Ip) -- [binary]]);
            none ->
                gen_tcp:listen(Port, [list | socket_opts(Ip) -- [binary]])
        end
    end;
listen(pq_tls, #{ip := Ip, port := Port, tls := Identity} = Config) ->
    AuthOpts =
        case maps:get(auth_policy, Config, any) of
            pq_only ->
                Algs = uptimerl_identity:pq_signature_algs(),
                [{signature_algs, Algs}, {signature_algs_cert, Algs}];
            any ->
                []
        end,
    TlsOpts = Identity ++ AuthOpts ++ [
        {versions, ['tlsv1.3']},
        {supported_groups, [?GROUP]},
        {log_level, error}
    ],
    case adopted_listen_fd() of
        {ok, Fd} ->
            ssl:listen(0, [{fd, Fd} | adopted_socket_opts(Ip)] ++ TlsOpts);
        none ->
            ssl:listen(Port, socket_opts(Ip) ++ TlsOpts)
    end.

%% Adopts systemd socket-activated fd 3 when LISTEN_PID matches this BEAM and
%% LISTEN_FDS >= 1 (sd_listen_fds(3)). Uses only standard gen_tcp/ssl options.
-spec adopted_listen_fd() -> {ok, pos_integer()} | none.
adopted_listen_fd() ->
    case {os:getenv("LISTEN_PID"), os:getenv("LISTEN_FDS")} of
        {PidStr, FdsStr} when is_list(PidStr), is_list(FdsStr) ->
            case PidStr =:= os:getpid() of
                true ->
                    try list_to_integer(string:trim(FdsStr)) of
                        N when N >= 1 ->
                            _ = os:unsetenv("LISTEN_FDS"),
                            _ = os:unsetenv("LISTEN_PID"),
                            {ok, 3};
                        _ ->
                            none
                    catch
                        error:badarg -> none
                    end;
                false ->
                    none
            end;
        _ ->
            none
    end.

adopted_socket_opts(Ip) ->
    [inet6 || tuple_size(Ip) =:= 8] ++ [{user_timeout, 60000} || os:type() =:= {unix, linux}] ++ [
        {keepalive, true},
        {keepidle, 30},
        {keepintvl, 10},
        {keepcnt, 3},
        binary,
        {packet, raw},
        {active, false},
        {nodelay, true},
        {send_timeout, 5000},
        {send_timeout_close, true}
    ].

%% A client that stops reading loses its connection after send_timeout. One that
%% reads slowly is handled by the session, which watches its own mailbox. One
%% that vanishes is noticed within about a minute, so its place is free again.
socket_opts(Ip) ->
    [inet6 || tuple_size(Ip) =:= 8] ++ [{user_timeout, 60000} || os:type() =:= {unix, linux}] ++ [
        {keepalive, true},
        {keepidle, 30},
        {keepintvl, 10},
        {keepcnt, 3},
        binary,
        {ip, Ip},
        {packet, raw},
        {active, false},
        {reuseaddr, true},
        {nodelay, true},
        {send_timeout, 5000},
        {send_timeout_close, true}
    ].

-spec accept(mode(), socket(), timeout()) -> {ok, socket()} | {error, term()}.
accept(Mode, ListenSock, Timeout) when Mode =:= tcp; Mode =:= ssh ->
    gen_tcp:accept(ListenSock, Timeout);
accept(Mode, ListenSock, Timeout) when Mode =:= tls; Mode =:= pq_tls ->
    ssl:transport_accept(ListenSock, Timeout).

-spec handshake(mode(), socket()) -> {ok, socket()} | {error, term()}.
handshake(tcp, Sock) ->
    {ok, Sock};
handshake(ssh, Link) ->
    uptimerl_ssh:open(Link);
handshake(Mode, Sock) when Mode =:= tls; Mode =:= pq_tls ->
    ssl:handshake(Sock, 10000).

-spec controlling_process(mode(), socket(), pid()) -> ok | {error, term()}.
controlling_process(Mode, Sock, Pid) when Mode =:= tcp; Mode =:= ssh ->
    gen_tcp:controlling_process(Sock, Pid);
controlling_process(Mode, Sock, Pid) when Mode =:= tls; Mode =:= pq_tls ->
    ssl:controlling_process(Sock, Pid).

-spec setopts(mode(), socket(), list()) -> ok | {error, term()}.
setopts(tcp, Sock, Opts) ->
    inet:setopts(Sock, Opts);
%% Asking for input is the only option a session sets that means anything here.
setopts(ssh, Link, _Opts) ->
    uptimerl_ssh:next(Link);
setopts(Mode, Sock, Opts) when Mode =:= tls; Mode =:= pq_tls ->
    ssl:setopts(Sock, Opts).

-spec send(mode(), socket(), iodata()) -> ok | {error, term()}.
send(tcp, Sock, Data) ->
    gen_tcp:send(Sock, Data);
send(ssh, Link, Data) ->
    uptimerl_ssh:send(Link, Data);
send(Mode, Sock, Data) when Mode =:= tls; Mode =:= pq_tls ->
    ssl:send(Sock, Data).

-spec close(mode(), socket()) -> ok.
close(tcp, Sock) ->
    _ = gen_tcp:close(Sock),
    ok;
%% The bridge closes the channel when the line ends.
close(ssh, {ssh, _, _, _, _}) ->
    ok;
close(ssh, Sock) ->
    _ = gen_tcp:close(Sock),
    ok;
close(Mode, Sock) when Mode =:= tls; Mode =:= pq_tls ->
    _ = ssl:close(Sock),
    ok.

%% Closes a connection that never reached its handshake. ssl:close/1 refuses
%% such a socket and would leave its processes running, so let a handshake that
%% has no time to finish clean them up.
-spec discard(mode(), socket()) -> ok.
discard(Mode, Sock) when Mode =:= tcp; Mode =:= ssh ->
    close(Mode, Sock);
discard(Mode, Sock) when Mode =:= tls; Mode =:= pq_tls ->
    case ssl:handshake(Sock, 1) of
        {ok, Open} -> close(Mode, Open);
        {error, _} -> ok
    end.

%% The network a client comes from: one IPv4 address or one IPv6 /64.
-spec origin(mode(), socket()) -> term().
origin(Mode, Sock) ->
    Peer =
        case Mode of
            _ when Mode =:= tcp; Mode =:= ssh -> inet:peername(Sock);
            _ -> ssl:peername(Sock)
        end,
    case Peer of
        {ok, {{0, 0, 0, 0, 0, 16#ffff, _, _} = Mapped, _}} -> Mapped;
        {ok, {{A, B, C, D, _, _, _, _}, _}} -> {A, B, C, D, prefix};
        {ok, {Ip, _}} -> Ip;
        {error, _} -> unknown
    end.

-spec sockname(mode(), socket()) -> {ok, {inet:ip_address(), inet:port_number()}} | {error, term()}.
sockname(Mode, Sock) when Mode =:= tcp; Mode =:= ssh ->
    inet:sockname(Sock);
sockname(Mode, Sock) when Mode =:= tls; Mode =:= pq_tls ->
    ssl:sockname(Sock).

-spec connection_info(mode(), socket()) -> conn_info().
connection_info(tcp, _Sock) ->
    #{
        transport => tcp,
        protocol => <<"telnet/tcp">>,
        group => <<"none">>,
        cipher => <<"cleartext">>,
        pq => false,
        badge => <<"[TCP]">>
    };
connection_info(ssh, Link) ->
    maps:merge(uptimerl_ssh:connection_info(Link), #{
        transport => ssh,
        protocol => <<"ssh-2.0">>,
        badge => <<"[PQ-SSH]">>
    });
connection_info(Mode, Sock) when Mode =:= tls; Mode =:= pq_tls ->
    case ssl:connection_information(Sock, [protocol, selected_cipher_suite, selected_group]) of
        {ok, Info} ->
            Proto = atom_to_binary(proplists:get_value(protocol, Info, 'tlsv1.3'), utf8),
            GroupAtom = proplists:get_value(selected_group, Info, unknown),
            GroupBin = atom_to_binary(GroupAtom, utf8),
            CipherAtom =
                case proplists:get_value(selected_cipher_suite, Info, undefined) of
                    #{cipher := C} -> C;
                    _ -> unknown
                end,
            CipherBin = atom_to_binary(CipherAtom, utf8),
            IsPQ = is_pq_group(GroupAtom),
            Badge = case IsPQ of true -> <<"[PQ-TLS]">>; false -> <<"[TLS]">> end,
            #{
                transport => Mode,
                protocol => Proto,
                group => GroupBin,
                cipher => CipherBin,
                pq => IsPQ,
                badge => Badge
            };
        {error, _} ->
            #{
                transport => Mode,
                protocol => <<"tlsv1.3">>,
                group => <<"unknown">>,
                cipher => <<"unknown">>,
                pq => false,
                badge => <<"[TLS]">>
            }
    end.

%% A journal the connection itself proves a right to, by an SSH key.
-spec journal_owner(mode(), socket()) -> {ok, binary()} | none.
journal_owner(ssh, Link) -> uptimerl_ssh:owner(Link);
journal_owner(_, _) -> none.

is_pq_group(Group) ->
    S = atom_to_list(Group),
    string:find(S, "mlkem") =/= nomatch.
