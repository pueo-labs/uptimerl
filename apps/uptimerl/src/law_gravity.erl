-module(law_gravity).

-export([
    vsn/0,
    profile/0,
    describe/0,
    multiplier/0,
    fall_damage/2,
    apparent_weight/1,
    max_carry/0,
    announcement/0
]).

-spec vsn() -> pos_integer().
vsn() -> 1.

-spec profile() -> atom().
profile() -> normal.

-spec describe() -> binary().
describe() ->
    <<"Standard earthbound pull (1.0x). Dropped items suffer normal impact; carry limit is 24 stones.">>.

-spec multiplier() -> float().
multiplier() -> 1.0.

-spec fall_damage(non_neg_integer(), non_neg_integer()) -> non_neg_integer().
fall_damage(Height, Mass) ->
    max(1, round(Height * Mass * 1.0)).

-spec apparent_weight(non_neg_integer()) -> non_neg_integer().
apparent_weight(Mass) ->
    max(1, round(Mass * 1.0)).

-spec max_carry() -> pos_integer().
max_carry() -> 24.

-spec announcement() -> binary().
announcement() ->
    <<"The ground settles into familiar weight. Gravity is now version 1 (normal).">>.
