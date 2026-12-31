-module(uptimerl_resume).

%% One-time TLS session resume tokens.
%% Stores only SHA-256 hashes of tokens and minimal session state (never chat,
%% never plaintext tokens). When persist_dir is enabled, hashed tokens survive
%% a full node restart so pqtelnet can reconnect and land back in the same room.

-behaviour(gen_server).

-export([
    start_link/0,
    child_spec/0,
    issue/1,
    update/2,
    consume/1,
    revoke/1,
    revoke_invite/1,
    attach_upgrade/0,
    detach_downgrade/0
]).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(DEFAULT_TTL_S, 300).
-define(FILE_NAME, "uptimerl_resume.dat").
-define(MAX_TOKENS, 512).

-type token_id() :: binary().
-type resume_info() :: #{
    name := binary(),
    room := atom(),
    region := atom(),
    theme := atom(),
    mode := atom(),
    hud := boolean(),
    brief := boolean(),
    role := guest | host,
    subject := uptimerl_store:subject(),
    title := binary(),
    invite_id => undefined | pos_integer()
}.
-export_type([token_id/0, resume_info/0]).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec child_spec() -> supervisor:child_spec().
child_spec() ->
    #{
        id => ?MODULE,
        start => {?MODULE, start_link, []},
        restart => permanent,
        shutdown => 5000,
        type => worker,
        modules => [?MODULE]
    }.

-spec attach_upgrade() -> ok.
attach_upgrade() ->
    case whereis(?MODULE) of
        Pid when is_pid(Pid) ->
            ok;
        undefined ->
            case supervisor:start_child(uptimerl_sup, child_spec()) of
                {ok, _} -> ok;
                {error, {already_started, _}} -> ok;
                {error, already_present} ->
                    case supervisor:restart_child(uptimerl_sup, ?MODULE) of
                        {ok, _} -> ok;
                        {error, running} -> ok
                    end
            end
    end.

-spec detach_downgrade() -> ok.
detach_downgrade() ->
    _ = supervisor:terminate_child(uptimerl_sup, ?MODULE),
    _ = supervisor:delete_child(uptimerl_sup, ?MODULE),
    ok.

-spec issue(resume_info()) -> {ok, token_id(), binary()} | {error, unavailable}.
issue(Info) when is_map(Info) ->
    call_or_unavailable({issue, Info}).

-spec update(token_id() | undefined, map()) -> ok.
update(undefined, _Patch) ->
    ok;
update(TokenId, Patch) when is_binary(TokenId), is_map(Patch) ->
    case call_or_unavailable({update, TokenId, Patch}) of
        ok -> ok;
        {error, unavailable} -> ok
    end.

-spec consume(binary()) -> {ok, resume_info()} | {error, invalid | expired | unavailable}.
consume(RawToken) when is_binary(RawToken) ->
    call_or_unavailable({consume, RawToken}).

-spec revoke(token_id() | undefined) -> ok.
revoke(undefined) ->
    ok;
revoke(TokenId) when is_binary(TokenId) ->
    case whereis(?MODULE) of
        undefined -> ok;
        _ ->
            try gen_server:call(?MODULE, {revoke, TokenId})
            catch exit:_ -> ok
            end
    end.

-spec revoke_invite(pos_integer()) -> ok.
revoke_invite(InviteId) when is_integer(InviteId) ->
    case whereis(?MODULE) of
        undefined -> ok;
        _ ->
            try gen_server:call(?MODULE, {revoke_invite, InviteId})
            catch exit:_ -> ok
            end
    end.

call_or_unavailable(Req) ->
    case whereis(?MODULE) of
        undefined ->
            {error, unavailable};
        _ ->
            try gen_server:call(?MODULE, Req)
            catch exit:_ -> {error, unavailable}
            end
    end.

init([]) ->
    case uptimerl_keeper:admit_start(?MODULE) of
        budget_exhausted ->
            ignore;
        {ok, Inc, Restarted} ->
            Path = store_path(),
            Tokens = prune_expired(load_file(Path), now_s()),
            _ = [self() ! {announce_service_restart, Inc} || Restarted],
            {ok, #{path => Path, tokens => Tokens}}
    end.

handle_call({issue, Info}, _From, #{path := Path, tokens := Tokens0} = State) ->
    Now = now_s(),
    Tokens1 = prune_expired(Tokens0, Now),
    Tokens2 = trim_oldest(Tokens1, ?MAX_TOKENS - 1),
    RawToken = string:lowercase(binary:encode_hex(crypto:strong_rand_bytes(16))),
    Hash = crypto:hash(sha256, RawToken),
    TokenId = binary:part(Hash, 0, 8),
    Ttl = application:get_env(uptimerl, resume_ttl_s, ?DEFAULT_TTL_S),
    Entry = #{
        id => TokenId,
        info => sanitize_info(Info),
        issued_at => Now,
        expires_at => Now + max(1, Ttl)
    },
    Tokens3 = Tokens2#{Hash => Entry},
    ok = save_file(Path, Tokens3),
    {reply, {ok, TokenId, RawToken}, State#{tokens := Tokens3}};

handle_call({consume, RawToken}, _From, #{path := Path, tokens := Tokens0} = State) ->
    Now = now_s(),
    Hash = crypto:hash(sha256, RawToken),
    case maps:take(Hash, Tokens0) of
        {#{info := Info, expires_at := Exp}, Rest} ->
            Tokens1 = prune_expired(Rest, Now),
            ok = save_file(Path, Tokens1),
            case Now =< Exp of
                true -> {reply, {ok, Info}, State#{tokens := Tokens1}};
                false -> {reply, {error, expired}, State#{tokens := Tokens1}}
            end;
        error ->
            {reply, {error, invalid}, State}
    end;

handle_call({update, TokenId, Patch}, _From, #{path := Path, tokens := Tokens0} = State) ->
    Now = now_s(),
    Ttl = application:get_env(uptimerl, resume_ttl_s, ?DEFAULT_TTL_S),
    {Changed, Tokens1} = maps:fold(
        fun(Hash, #{id := Id, info := Info} = Entry, {_Flag, Acc}) when Id =:= TokenId ->
                Merged = sanitize_info(maps:merge(Info, Patch)),
                case Merged =:= Info of
                    true ->
                        {false, Acc#{Hash => Entry#{expires_at := Now + max(1, Ttl)}}};
                    false ->
                        {true, Acc#{Hash => Entry#{info := Merged, expires_at := Now + max(1, Ttl)}}}
                end;
           (Hash, Entry, {Flag, Acc}) ->
                {Flag, Acc#{Hash => Entry}}
        end,
        {false, #{}},
        Tokens0
    ),
    case Changed of
        true ->
            ok = save_file(Path, Tokens1),
            {reply, ok, State#{tokens := Tokens1}};
        false ->
            {reply, ok, State#{tokens := Tokens1}}
    end;

handle_call({revoke, TokenId}, _From, #{path := Path, tokens := Tokens0} = State) ->
    Tokens1 = maps:filter(fun(_Hash, #{id := Id}) -> Id =/= TokenId end, Tokens0),
    case map_size(Tokens1) =:= map_size(Tokens0) of
        true ->
            {reply, ok, State};
        false ->
            ok = save_file(Path, Tokens1),
            {reply, ok, State#{tokens := Tokens1}}
    end;

handle_call({revoke_invite, InviteId}, _From, #{path := Path, tokens := Tokens0} = State) ->
    Tokens1 = maps:filter(
        fun(_Hash, #{info := Info}) -> maps:get(invite_id, Info, undefined) =/= InviteId end,
        Tokens0
    ),
    case map_size(Tokens1) =:= map_size(Tokens0) of
        true ->
            {reply, ok, State};
        false ->
            ok = save_file(Path, Tokens1),
            {reply, ok, State#{tokens := Tokens1}}
    end.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info({announce_service_restart, Inc}, State) ->
    ok = uptimerl_keeper:announce_service_restart(?MODULE, Inc),
    {noreply, State};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

sanitize_info(Info) ->
    maps:with([name, room, region, theme, mode, hud, brief, role, subject, title, invite_id], Info).

now_s() ->
    erlang:system_time(second).

prune_expired(Tokens, Now) ->
    maps:filter(fun(_Hash, #{expires_at := Exp}) -> Now =< Exp end, Tokens).

trim_oldest(Tokens, Max) when map_size(Tokens) =< Max ->
    Tokens;
trim_oldest(Tokens, Max) ->
    Sorted = lists:sort(
        fun({_, #{issued_at := A}}, {_, #{issued_at := B}}) -> A >= B end,
        maps:to_list(Tokens)
    ),
    maps:from_list(lists:sublist(Sorted, Max)).

store_path() ->
    case application:get_env(uptimerl, persist_dir, undefined) of
        Dir when is_list(Dir), Dir =/= [] ->
            filename:join(Dir, ?FILE_NAME);
        _ ->
            undefined
    end.

load_file(undefined) ->
    #{};
load_file(Path) ->
    case file:read_file(Path) of
        {ok, Bin} ->
            try binary_to_term(Bin, [safe]) of
                {resume_v1, Map} when is_map(Map) -> Map;
                _ -> #{}
            catch
                _:_ -> #{}
            end;
        {error, _} ->
            #{}
    end.

save_file(undefined, _Tokens) ->
    ok;
save_file(Path, Tokens) ->
    Tmp = Path ++ ".tmp." ++ integer_to_list(erlang:unique_integer([positive])),
    Bin = term_to_binary({resume_v1, Tokens}),
    case filelib:ensure_dir(Path) of
        ok ->
            case file:write_file(Tmp, Bin) of
                ok ->
                    _ = file:change_mode(Tmp, 8#600),
                    case file:rename(Tmp, Path) of
                        ok -> ok;
                        {error, _} ->
                            _ = file:delete(Tmp),
                            ok
                    end;
                {error, _} ->
                    _ = file:delete(Tmp),
                    ok
            end;
        {error, _} ->
            ok
    end.
