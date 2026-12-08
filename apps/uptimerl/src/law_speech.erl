-module(law_speech).

-export([
    vsn/0,
    profile/0,
    describe/0,
    format_speech/3,
    shout_reaches_adjacent/0,
    announcement/0
]).

-spec vsn() -> pos_integer().
vsn() -> 1.

-spec profile() -> atom().
profile() -> clear.

-spec describe() -> binary().
describe() ->
    <<"Clear acoustics across rooms; cavern echoes ring in sunken stone chambers; shouts carry to adjacent rooms.">>.

-spec format_speech(binary(), binary(), [atom()]) -> binary().
format_speech(Speaker, Text, Tags) ->
    case lists:member(echo, Tags) of
        true ->
            <<Speaker/binary, " says: \"", Text/binary, "\" (... ", Text/binary, " ...)">>;
        false ->
            <<Speaker/binary, " says: \"", Text/binary, "\"">>
    end.

-spec shout_reaches_adjacent() -> boolean().
shout_reaches_adjacent() -> true.

-spec announcement() -> binary().
announcement() ->
    <<"Voices carry cleanly through the halls. Speech is now version 1 (clear).">>.
