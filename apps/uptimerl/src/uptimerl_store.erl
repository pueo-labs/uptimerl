-module(uptimerl_store).

-behaviour(gen_server).

-export([
    start_link/0,
    load_board/0,
    save_board_post/1,
    load_journal/1,
    save_journal/2
]).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec load_board() -> [map()].
load_board() ->
    gen_server:call(?MODULE, load_board).

-spec save_board_post(map()) -> ok.
save_board_post(Post) ->
    gen_server:call(?MODULE, {save_board_post, Post}).

-spec load_journal(binary()) -> {ok, map()} | not_found.
load_journal(PlayerName) ->
    gen_server:call(?MODULE, {load_journal, PlayerName}).

-spec save_journal(binary(), map()) -> ok.
save_journal(PlayerName, Journal) ->
    gen_server:call(?MODULE, {save_journal, PlayerName, Journal}).

init([]) ->
    case application:get_env(uptimerl, persist_dir, undefined) of
        undefined ->
            {ok, #{enabled => false, board_tab => undefined, journal_tab => undefined}};
        Dir when is_list(Dir) ->
            ok = filelib:ensure_dir(filename:join(Dir, "dummy")),
            BoardFile = filename:join(Dir, "uptimerl_board.dets"),
            JournalFile = filename:join(Dir, "uptimerl_journals.dets"),
            {ok, BoardTab} = dets:open_file(uptimerl_board_dets, [{file, BoardFile}, {type, set}]),
            {ok, JournalTab} = dets:open_file(uptimerl_journals_dets, [{file, JournalFile}, {type, set}]),
            {ok, #{enabled => true, board_tab => BoardTab, journal_tab => JournalTab}}
    end.

handle_call(load_board, _From, #{enabled := false} = State) ->
    {reply, [], State};
handle_call(load_board, _From, #{enabled := true, board_tab := Tab} = State) ->
    Rows = dets:foldl(fun({_Id, Post}, Acc) -> [Post | Acc] end, [], Tab),
    Sorted = lists:sort(fun(A, B) -> maps:get(id, A) =< maps:get(id, B) end, Rows),
    {reply, Sorted, State};
handle_call({save_board_post, _Post}, _From, #{enabled := false} = State) ->
    {reply, ok, State};
handle_call({save_board_post, #{id := Id} = Post}, _From, #{enabled := true, board_tab := Tab} = State) ->
    ok = dets:insert(Tab, {Id, Post}),
    ok = dets:sync(Tab),
    {reply, ok, State};
handle_call({load_journal, _Name}, _From, #{enabled := false} = State) ->
    {reply, not_found, State};
handle_call({load_journal, Name}, _From, #{enabled := true, journal_tab := Tab} = State) ->
    Key = string:lowercase(Name),
    Reply =
        case dets:lookup(Tab, Key) of
            [{Key, Journal}] -> {ok, Journal};
            [] -> not_found
        end,
    {reply, Reply, State};
handle_call({save_journal, _Name, _Journal}, _From, #{enabled := false} = State) ->
    {reply, ok, State};
handle_call({save_journal, Name, Journal}, _From, #{enabled := true, journal_tab := Tab} = State) ->
    Key = string:lowercase(Name),
    ok = dets:insert(Tab, {Key, Journal}),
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
