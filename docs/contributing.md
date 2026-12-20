# Contributing

## Build Prerequisites

- POSIX shell (`sh`) for test runners
- Make
- An engine. This repository does not carry one: `make engine` fetches the
  release `tools/engine/engine.pin.xon` names for your platform and verifies
  it. It arrives built
- A C89-compatible compiler (gcc, clang, tcc, c89, c99) — needed **only** for
  `make engine-source`, the sanitizer and coverage builds, and the JIT at
  runtime. Not for a fetched engine, and not for the gate

### `engine` — where x-lang looks for its engine

x-lang reaches its engine through one path: **`engine`**, a symlink in the
repo root that `make` points at whatever engine this tree builds against.
Everything downstream uses that one spelling — the boot's contract includes,
the JIT's `-I` flags, the gates, the conformance runner — so nothing else has
to know which engine it got.

```sh
make                                  # build against the engine already linked
make X_ENGINE_DIR=../my-engine        # links engine -> ../my-engine
make engine                           # fetch the release the pin names
make engine-source                    # clone that release and build it here
```

`make engine` reads `tools/engine/engine.pin.xon` — which implementation, which
release, and a URL plus sha256 per platform — fetches the artifact for this
machine, verifies it, unpacks it under `deps/engine/` and links it. Three rules
are worth knowing before you rely on it:

- **A declared artifact that fails to fetch is an error**, never a quiet source
  build. The source fallback exists for platforms nobody publishes for (the Pi,
  32-bit); firing it on a broken release would turn "the release is broken" into
  "the build took eleven minutes today".
- **Nothing is published unverified.** The download lands on a temp path, is
  digested there, and is renamed into place only on a match. A rejected download
  is quarantined as `<dest>.rejected` — the bytes are the evidence.
- **An already-verified tree is reused**, no network. Offline is the normal case
  once you have built.

A platform the pin declares no artifact for builds from source, and says so.
The pin ships rows for `darwin/arm64` and `linux/x86-64` — the two platforms
x-engine-c publishes — so everything else (the Pi, any 32-bit target) takes the
source arm and always will until someone publishes for it.

**A fetched engine runs the whole gate.** `make gates` and `make test` pass
against a release artifact, which is the point of the arrangement: the tree
does not need the engine's C to hold the language to its contract.

Four targets have no subject in an artifact — `check-isa`,
`check-obj-layout`, `check-base-paths` and `test-c` ask whether the engine's C
agrees with what it publishes, and a release ships the publications and no C.
They **announce that they skipped, on every run**, and name what still covers
the ground: the engine's own repository ratchets those three on every build of
itself, and `check-compliance` here holds the digests its declaration states
against the manifests shipped beside it. A gate that goes quiet is
indistinguishable from a gate that passed.

`check-prim-coverage` does *not* skip. It reads the engine's `isa.x` — the
manifest the engine ratchets against its own C — instead of scanning the C
itself, so it asks the same question of a checkout and a release alike.

The sanitizer build (`make test-asan`) does need a checkout, and says
so rather than skipping: running no sanitizer is not a result.

```sh
make engine-source                    # a checkout, built here
make X_ENGINE_DIR=/path/to/checkout   # a checkout you already have
```

`make check-engine-fetch` drives the whole acquisition path over `file://`
against a fixture — verify, reuse, tamper, a declared artifact that will not
fetch, padded columns, an unreadable row, an unknown form — so the machinery is
gated rather than exercised once per machine and never again.

An engine directory is either a **checkout** (has a Makefile; `make` builds
it) or an **unpacked release** (ships a built binary; nothing to build). Both
are the same subject at different paths, which is why a second implementation
needs no edit to lib/.

The link, once pointed somewhere explicitly, stays there: a plain `make` does
not quietly reset it. It is `.gitignore`d — it describes one working tree's
choice, not the project's, and a tree that has never acquired an engine has
nothing to fall back to and says so.

```sh
make clean && make
```

## Code Style

### C Code

There is no C in this repository. The engine's C conventions — C89,
declarations at the top of the function, the `x_` prefix, consistent
accessor naming, no globals, stack-allocated pairs, the GC rooting discipline and
the Doxygen house style — live with the code they govern, in
[x-engine-c](https://github.com/jonruttan/x-engine-c).

### x-lang Code

- **Module structure** — Dependencies via `(import ...)`, exports via `(provide ...)` at file bottom
- **No root-relative load literals in runtime modules** — a `(include "lib/...")`
  outside the boot closure resolves against the process cwd, so it works in a
  repo checkout and breaks **only installed trees** — the one environment CI
  never runs. Load siblings via `(import x/...)` (root-resolved) or
  `./`-relative `include-once` (file-relative). Machine-checked by
  `make check-path-literals`
- **Documentation** — Wrap definitions in `(doc ...)` forms with `(param ...)`, `(returns ...)`, description string
- **`example` executes; `sample` illustrates** (#16) — `(example "in" "out")`
  is an executable contract: `out` must be the true echo, and `make doctest`
  runs every example as a regression test (gate + CI). Side-effectful,
  environment-dependent, or prose-described demonstrations are
  `(sample "in" "prose")` — rendered by help exactly like an example, never
  executed. An entry with neither shows the reader nothing to try;
  `make check-help-examples` counts those against the ceiling in
  `tools/contract/help-examples.x`, which may only go down
- **`known-as` carries a thing's other names** — a library name says what
  the thing is; the name another library or a textbook gives it goes in
  `(known-as "other name" ...)` in its doc form. `help` shows the names and
  `apropos` searches them, whatever their case
- **No `cond`/`convert` in tokenizer callbacks** — Use nested `if` and direct C primitives to avoid GC corruption
- **Quote spelling** — `'x` in all post-boot code (#45 R2). `(lit x)` is the
  boot-layer mechanism spelling, used only in files that parse before the
  quote reader exists: `x-core.x`, its includes through `lit-reader.x`, and
  the files those pull in via mid-boot `import` (`codec/utf8.x`,
  `platform/syscall.x`) — plus `engine/tools/contract/isa.x`, a data manifest. Strings and
  comments inside those files may still show `'x`. See [syntax.md](syntax.md)
- **File extension** — `.x`

### Method Naming (adjudicated — one name per concept)

- **Constructors: `make` constructs, `new` initializes fields** — two
  different operations, one name each. `make` is THE public constructor
  (positional/sizing args: `(Dict make 64)`, `(Vector make n fill)`);
  `new` is the class system's field-init record door (`(new Point x 1 y 2)`).
  Never alias one to the other, and never ship a method documented "don't
  call me": a stateful container whose internals `new` cannot build guards
  at the point of harm — first USE of the uninitialized instance raises a
  label `'state` Err naming `make` / `from-*` (Dict's `%slot`, Set's `%d`,
  Array's `%live`). Input-layout constructors are `from-x` (one name per layout:
  `from-alist` / `from-plist` / `from-bindings` / `from-list`), variadic
  literals are `of`.
- **Element access is `ref`** on every class (`List ref`, `Vector ref`, `Str8 ref`,
  `Gen ref`, `Obj ref`, `Ptr ref`). `Str8 index` survives as a documented alias;
  don't add new `nth`/`index` methods.
- **`length` is the property; `count` is the action** (see the [glossary](glossary.md)).
  Every finite collection exposes `length` — List, Vector, Array, Str8, StrUtf8,
  Seq, Dict, Set (Dict/Set store it, O(1)). `count` names genuine tallying acts
  only: `Gen count` (consumes the stream — a lazy stream has no length
  property), `Seq count` (the cursor-walk the default `length` delegates to),
  `Heap count` (walks the heap chain), and the verb-compounds `count-if`
  (List), `match-count` (Regex), `count-from` (Gen). Never add a `count` that
  merely reads a size — that's a `length`.
- **Predicates are `any?` / `all?` / `none?`**; iteration for side effects is
  `for-each`. (Not `every?`, not `each`.)
- **Conversions are `->x` / `from-x`** as class methods (`Dict ->alist`,
  `Hash ->hex`, `Vector ->list` / `from-list`). The bare `X->Y` globals
  (`list->str`, `str->number`) are the pre-class boot layer only — don't add new ones.
- **Association vocabulary** (see the [glossary](glossary.md)): an **assoc** is one
  dotted `(key . val)` pair; an **alist** is a list of assocs; a **plist** is the
  flat `(k v k v ...)` layout, legal ONLY in option stores (the `%opt-cell`
  functions: `let-opts`, `Assoc opt-get-or`/`opt-get-or-else`, `new`, `new-from`);
  a **bindings list** is `((key value) ...)` two-element lists, as `let` writes them.
  The word "pairs" appears in NO method name — pairing producers (`List zip`,
  `Gen zip`/`enumerate`, `List group-by`) emit alists; the converters are
  `Dict from-alist`/`->alist` and `Assoc from-bindings`/`->bindings`. Equality:
  the alist layer (`Assoc get`, `assoc-get`) compares keys with `eq?`;
  `Assoc find` (`equal?`) and `Assoc entry` (`eq?`) return the assoc itself and
  are the presence-unambiguous entry doors.
- **Bang marks mutation, bare verbs mark persistence** (#358): `Dict set!`/`del!`
  mutate in place; `Assoc put`/`del` return new alists. Same underlying representation,
  opposite update models -- the suffix tells you which you are holding.
- **One membership verb per access pattern** (#358): keyed containers answer `has?`
  (Dict, Set, Assoc, Pact); positional searches answer `includes?` (List
  element, Str8/StrUtf8 substring). `contains?` is retired.
- **Codecs parse** (#358): text-to-values in codec/ is `parse` (Json, Xon);
  `read` stays the port-consumption verb (Io read, File read). Byte<->text
  transcoders pair `encode`/`decode` (Base64, Hex).
- **Constructor-style counts come first**: `(List repeat n x)`, `(Str8 repeat n s)`,
  `(Str8 make k ch)`, `(Vector make n fill)`.
- **Trailing optionals are positional**: `(Dict make 32)`, `(Array make 32)`,
  `(Str8 make k ch)` — a constructor's optional tail rides `(. opt)`
  positionally. Option STORES (alist-or-plist) are for *named* config only
  (`let-opts`, `new`/`new-from`); don't mix the two styles in one signature.
- **A mutator's return depends on what it does**: container bangs return the receiver
  for chaining (`Dict put!`, `Array set!`, `Set add!`); raw bangs return
  `()` per the C side-effect rule (`Obj set!`, `Ptr set!`); removers
  return the removed element (`Array pop!`). Check which one applies
  before chaining.
- **Two blessed value sentinels, no third**: `raised`'s `%no-raise` (test
  layer only — distinguishes a raised nil from no-raise) and OS-domain
  `-1` (boundary vocabulary, like JSON's `null` symbol). Everything else
  misses with nil behind a presence door.
- **Positional edits clamp, never error**: `insert` at ≥ length appends;
  `update`/`adjust` past the end are no-ops; `remove` clamps — the same
  clamp discipline as `take`/`drop`/`slice`. (Element *access* — `ref` —
  errors instead; reading a hole is a bug, editing past the end is a no-op.)
- **Scalar operators are variadic; collection consumers take the
  collection**: `(Num min a b c)` vs `(List min lst)` — the same split as
  `+` vs `fold`. Not drift; don't "unify" them.
- **Two documented data-position exceptions**: `Convert to (val target
  . args)` reads value→target (the conversion dispatcher's natural order),
  and Regex methods are subject-last on the COMPILED REGEX — `(rx match
  str)` ⇒ `(Regex match str rx)`; the string is an argument, the regex is
  the subject.
- **Keyed lookup has no signature to memorize** -- containers, value classes and registries each call `get` their own way:
  containers speak `(store get k)` (Dict, Set — instance dispatch); value
  classes speak `(Class get key store)` (Assoc — data-last static);
  registries speak `(Class get name)` (Pact — module-state singleton).
  Every `get` pairs with eager `get-or` (default first) and lazy
  `get-or-else` (thunk first).
- **Associative callbacks: transformers get the value, selectors get the
  assoc.** `map`/`evolve` rewrite values (keys preserved) so their fn
  receives the VALUE; `filter`/`pick`/`omit`/`for-each` decide on or consume
  entries so their fn receives the whole `(key . val)` assoc. No key+value
  two-arg form exists; don't add one without a driving use.
- **Principled triads, not synonyms** — positional update: `update` (n, new
  value) / `adjust` (n, function) / `evolve` (per-key function alist);
  membership: `has?` (keyed presence) / `includes?` (element of a sequence)
  / `contains?` (subsequence of a string). Never add a fourth spelling
  (`member?`, `nth-set`, ...).
- **The name is the range contract**: `slice` always means (start,
  end-exclusive); `sub` always means (start, length) — on every class
  (`List slice`/`sub`, `Str8`/`StrUtf8 slice`/`sub`; `substring` is the
  byte-level slice-convention primitive). Never add a range method whose
  name doesn't declare its convention.
- **Constructor verbs — one meaning each**: `make` = build from parts/config
  (`Dict make`, `Gen make step state`); `of` = variadic literal, on every
  element container (`List`/`Vector`/`Array`/`Set`/`Gen of ...`; Dict excluded —
  flat values can't spell pairs; strings' variadic literal is `str`);
  `from-X` = conversion from another layout (`from-list`, `from-alist`,
  `from-bindings`, `from-seq`); `build` = generate elements by function
  (`Vector build n f`); `new`/`new-from` = allocate an instance over
  something (object system; `Iter new v` boxes a value into a cursor).
  C side: `x_make_X(base, flags, ...)` is the flag-taking function,
  `x_mkX(...)` its default-flags macro — a ladder, not duplication.
- **field, member, slot are three distinct terms, not synonyms**: a
  **field** is any named component of a def-class instance or record
  (`(field 'name)`, `set-field!`) — the word user-facing docs use for
  instance data; a **member** is a field or a method, the umbrella term for
  either; a **slot** is a raw position in a value's storage (`Obj ref`, type
  slots, the vector's backing slots). Same ladder as the storage terms.
- **The `%` sigil means private**, in four uses (all legitimate): a
  module-private helper (`%opt-cell`), a cached raw C prim behind a class
  method (`%str-append`, the prim-caching pattern), a macro-expansion
  runtime hook referenced from `op` expansions (`%opts`), and type-system
  plumbing (`%make-type`, `%type-push-call`). The sigil promises
  "not API"; it does not say which use — the defining comment should.
- **Doc type vocabulary** — one token per concept in `(param ...)`/`(returns ...)`:
  `INTEGER` (not INT), `BOOL` (not BOOLEAN), `CALLABLE` (not FUNCTION), plus
  `ANY STRING SYMBOL LIST PAIR CHARACTER NUMBER VECTOR REGEX FLOAT BIGINT
  RATIONAL COMPLEX ITER OBJECT CLASS POINTER BUFFER`. `PROCEDURE`/`OPERATIVE`
  are reserved for the fn/op constructors' returns. Class names (`Dict`,
  `Array`, `Random`, ...) are legitimate returns types as-is. The
  [glossary](glossary.md) defines an annotation: a runtime type's name, a
  class's name, or a name `tools/contract/doc-annotations.x` lists.
  `make check-doc-annotations` fails one that is none of these, and
  `make doc-x` runs it.
- **Absence discipline** (normative; the full statement is spec.md's "Nil,
  false, and truthiness"): falsy = {nil, `#f`} only; predicates answer
  `#t`/`#f`; misses return nil (never `#f`) — index-search misses included;
  nil-storable slots need a presence door (`has?` / presence-based `-or`),
  never a value sentinel; boundaries carry foreign null as the symbol `null`
  (and OS-domain tables keep the OS's own `-1` invalid marker).
- **Indexes are 0-based; negatives count from the end** on strict indexed
  collections (`List ref`, `Vector`, `Array`, `Str8`/`StrUtf8 ref`, the bare
  `(s i)`; `Gen ref` excepted — a lazy stream has no end). Index-search
  misses return `()` (the old `-1` exception is repealed).
- **Count/index seats coerce to INT implicitly** through the conversion
  catalogue (N5): an already-INT argument costs one cached type-handle `eq?`;
  anything else converts (a float truncates per the tower's converter), and
  only an UNCONVERTIBLE value errors ("… not convertible to INT") — which is
  how a piped nil miss fails loudly. Coercion runs ONCE per public entry;
  self-recursive walks live in inner `go` fns so loops never re-probe.
  Explicit control: pre-convert (`(Convert to x (Type named INTEGER))`) or
  test with `(Num int? x)`. Exception: the bare `(s i)` boot door stays
  INT-only — it can run under reader constraints where conversion dispatch is
  illegal.
- **Generators and iterators** (see the [glossary](glossary.md)): a *generator*
  is the pure step contract — `(step state) -> (value . next-state)` or `()` —
  and an *iterator* is a generator boxed with a cursor cell; `Iter next` owns
  the write-back, steps never mutate. `Gen` is the one lazy-pipeline class.
  Dispatch rule: def-class instances speak message-send; raw typed values get
  static data-last methods (fluent via value-call). Counted-vs-infinite rule:
  strict classes take counts (`List repeat n x`, `List iterate f n x`); lazy
  streams are infinite and bounded with `take` (`Gen repeat x`, `Gen iterate f x`).
- **Arguments are subject-LAST** (the dispatched value is the final parameter),
  matching value-call dispatch: `("a,b" split ",")` → `(Str split "," "a,b")`.
  Deliberate exception: the `File`/`Sys` OS layer mirrors POSIX and stays
  handle-first (`(File write fd data)`); fds are ints and never value-dispatch.

## Testing

### Test Structure

Tests are markdown spec files in `tests/x/specs/` organized by category:

- `core/` — Language fundamentals (evaluation, forms, closures, logic, arithmetic, strings, etc.)
- `applicative/` — Higher-order function tests
- `ext/` — Extension types (bigint, float, rational, complex, decimal, regex, compile, POSIX)
- `lib/` — Standard library functions
- `e2e/` — End-to-end integration tests
- `tools/` — Tool tests (lint, fmt)

### Running Tests

```sh
make test-x          # x-lang spec suite, booted from state images (IMG=0: from source)
make test-c          # C unit tests
make test            # all tests (the full gate)
make test-asan       # both suites under AddressSanitizer (memory-safety net)
```

### Adding Tests

Tests use a markdown format where each `###` heading is a test:

```markdown
## section-name

### test description

\`\`\`scheme
(expression)
\`\`\`
---
    expected output
```

The spec runner evaluates the `scheme` code block and compares stdout against the indented expected output after the `---` separator.

> **Last line only (default).** By default the runner compares only the **last non-empty stdout line**, and stderr is discarded. To assert a single multi-value result this way, put it on one line (e.g. `(display a)(display " ")(display b)`).
>
> **Multi-line output (`` ```output ``).** Fence the expected block as `` ```output `` to compare the **full multi-line stdout** instead — for formatters, pretty-printers, and any multi-line render. Leading blank lines are ignored and the trailing newline is trimmed; interior blank lines are significant. Errors are catchable too: the runner prints an uncaught error to stdout as `Error: <value>`, so a `` ```output `` block can assert it (or use `raised`/`throws?`). See `tests/x/specs/meta/multiline.spec.md`.
>
> A spec can swap in a custom support library with a `# @lib ../tests/x/lib/NAME.x` header — it *replaces* the default lib, so the support file must `(include "lib/x-core.x")` first (see `tests/x/lib/fmt.x`).

### The test-with-fix rule

**Every bug fix ships with a regression test in the same commit**, written so it **fails before the fix and passes after** — confirm both. A fix without a test that proves it is incomplete: nothing stops the bug from returning. This is the project's main defense against recurring "should-have-been-caught" regressions. A `fix:` commit that touches no `tests/` file is the smell to avoid.

### Error-path assertions

`tests/x/lib/assert.x` names the "this must raise" pattern, so a silent failure (a form that should raise but returns nil) can't read as a pass. Add `# @lib ../tests/x/lib/assert.x` to a spec, then:

- `(throws? (fn (_) EXPR))` → `#t` if `EXPR` raises, else `#f`
- `(raised  (fn (_) EXPR))` → the value `EXPR` raised, or the symbol `%no-raise`

### Memory safety (AddressSanitizer)

`make test-asan` runs both suites against an ASan build. It catches bugs that are silently wrong on 64-bit but fault on 32-bit/Pi (e.g. an unchecked read past an object) — run it before pushing C or eval-core changes. The baseline is **clean** (since 2026-07-13) and CI hard-gates it on merges to `main`: a red ASan run is a real regression. Note the pinned `ASAN_OPTIONS` in the Makefile — leak detection is off (the GC does not free at exit), so is the fake stack (incompatible with stack-copying call/cc), and the quarantine is 2G: a tower boot frees more than ASan's default 256M holds, after which a use-after-free reads a recycled cell and reports nothing.

`make check-asan-boot` is the cheap, pre-push half of the same idea: it boots every dialect **cold** on an ASan build of the pinned engine's sources (~1 min the first time, under a minute after) and fails on any sanitizer report. It exists because the engine has no auto-GC and a precise collector — an object referenced only from a C frame is garbage the moment anything collects, and whether the freed cell is *reused* before it is read depends on the allocator: glibc reuses it at once, macOS mostly does not. So all of it was invisible on the desk and red in CI (#614). ASan makes the allocator irrelevant. It rides `test-fast` (the pre-push hook) and `gates`.

### Pre-push gate

```sh
make install-hooks   # sets core.hooksPath=.githooks
```

The hook hard-gates on `make test-fast` (the fast contract gates, the ASan boot, both suites) and blocks the push if it fails (bypass a single push with `git push --no-verify`). `make test-asan` is green at HEAD but slow (~2-3x), so locally it stays opt-in — `RUN_ASAN=1` runs it non-blocking; CI hard-gates it on every push regardless.

### CI

GitHub Actions (`.github/workflows/ci.yml`) hard-gates every push and pull request on `make test` (macOS + Linux) **and** `make test-asan` (Linux). The pre-push hook remains the first line of defence: it catches a red suite before it leaves the machine.

### Releases

Pushing a version tag (`v*`) runs `.github/workflows/release.yml`: the
full gate first (a tag on a red tree publishes nothing), then `make
boot` and `tools/release/release-manifest.sh`, publishing a GitHub Release
carrying the amalgamated boot entries (`build/boot/*.x`, discovered —
never a hand list), `SHASUMS` (coreutils format), and
`pin.release.xon` — the machine-readable manifest (xon) with each
file's sha256, the **ISA fingerprint** (the digest of `engine/tools/contract/isa.x`,
the C-surface contract the amalgams were built against; `make
check-isa` holds manifest == binary) and the **payload fingerprint**
(one digest over `lib`, `apps` and `boot`, from
`tools/release/payload-digest.sh`). The ISA fingerprint is a
compatibility key and cannot serve as an identity one: the C surface is
fixed by design, so it is identical across releases. The payload
fingerprint and the tag are what distinguish them, and the tag is what
the wrapper enforces when booting a pinned amalgam. The workflow also cross-checks
the pure-x `Sha256` against coreutils on that fingerprint, and `make
check-release-manifest` gates the manifest script on every test run so
it cannot rot between releases.

The same tag also builds a relocatable per-platform binary tarball
(`tools/release/package.sh`, gated by `make check-package`) and uploads it with
a `.sha256` sidecar. Each tarball's install tree is stamped with the tag
(`share/x/contract/release` — the library's stamp, distinct from the
engine's own `x-release`)
and the payload fingerprint; `package.sh` fails the job unless its stamp
matches both the tree it shipped and the repo the release manifest was
computed from.

#### macOS notarization (opt-in via repository secrets)

The macOS tarball's engine is **Developer ID signed and notarized** when
the signing secrets are present, and falls back to ad-hoc signing (the
`xattr` step) when they are absent — so the release pipeline works with
or without them. Signing uses the hardened runtime; the JIT survives it
because `entitlements.plist` already declares `allow-jit` /
`allow-unsigned-executable-memory`. A `.tar.gz` can't carry a stapled
ticket, so none is stapled — Gatekeeper verifies the signed binary
online on first run.

To enable it, create these five repository secrets (Settings → Secrets
and variables → Actions, or `gh secret set NAME`). The values never
leave your machine except into GitHub's secret store:

| Secret | What it is | How to get it |
|---|---|---|
| `MACOS_CERT_P12` | base64 of a **Developer ID Application** cert + private key (`.p12`) | Create the cert in Xcode (Settings → **Apple Accounts** → select team → Manage Certificates… → **+**; needs the paid Developer Program, Account Holder role) or at developer.apple.com; export it as `.p12` from **Keychain Access** — which still exists beside the Passwords app, at `/System/Library/CoreServices/Applications/Keychain Access.app` (My Certificates → right-click → Export…); then `base64 -i cert.p12 \| pbcopy` |
| `MACOS_CERT_PASSWORD` | the password you set on that `.p12` export | — |
| `MACOS_NOTARY_KEY_P8` | base64 of an **App Store Connect API key** (`.p8`) | appstoreconnect.apple.com → Users and Access → Integrations → App Store Connect API → generate a key; `base64 -i AuthKey_XXX.p8 \| pbcopy` |
| `MACOS_NOTARY_KEY_ID` | that key's **Key ID** | shown beside the key |
| `MACOS_NOTARY_ISSUER_ID` | that key's **Issuer ID** | shown above the keys list |

The workflow imports the cert into a throwaway keychain, derives the
identity, signs + submits via `notarytool`, and tears the keychain down
on exit. The signing path runs only on a real tag with the secrets set;
prove it with a throwaway `v*-rc` tag and confirm a downloaded tarball
runs without the `xattr` step.

## Commit Conventions

This project follows [AngularJS commit conventions](../CONVENTIONS.md):

```
<type>(<scope>): <subject>
```

Types: `feat`, `fix`, `docs`, `style`, `refactor`, `test`, `chore`, `perf`

### The changelog

A `feat`, `fix` or `perf` commit carries its changelog entry in its own
message, after a line reading `Changelog:`, written as it will appear in
CHANGELOG.md: a bold sentence stating the new behaviour, then a paragraph
with the measured numbers.  The entry runs to the message's trailers.

```
perf(asm-cache): a held group reads no file

Why and how, for the reader of the history.

Changelog:
**A held asm-cache group reads no file.** A group met again while its
entries are held is served without reading its file.  vi's 21-state
lexer: a warm `(Lexer make)` 123-128 -> 104-110 ms.

Co-Authored-By: ...
```

No commit edits CHANGELOG.md.  The file is written at release, from the
commits since the last tag: `make changelog-collect` prints the entries,
newest first, each followed by a link line for every pull request it names;
an entry that names no pull request has `([#N])` put after its lead
sentence, N from the merge commit.  The release commit puts them under the
new `## [N]` heading.  `make check-changelog-commits`, one of the gates,
fails on a `feat`, `fix` or `perf` commit since the tag with no entry, and on
a branch that adds lines to CHANGELOG.md -- its net difference from the
merge base with `origin/main`, so a commit that added and a later one that
took the lines back pass together; a release branch, which carries a
`release:` commit, is the one that may add.  The pre-push hook runs the
gate, so such a branch is refused before it leaves the machine.

## Documentation

### Writing Docs

Hand-written documents are [GitHub Flavored Markdown](https://github.github.com/gfm/)
with ATX (`#`) headings. A document's file name is letters, digits, `-` and
`.`, starting with a letter or digit and ending in `.md`.

### The card

A project's card is `docs/card.md`: the page someone who has used the
project opens to find how a thing is spelled or what a name means. It follows
the project's own areas, a lang's follow the language: its program shape, its
variables, its functions, its control flow. [x-lang's own](card.md) is one,
and a lang bundle's card has the same format.

- **Title.** Line 1 is `# NAME card`.
- **Sections and cards.** `## ` opens a section and `### ` a card in it.
  `## Run` is first: how the project is started. `## Differs` lists where the
  project departs from what a newcomer already knows, in plain words, and
  only where a user would meet it; `## More` gives the calls that reach the
  full reference. Where present they are last, in that order.
- **A card is a table or code.** A table gives names and their meanings in a
  few words each. Code is a fence. There is no prose outside them: a
  sentence that is needed is a comment in the code or a cell in the table.
- **Width.** No fence line or table row is wider than 80 columns.
- **A lang's programs.** In a lang bundle, a fence opened as the lang's name
  holds one program in that lang, written as the lang and not inside a shell
  string. A line ending in a comment `# -> TEXT` says TEXT is a line the
  program prints (`;`, `--` and `//` are markers too). The program is run
  once and its standard output must be those lines, in order. A fence opened
  as `input`, earlier in the section, is its standard input: show the data a
  program reads.
- **Output fences.** A lang with no comments cannot carry those lines. There
  a fence opened as `output`, the next fence after the program, is what the
  program prints, whole. A program has arrow comments or an output fence,
  not both.
- **Shell rows.** In a fence opened as `sh`, a row `COMMAND -> OUTPUT` is
  run from the project root and its standard output compared; `x` in a row is
  the x under test, and a trailing `  # note` is not part of the output.
  Shell rows are for the command line, in `## Run`.
- **x-lang rows.** In a fence opened as `x-repl`, a row `EXPR -> VALUE` is an
  x-lang assertion, the form [spec.md](spec.md) uses, with a note after `;`.
- **Not run.** A row without ` -> `, and a program with neither arrows nor
  an output fence, is not run: write one only for what cannot be asserted,
  such as the interactive session.

`make check-card` holds the format and runs the shell rows, and
`make doc-examples` runs the x rows. In a bundle the check is the bundle kit's:

```sh
X_BUNDLE_DIR="$PWD/.." BUNDLE=. X=x sh "$(x --share-dir)/tools/bundle-kit/card.sh"
```

`X_BUNDLE_DIR` is the directory holding the bundle, so `x -l NAME` loads this
tree and not an installed copy. The x is an installed one: a checkout's
wrapper runs only from its own root, and the card runs from the bundle's.
The bundle says how one of its programs is run, in `tests/card-run.sh`: it
is given the program as a file, X in the environment and the input on
standard input. The bundle workflow runs the check on every pull request of
a bundle that has a `docs/card.md`.

### Generating Docs

```sh
make doc-c           # C API reference (the engine runs Doxygen into its own docs/ref/c/)
make doc-x           # x-lang library reference (doc-gen → docs/ref/x/)
make doc             # both
```

### Adding Library Documentation

Wrap function definitions in `(doc ...)`:

```x
(doc (def my-function
  (fn (_ x y)
    (+ x y)))
  (param x INTEGER "First operand")
  (param y INTEGER "Second operand")
  (returns INTEGER "Sum of x and y")
  "Add two integers.")
```

The `(doc ...)` form is transparent — it evaluates the inner `def` normally, then registers metadata for the doc generator.

Doc prose is Markdown, and a doc string may run over several lines. Indent
the later lines to line up with the first; that indentation is taken out
before the text is shown (`(Doc clean s)`). The first paragraph is the
summary: listings such as `(help module)` and `apropos` show it on one line,
and `(help name)` and the reference pages show the whole text. A one-line doc
reads exactly as before.

```x
(doc "Snappy compression in pure x-lang: the raw block format, as Parquet,
      DuckDB and Arrow write it.

      - `encode` answers `(OUT N)`.
      - `decode` answers `(OUT N USED)`."
  (example "(Snappy decode \"\\x05\\x10hello\")" "..."))
```

The text after `(note`, `(param NAME TYPE` and `(returns TYPE` follows the
same rules. An `example` or `sample` string is code, so its line breaks are
its own.

## License

MIT No Attribution (MIT-0)
