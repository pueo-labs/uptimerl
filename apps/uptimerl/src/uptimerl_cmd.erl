-module(uptimerl_cmd).

-include("uptimerl.hrl").

-export([
    split_chain/1,
    parse/2,
    suggest/1,
    known_verbs/0,
    levenshtein/2
]).

-export_type([command/0]).

-type command() ::
    empty
    | {look, binary()}
    | {move, north | south | east | west | up | down}
    | {map, region | world}
    | where
    | exits
    | weather
    | {say, binary()}
    | {emote, binary()}
    | {shout, binary()}
    | {tell, binary(), binary()}
    | {reply, binary()}
    | {follow, binary()}
    | unfollow
    | who
    | {mute, binary()}
    | {unmute, binary()}
    | {report, binary(), binary()}
    | {invite, binary()}
    | invites
    | {revoke, binary()}
    | {kick, binary()}
    | reports
    | uptime
    | chronicle
    | hall
    | laws
    | trian
    | {propose, binary(), binary()}
    | {vote, binary()}
    | withdraw
    | {leave, binary()}
    | {erase, binary()}
    | {unpost, binary()}
    | {inspect, binary()}
    | {attune, binary(), binary()}
    | loom
    | beam
    | inventory
    | status
    | quests
    | deeds
    | hint
    | {get, binary()}
    | {drop, binary(), ground | parapet}
    | {examine, binary()}
    | {compare, binary()}
    | {equip, binary()}
    | {unequip, binary()}
    | {use, binary()}
    | {light, binary()}
    | {extinguish, binary()}
    | {weigh, binary()}
    | recipes
    | {craft, binary()}
    | {turn, binary()}
    | {talk, binary()}
    | {ask, binary(), binary()}
    | {give, binary(), binary()}
    | list_shop
    | {buy, binary()}
    | {sell, binary()}
    | {attack, binary()}
    | {feint, binary()}
    | brace
    | flee
    | {poke, binary()}
    | {ring, binary()}
    | rest
    | board
    | {post, binary(), binary()}
    | library
    | {read, binary()}
    | {note_add, binary()}
    | note_clear
    | {journal, status | keep | forget | help}
    | notes
    | {theme, binary()}
    | {mode, binary()}
    | {hud, binary()}
    | {brief, binary()}
    | {alias_list}
    | {alias_set, binary(), binary()}
    | {unalias, binary()}
    | history
    | {review, binary()}
    | repeat_last
    | {help, binary()}
    | quit
    | {unknown, binary(), [binary()]}.

-spec split_chain(binary()) -> [binary()].
split_chain(Line) ->
    lists:sublist(chain(string:trim(Line)), ?MAX_CHAIN_CMDS).

%% People use semicolons in sentences, so words for others run to the end of
%% the line: "look; say mind the gap; it bites" is two commands.
chain(<<>>) ->
    [];
chain(Line) ->
    case is_speech(Line) orelse binary:split(Line, <<";">>) of
        true -> [Line];
        [Last] -> [Last];
        [First, Rest] -> [F || F <- [string:trim(First)], F =/= <<>>] ++ chain(string:trim(Rest))
    end.

is_speech(<<C, _/binary>>) when C =:= $'; C =:= $: ->
    true;
is_speech(Line) ->
    {Verb, Words} = split_first_word(Line),
    Words =/= <<>> andalso lists:member(plain_verb(Verb), [
        <<"say">>, <<"hello">>, <<"hi">>, <<"emote">>, <<"me">>, <<"shout">>, <<"yell">>, <<"tell">>, <<"t">>,
        <<"whisper">>, <<"reply">>, <<"r">>, <<"post">>, <<"leave">>, <<"report">>
    ]).

%% "Say, who is here?" and "look." are what they seem.
plain_verb(Verb) ->
    Low = string:lowercase(Verb),
    case string:trim(Low, trailing, ",.:!") of
        <<>> -> Low;
        Plain -> Plain
    end.

-spec parse(binary(), #{binary() => binary()}) -> command().
parse(RawLine, Aliases) ->
    Trimmed = string:trim(RawLine),
    case Trimmed of
        <<>> ->
            empty;
        <<"!!">> ->
            repeat_last;
        <<"'", Rest/binary>> ->
            {say, string:trim(Rest)};
        <<":", Rest/binary>> ->
            {emote, string:trim(Rest)};
        <<"?", Rest/binary>> ->
            {help, string:trim(Rest)};
        _ ->
            {Verb0, Arg0} = split_first_word(Trimmed),
            VerbLow = string:lowercase(Verb0),
            case maps:find(VerbLow, Aliases) of
                {ok, Expansion} ->
                    Expanded =
                        case Arg0 of
                            <<>> -> Expansion;
                            _ -> <<Expansion/binary, " ", Arg0/binary>>
                        end,
                    parse_direct(Expanded);
                error ->
                    parse_direct(Trimmed)
            end
    end.

parse_direct(Trimmed) ->
    {Verb0, Arg} = split_first_word(Trimmed),
    dispatch(plain_verb(Verb0), Arg).

dispatch(<<"n">>, <<>>) -> {move, north};
dispatch(<<"north">>, <<>>) -> {move, north};
dispatch(<<"s">>, <<>>) -> {move, south};
dispatch(<<"south">>, <<>>) -> {move, south};
dispatch(<<"e">>, <<>>) -> {move, east};
dispatch(<<"east">>, <<>>) -> {move, east};
dispatch(<<"w">>, <<>>) -> {move, west};
dispatch(<<"west">>, <<>>) -> {move, west};
dispatch(<<"u">>, <<>>) -> {move, up};
dispatch(<<"up">>, <<>>) -> {move, up};
dispatch(<<"d">>, <<>>) -> {move, down};
dispatch(<<"down">>, <<>>) -> {move, down};
dispatch(<<"go">>, Dir) ->
    case string:lowercase(Dir) of
        <<"n">> -> {move, north};
        <<"north">> -> {move, north};
        <<"s">> -> {move, south};
        <<"south">> -> {move, south};
        <<"e">> -> {move, east};
        <<"east">> -> {move, east};
        <<"w">> -> {move, west};
        <<"west">> -> {move, west};
        <<"u">> -> {move, up};
        <<"up">> -> {move, up};
        <<"d">> -> {move, down};
        <<"down">> -> {move, down};
        _ -> {unknown, <<"go ", Dir/binary>>, suggest(Dir)}
    end;
dispatch(<<"l">>, Arg) -> {look, thing(Arg)};
dispatch(<<"look">>, <<"at">>) -> {look, <<>>};
dispatch(<<"look">>, Arg) -> {look, thing(Arg)};
dispatch(<<"map">>, Arg) ->
    case string:lowercase(Arg) of
        <<"world">> -> {map, world};
        <<"atlas">> -> {map, world};
        _ -> {map, region}
    end;
dispatch(<<"atlas">>, _) -> {map, world};
dispatch(<<"where">>, _) -> where;
dispatch(<<"exits">>, _) -> exits;
dispatch(<<"weather">>, _) -> weather;
dispatch(<<"time">>, _) -> weather;
dispatch(<<"commands">>, Arg) -> {help, string:lowercase(Arg)};
dispatch(<<"say">>, Arg) -> {say, Arg};
dispatch(Hello, Arg) when Hello =:= <<"hello">>; Hello =:= <<"hi">> ->
    {say, string:trim(<<Hello/binary, " ", Arg/binary>>)};
dispatch(<<"emote">>, Arg) -> {emote, Arg};
dispatch(<<"me">>, Arg) -> {emote, Arg};
dispatch(<<"shout">>, Arg) -> {shout, Arg};
dispatch(<<"yell">>, Arg) -> {shout, Arg};
dispatch(<<"t">>, Arg) -> parse_tell(Arg);
dispatch(<<"tell">>, Arg) -> parse_tell(Arg);
dispatch(<<"whisper">>, Arg) -> parse_tell(Arg);
dispatch(<<"r">>, Arg) -> {reply, Arg};
dispatch(<<"reply">>, Arg) -> {reply, Arg};
dispatch(<<"follow">>, Arg) -> {follow, Arg};
dispatch(<<"unfollow">>, _) -> unfollow;
dispatch(<<"who">>, _) -> who;
dispatch(<<"mute">>, Arg) -> {mute, Arg};
dispatch(<<"unmute">>, Arg) -> {unmute, Arg};
dispatch(<<"report">>, Arg) ->
    {About, Reason} = split_first_word(Arg),
    {report, About, Reason};
dispatch(<<"invite">>, Arg) -> {invite, Arg};
dispatch(<<"invites">>, _) -> invites;
dispatch(<<"revoke">>, Arg) -> {revoke, Arg};
dispatch(<<"kick">>, Arg) -> {kick, Arg};
dispatch(<<"reports">>, _) -> reports;
dispatch(<<"uptime">>, _) -> uptime;
dispatch(<<"chronicle">>, _) -> chronicle;
dispatch(<<"hall">>, _) -> hall;
dispatch(<<"laws">>, _) -> laws;
dispatch(<<"trian">>, _) -> trian;
dispatch(<<"inspect">>, Arg) -> {inspect, Arg};
dispatch(<<"attune">>, Arg) -> parse_attune(Arg);
dispatch(<<"propose">>, Arg) ->
    {attune, Law, Preset} = parse_attune(Arg),
    {propose, Law, Preset};
dispatch(<<"vote">>, Arg) -> {vote, string:lowercase(Arg)};
dispatch(<<"withdraw">>, _) -> withdraw;
dispatch(<<"leave">>, Arg) -> {leave, unquoted(Arg)};
dispatch(<<"erase">>, Arg) -> {erase, Arg};
dispatch(<<"loom">>, _) -> loom;
dispatch(<<"sense">>, _) -> loom;
dispatch(<<"beam">>, _) -> beam;
dispatch(<<"vm">>, _) -> beam;
dispatch(<<"i">>, _) -> inventory;
dispatch(<<"inv">>, _) -> inventory;
dispatch(<<"inventory">>, _) -> inventory;
dispatch(<<"status">>, _) -> status;
dispatch(<<"stat">>, _) -> status;
dispatch(<<"score">>, _) -> status;
dispatch(<<"quests">>, _) -> quests;
dispatch(<<"quest">>, _) -> quests;
dispatch(<<"deeds">>, _) -> deeds;
dispatch(<<"achievements">>, _) -> deeds;
dispatch(<<"hint">>, _) -> hint;
dispatch(<<"guide">>, _) -> hint;
dispatch(<<"g">>, Arg) -> {get, thing(Arg)};
dispatch(<<"get">>, Arg) -> {get, thing(Arg)};
dispatch(<<"take">>, Arg) -> {get, thing(Arg)};
dispatch(<<"pick">>, Arg0) ->
    case split_first_word(Arg0) of
        {<<"up">>, Arg} when Arg =/= <<>> -> {get, thing(Arg)};
        _ -> {unknown, <<"pick">>, [<<"get">>]}
    end;
dispatch(<<"drop">>, Arg) -> parse_drop(Arg);
dispatch(<<"ex">>, Arg) -> {examine, thing(Arg)};
dispatch(<<"exam">>, Arg) -> {examine, thing(Arg)};
dispatch(<<"examine">>, Arg) -> {examine, thing(Arg)};
dispatch(<<"compare">>, Arg) -> {compare, Arg};
dispatch(<<"cmp">>, Arg) -> {compare, Arg};
dispatch(<<"eq">>, Arg) -> {equip, thing(Arg)};
dispatch(<<"equip">>, Arg) -> {equip, thing(Arg)};
dispatch(<<"wear">>, Arg) -> {equip, thing(Arg)};
dispatch(<<"wield">>, Arg) -> {equip, thing(Arg)};
dispatch(<<"unequip">>, Arg) -> {unequip, Arg};
dispatch(<<"remove">>, Arg) -> {unequip, Arg};
dispatch(<<"use">>, Arg) -> {use, thing(Arg)};
dispatch(<<"drink">>, Arg) -> {use, thing(Arg)};
dispatch(<<"eat">>, Arg) -> {use, thing(Arg)};
dispatch(<<"refill">>, Arg) -> {use, Arg};
dispatch(<<"light">>, Arg) -> {light, thing(Arg)};
dispatch(<<"extinguish">>, Arg) -> {extinguish, Arg};
dispatch(<<"douse">>, Arg) -> {extinguish, Arg};
dispatch(<<"weigh">>, Arg) -> {weigh, Arg};
dispatch(<<"recipes">>, _) -> recipes;
dispatch(<<"craft">>, Arg) -> {craft, Arg};
dispatch(<<"forge">>, Arg) -> {craft, Arg};
dispatch(<<"turn">>, Arg) -> {turn, thing(Arg)};
dispatch(Talk, Arg) when Talk =:= <<"talk">>; Talk =:= <<"speak">> ->
    %% "talk to wren about loom" and "talk wren: what is purge" are questions.
    case re:split(Arg, "\\s+about\\s+|:\\s*", [{return, binary}, {parts, 2}]) of
        [Who, What] when Who =/= <<>>, What =/= <<>> -> {ask, thing(Who), What};
        _ -> {talk, thing(Arg)}
    end;
dispatch(<<"ask">>, Arg) -> parse_ask(Arg);
dispatch(<<"give">>, Arg) -> parse_give(Arg);
dispatch(<<"list">>, _) -> list_shop;
dispatch(<<"shop">>, _) -> list_shop;
dispatch(<<"buy">>, Arg) -> {buy, thing(Arg)};
dispatch(<<"sell">>, Arg) -> {sell, thing(Arg)};
dispatch(<<"attack">>, Arg) -> {attack, thing(Arg)};
dispatch(<<"strike">>, Arg) -> {attack, thing(Arg)};
dispatch(<<"hit">>, Arg) -> {attack, thing(Arg)};
dispatch(<<"kill">>, Arg) -> {attack, thing(Arg)};
dispatch(<<"feint">>, Arg) -> {feint, thing(Arg)};
dispatch(<<"brace">>, _) -> brace;
dispatch(<<"defend">>, _) -> brace;
dispatch(<<"flee">>, _) -> flee;
dispatch(<<"run">>, _) -> flee;
dispatch(<<"poke">>, Arg) -> {poke, thing(Arg)};
dispatch(<<"ring">>, Arg) -> {ring, thing(Arg)};
dispatch(<<"rest">>, _) -> rest;
dispatch(<<"board">>, _) -> board;
dispatch(<<"post">>, Arg) -> parse_post(Arg);
dispatch(<<"unpost">>, Arg) -> {unpost, Arg};
dispatch(<<"library">>, _) -> library;
dispatch(<<"books">>, _) -> library;
dispatch(<<"read">>, Arg) -> {read, Arg};
dispatch(<<"notes">>, _) -> notes;
dispatch(<<"note">>, <<>>) -> notes;
dispatch(<<"note">>, Arg) ->
    case string:lowercase(string:trim(Arg)) of
        <<"clear">> -> note_clear;
        _ -> {note_add, string:trim(Arg)}
    end;
dispatch(<<"journal">>, Arg) ->
    case string:lowercase(Arg) of
        <<>> -> {journal, status};
        <<"keep">> -> {journal, keep};
        <<"forget">> -> {journal, forget};
        _ -> {journal, help}
    end;
dispatch(<<"theme">>, Arg) -> {theme, string:lowercase(Arg)};
dispatch(<<"mode">>, Arg) -> {mode, string:lowercase(Arg)};
dispatch(<<"hud">>, Arg) -> {hud, string:lowercase(Arg)};
dispatch(<<"brief">>, Arg) -> {brief, string:lowercase(Arg)};
dispatch(<<"alias">>, <<>>) -> {alias_list};
dispatch(<<"alias">>, Arg) ->
    {Name, Exp} = split_first_word(Arg),
    case Exp of
        <<>> -> {alias_list};
        _ -> {alias_set, string:lowercase(Name), Exp}
    end;
dispatch(<<"unalias">>, Arg) -> {unalias, string:lowercase(Arg)};
dispatch(<<"history">>, _) -> history;
dispatch(<<"review">>, Arg) -> {review, string:lowercase(string:trim(Arg))};
dispatch(<<"help">>, Arg) -> {help, string:lowercase(Arg)};
dispatch(<<"q">>, _) -> quit;
dispatch(<<"quit">>, _) -> quit;
dispatch(<<"exit">>, _) -> quit;
dispatch(<<"bye">>, _) -> quit;
dispatch(Verb, _Arg) ->
    {unknown, Verb, suggest(Verb)}.

parse_drop(Arg) ->
    Tokens = [T || T <- binary:split(Arg, <<" ">>, [global]), T =/= <<>>],
    case lists:reverse(Tokens) of
        [<<"parapet">> | RestRev] when RestRev =/= [] ->
            Item = join_spaces(lists:reverse(RestRev)),
            {drop, Item, parapet};
        _ ->
            {drop, Arg, ground}
    end.

parse_give(Arg) ->
    Tokens = [T || T <- binary:split(Arg, <<" ">>, [global]), T =/= <<>>],
    case lists:reverse(Tokens) of
        [Target | ItemRev] when ItemRev =/= [] ->
            Cleaned =
                case ItemRev of
                    [<<"to">> | Rest] when Rest =/= [] -> lists:reverse(Rest);
                    _ -> lists:reverse(ItemRev)
                end,
            {give, join_spaces(Cleaned), Target};
        _ ->
            {give, Arg, <<>>}
    end.

parse_post(Arg) ->
    case binary:split(Arg, <<"|">>) of
        [Title, Body] ->
            {post, string:trim(Title), string:trim(Body)};
        [Only] ->
            {post, string:trim(Only), <<>>}
    end.

parse_tell(Arg) ->
    {Target, Msg} = split_first_word(Arg),
    {tell, Target, Msg}.

%% People put quotes around words they mean to be read.
unquoted(<<$", Rest/binary>>) -> string:trim(Rest, trailing, "\"");
unquoted(Text) -> Text.

parse_attune(Arg) ->
    {Law, Preset} = split_first_word(Arg),
    {attune, string:lowercase(Law), string:lowercase(Preset)}.

parse_ask(Arg0) ->
    Arg = thing(Arg0),
    {Target, Topic} =
        case binary:split(Arg, <<" about ">>) of
            [Who, What] -> {string:trim(Who), <<"about ", (string:trim(What))/binary>>};
            [_] -> split_first_word(Arg)
        end,
    case Topic of
        <<>> -> {talk, Target};
        _ -> {ask, Target, Topic}
    end.

%% People type "look at the monolith" and "talk to vex". Drop the small words
%% in front, but never the last word.
thing(Arg) ->
    {First, Rest} = split_first_word(Arg),
    Small = [<<"at">>, <<"to">>, <<"with">>, <<"the">>, <<"a">>, <<"an">>],
    case Rest =/= <<>> andalso lists:member(string:lowercase(First), Small) of
        true -> thing(Rest);
        false -> Arg
    end.

join_spaces(List) ->
    iolist_to_binary(lists:join(<<" ">>, List)).

split_first_word(Bin) ->
    case binary:split(Bin, <<" ">>) of
        [W] -> {W, <<>>};
        [W, Rest] -> {W, string:trim(Rest)}
    end.

-spec known_verbs() -> [binary()].
known_verbs() ->
    [
        <<"look">>, <<"north">>, <<"south">>, <<"east">>, <<"west">>, <<"up">>, <<"down">>,
        <<"map">>, <<"atlas">>, <<"where">>, <<"exits">>, <<"weather">>, <<"time">>,
        <<"say">>, <<"emote">>, <<"shout">>, <<"tell">>, <<"reply">>, <<"follow">>, <<"unfollow">>, <<"who">>,
        <<"mute">>, <<"unmute">>, <<"report">>, <<"invite">>, <<"invites">>, <<"revoke">>, <<"kick">>, <<"unpost">>, <<"reports">>,
        <<"uptime">>, <<"chronicle">>, <<"hall">>, <<"laws">>, <<"trian">>, <<"inspect">>, <<"attune">>, <<"propose">>, <<"vote">>, <<"withdraw">>, <<"leave">>, <<"erase">>, <<"loom">>, <<"beam">>,
        <<"inventory">>, <<"status">>, <<"quests">>, <<"deeds">>, <<"hint">>, <<"get">>, <<"drop">>,
        <<"examine">>, <<"compare">>, <<"equip">>, <<"unequip">>, <<"use">>, <<"light">>,
        <<"extinguish">>, <<"weigh">>, <<"recipes">>, <<"craft">>, <<"turn">>, <<"talk">>, <<"ask">>, <<"give">>, <<"list">>,
        <<"buy">>, <<"sell">>, <<"attack">>, <<"feint">>, <<"brace">>, <<"flee">>, <<"poke">>, <<"ring">>,
        <<"rest">>, <<"board">>, <<"post">>, <<"library">>, <<"read">>, <<"note">>, <<"notes">>, <<"journal">>,
        <<"theme">>, <<"mode">>, <<"hud">>, <<"brief">>,
        <<"alias">>, <<"unalias">>, <<"history">>, <<"review">>, <<"help">>, <<"quit">>
    ].

-spec suggest(binary()) -> [binary()].
suggest(<<>>) ->
    [];
suggest(Input) ->
    Low = string:lowercase(Input),
    Scored = [
        {levenshtein(Low, Verb), Verb}
        || Verb <- known_verbs()
    ],
    Close = [{D, V} || {D, V} <- Scored, D > 0, D =< 2],
    Sorted = lists:sort(Close),
    [V || {_, V} <- lists:sublist(Sorted, 3)].

-spec levenshtein(binary(), binary()) -> non_neg_integer().
levenshtein(A, B) ->
    LA = binary_to_list(A),
    LB = binary_to_list(B),
    Row0 = lists:seq(0, length(LB)),
    lev_rows(LA, LB, 1, Row0).

lev_rows([], _LB, _I, Row) ->
    lists:last(Row);
lev_rows([Ca | RestA], LB, I, PrevRow) ->
    NextRow = lev_cols(Ca, LB, PrevRow, [I]),
    lev_rows(RestA, LB, I + 1, NextRow).

lev_cols(_Ca, [], _PrevRow, Acc) ->
    lists:reverse(Acc);
lev_cols(Ca, [Cb | RestB], [Diag, Up | RestPrev], [Left | _] = Acc) ->
    Cost =
        case Ca =:= Cb of
            true -> 0;
            false -> 1
        end,
    Cell = min(min(Up + 1, Left + 1), Diag + Cost),
    lev_cols(Ca, RestB, [Up | RestPrev], [Cell | Acc]).
