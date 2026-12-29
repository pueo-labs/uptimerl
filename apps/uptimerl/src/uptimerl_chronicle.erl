-module(uptimerl_chronicle).

-behaviour(gen_server).

-include("uptimerl.hrl").

-export([
    start_link/0,
    stats/0,
    hall_summary/0,
    record_entity_start/3,
    record_entity_crash/3,
    record_service_restart/2,
    incarnation/2,
    law_ledger/0,
    record_law_baseline/2,
    record_law_upgrade/4,
    mark_law_announced/1,
    end_law_probation/1,
    record_event/1,
    mark_boot/0,
    opened/0,
    passages/0,
    passage_opened/1,
    to_restore/0,
    place/0,
    recent_events/1,
    list_board/0,
    read_board/1,
    post_board/3,
    post_board/4,
    take_down/1,
    forget/1
]).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-export_type([law_id/0]).

%% The md5 identifies the exact code, so a retry of one change is not a new one.
%% Beside it: the code itself, the highest version seen, and while a new law is
%% on probation, the version before it and until when.
-type law_id() :: #{vsn := non_neg_integer(), profile := atom(), md5 := binary(), atom() => term()}.

-define(MAX_EVENTS, 50).
-define(MAX_TITLE_BYTES, 80).
-define(MAX_BODY_BYTES, 400).

%% Changes are written this soon, and the time is noted this often, so a stop
%% without warning loses half a second and misjudges its length by half a minute.
-define(SAVE_MS, 500).
-define(SEEN_MS, 30000).

%% A save that was never answered, as after a visit to an older release, stops
%% holding up the next one after this long.
-define(SAVE_LOST_MS, 30000).

%% Notices in one hour: from one connection, from everyone on one invitation, and
%% from the whole world. A host has no limit.
-define(HOUR_MS, 3600000).
-define(POSTS_EACH, 3).
-define(POSTS_PARTY, 6).
-define(POSTS_ALL, 20).

%% The chronicle remembers 50 things. No more than this many are about notices,
%% or about restarts, which any player can cause again and again.
-define(POST_EVENTS, 5).
-define(RESTART_EVENTS, 20).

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

-spec record_service_restart(atom(), pos_integer()) -> {ok, non_neg_integer()}.
record_service_restart(Service, Inc) ->
    gen_server:call(?MODULE, {service_restart, Service, Inc}).

-spec incarnation(room | mob, atom()) -> pos_integer().
incarnation(Kind, Id) ->
    gen_server:call(?MODULE, {incarnation, Kind, Id}).

%% What the chronicle has recorded for each law, which can lag the loaded code
%% when an upgrade is interrupted. The loaded code is always the authority.
-spec law_ledger() -> #{atom() => map()}.
law_ledger() ->
    gen_server:call(?MODULE, law_ledger).

-spec record_law_baseline(atom(), law_id()) -> ok.
record_law_baseline(Mod, Id) ->
    gen_server:call(?MODULE, {law_baseline, Mod, Id}).

-spec record_law_upgrade(atom(), non_neg_integer(), law_id(), live | recovered | returned) -> recorded | already_recorded.
record_law_upgrade(Mod, OldVsn, Id, Origin) ->
    gen_server:call(?MODULE, {law_upgrade, Mod, OldVsn, Id, Origin}).

-spec mark_law_announced(atom()) -> ok.
mark_law_announced(Mod) ->
    gen_server:call(?MODULE, {law_announced, Mod}).

-spec end_law_probation(atom()) -> ok.
end_law_probation(Mod) ->
    gen_server:call(?MODULE, {end_law_probation, Mod}).

-spec record_event(binary()) -> ok.
record_event(Text) ->
    gen_server:call(?MODULE, {event, Text}).

%% Names this run of the world. A restarted chronicle belongs to the same run.
%% Facts about a run are not application settings: a live upgrade reads those
%% again from the config, even an upgrade that is refused.
-spec mark_boot() -> ok.
mark_boot() ->
    _ = persistent_term:erase({uptimerl, opened}),
    _ = persistent_term:erase({uptimerl, law_votes}),
    persistent_term:put({uptimerl, boot}, {crypto:strong_rand_bytes(12), erlang:monotonic_time(millisecond)}).

%% Players can join. A start that failed before this never counted as a run, so
%% nothing about it is written.
-spec opened() -> ok.
opened() ->
    ok = persistent_term:put({uptimerl, opened}, true),
    gen_server:cast(?MODULE, opened).

-spec passage_opened(atom()) -> ok.
passage_opened(RoomId) ->
    gen_server:call(?MODULE, {passage_opened, RoomId}).

-spec passages() -> [atom()].
passages() ->
    gen_server:call(?MODULE, passages).

%% Laws only once, at the start of a run. After that the loaded code is the truth.
-spec to_restore() -> #{laws := map(), passages := [atom()]}.
to_restore() ->
    gen_server:call(?MODULE, to_restore).

%% Where the world is now, for telling someone later what they missed.
-spec place() -> #{began := integer(), interruptions := non_neg_integer(), restarts := non_neg_integer(),
    notice := non_neg_integer(), laws := #{atom() => {pos_integer(), atom()}}}.
place() ->
    gen_server:call(?MODULE, place).

-spec recent_events(pos_integer()) -> [binary()].
recent_events(N) ->
    gen_server:call(?MODULE, {recent_events, N}).

-spec list_board() -> [map()].
list_board() ->
    gen_server:call(?MODULE, list_board).

-spec read_board(pos_integer()) -> {ok, map()} | not_found.
read_board(Id) ->
    gen_server:call(?MODULE, {read_board, Id}).

%% The calling process is the author, for the limits and for forget/1.
-spec post_board(binary(), binary(), binary()) -> {ok, pos_integer()} | {error, {wait, pos_integer()} | busy}.
post_board(Author, Title, Body) ->
    post_board(Author, Title, Body, self()).

%% Party is what coming back does not change, where the world knows it.
-spec post_board(binary(), binary(), binary(), host | {invitation, pos_integer()} | pid()) ->
    {ok, pos_integer()} | {error, {wait, pos_integer()} | busy}.
post_board(Author, Title, Body, Party) ->
    gen_server:call(?MODULE, {post_board, Author, Title, Body, Party}).

%% For a host, and for the operator's console.
-spec take_down(pos_integer()) -> ok | not_found.
take_down(Id) ->
    gen_server:call(?MODULE, {take_down, Id}).

%% Someone was removed by a host, so what they posted on this visit goes too,
%% and they post nothing more on their way out.
-spec forget(pid()) -> ok.
forget(Pid) ->
    gen_server:cast(?MODULE, {forget, Pid}).

init([]) ->
    case uptimerl_keeper:admit_start(?MODULE) of
        budget_exhausted ->
            ignore;
        {ok, Inc, Restarted} ->
            process_flag(trap_exit, true),
            {Boot, BootMs} = this_run(),
            State =
                case uptimerl_keeper:load_chronicle_snapshot(Boot) of
                    {ok, SavedState} ->
                        Restored0 = maps:remove(pending_save, SavedState#{save_timer := none}),
                        case maps:get(saving, Restored0, off) of
                            off -> Restored0;
                            _ -> self() ! seen, Restored0
                        end;
                    none ->
                        LoadedPosts =
                            case whereis(uptimerl_store) of
                                undefined -> [];
                                _ -> uptimerl_store:load_board()
                            end,
                        Posts =
                            case LoadedPosts of
                                [] ->
                                    uptimerl_story:first_notices();
                                Existing ->
                                    Existing
                            end,
                        NextPostId = lists:max([maps:get(id, P) || P <- Posts]) + 1,
                        RegionRestarts = maps:from_list([{Id, 0} || #{id := Id} <- uptimerl_world_data:regions()]),
                        InitState = #{
                            boot_ms => BootMs,
                            restarts => 0,
                            region_restarts => RegionRestarts,
                            incarnations => #{},
                            pending_crashes => #{},
                            law_upgrades => 0,
                            law_history => [],
                            law_ledger => #{},
                            events => [<<"The town switched on. Uptime started at 0s. Mara opened.">>],
                            board => Posts,
                            next_post_id => NextPostId,
                            world => new_world(Boot),
                            saving => off,
                            save_timer => none
                        },
                        Loaded = case whereis(uptimerl_store) of undefined -> off; _ -> uptimerl_store:load_world() end,
                        remember(Loaded, InitState)
                end,
            ok = stash_snapshot(State),
            _ = [self() ! {announce_service_restart, Inc} || Restarted],
            {ok, State}
    end.

this_run() ->
    case persistent_term:get({uptimerl, boot}, undefined) of
        undefined -> ok = mark_boot(), this_run();
        Run -> Run
    end.

%% Facts about the world as a whole. The rest of its memory is in the state.
new_world(Boot) ->
    Now = erlang:system_time(second),
    #{format => 1, boot => Boot, began => Now, seen => Now, clean => false, interruptions => 0, dark_s => 0,
      passages => [], to_restore => #{}}.

remember(off, State) ->
    State;
remember(none, State) ->
    start_saving(State);
remember({damaged, _}, State) ->
    start_saving(append_event(<<"The memory of the world before this one could not be read. It was kept aside, and a new world begins.">>, State));
remember({error, unavailable}, State) ->
    logger:error("the world's memory cannot be read, so it is left alone and this run is not remembered", []),
    append_event(<<"The memory of this world could not be opened, so nothing about this run will be remembered.">>, State);
remember({ok, Saved}, #{world := #{boot := Boot}, events := Events, region_restarts := Regions} = State) ->
    {Run, World, News} = uptimerl_memory:begin_again(Saved, Boot),
    #{restarts := R, region_restarts := RR, law_upgrades := U, law_history := H, events := Before, laws := Laws} = World,
    Greeting = case Run of returned -> News ++ Events; same_run -> [<<"The chronicle was reopened.">>] end,
    Facts = maps:with([format, boot, began, seen, clean, interruptions, dark_s, passages], World),
    start_saving(State#{
        restarts := R,
        region_restarts := maps:merge(Regions, maps:with(maps:keys(Regions), RR)),
        law_upgrades := U,
        law_history := H,
        events := lists:sublist(Greeting ++ Before, ?MAX_EVENTS),
        world := Facts#{to_restore => Laws, run => Run}
    }).

start_saving(State) ->
    self() ! seen,
    State#{saving := on}.

snapshot(#{world := World, law_ledger := Ledger} = State, Clean) ->
    #{to_restore := Waiting} = World,
    Now = maps:map(
        fun(_, #{profile := P, vsn := V} = E) -> #{profile => P, vsn => V, highest => max(V, maps:get(highest, E, V))} end,
        Ledger
    ),
    Facts = maps:with([format, boot, began, interruptions, dark_s, passages], World),
    maps:merge(Facts#{seen => erlang:system_time(second), clean => Clean, laws => maps:merge(Waiting, Now)},
        maps:with([restarts, region_restarts, law_upgrades, law_history, events], State)).

%% Does not wait for the disk, because every player waits for the chronicle. One
%% save is under way at a time, and what changes meanwhile goes into the next.
save_later(#{saving := off} = State) ->
    State;
save_later(#{save_timer := Timer} = State) ->
    Now = erlang:monotonic_time(millisecond),
    case {persistent_term:get({uptimerl, opened}, false), State} of
        {false, _} ->
            State;
        {true, #{pending_save := {_, At}}} when Now - At < ?SAVE_LOST_MS, Timer =:= none ->
            State#{save_timer := erlang:send_after(?SAVE_MS, self(), save)};
        {true, #{pending_save := {_, At}}} when Now - At < ?SAVE_LOST_MS ->
            State;
        {true, _} ->
            State#{pending_save => {uptimerl_store:request_save(snapshot(State, false)), Now}}
    end.

%% Waits, for when this process is about to stop or change its code.
%% A failed write is reported once and tried again at the next change.
save(#{saving := Saving} = State, Clean) when Saving =/= off ->
    case persistent_term:get({uptimerl, opened}, false) andalso uptimerl_store:save_world(snapshot(State, Clean)) of
        false -> State;
        Result -> saved(Result, State#{saving := Saving})
    end;
save(State, _Clean) ->
    State.

saved(ok, State) ->
    State#{saving := on};
saved({error, _}, #{saving := Saving} = State) ->
    _ = [logger:error("the world's memory could not be saved", []) || Saving =:= on],
    State#{saving := failing}.

%% Every change is written, a little later and together with its neighbours.
handle_call(Req, From, State) ->
    {reply, Reply, Next} = on_call(Req, From, State),
    _ = [stash_snapshot(Next) || Next =/= State],
    {reply, Reply, save_soon(State, Next)}.

save_soon(Same, Same) ->
    Same;
save_soon(_Before, #{saving := Saving, save_timer := none} = State) when Saving =/= off ->
    State#{save_timer := erlang:send_after(?SAVE_MS, self(), save)};
save_soon(_Before, State) ->
    State.

on_call(stats, _From, State) ->
    NowMs = erlang:monotonic_time(millisecond),
    Sessions =
        case whereis(uptimerl_registry) of
            undefined -> 0;
            _ -> length(uptimerl_registry:who())
        end,
    Reply = #{
        uptime_ms => max(0, NowMs - maps:get(boot_ms, State)),
        world => world_age(State),
        restarts => maps:get(restarts, State),
        region_restarts => maps:get(region_restarts, State),
        law_upgrades => maps:get(law_upgrades, State),
        law_history => lists:sublist(maps:get(law_history, State), 10),
        sessions => Sessions,
        process_count => erlang:system_info(process_count)
    },
    {reply, Reply, State};

on_call(hall_summary, _From, State) ->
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

on_call({entity_crash, Kind, Id, Region}, _From, State) ->
    Key = {Kind, Id},
    Pending = maps:put(Key, Region, maps:get(pending_crashes, State)),
    {reply, ok, State#{pending_crashes := Pending}};

on_call({service_restart, Service, Inc}, _From, State) ->
    {TotalRestarts, NewState} = apply_service_restart(Service, Inc, State),
    {reply, {ok, TotalRestarts}, NewState};

on_call({entity_start, Kind, Id, Region}, _From, State) ->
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
                events := keep_newest(?RESTART_EVENTS - 1, <<"Supervisor reconstructed ">>, maps:get(events, State)),
                incarnations := NewIncs,
                pending_crashes := NewPending,
                restarts := TotalRestarts,
                region_restarts := NewRegMap
            }),
            {reply, {ok, NextInc, true}, NewState}
    end;

on_call({incarnation, Kind, Id}, _From, State) ->
    Inc = maps:get({Kind, Id}, maps:get(incarnations, State), 1),
    {reply, Inc, State};

on_call(law_ledger, _From, State) ->
    {reply, maps:get(law_ledger, State), State};

on_call({law_baseline, Mod, Id}, _From, #{law_ledger := Ledger} = State) ->
    %% Numbers used before a restart are not used again.
    Used = case State of #{world := #{to_restore := #{Mod := #{highest := H}}}} -> H; _ -> 0 end,
    New = Id#{announced => true, highest => max(Used, maps:get(highest, Id, 0))},
    {reply, ok, State#{law_ledger := maps:merge(#{Mod => New}, Ledger)}};

on_call({law_announced, Mod}, _From, #{law_ledger := Ledger} = State) ->
    Entry = maps:get(Mod, Ledger),
    {reply, ok, State#{law_ledger := Ledger#{Mod := Entry#{announced := true}}}};

on_call({end_law_probation, Mod}, _From, #{law_ledger := Ledger} = State) ->
    {reply, ok, State#{law_ledger := Ledger#{Mod := maps:remove(until, maps:get(Mod, Ledger))}}};

on_call({law_upgrade, Mod, _OldVsn, #{md5 := Md5}, _Origin}, _From, #{law_ledger := Ledger} = State)
  when map_get(md5, map_get(Mod, Ledger)) =:= Md5 ->
    {reply, already_recorded, State};
on_call({law_upgrade, Mod, OldVsn, #{vsn := NewVsn, profile := Profile} = Id, Origin}, _From, State) ->
    Ledger = maps:get(law_ledger, State),
    Note = case Origin of recovered -> " Recorded after an interrupted upgrade."; _ -> "" end,
    Count = maps:get(law_upgrades, State) + 1,
    Entry = #{module => Mod, from => OldVsn, to => NewVsn, profile => Profile},
    Hist = lists:sublist([Entry | maps:get(law_history, State)], 25),
    What = case Origin of returned -> "returned"; _ -> "upgraded live" end,
    Event = iolist_to_binary(io_lib:format(
        "Law ~p ~s: v~p -> v~p (~p).~s",
        [Mod, What, OldVsn, NewVsn, Profile, Note]
    )),
    NewState = append_event(Event, State#{
        law_upgrades := Count,
        law_history := Hist,
        law_ledger := Ledger#{Mod => Id#{announced => false}}
    }),
    {reply, recorded, NewState};

on_call({passage_opened, RoomId}, _From, #{world := #{passages := Open} = World} = State) ->
    {reply, ok, State#{world := World#{passages := lists:usort([RoomId | Open])}}};

on_call(to_restore, _From, #{world := #{passages := Open} = World} = State) ->
    Laws = case World of #{run := returned, to_restore := L} -> L; _ -> #{} end,
    {reply, #{laws => Laws, passages => Open}, State#{world := World#{run => same_run}}};

on_call(passages, _From, #{world := #{passages := Open}} = State) ->
    {reply, Open, State};

on_call(place, _From, #{world := World, restarts := Restarts, next_post_id := Next, law_ledger := Ledger} = State) ->
    Laws = #{M => {V, P} || M := #{vsn := V, profile := P} <- Ledger},
    {reply, (maps:with([began, interruptions], World))#{restarts => Restarts, notice => Next - 1, laws => Laws}, State};

on_call({event, Text}, _From, State) ->
    {reply, ok, append_event(Text, State)};

on_call({recent_events, N}, _From, State) ->
    {reply, lists:sublist(maps:get(events, State), N), State};

on_call(list_board, _From, State) ->
    {reply, maps:get(board, State), State};

on_call({read_board, Id}, _From, State) ->
    Reply =
        case [P || P = #{id := PId} <- maps:get(board, State), PId =:= Id] of
            [Post] -> {ok, Post};
            [] -> not_found
        end,
    {reply, Reply, State};

on_call({post_board, Author, Title, Body, Party}, {Pid, _}, State) ->
    Now = erlang:monotonic_time(millisecond),
    Posters = posters(Now, State),
    Lately = [Entry || {Id, _, _, At} = Entry <- Posters, Id > 0, At > Now - ?HOUR_MS],
    Mine = [At || {_, P, _, At} <- Lately, P =:= Pid],
    Ours = [At || {_, _, Q, At} <- Lately, Q =:= Party],
    Wait = fun(Times) -> {reply, {error, {wait, (lists:min(Times) + ?HOUR_MS - Now + 999) div 1000}}, State} end,
    case lists:any(fun({Id, P, _, _}) -> Id =:= 0 andalso P =:= Pid end, Posters) of
        true -> {reply, {error, busy}, State};
        false when Party =:= host -> put_up(Author, Title, Body, Pid, Party, State#{posters => Posters});
        false when length(Mine) >= ?POSTS_EACH -> Wait(Mine);
        false when length(Ours) >= ?POSTS_PARTY -> Wait(Ours);
        false when length(Lately) >= ?POSTS_ALL -> {reply, {error, busy}, State};
        false -> put_up(Author, Title, Body, Pid, Party, State#{posters => Posters})
    end;

on_call({take_down, Id}, _From, #{board := Board} = State) ->
    case lists:any(fun(#{id := I}) -> I =:= Id end, Board) of
        true -> {reply, ok, remove_posts([Id], State)};
        false -> {reply, not_found, State}
    end.

%% Who put up which notice: {Id, Pid, Party, When}. A 0 stands for someone removed.
%% It is kept in memory only, for an hour or while the notice is up. One that was
%% taken down still counts. An older release has no such key.
posters(Now, #{board := Board} = State) ->
    Up = [Id || #{id := Id} <- Board],
    [Entry || {Id, _, _, At} = Entry <- maps:get(posters, State, []), At > Now - ?HOUR_MS orelse lists:member(Id, Up)].

put_up(Author, Title0, Body0, Pid, Party, #{posters := Posters} = State) ->
    Id = maps:get(next_post_id, State),
    Title = truncate_bin(Title0, ?MAX_TITLE_BYTES),
    Body = truncate_bin(Body0, ?MAX_BODY_BYTES),
    Post = #{id => Id, author => Author, title => Title, body => Body},
    Board0 = maps:get(board, State) ++ [Post],
    Now = erlang:monotonic_time(millisecond),
    NextPosters = [{Id, Pid, Party, Now} | Posters],
    Board = fit(Board0, NextPosters),
    ok = uptimerl_store:save_board_post(Post),
    _ = [uptimerl_store:remove_board_posts([I || #{id := I} <- Board0 -- Board]) || Board =/= Board0],
    Event = iolist_to_binary(io_lib:format("~s posted notice #~p: ~s", [Author, Id, Title])),
    NewState = append_event(Event, State#{
        board := Board,
        next_post_id := Id + 1,
        events := keep_newest(?POST_EVENTS - 1, <<" posted notice #">>, maps:get(events, State)),
        posters := NextPosters
    }),
    {reply, {ok, Id}, NewState}.

%% On a full board, whoever has the most notices up loses their oldest. One whose
%% author is not known any more counts alone.
fit(Board, _Posters) when length(Board) =< ?MAX_BOARD_POSTS ->
    Board;
fit(Board, Posters) ->
    Parties = #{Id => Party || {Id, _, Party, _} <- Posters},
    Groups = maps:values(maps:groups_from_list(fun(Id) -> maps:get(Id, Parties, {unknown, Id}) end, [Id || #{id := Id} <- Board])),
    Most = lists:max([length(G) || G <- Groups]),
    Oldest = lists:min([lists:min(G) || G <- Groups, length(G) =:= Most]),
    fit([P || #{id := Id} = P <- Board, Id =/= Oldest], Posters).

%% Events are newest first.
keep_newest(N, Words, Events) ->
    {Kept, _} = lists:foldl(
        fun(Event, {Acc, Seen}) ->
            case binary:match(Event, Words) of
                nomatch -> {[Event | Acc], Seen};
                _ when Seen < N -> {[Event | Acc], Seen + 1};
                _ -> {Acc, Seen}
            end
        end, {[], 0}, Events),
    lists:reverse(Kept).

%% The chronicle quotes a notice's title, so that line goes with it.
remove_posts([], State) ->
    State;
remove_posts(Ids, #{board := Board, events := Events} = State) ->
    ok = uptimerl_store:remove_board_posts(Ids),
    Quotes = [<<" posted notice #", (integer_to_binary(Id))/binary, ": ">> || Id <- Ids],
    State#{
        board := [P || #{id := Id} = P <- Board, not lists:member(Id, Ids)],
        events := [E || E <- Events, binary:match(E, Quotes) =:= nomatch]
    }.

handle_cast(opened, State) ->
    {noreply, save_later(State)};
handle_cast({forget, Pid}, State) ->
    Now = erlang:monotonic_time(millisecond),
    Posters = posters(Now, State),
    Theirs = [Id || {Id, P, _, _} <- Posters, P =:= Pid, Id > 0],
    #{posters := Rest} = Next = remove_posts(Theirs, State#{posters => Posters}),
    Final = Next#{posters := [{0, Pid, removed, Now} | Rest]},
    ok = stash_snapshot(Final),
    {noreply, save_soon(State, Final)};
handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(save, State) ->
    {noreply, save_later(State#{save_timer := none})};
handle_info(seen, State) ->
    _ = erlang:send_after(?SEEN_MS, self(), seen),
    {noreply, save_later(State)};
handle_info(Msg, #{pending_save := {Request, _}} = State) ->
    Rest = maps:remove(pending_save, State),
    case gen_server:check_response(Msg, Request) of
        {reply, Result} -> {noreply, saved(Result, Rest)};
        {error, _} -> {noreply, saved({error, unavailable}, Rest)};
        no_reply -> {noreply, State}
    end;
handle_info({announce_service_restart, Inc}, State) ->
    {Total, Next} = apply_service_restart(?MODULE, Inc, State),
    ok = stash_snapshot(Next),
    Msg = iolist_to_binary(io_lib:format(
        "A seam of phosphor static flickers through the Loom! Core service ~p has been reconstructed [incarnation #~p, restarts: ~p].",
        [?MODULE, Inc, Total]
    )),
    _ = try uptimerl_registry:broadcast_all(Msg) catch _:_ -> ok end,
    {noreply, save_soon(State, Next)};
handle_info(_Info, State) ->
    {noreply, State}.

%% Only the whole world stopping is a clean stop. After a crash in here the
%% same run goes on, and begin_again/2 knows it by its boot.
terminate(Reason, State) ->
    Clean = Reason =:= shutdown orelse Reason =:= normal,
    _ = save(State, Clean),
    ok.

code_change({down, _Vsn}, State, _Extra) ->
    %% The older release never writes this, so nothing may be left waiting.
    _ = save(State, false),
    ok = case State of
        #{save_timer := Timer} when is_reference(Timer) ->
            _ = erlang:cancel_timer(Timer),
            receive save -> ok after 0 -> ok end;
        _ ->
            ok
    end,
    {ok, maps:without([world, saving, save_timer, pending_save, posters], State)};
code_change(_OldVsn, State, _Extra) when is_map_key(world, State) ->
    {ok, State};
code_change(_OldVsn, #{boot_ms := BootMs} = State, _Extra) ->
    %% From a release without a memory: this run is where the world begins.
    process_flag(trap_exit, true),
    Boot = crypto:strong_rand_bytes(12),
    ok = persistent_term:put({uptimerl, boot}, {Boot, BootMs}),
    ok = persistent_term:put({uptimerl, opened}, true),
    Age = (erlang:monotonic_time(millisecond) - BootMs) div 1000,
    #{began := Now} = New = new_world(Boot),
    Open = [Id || {Id, _, _} <- uptimerl_registry:all_rooms(), Id =:= loom_sanctum],
    World = New#{began := Now - Age, passages := Open},
    Next = maps:merge(#{law_ledger => #{}}, State#{world => World, saving => off, save_timer => none}),
    case uptimerl_store:load_world() of
        {ok, #{passages := Before} = Saved} ->
            %% This world went back to the older release for a while.
            Known = maps:with([began, interruptions, dark_s], Saved),
            {ok, start_saving(Next#{world := maps:merge(World, Known#{passages => lists:usort(Before ++ Open)})})};
        Other ->
            {ok, remember(Other, Next)}
    end.

%% How old this world is, and whether it would survive a restart.
world_age(#{world := #{began := Began, interruptions := N, dark_s := Dark}, saving := Saving}) ->
    #{age_s => max(0, erlang:system_time(second) - Began), interruptions => N, dark_s => Dark, remembered => Saving =:= on}.

append_event(Text, State) ->
    Events = lists:sublist([Text | maps:get(events, State)], ?MAX_EVENTS),
    State#{events := Events}.

apply_service_restart(Service, Inc, State) ->
    TotalRestarts = maps:get(restarts, State) + 1,
    Event = iolist_to_binary(io_lib:format(
        "Supervisor reconstructed service ~p (incarnation #~p, total restarts: ~p).",
        [Service, Inc, TotalRestarts]
    )),
    NewState = append_event(Event, State#{
        events := keep_newest(?RESTART_EVENTS - 1, <<"Supervisor reconstructed ">>, maps:get(events, State)),
        restarts := TotalRestarts
    }),
    {TotalRestarts, NewState}.

stash_snapshot(#{world := #{boot := Boot}} = State) ->
    uptimerl_keeper:save_chronicle_snapshot(Boot, maps:remove(pending_save, State#{save_timer := none}));
stash_snapshot(_) ->
    ok.

truncate_bin(Bin, Max) when byte_size(Bin) > Max ->
    binary:part(Bin, 0, Max);
truncate_bin(Bin, _Max) ->
    Bin.
