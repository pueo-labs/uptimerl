-module(uptimerl_session).

-behaviour(gen_server).

-include("uptimerl.hrl").

-define(MAX_FAILURES, 5).
%% Commands a player may send at once, and per second after that.
-define(COMMAND_BURST, 40).
-define(COMMANDS_PER_SECOND, 20).
%% Unread messages after which a player's connection is too slow to keep.
-define(MAX_MAILBOX, 5000).
-define(LOGIN_MS, 60000).
-define(NAME_PROMPT, "Enter your name (1-20 letters, digits, _ or -): ").
-define(INVITE_PROMPT, "This world is invite-only.\r\nInvitation code: ").
-define(EXPLAIN_MS, 400).
-define(MAX_REVIEW, 8).
-define(JOURNAL_KEYS, [title, quests, deeds, notes, aliases, coins, theme, mode, hud, brief]).

-export([start_link/2, start_link/3, start_link/5, activate/1, attached/3]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3, format_status/1]).

-spec start_link(uptimerl_transport:mode(), uptimerl_transport:socket()) -> {ok, pid()} | {error, term()}.
start_link(Transport, Socket) ->
    gen_server:start_link(?MODULE, {direct, Transport, Socket}, []).

-spec start_link(uptimerl_transport:mode(), uptimerl_transport:socket(), pid()) -> {ok, pid()} | {error, term()}.
start_link(Transport, Socket, LinePid) ->
    gen_server:start_link(?MODULE, {line, Transport, Socket, LinePid}, []).

-spec start_link(
    uptimerl_transport:mode(),
    uptimerl_transport:socket(),
    uptimerl_transport:conn_info(),
    pid(),
    map()
) -> {ok, pid()} | {error, term()}.
start_link(Transport, Socket, ConnInfo, LinePid, Snapshot) ->
    gen_server:start_link(?MODULE, {restore, Transport, Socket, ConnInfo, LinePid, Snapshot}, []).

-spec activate(pid()) -> ok.
activate(Pid) ->
    gen_server:cast(Pid, activate).

-spec attached(pid(), uptimerl_transport:socket(), uptimerl_transport:conn_info()) -> ok.
attached(Pid, Socket, ConnInfo) ->
    gen_server:cast(Pid, {attached, Socket, ConnInfo}).

init({direct, Transport, Socket}) ->
    init_fresh(Transport, Socket, undefined);
init({line, Transport, Socket, LinePid}) ->
    init_fresh(Transport, Socket, LinePid);
init({restore, Transport, Socket, ConnInfo, LinePid, Snapshot}) ->
    _ = process_flag(trap_exit, true),
    ok = schedule_housekeeping(),
    LineMon = monitor_line(LinePid),
    Base = base_state(Transport, Socket, LinePid),
    Restored0 = maps:merge(Base, maps:without([session_restarts, telnet_size, line_mon], Snapshot)),
    Restored = Restored0#{
        transport := Transport,
        socket := Socket,
        conn_info := ConnInfo,
        line := LinePid,
        line_mon := LineMon,
        phase := playing,
        login_timer := undefined,
        pending := []
    },
    Restarts = maps:get(session_restarts, Snapshot, 1),
    self() ! {complete_restore, Restarts},
    {ok, Restored}.

init_fresh(Transport, Socket, LinePid) ->
    %% Without this a stopping server would skip terminate/2 and lose journals.
    _ = process_flag(trap_exit, true),
    ok = schedule_housekeeping(),
    %% A session that is never activated ends normally instead of holding a slot.
    ActivateMs = application:get_env(uptimerl, activate_ms, 20000),
    State = (base_state(Transport, Socket, LinePid))#{
        line_mon := monitor_line(LinePid),
        login_timer => erlang:send_after(ActivateMs, self(), login_timeout)
    },
    {ok, State}.

monitor_line(LinePid) when is_pid(LinePid) ->
    erlang:monitor(process, LinePid);
monitor_line(_) ->
    undefined.

base_state(Transport, Socket, LinePid) ->
    (new_fields())#{
        schema_vsn => 1,
        transport => Transport,
        socket => Socket,
        line => LinePid,
        conn_info => #{
            transport => Transport,
            protocol => <<"telnet/tcp">>,
            group => <<"none">>,
            cipher => <<"cleartext">>,
            pq => false,
            badge => <<"[TCP]">>
        },
        phase => awaiting_name,
        telnet => case Transport of ssh -> uptimerl_ssh:new(); _ -> uptimerl_telnet:new() end,
        name => undefined,
        title => <<"Traveler">>,
        room => ?START_ROOM,
        region => switchyard,
        visited => [?START_ROOM],
        hp => 30,
        max_hp => 30,
        atk_bonus => 0,
        braced => false,
        coins => 35,
        inventory => [phosphor_ale],
        equipment => #{weapon => undefined, armor => undefined, light => undefined, trinket => undefined},
        lantern_fuel => 20,
        lantern_lit => false,
        quests => #{tavern => not_started, seam => not_started, crown => not_started},
        deeds => [],
        notes => [],
        witnessed_seam => false,
        last_tell_from => undefined,
        following => undefined,
        theme => plain,
        mode => standard,
        hud => false,
        brief => false,
        aliases => #{},
        history => [],
        login_timer => undefined
    }.

%% Fields added in 0.5.0. code_change/3 gives them to sessions opened by 0.4.
new_fields() ->
    Now = erlang:monotonic_time(millisecond),
    #{
        subject => guest,
        resuming => undefined,
        line => undefined,
        line_mon => undefined,
        invite_id => undefined,
        resume_token_id => undefined,
        failures => 0,
        role => guest,
        muted => #{},
        screen_reader => false,
        walk => new,
        saved => undefined,
        seen => undefined,
        unsaid => undefined,
        warned => [],
        pending => [],
        review => [],
        review_idx => 0,
        tokens => float(?COMMAND_BURST),
        refilled_at => Now,
        last_input_at => Now
    }.

handle_call(_Req, _From, State) ->
    {reply, ok, State}.

handle_cast(Msg, State) ->
    guarded(fun() -> on_cast(Msg, State) end, State).

handle_info(Msg, State) ->
    case process_info(self(), message_queue_len) of
        {message_queue_len, N} when N > ?MAX_MAILBOX ->
            {stop, normal, State};
        _ ->
            guarded(fun() -> on_info(Msg, State) end, State)
    end.

%% A crash still ends the session abnormally and is counted, but the report
%% names only where it happened. Arguments can hold keys, notes and chat.
guarded(Fun, State) ->
    try
        Fun()
    catch
        Class:Reason:Stack ->
            Where = [{M, F, arity(A)} || {M, F, A, _} <- Stack],
            logger:error("session crashed: ~p ~p at ~p", [Class, reason_name(Reason), Where]),
            {stop, {crashed, reason_name(Reason)}, State}
    end.

arity(Args) when is_list(Args) -> length(Args);
arity(Arity) -> Arity.

reason_name(Reason) when is_atom(Reason) -> Reason;
reason_name(Reason) when is_tuple(Reason), is_atom(element(1, Reason)) -> element(1, Reason);
reason_name(_) -> other.

format_status(Status) ->
    maps:map(
        fun
            (state, #{} = S) -> maps:with([phase, transport, room, region], S);
            (message, _) -> redacted;
            (log, _) -> [];
            (_, V) -> V
        end,
        Status
    ).

on_cast(activate, #{transport := Transport, socket := RawSock} = State) ->
    case uptimerl_transport:handshake(Transport, RawSock) of
        {ok, Socket} ->
            ConnInfo = uptimerl_transport:connection_info(Transport, Socket),
            State1 = State#{socket := Socket, conn_info := ConnInfo},
            case uptimerl_transport:setopts(Transport, Socket, [binary, {packet, raw}, {active, once}]) of
                ok ->
                    begin_greeting(State1);
                {error, _} ->
                    {stop, normal, State1}
            end;
        {error, _} ->
            {stop, normal, State}
    end;
on_cast({attached, Socket, ConnInfo}, State) ->
    begin_greeting(State#{socket := Socket, conn_info := ConnInfo}).

begin_greeting(#{transport := Transport, socket := Socket, conn_info := ConnInfo} = State1) ->
    Stats = uptimerl_chronicle:stats(),
    Invited = uptimerl_gate:required(),
    send_raw(State1, [
        [uptimerl_telnet:greeting_negotiation() || Transport =/= ssh],
        "Using a screen reader? Type: mode reader\r\n",
        uptimerl_render:banner(Stats, ConnInfo, render_opts(State1)),
        [uptimerl_render:style(dim, "To resume a saved journal, type: resume <key>\r\n", plain)
         || Transport =/= tcp, uptimerl_store:enabled()],
        [uptimerl_render:style(dim, "If your SSH key keeps a journal here, type only: resume\r\n", plain)
         || uptimerl_store:enabled(), uptimerl_transport:journal_owner(Transport, Socket) =/= none],
        case Invited of
            true -> ?INVITE_PROMPT;
            false -> ?NAME_PROMPT
        end
    ]),
    cancel_login_timer(State1),
    Timer = erlang:send_after(?LOGIN_MS, self(), login_timeout),
    Phase = case Invited of true -> awaiting_invite; false -> awaiting_name end,
    {noreply, State1#{phase := Phase, login_timer := Timer}}.

on_info({line_data, Data}, State) ->
    handle_socket_data(Data, State);
on_info({line_terminal, What}, #{transport := ssh, telnet := TState} = State) ->
    {noreply, State#{telnet := uptimerl_ssh:terminal(What, TState)}};
on_info(line_closed, State) ->
    {stop, normal, State};
on_info({'DOWN', Mon, process, LinePid, _Reason}, #{line := LinePid, line_mon := Mon} = State) ->
    {stop, normal, State#{line_mon := undefined}};
on_info({complete_restore, Restarts}, #{name := Name, room := Room0, conn_info := ConnInfo} = State) ->
    case reattach_invite(maps:get(invite_id, State, undefined)) of
        revoked ->
            ok = revoke_resume_token(State),
            send_raw(State, "\r\nYour invitation was withdrawn. Disconnecting.\r\n"),
            {stop, normal, State};
        NextInviteId ->
            Room = case uptimerl_registry:lookup_room(Room0) of {ok, _} -> Room0; error -> ?START_ROOM end,
            Region = room_region(Room),
            Badge = maps:get(badge, ConnInfo, <<"[TCP]">>),
            Meta = #{
                role => maps:get(role, State),
                badge => Badge,
                title => maps:get(title, State),
                deeds => length(maps:get(deeds, State)),
                subject => maps:get(subject, State),
                line => maps:get(line, State, undefined)
            },
            ok = uptimerl_registry:takeover_session(Name, Room, self(), Meta),
            _ = uptimerl_room:enter(Room, Name, self()),
            State1 = State#{room := Room, region := Region, invite_id := NextInviteId},
            _ = uptimerl_chronicle:record_service_restart(session, Restarts),
            Msg = iolist_to_binary(io_lib:format(
                "A seam of phosphor static flickers across your connection! Your session was reconstructed by the Loom [session restarts: ~p]. You are still in ~s.",
                [Restarts, room_label(Room)]
            )),
            send_raw(State1, "\r\n"),
            send_line(State1, alert, Msg),
            send_raw(State1, prompt(State1)),
            ok = sync_line(State1),
            {noreply, State1}
    end;

on_info({tcp, Socket, Data}, #{transport := tcp, socket := Socket} = State) ->
    handle_socket_data(Data, State);
on_info({ssl, Socket, Data}, #{socket := Socket} = State) ->
    handle_socket_data(Data, State);
on_info({ssh, Socket, Data}, #{socket := Socket} = State) ->
    handle_socket_data(Data, State);
on_info({ssh_terminal, Socket, What}, #{socket := Socket, telnet := TState} = State) ->
    {noreply, State#{telnet := uptimerl_ssh:terminal(What, TState)}};
on_info({{ssh_closed, Socket}, _, _, _, _}, #{socket := Socket} = State) ->
    {stop, normal, State};

on_info({tcp_closed, Socket}, #{socket := Socket} = State) ->
    {stop, normal, State};
on_info({ssl_closed, Socket}, #{socket := Socket} = State) ->
    {stop, normal, State};

on_info({tcp_error, Socket, _Reason}, #{socket := Socket} = State) ->
    {stop, normal, State};
on_info({ssl_error, Socket, _Reason}, #{socket := Socket} = State) ->
    {stop, normal, State};

on_info(login_timeout, #{phase := Phase} = State) when Phase =/= playing ->
    send_raw(State, "\r\nLogin timed out. Disconnecting cleanly.\r\n"),
    {stop, normal, State};
on_info(login_timeout, State) ->
    {noreply, State};

on_info(make_room, #{phase := Phase} = State) when Phase =/= playing ->
    send_raw(State, "\r\nThis world is full, and somebody else is at the door. Please try again later.\r\n"),
    {stop, normal, State};

on_info(link_down, State) ->
    {stop, normal, State};
on_info({'EXIT', Pid, Reason}, State) when is_pid(Pid), Reason =/= normal ->
    {stop, Reason, State};

on_info(resume_input, #{pending := Pending} = State) ->
    continue_input(Pending, State#{pending := []});

on_info(housekeeping, State) ->
    ok = schedule_housekeeping(),
    #{idle_ms := IdleMs} = uptimerl_config:limits(),
    Idle = erlang:monotonic_time(millisecond) - maps:get(last_input_at, State),
    case maps:get(phase, State) =:= playing andalso Idle >= IdleMs of
        true ->
            ok = revoke_resume_token(State),
            send_raw(State, "\r\nYou have been quiet for a while, so your place is free for someone else. Goodbye.\r\n"),
            {stop, normal, State};
        false ->
            {noreply, save_player_journal(State)}
    end;

on_info({world_msg, Role, Msg}, #{phase := playing} = State) ->
    Theme = maps:get(theme, State),
    send_raw(State, ["\r\n", uptimerl_render:style(Role, [tag(<<"WORLD: ">>, State), Msg], Theme), "\r\n", prompt(State)]),
    {noreply, State};

on_info({world_event, Event}, #{phase := playing} = State) when is_map(Event) ->
    {noreply, record_review(Event, State)};

on_info({chat, Role, Speaker, Msg}, #{phase := playing, theme := Theme} = State) ->
    case is_muted(Speaker, State) of
        true ->
            {noreply, State};
        false ->
            {Caution, Next} = caution(Msg, Speaker, State),
            send_raw(State, ["\r\n", uptimerl_render:style(Role, [tag(<<"CHAT: ">>, State), Msg], Theme), "\r\n", Caution, prompt(State)]),
            {noreply, Next}
    end;

on_info({private_tell, FromName, FromPid, Text}, #{phase := playing, theme := Theme} = State) ->
    case is_muted(FromName, State) of
        true ->
            {noreply, State};
        false ->
            Msg = <<"[Tell from ", FromName/binary, "]: \"", Text/binary, "\"">>,
            {Caution, Next} = caution(Text, FromName, State),
            send_raw(State, ["\r\n", uptimerl_render:style(accent, [tag(<<"TELL: ">>, State), Msg], Theme), "\r\n", Caution, prompt(State)]),
            {noreply, Next#{last_tell_from := {FromName, FromPid}}}
    end;

on_info(place_taken, State) ->
    ok = revoke_resume_token(State),
    send_raw(State, "\r\nYour invitation was just used from another connection, so this one has ended.\r\n"),
    {stop, normal, State};

on_info(removed_by_host, State) ->
    ok = revoke_resume_token(State),
    send_raw(State, "\r\nThe host has ended your visit. Disconnecting.\r\n"),
    {stop, normal, State};

on_info({receive_item, FromName, ItemId}, #{phase := playing, room := Room, inventory := Inv} = State) ->
    {ok, #{name := IName}} = uptimerl_world_data:item_spec(ItemId),
    Theme = maps:get(theme, State),
    Msg = <<FromName/binary, " hands you ", IName/binary, ".">>,
    send_raw(State, ["\r\n", uptimerl_render:style(accent, [tag(<<"WORLD: ">>, State), Msg], Theme), "\r\n", prompt(State)]),
    {noreply, record_review(#{type => item_received, room => Room, item => ItemId}, State#{inventory := [ItemId | Inv]})};

on_info({leader_moved, LeaderName, Dir, DestRoom}, #{phase := playing, following := Following, room := CurRoom} = State)
  when is_binary(Following) ->
    case string:lowercase(LeaderName) =:= string:lowercase(Following) andalso DestRoom =/= CurRoom of
        true ->
            Exits = uptimerl_room:exits(CurRoom),
            case maps:get(Dir, Exits, undefined) of
                DestRoom ->
                    case check_carry_limit(State) of
                        {error, OverMsg} ->
                            send_line(State, alert, <<(tag(<<"WORLD: ">>, State))/binary, "Unable to follow ", LeaderName/binary, ": ", OverMsg/binary>>),
                            send_raw(State, prompt(State)),
                            {noreply, State};
                        ok ->
                            DirBin = atom_to_binary(Dir, utf8),
                            case relocate(DestRoom, State) of
                                {ok, _Meta, Moved} ->
                                    NextState = record_review(
                                        #{type => moved, room => DestRoom, dir => Dir},
                                        grant_deed(first_steps, Moved)
                                    ),
                                    send_line(NextState, dim, <<(tag(<<"WORLD: ">>, State))/binary, "You follow ", LeaderName/binary, " ", DirBin/binary, ".">>),
                                    ok = show_room(NextState),
                                    send_raw(NextState, prompt(NextState)),
                                    {noreply, NextState};
                                {error, _} ->
                                    send_line(State, alert, <<(tag(<<"WORLD: ">>, State))/binary, LeaderName/binary, " went ", DirBin/binary,
                                        ", but that room is being rebuilt. You are still here. Try '", DirBin/binary, "' in a moment.">>),
                                    send_raw(State, prompt(State)),
                                    {noreply, State}
                            end
                    end;
                _ ->
                    {noreply, State}
            end;
        false ->
            {noreply, State}
    end;

on_info({seam_witnessed, mob, paradox_golem, Num}, #{phase := playing, room := tinker_workshop, walk := Walk} = State)
        when Walk =:= going; Walk =:= shown ->
    %% The new golem speaks first, and then somebody explains.
    _ = erlang:send_after(?EXPLAIN_MS, self(), {explain_restart, Num}),
    {noreply, grant_deed(seam_witness, State#{witnessed_seam := true, walk := done})};
on_info({explain_restart, Num}, #{phase := playing} = State) ->
    Told = <<"Hint: That was real. The golem's process crashed, and the supervisor watching it started a new one, its number ",
        (integer_to_binary(Num))/binary, ". You, your connection and everything else kept running. "
        "Type 'loom' to see every process here, or 'hint' for a quest.">>,
    send_raw(State, "\r\n"),
    send_line(State, accent, Told),
    send_raw(State, prompt(State)),
    {noreply, State};
on_info({seam_witnessed, _Kind, _Id, _Num}, #{phase := playing} = State) ->
    {noreply, grant_deed(seam_witness, State#{witnessed_seam := true})};

on_info({region_heal, TargetRegion, Amt}, #{phase := playing, region := TargetRegion, hp := Hp, max_hp := MaxHp} = State) ->
    {noreply, State#{hp := min(MaxHp, Hp + Amt)}};

on_info({clock_tick, _Tick, _Phase, Burn}, #{phase := playing, room := Room, lantern_lit := true, lantern_fuel := Fuel} = State) ->
    NewFuel = max(0, Fuel - Burn),
    case NewFuel of
        0 ->
            send_line(State, alert, <<(tag(<<"WORLD: ">>, State))/binary, "Your brass lantern sputters out of oil! Use 'use oil' to refill it.">>),
            {noreply, record_review(#{type => lantern, room => Room, status => empty}, State#{lantern_fuel := 0, lantern_lit := false})};
        _ ->
            {noreply, State#{lantern_fuel := NewFuel}}
    end;

on_info(_Info, State) ->
    {noreply, State}.

terminate(Reason, #{transport := Transport, socket := Socket} = State) ->
    ok = leave_world(State),
    case maps:get(line, State, undefined) of
        undefined -> ok = uptimerl_transport:close(Transport, Socket);
        _LinePid -> ok
    end,
    %% The crash report prints unread messages, which hold other players' words.
    case Reason of
        {crashed, _} -> drop_mailbox();
        _ -> ok
    end.

leave_world(#{phase := playing, name := Name, room := Room} = State) ->
    %% On the way out the time counts too.
    _ = save_player_journal(State, fun erlang:'=:='/2),
    %% When the whole server is failing these may already be gone.
    _ = catch_exit(fun() -> uptimerl_room:leave(Room, Name) end),
    _ = catch_exit(fun() -> uptimerl_registry:unregister_session(Name) end),
    ok;
leave_world(_) ->
    ok.

catch_exit(Fun) ->
    try Fun() catch exit:_ -> ok end.

drop_mailbox() ->
    receive _ -> drop_mailbox() after 0 -> ok end.

schedule_housekeeping() ->
    _ = erlang:send_after(application:get_env(uptimerl, housekeeping_ms, 10000), self(), housekeeping),
    ok.

code_change(OldVsn, State, Extra) when not is_map_key(pending, State) ->
    _ = process_flag(trap_exit, true),
    ok = schedule_housekeeping(),
    code_change(OldVsn, maps:merge(new_fields(), State#{
        subject => carried_subject(State),
        last_tell_from => undefined
    }), Extra);
code_change({down, "0.9.0"}, State, _Extra) ->
    _ = demonitor_line(State),
    {ok, maps:without([line_mon, invite_id], State)};
code_change({down, _Vsn}, #{schema_vsn := 2} = State, _Extra) ->
    _ = demonitor_line(State),
    {ok, maps:without([ui_hint, review, review_idx, line, line_mon, invite_id, resume_token_id], State#{schema_vsn := 1})};
code_change({down, _Vsn}, State, _Extra) ->
    _ = demonitor_line(State),
    {ok, maps:without([review, review_idx, line, line_mon, invite_id, resume_token_id], State)};
code_change(_OldVsn, #{schema_vsn := 1} = State, v2) ->
    {ok, attach_line_upgrade(State#{schema_vsn => 2, ui_hint => upgraded})};
code_change(_OldVsn, State, _Extra) ->
    {ok, attach_line_upgrade(maps:merge(new_fields(), State))}.

demonitor_line(#{line_mon := Mon}) when is_reference(Mon) ->
    erlang:demonitor(Mon, [flush]);
demonitor_line(_) ->
    ok.

attach_line_upgrade(State) ->
    State1 =
        case {maps:get(line, State, undefined), maps:get(line_mon, State, undefined)} of
            {LinePid, undefined} when is_pid(LinePid) ->
                State#{line_mon => erlang:monitor(process, LinePid)};
            _ ->
                State
        end,
    _ = case State1 of
        #{phase := playing, name := Name, line := LP} when is_binary(Name), is_pid(LP) ->
            uptimerl_registry:update_session_meta(Name, #{line => LP});
        _ ->
            ok
    end,
    State1.

%% 0.4 saved by name. That stays true only where the operator trusts names.
carried_subject(#{name := Name}) ->
    case is_binary(Name) andalso application:get_env(uptimerl, trust_local_names, false) of
        true -> {local_name, Name};
        _ -> guest
    end.

%% Event loop
process_events([], State) ->
    {continue, State};
process_events([{naws, _W, _H} | Rest], State) ->
    process_events(Rest, State);
process_events([{ttype, TType} | Rest], State) ->
    NextState =
        case string:lowercase(TType) of
            <<"dumb">> -> State#{theme := plain};
            _ -> State
        end,
    process_events(Rest, NextState);
process_events([screen_reader | Rest], #{phase := playing} = State) ->
    process_events(Rest, State#{mode := reader});
process_events([screen_reader | Rest], State) ->
    process_events(Rest, State#{mode := reader, screen_reader := true});
process_events([hangup | _], #{phase := playing} = State) ->
    exec_cmd(quit, State);
process_events([hangup | _], State) ->
    send_raw(State, "\r\nGoodbye.\r\n"),
    {stop, normal, State};
process_events([{line, _} | _] = Events, State0) ->
    case take_token(State0) of
        {ok, State} -> process_line(Events, State);
        wait -> {continue, State0#{pending := Events}}
    end.

process_line([{line, Line} | Rest], #{phase := Phase} = State) when Phase =/= playing ->
    Entered = string:trim(Line),
    Result =
        case Phase of
            _ when Entered =:= <<"mode reader">> ->
                Next = State#{mode := reader, screen_reader := true},
                send_raw(Next, ["Reader mode is on.\r\n", case Phase of awaiting_invite -> ?INVITE_PROMPT; _ -> ?NAME_PROMPT end]),
                {retry, Next};
            _ ->
                case Entered of
                    <<"resume-session ", Token/binary>> ->
                        handle_resume_session(string:trim(Token), Phase, State);
                    _ when Phase =:= awaiting_invite ->
                        handle_invite(Entered, State);
                    _ ->
                        handle_login(Entered, State)
                end
        end,
    case Result of
        {ok, NextState} ->
            process_events(Rest, NextState);
        {retry, #{failures := N} = NextState} when N >= ?MAX_FAILURES ->
            send_raw(NextState, "\r\nToo many failed attempts. Disconnecting.\r\n"),
            {stop, normal, NextState};
        {retry, NextState} ->
            process_events(Rest, NextState)
    end;
process_line([{line, Line} | Rest], #{phase := playing, tokens := Tokens} = State) ->
    Commands = uptimerl_cmd:split_chain(Line),
    %% A chained line costs one token for each command.
    case run_chain(Commands, State#{tokens := Tokens - max(0, length(Commands) - 1)}) of
        {stop, Reason, FinalState} ->
            {stop, Reason, FinalState};
        {continue, NextState} ->
            ok = sync_line(NextState),
            send_raw(NextState, prompt(NextState)),
            process_events(Rest, NextState)
    end.

take_token(#{tokens := Tokens, refilled_at := Then} = State) ->
    Now = erlang:monotonic_time(millisecond),
    case min(float(?COMMAND_BURST), Tokens + (Now - Then) * ?COMMANDS_PER_SECOND / 1000) of
        Have when Have >= 1 -> {ok, State#{tokens := Have - 1, refilled_at := Now, last_input_at := Now}};
        _ -> wait
    end.

handle_invite(Code, #{failures := N} = State) ->
    case uptimerl_gate:redeem(Code) of
        {ok, #{id := InviteId, role := Role}} ->
            cancel_login_timer(State),
            send_raw(State, [uptimerl_world_data:help_text(<<"welcome">>), "\r\n", ?NAME_PROMPT]),
            Timer = erlang:send_after(?LOGIN_MS, self(), login_timeout),
            {ok, State#{phase := awaiting_name, role := Role, invite_id := InviteId, failures := 0, login_timer := Timer}};
        {error, full} ->
            send_raw(State, "Everyone this invitation covers is already inside. Try later, or enter another code: "),
            {retry, State#{failures := N + 1}};
        {error, invalid} ->
            send_raw(State, "That invitation is not valid. It may have expired or been withdrawn. Invitation code: "),
            {retry, State#{failures := N + 1}};
        {error, unavailable} ->
            send_raw(State, "Invitations cannot be checked right now. Try again in a moment: "),
            {retry, State}
    end.

handle_login(<<"resume ", _/binary>>, #{transport := tcp} = State) ->
    send_raw(State, "Journal keys are not accepted on an unencrypted connection. Enter a name to play as a guest: "),
    {retry, State};
handle_login(<<"resume">>, #{transport := ssh, socket := Socket, failures := N} = State) ->
    case uptimerl_transport:journal_owner(ssh, Socket) of
        {ok, Owner} ->
            case uptimerl_store:load_journal({journal, Owner}) of
                {ok, #{name := Name}} ->
                    login_as(Name, State#{resuming := {journal, Owner}});
                not_found ->
                    send_raw(State, "Your SSH key keeps no journal here. Enter a name to play as a guest: "),
                    {retry, State#{failures := N + 1}};
                {error, unavailable} ->
                    send_raw(State, "Saved journals cannot be read right now. Try again in a moment: "),
                    {retry, State}
            end;
        none ->
            send_raw(State, "To use an SSH key, connect as journal@ this address. Or type 'resume <key>', or enter a name to play as a guest: "),
            {retry, State#{failures := N + 1}}
    end;
handle_login(<<"resume ", Rest/binary>>, #{failures := N} = State) ->
    {Key, NewName} =
        case binary:split(string:trim(Rest), <<" ">>) of
            [K] -> {K, <<>>};
            [K, Extra] -> {K, string:trim(Extra)}
        end,
    case uptimerl_store:open_journal(Key) of
        {ok, Subject, SavedName} ->
            Name = case NewName of <<>> -> SavedName; _ -> NewName end,
            login_as(Name, State#{resuming := Subject});
        {error, unavailable} ->
            send_raw(State, "Saved journals cannot be read right now. Try again in a moment: "),
            {retry, State};
        {error, unknown_key} ->
            send_raw(State, "That key does not open a journal here. Try again, or enter a name to play as a guest: "),
            {retry, State#{failures := N + 1}}
    end;
handle_login(Name, State) ->
    login_as(Name, State).

%% A display name grants nothing. The journal belongs to the key proven just
%% now, or to the name when the operator trusts every local user.
login_subject(Name, #{resuming := undefined}) ->
    case application:get_env(uptimerl, trust_local_names, false) of
        true -> {local_name, Name};
        _ -> guest
    end;
login_subject(_Name, #{resuming := Subject}) ->
    Subject.

login_as(Name, State) ->
    case valid_name(Name) andalso (not uptimerl_world_data:reserved_name(Name) orelse reserved) of
        false ->
            send_raw(State, ["Invalid name. Use 1-20 ASCII letters, digits, '_' or '-', and no spaces.", name_idea(Name), "\r\nEnter your name: "]),
            {retry, State};
        reserved ->
            send_raw(State, "That name belongs to the world. Choose another name: "),
            {retry, State};
        true ->
            Badge = maps:get(badge, maps:get(conn_info, State), <<"[TCP]">>),
            Subject = login_subject(Name, State),
            Meta = #{
                role => maps:get(role, State),
                badge => Badge,
                title => <<"Traveler">>,
                deeds => 0,
                subject => Subject,
                line => maps:get(line, State, undefined)
            },
            case uptimerl_registry:register_session(Name, ?START_ROOM, self(), Meta) of
                {error, journal_open} ->
                    send_raw(State, "That journal is already open in another session. Enter a name to play as a guest: "),
                    {retry, State#{resuming := undefined}};
                {error, name_taken} ->
                    send_raw(State, "That name is already connected. Choose another name: "),
                    {retry, State};
                ok ->
                    %% Registered, so any earlier session has finished saving.
                    case {uptimerl_store:load_journal(Subject), Subject} of
                        {{error, unavailable}, _} ->
                            ok = uptimerl_registry:unregister_session(Name),
                            send_raw(State, "Saved journals cannot be read right now. Try your name again in a moment: "),
                            {retry, State};
                        {not_found, {journal, _}} ->
                            ok = uptimerl_registry:unregister_session(Name),
                            send_raw(State, "That journal has been deleted. Enter a name to play as a guest: "),
                            {retry, State#{resuming := undefined}};
                        {Saved, _} ->
                            {ok, enter_world(Name, Badge, apply_journal(Saved, State#{
                                name := Name, subject := Subject, resuming := undefined
                            }))}
                    end
            end
    end.

enter_world(Name, Badge, State) ->
    cancel_login_timer(State),
    %% Asking for reader mode at the door outranks what a journal remembers.
    Mode = case State of #{screen_reader := true} -> reader; #{mode := M} -> M end,
    State1 = State#{phase := playing, login_timer := undefined, mode := Mode},
    ok = uptimerl_registry:update_session_meta(Name, #{
        badge => Badge,
        title => maps:get(title, State1),
        deeds => length(maps:get(deeds, State1))
    }),
    %% Registration already committed the start room, so a restarting
    %% gate picks this session up from the registry.
    ok = uptimerl_traces:arrived(),
    _ = uptimerl_room:enter(?START_ROOM, Name, self()),
    State2 = State1#{room := ?START_ROOM, region := switchyard, visited := [?START_ROOM]},
    State3 = issue_resume_token(State2),
    send_line(State3, accent, <<"Welcome, ", Name/binary, ". New here? Type 'hint' to see something break and be rebuilt. Otherwise 'help', or 'help agents'.">>),
    ok = while_away(State3),
    ok = show_room(State3, false),
    send_raw(State3, prompt(State3)),
    ok = sync_line(State3),
    State3.

handle_resume_session(_Token, Phase, #{transport := T} = State) when T =:= tcp; T =:= ssh ->
    Prompt = case Phase of awaiting_invite -> ?INVITE_PROMPT; _ -> ?NAME_PROMPT end,
    send_raw(State, ["Session resume requires an encrypted TLS connection.\r\n", Prompt]),
    {retry, State};
handle_resume_session(Token, Phase, #{failures := N, conn_info := ConnInfo} = State) ->
    case uptimerl_resume:consume(Token) of
        {ok, #{name := Name, room := Room0} = Info} ->
            case reattach_invite(maps:get(invite_id, Info, undefined)) of
                revoked ->
                    Prompt = case Phase of awaiting_invite -> ?INVITE_PROMPT; _ -> ?NAME_PROMPT end,
                    send_raw(State, ["That session cannot be resumed.\r\n", Prompt]),
                    {retry, State#{failures := N + 1}};
                NextInviteId ->
                    cancel_login_timer(State),
                    Subject = maps:get(subject, Info, guest),
                    Role = maps:get(role, Info, guest),
                    Room = case uptimerl_registry:lookup_room(Room0) of {ok, _} -> Room0; error -> ?START_ROOM end,
                    Region = room_region(Room),
                    Badge = maps:get(badge, ConnInfo, <<"[TLS]">>),
                    Meta = #{
                        role => Role,
                        badge => Badge,
                        title => maps:get(title, Info, <<"Traveler">>),
                        deeds => 0,
                        subject => Subject,
                        line => maps:get(line, State, undefined)
                    },
                    ok = uptimerl_registry:takeover_session(Name, Room, self(), Meta),
                    Saved = case uptimerl_store:load_journal(Subject) of
                        {error, unavailable} -> not_found;
                        Other -> Other
                    end,
                    Mode0 = maps:get(mode, Info, standard),
                    Mode = case State of #{screen_reader := true} -> reader; _ -> Mode0 end,
                    State1 = apply_journal(Saved, State#{
                        phase := playing,
                        login_timer := undefined,
                        name := Name,
                        subject := Subject,
                        role := Role,
                        invite_id := NextInviteId,
                        room := Room,
                        region := Region,
                        visited := lists:usort([Room | maps:get(visited, State, [?START_ROOM])]),
                        theme := maps:get(theme, Info, plain),
                        mode := Mode,
                        hud := maps:get(hud, Info, false),
                        brief := maps:get(brief, Info, false),
                        title := maps:get(title, Info, <<"Traveler">>)
                    }),
                    ok = uptimerl_registry:update_session_meta(Name, #{
                        badge => Badge,
                        title => maps:get(title, State1),
                        deeds => length(maps:get(deeds, State1))
                    }),
                    ok = uptimerl_traces:arrived(),
                    _ = uptimerl_room:enter(Room, Name, self()),
                    State2 = issue_resume_token(State1),
                    send_line(State2, accent, <<"Welcome back, ", Name/binary, ". Your session resumed.">>),
                    ok = show_room(State2, false),
                    send_raw(State2, prompt(State2)),
                    ok = sync_line(State2),
                    {ok, State2}
            end;
        {error, _} ->
            Prompt = case Phase of awaiting_invite -> ?INVITE_PROMPT; _ -> ?NAME_PROMPT end,
            send_raw(State, ["That session cannot be resumed.\r\n", Prompt]),
            {retry, State#{failures := N + 1}}
    end.

reattach_invite(undefined) ->
    undefined;
reattach_invite(InviteId) when is_integer(InviteId) ->
    case uptimerl_gate:reattach(InviteId) of
        ok -> InviteId;
        {error, revoked} -> revoked;
        {error, unknown} -> undefined;
        {error, unavailable} -> InviteId
    end.

issue_resume_token(#{transport := T} = State) when T =:= tcp; T =:= ssh ->
    State;
issue_resume_token(#{phase := playing} = State) ->
    case uptimerl_resume:issue(resume_info(State)) of
        {ok, TokenId, RawToken} ->
            ok = send_control(State, <<255, 250, 200, "RESUME:", RawToken/binary, 255, 240>>),
            State#{resume_token_id := TokenId};
        {error, _} ->
            State
    end;
issue_resume_token(State) ->
    State.

revoke_resume_token(#{resume_token_id := TokenId} = State) when is_binary(TokenId) ->
    ok = uptimerl_resume:revoke(TokenId),
    ok = send_control(State, <<255, 250, 200, "RESUME:CLEAR", 255, 240>>),
    ok;
revoke_resume_token(_) ->
    ok.

resume_info(State) ->
    #{
        name => maps:get(name, State),
        room => maps:get(room, State, ?START_ROOM),
        region => maps:get(region, State, switchyard),
        theme => maps:get(theme, State, plain),
        mode => maps:get(mode, State, standard),
        hud => maps:get(hud, State, false),
        brief => maps:get(brief, State, false),
        role => maps:get(role, State, guest),
        subject => maps:get(subject, State, guest),
        title => maps:get(title, State, <<"Traveler">>),
        invite_id => maps:get(invite_id, State, undefined)
    }.

sync_line(#{phase := playing} = State) ->
    ok = uptimerl_resume:update(maps:get(resume_token_id, State, undefined), resume_info(State)),
    case maps:get(line, State, undefined) of
        LinePid when is_pid(LinePid) ->
            Snapshot = maps:with([
                phase, name, title, room, region, visited, hp, max_hp, atk_bonus, braced,
                coins, inventory, equipment, lantern_fuel, lantern_lit, quests, deeds, notes,
                witnessed_seam, theme, mode, hud, brief, aliases, role, subject, walk,
                screen_reader, invite_id, resume_token_id
            ], State),
            uptimerl_line:sync(LinePid, Snapshot);
        undefined ->
            ok
    end;
sync_line(_) ->
    ok.

room_region(RoomId) ->
    case uptimerl_world_data:room_spec(RoomId) of
        {ok, #{region := Reg}} -> Reg;
        error -> switchyard
    end.

%% Only letters that would be accepted are repeated back.
name_idea(Typed) ->
    Words = re:split(Typed, "[^A-Za-z0-9_-]+", [{return, binary}]),
    case [W || W <- Words, valid_name(W), not uptimerl_world_data:reserved_name(W)] of
        [Idea | _] -> [" For example: ", Idea];
        [] -> []
    end.

valid_name(Bin) when byte_size(Bin) >= 1, byte_size(Bin) =< 20 ->
    lists:all(
        fun(C) ->
            (C >= $a andalso C =< $z) orelse
            (C >= $A andalso C =< $Z) orelse
            (C >= $0 andalso C =< $9) orelse
            C =:= $_ orelse C =:= $-
        end,
        binary_to_list(Bin)
    );
valid_name(_) ->
    false.

run_chain([], State) ->
    {continue, State};
run_chain([RawCmd | Rest], #{aliases := Aliases, history := Hist} = State) ->
    Parsed = uptimerl_cmd:parse(RawCmd, Aliases),
    {ActualRaw, ActualCmd} =
        case {Parsed, Hist} of
            {repeat_last, [Last | _]} -> {Last, uptimerl_cmd:parse(Last, Aliases)};
            {repeat_last, []} -> {RawCmd, empty};
            _ -> {RawCmd, Parsed}
        end,
    NextHist =
        case ActualCmd of
            empty -> Hist;
            history -> Hist;
            _ -> lists:sublist([ActualRaw | Hist], 20)
        end,
    case attempt(ActualCmd, ActualRaw, State#{history := NextHist}) of
        {stop, Reason, FinalState} ->
            {stop, Reason, FinalState};
        {continue, NextState} ->
            run_chain(Rest, NextState)
    end.

%% A core service that is restarting, slow, or offline costs a player one
%% command and not their connection.
attempt(Cmd, Line, State) ->
    Resolved = understood(Cmd, Line, State),
    ok = notify_director(Resolved, State),
    try
        exec_cmd(Resolved, State)
    catch
        exit:{_, {gen_server, call, [Service | _]}}
          when Service =:= uptimerl_chronicle;
               Service =:= uptimerl_registry;
               Service =:= uptimerl_store;
               Service =:= uptimerl_clock;
               Service =:= uptimerl_traces;
               Service =:= uptimerl_vote;
               Service =:= uptimerl_gate;
               Service =:= uptimerl_law_mgr;
               Service =:= uptimerl_director ->
            Msg =
                case Service of
                    uptimerl_chronicle ->
                        <<"The chronicle is being put back together, so that did not work. Try again in a moment.">>;
                    _ ->
                        iolist_to_binary(io_lib:format(
                            "Service ~p is being put back together or offline, so that did not work. Try again in a moment.",
                            [Service]
                        ))
                end,
            send_line(State, alert, Msg),
            {continue, State}
    end.

notify_director(quit, #{name := Name}) when is_binary(Name) ->
    uptimerl_director:note_departure(Name);
notify_director(Cmd, #{name := Name, room := Room}) when is_binary(Name), is_atom(Room) ->
    Tag = case Cmd of T when is_tuple(T) -> element(1, T); A -> A end,
    case lists:member(Tag, [help, read, read_board, review, notes, note, journal, history, empty]) of
        true -> uptimerl_director:note_quiet(Name, Room);
        false -> uptimerl_director:note_activity(Name, Room)
    end;
notify_director(_, _) ->
    ok.

%% Second thoughts about a line that is not a command. Naming something in the
%% room looks at it, and a question about a topic goes to whoever knows it.
understood({unknown, _, _} = Unknown, Line, #{room := Room}) ->
    Low = string:lowercase(string:trim(Line)),
    Words = string:lexemes(Low, " ?!.,'"),
    case wondering(Words) of
        true -> {help, <<"place">>};
        false -> understood(Unknown, Low, Words, Room)
    end;
understood(Cmd, _Line, _State) ->
    Cmd.

%% What newcomers ask first.
wondering([W | _] = Words) when W =:= <<"what">>; W =:= <<"whats">>; W =:= <<"wtf">> ->
    lists:member(<<"place">>, Words) orelse lists:member(<<"town">>, Words) orelse
        Words =:= [<<"what">>, <<"is">>, <<"this">>];
wondering(_) ->
    false.

understood(Unknown, Low, Words, Room) ->
    case uptimerl_room:info(Room) of
        {ok, #{fixtures := Fixtures}} ->
            case lists:member(Low, Fixtures) orelse uptimerl_mob:called(Room, Low) of
                true ->
                    {examine, Low};
                false when length(Words) =/= 2 ->
                    case uptimerl_mob:who_knows(Room, Words) of
                        {ok, MobId, Topic} -> {ask, atom_to_binary(MobId), Topic};
                        error when length(Words) > 2 -> {unknown, hd(Words), aloud};
                        error -> Unknown
                    end;
                false ->
                    Unknown
            end;
        {error, _} ->
            Unknown
    end.

%% Command execution
exec_cmd(empty, State) ->
    {continue, State};

exec_cmd(quit, #{name := Name} = State) ->
    ok = revoke_resume_token(State),
    send_line(State, accent, <<"Goodbye, ", Name/binary, ". Your session exits normally and will not be restarted. Somewhere, Mara notices that you're allowed to do that.">>),
    {stop, normal, State};

exec_cmd({look, <<>>}, State) ->
    ok = show_room(State),
    {continue, State};
exec_cmd({look, Target}, State) ->
    exec_cmd({examine, Target}, State);

exec_cmd({move, Dir}, #{room := CurRoom, name := Name} = State) ->
    case find_exit(CurRoom, Dir) of
        unavailable ->
            {continue, room_unavailable(State)};
        error ->
            Ways = [atom_to_binary(D) || D <- lists:sort(maps:keys(uptimerl_room:exits(CurRoom)))],
            send_line(State, dim, iolist_to_binary(
                ["There is no exit in that direction. From here you can go: ", lists:join(", ", Ways), "."])),
            {continue, record_review(#{type => move_failed, room => CurRoom, reason => no_exit}, State)};
        {ok, DestRoom} ->
            case check_carry_limit(State) of
                {error, OverMsg} ->
                    send_line(State, alert, OverMsg),
                    {continue, record_review(#{type => move_failed, room => CurRoom, reason => encumbered}, State)};
                ok ->
                    case relocate(DestRoom, State) of
                        {ok, Meta, Moved} ->
                            notify_followers(CurRoom, Name, Dir, DestRoom),
                            Visited = maps:get(visited, State, []),
                            AlreadyVisited = lists:member(DestRoom, Visited),
                            NextVisited = case AlreadyVisited of true -> Visited; false -> [DestRoom | Visited] end,
                            NextState = grant_deed(first_steps, Moved#{visited := NextVisited}),
                            UseBrief = maps:get(brief, NextState, false) andalso AlreadyVisited,
                            ok = show_room(NextState, UseBrief),
                            maybe_gravity_stair_note(Meta, NextState),
                            {continue, record_review(#{type => moved, room => DestRoom, dir => Dir}, arrived(NextState))};
                        {error, _} ->
                            DirBin = atom_to_binary(Dir, utf8),
                            send_line(State, alert, <<"The room to the ", DirBin/binary,
                                " is being rebuilt by the Loom. You are still where you were. Try '", DirBin/binary, "' again in a moment.">>),
                            {continue, record_review(#{type => move_failed, room => CurRoom, reason => rebuilding}, State)}
                    end
            end
    end;

exec_cmd({map, region}, #{room := Room, region := Region} = State) ->
    send_raw(State, uptimerl_map:render_region_map(Room, Region, render_opts(State))),
    {continue, State};

exec_cmd({map, world}, #{room := Room} = State) ->
    send_raw(State, uptimerl_map:render_world_map(Room, render_opts(State))),
    {continue, State};

exec_cmd(where, #{room := Room, region := Region} = State) ->
    case uptimerl_room:info(Room) of
        {ok, #{title := Title, schema_vsn := SV}} ->
            Phase = uptimerl_clock:current_phase(),
            Msg = iolist_to_binary(io_lib:format(
                "You are in ~s (~p, region ~p, room schema v~p). World time phase: ~p.",
                [Title, Room, Region, SV, Phase]
            )),
            send_line(State, accent, Msg),
            {continue, State};
        {error, _} ->
            {continue, room_unavailable(State)}
    end;

exec_cmd(exits, #{room := Room} = State) ->
    Exits = uptimerl_room:exits(Room),
    case map_size(Exits) of
        0 ->
            send_line(State, dim, <<"No obvious exits.">>);
        _ ->
            Pairs = [
                io_lib:format("~p -> ~p", [Dir, Dest])
                || {Dir, Dest} <- lists:sort(maps:to_list(Exits))
            ],
            send_line(State, accent, iolist_to_binary(["Exits: ", string:join(Pairs, ", ")]))
    end,
    {continue, State};

exec_cmd(weather, State) ->
    Phase = uptimerl_clock:current_phase(),
    Msg = iolist_to_binary(io_lib:format(
        "Weather: ~p (law_weather v~p) - ~s\r\nTime phase: ~p (law_time v~p, lantern burn ~p/tick).",
        [law_weather:condition(), law_weather:vsn(), uptimerl_law:call(law_weather, ambient_line, []),
         Phase, law_time:vsn(), uptimerl_law:call(law_time, lantern_burn, [])]
    )),
    send_line(State, normal, Msg),
    {continue, State};

%% Right after a sentence was not understood, 'say' alone speaks it.
exec_cmd({say, <<>>}, #{unsaid := Line, history := [_, Line | _]} = State) ->
    exec_cmd({say, Line}, State#{unsaid := undefined});
exec_cmd({say, <<>>}, State) ->
    send_line(State, dim, <<"Say what?">>),
    {continue, State};
exec_cmd({say, Text}, #{room := Room, name := Name} = State) ->
    {continue, room_result(uptimerl_room:say(Room, Name, Text), State)};

exec_cmd({emote, <<>>}, State) ->
    send_line(State, dim, <<"Emote what?">>),
    {continue, State};
exec_cmd({emote, Action}, #{room := Room, name := Name} = State) ->
    {continue, room_result(uptimerl_room:emote(Room, Name, Action), State)};

exec_cmd({shout, <<>>}, State) ->
    send_line(State, dim, <<"Shout what?">>),
    {continue, State};
exec_cmd({shout, Text}, #{room := Room, name := Name} = State) ->
    {continue, room_result(uptimerl_room:shout(Room, Name, Text), State)};

exec_cmd({tell, <<>>, _}, State) ->
    send_line(State, dim, <<"Usage: tell <player> <message>">>),
    {continue, State};
exec_cmd({tell, _Target, <<>>}, State) ->
    send_line(State, dim, <<"Tell them what?">>),
    {continue, State};
exec_cmd({tell, Target, Msg}, #{name := Name} = State) ->
    case uptimerl_registry:lookup_session(Target) of
        {ok, #{name := TargetName, pid := Pid}} when Pid =/= self() ->
            Pid ! {private_tell, Name, self(), Msg},
            send_line(State, accent, <<"[You tell ", TargetName/binary, "]: \"", Msg/binary, "\"">>),
            {continue, State};
        {ok, _} ->
            send_line(State, dim, <<"You mutter quietly to yourself.">>),
            {continue, State};
        error ->
            send_line(State, dim, <<"No connected player by that name. Check 'who'.">>),
            {continue, State}
    end;

exec_cmd({mute, <<>>}, #{muted := Muted} = State) ->
    case maps:values(Muted) of
        [] -> send_line(State, dim, <<"You have muted nobody. Usage: mute <player>">>);
        Names -> send_line(State, normal, iolist_to_binary(["Muted: ", lists:join(", ", Names)]))
    end,
    {continue, State};
exec_cmd({mute, Target}, #{name := Name, muted := Muted} = State) ->
    case uptimerl_registry:lookup_session(Target) of
        {ok, #{name := Name}} ->
            send_line(State, dim, <<"You cannot mute yourself.">>),
            {continue, State};
        {ok, #{name := Found}} ->
            send_line(State, normal, <<"You will not see what ", Found/binary, " says until you 'unmute ", Found/binary, "' or leave.">>),
            {continue, State#{muted := Muted#{string:lowercase(Found) => Found}}};
        error ->
            send_line(State, dim, <<"No connected player by that name. Check 'who'.">>),
            {continue, State}
    end;
exec_cmd({unmute, Target}, #{muted := Muted} = State) ->
    case maps:take(string:lowercase(Target), Muted) of
        {Found, Rest} ->
            send_line(State, normal, <<"You can see what ", Found/binary, " says again.">>),
            {continue, State#{muted := Rest}};
        error ->
            send_line(State, dim, <<"You have not muted anyone by that name.">>),
            {continue, State}
    end;

exec_cmd({report, About, Reason}, State) when About =:= <<>>; Reason =:= <<>> ->
    send_line(State, dim, <<"Usage: report <player> <what happened>">>),
    {continue, State};
exec_cmd({report, About, Reason}, #{name := Name} = State) ->
    case uptimerl_gate:report(Name, About, Reason) of
        ok ->
            lists:foreach(
                fun(#{pid := Pid, role := host}) -> Pid ! {world_msg, alert, <<"A player sent a report. Type 'reports' to read it.">>};
                   (_) -> ok
                end,
                uptimerl_registry:who()
            ),
            send_line(State, normal, <<"Your report is waiting for the host. Nobody else can see it. You can also 'mute' them now.">>);
        {error, too_many} ->
            send_line(State, dim, <<"You have already sent five reports this visit. The host has them.">>);
        {error, _} ->
            send_line(State, alert, <<"Your report could not be sent. Try again in a moment.">>)
    end,
    {continue, State};

exec_cmd(Cmd, #{role := Role} = State)
  when Role =/= host,
       (Cmd =:= invites orelse Cmd =:= reports orelse
        element(1, Cmd) =:= invite orelse element(1, Cmd) =:= revoke orelse element(1, Cmd) =:= kick orelse
        element(1, Cmd) =:= unpost) ->
    send_line(State, dim, <<"Only a host can do that.">>),
    {continue, State};
exec_cmd({invite, Arg}, State) ->
    case invite_terms(Arg) of
        {ok, Seats, Hours} ->
            case uptimerl_gate:invite(guest, Seats, Hours) of
                {ok, #{id := Id, code := Code}} ->
                    send_line(State, title, iolist_to_binary(io_lib:format("Invitation ~p, shown once:", [Id]))),
                    send_raw(State, ["  ", Code, "\r\n"]),
                    send_line(State, normal, iolist_to_binary(io_lib:format(
                        "Lets in ~p at a time for ~p hours. Send it privately. 'revoke ~p' withdraws it.", [Seats, Hours, Id])));
                {error, too_many} ->
                    send_line(State, dim, <<"There are too many open invitations. Revoke some first.">>);
                {error, _} ->
                    send_line(State, alert, <<"No invitation was made. Try again in a moment.">>)
            end;
        error ->
            send_line(State, dim, <<"Usage: invite [people 1-50] [hours 1-168]. Without numbers: one person, 24 hours.">>)
    end,
    {continue, State};
exec_cmd(invites, State) ->
    lists:foreach(
        fun(#{id := Id, role := Role, seats := Seats, inside := In, hours_left := Hours}) ->
            Left = case Hours of infinity -> "until restart"; 0 -> "expired"; H -> io_lib:format("~p hours left", [H]) end,
            send_line(State, normal, iolist_to_binary(io_lib:format("  ~p: ~p, ~p of ~p inside, ~s", [Id, Role, In, Seats, Left])))
        end,
        uptimerl_gate:invites()
    ),
    {continue, State};
exec_cmd({revoke, Arg}, State) ->
    Result = case parse_pos_int(Arg) of {ok, Id} -> uptimerl_gate:revoke(Id); error -> {error, unknown} end,
    case Result of
        {ok, Removed} ->
            send_line(State, normal, iolist_to_binary(io_lib:format("Invitation withdrawn. ~p removed.", [Removed])));
        {error, _} ->
            send_line(State, dim, <<"No such invitation. Type 'invites' to list them.">>)
    end,
    {continue, State};
exec_cmd({kick, Target}, State) ->
    case uptimerl_registry:lookup_session(Target) of
        {ok, #{name := Found, pid := Pid}} when Pid =/= self() ->
            Note =
                case uptimerl_gate:kick(Pid) of
                    {ok, withdrawn} -> <<" has been removed and their invitation withdrawn.">>;
                    {ok, {shared, Id}} ->
                        iolist_to_binary(io_lib:format(
                            " has been removed, but their invitation is for several people. 'revoke ~p' withdraws it from everyone.", [Id]));
                    {ok, no_invitation} -> <<" has been removed. They had no invitation to withdraw.">>;
                    {error, _} -> <<" could not be removed. Try again in a moment.">>
                end,
            send_line(State, normal, <<Found/binary, Note/binary>>);
        {ok, _} ->
            send_line(State, dim, <<"To leave, type 'quit'.">>);
        error ->
            send_line(State, dim, <<"No connected player by that name. Check 'who'.">>)
    end,
    {continue, State};
exec_cmd(reports, State) ->
    case uptimerl_gate:reports() of
        [] ->
            send_line(State, normal, <<"No reports.">>);
        Reports ->
            lists:foreach(
                fun(#{from := From, about := About, reason := Reason, minutes_ago := Ago}) ->
                    send_line(State, normal, iolist_to_binary(io_lib:format(
                        "  ~p min ago, ~s about ~s: ~s", [Ago, From, About, Reason])))
                end,
                Reports
            )
    end,
    {continue, State};

exec_cmd({reply, <<>>}, State) ->
    send_line(State, dim, <<"Reply with what?">>),
    {continue, State};
exec_cmd({reply, _Msg}, #{last_tell_from := undefined} = State) ->
    send_line(State, dim, <<"Nobody has sent you a tell yet.">>),
    {continue, State};
exec_cmd({reply, Msg}, #{last_tell_from := {Target, Pid}} = State) ->
    %% Someone else may have taken the name since.
    case uptimerl_registry:lookup_session(Target) of
        {ok, #{pid := Pid}} ->
            exec_cmd({tell, Target, Msg}, State);
        _ ->
            send_line(State, dim, <<Target/binary, " has left, so your reply was not sent.">>),
            {continue, State}
    end;

exec_cmd({follow, <<>>}, #{following := undefined} = State) ->
    send_line(State, dim, <<"You are not following anyone. Usage: follow <player>">>),
    {continue, State};
exec_cmd({follow, <<>>}, #{following := Leader} = State) ->
    send_line(State, accent, <<"Currently following ", Leader/binary, ". Type 'unfollow' to stop.">>),
    {continue, State};
exec_cmd({follow, Target}, #{room := Room, name := Name} = State) ->
    case uptimerl_registry:lookup_session(Target) of
        {ok, #{name := TargetName, room := Room, pid := Pid}} when Pid =/= self() ->
            send_line(State, accent, <<"You begin following ", TargetName/binary, ".">>),
            Pid ! {chat, dim, Name, <<Name/binary, " begins following you.">>},
            {continue, State#{following := TargetName}};
        {ok, #{pid := Pid}} when Pid =:= self() ->
            send_line(State, dim, <<"You cannot follow yourself.">>),
            {continue, State};
        {ok, _} ->
            send_line(State, dim, <<"They need to be in the same room for you to follow them.">>),
            {continue, State};
        error ->
            send_line(State, dim, <<"No connected player by that name.">>),
            {continue, State}
    end;

exec_cmd(unfollow, #{following := undefined} = State) ->
    send_line(State, dim, <<"You are not following anyone.">>),
    {continue, State};
exec_cmd(unfollow, #{following := Leader} = State) ->
    send_line(State, normal, <<"You stop following ", Leader/binary, ".">>),
    {continue, State#{following := undefined}};

exec_cmd(who, State) ->
    Players = uptimerl_registry:who(),
    Lines = [
        io_lib:format("  ~-16s ~-18s in ~-18s deeds:~p  ~s\r\n", [
            N,
            maps:get(title, P, <<"Traveler">>),
            atom_to_list(R),
            maps:get(deeds, P, 0),
            maps:get(badge, P, <<"[TCP]">>)
        ])
        || #{name := N, room := R} = P <- Players
    ],
    send_line(State, title, iolist_to_binary(io_lib:format("Connected players (~p):", [length(Players)]))),
    send_raw(State, uptimerl_render:style(normal, Lines, maps:get(theme, State))),
    case {Players, uptimerl_traces:last_left()} of
        {[_], Ago} when is_integer(Ago) ->
            send_line(State, dim, iolist_to_binary(["You are alone here. The last person to leave went ", uptimerl_memory:elapsed(Ago), " ago."]));
        _ ->
            ok
    end,
    {continue, State};

exec_cmd(uptime, State) ->
    Stats = uptimerl_chronicle:stats(),
    send_raw(State, uptimerl_render:uptime_badge(Stats, render_opts(State))),
    {continue, State};

exec_cmd(chronicle, State) ->
    Events = uptimerl_chronicle:recent_events(12),
    send_line(State, title, <<"RECENT WORLD CHRONICLE:">>),
    lists:foreach(
        fun(E) ->
            send_line(State, normal, <<"  * ", E/binary>>),
            %% The title of a notice is a player's.
            [caution_left([E], State) || binary:match(E, <<" posted notice #">>) =/= nomatch]
        end,
        Events
    ),
    {continue, State};

exec_cmd(hall, State) ->
    #{
        uptime_ms := UpMs,
        restarts := Restarts,
        law_upgrades := LawUps,
        top_reconstructed := TopRec,
        law_history := LawHist,
        board_count := BoardCount
    } = uptimerl_chronicle:hall_summary(),
    Players = uptimerl_registry:who(),
    send_line(State, title, <<"HALL OF KEEPERS :: WORLD LEDGER">>),
    send_line(State, accent, iolist_to_binary(io_lib:format(
        "  Uptime: ~s  |  Laws upgraded: ~p  |  Crashes survived: ~p  |  Notices: ~p  |  Online: ~p",
        [uptimerl_render:format_duration(UpMs), LawUps, Restarts, BoardCount, length(Players)]))),
    case TopRec of
        [] ->
            send_line(State, dim, <<"  Most reconstructed entities: none yet (zero crashes so far).">>);
        _ ->
            send_line(State, accent, <<"  Most reconstructed entities:">>),
            lists:foreach(
                fun(#{kind := K, id := Id, incarnation := Inc}) ->
                    send_line(State, normal, iolist_to_binary(io_lib:format(
                        "    ~-6s ~-18s incarnation #~p", [K, Id, Inc])))
                end,
                TopRec
            )
    end,
    case LawHist of
        [] ->
            send_line(State, dim, <<"  Recent law upgrades: none yet.">>);
        _ ->
            send_line(State, accent, <<"  Recent law upgrades:">>),
            lists:foreach(
                fun(#{module := M, from := F, to := T, profile := P}) ->
                    send_line(State, normal, iolist_to_binary(io_lib:format(
                        "    ~-14s v~p -> v~p (~p)", [M, F, T, P])))
                end,
                LawHist
            )
    end,
    {continue, State};

exec_cmd(laws, State) ->
    Laws = uptimerl_law_mgr:list_laws(),
    send_line(State, title, <<"ACTIVE WORLD LAWS (hot-loadable OTP modules):">>),
    lists:foreach(
        fun(#{module := Mod, vsn := Vsn, profile := Prof, describe := Desc, recorded := Recorded}) ->
            Note = case Recorded of true -> ""; false -> " [in force, not yet in the chronicle]" end,
            Line = iolist_to_binary(io_lib:format("  ~-14s v~-3s (~-12s) - ~s~s",
                [Mod, integer_to_list(Vsn), Prof, Desc, Note])),
            send_line(State, normal, Line)
        end,
        Laws
    ),
    {continue, State};

exec_cmd(trian, State) ->
    send_line(State, title, <<"TRIAN: what would a proposed rule change?">>),
    send_line(State, normal, <<"Proposal: a steep climb halves what you can carry.">>),
    lists:foreach(
        fun({Move, #{load := Load} = Facts}) ->
            send_line(State, normal, iolist_to_binary(
                ["Going ", Move, " with ", integer_to_binary(Load), " stones:"])),
            send_line(State, accent, trian_result(uptimerl_trian:compare(Facts)))
        end,
        uptimerl_trian:examples(uptimerl_law:call(law_gravity, max_carry, []))
    ),
    send_line(State, dim, <<"This was only a comparison. Nothing was changed.">>),
    {continue, State};

exec_cmd({inspect, Target0}, State) ->
    [Target | _] = binary:split(string:trim(Target0), <<" ">>),
    Mod = resolve_law_atom(Target),
    case uptimerl_law_mgr:inspect_law(Mod) of
        {ok, #{module := M, vsn := Vsn, profile := Prof, describe := Desc, presets := Presets, probation_ms := Left}} ->
            PresetStr = string:join([atom_to_list(P) || P <- Presets], ", "),
            send_line(State, title, iolist_to_binary(io_lib:format("~p (v~p, profile: ~p)", [M, Vsn, Prof]))),
            send_line(State, normal, <<"  ", Desc/binary>>),
            send_line(State, dim, iolist_to_binary(io_lib:format("  Known presets: ~s", [PresetStr]))),
            [send_line(State, accent, iolist_to_binary(io_lib:format(
                "  New: for another ~b seconds the world goes back to the version before it if this one fails.", [Left div 1000 + 1])))
             || Left > 0],
            ok;
        {error, unknown_law} ->
            send_line(State, dim, <<"No such law. Try: laws, or inspect law_gravity.">>)
    end,
    {continue, State};

exec_cmd({attune, <<>>, _}, State) ->
    send_line(State, dim, <<"Usage: attune <law> <preset> (in the Law Hall with the Signet of Uptime).">>),
    {continue, State};
exec_cmd({attune, _Law, <<>>}, State) ->
    send_line(State, dim, <<"Usage: attune <law> <preset> (try 'inspect gravity' to see presets).">>),
    {continue, State};
exec_cmd({attune, LawBin, PresetBin}, #{role := MyRole} = State) ->
    case MyRole =:= host orelse not uptimerl_gate:required() of
        true ->
            attune(LawBin, PresetBin, State);
        false ->
            send_line(State, dim, <<"In an invite-only world, only a host may change its laws.">>),
            {continue, State}
    end;

exec_cmd({leave, <<>>}, State) ->
    send_line(State, dim, <<"To leave the world, type 'quit'. To leave a mark here for whoever comes next: leave <a few words>">>),
    {continue, State};
exec_cmd({leave, Text}, #{room := Room, subject := Subject, name := Name} = State) ->
    case uptimerl_traces:leave(Room, Subject, Text) of
        {ok, What} ->
            Hours = application:get_env(uptimerl, mark_hours, 168),
            Kept = case uptimerl_store:enabled() of true -> " It is saved to disk."; false -> "" end,
            Old = case What of replaced -> "It takes the place of your earlier one. "; new -> "" end,
            send_line(State, accent, iolist_to_binary([
                "You leave a mark. ", Old, "Unlike talk, it stays when you go: up to ", uptimerl_memory:elapsed(Hours * 3600),
                ", or until newer ones need the place. It carries no name.", Kept, " Type 'erase' to take it back."])),
            _ = uptimerl_room:broadcast_except(Room, Name, <<Name/binary, " leaves a mark here.">>);
        {error, Why} ->
            send_line(State, dim, iolist_to_binary(no_mark(Why)))
    end,
    {continue, State};

exec_cmd({erase, Arg}, #{room := Room, subject := Subject, role := Role} = State) ->
    Here = [Id || #{id := Id} <- uptimerl_traces:here(Room)],
    Erased =
        case parse_pos_int(Arg) of
            {ok, Id} -> uptimerl_traces:erase(Id, Subject, Role);
            %% Without a number: your own in this room, whoever you are.
            error when Arg =:= <<>> -> lists:foldl(
                fun(_, ok) -> ok; (Id, _) -> uptimerl_traces:erase(Id, Subject, guest) end, {error, unknown}, Here);
            error -> {error, usage}
        end,
    Text =
        case Erased of
            ok -> <<"The mark is gone.">>;
            {error, usage} -> <<"Usage: erase, for your mark in this room, or erase <number>.">>;
            {error, not_yours} when Arg =/= <<>> -> <<"Only whoever left that mark, or a host, can erase it.">>;
            {error, unavailable} -> <<"That mark could not be erased. Try again in a moment.">>;
            {error, _} when Arg =:= <<>> -> <<"You have no mark in this room.">>;
            {error, _} -> <<"There is no mark with that number.">>
        end,
    send_line(State, dim, Text),
    {continue, State};

exec_cmd({propose, Law, Preset}, #{room := archive_hall, name := Name} = State) ->
    Mod = resolve_law_atom(Law),
    Said =
        case resolve_preset_atom(Mod, Preset) of
            {ok, P} -> uptimerl_vote:propose(Name, Mod, P);
            error -> {error, unknown}
        end,
    case Said of
        ok ->
            {continue, State};
        {error, Why} ->
            send_line(State, dim, not_proposed(Why)),
            {continue, record_review(#{type => vote_proposed, room => archive_hall, outcome => review_reason(Why)}, State)}
    end;
exec_cmd({propose, _, _}, State) ->
    send_line(State, dim, <<"Laws are proposed and voted on in the Law Hall, east of the Brass Gate.">>),
    {continue, State};

exec_cmd({vote, Choice}, #{room := archive_hall} = State) when Choice =:= <<"yes">>; Choice =:= <<"no">> ->
    ChoiceAtom = binary_to_existing_atom(Choice),
    {Outcome, Text} =
        case uptimerl_vote:vote(ChoiceAtom) of
            ok -> {ok, <<"You vote ", Choice/binary, ". It counts while you stay, and you can change it.">>};
            {error, none} -> {none, <<"Nothing is being voted on. Try: propose gravity low_g">>};
            {error, unavailable} -> {unavailable, <<"Votes cannot be counted right now. Try again in a moment.">>}
        end,
    send_line(State, accent, Text),
    {continue, record_review(#{type => voted, room => archive_hall, choice => ChoiceAtom, outcome => Outcome}, State)};
exec_cmd({vote, _}, State) ->
    Text =
        case uptimerl_vote:standing() of
            {open, What, Left} ->
                [<<"The Law Hall is voting on ">>, What, <<" for another ">>, integer_to_binary(Left), <<" seconds. There, type 'vote yes' or 'vote no'.">>];
            _ ->
                <<"Nothing is being voted on. In the Law Hall, try: propose gravity low_g">>
        end,
    send_line(State, dim, iolist_to_binary(Text)),
    {continue, State};

exec_cmd(withdraw, #{role := Role, room := Room} = State) ->
    {NextState, Text} =
        case uptimerl_vote:withdraw(Role) of
            ok -> {State, <<"The proposal is withdrawn.">>};
            {error, not_yours} -> {record_review(#{type => vote_withdrawn, room => Room, outcome => not_yours}, State), <<"Only the person who made the proposal, or a host, can withdraw it.">>};
            {error, _} -> {record_review(#{type => vote_withdrawn, room => Room, outcome => none}, State), <<"Nothing is being voted on.">>}
        end,
    send_line(NextState, dim, Text),
    {continue, NextState};

exec_cmd(loom, #{region := Region} = State) ->
    Data = #{
        region => Region,
        processes => uptimerl_registry:region_processes(Region),
        laws => uptimerl_law_mgr:list_laws()
    },
    send_raw(State, uptimerl_render:loom_view(Data, render_opts(State))),
    {continue, State};

exec_cmd(beam, State) ->
    Stats = uptimerl:beam_stats(),
    send_raw(State, uptimerl_render:beam_view(Stats, render_opts(State))),
    {continue, State};

exec_cmd(inventory, #{inventory := Inv, equipment := Eq, coins := Coins, lantern_fuel := Fuel, lantern_lit := Lit} = State) ->
    Carry = total_apparent_weight(State),
    Limit = uptimerl_law:call(law_gravity, max_carry, []),
    send_line(State, title, iolist_to_binary(io_lib:format(
        "INVENTORY  |  Coins: ~p copper  |  Weight: ~p/~p stones (gravity v~p)",
        [Coins, Carry, Limit, law_gravity:vsn()]
    ))),
    EqLines = [
        io_lib:format("  [~-7s] ~s\r\n", [Slot, item_display(Id)])
        || {Slot, Id} <- lists:sort(maps:to_list(Eq)), Id =/= undefined
    ],
    case EqLines of
        [] -> send_line(State, dim, <<"  Equipped: none">>);
        _ ->
            send_line(State, accent, <<"  Equipped:">>),
            send_raw(State, uptimerl_render:style(normal, EqLines, maps:get(theme, State)))
    end,
    case Inv of
        [] -> send_line(State, dim, <<"  Pack: empty">>);
        _ ->
            Names = [item_display(Id) || Id <- Inv],
            send_line(State, normal, iolist_to_binary(["  Pack: ", string:join(Names, ", ")]))
    end,
    case has_item(brass_lantern, State) of
        true ->
            StatusStr = case Lit of true -> "LIT"; false -> "unlit" end,
            send_line(State, dim, iolist_to_binary(io_lib:format("  Brass lantern: ~s (~p oil)", [StatusStr, Fuel])));
        false ->
            ok
    end,
    {continue, State};

exec_cmd(status, #{name := Name, title := Title, hp := Hp, max_hp := MaxHp, coins := Coins, theme := Theme, mode := Mode, hud := Hud, brief := Brief, telnet := TState, deeds := Deeds, conn_info := ConnInfo} = State) ->
    {W, H} = uptimerl_telnet:size(TState),
    TType = uptimerl_telnet:ttype(TState),
    Atk = player_attack(State),
    Arm = player_armor(State),
    Proto = maps:get(protocol, ConnInfo),
    Group = maps:get(group, ConnInfo),
    Cipher = maps:get(cipher, ConnInfo),
    Badge = maps:get(badge, ConnInfo),
    send_line(State, title, iolist_to_binary(io_lib:format("~s, ~s  ~s", [Name, Title, Badge]))),
    send_line(State, normal, iolist_to_binary(io_lib:format(
        "  Vigor: ~p/~p  |  Attack: ~p  |  Armor: ~p  |  Coins: ~p  |  Deeds: ~p/8",
        [Hp, MaxHp, Atk, Arm, Coins, length(Deeds)]
    ))),
    send_line(State, dim, iolist_to_binary(io_lib:format(
        "  Terminal: ~px~p (~s)  |  Theme: ~p  |  Mode: ~p  |  HUD: ~p  |  Brief: ~p",
        [W, H, TType, Theme, Mode, Hud, Brief]
    ))),
    send_line(State, dim, iolist_to_binary(io_lib:format(
        "  Link: ~s  |  Key exchange: ~s  |  Cipher: ~s",
        [Proto, Group, Cipher]
    ))),
    {continue, State};

exec_cmd(deeds, #{deeds := Earned} = State) ->
    AllDeeds = [
        {first_steps, <<"First Steps - explore beyond the Brass Gate">>},
        {lantern_bearer, <<"Lantern Bearer - light a brass lantern in the dark">>},
        {seam_witness, <<"Seam Witness - witness a live supervisor restart or law upgrade">>},
        {valve_opener, <<"Valve Opener - spawn the hidden Loom Sanctum live">>},
        {artisan, <<"Artisan - craft an item at the Tinker's Workbench">>},
        {dragon_friend, <<"Dragon Friend - appease Vaelith with the Harmonic Key">>},
        {dragon_slayer, <<"Dragon Slayer - defeat Vaelith under live law_combat">>},
        {law_attuner, <<"Law Attuner - hot-patch a world law from the Law Hall">>}
    ],
    send_line(State, title, iolist_to_binary(io_lib:format("DEEDS AND ACHIEVEMENTS (~p/~p):", [length(Earned), length(AllDeeds)]))),
    lists:foreach(
        fun({Key, Label}) ->
            Mark = case lists:member(Key, Earned) of true -> "[x] "; false -> "[ ] " end,
            Role = case lists:member(Key, Earned) of true -> accent; false -> dim end,
            send_line(State, Role, <<"  ", (list_to_binary(Mark))/binary, Label/binary>>)
        end,
        AllDeeds
    ),
    {continue, State};

exec_cmd(hint, State) ->
    {HintMsg, Next} = next_hint(State),
    send_line(State, accent, <<"Hint: ", HintMsg/binary>>),
    {continue, Next};

exec_cmd(quests, #{quests := Q, witnessed_seam := Witnessed} = State) ->
    send_line(State, title, <<"QUEST LOG:">>),
    send_line(State, normal, iolist_to_binary(io_lib:format(
        "  1. The Barkeep's Delivery (Tavern Quest): ~p", [maps:get(tavern, Q)]))),
    send_line(State, normal, iolist_to_binary(io_lib:format(
        "  2. Witness the Seam (Archivist Wren):     ~p (seam witnessed: ~p)", [maps:get(seam, Q), Witnessed]))),
    send_line(State, normal, iolist_to_binary(io_lib:format(
        "  3. The Furnace Crown (Vaelith):           ~p", [maps:get(crown, Q)]))),
    {continue, State};

exec_cmd({get, Query}, #{room := Room, inventory := Inv} = State) ->
    case uptimerl_room:take_item(Room, Query) of
        {ok, ItemId} ->
            {ok, #{name := IName}} = uptimerl_world_data:item_spec(ItemId),
            send_line(State, accent, <<"You pick up ", IName/binary, ".">>),
            {continue, record_review(#{type => item_taken, room => Room, item => ItemId}, State#{inventory := [ItemId | Inv]})};
        {error, not_found} ->
            send_line(State, dim, <<"You do not see that here.">>),
            {continue, State};
        {error, Reason} ->
            send_line(State, alert, iolist_to_binary(io_lib:format("Cannot take item (~p).", [Reason]))),
            {continue, State}
    end;

exec_cmd({drop, Query, ground}, #{room := Room, inventory := Inv} = State) ->
    case take_from_inventory(Query, Inv) of
        {ok, ItemId, RestInv} ->
            case uptimerl_room:drop_item(Room, ItemId) of
                ok ->
                    {ok, #{name := IName}} = uptimerl_world_data:item_spec(ItemId),
                    send_line(State, normal, <<"You drop ", IName/binary, ".">>),
                    {continue, record_review(#{type => item_dropped, room => Room, item => ItemId}, State#{inventory := RestInv})};
                {error, _} ->
                    {continue, room_unavailable(State)}
            end;
        error ->
            send_line(State, dim, <<"You are not carrying that in your pack.">>),
            {continue, State}
    end;

exec_cmd({drop, Query, parapet}, #{room := Room, name := Name, inventory := Inv} = State) ->
    case take_from_inventory(Query, Inv) of
        {ok, ItemId, RestInv} ->
            case uptimerl_room:parapet_drop(Room, Name, ItemId) of
                {ok, Impact, Dest} ->
                    send_line(State, accent, iolist_to_binary(io_lib:format(
                        "It tumbles down to ~p with impact ~p.", [Dest, Impact]))),
                    {continue, record_review(#{type => parapet_drop, room => Room, item => ItemId, dest => Dest, impact => Impact}, State#{inventory := RestInv})};
                {error, no_parapet} ->
                    send_line(State, dim, <<"There is no parapet here. Climb up to the Relay Tower first.">>),
                    {continue, State};
                {error, _} ->
                    {continue, room_unavailable(State)}
            end;
        error ->
            send_line(State, dim, <<"You are not carrying that in your pack.">>),
            {continue, State}
    end;

exec_cmd({examine, <<>>}, State) ->
    ok = show_room(State),
    {continue, State};
exec_cmd({examine, Target}, #{room := Room} = State) ->
    Low = string:lowercase(string:trim(Target)),
    case Low of
        _ when Low =:= <<"around">>; Low =:= <<"here">>; Low =:= <<"room">>; Low =:= <<"ground">>; Low =:= <<"floor">> ->
            ok = show_room(State),
            {continue, State};
        <<"monolith">> ->
            exec_cmd(uptime, State);
        <<"codex">> ->
            exec_cmd(laws, State);
        <<"board">> ->
            exec_cmd(board, State);
        <<"observatory">> ->
            exec_cmd(beam, State);
        <<"workbench">> ->
            exec_cmd(recipes, State);
        _ ->
            case uptimerl_world_data:fixture_desc(Low) of
                {ok, FDesc} ->
                    send_line(State, accent, FDesc),
                    {continue, State};
                error ->
                    examine_entity(Room, Target, State)
            end
    end;

exec_cmd({compare, Query}, #{equipment := Eq} = State) ->
    case uptimerl_world_data:find_item_id(Query) of
        {ok, ItemId} ->
            {ok, Spec} = uptimerl_world_data:item_spec(ItemId),
            Slot = maps:get(slot, Spec),
            case lists:member(Slot, [weapon, armor, trinket]) of
                true ->
                    NewP = maps:get(power, Spec, 0),
                    NewW = uptimerl_law:call(law_gravity, apparent_weight, [maps:get(weight, Spec, 1)]),
                    CurId = maps:get(Slot, Eq, undefined),
                    CurP = item_power(CurId),
                    CurLabel = case CurId of undefined -> "none"; _ -> item_display(CurId) end,
                    Diff = NewP - CurP,
                    DiffStr = if Diff > 0 -> "+" ++ integer_to_list(Diff); true -> integer_to_list(Diff) end,
                    send_line(State, accent, iolist_to_binary(io_lib:format(
                        "Compare ~s (~p, power ~p, ~p stones) vs equipped ~s (power ~p): delta ~s.",
                        [maps:get(name, Spec), Slot, NewP, NewW, CurLabel, CurP, DiffStr])));
                false ->
                    send_line(State, dim, <<"Only weapons, armor, and trinkets can be compared.">>)
            end,
            {continue, State};
        error ->
            send_line(State, dim, <<"Compare what item? Example: compare wrench">>),
            {continue, State}
    end;

exec_cmd({equip, Query}, #{inventory := Inv, equipment := Eq} = State) ->
    case take_from_inventory(Query, Inv) of
        {ok, ItemId, RestInv} ->
            {ok, #{name := IName, slot := Slot}} = uptimerl_world_data:item_spec(ItemId),
            case lists:member(Slot, [weapon, armor, light, trinket]) of
                true ->
                    OldItem = maps:get(Slot, Eq),
                    NextInv =
                        case OldItem of
                            undefined -> RestInv;
                            Prev -> [Prev | RestInv]
                        end,
                    send_line(State, accent, iolist_to_binary(io_lib:format("Equipped ~s (~p slot).", [IName, Slot]))),
                    {continue, record_review(#{type => item_equipped, room => maps:get(room, State), item => ItemId, slot => Slot}, State#{inventory := NextInv, equipment := maps:put(Slot, ItemId, Eq)})};
                false ->
                    send_line(State, dim, <<"You cannot equip that item.">>),
                    {continue, State}
            end;
        error ->
            send_line(State, dim, <<"You do not have that item in your pack.">>),
            {continue, State}
    end;

exec_cmd({unequip, SlotBin}, #{inventory := Inv, equipment := Eq} = State) ->
    Slot = parse_slot(SlotBin),
    case maps:find(Slot, Eq) of
        {ok, undefined} ->
            send_line(State, dim, <<"Nothing is equipped in that slot.">>),
            {continue, State};
        {ok, ItemId} ->
            {ok, #{name := IName}} = uptimerl_world_data:item_spec(ItemId),
            send_line(State, normal, <<"Unequipped ", IName/binary, ".">>),
            NextLit = case ItemId of brass_lantern -> false; _ -> maps:get(lantern_lit, State) end,
            {continue, record_review(#{type => item_unequipped, room => maps:get(room, State), item => ItemId, slot => Slot}, State#{inventory := [ItemId | Inv], equipment := maps:put(Slot, undefined, Eq), lantern_lit := NextLit})};
        error ->
            send_line(State, dim, <<"Valid slots: weapon, armor, light, trinket.">>),
            {continue, State}
    end;

exec_cmd({use, Query}, #{inventory := Inv, hp := Hp, max_hp := MaxHp, lantern_fuel := Fuel} = State) ->
    case take_from_inventory(Query, Inv) of
        {ok, ItemId, RestInv} ->
            case uptimerl_world_data:item_spec(ItemId) of
                {ok, #{name := IName, effect := {heal, Amt}}} ->
                    NewHp = min(MaxHp, Hp + Amt),
                    send_line(State, accent, iolist_to_binary(io_lib:format(
                        "You consume ~s and recover vigor (~p/~p).", [IName, NewHp, MaxHp]))),
                    {continue, record_review(#{type => item_used, room => maps:get(room, State), item => ItemId}, State#{inventory := RestInv, hp := NewHp})};
                {ok, #{name := IName, effect := {tonic, HealAmt, AtkBoost}}} ->
                    NewHp = min(MaxHp, Hp + HealAmt),
                    NewBonus = min(9, maps:get(atk_bonus, State, 0) + AtkBoost),
                    send_line(State, title, iolist_to_binary(io_lib:format(
                        "You drink ~s! Vigor restored (~p/~p) and attack boosted (+~p total bonus).",
                        [IName, NewHp, MaxHp, NewBonus]))),
                    {continue, record_review(#{type => item_used, room => maps:get(room, State), item => ItemId}, State#{inventory := RestInv, hp := NewHp, atk_bonus := NewBonus})};
                {ok, #{name := IName, effect := {refill_lantern, Amt}}} ->
                    NewFuel = min(40, Fuel + Amt),
                    send_line(State, accent, iolist_to_binary(io_lib:format(
                        "You pour ~s into your brass lantern (fuel now ~p).", [IName, NewFuel]))),
                    {continue, record_review(#{type => item_used, room => maps:get(room, State), item => ItemId}, State#{inventory := RestInv, lantern_fuel := NewFuel})};
                {ok, #{id := harmonic_key}} when map_get(room, State) =:= dragon_lair ->
                    exec_cmd({turn, <<"key">>}, State);
                {ok, #{id := harmonic_key}} ->
                    send_line(State, dim, <<"It doesn't fit anything here. Vaelith, down in the Furnace Crown, knows what it opens.">>),
                    {continue, State};
                _ ->
                    send_line(State, dim, <<"You cannot use that directly.">>),
                    {continue, State}
            end;
        error ->
            send_line(State, dim, <<"You do not have that consumable in your pack.">>),
            {continue, State}
    end;

exec_cmd({light, _Query}, #{lantern_lit := true} = State) ->
    send_line(State, dim, <<"Your brass lantern is already burning brightly.">>),
    {continue, State};
exec_cmd({light, Query}, #{lantern_fuel := Fuel} = State) ->
    case (Query =:= <<>> orelse string:find(string:lowercase(Query), <<"lantern">>) =/= nomatch) andalso has_item(brass_lantern, State) of
        true when Fuel > 0 ->
            State1 = ensure_lantern_equipped(State),
            send_line(State1, accent, iolist_to_binary(io_lib:format(
                "You strike a spark and light the brass lantern (fuel: ~p).", [Fuel]))),
            {continue, record_review(#{type => lantern, room => maps:get(room, State1), status => lit}, grant_deed(lantern_bearer, State1#{lantern_lit := true}))};
        true ->
            send_line(State, alert, <<"Your brass lantern is out of oil. Buy and 'use oil' to refill it.">>),
            {continue, State};
        false ->
            send_line(State, dim, <<"You need a brass lantern first (Barkeep Mara sells them in Hearth Tavern).">>),
            {continue, State}
    end;

exec_cmd({extinguish, _Query}, #{lantern_lit := true, room := Room} = State) ->
    send_line(State, normal, <<"You extinguish the brass lantern, saving its oil.">>),
    {continue, record_review(#{type => lantern, room => Room, status => extinguished}, State#{lantern_lit := false})};
exec_cmd({extinguish, _Query}, State) ->
    send_line(State, dim, <<"Your lantern is not lit.">>),
    {continue, State};

exec_cmd({weigh, Query}, State) ->
    case uptimerl_world_data:find_item_id(Query) of
        {ok, ItemId} ->
            {ok, #{name := IName, weight := BaseW}} = uptimerl_world_data:item_spec(ItemId),
            AppW = uptimerl_law:call(law_gravity, apparent_weight, [BaseW]),
            send_line(State, accent, iolist_to_binary(io_lib:format(
                "Gravity Scales read ~s: base mass ~p, apparent weight ~p stones (law_gravity v~p ~p).",
                [IName, BaseW, AppW, law_gravity:vsn(), law_gravity:profile()]))),
            {continue, State};
        error ->
            send_line(State, dim, <<"Weigh what item? Example: weigh dagger">>),
            {continue, State}
    end;

exec_cmd(recipes, State) ->
    send_line(State, title, <<"WORKBENCH RECIPES (use 'craft <name>' in Tinker's Workshop):">>),
    lists:foreach(
        fun(#{name := RName, desc := Desc}) ->
            send_line(State, normal, iolist_to_binary(io_lib:format("  ~-20s - ~s", [RName, Desc])))
        end,
        uptimerl_world_data:recipes()
    ),
    {continue, State};

exec_cmd({craft, Query}, #{room := Room, inventory := Inv} = State) ->
    case Room =:= tinker_workshop of
        false ->
            send_line(State, dim, <<"You need Tinkerer Vex's workbench in the Tinker's Workshop to craft.">>),
            {continue, State};
        true ->
            case uptimerl_world_data:find_recipe(Query) of
                error ->
                    send_line(State, dim, <<"Unknown recipe. Type 'recipes' to see what you can craft.">>),
                    {continue, State};
                {ok, #{ingredients := Ings, output := Output} = Recipe} ->
                    NeedsLantern = maps:get(requires_lantern, Recipe, false),
                    case NeedsLantern andalso not has_item(brass_lantern, State) of
                        true ->
                            send_line(State, dim, <<"You need a brass lantern to overcharge.">>),
                            {continue, State};
                        false ->
                            case consume_ingredients(Ings, Inv) of
                                {ok, RestInv} ->
                                    case Output of
                                        lantern_overcharge ->
                                            send_line(State, title, <<"Workbench sparks! Your brass lantern is overcharged to 40 oil.">>),
                                            {continue, record_review(#{type => crafted, room => Room, output => lantern_overcharge}, grant_deed(artisan, State#{inventory := RestInv, lantern_fuel := 40}))};
                                        ItemId ->
                                            {ok, #{name := OName}} = uptimerl_world_data:item_spec(ItemId),
                                            send_line(State, title, <<"Workbench sparks! You craft a ", OName/binary, ".">>),
                                            {continue, record_review(#{type => crafted, room => Room, output => ItemId}, grant_deed(artisan, State#{inventory := [ItemId | RestInv]}))}
                                    end;
                                error ->
                                    Missing = [item_display(I) || I <- Ings -- Inv],
                                    send_line(State, dim, iolist_to_binary(["You still need: ", lists:join(", ", Missing), "."])),
                                    {continue, State}
                            end
                    end
            end
    end;

exec_cmd({turn, Target}, #{room := sunken_cistern, name := Name} = State) ->
    case Target =:= <<>> orelse string:find(string:lowercase(Target), <<"valve">>) =/= nomatch of
        true ->
            case uptimerl_registry:lookup_room(loom_sanctum) of
                {ok, _Pid} ->
                    send_line(State, dim, <<"The Whispering Valve is already open; the northern passage leads into the Loom Sanctum.">>),
                    {continue, State};
                error ->
                    case uptimerl:open_loom_sanctum() of
                        ok ->
                            ok = uptimerl_chronicle:record_event(<<Name/binary, " turned the Whispering Valve, spawning loom_sanctum live under foundry.">>),
                            send_line(State, title, <<"The wheel turns. There is now a room to the north (loom_sanctum, newly started and supervised). There wasn't one before. The wall would like it known that it's as surprised as you are.">>),
                            {continue, record_review(#{type => room_opened, room => sunken_cistern, opened => loom_sanctum}, grant_deed(valve_opener, State))};
                        {error, _} ->
                            send_line(State, alert, <<"The valve shudders and sticks. Try 'turn valve' again in a moment.">>),
                            {continue, State}
                    end
            end;
        false ->
            send_line(State, dim, <<"Turn what? Try 'turn valve'.">>),
            {continue, State}
    end;
exec_cmd({turn, Target}, #{room := dragon_lair} = State) ->
    case string:find(string:lowercase(Target), <<"key">>) of
        nomatch ->
            send_line(State, dim, <<"Turn what? There's a lock here that takes a Harmonic Key. Type 'turn key' if you mean it.">>),
            {continue, State};
        _ ->
            turn_the_key(State)
    end;
exec_cmd({turn, _Target}, State) ->
    send_line(State, dim, <<"There is nothing to turn here. There's a valve in the Sunken Cistern, and a lock in the Furnace Crown.">>),
    {continue, State};

exec_cmd({talk, Target}, #{room := Room, name := Name, quests := Q, witnessed_seam := Witnessed} = State) ->
    case uptimerl_mob:find_in_room(Room, Target) of
        {ok, MobId} ->
            Ctx = Q#{
                witnessed_seam => Witnessed, deeds => maps:get(deeds, State), title => maps:get(title, State),
                has_key => has_item(harmonic_key, State), has_coil => has_item(resonant_coil, State)
            },
            case uptimerl_mob:talk(MobId, Name, Ctx) of
                {ok, Reply, Rewards} ->
                    send_line(State, normal, Reply),
                    case uptimerl_story:topics(MobId) of
                        [] -> ok;
                        Topics ->
                            TopicList = iolist_to_binary(lists:join(<<", ">>, Topics)),
                            send_line(State, dim, <<"  (Topics to ask about: ", TopicList/binary, ")">>)
                    end,
                    {continue, apply_rewards(Rewards, State)};
                {error, Reason} ->
                    send_line(State, dim, not_themselves(Reason)),
                    {continue, State}
            end;
        error ->
            nobody_called(Target, State)
    end;

exec_cmd({ask, Target, Topic}, #{room := Room} = State) ->
    case uptimerl_mob:find_in_room(Room, Target) of
        {ok, MobId} ->
            case uptimerl_mob:ask(MobId, Topic) of
                {ok, Reply} ->
                    send_line(State, normal, Reply);
                {unknown_topic, []} ->
                    send_line(State, dim, <<"They have nothing to say on that subject.">>);
                {unknown_topic, Topics} ->
                    TopicList = iolist_to_binary(lists:join(<<", ">>, Topics)),
                    send_line(State, dim, <<"They shake their head. Try asking about: ", TopicList/binary>>);
                {error, Reason} ->
                    send_line(State, dim, not_themselves(Reason))
            end,
            {continue, State};
        error ->
            nobody_called(<<Target/binary, " ", Topic/binary>>, State)
    end;

exec_cmd({give, ItemQuery, TargetQuery}, #{room := Room, name := Name, inventory := Inv} = State) ->
    case take_from_inventory(ItemQuery, Inv) of
        error ->
            send_line(State, dim, <<"You are not carrying that item.">>),
            {continue, State};
        {ok, ItemId, RestInv} ->
            case recipient(Room, TargetQuery) of
                player ->
                    case uptimerl_registry:lookup_session(TargetQuery) of
                        {ok, #{name := TargetName, room := Room, pid := TargetPid}} when TargetPid =/= self() ->
                            {ok, #{name := IName}} = uptimerl_world_data:item_spec(ItemId),
                            TargetPid ! {receive_item, Name, ItemId},
                            send_line(State, accent, <<"You hand ", IName/binary, " to ", TargetName/binary, ".">>),
                            {continue, record_review(#{type => item_given, room => Room, item => ItemId}, State#{inventory := RestInv})};
                        _ ->
                            send_line(State, dim, <<"There is nobody here by that name.">>),
                            {continue, State}
                    end;
                {ok, MobId} ->
                    case uptimerl_mob:give(MobId, Name, ItemId) of
                        {ok, Reply, Rewards} ->
                            send_line(State, accent, Reply),
                            State1 = apply_rewards(Rewards, record_review(#{type => item_given, room => Room, item => ItemId}, State#{inventory := RestInv})),
                            State2 =
                                case {MobId, ItemId} of
                                    {vaelith, harmonic_key} -> grant_deed(dragon_friend, State1);
                                    _ -> State1
                                end,
                            {continue, State2};
                        {error, not_interested} ->
                            send_line(State, dim, <<"They look at it, and at you, and give it back.">>),
                            {continue, State};
                        {error, Reason} ->
                            send_line(State, dim, not_themselves(Reason)),
                            {continue, State}
                    end
            end
    end;

exec_cmd(list_shop, #{room := Room} = State) ->
    case find_merchant_in_room(Room) of
        {ok, MobId} ->
            case uptimerl_mob:shop_list(MobId) of
                {ok, Listing} ->
                    send_line(State, title, iolist_to_binary(io_lib:format(
                        "MERCHANT CATALOG (law_economy v~p ~p):", [law_economy:vsn(), law_economy:profile()]))),
                    lists:foreach(
                        fun(#{name := IName, price := Price, desc := Desc}) ->
                            send_line(State, normal, iolist_to_binary(io_lib:format(
                                "  ~-16s ~3p copper  - ~s", [IName, Price, Desc])))
                        end,
                        Listing
                    );
                {error, _} ->
                    send_line(State, dim, <<"The merchant is being rebuilt by the Loom. Try 'list' again in a moment.">>)
            end,
            {continue, State};
        error ->
            send_line(State, dim, <<"There is no merchant here. Visit Barkeep Mara in Hearth Tavern.">>),
            {continue, State}
    end;

exec_cmd({buy, Query}, #{room := Room, coins := Coins, inventory := Inv} = State) ->
    case find_merchant_in_room(Room) of
        error ->
            send_line(State, dim, <<"There is no merchant here.">>),
            {continue, State};
        {ok, MobId} ->
            case uptimerl_mob:buy_from(MobId, Query) of
                {ok, ItemId, Price} when Coins >= Price ->
                    {ok, #{name := IName}} = uptimerl_world_data:item_spec(ItemId),
                    send_line(State, accent, iolist_to_binary(io_lib:format(
                        "Purchased ~s for ~p copper (~p copper remaining).", [IName, Price, Coins - Price]))),
                    {continue, record_review(#{type => item_bought, room => Room, item => ItemId, price => Price}, State#{coins := Coins - Price, inventory := [ItemId | Inv]})};
                {ok, _ItemId, Price} ->
                    send_line(State, alert, iolist_to_binary(io_lib:format(
                        "That costs ~p copper, and you only have ~p.", [Price, Coins]))),
                    {continue, State};
                {error, not_sold_here} ->
                    send_line(State, dim, <<"That merchant does not stock that item. Type 'list'.">>),
                    {continue, State};
                {error, _} ->
                    send_line(State, dim, <<"Unknown item. Type 'list' to see what is for sale.">>),
                    {continue, State}
            end
    end;

exec_cmd({sell, Query}, #{room := Room, coins := Coins, inventory := Inv} = State) ->
    case find_merchant_in_room(Room) of
        error ->
            send_line(State, dim, <<"There is no merchant here to buy your goods.">>),
            {continue, State};
        {ok, _MobId} ->
            case take_from_inventory(Query, Inv) of
                {ok, ItemId, RestInv} ->
                    {ok, #{name := IName, value := Base}} = uptimerl_world_data:item_spec(ItemId),
                    Price = uptimerl_law:call(law_economy, sell_price, [Base]),
                    send_line(State, accent, iolist_to_binary(io_lib:format(
                        "Sold ~s for ~p copper (law_economy v~p).", [IName, Price, law_economy:vsn()]))),
                    {continue, record_review(#{type => item_sold, room => Room, item => ItemId, price => Price}, State#{coins := Coins + Price, inventory := RestInv})};
                error ->
                    send_line(State, dim, <<"You do not have that item in your pack.">>),
                    {continue, State}
            end
    end;

exec_cmd(brace, #{room := Room} = State) ->
    send_line(State, accent, <<"You plant your boots and raise your guard. Incoming damage on the next exchange is halved!">>),
    {continue, record_review(#{type => braced, room => Room}, State#{braced := true})};

exec_cmd({feint, Target}, State) ->
    do_combat_action(Target, true, State);

exec_cmd({attack, Target}, State) ->
    do_combat_action(Target, false, State);

exec_cmd(flee, #{room := Room} = State) ->
    Exits = uptimerl_room:exits(Room),
    case maps:to_list(Exits) of
        [] ->
            send_line(State, dim, <<"Nowhere to flee!">>),
            {continue, State};
        [{Dir, Dest} | _] ->
            Chance = uptimerl_law:call(law_combat, flee_chance, [1]),
            Roll = (erlang:unique_integer([positive]) rem 100) + 1,
            case Roll =< Chance of
                true ->
                    case relocate(Dest, State) of
                        {ok, _Meta, NextState} ->
                            send_line(NextState, accent, iolist_to_binary(io_lib:format("You bolt ~p!", [Dir]))),
                            ok = show_room(NextState),
                            {continue, record_review(#{type => moved, room => Dest, dir => Dir}, NextState)};
                        {error, _} ->
                            send_line(State, alert, iolist_to_binary(io_lib:format(
                                "The way ~p is being rebuilt by the Loom. You are still here.", [Dir]))),
                            {continue, State}
                    end;
                false ->
                    send_line(State, alert, <<"You stumble and fail to break away!">>),
                    {continue, State}
            end
    end;

exec_cmd({poke, Target}, #{room := Room, name := Name} = State) ->
    case uptimerl_mob:find_in_room(Room, Target) of
        {ok, MobId} ->
            Outcome =
                case uptimerl_mob:poke(MobId, Name) of
                    {ok, Msg} ->
                        send_line(State, alert, Msg),
                        ok;
                    {error, _} ->
                        send_line(State, alert, <<"A seam of static flashes as the target reconstructs!">>),
                        reconstructing
                end,
            {continue, record_review(#{type => poked, room => Room, mob => MobId, outcome => Outcome}, State)};
        error ->
            send_line(State, dim, <<"Poke what? Try 'poke golem' in the Tinker's Workshop.">>),
            {continue, State}
    end;

exec_cmd({ring, Target}, #{room := hearth_tavern, name := Name} = State) ->
    case Target =:= <<>> orelse string:find(string:lowercase(Target), <<"bell">>) =/= nomatch of
        true ->
            ok = uptimerl_registry:broadcast_region(switchyard, Name,
                <<"CLANG! ", Name/binary, " rings the Tavern Bell. Everyone looks up. It's not an emergency. It's never an emergency.">>),
            {continue, State};
        false ->
            send_line(State, dim, <<"Ring what?">>),
            {continue, State}
    end;
exec_cmd({ring, _}, State) ->
    send_line(State, dim, <<"There is no bell here. Try the Hearth and Relay Tavern.">>),
    {continue, State};

exec_cmd(rest, #{room := hearth_tavern, max_hp := MaxHp} = State) ->
    send_line(State, accent, <<"You sit down by the hearth, and nobody asks you for anything. Your vigor is fully restored.">>),
    {continue, record_review(#{type => rested, room => hearth_tavern, hp => MaxHp, max_hp => MaxHp}, State#{hp := MaxHp})};
exec_cmd(rest, #{room := Room, hp := Hp, max_hp := MaxHp} = State) ->
    NewHp = min(MaxHp, Hp + 5),
    send_line(State, normal, iolist_to_binary(io_lib:format("You catch your breath (vigor ~p/~p).", [NewHp, MaxHp]))),
    {continue, record_review(#{type => rested, room => Room, hp => NewHp, max_hp => MaxHp}, State#{hp := NewHp})};

exec_cmd(board, State) ->
    Posts = uptimerl_chronicle:list_board(),
    send_line(State, title, <<"SWITCHYARD NOTICEBOARD (use 'read <id>' or 'post <title> | <body>'):">>),
    lists:foreach(
        fun(#{id := Id, author := Auth, title := Title}) ->
            send_line(State, normal, iolist_to_binary(io_lib:format("  #~-3s ~s (by ~s)",
                [integer_to_list(Id), Title, Auth]))),
            caution_left([Title], State)
        end,
        Posts
    ),
    {continue, State};

exec_cmd({post, <<>>, _}, State) ->
    send_line(State, dim, <<"Usage: post <title> | <body>">>),
    {continue, State};
exec_cmd({post, Title, Body}, #{name := Name, role := Role} = State) ->
    ActualBody = case Body of <<>> -> Title; _ -> Body end,
    Party =
        case Role of
            host -> host;
            _ -> case uptimerl_gate:party() of {error, unavailable} -> self(); Known -> Known end
        end,
    case uptimerl_chronicle:post_board(Name, Title, ActualBody, Party) of
        {ok, Id} ->
            send_line(State, accent, iolist_to_binary(io_lib:format("Posted notice #~p to the Switchyard Noticeboard.", [Id])));
        {error, {wait, Seconds}} ->
            send_line(State, dim, iolist_to_binary(io_lib:format(
                "You have put up plenty of notices, and the board has other people to think of. You can post again in ~p minutes.",
                [(Seconds + 59) div 60])));
        {error, busy} ->
            send_line(State, dim, <<"The board has had enough new notices for one hour. Try again later.">>)
    end,
    {continue, State};

exec_cmd({unpost, Arg}, State) ->
    Said =
        case parse_pos_int(notice_number(string:lowercase(Arg))) of
            error -> <<"Usage: unpost <number>. Type 'board' to see the numbers.">>;
            {ok, Id} ->
                case uptimerl_chronicle:take_down(Id) of
                    ok -> <<"The notice is gone.">>;
                    not_found -> <<"No notice with that number. Type 'board' to list notices.">>
                end
        end,
    send_line(State, dim, Said),
    {continue, State};

exec_cmd(library, State) ->
    send_line(State, title, <<"LAW HALL ARCHIVE VOLUMES (use 'read volume <1..3>'):">>),
    lists:foreach(
        fun(#{id := Id, title := VTitle}) ->
            send_line(State, normal, iolist_to_binary(io_lib:format("  Volume ~p: ~s", [Id, VTitle])))
        end,
        uptimerl_world_data:volumes()
    ),
    {continue, State};

exec_cmd({read, Target}, State) ->
    Low = string:lowercase(string:trim(Target)),
    case Low of
        <<"codex">> -> exec_cmd(laws, State);
        <<"monolith">> -> exec_cmd(uptime, State);
        <<"board">> -> exec_cmd(board, State);
        <<"plaque">> -> exec_cmd({examine, <<"plaque">>}, State);
        <<"observatory">> -> exec_cmd(beam, State);
        <<"library">> -> exec_cmd(library, State);
        <<"volume ", NumBin/binary>> ->
            read_lore_volume(string:trim(NumBin), State);
        <<"vol ", NumBin/binary>> ->
            read_lore_volume(string:trim(NumBin), State);
        _ ->
            case parse_pos_int(notice_number(Low)) of
                {ok, PostId} ->
                    case uptimerl_chronicle:read_board(PostId) of
                        {ok, #{id := Id, author := Auth, title := Title, body := Body}} ->
                            send_line(State, title, iolist_to_binary(io_lib:format("Notice #~p: ~s (by ~s)", [Id, Title, Auth]))),
                            send_line(State, normal, <<(tag(<<"CHAT: ">>, State))/binary, Auth/binary, " wrote: \"", Body/binary, "\"">>),
                            caution_left([Title, Body], State);
                        not_found ->
                            send_line(State, dim, <<"No notice with that number. Type 'board' to list notices.">>)
                    end,
                    {continue, State};
                error ->
                    send_line(State, dim, <<"Read what? Try 'read 1', 'read volume 1', 'read codex', 'read monolith', or 'read plaque'.">>),
                    {continue, State}
            end
    end;

exec_cmd(notes, #{notes := Notes} = State) ->
    case Notes of
        [] ->
            send_line(State, dim, <<"Your explorer notebook is empty. Use 'note <text>' to save a note.">>);
        _ ->
            send_line(State, title, <<"EXPLORER NOTES (gone when you leave unless you 'journal keep'):">>),
            lists:foreach(
                fun({Idx, Text}) ->
                    send_line(State, normal, iolist_to_binary(io_lib:format("  ~2p. ~s", [Idx, Text])))
                end,
                lists:zip(lists:seq(1, length(Notes)), lists:reverse(Notes))
            )
    end,
    {continue, State};

exec_cmd(note_clear, State) ->
    send_line(State, normal, <<"Cleared your explorer notebook.">>),
    {continue, State#{notes := []}};

exec_cmd({note_add, Text0}, #{notes := Notes} = State) ->
    Text =
        case byte_size(Text0) > 160 of
            true -> binary:part(Text0, 0, 160);
            false -> Text0
        end,
    NextNotes = lists:sublist([Text | Notes], 20),
    send_line(State, accent, <<"Saved note: ", Text/binary>>),
    {continue, State#{notes := NextNotes}};

exec_cmd({journal, status}, #{subject := guest} = State) ->
    send_line(State, normal, <<"You are playing as a guest. Nothing of yours is saved when you leave. See 'help journal'.">>),
    {continue, State};
exec_cmd({journal, status}, #{subject := {local_name, _}} = State) ->
    send_line(State, normal, <<"This world saves journals by name and trusts everyone on this machine. Anyone here who types your name can open yours.">>),
    {continue, State};
exec_cmd({journal, status}, State) ->
    send_line(State, normal, <<"Your journal is saved as you play and when you leave. Only your key opens it.">>),
    {continue, State};
exec_cmd({journal, keep}, #{transport := tcp} = State) ->
    send_line(State, dim, <<"Journal keys need an encrypted connection, so this world cannot issue one.">>),
    {continue, State};
exec_cmd({journal, keep}, #{subject := {journal, <<"ssh-", _/binary>>}} = State) ->
    send_line(State, dim, <<"Your journal is already kept by your SSH key.">>),
    {continue, State};
exec_cmd({journal, keep}, #{subject := {journal, _}} = State) ->
    send_line(State, dim, <<"Your journal is already kept. Its key was shown once and cannot be shown again.">>),
    {continue, State};
exec_cmd({journal, keep}, #{name := Name, subject := OldSubject, transport := Transport, socket := Socket} = State) ->
    Journal = journal(State),
    Kept = case uptimerl_gate:may_keep() of
        true ->
            case uptimerl_transport:journal_owner(Transport, Socket) of
                {ok, Owner} -> uptimerl_store:create_journal(Owner, Journal);
                none -> uptimerl_store:create_journal(Journal)
            end;
        false -> {error, enough};
        {error, _} = Err -> Err
    end,
    case Kept of
        {ok, Subject} ->
            ok = uptimerl_gate:kept(),
            ok = uptimerl_traces:adopt(OldSubject, Subject),
            _ = uptimerl_store:delete_journal(OldSubject),
            ok = uptimerl_registry:update_session_meta(Name, #{subject => Subject}),
            send_line(State, normal, <<"Your journal now belongs to the SSH key you connected with. There is nothing to write down. ",
                "To return, connect as journal@ again and type 'resume' at the name prompt. Only a hash of the key is stored.">>),
            {continue, State#{subject := Subject, saved := Journal}};
        {error, exists} ->
            send_line(State, dim, <<"Your SSH key already keeps a journal here. To open it, leave, connect again and type 'resume' at the name prompt.">>),
            {continue, State};
        {ok, Subject, Key} ->
            ok = uptimerl_gate:kept(),
            ok = uptimerl_traces:adopt(OldSubject, Subject),
            %% A copy owned by the name would still open for anyone who types it.
            _ = uptimerl_store:delete_journal(OldSubject),
            ok = uptimerl_registry:update_session_meta(Name, #{subject => Subject}),
            send_line(State, title, <<"Your journal key, shown once:">>),
            send_raw(State, ["  ", Key, "\r\n"]),
            send_line(State, normal, <<"Store it somewhere private. To return, type 'resume <key>' at the name prompt.">>),
            {continue, State#{subject := Subject, saved := Journal}};
        {error, disabled} ->
            send_line(State, dim, <<"The operator of this world has not turned on saving.">>),
            {continue, State};
        {error, enough} ->
            send_line(State, dim, <<"Your invitation has been used for as many saved journals as it allows. Ask the host for another.">>),
            {continue, State};
        {error, full} ->
            send_line(State, dim, <<"This world has no room for more saved journals. Tell the operator.">>),
            {continue, State};
        {error, _} ->
            send_line(State, dim, <<"Your journal could not be saved right now. Try again in a moment.">>),
            {continue, State}
    end;
exec_cmd({journal, forget}, #{subject := guest} = State) ->
    send_line(State, dim, <<"You have no saved journal.">>),
    {continue, State};
exec_cmd({journal, forget}, #{subject := Subject, name := Name} = State) ->
    case uptimerl_store:delete_journal(Subject) of
        ok ->
            ok = uptimerl_registry:update_session_meta(Name, #{subject => guest}),
            ok = uptimerl_traces:adopt(Subject, guest),
            send_line(State, normal, <<"Your saved journal is deleted. You are now a guest.">>),
            {continue, State#{subject := guest}};
        {error, _} ->
            send_line(State, alert, <<"Your journal could not be deleted right now. Try again in a moment.">>),
            {continue, State}
    end;
exec_cmd({journal, help}, State) ->
    send_line(State, dim, <<"Usage: journal, journal keep, or journal forget.">>),
    {continue, State};

exec_cmd({theme, <<"plain">>}, State) ->
    Next = State#{theme := plain},
    send_line(Next, accent, <<"Theme set to plain (zero ANSI codes).">>),
    {continue, Next};
exec_cmd({theme, <<"green">>}, State) ->
    Next = State#{theme := green},
    send_line(Next, accent, <<"Theme set to green phosphor (P1/P31).">>),
    {continue, Next};
exec_cmd({theme, <<"amber">>}, State) ->
    Next = State#{theme := amber},
    send_line(Next, accent, <<"Theme set to amber phosphor (P3).">>),
    {continue, Next};
exec_cmd({theme, _}, State) ->
    send_line(State, dim, <<"Available themes: plain, green, amber.">>),
    {continue, State};

exec_cmd({mode, <<"standard">>}, State) ->
    Next = State#{mode := standard},
    send_line(Next, accent, <<"Display mode set to standard.">>),
    {continue, Next};
exec_cmd({mode, <<"compact">>}, State) ->
    Next = State#{mode := compact},
    send_line(Next, accent, <<"Display mode set to compact (borderless tagged output).">>),
    {continue, Next};
exec_cmd({mode, <<"reader">>}, State) ->
    Next = State#{mode := reader},
    send_line(Next, accent, <<"Reader mode is on: plain sentences, no drawings or colour. Nobody else can see this setting.">>),
    {continue, Next};
exec_cmd({mode, _}, State) ->
    send_line(State, dim, <<"Available modes: standard, compact, reader.">>),
    {continue, State};

exec_cmd({hud, <<"on">>}, State) ->
    Next = State#{hud := true},
    send_line(Next, accent, <<"Phosphor HUD bar enabled.">>),
    {continue, Next};
exec_cmd({hud, <<"off">>}, State) ->
    Next = State#{hud := false},
    send_line(Next, normal, <<"Phosphor HUD bar disabled.">>),
    {continue, Next};
exec_cmd({hud, _}, #{hud := Cur} = State) ->
    Next = State#{hud := not Cur},
    send_line(Next, accent, iolist_to_binary(io_lib:format("Phosphor HUD bar toggled: ~p.", [not Cur]))),
    {continue, Next};

exec_cmd({brief, <<"on">>}, State) ->
    Next = State#{brief := true},
    send_line(Next, accent, <<"Auto-brief mode enabled (revisited rooms show 1-line summary; 'look' shows full prose).">>),
    {continue, Next};
exec_cmd({brief, <<"off">>}, State) ->
    Next = State#{brief := false},
    send_line(Next, normal, <<"Auto-brief mode disabled.">>),
    {continue, Next};
exec_cmd({brief, _}, #{brief := Cur} = State) ->
    Next = State#{brief := not Cur},
    send_line(Next, accent, iolist_to_binary(io_lib:format("Auto-brief mode toggled: ~p.", [not Cur]))),
    {continue, Next};

exec_cmd({alias_list}, #{aliases := Aliases} = State) ->
    case map_size(Aliases) of
        0 ->
            send_line(State, dim, <<"No custom aliases set. Usage: alias <name> <command>">>);
        _ ->
            send_line(State, title, <<"Your aliases:">>),
            lists:foreach(
                fun({K, V}) -> send_line(State, normal, <<"  ", K/binary, " = ", V/binary>>) end,
                lists:sort(maps:to_list(Aliases))
            )
    end,
    {continue, State};

exec_cmd({alias_set, Name, Exp}, #{aliases := Aliases} = State) ->
    case {byte_size(Name) > 20, byte_size(Exp) > 120, map_size(Aliases) >= 24 andalso not maps:is_key(Name, Aliases)} of
        {true, _, _} ->
            send_line(State, dim, <<"Alias name too long (max 20 chars).">>),
            {continue, State};
        {_, true, _} ->
            send_line(State, dim, <<"Alias expansion too long (max 120 chars).">>),
            {continue, State};
        {_, _, true} ->
            send_line(State, dim, <<"Alias limit reached (max 24 aliases). Use unalias first.">>),
            {continue, State};
        _ ->
            Next = State#{aliases := maps:put(Name, Exp, Aliases)},
            send_line(Next, accent, <<"Alias set: ", Name/binary, " -> ", Exp/binary>>),
            {continue, Next}
    end;

exec_cmd({unalias, Name}, #{aliases := Aliases} = State) ->
    Next = State#{aliases := maps:remove(Name, Aliases)},
    send_line(Next, normal, <<"Removed alias: ", Name/binary>>),
    {continue, Next};

exec_cmd(history, #{history := Hist} = State) ->
    send_line(State, title, <<"Recent commands (use !! to repeat last):">>),
    lists:foreach(
        fun({Idx, Cmd}) ->
            send_line(State, dim, iolist_to_binary(io_lib:format("  ~2p. ~s", [Idx, Cmd])))
        end,
        lists:zip(lists:seq(1, length(Hist)), lists:reverse(Hist))
    ),
    {continue, State};

exec_cmd({review, Arg}, State) ->
    handle_review(Arg, State);

exec_cmd({help, Topic}, State) ->
    Text = uptimerl_world_data:help_text(Topic),
    send_raw(State, uptimerl_render:style(normal, Text, maps:get(theme, State))),
    {continue, State};

exec_cmd({unknown, Verb, Suggestions}, State) ->
    Msg =
        case Suggestions of
            aloud ->
                <<"Unknown command \"", Verb/binary, "\". Nobody heard that. To say it aloud, type: say. To ask someone, type: ask <name> <topic>">>;
            [] ->
                <<"Unknown command \"", Verb/binary, "\". Type 'help' for commands.">>;
            _ ->
                SuggStr = iolist_to_binary(lists:join(<<", ">>, Suggestions)),
                <<"Unknown command \"", Verb/binary, "\". Did you mean: ", SuggStr/binary, "?">>
        end,
    send_line(State, dim, Msg),
    case {Suggestions, State} of
        {aloud, #{history := [Line | _]}} -> {continue, State#{unsaid := Line}};
        _ -> {continue, State}
    end.

%% Helpers

%% The board prints "#1", so that is what people type.
notice_number(<<"board ", N/binary>>) -> notice_number(N);
notice_number(<<"#", N/binary>>) -> N;
notice_number(N) -> N.

no_mark(full) ->
    <<"There is no room for another mark here yet. Each one keeps its place for at least an hour.">>;
no_mark(off) -> "Marks cannot be left in this world.";
no_mark(too_long) -> "A mark holds 80 characters at most. Say it shorter.";
no_mark({wait, S}) -> io_lib:format("You can leave another mark in ~p seconds.", [S]);
no_mark(unavailable) -> "The mark did not hold. Try again in a moment.".

%% Quoted and tagged like speech, because anyone may have written them.
show_marks([], _State) ->
    ok;
show_marks(Marks, #{mode := compact} = State) ->
    lists:foreach(
        fun(#{id := Id, text := Text, age_s := Age}) ->
            send_line(State, dim, iolist_to_binary([io_lib:format("MARK: #~p ~ps ago: ", [Id, Age]), Text]))
        end,
        Marks
    );
show_marks(Marks, State) ->
    send_line(State, dim, <<"Left here by visitors:">>),
    lists:foreach(
        fun(#{id := Id, text := Text, age_s := Age}) ->
            send_line(State, normal, iolist_to_binary(["  \"", Text, "\" (mark ", integer_to_binary(Id), ", ", uptimerl_memory:elapsed(Age), " ago)"]))
        end,
        Marks
    ).

%% For the owner of a journal: what changed in the world since they left it.
%% Compared, not remembered, so it can only say what is still true.
while_away(#{seen := #{began := Began} = Then, name := Name} = State) ->
    case place() of
        #{began := Began} = Now ->
            case news(Then, Now, Name) of
                [] ->
                    ok;
                News ->
                    Away = uptimerl_memory:elapsed(max(0, erlang:system_time(second) - maps:get(left, Then))),
                    send_line(State, title, iolist_to_binary([tag(<<"WORLD: ">>, State), "While you were away, for ", Away, ":"])),
                    lists:foreach(fun(L) -> send_line(State, normal, iolist_to_binary([tag(<<"WORLD: ">>, State), "  ", L])) end, News)
            end;
        _ ->
            ok
    end;
while_away(_) ->
    ok.

news(Then, Now, Name) ->
    More = fun(Key) -> maps:get(Key, Now) - maps:get(Key, Then) end,
    #{laws := OldLaws} = Then,
    Laws = lists:sort([
        [string:slice(atom_to_binary(M), 4), " is ", case Old =:= P of true -> "again "; false -> "now " end, atom_to_binary(P)]
        || M := {V, P} <- maps:get(laws, Now), {ok, {Was, Old}} <- [maps:find(M, OldLaws)], Was =/= V
    ]),
    lists:append([
        [["Laws changed: ", lists:join(", ", Laws), "."] || Laws =/= []],
        [[times(More(restarts), "room or creature", "rooms or creatures"), " broke and came back."] || More(restarts) > 0],
        [["The world itself stopped ", times(More(interruptions), "time", "times"), " and went on."] || More(interruptions) > 0],
        case More(notice) of
            N when N > 0 ->
                New = lists:sublist(lists:reverse(uptimerl_chronicle:list_board()), N),
                About = [ok || #{title := T, body := B} <- New, names([T, " ", B], Name)],
                [[times(N, "new notice", "new notices"), " on the board", case About of [] -> ""; _ -> ", naming you" end, ". Type 'board'."]];
            _ ->
                []
        end
    ]).

times(1, One, _) -> ["1 ", One];
times(N, _, Many) -> [integer_to_binary(N), " ", Many].

names(Text, Name) ->
    re:run(Text, ["(?<![A-Za-z0-9_-])", Name, "(?![A-Za-z0-9_-])"], [caseless, {capture, none}]) =:= match.

place() ->
    try uptimerl_chronicle:place() catch exit:_ -> unknown end.

not_proposed(unknown) ->
    <<"Propose which change? Example: propose gravity low_g. 'laws' lists the laws, and 'inspect gravity' the presets of one.">>;
not_proposed(off) ->
    <<"Votes are switched off in this world.">>;
not_proposed(open) ->
    <<"One proposal at a time. Type 'vote' to see what is open.">>;
not_proposed(alone) ->
    <<"A law is changed by at least two people who agree. Bring someone to the Law Hall.">>;
not_proposed(same) ->
    <<"That is the law already.">>;
not_proposed({resting, Seconds}) ->
    <<"Your last proposal led nowhere. Let others go first, or try again in ", (integer_to_binary(Seconds))/binary, " seconds.">>;
not_proposed({changed, Seconds}) ->
    <<"A law has only just changed. Live with it for ", (integer_to_binary(Seconds))/binary, " seconds first.">>;
not_proposed(_) ->
    <<"That cannot be proposed right now. Try again in a moment.">>.

%% "ask prices" is a question for whoever here knows about prices.
nobody_called(Words, #{room := Room, name := Me} = State) ->
    Asked = string:lexemes(string:lowercase(Words), " ?!.,':"),
    Players = [N || #{name := N, room := R} <- uptimerl_registry:who(), R =:= Room, N =/= Me, lists:member(string:lowercase(N), Asked)],
    case {Players, uptimerl_mob:who_knows(Room, Asked)} of
        {[Player | _], _} ->
            send_line(State, dim, <<Player/binary, " is a player like you. Everyone here hears 'say <words>'. Only they hear 'tell ", Player/binary, " <words>'.">>),
            {continue, State};
        {[], {ok, MobId, Topic}} ->
            exec_cmd({ask, atom_to_binary(MobId), Topic}, State);
        {[], error} ->
            Here = [N || {_, N} <- uptimerl_room:mobs_here(Room)],
            send_line(State, dim, iolist_to_binary(["There is nobody here by that name.",
                usually_elsewhere(Words, Room),
                [[" Here with you: ", lists:join(", ", Here), "."] || Here =/= []]])),
            {continue, State}
    end.

%% Someone the world knows, asked for in the wrong room.
usually_elsewhere(Words, Room) ->
    Asked = string:lexemes(string:lowercase(Words), " ?!.,':"),
    Known = [
        [" ", Name, " is usually in ", Title, "."]
        || #{name := Name, keywords := Keywords, home := Home} <- uptimerl_world_data:mobs(), Home =/= Room,
           lists:any(fun(K) -> lists:member(K, Asked) end, Keywords),
           #{id := Id, title := Title} <- uptimerl_world_data:rooms(), Id =:= Home
    ],
    lists:sublist(Known, 1).

cancel_login_timer(#{login_timer := undefined}) ->
    ok;
cancel_login_timer(#{login_timer := Ref}) ->
    _ = erlang:cancel_timer(Ref),
    ok.

render_opts(#{theme := Theme, mode := Mode, telnet := TState}) ->
    {W, _H} = uptimerl_telnet:size(TState),
    #{theme => Theme, mode => Mode, width => W}.

prompt(#{hp := Hp, max_hp := MaxHp, room := Room, theme := Theme, mode := compact} = State) ->
    Hud = maybe_hud(State),
    [Hud, uptimerl_render:style(prompt, io_lib:format("[~p ~p/~p]> ", [Room, Hp, MaxHp]), Theme)];
prompt(#{hp := Hp, max_hp := Hp, mode := reader}) ->
    "> ";
prompt(#{hp := Hp, max_hp := MaxHp, mode := reader}) ->
    io_lib:format("vigor ~p of ~p > ", [Hp, MaxHp]);
prompt(#{hp := Hp, max_hp := MaxHp, theme := Theme} = State) ->
    Hud = maybe_hud(State),
    [Hud, uptimerl_render:style(prompt, io_lib:format("[vigor ~p/~p] > ", [Hp, MaxHp]), Theme)].

maybe_hud(#{mode := reader}) ->
    [];
maybe_hud(#{hud := true, room := Room, hp := Hp, max_hp := MaxHp, coins := Coins, lantern_lit := Lit, lantern_fuel := Fuel, conn_info := CI} = State) ->
    Info = #{
        room => Room,
        hp => Hp,
        max_hp => MaxHp,
        coins => Coins,
        lantern_lit => Lit,
        lantern_fuel => Fuel,
        badge => maps:get(badge, CI, <<"[TCP]">>)
    },
    uptimerl_render:hud_bar(Info, render_opts(State));
maybe_hud(_) ->
    [].

handle_socket_data(Data, #{transport := Transport, telnet := TState} = State) ->
    %% What to send back: Telnet answers, or over ssh the player's own typing.
    {Events, ReplyBytes, NewTState} =
        case Transport of
            ssh -> uptimerl_ssh:feed(Data, TState);
            _ -> uptimerl_telnet:feed(Data, TState)
        end,
    ok =
        case ReplyBytes of
            <<>> -> ok;
            _ -> send_control(State, ReplyBytes)
        end,
    continue_input(Events, State#{telnet := NewTState}).

%% Nothing more is read from the player until everything already sent is done.
continue_input(Events, #{transport := Transport, socket := Socket} = State) ->
    case process_events(Events, State) of
        {stop, Reason, FinalState} ->
            {stop, Reason, FinalState};
        {continue, #{pending := [_ | _]} = NextState} ->
            ok = sync_line(NextState),
            _ = erlang:send_after(100, self(), resume_input),
            {noreply, NextState};
        {continue, NextState} ->
            ok = sync_line(NextState),
            _ = case maps:get(line, NextState, undefined) of
                LinePid when is_pid(LinePid) ->
                    uptimerl_line:ready(LinePid);
                undefined ->
                    uptimerl_transport:setopts(Transport, Socket, [{active, once}])
            end,
            {noreply, NextState}
    end.

read_lore_volume(NumBin, State) ->
    case parse_pos_int(NumBin) of
        {ok, Num} ->
            case uptimerl_world_data:read_volume(Num) of
                {ok, #{id := Id, title := Title, body := Body}} ->
                    Opts = render_opts(State),
                    send_line(State, title, iolist_to_binary(io_lib:format("Volume ~p: ~s", [Id, Title]))),
                    Lines = uptimerl_render:wrap(Body, maps:get(width, Opts)),
                    lists:foreach(fun(L) -> send_line(State, normal, L) end, Lines);
                not_found ->
                    send_line(State, dim, <<"No such volume. Type 'library' to list volumes 1-3.">>)
            end,
            {continue, State};
        error ->
            send_line(State, dim, <<"Try 'read volume 1', 'read volume 2', or 'read volume 3'.">>),
            {continue, State}
    end.

send_raw(#{mode := Mode} = State, IoData) ->
    Out = case Mode of reader -> uptimerl_render:spoken(IoData); _ -> IoData end,
    send_control(State, Out).

send_control(#{line := LinePid}, IoData) when is_pid(LinePid) ->
    case uptimerl_line:send(LinePid, IoData) of
        ok ->
            ok;
        {error, _} ->
            self() ! link_down,
            ok
    end;
send_control(#{transport := Transport, socket := Socket}, IoData) ->
    case uptimerl_transport:send(Transport, Socket, IoData) of
        ok ->
            ok;
        {error, _} ->
            self() ! link_down,
            ok
    end.

send_line(#{theme := Theme} = State, Role, Text) ->
    send_raw(State, [uptimerl_render:style(Role, Text, Theme), "\r\n"]).

show_room(State) ->
    show_room(State, false).

show_room(#{room := Room} = State, UseBrief) ->
    HasLight = maps:get(lantern_lit, State, false),
    case uptimerl_room:look(Room, HasLight) of
        {ok, View} ->
            Rendered =
                case UseBrief of
                    true -> uptimerl_render:room_brief(View, render_opts(State));
                    false -> uptimerl_render:room(View, render_opts(State))
                end,
            send_raw(State, Rendered),
            Marks = case UseBrief of true -> []; false -> uptimerl_traces:here(Room) end,
            ok = show_marks(Marks, State),
            ok = caution_left([T || #{text := T} <- Marks], State),
            ok;
        {error, _} ->
            send_line(State, alert, <<"The room shimmers as the Loom stitches it back together. Try 'look' again.">>),
            ok
    end.

%% A player here by exactly that name comes before a creature whose longer name
%% contains it. A creature's own names stay its own.
recipient(Room, Query) ->
    case uptimerl_registry:lookup_session(Query) of
        {ok, #{room := Room, pid := Pid}} when Pid =/= self() ->
            case uptimerl_mob:called(Room, string:lowercase(string:trim(Query))) of
                true -> creature(Room, Query);
                false -> player
            end;
        _ ->
            creature(Room, Query)
    end.

creature(Room, Query) ->
    case uptimerl_mob:find_in_room(Room, Query) of
        {ok, MobId} -> {ok, MobId};
        error -> player
    end.

%% Every change of room goes through uptimerl_presence. On error nothing moved.
relocate(Dest, #{room := From, name := Name} = State) ->
    case uptimerl_presence:move(Name, From, Dest) of
        {ok, #{region := Region} = Meta} -> {ok, Meta, State#{room := Dest, region := Region}};
        {error, _} = Err -> Err
    end.

find_exit(Room, Dir) ->
    case uptimerl_room:info(Room) of
        {ok, #{exits := Exits}} -> maps:find(Dir, Exits);
        {error, _} -> unavailable
    end.

room_result(ok, State) -> State;
room_result({error, _}, State) -> room_unavailable(State).

room_unavailable(State) ->
    send_line(State, alert, <<"This room is being rebuilt by the Loom. You are still here. Try again in a moment.">>),
    State.

find_merchant_in_room(Room) ->
    MobsHere = uptimerl_room:mobs_here(Room),
    Merchants = [
        MobId || {MobId, _Name} <- MobsHere,
        case uptimerl_world_data:mob_spec(MobId) of
            {ok, #{shop := [_ | _]}} -> true;
            _ -> false
        end
    ],
    case Merchants of
        [First | _] -> {ok, First};
        [] -> error
    end.

take_from_inventory(Query, Inv) ->
    case uptimerl_world_data:best_item(Query, Inv) of
        {ok, ItemId} -> {ok, ItemId, lists:delete(ItemId, Inv)};
        error -> error
    end.

has_item(ItemId, #{inventory := Inv, equipment := Eq}) ->
    lists:member(ItemId, Inv) orelse lists:member(ItemId, maps:values(Eq)).

ensure_lantern_equipped(#{equipment := #{light := brass_lantern}} = State) ->
    State;
ensure_lantern_equipped(#{inventory := Inv, equipment := Eq} = State) ->
    case lists:member(brass_lantern, Inv) of
        true ->
            State#{
                inventory := lists:delete(brass_lantern, Inv),
                equipment := Eq#{light := brass_lantern}
            };
        false ->
            State
    end.

item_display(ItemId) ->
    case uptimerl_world_data:item_spec(ItemId) of
        {ok, #{name := Name}} -> binary_to_list(Name);
        error -> atom_to_list(ItemId)
    end.

attune(LawBin, PresetBin, #{room := Room} = State) ->
    case {Room =:= archive_hall, has_item(signet_of_uptime, State)} of
        {false, _} ->
            send_line(State, dim, <<"Stand before the Codex Pedestals in the Law Hall (archive_hall) to attune a law.">>),
            {continue, State};
        {true, false} ->
            send_line(State, dim, <<"Only a Keeper of the Loom bearing the Signet of Uptime may attune laws alone. With someone else here, try: propose gravity low_g">>),
            {continue, State};
        {true, true} ->
            Mod = resolve_law_atom(LawBin),
            case resolve_preset_atom(Mod, PresetBin) of
                {ok, Preset} ->
                    case uptimerl:shift_law(Mod, Preset) of
                        {ok, #{unchanged := true, to := Vsn}} ->
                            send_line(State, dim, iolist_to_binary(io_lib:format(
                                "~p is already ~p at version ~p. Nothing changed.", [Mod, Preset, Vsn]))),
                            {continue, record_review(#{type => law_attuned, room => Room, law => Mod, outcome => unchanged}, State)};
                        {error, interrupted} ->
                            send_line(State, alert, <<"The upgrade was interrupted. Type 'laws' to see the version in force.">>),
                            {continue, record_review(#{type => law_attuned, room => Room, law => Mod, outcome => interrupted}, State)};
                        {ok, #{from := OldVsn, to := NewVsn}} ->
                            send_line(State, title, iolist_to_binary(io_lib:format(
                                "Codex Pedestal resonates! ~p shifted live v~p -> v~p (~p).",
                                [Mod, OldVsn, NewVsn, Preset]))),
                            {continue, grant_deed(law_attuner, State)};
                        {error, {lingering_processes, Pids}} ->
                            send_line(State, alert, iolist_to_binary(io_lib:format(
                                "Law upgrade refused safely: ~p process(es) lingering in old code.", [length(Pids)]))),
                            {continue, record_review(#{type => law_attuned, room => Room, law => Mod, outcome => lingering}, State)};
                        {error, {refused, Why}} ->
                            send_line(State, alert, <<"The new law was refused before it took effect: ", Why/binary, ". Nothing changed.">>),
                            {continue, record_review(#{type => law_attuned, room => Room, law => Mod, outcome => refused}, State)};
                        {error, Reason} ->
                            send_line(State, alert, iolist_to_binary(io_lib:format("Attune failed: ~p", [Reason]))),
                            {continue, record_review(#{type => law_attuned, room => Room, law => Mod, outcome => failed}, State)}
                    end;
                error ->
                    send_line(State, dim, <<"Unknown law or preset. Type 'laws' or 'inspect <law>'.">>),
                    {continue, State}
            end
    end.

%% How to be rid of someone is said once for each of them, the rest every time.
caution(_Text, Name, #{name := Name} = State) ->
    {[], State};
caution(Text, Speaker, #{warned := Warned, theme := Theme} = State) ->
    case {uptimerl_caution:about(Text), lists:member(Speaker, Warned)} of
        {[], _} ->
            {[], State};
        {Notes, true} ->
            {caution_line(Notes, Theme, State), State};
        {Notes, false} ->
            How = <<"'mute ", Speaker/binary, "' hides them, and 'report ", Speaker/binary, " <why>' tells a host.">>,
            {caution_line(Notes ++ [How], Theme, State), State#{warned := lists:sublist([Speaker | Warned], 50)}}
    end.

caution_line(Notes, Theme, State) ->
    [uptimerl_render:style(alert, [tag(<<"WORLD: ">>, State), "(", lists:join(" ", Notes), ")"], Theme), "\r\n"].

%% For words left behind, where there is nobody to mute.
caution_left(Texts, State) ->
    case uptimerl_caution:about(lists:join("\n", Texts)) of
        [] -> ok;
        Notes -> send_line(State, alert, iolist_to_binary([tag(<<"WORLD: ">>, State), "(", lists:join(" ", Notes), ")"]))
    end.

%% Tags let a script tell the world's words from a player's.
tag(Tag, #{mode := compact}) -> Tag;
tag(_, _) -> <<>>.

is_muted(Speaker, #{muted := Muted}) ->
    is_map_key(string:lowercase(Speaker), Muted).

invite_terms(Arg) ->
    case [parse_pos_int(W) || W <- string:lexemes(Arg, " ")] of
        [] -> {ok, 1, 24};
        [{ok, N}] when N =< 50 -> {ok, N, 24};
        [{ok, N}, {ok, H}] when N =< 50, H =< 168 -> {ok, N, H};
        _ -> error
    end.

trian_result({same, {Outcome, _}}) ->
    iolist_to_binary(io_lib:format("  SAME: ~p under both rules.", [Outcome]));
trian_result({differs, {Today, _}, {Proposed, _}, Reason}) ->
    iolist_to_binary(io_lib:format("  DIFFERENT: ~p today, ~p under the proposal, because ~s.", [Today, Proposed, Reason])).

total_apparent_weight(#{inventory := Inv, equipment := Eq}) ->
    AllIds = Inv ++ [Id || Id <- maps:values(Eq), Id =/= undefined],
    lists:sum([
        case uptimerl_world_data:item_spec(Id) of
            {ok, #{weight := W}} -> uptimerl_law:call(law_gravity, apparent_weight, [W]);
            error -> 1
        end
        || Id <- AllIds
    ]).

check_carry_limit(State) ->
    Carry = total_apparent_weight(State),
    Limit = uptimerl_law:call(law_gravity, max_carry, []),
    case uptimerl_trian:today(#{direction => any, steep => false, load => Carry, limit => Limit}) of
        {refused, _} ->
            {error, iolist_to_binary(io_lib:format(
                "You are over-encumbered (~p/~p stones under gravity v~p)! Drop something first.",
                [Carry, Limit, law_gravity:vsn()]))};
        {allowed, _} ->
            ok
    end.

maybe_gravity_stair_note(#{tags := Tags}, State) ->
    case lists:member(steep, Tags) andalso uptimerl_law:call(law_gravity, multiplier, []) > 1.2 of
        true ->
            send_line(State, dim, <<"Heavy gravity tugs sharply at your knees on the steep basalt stairs.">>);
        false ->
            ok
    end.

player_attack(#{equipment := #{weapon := undefined}} = State) ->
    4 + maps:get(atk_bonus, State, 0);
player_attack(#{equipment := #{weapon := ItemId}} = State) ->
    Bonus = maps:get(atk_bonus, State, 0),
    case uptimerl_world_data:item_spec(ItemId) of
        {ok, #{power := P}} -> 4 + P + Bonus;
        _ -> 4 + Bonus
    end.

player_armor(#{equipment := #{armor := ArmorId, trinket := TrinketId}}) ->
    A = item_power(ArmorId),
    T = item_power(TrinketId),
    A + T.

item_power(undefined) ->
    0;
item_power(ItemId) ->
    case uptimerl_world_data:item_spec(ItemId) of
        {ok, #{power := P}} -> P;
        _ -> 0
    end.

parse_slot(<<"weapon">>) -> weapon;
parse_slot(<<"armor">>) -> armor;
parse_slot(<<"light">>) -> light;
parse_slot(<<"trinket">>) -> trinket;
parse_slot(_) -> invalid.

parse_pos_int(Bin) ->
    try binary_to_integer(Bin) of
        N when N > 0 -> {ok, N};
        _ -> error
    catch error:badarg -> error
    end.

resolve_law_atom(Target0) ->
    Target = string:lowercase(string:trim(Target0)),
    Bin =
        case binary:match(Target, <<"law_">>) of
            {0, 4} -> Target;
            _ -> <<"law_", Target/binary>>
        end,
    try binary_to_existing_atom(Bin, utf8)
    catch error:badarg -> unknown_law
    end.

resolve_preset_atom(Mod, PresetBin) ->
    Presets = uptimerl_law_compiler:presets(Mod),
    Matches = [P || P <- Presets, atom_to_binary(P, utf8) =:= PresetBin],
    case Matches of
        [P | _] -> {ok, P};
        [] -> error
    end.

notify_followers(FromRoom, LeaderName, Dir, DestRoom) ->
    lists:foreach(
        fun(#{pid := Pid, room := R}) when R =:= FromRoom, Pid =/= self() ->
                Pid ! {leader_moved, LeaderName, Dir, DestRoom};
           (_) ->
                ok
        end,
        uptimerl_registry:who()
    ).

not_themselves(mob_reconstructing) -> <<"They are being put back together. Try again in a moment.">>;
not_themselves(no_such_mob) -> <<"They are being put back together. Try again in a moment.">>;
not_themselves(Reason) -> iolist_to_binary(io_lib:format("They can't do that right now (~p).", [Reason])).

%% The off switch is real. The dragon's process stops, and the time until her
%% supervisor has started another is measured, not made up.
turn_the_key(#{inventory := Inv, name := Name} = State) ->
    Dragon = uptimerl_registry:lookup_mob(vaelith),
    case {lists:member(harmonic_key, Inv), Dragon} of
        {false, _} ->
            send_line(State, dim, <<"The lock takes a Harmonic Key, and you haven't got one. Tinkerer Vex makes them.">>),
            {continue, State};
        {true, error} ->
            send_line(State, dim, not_themselves(no_such_mob)),
            {continue, State};
        {true, {ok, Pid}} ->
            Ref = erlang:monitor(process, Pid),
            Start = erlang:monotonic_time(microsecond),
            case uptimerl_mob:switch_off(vaelith, Name) of
                ok ->
                    send_line(State, title, <<"You turn the key marked OFF. The Kiln stops. You hadn't noticed it was humming until now.">>),
                    receive {'DOWN', Ref, process, Pid, _} -> ok after 1000 -> ok end,
                    Back = back_on(Pid, Start, 1000),
                    ok = switched_off(Back, Name, State),
                    State1 = wear_title(uptimerl_story:title(switched_off), State#{inventory := lists:delete(harmonic_key, Inv)}),
                    State2 = case Back of
                        {ok, Ms} -> record_review(#{type => kiln_switched, room => dragon_lair, gap_ms => Ms}, State1);
                        still_off -> record_review(#{type => kiln_switched, room => dragon_lair, gap_ms => still_off}, State1)
                    end,
                    {continue, State2};
                {error, resting} ->
                    true = erlang:demonitor(Ref, [flush]),
                    send_line(State, dim, <<"The lock is still warm. Give it a moment.">>),
                    {continue, State};
                {error, Reason} ->
                    true = erlang:demonitor(Ref, [flush]),
                    send_line(State, dim, not_themselves(Reason)),
                    {continue, State}
            end
    end.

%% Milliseconds until another process has taken over, rounded up.
back_on(_Old, _Start, 0) ->
    still_off;
back_on(Old, Start, Tries) ->
    case uptimerl_registry:lookup_mob(vaelith) of
        {ok, New} when New =/= Old -> {ok, (erlang:monotonic_time(microsecond) - Start) div 1000 + 1};
        _ -> receive after 1 -> back_on(Old, Start, Tries - 1) end
    end.

switched_off({ok, Ms}, Name, State) ->
    Time = integer_to_binary(Ms),
    send_line(State, normal, <<"It starts again. It was off for less than ", Time/binary, " ms. The key stayed in the old one. "
        "That was Vaelith's process, really stopped, and her supervisor really started another.">>),
    ok = uptimerl_chronicle:record_event(<<Name/binary, " switched the Kiln off. It was back in less than ", Time/binary, " ms.">>),
    uptimerl_registry:broadcast_all(<<"The Kiln was off for less than ", Time/binary, " ms. ", Name/binary, " is standing next to it, looking at the ceiling.">>);
switched_off(still_off, _Name, State) ->
    send_line(State, normal, <<"It hasn't started again yet. This is taking longer than anyone is comfortable with.">>).

consume_ingredients([], Inv) ->
    {ok, Inv};
consume_ingredients([Ing | Rest], Inv) ->
    case lists:member(Ing, Inv) of
        true -> consume_ingredients(Rest, lists:delete(Ing, Inv));
        false -> error
    end.

grant_deed(Deed, #{deeds := Deeds, name := Name} = State) ->
    case lists:member(Deed, Deeds) of
        true ->
            State;
        false ->
            NewDeeds = [Deed | Deeds],
            case is_binary(Name) of
                true -> ok = uptimerl_registry:update_session_meta(Name, #{deeds => length(NewDeeds)});
                false -> ok
            end,
            State#{deeds := NewDeeds}
    end.

examine_entity(Room, Target, State) ->
    case uptimerl_mob:find_in_room(Room, Target) of
        {ok, MobId} ->
            case uptimerl_mob:info(MobId) of
                {ok, #{name := MName, desc := Desc, hp := Hp, max_hp := MaxHp, state := MState, incarnation := Inc}} ->
                    send_line(State, title, iolist_to_binary(io_lib:format(
                        "~s [state: ~p | incarnation #~p | vigor: ~p/~p]",
                        [MName, MState, Inc, Hp, MaxHp]))),
                    send_line(State, normal, Desc);
                _ ->
                    send_line(State, dim, <<"That creature is reconstructing...">>)
            end,
            {continue, State};
        error ->
            case uptimerl_world_data:find_item_id(Target) of
                {ok, ItemId} ->
                    {ok, #{name := Name, desc := Desc, weight := W}} = uptimerl_world_data:item_spec(ItemId),
                    AppW = uptimerl_law:call(law_gravity, apparent_weight, [W]),
                    send_line(State, title, iolist_to_binary(io_lib:format(
                        "~s (~p stones under gravity v~p)", [Name, AppW, law_gravity:vsn()]))),
                    send_line(State, normal, Desc),
                    {continue, State};
                error ->
                    send_line(State, dim, <<"You see nothing special about that.">>),
                    {continue, State}
            end
    end.

do_combat_action(Target, IsFeint, #{room := Room, name := Name, hp := Hp, max_hp := MaxHp, braced := Braced} = State) ->
    case uptimerl_mob:find_in_room(Room, Target) of
        error ->
            send_line(State, dim, <<"You see no such target here.">>),
            {continue, State};
        {ok, MobId} ->
            Atk = player_attack(State),
            Arm = player_armor(State),
            Opts = #{braced => Braced, feint => IsFeint},
            case uptimerl_mob:attack(MobId, Name, Atk, Arm, Opts) of
                {ok, #{message := Msg, player_dmg := PDmg, defeated := Defeated, rewards := Rewards}} ->
                    send_line(State, alert, Msg),
                    NewHp = max(0, Hp - PDmg),
                    State0 = apply_rewards(
                        Rewards,
                        record_review(#{type => combat, room => Room, mob => MobId, defeated => Defeated, hp => NewHp}, State#{hp := NewHp, braced := false})
                    ),
                    State1 =
                        case {MobId, Defeated} of
                            {vaelith, true} -> grant_deed(dragon_slayer, State0);
                            _ -> State0
                        end,
                    case NewHp of
                        0 ->
                            case relocate(hearth_tavern, State1) of
                                {ok, _Meta, Moved} ->
                                    State2 = Moved#{hp := MaxHp},
                                    send_line(State2, alert, <<"You fall over, and wake up beside the hearth in the Hearth Tavern. Mara has put a coaster on you.">>),
                                    ok = show_room(State2),
                                    {continue, State2};
                                {error, _} ->
                                    send_line(State1, alert, <<"You collapse, but the tavern is being rebuilt. You come round where you fell, barely standing.">>),
                                    {continue, State1#{hp := 1}}
                            end;
                        _ ->
                            {continue, State1}
                    end;
                {error, resting} ->
                    send_line(State, dim, <<"They have only just been put back together. Give it a moment.">>),
                    {continue, State#{braced := false}};
                {error, Reason} ->
                    send_line(State, dim, iolist_to_binary(io_lib:format("Strike missed (~p).", [Reason]))),
                    {continue, State#{braced := false}}
            end
    end.

%% A newcomer's first hints lead to one real restart. Anyone who has started
%% something else, or has seen one, gets the usual hints.
next_hint(#{room := Room, walk := Walk, witnessed_seam := false, quests := #{tavern := not_started}, deeds := Deeds} = State)
        when Walk =/= done, (Deeds =:= [] orelse Deeds =:= [first_steps]) ->
    case path_to(tinker_workshop, Room) of
        {ok, []} ->
            {<<"This is the place. Every creature here is a running process, and this golem is wired to crash. "
               "Break it: type 'poke golem'.">>, State#{walk := shown}};
        {ok, Steps} when length(Steps) =< 5 ->
            {iolist_to_binary(["This world breaks and repairs itself while you stand in it. See it happen in the "
                "Tinker's Workshop.", walk_there(Steps)]), State#{walk := going}};
        _ ->
            {quest_hint(State), State}
    end;
next_hint(State) ->
    {quest_hint(State), State}.

%% What to do, and how to get there from where the player stands.
quest_hint(#{room := Room} = State) ->
    {Text, Goal} = compute_context_hint(State),
    Way =
        case Goal =/= none andalso path_to(Goal, Room) of
            {ok, [_ | _] = Steps} -> walk_there(Steps);
            _ -> []
        end,
    iolist_to_binary([Text, Way]).

walk_there(Steps) ->
    [" To walk there, type '", lists:join("; ", [binary:part(atom_to_binary(D), 0, 1) || D <- Steps]), "'."].

%% Someone who asked for the walk is told what to do when they get there.
arrived(#{walk := going, room := tinker_workshop} = State) ->
    case next_hint(State) of
        {Hint, #{walk := shown} = Next} ->
            send_line(State, accent, <<"Hint: ", Hint/binary>>),
            Next;
        _ ->
            State#{walk := done}
    end;
arrived(State) ->
    State.

%% The shortest way through exits that are open now.
path_to(Goal, From) ->
    path_to(Goal, [{From, []}], [From]).

path_to(_Goal, [], _Seen) ->
    error;
path_to(Goal, [{Goal, Steps} | _], _Seen) ->
    {ok, lists:reverse(Steps)};
path_to(Goal, [{Room, Steps} | Queue], Seen) ->
    Exits = case uptimerl_room:info(Room) of {ok, #{exits := E}} -> E; {error, _} -> #{} end,
    Next = [{To, [Dir | Steps]} || {Dir, To} <- lists:sort(maps:to_list(Exits)), not lists:member(To, Seen)],
    path_to(Goal, Queue ++ Next, [To || {To, _} <- Next] ++ Seen).

compute_context_hint(#{quests := Q, deeds := Deeds, lantern_lit := Lit, witnessed_seam := Witnessed} = State) ->
    HasLantern = has_item(brass_lantern, State),
    HasCoil = has_item(resonant_coil, State),
    HasKey = has_item(harmonic_key, State),
    HasSignet = has_item(signet_of_uptime, State),
    HasAttuner = lists:member(law_attuner, Deeds),
    HasValve = lists:member(valve_opener, Deeds),
    Tavern = maps:get(tavern, Q),
    Seam = maps:get(seam, Q),
    Crown = maps:get(crown, Q),
    case {Tavern, Seam, Crown} of
        {T, _, _} when T =/= completed, not HasLantern, not HasCoil ->
            {<<"In the Hearth Tavern, 'talk mara' and 'buy lantern' to begin the Tavern Quest.">>, hearth_tavern};
        {T, _, _} when T =/= completed, not Lit, not HasCoil ->
            {<<"Run 'light lantern' and go down into the Sunken Cistern to 'get coil'.">>, sunken_cistern};
        {_, _, _} when HasCoil ->
            {<<"Bring your Resonant Coil to the Tinker's Workshop and 'give coil vex' to forge the Harmonic Key.">>, tinker_workshop};
        {T, _, _} when T =/= completed ->
            {<<"In the Sunken Cistern, 'get coil'. Tinkerer Vex can forge it into a key.">>, sunken_cistern};
        {completed, not_started, _} ->
            {<<"In the Law Hall, 'talk wren'. Archivist Wren collects accounts of the world being repaired.">>, archive_hall};
        {completed, active, _} when not Witnessed ->
            {<<"In the Tinker's Workshop, 'poke golem' and watch it come back. Then tell Archivist Wren.">>, tinker_workshop};
        {completed, active, _} ->
            {<<"In the Law Hall, 'talk wren' about what you saw break and come back.">>, archive_hall};
        {_, _, C} when HasKey andalso C =/= completed ->
            {<<"In the Furnace Crown, below the Market Arcade, 'give key vaelith', or fight with 'feint' and 'brace'.">>, dragon_lair};
        {_, _, completed} when HasSignet andalso (not HasAttuner) ->
            {<<"You are Keeper of the Loom. In the Law Hall, 'attune gravity low_g' changes a law of the world while it runs.">>, archive_hall};
        {completed, _, C} when C =/= completed ->
            {<<"A new coil is humming in the Sunken Cistern. With a lit lantern, 'get coil', and Tinkerer Vex makes another key for Vaelith.">>, sunken_cistern};
        _ when not HasValve ->
            {<<"In the Sunken Cistern, with a lit lantern, 'turn valve' opens a hidden room.">>, sunken_cistern};
        _ ->
            {<<"Check 'deeds', 'hall', 'loom', 'beam', or 'map world' to explore every corner of The Kiln and the Loom.">>, none}
    end.

apply_rewards(Rewards, State0) ->
    State1 =
        case maps:find(grant_item, Rewards) of
            {ok, ItemId} ->
                {ok, #{name := IName}} = uptimerl_world_data:item_spec(ItemId),
                send_line(State0, title, <<"Received item: ", IName/binary, "!">>),
                State0#{inventory := [ItemId | maps:get(inventory, State0)]};
            error ->
                State0
        end,
    State2 =
        case maps:find(quest_start, Rewards) of
            {ok, QKey} ->
                Q = maps:get(quests, State1),
                case maps:get(QKey, Q, not_started) of
                    not_started ->
                        send_line(State1, accent, iolist_to_binary(io_lib:format("Quest started: ~p.", [QKey]))),
                        record_review(#{type => quest_update, room => maps:get(room, State1), quest => QKey, status => active}, State1#{quests := maps:put(QKey, active, Q)});
                    _ ->
                        State1
                end;
            error ->
                State1
        end,
    State3 =
        case maps:find(quest_complete, Rewards) of
            {ok, QKey2} ->
                Q2 = maps:get(quests, State2),
                send_line(State2, title, iolist_to_binary(io_lib:format("Quest completed: ~p!", [QKey2]))),
                record_review(#{type => quest_update, room => maps:get(room, State2), quest => QKey2, status => completed}, State2#{quests := maps:put(QKey2, completed, Q2)});
            error ->
                State2
        end,
    case maps:find(grant_title, Rewards) of
        {ok, NewTitle} -> wear_title(NewTitle, State3);
        error -> State3
    end.

wear_title(Title, #{name := Name} = State) ->
    send_line(State, title, <<"Title earned: ", Title/binary, "!">>),
    ok = uptimerl_registry:update_session_meta(Name, #{title => Title}),
    State#{title := Title}.

apply_journal(not_found, State) ->
    State;
apply_journal({ok, Journal}, State) ->
    (maps:merge(State, maps:with([seen | ?JOURNAL_KEYS], Journal)))#{saved := Journal}.

journal(#{name := Name} = State) ->
    Kept = (maps:with(?JOURNAL_KEYS, State))#{name => Name},
    case {place(), State} of
        {#{} = Place, _} -> Kept#{seen => Place#{left => erlang:system_time(second)}};
        {unknown, #{seen := #{} = Seen}} -> Kept#{seen => Seen};
        {unknown, _} -> Kept
    end.

%% Writes only when something changed. A failed write is tried again later.
save_player_journal(State) ->
    save_player_journal(State, fun(Journal, Saved) -> untimed(Journal) =:= untimed(Saved) end).

save_player_journal(#{subject := guest} = State, _Same) ->
    State;
save_player_journal(#{subject := Subject, saved := Saved} = State, Same) ->
    Journal = journal(State),
    case Same(Journal, Saved) of
        true ->
            State;
        false ->
            case uptimerl_store:save_journal(Subject, Journal) of
                ok ->
                    State#{saved := Journal};
                {error, _} ->
                    logger:warning("a player's journal could not be saved"),
                    State
            end
    end.

%% The time alone is no reason to write.
untimed(#{seen := #{} = Seen} = Journal) -> Journal#{seen := maps:remove(left, Seen)};
untimed(Journal) -> Journal.

%% Bounded per-session review of past structured world facts and personal
%% outcomes. Never stores speech, tells, notices, credentials or raw input.
record_review(Entry, State) ->
    Rev = maps:get(review, State, []),
    State#{review => lists:sublist([Entry | Rev], ?MAX_REVIEW), review_idx => 0}.

handle_review(Arg, State) ->
    Rev = maps:get(review, State, []),
    Idx = maps:get(review_idx, State, 0),
    Total = length(Rev),
    case {Rev, Arg} of
        {[], _} ->
            send_line(State, dim, <<"Nothing in review yet.">>),
            {continue, State};
        {_, <<>>} ->
            send_line(State, accent, format_review_entry(1, Total, hd(Rev))),
            {continue, State#{review_idx => 1}};
        {_, Step} when Step =:= <<"back">>; Step =:= <<"older">>; Step =:= <<"prev">> ->
            case Idx >= Total of
                true ->
                    send_line(State, dim, iolist_to_binary(io_lib:format(
                        "No older entries. Oldest is ~p of ~p.", [Total, Total]))),
                    {continue, State#{review_idx => Total}};
                false ->
                    NextIdx = Idx + 1,
                    send_line(State, accent, format_review_entry(NextIdx, Total, lists:nth(NextIdx, Rev))),
                    {continue, State#{review_idx => NextIdx}}
            end;
        {_, Step} when Step =:= <<"newer">>; Step =:= <<"forward">>; Step =:= <<"next">> ->
            case Idx =< 1 of
                true ->
                    send_line(State, dim, <<"Already at the latest entry.">>),
                    {continue, State};
                false ->
                    NextIdx = Idx - 1,
                    send_line(State, accent, format_review_entry(NextIdx, Total, lists:nth(NextIdx, Rev))),
                    {continue, State#{review_idx => NextIdx}}
            end;
        {_, All} when All =:= <<"all">>; All =:= <<"list">> ->
            send_line(State, title, iolist_to_binary(io_lib:format(
                "Past review (~p of ~p max, newest first):", [Total, ?MAX_REVIEW]))),
            lists:foreach(
                fun({Pos, Entry}) ->
                    send_line(State, normal, format_review_entry(Pos, Total, Entry))
                end,
                lists:zip(lists:seq(1, Total), Rev)
            ),
            {continue, State#{review_idx => 1}};
        {_, Other} ->
            case parse_pos_int(Other) of
                {ok, K} when K =< Total ->
                    send_line(State, accent, format_review_entry(K, Total, lists:nth(K, Rev))),
                    {continue, State#{review_idx => K}};
                {ok, K} when K =< ?MAX_REVIEW ->
                    send_line(State, dim, iolist_to_binary(io_lib:format(
                        "Only ~p past entries are held.", [Total]))),
                    {continue, State};
                {ok, _} ->
                    send_line(State, dim, iolist_to_binary(io_lib:format(
                        "Review holds at most ~p entries.", [?MAX_REVIEW]))),
                    {continue, State};
                error ->
                    send_line(State, dim, <<"Usage: review, review back, review newer, review 1-8, or review all.">>),
                    {continue, State}
            end
    end.

format_review_entry(Pos, Total, Entry) ->
    iolist_to_binary(io_lib:format("Past ~p of ~p: ~s", [Pos, Total, format_review_fact(Entry)])).

format_review_fact(#{type := mob_restart, room := R, mob := MobId, incarnation := Inc}) ->
    iolist_to_binary(io_lib:format("~s: ~s restarted, incarnation ~p.", [room_label(R), mob_label(MobId), Inc]));
format_review_fact(#{type := room_restart, room := R, incarnation := Inc}) ->
    iolist_to_binary(io_lib:format("~s restarted, incarnation ~p.", [room_label(R), Inc]));
format_review_fact(#{type := law_changed, law := Mod, version := Vsn, profile := Prof, origin := returned}) ->
    iolist_to_binary(io_lib:format("Law ~s returned to version ~p (~p).", [Mod, Vsn, Prof]));
format_review_fact(#{type := law_changed, law := Mod, version := Vsn, profile := Prof}) ->
    iolist_to_binary(io_lib:format("Law ~s changed to version ~p (~p).", [Mod, Vsn, Prof]));
format_review_fact(#{type := vote_opened, room := R, law := Mod, preset := Preset}) ->
    iolist_to_binary(io_lib:format("~s: vote opened for ~s ~p.", [room_label(R), short_law(Mod), Preset]));
format_review_fact(#{type := vote_closed, room := R, law := Mod, preset := Preset, outcome := Outcome}) ->
    iolist_to_binary(io_lib:format("~s: vote ~s for ~s ~p.", [room_label(R), vote_outcome_label(Outcome), short_law(Mod), Preset]));
format_review_fact(#{type := moved, room := R, dir := Dir}) ->
    iolist_to_binary(io_lib:format("Moved ~p to ~s.", [Dir, room_label(R)]));
format_review_fact(#{type := move_failed, room := R, reason := Reason}) ->
    iolist_to_binary(io_lib:format("~s: move did not happen (~s).", [room_label(R), move_reason_label(Reason)]));
format_review_fact(#{type := poked, room := R, mob := MobId, outcome := reconstructing}) ->
    iolist_to_binary(io_lib:format("~s: poked ~s while reconstructing.", [room_label(R), mob_label(MobId)]));
format_review_fact(#{type := poked, room := R, mob := MobId}) ->
    iolist_to_binary(io_lib:format("~s: poked ~s.", [room_label(R), mob_label(MobId)]));
format_review_fact(#{type := voted, room := R, choice := Choice, outcome := ok}) ->
    iolist_to_binary(io_lib:format("~s: voted ~p.", [room_label(R), Choice]));
format_review_fact(#{type := voted, room := R, outcome := none}) ->
    iolist_to_binary(io_lib:format("~s: vote had no open proposal.", [room_label(R)]));
format_review_fact(#{type := voted, room := R}) ->
    iolist_to_binary(io_lib:format("~s: vote unavailable.", [room_label(R)]));
format_review_fact(#{type := vote_proposed, room := R, outcome := Why}) ->
    iolist_to_binary(io_lib:format("~s: proposal not opened (~s).", [room_label(R), propose_reason_label(Why)]));
format_review_fact(#{type := vote_withdrawn, room := R, outcome := Why}) ->
    iolist_to_binary(io_lib:format("~s: withdraw did not apply (~p).", [room_label(R), Why]));
format_review_fact(#{type := item_taken, room := R, item := Item}) ->
    iolist_to_binary(io_lib:format("~s: picked up ~s.", [room_label(R), item_display(Item)]));
format_review_fact(#{type := item_dropped, room := R, item := Item}) ->
    iolist_to_binary(io_lib:format("~s: dropped ~s.", [room_label(R), item_display(Item)]));
format_review_fact(#{type := parapet_drop, room := R, item := Item, dest := Dest, impact := Impact}) ->
    iolist_to_binary(io_lib:format("~s: dropped ~s to ~s, impact ~p.", [room_label(R), item_display(Item), room_label(Dest), Impact]));
format_review_fact(#{type := item_equipped, room := R, item := Item, slot := Slot}) ->
    iolist_to_binary(io_lib:format("~s: equipped ~s in ~p.", [room_label(R), item_display(Item), Slot]));
format_review_fact(#{type := item_unequipped, room := R, item := Item, slot := Slot}) ->
    iolist_to_binary(io_lib:format("~s: unequipped ~s from ~p.", [room_label(R), item_display(Item), Slot]));
format_review_fact(#{type := item_used, room := R, item := Item}) ->
    iolist_to_binary(io_lib:format("~s: used ~s.", [room_label(R), item_display(Item)]));
format_review_fact(#{type := lantern, room := R, status := lit}) ->
    iolist_to_binary(io_lib:format("~s: lit brass lantern.", [room_label(R)]));
format_review_fact(#{type := lantern, room := R, status := extinguished}) ->
    iolist_to_binary(io_lib:format("~s: extinguished brass lantern.", [room_label(R)]));
format_review_fact(#{type := lantern, room := R, status := empty}) ->
    iolist_to_binary(io_lib:format("~s: brass lantern ran out of oil.", [room_label(R)]));
format_review_fact(#{type := item_bought, room := R, item := Item, price := Price}) ->
    iolist_to_binary(io_lib:format("~s: bought ~s for ~p copper.", [room_label(R), item_display(Item), Price]));
format_review_fact(#{type := item_sold, room := R, item := Item, price := Price}) ->
    iolist_to_binary(io_lib:format("~s: sold ~s for ~p copper.", [room_label(R), item_display(Item), Price]));
format_review_fact(#{type := crafted, room := R, output := lantern_overcharge}) ->
    iolist_to_binary(io_lib:format("~s: overcharged brass lantern.", [room_label(R)]));
format_review_fact(#{type := crafted, room := R, output := Item}) ->
    iolist_to_binary(io_lib:format("~s: crafted ~s.", [room_label(R), item_display(Item)]));
format_review_fact(#{type := room_opened, room := R, opened := Opened}) ->
    iolist_to_binary(io_lib:format("~s: opened passage to ~s.", [room_label(R), room_label(Opened)]));
format_review_fact(#{type := kiln_switched, room := R, gap_ms := Ms}) when is_integer(Ms) ->
    iolist_to_binary(io_lib:format("~s: switched Kiln off, back in under ~p ms.", [room_label(R), Ms]));
format_review_fact(#{type := kiln_switched, room := R}) ->
    iolist_to_binary(io_lib:format("~s: switched Kiln off, still restarting.", [room_label(R)]));
format_review_fact(#{type := item_given, room := R, item := Item}) ->
    iolist_to_binary(io_lib:format("~s: gave ~s.", [room_label(R), item_display(Item)]));
format_review_fact(#{type := item_received, room := R, item := Item}) ->
    iolist_to_binary(io_lib:format("~s: received ~s.", [room_label(R), item_display(Item)]));
format_review_fact(#{type := combat, room := R, mob := MobId, defeated := true}) ->
    iolist_to_binary(io_lib:format("~s: defeated ~s.", [room_label(R), mob_label(MobId)]));
format_review_fact(#{type := combat, room := R, mob := MobId, defeated := false, hp := Hp}) ->
    iolist_to_binary(io_lib:format("~s: struck ~s, vigor ~p.", [room_label(R), mob_label(MobId), Hp]));
format_review_fact(#{type := braced, room := R}) ->
    iolist_to_binary(io_lib:format("~s: raised guard.", [room_label(R)]));
format_review_fact(#{type := rested, room := R, hp := Hp, max_hp := MaxHp}) ->
    iolist_to_binary(io_lib:format("~s: rested, vigor ~p of ~p.", [room_label(R), Hp, MaxHp]));
format_review_fact(#{type := quest_update, room := R, quest := QKey, status := Status}) ->
    iolist_to_binary(io_lib:format("~s: quest ~p ~p.", [room_label(R), QKey, Status]));
format_review_fact(#{type := law_attuned, room := R, law := Mod, outcome := Outcome}) ->
    iolist_to_binary(io_lib:format("~s: attune ~s ~p.", [room_label(R), short_law(Mod), Outcome])).

room_label(loom_sanctum) ->
    maps:get(title, uptimerl_world_data:loom_sanctum_spec());
room_label(RoomId) ->
    case uptimerl_world_data:room_spec(RoomId) of
        {ok, #{title := Title}} -> Title;
        error -> atom_to_binary(RoomId, utf8)
    end.

mob_label(MobId) ->
    case uptimerl_world_data:mob_spec(MobId) of
        {ok, #{name := Name}} -> Name;
        error -> atom_to_binary(MobId, utf8)
    end.

short_law(Mod) ->
    case atom_to_binary(Mod, utf8) of
        <<"law_", Rest/binary>> -> Rest;
        Other -> Other
    end.

review_reason({Tag, _}) when is_atom(Tag) -> Tag;
review_reason(Atom) when is_atom(Atom) -> Atom;
review_reason(_) -> unavailable.

vote_outcome_label(carried) -> "carried";
vote_outcome_label(rejected) -> "turned down";
vote_outcome_label(expired) -> "expired, nothing changed";
vote_outcome_label(withdrawn) -> "withdrawn";
vote_outcome_label(disabled) -> "closed, votes off";
vote_outcome_label(refused) -> "refused as unsafe".

move_reason_label(no_exit) -> "no exit";
move_reason_label(encumbered) -> "over-encumbered";
move_reason_label(rebuilding) -> "room rebuilding".

propose_reason_label(unknown) -> "unknown law or preset";
propose_reason_label(off) -> "votes off";
propose_reason_label(open) -> "another vote open";
propose_reason_label(alone) -> "need two people";
propose_reason_label(same) -> "already active";
propose_reason_label(resting) -> "cooling down";
propose_reason_label(changed) -> "recently changed";
propose_reason_label(_) -> "unavailable".
