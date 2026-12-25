---
title: Types
description: Core types, records, sums, generic sums, constraint types and aliases.
---

## Core types

`Bool`; the numeric family ([Numbers](/Resid/reference/numbers/)); `Str`
(immutable UTF-8, indexed by code point); `Bytes`; `List(T)`;
`Map(K, V)`; `Set(T)`; `Option(T)`; `Result(T, E)`; `RegionError`;
`SourceLoc`; the builders `StrBuf` and `ListBuf(T)`; closure types
`R closure(P1, P2)`; and the fixed-capacity `Str(N)`, `Bytes(N)` and
`List(T, N)` ([Fixed capacity](/Resid/reference/fixed-capacity/));
vectors `Vec(T, N)` ([Vectors](/Resid/reference/vectors/)); `Secret(T)`
([Secret values](/Resid/reference/secrets/)); and layout types over
bytes ([Layouts](/Resid/reference/layouts/)).

All values are immutable and have no observable identity. Only *handles*
(for example an open `File`) carry identity; they are runtime resources
under capability control.

## Records

```text
type Point = { Int x; Int y; };          // field declarations
type Point = { x: Int, y: Int };         // the same type
```

Literals name every field: `Point {.x = 1, .y = 2}` or
`Point { x = 1, y = 2 }`. `p.x` reads a field. A record is destructured with
`Point { x, y } = p;`.

## Sums

```text
type Shape = Circle(Int) | Rect(Point) | Empty;
type Option(T) = Some(T) | None;         // generic
```

## Generic types

```text
type Pair(T) = { T a; T b; };
type Entry(K, V) = { K key; V value; Int hits; };
type Tree(T) = Leaf | Node(T);
```

Type parameters are single uppercase letters. A generic record's literal
takes its type arguments from the expected type or its field values
(`Pair {.a = 1, .b = 2}` is a `Pair(Int)`); each concrete use gets its own
layout. A record's display leaves out the type arguments
(`Pair { a: 1, b: 2 }`). See [generic functions](/Resid/behaviors/generics/).

A variant carries at most one payload (use a record for several values).
Values are built by calling the variant (`Circle(2)`) or naming it
(`Empty`) and taken apart with `match`.

## Constraint types

```text
type Positive = Int[value > 0];
type Positive = Int where value > 0;
```

A constraint type is its base type plus a predicate over `value`. A base
value is accepted wherever a constrained one is wanted, and checked there: at
compile time when known (`E0301` on failure), otherwise at run time (an abort
naming the constraint). That covers bindings, arguments, receivers, returned
values, record fields, items of list, map and set literals, variant payloads,
and pushed or inserted items. A constrained value is made in no other way.

A constrained value is usable wherever its base type is, and a `List`,
`Option`, `Result`, `Map` or `Set` of them wherever one of the base type is.
The other way is a compile-time error: a `List(Int)` is not a
`List(Positive)`, since each item would need the check. Build a new list
instead. A constraint type over another one checks both.

## Aliases

`type Meters = Int;` gives a type another name. The two are the same type: an
`Int` is accepted as a `Meters` and the other way round.

## Equality

`==` and `!=` compare numbers (with the numeric widening rules), `Bool` and
`Str`. On a type with an `Eq` instance they call it, and `<`, `<=`, `>`,
`>=` on a type with an `Ord` instance call it (`Str` has one). Other
records, lists, maps, sets, options and sums are compared by their parts;
`==` on them is a compile-time error.
