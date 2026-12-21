-module(uptimerl_store).

-behaviour(gen_server).

%% Optional DETS snapshots. A journal belongs to a subject, never to a display
%% name, which is only what other players see:
%%
%%   guest              nothing is loaded or saved
%%   {journal, Id}      proven by a journal key; only the key's hash is stored
%%   {local_name, Name} the 0.4 rule, where the name is the owner. Used only
%%                      when the operator sets trust_local_names on loopback.

-include("uptimerl.hrl").

-export([
    start_link/0,
    enabled/0,
    load_board/0,
    save_board_post/1,
    create_journal/1,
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
    gen_server:call(?MODULE, load_board).

-spec save_board_post(map()) -> ok | {error, term()}.
save_board_post(Post) ->
    call({save_board_post, Post}).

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
    case application:get_env(uptimerl, persist_dir, undefined) of
        undefined ->
            {ok, #{enabled => false, board_tab => undefined, journal_tab => undefined}};
        Dir when is_list(Dir) ->
            ok = filelib:ensure_path(Dir),
            Board = open_table(uptimerl_board_dets, filename:join(Dir, "uptimerl_board.dets")),
            Journals = open_table(uptimerl_journals_dets, filename:join(Dir, "uptimerl_journals.dets")),
            {ok, #{enabled => true, board_tab => Board, journal_tab => Journals}}
    end.

open_table(Name, File) ->
    {ok, Tab} = dets:open_file(Name, [{file, File}, {type, set}]),
    ok = file:change_mode(File, 8#600),
    Tab.

handle_call(Req, _From, #{enabled := false} = State) ->
    Reply =
        case Req of
            load_board -> [];
            {create_journal, _, _, _} -> {error, disabled};
            {open_journal, _, _} -> {error, unknown_key};
            {load_journal, _} -> not_found;
            _ -> ok
        end,
    {reply, Reply, State};
handle_call(load_board, _From, #{board_tab := Tab} = State) ->
    Rows = dets:foldl(fun({_Id, Post}, Acc) -> [Post | Acc] end, [], Tab),
    Sorted = lists:sort(fun(A, B) -> maps:get(id, A) =< maps:get(id, B) end, Rows),
    {reply, Sorted, State};
handle_call({save_board_post, #{id := Id} = Post}, _From, #{board_tab := Tab} = State) ->
    %% Keep as many notices on disk as the board shows.
    _ = dets:delete(Tab, Id - ?MAX_BOARD_POSTS),
    {reply, put_row(Tab, {Id, Post}), State};
handle_call({create_journal, Id, Hash, Journal}, _From, #{journal_tab := Tab} = State) ->
    Max = application:get_env(uptimerl, max_journals, 1000),
    Reply =
        case dets:info(Tab, size) of
            N when is_integer(N), N < Max ->
                put_row(Tab, {{journal, Id}, #{hash => Hash, journal => Journal}});
            _ ->
                {error, full}
        end,
    {reply, Reply, State};
handle_call({open_journal, Id, Hash}, _From, #{journal_tab := Tab} = State) ->
    Reply =
        case dets:lookup(Tab, {journal, Id}) of
            [{Subject, #{hash := Stored, journal := #{name := Name}}}] ->
                case crypto:hash_equals(Stored, Hash) of
                    true -> {ok, Subject, Name};
                    false -> {error, unknown_key}
                end;
            [] ->
                {error, unknown_key}
        end,
    {reply, Reply, State};
handle_call({load_journal, Subject}, _From, #{journal_tab := Tab} = State) ->
    Reply =
        case dets:lookup(Tab, row_key(Subject)) of
            [{{journal, _}, #{journal := Journal}}] -> {ok, Journal};
            [{_Name, Journal}] -> {ok, Journal};
            [] -> not_found
        end,
    {reply, Reply, State};
handle_call({save_journal, {journal, _} = Subject, Journal}, _From, #{journal_tab := Tab} = State) ->
    %% Only an existing journal is updated, so a forgotten one stays forgotten.
    Reply =
        case dets:lookup(Tab, Subject) of
            [{Subject, Row}] -> put_row(Tab, {Subject, Row#{journal := Journal}});
            [] -> ok
        end,
    {reply, Reply, State};
handle_call({save_journal, Subject, Journal}, _From, #{journal_tab := Tab} = State) ->
    {reply, put_row(Tab, {row_key(Subject), Journal}), State};
handle_call({delete_journal, Subject}, _From, #{journal_tab := Tab} = State) ->
    Reply =
        maybe
            ok ?= dets:delete(Tab, row_key(Subject)),
            dets:sync(Tab)
        end,
    {reply, Reply, State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, #{enabled := true, board_tab := B, journal_tab := J}) ->
    _ = dets:close(B),
    _ = dets:close(J),
    ok;
terminate(_Reason, _State) ->
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

%% Requests carry players' notes, which do not belong in a log.
format_status(Status) ->
    maps:map(fun(message, _) -> redacted; (log, _) -> []; (_, V) -> V end, Status).

%% A full disk is reported to the caller. It must not stop the world.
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
