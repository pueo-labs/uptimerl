-module(uptimerl_app).

-behaviour(application).

-export([start/2, stop/1]).

-spec start(application:start_type(), term()) -> {ok, pid()} | {error, term()}.
start(_StartType, _StartArgs) ->
    case uptimerl_config:load() of
        {ok, _} ->
            ok = uptimerl_log:install(),
            ok = uptimerl_chronicle:mark_boot(),
            maybe
                {ok, Pid} ?= uptimerl_sup:start_link(),
                ok = uptimerl_chronicle:opened(),
                {ok, Pid}
            end;
        {error, Msg} ->
            logger:error("uptimerl did not start. ~ts", [Msg]),
            {error, {setup, Msg}}
    end.

-spec stop(term()) -> ok.
stop(_State) ->
    uptimerl_log:uninstall().
