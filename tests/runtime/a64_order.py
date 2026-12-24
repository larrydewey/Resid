#!/usr/bin/env python3
"""The words threads hand to each other are ordered in the ARM runtime.

A plain store that frees a lock, or a plain load that sees a job done, works
on x86-64 whatever the code says; on AArch64 the data may arrive after it.
No test on x86-64 can show that, so this reads the committed AArch64 runtime:
each function below must hold the atomic it needs, itself or inlined.
"""
import re
import sys

# An unlock may be fx_unlock's: then fx_unlock holds the release.
RELEASE = ["shm_unlock", "fdq_unlock", "orphan_unlock", "ch_unlock", "tr_unlock", "in_unlock", "fx_unlock", "rt_chan_send"]
ACQUIRE = ["futex_wait0", "futex_wait_zero", "sp_join_wait", "pool_park", "tm_raw_wait", "rt_chan_recv"]

text = open(sys.argv[1]).read()
bodies = {}
for m in re.finditer(r'^define [^\n]*@"?([\w.]+)"?\([^\n]*\{\n(.*?)^\}', text, re.S | re.M):
    bodies[m.group(1)] = m.group(2)


def calls(name):
    """The body of name and of the ld/st helpers (and fx_unlock) it calls."""
    b = bodies[name]
    return b + "".join(calls(c) for c in re.findall(r"@((?:\w*[._])?(?:la32|la64|sr64|fx_unlock)[\w.]*)\(", b) if c in bodies and c != name)


bad = []
for names, want in ((RELEASE, "release, align"), (ACQUIRE, "acquire, align")):
    for n in names:
        full = [k for k in bodies if k == n or k.endswith("." + n) or k.endswith("__" + n)]
        if not full:
            bad.append(f"{n}: not in the runtime")
        elif want not in calls(full[0]):
            bad.append(f"{n}: no atomic {want.split(',')[0]}")
print("; ".join(bad) if bad else "ordered")
sys.exit(1 if bad else 0)
