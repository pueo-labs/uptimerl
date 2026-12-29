-module(uptimerl_identity).

%% Local trust bootstrap and certificate inspection for one machine.
%% create/1,2 makes a server certificate for localhost and the trust anchor
%% that signed it. The anchor's private key is never written, so the anchor
%% cannot sign for any other server.

-include_lib("public_key/include/public_key.hrl").

-export([
    files/1,
    create/1,
    create/2,
    create_ssh/1,
    public/1,
    complete/1,
    pq_auth_supported/0,
    pq_signature_algs/0,
    is_pq_algorithm/1,
    inventory/0,
    inspect_cert/1,
    inspect_cert_der/1,
    write_overlap_bundle/3
]).

-export_type([algorithm/0, auth_policy/0, cert_info/0]).

-define(VALID_DAYS, 730).

-type algorithm() :: ecdsa_p256 | mldsa87.
-type auth_policy() :: any | pq_only.
-type cert_info() :: #{
    key_algorithm := atom(),
    signature_algorithm := atom(),
    post_quantum := boolean(),
    subject_cn := binary(),
    issuer_cn := binary(),
    not_before := binary(),
    not_after := binary(),
    sha256_fingerprint := binary()
}.

-spec files(file:filename()) -> #{ca := string(), cert := string(), key := string()}.
files(Dir) ->
    #{
        ca => filename:join(Dir, "ca.pem"),
        cert => filename:join(Dir, "server.pem"),
        key => filename:join(Dir, "server-key.pem")
    }.

%% Refuses to replace anything: a client that no longer trusts the server must
%% be a visible problem, not something a second run papers over.
-spec create(file:filename()) -> {ok, map()} | {error, {already_exists, string()} | pq_auth_unsupported | {unsupported_algorithm, term()} | file:posix()}.
create(Dir) ->
    create(Dir, #{}).

-spec create(file:filename(), #{algorithm => algorithm()}) ->
    {ok, map()} | {error, {already_exists, string()} | pq_auth_unsupported | {unsupported_algorithm, term()} | file:posix()}.
create(Dir, Opts) when is_map(Opts) ->
    Alg = maps:get(algorithm, Opts, ecdsa_p256),
    case check_algorithm(Alg) of
        ok ->
            #{ca := Ca, cert := Cert, key := Key} = Files = files(Dir),
            case [F || F <- [Ca, Cert, Key], filelib:is_file(F)] of
                [Existing | _] ->
                    {error, {already_exists, Existing}};
                [] ->
                    {CaPem, CertPem, KeyPem} = generate(Alg),
                    maybe
                        ok ?= filelib:ensure_path(Dir),
                        ok ?= write_private(Key, KeyPem),
                        ok ?= file:write_file(Cert, CertPem, [exclusive]),
                        ok ?= file:write_file(Ca, CaPem, [exclusive]),
                        {ok, Files#{algorithm => Alg}}
                    end
            end;
        {error, _} = Err ->
            Err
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

-spec pq_auth_supported() -> boolean().
pq_auth_supported() ->
    PubKeys = proplists:get_value(public_keys, crypto:supports(), []),
    lists:member(mldsa87, PubKeys) andalso pq_signature_algs() =/= [].

-spec pq_signature_algs() -> [atom()].
pq_signature_algs() ->
    Default = ssl:signature_algs(default, 'tlsv1.3'),
    [A || A <- [mldsa87, mldsa65, mldsa44], lists:member(A, Default)].

-spec is_pq_algorithm(atom()) -> boolean().
is_pq_algorithm(Alg) when is_atom(Alg) ->
    S = atom_to_list(Alg),
    lists:prefix("mldsa", S) orelse lists:prefix("slh_dsa", S).

%% Exact runtime inventory of installed Erlang/OTP and OpenSSL post-quantum
%% key-exchange and X.509 signature capabilities.
-spec inventory() -> map().
inventory() ->
    DefaultGroups = [G || G <- ssl:groups(default), is_pq_group(G)],
    AllGroups = [G || G <- ssl:groups(), is_pq_group(G)],
    SigAlgs = [A || A <- ssl:signature_algs(default, 'tlsv1.3'), is_atom(A), is_pq_algorithm(A)],
    Algs =
        case pq_auth_supported() of
            true -> [ecdsa_p256, mldsa87];
            false -> [ecdsa_p256]
        end,
    #{
        otp_release => list_to_binary(erlang:system_info(otp_release)),
        crypto_lib => format_crypto_lib(crypto:info_lib()),
        hybrid_kex_default => DefaultGroups,
        hybrid_kex_available => AllGroups,
        pq_signature_algs => SigAlgs,
        composite_x509_supported => false,
        default_identity_algorithm => ecdsa_p256,
        supported_identity_algorithms => Algs
    }.

-spec inspect_cert(file:filename()) -> {ok, cert_info()} | {error, term()}.
inspect_cert(File) ->
    case file:read_file(File) of
        {ok, Pem} ->
            case [Der || {'Certificate', Der, not_encrypted} <- public_key:pem_decode(Pem)] of
                [Der | _] ->
                    inspect_cert_der(Der);
                [] ->
                    {error, no_certificate_in_pem}
            end;
        {error, Reason} ->
            {error, Reason}
    end.

-spec inspect_cert_der(binary()) -> {ok, cert_info()} | {error, term()}.
inspect_cert_der(Der) when is_binary(Der) ->
    try
        #'OTPCertificate'{
            signatureAlgorithm = #'SignatureAlgorithm'{algorithm = SigOid},
            tbsCertificate = #'OTPTBSCertificate'{
                issuer = Issuer,
                subject = Subject,
                validity = #'Validity'{notBefore = NotBefore, notAfter = NotAfter},
                subjectPublicKeyInfo = #'OTPSubjectPublicKeyInfo'{
                    algorithm = #'PublicKeyAlgorithm'{algorithm = KeyOid, parameters = KeyParams}
                }
            }
        } = public_key:pkix_decode_cert(Der, otp),
        KeyAlg = key_alg(KeyOid, KeyParams),
        SigAlg = sig_alg(SigOid),
        {ok, #{
            key_algorithm => KeyAlg,
            signature_algorithm => SigAlg,
            post_quantum => is_pq_algorithm(KeyAlg) andalso is_pq_algorithm(SigAlg),
            subject_cn => common_name(Subject),
            issuer_cn => common_name(Issuer),
            not_before => format_time(NotBefore),
            not_after => format_time(NotAfter),
            sha256_fingerprint => hex_sha256(Der)
        }}
    catch
        _:Reason ->
            {error, {invalid_certificate, Reason}}
    end.

%% Builds a temporary overlap trust-anchor bundle from two verified CA PEM files.
-spec write_overlap_bundle(file:filename(), file:filename(), file:filename()) -> ok | {error, term()}.
write_overlap_bundle(OldCaFile, NewCaFile, OutFile) ->
    maybe
        {ok, OldPem} ?= read_verified_ca(OldCaFile),
        {ok, NewPem} ?= read_verified_ca(NewCaFile),
        ok ?= filelib:ensure_dir(OutFile),
        file:write_file(OutFile, [OldPem, "\n", NewPem])
    end.

read_verified_ca(File) ->
    case file:read_file(File) of
        {ok, Pem} ->
            case [Der || {'Certificate', Der, not_encrypted} <- public_key:pem_decode(Pem)] of
                [Der | _] ->
                    case inspect_cert_der(Der) of
                        {ok, _} -> {ok, Pem};
                        {error, _} = Err -> Err
                    end;
                [] ->
                    {error, {no_certificate_in_pem, File}}
            end;
        {error, Reason} ->
            {error, {read_failed, File, Reason}}
    end.

check_algorithm(ecdsa_p256) ->
    ok;
check_algorithm(mldsa87) ->
    case pq_auth_supported() of
        true -> ok;
        false -> {error, pq_auth_unsupported}
    end;
check_algorithm(Other) ->
    {error, {unsupported_algorithm, Other}}.

write_private(File, Pem) ->
    maybe
        ok ?= file:write_file(File, <<>>, [exclusive]),
        ok ?= file:change_mode(File, 8#600),
        file:write_file(File, Pem)
    end.

generate(ecdsa_p256) ->
    CaKey = public_key:generate_key({namedCurve, secp256r1}),
    ServerKey = public_key:generate_key({namedCurve, secp256r1}),
    CaName = name("uptimerl local trust anchor"),
    Ca = ecdsa_certificate(CaName, CaName, CaKey, CaKey, ca_extensions()),
    Server = ecdsa_certificate(name("localhost"), CaName, ServerKey, CaKey, server_extensions()),
    {
        public_key:pem_encode([{'Certificate', Ca, not_encrypted}]),
        public_key:pem_encode([{'Certificate', Server, not_encrypted}]),
        public_key:pem_encode([public_key:pem_entry_encode('ECPrivateKey', ServerKey)])
    };
generate(mldsa87) ->
    {CaPub, CaPriv} = public_key:generate_key(mldsa87),
    {ServerPub, ServerPriv} = public_key:generate_key(mldsa87),
    CaName = name("uptimerl local post-quantum trust anchor"),
    Ca = mldsa_certificate(CaName, CaName, CaPub, CaPub, CaPriv, ca_extensions()),
    Server = mldsa_certificate(name("localhost"), CaName, ServerPub, CaPub, CaPriv, server_extensions()),
    {
        public_key:pem_encode([{'Certificate', Ca, not_encrypted}]),
        public_key:pem_encode([{'Certificate', Server, not_encrypted}]),
        public_key:pem_encode([public_key:pem_entry_encode('PrivateKeyInfo', ServerPriv)])
    }.

ca_extensions() ->
    [
        extension(?'id-ce-basicConstraints', true, #'BasicConstraints'{cA = true, pathLenConstraint = 0}),
        extension(?'id-ce-keyUsage', true, [keyCertSign])
    ].

server_extensions() ->
    [
        extension(?'id-ce-basicConstraints', true, #'BasicConstraints'{cA = false}),
        extension(?'id-ce-keyUsage', true, [digitalSignature]),
        extension(?'id-ce-extKeyUsage', false, [?'id-kp-serverAuth']),
        extension(?'id-ce-subjectAltName', false, [
            {dNSName, "localhost"},
            {iPAddress, <<127, 0, 0, 1>>},
            {iPAddress, <<1:128>>}
        ])
    ].

ecdsa_certificate(Subject, Issuer, #'ECPrivateKey'{parameters = Curve, publicKey = Point}, #'ECPrivateKey'{publicKey = IssuerPoint} = IssuerKey, Extensions) ->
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

mldsa_certificate(
    Subject,
    Issuer,
    #'ML-DSAPublicKey'{algorithm = mldsa87, key = PubBytes} = Pub,
    #'ML-DSAPublicKey'{algorithm = mldsa87, key = IssuerBytes},
    IssuerPriv,
    Extensions
) ->
    {Date, _} = calendar:universal_time(),
    public_key:pkix_sign(
        #'OTPTBSCertificate'{
            version = v3,
            serialNumber = binary:decode_unsigned(crypto:strong_rand_bytes(8)) + 1,
            signature = #'SignatureAlgorithm'{algorithm = ?'id-ml-dsa-87', parameters = asn1_NOVALUE},
            issuer = Issuer,
            validity = #'Validity'{notBefore = utc(Date, -1), notAfter = utc(Date, ?VALID_DAYS)},
            subject = Subject,
            subjectPublicKeyInfo = #'OTPSubjectPublicKeyInfo'{
                algorithm = #'PublicKeyAlgorithm'{algorithm = ?'id-ml-dsa-87', parameters = asn1_NOVALUE},
                subjectPublicKey = Pub
            },
            extensions = [
                extension(?'id-ce-subjectKeyIdentifier', false, key_id(PubBytes)),
                extension(?'id-ce-authorityKeyIdentifier', false, #'AuthorityKeyIdentifier'{keyIdentifier = key_id(IssuerBytes)})
                | Extensions
            ]
        },
        IssuerPriv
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

is_pq_group(Group) ->
    S = atom_to_list(Group),
    string:find(S, "mlkem") =/= nomatch.

format_crypto_lib([{Name, _VerNum, VerStr} | _]) ->
    iolist_to_binary([Name, <<" ">>, VerStr]);
format_crypto_lib(_) ->
    <<"unknown">>.

key_alg(?'id-ml-dsa-87', _) -> mldsa87;
key_alg(?'id-ml-dsa-65', _) -> mldsa65;
key_alg(?'id-ml-dsa-44', _) -> mldsa44;
key_alg(?'id-slh-dsa-sha2-128s', _) -> slh_dsa_sha2_128s;
key_alg(?'id-slh-dsa-sha2-128f', _) -> slh_dsa_sha2_128f;
key_alg(?'id-slh-dsa-sha2-192s', _) -> slh_dsa_sha2_192s;
key_alg(?'id-slh-dsa-sha2-192f', _) -> slh_dsa_sha2_192f;
key_alg(?'id-slh-dsa-sha2-256s', _) -> slh_dsa_sha2_256s;
key_alg(?'id-slh-dsa-sha2-256f', _) -> slh_dsa_sha2_256f;
key_alg(?'id-slh-dsa-shake-128s', _) -> slh_dsa_shake_128s;
key_alg(?'id-slh-dsa-shake-128f', _) -> slh_dsa_shake_128f;
key_alg(?'id-slh-dsa-shake-192s', _) -> slh_dsa_shake_192s;
key_alg(?'id-slh-dsa-shake-192f', _) -> slh_dsa_shake_192f;
key_alg(?'id-slh-dsa-shake-256s', _) -> slh_dsa_shake_256s;
key_alg(?'id-slh-dsa-shake-256f', _) -> slh_dsa_shake_256f;
key_alg(?'id-ecPublicKey', {namedCurve, ?'secp256r1'}) -> ecdsa_p256;
key_alg(?'id-ecPublicKey', {namedCurve, ?'secp384r1'}) -> ecdsa_p384;
key_alg(?'id-ecPublicKey', {namedCurve, ?'secp521r1'}) -> ecdsa_p521;
key_alg(?'id-ecPublicKey', _) -> ecdsa;
key_alg(?'id-Ed25519', _) -> ed25519;
key_alg(?'id-Ed448', _) -> ed448;
key_alg(?'rsaEncryption', _) -> rsa;
key_alg(_, _) -> unknown.

sig_alg(?'id-ml-dsa-87') -> mldsa87;
sig_alg(?'id-ml-dsa-65') -> mldsa65;
sig_alg(?'id-ml-dsa-44') -> mldsa44;
sig_alg(?'id-slh-dsa-sha2-128s') -> slh_dsa_sha2_128s;
sig_alg(?'id-slh-dsa-sha2-128f') -> slh_dsa_sha2_128f;
sig_alg(?'id-slh-dsa-sha2-192s') -> slh_dsa_sha2_192s;
sig_alg(?'id-slh-dsa-sha2-192f') -> slh_dsa_sha2_192f;
sig_alg(?'id-slh-dsa-sha2-256s') -> slh_dsa_sha2_256s;
sig_alg(?'id-slh-dsa-sha2-256f') -> slh_dsa_sha2_256f;
sig_alg(?'id-slh-dsa-shake-128s') -> slh_dsa_shake_128s;
sig_alg(?'id-slh-dsa-shake-128f') -> slh_dsa_shake_128f;
sig_alg(?'id-slh-dsa-shake-192s') -> slh_dsa_shake_192s;
sig_alg(?'id-slh-dsa-shake-192f') -> slh_dsa_shake_192f;
sig_alg(?'id-slh-dsa-shake-256s') -> slh_dsa_shake_256s;
sig_alg(?'id-slh-dsa-shake-256f') -> slh_dsa_shake_256f;
sig_alg(?'ecdsa-with-SHA256') -> ecdsa_sha256;
sig_alg(?'ecdsa-with-SHA384') -> ecdsa_sha384;
sig_alg(?'ecdsa-with-SHA512') -> ecdsa_sha512;
sig_alg(?'id-Ed25519') -> ed25519;
sig_alg(?'id-Ed448') -> ed448;
sig_alg(?'sha256WithRSAEncryption') -> rsa_sha256;
sig_alg(?'sha384WithRSAEncryption') -> rsa_sha384;
sig_alg(?'sha512WithRSAEncryption') -> rsa_sha512;
sig_alg(?'id-RSASSA-PSS') -> rsa_pss;
sig_alg(_) -> unknown.

common_name({rdnSequence, Sets}) ->
    case [V || Set <- Sets, #'AttributeTypeAndValue'{type = ?'id-at-commonName', value = V} <- Set] of
        [{utf8String, S} | _] -> unicode:characters_to_binary(S);
        [{printableString, S} | _] -> unicode:characters_to_binary(S);
        [S | _] when is_binary(S) -> S;
        [S | _] when is_list(S) -> unicode:characters_to_binary(S);
        [] -> <<>>
    end;
common_name(_) ->
    <<>>.

format_time({utcTime, S}) -> list_to_binary(S);
format_time({generalTime, S}) -> list_to_binary(S);
format_time(_) -> <<>>.

hex_sha256(Der) ->
    << <<(hex_digit(N))>> || <<N:4>> <= crypto:hash(sha256, Der) >>.

hex_digit(N) when N < 10 -> $0 + N;
hex_digit(N) -> $a + (N - 10).
