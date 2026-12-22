-module(uptimerl_render).

-export([
    style/3,
    wrap/2,
    strip_ansi/1,
    spoken/1,
    rule/2,
    banner/2,
    banner/3,
    room/2,
    room_brief/2,
    hud_bar/2,
    uptime_badge/2,
    loom_view/2,
    beam_view/2,
    format_duration/1
]).

-export_type([theme/0, mode/0, opts/0, style_role/0]).

-type theme() :: plain | green | amber.
-type mode() :: standard | compact | reader.
-type style_role() :: title | accent | normal | dim | alert | prompt.
-type opts() :: #{
    theme := theme(),
    mode := mode(),
    width := pos_integer()
}.

-spec style(style_role(), iodata(), theme()) -> iodata().
style(_Role, Text, plain) ->
    Text;
style(title, Text, green) ->
    ["\e[1;92m", Text, "\e[0m"];
style(accent, Text, green) ->
    ["\e[92m", Text, "\e[0m"];
style(normal, Text, green) ->
    ["\e[32m", Text, "\e[0m"];
style(dim, Text, green) ->
    ["\e[2;32m", Text, "\e[0m"];
style(alert, Text, green) ->
    ["\e[1;32m", Text, "\e[0m"];
style(prompt, Text, green) ->
    ["\e[1;92m", Text, "\e[0m"];
style(title, Text, amber) ->
    ["\e[1;93m", Text, "\e[0m"];
style(accent, Text, amber) ->
    ["\e[93m", Text, "\e[0m"];
style(normal, Text, amber) ->
    ["\e[33m", Text, "\e[0m"];
style(dim, Text, amber) ->
    ["\e[2;33m", Text, "\e[0m"];
style(alert, Text, amber) ->
    ["\e[1;33m", Text, "\e[0m"];
style(prompt, Text, amber) ->
    ["\e[1;93m", Text, "\e[0m"].

-spec strip_ansi(iodata()) -> binary().
strip_ansi(IoData) ->
    Bin = iolist_to_binary(IoData),
    strip_ansi_bin(Bin, <<>>).

strip_ansi_bin(<<>>, Acc) ->
    Acc;
strip_ansi_bin(<<27, $[, Rest/binary>>, Acc) ->
    strip_ansi_bin(skip_csi(Rest), Acc);
strip_ansi_bin(<<C, Rest/binary>>, Acc) ->
    strip_ansi_bin(Rest, <<Acc/binary, C>>).

skip_csi(<<>>) ->
    <<>>;
skip_csi(<<C, Rest/binary>>) when C >= $@, C =< $~ ->
    Rest;
skip_csi(<<_, Rest/binary>>) ->
    skip_csi(Rest).

%% Reader mode passes everything through here last, so nothing drawn is read
%% aloud: no colour codes, rules, padding, or bars between columns.
-spec spoken(iodata()) -> iodata().
spoken(Text) ->
    case binary:split(strip_ansi(Text), <<"\r\n">>, [global]) of
        [Only] ->
            spoken_end(Only);
        [First | Rest] ->
            Lines = [L || L <- lists:map(fun spoken_line/1, lists:droplast(Rest)), L =/= <<>>],
            lists:join("\r\n", [spoken_line(First)] ++ Lines ++ [spoken_end(lists:last(Rest))])
    end.

spoken_line(Line) ->
    string:trim(spoken_end(Line)).

%% The end may be a prompt, so its trailing space stays.
spoken_end(Line) ->
    Steps = [
        {"[-=+_~*]{3,}", ""},
        {"  +\\| +", ", "},
        {" -> |(?<=[a-z])->(?=[a-z])", " to "},
        {" :: ", ": "},
        {"  +", " "},
        {" \\)", ")"},
        {"^ (?=.)", ""}
    ],
    lists:foldl(fun({Re, With}, L) -> re:replace(L, Re, With, [global, {return, binary}]) end, Line, Steps).

-spec wrap(iodata(), pos_integer()) -> [binary()].
wrap(Text, Width0) ->
    Width = clamp_width(Width0),
    Bin = iolist_to_binary(Text),
    Paragraphs = binary:split(Bin, <<"\n">>, [global]),
    lists:flatmap(fun(P) -> wrap_para(P, Width) end, Paragraphs).

clamp_width(W) when W < 40 -> 40;
clamp_width(W) when W > 120 -> 120;
clamp_width(W) -> W.

wrap_para(<<>>, _Width) ->
    [<<>>];
wrap_para(Para, Width) ->
    Words = [W || W <- binary:split(Para, <<" ">>, [global]), W =/= <<>>],
    wrap_words(Words, Width, <<>>, []).

wrap_words([], _Width, <<>>, Acc) ->
    lists:reverse(Acc);
wrap_words([], _Width, Cur, Acc) ->
    lists:reverse([Cur | Acc]);
wrap_words([W | Rest], Width, <<>>, Acc) ->
    wrap_words(Rest, Width, W, Acc);
wrap_words([W | Rest], Width, Cur, Acc) ->
    case byte_size(Cur) + 1 + byte_size(W) =< Width of
        true ->
            wrap_words(Rest, Width, <<Cur/binary, " ", W/binary>>, Acc);
        false ->
            wrap_words(Rest, Width, W, [Cur | Acc])
    end.

-spec rule(pos_integer(), theme()) -> iodata().
rule(Width0, Theme) ->
    Width = clamp_width(Width0),
    Line = lists:duplicate(min(Width, 72), $-),
    [style(dim, Line, Theme), "\r\n"].

-spec banner(map(), opts()) -> iodata().
banner(Stats, Opts) ->
    banner(Stats, #{badge => <<"[TCP]">>, protocol => <<"telnet/tcp">>, group => <<"none">>}, Opts).

-spec banner(map(), map(), opts()) -> iodata().
banner(Stats, ConnInfo, #{theme := Theme, mode := Mode, width := Width}) ->
    UpStr = format_duration(maps:get(uptime_ms, Stats, 0)),
    Upgrades = maps:get(law_upgrades, Stats, 0),
    Restarts = maps:get(restarts, Stats, 0),
    SecLine = format_sec_summary(ConnInfo),
    case Mode of
        reader ->
            ["UPTIMERL. Up for ", UpStr, ". Laws changed ", integer_to_list(Upgrades), ", restarts ",
             integer_to_list(Restarts), ". Connection: ", SecLine, "\r\n"];
        compact ->
            [
                style(title, "UPTIMERL - The Kiln and the Loom", Theme), "\r\n",
                style(normal, io_lib:format("UPTIME: ~s | LAWS_UPGRADED: ~p | CRASHES_SURVIVED: ~p | ~s",
                    [UpStr, Upgrades, Restarts, SecLine]), Theme), "\r\n",
                style(dim, "Type 'help' for commands, 'help agents' for plain-text grammar.", Theme), "\r\n"
            ];
        standard ->
            BoxW = min(clamp_width(Width), 74),
            Top = ["+", lists:duplicate(BoxW - 2, $-), "+\r\n"],
            [
                style(dim, Top, Theme),
                box_row("U P T I M E R L  ::  The Kiln and the Loom", BoxW, title, Theme),
                box_row("100% Erlang/OTP  |  Patched while it runs  |  Breaks and mends", BoxW, dim, Theme),
                box_row(io_lib:format("Node uptime: ~s  |  Laws upgraded: ~p  |  Restarts: ~p",
                    [UpStr, Upgrades, Restarts]), BoxW, accent, Theme),
                box_row(io_lib:format("Transport: ~s", [SecLine]), BoxW, normal, Theme),
                style(dim, Top, Theme)
            ]
    end.

format_sec_summary(#{transport := ssh, pq := true, protocol := Proto, group := Group}) ->
    io_lib:format("~s | ~s (post-quantum hybrid)", [Proto, Group]);
format_sec_summary(#{pq := true, protocol := Proto, group := Group, cipher := Cipher}) ->
    io_lib:format("~s | ~s (post-quantum hybrid) | ~s", [Proto, Group, Cipher]);
format_sec_summary(#{transport := Mode, protocol := Proto, group := Group}) when Mode =:= tls; Mode =:= pq_tls ->
    io_lib:format("~s | ~s", [Proto, Group]);
format_sec_summary(_) ->
    "Telnet, UNENCRYPTED, this machine only".

box_row(Text, BoxW, Role, Theme) ->
    InnerW = BoxW - 4,
    Flat = iolist_to_binary(Text),
    Clamped =
        case byte_size(Flat) > InnerW of
            true -> binary:part(Flat, 0, InnerW);
            false -> Flat
        end,
    Pad = lists:duplicate(max(0, InnerW - byte_size(Clamped)), $\s),
    [style(dim, "| ", Theme), style(Role, [Clamped, Pad], Theme), style(dim, " |\r\n", Theme)].

-spec room_brief(map(), opts()) -> iodata().
room_brief(View, #{mode := reader}) ->
    spoken_room(View);
room_brief(View, #{theme := Theme}) ->
    Title = maps:get(title, View),
    Exits = format_exits(maps:get(exits, View, #{})),
    Mobs = maps:get(mobs, View, []),
    Items = maps:get(items, View, []),
    Players = maps:get(players, View, []),
    [
        style(title, Title, Theme),
        style(accent, ["  [exits: ", Exits, "]"], Theme),
        "\r\n",
        format_std_section("Items", Items, accent, Theme),
        format_std_section("Present", Mobs, normal, Theme),
        format_std_section("Also here", Players, accent, Theme)
    ].

-spec hud_bar(map(), opts()) -> iodata().
hud_bar(Info, #{theme := Theme, width := Width}) ->
    Room = maps:get(room, Info),
    Hp = maps:get(hp, Info),
    MaxHp = maps:get(max_hp, Info),
    Coins = maps:get(coins, Info),
    Badge = maps:get(badge, Info, <<"[TCP]">>),
    LitStr =
        case maps:get(lantern_lit, Info, false) of
            true -> io_lib:format("LIT(~p)", [maps:get(lantern_fuel, Info, 0)]);
            false -> "off"
        end,
    Grav = io_lib:format("g:v~p", [law_gravity:vsn()]),
    Line = iolist_to_binary(io_lib:format(
        "[~p | hp ~p/~p | ~pc | lamp:~s | ~s | ~s]",
        [Room, Hp, MaxHp, Coins, LitStr, Grav, Badge])),
    Clamped =
        case byte_size(Line) > clamp_width(Width) of
            true -> binary:part(Line, 0, clamp_width(Width));
            false -> Line
        end,
    [style(dim, Clamped, Theme), "\r\n"].

-spec room(map(), opts()) -> iodata().
room(View, #{mode := reader}) ->
    Desc =
        case maps:get(dark, View, false) of
            true -> <<"It is too dark to see more. Light a brass lantern.">>;
            false -> maps:get(desc, View)
        end,
    [
        spoken_room(View),
        Desc, "\r\n",
        maps:get(weather, View, <<>>), "\r\n",
        spoken_list("Fixtures", maps:get(fixtures, View, [])),
        "Region ", atom_to_list(maps:get(region, View)),
        [[", rebuilt ", integer_to_list(N - 1), " times"] || N <- [maps:get(incarnation, View, 1)], N > 1], ".\r\n"
    ];
room(View, #{theme := Theme, mode := compact}) ->
    Title = maps:get(title, View),
    Id = maps:get(id, View),
    Region = maps:get(region, View),
    Desc = maps:get(desc, View),
    Exits = maps:get(exits, View, #{}),
    Players = maps:get(players, View, []),
    Mobs = maps:get(mobs, View, []),
    Items = maps:get(items, View, []),
    Fixtures = maps:get(fixtures, View, []),
    Weather = maps:get(weather, View, <<>>),
    Dark = maps:get(dark, View, false),
    ExitNames = format_exits(Exits),
    [
        style(title, io_lib:format("ROOM: ~s (~p) [~p]", [Title, Id, Region]), Theme), "\r\n",
        case Dark of
            true -> [style(dim, "DESC: Pitch dark. Light a brass lantern to see clearly.", Theme), "\r\n"];
            false -> [style(normal, ["DESC: ", Desc], Theme), "\r\n"]
        end,
        case Weather of
            <<>> -> [];
            _ -> [style(dim, ["WEATHER: ", Weather], Theme), "\r\n"]
        end,
        style(accent, ["EXITS: ", ExitNames], Theme), "\r\n",
        format_compact_list("FIXTURES", Fixtures, Theme),
        format_compact_list("ITEMS", Items, Theme),
        format_compact_list("MOBS", Mobs, Theme),
        format_compact_list("PLAYERS", Players, Theme)
    ];
room(View, #{theme := Theme, mode := standard, width := Width}) ->
    Title = maps:get(title, View),
    Region = maps:get(region, View),
    Incarnation = maps:get(incarnation, View, 1),
    Desc = maps:get(desc, View),
    Exits = maps:get(exits, View, #{}),
    Players = maps:get(players, View, []),
    Mobs = maps:get(mobs, View, []),
    Items = maps:get(items, View, []),
    Fixtures = maps:get(fixtures, View, []),
    Weather = maps:get(weather, View, <<>>),
    Dark = maps:get(dark, View, false),
    Header = io_lib:format("~s  [~p | room #~p]", [Title, Region, Incarnation]),
    DescLines =
        case Dark of
            true ->
                wrap(<<"It is pitch dark down here. Stone water drips in the blackness. Light a brass lantern to see what lies hidden.">>, Width);
            false ->
                wrap(Desc, Width)
        end,
    [
        "\r\n",
        style(title, Header, Theme), "\r\n",
        rule(Width, Theme),
        [[style(normal, L, Theme), "\r\n"] || L <- DescLines],
        case Weather of
            <<>> -> [];
            _ -> [style(dim, ["  ", Weather], Theme), "\r\n"]
        end,
        "\r\n",
        style(accent, ["Exits: ", format_exits(Exits)], Theme), "\r\n",
        format_std_section("Fixtures", Fixtures, dim, Theme),
        format_std_section("On the ground", Items, accent, Theme),
        format_std_section("Present", Mobs, normal, Theme),
        format_std_section("Also here", Players, accent, Theme)
    ].

%% What changes from visit to visit comes first.
spoken_room(View) ->
    [
        maps:get(title, View), ".\r\n",
        spoken_list("Players here", maps:get(players, View, [])),
        spoken_list("Characters", maps:get(mobs, View, [])),
        spoken_list("Items", maps:get(items, View, [])),
        "Exits: ", format_exits(maps:get(exits, View, #{})), ".\r\n"
    ].

spoken_list(_Label, []) -> [];
spoken_list(Label, List) -> [Label, ": ", lists:join(", ", [to_str(E) || E <- List]), ".\r\n"].

format_exits(Exits) when map_size(Exits) =:= 0 ->
    "none";
format_exits(Exits) ->
    Order = [north, south, east, west, up, down],
    Present = [atom_to_list(D) || D <- Order, maps:is_key(D, Exits)],
    Extra = [atom_to_list(D) || D <- lists:sort(maps:keys(Exits)), not lists:member(D, Order)],
    string:join(Present ++ Extra, ", ").

format_compact_list(_Label, [], _Theme) ->
    [];
format_compact_list(Label, List, Theme) ->
    Joined = string:join([to_str(E) || E <- List], ", "),
    [style(normal, [Label, ": ", Joined], Theme), "\r\n"].

format_std_section(_Label, [], _Role, _Theme) ->
    [];
format_std_section(Label, List, Role, Theme) ->
    Joined = string:join([to_str(E) || E <- List], ", "),
    [style(Role, [Label, ": ", Joined], Theme), "\r\n"].

to_str(B) when is_binary(B) -> binary_to_list(B);
to_str(A) when is_atom(A) -> atom_to_list(A);
to_str(L) when is_list(L) -> L.

-spec uptime_badge(map(), opts()) -> iodata().
uptime_badge(Stats, #{theme := Theme, mode := compact}) ->
    UpStr = format_duration(maps:get(uptime_ms, Stats, 0)),
    Upgrades = maps:get(law_upgrades, Stats, 0),
    Restarts = maps:get(restarts, Stats, 0),
    Sessions = maps:get(sessions, Stats, 0),
    Procs = maps:get(process_count, Stats, erlang:system_info(process_count)),
    [
        style(accent, io_lib:format(
            "UPTIME: ~s | LAWS_UPGRADED: ~p | CRASHES_SURVIVED: ~p | SESSIONS: ~p | PROCS: ~p",
            [UpStr, Upgrades, Restarts, Sessions, Procs]), Theme),
        [style(accent, io_lib:format(" | WORLD_AGE_S: ~p | INTERRUPTIONS: ~p", [Age, N]), Theme)
         || #{world := #{remembered := true, age_s := Age, interruptions := N}} <- [Stats]],
        "\r\n"
    ];
uptime_badge(Stats, #{theme := Theme, width := Width}) ->
    UpStr = format_duration(maps:get(uptime_ms, Stats, 0)),
    Upgrades = maps:get(law_upgrades, Stats, 0),
    Restarts = maps:get(restarts, Stats, 0),
    Sessions = maps:get(sessions, Stats, 0),
    Procs = maps:get(process_count, Stats, erlang:system_info(process_count)),
    RegionCounts = maps:get(region_restarts, Stats, #{}),
    RegionLines = [
        [style(dim, io_lib:format("  region ~-15s restarts: ~p", [R, C]), Theme), "\r\n"]
        || {R, C} <- lists:sort(maps:to_list(RegionCounts))
    ],
    [
        rule(Width, Theme),
        style(title, "UPTIME BADGE", Theme), "\r\n",
        style(accent, io_lib:format("  Node uptime:        ~s", [UpStr]), Theme), "\r\n",
        [[style(accent, ["  World age:          ", world_age(W)], Theme), "\r\n"] || #{world := W} <- [Stats]],
        style(normal, io_lib:format("  Law upgrades:       ~p absorbed live", [Upgrades]), Theme), "\r\n",
        style(normal, io_lib:format("  Crashes survived:   ~p reconstructed by supervisors", [Restarts]), Theme), "\r\n",
        style(normal, io_lib:format("  Active sessions:    ~p  |  BEAM processes: ~p", [Sessions, Procs]), Theme), "\r\n",
        RegionLines,
        rule(Width, Theme)
    ].

-spec loom_view(map(), opts()) -> iodata().
loom_view(Data, #{theme := Theme, width := Width}) ->
    Region = maps:get(region, Data),
    Procs = maps:get(processes, Data, []),
    Laws = maps:get(laws, Data, []),
    ProcLines = [
        [
            style(normal,
                io_lib:format("  ~-6s ~-20s ~-14s inc #~-3s q=~-2s",
                    [Kind, Id, pid_to_list(Pid), integer_to_list(Inc), integer_to_list(QLen)]),
                Theme),
            "\r\n"
        ]
        || #{kind := Kind, id := Id, pid := Pid, incarnation := Inc, queue_len := QLen} <- Procs
    ],
    LawLines = [
        [
            style(accent,
                io_lib:format("  ~-14s v~-3s (~p)", [Mod, integer_to_list(Vsn), Prof]),
                Theme),
            "\r\n"
        ]
        || #{module := Mod, vsn := Vsn, profile := Prof} <- Laws
    ],
    [
        rule(Width, Theme),
        style(title, io_lib:format("PROCESS SIGHT :: Region ~p", [Region]), Theme), "\r\n",
        style(dim, "  Supervised BEAM processes in this region:", Theme), "\r\n",
        ProcLines,
        "\r\n",
        style(dim, "  Active stateless law modules:", Theme), "\r\n",
        LawLines,
        rule(Width, Theme)
    ].

-spec beam_view(map(), opts()) -> iodata().
beam_view(Stats, #{theme := Theme, mode := compact}) ->
    [
        style(accent, io_lib:format(
            "BEAM: OTP=~s ERTS=~s SCHED=~p PROCS=~p/~p MEM_KB=~p REDS=~p GCS=~p",
            [
                maps:get(otp_release, Stats),
                maps:get(erts_version, Stats),
                maps:get(schedulers, Stats),
                maps:get(process_count, Stats),
                maps:get(process_limit, Stats),
                maps:get(mem_total_kb, Stats),
                maps:get(reductions, Stats),
                maps:get(gc_count, Stats)
            ]), Theme),
        "\r\n"
    ];
beam_view(Stats, #{theme := Theme, width := Width}) ->
    [
        rule(Width, Theme),
        style(title, "BEAM OBSERVATORY :: Live Erlang/OTP Runtime", Theme), "\r\n",
        style(accent, io_lib:format("  OTP Release:   ~s  (ERTS ~s)  |  Schedulers: ~p",
            [maps:get(otp_release, Stats), maps:get(erts_version, Stats), maps:get(schedulers, Stats)]), Theme), "\r\n",
        style(normal, io_lib:format("  Processes:     ~p active / ~p limit",
            [maps:get(process_count, Stats), maps:get(process_limit, Stats)]), Theme), "\r\n",
        style(normal, io_lib:format("  Memory (KB):   total ~p  |  procs ~p  |  ets ~p  |  code ~p  |  bin ~p",
            [
                maps:get(mem_total_kb, Stats),
                maps:get(mem_processes_kb, Stats),
                maps:get(mem_ets_kb, Stats),
                maps:get(mem_code_kb, Stats),
                maps:get(mem_binary_kb, Stats)
            ]), Theme), "\r\n",
        style(dim, io_lib:format("  Reductions:    ~p  |  GC cycles: ~p (~p words reclaimed)",
            [maps:get(reductions, Stats), maps:get(gc_count, Stats), maps:get(gc_words_reclaimed, Stats)]), Theme), "\r\n",
        rule(Width, Theme)
    ].

%% Two numbers that are never blurred: how long the node has run, and how old
%% the world is with every interruption counted.
world_age(#{remembered := false}) ->
    "the same. It is not being saved, so it ends with the node.";
world_age(#{age_s := Age, interruptions := 0}) ->
    [uptimerl_memory:elapsed(Age), ", never interrupted."];
world_age(#{age_s := Age, interruptions := N, dark_s := Dark}) ->
    io_lib:format("~s, interrupted ~s, dark for ~s in all.",
        [uptimerl_memory:elapsed(Age), case N of 1 -> "once"; _ -> [integer_to_list(N), " times"] end, uptimerl_memory:elapsed(Dark)]).

-spec format_duration(non_neg_integer()) -> string().
format_duration(Ms) when Ms < 1000 ->
    integer_to_list(Ms) ++ "ms";
format_duration(Ms) ->
    TotalSec = Ms div 1000,
    Days = TotalSec div 86400,
    Rem1 = TotalSec rem 86400,
    Hours = Rem1 div 3600,
    Rem2 = Rem1 rem 3600,
    Mins = Rem2 div 60,
    Secs = Rem2 rem 60,
    Parts =
        [{Days, "d"}, {Hours, "h"}, {Mins, "m"}, {Secs, "s"}],
    NonZero = [integer_to_list(V) ++ U || {V, U} <- Parts, V > 0],
    case NonZero of
        [] -> "0s";
        _ -> string:join(NonZero, " ")
    end.
