-module(uptimerl_store).

-behaviour(gen_server).

%% Optional DETS snapshots. A journal belongs to a subject, never to a display
%% name, which is only what other players see:
%%
%%   guest              nothing is loaded or saved
%%   {journal, Id}      proven by a journal key; only the key's hash is stored.
%%                      An Id starting with ssh- is itself the hash of a key
%%                      that the player's SSH client proved it holds
%%   {local_name, Name} the 0.4 rule, where the name is the owner. Used only
%%                      when the operator sets trust_local_names on loopback.

-export([
    start_link/0,
    enabled/0,
    load_board/0,
    save_board_post/1,
    remove_board_posts/1,
    load_world/0,
    save_world/1,
    request_save/1,
    create_journal/1,
    create_journal/2,
    open_journal/1,
    load_journal/1,
    save_journal/2,
    delete_journal/1
]).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3, format_status/1]).

-export_type([subject/0]).
-type subject() :: guest | {journal, binary()} | {local_name, binary()}.

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

%% Read from the configuration, so greeting a player never waits for the disk.
-spec enabled() -> boolean().
enabled() ->
    application:get_env(uptimerl, persist_dir, undefined) =/= undefined.

-spec load_board() -> [map()].
load_board() ->
    try
        gen_server:call(?MODULE, load_board)
    catch
        exit:_ -> []
    end.

%% Does not wait: the board in memory is what players see.
-spec save_board_post(map()) -> ok.
save_board_post(Post) ->
    gen_server:cast(?MODULE, {save_board_post, Post}).

-spec remove_board_posts([pos_integer()]) -> ok.
remove_board_posts(Ids) ->
    gen_server:cast(?MODULE, {remove_board_posts, Ids}).

%% `off' when nothing is saved here. An unreadable file must not be saved over.
-spec load_world() -> off | none | {ok, uptimerl_memory:world()} | {damaged, file:filename()} | {error, unavailable}.
load_world() ->
    call(load_world).

-spec save_world(uptimerl_memory:world()) -> ok | {error, term()}.
save_world(World) ->
    call({save_world, World}).

%% The same without waiting. The answer arrives as a message.
-spec request_save(uptimerl_memory:world()) -> gen_server:request_id().
request_save(World) ->
    gen_server:send_request(?MODULE, {save_world, World}).

%% Returns the key once. It cannot be recovered from the store. The secret is
%% hashed here, so it never enters a message, a log or the store's state.
-spec create_journal(map()) -> {ok, subject(), binary()} | {error, disabled | full | term()}.
create_journal(Journal) ->
    Id = binary:encode_hex(crypto:strong_rand_bytes(8), lowercase),
    Secret = binary:encode_hex(crypto:strong_rand_bytes(16), lowercase),
    case call({create_journal, Id, hash(Secret), Journal}) of
        ok -> {ok, {journal, Id}, <<Id/binary, "-", Secret/binary>>};
        {error, _} = Err -> Err
    end.

%% For an owner the connection has already proved. The random hash belongs to no
%% typed key, so nobody can open this journal by typing one.
-spec create_journal(binary(), map()) -> {ok, subject()} | {error, disabled | full | exists | term()}.
create_journal(Owner, Journal) ->
    case call({create_journal, Owner, crypto:strong_rand_bytes(32), Journal}) of
        ok -> {ok, {journal, Owner}};
        {error, _} = Err -> Err
    end.

%% Proves ownership and returns the name saved with the journal. Load the
%% journal itself only after the session is registered: until then an earlier
%% session may still be saving a newer copy.
-spec open_journal(binary()) -> {ok, subject(), binary()} | {error, unknown_key | unavailable}.
open_journal(Key) ->
    case binary:split(Key, <<"-">>) of
        [Id, Secret] -> call({open_journal, Id, hash(Secret)});
        _ -> {error, unknown_key}
    end.

-spec load_journal(subject()) -> {ok, map()} | not_found | {error, unavailable}.
load_journal(guest) -> not_found;
load_journal(Subject) -> call({load_journal, Subject}).

-spec save_journal(subject(), map()) -> ok | {error, term()}.
save_journal(guest, _Journal) -> ok;
save_journal(Subject, Journal) -> call({save_journal, Subject, Journal}).

-spec delete_journal(subject()) -> ok | {error, term()}.
delete_journal(guest) -> ok;
delete_journal(Subject) -> call({delete_journal, Subject}).

%% A slow or restarting store must not take a player's session with it.
call(Request) ->
    try
        gen_server:call(?MODULE, Request)
    catch
        exit:_ -> {error, unavailable}
    end.

init([]) ->
    case uptimerl_keeper:admit_start(?MODULE) of
        budget_exhausted ->
            ignore;
        {ok, Inc, Restarted} ->
            _ = [self() ! {announce_service_restart, Inc} || Restarted],
            case application:get_env(uptimerl, persist_dir, undefined) of
                undefined ->
                    {ok, #{enabled => false}};
                Dir when is_list(Dir) ->
                    State = #{enabled => true, dir => Dir, board => closed, journals => closed},
                    {ok, open(journals, open(board, State))}
            end
    end.

%% A disk that fails costs players their saving and nothing else. A table that
%% returns an error is closed, and every request until it opens again gets
%% {error, unavailable}. Nothing on disk is replaced.
open(Which, #{dir := Dir} = State) ->
    {Name, Base} =
        case Which of
            board -> {uptimerl_board_dets, "uptimerl_board.dets"};
            journals -> {uptimerl_journals_dets, "uptimerl_journals.dets"}
        end,
    File = filename:join(Dir, Base),
    Opened =
        maybe
            ok ?= filelib:ensure_path(Dir),
            {ok, Tab} ?= dets:open_file(Name, [{file, File}, {type, set}]),
            ok ?= file:change_mode(File, 8#600),
            {ok, Tab}
        end,
    case Opened of
        {ok, _} ->
            State#{Which := Name};
        {error, _} ->
            logger:error("cannot open ~ts, so it is not being saved to", [File]),
            State#{Which := closed}
    end.

with_journals(Fun, #{journals := closed} = State) ->
    case open(journals, State) of
        #{journals := closed} = Still -> {reply, {error, unavailable}, Still};
        Opened -> with_journals(Fun, Opened)
    end;
with_journals(Fun, #{journals := Tab} = State) ->
    case attempt(fun() -> Fun(Tab) end) of
        {error, Known} = Reply when Known =:= full; Known =:= exists; Known =:= unknown_key ->
            {reply, Reply, State};
        {error, _} ->
            {reply, {error, unavailable}, fail(journals, State)};
        Reply ->
            {reply, Reply, State}
    end.

%% dets returns an error for a bad file and raises badarg for a lost table.
attempt(Fun) ->
    try Fun() catch error:badarg -> {error, unavailable} end.

fail(Which, State) ->
    Tab = maps:get(Which, State),
    logger:error("the ~p file failed, so it is not being saved to", [Which]),
    _ = dets:close(Tab),
    State#{Which := closed}.

handle_call(Req, _From, #{enabled := false} = State) ->
    Reply =
        case Req of
            load_board -> [];
            load_world -> off;
            {create_journal, _, _, _} -> {error, disabled};
            {open_journal, _, _} -> {error, unknown_key};
            {load_journal, _} -> not_found;
            _ -> ok
        end,
    {reply, Reply, State};
handle_call(load_world, _From, #{dir := Dir} = State) ->
    {reply, uptimerl_memory:load(Dir), State};
handle_call({save_world, World}, _From, #{dir := Dir} = State) ->
    {reply, uptimerl_memory:save(Dir, World), State};
handle_call(load_board, _From, #{board := closed} = State) ->
    {reply, [], State};
handle_call(load_board, _From, #{board := Tab} = State) ->
    case attempt(fun() -> dets:foldl(fun({_Id, Post}, Acc) -> [Post | Acc] end, [], Tab) end) of
        Rows when is_list(Rows) ->
            {reply, lists:sort(fun(A, B) -> maps:get(id, A) =< maps:get(id, B) end, Rows), State};
        {error, _} ->
            {reply, [], fail(board, State)}
    end;
handle_call({create_journal, Id, Hash, Journal}, _From, State) ->
    Max = application:get_env(uptimerl, max_journals, 1000),
    with_journals(
        fun(Tab) ->
            case dets:member(Tab, {journal, Id}) orelse dets:info(Tab, size) of
                true ->
                    {error, exists};
                N when is_integer(N), N < Max ->
                    put_row(Tab, {{journal, Id}, #{hash => Hash, journal => Journal}});
                N when is_integer(N) ->
                    {error, full};
                _ ->
                    {error, unavailable}
            end
        end,
        State
    );
handle_call({open_journal, Id, Hash}, _From, State) ->
    with_journals(
        fun(Tab) ->
            case dets:lookup(Tab, {journal, Id}) of
                [{Subject, #{hash := Stored, journal := #{name := Name}}}] ->
                    case crypto:hash_equals(Stored, Hash) of
                        true -> {ok, Subject, Name};
                        false -> {error, unknown_key}
                    end;
                [] ->
                    {error, unknown_key};
                {error, _} = Err ->
                    Err
            end
        end,
        State
    );
handle_call({load_journal, Subject}, _From, State) ->
    with_journals(
        fun(Tab) ->
            case dets:lookup(Tab, row_key(Subject)) of
                [{{journal, _}, #{journal := Journal}}] -> {ok, Journal};
                [{_Name, Journal}] -> {ok, Journal};
                [] -> not_found;
                {error, _} = Err -> Err
            end
        end,
        State
    );
handle_call({save_journal, {journal, _} = Subject, Journal}, _From, State) ->
    %% Only an existing journal is updated, so a forgotten one stays forgotten.
    with_journals(
        fun(Tab) ->
            case dets:lookup(Tab, Subject) of
                [{Subject, Row}] -> put_row(Tab, {Subject, Row#{journal := Journal}});
                [] -> ok;
                {error, _} = Err -> Err
            end
        end,
        State
    );
handle_call({save_journal, Subject, Journal}, _From, State) ->
    with_journals(fun(Tab) -> put_row(Tab, {row_key(Subject), Journal}) end, State);
handle_call({delete_journal, Subject}, _From, State) ->
    with_journals(
        fun(Tab) ->
            maybe
                ok ?= dets:delete(Tab, row_key(Subject)),
                dets:sync(Tab)
            end
        end,
        State
    ).

%% The board file is not reopened after a failure. Notice numbers restart when
%% it could not be read, and would then overwrite older notices.
handle_cast({save_board_post, #{id := Id} = Post}, #{enabled := true, board := Tab} = State) when Tab =/= closed ->
    {noreply, board_result(attempt(fun() -> put_row(Tab, {Id, Post}) end), State)};
handle_cast({remove_board_posts, Ids}, #{enabled := true, board := Tab} = State) when Tab =/= closed ->
    Removed = attempt(fun() ->
        maybe
            [] ?= [E || Id <- Ids, E <- [dets:delete(Tab, Id)], E =/= ok],
            dets:sync(Tab)
        else
            [Error | _] -> Error
        end
    end),
    {noreply, board_result(Removed, State)};
handle_cast(_Msg, State) ->
    {noreply, State}.

board_result(ok, State) -> State;
board_result({error, _}, State) -> fail(board, State).

handle_info({announce_service_restart, Inc}, State) ->
    ok = uptimerl_keeper:announce_service_restart(?MODULE, Inc),
    {noreply, State};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, #{enabled := true} = State) ->
    _ = [dets:close(Tab) || Tab <- [maps:get(board, State), maps:get(journals, State)], Tab =/= closed],
    ok;
terminate(_Reason, _State) ->
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

%% Requests carry players' notes, which do not belong in a log.
format_status(Status) ->
    maps:map(fun(message, _) -> redacted; (log, _) -> []; (_, V) -> V end, Status).

put_row(Tab, Row) ->
    maybe
        ok ?= dets:insert(Tab, Row),
        dets:sync(Tab)
    end.

%% Rows written by 0.4 are keyed by the bare lowercase name.
row_key({local_name, Name}) -> string:lowercase(Name);
row_key({journal, _} = Subject) -> Subject.

%% The secret is 128 random bits, so a plain hash is enough.
hash(Secret) ->
    crypto:hash(sha256, Secret).
