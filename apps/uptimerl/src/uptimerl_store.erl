-module(uptimerl_store).

-behaviour(gen_server).

%% Optional DETS snapshots. A journal belongs to a subject, never to a display
%% name, which is only what other players see:
%%
%%   guest              nothing is loaded or saved
%%   {journal, Id}      proven by a journal key; only the key's hash is stored
%%   {local_name, Name} the 0.4 rule, where the name is the owner. Used only
%%                      when the operator sets trust_local_names on loopback.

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

-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-export_type([subject/0]).
-type subject() :: guest | {journal, binary()} | {local_name, binary()}.

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec enabled() -> boolean().
enabled() ->
    gen_server:call(?MODULE, enabled).

-spec load_board() -> [map()].
load_board() ->
    gen_server:call(?MODULE, load_board).

-spec save_board_post(map()) -> ok.
save_board_post(Post) ->
    gen_server:call(?MODULE, {save_board_post, Post}).

%% Returns the key once. It cannot be recovered from the store.
-spec create_journal(map()) -> {ok, subject(), binary()} | {error, disabled}.
create_journal(Journal) ->
    gen_server:call(?MODULE, {create_journal, Journal}).

-spec open_journal(binary()) -> {ok, subject(), map()} | {error, unknown_key}.
open_journal(Key) ->
    gen_server:call(?MODULE, {open_journal, Key}).

-spec load_journal(subject()) -> {ok, map()} | not_found.
load_journal(guest) -> not_found;
load_journal(Subject) -> gen_server:call(?MODULE, {load_journal, Subject}).

-spec save_journal(subject(), map()) -> ok.
save_journal(guest, _Journal) -> ok;
save_journal(Subject, Journal) -> gen_server:call(?MODULE, {save_journal, Subject, Journal}).

-spec delete_journal(subject()) -> ok.
delete_journal(guest) -> ok;
delete_journal(Subject) -> gen_server:call(?MODULE, {delete_journal, Subject}).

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

handle_call(enabled, _From, #{enabled := Enabled} = State) ->
    {reply, Enabled, State};
handle_call(Req, _From, #{enabled := false} = State) ->
    Reply =
        case Req of
            load_board -> [];
            {create_journal, _} -> {error, disabled};
            {open_journal, _} -> {error, unknown_key};
            {load_journal, _} -> not_found;
            _ -> ok
        end,
    {reply, Reply, State};
handle_call(load_board, _From, #{board_tab := Tab} = State) ->
    Rows = dets:foldl(fun({_Id, Post}, Acc) -> [Post | Acc] end, [], Tab),
    Sorted = lists:sort(fun(A, B) -> maps:get(id, A) =< maps:get(id, B) end, Rows),
    {reply, Sorted, State};
handle_call({save_board_post, #{id := Id} = Post}, _From, #{board_tab := Tab} = State) ->
    ok = put_row(Tab, {Id, Post}),
    {reply, ok, State};
handle_call({create_journal, Journal}, _From, #{journal_tab := Tab} = State) ->
    Id = binary:encode_hex(crypto:strong_rand_bytes(8), lowercase),
    Secret = binary:encode_hex(crypto:strong_rand_bytes(16), lowercase),
    ok = put_row(Tab, {{journal, Id}, #{hash => hash(Secret), journal => Journal}}),
    {reply, {ok, {journal, Id}, <<Id/binary, "-", Secret/binary>>}, State};
handle_call({open_journal, Key}, _From, #{journal_tab := Tab} = State) ->
    {reply, find_by_key(Tab, binary:split(Key, <<"-">>)), State};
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
    ok =
        case dets:lookup(Tab, Subject) of
            [{Subject, Row}] -> put_row(Tab, {Subject, Row#{journal := Journal}});
            [] -> ok
        end,
    {reply, ok, State};
handle_call({save_journal, Subject, Journal}, _From, #{journal_tab := Tab} = State) ->
    ok = put_row(Tab, {row_key(Subject), Journal}),
    {reply, ok, State};
handle_call({delete_journal, Subject}, _From, #{journal_tab := Tab} = State) ->
    ok = dets:delete(Tab, row_key(Subject)),
    ok = dets:sync(Tab),
    {reply, ok, State}.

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

put_row(Tab, Row) ->
    ok = dets:insert(Tab, Row),
    dets:sync(Tab).

%% Rows written by 0.4 are keyed by the bare lowercase name.
row_key({local_name, Name}) -> string:lowercase(Name);
row_key({journal, _} = Subject) -> Subject.

find_by_key(Tab, [Id, Secret]) ->
    case dets:lookup(Tab, {journal, Id}) of
        [{Subject, #{hash := Hash, journal := Journal}}] ->
            case crypto:hash_equals(Hash, hash(Secret)) of
                true -> {ok, Subject, Journal};
                false -> {error, unknown_key}
            end;
        [] ->
            {error, unknown_key}
    end;
find_by_key(_Tab, _) ->
    {error, unknown_key}.

%% The secret is 128 random bits, so a plain hash is enough.
hash(Secret) ->
    crypto:hash(sha256, Secret).
