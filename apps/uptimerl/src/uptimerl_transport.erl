-module(uptimerl_transport).

-export([
    mode/0,
    pq_supported/0,
    available_pq_groups/0,
    listen/3,
    accept/2,
    handshake/2,
    controlling_process/3,
    setopts/3,
    send/3,
    close/2,
    sockname/2,
    connection_info/2
]).

-export_type([mode/0, socket/0, conn_info/0]).

-type mode() :: tcp | tls | pq_tls.
-type socket() :: gen_tcp:socket() | ssl:sslsocket().
-type conn_info() :: #{
    transport := mode(),
    protocol := binary(),
    group := binary(),
    cipher := binary(),
    pq := boolean(),
    badge := binary()
}.

-spec mode() -> mode().
mode() ->
    case application:get_env(uptimerl, transport, tcp) of
        tls -> tls;
        pq_tls -> pq_tls;
        _ -> tcp
    end.

-spec available_pq_groups() -> [atom()].
available_pq_groups() ->
    [G || G <- ssl:groups(default), is_pq_group(G)].

-spec pq_supported() -> boolean().
pq_supported() ->
    available_pq_groups() =/= [].

-spec listen(mode(), inet:ip_address(), inet:port_number()) -> {ok, socket()} | {error, term()}.
listen(tcp, Ip, Port) ->
    Opts = [
        binary,
        {ip, Ip},
        {packet, raw},
        {active, false},
        {reuseaddr, true},
        {nodelay, true}
    ],
    gen_tcp:listen(Port, Opts);
listen(pq_tls, Ip, Port) ->
    case available_pq_groups() of
        [] ->
            {error, {pq_groups_unavailable, ssl:groups(default)}};
        PqGroups ->
            listen_tls_with_groups(Ip, Port, PqGroups)
    end;
listen(tls, Ip, Port) ->
    Avail = ssl:groups(default),
    Preferred = [G || G <- [x25519mlkem768, x25519, secp256r1], lists:member(G, Avail)],
    Groups = case Preferred of [] -> Avail; _ -> Preferred end,
    listen_tls_with_groups(Ip, Port, Groups).

listen_tls_with_groups(Ip, Port, Groups) ->
    CertOpts = uptimerl_cert:server_tls_opts(),
    Opts = [
        binary,
        {ip, Ip},
        {packet, raw},
        {active, false},
        {reuseaddr, true},
        {nodelay, true},
        {versions, ['tlsv1.3']},
        {supported_groups, Groups}
        | CertOpts
    ],
    ssl:listen(Port, Opts).

-spec accept(mode(), socket()) -> {ok, socket()} | {error, term()}.
accept(tcp, ListenSock) ->
    gen_tcp:accept(ListenSock);
accept(Mode, ListenSock) when Mode =:= tls; Mode =:= pq_tls ->
    ssl:transport_accept(ListenSock).

-spec handshake(mode(), socket()) -> {ok, socket()} | {error, term()}.
handshake(tcp, Sock) ->
    {ok, Sock};
handshake(Mode, Sock) when Mode =:= tls; Mode =:= pq_tls ->
    ssl:handshake(Sock, 10000).

-spec controlling_process(mode(), socket(), pid()) -> ok | {error, term()}.
controlling_process(tcp, Sock, Pid) ->
    gen_tcp:controlling_process(Sock, Pid);
controlling_process(Mode, Sock, Pid) when Mode =:= tls; Mode =:= pq_tls ->
    ssl:controlling_process(Sock, Pid).

-spec setopts(mode(), socket(), list()) -> ok | {error, term()}.
setopts(tcp, Sock, Opts) ->
    inet:setopts(Sock, Opts);
setopts(Mode, Sock, Opts) when Mode =:= tls; Mode =:= pq_tls ->
    ssl:setopts(Sock, Opts).

-spec send(mode(), socket(), iodata()) -> ok | {error, term()}.
send(tcp, Sock, Data) ->
    gen_tcp:send(Sock, Data);
send(Mode, Sock, Data) when Mode =:= tls; Mode =:= pq_tls ->
    ssl:send(Sock, Data).

-spec close(mode(), socket()) -> ok.
close(tcp, Sock) ->
    _ = gen_tcp:close(Sock),
    ok;
close(Mode, Sock) when Mode =:= tls; Mode =:= pq_tls ->
    _ = ssl:close(Sock),
    ok.

-spec sockname(mode(), socket()) -> {ok, {inet:ip_address(), inet:port_number()}} | {error, term()}.
sockname(tcp, Sock) ->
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

is_pq_group(Group) ->
    S = atom_to_list(Group),
    string:find(S, "mlkem") =/= nomatch.
