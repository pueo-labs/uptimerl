-module(uptimerl_chronicle).

-behaviour(gen_server).

-export([
    start_link/0,
    stats/0,
    hall_summary/0,
    record_entity_start/3,
    record_entity_crash/3,
    incarnation/2,
    record_law_upgrade/4,
    record_event/1,
    recent_events/1,
    list_board/0,
    read_board/1,
    post_board/3
]).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(MAX_EVENTS, 50).
-define(MAX_BOARD_POSTS, 100).
-define(MAX_TITLE_BYTES, 80).
-define(MAX_BODY_BYTES, 400).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec stats() -> map().
stats() ->
    gen_server:call(?MODULE, stats).

-spec hall_summary() -> map().
hall_summary() ->
    gen_server:call(?MODULE, hall_summary).

-spec record_entity_start(room | mob, atom(), atom()) -> {ok, pos_integer(), boolean()}.
record_entity_start(Kind, Id, Region) ->
    gen_server:call(?MODULE, {entity_start, Kind, Id, Region}).

-spec record_entity_crash(room | mob, atom(), atom()) -> ok.
record_entity_crash(Kind, Id, Region) ->
    gen_server:call(?MODULE, {entity_crash, Kind, Id, Region}).

-spec incarnation(room | mob, atom()) -> pos_integer().
incarnation(Kind, Id) ->
    gen_server:call(?MODULE, {incarnation, Kind, Id}).

-spec record_law_upgrade(atom(), pos_integer(), pos_integer(), atom()) -> ok.
record_law_upgrade(Mod, OldVsn, NewVsn, Profile) ->
    gen_server:call(?MODULE, {law_upgrade, Mod, OldVsn, NewVsn, Profile}).

-spec record_event(binary()) -> ok.
record_event(Text) ->
    gen_server:call(?MODULE, {event, Text}).

-spec recent_events(pos_integer()) -> [binary()].
recent_events(N) ->
    gen_server:call(?MODULE, {recent_events, N}).

-spec list_board() -> [map()].
list_board() ->
    gen_server:call(?MODULE, list_board).

-spec read_board(pos_integer()) -> {ok, map()} | not_found.
read_board(Id) ->
    gen_server:call(?MODULE, {read_board, Id}).

-spec post_board(binary(), binary(), binary()) -> {ok, pos_integer()}.
post_board(Author, Title, Body) ->
    gen_server:call(?MODULE, {post_board, Author, Title, Body}).

init([]) ->
    BootMs = erlang:monotonic_time(millisecond),
    LoadedPosts =
        case whereis(uptimerl_store) of
            undefined -> [];
            _ -> uptimerl_store:load_board()
        end,
    Posts =
        case LoadedPosts of
            [] ->
                [
                    #{
                        id => 1,
                        author => <<"Archivist Wren">>,
                        title => <<"Welcome to The Kiln and the Loom">>,
                        body => <<"Every room and creature here runs as a supervised BEAM process. Type 'laws', 'loom', or 'help agents' to inspect the machinery.">>
                    }
                ];
            Existing ->
                Existing
        end,
    NextPostId = lists:max([maps:get(id, P) || P <- Posts]) + 1,
    RegionRestarts = maps:from_list([{Id, 0} || #{id := Id} <- uptimerl_world_data:regions()]),
    {ok, #{
        boot_ms => BootMs,
        restarts => 0,
        region_restarts => RegionRestarts,
        incarnations => #{},
        pending_crashes => #{},
        law_upgrades => 0,
        law_history => [],
        events => [<<"The Loom spun up. Node boot complete; uptime counter started at 0s.">>],
        board => Posts,
        next_post_id => NextPostId
    }}.

handle_call(stats, _From, State) ->
    NowMs = erlang:monotonic_time(millisecond),
    Sessions =
        case whereis(uptimerl_registry) of
            undefined -> 0;
            _ -> length(uptimerl_registry:who())
        end,
    Reply = #{
        uptime_ms => max(0, NowMs - maps:get(boot_ms, State)),
        restarts => maps:get(restarts, State),
        region_restarts => maps:get(region_restarts, State),
        law_upgrades => maps:get(law_upgrades, State),
        law_history => lists:sublist(maps:get(law_history, State), 10),
        sessions => Sessions,
        process_count => erlang:system_info(process_count)
    },
    {reply, Reply, State};

handle_call(hall_summary, _From, State) ->
    NowMs = erlang:monotonic_time(millisecond),
    Incs = maps:to_list(maps:get(incarnations, State)),
    Reconstructed = [
        #{kind => K, id => Id, incarnation => N}
        || {{K, Id}, N} <- Incs, N > 1
    ],
    TopReconstructed = lists:sublist(
        lists:sort(fun(A, B) -> maps:get(incarnation, A) >= maps:get(incarnation, B) end, Reconstructed),
        5
    ),
    Reply = #{
        uptime_ms => max(0, NowMs - maps:get(boot_ms, State)),
        restarts => maps:get(restarts, State),
        law_upgrades => maps:get(law_upgrades, State),
        top_reconstructed => TopReconstructed,
        law_history => lists:sublist(maps:get(law_history, State), 6),
        board_count => length(maps:get(board, State))
    },
    {reply, Reply, State};

handle_call({entity_crash, Kind, Id, Region}, _From, State) ->
    Key = {Kind, Id},
    Pending = maps:put(Key, Region, maps:get(pending_crashes, State)),
    {reply, ok, State#{pending_crashes := Pending}};

handle_call({entity_start, Kind, Id, Region}, _From, State) ->
    Key = {Kind, Id},
    Incs = maps:get(incarnations, State),
    Pending = maps:get(pending_crashes, State),
    case {maps:find(Key, Incs), maps:is_key(Key, Pending)} of
        {error, false} ->
            NewIncs = maps:put(Key, 1, Incs),
            {reply, {ok, 1, false}, State#{incarnations := NewIncs}};
        {PrevOpt, _WasPending} ->
            Prev = case PrevOpt of {ok, N} -> N; error -> 1 end,
            NextInc = Prev + 1,
            NewIncs = maps:put(Key, NextInc, Incs),
            NewPending = maps:remove(Key, Pending),
            TotalRestarts = maps:get(restarts, State) + 1,
            RegMap = maps:get(region_restarts, State),
            NewRegMap = maps:update_with(Region, fun(C) -> C + 1 end, 1, RegMap),
            Event = iolist_to_binary(io_lib:format(
                "Supervisor reconstructed ~p ~p in ~p (incarnation #~p, total restarts: ~p).",
                [Kind, Id, Region, NextInc, TotalRestarts]
            )),
            NewState = append_event(Event, State#{
                incarnations := NewIncs,
                pending_crashes := NewPending,
                restarts := TotalRestarts,
                region_restarts := NewRegMap
            }),
            {reply, {ok, NextInc, true}, NewState}
    end;

handle_call({incarnation, Kind, Id}, _From, State) ->
    Inc = maps:get({Kind, Id}, maps:get(incarnations, State), 1),
    {reply, Inc, State};

handle_call({law_upgrade, Mod, OldVsn, NewVsn, Profile}, _From, State) ->
    Count = maps:get(law_upgrades, State) + 1,
    Entry = #{module => Mod, from => OldVsn, to => NewVsn, profile => Profile},
    Hist = lists:sublist([Entry | maps:get(law_history, State)], 25),
    Event = iolist_to_binary(io_lib:format(
        "Law ~p upgraded live: v~p -> v~p (~p).",
        [Mod, OldVsn, NewVsn, Profile]
    )),
    NewState = append_event(Event, State#{law_upgrades := Count, law_history := Hist}),
    {reply, ok, NewState};

handle_call({event, Text}, _From, State) ->
    {reply, ok, append_event(Text, State)};

handle_call({recent_events, N}, _From, State) ->
    {reply, lists:sublist(maps:get(events, State), N), State};

handle_call(list_board, _From, State) ->
    {reply, maps:get(board, State), State};

handle_call({read_board, Id}, _From, State) ->
    Reply =
        case [P || P = #{id := PId} <- maps:get(board, State), PId =:= Id] of
            [Post] -> {ok, Post};
            [] -> not_found
        end,
    {reply, Reply, State};

handle_call({post_board, Author, Title0, Body0}, _From, State) ->
    Id = maps:get(next_post_id, State),
    Title = truncate_bin(Title0, ?MAX_TITLE_BYTES),
    Body = truncate_bin(Body0, ?MAX_BODY_BYTES),
    Post = #{id => Id, author => Author, title => Title, body => Body},
    Board0 = maps:get(board, State) ++ [Post],
    Board =
        case length(Board0) > ?MAX_BOARD_POSTS of
            true -> lists:nthtail(length(Board0) - ?MAX_BOARD_POSTS, Board0);
            false -> Board0
        end,
    case whereis(uptimerl_store) of
        undefined -> ok;
        _ -> ok = uptimerl_store:save_board_post(Post)
    end,
    Event = iolist_to_binary(io_lib:format("~s posted notice #~p: ~s", [Author, Id, Title])),
    NewState = append_event(Event, State#{board := Board, next_post_id := Id + 1}),
    {reply, {ok, Id}, NewState}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

append_event(Text, State) ->
    Events = lists:sublist([Text | maps:get(events, State)], ?MAX_EVENTS),
    State#{events := Events}.

truncate_bin(Bin, Max) when byte_size(Bin) > Max ->
    binary:part(Bin, 0, Max);
truncate_bin(Bin, _Max) ->
    Bin.
