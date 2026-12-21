-module(uptimerl_trian).

%% Trian answers "what would change?" for one ordinary move without changing
%% anything. Both rules are pure functions of the same frozen facts. today/1 is
%% the rule the world really applies, not a copy of it. proposed/1 is an idea
%% that is never applied: a steep climb halves what you can carry.

-export([today/1, proposed/1, compare/1, examples/1]).
-export_type([facts/0, outcome/0, comparison/0]).

-type facts() :: #{
    direction := atom(),
    steep := boolean(),
    load := non_neg_integer(),
    limit := pos_integer()
}.
-type outcome() :: {allowed | refused, Limit :: pos_integer()}.
-type comparison() ::
    {same, outcome()} | {differs, Today :: outcome(), Proposed :: outcome(), Reason :: binary()}.

-spec today(facts()) -> outcome().
today(#{load := Load, limit := Limit}) ->
    decide(Load, Limit).

-spec proposed(facts()) -> outcome().
proposed(#{direction := up, steep := true, load := Load, limit := Limit}) ->
    decide(Load, max(1, Limit div 2));
proposed(Facts) ->
    today(Facts).

-spec compare(facts()) -> comparison().
compare(Facts) ->
    case {today(Facts), proposed(Facts)} of
        {{Same, _} = Today, {Same, _}} ->
            {same, Today};
        {Today, {_, Limit} = Proposed} ->
            Reason = io_lib:format(
                "the climb is steep, so the limit would be ~p stones instead of ~p",
                [Limit, maps:get(limit, Facts)]
            ),
            {differs, Today, Proposed, iolist_to_binary(Reason)}
    end.

%% One move that differs and one that does not, with the same pack. The pack is
%% just over half the current limit, so the pair holds under any gravity.
-spec examples(pos_integer()) -> [{binary(), facts()}].
examples(Limit) ->
    Pack = #{load => Limit div 2 + 1, limit => Limit},
    [
        {<<"up the steep stair to the Relay Tower">>, Pack#{direction => up, steep => true}},
        {<<"west along level ground to the tavern">>, Pack#{direction => west, steep => false}}
    ].

decide(Load, Limit) when Load > Limit -> {refused, Limit};
decide(_, Limit) -> {allowed, Limit}.
