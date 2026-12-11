# Secret-type audit

This is the audit gate for private and sensitive values. `Secret(T)` is not a
documentation marker: it is the compiler's taint, zeroization and register
safety mechanism. A value that can be a private key, share, nonce, seed,
plaintext or session secret must not be carried in a plain type across a
cryptographic operation.

## Current result

The standard library's generic cryptographic modules already carry secret
instantiations (`ecdsa`, `ed25519`, `x25519`, AES, SHA, Argon2, HPKE's generic
engine, TLS keys, TPM/SPDM secrets). The coverage gate reports 566 secret
library functions; 471 are reached by the constant-time cases and 108 cases
pass under memcheck (2026-12-11).

The CGGMP21 reference implementation is **not** secret-typed. Its private
material is plain `List(UInt(64))` in `CgConfig`, `CgCtx`, `PaillierSec`,
`PaillierPub` internals and the keygen/reshare state. That code is a
public-value, variable-time protocol oracle for differential testing only. It
must not be linked into a program that accepts real key material. This is a
release blocker, not a passing claim.

`lib/cggmp_secret_types.resid` defines `CgSecretMaterial` with every private
field as `List(Secret(UInt(8)))` and no plain conversion. It is the required
storage shape for production CGGMP material. `lib/cggmp_secret_config.resid`
adds secret byte-to-scalar/Paillier conversions and `cggmp_secret_protocol.resid`
adds a secret `CgSecretCtx` private-state shape. and a secret ECDSA-share tweak;
every operation stays `Secret` and the module has no declassification.
`lib/cggmp_secret_scalar.resid`
provides the real `Secret(UInt(576))` P-256 scalar path (add, multiply,
inverse, lift) with no declassification. The existing `CgConfig` remains a
test/oracle shape until the protocol is refactored to consume this type.
`lib/ctmont.resid` is the constant-time modular arithmetic CGGMP's secret
path is built on: Montgomery multiplication, contexts for secret or public
odd moduli, a fixed-window exponentiation for secret exponents and one for
public exponents, at 1024, 2048 and 4096 bits. `lib/cggmp_secret_paillier.resid`
is Paillier over it for N of 2048 bits: encryption under any key, encryption
and decryption by CRT under one's own, lambda decryption (kept for
comparison) and the homomorphic sum and scaling. Neither declassifies.
Both are checked against Python's `int`/`pow` (`tests/crypto/gen_ctmont.py`,
`gen_cggmp_secret_paillier.py`) and under memcheck (`tests/ct/ctmontprobe.resid`).
They are not yet wired into the protocol: see "CGGMP secret operations"
below for what each step will call.

`declassify` is allowed only at an explicitly named publication boundary. No
`declassify` occurs in `lib/cggmp*.resid`. No wrapper is permitted to turn a
private key into a plain value and then feed it to a variable-time backend.

## CGGMP secret operations

Every big-integer and curve operation in `lib/cggmp*.resid` and
`lib/paillier.resid` that touches a secret, by kind. S is secret, P public.
"Width" is the declared width the constant-time code runs over, whatever
the value: a secret exponent is always read in full.

The types enforce the split. Bases, moduli and secret exponents are
`Secret` words: a public value is lifted with `classify` and then treated
as secret, never the reverse. The public-exponent path (`ctm_pow_pub_m`,
`ctm_pub_digits`) takes its exponent as plain `List(UInt(64))`/`List(Int)`,
so a secret exponent cannot reach it, and the variable-time `bignum.resid`
takes only plain limbs, so a secret cannot reach it either, without a
`declassify` the audit would name.

### Paillier and Pedersen (lib/ctmont.resid, lib/cggmp_secret_paillier.resid)

| Operation | Where | Base | Exponent | Modulus | Constant-time function |
|---|---|---|---|---|---|
| Encrypt under own key: (1 + mN) rho^N | keygen shares, `ps_start` K and G, MtA F, `bl_r2`, enc/encelg/logstar/affp provers, `nth` A | m S, rho S | N P (2048) | N^2 P, by CRT mod p^2, q^2 S | `csp_enc_own` (`ctm_pow_pub_m` mod p^2 and q^2, `csp_crt2`) |
| Encrypt under a peer's key | keygen and reshare shares, MtA D, affg/affp provers | m S, rho S | N P (2048) | N^2 P | `csp_enc` (`ctm_pow_pub_m`) |
| (N+1)^m | inside both | - | m S | N^2 P | `csp_gm`: 1 + mN, no exponentiation |
| Decrypt | `kg4_check`, `rsh_decrypt_verified`, `ps3_sums`, `bl_peer_check`, abort openings | c P | p - 1, q - 1 S (1024) | p^2, q^2 S | `csp_dec` (CRT, exact division by p^-1 mod 2^2048, branch-free recombination) |
| Scale a ciphertext: c^s | MtA `K_j^a` (s 256), affg/affp `C^alpha` (alpha 768) | c P | s S, signed | N^2 P | `csp_scale`; a signed s goes in as s + 2^w with c^-2^w from public data |
| Ciphertext product | MtA, affg/affp | P or S | - | N^2 P | `csp_add` |
| Pedersen s^x t^y | every prover (`ped_commit`) | s, t P | x, y S, signed (up to 4864) | N-hat P | `ctm_pow_m` twice (offset as above) |
| Response rho^e r | enc, affg, affp, logstar, encelg, nth provers | rho, r S | e P (256) | N P | `ctm_pow_pub_m`, then `ctm_mul` |
| prm: t^a, a below phi | `prm_prove` (80 draws) | t P | a S (2048) | N P | `ctm_pow_m` |
| mod: y^((phi+4)/8)^2, y^(N^-1 mod phi) | `mod_prove` | y S, P | S (2048) | N P | `ctm_pow_m` |
| fac: c_q^alpha t^r | `fac_prove` | P | S (1792, 4864) | N-hat P | `ctm_pow_m` |
| Pedersen setup s = t^lambda | `pedersen_generate` | t S until published | lambda S | N S until published | `ctm_pow_m` |
| Opening rho = hidden^(N^-1 mod phi) | `cg_open_with` (abort) | hidden P | S (2048) | N P, by CRT | `ctm_pow_m` mod p, q |
| Inverses mod a secret prime | key load (q^-1 mod p, q^-2 mod p^2), `N^-1 mod phi` | S | p - 2, phi(p^2) - 1 S | p, p^2 S | `csp_inv_p`, `ctm_pow` (Fermat) |
| Exact division | L(u) = (u - 1)/N or /p | S | - | 2^2048 | multiply by `ctm_inv2k` |

### Scalars and points (lib/cggmp_secret_scalar.resid, p256 secret instance)

| Operation | Where | Secret | Function |
|---|---|---|---|
| Scalar add, multiply, negate | Horner/Lagrange, `cg_sigma`, reshare, every proof response z = alpha + e x | shares, nonces k, gamma, chi, masks | `cggmp_secret_scalar_add/mul` |
| Scalar inverse | `sc_nat_inv` of secret values (`rsh`, tweak) | S | `cggmp_secret_scalar_inv` (Fermat) |
| k G, k P | `cv_mul_base`/`cv_mul` with secret k: commits, Gamma, `ps_r3`, `ps_r5`, `ps_r6`, every curve prover | k S, point P | p256 secret instance (masked ladder) |

### Sampling and tests on secrets

| Site | Hazard in the oracle | Constant-time form |
|---|---|---|
| `zk_draw_below(rnd, pos, phi)` (`prm`, `pedersen_generate`) | rejection against secret phi: the loop count leaks | scan every candidate, select the first accepted with a mask; same output |
| `zk_draw_unit`, `cg_unit` (rho, r, s, alpha, tau) | gcd on a secret candidate; rejection count | units of N are accepted with probability 1 - 2^-1000: a masked unit test (`p` and `q` divisibility by CRT for one's own N, a constant-time gcd for a peer's) over a fixed number of candidates |
| `mod_is_qr` / `mod_make_qr` | `&&` and early returns on secret Legendre symbols | Euler's criterion mod p and q both computed, the four candidates selected by masks |
| `bn_safe_prime` (keygen) | sieve and Miller-Rabin on candidates | rejected candidates are discarded and independent of the accepted one; the accepted prime is checked and then used only through the constant-time path |
| `cv_mul_base(0)` zero checks | early exit on a zero secret scalar | the masked ladder handles 0 |
| `paillier_sec` `None`, `sc_nat_inv` `[]` | branch on invertibility of a secret | key material is checked once at key generation; at use, inverses are total (Fermat) |

### Publication points

A secret becomes public only here, each a named `declassify` in Part 2:
ciphertexts, Pedersen commitments, proof commitments and responses, the
points the rounds send (Gamma, Delta, the ElGamal pairs, S), the keygen
commitments and public key, the signature share sigma, and the
identifiable-abort openings, which reveal k and gamma by design.

## Required before production

1. Store ECDSA shares, ElGamal secrets, Paillier `p/q`, Pedersen `lambda`,
   RID/chain keys, session seeds and nonces as `List(Secret(UInt(8)))` (or a
   secret fixed-width scalar where the width is bounded).
2. Implement secret big-integer add, subtract, multiply, comparison-masked
   reduction, inversion, exponentiation, gcd and Paillier decryption without
   branching on a secret limb. Keep the ciphertext public; keep plaintexts and
   keys secret.
3. Make the CGGMP proof statements operate on secret-typed witnesses and keep
   only public commitments, ciphertexts and verdicts in transcript bytes.
4. Add a memcheck case for every secret function; the coverage gate must reach
   every one with no waiver.
5. Keep the current public CGGMP implementation behind a test-only name or
   package boundary so production code cannot select it accidentally.

Until those steps pass, Layer 8 is **open** and the CGGMP21 implementation is
**not production-safe**.
