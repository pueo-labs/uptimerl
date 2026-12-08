-module(uptimerl_world_data).

-export([
    regions/0,
    rooms/0,
    rooms_in_region/1,
    room_spec/1,
    loom_sanctum_spec/0,
    mobs/0,
    mobs_in_region/1,
    mob_spec/1,
    items/0,
    item_spec/1,
    find_item_id/1,
    recipes/0,
    find_recipe/1,
    help_text/1
]).

-spec regions() -> [#{id := atom(), name := binary(), intensity := pos_integer(), period := pos_integer()}].
regions() ->
    [
        #{id => switchyard, name => <<"The Switchyard">>, intensity => 10, period => 30},
        #{id => foundry, name => <<"The Foundry Quarter">>, intensity => 8, period => 30},
        #{id => cinder_vaults, name => <<"The Cinder Vaults">>, intensity => 6, period => 30}
    ].

-spec rooms() -> [map()].
rooms() ->
    [
        #{
            id => switchyard_gate,
            region => switchyard,
            title => <<"The Brass Gate">>,
            desc => <<"Wide basalt flagstones frame the main entry plaza of the Switchyard. Overhead, copper busbars hum with a low phosphor thrum. A tall Uptime Monolith stands beside the wooden Switchyard Noticeboard, recording every second this node has lived without a reboot.">>,
            exits => #{west => hearth_tavern, east => archive_hall, south => clockwork_alley, up => relay_tower},
            outdoor => true,
            dark => false,
            tags => [safe, plaza],
            fixtures => [<<"monolith">>, <<"board">>],
            items => [copper_dagger],
            coords => {0, 0, 0}
        },
        #{
            id => hearth_tavern,
            region => switchyard,
            title => <<"The Hearth and Relay Tavern">>,
            desc => <<"Warm amber lanterns hang from smoked cedar beams. A brass-hooded hearth crackles softly in the corner, and a polished Tavern Bell hangs above the counter. Travelers, tinkers, and fast-typing agents gather here between runs into the vaults.">>,
            exits => #{east => switchyard_gate},
            outdoor => false,
            dark => false,
            tags => [safe, hearth],
            fixtures => [<<"bell">>, <<"hearth">>],
            items => [phosphor_ale],
            coords => {-1, 0, 0}
        },
        #{
            id => archive_hall,
            region => switchyard,
            title => <<"The Law Hall">>,
            desc => <<"Quiet limestone arches shelter six brass Codex Pedestals arranged in a semicircle. Each tablet pulses faintly whenever a sysop hot-loads a new version of a world law, updating its engraved version stamp without a blink.">>,
            exits => #{west => switchyard_gate},
            outdoor => false,
            dark => false,
            tags => [safe, archive],
            fixtures => [<<"codex">>],
            items => [leather_apron],
            coords => {1, 0, 0}
        },
        #{
            id => relay_tower,
            region => switchyard,
            title => <<"The Relay Tower">>,
            desc => <<"An open-air copper watchtower rising directly above the Brass Gate. Wind sings through the guy-wires and the sky stretches wide overhead. A low stone parapet overlooks the Switchyard plaza far below; anything dropped over the parapet falls straight to the gate.">>,
            exits => #{down => switchyard_gate},
            outdoor => true,
            dark => false,
            tags => [safe, parapet, high],
            fixtures => [<<"parapet">>],
            items => [copper_rations],
            coords => {0, 0, 1}
        },
        #{
            id => clockwork_alley,
            region => foundry,
            title => <<"Clockwork Alley">>,
            desc => <<"Narrow cobblestones wind between iron-shuttered workshops. Steam pipes hiss along the eaves, and an iron grate in the pavement leads down into the flooded cistern below.">>,
            exits => #{north => switchyard_gate, west => tinker_workshop, east => market_arcade, down => sunken_cistern},
            outdoor => true,
            dark => false,
            tags => [foundry],
            fixtures => [<<"grate">>],
            items => [],
            coords => {0, 1, 0}
        },
        #{
            id => tinker_workshop,
            region => foundry,
            title => <<"The Tinker's Workshop">>,
            desc => <<"Shelves sag under brass gears, glass vacuum tubes, and coiled wire. A workbench glows under a green-shaded lamp. In the corner ticks an unsteady Paradox Golem bolted to a rubber mat; a warning sign reads: DO NOT POKE UNLESS STUDYING SUPERVISION.">>,
            exits => #{east => clockwork_alley},
            outdoor => false,
            dark => false,
            tags => [workshop],
            fixtures => [<<"workbench">>],
            items => [iron_wrench],
            coords => {-1, 1, 0}
        },
        #{
            id => market_arcade,
            region => foundry,
            title => <<"The Amber Arcade">>,
            desc => <<"A vaulted bazaar of brass stalls and hanging chalkboards whose numbers tick automatically whenever law_economy shifts. A set of calibrated Gravity Scales sits in the center aisle, and a heavy basalt stairwell descends south toward the Cinder Vaults.">>,
            exits => #{west => clockwork_alley, south => ash_stair},
            outdoor => false,
            dark => false,
            tags => [market],
            fixtures => [<<"scales">>],
            items => [lamp_oil],
            coords => {1, 1, 0}
        },
        #{
            id => sunken_cistern,
            region => foundry,
            title => <<"The Sunken Cistern">>,
            desc => <<"An echoing vaulted reservoir beneath Clockwork Alley. Knee-deep dark water laps against mossy pillars, and every spoken word bounces back from the wet masonry. On a dry copper ledge gleams a Resonant Coil.">>,
            exits => #{up => clockwork_alley},
            outdoor => false,
            dark => true,
            tags => [echo, dark, underground],
            fixtures => [<<"valve">>],
            items => [resonant_coil],
            coords => {0, 1, -1}
        },
        #{
            id => ash_stair,
            region => cinder_vaults,
            title => <<"The Ash Stair">>,
            desc => <<"Steep basalt steps dusted with warm grey ash spiral downward from the Amber Arcade into the subterranean heat of the Cinder Vaults. Under heavy gravity, every step feels twice as steep.">>,
            exits => #{north => market_arcade, down => obsidian_bridge},
            outdoor => false,
            dark => false,
            tags => [vaults, steep],
            fixtures => [],
            items => [brass_vest],
            coords => {1, 2, 0}
        },
        #{
            id => obsidian_bridge,
            region => cinder_vaults,
            title => <<"The Obsidian Span">>,
            desc => <<"A narrow bridge of black volcanic glass arches over the Chasm of Old Code, where purged memories drift like faint green sparks far below. Hot drafts tug at cloaks and lanterns alike.">>,
            exits => #{up => ash_stair, south => ember_antechamber},
            outdoor => true,
            dark => false,
            tags => [vaults, bridge],
            fixtures => [],
            items => [],
            coords => {1, 2, -1}
        },
        #{
            id => ember_antechamber,
            region => cinder_vaults,
            title => <<"The Ember Antechamber">>,
            desc => <<"Fluted iron pillars glow dull amber around floor vents that breathe furnace air. Mounted beside the southern archway is a scorched Brass Plaque bolted straight into the stone.">>,
            exits => #{north => obsidian_bridge, south => dragon_lair},
            outdoor => false,
            dark => false,
            tags => [vaults],
            fixtures => [<<"plaque">>],
            items => [relay_blade],
            coords => {1, 3, -1}
        },
        #{
            id => dragon_lair,
            region => cinder_vaults,
            title => <<"The Furnace Crown">>,
            desc => <<"A vast domed kiln ringed with cooling coils and heaps of brass relay casings. At the center rests Vaelith, the Old Dragon, her scales ticking softly like cooling iron as she watches the Loom hold the world together.">>,
            exits => #{north => ember_antechamber},
            outdoor => false,
            dark => false,
            tags => [vaults, lair],
            fixtures => [<<"kiln">>],
            items => [],
            coords => {1, 4, -1}
        }
    ].

-spec rooms_in_region(atom()) -> [map()].
rooms_in_region(Region) ->
    [R || R = #{region := Reg} <- rooms(), Reg =:= Region].

-spec room_spec(atom()) -> {ok, map()} | error.
room_spec(Id) ->
    case [R || R = #{id := RId} <- rooms(), RId =:= Id] of
        [Spec] -> {ok, Spec};
        [] -> error
    end.

-spec loom_sanctum_spec() -> map().
loom_sanctum_spec() ->
    #{
        id => loom_sanctum,
        region => foundry,
        title => <<"The Loom Sanctum">>,
        desc => <<"A secret octagonal vault revealed behind the Whispering Valve. Copper waveguides converge on a suspended crystal bench humming with live BEAM telemetry. An etched Observatory Console displays scheduler heartbeat and memory lines without a single flicker.">>,
        exits => #{south => sunken_cistern},
        outdoor => false,
        dark => false,
        tags => [sanctum, echo, underground],
        fixtures => [<<"observatory">>],
        items => [prism_of_two_versions],
        coords => {0, 0, -1}
    }.

-spec mobs() -> [map()].
mobs() ->
    [
        #{
            id => mara,
            name => <<"Barkeep Mara">>,
            keywords => [<<"mara">>, <<"barkeep">>],
            region => switchyard,
            home => hearth_tavern,
            patrol => [],
            role => merchant,
            hostile => false,
            max_hp => 40,
            attack => 4,
            armor => 2,
            shop => [brass_lantern, lamp_oil, phosphor_ale, copper_rations, relay_blade],
            greeting => <<"Mara polishes a green glass mug. 'Welcome to the Hearth. Type list to browse supplies, or grab a lantern if you are heading down into the Sunken Cistern for a resonant coil.'">>,
            desc => <<"Barkeep Mara keeps the Hearth running smoothly regardless of what the sysop does to gravity or prices.">>
        },
        #{
            id => wren,
            name => <<"Archivist Wren">>,
            keywords => [<<"wren">>, <<"archivist">>],
            region => switchyard,
            home => archive_hall,
            patrol => [],
            role => archivist,
            hostile => false,
            max_hp => 35,
            attack => 3,
            armor => 2,
            shop => [],
            greeting => <<"Archivist Wren adjusts her brass spectacles. 'Every law here is a live module. Type laws or read codex to inspect them, or witness a live crash or law shift and report back to me for an Uptime Scroll.'">>,
            desc => <<"Archivist Wren records every hot-loaded law and supervised reconstruction in the Law Hall.">>
        },
        #{
            id => vex,
            name => <<"Tinkerer Vex">>,
            keywords => [<<"vex">>, <<"tinkerer">>, <<"tinker">>],
            region => foundry,
            home => tinker_workshop,
            patrol => [],
            role => tinker,
            hostile => false,
            max_hp => 45,
            attack => 5,
            armor => 3,
            shop => [],
            greeting => <<"Tinkerer Vex peers over a soldering iron. 'Bring me a Resonant Coil from the Sunken Cistern and I will forge you a Harmonic Key for the vaults. And watch out for the Paradox Golem if you poke it.'">>,
            desc => <<"Tinkerer Vex builds harmonic relays and studies supervised recovery using the workshop golem.">>
        },
        #{
            id => brass_automaton,
            name => <<"Brass Automaton">>,
            keywords => [<<"automaton">>, <<"brass">>],
            region => foundry,
            home => clockwork_alley,
            patrol => [clockwork_alley, market_arcade],
            role => patrol,
            hostile => false,
            max_hp => 30,
            attack => 4,
            armor => 4,
            shop => [],
            greeting => <<"The Brass Automaton clicks softly: 'Switchyard conduits nominal. Foundry patrol active.'">>,
            desc => <<"A gleaming clockwork sentinel pacing steadily between Clockwork Alley and the Amber Arcade.">>
        },
        #{
            id => paradox_golem,
            name => <<"Paradox Golem">>,
            keywords => [<<"golem">>, <<"paradox">>],
            region => foundry,
            home => tinker_workshop,
            patrol => [],
            role => golem,
            hostile => false,
            max_hp => 25,
            attack => 2,
            armor => 5,
            shop => [],
            greeting => <<"The Paradox Golem vibrates at an alarming pitch. 'DIVIDE BY ZERO? POKE ME TO TEST THE LOOM.'">>,
            desc => <<"A jittery brass-and-slate construct wired to divide by zero when poked, demonstrating supervised recovery.">>
        },
        #{
            id => cinder_wisp,
            name => <<"Cinder Wisp">>,
            keywords => [<<"wisp">>, <<"cinder">>],
            region => cinder_vaults,
            home => obsidian_bridge,
            patrol => [obsidian_bridge, ember_antechamber],
            role => hostile,
            hostile => true,
            max_hp => 18,
            attack => 6,
            armor => 1,
            loot => ember_shard,
            shop => [],
            greeting => <<"The Cinder Wisp crackles with amber sparks and darts closer!">>,
            desc => <<"A volatile ribbon of hot ash and amber static patrolling the upper Cinder Vaults.">>
        },
        #{
            id => vaelith,
            name => <<"Vaelith, the Old Dragon">>,
            keywords => [<<"vaelith">>, <<"dragon">>],
            region => cinder_vaults,
            home => dragon_lair,
            patrol => [],
            role => dragon,
            hostile => false,
            max_hp => 42,
            attack => 9,
            armor => 3,
            loot => signet_of_uptime,
            shop => [],
            greeting => <<"Vaelith opens one amber eye. 'Another traveler under the Loom. Bring me a Harmonic Key if you seek peace, or draw steel if you wish to test law_combat.'">>,
            desc => <<"An ancient brass-scaled dragon who has endured every upgrade and reconstruction since the Kiln first lit.">>
        }
    ].

-spec mobs_in_region(atom()) -> [map()].
mobs_in_region(Region) ->
    [M || M = #{region := Reg} <- mobs(), Reg =:= Region].

-spec mob_spec(atom()) -> {ok, map()} | error.
mob_spec(Id) ->
    case [M || M = #{id := MId} <- mobs(), MId =:= Id] of
        [Spec] -> {ok, Spec};
        [] -> error
    end.

-spec items() -> #{atom() => map()}.
items() ->
    #{
        copper_dagger => #{
            id => copper_dagger,
            name => <<"copper dagger">>,
            keywords => [<<"dagger">>, <<"copper dagger">>],
            weight => 2,
            slot => weapon,
            power => 6,
            value => 10,
            desc => <<"A short copper-hilted blade etched with relay marks (+6 attack).">>
        },
        iron_wrench => #{
            id => iron_wrench,
            name => <<"iron wrench">>,
            keywords => [<<"wrench">>, <<"iron wrench">>],
            weight => 4,
            slot => weapon,
            power => 8,
            value => 16,
            desc => <<"A heavy Foundry spanner equally handy on bolts and wisps (+8 attack).">>
        },
        relay_blade => #{
            id => relay_blade,
            name => <<"relay blade">>,
            keywords => [<<"blade">>, <<"relay blade">>, <<"sword">>],
            weight => 5,
            slot => weapon,
            power => 12,
            value => 35,
            desc => <<"A finely balanced phosphor-steel saber tuned for the Cinder Vaults (+12 attack).">>
        },
        leather_apron => #{
            id => leather_apron,
            name => <<"leather apron">>,
            keywords => [<<"apron">>, <<"leather apron">>],
            weight => 3,
            slot => armor,
            power => 2,
            value => 12,
            desc => <<"Sturdy workshop leather that shrugs off sparks (+2 armor).">>
        },
        brass_vest => #{
            id => brass_vest,
            name => <<"brass vest">>,
            keywords => [<<"vest">>, <<"brass vest">>],
            weight => 6,
            slot => armor,
            power => 5,
            value => 30,
            desc => <<"Riveted brass plates built to absorb dragon heat (+5 armor).">>
        },
        brass_lantern => #{
            id => brass_lantern,
            name => <<"brass lantern">>,
            keywords => [<<"lantern">>, <<"brass lantern">>],
            weight => 2,
            slot => light,
            power => 1,
            fuel => 20,
            value => 15,
            desc => <<"A sturdy oil lantern. Use 'light lantern' to illuminate dark chambers like the Sunken Cistern.">>
        },
        lamp_oil => #{
            id => lamp_oil,
            name => <<"lamp oil">>,
            keywords => [<<"oil">>, <<"lamp oil">>],
            weight => 1,
            slot => consumable,
            effect => {refill_lantern, 15},
            value => 8,
            desc => <<"A tin flask of refined lamp oil. Use 'use oil' to top up your brass lantern (+15 fuel).">>
        },
        phosphor_ale => #{
            id => phosphor_ale,
            name => <<"phosphor ale">>,
            keywords => [<<"ale">>, <<"phosphor ale">>],
            weight => 1,
            slot => consumable,
            effect => {heal, 15},
            value => 6,
            desc => <<"Warm amber-tinted tavern ale that restores 15 vigor when drunk ('use ale').">>
        },
        copper_rations => #{
            id => copper_rations,
            name => <<"copper rations">>,
            keywords => [<<"rations">>, <<"copper rations">>],
            weight => 1,
            slot => consumable,
            effect => {heal, 10},
            value => 5,
            desc => <<"Crisp oatcakes wrapped in foil; restores 10 vigor ('use rations').">>
        },
        resonant_coil => #{
            id => resonant_coil,
            name => <<"resonant coil">>,
            keywords => [<<"coil">>, <<"resonant coil">>],
            weight => 3,
            slot => quest,
            value => 25,
            desc => <<"A humming copper winding recovered from the Sunken Cistern. Tinkerer Vex can forge it into a Harmonic Key.">>
        },
        harmonic_key => #{
            id => harmonic_key,
            name => <<"harmonic key">>,
            keywords => [<<"key">>, <<"harmonic key">>],
            weight => 1,
            slot => quest,
            value => 50,
            desc => <<"A tuning-fork brass key forged by Tinkerer Vex. Vaelith respects its resonance.">>
        },
        uptime_scroll => #{
            id => uptime_scroll,
            name => <<"uptime scroll">>,
            keywords => [<<"scroll">>, <<"uptime scroll">>],
            weight => 1,
            slot => trinket,
            power => 2,
            value => 40,
            desc => <<"A signed scroll from Archivist Wren certifying that you witnessed the Loom in action (+2 armor when equipped).">>
        },
        ember_shard => #{
            id => ember_shard,
            name => <<"ember shard">>,
            keywords => [<<"shard">>, <<"ember shard">>],
            weight => 1,
            slot => trinket,
            power => 3,
            value => 20,
            desc => <<"A glowing fragment dropped by a Cinder Wisp.">>
        },
        signet_of_uptime => #{
            id => signet_of_uptime,
            name => <<"signet of uptime">>,
            keywords => [<<"signet">>, <<"signet of uptime">>],
            weight => 1,
            slot => trinket,
            power => 4,
            value => 100,
            desc => <<"Vaelith's brass ring marking its bearer as a Keeper of the Loom (+4 armor). Unlocks 'attune <law> <preset>' in the Law Hall.">>
        },
        prism_of_two_versions => #{
            id => prism_of_two_versions,
            name => <<"prism of two versions">>,
            keywords => [<<"prism">>, <<"prism of two versions">>],
            weight => 1,
            slot => trinket,
            power => 5,
            value => 90,
            desc => <<"A split quartz lens showing current and old bytecode side by side (+5 armor when equipped).">>
        },
        phosphor_tonic => #{
            id => phosphor_tonic,
            name => <<"phosphor tonic">>,
            keywords => [<<"tonic">>, <<"phosphor tonic">>],
            weight => 1,
            slot => consumable,
            effect => {tonic, 30, 3},
            value => 28,
            desc => <<"Alchemical brew crafted at Tinker's Workbench: restores full vigor and grants +3 attack boost.">>
        },
        resonance_spanner => #{
            id => resonance_spanner,
            name => <<"resonance spanner">>,
            keywords => [<<"spanner">>, <<"resonance spanner">>],
            weight => 4,
            slot => weapon,
            power => 11,
            value => 42,
            desc => <<"An ember-tuned Foundry spanner forged at the workbench (+11 attack).">>
        }
    }.

-spec recipes() -> [map()].
recipes() ->
    [
        #{
            id => phosphor_tonic,
            name => <<"phosphor tonic">>,
            keywords => [<<"tonic">>, <<"phosphor tonic">>, <<"phosphor_tonic">>],
            ingredients => [phosphor_ale, ember_shard],
            output => phosphor_tonic,
            desc => <<"phosphor ale + ember shard -> restores full vigor and grants +3 attack">>
        },
        #{
            id => resonance_spanner,
            name => <<"resonance spanner">>,
            keywords => [<<"spanner">>, <<"resonance spanner">>, <<"resonance_spanner">>],
            ingredients => [iron_wrench, ember_shard],
            output => resonance_spanner,
            desc => <<"iron wrench + ember shard -> +11 attack weapon">>
        },
        #{
            id => overcharged_lantern,
            name => <<"overcharged lantern">>,
            keywords => [<<"lantern">>, <<"overcharged lantern">>, <<"overcharged_lantern">>],
            ingredients => [lamp_oil],
            requires_lantern => true,
            output => lantern_overcharge,
            desc => <<"lamp oil (while holding brass lantern) -> overcharges lantern to 40 oil">>
        }
    ].

-spec find_recipe(binary()) -> {ok, map()} | error.
find_recipe(Query0) ->
    Query = string:lowercase(string:trim(Query0)),
    Matches = [
        R || R = #{name := Name, keywords := Kws} <- recipes(),
        Query =:= string:lowercase(Name) orelse
        lists:member(Query, Kws) orelse
        string:find(string:lowercase(Name), Query) =/= nomatch
    ],
    case Matches of
        [First | _] -> {ok, First};
        [] -> error
    end.

-spec item_spec(atom()) -> {ok, map()} | error.
item_spec(Id) ->
    maps:find(Id, items()).

-spec find_item_id(binary()) -> {ok, atom()} | error.
find_item_id(Query0) ->
    Query = string:lowercase(string:trim(Query0)),
    case Query of
        <<>> -> error;
        _ ->
            All = maps:to_list(items()),
            Matches = [
                Id || {Id, #{name := Name, keywords := Kws}} <- All,
                Query =:= string:lowercase(Name) orelse
                Query =:= atom_to_binary(Id, utf8) orelse
                lists:member(Query, Kws) orelse
                string:find(string:lowercase(Name), Query) =/= nomatch
            ],
            case Matches of
                [First | _] -> {ok, First};
                [] -> error
            end
    end.

-spec help_text(binary()) -> binary().
help_text(<<"agents">>) ->
    <<
      "AGENTS GUIDE (Plain-Text Telnet Grammar)\r\n"
      "----------------------------------------\r\n"
      "Humans and agents share the exact same telnet port and commands.\r\n"
      "1. Protocol: send one ASCII command per line terminated by \\n or \\r\\n.\r\n"
      "   You may chain up to 8 commands with ';' (example: w; buy lantern; light lantern).\r\n"
      "2. Output format: send 'theme plain' and 'mode compact' for zero ANSI codes\r\n"
      "   and crisp single-line tags: ROOM:, DESC:, EXITS:, FIXTURES:, ITEMS:, MOBS:, PLAYERS:.\r\n"
      "3. Navigation: n, s, e, w, u, d (or north..down), look, map, where.\r\n"
      "4. Quests (full playable loop):\r\n"
      "   - Tavern Quest: from switchyard_gate go west (hearth_tavern), 'talk mara',\r\n"
      "     'buy lantern', 'light lantern', go e; s; d (sunken_cistern), 'get coil',\r\n"
      "     go u; w (tinker_workshop), 'give coil vex' -> receives harmonic key.\r\n"
      "   - Witness the Seam: go e; n; e (archive_hall), 'talk wren', then in\r\n"
      "     tinker_workshop run 'poke golem' to trigger a real supervisor restart,\r\n"
      "     and return to 'talk wren' -> receives uptime scroll.\r\n"
      "   - Furnace Crown: from market_arcade go s; d; s; s (dragon_lair), then\r\n"
      "     either 'give key vaelith' (appease) or 'attack vaelith' (combat).\r\n"
      "5. Clean exit: send 'quit'. Your session exits normal and is never restarted.\r\n"
    >>;
help_text(<<"laws">>) ->
    <<
      "LIVE LAWS\r\n"
      "---------\r\n"
      "World physics live in six stateless Erlang modules:\r\n"
      "  law_gravity  - fall damage, apparent weight, carry limit\r\n"
      "  law_weather  - outdoor weather, visibility, ambient lines\r\n"
      "  law_combat   - strike rolls, criticals, flee odds, dragon breath\r\n"
      "  law_economy  - merchant buy/sell multipliers\r\n"
      "  law_speech   - echoes and shout reach\r\n"
      "  law_time     - day/night phase and lantern burn rate\r\n"
      "Use 'laws' to list active versions, 'inspect <law>' for details, and\r\n"
      "'loom' to inspect supervised BEAM processes in your current region.\r\n"
    >>;
help_text(<<"quests">>) ->
    <<
      "QUESTS\r\n"
      "------\r\n"
      "1. The Barkeep's Delivery (Tavern Quest): Talk to Mara in Hearth Tavern,\r\n"
      "   light a brass lantern, fetch the Resonant Coil from the Sunken Cistern,\r\n"
      "   and give it to Tinkerer Vex to forge the Harmonic Key.\r\n"
      "2. Witness the Seam: Talk to Archivist Wren in the Law Hall, then witness\r\n"
      "   a live supervisor reconstruction (try 'poke golem' in Tinker's Workshop)\r\n"
      "   or a live law upgrade, and report back to Wren.\r\n"
      "3. The Furnace Crown: Descend into the Cinder Vaults and face Vaelith the\r\n"
      "   Old Dragon by combat or by presenting the Harmonic Key.\r\n"
      "Type 'quests' to check your current progress.\r\n"
    >>;
help_text(_) ->
    <<
      "UPTIMERL COMMANDS\r\n"
      "-----------------\r\n"
      "Move:      n, s, e, w, u, d, look (l), exits, map [world], where\r\n"
      "Social:    say <msg> ('), emote <act> (:), shout <msg>, tell <player> <msg>,\r\n"
      "           reply <msg> (r), follow <player>, unfollow, who\r\n"
      "Board:     board, post <title> | <body>, read <id|monolith|codex|plaque|observatory>\r\n"
      "Items:     inventory (i), get (g), drop <item> [parapet], examine (ex),\r\n"
      "           compare <item>, equip (eq), unequip <slot>, use <item>,\r\n"
      "           light <item>, extinguish <item>, weigh <item>\r\n"
      "Craft/Fix: recipes, craft <item>, turn valve, poke <mob>, ring bell, rest\r\n"
      "NPC/Fight: talk <mob>, give <item> <mob|player>, list, buy <item>, sell <item>,\r\n"
      "           attack <mob>, flee, status, quests, deeds\r\n"
      "World/OTP: uptime, chronicle, laws, inspect <law>, attune <law> <preset>,\r\n"
      "           loom, beam, weather\r\n"
      "Terminal:  theme <plain|green|amber>, mode <standard|compact>,\r\n"
      "           alias [name expansion], unalias <name>, history, !!, quit\r\n"
      "Topics:    help agents | help laws | help quests\r\n"
    >>.
