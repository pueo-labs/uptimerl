-module(uptimerl_log).

%% Keeps players' words out of the logs. When a process crashes, OTP reports its
%% last message, its unread messages, its state and the arguments of the failing
%% call, and any of them can hold chat. This filter keeps what an operator needs
%% (which process, what kind of error and where) and drops the rest.

-export([install/0, uninstall/0, scrub/2]).

-define(ID, uptimerl_private).

-spec install() -> ok.
install() ->
    _ = logger:remove_primary_filter(?ID),
    ok = logger:add_primary_filter(?ID, {fun ?MODULE:scrub/2, []}).

-spec uninstall() -> ok.
uninstall() ->
    _ = logger:remove_primary_filter(?ID),
    ok.

-spec scrub(logger:log_event(), term()) -> logger:filter_return().
scrub(#{msg := {report, #{label := {Kind, terminate}} = Report}} = Event, _) when Kind =:= gen_server; Kind =:= gen_statem ->
    Hidden = #{
        last_message => hidden,
        state => hidden,
        log => [],
        queue => [],
        postponed => [],
        timeouts => {0, []}
    },
    Shown = maps:merge(Report, maps:intersect_with(fun(_, _, New) -> New end, Report, Hidden)),
    Event#{msg := {report, reason(Shown)}};
scrub(#{msg := {report, #{label := {proc_lib, crash}, report := [Info | _]} = Report}} = Event, _) ->
    Kept = [
        case Item of
            {messages, _} -> {messages, []};
            {dictionary, _} -> {dictionary, []};
            {error_info, {Class, Reason, Stack}} -> {error_info, {Class, name(Reason), where(Stack)}};
            _ -> Item
        end
        || Item <- Info
    ],
    Event#{msg := {report, Report#{report := [Kept, []]}}};
scrub(#{msg := {report, #{label := {supervisor, _}, report := Items} = Report}} = Event, _) when is_list(Items) ->
    Kept = [case I of {reason, R} -> {reason, brief(R)}; _ -> I end || I <- Items],
    Event#{msg := {report, Report#{report := Kept}}};
scrub(_Event, _) ->
    ignore.

reason(#{reason := {Class, Reason, Stack}} = Report) when is_list(Stack) ->
    Report#{reason := {Class, name(Reason), where(Stack)}};
reason(#{reason := Reason} = Report) ->
    Report#{reason := brief(Reason)};
reason(Report) ->
    Report.

brief({Reason, [{_, _, _, _} | _] = Stack}) -> {name(Reason), where(Stack)};
brief(Reason) -> name(Reason).

%% The kind of error without the value that caused it. A setup message is
%% written for the operator and holds nothing of a player's.
name({setup, Msg}) -> {setup, Msg};
name(Reason) when is_tuple(Reason), is_atom(element(1, Reason)) -> element(1, Reason);
name(Reason) when is_atom(Reason) -> Reason;
name(_) -> hidden.

where(Stack) ->
    [{M, F, arity(A), [{K, V} || {K, V} <- Loc, K =:= file orelse K =:= line]} || {M, F, A, Loc} <- Stack].

arity(Args) when is_list(Args) -> length(Args);
arity(Arity) -> Arity.
