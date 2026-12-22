-module(uptimerl_presence).

%% The one path that moves a session between rooms.
%%
%% The registry entry is the commit point. Rooms hold a copy of it, and a room
%% that restarts rebuilds that copy from the registry. So the order is:
%%
%%   1. probe the destination, which changes nothing when it is unavailable
%%   2. commit the new room in the registry
%%   3. enter the destination, which is idempotent
%%   4. leave the source
%%
%% A room that crashes after step 2 comes back reading the committed location.
%% A room that is only slow handles the enter or leave already in its mailbox.
%% Either way the session ends up in exactly one room. Followers are notified by
%% the caller after move/3 returns, so they only ever see a committed move.

-export([move/3, move/4]).

-type step() :: probed | committed | entered | left.

-spec move(binary(), atom(), atom()) -> {ok, map()} | {error, term()}.
move(Name, From, Dest) ->
    move(Name, From, Dest, fun(_Step) -> ok end).

%% OnStep runs after each step so tests can crash rooms at exact boundaries.
-spec move(binary(), atom(), atom(), fun((step()) -> term())) -> {ok, map()} | {error, term()}.
move(_Name, Here, Here, _OnStep) ->
    %% Leaving would undo the entering, and the room would forget this player.
    uptimerl_room:info(Here);
move(Name, From, Dest, OnStep) ->
    case uptimerl_room:info(Dest) of
        {ok, Meta} ->
            _ = OnStep(probed),
            ok = uptimerl_registry:update_session_room(Name, Dest),
            _ = OnStep(committed),
            _ = uptimerl_room:enter(Dest, Name, self()),
            _ = OnStep(entered),
            ok = uptimerl_room:leave(From, Name),
            _ = OnStep(left),
            {ok, Meta};
        {error, _} = Err ->
            Err
    end.
