; regex.x -- the Regex type and the Regex class of operations on it.  The
; #/pattern/ reader syntax is x/type/regex/literal's.
;
; Supports: literal chars, . * + ? \ escape,
;   [abc] [a-z] [^abc] character classes, [:space:] and the other POSIX
;   classes inside them,
;   \d \w \s \D \W \S shorthand classes, \t \n \r \f \v \a control
;   escapes in a class and out of one,
;   ^ $ anchors, {n} {n,} {n,m} counted repetition,
;   (group) and | alternation.
;
; The %regex-exec/%regex-parse engine and the type machinery (the call and
; write slots) stay module-level %-privates. The Regex class wraps them.

(module x/type/regex)

; A program that matches spends its time here: an image built with
; (image compiled) compiles this module along with the bundle's own.
(def image-compiled #t)

; The base type handles, from their public door, fetched once at load.
(def %char (Type named CHARACTER))
(import x/type/class)
; Fetch the tokenizer prims from the catalogue (ns `buf`/`tok` are de-registered, R5).
(import x/core/doors char->int int->char str-append type-make type-make-instance type?)

; Fetch the string prims from the catalogue (ns `str` is de-registered, R5).

; Fetch the conversion dispatcher from the catalogue (registered by sys/convert.x).
(def %cvt (prim-ref 'convert 'to))
; Fetch the type prims from the catalogue (ns `type` is de-registered, R5).
; Fetch the char/int casts from the catalogue (ns `char`/`int` utility members de-registered, R5).




; --- Matcher ---
; Forward-declare for mutual recursion

(def %regex-exec ())
(def %regex-parse ())

; Word character check: [0-9A-Za-z_]
(def %regex-is-word-char
  (fn (_ c)
    (or (and (>= c 48) (<= c 57))
        (and (>= c 65) (<= c 90))
        (and (>= c 97) (<= c 122))
        (= c 95))))

; Character class membership: check if chr (char) matches any entry (int codes)
; The char->int cast happens ONCE, above the entry walk (#337): the old
; self-recursion re-converted chr on every entry.
(def %regex-class-match
  (fn (_ entries chr)
    (def c (char->int chr))
    (def go
      (fn (self es)
        (if (null? es) #f
          (let ((e (first es)))
            (if (pair? e)
              ; range: (lo . hi) — integer codes
              (if (if (>= c (first e)) (<= c (rest e)) #f)
                #t (self (rest es)))
              ; literal char code
              (if (= c e)
                #t (self (rest es))))))))
    (go entries)))

; --- Capture threading (#23) ---
; Every walker takes a `caps` list and returns a STATE (pos . caps) on
; success, () on failure. Backtracking is capture-safe for free: each
; tried alternative carries the caps it accumulated, and abandoning it
; abandons its captures. Group boundaries ride the node stream as
; spliced (g-open N) / (g-close N) markers (see %regex-exec's group
; case); an open marker records (g-open N start) in caps, the close
; converts the most recent one to a finished (N start end) entry --
; so a group inside a star keeps only its LAST iteration, the usual
; regex semantics.

; Match a single AST node at position: STATE (pos . caps) or ()
(def %regex-exec-one
  (fn (_ node str pos end caps)
    (def label (first node))
    (match
      ((eq? label 'lit)
        (if (if (< pos end) (= (%str-ref str pos) (first (rest node))) #f)
          (pair (+ pos 1) caps) ()))
      ((eq? label 'any)
        (if (< pos end) (pair (+ pos 1) caps) ()))
      ((eq? label 'class)
        (if (< pos end)
          (if (%regex-class-match (rest node) (%str-ref str pos))
            (pair (+ pos 1) caps) ())
          ()))
      ((eq? label 'nclass)
        (if (< pos end)
          (if (%regex-class-match (rest node) (%str-ref str pos))
            () (pair (+ pos 1) caps))
          ()))
      ; Nested quantifiers/groups: delegate to full exec
      (#t (%regex-exec (list node) str pos end caps)))))

; Greedy star: collect all reachable STATES, try rest from farthest first.
; Tail accumulate (the %map1 pattern, 2026-09-01): (pair st (self next))
; recursed in argument position -- one C eval frame group per MATCHED
; CHARACTER, not per pattern node -- so a* over a ~16K+ input crashed
; the C stack.  The accumulator comes out farthest-first, which is the
; order greedy wanted anyway, so the old %reverse is gone with it.
(def %regex-exec-star
  (fn (_ inner rest-nodes str pos end caps)
    (def collect
      (fn (self st acc)
        (def next (%regex-exec-one inner str (first st) end (rest st)))
        (if (null? next) (pair st acc) (self next (pair st acc)))))
    (def try-from
      (fn (self sts)
        (if (null? sts) ()
          (let ((r (%regex-exec rest-nodes str (first (first sts)) end (rest (first sts)))))
            (if r r (self (rest sts)))))))
    (try-from (collect (pair pos caps) ()))))

; Plus: match inner once, then star
(def %regex-exec-plus
  (fn (_ inner rest-nodes str pos end caps)
    (def first-match (%regex-exec-one inner str pos end caps))
    (if (null? first-match) ()
      (%regex-exec-star inner rest-nodes str (first first-match) end (rest first-match)))))

; Optional: try with inner (greedy), backtrack to without
(def %regex-exec-opt
  (fn (_ inner rest-nodes str pos end caps)
    (def with-inner (%regex-exec-one inner str pos end caps))
    (if (not (null? with-inner))
      (let ((result (%regex-exec rest-nodes str (first with-inner) end (rest with-inner))))
        (if result result (%regex-exec rest-nodes str pos end caps)))
      (%regex-exec rest-nodes str pos end caps))))

; Lazy star: try shortest match first.  Same tail collect as the greedy
; star (laziness is only the TRY order -- the full state list is built
; either way, so the same ~16K crash lived here); the accumulator is
; farthest-first, so lazy is now the side that pays the one %rev-onto.
(def %regex-exec-lazy-star
  (fn (_ inner rest-nodes str pos end caps)
    (def collect
      (fn (self st acc)
        (def next (%regex-exec-one inner str (first st) end (rest st)))
        (if (null? next) (pair st acc) (self next (pair st acc)))))
    (def try-from
      (fn (self sts)
        (if (null? sts) ()
          (let ((r (%regex-exec rest-nodes str (first (first sts)) end (rest (first sts)))))
            (if r r (self (rest sts)))))))
    (try-from (%rev-onto (collect (pair pos caps) ()) ()))))

; Lazy plus: match once, then lazy star
(def %regex-exec-lazy-plus
  (fn (_ inner rest-nodes str pos end caps)
    (def first-match (%regex-exec-one inner str pos end caps))
    (if (null? first-match) ()
      (%regex-exec-lazy-star inner rest-nodes str (first first-match) end (rest first-match)))))

; Lazy optional: try WITHOUT inner first, then with
(def %regex-exec-lazy-opt
  (fn (_ inner rest-nodes str pos end caps)
    (let ((without (%regex-exec rest-nodes str pos end caps)))
      (if without without
        (let ((with-inner (%regex-exec-one inner str pos end caps)))
          (if (null? with-inner) ()
            (%regex-exec rest-nodes str (first with-inner) end (rest with-inner))))))))

; Counted repetition: match inner between min and max times
(def %regex-exec-repeat
  (fn (_ inner min max rest-nodes str pos end caps)
    ; Collect states from min to max matches (greedy).  Tail accumulate
    ; like the star collectors (one frame group per REPETITION was the
    ; ~16K crash); farthest-first out of the accumulator, so no %reverse.
    ; The below-min failure still answers () -- acc is provably () there,
    ; states only accumulate once count reaches min.
    (def collect-from
      (fn (self count st acc)
        (if (> count max) acc
          (if (< count min)
            (let ((next (%regex-exec-one inner str (first st) end (rest st))))
              (if (null? next) () (self (+ count 1) next acc)))
            (let ((next (%regex-exec-one inner str (first st) end (rest st))))
              (if (null? next) (pair st acc)
                (self (+ count 1) next (pair st acc))))))))
    (def states (collect-from 0 (pair pos caps) ()))
    (def try-from
      (fn (self sts)
        (if (null? sts) ()
          (let ((r (%regex-exec rest-nodes str (first (first sts)) end (rest (first sts)))))
            (if r r (self (rest sts)))))))
    (try-from states)))

; Walk AST node list against string: STATE (pos . caps) or ()
(set! %regex-exec
  (fn (_ nodes str pos end caps)
    (if (null? nodes) (pair pos caps)
      (let ((node (first nodes))
            (rest-nodes (rest nodes))
            (label (first (first nodes))))
        (match
          ((eq? label 'lit)
            (if (if (< pos end) (= (%str-ref str pos) (first (rest node))) #f)
              (%regex-exec rest-nodes str (+ pos 1) end caps) ()))
          ((eq? label 'any)
            (if (< pos end)
              (%regex-exec rest-nodes str (+ pos 1) end caps) ()))
          ((eq? label 'class)
            (if (if (< pos end)
                  (%regex-class-match (rest node) (%str-ref str pos)) #f)
              (%regex-exec rest-nodes str (+ pos 1) end caps) ()))
          ((eq? label 'nclass)
            (if (if (< pos end)
                  (not (%regex-class-match (rest node) (%str-ref str pos))) #f)
              (%regex-exec rest-nodes str (+ pos 1) end caps) ()))
          ((eq? label 'star)
            (%regex-exec-star (first (rest node)) rest-nodes str pos end caps))
          ((eq? label 'plus)
            (%regex-exec-plus (first (rest node)) rest-nodes str pos end caps))
          ((eq? label 'opt)
            (%regex-exec-opt (first (rest node)) rest-nodes str pos end caps))
          ((eq? label 'lazy-star)
            (%regex-exec-lazy-star (first (rest node)) rest-nodes str pos end caps))
          ((eq? label 'lazy-plus)
            (%regex-exec-lazy-plus (first (rest node)) rest-nodes str pos end caps))
          ((eq? label 'lazy-opt)
            (%regex-exec-lazy-opt (first (rest node)) rest-nodes str pos end caps))
          ((eq? label 'repeat)
            (%regex-exec-repeat (first (rest node))
              (first (rest (rest node)))
              (first (rest (rest (rest node))))
              rest-nodes str pos end caps))
          ; Numbered group (group N nodes spliced): the open/close capture
          ; markers around the content are PRE-BUILT at parse time by
          ; %regex-number-groups (#337) -- the old per-entry rebuild
          ; allocated the markers and double-appended on every starting
          ; position and every backtrack. One append of the static
          ; splice onto the (varying) continuation remains.
          ((eq? label 'group)
            (%regex-exec
              (%append (first (rest (rest (rest node)))) rest-nodes)
              str pos end caps))
          ((eq? label 'g-open)
            (%regex-exec rest-nodes str pos end
              (pair (list 'g-open (first (rest node)) pos) caps)))
          ((eq? label 'g-close)
            (%regex-exec rest-nodes str pos end
              (%regex-close-group caps (first (rest node)) pos)))
          ((eq? label 'alt)
            (let ((left (%regex-exec (%append (first (rest node)) rest-nodes) str pos end caps)))
              (if left left
                (%regex-exec (%append (first (rest (rest node))) rest-nodes) str pos end caps))))
          ((eq? label 'anchor-start)
            (if (= pos 0) (%regex-exec rest-nodes str pos end caps) ()))
          ((eq? label 'anchor-word-boundary)
            (let ((left-word (if (= pos 0) #f
                    (%regex-is-word-char (char->int (%str-ref str (- pos 1))))))
                  (right-word (if (= pos end) #f
                    (%regex-is-word-char (char->int (%str-ref str pos))))))
              (if (eq? left-word right-word) ()
                (%regex-exec rest-nodes str pos end caps))))
          ((eq? label 'anchor-not-word-boundary)
            (let ((left-word (if (= pos 0) #f
                    (%regex-is-word-char (char->int (%str-ref str (- pos 1))))))
                  (right-word (if (= pos end) #f
                    (%regex-is-word-char (char->int (%str-ref str pos))))))
              (if (eq? left-word right-word)
                (%regex-exec rest-nodes str pos end caps) ())))
          ((eq? label 'anchor-end)
            (if (= pos end) (%regex-exec rest-nodes str pos end caps) ()))
          (#t ()))))))

; Convert the most recent (g-open N start) in caps to a finished
; (N start end) capture -- pure prefix rebuild, so abandoned backtrack
; branches never see it.
(def %regex-close-group
  (fn (_ caps n endpos)
    ; Tail accumulate + %rev-onto for structural uniformity with the state
    ; collectors (caps is group-count-bounded, so this one was depth-safe
    ; in practice).  Not-found keeps the old copy-of-caps answer: the
    ; walked prefix reverses back onto ().
    (def go (fn (self cs acc)
      (if (null? cs) (%rev-onto acc ())
        (let ((c (first cs)))
          (if (if (eq? (first c) 'g-open) (= (first (rest c)) n) #f)
            (%rev-onto acc (pair (list n (first (rest (rest c))) endpos) (rest cs)))
            (self (rest cs) (pair c acc)))))))
    (go caps ())))

; --- Write: reconstruct pattern from AST ---

(def %regex-write-node
  (fn (self node)
    (def label (first node))
    (match
      ((eq? label 'lit)
        (let ((ch (first (rest node))))
          (match
            ((= ch #\.) (do (display "\\" ".")))
            ((= ch #\*) (do (display "\\" "*")))
            ((= ch #\+) (do (display "\\" "+")))
            ((= ch #\?) (do (display "\\" "?")))
            ((= ch #\\) (do (display "\\" "\\")))
            ((= ch #\[) (do (display "\\" "[")))
            ((= ch #\() (do (display "\\" "(")))
            ((= ch #\|) (do (display "\\" "|")))
            ((= ch #\{) (do (display "\\" "{")))
            ((= ch #\^) (do (display "\\" "^")))
            ((= ch #\$) (do (display "\\" "$")))
            (#t (display (%cvt ch %char))))))
      ((eq? label 'any) (display "."))
      ((eq? label 'star)
        (do (self (first (rest node))) (display "*")))
      ((eq? label 'plus)
        (do (self (first (rest node))) (display "+")))
      ((eq? label 'opt)
        (do (self (first (rest node))) (display "?")))
      ((eq? label 'class)
        (do (display "[") (%regex-write-class (rest node)) (display "]")))
      ((eq? label 'nclass)
        (do (display "[^") (%regex-write-class (rest node)) (display "]")))
      ((eq? label 'group)
        ; numbered layout (group N nodes) -- the nodes are the third element
        (do (display "(") (%regex-write (first (rest (rest node)))) (display ")")))
      ((eq? label 'alt)
        (do (%regex-write (first (rest node)))
            (display "|")
            (%regex-write (first (rest (rest node))))))
      ((eq? label 'anchor-start) (display "^"))
      ((eq? label 'anchor-end) (display "$"))
      ((eq? label 'anchor-word-boundary) (display "\\b"))
      ((eq? label 'anchor-not-word-boundary) (display "\\B"))
      ((eq? label 'lazy-star)
        (do (self (first (rest node))) (display "*?")))
      ((eq? label 'lazy-plus)
        (do (self (first (rest node))) (display "+?")))
      ((eq? label 'lazy-opt)
        (do (self (first (rest node))) (display "??")))
      ((eq? label 'repeat)
        (let ((mx (first (rest (rest (rest node))))))
            (self (first (rest node)))
            (display "{" (first (rest (rest node))))
            (if (= mx 999999999)
              (display ",")
              (if (not (= mx (first (rest (rest node)))))
                (do (display "," mx))))
            (display "}"))))))

(def %regex-write-class
  (fn (self entries)
    (if (not (null? entries))
      (let ((e (first entries)))
        (if (pair? e)
          (do (display (%cvt (first e) %char) "-" (%cvt (rest e) %char)))
          (display (%cvt e %char)))
        (self (rest entries))))))

(def %regex-write
  (fn (self nodes)
    (if (not (null? nodes))
      (do (%regex-write-node (first nodes))
          (self (rest nodes))))))

; --- Parser: compile pattern string to AST ---

; Parse {n}, {n,}, {n,m} and wrap node
(def %regex-parse-repeat-wrap
  (fn (_ s pos end node)
    ; Parse integer
    (def %parse-int
      (fn (self i acc)
        (if (>= i end) (pair acc i)
          (let ((ch (%str-ref s i)))
            (if (and (>= ch 48) (<= ch 57))
              (self (+ i 1) (+ (* acc 10) (- ch 48)))
              (pair acc i))))))
    (def min-r (%parse-int pos 0))
    (def min-val (first min-r))
    (def after-min (rest min-r))
    (if (>= after-min end) (pair node pos)
      (let ((ch (%str-ref s after-min)))
        (match
          ; {n}
          ((= ch #\})
            (pair (list 'repeat node min-val min-val) (+ after-min 1)))
          ; {n,} or {n,m}
          ((= ch #\,)
            (if (and (< (+ after-min 1) end) (= (%str-ref s (+ after-min 1)) #\}))
              ; {n,} — unbounded
              (pair (list 'repeat node min-val 999999999) (+ after-min 2))
              ; {n,m}
              (let ((max-r (%parse-int (+ after-min 1) 0)))
                (def max-val (first max-r))
                (def after-max (rest max-r))
                (if (and (< after-max end) (= (%str-ref s after-max) #\}))
                  (pair (list 'repeat node min-val max-val) (+ after-max 1))
                  (pair node pos)))))
          (#t (pair node pos)))))))

; Wrap node with quantifier if present: * + ? {n,m}
(def %regex-wrap-quantifier
  (fn (_ s pos end node)
    (if (>= pos end) (pair node pos)
      (let ((ch (%str-ref s pos)))
        (def lazy (and (< (+ pos 1) end) (= (%str-ref s (+ pos 1)) #\?)))
        (match
          ((= ch #\*)
            (if lazy (pair (list 'lazy-star node) (+ pos 2))
              (pair (list 'star node) (+ pos 1))))
          ((= ch #\+)
            (if lazy (pair (list 'lazy-plus node) (+ pos 2))
              (pair (list 'plus node) (+ pos 1))))
          ((= ch #\?)
            (if lazy (pair (list 'lazy-opt node) (+ pos 2))
              (pair (list 'opt node) (+ pos 1))))
          ((= ch #\{) (%regex-parse-repeat-wrap s (+ pos 1) end node))
          (#t (pair node pos)))))))

; Parse escape sequence
(def %regex-parse-escape
  (fn (_ s pos)
    (def ch (%str-ref s pos))
    (match
      ((= ch #\d) (pair (list 'class (pair 48 57)) (+ pos 1)))
      ((= ch #\D) (pair (list 'nclass (pair 48 57)) (+ pos 1)))
      ((= ch #\w) (pair (list 'class (pair 48 57) (pair 65 90) (pair 97 122) 95) (+ pos 1)))
      ((= ch #\W) (pair (list 'nclass (pair 48 57) (pair 65 90) (pair 97 122) 95) (+ pos 1)))
      ((= ch #\s) (pair (list 'class 32 9 10 13) (+ pos 1)))
      ((= ch #\S) (pair (list 'nclass 32 9 10 13) (+ pos 1)))
      ((= ch #\b) (pair (list 'anchor-word-boundary) (+ pos 1)))
      ((= ch #\B) (pair (list 'anchor-not-word-boundary) (+ pos 1)))
      (#t (pair (list 'lit (int->char (%regex-escape-code (char->int ch)))) (+ pos 1))))))

; A control escape's code, \t \n \r \f \v \a; any other character is itself.
(def %regex-escape-code
  (fn (_ c)
    (match
      ((= c #\t) 9)
      ((= c #\n) 10)
      ((= c #\r) 13)
      ((= c #\f) 12)
      ((= c #\v) 11)
      ((= c #\a) 7)
      (#t c))))

; The POSIX bracket classes, [:NAME:] inside [...]: each name as its
; character codes, with the entries it adds to the class.
(def %regex-posix-classes
  (list
    (pair (list #\a #\l #\p #\h #\a) (list (pair 65 90) (pair 97 122)))
    (pair (list #\d #\i #\g #\i #\t) (list (pair 48 57)))
    (pair (list #\a #\l #\n #\u #\m) (list (pair 48 57) (pair 65 90) (pair 97 122)))
    (pair (list #\u #\p #\p #\e #\r) (list (pair 65 90)))
    (pair (list #\l #\o #\w #\e #\r) (list (pair 97 122)))
    (pair (list #\s #\p #\a #\c #\e) (list (pair 9 13) 32))
    (pair (list #\b #\l #\a #\n #\k) (list 9 32))
    (pair (list #\p #\u #\n #\c #\t) (list (pair 33 47) (pair 58 64) (pair 91 96) (pair 123 126)))
    (pair (list #\p #\r #\i #\n #\t) (list (pair 32 126)))
    (pair (list #\g #\r #\a #\p #\h) (list (pair 33 126)))
    (pair (list #\c #\n #\t #\r #\l) (list (pair 0 31) 127))
    (pair (list #\x #\d #\i #\g #\i #\t) (list (pair 48 57) (pair 65 70) (pair 97 102)))))

; The POSIX class at i, where s holds [: : (entries . the position after
; its :]), or () when no known name closes there.
(def %regex-posix-at
  (fn (_ s i end)
    (def name-at
      (fn (self cs j)
        (if (null? cs)
          (if (< (+ j 1) end)
            (if (= (char->int (%str-ref s j)) #\:)
              (if (= (char->int (%str-ref s (+ j 1))) #\]) (+ j 2) ())
              ())
            ())
          (if (< j end)
            (if (= (char->int (%str-ref s j)) (first cs)) (self (rest cs) (+ j 1)) ())
            ()))))
    (def go
      (fn (self cls)
        (if (null? cls) ()
          (let ((next (name-at (first (first cls)) (+ i 2))))
            (if (null? next) (self (rest cls)) (pair (rest (first cls)) next))))))
    (go %regex-posix-classes)))

; es pushed onto acc, one by one
(def %regex-push-all
  (fn (self es acc)
    (if (null? es) acc (self (rest es) (pair (first es) acc)))))

; Parse character class [...] or [^...]
(def %regex-parse-class
  (fn (_ s pos end)
    (def negated (and (< pos end) (= (%str-ref s pos) #\^)))
    (def start (if negated (+ pos 1) pos))
    (def label (if negated 'nclass 'class))
    (def %go
      (fn (self i acc)
        (if (>= i end) (pair (pair label (%reverse acc)) i)
          (let ((ch (char->int (%str-ref s i))))
            (match
              ((= ch #\])
                (pair (pair label (%reverse acc)) (+ i 1)))
              ; Escape inside class: \d \w \s etc. expand to ranges/literals
              ((= ch #\\)
                (if (>= (+ i 1) end) (self (+ i 1) (pair ch acc))
                  (let ((esc (char->int (%str-ref s (+ i 1)))))
                    (match
                      ((= esc #\d) (self (+ i 2) (pair (pair 48 57) acc)))
                      ((= esc #\w) (self (+ i 2) (pair 95 (pair (pair 97 122) (pair (pair 65 90) (pair (pair 48 57) acc))))))
                      ((= esc #\s) (self (+ i 2) (pair 13 (pair 10 (pair 9 (pair 32 acc))))))
                      (#t (self (+ i 2) (pair (%regex-escape-code esc) acc)))))))
              ; POSIX class: [:space:] and its siblings add their entries
              ((and (= ch #\[)
                    (and (< (+ i 1) end) (= (char->int (%str-ref s (+ i 1))) #\:)))
                (let ((hit (%regex-posix-at s i end)))
                  (if (null? hit) (self (+ i 1) (pair ch acc))
                    (self (rest hit) (%regex-push-all (first hit) acc)))))
              ; Range: a-z.  A - just before the closing ] is a literal
              ; (POSIX), so [+-] is the two characters, not + to ].
              ((and (< (+ i 2) end)
                    (and (= (char->int (%str-ref s (+ i 1))) #\-)
                         (not (= (char->int (%str-ref s (+ i 2))) #\]))))
                (let ((hi (char->int (%str-ref s (+ i 2)))))
                  (self (+ i 3) (pair (pair ch hi) acc))))
              (#t (self (+ i 1) (pair ch acc))))))))
    (%go start ())))

; Forward-declare mutually recursive parse functions
(def %regex-parse-atom ())
(def %regex-parse-group ())
(def %regex-parse-alt-full ())
(def %regex-parse-seq ())

; --- Set parse functions (mutually recursive) ---

(set! %regex-parse-atom
  (fn (_ s i end)
    (let ((ch (%str-ref s i)))
      (match
        ((= ch #\.)
          (pair (list 'any) (+ i 1)))
        ((= ch #\\)
          (if (>= (+ i 1) end) (pair (list 'lit ch) (+ i 1))
            (%regex-parse-escape s (+ i 1))))
        ((= ch #\[)
          (%regex-parse-class s (+ i 1) end))
        ((= ch #\()
          (let ((inner (%regex-parse-group s (+ i 1) end)))
            (pair (list 'group (first inner)) (rest inner))))
        (#t
          (pair (list 'lit ch) (+ i 1)))))))

(set! %regex-parse-group
  (fn (_ s pos end)
    (def content (%regex-parse-alt-full s pos end 1))
    (def nodes (first content))
    (def close-pos (rest content))
    (pair nodes (if (and (< close-pos end) (= (%str-ref s close-pos) #\)))
                  (+ close-pos 1) close-pos))))

(set! %regex-parse-alt-full
  (fn (_ s pos end depth)
    (def left (%regex-parse-seq s pos end depth))
    (def left-nodes (first left))
    (def left-pos (rest left))
    (if (and (< left-pos end) (= (%str-ref s left-pos) #\|))
      (let ((right (%regex-parse-alt-full s (+ left-pos 1) end depth)))
        (pair (list (list 'alt left-nodes (first right))) (rest right)))
      left)))

(set! %regex-parse-seq
  (fn (_ s pos end depth)
    (def %go
      (fn (self i acc)
        (if (>= i end) (pair (%reverse acc) i)
          (let ((ch (%str-ref s i)))
            (match
              ((and (= ch #\)) (> depth 0)) (pair (%reverse acc) i))
              ((= ch #\|) (pair (%reverse acc) i))
              ((= ch #\^) (self (+ i 1) (pair (list 'anchor-start) acc)))
              ((= ch #\$) (self (+ i 1) (pair (list 'anchor-end) acc)))
              (#t
                (let ((atom (%regex-parse-atom s i end)))
                  (def node (first atom))
                  (def next-i (rest atom))
                  (let ((q (%regex-wrap-quantifier s next-i end node)))
                    (self (rest q) (pair (first q) acc))))))))))
    (%go pos ())))

; Top-level parse: pattern string to AST node list
; Number the groups in OPEN order (1-based, the convention $N follows):
; the parser emits (group nodes); this pass rewrites to (group N nodes),
; walking group bodies, alt branches, and quantifier inners. A one-cell
; counter box threads the numbering (per-activation state rides params;
; the box keeps the walk purely top-down).
(def %regex-number-groups
  (fn (_ nodes)
    (def counter (pair 0 ()))
    (def walk-one ())
    (def walk-list
      (fn (self ns)
        (if (null? ns) ()
          (pair (walk-one (first ns)) (self (rest ns))))))
    (set! walk-one
      (fn (_ node)
        (def label (first node))
        (match
          ((eq? label 'group)
            (do (%set-first! counter (+ (first counter) 1))
                (let ((n (first counter)))
                  (let ((body (walk-list (first (rest node)))))
                    ; Slot 3 = body (write/reconstruct reads it); slot 4 =
                    ; the exec splice (g-open N) ++ body ++ ((g-close N)),
                    ; built once here so the matcher never rebuilds it.
                    (list 'group n body
                      (pair (list 'g-open n)
                        (%append body (list (list 'g-close n)))))))))
          ((eq? label 'alt)
            (list 'alt (walk-list (first (rest node)))
                       (walk-list (first (rest (rest node))))))
          ((eq? label 'star) (list 'star (walk-one (first (rest node)))))
          ((eq? label 'plus) (list 'plus (walk-one (first (rest node)))))
          ((eq? label 'opt) (list 'opt (walk-one (first (rest node)))))
          ((eq? label 'lazy-star) (list 'lazy-star (walk-one (first (rest node)))))
          ((eq? label 'lazy-plus) (list 'lazy-plus (walk-one (first (rest node)))))
          ((eq? label 'lazy-opt) (list 'lazy-opt (walk-one (first (rest node)))))
          ((eq? label 'repeat)
            (list 'repeat (walk-one (first (rest node)))
                  (first (rest (rest node)))
                  (first (rest (rest (rest node))))))
          (#t node))))
    (walk-list nodes)))

(set! %regex-parse
  (fn (_ pattern)
    (def len (%str-length pattern))
    (def result (%regex-parse-alt-full pattern 0 len 0))
    (%regex-number-groups (first result))))

(def %regex ())
(def %regex-read ())

; --- Type definition ---

(set! %regex
  (type-make
    "REGEX"
    (list
      (pair
        'call
        (fn (_ self . args)
          (def input (first args))
          (def end (%str-length input))
          ; exec returns a STATE (pos . caps) since #23
          (def result (%regex-exec (first self) input 0 end ()))
          (if (and result (= (first result) end)) #t #f)))
      (pair
        'write
        (fn (_ self)
          (display "#/")
          (%regex-write (first self))
          (display "/"))))))

(set! %regex-read
  (fn (_ . args) (type-make-instance %regex (first args))))

; --- Captures to texts (#23) ---
; A winning exec state's caps hold finished (N start end) triples,
; most recent first; a group under a quantifier appears once per
; iteration, head = last. Build ((0 . whole) (N . text) ...) keeping
; the FIRST entry seen per N, sorted by N.
(def %regex-caps->alist
  (fn (_ str start endpos caps)
    (def seen-add
      (fn (self cs acc)
        (if (null? cs) acc
          (let ((c (first cs)))
            (if (%assoc-has? (first c) acc)
              (self (rest cs) acc)
              (self (rest cs)
                (pair (pair (first c)
                        (%substring str (first (rest c)) (first (rest (rest c)))))
                      acc)))))))
    ; insertion sort by group number (tiny lists)
    (def ins
      (fn (self e lst)
        (if (null? lst) (list e)
          (if (< (first e) (first (first lst)))
            (pair e lst)
            (pair (first lst) (self e (rest lst)))))))
    (def sort-by-n
      (fn (self lst acc)
        (if (null? lst) acc
          (self (rest lst) (ins (first lst) acc)))))
    (sort-by-n (seen-add caps ())
               (list (pair 0 (%substring str start endpos))))))

; First match at-or-after pos WITH captures:
; (start end ((0 . whole) (N . text) ...)) or ()
(def %regex-find-caps
  (fn (_ str pos rx)
    (def end (%str-length str))
    (def nodes (%rx-nodes rx))
    (def %try
      (fn (self i)
        (if (> i end) ()
          (let ((result (%regex-exec nodes str i end ())))
            (if result
              (list i (first result)
                    (%regex-caps->alist str i (first result) (rest result)))
              (self (+ i 1)))))))
    (%try pos)))

; Expand $N references in a string replacement against a groups alist:
; $0 = whole match, $1..$9 = groups (absent/unmatched -> ""), $$ = "$".
(def %regex-expand-rep
  (fn (_ rep groups)
    (def len (%str-length rep))
    ; Pieces prepend, ONE concat at the end (#333): the per-token
    ; str-append re-copied all prior output -- O(n^2) in the expanded
    ; length, per replacement, per match.
    (def %go
      (fn (self i acc)
        (if (>= i len) (%str-concat (%reverse acc))
          (let ((ch (char->int (%str-ref rep i))))
            (if (not (= ch 36))                       ; $
              (self (+ i 1) (pair (%substring rep i (+ i 1)) acc))
              (if (>= (+ i 1) len)
                (%str-concat (%reverse (pair "$" acc)))
                (let ((nx (char->int (%str-ref rep (+ i 1)))))
                  (match
                    ((= nx 36)                        ; $$
                      (self (+ i 2) (pair "$" acc)))
                    ((if (>= nx 48) (<= nx 57) #f)    ; $N
                      (let ((hit (%assoc-get (- nx 48) groups)))
                        (self (+ i 2) (pair (if (null? hit) "" hit) acc))))
                    (#t (self (+ i 1) (pair "$" acc)))))))))))
    (%go 0 ())))

; A function replacement receives the matched text; a string replacement
; expands $N against the match's groups (#23).
(def %regex-get-replacement
  (fn (_ rep matched groups)
    (if (procedure? rep) (rep matched) (%regex-expand-rep rep groups))))

; The AST inside a compiled regex, with a type guard: handing the exec functions
; a non-REGEX (e.g. the bare AST from (Regex parse) or a plain string) used to
; silently no-op -- (first non-regex) walked garbage that never matched.
(def %rx-nodes
  (fn (_ rx)
    (if (type? rx %regex) (first rx)
      (Err raise 'type "Regex: expected a compiled regex -- use #/.../ or (Regex compile pattern)" ()))))

; The first match at or after pos: (start end), or ().  A pattern that
; opens with ^ can match only at 0 -- there is no multiline mode -- so it
; is tried there once, not again at every later position of the line.
(def %regex-search-from
  (fn (_ nodes str pos end)
    (def anchored (if (pair? nodes) (eq? (first (first nodes)) 'anchor-start) #f))
    (def %try
      (fn (self i)
        (if (> i end) ()
          (let ((result (%regex-exec nodes str i end ())))
            (if result (list i (first result))
              (if anchored () (self (+ i 1))))))))
    (if (if anchored (> pos 0) #f) () (%try pos))))

(def-class Regex ()
  (static
    (method regex? (self (param x ANY "Value to test"))
      (doc "Test whether a value is a regex." (returns BOOL "True if x is a regex")
        (example "(list (Regex regex? #/a/) (Regex regex? \"a\"))" "(#t #f)"))
      (type? x %regex))
    ; Every exec method is subject-LAST (the regex is the final parameter):
    ; the class-call handler appends the dispatched value last, so value-calls
    ; like (#/,/ split "a,b") route to (Regex split "a,b" #/,/).
    (method match (self (param str STRING "Input string")
                        (param rx REGEX "Compiled regex"))
      (doc "Test whether a regex matches an entire string."
        (returns BOOL "True if regex matches the entire string")
        (example "(list (Regex match \"abc\" #/a.c/) (Regex match \"abcd\" #/a.c/))" "(#t #f)"))
      (def end (%str-length str))
      (def result (%regex-exec (%rx-nodes rx) str 0 end ()))
      (if (and result (= (first result) end)) #t #f))
    (method search (self (param str STRING "Input string")
                         (param rx REGEX "Compiled regex"))
      (doc "Search for the first occurrence of a regex pattern in a string."
        (returns LIST "Pair (start end) of first match, or nil if not found")
        (example "(Regex search \"xx123\" #/[0-9]+/)" "(2 5)"))
      (%regex-search-from (%rx-nodes rx) str 0 (%str-length str)))
    (method find-at (self (param str STRING "Input string")
                          (param pos INTEGER "Start position")
                          (param rx REGEX "Compiled regex"))
      (doc "Search for regex starting from position pos."
        (returns LIST "Pair (start end) of match, or nil")
        (example "(Regex find-at \"1a2b\" 1 #/[0-9]/)" "(2 3)"))
      (%regex-search-from (%rx-nodes rx) str pos (%str-length str)))
    (method find (self (param str STRING "Input string")
                       (param rx REGEX "Compiled regex"))
      (doc "Find first match and return the matched substring."
        (returns STRING "Matched substring, or nil")
        (example "(Regex find \"abc123def\" #/[0-9]+/)" "\"123\""))
      (def m (Regex search str rx))
      (if (null? m) ()
        (%substring str (first m) (first (rest m)))))
    (method match-groups (self (param str STRING "Input string")
                               (param rx REGEX "Compiled regex"))
      (doc "Capture-group texts of the FIRST match anywhere in str: an alist
            `((0 . whole-match) (N . group-text) ...)` keyed by group number in
            ( ) OPEN order, sorted.

            A group that did not participate (unmatched alternative) is ABSENT --
            presence door, not a sentinel; a group under a quantifier keeps its
            last iteration. nil when nothing matches."
        (returns ANY "Groups alist, or nil")
        (example "(Assoc get 2 (Regex match-groups \"2026-07-19\" #/([0-9]+)-([0-9]+)-([0-9]+)/))" "\"07\"")
        (example "(Assoc get 0 (Regex match-groups \"key=val\" #/(\\w+)=(\\w+)/))" "\"key=val\"")
        (example "(null? (Regex match-groups \"nope\" #/[0-9]+/))" "#t"))
      (def m (%regex-find-caps str 0 rx))
      (if (null? m) () (first (rest (rest m)))))
    (method find-all (self (param str STRING "Input string")
                           (param rx REGEX "Compiled regex"))
      (doc "Find all non-overlapping matches as a list of substrings."
        (returns LIST "List of matched substrings")
        (example "(Regex find-all \"a1b22c333\" #/[0-9]+/)" "(\"1\" \"22\" \"333\")"))
      (def %go
        (fn (self pos acc)
          (def m (Regex find-at str pos rx))
          (if (null? m) (%reverse acc)
            (let ((start (first m)))
              (def end (first (rest m)))
              (def next (if (= start end) (+ end 1) end))
              (self next (pair (%substring str start end) acc))))))
      (%go 0 ()))
    (method find-all-pos (self (param str STRING "Input string")
                               (param rx REGEX "Compiled regex"))
      (doc "Find all non-overlapping match positions."
        (returns LIST "List of (start end) pairs")
        (example "(Regex find-all-pos \"a1b22\" #/[0-9]+/)" "((1 2) (3 5))"))
      (def %go
        (fn (self pos acc)
          (def m (Regex find-at str pos rx))
          (if (null? m) (%reverse acc)
            (let ((start (first m)))
              (def end (first (rest m)))
              (def next (if (= start end) (+ end 1) end))
              (self next (pair m acc))))))
      (%go 0 ()))
    (method match-count (self (param str STRING "Input string")
                              (param rx REGEX "Compiled regex"))
      (doc "Count the number of non-overlapping matches. (`count` elsewhere
            means total elements; this counts MATCHES.)"
        (returns INTEGER "Number of non-overlapping matches")
        (example "(Regex match-count \"a1b22c333\" #/[0-9]+/)" "3"))
      (%length (Regex find-all-pos str rx)))
    (method replace (self (param str STRING "Input string")
                          (param rep ANY "Replacement string or function")
                          (param rx REGEX "Compiled regex"))
      (doc "Replace the first match. rep can be a string or a function that
            receives the matched text."
        (returns STRING "String with first match replaced")
        (example "(Regex replace \"abc123def\" \"N\" #/[0-9]+/)" "\"abcNdef\""))
      (def m (%regex-find-caps str 0 rx))
      (if (null? m) str
        (let ((groups (first (rest (rest m)))))
          (str-append
            (%substring str 0 (first m))
            (str-append
              (%regex-get-replacement rep (%assoc-get 0 groups) groups)
              (%substring str (first (rest m)) (%str-length str)))))))
    (method replace-all (self (param str STRING "Input string")
                              (param rep ANY "Replacement string or function")
                              (param rx REGEX "Compiled regex"))
      (doc "Replace all matches. rep can be a string or a function that
            receives each matched text."
        (returns STRING "String with all matches replaced")
        (example "(Regex replace-all \"a1b22c333\" \"N\" #/[0-9]+/)" "\"aNbNcN\""))
      (def len (%str-length str))
      ; Segments prepend, ONE concat (#333): the per-match append grew
      ; the accumulator quadratically in the output length.
      (def %go
        (fn (self pos acc)
          (def m (%regex-find-caps str pos rx))
          (if (null? m)
            (%str-concat (%reverse (pair (%substring str pos len) acc)))
            (let ((start (first m)))
              (def end (first (rest m)))
              (def groups (first (rest (rest m))))
              (def next (if (= start end) (+ end 1) end))
              (self next
                (pair (%regex-get-replacement rep (%assoc-get 0 groups) groups)
                      (pair (%substring str pos start) acc)))))))
      (%go 0 ()))
    (method split (self (param str STRING "Input string")
                        (param rx REGEX "Compiled regex"))
      (doc "Split a string at regex matches."
        (returns LIST "List of substrings between matches")
        (example "(Regex split \"a,b,c\" #/,/)" "(\"a\" \"b\" \"c\")")
        (example "(#/,/ split \"a,b,c\")" "(\"a\" \"b\" \"c\")"))
      (def len (%str-length str))
      (def %go
        (fn (self pos acc)
          (def m (Regex find-at str pos rx))
          (if (null? m)
            (%reverse (pair (%substring str pos len) acc))
            (let ((start (first m)))
              (def end (first (rest m)))
              (def next (if (= start end) (+ end 1) end))
              (self next (pair (%substring str pos start) acc))))))
      (%go 0 ()))
    (method exec (self (param nodes LIST "List of AST nodes from a compiled regex")
                       (param str STRING "Input string to match against")
                       (param pos INTEGER "Starting position in the string")
                       (param end INTEGER "End position (string length)"))
      (doc "Execute a regex AST against a string from the given position."
        (returns INTEGER "Final position after match, or nil on failure")
        (example "(Regex exec (Regex parse \"ab\") \"xabc\" 1 4)" "3"))
      (let ((r (%regex-exec nodes str pos end ())))
        (if (null? r) () (first r))))
    (method parse (self (param pattern STRING "Regex pattern string"))
      (doc "Parse a regex pattern string into a bare AST node list. For a value
            the exec methods accept, use `(Regex compile)`."
        (returns LIST "AST node list")
        (example "(Regex parse \"ab\")" "(('lit #\\a) ('lit #\\b))"))
      (%regex-parse pattern))
    (method compile (self (param pattern STRING "Regex pattern string"))
      (doc "Compile a pattern string into a REGEX value -- the programmatic
            twin of the `#/.../` literal, for patterns built at runtime."
        (returns REGEX "Compiled regex, usable with every exec method and as a
                        value-call subject")
        (example "(Regex find \"abc123\" (Regex compile \"[0-9]+\"))" "\"123\""))
      (type-make-instance %regex (%regex-parse pattern)))))

; Value dispatch over the existing match call handler: (rx match s) / (rx find s)
; dispatch to Regex methods; (rx "input") still runs the bare match.
(bind-call-over! %regex Regex)

(doc (provide x/type/regex Regex)
  (note "The literal `#/pattern/` is x/type/regex/literal's: this module
         installs no reader syntax, and `(Regex compile \"pattern\")` makes a
         regex from text.")
  (note "A pattern supports: `. * + ? \\ [class] [^neg] (group) |` alternation
         `^ $` anchors `{n,m}` repetition `\\d \\w \\s`.")
  (example "(Regex find \"abc123def\" #/[0-9]+/)" "\"123\"")
  (example "(Regex replace-all \"a1b2\" \"N\" #/[0-9]+/)" "\"aNbN\"")
  (example "(#/,/ split \"a,b,c\")" "(\"a\" \"b\" \"c\")")
  "Regular expressions with literal syntax; operations homed on the Regex class.")
