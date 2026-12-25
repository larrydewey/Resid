---
title: Records, sums and constraints
description: Defining your own types; product and sum types, generics in sums, constraint types.
---

## Records

A record (product type) has named, typed fields. Two spellings declare the
same type:

```resid
type Point = { Int x; Int y; };
type Size = { w: Int, h: Int };

Int main() {
    Point p = Point {.x = 3, .y = 4};
    Size s = Size { w = 10, h = 20 };
    println(f"{p} {s.w * s.h}");
    Point { x, y } = p;          // destructuring
    println(f"{x + y}");
    return 0;
}
```

```text title="Output"
Point { x: 3, y: 4 } 200
7
```

Records are values: to "change" a field, build a new record. `==` is
defined on numbers, `Bool` and `Str`; give a record an `Eq` instance to
compare it with `==` (see [your own behaviors](/Resid/behaviors/defining/)),
or compare its fields.

## Sums

A sum type is one of several variants, each with an optional payload:

```resid
type Json = Num(Int) | Text(Str) | Flag(Bool) | Null;

Str kind(Json j) {
    return match j {
        Num(n) => f"number {n}",
        Text(s) => f"text {s}",
        Flag(b) => f"flag {b}",
        Null => "null",
    };
}

Int main() {
    println(kind(Num(3)));
    println(kind(Text("hi")));
    println(f"{Flag(true)} {Null}");
    return 0;
}
```

```text title="Output"
number 3
text hi
Flag(true) Null
```

Sum types may take type parameters; `Option` and `Result` are built this
way:

```resid
type Box(T) = Full(T) | Nothing;

Int unbox(Box(Int) b) {
    return match b {
        Full(x) => x,
        Nothing => 0,
    };
}

Int main() {
    println(f"{unbox(Full(3))} {unbox(Nothing)}");
    return 0;
}
```

```text title="Output"
3 0
```

## Constraint types

A constraint type is a base type plus a predicate over `value`:

```resid
type Percent = Float[value >= 0.0 && value <= 1.0];
type Even = Int where value % 2 == 0;

@requires(args)
Int main() {
    Percent p = 0.42;            // checked while compiling
    Even e = args.count() * 2;   // checked when bound, at run time
    println(f"{p:percent} {e}");
    return 0;
}
```

```text title="Output"
42% 2
```

A known value that breaks the constraint is a compile-time error (`E0301`);
a runtime value that breaks it aborts there with a message naming the
constraint. A plain value is accepted, and checked, wherever a constrained one
is wanted, so a function that takes a `Tier` never sees a bad one:

```resid
type Tier = Int where value >= 1 && value <= 3;
type Ore = { Str name; Tier tier; };

Int swings(Tier t) { return t * 4; }          // a Tier is an Int
Tier harder(Tier t) { return if (t < 3) { t + 1 } else { 3 }; }  // checked

@requires(args)
Int main() {
    Int n = args.count();
    Ore tin = Ore {.name = "tin", .tier = n}; // checked
    println(f"{tin.name}: {swings(n)} swings, then {swings(harder(tin.tier))}");
    return 0;
}
```

```text title="Output"
tin: 4 swings, then 8
```

A list of constrained values is read as a list of plain ones, but a
`List(Int)` is not a `List(Tier)`: its items were never checked. The predicate is reduced like any other expression, so a
`Float` constraint is checked just as an `Int` one is — but only a `Float(64)`
predicate reduces: another float width, a division by zero, or a value with no
decimal literal to write it as stays a run-time check.

## Type aliases

`type Meters = Int;` names a type without adding a constraint. An `Int` is a
`Meters` and a `Meters` is an `Int`.

## Generic types

A record or sum can take type parameters, single uppercase letters:

```resid
type Pair(T) = { T a; T b; };

Int main() {
    Pair(Int) p = Pair {.a = 1, .b = 2};
    Pair(Str) q = Pair {.a = "x", .b = "y"};
    println(f"{p.a + p.b} {q}");
    return 0;
}
```

```text title="Output"
3 Pair { a: "x", b: "y" }
```

Functions can be generic too; see
[Generic functions and records](/Resid/behaviors/generics/).
