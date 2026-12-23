#!/usr/bin/env python3
"""runtime/rt/shm.resid reaches shared memory only through its Access part.

Another process can write that memory at any moment, so a plain load, store
or copy of it is undefined (PLAN-gpu-host.md §4). at() makes such an address:
it may be named only as an argument of an operation made for the purpose, and
no other file of the program's runtime may map memory shared or read the table.
"""
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent / "runtime" / "rt"
if len(sys.argv) > 1:
    root = pathlib.Path(sys.argv[1])
OK = re.compile(r"resid_raw_(copy_shared|loada64|storer64|xchg|syscall)\($|resid_raw_copy_shared\(dst, $|resid_raw_syscall\(202, $")
bad = []


def code(path):
    return [(n, line.split("//")[0]) for n, line in enumerate(path.read_text().splitlines(), 1)]


for n, line in code(root / "shm.resid"):
    if line.startswith("Int at("):
        continue
    for m in re.finditer(r"(?<![\w.])at\(", line):
        if not OK.search(line[: m.start()]):
            bad.append(f"shm.resid:{n}: at() outside an access operation")
    # The address word itself: tested for 0, unmapped, or stored by shm_make.
    rest = re.sub(r"ld64\((e|shm_slot\(i\)) \+ 24\) [!=]= 0|syscall\(11, ld64\(e \+ 24\)", "", line)
    if re.search(r"ld64\([^()]*(\([^()]*\))? \+ 24\)", rest):
        bad.append(f"shm.resid:{n}: the mapping's address read outside at()")
for path in sorted(root.glob("*.resid")):
    # device.resid maps a device's registers in the device host, a process of
    # its own, and reads them with the volatile operations.
    if path.name in ("shm.resid", "device.resid"):
        continue
    for n, line in code(path):
        if "rt_disp_shm\"" in line or re.search(r"syscall\(9, [^,]+, [^,]+, [^,]+, 1,", line):
            bad.append(f"{path.name}:{n}: a shared mapping outside shm.resid")
print("\n".join(bad) if bad else "shared memory: ok")
sys.exit(1 if bad else 0)
