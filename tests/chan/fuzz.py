#!/usr/bin/env python3
"""Random messages through channels.

Each case is a random type, a function that makes the n-th value of it, a
region that sends values while it makes garbage and changes its own copies
after each send, and a receiver that changes and keeps some of what it
gets. The same is done without a channel, and the two texts must be equal.
A program holds PER cases; it is built plainly and without ownership, and
run plainly, with freed memory unmapped, and with little memory.

  fuzz.py COMPILER WORKDIR SEED CASES [JOBS]
"""
import os
import random
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

PER = 10
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


class Gen:
    def __init__(self, r, k):
        self.r, self.k, self.n, self.decls, self.made, self.maps = r, k, 0, [], {}, 0

    def ty(self, d):
        r = self.r
        base = ["Int", "Bool", "Float", "Str", "UInt(8)", "Int(32)", "Dec(6)"] + ([] if self.maps else ["Float(32)", "Int(256)"])
        if d == 0 or r.random() < 0.2:
            return r.choice(base)
        w = r.choice(["list", "list", "map", "imap", "set", "opt", "res", "rec", "rec", "sum", "gen"])
        s = lambda: self.ty(d - 1)
        if w == "list":
            return f"List({s()})"
        if w in ("map", "imap"):
            # A map whose values are or hold wide integers or 32-bit
            # floats has no move: it is refused (E0322).
            self.maps += 1
            v = s()
            self.maps -= 1
            return f"Map({'Str' if w == 'map' else 'Int'}, {v})"
        if w == "set":
            return r.choice(["Set(Str)", "Set(Int)"])
        if w == "opt":
            return f"Option({s()})"
        if w == "res":
            return f"Result({s()}, Str)"
        self.n += 1
        me = self.n
        n = f"{'Rec' if w != 'sum' else 'Alt'}{self.k}x{self.n}"
        if w == "gen":
            t = s()
            self.decls.append(f"type {n}(T) = {{ T one; List(T) more; Int tag; }};")
            self.made[f"{n}({t})"] = ("rec", n, [("one", t), ("more", f"List({t})"), ("tag", "Int")])
            return f"{n}({t})"
        if w == "rec":
            fs = [(f"f{i}", s()) for i in range(r.randint(1, 5))]
            self.decls.append(f"type {n} = {{ " + " ".join(f"{t} {f};" for f, t in fs) + " };")
            self.made[n] = ("rec", n, fs)
            return n
        vs = [(f"Va{self.k}x{me}x{i}", [s() for _ in range(r.randint(0, 2))]) for i in range(r.randint(2, 4))]
        self.decls.append(f"type {n} = " + " | ".join(v + (f"({', '.join(ts)})" if ts else "") for v, ts in vs) + ";")
        self.made[n] = ("sum", n, vs)
        return n


def funcs(g, t, done, out):
    """mk_<id>(n): the n-th value of type t. show_<id>(v): its whole text."""
    if t in done:
        return done[t]
    i = f"{g.k}x{len(done)}"
    done[t] = i
    sub = lambda u: funcs(g, u, done, out)
    mk, sh = None, None
    if t == "Int":
        mk, sh = "return n * 7919 - 1000000 * (n % 3);", 'return f"{v}";'
    elif t == "Bool":
        mk, sh = "return n % 3 == 0;", 'return f"{v}";'
    elif t == "Float":
        mk, sh = "return n * 0.5 + 0.25;", 'return f"{v}";'
    elif t == "Str":
        mk, sh = 'return if (n % 7 == 0) { "" } else { if (n % 5 == 0) { str_repeat(f"s{n}-", 40) } else { f"s{n}" } };', "return v;"
    elif t == "UInt(8)":
        mk, sh = "return (UInt(8))(abs(n) % 256);", 'return f"{v}";'
    elif t == "Int(32)":
        mk, sh = "return (Int(32))(n * 31);", 'return f"{v}";'
    elif t == "Float(32)":
        mk, sh = "return (Float(32))(n * 0.5);", 'return f"{v}";'
    elif t == "Int(256)":
        mk, sh = "Int(256) w = (Int(256))n; return w * 1000000007 * 1000000007 * 1000000007;", 'return f"{v}";'
    elif t == "Dec(6)":
        mk, sh = "return if (n % 2 == 0) { 1.25m } else { 123.5m };", 'return f"{v}";'
    elif t.startswith("List("):
        a = sub(t[5:-1])
        out.append(f"{t} mkl{i}(Int n, Int i, {t} acc) {{ if (i == 0) {{ return acc; }} return mkl{i}(n, i - 1, acc.concat([mk{a}(n + i)])); }}")
        out.append(f"Str shl{i}({t} v, Int i, StrBuf b) {{ if (i == v.len()) {{ return b.finish(); }} return shl{i}(v, i + 1, b.push(show{a}(v[i])).push(\",\")); }}")
        mk, sh = f"{t} none = []; return mkl{i}(n, n % 5 * (if (n % 11 == 0) {{ 20 }} else {{ 1 }}), none);", f"return shl{i}(v, 0, StrBuf());"
    elif t.startswith("Map("):
        kt, vt = t[4:-1].split(", ", 1)
        a = sub(vt)
        key = 'f"k{i}"' if kt == "Str" else "i * 3"
        out.append(f"{t} mkm{i}(Int n, Int i, {t} acc) {{ if (i == 0) {{ return acc; }} return mkm{i}(n, i - 1, acc.insert({key}, mk{a}(n + i))); }}")
        out.append(f"Str shm{i}({t} v, Int i, Int n, StrBuf b) {{ if (i > n) {{ return b.finish(); }} return shm{i}(v, i + 1, n, b.push(match (v.get({key})) {{ Some(x) => show{a}(x), None => \"-\" }}).push(\";\")); }}")
        mk, sh = f"{t} none = {{}}; return mkm{i}(n, n % 6 * (if (n % 11 == 0) {{ 9 }} else {{ 1 }}), none);", f'return f"{{v.len()}}:" + shm{i}(v, 1, 50, StrBuf());'
    elif t.startswith("Set("):
        key = 'f"k{n + i}"' if t == "Set(Str)" else "n + i * 3"
        ks = 'f"k{i}"' if t == "Set(Str)" else "i"
        out.append(f"{t} mks{i}(Int n, Int i, {t} acc) {{ if (i == 0) {{ return acc; }} return mks{i}(n, i - 1, acc.insert({key})); }}")
        out.append(f"Str shs{i}({t} v, Int i, StrBuf b) {{ if (i > 60) {{ return b.finish(); }} return shs{i}(v, i + 1, b.push(if (v.contains({ks})) {{ \"1\" }} else {{ \"0\" }})); }}")
        mk, sh = f"{t} none = {{}}; return mks{i}(n, n % 9, none);", f'return f"{{v.len()}}:" + shs{i}(v, 0, StrBuf());'
    elif t.startswith("Option("):
        a = sub(t[7:-1])
        mk, sh = f"if (n % 4 == 0) {{ return None; }} return Some(mk{a}(n));", f'return match (v) {{ Some(x) => "S" + show{a}(x), None => "N" }};'
    elif t.startswith("Result("):
        a = sub(t[7:-6])
        mk, sh = f'if (n % 4 == 0) {{ return Err(f"e{{n}}"); }} return Ok(mk{a}(n));', f'return match (v) {{ Ok(x) => "O" + show{a}(x), Err(e) => "E" + e }};'
    else:
        kind, n, parts = g.made[t]
        if kind == "rec":
            subs = [(f, sub(u)) for f, u in parts]
            mk = f"return {n} {{ " + ", ".join(f".{f} = mk{a}(n + {j})" for j, (f, a) in enumerate(subs)) + " };"
            sh = "return " + ' + "/" + '.join(f"show{a}(v.{f})" for f, a in subs) + ";"
        else:
            arms, mks = [], []
            for j, (v, ts) in enumerate(parts):
                ss = [sub(u) for u in ts]
                pat = v + (f"({', '.join(f'x{q}' for q in range(len(ts)))})" if ts else "")
                arms.append(f'{pat} => "{j}"' + "".join(f" + show{a}(x{q})" for q, a in enumerate(ss)))
                val = v + (f"({', '.join(f'mk{a}(n + {q})' for q, a in enumerate(ss))})" if ts else "")
                mks.append(f"if (n % {len(parts)} == {j}) {{ return {val}; }}" if j < len(parts) - 1 else f"return {val};")
            mk, sh = " ".join(mks), "return match (v) { " + ", ".join(arms) + " };"
    out.append(f"{t} mk{i}(Int n) {{ {mk} }}")
    out.append(f"Str show{i}({t} v) {{ {sh} }}")
    # chg: the value changed a little, in place where it is the last use.
    if t.startswith("List("):
        a = done[t[5:-1]]
        ch = f"if (v.len() == 0) {{ return v; }} return v.with(n % v.len(), mk{a}(n + 100));"
    elif t.startswith("Map(") :
        a = done[t[4:-1].split(", ", 1)[1]]
        ch = f"return v.insert({'f\"k1\"' if t.startswith('Map(Str') else '3'}, mk{a}(n + 100));"
    elif t in g.made and g.made[t][0] == "rec":
        n, parts = g.made[t][1], g.made[t][2]
        ch = f"return {n} {{ " + ", ".join(f".{f} = " + (f"chg{done[u]}(v.{f}, n + 1)" if j % 2 == 0 else f"v.{f}") for j, (f, u) in enumerate(parts)) + " };"
    else:
        ch = "return if (n % 2 == 0) { v } else { mk" + i + "(n + 1) };"
    out.append(f"{t} chg{i}({t} v, Int n) {{ {ch} }}")
    return i


def case(r, k):
    g = Gen(r, k)
    t = g.ty(r.randint(1, 3))
    out = []
    i = funcs(g, t, {}, out)
    room, count, keep = r.choice([1, 2, 7, 64]), r.randint(5, 60), r.randint(1, 5)
    src = "\n".join(g.decls + out) + f"""
Int hash{k}(Str s, Int i, Int h) {{ if (i == str_len(s)) {{ return h; }} return hash{k}(s, i + 1, (h * 31 + str_char_at(s, i)) % 1000000007); }}
@requires(channel)
Int src{k}(Tx({t}) t, Int i, Int n, Int h) {{
    if (i == n) {{ return h; }}
    {t} v = mk{i}(i);
    Bool ok = match (send_within(t, v, 60000)) {{ Sent => true, Full(_) => false, Gone(_) => false }};
    {t} w = chg{i}(chg{i}(v, i), i + 3);
    return if (ok) {{ src{k}(t, i + 1, n, hash{k}(show{i}(w), 0, h)) }} else {{ -1 }};
}}
Int own{k}(Int i, Int n, Int h) {{
    if (i == n) {{ return h; }}
    {t} w = chg{i}(chg{i}(mk{i}(i), i), i + 3);
    return own{k}(i + 1, n, hash{k}(show{i}(w), 0, h));
}}
// What is kept lives across the loop's compactions; the rest is changed.
Int take{k}({t} v, Int i) {{ return hash{k}(show{i}(v) + "|" + show{i}(chg{i}(v, i)), 0, i); }}
List({t}) kept{k}(List({t}) old, {t} v, Int i) {{ return if (old.len() < {keep}) {{ old.concat([v]) }} else {{ old.with(i % {keep}, v) }}; }}
Int ends{k}(List({t}) ks, Int i, Int h) {{ if (i == ks.len()) {{ return h; }} return ends{k}(ks, i + 1, hash{k}(show{i}(ks[i]), 0, h)); }}
@requires(channel)
Int got{k}(Rx({t}) r, Int i, List({t}) ks, Int h) {{
    return match (recv(r, 60000)) {{ Got(v) => got{k}(r, i + 1, kept{k}(ks, v, i), (h * 7 + take{k}(v, i)) % 1000000007), Empty => -1, Closed => ends{k}(ks, 0, h) * 100 + i }};
}}
Int direct{k}(Int i, Int n, List({t}) ks, Int h) {{
    if (i == n) {{ return ends{k}(ks, 0, h) * 100 + i; }}
    {t} v = mk{i}(i);
    return direct{k}(i + 1, n, kept{k}(ks, v, i), (h * 7 + take{k}(v, i)) % 1000000007);
}}
@requires(channel)
Bool case{k}() {{
    Ends({t}) e = chan({room});
    Tx({t}) t = e.tx;
    Rx({t}) r = e.rx;
    List({t}) none = [];
    Result(Int, RegionError) j = spawn (channel) {{ return src{k}(t, 0, {count}, 0); }};
    Int a = got{k}(r, 0, none, 0);
    Int b = match (j) {{ Ok(v) => v, Err(_) => -2 }};
    return a == direct{k}(0, {count}, none, 0) && b == own{k}(0, {count}, 0);
}}
"""
    return src, t


def program(seed, first, n):
    r = random.Random(seed)
    parts = [case(r, first + i) for i in range(n)]
    src = f'import "{ROOT}/lib/chan.resid";\n' + "\n".join(p[0] for p in parts)
    src += "\n@requires(channel)\nInt main() {\n" + "".join(f'    println(f"{first + i} {{case{first + i}()}}");\n' for i in range(n)) + "    return 0;\n}\n"
    return src, [p[1] for p in parts]


def one(args):
    comp, work, seed, n = args
    src, tys = program(seed, 0, n)
    f = f"{work}/f{seed}"
    open(f + ".resid", "w").write(src)
    want = "".join(f"{i} true\n" for i in range(n))
    bad = []
    for tag, flags in (("", []), (".plain", ["--no-ownership", "--no-reuse"])):
        c = subprocess.run([comp, f + ".resid", "-o", f + tag] + flags, capture_output=True, text=True)
        if c.returncode != 0 or not os.path.exists(f + tag):
            return [f"seed {seed}{tag}: does not build: " + "".join((c.stdout + c.stderr).partition("error")[1:])[:400]]
        for name, env in (("plain", {}), ("unmapped", {"RESID_UNMAP_FREED": "1"}), ("48 MB", {"RESID_MEM_LIMIT": "48"})):
            try:
                p = subprocess.run([f + tag], capture_output=True, text=True, env={**os.environ, **env}, timeout=100)
                if p.returncode != 0 or p.stdout != want:
                    wrong = [f"{i}: {tys[i]}" for i in range(n) if f"{i} true" not in p.stdout.split("\n")]
                    bad.append(f"seed {seed}{tag} {name}: rc {p.returncode} {p.stderr[-200:]} {wrong[:3]}")
            except subprocess.TimeoutExpired:
                bad.append(f"seed {seed}{tag} {name}: hangs")
    if not bad:
        for x in os.listdir(work):
            if x.startswith(f"f{seed}."[:-1]) and (x == f"f{seed}" or x.startswith(f"f{seed}.")):
                os.unlink(f"{work}/{x}")
    return bad


def main():
    comp, work, seed, cases = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
    jobs = int(sys.argv[5]) if len(sys.argv) > 5 else 4
    os.makedirs(work, exist_ok=True)
    todo = [(comp, work, seed + i, min(PER, cases - i * PER)) for i in range((cases + PER - 1) // PER)]
    bad = []
    with ThreadPoolExecutor(jobs) as ex:
        for b in ex.map(one, todo):
            bad += b
            for line in b[:2]:
                print(line, flush=True)
    print(f"channel messages: {cases} cases, {len(bad)} failures")
    sys.exit(1 if bad else 0)


main()
