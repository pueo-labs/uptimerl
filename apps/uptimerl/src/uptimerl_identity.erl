-module(uptimerl_identity).

%% Local trust bootstrap for one machine. create/1 makes a server certificate
%% for localhost and the trust anchor that signed it. The anchor's private key
%% is never written, so the anchor cannot sign for any other server.

-include_lib("public_key/include/public_key.hrl").

-export([files/1, create/1, create_ssh/1, public/1, complete/1]).

-define(VALID_DAYS, 730).

-spec files(file:filename()) -> #{ca := string(), cert := string(), key := string()}.
files(Dir) ->
    #{
        ca => filename:join(Dir, "ca.pem"),
        cert => filename:join(Dir, "server.pem"),
        key => filename:join(Dir, "server-key.pem")
    }.

%% Refuses to replace anything: a client that no longer trusts the server must
%% be a visible problem, not something a second run papers over.
-spec create(file:filename()) -> {ok, map()} | {error, {already_exists, string()} | file:posix()}.
create(Dir) ->
    #{ca := Ca, cert := Cert, key := Key} = Files = files(Dir),
    case [F || F <- [Ca, Cert, Key], filelib:is_file(F)] of
        [Existing | _] ->
            {error, {already_exists, Existing}};
        [] ->
            {CaPem, CertPem, KeyPem} = generate(),
            maybe
                ok ?= filelib:ensure_path(Dir),
                ok ?= write_private(Key, KeyPem),
                ok ?= file:write_file(Cert, CertPem, [exclusive]),
                ok ?= file:write_file(Ca, CaPem, [exclusive]),
                {ok, Files}
            end
    end.

%% The host key for the ssh profile, in files named as OpenSSH names them.
-spec create_ssh(file:filename()) ->
    {ok, #{key := string(), pub := string()}} | {error, {already_exists, string()} | file:posix()}.
create_ssh(Dir) ->
    Key = filename:join(Dir, "ssh_host_ed25519_key"),
    Pub = Key ++ ".pub",
    case [F || F <- [Key, Pub], filelib:is_file(F)] of
        [Existing | _] ->
            {error, {already_exists, Existing}};
        [] ->
            Private = public_key:generate_key({namedCurve, ed25519}),
            maybe
                ok ?= filelib:ensure_path(Dir),
                ok ?= write_private(Key, public_key:pem_encode([public_key:pem_entry_encode('PrivateKeyInfo', Private)])),
                ok ?= file:write_file(Pub, ssh_file:encode([{public(Private), [{comment, "uptimerl"}]}], openssh_key), [exclusive]),
                {ok, #{key => Key, pub => Pub}}
            end
    end.

-spec public(public_key:private_key()) -> public_key:public_key().
public(#'ECPrivateKey'{parameters = Curve, publicKey = Point}) ->
    {#'ECPoint'{point = Point}, Curve}.

%% The usual file format for an Ed25519 key leaves out the public half.
-spec complete(public_key:private_key()) -> public_key:private_key().
complete(#'ECPrivateKey'{privateKey = Secret, parameters = {namedCurve, ?'id-Ed25519'}} = Key) ->
    {Point, _} = crypto:generate_key(eddsa, ed25519, Secret),
    Key#'ECPrivateKey'{publicKey = Point};
complete(Key) ->
    Key.

write_private(File, Pem) ->
    maybe
        ok ?= file:write_file(File, <<>>, [exclusive]),
        ok ?= file:change_mode(File, 8#600),
        file:write_file(File, Pem)
    end.

generate() ->
    CaKey = public_key:generate_key({namedCurve, secp256r1}),
    ServerKey = public_key:generate_key({namedCurve, secp256r1}),
    CaName = name("uptimerl local trust anchor"),
    Ca = certificate(CaName, CaName, CaKey, CaKey, [
        extension(?'id-ce-basicConstraints', true, #'BasicConstraints'{cA = true, pathLenConstraint = 0}),
        extension(?'id-ce-keyUsage', true, [keyCertSign])
    ]),
    Server = certificate(name("localhost"), CaName, ServerKey, CaKey, [
        extension(?'id-ce-basicConstraints', true, #'BasicConstraints'{cA = false}),
        extension(?'id-ce-keyUsage', true, [digitalSignature]),
        extension(?'id-ce-extKeyUsage', false, [?'id-kp-serverAuth']),
        extension(?'id-ce-subjectAltName', false, [
            {dNSName, "localhost"},
            {iPAddress, <<127, 0, 0, 1>>},
            {iPAddress, <<1:128>>}
        ])
    ]),
    {
        public_key:pem_encode([{'Certificate', Ca, not_encrypted}]),
        public_key:pem_encode([{'Certificate', Server, not_encrypted}]),
        public_key:pem_encode([public_key:pem_entry_encode('ECPrivateKey', ServerKey)])
    }.

certificate(Subject, Issuer, #'ECPrivateKey'{parameters = Curve, publicKey = Point}, #'ECPrivateKey'{publicKey = IssuerPoint} = IssuerKey, Extensions) ->
    {Date, _} = calendar:universal_time(),
    public_key:pkix_sign(
        #'OTPTBSCertificate'{
            version = v3,
            serialNumber = binary:decode_unsigned(crypto:strong_rand_bytes(8)) + 1,
            signature = #'SignatureAlgorithm'{algorithm = ?'ecdsa-with-SHA256'},
            issuer = Issuer,
            validity = #'Validity'{notBefore = utc(Date, -1), notAfter = utc(Date, ?VALID_DAYS)},
            subject = Subject,
            subjectPublicKeyInfo = #'OTPSubjectPublicKeyInfo'{
                algorithm = #'PublicKeyAlgorithm'{algorithm = ?'id-ecPublicKey', parameters = Curve},
                subjectPublicKey = #'ECPoint'{point = Point}
            },
            %% Strict clients want both to be sure which key signed which.
            extensions = [
                extension(?'id-ce-subjectKeyIdentifier', false, key_id(Point)),
                extension(?'id-ce-authorityKeyIdentifier', false, #'AuthorityKeyIdentifier'{keyIdentifier = key_id(IssuerPoint)})
                | Extensions
            ]
        },
        IssuerKey
    ).

%% RFC 7093, method 1.
key_id(Point) ->
    binary:part(crypto:hash(sha256, Point), 0, 20).

name(CommonName) ->
    {rdnSequence, [[#'AttributeTypeAndValue'{type = ?'id-at-commonName', value = {utf8String, CommonName}}]]}.

extension(Id, Critical, Value) ->
    #'Extension'{extnID = Id, critical = Critical, extnValue = Value}.

%% UTCTime covers dates before 2050, which is the X.509 rule as well.
utc(Date, Days) ->
    {Y, M, D} = calendar:gregorian_days_to_date(calendar:date_to_gregorian_days(Date) + Days),
    {utcTime, lists:flatten(io_lib:format("~2..0B~2..0B~2..0B000000Z", [Y rem 100, M, D]))}.
