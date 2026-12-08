-module(law_weather).

-export([
    vsn/0,
    profile/0,
    describe/0,
    condition/0,
    visibility_penalty/0,
    ambient_line/0,
    announcement/0
]).

-spec vsn() -> pos_integer().
vsn() -> 1.

-spec profile() -> atom().
profile() -> clear.

-spec describe() -> binary().
describe() ->
    <<"Clear phosphor skies above the Switchyard. Calm air and crisp visibility.">>.

-spec condition() -> atom().
condition() -> clear.

-spec visibility_penalty() -> non_neg_integer().
visibility_penalty() -> 0.

-spec ambient_line() -> binary().
ambient_line() ->
    <<"A cool, clear breeze hums softly through the copper relay wires overhead.">>.

-spec announcement() -> binary().
announcement() ->
    <<"The sky clears to a steady glow. Weather is now version 1 (clear).">>.
