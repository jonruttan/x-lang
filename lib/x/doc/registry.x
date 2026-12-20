; registry.x -- Doc: the documentation registry as data.
;
; Every (doc ...) form files one entry in the registry doc.x keeps, a list
; (name desc returns params examples sees notes samples known-as) in the order
; %doc-register! takes them.  This class hands one back as a record with a
; field per part, and lists the names; help, apropos, modules and Tab
; completion read the registry through it.  The doctest checker and the
; reference generator walk the entries themselves.
;
; The registry fills lazily: a doc form is stashed at load and committed on
; the first read, so every reader commits first, through the catalogue door
; doc.x files.  The entry list and the lookup are shared with this file; the
; record is built from the entry's positions, so the layout is written in
; two places, here and at %doc-register!.
(module x/doc/registry)

(import x/type/class)
(import x/core/doors mem-cmp str->ptr str-byte-len)

; The sorted names (Doc names) last answered, beside the registry list they
; were built from: (head . names).  %doc-register! files an entry by putting
; it at the front of the list, so the list's first pair changes exactly when
; a name is documented, and while it stays the same the names stand.  The
; pairs are told apart by same?, object identity: eq? compares value words,
; and two pairs with the same first element answer #t to it.
(def %names-kept (pair () ()))

; --- Prose over several lines ---
;
; A doc string may run over several lines, and the reader keeps each line's
; source indentation.  The text is cleaned where it is read: here, when a
; record is built, and in the emitters, one page at a time.  Cleaning at the
; commit would scan every doc string at the first help, and a byte scan
; costs about 1.3 s per 400 KB (measured), so only the entries a reader asks
; for are scanned.
;
; Cleaning: the first line loses its leading blanks, the later lines lose
; the indentation their non-blank lines share, a line of blanks becomes
; empty, and blank lines at the start and the end go.  Indentation is
; counted in bytes, a tab as one.  A string with no newline is answered
; unchanged, so every one-line doc reads exactly as before.  The text is
; Markdown: the reference pages print it as written.

(def %blank? (fn (_ line) (str=? (Str8 trim-left line) "")))

; Several lines, cleaned: never empty, even for a text of blanks.
(def %clean-lines
  (fn (_ lines)
    (def drop-blank
      (fn (self ls) (if (null? ls) () (if (str=? (first ls) "") (self (rest ls)) ls))))
    (def cut
      (let go ((ls (rest lines)) (least -1))
        (if (null? ls) least
          (go (rest ls)
            (if (%blank? (first ls)) least
              (let ((k (- (str-byte-len (first ls)) (str-byte-len (Str8 trim-left (first ls))))))
                (if (< least 0) k (if (< k least) k least))))))))
    (def later
      (List map
        (fn (_ l) (if (%blank? l) "" (Str8 sub cut (- (str-byte-len l) cut) l)))
        (rest lines)))
    (def all
      (drop-blank
        (pair (Str8 trim-left (first lines))
              (List reverse (drop-blank (List reverse later))))))
    (if (null? all) (list "") all)))

(def-class Doc ()
  (doc "A documentation entry as data: what one (doc ...) form filed, a field per part. (Doc entry 'name) answers one; (Doc names) lists every documented name. The params are (name TYPE desc) triples, the examples and samples (expr . result) pairs of strings, the sees symbols, and the notes and the known-as names strings. The description, the notes and the parameter and return descriptions come back cleaned, as (Doc clean) gives them."
    (example "((Doc entry 'Str8/split) name)" "'Str8/split")
    (example "(List map first ((Doc entry 'Str8/split) params))" "('sep 's)")
    (example "(List last (List last ((Doc entry 'apply) params)))" "'rest"))
  (name "The symbol the entry is keyed under: a bare name, Class/method, or a module name")
  (desc "The description: the doc form's trailing string, cleaned")
  (returns "The return annotation, (TYPE desc), or () when the form states none")
  (params "The parameters as (name TYPE desc) triples, in order; a rest parameter's has a fourth element, the symbol rest")
  (examples "The (expr . result) pairs the doctest gate runs, both strings")
  (sees "The names the entry refers to, as symbols")
  (notes "The note strings, in order")
  (samples "The (expr . result) pairs shown but never run, both strings")
  (known-as "The other names the entry goes by, as strings, in order")
  (static
    (method entry (self (param name ANY "A documented name: a symbol such as 'Str8/split, or the same as a string"))
      (doc "The entry documented under name, as a Doc record, or () when nothing is documented under it. A name is a bare symbol as the registry keys it, a method as Class/method, a module as its name; a string is interned first."
        (returns ANY "A Doc record, or ()")
        (example "((Doc entry \"Str8/split\") name)" "'Str8/split")
        (example "(first ((Doc entry 'Str8/split) returns))" "'LIST")
        (example "(null? (Doc entry 'no-such-name-zz))" "#t"))
      ((prim-ref (lit doc) (lit commit!)))
      (def key (if (str? name) (Str8 ->sym name) name))
      (def e (%doc-lookup key))
      ; The parts are read in one walk down the entry: help reads a record
      ; for every member of a class, and a class call per part costs more
      ; than the record itself.
      (if (null? e) ()
        (let ()
          (def r1 (rest e)) (def r2 (rest r1)) (def r3 (rest r2))
          (def r4 (rest r3)) (def r5 (rest r4)) (def r6 (rest r5))
          (def r7 (rest r6)) (def r8 (rest r7))
          ; The prose is cleaned per entry read ("Prose over several lines").
          (new Doc
            (first e) (self clean (first r1))
            (if (null? (first r2)) ()
              (list (first (first r2)) (self clean (first (rest (first r2))))))
            (List map
              (fn (_ p) (pair (first p) (pair (first (rest p))
                                              (pair (self clean (first (rest (rest p))))
                                                    (rest (rest (rest p)))))))
              (first r3))
            (first r4) (first r5) (List map (fn (_ n) (self clean n)) (first r6))
            (first r7) (first r8)))))
    (method clean (self (param s STRING "Doc text as the source wrote it"))
      (doc "Doc text with its source indentation taken out, so a doc string can
            run over several lines.

            The first line loses its leading blanks, and the later lines the
            indentation their non-blank lines share. A line of blanks becomes
            empty, and blank lines at the start and the end go. Text with no
            newline is answered unchanged."
        (returns STRING "The cleaned text")
        (example "(Doc clean \"One.\\n    Two.\\n      Three.\")" "\"One.\\nTwo.\\n  Three.\"")
        (example "(Doc clean \"One line.\")" "\"One line.\""))
      (def lines (Str8 split "\n" s))
      (if (null? (rest lines)) s (Str8 join "\n" (%clean-lines lines))))
    (method summary (self (param s STRING "Doc text as the source wrote it"))
      (doc "The first paragraph of doc text, cleaned and on one line: what a listing shows."
        (returns STRING "The summary")
        (example "(Doc summary \"First\\n    line.\\n\\n    More.\")" "\"First line.\"")
        (example "(Doc summary \"One line.\")" "\"One line.\""))
      (def lines (Str8 split "\n" s))
      (if (null? (rest lines)) s
        (Str8 join " "
          (let go ((ls (%clean-lines lines)) (acc ()))
            (if (if (null? ls) #t (str=? (first ls) "")) (List reverse acc)
              (go (rest ls) (pair (first ls) acc)))))))
    (method indent (self (param s STRING "Doc text, cleaned")
                         (param by STRING "What each later line starts with"))
      (doc "Doc text with each later line put after by, for a terminal: help prints a description under its name this way. A blank line stays empty."
        (returns STRING "The indented text")
        (example "(Doc indent \"a\\nb\\n\\nc\" \"  \")" "\"a\\n  b\\n\\n  c\"")
        (example "(Doc indent \"One line.\" \"  \")" "\"One line.\""))
      (def lines (Str8 split "\n" s))
      (if (null? (rest lines)) s
        (Str8 join "\n"
          (pair (first lines)
                (List map (fn (_ l) (if (str=? l "") "" (Str8 append by l))) (rest lines))))))
    (method names (self)
      (doc "Every documented name, sorted, each once: the names apropos searches and Tab completes. The list is built once and answered again until another name is documented, so it is shared: read it, do not change it."
        (returns LIST "Symbols, sorted by name")
        (example "(List includes? 'Str8/split (Doc names))" "#t"))
      ((prim-ref (lit doc) (lit commit!)))
      (def head (first %doc-registry-cell))
      (if (same? head (first %names-kept)) (rest %names-kept)
        (let ()
          ; The order is Str8 <?'s, one block compare of the common prefix and
          ; then the shorter first, taken on the engine's instructions directly:
          ; a sort of the whole registry makes thousands of comparisons, and a
          ; class call costs each one several times what the compare does.
          (def %name<?
            (fn (_ a b)
              (def sa (symbol->str a))
              (def sb (symbol->str b))
              (def la (str-byte-len sa))
              (def lb (str-byte-len sb))
              (def c (mem-cmp (str->ptr sa) (str->ptr sb) (if (< lb la) lb la)))
              (if (eq? c 0) (< la lb) (eq? c -1))))
          ; Sorted first, then the duplicates dropped in one pass: a name
          ; documented twice sits beside itself once sorted.  (List distinct)
          ; walks the whole list for each element, through equal?, and over the
          ; registry's hundreds of names that is tens of millions of
          ; allocations in one call.
          (def names
            (List uniq
              (List sort %name<?
                (List map (fn (_ e) (first e)) head))))
          (%set-first! %names-kept head)
          (%set-rest! %names-kept names)
          names)))))

(doc (provide x/doc/registry Doc)
  (note "The registry as data: (Doc entry 'name) answers a record with name, desc, returns, params, examples, sees, notes, samples and known-as; (Doc names) lists every documented name.")
  (example "((Doc entry 'Str8/split) name)" "'Str8/split")
  "Doc: the documentation registry as data -- one record per documented name.")
