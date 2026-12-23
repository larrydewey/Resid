#!/usr/bin/env bash
# The system calls a graphics driver makes inside the GPU host
# (PLAN-gpu-host.md §8.2, §12), before the seccomp filter and after it.
#
#   tools/gpu/census.sh LAUNCH HOST [RAW]
#
# LAUNCH is tests/gpu/launch.c built, HOST the resid-gpu-host beside it.
# Needs strace and root: the host refuses to run traced, so strace attaches
# after that check, while the host waits for its challenge's answer, which
# only CAP_SYS_PTRACE may do (the host is not dumpable). Prints the census;
# RAW keeps the trace.
set -euo pipefail
LAUNCH="$1"; HOST="$2"; RAW="${3:-}"
[ "$(id -u)" = 0 ] || { echo "census: needs root" >&2; exit 2; }
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
mkfifo "$W/go"
"$LAUNCH" "$(sha256sum "$HOST" | cut -c1-64)" census < "$W/go" > "$W/out" 2> "$W/err" & L=$!
exec 9> "$W/go"
for _ in $(seq 100); do [ -s "$W/out" ] && break; sleep 0.05; done
P="$(sed -n 1p "$W/out")"
[[ "$P" =~ ^[0-9]+$ ]] || { echo "census: no host" >&2; exit 1; }
strace -f -y -o "$W/trace" -p "$P" 2> "$W/strace" & S=$!
for _ in $(seq 100); do grep -q attached "$W/strace" && break; sleep 0.05; done
echo go >&9; exec 9>&-
wait "$L"; wait "$S" || true
[ -n "$RAW" ] && cp "$W/trace" "$RAW"
python3 -I - "$W/trace" "$W/err" "$W/out" <<'P'
import re, subprocess, sys
trace, err, out = (open(p, errors="replace").read() for p in sys.argv[1:])
kern = subprocess.run(["uname", "-r"], capture_output=True, text=True).stdout.split("-")[0]
phase, seen, exe, refused, opens = "A", {"A": {}, "B": {}}, {"A": 0, "B": 0}, {}, set()
for l in trace.splitlines():
    m = re.match(r"\d+ +(?:<\.\.\. )?(\w+)(?:\(| resumed>)(.*)", l)
    if not m:
        continue
    name, rest = m.groups()
    if "resumed>" not in l:
        seen[phase][name] = seen[phase].get(name, 0) + 1
    if name in ("mmap", "mprotect") and "PROT_EXEC" in rest:
        exe[phase] += 1
    if phase == "B" and re.search(r"= -1 (EPERM|ENOSYS)", rest):
        a = re.sub(r"0x[0-9a-f]+", "0x..", rest.split(" = ")[0]) if name in ("prctl", "ioctl", "memfd_create", "openat", "clone3", "fcntl") else ""
        refused.setdefault(name, set()).add(re.search(r"= -1 (\w+)", rest).group(1) + (" " + a if a else ""))
    if name == "openat" and phase == "A":
        p = re.search(r'"([^"]*)"', rest)
        if p:
            opens.add(("no  " if "= -1" in rest else "yes ") + re.sub(r"(cpu|renderD)\d+", r"\1N", re.sub(r"\.so[.\d]*$", ".so", p.group(1))))
    if name == "seccomp" and "TSYNC" in rest:
        phase = "B"
if phase == "A":
    sys.exit("census: the filter was never installed")
print(f"# What the driver of `{err.strip().splitlines()[-1]}` asks of the kernel inside the")
print(f"# GPU host. Linux {kern}. Written by tools/gpu/census.sh; the numbers vary from run to run.")
for p, t in (("A", "Phase A: under Landlock, until the filter"), ("B", "Phase B: under the filter (both pipelines again, a dispatch, a draw, one frame each way, the end)")):
    print(f"\n## {t}\n")
    for n, c in sorted(seen[p].items()):
        print(f"{n:24}{c}")
    print(f"\nexecutable mappings      {exe[p]}")
print("\n## Refused in phase B, by the policy\n")
print("\n".join(f"{n:24}{x}" for n in sorted(refused) for x in sorted(refused[n])) or "nothing")
print("\n## Files opened in phase A (`no`: absent, or refused by Landlock)\n")
print("\n".join(sorted(opens)))
print("\n# The run: " + "; ".join(out.split("\n")[1:]).strip("; "))
P
