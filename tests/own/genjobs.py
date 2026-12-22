#!/usr/bin/env python3
"""A random program that mixes spawn regions, records that share lists and
in-place updates, for tests/own/fuzz.sh -j (-J: without spawns).

Usage: genjobs.py SEED [--no-spawn]

gen.py covers the ownership analysis inside ordinary functions; it never
emits a spawn, and a function holding one takes other paths (captures,
results that come back from a job, what the function may still update in
place). Every value is printed or summed, so a list written while another
name holds it changes the output. --no-spawn emits the same program with
each region's value computed in place.
"""
import random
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
Pair swap(Pair p) {{ return Pair {{.l = Box {{.xs = p.r, .n = p.l.n + 1}}, .r = p.l.xs}}; }}
List(Int) pick(List(Int) a, List(Int) b, Int k) {{ return if (k % 2 == 0) {{ a }} else {{ b }}; }}
List(Int) mk(Int n, Int s) {{ List(Int) z = []; return bump(z.grow(n, s), 0, s); }}
{job}'''

JOB = '''List(Int) job(List(Int) p, Int d) {
    Result(List(Int), RegionError) r = spawn () { return slow(p, d); };
    List(Int) z = [];
    return r else { z };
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
        k, d, l, m = r.randint(0, 11), r.randint(1, 9), r.choice(self.lists), r.choice(self.lists)
        b, q = r.choice(self.boxes), r.choice(self.pairs)
        return [f'bump({l}, 0, {d})', f'{l}.with({r.randint(0, 2)}, {d})', l, f'{b}.xs',
                f'slow({b}.xs, {d % 3 + 1})', f'{q}.r', f'{q}.l.xs', f'bump({q}.r, 0, {d})',
                f'pick({l}, {m}, k)', f'{l}.concat([{d}])', f'bump({l}.with(1, {d}), 0, {d})',
                f'job({l}, {d % 3 + 1})'][k]

    def step(self):
        r = self.r
        k, d = r.randint(0, 15), r.randint(1, 9)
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
        else:
            l, w = r.choice(self.lists), self.new('s')
            self.emit(f'Int {w} = sum({l}, 0, 0);')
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


def main():
    src = Gen(int(sys.argv[1])).program()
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
