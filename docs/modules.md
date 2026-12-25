# x-lang Modules

*x-lang: computational expressions over a minimal, type-agnostic engine.*

## Module System

x-lang provides a simple module system based on three forms: `provide`, `import`, and `include`. The system supports include-once deduplication and a module registry for discovery.

### `provide`

Declares a module and registers its exported symbols:

```x
(provide x/core/list
  map filter fold sort reverse append ...)
```

`provide` records the module name and its export list in the registry,
which is where a selective `import` finds an export. An unscoped module's
definitions are already bound in the root by `include`, so `provide` there
only records ownership, and it may sit ahead of the definitions, as the
lang bundles write it. A [scoped module](#module-scope) keeps its
definitions in its own environment, and its `provide` follows them: a name
the module has not defined is refused.

Of a scoped module's exports, two variants are also bound in the root: a
class, and a name the list marks `(global NAME)`:

```x
(provide x/type/iter Iter (global iter))
```

Any other export stays the module's own, and an importer names it:
`(import x/tool/cov cov-check-fn)`. The mark is for the names of the
sanctioned bare set, `tools/contract/bare-globals.x`, and `check-bare-globals`
holds it there: a mark on any other name, or a sanctioned name exported
unmarked, fails the gate. A name bound in the root has **one owner**: a
second module that provides a name another owns is refused, naming both,
unless it is re-exporting the very same object (the way `x/core` re-exports
its submodules' names).

A class the list marks `(own NAME)` is not bound in the root. It stays the
module's own, as a plain export does, and an importer names it:

```x
(provide editor/line (own Line))     ; in the module
(import editor/line Line)            ; in each file that uses it
```

The mark is for a class whose name another module's class has in the root,
so that one program can load both. The importer's `Line` is its own
binding, and the root's is the other module's everywhere else.

### `import`

Loads a module by name, with deduplication:

```x
(import x/type/vector)
(import x/num/float)
```

`import` dedups by **module name**: if the name is already in the
loaded-module registry it is a no-op; otherwise it registers the name,
resolves it to a file path through the search roots (e.g., `x/core/list`
becomes `lib/x/core/list.x`), and loads the file. Name-keyed identity is
what makes an installed tree work — the same module reached through a
different root (repo `lib/` vs an installed absolute root) is still the
same module.

A **selective** import names what to bind: `(import NAME sym ...)` copies
each named export into the importer's own environment, so the importer
holds the value and a later rebinding of the global does not reach it. A
`(sym alias)` pair binds the export under a different name. Importing the
same export twice into one environment is a no-op; a name already bound
there to a different object is refused, naming both. "There" is the
importer's own frame, not the chain a lookup walks: a name the root binds is
visible from every module, and an import of it still makes the module's own
copy, which shadows the root's binding. A selective import of a name the
module does not export is an error.

### `import-version-once` / `import-version`

A module may exist in several **versions at once**, as sibling files — the
bare file is version 0, and `@`-suffixed files carry dotted versions with
missing components meaning 0:

```
x/type/thing.x          version 0        (every unversioned module)
x/type/thing@1.3.x      version 1.3.0
x/type/thing@1.3.1.x    version 1.3.1
```

`import-version-once` selects among them by a **spec string** — the version
is an argument, never part of the module name, and every version file
`(provide)`s the base name:

```x
(import-version-once maze/grid "1.3")     ; exactly 1.3.0
(import-version-once maze/grid "1.3.*")   ; newest 1.3.*  — picks up patches
(import-version-once maze/grid "^1")      ; newest within major 1
(import-version-once maze/grid "*")       ; newest present
```

The spec must be a string literal: `3.1` the float is `3.10` the float, so
only a string can spell a version. Resolution walks the import roots in
order; the **first root holding any satisfying candidate wins**, even if a
later root holds a higher version — root order is precedence (the overlay
shadows the platform), exactly as with `import`. Exact specs probe the
literal filename first and fall back to the scan, so equivalent spellings
(`3.1` on disk vs `"3.1.0"` requested) unify numerically.

Fixes flow through resolution, not mutation: files are append-only, a bug
fix is a new patch file, and every import whose spec admits it selects it
on its next run. Byte-exact reproducibility remains vendoring's job
(`Pin sync` resolves the constraint and the lockfile digests the chosen
file).

Dedup keys the **base name**, once per session, with a contract: if the
module is already loaded and the loaded version **satisfies** the spec,
no-op; loaded and *not* satisfying — or loaded bare, its version
unknowable — is a loud error naming both sides. (A later bare
`(import name)` still no-ops silently; that is `import`'s own contract,
unchanged.) `import-version` is the raw re-evaluating sibling, mirroring
`include` vs `include-once`; it re-records the version it loads.

A version file may reach **down**: while a version file is loading, an
`import-version-once` of a **strictly lower** version of its own base name
loads that file — by path, once — instead of erring, so a higher major can
be a subclass of the lower one rather than a copy (the object layer's
`(extends ...)` wants the lower class as a value to build on). The session's
record for the name stays on the outer version, and outside a self-load the
loud contract above is unchanged: loading an older version into a session
that already handed out the newer one would rebind the exported names under
every caller.

One prose rule rides along: in this ecosystem the series spelling "1.x"
collides with a literal filename — write `1.*`.

Two observability surfaces live on `Pin` (`import x/tool/pin`):
`(Pin resolve 'maze/grid "1.3.*")` is the dry run — the file the spec
would load, resolved against the current roots, nothing loaded.
`(Pin unused "src")` is the safe-removal answer: the version files no
import in the scanned sources selects. Provably neutral — resolution
takes the newest satisfying candidate per root, so a file it lists
cannot change any scanned import's outcome by being removed. The answer
is relative to the sources scanned; an external consumer's specs are
invisible to it.

### `include`

Raw file inclusion without deduplication:

```x
(include "lib/x/core/list.x")
```

`include` always loads the file. Use `import` instead unless you specifically need to reload.

A second argument names the module the file must be headed with:

```x
(include "lib/x/type/hash.x" x/type/hash)
```

A file loaded by path alone is whatever module its header names, or none;
this is how `import` asks for the module it resolved. The name applies to
that one file, not to the files it loads in turn.

`import`, `include-once` and `import-version` load each file by calling
the `include` binding, so a lang that must change how library files are
read while they load wraps `include` with `set!` and sees every load. The
wrapper is called with the path alone and calls the binding it replaced;
where the file loads, and the module its header must name, reach the loader
without passing through the wrapper.

### `include-once`

Like `include`, but tracks which paths have been loaded and skips duplicates:

```x
(include-once "./support.x")
```

`include-once` dedups by **path** (it loads files, not modules) and is the
right tool for non-module files. For library modules always use `import` —
the two registries are separate, so an `include-once` of a module file does
not make a later `import` of that module a no-op. Root-relative literals
like `"lib/..."` are boot-closure-only (`make check-path-literals`): they
resolve against the process cwd and break installed trees.

### Module Naming Convention

Module names map directly to file paths:

| Module Name | File Path |
|-------------|-----------|
| `x/core/list` | `lib/x/core/list.x` |
| `x/num/float` | `lib/x/num/float.x` |
| `x/type/vector` | `lib/x/type/vector.x` |
| `x/sys/posix` | `lib/x/sys/posix.x` |

The resolution rule is: `lib/<module-name>.x` where slashes in the module name become directory separators.

## Module scope

A file whose **first form** is `(module NAME)` is a *scoped module*: its
top-level definitions live in an environment of their own, a child of the
root, and only what `provide` lists leaves it -- to the root for a class or
a `(global NAME)`, to an importer for any other export and for a class
marked `(own NAME)`. Everything else — a private helper, module state, an
intermediate — stays inside the module and cannot be seen or clobbered from
outside. Two scoped modules may use the
same private name without collision, and export the same plain name too.

```x
(module x/example/counter)
(def %count 0)                     ; private: nothing outside sees %count
(def bump (fn (_) (set! %count (+ %count 1)) %count))
(def total (fn (_) %count))
(provide x/example/counter bump total)
```

`(import x/example/counter)` loads the module. `bump` and `total` are plain
exports, so they stay the module's own, and `%count` is not bound anywhere
but the module. A selective `(import x/example/counter bump)` copies `bump`
into the importer's own environment, where it is called directly.

A module's environment is a `(bindings . parent)` pair whose parent is the
root, and `(Module env 'NAME)` answers it, so a tool can walk a module's
names. `(module NAME)` evaluated where no file is loading, at the prompt or
from `-c`, answers the same; in a file being loaded it is the header
wherever it stands, and the rest of the file reads into that module. A
module that is not loaded is an error.

Scoping is **opt-in and per file**. A module's file with no `(module NAME)`
header loads in the root, exactly as before — which is every module in the
boot floor. The header is the file's first form, after its comment banner.
`import` loads a module's file into the root and names the module it is
loading; a header that names that module makes the module's environment and
reads the rest of the file into it itself, one form at a time, with the
reader. `include` and `include-once` name no module, so a header under
either takes the module it names, which is how boot files loaded by path can
be scoped. An included file's forms are evaluated **where the include
stands**: in the root from an unscoped file, in the module from a scoped
one, in a function's frame from inside the function. The loader that does
this is written in x-lang over the base's input stack (`lib/x/boot/module.x`);
the engine's own `include`, which evaluates a file at the top level, serves
the root case. So each form carries the file and its line, an error while
the module loads names both, and a form can read the forms after it. A
header naming a different module than an import asked for is refused.

In an amalgam a scoped boot file is spliced in place, so the generator
writes a form naming the module before it and an end marker after it, where
the header stops reading. A file the scoped file includes is spliced where
the include stands, as the loader evaluates it; a file it imports at top
level is spliced ahead of it, since a module loads into the root wherever it
is imported from. A selective import, `(import NAME sym ...)`, is spliced
the same way and its line is kept: the splice marks the module loaded, so at
boot the line loads nothing and binds the names.

### A module in several files

A module's own file may include others. An included file's forms are the
module's, so the files share its private names, read and `set!` them as one
file would, and the module's `provide`, after the includes, names what they
define. Each such file is headed with the module's name — the statement of
fact `lint` checks — or with none. A file headed with a loaded module's name
joins the module from wherever it is loaded; an import of it is refused,
since it is not a module; and a module's file loaded again by path reloads
the module in place, in the same environment.

```x
(module x/example/editor)
(def %dot 0)                       ; the module's state, private
(include-once "./editor-move.x")
(def where (fn (_) %dot))
(provide x/example/editor where forward!)
```

```x
(module x/example/editor)          ; editor-move.x: a file of the module
(def forward! (fn (_ n) (set! %dot (+ %dot n)) %dot))
```

Two modules that share state are still two modules, and share it through a
cell, a class, or a function of the one that owns it.

Two extensions to the rule:

- **Search roots** — `(import-path! "path/to/root")` adds a search root, so
  `(import my/module)` can resolve outside `lib/` (e.g. an application tree).
  The default root is `lib`.
- **Relative includes** — an `include-once`/`import` path starting with `./`
  or `../` resolves against the *including file's* directory, not the working
  directory. Raw `include` paths stay verbatim.

### Reaching a module's names

| from | how |
|---|---|
| anywhere, a class or a `(global NAME)` export | by name: `provide` binds both in the root |
| an importer, any other export, or a class marked `(own NAME)` | `(import x/type/str append)` copies it into the importer's own environment |
| hot code in the root, a module's exports | the same selective import; an unscoped importer's environment is the root, so the copy is a root binding, as `num/tower.x` takes the number modules' operations |
| code that wants the whole module | `(def S (module x/type/str))` then `(S append a b)`, a dispatch per call |
| a spec, or a tool that drives the module's internals | `(eval (lit NAME) (module M))`; the module grows no public surface for either |
| a lang bundle, a type's handle | `(Type named INTEGER)`, a lookup by registered name, nil for a name nothing carries |

A root name that other files extend in place with `set!`, as the number
modules widen `number?` and `real?` as they load, is defined in the root and
never in a module: a module's own binding is what its code reads, and a
`set!` in the root never reaches it.

### Name conflicts

Each conflict the doors can meet has one rule, and every refusal names both
sides and the name.

- **Private against private.** Two modules define the same private name.
  Not a conflict: each binding is the module's own.
- **Private against global.** A module defines a name that also exists in
  the root. The module's binding wins inside that module and nowhere else.
  Lint warns when the name is in the sanctioned bare set, since that is
  usually a mistake; a lang bundle does it on purpose.
- **Export against export.** One owner per name bound in the root.
  `provide` of a name another module exports to the root is refused:

      provide: x/foo exports map, owned by x/core/list

  The same module providing again is a reload and rebinds. A re-export of
  the very object the owner bound binds nothing new. Two classes of one
  name load together when one module marks its class `(own NAME)`.
- **Import against import.** One binding per name per environment. An
  import of a name the importer already binds to a different object is
  refused, whether the earlier binding came from another module or its own
  definition:

      import: map from x/type/vector is already bound here by x/core/list

  The same import repeated is a no-op. An alias resolves a wanted
  collision: `(import x/type/str (append str-append))`.
- **Early against late binding.** A selective import copies the value, so
  a later rebinding of the global cannot retarget it: that is how a
  container keeps `equal?` whatever a lang binds over it
  (`(import x/core/logic equal?)`). A bare `(import M)` leaves a reference
  late-bound through the root, which is what a seam needs: `repl`, the
  `%repl-print` functions a lang installs. The choice is made per reference,
  by the author. Two consequences: `set!` on an imported name changes the
  importer's copy and not the module's, so shared state is a cell or a
  class; and a re-provide leaves copies stale.

Qualified symbols are not resolved by the evaluator: a slash is a symbol
character, `List/map` names a symbol, and the JIT resolves a free name to
an object at compile time. Qualified use is `(Class method ...)`, a module
value, or a selective import.

### What is not scoped, and why

Most of the library's files are scoped modules. The rest keep their names
in the root, each for one of these reasons.

| files | why they stay in the root |
|---|---|
| `boot/engine.x`, `registry.x`, `operatives.x`, `data.x`, `reflect.x`, `printer.x`, `string.x` | load before `boot/module.x` defines the `module` form; `module.x` is the loader itself |
| `boot/helium.x`, `xenon.x`, `radon.x`, `tower-compiled.x` | load sequences: a plain `include` has no place in a scoped file, and `tower-compiled.x` has six between its compiles |
| `repl/loop.x`, `repl/banner.x`, `reader/intrinsics.x` | own the `%` names a lang is promised (`tools/contract/seam.x`, [Crafting a Lang](crafting-a-lang.md)) |
| `core/boolean.x`, `control.x`, `syntax.x`, `predicates.x`, `logic.x`, `sys/pact.x`, `num/tower.x` | hot paths looked up from everywhere: a header is paid on every lookup of `if`, `when`, `unless` and their kin |
| `core/arithmetic.x` | the operators every loop calls |
| `core/list.x`, `core/alist.x` | the walkers under the `List` and `Assoc` classes, read at the root by some forty files for speed |
| `type/class.x` | every static and instance call goes through it |
| `doc/doc.x` | every `doc` form at boot |
| `tool/lint.x` | the linter's work is per node of the file it reads |
| `tool/asm.x`, `tool/asm-code.x` | per instruction emitted; `asm-code.x` is the buffer half split from it, and stays with it |
| `codec/sha256.x` | per block digested |
| `tool/asm/arm64.x`, `tool/asm/x86_64.x` | one interface with two implementations, chosen by `asm.x` at load; a reader cannot import from a module chosen at run time |
| `type/unit-label-rows.x` | data the img dialect includes on a bare base, where there is no module system |
| `tool/image/walk.x`, `tool/image/name.x` | the walk runs once per object of a heap |
| `x/xe.x`, `x/rn.x` | dialect toolboxes, whose names are the dialect's root |
| twenty-six more | one private name or none: nothing to hide |

The line a file is held to: a header goes on when it adds under 0.1% to
the comparisons of an x-core boot and under 10% to the file's own work.
`type/convert.x` passed it. `core/fn.x` did not and is scoped by decision,
since the library's own callers keep the engine's `apply`.

### The gates

- `check-bare-globals`: the root binds only the names
  `tools/contract/bare-globals.x` sanctions, and a scoped module's
  `(global NAME)` marks match it both ways.
- `check-provide-names`: no `provide` list names a `%` name.
- `check-percent-globals`: a per-file budget of `%` globals for the files
  that stay in the root, which may only shrink.
- `check-private-reads`: a file that reads another file's `%` name fails,
  naming the read. The names read across files by decision are listed in
  `tools/contract/shared-privates.x`, each with what it is, and the `%`
  names of the seam are read from `tools/contract/seam.x`. A file under
  `tools/` is a reader and never an owner, and a file of `lib/` or `apps/`
  that loads one is refused.
- `check-dup-defs`: no two files that load into one root define the same
  name.  The scanner is `tools/bundle-kit/dup-defs.sh`, and a bundle's spec
  gate runs it over the bundle's own files before the suite; a bundle
  without the spec gate runs it from its root.

## Pinning

A project can pin the library modules it depends on: keep the exact
module files it was written against in its own tree, and have `import`
resolve those names there instead of in the installed library. Pinned
code then keeps its behaviour as the library evolves. (This section is
the reference; for the guided path — new project, retrofit, daily
work — see [Pinning, step by step](pinning-tutorial.md).)

### The manifest: `pin.xon`

A project declares its pins in a `pin.xon` file at its root. The
`(Pin init)` writes a commented starter manifest and refuses to
overwrite one; the file is three forms you can equally write by hand. The
manifest is **xon** — x object notation: a sequence of x-lang data forms
(with `;` comments), read with the ordinary reader and **never
evaluated**. Its consumers interpret a closed vocabulary; an unknown
form is a loud error, not a skip.

The pin vocabulary:

```x
; pin.xon
(root "deps")       ; overlay root, relative to this file's directory
(boot "boot/xe.x")  ; boot entry: run this amalgam as the boot
```

- `(root "DIR")` — adds an overlay root to the import search roots.
  A relative `DIR` resolves against the manifest's own directory; an
  absolute one is used as-is. The directory must exist, and holds
  module files in the standard name layout (`deps/x/core/list.x` pins
  `x/core/list`). Roots listed first win, and every overlay root takes
  precedence over the platform library.
- `(boot "FILE")` — names the boot entry: the wrapper boots `FILE` (a
  fetched, verified amalgam — see below) instead of the platform's
  entry, and everything else still happens — the overlay roots arm,
  both pins are announced. A relative `FILE` resolves against the
  manifest's directory. A missing file is a loud error, never a
  fallback to the platform entry. This is the one form the *wrapper*
  consumes (it must choose the entry before the pipe exists), so it
  must sit alone on its own line; `--boot FILE` on the command line
  overrides it.

- `(engine "NAME")` — the project's choice of engine. x-lang runs on any
  engine meeting the contract (see [The Engine Contract](engine-contract.md)),
  and a project that needs a particular one says so here; the wrapper compares
  the name against the installed engine's own `x-engine.xon` and refuses a
  mismatch before anything boots. A tree with no engine declaration (a repo
  checkout) says so rather than passing silently.

  This row records **intent, not safety**. The pairing that can corrupt is the
  object layout, and the lock's `(engine-layout "sha256:…")` refuses that by
  equality — an amalgam walks object header words at committed offsets, so a
  layout that moved is a crash in field access. Two engines with the same
  layout are interchangeable, and refusing on the name alone would reject a
  pairing that is provably fine. Use this when the choice is deliberate, not as
  a guard.

An overlay tree only needs the modules being pinned — anything not
found there falls through to the platform library. Note that a pinned
module's own `import`s also resolve through the roots, so a pin that
must not mix with newer dependencies should vendor its import closure.

A complete pinned project:

```
myproj/
├── pin.xon              ; (root "deps")
├── main.x               ; (import x/type/dict) ...
└── deps/
    └── x/type/dict.x    ; the exact dict.x this project was written against
```

```sh
x -f myproj/main.x
# pinned: /path/to/myproj/pin.xon      <- stderr notice
```

`main.x`'s `(import x/type/dict)` loads `deps/x/type/dict.x`; every
other import falls through to the installed library.

### Vendoring the closure

The platform ships the vendor tool: the `Pin` class in `x/tool/pin`.
It computes a module's **import closure** statically — the module, its
transitive imports (including imports inside deferred `fn` bodies), and
any `./`-relative include siblings — by reading sources with the
reader, never loading them, and copies the closure into an overlay
root, preserving the layout:

```x-repl
> (import x/tool/pin)            ; FIRST import of the session
> (Pin vendor "deps" 'x/type/dict)
("x/type/dict.x" ...)
> (Pin closure 'x/type/dict)     ; the same list, without copying
```

Vendoring the closure is what keeps a pin honest: a pinned module's own
imports resolve through the same roots, so vendoring only the module
itself would silently mix it with newer dependencies.

Two rules the tool enforces:

- **The boot floor is skipped, and a boot-floor seed is refused.** A
  module pre-seeded by the running dialect's boot is unpinnable (the
  pin boundary), so a vendored copy of one is dead weight. The floor is
  snapshotted when `x/tool/pin` loads — which is why a vendor session
  should be fresh, with the tool imported first.
- **Nothing is skipped silently.** A path the static walk cannot
  resolve — a computed include, an absolute or root-relative literal —
  is a loud error, never a silently unvendored dependency.

### The lockfile and verification

`vendor` also writes `<root>/pin.lock.xon` — xon, like the manifest,
with one `(file "REL" "sha256:HEX")` entry per vendored file (the
digest is `Sha256` from `x/codec/sha256`, pure x-lang), plus one
`(seed "NAME" "REL" ...)` entry per vendor recording what that vendor
claimed. `NAME` is the module name, or `project:DIR` for
`vendor-project`. `verify` recomputes it all:

```x-repl
> (Pin verify "deps")
5
```

Every lockfile entry must exist and match its digest, and **every file
in the tree must be listed** — an unlisted file is a rogue shadow ready
to win root precedence, so the overlay must be exactly the lock. A
missing lockfile, a missing or modified file, or an unlisted file is a
loud error naming each offender; on success `verify` returns the file
count. Verification runs are honest by construction: the hash module
loads eagerly with `x/tool/pin`, before any overlay root is armed, so
an overlay cannot shadow the hasher that checks it.

The seed records are what make a *re-vendor* honest. Repeated vendors
into one overlay accumulate, so the file list alone cannot say which
vendor put a file there — and without that, a dependency dropped
upstream stayed in the tree *and* the lock, still shadowing the
platform, with `verify` calling the pair clean because both had gone
stale together. Re-vendoring a seed now replaces that seed's claim: a
file no remaining seed claims leaves the lock and is named on stderr.
It is not deleted — the overlay is the project's tree — so `verify`
reports it as unlisted until you remove it. Entries written before
seeds existed are unattributed and kept as-is, so an older overlay
keeps verifying and keeps merging.

### Vendoring and auditing a whole project

`vendor` pins one module; a project imports many. `vendor-project`
scans a source tree for every `(import NAME)` and vendors the **union**
of their closures in one call — the retrofit that would otherwise be a
`grep` for imports plus one `vendor` each:

```x-repl
> (import x/tool/pin)            ; FIRST import of the session, unarmed
> (Pin vendor-project "deps" "src")
("x/type/dict.x" ...)
```

The scan follows only `(import NAME)` into the library; a project's own
`./`-relative includes are its own files, not dependencies. Like
`vendor`, run it from a fresh unarmed session so names resolve to the
platform being vendored *from*, and boot-floor seeds are skipped.

`audit` closes the **half-pin** gap: because an armed pin only prepends
overlay roots, an import of a module the overlay does *not* carry
silently falls through to the live platform. `audit` scans the same
project closure and reports every required file missing from the
overlay:

```x-repl
> (Pin audit "deps" "src")       ; () when the pin is complete
()
```

It returns the list of missing root-relative paths (empty means
complete) and prints a notice when non-empty, so CI can fail an
incomplete pin with a guard like
`(if (null? (Pin audit "deps" "src")) ok (error "half-pin"))`. The
source directory defaults to `"."`.

### Pinning the platform: released amalgams

Overlay pins cannot cross the pin boundary — the boot set itself.
Pinning the *platform* means running a pinned boot: every release tag
publishes the amalgamated boot entries (each dialect's full boot as one
self-contained file), together with `SHASUMS` and `pin.release.xon` —
per-file sha256 digests plus two whole-release facts: the **ISA
fingerprint**, the digest of the C-surface manifest the amalgams were
built against, and the **payload fingerprint**, one digest over
everything the release ships as library (`lib`, `apps`, `boot`). The two
answer different questions. The ISA fingerprint answers *will this
amalgam run on this engine's C surface* — and because that surface is
deliberately fixed, it is identical across releases whose library
changed completely. The payload fingerprint answers *which release is
this*, and changes whenever the shipped bytes do. An amalgam has zero
path literals, so a verified download boots directly against a
matching engine binary:

```sh
sha256sum -c SHASUMS            # verify the download
cat xe.x program.x | ./x-bin --batch
```

The same release ships that matching engine as a relocatable per-platform
tarball (`x-<tag>-<os>-<arch>.tar.gz`) — built from the same tagged
source, so it carries the release's fingerprints by construction. An
installed tree records them beside its library, in
`share/x/contract/`: `isa.sha256`, `payload.sha256`, and `release` — the
tag the **library** in that tree was built from, which is what a pinned
amalgam is checked against. The engine reports its own tag separately as
`x-release`; `x -V` prints both, labelled, and they are the same string
only when x-lang built the engine it runs. The engine and the amalgams
are separately verified artifacts, and you never have to build the
engine to pin the platform.

The platform can also fetch and verify in one step:

```x-repl
> (import x/tool/pin)
> (Pin fetch "boot" "v0.4.0" 'xe)
pin: verifying boot/xe.x (pure x-lang sha256; an amalgam takes minutes)
pin: isa fingerprint matches this tree
"boot/xe.x"
```

`fetch` downloads the tag's `pin.release.xon` and the named entry (curl
via fork/exec — no shell; absent curl it prints the URLs and stops:
transport is optional, verification is not), digests the download with
the pure-x `Sha256` against the manifest, and errors on any mismatch —
the file is left in place, named, and must not be booted. The release's
ISA fingerprint is compared against the local `engine/tools/contract/isa.x` when one
exists; drift is reported, not an error — a pinned platform pairs with
its own release's engine. A trailing base-URL argument overrides the
default release home (a mirror, or `file://` in the smoke).

Both pins compose through the manifest: declare the fetched amalgam
with `(boot "boot/xe.x")` beside the `(root ...)` forms, and the plain
`x -f main.x` boots the pinned platform *and* arms the overlay,
announcing both. The direct `cat` pipe above remains the zero-wrapper
path, but it bypasses the wrapper — no probe, no arming, no notices —
so a project pinned both ways should run through the manifest.

### Probing and arming

The shell wrapper probes for `pin.xon` starting from the **program's**
directory (`-f`/`-F`), or the current directory for a REPL, walking up
parent directories git-style. A found manifest is always announced —
one `pinned: <path>` line on stderr, plus a `pinned boot: <path>` line
when a boot entry is pinned — and `--no-pin` skips the probe entirely.

The wrapper interprets two manifest forms itself, both extracted
textually (never evaluated), because both must be decided before the
pipe exists — the loader runs too late for any of them: `(boot "FILE")`,
which names the boot entry, `(engine "NAME")`, which names the engine, and
`(allow-release-skew)`, which waives the
release pairing refusal described below. Everything else stays interpreter-side: the wrapper
hands the manifest's path over as data (`(def %pin-file "<path>")`
ahead of the boot entry) and loads `x/tool/pin` right after boot,
before the first user form. That loader — always resolved from the
platform library, never from an overlay — reads the manifest, checks
the vocabulary (including the syntax of `(boot ...)`), and arms the
roots via `import-path!`. Because nothing in the manifest is
evaluated, a manifest can only do what pinning does: redirect import
resolution into its own project's files, and select which verified
boot to run.

### The amalgam's identity

The pairing checks below compare **recorded strings** — a row in the lock
against a stamp beside the installed library — and each of them describes the
amalgam the lock names, not the bytes on disk. The wrapper therefore digests the
amalgam first and refuses one that is not the file the lock pinned:

```
(boot "he.x" "sha256:…")
```

A three-element `(boot …)` row is that claim. The two-element row predates it,
states nothing about bytes, and is skipped like any other row a lock may not
carry. `(Pin verify)` checks the same row on demand and in CI.

An amalgam replaced after the lock was written satisfies every other guard —
the lock still names its release, the install still is that release, the
fingerprints agree — and reaches the engine as another release's boot, walking
a base layout that has moved. That is a crash in field access rather than a
diagnosable error, which is why it refuses rather than warns.

The digest runs **before** the release reach, because a reach hands the whole
invocation to the release the lock names, and that is not the release the file
came from.

A sha256 tool is not required to boot. With neither `sha256sum` nor `shasum` on
`PATH` the wrapper reports that the amalgam's identity is unchecked, the same
way a missing lock is reported.

### Two pairings, two subjects

A pinned boot is checked against **two** releases, because there are two
things it can be paired with and they now have separate version lines:

| lock row | what it names | stamped at install as |
|---|---|---|
| `(release "…")` | the **library** the amalgam boots against | `share/x/contract/release` |
| `(engine-release "…")` | the **engine build** it was verified against | `share/x/contract/engine-release` |

Until x-engine-c cut its own v0.1.0, one string stood for both: x-lang built
the engine and stamped its own tag onto it, so a single comparison happened to
cover both subjects. It does not any more, and the refusals name which one
failed.

The engine row is *not* the key that catches #435 — that was a library pairing,
reproduced with the engine held constant, and the `(release …)` row is what
refuses it. No engine-pairing corruption has been observed at all; the
`(engine-layout …)` row guards the one that is mechanically possible. The
engine release records which build a project was verified against and refuses a
different one because equality is the only claim the evidence supports, and
`(Pin boot)` makes re-pinning a single call.

Both rows are **optional**. A lock written before either existed states no such
fact, and the wrapper announces that it cannot check rather than inventing one —
refusing on absence would unpin every project in the wild.

### Release pairing

A pinned boot amalgam and the **installed library** it boots against
must come from the same release. An amalgam is self-contained only over
what it inlines: its `import` forms resolve as it boots, against the
installed tree's `lib/` and `apps/`. A pinned boot therefore always runs
as a mixture — the project's amalgam plus whichever version of those
modules the platform carries — and when the two are different releases
the mixture does not fail cleanly, it segfaults mid-boot. An ordinary
method rename in the library is enough to do it.

Neither engine key catches this. The ISA fingerprint digests the C
surface and the layout digest describes the object model; a library that
renames a method moves neither.

The release tag is the key that can. `Pin boot` records it in the lock
(`(release "vX.Y.Z")`), `make install` stamps the installed library's own
into `share/x/contract/release`, and the wrapper compares the two before
the amalgam reaches the engine — the last point where a refusal can
still prevent the crash:

```console
$ x -f main.x
Error: pinned boot amalgam is from a different release than this installed library
  amalgam: /proj/boot/he.x
  its release:        v0.4.0
  installed library:  v0.5.0
  ...
  Fix by moving the pin:  (Pin boot "v0.5.0")
```

Both remedies are real ones: move the pin to the release you have, or
install the release the pin names. When neither is wanted, the waiver is
`--allow-release-skew` for one run, or `(allow-release-skew)` in the
manifest for a project that makes the choice repeatedly. Neither is a
fix — the pairing that crashes still crashes — so the wrapper stays
loud about proceeding.

The check runs in installed mode only, and is silent when either side
has nothing to say: a lock written before the tag was recorded, or a
tree installed before it was stamped, prints an *unchecked* notice
rather than passing quietly. `(Pin verify)` reports the same comparison
without enforcing it, alongside the payload fingerprint — which catches
the narrower case of a tree carrying the right tag and the wrong bytes.

### The pin boundary

Two structural rules bound what an overlay can change:

- **One version per name per session.** `import` dedups by module name,
  first load wins — two versions of the same module cannot coexist in
  one session.
- **The boot set is unpinnable.** Modules loaded by the boot closure
  are pre-registered in the loaded-module registry, so an `import` of
  them is a no-op before any search root is consulted. An overlay copy
  of a boot module is ignored by construction; pinning the platform
  itself means running a different boot entry, not overlaying files.

`make check-pin` smokes all of this end to end (overlay resolution,
root precedence, the unpinnable core, the closed vocabulary,
`--no-pin`, the boot+overlay composition, and both pairing guards).

### Bootstrap Sequence

The bootstrap loader `lib/x-core.x` loads modules in a specific order:

1. **Boot phase** — Loads the boot layer via raw `include`: two repo contracts (`engine/tools/contract/base-paths.x`, `engine/tools/contract/obj-layout.x`) and the seven `lib/x/boot/` files (`registry.x`, `operatives.x`, `data.x`, `reflect.x`, `printer.x`, `string.x`, `module.x`). These establish the catalogue, the object layout, printing, and the minimum needed for `provide`/`import` to work.

2. **Pre-registration** — Every library path x-core loads (all its raw `include`s, the boot files, and `lib/x-core.x` itself) is pre-registered in the include-list, so `import` calls within those modules are no-ops (the paths are already marked as "included"). Raw `include` does not register a path, so this parallel list is the registration; `make check-boot-order` enforces that the two stay in sync.

3. **Module loading** — Each module is loaded via `include` in dependency order. Modules use `import` for their own dependencies (which resolve as no-ops due to pre-registration) and `provide` at the bottom to register their exports.

This pre-registration pattern is also used by the dialect bodies (`lib/x/boot/xenon.x`, `lib/x/boot/radon.x`) to register their additional modules before loading them.

### Discovery

List all registered modules at the REPL:

```x-repl
> (modules)
```

This prints every registered module, with a `[loaded]` mark beside those the
running session has.

Look up documentation for a specific function:

```x-repl
> (help 'map)
```

### Writing a Module

A typical module file:

```x
; my-module.x -- Description of what it does
;
; Requires: list.x (map, filter)

(import x/core/list)

(doc (def my-function
  (fn (_ x y)
    (map (fn (_ a) (+ a y)) x)))
  (param x LIST "Input list")
  (param y INTEGER "Value to add")
  (returns LIST "List with y added to each element")
  "Add y to every element of x.")

(provide x/my-module my-function)
```

Key conventions:
- Comment at the top naming the file and its dependencies
- `import` dependencies before use
- Every `fn` receives itself as argument 0 — write `(fn (_ a) ...)` (or name
  it `self` for recursion). Omitting the self slot does not error: the
  arguments shift by one and the function silently computes garbage.
- Wrap definitions in `(doc ...)` for automatic documentation generation
- `provide` at the bottom listing all public exports
