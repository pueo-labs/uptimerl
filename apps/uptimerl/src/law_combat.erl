-module(law_combat).

-export([
    vsn/0,
    profile/0,
    describe/0,
    resolve_strike/4,
    flee_chance/1,
    dragon_breath_damage/1,
    announcement/0
]).

-spec vsn() -> pos_integer().
vsn() -> 1.

-spec profile() -> atom().
profile() -> classic.

-spec describe() -> binary().
describe() ->
    <<"Balanced sparring rules: reliable hits, 15% critical chance, steady armor mitigation.">>.

-spec resolve_strike(non_neg_integer(), non_neg_integer(), non_neg_integer(), non_neg_integer()) ->
    {hit | crit | miss, non_neg_integer()}.
resolve_strike(AttackPower, Armor, Roll, _Turn) ->
    case Roll rem 20 of
        0 -> {miss, 0};
        R when R >= 17 ->
            Dmg = max(2, round((AttackPower * 1.5) - (Armor * 0.5))),
            {crit, Dmg};
        _ ->
            Dmg = max(1, AttackPower - (Armor div 2)),
            {hit, Dmg}
    end.

-spec flee_chance(non_neg_integer()) -> pos_integer().
flee_chance(_Incarnation) -> 75.

-spec dragon_breath_damage(non_neg_integer()) -> pos_integer().
dragon_breath_damage(Armor) ->
    max(3, 10 - (Armor div 2)).

-spec announcement() -> binary().
announcement() ->
    <<"Steel rings true and steady. Combat is now version 1 (classic).">>.
