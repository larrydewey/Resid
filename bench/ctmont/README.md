# Constant-time modular arithmetic benchmarks

`modexp.resid` times `lib/ctmont.resid` against the variable-time
`lib/bignum.resid` at 1024, 2048 and 4096 bits; `paillier.resid` times
`lib/cggmp_secret_paillier.resid` against `lib/paillier.resid` on a
2048-bit key. Each checks that both paths agree.

    build/boot/stage2.bin bench/ctmont/modexp.resid -o /tmp/modexp && /tmp/modexp
    build/boot/stage2.bin bench/ctmont/paillier.resid -o /tmp/paillier && /tmp/paillier

Results on the development laptop (2026-12-11, microseconds a call):

| Modulus / exponent | bignum, master | bignum, this branch | ctmont, w = 4 | ctmont, w = 5 | ctmont, public exponent |
|---|---:|---:|---:|---:|---:|
| 1024 / 1024 | 818 | 622 | 445 | 463 | 409 |
| 1024 / 256 | 228 | 170 | 117 | 130 | 116 |
| 2048 / 2048 | 8 197 | 6 569 | 5 201 | 5 111 | 4 742 |
| 2048 / 1024 | 4 114 | 3 227 | 2 561 | 2 595 | 2 408 |
| 2048 / 256 | 1 144 | 945 | 698 | 716 | 655 |
| 4096 / 4096 | 53 319 | 54 100 | 43 066 | 41 643 | 39 776 |
| 4096 / 2048 | 26 931 | 27 458 | 21 313 | 20 950 | 20 099 |
| 4096 / 256 | 4 231 | 4 124 | 2 767 | 2 888 | 2 700 |

"This branch" is the same bignum code under the compiler change here
(functions with a multiply of 2048 bits or more stay out of line); the
4096-bit rows are within run-to-run noise of master.

The constant-time exponentiation this replaces (`csp_mont_pow_n2`: bit by
bit, always multiplying, 64-bit-limb reduction) took 59 500 at 4096 / 2048.
A 4-bit window wins up to 512-bit exponents and a 5-bit one beyond
(`ctm_window`).

| Paillier, 2048-bit N | paillier.resid (variable time) | constant time |
|---|---:|---:|
| Encrypt, any key | 27 155 | 20 504 |
| Encrypt, own key (CRT) | 27 155 | 9 503 |
| Decrypt (CRT) | 27 031 | 5 208 |
| Decrypt (lambda, windowed) | - | 21 225 |
| c^s, s of 256 bits | 3 890 | 2 773 |
| c^s, s of 768 bits | - | 8 083 |
| Public key preparation | - | 262 |
| Secret key preparation (once a key) | - | 7 077 |

Montgomery multiplication: 320 ns at 1024 bits, 1 890 ns at 2048, 8 130 at
4096. At 2048 bits the wide-integer form (one 4096-bit product, one low
product, one more product) measured 1 898 ns and a 64-bit-limb CIOS 1 876
ns, so the wide form stays; at 4096 bits two 2048-bit limbs (8 155 ns)
beat one 8192-bit product (10 465 ns).
