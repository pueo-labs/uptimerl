-module(uptimerl_law_compiler).

-export([
    presets/1,
    compile_preset/3
]).

-spec presets(atom()) -> [atom()].
presets(law_gravity) -> [normal, low_g, heavy_g];
presets(law_weather) -> [clear, amber_fog, static_storm];
presets(law_combat) -> [classic, brutal, gentle];
presets(law_economy) -> [steady, boom, scarcity];
presets(law_speech) -> [clear, cavern_echo, whisper_hush];
presets(law_time) -> [standard, twilight, swift];
presets(_) -> [].

-spec compile_preset(atom(), pos_integer(), atom()) -> {ok, binary()} | {error, term()}.
compile_preset(Mod, Vsn, Preset) ->
    case source_for(Mod, Vsn, Preset) of
        {ok, Src} ->
            compile_source(Mod, Src);
        error ->
            {error, {unknown_preset, Mod, Preset}}
    end.

compile_source(Mod, Src) ->
    case scan_and_parse_forms(Src) of
        {ok, Forms} ->
            case compile:forms(Forms, [debug_info, return_errors]) of
                {ok, Mod, Bin} -> {ok, Bin};
                {ok, Mod, Bin, _Warnings} -> {ok, Bin};
                {error, Errors, _Warnings} -> {error, {compile_failed, Errors}}
            end;
        {error, Reason} ->
            {error, Reason}
    end.

scan_and_parse_forms(Src) ->
    case erl_scan:string(lists:flatten(Src)) of
        {ok, Tokens, _EndLine} ->
            split_and_parse(Tokens, [], []);
        {error, ErrInfo, _EndLine} ->
            {error, {scan_failed, ErrInfo}}
    end.

split_and_parse([], [], FormsAcc) ->
    {ok, lists:reverse(FormsAcc)};
split_and_parse([], CurrentRev, FormsAcc) ->
    parse_one(lists:reverse(CurrentRev), FormsAcc);
split_and_parse([{dot, _} = Dot | Rest], CurrentRev, FormsAcc) ->
    case parse_one(lists:reverse([Dot | CurrentRev]), FormsAcc) of
        {ok, NextAcc} -> split_and_parse(Rest, [], NextAcc);
        Error -> Error
    end;
split_and_parse([Tok | Rest], CurrentRev, FormsAcc) ->
    split_and_parse(Rest, [Tok | CurrentRev], FormsAcc).

parse_one(Toks, FormsAcc) ->
    case erl_parse:parse_form(Toks) of
        {ok, Form} -> {ok, [Form | FormsAcc]};
        {error, Err} -> {error, {parse_failed, Err}}
    end.

source_for(law_gravity, Vsn, Preset) ->
    case gravity_params(Preset) of
        {ok, Mult, MaxCarry, Desc, AnnFmt} ->
            Ann = io_lib:format(AnnFmt, [Vsn, Preset]),
            {ok, io_lib:format(
                "-module(law_gravity).\n"
                "-export([vsn/0, profile/0, describe/0, multiplier/0, fall_damage/2, apparent_weight/1, max_carry/0, announcement/0]).\n"
                "vsn() -> ~p.\n"
                "profile() -> ~p.\n"
                "describe() -> <<\"~s\">>.\n"
                "multiplier() -> ~p.\n"
                "fall_damage(Height, Mass) -> max(1, round(Height * Mass * ~p)).\n"
                "apparent_weight(Mass) -> max(1, round(Mass * ~p)).\n"
                "max_carry() -> ~p.\n"
                "announcement() -> <<\"~s\">>.\n",
                [Vsn, Preset, Desc, Mult, Mult, Mult, MaxCarry, Ann]
            )};
        error ->
            error
    end;
source_for(law_weather, Vsn, Preset) ->
    case weather_params(Preset) of
        {ok, VisPen, Desc, Ambient, AnnFmt} ->
            Ann = io_lib:format(AnnFmt, [Vsn, Preset]),
            {ok, io_lib:format(
                "-module(law_weather).\n"
                "-export([vsn/0, profile/0, describe/0, condition/0, visibility_penalty/0, ambient_line/0, announcement/0]).\n"
                "vsn() -> ~p.\n"
                "profile() -> ~p.\n"
                "describe() -> <<\"~s\">>.\n"
                "condition() -> ~p.\n"
                "visibility_penalty() -> ~p.\n"
                "ambient_line() -> <<\"~s\">>.\n"
                "announcement() -> <<\"~s\">>.\n",
                [Vsn, Preset, Desc, Preset, VisPen, Ambient, Ann]
            )};
        error ->
            error
    end;
source_for(law_combat, Vsn, Preset) ->
    case combat_params(Preset) of
        {ok, CritMult, HitMult, FleeChance, BreathBase, Desc, AnnFmt} ->
            Ann = io_lib:format(AnnFmt, [Vsn, Preset]),
            {ok, io_lib:format(
                "-module(law_combat).\n"
                "-export([vsn/0, profile/0, describe/0, resolve_strike/4, flee_chance/1, dragon_breath_damage/1, announcement/0]).\n"
                "vsn() -> ~p.\n"
                "profile() -> ~p.\n"
                "describe() -> <<\"~s\">>.\n"
                "resolve_strike(AttackPower, Armor, Roll, _Turn) ->\n"
                "    case Roll rem 20 of\n"
                "        0 -> {miss, 0};\n"
                "        R when R >= 17 -> {crit, max(2, round((AttackPower * ~p) - (Armor * 0.5)))};\n"
                "        _ -> {hit, max(1, round((AttackPower * ~p) - (Armor / 2)))}\n"
                "    end.\n"
                "flee_chance(_Incarnation) -> ~p.\n"
                "dragon_breath_damage(Armor) -> max(2, ~p - (Armor div 2)).\n"
                "announcement() -> <<\"~s\">>.\n",
                [Vsn, Preset, Desc, CritMult, HitMult, FleeChance, BreathBase, Ann]
            )};
        error ->
            error
    end;
source_for(law_economy, Vsn, Preset) ->
    case economy_params(Preset) of
        {ok, BuyMult, SellMult, Desc, AnnFmt} ->
            Ann = io_lib:format(AnnFmt, [Vsn, Preset]),
            {ok, io_lib:format(
                "-module(law_economy).\n"
                "-export([vsn/0, profile/0, describe/0, buy_price/1, sell_price/1, announcement/0]).\n"
                "vsn() -> ~p.\n"
                "profile() -> ~p.\n"
                "describe() -> <<\"~s\">>.\n"
                "buy_price(BasePrice) -> max(1, round(BasePrice * ~p)).\n"
                "sell_price(BasePrice) -> max(1, round(BasePrice * ~p)).\n"
                "announcement() -> <<\"~s\">>.\n",
                [Vsn, Preset, Desc, BuyMult, SellMult, Ann]
            )};
        error ->
            error
    end;
source_for(law_speech, Vsn, Preset) ->
    case speech_params(Preset) of
        {ok, EchoAll, ShoutAdj, Prefix, Desc, AnnFmt} ->
            Ann = io_lib:format(AnnFmt, [Vsn, Preset]),
            {ok, io_lib:format(
                "-module(law_speech).\n"
                "-export([vsn/0, profile/0, describe/0, format_speech/3, shout_reaches_adjacent/0, announcement/0]).\n"
                "vsn() -> ~p.\n"
                "profile() -> ~p.\n"
                "describe() -> <<\"~s\">>.\n"
                "format_speech(Speaker, Text, Tags) ->\n"
                "    case ~p orelse lists:member(echo, Tags) of\n"
                "        true -> <<Speaker/binary, \" ~s: \\\"\", Text/binary, \"\\\" (... \", Text/binary, \" ...)\">>;\n"
                "        false -> <<Speaker/binary, \" ~s: \\\"\", Text/binary, \"\\\"\">>\n"
                "    end.\n"
                "shout_reaches_adjacent() -> ~p.\n"
                "announcement() -> <<\"~s\">>.\n",
                [Vsn, Preset, Desc, EchoAll, Prefix, Prefix, ShoutAdj, Ann]
            )};
        error ->
            error
    end;
source_for(law_time, Vsn, Preset) ->
    case time_params(Preset) of
        {ok, FixedPhase, Burn, Desc, AnnFmt} ->
            Ann = io_lib:format(AnnFmt, [Vsn, Preset]),
            PhaseClause =
                case FixedPhase of
                    cycle ->
                        "phase(Tick) -> case Tick rem 4 of 0 -> dawn; 1 -> day; 2 -> dusk; 3 -> night end.\n";
                    swift_cycle ->
                        "phase(Tick) -> case (Tick * 2) rem 4 of 0 -> dawn; 1 -> day; 2 -> dusk; 3 -> night end.\n";
                    Atom ->
                        io_lib:format("phase(_Tick) -> ~p.\n", [Atom])
                end,
            {ok, io_lib:format(
                "-module(law_time).\n"
                "-export([vsn/0, profile/0, describe/0, phase/1, lantern_burn/0, announcement/0]).\n"
                "vsn() -> ~p.\n"
                "profile() -> ~p.\n"
                "describe() -> <<\"~s\">>.\n"
                "~s"
                "lantern_burn() -> ~p.\n"
                "announcement() -> <<\"~s\">>.\n",
                [Vsn, Preset, Desc, PhaseClause, Burn, Ann]
            )};
        error ->
            error
    end;
source_for(_, _, _) ->
    error.

gravity_params(normal) ->
    {ok, 1.0, 24, "Standard earthbound pull (1.0x). Carry limit is 24 stones.",
     "Everyone stands normally, as if they had been doing it all along. Gravity is now version ~p (~p)."};
gravity_params(low_g) ->
    {ok, 0.35, 48, "Buoyant low gravity (0.35x). Dust motes drift and carry limit doubles to 48 stones.",
     "Everyone is two inches off the floor and pretending not to be. Gravity is now version ~p (~p)."};
gravity_params(heavy_g) ->
    {ok, 2.0, 14, "Crushing high gravity (2.0x). Dropped items hit twice as hard; carry limit shrinks to 14 stones.",
     "Every hat in town sits down harder. Gravity is now version ~p (~p)."};
gravity_params(_) ->
    error.

weather_params(clear) ->
    {ok, 0, "Clear phosphor skies above the Switchyard. Calm air and crisp visibility.",
     "A cool, clear breeze hums softly through the copper relay wires overhead.",
     "The sky clears, and has the nerve to look innocent. Weather is now version ~p (~p)."};
weather_params(amber_fog) ->
    {ok, 1, "Dense amber fog curls across outdoor plazas and towers.",
     "The fog is thick and amber. Somebody waves at a lamp post, just in case.",
     "Fog rolls in. It looks expensive. Weather is now version ~p (~p)."};
weather_params(static_storm) ->
    {ok, 2, "Crackling green-amber static storms lash outdoor towers and bridges.",
     "Lightning hits the tallest thing in town, which has asked it not to.",
     "Everyone's hair stands up at once, like an audience. Weather is now version ~p (~p)."};
weather_params(_) ->
    error.

combat_params(classic) ->
    {ok, 1.5, 1.0, 75, 10, "Balanced sparring rules: reliable hits and steady armor mitigation.",
     "Swords go back to hurting the usual amount. Combat is now version ~p (~p)."};
combat_params(brutal) ->
    {ok, 2.2, 1.4, 55, 15, "Brutal arena rules: vicious blows and fierce dragon breath.",
     "Everything sharp just got sharper. Nobody admits to asking for this. Combat is now version ~p (~p)."};
combat_params(gentle) ->
    {ok, 1.2, 0.7, 95, 5, "Merciful sparring rules: softer blows and easy retreat.",
     "Swords are now more of a suggestion. Combat is now version ~p (~p)."};
combat_params(_) ->
    error.

economy_params(steady) ->
    {ok, 1.0, 0.5, "Steady Switchyard trade: list prices at 1.0x, buyback at 50%.",
     "Prices settle at merely annoying. Economy is now version ~p (~p)."};
economy_params(boom) ->
    {ok, 0.75, 0.75, "Foundry surplus: merchant goods discounted to 0.75x and generous buybacks.",
     "Everything is cheap. Everyone is suspicious. Economy is now version ~p (~p)."};
economy_params(scarcity) ->
    {ok, 1.6, 0.4, "Supply squeeze: prices surge to 1.6x while merchants hoard coin.",
     "Prices go up. The ale is the same ale. Economy is now version ~p (~p)."};
economy_params(_) ->
    error.

speech_params(clear) ->
    {ok, false, true, "says", "Clear acoustics; cavern echoes ring in sunken chambers; shouts carry.",
     "You can hear everyone clearly again. It's a mixed blessing. Speech is now version ~p (~p)."};
speech_params(cavern_echo) ->
    {ok, true, true, "echoes", "Resonant acoustics: every room rings with a lingering echo.",
     "Every wall now repeats what you say, and it sounded better the first time. Speech is now version ~p (~p)."};
speech_params(whisper_hush) ->
    {ok, false, false, "murmurs", "Hushed acoustics: voices drop to murmurs and shouts stay inside the room.",
     "The whole town is using its indoor voice. Speech is now version ~p (~p)."};
speech_params(_) ->
    error.

time_params(standard) ->
    {ok, cycle, 1, "Steady four-phase clock (dawn, day, dusk, night); lanterns burn 1 drop per tick.",
     "Time is one thing after another again. Time is now version ~p (~p)."};
time_params(twilight) ->
    {ok, dusk, 0, "Perpetual amber twilight; lantern oil pauses its burn.",
     "It's evening now. It'll be evening until somebody says otherwise. Time is now version ~p (~p)."};
time_params(swift) ->
    {ok, swift_cycle, 2, "Accelerated clock; phases race by and lanterns burn 2 drops per tick.",
     "The clocks are in a hurry and won't say why. Time is now version ~p (~p)."};
time_params(_) ->
    error.
