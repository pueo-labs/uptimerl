-module(law_economy).

-export([
    vsn/0,
    profile/0,
    describe/0,
    buy_price/1,
    sell_price/1,
    announcement/0
]).

-spec vsn() -> pos_integer().
vsn() -> 1.

-spec profile() -> atom().
profile() -> steady.

-spec describe() -> binary().
describe() ->
    <<"Steady Switchyard trade: list prices at 1.0x, merchants buy back at 50%.">>.

-spec buy_price(non_neg_integer()) -> pos_integer().
buy_price(BasePrice) ->
    max(1, round(BasePrice * 1.0)).

-spec sell_price(non_neg_integer()) -> pos_integer().
sell_price(BasePrice) ->
    max(1, round(BasePrice * 0.5)).

-spec announcement() -> binary().
announcement() ->
    <<"Ledgers click into equilibrium. Economy is now version 1 (steady).">>.
