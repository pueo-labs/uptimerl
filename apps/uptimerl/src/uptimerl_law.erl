-module(uptimerl_law).

%% What every law promises, and how the world calls one.
%%
%% A candidate is tried here before it is loaded: it must answer a fixed set of
%% questions with the right type and a sensible size. Once it is in force, a
%% call that crashes or breaks a promise is reported to uptimerl_law_mgr, which
%% may go back to the previous version once.

-export([call/3, check/2, preview/2]).

%% Never the name of a law, so trying a candidate cannot disturb the world.
-define(CANDIDATE, uptimerl_law_candidate).
-define(CHECK_MS, 3000).
-define(CHECK_WORDS, 2000000).

-spec call(module(), atom(), [term()]) -> term().
call(Mod, Fun, Args) ->
    Md5 = Mod:module_info(md5),
    try apply(Mod, Fun, Args) of
        Value ->
            case keeps(Mod, Fun, Value) of
                true ->
                    Value;
                false ->
                    case uptimerl_law_mgr:law_failed(Mod, Md5, broken(Fun, Args, Value)) of
                        returned -> apply(Mod, Fun, Args);
                        kept -> Value
                    end
            end
    catch
        Class:Reason:Stack ->
            case uptimerl_law_mgr:law_failed(Mod, Md5, crashed(Fun, Args)) of
                returned -> apply(Mod, Fun, Args);
                kept -> erlang:raise(Class, Reason, Stack)
            end
    end.

%% Runs the candidate under another name in a process with little time and
%% memory. The law in force is not touched.
-spec check(module(), binary()) -> ok | {error, binary()}.
check(Mod, Bin) ->
    try_out(Mod, Bin, fun() -> try_promises(Mod) end).

%% The same few moments under the law in force and under the candidate.
-spec preview(module(), binary()) -> {ok, [binary()]} | {error, binary()}.
preview(Mod, Bin) ->
    try_out(Mod, Bin, fun() ->
        Answers = [{Label, Say(ask(Mod, Q)), Say(ask(?CANDIDATE, Q))} || {Label, Say, Q} <- moments(Mod)],
        case [iolist_to_binary([L, ": ", Now, " now, ", Then, " after."]) || {L, Now, Then} <- Answers, Now =/= Then] of
            [] -> {ok, [<<"Nothing differs in the examples tried.">>]};
            Lines -> {ok, Lines}
        end
    end).

try_out(Mod, Bin, Fun) ->
    case candidate(Mod, Bin) of
        {ok, CandidateBin} ->
            %% Nothing outlives a check, so these always find the name free.
            _ = code:delete(?CANDIDATE),
            true = code:soft_purge(?CANDIDATE),
            {module, ?CANDIDATE} = code:load_binary(?CANDIDATE, "uptimerl_law_candidate.beam", CandidateBin),
            Result = in_a_box(Fun),
            _ = code:delete(?CANDIDATE),
            _ = code:soft_purge(?CANDIDATE),
            Result;
        {error, _} = Err ->
            Err
    end.

%% The same code under the candidate's name, calls to itself included.
candidate(Mod, Bin) ->
    case beam_lib:chunks(Bin, [abstract_code]) of
        {ok, {Mod, [{abstract_code, {raw_abstract_v1, Forms}}]}} ->
            case compile:forms([rename(Mod, F) || F <- Forms], [return_errors]) of
                {ok, ?CANDIDATE, New} -> {ok, New};
                _ -> {error, <<"it could not be prepared for checking">>}
            end;
        {ok, {Mod, _}} ->
            {error, <<"it was compiled without debug_info, so it cannot be checked first">>};
        _ ->
            {error, <<"the file is not a module of that name">>}
    end.

rename(Mod, Mod) -> ?CANDIDATE;
rename(Mod, T) when is_tuple(T) -> list_to_tuple(rename(Mod, tuple_to_list(T)));
rename(Mod, [H | T]) -> [rename(Mod, H) | rename(Mod, T)];
rename(_Mod, T) -> T.

in_a_box(Fun) ->
    Me = self(),
    Answer = make_ref(),
    {Pid, Ref} = spawn_opt(
        fun() -> Me ! {Answer, Fun()} end,
        [monitor, {max_heap_size, #{size => ?CHECK_WORDS, kill => true, error_logger => false}}]
    ),
    Late =
        receive {'DOWN', Ref, process, Pid, _} -> false
        after ?CHECK_MS ->
            exit(Pid, kill),
            receive {'DOWN', Ref, process, Pid, _} -> true end
        end,
    receive
        {Answer, Result} -> Result
    after 0 ->
        case Late of
            true -> {error, <<"it did not answer in time">>};
            false -> {error, <<"it stopped the check">>}
        end
    end.

try_promises(Mod) ->
    first_broken(Mod, [{Fun, Args} || {Fun, ArgLists} <- questions(Mod), Args <- ArgLists]).

first_broken(_Mod, []) ->
    ok;
first_broken(Mod, [{Fun, Args} | Rest]) ->
    try apply(?CANDIDATE, Fun, Args) of
        Value ->
            case keeps(Mod, Fun, Value) of
                true -> first_broken(Mod, Rest);
                false -> {error, broken(Fun, Args, Value)}
            end
    catch
        error:undef ->
            case erlang:function_exported(?CANDIDATE, Fun, length(Args)) of
                false -> {error, text("~s/~b is missing", [Fun, length(Args)])};
                true -> {error, crashed(Fun, Args)}
            end;
        _:_ ->
            {error, crashed(Fun, Args)}
    end.

%% Arguments can hold what a player said, so only numbers are repeated.
crashed(Fun, Args) ->
    text("~s crashed", [shown(Fun, Args)]).

broken(Fun, Args, Value) ->
    text("~s answered ~s", [shown(Fun, Args), kind(Value)]).

shown(Fun, Args) ->
    case lists:all(fun is_integer/1, Args) of
        true -> io_lib:format("~s(~s)", [Fun, lists:join(", ", [integer_to_list(A) || A <- Args])]);
        false -> atom_to_list(Fun)
    end.

kind(V) when is_number(V) -> io_lib:format("~0p", [V]);
kind({_, N}) when is_number(N) -> io_lib:format("~0p", [N]);
kind(_) -> "something of the wrong kind".

text(Format, Args) ->
    Bin = iolist_to_binary(io_lib:format(Format, Args)),
    binary:part(Bin, 0, min(byte_size(Bin), 160)).

%% --- Worked examples for each law ---

moments(law_gravity) ->
    [{"Stones you can carry", fun num/1, {max_carry, []}},
     {"Harm from a wrench dropped off the tower", fun num/1, {fall_damage, [12, 5]}}];
moments(law_weather) ->
    [{"Outside", fun quoted/1, {ambient_line, []}}];
moments(law_combat) ->
    [{"Damage from a fair hit", fun({_, D}) -> num(D) end, {resolve_strike, [8, 2, 10, 1]}},
     {"Chance to run away", fun(F) -> [num(F), " in 100"] end, {flee_chance, [1]}}];
moments(law_economy) ->
    [{"Price of a thing worth 20 copper", fun num/1, {buy_price, [20]}},
     {"What you get for selling it", fun num/1, {sell_price, [20]}}];
moments(law_speech) ->
    [{"A word spoken", fun(L) -> L end, {format_speech, [<<"Ada">>, <<"hello">>, []]}},
     {"Shouts reach", fun(true) -> "the next room"; (false) -> "this room only" end, {shout_reaches_adjacent, []}}];
moments(law_time) ->
    [{"The first four hours", fun(L) -> L end, {fun hours/1, []}},
     {"Lantern oil burned an hour", fun num/1, {lantern_burn, []}}];
moments(_) ->
    [].

ask(In, {Fun, []}) when is_function(Fun) -> Fun(In);
ask(In, {Fun, Args}) -> apply(In, Fun, Args).

hours(In) -> lists:join(" then ", [atom_to_list(In:phase(T)) || T <- [0, 1, 2, 3]]).

num(N) -> io_lib:format("~0p", [N]).

quoted(L) -> [$", L, $"].

%% --- The promises ---

questions(Mod) ->
    [{F, [[]]} || F <- [vsn, profile, describe, announcement]] ++ asks(Mod).

asks(law_gravity) ->
    Weights = [0, 1, 2, 5, 24, 100],
    [
        {multiplier, [[]]},
        {max_carry, [[]]},
        {apparent_weight, [[W] || W <- Weights]},
        {fall_damage, [[H, W] || H <- [0, 1, 12, 100], W <- Weights]}
    ];
asks(law_weather) ->
    [{F, [[]]} || F <- [condition, visibility_penalty, ambient_line]];
asks(law_combat) ->
    [
        {resolve_strike, [[A, D, R, T] || A <- [0, 1, 8, 40], D <- [0, 1, 10, 60], R <- lists:seq(0, 20), T <- [1, 2, 50]]},
        {flee_chance, [[N] || N <- [1, 2, 50]]},
        {dragon_breath_damage, [[A] || A <- [0, 1, 10, 60]]}
    ];
asks(law_economy) ->
    Prices = [[P] || P <- [0, 1, 2, 5, 25, 1000]],
    [{buy_price, Prices}, {sell_price, Prices}];
asks(law_speech) ->
    [
        {shout_reaches_adjacent, [[]]},
        {format_speech, [[<<"Ada">>, Text, Tags] || Text <- [<<>>, <<"hello">>, binary:copy(<<"x">>, 400)], Tags <- [[], [echo], [outdoor]]]}
    ];
asks(law_time) ->
    [{lantern_burn, [[]]}, {phase, [[T] || T <- lists:seq(0, 8) ++ [1000003]]}];
asks(_) ->
    [].

keeps(_, vsn, V) -> whole(V, 1, infinity);
keeps(_, profile, V) -> is_atom(V);
keeps(_, F, V) when F =:= describe; F =:= announcement; F =:= ambient_line -> line(V);
keeps(law_gravity, multiplier, V) -> is_number(V) andalso V >= 0 andalso V =< 100;
keeps(law_gravity, max_carry, V) -> whole(V, 1, 10000);
keeps(law_gravity, _, V) -> whole(V, 0, 1000000);
keeps(law_weather, condition, V) -> is_atom(V);
keeps(law_weather, visibility_penalty, V) -> whole(V, 0, 100);
keeps(law_combat, resolve_strike, {miss, 0}) -> true;
keeps(law_combat, resolve_strike, {How, V}) when How =:= hit; How =:= crit -> whole(V, 0, 10000);
keeps(law_combat, resolve_strike, _) -> false;
keeps(law_combat, flee_chance, V) -> whole(V, 0, 100);
keeps(law_combat, dragon_breath_damage, V) -> whole(V, 0, 10000);
keeps(law_economy, _, V) -> whole(V, 1, 1000000);
keeps(law_speech, shout_reaches_adjacent, V) -> is_boolean(V);
keeps(law_speech, format_speech, V) -> is_binary(V) andalso V =/= <<>> andalso byte_size(V) =< 8192;
keeps(law_time, lantern_burn, V) -> whole(V, 0, 1000);
keeps(law_time, phase, V) -> lists:member(V, [dawn, day, dusk, night]);
keeps(_, _, _) -> true.

%% An atom sorts above every number, so infinity is no limit.
whole(V, Min, Max) -> is_integer(V) andalso V >= Min andalso V =< Max.

%% One printable line. Escape codes would let a law redraw players' screens.
line(V) ->
    is_binary(V) andalso V =/= <<>> andalso byte_size(V) =< 500 andalso
        lists:all(fun(C) -> C >= 32 andalso C =< 126 end, binary_to_list(V)).
