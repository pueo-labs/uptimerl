-module(uptimerl_line_sup).

%% Supervises per-connection line processes separately from uptimerl_session_sup.
%% A line owns the TCP/TLS socket so an abnormal session crash or a restart of
%% uptimerl_session_sup rebuilds the player's session without dropping the socket.

-behaviour(supervisor).

-export([
    start_link/0,
    child_spec/0,
    start_line/2,
    attach_upgrade/0,
    detach_downgrade/0,
    init/1
]).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

-spec child_spec() -> supervisor:child_spec().
child_spec() ->
    #{
        id => ?MODULE,
        start => {?MODULE, start_link, []},
        restart => permanent,
        shutdown => infinity,
        type => supervisor,
        modules => [?MODULE]
    }.

-spec start_line(uptimerl_transport:mode(), uptimerl_transport:socket()) ->
    {ok, pid()} | {error, term()}.
start_line(Mode, Socket) ->
    supervisor:start_child(?MODULE, [Mode, Socket]).

-spec attach_upgrade() -> ok.
attach_upgrade() ->
    case whereis(?MODULE) of
        Pid when is_pid(Pid) ->
            ok;
        undefined ->
            case supervisor:start_child(uptimerl_sup, child_spec()) of
                {ok, _} -> ok;
                {error, {already_started, _}} -> ok;
                {error, already_present} ->
                    case supervisor:restart_child(uptimerl_sup, ?MODULE) of
                        {ok, _} -> ok;
                        {error, running} -> ok
                    end
            end
    end.

-spec detach_downgrade() -> ok.
detach_downgrade() ->
    _ = supervisor:terminate_child(uptimerl_sup, ?MODULE),
    _ = supervisor:delete_child(uptimerl_sup, ?MODULE),
    ok.

-spec init([]) -> {ok, {supervisor:sup_flags(), [supervisor:child_spec()]}}.
init([]) ->
    SupFlags = #{
        strategy => simple_one_for_one,
        intensity => 20,
        period => 30
    },
    ChildSpec = #{
        id => uptimerl_line,
        start => {uptimerl_line, start_link, []},
        restart => temporary,
        shutdown => 5000,
        type => worker,
        modules => [uptimerl_line]
    },
    {ok, {SupFlags, [ChildSpec]}}.
