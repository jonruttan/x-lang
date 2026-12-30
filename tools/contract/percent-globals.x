; percent-globals.x -- the %-global budget, per file: (file "PATH" COUNT)
; May only shrink (tools/check/percent-globals.sh).  A file absent here
; has budget 0.  The composed alternative: home helpers as %-statics on
; the module's class (classes are namespaces; pin.x is the worked
; example -- 100 globals homed to 1).
;
; Scope is lib/ + apps/ + tools/ (#304): a tool script co-loads with the
; library, so its globals share the env.  Counting is form-accurate
; (tools/check/defs.awk), which sees two patterns a line grep does not --
; (doc (def %name ...)), and defs directly inside a top-level (do ...),
; which is how tool scripts are written.
;
; A scoped module -- a file whose first form is (module NAME) -- carries no
; row (x-lang#719, step 5).  Its top-level defs bind in its own environment,
; so its %-names never reach the global tree this budget protects; what it
; provides does, and provide refuses a second owner.  Thirty-seven rows, 427
; names, retired when this took effect.
;
; Hot-path rows stand on measured de-dispatch grounds (8-30x class call
; overhead): sha256*, asm*, compile*, boot/*, and (#334: 15x on the fnv
; byte loop, 2x on dict ops, benchmarked) type/dict + type/hash, and
; (#335: cached int %// on the random draw loop, port math, and the
; per-expression gc tick) num/random + sys/socket + tool/asm-compile,
; and (#307: the sugar-fold cell reads per printed node) tool/fmt, and
; tool/highlight, whose whole body is a per-byte scan: routing it through
; the class doors (Str8 ref / Char =?) and the numeric tower costs ~10x the
; resident memory of the cached byte prims -- 4KB of source wants ~2.5GB,
; and on byte-ref it peaks ~290MB above boot.  %hl-depth, the per-line
; paren scan that tells a transcript's continuation lines from its
; results, is the same inner loop on the same grounds.  type/dict,
; type/hash, num/random, sys/socket and tool/highlight are scoped now and
; carry no row; the grounds still explain why their helpers are %-private
; defs rather than class statics.
;
; The type/class.x row grows during the object-model v2 arc: the dispatch
; engine's own helpers are the measured hot path (8-30x, #332) the
; exception above exists for, and each growth step is one warm-path
; helper, named per commit.
; Grew by one for %sug-hint, and this one is NOT a hot-path helper -- it
; is the did-you-mean suffix on a failed dispatch, cold by construction,
; reached only on the way to raising.  It takes a row because BOTH error
; sites need it (%dispatch-miss and the two call handlers), and its own
; six helpers are nested inside it rather than spent as rows.
; boot/printer.x is 8: the file evaluates its body in an environment of its
; own, a child of the root made with pair, so its helpers bind there.  The
; count is %apply and the seven % names it binds in the root from inside.
; core/logic.x grew by one, 1 -> 2, for %equal? -- the library's own handle on
; structural equality, shared by six seats in four files (type/dict, type/list
; x4, type/assoc, type/record).  One row rather than four private captures,
; because it is one fact: `equal?` is a bare global, a lang bundle may rebind
; it, and a container that reads the name answers a different question for the
; rest of the session without failing.
; doc-gen grew by one for %doc-vis-note, shared by the method and field
; emitters when an entry comes out of a (private ...) or (protected ...)
; block: inlining it instead would duplicate the visibility wording at both call
; sites, which is how the two drift.
; tool/lint.x grew by fourteen, 69 -> 83, for the multi-way ladder check
; (docs/code-quality.md 1.1): %ladder-at/-lit-label/-cmp?/-pair/-cmp-test/
; -test/-run/-best/-note!/-skip?/-walk, the two thresholds, and
; %lint-ladder-scan; then by five more, 83 -> 88, for the depth check
; (1.3): %depth-nodes-of/-elems, its two thresholds, and %lint-depth-scan.
; These are WALK CORE, not cold analysis: both walks visit every node of
; every def body, exactly the ground on which the file's existing per-form
; walk stays off the Lint class (see the class comment there, and #344 --
; the linter's own Dict-vs-alist ruling, lost on value-call dispatch).
; Homing them as %-statics would put a class send on each node of the walk.
; Then by one, 88 -> 89, for %lint-write: the catalogue door the walk writes
; through, fetched at load as %write-to-str and %cvt beside it are.  It is read
; once per node of the same walk, so homing it on the class would add a send to
; every node of every file.
; tool/lint.x grew by six, 84 -> 90, for its name sets: %name-slots,
; %name-slot, %name-set-add! and %name-set-has?, and the two sets the walk
; asks, %lint-uses-set and %lint-sibling-set.  They are asked at every symbol
; and every form's head, the same walk-core ground as the ladder and depth
; helpers above; the set made once a file or a class, %name-set-of, is homed
; on the class.
; platform/syscall.x grew by two for %declared-os and %declared-arch: the engine's
; BUILD now declares its os and arch, and the triple parse became the fallback for
; an engine that could not establish them.  Boot-constrained like the rest of that
; file -- it loads mid-x-core, before the class machinery that would home them.
; Logo's rows left with the bundle (x-logo).  The pattern they recorded still
; applies: an app root re-derived per module, and guessed a third way as a
; cwd-relative literal, resolves only from the repo root and breaks in an
; installed tree.  One name in the entry is the fix.
;
; The bundle needs even that one no longer: x/sys/bundle answers (Bundle root ...) for it
; (tools/contract/seam.x), so the fact is stated once by the only thing that
; knows it rather than derived once by the file most likely to be moved.  A
; budget row is a ratchet on a repo's own inventory; a lang in its own
; repository ratchets its own.
; Everything else is unhomed inventory awaiting the pin.x treatment.
; boot/tower-compiled.x grew from 17 to 18 for %dec-analyse-interp, the sixth
; tower stage's interpreted analyser twin -- one per stage is what this file
; IS, and the twin is not optional: the decimal analyser is PUSHED rather than
; swapped, so an engine with no C headers has nothing to fall back to unless
; the fallback is written here beside the compiled form it must agree with.
; num/decimal.x arrives at 72, ABOVE float's 60, and the difference between
; the two files is where the mathematics lives.  Float's twenty math methods
; are each one dlsym: libm computes in doubles, so the module is a door.
; There is no libm for a 34-digit decimal, so decimal.x carries the
; arithmetic itself -- the series for ln/exp/log10, their shared atanh, the
; ln 10 they ride on and its cache, the fixed-point scaling the series run
; in, and the working-precision plumbing that keeps guard digits out of the
; caller's answer.  Those are the rows float does not have to pay for, and
; four of them (bite, bite-div, drop, to-fx) are the measured 75x: they are
; what makes a power-of-ten division take bigint's single-limb fast path.  The rest stands on the same measured grounds
; bigint's 60 does: significand arithmetic and eleven analyser states are the
; reader's and the tower's hot paths, and class dispatch costs 8-30x there
; (the three hex states -- base, xfirst, xdigits -- joined for #507).
; Rows 61-63 are the #584 guard: %big-mixed-check raises the lattice's
; teaching error where the C arbitration would fall through to
; payload-word reads (an undeclared typed pair with handlers on both
; sides), and %type-from-cell/%type-ops-cell are its cached catalogue
; accessors, per the file's own fetch-and-cache convention.  Row 64 is
; %would-overflow-sub? from the exactness arc (208578f9): a direct
; subtract predicate, because add?-of-negation wraps for b = LONG_MIN.
; core/list.x grew 19 to 21 for %map1-go and %rev-onto (029e9169): the
; non-tail %map1 put one C eval frame group per element and overflowed
; the C stack at 16K+ elements; the tail loop and its shared
; reverse-prepend are boot-layer by necessity -- list.x loads before the
; class machinery that would home them.  21 to 23 is %i-empty?/%i-next
; (x-lang#719, step 4): the drain in %as-list read those two from
; x/type/iter, and a module's names are its own, so list.x fetches the
; same two catalogue doors itself.  The root loses more than it gains when
; iter is scoped and its copies leave the root with it.
; What is NOT here is the point -- the text scanners (find, find-exp,
; parse-exp, digits) and the printer's zero/scientific helpers are LOCAL defs
; inside the two functions that use them, because a parse-local helper has no
; business in a flat global namespace.  #550.

; State images.  lib/img.x is the loader's dialect, function-only by design:
; it declares the engine's type unit labels and rebuilds an image on a base with no
; class system at all, so there is no class to home anything on, and its 36 are
; the dialect's whole surface.  lib/x/type/unit-label-rows.x (2) is the rows that
; dialect and lib/x/type/type.x (3) both read -- data by design -- and the three
; in type.x are the per-base unit-label declaration that runs at boot, before Type
; could hold it.  boot/reflect.x grows by two for %image-recache-hooks and
; %image-recache!: the list a module adds its address-recomputing thunk to, and
; the call the loader makes last; boot-level because reflect.x is where the
; first cached address is made.  A third, %image-transients, names the
; globals an image cannot carry at all -- num/float.x's libm handle and the
; eighteen pointers resolved through it, which register themselves as they
; are made: float.x rises by two for %libm-open, %libm-rows, %libm-make
; and %libm-fn against the two factories they replace.  The
; six tools/dev/image-*.x rows are the writer, loader, walk, naming,
; foreign-pointer and inspector scripts, written in the tool-script pattern;
; the writer co-loads with helium, the loader with nothing at all (it runs
; on img).  They are inventory awaiting the pin.x treatment, entered at
; their counts so the ratchet holds them from here.
(file "lib/img.x" 36)
(file "lib/x/boot/data.x" 17)   ; +3 %data-int+ %data-int* %data-off-1: the slot formula's integer doors and the rest slot's hoisted offset, off the tower's + and * on every slot access
(file "lib/x/boot/engine.x" 2)
(file "lib/x/boot/module.x" 71)   ; +1 for %module-read-from: the push of a descriptor onto the base's input stack, taken out of include's loader so Reader (x/reader/reader) pushes through the same function;+18 for scoped modules (x-lang#719): env/owner registries, provide/import doors, the header, its reader and the amalgam markers; +3 for the program environment: %module-program-env, %module-top?, %module-program! -- boot code, no class to home them on
(file "lib/x/boot/operatives.x" 1)   ; %root-def!: a boot file that evaluates its body in an environment of its own binds with it the names other files read
(file "lib/x/boot/printer.x" 8)    ; %apply, and seven the file binds in the root from inside its own environment: %print-sink for a lang's ports, six for the printer and state image specs
(file "lib/x/boot/reflect.x" 17)   ; %apply, %ptr->obj, and fifteen the file binds in the root from inside its own environment: the names the boot files after it, the image tools, lib/x/type and the specs read
(file "lib/x/boot/registry.x" 8)
(file "lib/x/boot/string.x" 25)
; tower-compiled.x rose 18 to 20 for %tower-jit? and %tower-asm: the burst
; moved off the cc lane onto the engine's own JIT (compile-asm), and the
; probe + per-site helper are the whole seam.
; tower-compiled.x rose 20 to 24 for the compiled delimiter hook: the cell
; accessor %type-delimit-cell, the compiled twin %c-macro-delimit, the
; symbol delimit list %sym-delimit-list, and the by-identity swap
; %tower-swap-delimit! -- the same de-dispatch grounds as the analyser burst
; beside it (the hook runs per source character).
; tower-compiled.x rose 24 to 38 for the analyser STATES.  Compiling only the
; entry tests left every state they hand off to interpreted, and those run once
; per CHARACTER for six competing numeric types; the states are compiled here
; now, each keeping a named interpreted twin (%float-frac-interp and its
; siblings) because %tower-asm's whole contract is that any rung may drop to
; the one below -- a twin per state is what "always correct, never raises"
; costs -- plus %tower-asm-only, the ladder without its middle rung.
; ...and 29 to 38 for the rest of the analyser states -- rational, complex and
; decimal joining float.  Each keeps a named interpreted twin, because
; %tower-asm-only's contract is that the rung below is always available.
; tower-compiled.x rose 38 to 55 for the JIT SITES: every compile is recorded
; (what it displaced, where it went, how to make it again) so a state image
; can put the interpreted twins back before the write and compile anew after
; the load -- the two walks and the record are boot-level state with no
; class to live in, since the file runs before any module could hold them.
; tower-compiled.x fell 55 to 53 when the float states became a module's own
; (x-lang#719): the four interpreted twins it named are the module's bindings
; before their compiles, read through the module's frame; and to 47 when the
; rational, complex and decimal states followed.
; tower-compiled.x fell 47 to 36 when the list of what it compiled moved to
; x/tool/compiled: the list, its accessors and the two walks are the
; module's, and the tower keeps the ladders, the probe and the three states
; its entries take.
; boot/compiler.x took 25 of tower-compiled.x's 36 when the compiler half
; became a file of its own; tower-compiled.x keeps 11 and two type aliases.
(file "lib/x/boot/compiler.x" 25)
(file "lib/x/boot/tower-compiled.x" 13)
; codec/sha256.x grew by one, 32 -> 33, for %cvt: the catalogue converter it read
; from the root while x/sys/posix bound it there.  posix is scoped, and under
; the plain x dialect nothing else binds it (x-lang#719, step 4).
(file "lib/x/codec/sha256.x" 26)
(file "lib/x/core/alist.x" 12)
(file "lib/x/core/arithmetic.x" 15)
(file "lib/x/core/boolean.x" 3)
(file "lib/x/core/control.x" 2)
(file "lib/x/core/list.x" 23)
(file "lib/x/core/logic.x" 1)
(file "lib/x/core/predicates.x" 12)
(file "lib/x/core/syntax.x" 2)
(file "lib/x/doc/doc.x" 73)
(file "lib/x/num/tower.x" 7)
(file "lib/x/platform/socket.x" 1)
; intrinsics.x rose 5 to 8 for the label channel: %score-label-cell (the raw
; door to the cell the engine hangs off the score), %score-label! (the
; analyser's end) and %read-label (the reader's end) -- per-token intrinsics on
; the analyser protocol, the same grounds as %score-set beside them
; (reader/analyser.x: class dispatch allocates mid-reader-callback).
(file "lib/x/reader/intrinsics.x" 7)
(file "lib/x/repl/banner.x" 4)
; Grew by one for %repl-platform-repl: the identity anchor that lets two
; installers over `repl` -- a lang's reader and the line editor -- tell
; whose it currently is.  Not a hot-path helper; a one-word fact that has
; to live beside the definition it names.
; Grew by one for %repl-paint, the third REPL customisation point beside
; %repl-prompt and %repl-print.  A hook, not a helper: colouring is the one
; part of a session that is about the LANGUAGE, so it has to be a name a lang
; can set, and it belongs beside the two it is a sibling of.
; loop.x grew by one for %repl-marks, the fourth customisation point: which
; parens to highlight is a fact about the language, like which colour they get.
; loop.x grew by three for %repl-prompt-more, %repl-complete and
; %repl-eval-line, the rest of what a lang's prompt is: the continuation
; prompt, Tab's candidate source and what a finished line means.  Seams, not
; helpers, on the grounds %repl-paint's row states, and the last is what lets
; a lang keep the line editor instead of replacing the loop.  x/repl/lang
; bundles the seven as a named lang.
; loop.x grew by one for %repl-eval-input: what the reader's input means
; read to its end, for a caller that holds a source and no prompt.  A seam
; on the same grounds, and beside %repl-eval-line because a lang answers the
; two together.
(file "lib/x/repl/loop.x" 15)
(file "lib/x/sys/pact.x" 12)
; asm-cache.x is a new file and 60 is nearly all DOORS: ~20 prim-refs and 10
; dlsym'd libc entries, fetched once at load because this module may not walk
; bytes and every catalogue dispatch or symbol lookup on its path is a cost per
; site.  The rest are the format's own constants (magic, labels, strides) and
; the parse and store helpers.  A class here would be a door per call on the
; one lane where that is exactly what must not happen (x-lang#590).  The rest
; are the size cap and the stand-aside seam -- the two reasons this module
; declines an expression rather than keying it.
; asm-compile.x rose 63 to 64 for %jit-addr-optional: an OPTIONAL JIT
; trampoline (jit_buffer_last_char, newer than the core set) resolves through
; it WITHOUT recording a miss, so an older engine that lacks only that symbol
; still compiles everything else (the numeric analysers) rather than tripping
; the whole-runtime "JIT unavailable" refusal.
; asm-compile.x rose 64 to 66 for %asm-object-params and %asm-memq: in
; analyser mode the tokenizer protocol fixes the leading params as OBJECTS
; (buffer, score), and the loader/self-call marshalling both have to know
; which positions those are -- boxing or unboxing one is a segfault.
; asm-compile.x rose 66 to 70 for the relocation seam: %jit-symbol-names and
; %jit-name-of (an address cannot name itself in another process -- a record
; must carry the dlsym SYMBOL), plus %asm-last-relocs / %asm-last-size, the
; facts about freshly emitted code that a byte cache needs and that the
; assembler object -- which compile-asm does not return -- would otherwise
; take to the grave.
; asm-compile.x fell 70 to 69: %asm-last-relocs / %asm-last-size moved to asm.x
; (a warm byte cache never loads this file, and the loader publishes them too),
; and %asm-compile-fresh arrived -- this file is now the MISS path under the
; cache door in asm-cache.x, not the public entry.
; asm-compile.x rose 68 to 79 for calling something OTHER than itself
; (#603, #604).  The lane had one call layout -- the self-call -- and now has
; three, so the shared parts are named rather than nested inside one
; definition: %asm-emit-arg-list! and %asm-arg-is-object? (the marshalling
; both share), %asm-emit-call-result! (the unbox-only-for-an-integer-function
; rule, at two call sites), %asm-compile-self-call and
; %asm-compile-callable-call (the two layouts), %asm-form-name (a rejected head
; is not always a symbol), %asm-fvar-callable? plus %asm-type-of and
; %asm-prim-type (deciding at GENERATION whether a named fvar can be called),
; %jit-call-value (the new trampoline) and %asm-analyser? (the calling world,
; declared now instead of inferred from whether fvars are present).
; asm-compile.x rose 79 to 81 for the label channel: %jit-score-label (the
; optional trampoline binding, the %jit-buffer-last-char pattern) and
; %asm-compile-score-label (its emitter, the %asm-compile-score-set pattern).
; asm-compile.x rose 81 to 82 for %asm-check-int-operands, the %sug-hint pattern:
; it takes a row because both sites that put two operands in registers need it
; -- the call emitter, and the comparison an `if` test folds into its branch,
; which does not reach that emitter -- and two inlined copies of the rule drift.
; It rejects an object param used as a number in analyser mode, which compiled
; to a wrong answer.  Its op set is a literal inside it rather than a second
; row, and asm-cache.x spends none: the codegen epoch in its key is a literal
; in %asm-cache-identity.
; asm.x rose 37 to 38 for %ptr-ref: the relocator reads a site back (the
; ARM64 MOVZ carries the destination register) rather than making every
; relocation record carry one.
; asm.x rose 38 to 41 for %asm-last-relocs / %asm-last-size / %asm-last-buf,
; the facts about the most recently produced native function.  They started in
; asm-compile.x, which is the wrong home once there are TWO producers: a hit in
; the byte cache never loads that file, and nothing reading these should have
; to know which path ran.
; asm.x fell 43 to 15 when the buffers, the relocator and the slots the JIT
; fills moved to asm-code.x, which the byte cache loads without the encoder.
(file "lib/x/tool/asm.x" 13)
; asm-code.x is asm.x's buffer half: the 28 names that moved from it, the two
; relocators that moved from the backends, and %asm-reloc, the host's
; relocator, which a buffer poured from the cache reads without the backend;
; and %asm-emit, the slot asm.x fills so that calling an assembler emits.
; asm-code.x rose 22 to 23 for %arm32-reloc, the third backend's relocator:
; MOVW and MOVT, sixteen bits each, the register read back from the MOVW.
(file "lib/x/tool/asm-code.x" 23)
; arm64.x rose 8 to 9 for %arm64-reloc: re-encoding a 64-bit immediate is
; per-backend work (MOVZ + 3x MOVK, sixteen bits to a word).
; arm64.x fell 9 to 8 when %arm64-reloc moved to asm-code.x.
(file "lib/x/tool/asm/arm64.x" 6)
(file "lib/x/tool/asm/arm32.x" 6)
; x86_64.x rose 23 to 24 for %x86_64-reloc: the same operation, one flat
; 8-byte store after the two opcode bytes.
; x86_64.x rose 24 to 25 for %x86-float: the scalar double instructions (SSE2),
; which float.x's stubs emit now that the engine does no floating point.
; One lowering for the ten forms, its helpers bound inside it; arm64 needs
; no row, its forms being table words and one dispatch clause.
; x86_64.x fell 25 to 24 when %x86_64-reloc moved to asm-code.x.
(file "lib/x/tool/asm/x86_64.x" 23)
; compile.x rose 25 to 26 for %compile-cache-identity: the engine-and-machine
; half of the cache key, held apart from the expression so the pairing can be
; named and asserted (#590 -- a key without engine identity served
; ABI-stale objects that silently misread numbers).
; emit.x rose 54 to 57 for the CHARACTER write handler: the type handle,
; the char->int door, and the writer itself -- one emitter, the
; same standing the int and symbol writers have.
; image/name.x and image/walk.x came from tools/dev/image-name.x (26) and
; tools/dev/image-walk.x (50).  What is left is what no other file reads;
; their exports are bare names.  Both are unscoped, the walk being per object.
(file "lib/x/tool/image/name.x" 14)
(file "lib/x/tool/image/walk.x" 17)
(file "lib/x/tool/lint.x" 90)
; class.x fell 91 to 89: its two exported hooks, class-call-handler and
; bind-call-over!, are bare names now (x-lang#719, the last %-named exports).
; class.x grew by one, 89 -> 90, for %tab-handler-cell: the base's
; error-handler cell, which %tab-find! empties around its three writes so that
; a STOP cannot fall between them; resolved once rather than walked to on
; every move.
; class.x rose 82 to 84 for %class-pair-type and %class-sym-type: the send
; paths test types with the type? door, not pair? and symbol? (7 objects a
; call), and a static send fell from 88 objects to 54.
; class.x rose 84 to 88 for an instance's fields held in slots: %slots-type,
; the slots' type; %slot-of, a field's slot from the constructor order;
; %field-get and %field-put!, the access by a name known only at run time;
; and %slot-put!, the write a method's (set-field! 'name v) becomes.
; %obj-box went with the box.  The last three are named from inside method
; bodies, which run in the caller's module, so they cannot be scoped.
(file "lib/x/type/class.x" 88)   ; +1 %apply: the dispatcher applies resolved methods and displaced C handler atoms through the engine's apply
(file "lib/x/type/unit-label-rows.x" 2)
(file "tools/check/boot-order.x" 33)
(file "tools/check/dialect-cover.x" 9)
(file "tools/check/doc-forms.x" 5)
(file "tools/check/doctest.x" 15)
(file "tools/contract/bare-globals.x" 1)
(file "tools/contract/conformance-covered.x" 1)
(file "tools/contract/constraints.x" 1)
(file "tools/contract/features.x" 5)
(file "tools/contract/requires.x" 1)
(file "tools/dev/bench-sha256.x" 75)
(file "tools/dev/cov-report.x" 5)
(file "tools/dev/cov.x" 9)
(file "tools/dev/doc-index.x" 10)
(file "tools/dev/doc.x" 4)
(file "tools/dev/fmt.x" 10)
(file "tools/dev/highlight.x" 7)
(file "tools/dev/image-foreign.x" 7)
(file "tools/dev/image-read.x" 57)
(file "tools/dev/image-write.x" 97)
(file "tools/dev/lint.x" 15)
(file "tools/fuzz/diff-gen.x" 18)
