#!/usr/bin/env bash
# TLS 1.3 server authentication: the trust store, chain validation, and the
# PEM/base64 reading a PEM store needs (SECURITY.md; lib/chain.resid's trust
# store, spec §28.2's "accept only when you can name who signed it").
#
# Every case drives tests/tls/tsprobe.resid, which prints one `KEY=value`
# line per fact. The certificates in fixtures/ are committed, so this needs
# no openssl and no network.
#
# Usage: tests/tls/run.sh [-c COMPILER]
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
COMPILER="$ROOT/build/boot/stage2.bin"
while getopts "c:" opt; do
    case "$opt" in
        c) COMPILER="$(realpath "$OPTARG")" ;;
        *) exit 2 ;;
    esac
done
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export RESID_HOME="${RESID_HOME:-$ROOT/build/boot}"

pass=0; fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }

(cd "$ROOT" && "$COMPILER" tests/tls/tsprobe.resid -o "$W/tsprobe") > "$W/build.log" 2>&1 || {
    echo "FAIL build tsprobe"; grep -i error "$W/build.log" | head -3; exit 1; }
PROBE="$W/tsprobe"
(cd "$ROOT" && "$COMPILER" tests/tls/ocspprobe.resid -o "$W/ocspprobe") > "$W/build.log" 2>&1 || {
    echo "FAIL build ocspprobe"; grep -i error "$W/build.log" | head -3; exit 1; }
OPROBE="$W/ocspprobe"
(cd "$ROOT" && "$COMPILER" tests/tls/srvprobe.resid -o "$W/srvprobe") > "$W/build.log" 2>&1 || {
    echo "FAIL build srvprobe"; grep -i error "$W/build.log" | head -3; exit 1; }
SRVPROBE="$W/srvprobe"
F="$ROOT/tests/tls/fixtures"

# Stores derived from the fixtures, built here so the fixture directory
# stays exactly what is committed.
mkdir -p "$W/derstore" "$W/emptystore" "$W/pinstore" "$W/inters"
cp "$F/root.der" "$W/derstore/"
cp "$F/leaf.der" "$W/pinstore/"
cp "$F/inter.der" "$W/inters/"

LAST=""
field() { printf '%s\n' "$LAST" | sed -n "s/^$1=//p"; }

# probe <store> <leaf> <host> [intermediates-dir] -> LAST
probe() {
    if [ -n "${4:-}" ]; then
        LAST="$("$PROBE" "$1" "$2" "$3" "$4" 2>&1)"
    else
        LAST="$("$PROBE" "$1" "$2" "$3" 2>&1)"
    fi
}

# want <name> <expected TRUSTED> -- judged against the last probe.
want() {
    if [ "$(field TRUSTED)" = "$2" ]; then ok; else bad "$1: TRUSTED=$(field TRUSTED) want=$2 [$(printf '%s' "$LAST" | tr '\n' ' ')]"; fi
}

L="$F/leaf.der"

# A PEM bundle and a directory of DER hold the same anchor, and either one
# validates the chain the server sent.
probe "$F/root.pem" "$L" localhost "$W/inters"; want pemstore-full-chain true
[ "$(field roots)" = 1 ] && ok || bad "PEM store loaded $(field roots) roots, want 1"
[ "$(field inters)" = 1 ] && ok || bad "intermediates read: $(field inters), want 1"
[ "$(field valid_now)" = true ] && ok || bad "leaf should be in date"
[ "$(field san)" = true ] && ok || bad "leaf should match localhost"
[ "$(field pinned)" = false ] && ok || bad "leaf must be chained, not pinned"

probe "$W/derstore" "$L" localhost "$W/inters"; want derstore-full-chain true
probe "$F/root.pem" "$L" localhost; want pemstore-no-chain false
[ "$(field inters)" = 0 ] && ok || bad "intermediates read: $(field inters), want 0"

# Fail closed: no store, or an empty one, trusts nothing.
probe "" "$L" localhost "$W/inters"; want no-store false
probe "$W/emptystore" "$L" localhost "$W/inters"; want empty-store false

# A leaf is only as trusted as the anchor that issued it.
probe "$F/other.pem" "$L" localhost "$W/inters"; want wrong-anchor false
probe "$F/other.pem" "$F/oleaf.der" localhost; want other-root-own-leaf true
probe "$W/derstore" "$F/oleaf.der" localhost "$W/inters"; want derstore-rejects-other-leaf false

# Hostname is checked on top of the chain, never instead of it.
probe "$F/root.pem" "$L" evil.test "$W/inters"; want wrong-host false
[ "$(field san)" = false ] && ok || bad "evil.test should not match the SAN"

# A pinned leaf is accepted with no chain at all, but still has to be in
# date and still has to name the host.
probe "$W/pinstore" "$L" localhost; want pinned-leaf true
probe "$W/pinstore" "$L" evil.test; want pinned-leaf-wrong-host false
probe "$W/pinstore" "$F/expired.der" localhost; want pinned-expired-leaf false
[ "$(field valid_now)" = false ] && ok || bad "expired fixture should be out of date"

# Expiry.
probe "$F/root.pem" "$F/expired.der" localhost "$W/inters"; want expired-leaf false

# ── path constraints (RFC 5280 §4.2.1.9, §4.2.1.10, §4.2.1.12) ───────
# fixtures/pathcons comes from tests/tls/gen_pathcons.py. A root's name
# constraints bind every leaf under it; pathLenConstraint bounds the CAs
# below; a leaf with an EKU must name serverAuth; an unknown critical
# extension refuses the certificate; `*` is a wildcard only as `*.`.
PC="$F/pathcons"
probe "$PC/root_nc.pem" "$PC/nc_evil.der" evil.test; want nc-outside-permitted false
probe "$PC/root_nc.pem" "$PC/nc_ok.der" api.example.test; want nc-inside-permitted true
probe "$PC/root_nc.pem" "$PC/nc_excluded.der" x.bad.example.test; want nc-excluded false
probe "$PC/root_nc.pem" "$PC/nc_wild.der" a.example.test; want nc-wildcard-host-permitted true
probe "$PC/root_nc.pem" "$PC/nc_wild.der" bad.example.test; want nc-wildcard-host-excluded false
probe "$PC/root_nc.pem" "$PC/nc_extra_san.der" api.example.test; want nc-other-san-outside false
probe "$PC/root.pem" "$PC/eku_client.der" api.example.test; want eku-client-only false
probe "$PC/root.pem" "$PC/eku_server.der" api.example.test; want eku-server true
probe "$PC/root.pem" "$PC/crit_unknown.der" api.example.test; want critical-unknown-ext false
probe "$PC/root.pem" "$PC/noncrit_unknown.der" api.example.test; want noncritical-unknown-ext true
probe "$PC/root.pem" "$PC/wild_partial.der" a.oo.example.test; want partial-wildcard false
probe "$PC/root.pem" "$PC/pl0_leaf.der" api.example.test "$PC/inters_pl0"; want pathlen-0-exceeded false
probe "$PC/root.pem" "$PC/pl1_leaf.der" api.example.test "$PC/inters_pl1"; want pathlen-1-ok true

# ── host forms (fixtures/hostcheck, gen_hostcheck.py) ───────────────
# An iPAddress SAN is matched against the bytes the host literal names.
# A compressed IPv6 host names the address the socket goes to, so `::1` is
# the loopback and `2001:db8::1` ends in 1: a certificate for `1::` or
# `2001:db8:1::` is for another machine.
HC="$F/hostcheck"
probe "$HC/v6_root.pem" "$HC/v6_loop.der" ::1; want v6-loopback true
probe "$HC/v6_root.pem" "$HC/v6_loop.der" 0:0:0:0:0:0:0:1; want v6-loopback-long true
probe "$HC/v6_root.pem" "$HC/v6_1colon.der" ::1; want v6-1colon-not-loopback false
probe "$HC/v6_root.pem" "$HC/v6_1colon.der" 1::; want v6-1colon true
probe "$HC/v6_root.pem" "$HC/v6_db8_1.der" 2001:db8::1; want v6-db8-1 true
probe "$HC/v6_root.pem" "$HC/v6_db8_1.der" 2001:DB8:0::0:1; want v6-db8-1-other-spelling true
probe "$HC/v6_root.pem" "$HC/v6_db8_1_left.der" 2001:db8::1; want v6-db8-1-left-refused false
probe "$HC/v6_root.pem" "$HC/v6_loop.der" "::1%lo"; want v6-zone-refused false

# Name constraints see the host in one spelling. The root excludes the
# name evil.test and the range 10.0.0.0/8; a trailing `.` is the same
# name, an IPv4-mapped IPv6 address is the same IPv4 address, and a host
# with a `:` is an address, never a name a dNSName could carry.
probe "$HC/nc_root.pem" "$HC/nc_dns.der" evil.test; want nc-excluded-name false
probe "$HC/nc_root.pem" "$HC/nc_dns_dot.der" evil.test.; want nc-excluded-name-dot false
probe "$HC/nc_root.pem" "$HC/nc_dns.der" evil.test.; want nc-excluded-host-dot false
probe "$HC/nc_root.pem" "$HC/nc_sub_dot.der" www.evil.test.; want nc-excluded-sub-dot false
probe "$HC/nc_root.pem" "$HC/nc_ip4.der" 10.0.0.1; want nc-excluded-ip4 false
probe "$HC/nc_root.pem" "$HC/nc_ip4mapped.der" 0:0:0:0:0:ffff:0a00:0001; want nc-excluded-ip4-mapped false
probe "$HC/nc_root.pem" "$HC/nc_ip4mapped.der" ::ffff:10.0.0.1; want nc-excluded-ip4-mapped-dotted false
probe "$HC/nc_root.pem" "$HC/nc_ip4.der" ::ffff:10.0.0.1; want nc-excluded-ip4-host-mapped false
probe "$HC/nc_root.pem" "$HC/nc_dns_mapped.der" ::ffff:10.0.0.1; want nc-dnsname-is-no-address false
probe "$HC/nc_root.pem" "$HC/nc_ok.der" good.test; want nc-outside-excluded true
probe "$HC/nc_root.pem" "$HC/nc_ok.der" good.test.; want nc-outside-excluded-dot true
probe "$HC/nc_root.pem" "$HC/nc_ok.der" 192.0.2.1; want nc-outside-excluded-ip4 true
probe "$HC/nc_root.pem" "$HC/nc_ok.der" ::ffff:192.0.2.1; want nc-outside-excluded-ip4-mapped true
probe "$HC/nc_root.pem" "$HC/nc_ok.der" 2001:db8::1; want nc-outside-excluded-ip6 true
probe "$HC/nc_root.pem" "$HC/nc_ok.der" 192.0.2.1.; want dotted-quad-with-dot-refused false
probe "$HC/nc_root.pem" "$HC/nc_ok.der" good.test..; want two-trailing-dots-refused false
probe "$HC/nc_root.pem" "$HC/nc_ok.der" "good.test x"; want host-with-space-refused false
probe "$HC/ncp_root.pem" "$HC/ncp_ip4.der" 192.0.2.7; want ncp-permitted-ip4 true
probe "$HC/ncp_root.pem" "$HC/ncp_ip4mapped.der" ::ffff:192.0.2.7; want ncp-permitted-ip4-mapped true

# A leaf's keyUsage, when it has one, has to allow digitalSignature: the
# server proves its key with a CertificateVerify signature (RFC 8446
# §4.4.2.2). An encipherment-only key, or one for signing certificates
# and CRLs, does not authenticate a server; no keyUsage at all is
# unrestricted.
probe "$HC/ku_root.pem" "$HC/ku_keyenc.der" ku.test; want ku-keyenc-only false
probe "$HC/ku_root.pem" "$HC/ku_certsign.der" ku.test; want ku-certsign-only false
probe "$HC/ku_root.pem" "$HC/ku_digsig.der" ku.test; want ku-digsig true
probe "$HC/ku_root.pem" "$HC/ku_digsig_keyenc.der" ku.test; want ku-digsig-keyenc true
probe "$HC/ku_root.pem" "$HC/ku_none.der" ku.test; want ku-absent true

# ── Certificate message framing (tm_cert_list) ──────────────────────
# A server's chain arrives as one message; the intermediates in it are
# what the trust store walks. Getting the walk wrong here is not cosmetic:
# a phantom trailing certificate is exactly what must never reach
# signature verification.
certs() { "$PROBE" x --certs "$@" 2>&1 | sed -n 's/^body=[0-9]* certs=\([0-9]*\) lens=\(.*\)$/\1 \2/p'; }

[ "$(certs "$F/certmsg.bin")" = "1 414" ] && ok \
  || bad "single-certificate message: $(certs "$F/certmsg.bin")"
[ "$(certs "$F/certmsg2.bin")" = "2 459,415" ] && ok \
  || bad "two-certificate message: $(certs "$F/certmsg2.bin")"
[ "$(certs "$F/certmsg3.bin")" = "3 459,415,408" ] && ok \
  || bad "three-certificate message: $(certs "$F/certmsg3.bin")"
# A non-empty request context is length-prefixed and has to be stepped over.
[ "$(certs "$F/certmsg-ctx.bin")" = "2 459,415" ] && ok \
  || bad "message with a request context: $(certs "$F/certmsg-ctx.bin")"
# A certificate_list longer than the entries it holds must not produce a
# phantom certificate -- the bug that made an empty list reach chain
# validation.
[ "$(certs "$F/certmsg-long.bin")" = "1 459" ] && ok \
  || bad "over-long certificate_list: $(certs "$F/certmsg-long.bin")"
# Truncated mid-entry: the whole certificate that is there still comes
# out, and the half one is dropped rather than turned into bytes.
[ "$(certs "$F/certmsg-trunc.bin")" = "1 459" ] && ok \
  || bad "truncated message: $(certs "$F/certmsg-trunc.bin")"

# ── signature algorithms ─────────────────────────────────────────────
# RSA certificate signatures were not exercised anywhere before, which is
# how a read one byte past the end of the signature buffer survived: the
# only "test" was the note "(library code)".
sig() { "$PROBE" x --sig "$F/$1.der" 2>&1 | sed -n "s/^$2 *=[[:space:]]*//p"; }
for c in root rsa_pkcs1 rsa_pss; do
    [ "$(sig "$c" sig_ok)" = "true" ] && ok || bad "$c: signature does not verify"
    [ "$(sig "$c" chain_verify)" = "true" ] && ok || bad "$c: chain_verify against itself"
    [ "$(sig "$c" is_ca)" = "true" ] && ok || bad "$c: should be a CA"
    [ "$(sig "$c" keycertsign)" = "true" ] && ok || bad "$c: should allow keyCertSign"
done
[ "$(sig rsa_pkcs1 sigalg)" = "1.2.840.113549.1.1.11" ] && ok || bad "pkcs1 OID"
[ "$(sig rsa_pss sigalg)" = "1.2.840.113549.1.1.10" ] && ok || bad "pss OID"
# A leaf may not act as an issuer, and that is checked, not assumed.
[ "$(sig leaf is_ca)" = "false" ] && ok || bad "leaf must not be a CA"

# ── revocation (CRL) ─────────────────────────────────────────────────
# A store carrying CRLs enforces them; `revocation_required` additionally
# refuses a certificate no current CRL covers, so "no revocation
# information" never silently reads as "not revoked".
IN_WINDOW="$(date -u -d '2026-10-15' +%s)"
STALE="$(date -u -d '2026-12-01' +%s)"
mkdir -p "$W/crlstore" && cp "$F/ca.der" "$W/crlstore/"
rev() { "$PROBE" "$W/crlstore" --revoke "$F/crl.der" "$F/$1.der" localhost "" "$F/ca.der" "$2" 2>&1; }
revfield() { printf "%s\n" "$REV" | sed -n "s/^$1 *=[[:space:]]*//p"; }

REV="$(rev good "$IN_WINDOW")"
[ "$(revfield crl_usable)" = true ] && ok || bad "CRL should be usable inside its window"
[ "$(revfield crl_revokes)" = false ] && ok || bad "good.der must not be listed"
[ "$(revfield covered)" = true ] && ok || bad "good.der should be covered by a CRL"
[ "$(revfield TRUSTED)" = true ] && ok || bad "good.der should be trusted"
[ "$(revfield TRUSTED-strict)" = true ] && ok || bad "good.der should be trusted under revocation_required"

REV="$(rev bad "$IN_WINDOW")"
[ "$(revfield crl_revokes)" = true ] && ok || bad "bad.der must be listed as revoked"
[ "$(revfield revoked)" = true ] && ok || bad "bad.der revoked flag"
[ "$(revfield TRUSTED)" = false ] && ok || bad "a revoked certificate must not be trusted"
[ "$(revfield TRUSTED-strict)" = false ] && ok || bad "a revoked certificate must not be trusted under revocation_required"

# The same CRL as PEM: an `X509 CRL` block is read as a CRL.
REV="$("$PROBE" "$W/crlstore" --revoke "$F/crl.pem" "$F/bad.der" localhost "" "$F/ca.der" "$IN_WINDOW" 2>&1)"
[ "$(revfield covered)" = true ] && ok || bad "a PEM CRL should cover bad.der"
[ "$(revfield TRUSTED)" = false ] && ok || bad "a certificate a PEM CRL revokes must not be trusted"

# A CRL past its nextUpdate says what was true when it was issued and is
# not used: relying on it is how a revoked certificate keeps working.
REV="$(rev bad "$STALE")"
[ "$(revfield crl_usable)" = false ] && ok || bad "a stale CRL must not be usable"
[ "$(revfield covered)" = false ] && ok || bad "a stale CRL covers nothing"
[ "$(revfield TRUSTED-strict)" = false ] && ok || bad "revocation_required must refuse a stale CRL"
# The serial the CRL lists, so the parse itself is pinned and not just the
# verdict.
REV="$(rev bad "$IN_WINDOW")"
[ "$(revfield revoked_list)" = "2001" ] && ok || bad "CRL should list serial 2001, got $(revfield revoked_list)"

# What a CRL's extensions let it say (fixtures/crlscope, gen_crlscope.py;
# RFC 5280 §5.2-5.3). A critical extension, on the CRL or on an entry,
# that the walk does not process makes the CRL unusable, and so does an
# indirect CRL or a delta that un-revokes. A delta CRL, or one an
# issuingDistributionPoint scopes or partitions, still revokes what it
# lists, but not listing a serial is no answer: such a CRL never covers a
# certificate for `revocation_required`.
CS="$F/crlscope"
mkdir -p "$W/crlscope" && cp "$CS/ca.der" "$W/crlscope/"
crs() { # <name> <crl> <leaf> <field=value>...
    local name="$1" crl="$2" leaf="$3"; shift 3
    REV="$("$PROBE" "$W/crlscope" --revoke "$CS/$crl.der" "$CS/$leaf.der" localhost "" "$CS/ca.der" "$IN_WINDOW" 2>&1)"
    local kv
    for kv in "$@"; do
        if [ "$(revfield "${kv%%=*}")" = "${kv#*=}" ]; then ok; else bad "crl $name: ${kv%%=*}=$(revfield "${kv%%=*}") want ${kv#*=}"; fi
    done
}
crs full-good full good crl_usable=true crl_complete=true covered=true TRUSTED-strict=true
crs full-bad full bad revoked=true TRUSTED=false
crs noncrit-unknown noncrit_unknown good crl_usable=true covered=true TRUSTED-strict=true
crs crit-unknown crit_unknown good crl_usable=false covered=false TRUSTED-strict=false
crs crit-unknown-lists-bad crit_unknown_bad bad crl_usable=false revoked=false TRUSTED-strict=false
crs entry-critical entry_crit good crl_usable=false covered=false TRUSTED-strict=false
crs indirect indirect good crl_usable=false covered=false TRUSTED-strict=false
crs delta delta good crl_usable=true crl_complete=false covered=false TRUSTED=true TRUSTED-strict=false
crs delta-lists-bad delta_bad bad crl_usable=true revoked=true TRUSTED=false
crs delta-remove delta_remove bad crl_usable=false TRUSTED-strict=false
crs idp-partition idp_part good crl_usable=true crl_complete=false covered=false TRUSTED-strict=false
crs idp-partition-lists-bad idp_part_bad bad revoked=true TRUSTED=false
crs idp-reasons idp_reasons good crl_complete=false covered=false TRUSTED-strict=false
crs idp-users-only idp_users good crl_complete=false covered=false TRUSTED-strict=false

# PEM reading, checked through what it produces.
probe "$F/root.pem" "$F/root.der" localhost
[ "$(field roots)" = 1 ] && ok || bad "PEM bundle did not parse to one root"
[ "$(field pinned)" = true ] && ok || bad "PEM-parsed root should equal root.der"

printf 'not a certificate at all\n' > "$W/junk.pem"
probe "$W/junk.pem" "$L" localhost
[ "$(field roots)" = 0 ] && ok || bad "junk PEM produced $(field roots) roots"

printf -- '-----BEGIN CERTIFICATE-----\nZm9vYmFy\n' > "$W/trunc.pem"
probe "$W/trunc.pem" "$L" localhost
[ "$(field roots)" = 0 ] && ok || bad "unterminated PEM block produced a root"

# An intermediates argument that is a file rather than a directory yields
# no intermediates, so a chain that needs one fails rather than silently
# skipping it.
probe "$F/root.pem" "$L" localhost "$F/inter.der"; want inter-not-a-dir false
[ "$(field inters)" = 0 ] && ok || bad "a file as intermediates dir gave $(field inters)"

# A store path that does not exist is an empty store, not a crash.
probe "$W/no-such-path" "$L" localhost
[ "$(field roots)" = 0 ] && ok || bad "missing store path produced $(field roots) roots"
[ "$(field TRUSTED)" = false ] && ok || bad "missing store path must not trust"

oprobe() { LAST="$("$OPROBE" "$1" "$2" "$3" 2>&1)"; }
owant() {
    if [ "$(field "$2")" = "$3" ]; then ok; else bad "$1: $2=$(field "$2") want=$3 [$(printf '%s' "$LAST" | tr '\n' ' ')]"; fi
}

# An OCSP response is evidence only when the issuer signed it, it names
# this certificate, and it is inside its own validity window.
oprobe "$F/ocsp-good.der" "$F/ca.der" "$F/good.der"
owant "ocsp good signature" SIGNATURE true
owant "ocsp good status" STATUS 0
owant "ocsp good before thisUpdate" STALE -1
owant "ocsp good no revocation" REVOKED_AT -1
# An issuer-signed response still carries a certificate in its `certs`
# field, and that certificate is not a delegate: the CA names no EKU for
# it, so there is no responder to have authorised.
owant "ocsp issuer signs, no delegate" DELEGATE false

# A revoked certificate is reported revoked, with the time it happened.
oprobe "$F/ocsp-revoked.der" "$F/ca.der" "$F/revoked.der"
owant "ocsp revoked signature" SIGNATURE true
owant "ocsp revoked status" STATUS 1
owant "ocsp revoked time" REVOKED_AT 1735689600

# A response naming another certificate says nothing about this one, even
# though it is genuine and signed by the same issuer.
oprobe "$F/ocsp-good.der" "$F/ca.der" "$F/leaf.der"
owant "ocsp other cert" STATUS -1

# A response answers for several certificates, one SingleResponse each,
# and the one asked about need not be first.
oprobe "$F/ocsp-two.der" "$F/srvca.der" "$F/srv.der"
owant "ocsp two responses, first" STATUS 0
oprobe "$F/ocsp-two.der" "$F/srvca.der" "$F/srv384.der"
owant "ocsp two responses, second" STATUS 0
owant "ocsp two responses, store admits second" ACCEPT true

# A signature that is not the issuer's is not evidence, so the good answer
# inside it does not survive.
oprobe "$F/ocsp-good.der" "$F/other.der" "$F/good.der"
owant "ocsp wrong signer" SIGNATURE false
owant "ocsp wrong signer status" STATUS -1

# The store consults the response: a good answer admits the certificate
# with no CRL present, and a revoked one refuses it.
oprobe "$F/ocsp-good.der" "$F/ca.der" "$F/good.der"
owant "ocsp store admits good" ACCEPT true
oprobe "$F/ocsp-revoked.der" "$F/ca.der" "$F/revoked.der"
owant "ocsp store refuses revoked" ACCEPT false
# A response about another certificate leaves the store with no answer,
# and a store that requires revocation refuses what it cannot check.
oprobe "$F/ocsp-revoked.der" "$F/ca.der" "$F/good.der"
owant "ocsp store no answer" ACCEPT false

# A truncated response yields no answer rather than a crash.
head -c 40 "$F/ocsp-good.der" > "$W/ocsp-trunc.der"
oprobe "$W/ocsp-trunc.der" "$F/ca.der" "$F/good.der"
owant "ocsp truncated" STATUS -1

# A response signed by a responder the CA authorised is evidence when that
# responder is authorised for it: the certificate in the response has to
# chain to this issuer and carry the OCSPSigning EKU. The response is
# genuine and its answer is good, so nothing here turns on the issuer
# having signed it -- SIGNATURE=false is exactly the point.
oprobe "$F/ocsp-delegated.der" "$F/dca.der" "$F/dgood.der"
owant "ocsp delegated not issuer signed" SIGNATURE false
owant "ocsp delegated responder" DELEGATE true
owant "ocsp delegated status" DELEGATED_STATUS 0
owant "ocsp delegated before thisUpdate" DELEGATED_STALE -1
owant "ocsp delegated store admits good" ACCEPT true

# Naming another certificate says nothing about this one, whoever signed
# the response.
oprobe "$F/ocsp-delegated.der" "$F/dca.der" "$F/good.der"
owant "ocsp delegated other cert" DELEGATED_STATUS -1

# A responder the issuer does not vouch for authorises nothing: the
# certificate in the response chains to dca, not to other.
oprobe "$F/ocsp-delegated.der" "$F/other.der" "$F/dgood.der"
owant "ocsp delegated wrong signer" DELEGATE false
owant "ocsp delegated wrong signer status" DELEGATED_STATUS -1

# A responder with no EKU is authorised for nothing, which is what openssl
# says as well -- "ocsp_check_delegated: missing ocspsigning usage".
oprobe "$F/ocsp-delegated-noeku.der" "$F/dca.der" "$F/dgood.der"
owant "ocsp responder without eku" DELEGATE false
owant "ocsp responder without eku status" DELEGATED_STATUS -1
owant "ocsp responder without eku store" ACCEPT false

# ── the server side ──────────────────────────────────────────────────
# A server has to get three things right that a client never has to: read
# a private key, produce a signature, and read a ClientHello. These are
# the facts behind that, driven through tests/tls/srvprobe.resid.
sprobe() { LAST="$("$SRVPROBE" "$@" 2>&1)"; }
swant() {
    if [ "$(field "$2")" = "$3" ]; then ok; else bad "$1: $2=$(field "$2") want=$3"; fi
}
EC_PUB="0421c6245699b8808669f8f7754ca9259cb09a056fef1b81eecdaae0ae301cb85597916427da78cec04200cd722174ceaf506ec2780c5c01bd881f47e6456e9e54"
ED_PUB="a7662b063b00809c8856d465e67f92cad9a496a42899a411ab5e82f9e9b4013b"
for k in srv.key srv.key.der; do
    sprobe --keys "$F/$k"
    swant "$k" alg 1027
    swant "$k" pub "$EC_PUB"
done
for k in srved.key srved.key.der; do
    sprobe --keys "$F/$k"
    swant "$k" alg 2055
    swant "$k" pub "$ED_PUB"
done
# A CA key is still a key and still loads: refusing it would be refusing a
# key because of what it is *for*, which is not the loader's business.
sprobe --keys "$F/srvca.key"; swant "a CA key still loads" alg 1027
# A certificate is not one -- its public key is in the certificate, not in
# a file the signer reads -- and neither is a file that is not there.
sprobe --keys "$F/srv.der"; swant "a certificate is not a key" alg -1
sprobe --keys "$F/leaf.pem"; swant "a PEM certificate is not a key" alg -1
sprobe --keys "$F/no-such.key"; swant "a missing file is not a key" alg -1

# The certificate has to carry the key the server signs with, or every
# handshake fails on the client's side instead of at startup.
sprobe --match "$F/srv.key" "$F/srv.pem"; swant "key matches its certificate" match 1
sprobe --match "$F/srved.key" "$F/srved.pem"; swant "ed25519 key matches" match 1
sprobe --match "$F/srv.key" "$F/srved.pem"; swant "a key and another key's certificate" match 0

# Signatures, pinned: the ECDSA nonce is a parameter here, so the bytes are
# a function of the content and the key alone. openssl verifies both of
# these values (fixtures/README.md has the commands).
sprobe --sign "$F/srv.key"
swant "ecdsa pinned signature" pinned "30440220515c3d6eb9e396b904d3feca7f54fdcd0cc1e997bf375dca515ad0a6c3b4035f022047d96836b7476378955489c90629cd5b778a32c0b9cd67f98e5f0f3164e95daf"
sprobe --sign "$F/srved.key"
swant "ed25519 pinned signature" pinned "5b2861c334037b6c9df91c71ba0a45287a6bee1655bcd85624c163a090aaf4b71d76f8f13ea116acb97b22549d6d0adfac4160d1ebe9b8a9ed0c7116f202e000"
swant "ed25519 signature length" len 64

# A real openssl 3.6 ClientHello: TLS 1.3, a 32-byte session id, an x25519
# share behind a post-quantum hybrid one, both signature algorithms, and an
# ALPN list this server would pick http/1.1 out of.
sprobe --hello "$F/ch-ossl.bin"
swant "ossl hello parses" err 0
swant "ossl hello is tls13" tls13 true
swant "ossl session id length" session_id 32
swant "ossl x25519 share found" share 32
swant "ossl offers ecdsa" ecdsa true
swant "ossl offers ed25519" ed25519 true
swant "ossl alpn pick" alpn_pick http/1.1
# Truncated: refused, not read past the end.
sprobe --trunc "$F/ch-ossl.bin"
swant "whole hello" full 0
swant "half a hello" half 1
swant "eight bytes of a hello" tiny 1

# ── live handshakes ──────────────────────────────────────────────────
# The server is examples/https_server.resid. The clients are this
# repository's own (examples/tls_client.resid) and, when it is installed,
# openssl. Both check the certificate against a trust store, so a case
# that passes has proved the chain and the signature, not just the keys.
(cd "$ROOT" && "$COMPILER" examples/https_server.resid -o "$W/https") > "$W/build.log" 2>&1 || {
    echo "FAIL build https_server"; grep -i error "$W/build.log" | head -3; exit 1; }
(cd "$ROOT" && "$COMPILER" examples/tls_client.resid -o "$W/tlsclient") > "$W/build.log" 2>&1 || {
    echo "FAIL build tls_client"; grep -i error "$W/build.log" | head -3; exit 1; }

hex_of() { python3 -c 'import sys; sys.stdout.write(open(sys.argv[1],"rb").read().hex())' "$1"; }
EC_CERT="$(hex_of "$F/srv.der")"

# A certificate that does not carry the key is refused at startup, saying
# which of the two files is wrong, rather than failing every handshake.
"$W/https" --cert "$F/srv.pem" --key "$F/srved.key" --port 0 > "$W/mismatch.out" 2>&1
if [ "$?" = 2 ] && grep -q "does not carry the key" "$W/mismatch.out"; then ok
else bad "mismatched key and certificate: exit $? $(cat "$W/mismatch.out")"; fi
"$W/https" --cert "$F/srv.pem" --key "$F/no-such.key" --port 0 > "$W/nokey.out" 2>&1
if [ "$?" = 2 ] && grep -q "cannot read a usable key" "$W/nokey.out"; then ok
else bad "unreadable key: exit $? $(cat "$W/nokey.out")"; fi

# serve <conns> <logfile> <cert> <key>: a server that exits after `conns`.
serve() {
    rm -f "$W/port"
    "$W/https" --cert "$3" --key "$4" --port 0 --workers 2 --conns "$1" \
        --root "$W/root" --port-file "$W/port" --alpn http/1.1 > "$2" 2>&1 &
    SRVPID=$!
    for _ in $(seq 1 400); do [ -s "$W/port" ] && break; sleep 0.05; done
    SRVPORT="$(cat "$W/port" 2>/dev/null)"
}
unserve() { kill "$SRVPID" 2>/dev/null; wait "$SRVPID" 2>/dev/null; }
mkdir -p "$W/root"
printf 'served over tls\n' > "$W/root/note.txt"

# This repository's client, trusting the fixture CA. It prints the first
# line of the decrypted reply, so a 200 is the whole handshake answered:
# the chain verified, the CertificateVerify verified, and both Finisheds
# verified, or nothing would have been decrypted.
serve 1 "$W/srv.log" "$F/srv.pem" "$F/srv.key"
if [ -n "$SRVPORT" ]; then
    LAST="$("$W/tlsclient" localhost "$SRVPORT" "$EC_CERT" "" "$F/srvca.pem" 2>&1)"
    printf '%s\n' "$LAST" | grep -q "^REPLY: HTTP/1.1 200 OK" && ok \
        || bad "resid client against the resid server: $(printf '%s' "$LAST" | tr '\n' ' ')"
else bad "https server did not report a port"; fi
unserve

# The same with a P-384 server key (CertificateVerify 0x0503) and an
# Ed25519 one (0x0807): this client verifies both schemes.
for kind in srv384:srvca srved:srvedca; do
    leaf="${kind%%:*}"; ca="${kind##*:}"
    serve 1 "$W/srv_$leaf.log" "$F/$leaf.pem" "$F/$leaf.key"
    if [ -n "$SRVPORT" ]; then
        LAST="$("$W/tlsclient" localhost "$SRVPORT" "$(hex_of "$F/$leaf.der")" "" "$F/$ca.pem" 2>&1)"
        printf '%s\n' "$LAST" | grep -q "^REPLY: HTTP/1.1 200 OK" && ok \
            || bad "resid client against the $leaf server: $(printf '%s' "$LAST" | tr '\n' ' ')"
    else bad "https server did not report a port ($leaf)"; fi
    unserve
done

# Clients that stall mid-handshake -- silent, or with half a ClientHello --
# outnumber the server's two workers; the handshake is a step in each
# worker's event loop, so this repository's client is still served.
serve 0 "$W/srv.log" "$F/srv.pem" "$F/srv.key"
if [ -n "$SRVPORT" ]; then
    python3 - "$SRVPORT" > "$W/stall.pids" <<'PY' &
import socket, sys, time
socks = []
for k in range(30):
    s = socket.create_connection(("127.0.0.1", int(sys.argv[1])))
    if k % 2: s.sendall(bytes.fromhex("160301020001"))
    socks.append(s)
print("ready", flush=True)
time.sleep(20)
PY
    STALL=$!
    for _ in $(seq 1 100); do grep -q ready "$W/stall.pids" 2>/dev/null && break; sleep 0.05; done
    LAST="$(timeout 10 "$W/tlsclient" localhost "$SRVPORT" "$EC_CERT" "" "$F/srvca.pem" 2>&1)"
    printf '%s\n' "$LAST" | grep -q "^REPLY: HTTP/1.1 200 OK" && ok \
        || bad "served past 30 stalled handshakes: $(printf '%s' "$LAST" | tr '\n' ' ')"
    kill "$STALL" 2>/dev/null; wait "$STALL" 2>/dev/null
else bad "https server did not report a port (stall)"; fi
unserve

# A client that does not trust the server's CA gets nothing: refused, not
# downgraded and not served.
serve 1 "$W/srv.log" "$F/srv.pem" "$F/srv.key"
if [ -n "$SRVPORT" ]; then
    LAST="$("$W/tlsclient" localhost "$SRVPORT" "$EC_CERT" "" "$F/other.pem" 2>&1)"
    printf '%s\n' "$LAST" | grep -q "^CERT-FAIL" && ok \
        || bad "an untrusted chain must fail: $(printf '%s' "$LAST" | tr '\n' ' ')"
    printf '%s\n' "$LAST" | grep -q "^REPLY" && bad "an untrusted chain got a reply: $(printf '%s' "$LAST" | tr '\n' ' ')"
else bad "https server did not report a port (2)"; fi
unserve

# openssl, when it is installed: the reference client against the ECDSA
# P-256 server, the P-384 one and the Ed25519 one, and a version this
# server does not speak.
if command -v openssl > /dev/null; then
    serve 2 "$W/ossl_srv.log" "$F/srv.pem" "$F/srv.key"
    if [ -n "$SRVPORT" ]; then
        printf 'GET /files/note.txt HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n' \
            | timeout 180 openssl s_client -connect 127.0.0.1:"$SRVPORT" -CAfile "$F/srvca.pem" \
                -servername localhost -quiet > "$W/ossl.out" 2>"$W/ossl.err"
        grep -q "served over tls" "$W/ossl.out" && ok \
            || bad "openssl s_client: $(tail -2 "$W/ossl.out" | tr '\n' ' ') $(tail -1 "$W/ossl.err")"
        # TLS 1.2 only: refused with protocol_version, so the client never
        # gets a reply at all.
        timeout 60 openssl s_client -connect 127.0.0.1:"$SRVPORT" -CAfile "$F/srvca.pem" \
            -servername localhost -tls1_2 </dev/null > "$W/ossl12.out" 2>&1
        grep -qiE "alert|protocol version|error|no protocols" "$W/ossl12.out" && ok \
            || bad "TLS 1.2 should be refused: $(tail -2 "$W/ossl12.out" | tr '\n' ' ')"
    else bad "https server did not report a port (3)"; fi
    unserve

    serve 1 "$W/ossl_384.log" "$F/srv384.pem" "$F/srv384.key"
    if [ -n "$SRVPORT" ]; then
        printf 'GET /files/note.txt HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n' \
            | timeout 180 openssl s_client -connect 127.0.0.1:"$SRVPORT" -CAfile "$F/srvca.pem" \
                -servername localhost -quiet > "$W/ossl384.out" 2>"$W/ossl384.err"
        grep -q "served over tls" "$W/ossl384.out" && ok \
            || bad "openssl against the P-384 server: $(tail -2 "$W/ossl384.out" | tr '\n' ' ') $(tail -1 "$W/ossl384.err")"
    else bad "https server did not report a port (p384)"; fi
    unserve

    serve 1 "$W/ossl_ed.log" "$F/srved.pem" "$F/srved.key"
    if [ -n "$SRVPORT" ]; then
        printf 'GET /files/note.txt HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n' \
            | timeout 180 openssl s_client -connect 127.0.0.1:"$SRVPORT" -CAfile "$F/srvedca.pem" \
                -servername localhost -quiet > "$W/ossled.out" 2>"$W/ossled.err"
        grep -q "served over tls" "$W/ossled.out" && ok \
            || bad "openssl against the ed25519 server: $(tail -2 "$W/ossled.out" | tr '\n' ' ') $(tail -1 "$W/ossled.err")"
    else bad "https server did not report a port (4)"; fi
    unserve
else
    echo "note: openssl not installed, skipping the s_client cases"
fi

# ── X25519MLKEM768: the post-quantum hybrid group ───────────────────────
# draft-ietf-tls-ecdhe-mlkem, both ends in one process (tests/tls/pqprobe.resid):
# whole handshakes in each group, through a HelloRetryRequest either way,
# and the refusals -- a share of the wrong size, an encapsulation key that
# fails FIPS 203's check, a low-order X25519 half, a group sent twice and a
# second hello without the share asked for are illegal_parameter (47); no
# group in common is handshake_failure (40); the client refuses a server
# share of the wrong size, a group it sent no share for, and a
# HelloRetryRequest that would not change its hello or comes twice.
(cd "$ROOT" && "$COMPILER" tests/tls/pqprobe.resid -o "$W/pqprobe") > "$W/build.log" 2>&1 || {
    echo "FAIL build tests/tls/pqprobe.resid"; grep -i error "$W/build.log" | head -3; exit 1; }
PQ="$(cd "$ROOT" && timeout 120 "$W/pqprobe" 2>&1)"
pqwant() {   # <case> <expected result>
    local got
    got="$(printf '%s\n' "$PQ" | sed -n "s/^CASE $1 //p")"
    if [ "$got" = "$2" ]; then ok; else bad "pq $1: got '$got' want '$2'"; fi
}
pqwant default "ok group=X25519MLKEM768 server=X25519MLKEM768 hrr=false app=true"
pqwant x25519-only-client "ok group=x25519 server=x25519 hrr=false app=true"
pqwant x25519-only-server "ok group=x25519 server=x25519 hrr=false app=true"
pqwant hrr-to-hybrid "ok group=X25519MLKEM768 server=X25519MLKEM768 hrr=true app=true"
pqwant hrr-to-x25519 "ok group=x25519 server=x25519 hrr=true app=true"
pqwant hrr-no-shares "ok group=X25519MLKEM768 server=X25519MLKEM768 hrr=true app=true"
pqwant pq-only-server-x25519-client "server-refused err=8 alert=40"
pqwant p256-only-client "server-refused err=8 alert=40"
pqwant hybrid-share-len 1216
pqwant hybrid-share-short "err=7 alert=47"
pqwant hybrid-share-long "err=7 alert=47"
pqwant hybrid-bad-ek "err=7 alert=47"
pqwant hybrid-low-order-x25519 "err=7 alert=47"
pqwant x25519-share-short "err=7 alert=47"
pqwant duplicate-group "err=7 alert=47"
pqwant no-group-in-common "err=8 alert=40"
pqwant second-hello-without-share "retry=true err=4 alert=47"
pqwant client-hybrid-share-short "refused the server's X25519MLKEM768 key share is not usable"
pqwant client-hybrid-share-long "refused the server's X25519MLKEM768 key share is not usable"
pqwant client-hybrid-low-order "refused the server's X25519MLKEM768 key share is not usable"
pqwant client-unoffered-group "refused the server chose group 24, which this hello carries no share for"
pqwant client-hrr-shared-group "refused the server's HelloRetryRequest asks for X25519MLKEM768, which this client cannot send"
pqwant client-hrr-unoffered-group "refused the server's HelloRetryRequest asks for group 24, which this client cannot send"
pqwant client-hrr-accepted "retry X25519MLKEM768"
pqwant client-shareless-group "refused the server chose X25519MLKEM768, which this hello carries no share for"
pqwant second-hello "shares=1 hybrid=true same-random=true"
pqwant client-second-hrr "refused the server sent a second HelloRetryRequest"

# The same over loopback sockets (tests/tls/pqsock.resid), against both
# servers: the blocking one and the event loop each ask an x25519-first
# client for the hybrid and serve it, and a PQ-only configuration
# (tls_cfg_groups) refuses an x25519-only client with handshake_failure.
(cd "$ROOT" && "$COMPILER" tests/tls/pqsock.resid -o "$W/pqsock") > "$W/build.log" 2>&1 || {
    echo "FAIL build tests/tls/pqsock.resid"; grep -i error "$W/build.log" | head -3; exit 1; }
pqsock() {   # <mode> <expected output, lines joined by |>
    local got
    got="$(cd "$ROOT" && timeout 60 "$W/pqsock" "$1" 2>&1 | tr '\n' '|')"
    if [ "$got" = "$2|" ]; then ok; else bad "pqsock $1: got '$got' want '$2|'"; fi
}
pqsock blocking-hrr "CLIENT X25519MLKEM768 served=true|SERVER X25519MLKEM768"
pqsock loop-hrr "CLIENT X25519MLKEM768 served=true"
pqsock blocking-pq-only "CLIENT the server refused the hello with alert 40|SERVER -1"
pqsock loop-pq-only "CLIENT the server refused the hello with alert 40"

# Against openssl, when it is installed and knows the group (3.5 and
# later): this repository's client against `openssl s_server`, and
# `openssl s_client` against this repository's server, each with the
# hybrid negotiated, with x25519 when the other end has only that, and
# through a HelloRetryRequest either way. A HelloRetryRequest shows as a
# second ClientHello in openssl's trace.
if command -v openssl > /dev/null && openssl list -kem-algorithms 2>/dev/null | grep -qi mlkem768; then
    (cd "$ROOT" && "$COMPILER" tests/tls/pqclient.resid -o "$W/pqclient") > "$W/build.log" 2>&1 || {
        echo "FAIL build tests/tls/pqclient.resid"; grep -i error "$W/build.log" | head -3; exit 1; }
    # ossl_srv <name> <server groups> <client groups> <client shares> <group> <hellos>
    ossl_srv() {
        local name="$1" sg="$2" cg="$3" cs="$4" want="$5" hellos="$6" port="" out
        openssl s_server -accept 0 -naccept 1 -cert "$F/srv.pem" -key "$F/srv.key" -tls1_3 \
            -groups "$sg" -www -trace > "$W/osrv.$name" 2>&1 &
        local pid=$!
        for _ in $(seq 1 200); do
            port="$(grep -oE 'ACCEPT .*:[0-9]+' "$W/osrv.$name" 2>/dev/null | grep -oE '[0-9]+$' | head -1)"
            [ -n "$port" ] && break; sleep 0.05
        done
        if [ -z "$port" ]; then bad "openssl s_server ($name) did not start"; kill "$pid" 2>/dev/null; return; fi
        out="$(cd "$ROOT" && timeout 60 "$W/pqclient" "$port" "$cg" "$cs" 2>&1)"
        wait "$pid" 2>/dev/null
        local n; n="$(grep -c 'ClientHello,' "$W/osrv.$name")"
        if printf '%s\n' "$out" | grep -q "^DIAL-OK group=$want$" && printf '%s\n' "$out" | grep -q '^REPLY HTTP/1.0 200' \
            && [ "$n" = "$hellos" ]; then ok
        else bad "resid client vs openssl s_server ($name): hellos=$n $(printf '%s' "$out" | tr '\n' ' ')"; fi
    }
    ossl_srv hybrid X25519MLKEM768 X25519MLKEM768,x25519,secp256r1 X25519MLKEM768,x25519,secp256r1 X25519MLKEM768 1
    ossl_srv fallback x25519 X25519MLKEM768,x25519,secp256r1 X25519MLKEM768,x25519,secp256r1 x25519 1
    ossl_srv hrr-to-x25519 x25519 X25519MLKEM768,x25519 X25519MLKEM768 x25519 2
    ossl_srv hrr-to-hybrid X25519MLKEM768 X25519MLKEM768,x25519 x25519 X25519MLKEM768 2

    # ossl_cli <name> <s_client groups> <expected regex> <hellos>
    serve 6 "$W/pq_srv.log" "$F/srv.pem" "$F/srv.key"
    if [ -n "$SRVPORT" ]; then
        ossl_cli() {
            local name="$1" g="$2" want="$3" hellos="$4" n
            printf 'GET /files/note.txt HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n' \
                | timeout 60 openssl s_client -connect 127.0.0.1:"$SRVPORT" -CAfile "$F/srvca.pem" \
                    -servername localhost -groups "$g" -msg -ign_eof > "$W/ocli.$name" 2>&1
            n="$(grep -c 'ClientHello' "$W/ocli.$name")"
            if grep -q "served over tls" "$W/ocli.$name" && grep -qE "$want" "$W/ocli.$name" && [ "$n" = "$hellos" ]; then ok
            else bad "openssl s_client vs resid server ($name): hellos=$n $(grep -E 'group|Temp Key|alert' "$W/ocli.$name" | tr '\n' ' ')"; fi
        }
        ossl_cli hybrid X25519MLKEM768 "Negotiated TLS1.3 group: X25519MLKEM768" 1
        ossl_cli default "X25519MLKEM768:X25519:secp256r1" "Negotiated TLS1.3 group: X25519MLKEM768" 1
        ossl_cli fallback x25519 "Peer Temp Key: X25519" 1
        ossl_cli hrr-to-hybrid "x25519:X25519MLKEM768" "Negotiated TLS1.3 group: X25519MLKEM768" 2
        ossl_cli hrr-to-x25519 "secp256r1:x25519" "Peer Temp Key: X25519" 2
        # No group in common: refused with handshake_failure, never served.
        timeout 60 openssl s_client -connect 127.0.0.1:"$SRVPORT" -CAfile "$F/srvca.pem" \
            -servername localhost -groups secp256r1 </dev/null > "$W/ocli.nogroup" 2>&1
        grep -q "handshake failure" "$W/ocli.nogroup" && ! grep -q "served over tls" "$W/ocli.nogroup" && ok \
            || bad "no group in common should be handshake_failure: $(grep -i alert "$W/ocli.nogroup" | tr '\n' ' ')"
    else bad "https server did not report a port (pq)"; fi
    unserve
else
    echo "note: openssl with X25519MLKEM768 not installed, skipping the hybrid interop cases"
fi

# ── the client against our own server, in one process ──────────────────
# The other direction of the same code: a handshake both ends implement,
# one request, and the reply decrypted. `tests/tls/client.resid` starts a
# server on a loopback port and dials it, so a case that passes has proved
# the chain, the name, the CertificateVerify and the application records in
# one go -- the client reads with the server's traffic secret, which is the
# mistake that completes a handshake and then fails every record.
(cd "$ROOT" && "$COMPILER" tests/tls/client.resid -o "$W/tlsclient2") > "$W/build.log" 2>&1 || {
    echo "FAIL build tests/tls/client.resid"; grep -i error "$W/build.log" | head -3; exit 1; }
timeout 180 "$W/tlsclient2" > "$W/client.out" 2>&1
if grep -q "^DIAL-OK" "$W/client.out" && grep -q "^REPLY HTTP/1.1 200" "$W/client.out" \
    && grep -q "^REPLY-BODY hello from the tls client" "$W/client.out"; then ok
else bad "client against our own server: $(tail -3 "$W/client.out" | tr '\n' ' ')"; fi

# The same certificate also carries an iPAddress SAN, and a client that
# asks for 127.0.0.1 has to verify against that rather than being refused
# for a name match it never tried: an address SAN is raw bytes and matches
# exactly, with no wildcard to fall back on.
timeout 180 "$W/tlsclient2" 127.0.0.1 > "$W/client_ip.out" 2>&1
grep -q "^DIAL-OK" "$W/client_ip.out" && ok \
    || bad "iPAddress SAN: $(tail -2 "$W/client_ip.out" | tr '\n' ' ')"

# And an address the certificate does not carry is refused: 127.0.0.1 in a
# certificate is not a wildcard for the whole loopback.
timeout 180 "$W/tlsclient2" 127.0.0.2 > "$W/client_ip2.out" 2>&1
grep -q "not trusted for '127.0.0.2'" "$W/client_ip2.out" && ok \
    || bad "wrong iPAddress SAN refused: $(tail -2 "$W/client_ip2.out" | tr '\n' ' ')"

# ALPN is negotiated or it is nothing: offering h2 first and http/1.1
# second still ends in http/1.1, because the server chooses out of the
# intersection and the client reports what came back over the wire. A client
# that reported its own first choice would pass the first case while
# speaking a protocol the server never agreed to. Offering only h2 to a
# server that speaks http/1.1 gets no ALPN at all, which RFC 7301 allows --
# and "no ALPN" has to survive as no ALPN, not as an invented one.
timeout 180 "$W/tlsclient2" alpn-h2first > "$W/client_alpn.out" 2>&1
grep -q "^DIAL-OK alpn=http/1.1$" "$W/client_alpn.out" && ok \
    || bad "the server's choice wins over the client's order: $(grep -E '^DIAL' "$W/client_alpn.out" | tr '\n' ' ')"
timeout 180 "$W/tlsclient2" alpn-h2only > "$W/client_noalpn.out" 2>&1
grep -q "^DIAL-OK alpn=$" "$W/client_noalpn.out" && ok \
    || bad "declined ALPN is not an invented one: $(grep -E '^DIAL' "$W/client_noalpn.out" | tr '\n' ' ')"

# The address parser itself: four dotted octets, `::` in its several
# forms, and a hard no for anything that is not a literal. A name must not
# be able to produce address bytes, or "checked the address" is not a check.
"$W/tlsclient2" parse > "$W/ip.out" 2>&1
grep -q "^127.0.0.1 -> 4 bytes 7f000001$" "$W/ip.out" \
&& grep -q "^127.0.0.10 -> 4 bytes 7f00000a$" "$W/ip.out" \
&& grep -q "^:: -> 16 bytes 00000000000000000000000000000000$" "$W/ip.out" \
&& grep -q "^2001:db8::1 -> 16 bytes 20010db8000000000000000000000001$" "$W/ip.out" \
&& grep -q "^1:2:3:4:5:6:7:8 -> 16 bytes 00010002000300040005000600070008$" "$W/ip.out" \
&& [ "$(grep -cE '^(256\.1\.1\.1|1\.2\.3|cafe|1:2:3:4:5:6:7|localhost) -> 0 bytes $' "$W/ip.out")" = 5 ] && ok \
    || bad "address literals: $(tr '\n' ' ' < "$W/ip.out")"
# IPv6 forms byte for byte: the `::` closes the zero run where it is
# written, not at the end, so `::1` is the loopback and not `1::`. A
# certificate for one of these must never be matched against the other.
[ "$(grep -c '^IPV6 ok ' "$W/ip.out")" = 43 ] && [ "$(grep -c '^IPV6 BAD ' "$W/ip.out")" = 0 ] && ok \
    || bad "IPv6 literals: $(grep '^IPV6 BAD' "$W/ip.out" | tr '\n' ' ')"

# A trust store that does not contain the issuer is refused, and the
# handshake says which name it could not verify rather than hanging up
# silently: no store means nothing is trusted.
timeout 180 "$W/tlsclient2" otherhost > "$W/client_bad.out" 2>&1
grep -q "not trusted for 'otherhost'" "$W/client_bad.out" && ok \
    || bad "untrusted name refused: $(tail -2 "$W/client_bad.out" | tr '\n' ' ')"

# Channel binding (PLAN-labels.md §6.5): both ends derive one exporter
# (RFC 9266), so the server's challenge_with_channel equals the client's,
# and a second connection gives another value.
(cd "$ROOT" && "$COMPILER" tests/tls/exporter.resid -o "$W/exporter") > "$W/build.log" 2>&1 || {
    echo "FAIL build tests/tls/exporter.resid"; grep -i error "$W/build.log" | head -3; exit 1; }
(cd "$ROOT" && timeout 120 "$W/exporter") > "$W/exporter.out" 2>&1
grep -q "^EXPORTER same=true second_same=true differ=true len=true$" "$W/exporter.out" && ok \
    || bad "channel binding: $(tail -2 "$W/exporter.out" | tr '\n' ' ')"

# ── large transfers and keep-alive ─────────────────────────────────────
# Bodies bigger than one record, both ways, against a wall-clock bound: the
# record paths are linear (8 MiB takes about half a second here; a path
# that copied everything received so far on each record would not finish). A GET whose head and body
# arrive in different records has to read the body with the connection the
# head was read on, and the blocking server's second reply on a kept-alive
# connection has to go out under the next sequence number, not a reused
# nonce.
(cd "$ROOT" && "$COMPILER" tests/tls/bulk.resid -o "$W/bulk") > "$W/build.log" 2>&1 || {
    echo "FAIL build tests/tls/bulk.resid"; grep -i error "$W/build.log" | head -3; exit 1; }
bulk_case() {   # <name> <expect-regex> <args...>
    local name="$1" want="$2"; shift 2
    local t0 t1 out
    t0=$(date +%s)
    out="$(cd "$ROOT" && timeout 120 "$W/bulk" "$@" 2>&1)"
    t1=$(date +%s)
    if ! printf '%s\n' "$out" | grep -qE "$want"; then bad "$name: $(printf '%s' "$out" | tr '\n' ' ')"
    elif [ $((t1 - t0)) -gt 30 ]; then bad "$name took $((t1 - t0)) s (bound 30 s)"
    else ok; fi
}
bulk_case "GET spanning two records" '^GET status=200 len=20000 same=true err=$' get 20000
bulk_case "GET of 8 MiB" '^GET status=200 len=8388608 same=true err=$' get 8388608
bulk_case "PUT of 8 MiB" '^PUT status=200 same=true ' put 8388608
bulk_case "keep-alive on the blocking server" '^SERVE served=2 one=true two=true$' serve

# Chunked response bodies (lib/tlsclient.resid's https_dechunk).
cout="$(cd "$ROOT" && "$COMPILER" test tests/tls/chunked_test.resid 2>&1)"
if printf '%s\n' "$cout" | grep -q '^Failures: 0 '; then ok; else bad "chunked bodies: $(printf '%s' "$cout" | grep -E 'Failures|✗' | tr '\n' ' ')"; fi

echo "tls: $pass passed, $fail failed"
[ "$fail" -eq 0 ]