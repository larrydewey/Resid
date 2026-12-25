#!/usr/bin/env python3
"""Random Resid programs for the ownership differential suite.

gen.py SEED > prog.resid

Each program defines a few record types (some with list fields, so they
carry a header), helper functions that rebuild, take from lists, keep and
pass records on, and a main that builds values, aliases them through
bindings, lists, records and sums, calls the helpers in random orders and
prints a checksum of everything still reachable. Compiled with ownership
off and on, the outputs must agree.
"""
import random
import sys

R = random.Random(int(sys.argv[1]) if len(sys.argv) > 1 else 0)

TYPES = {
    "Pa": [("x", "Int"), ("y", "Int")],
    "Pb": [("x", "Int"), ("xs", "List(Int)")],
    "Pc": [("a", "Pa"), ("n", "Int")],
    "Pd": [("ps", "List(Pa)"), ("k", "Int")],
    "Pe": [("ls", "List(List(Int))"), ("k", "Int")],
    "Pf": [("cs", "List(Pc)"), ("u", "Pc"), ("k", "Int")],
    "Px": [("arr", "List(Int, 4)"), ("nm", "Str(8)"), ("xs", "List(Int)"), ("n", "Int")],
}
REC = list(TYPES)


def fields(t):
    return TYPES[t]


def lit(t, depth=0):
    """A literal of type t from small constants and rt values."""
    if t == "Int":
        return R.choice(["0", "1", "2", "rt 3", "rt 5", "7"])
    if t == "List(Int)":
        return "[" + ", ".join(lit("Int") for _ in range(R.randint(1, 3))) + "]"
    if t == "List(Pa)":
        return "[" + ", ".join(lit("Pa", depth + 1) for _ in range(R.randint(1, 3))) + "]"
    if t == "List(Pc)":
        return "[" + ", ".join(lit("Pc", depth + 1) for _ in range(R.randint(1, 3))) + "]"
    if t == "List(List(Int))":
        return "[" + ", ".join(lit("List(Int)") for _ in range(R.randint(1, 3))) + "]"
    if t == "List(Int, 4)":
        return "[" + ", ".join(lit("Int") for _ in range(4)) + "]"
    if t == "Str(8)":
        return R.choice(['"a"', '"bc"', '"xyz"', '"hello"'])
    return t + " {" + ", ".join(f".{f} = {lit(ft, depth + 1)}" for f, ft in fields(t)) + "}"


def checksum(t, e):
    """An Int expression summarising every scalar reachable from e."""
    if t == "Int":
        return f"({e}) % 1000003"
    if t == "List(Int)":
        return f"lsum({e}, 0, 0)"
    if t == "List(Pa)":
        return f"lpa({e}, 0, 0)"
    if t == "List(Pc)":
        return f"lpc({e}, 0, 0)"
    if t == "List(List(Int))":
        return f"lll({e}, 0, 0)"
    if t == "List(Int, 4)":
        return f"lfx({e})"
    if t == "Ph":
        return f"ph_sum({e})"
    if t == "OptC":
        return f"opt_ck({e})"
    if t == "Str(8)":
        return f"str_len({e})"
    return " + ".join(f"({checksum(ft, e + '.' + f)}) % 1000003 * {i + 2}" for i, (f, ft) in enumerate(fields(t)))


HELPERS = """
Int lsum(List(Int) xs, Int i, Int acc) {
    if (i >= xs.len()) { return acc; }
    return lsum(xs, i + 1, (acc * 3 + xs[i] % 1000003) % 1000003);
}
Int lpa(List(Pa) xs, Int i, Int acc) {
    if (i >= xs.len()) { return acc; }
    return lpa(xs, i + 1, (acc * 5 + xs[i].x % 1000003 * 7 + xs[i].y % 1000003) % 1000003);
}
// Fixed-capacity values are stored inline in the record that holds them
// and read as pointers into it: rebuilding the record in place would
// change a value read out of it earlier.
Int lfx(List(Int, 4) a) { return (a[0] % 1000003 * 3 + a[1] % 1000003 * 5 + a[2] % 1000003 * 7 + a[3] % 1000003) % 1000003; }
Px px_set(Px p, Int v) { return Px {.arr = [v, p.arr[1], p.arr[2] + 1, v], .nm = "q", .xs = if (p.xs.len() > 0) { p.xs.with(0, v) } else { [v] }, .n = p.n + 1}; }
Px px_loop(Px p, Int k) {
    if (k <= 0) { return p; }
    return px_loop(px_set(p, p.arr[k % 4] % 97 + k), k - 1);
}
Int px_sum(Px p) { return (lfx(p.arr) * 3 + str_len(p.nm) * 5 + lsum(p.xs, 0, 0) + p.n % 1000003) % 1000003; }
Int px_both(Px p, List(Int, 4) a, Str(8) s) { return px_sum(px_set(p, 9)) + lfx(a) * 11 + str_len(s) * 13; }
Px px_new(Int i) { return Px {.arr = [i, i + 1, i + 2, i + 3], .nm = "abcd", .xs = [i, i], .n = i}; }
Int px_fresh_after(Int i) {
    Px r = px_new(i);
    Px r2 = px_set(r, 5);
    return px_sum(r2) + lfx(r.arr) * 7 + str_len(r.nm);
}
Int px_fresh_bound(Int i) {
    Px r = px_new(i);
    List(Int, 4) a = r.arr;
    Str(8) s = r.nm;
    Px r2 = px_loop(r, 3);
    return px_sum(r2) + lfx(a) * 7 + str_len(s);
}
Int px_fresh_arg(Int i) {
    Px r = px_new(i);
    return px_both(r, r.arr, r.nm);
}
List(List(Int, 2)) lf_set(List(List(Int, 2)) xs, List(Int, 2) v) { return xs.with(0, [v[0] + 5, v[1]]).with(1, v); }
Int lf_fresh(Int i) {
    List(List(Int, 2)) xs = [[i, i + 1], [i + 2, i]];
    List(Int, 2) a = xs[0];
    List(List(Int, 2)) ys = lf_set(lf_set(xs, xs[1]), a);
    return ys[0][0] * 3 + ys[1][1] * 5 + a[0] * 7 + xs[0][1];
}
Int lll(List(List(Int)) xs, Int i, Int acc) {
    if (i >= xs.len()) { return acc; }
    return lll(xs, i + 1, (acc * 3 + lsum(xs[i], 0, 0)) % 1000003);
}
// Lists written through the records and slots that hold them.
Pb pb_seti(Pb b, Int i, Int v) {
    if (b.xs.len() == 0) { return b; }
    return Pb {.x = b.x, .xs = b.xs.with(i % b.xs.len(), v)};
}
Int pb_alias(Pb b, Int i) {
    List(Int) c = b.xs;
    Pb b2 = pb_push(pb_seti(b, i, 42), i);
    return lsum(c, 0, 0) * 7 + lsum(b2.xs, 0, 0);
}
List(Int) set_add(List(Int) s, Int x) { return if (s.contains(x)) { s } else { s.concat([x]) }; }
Pe pe_add(Pe e, Int i, Int v) {
    if (e.ls.len() == 0) { return e; }
    Int j = i % e.ls.len();
    return Pe {.ls = e.ls.with(j, set_add(e.ls[j], v)), .k = e.k + 1};
}
Pe pe_loop(Pe e, Int n) {
    if (n <= 0) { return e; }
    return pe_loop(pe_add(e, n, n * 5), n - 1);
}
Pe pe_dup(Pe e) {
    if (e.ls.len() < 2) { return e; }
    return Pe {.ls = e.ls.with(0, e.ls[1]), .k = e.k};
}
Int pe_alias(Pe e, Int i) {
    List(List(Int)) keep = e.ls;
    Pe e2 = pe_add(pe_add(e, i, 9), i + 1, 8);
    return lll(keep, 0, 0) * 5 + lll(e2.ls, 0, 0);
}
Pe pe_fill(Int n, Int k) {
    List(Int) one = [k];
    return Pe {.ls = pe_fill_loop(n, one, ListBuf()), .k = k};
}
List(List(Int)) pe_fill_loop(Int n, List(Int) v, ListBuf(List(Int)) acc) {
    if (n <= 0) { return acc.finish(); }
    return pe_fill_loop(n - 1, v, acc.push(v));
}
Pe pe_big(Pe e, Int n) {
    if (e.ls.len() == 0) { return e; }
    return pe_loop(Pe {.ls = e.ls.with(0, lrange(0, 300, ListBuf())), .k = e.k}, n);
}
List(Int) lrange(Int i, Int n, ListBuf(Int) acc) {
    if (i >= n) { return acc.finish(); }
    return lrange(i + 1, n, acc.push(i));
}
Int lpc(List(Pc) xs, Int i, Int acc) {
    if (i >= xs.len()) { return acc; }
    return lpc(xs, i + 1, (acc * 5 + xs[i].a.x % 1000003 * 7 + xs[i].a.y % 1000003 * 3 + xs[i].n % 1000003) % 1000003);
}
Pa pa_bump(Pa p) { return Pa {.x = p.x + 1, .y = p.y}; }
// One field's value put into others as well, or fields changed about.
Pa pa_dup(Pa p) { return Pa {.x = p.y, .y = p.y}; }
Pa pa_turn(Pa p, Int n) {
    if (n <= 0) { return p; }
    if (n % 4 == 0) { return pa_turn(Pa {.x = p.x, .y = p.x}, n - 1); }
    if (n % 4 == 1) { return pa_turn(Pa {.x = p.y, .y = p.x}, n - 1); }
    if (n % 4 == 2) { return pa_turn(Pa {.x = p.y, .y = p.y}, n - 1); }
    return pa_turn(Pa {.x = p.x + n, .y = p.y + p.x % 1000}, n - 1);
}
// Records made in a frame, rebuilt there or by a callee, and handed out.
Pa pa_made(Int n) { Pa q = pa_swap(Pa {.x = n, .y = n + 1}, n); return pa_swap(q, n + 1); }
Pa pa_swap(Pa p, Int n) { if (n % 2 == 0) { return Pa {.x = p.y, .y = p.x}; } return Pa {.x = p.x + n, .y = p.y}; }
Pa pa_here(Int n) { Pa a = Pa {.x = n, .y = n + 1}; Pa b = Pa {.x = a.y + 1, .y = a.x}; return b; }
Pa pa_from(Pa p) { Pa a = Pa {.x = p.y, .y = p.x % 1000}; Pa b = pa_swap(a, a.y); return pa_swap(b, 1); }
Pb pb_len(Pb b, Int v) { Int n = b.xs.len(); return Pb {.x = n, .xs = b.xs.with(0, n + v)}; }
Pa pa_keep(Pa p) { return p; }
Pa pa_pick(Pa p, Pa q, Int c) { return if (c > 2) { p } else { q }; }
Pb pb_push(Pb b, Int v) { return Pb {.x = b.x + v, .xs = b.xs.concat([v])}; }
Pb pb_cut(Pb b, Int n) { return Pb {.x = b.x, .xs = b.xs[0..max(n, 1)]}; }
List(Int) l_chop(List(Int) xs, Int n) { return if (n <= 0 || xs.len() <= 1) { xs } else { l_chop(xs[..xs.len() - 1], n - 1) }; }
Pb pb_churn(Pb b, Int n) {
    if (n <= 0) { return b; }
    Pb c = pb_push(pb_set(pb_cut(b, b.xs.len() - 1), n), n * 3);
    return pb_churn(if (n % 3 == 0) { pb_push(c, n) } else { c }, n - 1);
}
Int pb_cutold(Pb b, Int n) {
    Pb c = pb_push(pb_cut(b, n), n);
    return (lsum(b.xs, 0, 0) * 31 + lsum(c.xs, 0, 0)) % 1000003;
}
Pb pb_cuttwice(Pb b, Int n) {
    Pb c = Pb {.x = b.xs.len(), .xs = b.xs[..max(n, 1)]};
    return Pb {.x = c.x + b.xs.len(), .xs = c.xs.concat(b.xs)};
}
Pb pb_set(Pb b, Int v) { return Pb {.x = b.x, .xs = b.xs.with(0, v)}; }
Pc pc_bump(Pc c) { return Pc {.a = pa_bump(c.a), .n = c.n + 1}; }
Pc pc_swap(Pc c, Pa a) { return Pc {.a = a, .n = c.n}; }
Pd pd_bump(Pd d, Int i) {
    if (i >= d.ps.len()) { return d; }
    Pa p = d.ps[i];
    return Pd {.ps = d.ps.with(i, pa_bump(p)), .k = d.k + p.x};
}
Pd pd_loop(Pd d, Int i, Int n) {
    if (i >= n) { return d; }
    return pd_loop(pd_bump(d, i % d.ps.len()), i + 1, n);
}
Pa pd_get(Pd d, Int i) { return d.ps[i % d.ps.len()]; }
Pd pd_put(Pd d, Int i, Pa p) { return Pd {.ps = d.ps.with(i % d.ps.len(), p), .k = d.k}; }
Int pa_sum(Pa p) { return p.x * 3 + p.y; }
Pa pa_twice(Pa p) { return pa_bump(pa_bump(p)); }
Pa pa_both(Pa p, Pa q) { return Pa {.x = p.x + q.x, .y = pa_bump(q).y}; }
Pa pa_chain(Pa p, Int n) {
    if (n <= 0) { return p; }
    return pa_chain(pa_bump(p), n - 1);
}
Pb pb_loop(Pb b, Int n) {
    if (n <= 0) { return b; }
    return pb_loop(pb_push(b, n), n - 1);
}
Pa opt_or(Option(Pa) o, Pa d) { return match o { Some(p) => p, None => d }; }
Pd pd_swap(Pd d) {
    if (d.ps.len() < 2) { return d; }
    Pa a = d.ps[0];
    return Pd {.ps = d.ps.with(0, d.ps[1]).with(1, a), .k = d.k};
}
Pc pc_mix(Pc c, Pa a) {
    Pa b = pa_both(c.a, a);
    return Pc {.a = b, .n = c.n + b.x};
}
Pc lc_get(List(Pc) cs, Int i) { return cs[i % cs.len()]; }
Pc lc_first_bump(List(Pc) cs) {
    if (cs.len() == 0) { return Pc {.a = Pa {.x = 0, .y = 0}, .n = 0}; }
    Pc q = pc_bump(cs[0]);
    return q;
}
List(Pc) lc_set(List(Pc) cs, Int i, Pc c) { return cs.with(i % cs.len(), c); }
Pa lc_in(List(Pc) cs, Int i) {
    Pc c = cs[i % cs.len()];
    return pa_bump(c.a);
}
Pc lc_deep(List(Pc) cs, Int i) {
    if (cs.len() == 0) { return Pc {.a = Pa {.x = 0, .y = 0}, .n = 0}; }
    Pc c = cs[i % cs.len()];
    Pa b = pa_bump(c.a);
    return Pc {.a = b, .n = c.n};
}
// Long loops that allocate every iteration: their regions grow, compact
// and are taken lazily, with the carried records rebuilt in place.
Pa pa_spin(Pa p, Int n) {
    if (n <= 0) { return p; }
    List(Int) junk = [n, n + 1, n + 2];
    return pa_spin(Pa {.x = p.x + junk[1] % 3, .y = p.y}, n - 1);
}
Pc pc_spin(Pc c, Int n) {
    if (n <= 0) { return c; }
    Pa b = pa_bump(c.a);
    List(Int) junk = [b.x, n];
    return pc_spin(Pc {.a = b, .n = c.n + junk[1] % 2}, n - 1);
}
Pb pb_spin(Pb b, Int n) {
    if (n <= 0) { return b; }
    return pb_spin(Pb {.x = b.x + 1, .xs = b.xs.with(0, n % 7)}, n - 1);
}
Pc pc_nest(Pc c, Int n) {
    if (n <= 0) { return c; }
    return pc_nest(pc_spin(c, 300), n - 1);
}
Pa pa_cond(Pa p, Pa q) { return if (p.x > q.x) { pa_bump(p) } else { Pa {.x = q.x, .y = p.y} }; }
// A record held twice inside one value (two slots, a slot and a field):
// rewriting it through one holder must not show through the other.
Pc pc_with(Pc c, Int v) { return Pc {.a = c.a, .n = v}; }
Pf pf_set(Pf f, Int i, Int v) {
    if (f.cs.len() == 0) { return f; }
    Int j = i % f.cs.len();
    Pc c = f.cs[j];
    return Pf {.cs = f.cs.with(j, pc_with(c, c.n + v)), .u = f.u, .k = f.k};
}
Pf pf_loop(Pf f, Int i, Int n) {
    if (n <= 0) { return f; }
    return pf_loop(pf_set(f, i, n), i + 1, n - 1);
}
Pf pf_setu(Pf f, Int v) { return Pf {.cs = f.cs, .u = pc_with(f.u, f.u.n + v), .k = f.k}; }
Pf pf_twice(Pc c, Int k) { return Pf {.cs = [c, c], .u = c, .k = k}; }
Pf pf_cat(Pc c, Pc d, Int k) {
    List(Pc) none = [];
    return Pf {.cs = none.concat([c]).concat([d]).concat([c]), .u = d, .k = k};
}
Pf pf_buf(Pc c, Int k) {
    ListBuf(Pc) b = ListBuf();
    return Pf {.cs = b.push(c).push(c).finish(), .u = c, .k = k};
}
// The same shapes built and consumed inside one call: the value is owned
// from the start, so the writes may run in place.
Int pf_sum(Pf f) { return lpc(f.cs, 0, 0) * 3 + f.u.n % 1000003 * 7 + f.u.a.x % 1000003 + f.k % 1000003; }
Pc pc_new(Int i) { return Pc {.a = Pa {.x = i, .y = i + 1}, .n = i * 2}; }
Int pf_fresh_twice(Int i) { return pf_sum(pf_loop(pf_twice(pc_new(i), i), i, 3)); }
Int pf_fresh_cat(Int i) { return pf_sum(pf_loop(pf_cat(pc_new(i), pc_new(i + 1), i), i, 4)); }
Int pf_fresh_buf(Int i) { return pf_sum(pf_setu(pf_loop(pf_buf(pc_new(i), i), i, 3), i)); }
Int pf_fresh_copy(Int i) {
    Pc a = pc_new(i);
    Pc b = pc_new(i + 5);
    List(Pc) cs = [a, b];
    return pf_sum(pf_loop(pf_copy(Pf {.cs = cs, .u = pc_new(0), .k = i}, i), i, 3));
}
// A record of the caller's value, stored into a fresh one and rewritten
// there: the caller's copy must not change.
Int pf_share(Pf f, Int i) {
    if (f.cs.len() == 0) { return 0; }
    Pc c = f.cs[0];
    List(Pc) cs = [c];
    return pf_sum(pf_loop(Pf {.cs = cs, .u = pc_new(i), .k = i}, i, 3));
}
// A callee that keeps the list it is handed and drops the new element:
// an element rebuilt in place before the call would show through.
Pf pf_keep(Pf f, Int j, Pc c) { return Pf {.cs = f.cs, .u = f.u, .k = f.k + c.n % 7}; }
Pf pf_keepcall(Pf f, Int i) {
    if (f.cs.len() == 0) { return f; }
    Int j = i % f.cs.len();
    Pc c = f.cs[j];
    Pf r = pf_keep(f, j, pc_with(c, c.n + 5));
    return r;
}
Pf pf_keeploop(Pf f, Int i, Int n) {
    if (n <= 0) { return f; }
    return pf_keeploop(pf_set(pf_keepcall(f, i), i + 1, n), i + 2, n - 1);
}
Int pf_fresh_keep(Int i) {
    Pc a = pc_new(i);
    Pc b = pc_new(i + 3);
    List(Pc) cs = [a, b];
    return pf_sum(pf_keeploop(Pf {.cs = cs, .u = pc_new(1), .k = i}, i, 4));
}
// Inside an if with no else, the old element is read after the call that
// rebuilds it: the rebuild must not run in place.
Int pc_sum(Pc c) { return c.n * 3 + c.a.x; }
Pf pf_ifread(Pf f, Int i) {
    if (f.cs.len() > 0) {
        Int j = i % f.cs.len();
        Pf g = Pf {.cs = f.cs.with(j, pc_new(i)), .u = f.u, .k = f.k};
        Pc c = g.cs[j];
        Pf h = pf_keep2(g, j, pc_with(c, c.n + 9));
        return Pf {.cs = h.cs, .u = h.u, .k = h.k + pc_sum(c)};
    }
    return f;
}
Pf pf_keep2(Pf f, Int j, Pc c) { return Pf {.cs = f.cs.with(j, c), .u = f.u, .k = f.k}; }
Int pf_fresh_ifread(Int i) {
    Pc a = pc_new(i);
    Pc b = pc_new(i + 2);
    List(Pc) cs = [a, b];
    return pf_sum(pf_ifread(pf_ifread(Pf {.cs = cs, .u = pc_new(1), .k = i}, i), i + 1));
}
// Later operands of the call that rewrites f: a scalar read of f and a
// helper that keeps nothing end before it; helpers that keep a part of f
// (its list, or an element in a new list) must still see the old value.
Int pf_cnt(Pf f, Int i) { return if (f.cs.len() == 0) { 0 } else { f.cs[i % f.cs.len()].n % 5 + f.cs.len() }; }
Pf pf_oploop(Pf f, Int i, Int n) {
    if (n <= 0 || f.cs.len() == 0) { return f; }
    return pf_oploop(pf_set(f, i, f.cs[(i + 1) % f.cs.len()].n % 11 + pf_cnt(f, i)), i + 1, n - 1);
}
List(Pc) pf_csof(Pf f) { return f.cs; }
List(Pc) pf_one(Pf f, Int i) { return if (f.cs.len() == 0) { [f.u] } else { [f.cs[i % f.cs.len()]] }; }
Int pf_after(Pf f, Int i, List(Pc) keep) {
    Pf g = pf_set(f, i, 13);
    return pf_sum(g) + (if (keep.len() == 0) { 0 } else { pc_sum(keep[i % keep.len()]) });
}
Int pf_fresh_op(Int i) {
    List(Pc) cs = [pc_new(i), pc_new(i + 4)];
    Pf f = pf_oploop(Pf {.cs = cs, .u = pc_new(2), .k = i}, i, 4);
    Pf g = Pf {.cs = [pc_new(i + 1), pc_new(i + 7)], .u = pc_new(3), .k = i};
    Pf h = Pf {.cs = [pc_new(i + 2), pc_new(i + 8)], .u = pc_new(4), .k = i};
    return pf_sum(f) + pf_after(g, i, pf_csof(g)) + pf_after(h, i, pf_one(h, i));
}
Pf pf_copy(Pf f, Int i) {
    if (f.cs.len() < 2) { return f; }
    return Pf {.cs = f.cs.with((i + 1) % f.cs.len(), f.cs[i % f.cs.len()]), .u = f.cs[i % f.cs.len()], .k = f.k};
}
// A record held by a value that is not a record (a sum, an Option, a map,
// a field or index of a call result), then rebuilt from its own fields.
type Ph = PHold(Pc, Int) | PNone;
Int pc_ck(Pc c) { return (c.a.x % 1000003 * 7 + c.a.y % 1000003 * 3 + c.n % 1000003) % 1000003; }
Int ph_sum(Ph o) { return match (o) { PHold(c, n) => (pc_ck(c) * 3 + n % 1000003) % 1000003, _ => 5 }; }
Int opt_ck(Option(Pc) o) { return match (o) { Some(c) => pc_ck(c), None => 7 }; }
Pc ph_get(Ph o, Pc d) { return match (o) { PHold(c, n) => c, _ => d }; }
Pc optc_or(Option(Pc) o, Pc d) { return match (o) { Some(c) => c, None => d }; }
Int ph_two(Ph a, Ph b) { return (ph_sum(a) * 5 + ph_sum(b)) % 1000003; }
Pf ph_mk(Pc c) { return Pf {.cs = [pc_new(1)], .u = c, .k = 0}; }
List(Pf) ph_mkl(Pf b) { return [b]; }
Int ph_fresh_list(Int i) {
    Pc r = pc_new(i);
    List(Ph) xs = [PHold(r, 1), PHold(Pc {.a = Pa {.x = r.a.x + 1, .y = r.a.y + 1}, .n = r.n + 1}, 2)];
    return (ph_sum(xs[0]) * 3 + ph_sum(xs[1])) % 1000003;
}
Int ph_fresh_copy(Int i) {
    Pc r = pc_new(i);
    Ph v = PHold(r, 1);
    Ph w = v;
    Pc s = Pc {.a = Pa {.x = r.a.x + 1, .y = r.a.y + 1}, .n = r.n + 1};
    return (ph_sum(w) * 3 + pc_ck(s)) % 1000003;
}
Int ph_fresh_arg(Int i) {
    Pc r = pc_new(i);
    Ph v = PHold(r, 1);
    return ph_two(v, PHold(Pc {.a = Pa {.x = r.a.x + 1, .y = r.a.y + 1}, .n = r.n + 1}, 2));
}
Int ph_fresh_opt(Int i) {
    Pc r = pc_new(i);
    List(Option(Pc)) xs = [Some(r), Some(Pc {.a = Pa {.x = r.a.x + 1, .y = r.a.y + 1}, .n = r.n + 1})];
    return (opt_ck(xs[0]) * 3 + opt_ck(xs[1])) % 1000003;
}
Map(Int, Ph) ph_mkmap(Int i) {
    Pc r = pc_new(i);
    return {1: PHold(r, 1), 2: PHold(Pc {.a = Pa {.x = r.a.x + 1, .y = r.a.y + 1}, .n = r.n + 1}, 2)};
}
Int ph_fresh_map(Int i) {
    Map(Int, Ph) m = ph_mkmap(i);
    Ph a = m.get(1) else { PNone };
    Ph b = m.get(2) else { PNone };
    return (ph_sum(a) * 3 + ph_sum(b)) % 1000003;
}
Int ph_fresh_field(Int i) {
    Pc r = pc_new(i);
    Pc q = ph_mk(r).u;
    Pc s = Pc {.a = Pa {.x = r.a.x + 1, .y = r.a.y + 1}, .n = r.n + 1};
    return (pc_ck(q) * 3 + pc_ck(s)) % 1000003;
}
Int ph_fresh_index(Int i) {
    Pf b = ph_mk(pc_new(i));
    Pf q = ph_mkl(b)[0];
    Pf t = Pf {.cs = b.cs, .u = Pc {.a = Pa {.x = b.u.a.x + 1, .y = b.u.a.y}, .n = b.u.n + 1}, .k = b.k + 1};
    return (pf_sum(q) % 1000003 * 3 + pf_sum(t) % 1000003) % 1000003;
}
"""

# Operations: (result type, template over earlier bindings of given types).
OPS = [
    ("Pa", ["Pa"], "pa_bump({0})"),
    ("Pa", ["Pa"], "pa_keep({0})"),
    ("Pa", ["Pa"], "pa_dup({0})"),
    ("Pa", ["Pa"], "Pa {{.x = {0}.y, .y = {0}.y}}"),
    ("Pa", ["Pa"], "pa_turn({0}, {i} + 3)"),
    ("Pa", ["Pa"], "pa_turn(Pa {{.x = {0}.y, .y = {i}}}, {i} + 3)"),
    ("Pa", [], "pa_made({i})"),
    ("Pa", [], "pa_here({i})"),
    ("Pa", ["Pa"], "pa_from({0})"),
    ("Pb", ["Pb"], "pb_len({0}, {i})"),
    ("Pa", ["Pa", "Pa"], "pa_pick({0}, {1}, {i})"),
    ("Pa", ["Pa"], "pa_twice({0})"),
    ("Pa", ["Pa", "Pa"], "pa_both({0}, {1})"),
    ("Pa", ["Pa"], "Pa {{.x = {0}.x + {i}, .y = {0}.y}}"),
    ("Pa", ["Pc"], "{0}.a"),
    ("Pa", ["Pd"], "pd_get({0}, {i})"),
    ("Pb", ["Pb"], "pb_push({0}, {i})"),
    ("Pb", ["Pb"], "pb_set({0}, {i})"),
    ("Pb", ["Pb"], "pb_cut({0}, {i})"),
    ("Pb", ["Pb"], "pb_churn({0}, {i} * 4)"),
    ("Pb", ["Pb"], "pb_cuttwice({0}, {i})"),
    ("Pb", ["Pb"], "Pb {{.x = {i}, .xs = l_chop({0}.xs, {i})}}"),
    ("Pb", ["Pb"], "Pb {{.x = {0}.x, .xs = {0}.xs[0..{i} + 1]}}"),
    ("Int", ["Pb"], "pb_cutold({0}, {i})"),
    ("Pb", ["Pb"], "Pb {{.x = {0}.x * 2, .xs = {0}.xs}}"),
    ("Pc", ["Pc"], "pc_bump({0})"),
    ("Pc", ["Pc", "Pa"], "pc_swap({0}, {1})"),
    ("Pc", ["Pa"], "Pc {{.a = {0}, .n = {i}}}"),
    ("Pd", ["Pd"], "pd_bump({0}, {i})"),
    ("Pd", ["Pd"], "pd_loop({0}, 0, {i} + 2)"),
    ("Pd", ["Pd", "Pa"], "pd_put({0}, {i}, {1})"),
    ("Pd", ["Pa", "Pa"], "Pd {{.ps = [{0}, {1}], .k = {i}}}"),
    ("Int", ["Pa"], "pa_sum({0})"),
    ("Pa", ["Pa"], "pa_chain({0}, {i})"),
    ("Pb", ["Pb"], "pb_loop({0}, {i})"),
    ("Pa", ["Opt", "Pa"], "opt_or({0}, {1})"),
    ("Pd", ["Pd"], "pd_swap({0})"),
    ("Pc", ["Pc", "Pa"], "pc_mix({0}, {1})"),
    ("Pa", ["Pa", "Pa"], "pa_cond({0}, {1})"),
    ("Pa", ["Pa", "Pa"], "if ({0}.x > {i}) {{ pa_bump({0}) }} else {{ {1} }}"),
    ("Pc", ["Pc"], "Pc {{.a = pa_bump({0}.a), .n = {0}.n + {i}}}"),
    ("Opt", ["Pa"], "Some({0})"),
    ("Pa", ["Pa"], "pa_spin({0}, 3000 + {i} * 1000)"),
    ("Pc", ["Pc"], "pc_spin({0}, 2000 + {i} * 500)"),
    ("Pb", ["Pb"], "pb_spin({0}, 1500 + {i} * 700)"),
    ("Pc", ["Pc"], "pc_nest({0}, 5 + {i})"),
    ("List(Pc)", ["Pc", "Pc"], "[{0}, {1}]"),
    ("Pc", ["List(Pc)"], "lc_get({0}, {i})"),
    ("Pc", ["List(Pc)"], "lc_first_bump({0})"),
    ("List(Pc)", ["List(Pc)", "Pc"], "lc_set({0}, {i}, {1})"),
    ("Pa", ["List(Pc)"], "lc_in({0}, {i})"),
    ("Pc", ["List(Pc)"], "lc_deep({0}, {i})"),
    ("Pc", ["List(Pc)"], "{0}[{i} % {0}.len()]"),
    ("Pb", ["Pb"], "pb_seti({0}, {i}, {i} + 3)"),
    ("Int", ["Pb"], "pb_alias({0}, {i})"),
    ("Pe", ["Pe"], "pe_add({0}, {i}, {i} * 2)"),
    ("Pe", ["Pe"], "pe_loop({0}, 4 + {i})"),
    ("Pe", ["Pe"], "pe_dup({0})"),
    ("Int", ["Pe"], "pe_alias({0}, {i})"),
    ("Pe", [], "pe_fill(3, {i})"),
    ("Pe", ["Pe"], "pe_big({0}, 5 + {i})"),
    ("List(Int)", ["Pe"], "{0}.ls[{i} % {0}.ls.len()]"),
    ("List(List(Int))", ["Pe"], "{0}.ls"),
    ("Pe", ["List(List(Int))"], "Pe {{.ls = {0}, .k = {i}}}"),
    ("Pa", ["List(Pc)"], "{0}[{i} % {0}.len()].a"),
    ("Int", [], "pf_fresh_twice(rt {i})"),
    ("Int", [], "pf_fresh_cat(rt {i})"),
    ("Int", [], "pf_fresh_buf(rt {i})"),
    ("Int", [], "pf_fresh_copy(rt {i})"),
    ("Int", ["Pf"], "pf_share({0}, rt {i})"),
    ("Int", [], "pf_fresh_keep(rt {i})"),
    ("Int", [], "pf_fresh_ifread(rt {i})"),
    ("Int", [], "pf_fresh_op(rt {i})"),
    ("Pf", ["Pf"], "pf_oploop({0}, {i}, 3)"),
    ("Int", ["Pf"], "pf_after({0}, {i}, pf_csof({0}))"),
    ("Int", ["Pf"], "pf_after({0}, {i}, pf_one({0}, {i}))"),
    ("Pf", ["Pf"], "pf_keepcall({0}, {i})"),
    ("Pf", ["Pc"], "pf_twice({0}, {i})"),
    ("Pf", ["Pc", "Pc"], "pf_cat({0}, {1}, {i})"),
    ("Pf", ["Pc"], "pf_buf({0}, {i})"),
    ("Pf", ["Pf"], "pf_copy({0}, {i})"),
    ("Pf", ["Pf"], "pf_loop({0}, {i}, 3)"),
    ("Pf", ["Pf"], "pf_set({0}, {i}, 9)"),
    ("Pf", ["Pf"], "pf_setu({0}, {i})"),
    ("Pf", ["List(Pc)", "Pc"], "Pf {{.cs = {0}, .u = {1}, .k = {i}}}"),
    ("Pc", ["Pf"], "{0}.u"),
    ("Px", ["Px"], "px_set({0}, {i})"),
    ("Px", ["Px"], "px_loop({0}, 3)"),
    ("Int", ["Px"], "px_both({0}, {0}.arr, {0}.nm)"),
    ("List(Int, 4)", ["Px"], "{0}.arr"),
    ("Px", ["List(Int, 4)", "Px"], "Px {{.arr = {0}, .nm = {1}.nm, .xs = {1}.xs, .n = {i}}}"),
    ("Int", [], "px_fresh_after(rt {i})"),
    ("Int", [], "px_fresh_bound(rt {i})"),
    ("Int", [], "px_fresh_arg(rt {i})"),
    ("Int", [], "lf_fresh(rt {i})"),
    ("List(Pc)", ["Pf"], "{0}.cs"),
    ("Int", [], "ph_fresh_list(rt {i})"),
    ("Int", [], "ph_fresh_copy(rt {i})"),
    ("Int", [], "ph_fresh_arg(rt {i})"),
    ("Int", [], "ph_fresh_opt(rt {i})"),
    ("Int", [], "ph_fresh_map(rt {i})"),
    ("Int", [], "ph_fresh_field(rt {i})"),
    ("Int", [], "ph_fresh_index(rt {i})"),
    ("Ph", ["Pc"], "PHold({0}, {i})"),
    ("Ph", ["Ph"], "{0}"),
    ("Pc", ["Ph", "Pc"], "ph_get({0}, {1})"),
    ("OptC", ["Pc"], "Some({0})"),
    ("Pc", ["OptC", "Pc"], "optc_or({0}, {1})"),
    ("Pc", ["Pc"], "Pc {{.a = Pa {{.x = {0}.a.x + {i}, .y = {0}.a.y + 1}}, .n = {0}.n + 1}}"),
    ("Int", ["Ph", "Pc"], "ph_two({0}, PHold(Pc {{.a = Pa {{.x = {1}.a.x + 1, .y = {1}.a.y}}, .n = {1}.n + 1}}, 2))"),
    ("Pc", ["Pc"], "ph_mk({0}).u"),
    ("Pf", ["Pf"], "ph_mkl({0})[0]"),
]


def main():
    out = ["type " + t + " = { " + " ".join(f"{ft} {f};" for f, ft in fs) + " };" for t, fs in TYPES.items()]
    out.append(HELPERS)
    out.append("Int unwrap(Option(Pa) o) { return match o { Some(p) => p.x * 11 + p.y, None => 0 }; }")
    out.append("Int main() {")
    binds = []  # (name, type)
    for t in REC + ["List(Pc)", "List(List(Int))"]:
        for _ in range(2):
            n = f"v{len(binds)}"
            out.append(f"    {t} {n} = {lit(t)};")
            binds.append((n, t))
    for step in range(R.randint(6, 18)):
        rt, args, tpl = R.choice(OPS)
        pools = [[b for b in binds if b[1] == a] for a in args]
        if any(not p for p in pools):
            continue
        picked = [R.choice(p)[0] for p in pools]
        e = tpl.format(*picked, i=R.randint(0, 4))
        n = f"v{len(binds)}"
        if rt == "Opt":
            out.append(f"    Option(Pa) {n} = {e};")
            binds.append((n, "Opt"))
        elif rt == "OptC":
            out.append(f"    Option(Pc) {n} = {e};")
            binds.append((n, "OptC"))
        elif rt == "Int":
            out.append(f"    Int w{step} = {e};")
            out.append(f"    println(f\"i{step} {{w{step}}}\");")
            continue
        else:
            out.append(f"    {rt} {n} = {e};")
            binds.append((n, rt))
        # Sometimes read an earlier value right away (keeps it live).
        if R.random() < 0.3:
            old, ot = R.choice(binds)
            if ot in TYPES or ot in ("List(Pc)", "List(List(Int))", "Ph", "OptC"):
                out.append(f"    println(f\"r{step} {{{checksum(ot, old)}}}\");")
    # Print everything, in a random order.
    order = binds[:]
    R.shuffle(order)
    for n, t in order:
        if t == "Opt":
            out.append(f"    println(f\"{n} {{unwrap({n})}}\");")
        else:
            out.append(f"    println(f\"{n} {{{checksum(t, n)}}}\");")
    out.append("    return 0;")
    out.append("}")
    print("\n".join(out))


main()
