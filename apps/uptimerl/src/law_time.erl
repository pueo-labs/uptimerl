-module(law_time).

-export([
    vsn/0,
    profile/0,
    describe/0,
    phase/1,
    lantern_burn/0,
    announcement/0
]).

-spec vsn() -> pos_integer().
vsn() -> 1.

-spec profile() -> atom().
profile() -> standard.

-spec describe() -> binary().
describe() ->
    <<"Steady four-phase clock (dawn, day, dusk, night); lit lanterns burn 1 drop of oil per tick.">>.

-spec phase(non_neg_integer()) -> atom().
phase(Tick) ->
    case Tick rem 4 of
        0 -> dawn;
        1 -> day;
        2 -> dusk;
        3 -> night
    end.

-spec lantern_burn() -> non_neg_integer().
lantern_burn() -> 1.

-spec announcement() -> binary().
announcement() ->
    <<"The Switchyard pendulum ticks evenly. Time is now version 1 (standard).">>.
