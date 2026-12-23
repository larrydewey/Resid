#!/usr/bin/env python3
"""Runs gate G1's benches (run.sh builds what they need) and prints a
Markdown report: every step of a frame on its own, and a verdict against
each limit of PLAN-gpu-host.md §11."""
import glob, os, platform, statistics, subprocess, sys

OUT, QUICK = sys.argv[1], "--quick" in sys.argv
STEPS = "make encode cross decode record device copy finish answer total put".split()
REPEATS = 1 if QUICK else 3


def cores():
    """The first CPU of each physical core this process may use."""
    seen = {}
    for c in sorted(os.sched_getaffinity(0)):
        try:
            t = f"/sys/devices/system/cpu/cpu{c}/topology/"
            k = (open(t + "physical_package_id").read(), open(t + "core_id").read())
        except OSError:
            k = c
        seen.setdefault(k, c)
    return list(seen.values())


CPUS = sorted(os.sched_getaffinity(0))
PIN = (cores() + CPUS)[:2] if len(cores()) >= 2 else CPUS[:2]


def run(cmd, pinned):
    if pinned:
        cmd = ["taskset", "-c", ",".join(map(str, PIN))] + cmd
    p = subprocess.run(cmd, capture_output=True, text=True, timeout=600)
    if p.returncode:
        sys.exit(f"{' '.join(cmd)}: exit {p.returncode}\n{p.stderr}")
    rows = [list(map(int, l.split())) for l in p.stdout.splitlines()]
    return rows[len(rows) // 20:], p.stderr       # the first ones warm up


def ours(pinned, *a):
    rows, _ = run([OUT + "/program", *map(str, a)], pinned)
    return [dict(zip(STEPS, r)) for r in rows]


def c(pinned, *a):
    return run([OUT + "/baseline", *map(str, a)], pinned)[0]


def q(xs, p):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(p * len(xs)))] / 1000


def spread(runs, p):
    """The quantile over all repeats, and its range from one to another."""
    each = [q(r, p) for r in runs]
    return f"{q([x for r in runs for x in r], p):.1f} ({min(each):.1f}-{max(each):.1f})"


class Busy:
    """Every CPU but the two pinned ones (or as many, unpinned) at work."""
    def __init__(self, on, pinned):
        rest = [x for x in CPUS if x not in PIN]
        self.cmds = [(["taskset", "-c", str(x)] if pinned else []) + [sys.executable, "-I", "-c", "while True: pass"] for x in rest] if on else []

    def __enter__(self):
        self.ps = [subprocess.Popen(x) for x in self.cmds]

    def __exit__(self, *_):
        for p in self.ps:
            p.kill()
            p.wait()


verdicts = []


def verdict(name, setup, got, limit, unit, least=False):
    ok = got >= limit if least else got < limit
    verdicts.append((name, setup, f"{got:.2f}" if limit < 10 else f"{got:.1f}", f"{'>=' if least else '<'} {limit} {unit}", "pass" if ok else "FAIL"))


def boundary(f):
    return f["make"] + f["encode"] + f["cross"] + f["decode"] + f["record"] + f["finish"] + f["answer"]


def table(head, rows):
    print("| " + " | ".join(head) + " |\n|" + "---|" * len(head))
    for r in rows:
        print("| " + " | ".join(map(str, r)) + " |")
    print(flush=True)


def machine():
    info = open("/proc/cpuinfo").read()
    model = next((l.split(":")[1].strip() for l in info.splitlines() if l.startswith("model name")), "?")
    gov = {open(g).read().strip() for g in glob.glob("/sys/devices/system/cpu/cpu*/cpufreq/scaling_governor")}
    dev = run([OUT + "/baseline", "record", "1", "1", "0"], False)[1].strip()
    print(f"- CPU: {model}, {len(CPUS)} CPUs, governor {', '.join(sorted(gov)) or 'not readable'}{', a virtual machine' if 'hypervisor' in info else ''}")
    print(f"- Kernel: {platform.release()}\n- Vulkan device: {dev}\n- Pinned runs: CPUs {PIN[0]} and {PIN[1]}\n")
    return "llvmpipe" in dev


software = machine()
b1, b2, b2s, b3, b4, pace = [], [], [], [], [], []
for pinned in (False, True):
    for busy in (False, True):
        setup = f"{'pinned' if pinned else 'free'}, {'busy' if busy else 'idle'}"
        print(f"... {setup}", file=sys.stderr, flush=True)
        n = 1000 if QUICK else 3400
        with Busy(busy, pinned):
            w, wc, f2, f2c, b2c = [], [], [], [], []
            for _ in range(REPEATS):
                w.append(ours(pinned, "decode", n, 0, 0, 1))
                wc.append(c(pinned, "wake", n, 0))
                f2.append(ours(pinned, "record", n, 64, 240, 2))
                f2c.append(c(pinned, "wake", n // 4, 240))
                b2c.append(c(pinned, "record", 1000, 64, 0))
            up, upc, upr = [], [], []
            for _ in range(REPEATS):
                up.append(ours(pinned, "upload", 40, 0, 0, 1))
                upc.append(c(pinned, "copy", 40))
                upr.append(c(pinned, "relay", 40))
            rec = {k: [ours(pinned, "record", 80, k, 0, 1) for _ in range(REPEATS)] for k in (1000, 2500, 5000)}
            recc = {k: c(pinned, "record", 200, k, 0) for k in (1000, 2500, 5000)}
            if not software:
                for _ in range(REPEATS):
                    x = [f["total"] for f in ours(pinned, "device", n // 2, 64, 240, 1)]
                    pace.append((setup, x, [r[0] + r[1] for r in c(pinned, "device", n // 2, 64, 240)]))
        # B1
        cross = [[f["cross"] for f in r] for r in w]
        b1.append((setup, spread(cross, .5), spread(cross, .99), spread([[r[0] for r in x] for x in wc], .5), spread([[r[0] for r in x] for x in wc], .99), spread([[f["answer"] for f in r] for r in w], .99), spread([[r[1] for r in x] for x in wc], .99)))
        verdict("B1 wake-up p99", setup, q([x for r in cross for x in r], .99), 50, "us")
        # B2
        fr = [f for r in f2 for f in r]
        tot = [[boundary(f) for f in r] for r in f2]
        work = [[boundary(f) - f["cross"] for f in r] for r in f2]
        b2.append((setup, spread(tot, .5), spread(tot, .99), spread(work, .5), spread(work, .99), spread([[r[0] for r in x] for x in f2c], .5), spread([[r[0] for r in x] for x in f2c], .99)))
        b2s.append((setup, *(f"{q([f[s] for f in fr], .5):.1f} / {q([f[s] for f in fr], .99):.1f}" for s in ("make", "encode", "cross", "decode", "record", "finish", "answer")), f"{q([r[0] for x in b2c for r in x], .5):.1f}"))
        verdict("B2 boundary median", setup, q([x for r in tot for x in r], .5), 100, "us")
        verdict("B2 boundary p99", setup, q([x for r in tot for x in r], .99), 250, "us")
        # B3
        ks = sorted(rec)

        def slope(get):
            return statistics.linear_regression(ks, [get(k) for k in ks]).slope * 1000
        per = lambda s: slope(lambda k: q([f[s] for r in rec[k] for f in r], .5))
        total = slope(lambda k: q([boundary(f) - f["cross"] - f["answer"] for r in rec[k] for f in r], .5))
        b3.append((setup, *(f"{per(s):.0f}" for s in ("make", "encode", "decode", "record")), f"{total:.0f}", f"{slope(lambda k: q([r[0] for r in recc[k]], .5)):.0f}"))
        verdict("B3 per command", setup, total / 1000, 1, "us")
        # B4
        a = q([f["put"] for r in up for f in r], .5)
        b = q([f["copy"] for r in up for f in r], .5)
        z = q([r[0] for x in upc for r in x], .5)
        b4.append((setup, spread([[f["put"] for f in r] for r in up], .5), spread([[f["copy"] for f in r] for r in up], .5), spread([[r[0] for r in x] for x in upc], .5), f"{(a + b) / z:.2f}", " + ".join(f"{q([r[i] for x in upr for r in x], .5):.1f}" for i in (0, 1)), f"{q([r[0] + r[1] for x in upr for r in x], .5) / z:.2f}"))
        verdict("B4 both copies", setup, (a + b) / z, 2.2, "times C's one")
        verdict("B4 slower copy's speed", setup, 100 * z / max(a, b), 80, "% of C's", True)

print("Microseconds unless it says otherwise. A quantile over all repeats is\nfollowed by its lowest and highest in one repeat.\n")
print("## Verdicts\n")
table(["bench", "setup", "measured", "limit", ""], verdicts)
print("## B1: an empty frame, sent and waited for\n")
table(["setup", "wake p50", "wake p99", "C wake p50", "C wake p99", "answer p99", "C answer p99"], b1)
print("## B2: 64 commands a frame at 240 Hz, two frames in flight\n\n`boundary` is everything from making the commands to holding the answer,\nthe device left out; `work` the same without the sleeping host's wake-up.\n")
table(["setup", "boundary p50", "boundary p99", "work p50", "work p99", "C wake at 240 Hz p50", "p99"], b2)
print("Each step, p50 / p99, and C recording the same 64 commands:\n")
table(["setup", "make", "encode", "cross", "decode", "record", "finish", "answer", "C record"], b2s)
print("## B3: nanoseconds a command, from 1,000, 2,500 and 5,000 a frame\n")
table(["setup", "make", "encode", "decode", "record", "all", "C record"], b3)
print("## B4: 16 MiB a frame\n\n`C, two processes` makes the same two copies with `memcpy`: what this\nmachine asks for them, whoever makes them.\n")
table(["setup", "program to arena", "arena to device memory", "C, one copy", "both / C", "C, two processes", "the same / C"], b4)
if pace:
    print("## Pacing: whole frames against C's, one by one\n")
    rows = []
    for s in dict.fromkeys(p[0] for p in pace):
        d = [x - y for p in pace if p[0] == s for x, y in zip(p[1], p[2])]
        rows.append((s, f"{q(d, .5):.1f}", f"{q(d, .99):.1f}", "pass" if q(d, .99) < 500 else "FAIL"))
    table(["setup", "difference p50", "p99", "< 500 us"], rows)
else:
    print("The device is the CPU itself, so whole frames and pacing were not\ncompared: they are for a real card (G1b).")
