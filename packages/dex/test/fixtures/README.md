# DEX fixtures

`dex/pool_refs.dex` and `dex/pool_refs_changed.dex` are built from
`src/Greeter.java`. The pair differs by one call, `String.equals` against
`String.equalsIgnoreCase`, which is a changed method reference in the method
pool rather than a changed instruction count. That is the shape a dependency
version bump produces, and it is what exercises reporting a resolved symbol
back to the operator.

Rebuild them with:

```sh
javac --release 8 Greeter.java
"$ANDROID_HOME"/build-tools/36.0.0/d8 --output . --min-api 21 Greeter.class
```

Then rename `classes.dex`, applying the `equalsIgnoreCase` edit for the second
file. Built with javac 21 and d8 from build-tools 36.0.0.

`dex/payloads.dex` is built the same way from `src/Payloads.java`. It carries a
packed switch, a sparse switch and a fill-array-data block, so the
pseudo-instruction payloads are exercised, plus a string constant containing a
comma, which is what the canonical form has to escape.

`dex/annotated.dex` is built from `src/Annotated.java`, passing d8 every class
javac writes (`*.class`), with javac 17 and d8 from build-tools 36.0.0. It
carries annotations on a class, a field, a method and a parameter, with string,
int, boolean, class, enum, annotation and array elements, plus static field
initial values, an interface, a try/catch and a string outside ASCII.

The other fixtures predate this file and their provenance is not recorded.
