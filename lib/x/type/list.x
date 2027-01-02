; list.x -- List: the list/sequence operations as static methods.
;
; Transitional: the global functions in core/list.x still exist; call sites
; migrate to (List ...) and the globals are removed once nothing references them.
; This class loads AFTER object.x (it needs def-class); core/list.x loads before
; it (and the object system) as the low-level layer -- the %-helpers (%map1,
; %any-null?, %for-each1) stay there, shared by both.
;
; Recursion uses `recur` (a method's own self-reference); cross-calls to other
; list operations go through (List ...).
(module x/type/list)
(import x/core/logic equal?)

(import x/type/class)

; N5 (implicit conversion): count/index seats COERCE to INT through the
; conversion catalogue. An already-INT arg costs one type-handle eq?
; (C-static atoms, pointer-stable; nil is typeless so it is checked
; first); anything else converts through %cvt, and only an UNCONVERTIBLE
; value errors. Coercion runs ONCE per public entry -- self-recursive
; walks move into inner `go` fns so the loop never re-probes. Explicit
; control: pre-convert yourself ((Convert to x %int)).
(import x/core/doors int+ int- int< type-of type?)
(def %list-int-type (type-of 0))
; The pair type's handle, for the type? door: the walks below test each
; cell with it, where a pair? costs 7 objects a call.
(def %list-pair-type (type-of (pair 1 2)))
(def %list-cvt (prim-ref (lit convert) (lit to)))
(def %list-int? (fn (_ n) (match ((eq? n ()) #f) (#t (eq? (type-of n) %list-int-type)))))
(def %list->int (fn (_ n what)
  (match
    ((%list-int? n) n)
    (#t ((fn (_ k) (match ((%list-int? k) k) (#t (error what)))) (%list-cvt n %list-int-type))))))

; --- sort ---
; A stable merge sort over a proper list, its pieces made once rather than
; per call.  Stability needs both halves of it: the split takes the first
; half in order, and the merge takes from the left half unless the right
; element comes strictly first, so ties keep their input order.

; l reversed onto tail.
(def %sort-rev-onto
  (fn (loop l tail)
    (match
      ((eq? l ()) tail)
      (#t (loop (rest l) (pair (first l) tail))))))

; (first-half . second-half) of a list of two or more, the first half in
; order: slow steps once for each two steps of fast.
(def %sort-split
  (fn (loop slow fast acc)
    (match
      ((eq? fast ()) (pair (%reverse acc) slow))
      ((eq? (rest fast) ()) (pair (%reverse acc) slow))
      (#t (loop (rest slow) (rest (rest fast)) (pair (first slow) acc))))))

; a and b merged by cmp onto acc, which holds the output reversed; a tie
; takes from a.  Iterative: stack depth does not grow with the output.
(def %sort-merge
  (fn (loop cmp a b acc)
    (match
      ((eq? a ()) (%sort-rev-onto acc b))
      ((eq? b ()) (%sort-rev-onto acc a))
      ((cmp (first b) (first a)) (loop cmp a (rest b) (pair (first b) acc)))
      (#t (loop cmp (rest a) b (pair (first a) acc))))))

; halves sorted by sort, then merged.
(def %sort-halves
  (fn (_ sort cmp halves)
    (%sort-merge cmp (sort cmp (first halves)) (sort cmp (rest halves)) ())))

; lst sorted by cmp.  Recursion depth is log2 of the length.
(def %sort
  (fn (self cmp lst)
    (match
      ((eq? lst ()) lst)
      ((eq? (rest lst) ()) lst)
      (#t (%sort-halves self cmp (%sort-split lst lst ()))))))

; The two walkers the methods share, as module functions.  A method that
; called another through (List ...) paid a class send for it, and length ->
; fold -> from-seq, three selectors sent in turn, walked deep into the
; method table on every call.  The methods below call these directly; the
; class's from-seq and fold are these.
;
; from-seq: lists and nil pass through; anything else goes through Iter.
(def %list-from-seq
  (fn (_ x)
    (match
      ((eq? x ()) x)
      ((type? x %list-pair-type) x)
      (#t (Iter ->list (Iter new x))))))

; fold: first/rest are unchecked C prims, so an improper tail walks off the
; end of the list into UB -- (pair 1 2) is ordinary data, not hostile input.
; The pair? test comes first in the walk and an improper tail raises rather
; than crashes; every walker built on fold (length, reverse, sum, ...) is
; covered by it.
(def %list-fold
  (fn (_ f init lst)
    (def go
      (fn (self acc xs)
        (match
          ((type? xs %list-pair-type) (self (f acc (first xs)) (rest xs)))
          ((eq? xs ()) acc)
          (#t (Err raise (lit type) "List fold: improper list" ())))))
    (go init (%list-from-seq lst))))

; length, reverse and append walk the list themselves: through the fold,
; each element cost a call of the step function on top of the walk's own
; step, ~24 objects an element.  The same pair? test leads each step, so
; an improper tail raises, naming the method.
(def %list-length-go
  (fn (self n xs)
    (match
      ((type? xs %list-pair-type) (self (int+ n 1) (rest xs)))
      ((eq? xs ()) n)
      (#t (Err raise (lit type) "List length: improper list" ())))))
(def %list-reverse-go
  (fn (self acc xs)
    (match
      ((type? xs %list-pair-type) (self (pair (first xs) acc) (rest xs)))
      ((eq? xs ()) acc)
      (#t (Err raise (lit type) "List reverse: improper list" ())))))
; Every list but the last reversed onto one accumulator, which is then
; reversed onto the last: each element before the last list is copied
; twice, and the last list is shared, as it is unchanged.  The walk ends
; on nil and tests no pair type, as %append2's did: a list a child base
; built is made of that base's pairs.
(def %list-onto
  (fn (self l tail) (match ((eq? l ()) tail) (#t (self (rest l) (pair (first l) tail))))))
(def %list-append-go
  (fn (self acc lists)
    (match
      ((eq? lists ()) ())
      ((eq? (rest lists) ()) (%list-onto acc (first lists)))
      (#t (self (%list-onto (first lists) acc) (rest lists))))))

; The integer doors, for counts.

(def-class List ()
  (static
    (method of (self . (param args ANY "Elements, in order"))
      (doc "Variadic literal: the arguments as a list -- `(List of ...)` is
            `(list ...)`, homed on the class for the constructor-verb symmetry."
        (returns LIST "List of the arguments")
        (example "(List of 1 2 3)" "(1 2 3)"))
      args)
    ; --- Folds ---
    (method from-seq (self x)
      (doc "Build a list from any iterable -- the from-X conversion verb
            (`Gen from-seq` is its lazy twin; the boot layer normalizes through
            its private `%as-list` plumbing).

            Lists and nil pass through unchanged; anything else goes through
            `(Iter new)`, which raises `type` on a value it cannot iterate."
        (param x ANY "A list, nil, or iterable (e.g. vector)")
        (returns LIST "The input as a proper list")
        (example "(List from-seq (Vector of 1 2 3))" "(1 2 3)"))
      (%list-from-seq x))
    (method iter (self (param lst LIST "List to iterate"))
      (doc "An iterator over the list's elements."
        (returns ITER "Iterator")
        (example "(Iter ->list (List iter (list 1 2)))" "(1 2)"))
      (Iter new lst))
    (method fold (self f init lst)
      (doc "Fold a function over a list from the left."
        (param f CALLABLE "Binary function: (accumulator, element) -> new
                           accumulator")
        (param init ANY "Initial accumulator value")
        (param lst LIST "List or iterable to fold over")
        (returns ANY "Final accumulated value")
        (example "(List fold + 0 '(1 2 3))" "6"))
      (%list-fold f init lst))
    (method reduce (self f lst)
      (doc "Fold without an initial value; uses the first element."
        (param f CALLABLE "Binary function")
        (param lst LIST "Non-empty list or iterable")
        (example "(List reduce + (list 1 2 3))" "6"))
      (def xs (%list-from-seq lst))
      (%list-fold f (first xs) (rest xs)))
    (method scan (self f init lst)
      (doc "Like fold, but returns a list of all intermediate values."
        (param f CALLABLE "Binary function")
        (param init ANY "Initial accumulator value")
        (param lst LIST "List or iterable")
        (example "(List scan + 0 (list 1 2 3))" "(0 1 3 6)"))
      (def go (fn (self xs a acc)
        (if (eq? xs ()) (%reverse (pair a acc))
          (self (rest xs) (f a (first xs)) (pair a acc)))))
      (go (%list-from-seq lst) init ()))
    (method fold-right (self f init lst)
      (doc "Fold from the right: elements combine last-to-first, callback
            `(f acc element)` like `fold`."
        (param f CALLABLE "Binary function: (accumulator, element) -> new
                           accumulator")
        (param init ANY "Initial accumulator value")
        (param lst LIST "List or iterable")
        (returns ANY "Final accumulated value")
        (example "(List fold-right (fn (_ acc x) (pair x acc)) () (list 1 2 3))" "(1 2 3)"))
      ; Right fold = left fold over the reversal; iterative (#336).
      (def go (fn (self xs a)
        (if (eq? xs ()) a (self (rest xs) (f a (first xs))))))
      (go (%reverse (%list-from-seq lst)) init))
    ; --- Basics ---
    (method length (self lst)
      (doc "Return the number of elements."
        (param lst LIST "List or iterable")
        (example "(List length (list 1 2 3))" "3"))
      (%list-length-go 0 (%list-from-seq lst)))
    (method ref (self n lst)
      (doc "Return the element at index n (zero-based; negative counts from the
            end; coerced to INT); errors when n is unconvertible or out of
            range."
        (param n INTEGER "Zero-based index (negative counts from the end)")
        (param lst LIST "List")
        (example "(List ref 1 (list 10 20 30))" "20")
        (example "(List ref -1 (list 10 20 30))" "30"))
      ; first/rest are unchecked C prims (UB on a non-pair -- segfaults on
      ; 32-bit); the pair? guard in the walk makes an overrun an error, not a
      ; crash. The entry coerces ONCE (a nil from a piped index-search miss is
      ; unconvertible and fails loudly here); only the negative case pays the
      ; length walk.
      (def i (%list->int n "List ref: index not convertible to INT"))
      (def go (fn (self j xs)
        (match
          ((type? xs %list-pair-type)
            (match ((eq? j 0) (first xs)) (#t (self (int- j 1) (rest xs)))))
          (#t (Err raise (lit index) "List ref: index out of range" ())))))
      (match
        ((int< i 0)
          ((fn (_ k)
             (match ((int< k 0) (Err raise (lit index) "List ref: index out of range" ())) (#t (go k lst))))
           (int+ i (List length lst))))
        (#t (go i lst))))
    (method last (self lst)
      (doc "Return the last element of a list."
        (param lst LIST "Non-empty list")
        (example "(List last (list 1 2 3))" "3"))
      (if (eq? (rest lst) ()) (first lst) (recur self (rest lst))))
    ; The rest of #336's fixes (#300 caught the stragglers): every
    ; (pair x (recur ...)) walk below was NON-TAIL -- C-stack depth =
    ; list length, a segfault at ~10^4 elements (List range 10000 died
    ; in the stress lane).  All converted to accumulate-and-reverse or
    ; prefix-splice go loops; helpers defined BEFORE their users.
    (method init (self lst)
      (doc "Return all elements except the last."
        (param lst LIST "Non-empty list")
        (example "(List init (list 1 2 3))" "(1 2)"))
      (def go (fn (self xs acc)
        (if (eq? (rest xs) ()) (%reverse acc)
          (self (rest xs) (pair (first xs) acc)))))
      (go lst ()))
    (method append (self . args)
      (doc "Concatenate zero or more lists."
        (example "(List append (list 1 2) (list 3))" "(1 2 3)"))
      (%list-append-go () args))
    (method prepend (self x lst)
      (doc "Add an element to the front of a list."
        (param x ANY "Element to prepend")
        (param lst LIST "List")
        (example "(List prepend 0 (list 1 2))" "(0 1 2)"))
      (pair x lst))
    (method reverse (self lst)
      (doc "Reverse a list."
        (param lst LIST "List or iterable")
        (example "(List reverse (list 1 2 3))" "(3 2 1)"))
      (%list-reverse-go () (%list-from-seq lst)))
    (method flatten (self lst)
      (doc "Recursively flatten nested lists into a single list."
        (param lst LIST "Nested list")
        (example "(List flatten (list 1 (list 2 (list 3))))" "(1 2 3)"))
      ; Reverse-flatten onto acc: spine calls are tail; only structural
      ; NESTING recurses (depth = nesting, not length).
      (def go (fn (self x acc)
        (match
          ((eq? x ()) acc)
          ((pair? (first x)) (self (rest x) (self (first x) acc)))
          (#t (self (rest x) (pair (first x) acc))))))
      (%reverse (go lst ())))
    ; --- Iteration ---
    (method map (self f . lsts)
      (doc "Apply a function to each element. Supports multiple lists."
        (param f CALLABLE "Function to apply")
        (param lsts LIST "One or more lists")
        (returns LIST "New list")
        (example "(List map (fn (_ x) (* x 2)) (list 1 2 3))" "(2 4 6)")
        (example "(List map + (list 1 2) (list 10 20))" "(11 22)"))
      (def ls (%map1 %list-from-seq lsts))
      (match
        ((eq? (rest ls) ()) (%map1 f (first ls)))
        (#t
          ((fn (self ls acc)
             (if (%any-null? ls) (%reverse acc)
               (self (%map1 rest ls) (pair (apply f (%map1 first ls)) acc))))
           ls ()))))
    ; Inner go loops (#336), the fold precedent: `recur` re-entered the
    ; method and re-ran the from-seq normalization dispatch on EVERY
    ; tail; the accumulate-and-reverse pattern also makes the walks
    ; iterative -- the old (pair x (recur ...)) bodies were non-tail
    ; and overflowed the C stack on ~10^5-element lists (these repeat
    ; segfaults, #333).
    (method filter (self pred lst)
      (doc "Return elements that satisfy a predicate."
        (param pred CALLABLE "Predicate function")
        (param lst LIST "List or iterable")
        (returns LIST "Filtered list")
        (example "(List filter (fn (_ x) (< x 3)) (list 1 2 3 4))" "(1 2)"))
      (def go (fn (self xs acc)
        (match
          ((eq? xs ()) (%reverse acc))
          ((pred (first xs)) (self (rest xs) (pair (first xs) acc)))
          (#t (self (rest xs) acc)))))
      (go (%list-from-seq lst) ()))
    (method for-each (self f . lsts)
      (doc "Apply a function to each element for side effects."
        (param f CALLABLE "Function to apply")
        (param lsts LIST "One or more lists")
        (sample "(List for-each display (list 1 2 3))" "prints 123"))
      (def ls (%map1 %list-from-seq lsts))
      (match
        ((eq? (rest ls) ()) (%for-each1 f (first ls)))
        (#t
          ((fn (self ls)
             (if (%any-null? ls) ()
               (do (apply f (%map1 first ls)) (self (%map1 rest ls)))))
           ls))))
    (method flat-map (self f lst)
      (doc "Map then flatten one level."
        (param f CALLABLE "Function returning a list")
        (param lst LIST "List or iterable")
        (example "(List flat-map (fn (_ x) (list x x)) (list 1 2))" "(1 1 2 2)"))
      ; Helper first: a closure only sees sibling defs made BEFORE it.
      (def %rev-onto (fn (self l acc)
        (match ((eq? l ()) acc) (#t (self (rest l) (pair (first l) acc))))))
      (def go (fn (self xs acc)
        (if (eq? xs ()) (%reverse acc)
          (self (rest xs) (%rev-onto (f (first xs)) acc)))))
      (go (%list-from-seq lst) ()))
    ; --- Predicates ---
    (method any? (self pred lst)
      (doc "Return #t if any element satisfies the predicate."
        (param pred CALLABLE "Predicate function")
        (param lst LIST "List or iterable")
        (example "(List any? (fn (_ x) (< 2 x)) (list 1 2 3))" "#t"))
      (def go (fn (self xs)
        (match
          ((eq? xs ()) #f)
          ((pred (first xs)) #t)
          (#t (self (rest xs))))))
      (go (%list-from-seq lst)))
    (method all? (self pred lst)
      (doc "Return #t if all elements satisfy the predicate."
        (param pred CALLABLE "Predicate function")
        (param lst LIST "List or iterable")
        (example "(List all? (fn (_ x) (< 0 x)) (list 1 2 3))" "#t"))
      (def go (fn (self xs)
        (match
          ((eq? xs ()) #t)
          ((not (pred (first xs))) #f)
          (#t (self (rest xs))))))
      (go (%list-from-seq lst)))
    (method none? (self pred lst)
      (doc "Return #t if no element satisfies the predicate."
        (param pred CALLABLE "Predicate function")
        (param lst LIST "List or iterable")
        (example "(List none? (fn (_ x) (< 3 x)) (list 1 2 3))" "#t"))
      (not (List any? pred lst)))
    (method empty? (self lst)
      (doc "Return #t if the list is empty."
        (param lst LIST "List")
        (example "(List empty? ())" "#t"))
      (eq? lst ()))
    ; --- Combinators ---
    ; Function combinators (complement/partial/juxt/both/either/all-pass/
    ; any-pass) moved to the Fn class -- that is what Fn is for.
    (method reject (self pred lst)
      (doc "Return elements that do NOT satisfy a predicate."
        (param pred CALLABLE "Predicate function")
        (param lst LIST "List")
        (returns LIST "Filtered list")
        (example "(List reject (fn (_ x) (< x 3)) (list 1 2 3 4))" "(3 4)"))
      (List filter (Fn complement pred) lst))
    ; concat was byte-identical to append -- one name, one operation.
    (method min (self lst)
      (doc "The least element (by `<`); errors on an empty list."
        (param lst LIST "Non-empty list")
        (returns ANY "The least element")
        (example "(List min (list 3 1 2))" "1"))
      (if (eq? lst ()) (Err raise (lit value) "List min: empty list" ())
        (%list-fold (fn (_ m x) (if (< x m) x m)) (first lst) (rest lst))))
    (method max (self lst)
      (doc "The greatest element (by `<`); errors on an empty list."
        (param lst LIST "Non-empty list")
        (returns ANY "The greatest element")
        (example "(List max (list 3 1 2))" "3"))
      (if (eq? lst ()) (Err raise (lit value) "List max: empty list" ())
        (%list-fold (fn (_ m x) (if (< m x) x m)) (first lst) (rest lst))))
    (method sum (self lst)
      (doc "Sum all elements of a list."
        (param lst LIST "List of numbers")
        (returns INTEGER "Sum")
        (example "(List sum (list 1 2 3))" "6"))
      (%list-fold + 0 lst))
    (method product (self lst)
      (doc "Multiply all elements of a list."
        (param lst LIST "List of numbers")
        (returns INTEGER "Product")
        (example "(List product (list 1 2 3 4))" "24"))
      (%list-fold * 1 lst))
    ; --- Search ---
    (method find (self pred lst)
      (doc "Return the first element satisfying a predicate, or nil."
        (param pred CALLABLE "Predicate function")
        (param lst LIST "List or iterable")
        (example "(List find (fn (_ x) (< 1 x)) (list 1 2 3))" "2"))
      (def go (fn (self xs)
        (match
          ((eq? xs ()) ())
          ((pred (first xs)) (first xs))
          (#t (self (rest xs))))))
      (go (%list-from-seq lst)))
    (method find-index (self pred lst)
      (doc "Return the index of the first element satisfying a predicate."
        (param pred CALLABLE "Predicate function")
        (param lst LIST "List or iterable")
        (returns ANY "Zero-based index, or nil if not found")
        (example "(List find-index (fn (_ x) (< 1 x)) (list 1 2 3))" "1"))
      (def go
        (fn (self i xs)
          (match
            ((eq? xs ()) ())
            ((pred (first xs)) i)
            (#t (self (int+ i 1) (rest xs))))))
      (go 0 (%list-from-seq lst)))
    (method index-of (self x lst)
      (doc "Return the index of the first occurrence of a value."
        (param x ANY "Value to find")
        (param lst LIST "List")
        (returns ANY "Zero-based index, or nil if not found")
        (example "(List index-of 20 (list 10 20 30))" "1"))
      (List find-index (fn (_ el) (equal? el x)) lst))
    (method includes? (self x lst)
      (doc "Test if a list contains a value."
        (param x ANY "Value to search for")
        (param lst LIST "List or iterable")
        (returns BOOL "t if found")
        (example "(List includes? 2 (list 1 2 3))" "#t"))
      (def go (fn (self xs)
        (match
          ((eq? xs ()) #f)
          ((equal? x (first xs)) #t)
          (#t (self (rest xs))))))
      (go (%list-from-seq lst)))
    (method count-if (self pred lst)
      (doc "Count elements satisfying a predicate."
        (param pred CALLABLE "Predicate function")
        (param lst LIST "List or iterable")
        (returns INTEGER "Count of matching elements")
        (example "(List count-if (fn (_ x) (< 1 x)) (list 1 2 3))" "2"))
      (%list-fold (fn (_ acc x) (if (pred x) (int+ acc 1) acc)) 0 lst))
    ; --- Slicing ---
    (method take (self n lst)
      (doc "Take the first n elements of a list (n coerced to INT)."
        (param n INTEGER "Number of elements")
        (param lst LIST "List")
        (example "(List take 2 (list 1 2 3))" "(1 2)"))
      (def k (%list->int n "List take: count not convertible to INT"))
      (def go (fn (self j xs acc)
        (if (and (int< 0 j) (not (eq? xs ())))
          (self (int- j 1) (rest xs) (pair (first xs) acc))
          (%reverse acc))))
      (go k lst ()))
    (method chunk (self n lst)
      (doc "Split a list into successive n-element sublists; the last may be
            shorter."
        (param n INTEGER "Chunk size (must be > 0)")
        (param lst LIST "List")
        (returns LIST "List of chunks")
        (example "(List chunk 2 (list 1 2 3 4 5))" "((1 2) (3 4) (5))"))
      (def k (%list->int n "List chunk: size not convertible to INT"))
      (def go (fn (self xs acc)
        (if (eq? xs ()) (%reverse acc)
          (self (List drop k xs) (pair (List take k xs) acc)))))
      (if (<= k 0) (Err raise (lit value) "List chunk: size must be positive" ()) (go lst ())))
    (method drop (self n lst)
      (doc "Drop the first n elements of a list (n coerced to INT)."
        (param n INTEGER "Number of elements to skip")
        (param lst LIST "List")
        (example "(List drop 2 (list 1 2 3))" "(3)"))
      (def k (%list->int n "List drop: count not convertible to INT"))
      (def go (fn (self j xs)
        (if (and (int< 0 j) (not (eq? xs ()))) (self (int- j 1) (rest xs)) xs)))
      (go k lst))
    (method take-while (self pred lst)
      (doc "Take elements from the front while predicate holds."
        (param pred CALLABLE "Predicate function")
        (param lst LIST "List")
        (example "(List take-while (fn (_ x) (< x 3)) (list 1 2 3 1))" "(1 2)"))
      (def go (fn (self xs acc)
        (if (if (eq? xs ()) #t (not (pred (first xs)))) (%reverse acc)
          (self (rest xs) (pair (first xs) acc)))))
      (go lst ()))
    (method drop-while (self pred lst)
      (doc "Drop elements from the front while predicate holds."
        (param pred CALLABLE "Predicate function")
        (param lst LIST "List")
        (example "(List drop-while (fn (_ x) (< x 3)) (list 1 2 3 1))" "(3 1)"))
      (match
        ((eq? lst ()) ())
        ((pred (first lst)) (recur self pred (rest lst)))
        (#t lst)))
    (method split-at (self n lst)
      (doc "Split a list at position n."
        (param n INTEGER "Split position")
        (param lst LIST "List")
        (returns LIST "Pair of (taken dropped)")
        (example "(List split-at 2 (list 1 2 3))" "((1 2) (3))"))
      (list (List take n lst) (List drop n lst)))
    (method slice (self start end lst)
      (doc "Extract a slice from start to end -- the slice convention:
            `(start, end-exclusive)`."
        (param start INTEGER "Start index (inclusive)")
        (param end INTEGER "End index (exclusive)")
        (param lst LIST "List")
        (example "(List slice 1 3 (list 10 20 30 40))" "(20 30)"))
      (List take (- end start) (List drop start lst)))
    (method sub (self start n lst)
      (doc "Extract n elements from start -- the sub convention:
            `(start, length)`; the counted twin of `slice`."
        (param start INTEGER "Start index (inclusive)")
        (param n INTEGER "Number of elements")
        (param lst LIST "List")
        (example "(List sub 1 2 (list 10 20 30 40))" "(20 30)"))
      (List take n (List drop start lst)))
    ; --- Generators ---
    (method range (self start end)
      (doc "Generate a list of integers from start to end (both coerced to
            INT)."
        (param start INTEGER "Start value (inclusive)")
        (param end INTEGER "End value (exclusive)")
        (returns LIST "List of integers")
        (example "(List range 0 5)" "(0 1 2 3 4)"))
      (def a (%list->int start "List range: start not convertible to INT"))
      (def b (%list->int end "List range: end not convertible to INT"))
      ; Built from the end, so the list is made in one pass, and counted on
      ; the integer doors: both bounds are INTs by now.
      (def go (fn (self i acc)
        (if (int< i a) acc (self (int- i 1) (pair i acc)))))
      (go (int- b 1) ()))
    (method repeat (self n x)
      (doc "Create a list of n copies of a value (n coerced to INT); count
            first, matching `(Str8 repeat n s)`."
        (param n INTEGER "Number of repetitions")
        (param x ANY "Value to repeat")
        (returns LIST "List of repeated values")
        (example "(List repeat 3 0)" "(0 0 0)"))
      (def k (%list->int n "List repeat: count not convertible to INT"))
      (def go (fn (self j acc)
        (if (int< 0 j) (self (int- j 1) (pair x acc)) acc)))
      (go k ()))
    (method times (self n f)
      (doc "Apply a function to each index 0..n-1, collecting results (n
            coerced to INT). Count first, per the constructor-count rule (was
            `(f n)` before the V6 adjudication)."
        (param n INTEGER "Number of iterations")
        (param f CALLABLE "Function: index -> value")
        (returns LIST "List of results")
        (example "(List times 3 (fn (_ i) (* i i)))" "(0 1 4)"))
      (def k (%list->int n "List times: count not convertible to INT"))
      (def go (fn (self i acc)
        (if (int< i k) (self (int+ i 1) (pair (f i) acc)) (%reverse acc))))
      (go 0 ()))
    (method unfold (self pred f g seed)
      (doc "Build a list by repeatedly applying step and value functions to a
            seed."
        (param pred CALLABLE "Stop predicate: seed -> boolean")
        (param f CALLABLE "Value function: seed -> element")
        (param g CALLABLE "Step function: seed -> next-seed")
        (param seed ANY "Initial seed value")
        (returns LIST "Generated list")
        (example "(List unfold (fn (_ n) (< 3 n)) (fn (_ n) (* n n)) (fn (_ n) (+ n 1)) 1)" "(1 4 9)"))
      (def go (fn (self seed acc)
        (if (pred seed) (%reverse acc)
          (self (g seed) (pair (f seed) acc)))))
      (go seed ()))
    (method iterate (self f n x)
      (doc "Generate n values by repeatedly applying f (n coerced to INT)."
        (param f CALLABLE "Step function")
        (param n INTEGER "Number of iterations")
        (param x ANY "Initial value")
        (returns LIST "List of iterated values")
        (example "(List iterate (fn (_ x) (* x 2)) 4 1)" "(1 2 4 8)"))
      (def k (%list->int n "List iterate: count not convertible to INT"))
      (def go (fn (self j v acc)
        (if (<= j 0) (%reverse acc) (self (- j 1) (f v) (pair v acc)))))
      (go k x ()))
    (method zip (self a b)
      (doc "Pair up corresponding elements from two lists as assocs -- the
            result is an alist, so it feeds `Dict from-alist` and the Assoc API
            directly."
        (param a LIST "First elements (keys)")
        (param b LIST "Second elements (values)")
        (returns LIST "Alist of `(a . b)` assocs")
        (example "(List zip (list 1 2) (list 7 8))" "((1 . 7) (2 . 8))"))
      (def go (fn (self a b acc)
        (if (if (eq? a ()) #t (eq? b ())) (%reverse acc)
          (self (rest a) (rest b) (pair (pair (first a) (first b)) acc)))))
      (go a b ()))
    (method zip-with (self f a b)
      (doc "Combine corresponding elements from two lists using a function."
        (param f CALLABLE "Combining function")
        (param a LIST "First list")
        (param b LIST "Second list")
        (returns LIST "Combined list")
        (example "(List zip-with + (list 1 2) (list 10 20))" "(11 22)"))
      (def go (fn (self a b acc)
        (if (if (eq? a ()) #t (eq? b ())) (%reverse acc)
          (self (rest a) (rest b) (pair (f (first a) (first b)) acc)))))
      (go a b ()))
    (method unzip (self alist)
      (doc "Invert zip: an alist of `(a . b)` assocs becomes a list of two
            lists."
        (param alist LIST "Alist of `(a . b)` assocs")
        (returns LIST "(firsts seconds)")
        (example "(List unzip (List zip (list 1 2) (list \"a\" \"b\")))" "((1 2) (\"a\" \"b\"))"))
      (list (List map first alist)
            (List map rest alist)))
    (method interleave (self a b)
      (doc "Alternate elements from two lists, stopping at the shorter."
        (param a LIST "First list")
        (param b LIST "Second list")
        (returns LIST "(a1 b1 a2 b2 ...)")
        (example "(List interleave (list 1 3) (list 2 4))" "(1 2 3 4)"))
      (def go (fn (self a b acc)
        (if (if (eq? a ()) #t (eq? b ())) (%reverse acc)
          (self (rest a) (rest b) (pair (first b) (pair (first a) acc))))))
      (go a b ()))
    ; --- Transformation ---
    (method partition (self pred lst)
      (doc "Split a list into elements that match and don't match a predicate."
        (param pred CALLABLE "Predicate function")
        (param lst LIST "List")
        (example "(List partition (fn (_ x) (< x 3)) (list 1 2 3 4))" "((1 2) (3 4))"))
      (def go
        (fn (self xs yes no)
          (match
            ((eq? xs ()) (list (List reverse yes) (List reverse no)))
            ((pred (first xs)) (self (rest xs) (pair (first xs) yes) no))
            (#t (self (rest xs) yes (pair (first xs) no))))))
      (go lst () ()))
    (method group-by (self f lst)
      (doc "Group list elements by a key function. Two elements are in one
            group where their keys are `equal?`, so a key may be a string or a
            list."
        (param f CALLABLE "Key function: element -> group key")
        (param lst LIST "List")
        (returns LIST "Alist of `(key . elements)`, keys in first-seen order")
        (example "(List group-by (fn (_ x) (< x 3)) (list 1 2 3 4))" "((#t 1 2) (#f 3 4))"))
      ; Prepend into each group (O(1)) and reverse once at the end -- the old
      ; per-element (List append group (list val)) was O(n^2) on skewed keys.
      (def add-to-group
        (fn (_ alist key val)
          (def %rev-onto (fn (self l tail)
            (match ((eq? l ()) tail) (#t (self (rest l) (pair (first l) tail))))))
          (def go (fn (self pre xs)
            (match
              ((eq? xs ()) (%rev-onto pre (list (pair key (list val)))))
              ((equal? (first (first xs)) key)
                (%rev-onto pre
                  (pair (pair key (pair val (rest (first xs)))) (rest xs))))
              (#t (self (pair (first xs) pre) (rest xs))))))
          (go () alist)))
      (List map (fn (_ g) (pair (first g) (%reverse (rest g))))
        (%list-fold (fn (_ acc x) (add-to-group acc (f x) x)) () lst)))
    (method sort (self cmp lst)
      (doc "Stable merge sort using a comparison function: equal-key elements
            keep their input order."
        (param cmp CALLABLE "Comparison: `(a b) -> #t` if a comes strictly
                             first")
        (param lst LIST "List or iterable")
        (example "(List sort < (list 3 1 2))" "(1 2 3)"))
      (%sort cmp (%list-from-seq lst)))
    (method sort-by (self f lst)
      (doc "Sort by a key function (ascending)."
        (param f CALLABLE "Key function: element -> comparable value")
        (param lst LIST "List")
        (example "(List sort-by rest (list (pair 1 20) (pair 2 10)))" "((2 . 10) (1 . 20))"))
      (%sort (fn (_ a b) (< (f a) (f b))) (%list-from-seq lst)))
    (method distinct (self lst)
      (doc "Remove ALL duplicates (`equal?`), keeping each element's first
            occurrence -- unlike `uniq`, no sorting needed."
        (param lst LIST "List")
        (returns LIST "lst without later duplicates")
        (example "(List distinct (list 1 2 1 3 2))" "(1 2 3)")
        (note "O(n^2) via `equal?`, so it works for every element type;
               hashable elements (symbols/strings/ints/chars) can dedupe O(n)
               through x/type/set instead."))
      (let go ((xs lst) (seen ()) (acc ()))
        (match
          ((eq? xs ()) (%reverse acc))
          ((List includes? (first xs) seen) (go (rest xs) seen acc))
          (#t (go (rest xs) (pair (first xs) seen) (pair (first xs) acc))))))
    (method uniq (self lst)
      (doc "Remove consecutive duplicates from a sorted list."
        (param lst LIST "Sorted list")
        (example "(List uniq (list 1 1 2 2 3))" "(1 2 3)"))
      (def go (fn (self xs acc)
        (match
          ((eq? xs ()) (%reverse acc))
          ((eq? (rest xs) ()) (%reverse (pair (first xs) acc)))
          ((equal? (first xs) (first (rest xs))) (self (rest xs) acc))
          (#t (self (rest xs) (pair (first xs) acc))))))
      (go lst ()))
    (method uniq-by (self f lst)
      (doc "Remove consecutive duplicates by key function."
        (param f CALLABLE "Key function")
        (param lst LIST "Sorted list")
        (example "(List uniq-by first (list (list 1 10) (list 1 11) (list 2 12)))" "((1 10) (2 12))"))
      (match
        ((eq? lst ()) ())
        ((eq? (rest lst) ()) lst)
        ; Drop the SECOND of a duplicate pair, not the first: de-duplication
        ; keeps the earliest element of each run (Unix uniq's reading, and the
        ; one the docs always claimed). Recurring on (rest lst) kept the LAST
        ; instead -- #73.
        (#t
          ((fn (self xs acc)
             (match
               ((eq? xs ()) (%reverse acc))
               ((eq? (rest xs) ()) (%reverse (pair (first xs) acc)))
               ((equal? (f (first xs)) (f (first (rest xs))))
                 (self (pair (first xs) (rest (rest xs))) acc))
               (#t (self (rest xs) (pair (first xs) acc)))))
           lst ()))))
    (method intersperse (self sep lst)
      (doc "Insert a separator between each element."
        (param sep ANY "Separator element")
        (param lst LIST "List")
        (example "(List intersperse 0 (list 1 2 3))" "(1 0 2 0 3)"))
      (def go (fn (self xs acc)
        (if (eq? (rest xs) ()) (%reverse (pair (first xs) acc))
          (self (rest xs) (pair sep (pair (first xs) acc))))))
      (match
        ((eq? lst ()) ())
        ((eq? (rest lst) ()) lst)
        (#t (go lst ()))))
    (method transpose (self lsts)
      (doc "Transpose rows and columns of a list of lists."
        (param lsts LIST "List of lists")
        (returns LIST "Transposed list of lists")
        (example "(List transpose (list (list 1 2) (list 3 4)))" "((1 3) (2 4))"))
      (def go (fn (self ls acc)
        (if (if (eq? ls ()) #t (List any? null? ls)) (%reverse acc)
          (self (List map rest ls) (pair (List map first ls) acc)))))
      (go lsts ()))
    (method update (self n val lst)
      (doc "Replace the element at index n (coerced to INT)."
        (param n INTEGER "Index to update")
        (param val ANY "New value")
        (param lst LIST "List")
        (example "(List update 1 20 (list 1 2 3))" "(1 20 3)"))
      (def k (%list->int n "List update: index not convertible to INT"))
      (def %rev-onto (fn (self l tail)
        (match ((eq? l ()) tail) (#t (self (rest l) (pair (first l) tail))))))
      (def go (fn (self j xs pre)
        (match
          ((eq? xs ()) ())
          ((= j 0) (%rev-onto pre (pair val (rest xs))))
          (#t (self (- j 1) (rest xs) (pair (first xs) pre))))))
      (go k lst ()))
    (method insert (self n val lst)
      (doc "Insert a value at index n (coerced to INT; clamped: `n<=0`
            prepends, `n>=length` appends)."
        (param n INTEGER "Insertion index")
        (param val ANY "Value to insert")
        (param lst LIST "List")
        (example "(List insert 1 20 (list 1 3))" "(1 20 3)"))
      (def k (%list->int n "List insert: index not convertible to INT"))
      (def %rev-onto (fn (self l tail)
        (match ((eq? l ()) tail) (#t (self (rest l) (pair (first l) tail))))))
      (def go (fn (self j xs pre)
        (match
          ((<= j 0) (%rev-onto pre (pair val xs)))
          ; past the end: clamp to append -- without this guard the recursion
          ; reaches (first ()) (unchecked car, UB)
          ((eq? xs ()) (%rev-onto pre (pair val ())))
          (#t (self (- j 1) (rest xs) (pair (first xs) pre))))))
      (go k lst ()))
    (method remove (self start n lst)
      (doc "Remove n elements starting at index (both coerced to INT)."
        (param start INTEGER "Start index")
        (param n INTEGER "Number of elements to remove")
        (param lst LIST "List")
        (example "(List remove 1 2 (list 1 2 3 4))" "(1 4)"))
      (def s0 (%list->int start "List remove: start not convertible to INT"))
      (def k (%list->int n "List remove: count not convertible to INT"))
      (def %rev-onto (fn (self l tail)
        (match ((eq? l ()) tail) (#t (self (rest l) (pair (first l) tail))))))
      (def go (fn (self i j xs pre)
        (match
          ((eq? xs ()) ())
          ((> i 0) (self (- i 1) j (rest xs) (pair (first xs) pre)))
          ((> j 0) (self 0 (- j 1) (rest xs) pre))
          (#t (%rev-onto pre xs)))))
      (go s0 k lst ()))
    (method adjust (self n f lst)
      (doc "Apply a function to the element at index n (coerced to INT)."
        (param n INTEGER "Index to adjust")
        (param f CALLABLE "Transformation function")
        (param lst LIST "List")
        (example "(List adjust 1 (fn (_ x) (* x 10)) (list 1 2 3))" "(1 20 3)"))
      (def k (%list->int n "List adjust: index not convertible to INT"))
      (def %rev-onto (fn (self l tail)
        (match ((eq? l ()) tail) (#t (self (rest l) (pair (first l) tail))))))
      (def go (fn (self j xs pre)
        (match
          ((eq? xs ()) ())
          ((= j 0) (%rev-onto pre (pair (f (first xs)) (rest xs))))
          (#t (self (- j 1) (rest xs) (pair (first xs) pre))))))
      (go k lst ()))
    ; --- Type predicate / Membership / Association ---
    (method list? (self x)
      (doc "Test if a value is a proper list."
        (param x ANY "Value to test")
        (returns BOOL "t if proper list")
        (example "(List list? (list 1 2))" "#t")
        (example "(List list? (pair 1 2))" "#f"))
      (if (eq? x ()) #t (if (pair? x) (recur self (rest x)) #f)))
    (method second (self x)
      (doc "Return the second element of a list."
        (param x LIST "A list with at least two elements")
        (returns ANY "The second element")
        (example "(List second (list 1 2 3))" "2"))
      (first (rest x)))
    (method third (self x)
      (doc "Return the third element of a list."
        (param x LIST "A list with at least three elements")
        (returns ANY "The third element")
        (example "(List third (list 1 2 3))" "3"))
      (first (rest (rest x))))
    ; list-ref/list-tail (subject-first Scheme compat) moved to the x/rn
    ; dialect, where the R7RS-isms live -- the core class stays data-last.
    ))


; --- Block forms ------------------------------------------------------------
; (List map (x) (* x 10) xs) alongside (List map f xs); see x/type/block.x.
; Every selector here is subject-last, so the trailing count is 1 (the list)
; -- except fold, which carries init as well.
(import x/type/block)
(List for-each (fn (_ %lst-sel) (Block method! List %lst-sel))
  (list (lit map) (lit filter) (lit for-each) (lit find) (lit flat-map)
        (lit sort-by) (lit take-while) (lit any?) (lit all?)
        (lit group-by) (lit partition)
        (lit count-if) (lit none?) (lit reject) (lit find-index)
        (lit uniq-by) (lit drop-while)))
(Block method! List (lit fold) (lit fold) 2)
(Block method! List (lit fold-right) (lit fold) 2)
(Block method! List (lit scan) (lit fold) 2)
(Block method! List (lit sort) (lit binary) 1)
(Block method! List (lit reduce) (lit binary) 1)
(Block method! List (lit zip-with) (lit binary) 2)
; iterate: (f n x) -- the successor takes one argument; n and x trail.
(Block method! List (lit iterate) (lit element) 2)
; The constructor-count rule puts the count AHEAD of the callback, so these
; wrap at position 1: (List times 3 (i) (* i i)), (List adjust 0 (x) (- x) lst).
(Block method! List (lit times) (lit element) 0 1)
(Block method! List (lit adjust) (lit element) 1 1)

; Value dispatch, bound OVER the engine's list call so (lst 0) and (lst 1 3)
; still index and slice: a SYMBOL selector sends to the class, subject-last
; -- ((List of 1 2 3) filter (x) (> x 1)) -- exactly as Vector and Str are
; bound.  Nested list DATA re-evaluated by the iterator keeps its #69
; echo: a list head followed by a non-symbol delegates to the prior handler
; as it always did.
(bind-call-over! (Type of (list 1)) List)

(doc (provide x/type/list List)
  (note "The list/sequence operations as static methods; core/list.x keeps the
         %-helpers they are built on.")
  (note "Element access is `(List ref n lst)` -- the adjudicated name;
         `list-ref`/`list-tail` are Scheme-compat wrappers.")
  (example "(List ref 1 (list 10 20 30))" "20")
  "The list/sequence API, homed on the List class.")
