-module(uptimerl_story).

%% What the residents say, and when. The most particular thing that is true wins,
%% and lines move on as the same player comes back, so nobody is a sign on a
%% wall. A creature that is rebuilt forgets everyone it had met, because that
%% really is what a new process does.
%%
%% Three rules, from docs/world-design.md: every joke is about something the
%% world really does, whoever tells you what to do quotes the command, and
%% nobody here knows they are being funny.

-export([situation/2, talk/2, topics/1, ask/2, returned/2, idle/2, heckle/1, last_words/1, law_changed/4, title/1,
         first_notices/0]).

-type facts() :: #{visits := pos_integer(), incarnation := pos_integer(), atom() => term()}.

%% Titles are how the residents recognise what a player did in the kiln.
-spec title(keeper | switched_off) -> binary().
title(keeper) -> <<"Keeper of the Loom">>;
title(switched_off) -> <<"The One Who Tried the Switch">>.

%% What is between this resident and this player just now. Visits are counted
%% for each of these apart, so nobody hears the second line of a thing first.
-spec situation(atom(), facts()) -> atom().
situation(mara, #{tavern := not_started}) -> opening;
situation(wren, #{seam := Seam, witnessed_seam := Seen}) when Seam =/= completed ->
    case {Seen, Seam} of
        {true, _} -> witnessed;
        {false, active} -> active;
        {false, _} -> opening
    end;
situation(vex, #{has_coil := true}) -> coil;
situation(vaelith, #{has_key := true}) -> key;
situation(Id, #{title := Title, crown := Crown, deeds := Deeds} = Facts) when Id =:= mara; Id =:= wren; Id =:= vex; Id =:= vaelith ->
    case {Title =:= title(switched_off), Crown, lists:member(dragon_friend, Deeds)} of
        {true, _, _} -> switched;
        {false, completed, true} -> friend;
        {false, completed, false} when Id =:= mara; Id =:= vaelith -> winner;
        _ -> on_quest(Id, Facts)
    end;
situation(_, _) -> opening.

on_quest(mara, #{tavern := Tavern}) -> Tavern;
on_quest(vex, #{tavern := completed}) -> completed;
on_quest(wren, _) -> completed;
on_quest(_, _) -> opening.

-spec talk(atom(), facts()) -> binary().
talk(paradox_golem, #{incarnation := Inc, visits := 1}) when Inc > 1 ->
    fill("'HELLO,' says the Paradox Golem. 'WE HAVE NOT MET. THERE IS A NUMBER ON MY CHEST. VEX SAYS IT IS MY SCORE. IT IS ~p. I AM WINNING.' Vex is looking at the floor. (It would like you to: poke golem)", [Inc]);
talk(Id, #{visits := N} = Facts) ->
    on_visit(N, lines(Id, situation(Id, Facts), Facts)).

lines(mara, switched, _) ->
    [<<"'So that was you,' says Mara. The CLOSED sign is on the bar, half out of its wrapper. 'I had it in my HAND.'">>,
     <<"'Next time,' says Mara, very quietly, 'leave it off for a minute.'">>];
lines(mara, friend, _) ->
    [<<"Mara puts the glass down. You've never seen her put the glass down. 'You had a key that turns everything off. It was in your pocket. And you gave it to the DRAGON.' There is a long silence. 'I could have had a WEEKEND.'">>,
     <<"'A weekend,' says Mara, to the glass.">>,
     <<"'You did the right thing,' says Mara. It costs her a lot.">>];
lines(mara, winner, _) ->
    [<<"'You beat the dragon,' says Mara. 'She's back, you know. Everyone who beats her comes in here to tell me. Nobody who talks to her ever does. I think about that.'">>,
     <<"'Ask her how she is some time,' says Mara. 'The dragon. Not me. I'm open.'">>];
lines(mara, completed, _) ->
    [<<"Mara has her eyes shut. 'Listen.' You listen. 'Nothing. No hum. That's the nicest thing anyone has done for me.' She opens one eye. 'Vex made it into a key? To what?' She thinks about it. 'No. Not my problem. Take it down to the dragon.'">>,
     <<"'It's started again,' says Mara. 'The hum. There's a new coil down there. There's always a new coil.' She polishes harder. 'It was a lovely few minutes.'">>];
lines(mara, active, _) ->
    [<<"'Still humming,' says Mara. 'So: buy lantern, light lantern, down the grate in Clockwork Alley, get coil, give it to Vex. I'd draw you a map, but I'd have to put this glass down, and then who am I.'">>,
     <<"Mara points at the floor. The floor hums. She keeps pointing. (Get the coil from the Sunken Cistern and give it to Tinkerer Vex.)">>,
     <<"'I named it,' says Mara. 'The hum. I'm not telling you what I named it.' (The coil is in the Sunken Cistern. Tinkerer Vex wants it.)">>];
lines(wren, witnessed, #{player := Player}) ->
    [<<"Wren grabs her pen. 'You SAW one? What was it like? No. Slower.' She writes for a long time, asks what color it was, and has to sit down. 'Take this Uptime Scroll, ", Player/binary,
       ". It says you were there. I have a drawer full of them.' She looks at the drawer. 'None of them are mine.'">>];
lines(wren, active, _) ->
    [<<"'Have you seen one yet?' asks Wren, pen already moving. 'Go to the Tinker's Workshop and poke golem. Then come straight back. Don't tell anyone else first.'">>,
     <<"'I only want to know what it LOOKS like,' says Wren. (In the Tinker's Workshop, type: poke golem)">>];
lines(wren, switched, _) ->
    [<<"'The Kiln went off,' says Wren. 'The biggest thing that has ever happened here. And I was sharpening a pencil.' She shows you the pencil. It's very sharp.">>,
     <<"'It was very quick,' says Wren. 'That's what everyone tells me. It was very quick, Wren, you'd hardly have noticed.' She's right. She didn't.">>];
lines(wren, Done, _) when Done =:= completed; Done =:= friend ->
    [<<"'I looked up this morning,' says Wren. 'Right at it. I was ready.' She writes something down. 'I blinked.'">>,
     <<"'Tell me again,' says Wren. 'Start before the noise.'">>,
     <<"'People say, Wren, why not go and stand next to the golem?' says Wren. 'And who'd write it down?'">>];
lines(vex, coil, _) ->
    [<<"Vex can hear your pocket. 'Is that a coil? Is that a COIL?' He's holding out both hands. (give coil vex)">>];
lines(vex, switched, _) ->
    [<<"'You turned it and it WORKED?' says Vex. 'First try?' He's having the best day of his life. 'Nobody tell Mara.'">>,
     <<"'Did it make a noise?' asks Vex. 'When it went off? A good noise?' He shuts his eyes. 'Don't tell me. Tell Wren.'">>];
lines(vex, friend, _) ->
    [<<"'It was the off switch?' says Vex. 'For everything? I made the OFF SWITCH?' He sits down. After a while he says, mostly to himself, 'Good key, though.'">>,
     <<"'I've sent for a second mold,' says Vex. 'So it doesn't happen again.' He shows you the picture. It's a key.">>];
lines(vex, completed, #{has_key := true}) ->
    [<<"'Have you still got that Harmonic Key?' says Vex. 'No, I don't know what it opens. I do keys. Doors are a different department. Try the dragon.'">>];
lines(vex, completed, _) ->
    [<<"'What did it open?' says Vex. 'No, don't tell me. I do keys. Doors are a different department.' (He'll make another, if you bring him another coil.)">>];
lines(vex, opening, _) ->
    [opening(vex),
     <<"'It works on my bench,' says Vex. You both look at the bench. The golem isn't on the bench. 'Well,' says Vex, 'there you go.' (He still wants that coil from the Sunken Cistern.)">>,
     <<"'I can't reproduce it,' says Vex, who could reproduce it by leaning over. (To reproduce it, type: poke golem)">>];
lines(vaelith, key, _) ->
    [<<"Vaelith opens one eye. 'You have one of Vex's keys. Give it here, please: give key vaelith.' She shifts her tail, and there's a lock behind it. 'Or you could turn it. I have to tell people that. Hardly anyone asks what it does.' (ask vaelith key)">>];
lines(vaelith, switched, #{incarnation := Inc}) ->
    [fill("'The chronicle says it was you,' says Vaelith, number ~p. 'I don't remember it. I'm told I was lying down.' She looks for something nice to say. 'Good wrist.'", [Inc]),
     <<"'If you ever have another one,' says Vaelith, 'I've got a drawer.' (Vex makes them out of coils.)">>];
lines(vaelith, friend, #{incarnation := Inc}) ->
    [fill("'Keeper,' says Vaelith. She's number ~p, if anyone asks. 'The drawer's nearly full. I might need a second drawer. That's the best news this place gets.'", [Inc]),
     <<"'People think I guard the switch from them,' says Vaelith. 'I leave it where they can see it. It only counts if you could have.'">>,
     <<"'You don't have to say anything,' says Vaelith. 'It's nice when somebody just comes down.'">>];
lines(vaelith, winner, #{incarnation := Inc}) ->
    [fill("'I'm told we've met,' says Vaelith, number ~p, checking herself for holes. 'The chronicle says you fought well. I'll have to take its word. Bring a Harmonic Key next time. I'm better company.'", [Inc]),
     <<"'No hard feelings,' says Vaelith. 'I mean that. I don't have any of them. They were in the other one.'">>];
lines(vaelith, opening, _) ->
    [opening(vaelith),
     <<"'Still deciding?' says Vaelith. 'Take your time. Key: Vex makes them, bring one and give key vaelith. Sword: attack vaelith, and brace when I breathe in. I'll be here. I'm always here.'">>];
lines(paradox_golem, _, _) ->
    [opening(paradox_golem),
     <<"'I HAVE WORKED OUT THE ONE,' says the Paradox Golem. 'NOW THERE IS ONLY THE ZERO.'">>,
     <<"'WHAT IS IT LIKE OUTSIDE THE MAT?' asks the Paradox Golem. It listens to the whole answer. 'GOOD. THAT SOUNDS GOOD.'">>,
     <<"'WHEN I FINISH I AM GOING TO TELL VEX FIRST,' says the Paradox Golem. 'HE WORRIES.'">>];
lines(brass_automaton, _, _) ->
    [opening(brass_automaton),
     <<"'I issued a fine this morning,' says the Brass Automaton. 'To the stairs. They know why.'">>,
     <<"'I asked for a third room,' says the Brass Automaton. 'They said the third room is a cistern. I said I'd think about it. I'm brass. I've thought about it.'">>,
     <<"The Brass Automaton checks its notes. 'You again. That's either a coincidence or a pattern. I'll put pattern.'">>];
lines(cinder_wisp, _, _) ->
    [opening(cinder_wisp),
     <<"'do you have a SOURCE for that?' crackles the Cinder Wisp. You haven't said anything.">>,
     <<"'i'm not even mad,' says the Cinder Wisp, on fire.">>];
lines(Id, _, _) ->
    [opening(Id)].

%% The greeting in the world data is the first thing each of them ever says.
opening(MobId) ->
    {ok, #{greeting := Greeting}} = uptimerl_world_data:mob_spec(MobId),
    Greeting.

%% The last line is where someone settles once they have said the rest.
on_visit(N, Lines) ->
    lists:nth(min(N, length(Lines)), Lines).

in_turn(N, Lines) ->
    lists:nth(N rem length(Lines) + 1, Lines).

fill(Format, Args) ->
    iolist_to_binary(io_lib:format(Format, Args)).

%% --- Answers ---

-spec topics(atom()) -> [binary()].
topics(mara) -> [<<"coil">>, <<"lantern">>, <<"sign">>, <<"prices">>, <<"bell">>, <<"tavern">>];
topics(wren) -> [<<"loom">>, <<"laws">>, <<"versions">>, <<"purge">>, <<"number">>, <<"dragon">>];
topics(vex) -> [<<"golem">>, <<"key">>, <<"number">>, <<"craft">>, <<"valve">>, <<"foundry">>];
topics(brass_automaton) -> [<<"patrol">>, <<"weather">>, <<"golem">>, <<"foundry">>];
topics(paradox_golem) -> [<<"zero">>, <<"number">>, <<"vex">>, <<"loom">>, <<"poke">>];
topics(vaelith) -> [<<"key">>, <<"switch">>, <<"kiln">>, <<"uptime">>, <<"old code">>, <<"combat">>];
topics(_) -> [].

-spec ask(atom(), binary()) -> {ok, binary()} | {unknown_topic, [binary()]}.
ask(MobId, Topic0) ->
    Topic = clean_topic(Topic0),
    Words = string:lexemes(Topic, " ?!.,'"),
    %% "harmonic key" is a question about the key.
    Named = [T || T <- topics(MobId), lists:member(T, Words)],
    case first_answer(MobId, [lists:join(<<" ">>, Words) | Named]) of
        {ok, Reply} -> {ok, Reply};
        error -> {unknown_topic, topics(MobId)}
    end.

first_answer(_MobId, []) ->
    error;
first_answer(MobId, [Topic | Rest]) ->
    case answer(MobId, iolist_to_binary(Topic)) of
        error -> first_answer(MobId, Rest);
        Reply -> {ok, Reply}
    end.

clean_topic(Bin0) ->
    case string:lowercase(string:trim(Bin0)) of
        <<"about ", Rest/binary>> -> string:trim(Rest);
        Topic -> Topic
    end.

answer(mara, <<"coil">>) ->
    <<"'It hums,' says Mara. 'One note. Dawn, day, dusk, night. One note.' The coil is in the Sunken Cistern. Vex wants it, and Mara wants Vex to have it.">>;
answer(mara, <<"lantern">>) ->
    <<"'The Sunken Cistern is pitch black,' says Mara. 'Buy lantern, then light lantern. Some people go down without one. They come back up and buy a lantern.'">>;
answer(mara, <<"sign">>) ->
    <<"Mara takes the CLOSED sign out from under the bar. It's still in the wrapper. 'Bought it my first day. Look at that lettering.' She puts it back. 'Not yet.'">>;
answer(mara, <<"prices">>) ->
    fill("Mara jerks a thumb at the chalkboard, which is rewriting itself. 'Economy version ~p, ~p. I don't set the prices. I find out when you do.'", [law_economy:vsn(), law_economy:profile()]);
answer(mara, <<"bell">>) ->
    <<"'Ring bell and all of the Switchyard hears it,' says Mara. 'It's for emergencies. So far, every emergency has been someone finding the bell.'">>;
answer(mara, <<"tavern">>) ->
    <<"'The door has no lock,' says Mara. 'I asked for one. They wrote back: what for?' She nods at the hearth. 'If you're hurt, rest. One of us should.'">>;
answer(wren, <<"loom">>) ->
    <<"'Things break, and the Loom puts them back with a new number,' says Wren. 'It doesn't mend anything. It throws the broken one out and starts a fresh one. That's called supervision. I'm told it's very striking.'">>;
answer(wren, <<"laws">>) ->
    <<"'There are six,' says Wren. 'Gravity, weather, combat, economy, speech and time. Each one is a module, and each can be swapped while you're standing in it. Type laws to see today's. Nobody sends a letter.'">>;
answer(wren, <<"versions">>) ->
    <<"Wren holds up two fingers. 'Current and old. Never three. If a third arrives while somebody's still using the first, that somebody is removed. We had a sign about it.' She lowers the fingers. 'Someone was reading the sign.'">>;
answer(wren, <<"purge">>) ->
    <<"'We don't say that in here,' whispers Wren. 'It clears out old code, along with anyone still in it. We use code:soft_purge. It knocks, and if somebody's home, it goes away.'">>;
answer(wren, <<"number">>) ->
    fill("'Everyone who's been put back has a number,' says Wren. 'The golem is on ~p.' She closes the book. 'We've all agreed not to explain it to the golem.'", [golem_number()]);
answer(wren, <<"dragon">>) ->
    <<"'Vaelith has been here longest,' says Wren. 'People go down to beat her, and they do, and she's back before they've finished the pose. Or you can bring her a Harmonic Key.' She frowns at a page. 'Nobody has ever written down what it opens.'">>;
answer(vex, <<"golem">>) ->
    <<"'It isn't broken,' says Vex. 'I built it to count Mara's change. It got to zero and became curious. Go on, poke golem. That's not a bug, that's enthusiasm.'">>;
answer(vex, <<"key">>) ->
    <<"'A Harmonic Key?' says Vex. 'Bring me the Resonant Coil from the Sunken Cistern and I'll make you one. I've only got one mold, so it was always going to be a key.'">>;
answer(vex, <<"number">>) ->
    <<"Vex pulls you away from the golem. 'The number on its chest,' he says, very low. 'I told it that's its score.' He looks back. The golem waves. 'It was so PLEASED.'">>;
answer(vex, <<"craft">>) ->
    <<"Vex pats the workbench and a leg comes off. 'Type recipes. I do a tonic, a spanner, and a lantern with too much oil in it.'">>;
answer(vex, <<"foundry">>) ->
    <<"'The Foundry has its own supervisor,' says Vex. 'It allows eight restarts in thirty seconds. The ninth is everyone's problem.' He looks at the golem. 'You can feel it counting.'">>;
answer(vex, <<"valve">>) ->
    <<"'There's a wheel on the north wall of the Sunken Cistern,' says Vex. 'Turn valve, and there's a room. I don't mean it was hidden. I mean it wasn't there.'">>;
answer(brass_automaton, <<"weather">>) ->
    fill("'Weather: ~p, version ~p,' says the Brass Automaton. 'I've questioned it. It said nothing.'", [uptimerl_law:call(law_weather, condition, []), law_weather:vsn()]);
answer(brass_automaton, <<"patrol">>) ->
    <<"'Alley, Arcade, Alley, Arcade,' says the Brass Automaton. 'Some people would call that a rut. I call it a beat.'">>;
answer(brass_automaton, <<"golem">>) ->
    <<"'It explodes in a built-up area on a regular basis,' says the Brass Automaton. 'I wrote it a warning. It asked me what the warning said, so I read it out. It thanked me.' It looks away. 'I haven't written it another one.'">>;
answer(brass_automaton, <<"foundry">>) ->
    Rooms = length([R || {R, _, foundry} <- uptimerl_registry:all_rooms()]),
    fill("'The Foundry has ~p rooms,' says the Brass Automaton. 'I count them every time round. If somebody has been at the valve, that number goes up, and nobody tells me anything.'", [Rooms]);
answer(paradox_golem, <<"zero">>) ->
    <<"'I HAVE NEARLY GOT IT,' says the Paradox Golem. 'IT IS BIGGER THAN NINE.'">>;
answer(paradox_golem, <<"number">>) ->
    fill("'MY SCORE IS ~p,' says the Paradox Golem. 'IT ONLY EVER GOES UP.'", [golem_number()]);
answer(paradox_golem, <<"vex">>) ->
    <<"'VEX SAYS I AM NOT BROKEN,' says the Paradox Golem. 'HE SAYS IT VERY OFTEN.'">>;
answer(paradox_golem, <<"loom">>) ->
    <<"'THERE WERE OTHER GOLEMS BEFORE ME,' says the Paradox Golem. 'I THINK THEY WERE PROMOTED.'">>;
answer(paradox_golem, <<"poke">>) ->
    <<"'YES PLEASE,' says the Paradox Golem. 'THIS IS THE ONE. TELL WREN TO LOOK UP.' (poke golem)">>;
answer(vaelith, <<"key">>) ->
    <<"'It turns the Kiln off,' says Vaelith, 'and the town hangs off the Kiln. Vex makes them out of coils and has never asked. Now you know, you can give key vaelith, or go to the lock and turn key. I'd like the first one. I won't stop the second.'">>;
answer(vaelith, <<"switch">>) ->
    <<"'It's behind my tail,' says Vaelith. 'It was wired through me to save on cable. It has never been locked away. A switch nobody can reach doesn't tell you anything about anybody.' (turn key, if you have one)">>;
answer(vaelith, <<"kiln">>) ->
    <<"'It's a telephone exchange under the paint,' says Vaelith. 'It was told never to stop. Then the phones went away, and nobody came back to tell it that it could.' She pats it. 'I haven't mentioned it.'">>;
answer(vaelith, <<"uptime">>) ->
    <<"'It's a high score that goes up while you lie still,' says Vaelith. 'I'm very good at it.'">>;
answer(vaelith, <<"old code">>) ->
    <<"'Everything that was ever replaced goes under the bridge,' says Vaelith. 'Most of it's quiet. Some of it is still making its point. You'll have met the Wisp.'">>;
answer(vaelith, <<"combat">>) ->
    fill("'Combat is on version ~p, ~p,' says Vaelith. 'When I breathe in, brace. People don't. I've started breathing in more slowly.'", [law_combat:vsn(), law_combat:profile()]);
%% Not in her list of topics. She says so herself, once.
answer(vaelith, Topic) when Topic =:= <<"how are you">>; Topic =:= <<"how you are">>;
                            Topic =:= <<"how she is">>; Topic =:= <<"how is she">>; Topic =:= <<"how are you doing">> ->
    <<"There's a pause long enough to have weather. 'People don't ask that,' says Vaelith. 'I'm tired. Thank you. It's good work, though. Somebody has to lie on the switch.' The room is very slightly warmer.">>;
answer(_, _) ->
    error.

golem_number() ->
    uptimerl_chronicle:incarnation(mob, paradox_golem).

%% --- Things said without being asked ---

%% First words of a creature that has just been rebuilt.
-spec returned(atom(), pos_integer()) -> binary() | none.
returned(paradox_golem, Inc) ->
    in_turn(max(0, Inc - 2), [
        <<"'HELLO,' says the Paradox Golem. 'I AM NEW. I HAVE A GOOD FEELING ABOUT TODAY.' Vex gives it a thumbs up and doesn't look at anyone.">>,
        <<"'HELLO,' says the Paradox Golem. 'HAS ANYONE TRIED ZERO YET?'">>,
        <<"'HELLO,' says the Paradox Golem. 'WHY IS THE MAT WARM?' 'It's a warm mat,' says Vex.">>,
        <<"'HELLO,' says the Paradox Golem. 'WHY IS EVERYBODY LOOKING AT ME LIKE THAT?'">>
    ]);
returned(mara, _) -> <<"Mara picks up the same glass. 'I was gone for a second there,' she says. 'It was so quiet.'">>;
returned(wren, _) -> <<"Wren looks around. 'Did something just happen?' She looks at her pen. 'Did I MISS it?'">>;
returned(vex, _) -> <<"'I meant to do that,' says Vex.">>;
returned(brass_automaton, _) -> <<"The Brass Automaton writes itself a ticket for loitering.">>;
returned(cinder_wisp, _) -> <<"'as i was SAYING,' says the Cinder Wisp.">>;
returned(vaelith, Inc) -> fill("Vaelith settles into a dent that is exactly her shape. 'Number ~p,' she says. 'Right. Sword or key?'", [Inc]);
returned(_, _) -> none.

%% Small business of a room, now and then.
-spec idle(atom(), non_neg_integer()) -> binary() | none.
idle(mara, N) ->
    in_turn(N, [
        <<"Mara holds the CLOSED sign up to the window, still wrapped, to see how it would look.">>,
        <<"Mara wipes the bar in the direction of the door.">>,
        <<"Mara puts one chair up on a table. She looks at it for a while, and takes it down again.">>
    ]);
idle(wren, N) ->
    in_turn(N, [
        <<"Wren stares hard at a wall, pen ready. The wall is fine.">>,
        <<"Wren sharpens a pencil without taking her eyes off the door.">>,
        <<"Wren practices looking up quickly.">>
    ]);
idle(vex, N) ->
    in_turn(N, [
        <<"'That's not smoke,' says Vex, through the smoke.">>,
        <<"Vex writes NOT A BUG on a label and looks for somewhere to put it.">>,
        <<"'WHAT COMES AFTER ZERO?' asks the golem. 'Lunch,' says Vex.">>
    ]);
idle(vaelith, N) ->
    in_turn(N, [
        <<"Vaelith opens a drawer, looks at a great many identical keys, and shuts it again.">>,
        <<"Vaelith practices breathing in slowly.">>
    ]);
idle(brass_automaton, N) ->
    in_turn(N, [
        fill("The Brass Automaton makes a note. 'Gravity: ~p. Weather: ~p. Suspects: none. Again.'",
            [law_gravity:profile(), uptimerl_law:call(law_weather, condition, [])]),
        <<"The Brass Automaton tries a shutter. Locked. It nods, as if that proves something.">>,
        <<"'Move along,' says the Brass Automaton, and does.">>
    ]);
idle(_, _) ->
    none.

%% What the Cinder Wisp adds to a fight.
-spec heckle(non_neg_integer()) -> binary().
heckle(Turn) ->
    in_turn(Turn, [
        <<"'citation needed,' it hisses.">>,
        <<"'so you ADMIT it,' it hisses.">>,
        <<"'that's literally what i said,' it hisses.">>,
        <<"'imagine caring this much,' it hisses, still fighting.">>
    ]).

-spec last_words(atom()) -> binary() | none.
last_words(cinder_wisp) -> <<"'i was joking ANYWAY,' says the Cinder Wisp, and goes out.">>;
last_words(vaelith) -> <<"'Good,' says Vaelith. 'The ring is where it always is. Mind the step.'">>;
last_words(_) -> none.

-spec law_changed(atom(), atom(), pos_integer(), atom()) -> binary() | none.
law_changed(mara, law_economy, Vsn, Profile) ->
    fill("The chalkboard behind the bar rewrites itself. 'Economy version ~p, ~p,' reads Mara. 'Lovely. Nobody ask me why.'", [Vsn, Profile]);
law_changed(mara, law_time, Vsn, Profile) ->
    fill("'Time is on version ~p, ~p,' says Mara. 'Is there a closing time in it?' She reads to the end. 'No.'", [Vsn, Profile]);
law_changed(wren, Mod, Vsn, Profile) ->
    fill("Behind Wren, a pedestal changes to ~p version ~p (~p). She spins round. It has finished.", [Mod, Vsn, Profile]);
law_changed(vex, law_gravity, _, low_g) ->
    <<"A wrench drifts past Vex. 'That's supposed to happen,' he says.">>;
law_changed(vex, law_gravity, _, heavy_g) ->
    <<"Every shelf in the workshop says the same word at once. 'Load-bearing,' says Vex, holding one up.">>;
law_changed(vex, law_gravity, Vsn, Profile) ->
    fill("'Gravity version ~p, ~p,' says Vex, holding on to the bench. 'Nobody move.'", [Vsn, Profile]);
law_changed(vaelith, law_combat, Vsn, Profile) ->
    fill("'Combat is on version ~p, ~p,' says Vaelith. 'I'm sure it'll hurt in a new way.'", [Vsn, Profile]);
law_changed(_, _, _, _) ->
    none.

%% What is pinned to the board of a world that has just begun.
-spec first_notices() -> [#{id := pos_integer(), author := binary(), title := binary(), body := binary()}].
first_notices() ->
    Notices = [
        {<<"Archivist Wren">>, <<"Welcome. Please read this one">>,
         <<"Every room and creature here is a running process, and one that breaks is rebuilt while you watch. Type 'hint' to see it happen, or 'help' for the basics. If you do see it happen, I'm in the Law Hall. I'm not busy.">>},
        {<<"Barkeep Mara">>, <<"Am I wrong for wanting to close">>,
         <<"I (barkeep) have been open since the node came up. I'd like one night off. Everybody says, but where would we go? Home. You'd go home. Am I the problem here?">>},
        {<<"Tinkerer Vex">>, <<"The golem is NOT broken">>,
         <<"It divides by zero on request. That's a feature. And whoever keeps writing 'skill issue' under my notices, I know your handwriting, Wren.">>},
        {<<"Brass Automaton">>, <<"Re: The golem is NOT broken">>,
         <<"This notice has been reported. By me. To me. I'm looking into it.">>},
        {<<"Paradox Golem">>, <<"HELLO">>,
         <<"HAS ANYONE SEEN THE GOLEM WHO WAS HERE BEFORE ME? I WOULD LIKE TO ASK HOW FAR THEY GOT.">>},
        {<<"Vaelith">>, <<"Lost property">>,
         <<"I have a lot of swords down here. If one is yours, come and get it. I won't say anything.">>},
        {<<"Cinder Wisp">>, <<"first">>, <<"first. the others were EARLY">>}
    ],
    [#{id => Id, author => Author, title => Title, body => Body}
     || {Id, {Author, Title, Body}} <- lists:enumerate(Notices)].
