#!/usr/bin/env python3
"""A random program that mixes spawn regions, records that share lists and
in-place updates, for tests/own/fuzz.sh -j (-J: without spawns).

Usage: genjobs.py SEED [--no-spawn] [--packed]

gen.py covers the ownership analysis inside ordinary functions; it never
emits a spawn, and a function holding one takes other paths (captures,
results that come back from a job, what the function may still update in
place). Every value is printed or summed, so a list written while another
name holds it changes the output. --no-spawn emits the same program with
each region's value computed in place. --packed makes every list one of
Int(32) (an even seed) or Float(32) (an odd one), four bytes an element.
"""
import random
import re
import sys

PRELUDE = '''type Box = {{ List(Int) xs; Int n; }};
type Pair = {{ Box l; List(Int) r; }};
List(Int) bump(List(Int) p, Int i, Int d) {{
    if (i >= p.len()) {{ return p; }}
    return bump(p.with(i, (p[i] * 3 + d + i) % 100003), i + 1, d);
}}
List(Int) slow(List(Int) p, Int k) {{
    if (k <= 0) {{ return p; }}
    return slow(bump(p, 0, k), k - 1);
}}
Int sum(List(Int) p, Int i, Int a) {{
    if (i >= p.len()) {{ return a; }}
    return sum(p, i + 1, (a * 7 + p[i]) % 1000003);
}}
Box bbox(Box b, Int d) {{ return Box {{.xs = bump(b.xs, 0, d), .n = b.n + d}}; }}
List(Int) chop(List(Int) p, Int k) {{ return if (k <= 0 || p.len() <= 3) {{ p }} else {{ chop(p[..p.len() - 1], k - 1) }}; }}
Box trim(Box b, Int k) {{ return Box {{.xs = b.xs[0..max(b.xs.len() - k, 3)], .n = b.n - k}}; }}
Pair swap(Pair p) {{ return Pair {{.l = Box {{.xs = p.r, .n = p.l.n + 1}}, .r = p.l.xs}}; }}
List(Int) pick(List(Int) a, List(Int) b, Int k) {{ return if (k % 2 == 0) {{ a }} else {{ b }}; }}
List(Int) mk(Int n, Int s) {{ List(Int) z = []; return bump(z.grow(n, s), 0, s); }}
{job}'''

JOB = '''List(Int) job(List(Int) p, Int d) {
    Result(List(Int), RegionError) r = spawn () { return slow(p, d); };
    List(Int) z = [];
    return r else { z };
}
Int peek(List(Int) p, Int d) {
    Result(Int, RegionError) r = spawn () { return sum(p, 0, d); };
    Result(Int, RegionError) s = spawn () { return sum(p, 0, 1) + p.len(); };
    Int h = p[0];
    return (h + (r else { 0 }) + (s else { 0 })) % 1000003;
}
Box look(Box b, List(Int) p) {
    List(Int) xs = b.xs;
    Result(List(Int), RegionError) r = spawn () { return bump(xs, 0, p[0]); };
    Result(Int, RegionError) s = spawn () { return sum(p, 0, 2); };
    List(Int) z = [];
    return Box {.xs = r else { z }, .n = b.n + (s else { 0 })};
}
List(Int) relay(List(Int) p, List(Int) q, Int k) {
    if (k <= 0) { return p; }
    Result(List(Int), RegionError) r = spawn () { return bump(p, 0, q[1]); };
    Int h = q[k % 2];
    List(Int) z = [];
    return relay(r else { z }, q, k - 1).with(0, h);
}
'''


class Gen:
    def __init__(self, seed):
        self.r = random.Random(seed)
        self.n = 0
        self.body = []
        self.lists = ['a', 'b']
        self.boxes = ['x']
        self.pairs = ['q']
        self.jobs = []
        self.terms = []

    def new(self, p):
        self.n += 1
        return f'{p}{self.n}'

    def emit(self, s, ind=1):
        self.body.append('    ' * ind + s)

    def lst(self):
        """An expression of type List(Int) that may update what it names."""
        r = self.r
        k, d, l, m = r.randint(0, 17), r.randint(1, 9), r.choice(self.lists), r.choice(self.lists)
        b, q = r.choice(self.boxes), r.choice(self.pairs)
        return [f'bump({l}, 0, {d})', f'{l}.with({r.randint(0, 2)}, {d})', l, f'{b}.xs',
                f'slow({b}.xs, {d % 3 + 1})', f'{q}.r', f'{q}.l.xs', f'bump({q}.r, 0, {d})',
                f'pick({l}, {m}, k)', f'{l}.concat([{d}])', f'bump({l}.with(1, {d}), 0, {d})',
                f'job({l}, {d % 3 + 1})',
                f'look({b}, {l}).xs', f'relay({l}, {m}, {d % 3 + 1})',
                f'{l}.with(0, peek({m}, {d}))',
                f'chop({l}, {d})', f'trim({b}, {d}).xs', f'chop({l}.concat([{d}]), 1).concat([{d}])'][k]

    def step(self):
        r = self.r
        k, d = r.randint(0, 17), r.randint(1, 9)
        if k <= 2:
            e, v = self.lst(), self.new('v')
            self.emit(f'List(Int) {v} = {e};')
            self.lists.append(v)
        elif k == 3:
            b, v = r.choice(self.boxes), self.new('v')
            self.emit(f'Box {v} = bbox({b}, {d});')
            self.boxes.append(v)
        elif k == 4:
            e, v = self.lst(), self.new('v')
            self.emit(f'Box {v} = Box {{.xs = {e}, .n = {d}}};')
            self.boxes.append(v)
        elif k == 5:
            v, b, e = self.new('v'), r.choice(self.boxes), self.lst()
            q = r.choice(self.pairs)
            self.emit(f'Pair {v} = ' + r.choice([f'Pair {{.l = {b}, .r = {e}}}', f'swap({q})']) + ';')
            self.pairs.append(v)
        elif k <= 9:
            e, v = self.lst(), self.new('j')
            self.emit(f'Result(List(Int), RegionError) {v} = spawn () {{ return {e}; }};')
            self.jobs.append((v, 'L'))
        elif k == 10:
            l, m, v = r.choice(self.lists), r.choice(self.lists), self.new('j')
            self.emit(f'Result(Int, RegionError) {v} = spawn () {{ return sum({l}, 0, {d}) + sum(slow({m}, 2), 0, 0); }};')
            self.jobs.append((v, 'I'))
        elif k == 11:
            b, v = r.choice(self.boxes), self.new('j')
            self.emit(f'Result(Box, RegionError) {v} = spawn () {{ return bbox({b}, {d}); }};')
            self.jobs.append((v, 'B'))
        elif k <= 13 and self.jobs:
            v, t = r.choice(self.jobs)
            w = self.new('v')
            if t == 'L':
                self.emit(f'List(Int) {w} = {v} else {{ {r.choice(self.lists + ["zz"])} }};')
                self.lists.append(w)
            elif t == 'B':
                self.emit(f'Box {w} = {v} else {{ {r.choice(self.boxes)} }};')
                self.boxes.append(w)
            else:
                self.emit(f'Int {w} = {v} else {{ 1 }};')
                self.terms.append(w)
        elif k == 14:
            e, f, w = self.lst(), self.lst(), self.new('v')
            self.emit(f'List(Int) {w} = if (k % {r.randint(2, 3)} == 0) {{ {e} }} else {{ {f} }};')
            self.lists.append(w)
        elif k == 16:
            b, l, v = r.choice(self.boxes), r.choice(self.lists), self.new('v')
            self.emit(f'Box {v} = look({b}, {l});')
            self.boxes.append(v)
        else:
            l, w = r.choice(self.lists), self.new('s')
            self.emit(f'Int {w} = ' + r.choice([f'sum({l}, 0, 0)', f'peek({l}, {d})']) + ';')
            self.terms.append(w)

    def program(self):
        r = self.r
        for _ in range(r.randint(4, 14)):
            self.step()
        t = ['0'] + self.terms
        t += [f'sum({v}, 0, 1)' for v in self.lists if r.random() < .5]
        t += [f'sum({v}.xs, 0, 2)' for v in self.boxes if r.random() < .5]
        t += [f'sum({v}.r, 0, 3) + sum({v}.l.xs, 0, 4)' for v in self.pairs if r.random() < .4]
        t += [f'(match ({v}) {{ Ok(u) => sum(u, 0, 5), Err(e) => 5 }})' for v, k in self.jobs if k == 'L' and r.random() < .4]
        self.emit('Int w = (' + ' + '.join(t) + ') % 1000003;')
        self.emit('println(f"{k} {w}");')
        args = ', '.join([r.choice(self.lists), r.choice(self.lists), r.choice(self.boxes), r.choice(self.pairs)])
        self.emit(f'return step({args}, k - 1, (t * 31 + w) % 1000003);')
        n = r.choice([3, 40, 300])
        return PRELUDE.format(job=JOB) + '\n'.join([
            'Int step(List(Int) a, List(Int) b, Box x, Pair q, Int k, Int t) {',
            '    if (k <= 0) { return t; }', '    List(Int) zz = [];', *self.body, '}',
            'Int main() {', f'    Box x = Box {{.xs = mk({n}, 4), .n = 0}};',
            f'    Pair q = Pair {{.l = Box {{.xs = mk({n}, 5), .n = 1}}, .r = mk({n}, 6)}};',
            f'    println(f"{{step(mk({n}, 2), mk({n}, 3), x, q, {r.randint(3, 9)}, 0)}}");', '    return 0;', '}', ''])


def close(s, i):
    """The index of the bracket that closes the one at s[i]."""
    d = 0
    for j in range(i, len(s)):
        d += (s[j] in '([{') - (s[j] in ')]}')
        if d == 0:
            return j
    raise ValueError(s[i:i + 40])


def packed(src, ty):
    """src with every List(Int) a List(ty): elements read through rd and
    written through wr."""
    out, i = '', 0
    while i < len(src):
        m = re.match(r'\.(with|grow)\(|\.concat\(\[', src[i:])
        r = re.match(r'(?<!\w)[a-z]\w*(\.\w+)*\[', src[i:]) if i == 0 or not re.match(r'[\w.]', src[i - 1]) else None
        if m:
            o = i + m.end() - 1
            e = close(src, o)
            args = src[o + 1:e]
            if m[1]:
                # The first argument (an index or a count), then the element.
                c = next(k for k in range(len(args)) if args[k] == ',' and args[:k].count('(') == args[:k].count(')'))
                out += src[i:o + 1] + packed(args[:c], '') + ', wr(' + packed(args[c + 2:], '') + ')' + src[e]
            else:
                out += src[i:o + 1] + 'wr(' + packed(args, '') + ')' + src[e]
            i = e + 1
        elif r:
            o = i + r.end() - 1
            e = close(src, o)
            cut = '..' in src[o + 1:e]  # a slice: a list, not an element
            out += ('' if cut else 'rd(') + src[i:o + 1] + packed(src[o + 1:e], '') + (']' if cut else '])')
            i = e + 1
        else:
            out += src[i]
            i += 1
    if not ty:
        return out
    conv = 'i32(x)' if ty == 'Int(32)' else 'f32((Float) x)'
    return f'{ty} wr(Int x) {{ return {conv}; }}\nInt rd({ty} x) {{ return i64(x); }}\n' + out.replace('List(Int)', f'List({ty})')


def main():
    src = Gen(int(sys.argv[1])).program()
    if '--packed' in sys.argv[2:]:
        src = packed(src, 'Float(32)' if int(sys.argv[1]) % 2 else 'Int(32)')
    if '--no-spawn' in sys.argv[2:]:
        out = []
        for line in src.replace('RegionError', 'Str').split('\n'):
            if '= spawn () { return ' in line:
                head, rest = line.split('= spawn () { return ', 1)
                line = head + '= Ok(' + rest[:rest.rindex(';', 0, rest.rindex('}'))] + ');'
            out.append(line)
        src = '\n'.join(out)
    print(src)


main()
