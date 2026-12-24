#!/usr/bin/env python3
"""A random program over records of columns that share lists, for
tests/own/fuzz.sh -r: par_rows (lib/par.resid) on records and on single
columns, in loops, regions and functions, mixed with in-place updates and
with names that still hold what an update started from.

Usage: genpar.py SEED

Everything is printed, so a column written while another name holds it
changes the output.
"""
import random
import sys

ELEMS = {
    'Int': ('i', '(p[i] * 3 + d + i) % 100003', 's + i'),
    'Int(32)': ('w', '(Int(32))(((Int)p[i] * 3 + d + i) % 10007)', '(Int(32))(s + i)'),
    'UInt(8)': ('b', '(UInt(8))(((Int)p[i] + d + i) % 251)', '(UInt(8))((s + i) % 256)'),
    'UInt(32)': ('u', '(UInt(32))(((Int)p[i] * 5 + d + i) % 100019)', '(UInt(32))(s + i)'),
    'Float': ('f', 'p[i] * 0.5 + (Float)(d + i)', '(Float)(s + i)'),
    'Float(32)': ('g', 'p[i] + (Float(32))((d + i) % 11)', '(Float(32))(s + i)'),
    'Bool': ('t', 'p[i] != ((d + i) % 3 == 0)', '(s + i) % 2 == 0'),
}


def main():
    r = random.Random(int(sys.argv[1]))
    n = r.choice([0, 1, 2, 7, 8, 9, 31, 40, 63])
    ncol = r.randint(1, 5)
    types = [r.choice(list(ELEMS)) for _ in range(ncol)]
    # Columns of one type can change places and be one list.
    if ncol > 1 and r.random() < 0.7:
        types[1] = types[0]
    cols = [f'c{i}' for i in range(ncol)]
    out = ['import "par.resid";']
    ct = [f'List({t})' for t in types]
    out.append('type Rec = { ' + ' '.join(f'{t} {c};' for t, c in zip(ct, cols)) + ' };')
    out.append('type Wrap = { Rec r; Int n; };')
    out.append('type Air = { Int k; Rec held; };')
    for t in dict.fromkeys(types):
        s, upd, new = ELEMS[t]
        col = ct[types.index(t)]
        out.append(f'{col} up_{s}({col} p, Int i, Int d) {{ if (i >= p.len()) {{ return p; }} return up_{s}(p.with(i, {upd}), i + 1, d); }}')
        out.append(f'{col} mk_{s}(Int n, Int s, Int i, ListBuf({t}) acc) {{ if (i >= n) {{ return acc.finish(); }} return mk_{s}(n, s, i + 1, acc.push({new})); }}')
        out.append(f'{col} new_{s}(Int n, Int s) {{ ListBuf({t}) b = ListBuf(); return mk_{s}(n, s, 0, b); }}')
    tag = [ELEMS[t][0] for t in types]

    def lit(fs):
        return 'Rec { ' + ', '.join(f'.{c} = {e}' for c, e in zip(cols, fs)) + ' }'

    def src(i, v):
        """A column for place i out of record v: its own, or another of the type."""
        same = [c for c, t in zip(cols, types) if t == types[i]]
        return f'{v}.{r.choice(same) if r.random() < 0.3 else cols[i]}'

    def mixed(v, d, p=0.6):
        return lit([f'up_{tag[i]}({src(i, v)}, 0, {d})' if r.random() < p else src(i, v) for i in range(ncol)])

    out.append('Rec make(Int n, Int s) { return ' + lit([f'new_{g}(n, s + {i})' for i, g in enumerate(tag)]) + '; }')
    out.append('Str told(Rec v) { return f"' + ' '.join('{v.%s}' % c for c in cols) + '"; }')
    steps = r.randint(1, 3)
    for k in range(steps):
        extra = r.choice(['a.k', 'a.k + lo', f'a.held.{cols[0]}.len() + lo'])
        o = r.choice(['lo', f'p.{cols[0]}.len()', 'lo * 2 + a.k'])
        out.append(f'Piece(Rec, Int) step{k}(Air a, Int lo, Rec p) {{ return Piece {{ .rows = {mixed("p", extra)}, .out = {o} }}; }}')
    c = r.randrange(ncol)
    out.append(f'Piece({ct[c]}, Int) one(Air a, Int lo, {ct[c]} p) {{ return Piece {{ .rows = up_{tag[c]}(p, 0, a.k + lo), .out = lo }}; }}')
    out.append(f'Rec bump(Rec v, Int d) {{ return {mixed("v", "d")}; }}')
    out.append('Wrap wrap(Rec v, Int d) { return Wrap { .r = ' + mixed('v', 'd', 0.4) + ', .n = d }; }')
    st = lambda: f'step{r.randrange(steps)}'
    size = lambda: r.choice([1, 2, 3, 8, 16, 100])
    out.append(f'Rec loop(Rec v, Air a, Int k) {{ if (k <= 0) {{ return v; }} Swept(Rec, Int) s = par_rows(v, a, {size()}, {st()}); return loop({r.choice(["s.rows", "bump(s.rows, k)"])}, a, k - 1); }}')
    keep = r.choice(['v', 'old', 's.rows'])
    out.append(f'Wrap keep(Rec v, Rec old, Air a, Int k) {{ if (k <= 0) {{ return Wrap {{ .r = v, .n = str_len(told(old)) }}; }} Swept(Rec, Int) s = par_rows(v, a, {size()}, {st()}); return keep(s.rows, {keep}, a, k - 1); }}')
    out.append(f'Rec tried(Rec v, Air a) {{ Result(Swept(Rec, Int), RegionError) s = par_rows_try(v, a, {size()}, {st()}); return match s {{ Ok(x) => x.rows, Err(e) => v }}; }}')
    out.append(f'Rec job(Rec v, Air a) {{ Result(Rec, RegionError) j = spawn () {{ return par_rows(v, a, {size()}, {st()}).rows; }}; return j else {{ {r.choice(["v", "make(0, 0)"])} }}; }}')

    body, vs, m = [], ['v0', 'v1'], 1
    body.append('Int n = %d + args.count() * 0;' % n)
    body.append('Rec v0 = make(n, 1);')
    body.append('Rec v1 = make(n, 50);')
    body.append(f'Air a = Air {{ .k = 5, .held = {r.choice(["v0", "make(n, 9)"])} }};')
    for _ in range(r.randint(4, 10)):
        v = r.choice(vs[-3:])
        m += 1
        x = f'v{m}'
        op = r.randrange(11)
        if op <= 1:
            body.append(f'Swept(Rec, Int) s{m} = par_rows({v}, a, {size()}, {st()});')
            body.append(f'Rec {x} = s{m}.rows;')
            body.append(f'println(f"{{s{m}.outs}}");')
        elif op == 2:
            body.append(f'Rec {x} = loop({v}, a, {r.randint(1, 4)});')
        elif op == 3:
            body.append(f'Wrap w{m} = keep({v}, {r.choice(vs)}, a, {r.randint(1, 4)});')
            body.append(f'Rec {x} = w{m}.r;')
            body.append(f'println(f"{{w{m}.n}}");')
        elif op == 4:
            body.append(f'Rec {x} = bump({v}, {m});')
        elif op == 5:
            body.append(f'Rec {x} = wrap({v}, {m}).r;')
        elif op == 6:
            w = r.choice(vs)
            body.append(f'Rec {x} = {lit([src(i, r.choice([v, w])) for i in range(ncol)])};')
        elif op == 7:
            body.append(f'Rec {x} = tried({v}, a);')
        elif op == 8:
            body.append(f'Rec {x} = job({v}, a);')
        elif op == 9:
            body.append(f'{ct[c]} l{m} = par_rows({v}.{cols[c]}, a, {size()}, one).rows;')
            body.append(f'Rec {x} = {lit([f"l{m}" if i == c else f"{v}.{cols[i]}" for i in range(ncol)])};')
        else:
            body.append(f'Rec {x} = par_rows(par_rows({v}, a, {size()}, {st()}).rows, a, {size()}, {st()}).rows;')
        vs.append(x)
        if r.random() < 0.4:
            body.append(f'println(told({r.choice(vs)}));')
    for v in vs:
        if r.random() < 0.7:
            body.append(f'println(told({v}));')
    body.append(f'println(told({vs[-1]}));')
    if r.random() < 0.5:
        body.append('println(told(a.held));')
    out.append('@requires(args)\nInt main() {\n    ' + '\n    '.join(body) + '\n    return 0;\n}')
    print('\n'.join(out))


main()
