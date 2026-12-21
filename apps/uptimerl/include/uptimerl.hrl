-ifndef(UPTIMERL_HRL).
-define(UPTIMERL_HRL, true).

%% Telnet RFC 854 / RFC 1073 byte constants
-define(TELNET_SE,   240).
-define(TELNET_NOP,  241).
-define(TELNET_GA,   249).
-define(TELNET_SB,   250).
-define(TELNET_WILL, 251).
-define(TELNET_WONT, 252).
-define(TELNET_DO,   253).
-define(TELNET_DONT, 254).
-define(TELNET_IAC,  255).

-define(TELNET_OPT_NAWS,  31).
-define(TELNET_OPT_TTYPE, 24).

-define(DEFAULT_COLS, 80).
-define(DEFAULT_ROWS, 24).
-define(MAX_LINE_BYTES, 512).
-define(MAX_CHAIN_CMDS, 8).

-define(DEFAULT_LISTEN_IP, {127, 0, 0, 1}).
-define(DEFAULT_LISTEN_PORT, 4000).
-define(START_ROOM, switchyard_gate).
-define(MAX_BOARD_POSTS, 100).

-endif.
