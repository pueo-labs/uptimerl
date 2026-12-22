-module(uptimerl_memory).

%% What makes it the same world after the machine stops: when it began, how
%% often it was interrupted, its laws, opened passages, history and totals.
%%
%% One file, replaced as a whole, so a stop at any moment leaves the old copy
%% or the new one. It holds facts and no code. Laws are named, and only presets
%% that ship can be put back.

-export([load/1, save/2, read_file/4, write_file/4, begin_again/2, elapsed/1, start_link/0]).

-export_type([world/0]).

-type world() :: #{
    format := 1,
    began := integer(),
    boot := binary(),
    seen := integer(),
    clean := boolean(),
    interruptions := non_neg_integer(),
    dark_s := non_neg_integer(),
    laws := #{atom() => #{profile := atom() | binary(), vsn := pos_integer(), highest := pos_integer()}},
    passages := [atom()],
    restarts := non_neg_integer(),
    region_restarts := #{atom() => non_neg_integer()},
    law_upgrades := non_neg_integer(),
    law_history := [map()],
    events := [binary()]
}.

-define(FILE_NAME, "uptimerl_world.dat").
-define(MAGIC, "UPTIMERL WORLD 1\n").

-spec load(file:filename()) -> {ok, world()} | none | {damaged, file:filename()} | {error, unavailable}.
load(Dir) ->
    read_file(Dir, ?FILE_NAME, <<?MAGIC>>, fun(Stored) -> true = valid(Stored), from_stored(Stored) end).

%% A file that cannot be understood is set aside under another name and never
%% changed again. One that cannot be read at all, or that a newer version
%% wrote, is left where it is and must not be saved over. Understand crashes
%% on contents it does not accept.
-spec read_file(file:filename(), string(), binary(), fun((term()) -> T)) ->
    {ok, T} | none | {damaged, file:filename()} | {error, unavailable}.
read_file(Dir, Name, Magic, Understand) ->
    File = filename:join(Dir, Name),
    case file:read_file(File) of
        {error, enoent} ->
            none;
        {error, _} ->
            {error, unavailable};
        {ok, Bin} ->
            case decode(Bin, Magic, Understand) of
                {ok, Value} -> {ok, Value};
                newer -> {error, unavailable};
                error -> set_aside(File)
            end
    end.

%% The magic line ends in one digit, the format, and a newline.
decode(Bin, Magic, Understand) ->
    Size = byte_size(Magic),
    Family = binary:part(Magic, 0, Size - 2),
    case Bin of
        <<Magic:Size/binary, Sum:32/binary, Body/binary>> ->
            try
                Sum = crypto:hash(sha256, Body),
                %% Safe: a file cannot create new atoms or bring in a function.
                {ok, Understand(binary_to_term(Body, [safe]))}
            catch
                error:_ -> error
            end;
        <<Family:(Size - 2)/binary, V, _/binary>> when V > $1, V =< $9 ->
            newer;
        _ ->
            error
    end.

valid(#{
    format := 1, began := Began, boot := Boot, seen := Seen, clean := Clean, interruptions := I, dark_s := D,
    laws := Laws, passages := Passages, restarts := R, region_restarts := Regions, law_upgrades := U,
    law_history := History, events := Events
}) when is_binary(Boot), is_boolean(Clean), is_map(Laws), is_map(Regions), is_list(Passages), is_list(History), is_list(Events) ->
    lists:all(fun(N) -> is_integer(N) andalso N >= 0 end, [Began, Seen, I, D, R, U | maps:values(Regions)]) andalso
        lists:all(fun is_binary/1, Passages ++ Events ++ maps:keys(Laws) ++ maps:keys(Regions)) andalso
        lists:all(fun
            (#{module := M, from := F, to := T, profile := P}) -> is_binary(M) andalso is_integer(F) andalso is_integer(T) andalso is_binary(P);
            (_) -> false
        end, History) andalso
        lists:all(fun
            (#{profile := P, vsn := V, highest := H}) -> is_binary(P) andalso is_integer(V) andalso V > 0 andalso is_integer(H) andalso H >= V;
            (_) -> false
        end, maps:values(Laws));
valid(_) ->
    false.

%% Names are stored as text and matched against what this release ships, so a
%% renamed law or room in a later release never makes the whole file unreadable.
to_stored(#{laws := Laws, passages := Passages, region_restarts := Regions, law_history := History} = World) ->
    World#{
        laws := #{text(M) => L#{profile := text(P)} || M := #{profile := P} = L <- Laws},
        passages := [text(P) || P <- Passages],
        region_restarts := #{text(R) => N || R := N <- Regions},
        law_history := [E#{module := text(M), profile := text(P)} || #{module := M, profile := P} = E <- History]
    }.

from_stored(#{laws := Laws, passages := Passages, region_restarts := Regions, law_history := History} = World) ->
    Mods = uptimerl_law_mgr:law_modules(),
    Preset = fun(Mod, P) -> name(P, uptimerl_law_compiler:presets(Mod)) end,
    World#{
        laws := #{name(M, Mods) => L#{profile := Preset(name(M, Mods), P)} || M := #{profile := P} = L <- Laws, is_atom(name(M, Mods))},
        passages := [name(P, [loom_sanctum]) || P <- Passages, P =:= <<"loom_sanctum">>],
        region_restarts := maps:from_list([{Id, maps:get(text(Id), Regions, 0)} || #{id := Id} <- uptimerl_world_data:regions()]),
        law_history := [E#{module := name(M, Mods), profile := Preset(name(M, Mods), P)} || #{module := M, profile := P} = E <- History, is_atom(name(M, Mods))]
    }.

text(Name) when is_atom(Name) -> atom_to_binary(Name);
text(Name) -> Name.

%% Stays text when this release has nothing by that name.
name(Text, Names) ->
    case [N || N <- Names, atom_to_binary(N) =:= Text] of
        [Name] -> Name;
        [] -> Text
    end.

set_aside(File) ->
    Kept = lists:concat([File, ".damaged-", erlang:system_time(second), "-", erlang:unique_integer([positive])]),
    case file:rename(File, Kept) of
        ok ->
            logger:error("~ts could not be understood. It was kept unchanged as ~ts.", [File, Kept]),
            {damaged, Kept};
        {error, _} ->
            {error, unavailable}
    end.

-spec save(file:filename(), world()) -> ok | {error, term()}.
save(Dir, World) ->
    write_file(Dir, ?FILE_NAME, <<?MAGIC>>, to_stored(World)).

%% Replaces the whole file, so a stop at any moment leaves the old or the new.
-spec write_file(file:filename(), string(), binary(), term()) -> ok | {error, term()}.
write_file(Dir, Name, Magic, Value) ->
    Body = term_to_binary(Value, [{minor_version, 2}, deterministic]),
    File = filename:join(Dir, Name),
    New = File ++ ".new",
    maybe
        ok ?= filelib:ensure_path(Dir),
        {ok, Fd} ?= file:open(New, [write, raw, binary]),
        Written =
            maybe
                ok ?= file:change_mode(New, 8#600),
                ok ?= file:write(Fd, [Magic, crypto:hash(sha256, Body), Body]),
                file:sync(Fd)
            end,
        Closed = file:close(Fd),
        ok ?= Written,
        ok ?= Closed,
        file:rename(New, File)
    end.

%% Continues a remembered world in this run and says what happened to it. The
%% same run asking again, after a crash inside it, is not an interruption.
-spec begin_again(world(), binary()) -> {same_run | returned, world(), [binary()]}.
begin_again(#{boot := Boot} = World, Boot) ->
    {same_run, World, []};
begin_again(#{seen := Seen, clean := Clean, interruptions := N, dark_s := Dark} = World, Boot) ->
    Now = erlang:system_time(second),
    Gap = max(0, Now - Seen),
    Text = [
        "The Loom was dark for ", case Clean of true -> ""; false -> "about " end, elapsed(Gap),
        ". Interruption ", integer_to_binary(N + 1), " since this world began.",
        case Clean of true -> ""; false -> " It stopped without warning, so its last moments may be missing." end
    ],
    {returned, World#{boot := Boot, seen := Now, clean := false, interruptions := N + 1, dark_s := Dark + Gap},
        [iolist_to_binary(Text)]}.

%% In words, for a sentence.
-spec elapsed(non_neg_integer()) -> iodata().
elapsed(S) when S < 60 -> "less than a minute";
elapsed(S) when S < 3600 -> count(S div 60, "minute");
elapsed(S) when S < 86400 -> [count(S div 3600, "hour"), rest((S rem 3600) div 60, "minute")];
elapsed(S) -> [count(S div 86400, "day"), rest((S rem 86400) div 3600, "hour")].

rest(0, _) -> [];
rest(N, Unit) -> [" and ", count(N, Unit)].

count(1, Unit) -> ["1 ", Unit];
count(N, Unit) -> [integer_to_binary(N), " ", Unit, "s"].

%% A step in the start of the world, not a process. It runs after the rooms are
%% up and before anyone can connect, and puts laws and passages back.
-spec start_link() -> ignore.
start_link() ->
    #{laws := Laws, passages := Passages} = uptimerl_chronicle:to_restore(),
    maps:foreach(fun restore_law/2, Laws),
    lists:foreach(fun restore_passage/1, Passages),
    ignore.

restore_law(Mod, #{profile := Profile, vsn := Vsn}) ->
    maybe
        true ?= is_atom(Profile) orelse unknown,
        true ?= Mod:profile() =/= Profile orelse Mod:vsn() < Vsn,
        %% A release may bring a newer version than the one that was changed.
        Next = case Mod:profile() of Profile -> Vsn; _ -> max(Vsn, Mod:vsn() + 1) end,
        {ok, Bin} ?= uptimerl_law_compiler:compile_preset(Mod, Next, Profile),
        ok ?= uptimerl_law:check(Mod, Bin),
        true ?= code:soft_purge(Mod),
        {module, Mod} ?= code:load_binary(Mod, atom_to_list(Mod) ++ ".beam", Bin),
        ok
    else
        false ->
            ok;
        _ ->
            Name = atom_to_binary(Mod),
            uptimerl_chronicle:record_event(<<Name/binary, " could not be put back as it was, so the one that ships is in force.">>)
    end.

restore_passage(loom_sanctum) ->
    case uptimerl:open_loom_sanctum() of
        ok -> ok;
        {error, _} -> uptimerl_chronicle:record_event(<<"The Whispering Valve has closed again. It can be turned once more.">>)
    end;
restore_passage(_) ->
    ok.
