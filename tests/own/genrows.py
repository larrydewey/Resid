#!/usr/bin/env python3
"""A random program of loops over the rows of records of columns, for
tests/own/fuzz.sh -l: the loops the compiler copies without checks (Lists
in a record, compiler/lower.resid). Columns of every element type, read
before and after they are written, in their own row and beside it, shorter
than the loop, passed on, swapped, shared between fields and records,
under branches and early returns, with scalars and a text beside them;
the same loops over columns as parameters. A loop that fails does so in a
spawn, and its message (the row it failed at) is part of the output.

Usage: genrows.py SEED"""
import random
import sys

TYPES = {
    "Int": ("(({e}) % 1009)", "{x}", "(i * 7 + s) % 101"),
    "Int(32)": ("(Int(32))(({e}) % 1009)", "((Int){x})", "(Int(32))((i * 5 + s) % 101)"),
    "UInt(32)": ("(UInt(32))((({e}) % 1009 + 1009) % 1009)", "((Int){x})", "(UInt(32))((i * 3 + s) % 101)"),
    "UInt(8)": ("(UInt(8))((({e}) % 251 + 251) % 251)", "((Int){x})", "(UInt(8))((i * 11 + s) % 251)"),
    "Float(32)": ("(Float(32))(({e}) % 1009)", "((Int){x})", "(Float(32))((i * 13 + s) % 101)"),
    "Float": ("(Float)(({e}) % 1009)", "((Int){x})", "(Float)((i * 17 + s) % 101)"),
    "Bool": ("(({e}) % 2 == 0)", "(if ({x}) {{ 1 }} else {{ 0 }})", "(i + s) % 3 == 0"),
}


def main():
    r = random.Random(int(sys.argv[1]))
    n = r.randint(2, 6)
    pool = r.sample(sorted(TYPES), r.randint(1, 3))
    cols = [r.choice(pool) for _ in range(n)]
    scalar = r.random() < 0.5
    text = r.random() < 0.3
    fields = [(f"c{i}", f"List({t})") for i, t in enumerate(cols)]
    if scalar:
        fields.insert(r.randrange(len(fields) + 1), ("steps", "Int"))
    if text:
        fields.insert(r.randrange(len(fields) + 1), ("name", "Str"))
    out = ["type Rows = { " + " ".join(f"{t} {f};" for f, t in fields) + " };"]
    tag = {t: "abcdefg"[i] for i, t in enumerate(sorted(TYPES))}
    for t in sorted(set(cols)):
        g = tag[t]
        out.append(f"List({t}) mk_{g}(Int n, Int s, Int i, ListBuf({t}) acc) {{ if (i >= n) {{ return acc.finish(); }} return mk_{g}(n, s, i + 1, acc.push({TYPES[t][2]})); }}")
        out.append(f"List({t}) new_{g}(Int n, Int s) {{ ListBuf({t}) b = ListBuf(); return mk_{g}(n, s, 0, b); }}")
        out.append(f"Int sum_{g}(List({t}) a, Int i, Int s) {{ if (i >= a.len()) {{ return s; }} return sum_{g}(a, i + 1, (s * 31 + {TYPES[t][1].format(x='a[i]')}) % 1000003); }}")

    def lit(over):
        return "Rows { " + ", ".join(f".{f} = {over[f]}" for f, _ in fields) + " }"

    def val(v, c, at):
        """Column c of v at a row, as an Int."""
        base = f"{v}c{c}" if v == "" else f"{v}.c{c}"
        return TYPES[cols[c]][1].format(x=f"{base}[{at}]")

    def expr(v, other, depth=0):
        k = r.random()
        if k < 0.6 or depth > 1:
            c = r.randrange(n)
            src = other if other and r.random() < 0.35 else v
            at = "i"
            if r.random() < 0.12:
                at = "if (i > 0) { i - 1 } else { i }"
            return val(src, c, at)
        if k < 0.7:
            return "i"
        if k < 0.8:
            return str(r.randint(0, 40))
        return f"({expr(v, other, depth + 1)} {r.choice(['+', '-', '*'])} {expr(v, other, depth + 1)})"

    def rebuild(v, other, names, ind):
        """Lines and the literal of one step's record."""
        over = {f: f"{v}.{f}" for f, _ in fields}
        lines = []
        for c in range(n):
            k = r.random()
            if k < 0.55:
                e = expr(v, other)
                if r.random() < 0.6:
                    names[0] += 1
                    nm = f"e{names[0]}"
                    lines.append(f"{ind}{cols[c]} {nm} = {TYPES[cols[c]][0].format(e=e)};")
                    e2 = nm
                else:
                    e2 = TYPES[cols[c]][0].format(e=e)
                same = [d for d in range(n) if cols[d] == cols[c]]
                src = r.choice(same) if r.random() < 0.1 else c
                over[f"c{c}"] = f"{v}.c{src}.with(i, {e2})"
            elif k < 0.6:
                same = [d for d in range(n) if cols[d] == cols[c]]
                over[f"c{c}"] = f"{v}.c{r.choice(same)}"
        if scalar and r.random() < 0.5:
            over["steps"] = f"({v}.steps + {expr(v, other)}) % 100003"
        if text and r.random() < 0.1:
            over["name"] = f'f"{{{v}.name.len() % 7}}x"'
        return lines, lit(over)

    loops = []
    for k in range(r.randint(2, 4)):
        other = "q" if r.random() < 0.35 else ""
        sig = "Rows v, " + ("Rows q, " if other else "") + "Int i"
        rest = ("q, " if other else "")
        names = [0]
        b = [f"Rows loop{k}({sig}) {{"]
        bound = f"v.c{r.randrange(n)}.len()"
        ex = "v"
        if r.random() < 0.25:
            over = {f: f"v.{f}" for f, _ in fields}
            for c in range(n):
                over[f"c{c}"] = f"v.c{r.choice([d for d in range(n) if cols[d] == cols[c]])}"
            ex = lit(over)
        b.append(f"    if (i >= {bound}) {{ return {ex}; }}")
        if r.random() < 0.2:
            b.append(f"    if ({expr('v', other)} > {r.randint(60, 1000)}) {{ return v; }}")
        if r.random() < 0.35:
            ls, l = rebuild("v", other, names, "        ")
            b += [f"    if ({expr('v', other)} % {r.randint(2, 5)} == 0) {{"] + ls + [f"        return loop{k}({l}, {rest}i + 1);", "    }"]
        ls, l = rebuild("v", other, names, "    ")
        b += ls + [f"    return loop{k}({l}, {rest}i + {r.choice([1, 1, 1, 2])});", "}"]
        out += b
        loops.append((k, other))
    # Rows taken off the end: some columns or all, one at a time, and new
    # ones added where the old ones were.
    def cut(v, m, all_of=True):
        return {f: (f"{v}.{f}[{r.choice(['0', ''])}..{m}]" if f[0] == "c" and (all_of or r.random() < 0.7) else f"{v}.{f}") for f, _ in fields}
    out.append(f"Rows cut(Rows v, Int m) {{ return {lit(cut('v', 'm', r.random() < 0.6))}; }}")
    out.append(f"Rows eat(Rows v, Int k) {{ if (k <= 0) {{ return v; }} return eat({lit(cut('v', 'v.c0.len() - 1'))}, k - 1); }}")
    more = {f: f"v.{f}" for f, _ in fields}
    for c in range(n):
        more[f"c{c}"] = f"v.c{c}.concat([{TYPES[cols[c]][0].format(e=f'k * {c + 3}')}])"
    out.append(f"Rows churn(Rows v, Int k) {{ if (k <= 0) {{ return v; }} Rows w = cut(v, v.c0.len() - k % 3); return churn(added(w, k), k - 1); }}")
    out.append(f"Rows added(Rows v, Int k) {{ return {lit(more)}; }}")
    # The same over columns as parameters, returned in a record.
    ps = ", ".join(f"List({t}) c{i}" for i, t in enumerate(cols))
    args = []
    lines = []
    for c in range(n):
        if r.random() < 0.6:
            e = expr("", None)
            lines.append(f"    {cols[c]} e{c} = {TYPES[cols[c]][0].format(e=e)};")
            args.append(f"c{c}.with(i, e{c})")
        else:
            args.append(f"c{c}")
    over = {f"c{c}": f"c{c}" for c in range(n)}
    over["steps"] = "i"
    over["name"] = '"flat"'
    out += [f"Rows flat({ps}, Int i) {{", f"    if (i >= c{r.randrange(n)}.len()) {{ return {lit(over)}; }}"] + lines + [f"    return flat({', '.join(args)}, i + 1);", "}"]
    out.append("Str told(Rows v) { return f\"" + " ".join((f"{{v.c{f[1:]}.len()}}:{{sum_{tag[cols[int(f[1:])]]}(v.{f}, 0, 7)}}" if f[0] == "c" else f"{{v.{f}}}") for f, _ in fields) + "\"; }")
    size = r.choice([0, 1, 3, 9, 40, 300, 1500])
    short = r.random() < 0.3

    def make(s):
        over = {}
        for c in range(n):
            m = f"n - {r.randint(1, 3)}" if short and r.random() < 0.3 else "n"
            over[f"c{c}"] = f"new_{tag[cols[c]]}({m}, {s + c})"
        over["steps"] = str(s)
        over["name"] = '"t"'
        return lit(over)

    body = []
    n_v = 0
    for _ in range(r.randint(1, 3)):
        body.append(f"    Rows v{n_v} = {make(n_v * 10 + 1)};")
        n_v += 1
    shown = 0
    for _ in range(r.randint(3, 8)):
        k = r.random()
        a, q = r.randrange(n_v), r.randrange(n_v)
        if k < 0.15:
            over = {}
            for c in range(n):
                w = r.randrange(n_v)
                d = r.choice([d for d in range(n) if cols[d] == cols[c]])
                over[f"c{c}"] = f"v{w}.c{d}"
            over["steps"] = "3"
            over["name"] = f"v{a}.name"
            body.append(f"    Rows v{n_v} = {lit(over)};")
        elif k < 0.3:
            body.append(f"    Rows v{n_v} = flat({', '.join(f'v{a}.c{c}' for c in range(n))}, 0);")
        elif k < 0.5:
            m = r.choice(["0", "1", "5", "n - 1", "n / 2", "n + 4"])
            body.append(f"    Rows v{n_v} = " + r.choice([f"cut(v{a}, {m})", f"added(cut(v{a}, {m}), 3)", f"eat(v{a}, {r.randint(1, 9)})", f"churn(v{a}, {r.randint(1, 30)})"]) + ";")
        else:
            j, other = r.choice(loops)
            inner = f"loop{j}(v{a}, {f'v{q}, ' if other else ''}{r.choice([0, 0, 0, 1])})"
            if r.random() < 0.3:
                j2, o2 = r.choice(loops)
                inner = f"loop{j2}({inner}, {f'v{q}, ' if o2 else ''}0)"
            body.append(f"    Rows v{n_v} = {inner};")
        n_v += 1
        if r.random() < 0.4:
            body.append(f"    println(told(v{r.randrange(n_v)}));")
            shown += 1
    for k in range(n_v):
        if r.random() < 0.8:
            body.append(f"    println(told(v{k}));")
    out += ["Int work(Int n) {"] + body + ["    return n;", "}"]
    out += ["@requires(args)", "Int main() {", f"    Int n = {size} + args.count() * 0;",
            "    Result(Int, RegionError) j = spawn () { return work(n); };",
            '    println(match j { Ok(k) => f"done {k}", Err(e) => e.message });', "    return 0;", "}"]
    print("\n".join(out))


main()
