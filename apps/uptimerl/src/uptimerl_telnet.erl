-module(uptimerl_telnet).

-include("uptimerl.hrl").

-export([
    new/0,
    greeting_negotiation/0,
    feed/2,
    size/1,
    ttype/1
]).

-export_type([state/0, event/0]).

-define(ASK_TTYPE, <<?TELNET_IAC, ?TELNET_SB, ?TELNET_OPT_TTYPE, 1, ?TELNET_IAC, ?TELNET_SE>>).

-type mode() ::
    data
    | cr
    | iac
    | iac_will
    | iac_wont
    | iac_do
    | iac_dont
    | sb
    | sb_iac.

-type state() :: #{
    mode := mode(),
    line := binary(),
    sub := binary(),
    width := pos_integer(),
    height := pos_integer(),
    ttype := binary(),
    ttypes_seen => non_neg_integer()
}.

-type event() ::
    {line, binary()}
    | {naws, pos_integer(), pos_integer()}
    | {ttype, binary()}
    | screen_reader.

-spec new() -> state().
new() ->
    #{
        mode => data,
        line => <<>>,
        sub => <<>>,
        width => ?DEFAULT_COLS,
        height => ?DEFAULT_ROWS,
        ttype => <<"unknown">>
    }.

-spec greeting_negotiation() -> binary().
greeting_negotiation() ->
    %% Politely offer NAWS (RFC 1073) and TTYPE (RFC 1091).
    %% Clients that ignore them default silently to 80x24 / unknown.
    <<?TELNET_IAC, ?TELNET_DO, ?TELNET_OPT_NAWS,
      ?TELNET_IAC, ?TELNET_DO, ?TELNET_OPT_TTYPE>>.

-spec size(state()) -> {pos_integer(), pos_integer()}.
size(#{width := W, height := H}) ->
    {W, H}.

-spec ttype(state()) -> binary().
ttype(#{ttype := T}) ->
    T.

-spec feed(binary(), state()) -> {[event()], binary(), state()}.
feed(Bin, State) when is_binary(Bin) ->
    feed_bytes(Bin, State, [], []).

feed_bytes(<<>>, State, EventsAcc, ReplyAcc) ->
    {lists:reverse(EventsAcc), iolist_to_binary(lists:reverse(ReplyAcc)), State};
feed_bytes(<<Byte, Rest/binary>>, #{mode := data} = State, Events, Replies) ->
    case Byte of
        ?TELNET_IAC ->
            feed_bytes(Rest, State#{mode := iac}, Events, Replies);
        $\r ->
            Line = maps:get(line, State),
            feed_bytes(Rest, State#{mode := cr, line := <<>>}, [{line, Line} | Events], Replies);
        $\n ->
            Line = maps:get(line, State),
            feed_bytes(Rest, State#{line := <<>>}, [{line, Line} | Events], Replies);
        8 ->
            feed_bytes(Rest, backspace(State), Events, Replies);
        127 ->
            feed_bytes(Rest, backspace(State), Events, Replies);
        B when B >= 32, B =< 126 ->
            feed_bytes(Rest, append_char(B, State), Events, Replies);
        $\t ->
            feed_bytes(Rest, append_char($\s, State), Events, Replies);
        _ ->
            %% Ignore other non-printable control characters
            feed_bytes(Rest, State, Events, Replies)
    end;
feed_bytes(<<Byte, Rest/binary>>, #{mode := cr} = State, Events, Replies) ->
    case Byte of
        $\n ->
            feed_bytes(Rest, State#{mode := data}, Events, Replies);
        0 ->
            %% RFC 854 NVT CR-NUL sequence
            feed_bytes(Rest, State#{mode := data}, Events, Replies);
        _ ->
            feed_bytes(<<Byte, Rest/binary>>, State#{mode := data}, Events, Replies)
    end;
feed_bytes(<<Byte, Rest/binary>>, #{mode := iac} = State, Events, Replies) ->
    case Byte of
        ?TELNET_IAC ->
            feed_bytes(Rest, State#{mode := data}, Events, Replies);
        ?TELNET_WILL ->
            feed_bytes(Rest, State#{mode := iac_will}, Events, Replies);
        ?TELNET_WONT ->
            feed_bytes(Rest, State#{mode := iac_wont}, Events, Replies);
        ?TELNET_DO ->
            feed_bytes(Rest, State#{mode := iac_do}, Events, Replies);
        ?TELNET_DONT ->
            feed_bytes(Rest, State#{mode := iac_dont}, Events, Replies);
        ?TELNET_SB ->
            feed_bytes(Rest, State#{mode := sb, sub := <<>>}, Events, Replies);
        _ ->
            %% 2-byte command (NOP, GA, AYT, etc.) consumed cleanly
            feed_bytes(Rest, State#{mode := data}, Events, Replies)
    end;
feed_bytes(<<Opt, Rest/binary>>, #{mode := iac_will} = State, Events, Replies) ->
    NewReplies =
        case Opt of
            ?TELNET_OPT_NAWS ->
                Replies;
            ?TELNET_OPT_TTYPE ->
                %% Request terminal type string: IAC SB TTYPE SEND(1) IAC SE
                [?ASK_TTYPE | Replies];
            _ ->
                [<<?TELNET_IAC, ?TELNET_DONT, Opt>> | Replies]
        end,
    feed_bytes(Rest, State#{mode := data}, Events, NewReplies);
feed_bytes(<<_Opt, Rest/binary>>, #{mode := iac_wont} = State, Events, Replies) ->
    feed_bytes(Rest, State#{mode := data}, Events, Replies);
feed_bytes(<<Opt, Rest/binary>>, #{mode := iac_do} = State, Events, Replies) ->
    NewReplies = [<<?TELNET_IAC, ?TELNET_WONT, Opt>> | Replies],
    feed_bytes(Rest, State#{mode := data}, Events, NewReplies);
feed_bytes(<<_Opt, Rest/binary>>, #{mode := iac_dont} = State, Events, Replies) ->
    feed_bytes(Rest, State#{mode := data}, Events, Replies);
feed_bytes(<<Byte, Rest/binary>>, #{mode := sb, sub := Sub} = State, Events, Replies) ->
    case Byte of
        ?TELNET_IAC ->
            feed_bytes(Rest, State#{mode := sb_iac}, Events, Replies);
        _ when byte_size(Sub) < 128 ->
            feed_bytes(Rest, State#{sub := <<Sub/binary, Byte>>}, Events, Replies);
        _ ->
            feed_bytes(Rest, State, Events, Replies)
    end;
feed_bytes(<<Byte, Rest/binary>>, #{mode := sb_iac, sub := Sub} = State, Events, Replies) ->
    case Byte of
        ?TELNET_SE ->
            {NewEvents, NewState} = handle_subneg(Sub, State#{mode := data, sub := <<>>}, Events),
            feed_bytes(Rest, NewState, NewEvents, ask_again(Sub, NewState) ++ Replies);
        ?TELNET_IAC ->
            %% RFC 1073 doubled 255 inside subnegotiation payload
            NextSub =
                case byte_size(Sub) < 128 of
                    true -> <<Sub/binary, ?TELNET_IAC>>;
                    false -> Sub
                end,
            feed_bytes(Rest, State#{mode := sb, sub := NextSub}, Events, Replies);
        _ ->
            feed_bytes(Rest, State#{mode := data, sub := <<>>}, Events, Replies)
    end.

handle_subneg(<<?TELNET_OPT_NAWS, W:16/big-unsigned-integer, H:16/big-unsigned-integer>>, State, Events) ->
    Width = clamp_dim(W, ?DEFAULT_COLS, 40, 160),
    Height = clamp_dim(H, ?DEFAULT_ROWS, 12, 80),
    {[{naws, Width, Height} | Events], State#{width := Width, height := Height}};
handle_subneg(<<?TELNET_OPT_TTYPE, 0, "MTTS ", Bits/binary>>, State, Events) ->
    %% https://tintin.mudhalla.net/protocols/mtts/ : bit 64 is a screen reader.
    Asked = State#{ttypes_seen => 3},
    try binary_to_integer(Bits) band 64 of
        0 -> {Events, Asked};
        _ -> {[screen_reader | Events], Asked}
    catch
        error:badarg -> {Events, Asked}
    end;
handle_subneg(<<?TELNET_OPT_TTYPE, 0, Raw/binary>>, State0, Events) ->
    State = State0#{ttypes_seen => maps:get(ttypes_seen, State0, 0) + 1},
    Clean = sanitize_ascii(Raw, 32),
    case Clean of
        <<>> -> {Events, State};
        _ -> {[{ttype, Clean} | Events], State#{ttype := Clean}}
    end;
handle_subneg(_Other, State, Events) ->
    {Events, State}.

%% A client names itself, then its terminal, then what it supports, one answer
%% for each request.
ask_again(<<?TELNET_OPT_TTYPE, 0, _/binary>>, #{ttypes_seen := N}) when N < 3 ->
    [?ASK_TTYPE];
ask_again(_, _) ->
    [].

sanitize_ascii(Bin, MaxLen) ->
    Bytes = [B || <<B>> <= Bin, B >= 32, B =< 126],
    list_to_binary(lists:sublist(Bytes, MaxLen)).

clamp_dim(0, Default, _Min, _Max) -> Default;
clamp_dim(Val, _Default, Min, _Max) when Val < Min -> Min;
clamp_dim(Val, _Default, _Min, Max) when Val > Max -> Max;
clamp_dim(Val, _Default, _Min, _Max) -> Val.

append_char(Byte, #{line := Line} = State) when byte_size(Line) < ?MAX_LINE_BYTES ->
    State#{line := <<Line/binary, Byte>>};
append_char(_Byte, State) ->
    State.

backspace(#{line := <<>>} = State) ->
    State;
backspace(#{line := Line} = State) ->
    PrefixLen = byte_size(Line) - 1,
    <<Prefix:PrefixLen/binary, _>> = Line,
    State#{line := Prefix}.
