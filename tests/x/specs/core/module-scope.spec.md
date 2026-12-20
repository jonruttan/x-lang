# @weight 2
# Module scope: a scoped module is an environment of its own

A file whose first form, after its comment banner, is `(module NAME)` is
evaluated in a child of the root: its top-level definitions are private to it, `provide` is the only
door out, and a selective `import` is the door in. Of its exports, only a
class and a name its provide marks `(global NAME)` are also bound in the
root; any other export is reached with a selective import. The cases share
one session, so each selective import below is made inside a `fn`, whose
frame it binds, and never at the top, which is the root. The rules for every
name conflict the doors can meet are in
[docs/modules.md](../../../../docs/modules.md#module-scope). The fixtures live
under `tests/x/fixtures/modscope`.

## a scoped module keeps its private names

### a plain export is not bound in the root; a selective import binds it

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import scoped/alpha)
    (list (guard (_ 'unbound) (alpha-twice 1))
          ((fn (_) (import scoped/alpha alpha-twice) (alpha-twice 1)))
          (guard (_ 'hidden) %helper)))
```
---
    ('unbound 3 'hidden)

### a private name is reached by the exports that close over it

```x
(do (import-path! "tests/x/fixtures/modscope")
    ((fn (_) (import scoped/alpha alpha-bump)
       (list (alpha-bump) (alpha-bump) (guard (_ 'hidden) %state)))))
```
---
    (1 2 'hidden)

### a class the module exports is bound in the root

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import scoped/alpha)
    (Alpha twice 5))
```
---
    7

### a doc form inside the module documents the export

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import scoped/alpha)
    (%doc-commit!)
    (not (null? (%doc-lookup 'alpha-twice))))
```
---
    #t

## private against private is not a conflict

### two scoped modules define the same private name and each keeps its own

```x
(do (import-path! "tests/x/fixtures/modscope")
    ((fn (_) (import scoped/alpha alpha-twice) (import scoped/beta beta-tenfold)
       (list (alpha-twice 1) (beta-tenfold 3)))))
```
---
    (3 30)

## export against export: one owner per name in the root

### a second module exporting a class another owns is refused, naming both

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import scoped/alpha)
    (guard (e e) (import scoped/gamma)))
```
---
    "provide: scoped/gamma exports Alpha, owned by scoped/alpha"

### the refused module leaves the owner's binding as it was

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import scoped/alpha)
    (guard (e ()) (import scoped/gamma))
    (Alpha twice 1))
```
---
    3

### two modules may export the same plain name: an import names the module

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import scoped/alpha)
    (import scoped/theta)
    ((fn (_) (import scoped/alpha alpha-twice) (import scoped/theta (alpha-twice theta-twice))
       (list (alpha-twice 1) (theta-twice 1)))))
```
---
    (3 100)

## what reaches the root

### an export marked (global NAME) is bound in the root, a plain one is not

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import scoped/marks)
    (list (marks-six) (guard (_ 'unbound) (marks-plain))
          ((fn (_) (import scoped/marks marks-plain) (marks-plain)))))
```
---
    (6 'unbound 60)

### a class marked (own NAME) stays its module's, and the root keeps the other's

`scoped/alpha` and `scoped/kept` each define a class `Alpha`. Alpha's
`twice` adds two; kept's doubles.

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import scoped/alpha)
    (import scoped/kept)
    (list (Alpha twice 1)
          ((fn (_) (import scoped/kept Alpha) (Alpha twice 1)))
          (Alpha twice 1)))
```
---
    (3 2 3)

### the class marked (own NAME) may load first

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import scoped/kept)
    (import scoped/alpha)
    (list (Alpha twice 1)
          ((fn (_) (import scoped/kept Alpha) (Alpha twice 1)))))
```
---
    (3 2)

### (own NAME) in a file with no (module) header is refused

```x
(do (import-path! "tests/x/fixtures/modscope")
    (guard (e e) (import scoped/ownless)))
```
---
    "provide: scoped/ownless marks (own ownless-name), and has no (module) header"

### an export that is not a name, (global name) or (own name) is refused

```x
(do (import-path! "tests/x/fixtures/modscope")
    (guard (e e) (import scoped/badmark)))
```
---
    "provide: scoped/badmark: an export is a name, (global name) or (own name)"

## the header names the module

### a file headed with another module's name is refused

```x
(do (import-path! "tests/x/fixtures/modscope")
    (guard (e e) (import scoped/delta)))
```
---
    "import: scoped/delta is headed (module scoped/epsilon)"

### a file with no header loads in the root as before

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import scoped/plain)
    (list (plain-seven) %plain-helper))
```
---
    (7 7)

### the header may follow the file's comment banner, however long

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import scoped/banner)
    ((fn (_) (import scoped/banner banner-five)
       (list (banner-five) (guard (_ 'hidden) %secret)))))
```
---
    (5 'hidden)

### a file with no header may provide ahead of its definitions

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import scoped/early)
    (early-nine))
```
---
    9

### a scoped module that provides a name it does not define is refused

```x
(do (import-path! "tests/x/fixtures/modscope")
    (guard (e e) (import scoped/zeta)))
```
---
    "provide: scoped/zeta exports zeta-two, which it does not define"

## a scoped file is read by its header

`import` names the module it is loading, and the file's `(module NAME)`
header reads the rest of the file with the reader, one form at a time, into
the module's environment. Each form carries the file and its line, and is
read after the forms before it have run.

### a form that fails while a scoped module loads reports the module's file and line

```x
(do (import-path! "tests/x/fixtures/modscope")
    (guard (_ (list (Str8 ends? "scoped/broken.x" ((prim-ref (lit io) (lit error-file))))
                    ((prim-ref (lit io) (lit error-line)))))
      (import scoped/broken)))
```
---
    (#t 4)

### a form reads the forms after it, since the file is read one form at a time

```x
(do (import-path! "tests/x/fixtures/modscope")
    ((fn (_) (import scoped/reads reads-next) reads-next)))
```
---
    (1 2 3)

### a literal () is a form like any other, and the module goes on after it

```x
(do (import-path! "tests/x/fixtures/modscope")
    ((fn (_) (import scoped/unit unit-reads)
       (list (unit-reads) (guard (_ 'hidden) %unit-after)))))
```
---
    (2 'hidden)

## a scoped file loaded by path

`include` and `include-once` name no module, so a header under either takes
whatever module the file names. This is how the boot files load. A module
loaded by path is not marked loaded under its name, so these cases reach a
plain export through the module's environment, `(module NAME)`.

### a scoped file included once keeps its private names and exports the rest

```x
(do (include-once "tests/x/fixtures/modscope/scoped/once.x")
    (list ((eval (lit once-seven) (module scoped/once))) (guard (_ 'hidden) %once-secret)
          (guard (_ 'unbound) (once-seven))))
```
---
    (7 'hidden 'unbound)

### a scoped file loaded by a plain include keeps its private names too

```x
(do (include "tests/x/fixtures/modscope/scoped/plainly.x")
    (list ((eval (lit plainly-eleven) (module scoped/plainly))) (guard (_ 'hidden) %plainly-secret)))
```
---
    (11 'hidden)

### the module an import names is not asked of the files that file loads

An import names the module its own file must be headed with. A file that
file loads by path is whatever module it names, which is how
`x/boot/tower-compiled` loads `x/type/hash`.

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import host)
    (list (host-thirteen) (guard (_ 'hidden) %hosted-secret)))
```
---
    (13 'hidden)

## the module form denotes the module's environment

### a scoped module can name its own environment

```x
(do (import-path! "tests/x/fixtures/modscope")
    ((fn (_) (import scoped/alpha alpha-self) (eq? (alpha-self) (module scoped/alpha)))))
```
---
    #t

### the environment is a pair whose parent is the root

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import scoped/alpha)
    (null? (rest (rest (module scoped/alpha)))))
```
---
    #t

### a module that is not loaded is an error

```x
(guard (e e) (module scoped/nowhere))
```
---
    "module: not loaded: scoped/nowhere"

## a module in several files

An included file's forms are evaluated where the include stands. From a
scoped module's file that is the module, so a module may be written in
several files: its own file includes the others, each headed with the
module's name or with none, and they share its private names. A file headed
with a loaded module's name joins it from wherever it is loaded, and a
module's file loaded again by path reloads it in place.

### a file the module includes is the module's, headed with its name or not

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import scoped/whole)
    ((fn (_) (import scoped/whole whole-step! whole-read whole-plain)
       (list (whole-step!) (whole-step!) (whole-read) (whole-plain)
             (eval (lit %step-by) (module scoped/whole))
             (guard (_ 'hidden) %count) (guard (_ 'hidden) %step-by) (guard (_ 'hidden) %plain-secret)))))
```
---
    (1 2 2 7 1 'hidden 'hidden 'hidden)

### a file headed with a loaded module's name joins it from wherever it is loaded

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import scoped/whole)
    (include-once "tests/x/fixtures/modscope/scoped/whole-more.x")
    (list ((eval (lit whole-more) (module scoped/whole))) (guard (_ 'unbound) (whole-more))))
```
---
    (20 'unbound)

### a module's other file is not a module: an import of it is refused, naming both

```x
(do (import-path! "tests/x/fixtures/modscope")
    (guard (e e) (import scoped/whole-step)))
```
---
    "import: scoped/whole-step is headed (module scoped/whole)"

### a module's file loaded again by path reloads it in place

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import scoped/whole)
    (def %before (module scoped/whole))
    (include "tests/x/fixtures/modscope/scoped/whole.x")
    (list (same? %before (module scoped/whole)) ((eval (lit whole-read) (module scoped/whole)))))
```
---
    (#t 0)

### an include inside a function is evaluated in its frame

```x
(do (def %f (fn (_) (include "tests/x/fixtures/modscope/scoped/whole-plain.x") (guard (_ 'none) whole-plain)))
    (list (null? (%f)) (guard (_ 'unbound) whole-plain)))
```
---
    (#f 'unbound)

## a lang may wrap include

`import`, `include-once` and `import-version` load each file through the
`include` binding, so a wrapper a lang sets on it sees every load. The
wrapper is called with the path alone; where the file loads, and the module
its header must name, reach the loader without it.

### an import goes through a wrapper on include, and each file loads where it belongs

```x
(do (import-path! "tests/x/fixtures/modscope")
    (def %seen ())
    (def %include-before-count include)
    (set! include (fn (_ path) (set! %seen (pair path %seen)) (%include-before-count path)))
    (def %loaded (guard (e e) (import scoped/wrapped wrapped-four)))
    (set! include %include-before-count)
    (list (pair? (rest %seen)) (null? (rest (rest %seen)))
          (wrapped-four) (guard (_ 'hidden) %wrapped-secret)))
```
---
    (#t #t 4 'hidden)

### the module an import names reaches the header through a one-argument wrapper

```x
(do (import-path! "tests/x/fixtures/modscope")
    (def %include-before-header include)
    (set! include (fn (_ path) (%include-before-header path)))
    (def %refused (guard (e e) (import scoped/wrapped-other)))
    (set! include %include-before-header)
    %refused)
```
---
    "import: scoped/wrapped-other is headed (module scoped/wrapped)"

### a wrapper that answers without calling through leaves no target behind

```x
(do (def %include-before-skip include)
    (set! include (fn (_ path) ()))
    (include-once "tests/x/fixtures/modscope/scoped/../scoped/whole-plain.x")
    (set! include %include-before-skip)
    (def %f (fn (_) (include "tests/x/fixtures/modscope/scoped/whole-plain.x") (guard (_ 'none) whole-plain)))
    (list (null? (%f)) (guard (_ 'unbound) whole-plain)))
```
---
    (#f 'unbound)

## a selective import copies an export into the importer's environment

### the import binds the name where it is evaluated

```x
(do (import-path! "tests/x/fixtures/modscope")
    ((fn (_) (import scoped/beta beta-tenfold) (beta-tenfold 4))))
```
---
    40

### an alias binds the export under another name

```x
(do (import-path! "tests/x/fixtures/modscope")
    ((fn (_) (import scoped/beta (beta-tenfold tenfold)) (tenfold 5))))
```
---
    50

### the copy is the importer's: a later rebinding in the module does not reach it

The module's binding is restored so the case leaves it as it found it -- the
file's cases share one session.

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import scoped/beta)
    (def %env (module scoped/beta))
    (def %orig (eval (lit beta-tenfold) %env))
    (def %held ((fn (_) (import scoped/beta (beta-tenfold t10)) (fn (_ n) (t10 n)))))
    (eval (lit (set! beta-tenfold (fn (_ n) 0))) %env)
    (def %r (%held 6))
    (eval (list (lit set!) (lit beta-tenfold) (list (lit lit) %orig)) %env)
    %r)
```
---
    60

### importing the same export twice into one environment is a repeat

```x
(do (import-path! "tests/x/fixtures/modscope")
    ((fn (_) (import scoped/beta beta-tenfold) (import scoped/beta beta-tenfold) (beta-tenfold 1))))
```
---
    10

### a name the root binds is copied, not taken as already bound

Every frame can see a name the root binds, so a lookup would call it bound
already and make no copy. The import reads the importer's own frame instead;
the copy shadows the root's binding, and rebinding the global does not reach
it. The global is restored on the raising path too, since the file's cases
share one session.

```x
(let ((saved equal?)
      (held ((fn (_) (import x/core/logic equal?) (fn (_ a b) (equal? a b))))))
  (set! equal? eq?)
  (let ((got (guard (e (list 'raised e)) (list (equal? "a" "a") (held "a" "a")))))
    (set! equal? saved)
    got))
```
---
    (#f #t)

### a name already bound to something else in the importer is refused

```x
(do (import-path! "tests/x/fixtures/modscope")
    (import scoped/beta)
    ((fn (_) (def beta-tenfold 5) (guard (e e) (import scoped/beta beta-tenfold)))))
```
---
    "import: beta-tenfold from scoped/beta is already bound here"

### a name that is not exported is refused

```x
(do (import-path! "tests/x/fixtures/modscope")
    (guard (e e) (import scoped/beta %helper)))
```
---
    "import: symbol not exported by scoped/beta: %helper"
