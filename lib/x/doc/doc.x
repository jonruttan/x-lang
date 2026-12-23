; doc.x -- Inline documentation system for x-lang
; STRING SPELLINGS: %-private byte helpers, NOT Str8 -- doc registration RUNS
; during boot (every (doc ...) form in every boot module calls this file)
; long before str8.x loads; a class call here is an unbound-symbol boot
; death (#108 strings round, learned the hard way).
;
; Three forms — same metadata everywhere:
;
; 1. Wrapping def (library functions):
;   (doc (def name (fn (_ (param p TYPE "text") ...) body))
;     (returns TYPE "desc") (example "in" "out") (see other) "Description.")
;
; 2. Wrapping provide (module-level):
;   (doc (provide x/mod sym1 sym2 ...)
;     (note "Literal syntax: ...") (example "expr" "result") "Module desc.")
;
; 3. Bare symbol (C primitives, pre-existing bindings):
;   (doc pair "Create a new pair."
;     (param a ANY "First") (param d ANY "Second") (returns PAIR "A pair"))
;
; Metadata forms: (returns TYPE "desc"), (param name TYPE "desc"),
;   (example "input" "output"), (see name), (note "text"),
;   (known-as "other name" ...)
;
; (known-as ...) lists the other names a thing goes by -- the name another
; library or a textbook gives it.  help shows them and apropos searches
; them, so a reader who knows only the other name still finds the entry.
;
; Loaded before and/or — use nested if, not and/or/cond.

; %doc-registry-cell is set up by x-core.x before this file is loaded.

; --- Helpers ---

; Local reverse (list.x not yet loaded)
; Fetch the string prims from the catalogue (ns `str` is de-registered, R5).
(def %str-append (prim-ref (lit str) (lit append)))
(def %str->symbol (prim-ref (lit str) (lit ->sym)))
; Two-arg front for %str<? (the pure-X byte compare defined below; the body
; resolves it at call time, so definition order is fine). Was the C (str <?)
; prim, retired -- sorting help output is cold, no C residency case.
(def %str-lt (fn (_ a b) (%str<? a b 0)))
; Fetch the char/int casts from the catalogue (ns `char`/`int` utility members de-registered, R5).
(def %char->integer (prim-ref (lit char) (lit ->int)))


(def %doc-reverse
  (fn (_ lst)
    (def %rv
      (fn (self in out)
        (if (null? in) out
          (self (rest in) (pair (first in) out)))))
    (%rv lst ())))

; Local for-each (list.x not yet loaded)
(def %doc-for-each
  (fn (self f lst)
    (if (null? lst) ()
      (do (f (first lst)) (self f (rest lst))))))

; Local str-contains? (string.x not yet loaded)
(def %doc-str-contains?
  (fn (_ sub s)
    (def %sub-len (%str-length sub))
    (def %s-len (%str-length s))
    (def %go
      (fn (self i)
        (if (< %s-len (+ i %sub-len)) #f
          (if (str=? (%substring s i (+ i %sub-len)) sub) #t
            (self (+ i 1))))))
    (if (= %sub-len 0) #t (%go 0))))

; Find last string in a list
(def %doc-find-last-string
  (fn (_ lst)
    (def %go
      (fn (self remaining found)
        (if (null? remaining) found
          (if (str? (first remaining))
            (self (rest remaining) (first remaining))
            (self (rest remaining) found)))))
    (%go lst "")))

; --- Registry operations ---
; Entry: (name desc returns params examples sees notes samples known-as)
;
; example vs sample (#16): (example "in" "out") is an EXECUTABLE
; contract -- "out" is the true echo, and tools/check/doctest.x runs every
; example as a regression test. (sample "in" "prose") is an
; illustration -- side-effectful, environment-dependent, or
; prose-described -- rendered by help exactly like an example but
; never executed.

(def %doc-register!
  (fn (_ name desc returns params examples sees notes samples known-as)
    (%set-first! %doc-registry-cell
      (pair (list name desc returns params examples sees notes samples known-as)
            (first %doc-registry-cell)))))

; Shared alist lookup by eq? on first element
(def %registry-find
  (fn (_ cell name)
    (def %go
      (fn (self alist)
        (if (null? alist) ()
          (if (eq? (first (first alist)) name)
            (first alist)
            (self (rest alist))))))
    (%go (first cell))))

(def %doc-lookup (fn (_ name) (%registry-find %doc-registry-cell name)))

; --- Entry accessors ---
(def %doc-entry-name    (fn (_ e) (first e)))
(def %doc-entry-desc    (fn (_ e) (first (rest e))))
(def %doc-entry-returns (fn (_ e) (first (rest (rest e)))))
(def %doc-entry-params  (fn (_ e) (first (rest (rest (rest e))))))
(def %doc-entry-examples (fn (_ e) (first (rest (rest (rest (rest e)))))))
(def %doc-entry-sees    (fn (_ e) (first (rest (rest (rest (rest (rest e))))))))
(def %doc-entry-notes   (fn (_ e) (first (rest (rest (rest (rest (rest (rest e)))))))))
(def %doc-entry-samples (fn (_ e) (first (rest (rest (rest (rest (rest (rest (rest e))))))))))

; --- Strip param annotations from fn parameter list ---

(def %doc-params-acc (pair () ()))

; Extract (name type desc) from a (param name TYPE "desc") form.  A rest
; parameter's answer carries a fourth element, the symbol rest: its form has
; rest as a fifth element, which is how x/type/class hands on a method's
; dotted tail.
(def %doc-extract-param
  (fn (_ form)
    (def %p-name (first (rest form)))
    (def %p-type (if (null? (rest (rest form))) () (first (rest (rest form)))))
    (def %p-desc (match
                   ((null? (rest (rest form))) "")
                   ((null? (rest (rest (rest form)))) "")
                   ((str? (first (rest (rest (rest form)))))
                     (first (rest (rest (rest form)))))
                   (#t "")))
    (def %p-after (match
                    ((null? (rest (rest form))) ())
                    ((null? (rest (rest (rest form)))) ())
                    (#t (rest (rest (rest (rest form)))))))
    (if (if (null? %p-after) #f (eq? (first %p-after) (lit rest)))
      (list %p-name %p-type %p-desc (lit rest))
      (list %p-name %p-type %p-desc))))

(def %doc-strip-params
  (fn (self ps)
    (match
      ((null? ps) ())
      ((not (pair? ps)) ps)
      ; the dotted tail: a rest parameter, filed with the mark
      ((eq? (first ps) (lit param))
        (let ()  ; scoped: def in tail position would leak to global
          (def %plain (%doc-extract-param ps))
          (def %info (list (first %plain) (first (rest %plain))
                           (first (rest (rest %plain))) (lit rest)))
          (%set-first! %doc-params-acc
            (pair %info (first %doc-params-acc)))
          (first %info)))
      ((pair? (first ps))
        (if (eq? (first (first ps)) (lit param))
          (let ()
            (def %info (%doc-extract-param (first ps)))
            (%set-first! %doc-params-acc
              (pair %info (first %doc-params-acc)))
            (pair (first %info) (self (rest ps))))
          (pair (first ps) (self (rest ps)))))
      (#t (pair (first ps) (self (rest ps)))))))

; --- Process metadata sub-forms ---

(def %doc-pending-returns (pair () ()))
(def %doc-pending-examples (pair () ()))
(def %doc-pending-sees (pair () ()))
(def %doc-pending-notes (pair () ()))
(def %doc-pending-samples (pair () ()))

(def %doc-process-meta
  (fn (self forms)
    (if (null? forms) ()
      (do
        (if (pair? (first forms))
          (let ()
            (def %form (first forms))
            (def %label (first %form))
            (match
              ((eq? %label (lit returns))
                (%set-first! %doc-pending-returns
                  (list (first (rest %form))
                    (if (null? (rest (rest %form))) ""
                      (if (str? (first (rest (rest %form))))
                        (first (rest (rest %form)))
                        "")))))
              ((eq? %label (lit example))
                (%set-first! %doc-pending-examples
                  (pair (pair (first (rest %form)) (first (rest (rest %form))))
                        (first %doc-pending-examples))))
              ((eq? %label (lit sample))
                (%set-first! %doc-pending-samples
                  (pair (pair (first (rest %form)) (first (rest (rest %form))))
                        (first %doc-pending-samples))))
              ((eq? %label (lit see))
                (%set-first! %doc-pending-sees
                  (pair (first (rest %form)) (first %doc-pending-sees))))
              ((eq? %label (lit note))
                (%set-first! %doc-pending-notes
                  (pair (first (rest %form)) (first %doc-pending-notes))))
              (#t
                (if (eq? %label (lit param))
                  (%set-first! %doc-params-acc
                    (pair (%doc-extract-param %form)
                          (first %doc-params-acc))))))))
        (self (rest forms))))))

; --- Reset all pending accumulators ---
(def %doc-reset-pending!
  (fn (_ )
    (%set-first! %doc-pending-returns ())
    (%set-first! %doc-pending-examples ())
    (%set-first! %doc-pending-sees ())
    (%set-first! %doc-pending-notes ())
    (%set-first! %doc-pending-samples ())
    (%set-first! %doc-params-acc ())))

; --- Collect all pending metadata into a register call ---
; The known-as names are read from meta here: every string of every
; (known-as "name" ...) form, in the order written.
(def %doc-collect-and-register!
  (fn (_ name desc meta)
    (def %names
      (fn (self names acc)
        (if (null? names) acc
          (self (rest names)
                (if (str? (first names)) (pair (first names) acc) acc)))))
    (def %known
      (fn (self forms acc)
        (if (null? forms) (%doc-reverse acc)
          (self (rest forms)
                (if (if (pair? (first forms))
                      (eq? (first (first forms)) (lit known-as)) #f)
                  (%names (rest (first forms)) acc)
                  acc)))))
    (%doc-register! name desc
      (first %doc-pending-returns)
      (%doc-reverse (first %doc-params-acc))
      (%doc-reverse (first %doc-pending-examples))
      (%doc-reverse (first %doc-pending-sees))
      (%doc-reverse (first %doc-pending-notes))
      (%doc-reverse (first %doc-pending-samples))
      (%known meta ()))))

; --- Reconstruct fn with stripped params ---

(def %doc-strip-fn
  (fn (_ fn-form)
    (if (not (pair? fn-form)) fn-form
      (if (not (eq? (first fn-form) (lit fn))) fn-form
        (let ()
          (%set-first! %doc-params-acc ())
          (def %clean-params (%doc-strip-params (first (rest fn-form))))
          (pair (lit fn) (pair %clean-params (rest (rest fn-form)))))))))

; --- Lazy doc: stash at load, process on first help/apropos/modules ---
;
; Loading ~100 (doc ...) forms through the full metadata processor adds
; ~1s of startup. The fast path below just strips (param ...) forms from
; fn signatures (needed for the fn to actually work) and stashes the raw
; metadata. %doc-commit! walks the stash and fills the registry the first
; time anything reads it.

(def %doc-pending-cell (pair () ()))

; Fast param strip: extract just the names, skip accumulation into
; %doc-params-acc (the commit phase re-runs %doc-strip-fn to collect it).
(def %doc-strip-params-fast
  (fn (self ps)
    (match
      ((null? ps) ())
      ((not (pair? ps)) ps)
      ((eq? (first ps) (lit param)) (first (rest ps)))
      ((pair? (first ps))
        (if (eq? (first (first ps)) (lit param))
          (pair (first (rest (first ps))) (self (rest ps)))
          (pair (first ps) (self (rest ps)))))
      (#t (pair (first ps) (self (rest ps)))))))

(def %doc-strip-fn-fast
  (fn (_ fn-form)
    (if (not (pair? fn-form)) fn-form
      (if (not (eq? (first fn-form) (lit fn))) fn-form
        (pair (lit fn)
          (pair (%doc-strip-params-fast (first (rest fn-form)))
                (rest (rest fn-form))))))))

; --- Main doc operative (fast path) ---
;
; Three variants:
;   (doc (def name value) [meta...] "desc")      — wraps def
;   (doc (provide name sym...) [meta...] "desc")  — wraps provide
;   (doc name [meta...] "desc")                   — bare symbol

(def doc
  (op (def-form . %doc-meta) e
    (if (not (pair? def-form))
      ; bare symbol
      (do
        (%set-first! %doc-pending-cell
          (pair (pair (lit %bare) (pair def-form %doc-meta))
                (first %doc-pending-cell)))
        def-form)
      (if (eq? (first def-form) (lit provide))
        ; provide-wrap
        (do
          (%set-first! %doc-pending-cell
            (pair (pair (lit %provide) (pair def-form %doc-meta))
                  (first %doc-pending-cell)))
          (tail-eval def-form e))
        ; def-wrap: strip fast, stash full form for later re-strip, eval.
        ; NOTE: keep this a `do`, not a frame-introducing `let`/`let ()`, and
        ; inline name/value rather than `def`-ing them: this is an OPERATIVE
        ; whose final `tail-eval` must run in the op's own tail so it defines
        ; the symbol in the caller's env `e`.  A `let` frame here breaks that
        ; tail-eval (lib defs get mis-scoped).  Inlining keeps it leak-free.
        (do
          (%set-first! %doc-pending-cell
            (pair (pair (lit %def) (pair def-form %doc-meta))
                  (first %doc-pending-cell)))
          (tail-eval
            (list (first def-form) (first (rest def-form))
                  (%doc-strip-fn-fast (first (rest (rest def-form)))))
            e))))))

; Commit one stashed entry into the registry (reproduces original doc logic).
(def %doc-commit-entry!
  (fn (_ label form meta)
    (if (eq? label (lit %bare))
      (do
        (%doc-reset-pending!)
        (%doc-process-meta meta)
        (%doc-collect-and-register! form (%doc-find-last-string meta) meta))
    (if (eq? label (lit %provide))
      (do
        (%doc-reset-pending!)
        (%doc-process-meta meta)
        (%doc-collect-and-register! (first (rest form))
          (%doc-find-last-string meta) meta))
      ; %def
      (let ()
        (def %value (first (rest (rest form))))
        (%doc-reset-pending!)
        (%doc-process-meta meta)
        (%set-first! %doc-params-acc ())
        (%doc-strip-fn %value)
        (%doc-collect-and-register! (first (rest form))
          (%doc-find-last-string meta) meta))))))

(def %doc-commit!
  (fn (_ )
    (def %pending (first %doc-pending-cell))
    (if (null? %pending) ()
      (let ()
        (%set-first! %doc-pending-cell ())
        (def %go
          (fn (self lst)
            (if (null? lst) ()
              (let ()
                (def %e (first lst))
                (%doc-commit-entry! (first %e)
                  (first (rest %e)) (rest (rest %e)))
                (self (rest lst))))))
        ; Stash order is most-recent-first; reverse so older entries
        ; are registered first (mirrors load order).
        (%go (%doc-reverse %pending))))))

; The catalogue door to the commit, for the Doc class (x/doc/registry):
; the registry fills lazily, so every reader commits before it reads, and
; the class loads after the object system and reaches the commit through
; this door rather than through this file's private.
(prim-reg! (lit doc) (lit commit!) %doc-commit!)

; note: (note text...) -> no-op, returns nil (standalone section marker)
(def note (op %note-args _ ()))

; --- Color stubs (overridden by x/repl/ansi.x when loaded) ---

(def %c-reset "")
(def %c-bold "")
(def %c-dim "")
(def %c-name "")
(def %c-type "")
(def %c-param "")
(def %c-example "")
(def %c-error "")
(def %c-module "")

; Code highlighting stub (overridden by x/repl/ansi.x when loaded)
(def %highlight-code display)

; --- Display helpers ---

; An entry's notes, under the other names it is known as, on one line.
(def %display-notes
  (fn (_ notes known)
    (if (null? known) ()
      (do
        (display "  known as: " (first known))
        (%doc-for-each (fn (_ n) (display ", " n)) (rest known))
        (newline)))
    (%doc-for-each
      (fn (_ n) (display "  " %c-dim (Doc indent n "  ") %c-reset "\n"))
      notes)))

; A rest parameter is shown as the source writes it, after a dot.
(def %display-params
  (fn (self ps)
    (if (null? ps) ()
      (do
        (display "  " (if (null? (rest (rest (rest (first ps))))) "" ". ")
                 %c-param (first (first ps)) %c-reset)
        (if (not (null? (first (rest (first ps)))))
          (do (display " : " %c-type (first (rest (first ps))) %c-reset)))
        (if (not (str=? (first (rest (rest (first ps)))) ""))
          (do (display " -- " (Doc indent (first (rest (rest (first ps)))) "      "))))
        (newline)
        (self (rest ps))))))

(def %display-returns
  (fn (_ ret)
    (if (not (null? ret))
      (do (display "  => " %c-type (first ret) %c-reset)
          (if (not (str=? (first (rest ret)) ""))
            (do (display " -- " (Doc indent (first (rest ret)) "      "))))
          (newline)))))

(def %display-examples
  (fn (_ examples)
    (%doc-for-each
      (fn (_ ex)
        (display "  > ")
        (%highlight-code (first ex))
        ; A def's example has nothing to show after it: no arrow to nothing.
        (if (str=? (rest ex) "")
          (newline)
          (display " => " (rest ex) "\n")))
      examples)))

(def %display-sees
  (fn (_ sees)
    (%doc-for-each
      (fn (_ ref) (display "  See: " ref "\n"))
      sees)))

; Print a coloured name at an indent: `<indent>%c-name<name>%c-reset`.  name
; may be a symbol or string -- display renders either bare.  No newline, so a
; caller can append a description (%display-entry-line) or another suffix (e.g.
; modules' load status).
(def %display-name
  (fn (_ indent name)
    (display indent %c-name name %c-reset)))

; Print one "<name> -- <desc>" listing line (description omitted when empty),
; then a newline.  The single formatter every name+desc listing routes through
; -- module exports, apropos hits, class fields, the overview -- so colour and
; layout cannot drift apart between them.  A listing line shows the summary,
; the description's first paragraph; (help name) shows the whole text.
(def %display-entry-line
  (fn (_ indent name desc)
    (%display-name indent name)
    (if (not (str=? desc ""))
      (do (display " -- " (Doc summary desc))))
    (newline)))

; --- Display ---

; Find which module exports a given symbol
(def %module-for-sym
  (fn (_ sym)
    (def %has
      (fn (self lst)
        (if (null? lst) #f
          (if (eq? (first lst) sym) #t
            (self (rest lst))))))
    (def %search
      (fn (self mods)
        (if (null? mods) ()
          (if (%has (rest (first mods)))
            (first (first mods))
            (self (rest mods))))))
    (%search (first %module-registry-cell))))

; entry is a Doc record (x/doc/registry).  help, apropos and modules read
; the registry through Doc, which commits the lazy stash before each read;
; Doc loads after this file, and these readers run only once the boot is
; done, as their calls on the class system do.
(def %display-doc
  (fn (_ entry)
    (display %c-name (entry name) %c-reset ": " (Doc indent (entry desc) "  ") "\n")
    (def %mod (%module-for-sym (entry name)))
    (if (not (null? %mod))
      (do (display "  module: " %c-module %mod %c-reset "\n")))
    (%display-notes (entry notes) (entry known-as))
    (%display-params (entry params))
    (%display-returns (entry returns))
    (%display-examples (entry examples))
    (%display-examples (entry samples))
    (%display-sees (entry sees))))

; --- Module display (uses %module-registry-cell from x-core.x) ---

(def %module-lookup (fn (_ name) (%registry-find %module-registry-cell name)))

(def %display-module
  (fn (_ entry e)
    (def %mod-name (first entry))
    (def %mod-doc (Doc entry %mod-name))
    (%display-entry-line "" %mod-name
      (if (null? %mod-doc) "" (%mod-doc desc)))
    (if (not (null? %mod-doc))
      (do
        (%display-notes (%mod-doc notes) (%mod-doc known-as))
        (%display-examples (%mod-doc examples))
        (%display-examples (%mod-doc samples))
        (newline)))
    (%doc-for-each
      (fn (_ sym)
        (def %e (Doc entry sym))
        (%display-entry-line "  " sym
          (if (null? %e) "" (%e desc)))
        ; if sym names a class, expand its documented methods underneath.
        ; Only expand under the class's CANONICAL name, so aliases (e.g. Str,
        ; Str -> StrUtf8) stay collapsed instead of repeating the whole list.
        (def %v (guard (_ ()) (eval sym e)))
        (if (if (null? %v) #f
              (if (class? %v)
                (str=? (symbol->str sym) (symbol->str (class-name %v))) #f))
          (%display-class-sections %v "    ")
          ()))
      ; exports sorted alphabetically, matching the (help) overview
      (List sort (fn (_ a b) (%str-lt (symbol->str a) (symbol->str b)))
            (rest entry)))))

(def %display-overview
  (fn (_ )
    (display %c-bold "x-lang help system" %c-reset "\n\n"
             "  (help)          show this overview\n"
             "  (help name)     docs for a function or operative\n"
             "  (help module)   list a module's exports\n"
             "  (modules)       list all available modules\n"
             "  (apropos \"str\") search by name substring\n\n" %c-bold
             "Modules:" %c-reset "\n")
    (%doc-for-each
      (fn (_ m)
        (def %md (Doc entry (first m)))
        (%display-entry-line "  " (first m)
          (if (null? %md) "" (%md desc))))
      ; alphabetical by module name (sort is a List method now)
      (List sort
        (fn (_ a b) (%str-lt (symbol->str (first a)) (symbol->str (first b))))
        (first %module-registry-cell)))))

; Walk a class's chain looking up "<class>/method" docs; return the first hit
; (most-derived wins), or nil. Lets (help Class method) find inherited methods.
(def %find-method-doc
  (fn (self c method-str)
    (if (null? c) ()
      (let ()
        (def %k (%str->symbol
                  (%str-append (symbol->str (class-name c))
                    (%str-append "/" method-str))))
        (def %e (Doc entry %k))
        (if (null? %e) (self (class-parent c) method-str) %e)))))

; --- Class help: fields/methods grouped static vs instance, sorted, merged ---

; Lexicographic byte compare of two strings (sorts field/method names).
; Lengths hoisted above the walk (#338): the old loop recomputed both
; on every character inside a sort comparator.
(def %str<?
  (fn (_ a b i)
    (def la (%str-length a))
    (def lb (%str-length b))
    (def go
      (fn (loop i)
        (if (>= i la) (< la lb)
          (if (>= i lb) #f
            (let ((ca (%char->integer (%str-ref a i)))
                  (cb (%char->integer (%str-ref b i))))
              (if (< ca cb) #t (if (> ca cb) #f (loop (+ i 1)))))))))
    (go i)))

; #t if symbol x is in the list of symbols lst.
(def %member-sym?
  (fn (loop x lst)
    (if (null? lst) #f
      (if (eq? x (first lst)) #t (loop x (rest lst))))))

; Description registered under "<class-str>/name", or "" if undocumented.
(def %doc-desc-for
  (fn (_ class-str name)
    (let ((e (Doc entry (%str->symbol
               (%str-append class-str (%str-append "/" (symbol->str name)))))))
      (if (null? e) "" (e desc)))))

; Make (name . desc) for each name in `names` not already in `seen`, leaving
; out the private ones: a member whose name begins with `%` is a protocol
; hook or a private member, not reference material, so a class listing
; leaves it out, as the generated reference does.  (help Class %name) still
; answers for one by name.
(def %section-here
  (fn (loop cstr seen names)
    (def %private?
      (fn (_ name)
        (def %s (symbol->str name))
        (if (< (%str-length %s) 1) #f
          (str=? (%substring %s 0 1) "%"))))
    (if (null? names) ()
      (if (if (%member-sym? (first names) seen) #t
            (%private? (first names)))
        (loop cstr seen (rest names))
        (pair (pair (first names) (%doc-desc-for cstr (first names)))
              (loop cstr seen (rest names)))))))

; Walk the inheritance chain MOST-DERIVED FIRST, collecting one category's
; (name . desc) entries (via `accessor`: class -> own name list); a subclass
; override hides the inherited entry of the same name.
(def %section-walk
  (fn (loop c accessor seen)
    (if (null? c) ()
      (%append (%section-here (symbol->str (class-name c)) seen (accessor c))
              (loop (class-parent c) accessor (%append (accessor c) seen))))))

; The merged, sorted (name . desc) entries for one category of a class.
(def %class-section-entries
  (fn (_ cls accessor)
    (List sort (fn (_ a b) (%str<? (symbol->str (first a)) (symbol->str (first b)) 0))
          (%section-walk cls accessor ()))))

; Print "name -- desc" (desc omitted when empty) for each entry at `indent`.
(def %display-entries
  (fn (loop entries indent)
    (if (null? entries) ()
      (do
        (%display-entry-line indent
          (symbol->str (first (first entries))) (rest (first entries)))
        (loop (rest entries) indent)))))

; Print a labelled section (header + entries), or nothing when empty.
(def %display-section
  (fn (_ label entries indent)
    (if (null? entries) ()
      (do
        (display indent label "\n")
        (%display-entries entries (%str-append indent "  "))))))

; Print a class's fields + methods, grouped static vs instance, at `base` indent.
; Empty sections are hidden; inheritance is merged + sorted within each section.
(def %display-class-sections
  (fn (_ cls base)
    (let ((s-mem  (%class-section-entries cls class-static-fields))
          (s-meth (%class-section-entries cls class-static-methods))
          (i-mem  (%class-section-entries cls class-fields))
          (i-meth (%class-section-entries cls class-methods)))
      (do
        (if (if (null? s-mem) (null? s-meth) #f) ()    ; static: only if non-empty
          (do
            (display base "static:\n")
            (%display-section "fields:" s-mem  (%str-append base "  "))
            (%display-section "methods:" s-meth (%str-append base "  "))))
        (%display-section "fields:" i-mem  base)
        (%display-section "methods:" i-meth base)))))

; Resolve an evaluated value to a class for help: the class itself, or -- when
; the value is an INSTANCE (object?) -- its class (class-of), so (help rng)
; documents rng's class. Returns () for anything else. (An instance is not a
; pair? at the x-lang level, so object?/class-of are the correct, safe tests.)
(def %resolve-class
  (fn (_ v)
    (if (class? v) v
      (if (object? v) (class-of v) ()))))

; help: multi-dispatch
;   (help)       -> overview
;   (help name)  -> module listing OR individual doc OR a class/instance's docs
(def help
  (op args e
    ; The name an argument denotes: a bare symbol as written, or an
    ; expression that evaluates to one -- a quoted symbol, a variable holding
    ; one.  Nil for anything else.  help is an operative, so its arguments
    ; arrive as written, and the lookups below hand a name to symbol->str,
    ; which reads whatever it is given as a string pointer: (help 42) walked
    ; off the integer and took the process down.  The names are checked
    ; here, once, and a non-name answers "no documentation" like any other
    ; miss, shown as display renders it.
    (def %help-name
      (fn (_ arg)
        (if (symbol? arg) arg
          (let ((v (guard (_ ()) (eval arg e))))
            (if (symbol? v) v ())))))
    (def %display-to-str (prim-ref (lit io) (lit display-to-str)))
    (def %display-no-doc
      (fn (_ what)
        (display %c-error "No documentation for " what %c-reset "\n")))
    (if (null? args)
      (%display-overview)
      (if (not (null? (rest args)))
        ; (help Class method) -> walk Class's chain for the method doc, so an
        ; inherited method (keyed under the ancestor that defines it) is found.
        (let ()
          (def %cls-arg (%help-name (first args)))
          (def %meth-arg (%help-name (first (rest args))))
          (if (if (null? %cls-arg) #t (null? %meth-arg))
            (%display-no-doc (%str-append (%display-to-str (first args))
                               (%str-append " " (%display-to-str (first (rest args))))))
            (let ()
              (def %meth-str (symbol->str %meth-arg))
              (def %maybe-cls (%resolve-class (guard (_ ()) (eval %cls-arg e))))
              (def %me
                (if (if (null? %maybe-cls) #f (class? %maybe-cls))
                  (%find-method-doc %maybe-cls %meth-str)
                  (Doc entry (%str->symbol
                    (%str-append (symbol->str %cls-arg)
                      (%str-append "/" %meth-str))))))
              (if (null? %me)
                (%display-no-doc (%str-append (symbol->str %cls-arg)
                                   (%str-append " " %meth-str)))
                (%display-doc %me)))))
      (let ()
        (def %h-name (%help-name (first args)))
        (if (null? %h-name)
          (%display-no-doc (%display-to-str (first args)))
        (if (eq? %h-name (lit modules))
          (modules)
          (let ()
            (def %mod (%module-lookup %h-name))
            (if (not (null? %mod))
              (%display-module %mod e)
              (let ()
                ; A class is shown as its summary (the body-level (doc ...), if any)
                ; ABOVE its field/method sections -- so detect class BEFORE the
                ; generic doc-lookup, which would otherwise show the summary alone.
                (def %cls (%resolve-class (guard (_ ()) (eval %h-name e))))
                (if (if (null? %cls) #f (class? %cls))
                  (let ()
                    (def %cdoc (Doc entry (class-name %cls)))
                    (if (null? %cdoc)
                      (let ()
                        ; A class with no summary of its own is described by
                        ; the module that provides it, so the one text is
                        ; written once, on the provide.
                        (def %cmod (%module-for-sym (class-name %cls)))
                        (def %mdoc (if (null? %cmod) () (Doc entry %cmod)))
                        (%display-entry-line "" (class-name %cls)
                          (if (null? %mdoc) "" (%mdoc desc)))
                        (if (null? %mdoc) ()
                          (do (%display-notes (%mdoc notes) (%mdoc known-as))
                              (%display-examples (%mdoc examples))
                              (%display-examples (%mdoc samples))
                              (display "  module: " %cmod "\n"))))
                      (%display-doc %cdoc))
                    (%display-class-sections %cls "  "))
                  (let ()
                    (def %entry (Doc entry %h-name))
                    (if (not (null? %entry))
                      (%display-doc %entry)
                      (let ()
                        ; Not a module, doc or class.  What it is instead is
                        ; said before any bare "no documentation": a module not
                        ; yet loaded, a method of that name on some class
                        ; (upcase on Char and Str8), a name bound but
                        ; undocumented, or merely a substring of documented
                        ; names.
                        (def %name-str (symbol->str %h-name))
                        (def %same? (prim-ref (lit obj) (lit same?)))
                        (def %unbound (pair () ()))
                        (def %bound?
                          (not (%same? %unbound (guard (_ %unbound) (eval %h-name e)))))
                        ; The part of a documented name after its last "/".
                        (def %segment
                          (fn (_ full)
                            (def %s (symbol->str full))
                            (def %n (%str-length %s))
                            (def %go
                              (fn (self i)
                                (if (< i 0) %s
                                  (if (str=? (%substring %s i (+ i 1)) "/")
                                    (%substring %s (+ i 1) %n)
                                    (self (- i 1))))))
                            (%go (- %n 1))))
                        (def %hits (%apropos-matches %name-str))
                        (def %named
                          (List filter (fn (_ n) (str=? (%segment n) %name-str)) %hits))
                        (if (%module-name-shown? %h-name)
                          (display %h-name " is not loaded; (import " %h-name
                                   ") loads it, then (help " %h-name ") reads it\n")
                        (if (not (null? %named))
                          (do (display "No top-level doc for " %h-name
                                       "; documented names ending in /" %h-name ":\n")
                              (%apropos-show %named %name-str))
                        (if %bound?
                          (do (display %h-name " is bound but has no documentation\n")
                              (if (null? %hits) ()
                                (do (display "  documented names containing it:\n")
                                    (%apropos-show %hits %name-str))))
                        (if (null? %hits)
                          (%display-no-doc %h-name)
                          (do (display "No top-level doc for " %h-name
                                       "; documented names containing it:\n")
                              (%apropos-show %hits %name-str))))))))))))))))))))

; Documented names that CONTAIN pat (a string), or whose entry is known as
; a name that does whatever the case of either, sorted, each once: the sorted names Doc lists,
; filtered.  Shared by apropos and help's name-not-found fallback.  A
; %-private name (a bare %map, a Class/%meth) is left out unless the
; pattern itself starts with %: a search for a public name answers public
; names.
(def %apropos-matches
  ((fn (_ %kept)
  ; The names documented with known-as names, each beside them: a list of
  ; (name . known-as).  Few entries have any, so the search reads this list
  ; where it would otherwise look every documented name up to ask, a walk of
  ; the registry for each.  %kept holds the list beside the registry list it
  ; was built from, as (Doc names) keeps its names, and it is built again
  ; once another name is documented.  An entry a later one of the same name
  ; replaced is left out: the lookup answers the later one.
  (def %known-as
    (fn (_)
      (def %same? (prim-ref (lit obj) (lit same?)))
      (def %head (first %doc-registry-cell))
      (def %ninth
        (fn (_ e) (first (rest (rest (rest (rest (rest (rest (rest (rest e)))))))))))
      (if (%same? %head (first %kept)) (rest %kept)
        (do
          (%set-rest! %kept
            ((fn (self l acc)
               (if (null? l) acc
                 (self (rest l)
                       (if (null? (%ninth (first l))) acc
                         (if (%same? (first l) (%doc-lookup (first (first l))))
                           (pair (pair (first (first l)) (%ninth (first l))) acc)
                           acc)))))
             %head ()))
          (%set-first! %kept %head)
          (rest %kept)))))
  (fn (_ pat)
    (def %private?
      (fn (_ s)
        (if (str=? (%substring s 0 1) "%") #t (%doc-str-contains? "/%" s))))
    (def %want-private
      (if (= (%str-length pat) 0) #f (str=? (%substring pat 0 1) "%")))
    (def %low (Str8 downcase pat))
    ; Whether one of an entry's known-as names holds the pattern.
    (def %known?
      (fn (self names)
        (if (null? names) #f
          (if (%doc-str-contains? %low (Str8 downcase (first names))) #t
            (self (rest names))))))
    ; The names are listed first: listing them files the docs still waiting,
    ; which the known-as list below is then built from.
    (def %names (Doc names))
    ; The names whose known-as names hold the pattern.
    (def %known-hits
      ((fn (self l acc)
         (if (null? l) acc
           (self (rest l)
                 (if (%known? (rest (first l))) (pair (first (first l)) acc) acc))))
       (%known-as) ()))
    (def %known-hit?
      (fn (self name l)
        (if (null? l) #f (if (eq? name (first l)) #t (self name (rest l))))))
    (List filter
      (fn (_ name)
        (def %s (symbol->str name))
        (if (if (%doc-str-contains? pat %s) #t (%known-hit? name %known-hits))
          (if %want-private #t (not (%private? %s)))
          #f))
      %names)))
   (pair () ())))

; Display each matching name with its description, one per line.  A name
; found by what it is known as shows that name after its own, so the
; reader sees why it answered.
(def %apropos-show
  (fn (self names pat)
    (if (null? names) ()
      (let ()
        (def %name (first names))
        (def %entry (Doc entry %name))
        (def %low (Str8 downcase pat))
        (def %known
          (if (%doc-str-contains? pat (symbol->str %name)) ()
            (List filter
              (fn (_ k) (%doc-str-contains? %low (Str8 downcase k)))
              (%entry known-as))))
        (def %desc (%entry desc))
        (if (null? %known)
          (%display-entry-line "  " %name %desc)
          (do
            (%display-name "  " %name)
            (display " (known as " (first %known))
            (%doc-for-each (fn (_ k) (display ", " k)) (rest %known))
            (display ")")
            (if (not (str=? %desc "")) (display " -- " (Doc summary %desc)))
            (newline)))
        (self (rest names) pat)))))

; apropos: search the doc registry by name substring, and by the other
; names an entry's (known-as ...) lists. The pattern may be a bare symbol
; ((apropos upcase)), a string ((apropos "upcase")), or any expression
; that evaluates to one ((apropos (lit upcase))).  Prints each match with
; its description and answers the matching names, sorted, so a program can
; search the registry as well as a reader.
(def apropos
  (op (pattern) e
    (def %raw (if (symbol? pattern) pattern (eval pattern e)))
    (def %pat (if (symbol? %raw) (symbol->str %raw) %raw))
    (def %hits (%apropos-matches %pat))
    (if (null? %hits)
      (display "no documented name contains \"" %pat "\"\n")
      (%apropos-show %hits %pat))
    %hits))

; --- Module discovery ---

; A registry entry is already a module NAME (x/core/list); show the x/
; namespace only, hiding boot internals like x-core itself -- the same
; filter %path->module-name applied when the registry held paths.
(def %module-name-shown?
  (fn (_ name)
    (def %s (symbol->str name))
    (if (< (%str-length %s) 2) #f
      (str=? (%substring %s 0 2) "x/"))))

; Check if module name is in the loaded registry
(def %module-is-loaded?
  (fn (_ name)
    (not (null? (%registry-find %module-registry-cell name)))))

; modules: list all known modules with load status
(def modules
  (fn (_ )
    (display %c-bold "Modules:" %c-reset "\n")
    (def %show
      (fn (self names)
        (if (not (null? names))
          (let ()
            (def %name (if (%module-name-shown? (first names)) (first names) ()))
            (if (not (null? %name))
              (do
                (%display-name "  " %name)
                (if (%module-is-loaded? %name)
                  (let ()
                    (display "  [loaded]")
                    (def %md (Doc entry %name))
                    (if (not (null? %md))
                      (if (not (str=? (%md desc) ""))
                        (do (display " -- " (Doc summary (%md desc)))))))
                  (display "  [available]"))
                (newline)))
            (self (rest names))))))
    ; sorted by name; sort is non-destructive, so the live registry list is
    ; left untouched
    (%show (List sort
             (fn (_ a b) (%str-lt (symbol->str a) (symbol->str b)))
             (first %module-loaded-cell)))))

(doc (provide x/doc/doc doc note help apropos modules)
  (note "doc wraps def or provide for metadata. help for REPL lookup. apropos for search.")
  (sample "(help List map)" "prints the entry: signature, each argument's type, the return type and its examples")
  (sample "(apropos \"split\")" "prints every documented name containing split")
  (sample "(apropos \"CDF\")" "prints the entries a (known-as ...) files under that name, as well as the names containing it")
  "Inline documentation system.")
