; sequence.x -- Sequence: the indexed, changeable sequence protocol.
;
; Seq (x/protocol/seq) walks a value from a cursor.  A Sequence also reaches
; an element by its index and changes the value in place, which is what a
; list held by one language needs to be used from another: the reader goes
; through the protocol to the one object, so both see every change.
;
; A subclass supplies five methods for its own kind of value, the value
; last:
;
;   (self length v)        -> the element count
;   (self ref i v)         -> the element at index I, from 0
;   (self set! i x v)      -> store X at index I; answers V
;   (self insert! i x v)   -> put X before index I, I from 0 to the length;
;                             answers V
;   (self remove! i v)     -> take the element at index I out; answers it
;
; The cursor walk (start, done?, step) is written here over length and ref,
; so count, ->list, for-each and fold arrive from Seq; a subclass with a
; cheaper walk overrides the three.  push! is insert! at the length.
;
; (Sequence of V) answers the subclass registered for V's class or type,
; or nil.  The platform's own are registered at the foot of this file: a
; list, a vector and an Array.

(module x/protocol/sequence)
(import x/protocol/seq)
(import x/protocol/type-table)
(import x/type/class)
(import x/type/vector)
(import x/type/array)
(import x/core/doors type-of)

(def %sq-table (TypeTable make))

; Index I checked against 0 <= I < N, or raised in WHAT's name.
(def %sq-index
  (fn (_ i n what)
    (if (if (< i 0) #t (>= i n))
      (Err raise (lit index) (%str-append what ": index out of range") ())
      i)))

(def-class Sequence (extends Seq)
  (doc "The indexed, changeable sequence protocol: a subclass supplies length, ref, set!, insert! and remove! for its own kind of value, and the walk, ->list, for-each, fold and push! are derived. `of` answers the subclass registered for a value."
    (note "Every method takes the value last, as Seq's do. An index runs from 0; one outside the value raises an `index` error.")
    (note "A value changed through the protocol is changed in place: every holder of it sees the change.")
    (example "(let ((v (Vector of 1 2 3))) ((Sequence of v) set! 0 9 v) (Vector ->list v))" "(9 2 3)")
    (see of) (see register!) (see push!))

  (interface length ref set! insert! remove!)

  (static
    ; --- the contract ---
    (method length (self (param v ANY "The sequence"))
      (doc "Contract method: the element count."
        (returns INTEGER "Number of elements in v")
        (example "(VectorSequence length (Vector of 1 2 3))" "3"))
      (Err raise (lit type) "Sequence: length is abstract" ()))

    (method ref (self (param i INTEGER "Index, from 0") (param v ANY "The sequence"))
      (doc "Contract method: the element at index i."
        (returns ANY "The element")
        (example "(VectorSequence ref 1 (Vector of 10 20 30))" "20"))
      (Err raise (lit type) "Sequence: ref is abstract" ()))

    (method set! (self (param i INTEGER "Index, from 0") (param x ANY "Value to store") (param v ANY "The sequence"))
      (doc "Contract method: store x at index i, in place."
        (returns ANY "v")
        (example "(Vector ->list (VectorSequence set! 0 9 (Vector of 1 2)))" "(9 2)"))
      (Err raise (lit type) "Sequence: set! is abstract" ()))

    (method insert! (self (param i INTEGER "Index the new element takes, from 0 to the length") (param x ANY "Value to insert") (param v ANY "The sequence"))
      (doc "Contract method: put x before index i, in place; i equal to the length appends. A value that cannot grow raises a `type` error."
        (returns ANY "v")
        (example "((ArraySequence insert! 1 9 (Array of 1 2)) ->list)" "(1 9 2)"))
      (Err raise (lit type) "Sequence: insert! is abstract" ()))

    (method remove! (self (param i INTEGER "Index, from 0") (param v ANY "The sequence"))
      (doc "Contract method: take the element at index i out, in place. A value that cannot shrink raises a `type` error."
        (returns ANY "The element removed")
        (example "(let ((a (Array of 1 2 3))) (list (ArraySequence remove! 0 a) (a ->list)))" "(1 (2 3))"))
      (Err raise (lit type) "Sequence: remove! is abstract" ()))

    ; --- Seq's walk, over length and ref: the cursor is the index ---
    (method start (self (param v ANY "The sequence"))
      (doc "The cursor at the first element: index 0."
        (returns INTEGER "0")
        (example "(VectorSequence start (Vector of 1 2))" "0"))
      0)

    (method done? (self (param cur INTEGER "Cursor") (param v ANY "The sequence"))
      (doc "#t once the cursor is past the last element."
        (returns BOOL "#t when the walk is over")
        (example "(list (VectorSequence done? 1 (Vector of 1 2)) (VectorSequence done? 2 (Vector of 1 2)))" "(#f #t)"))
      (>= cur (self length v)))

    (method step (self (param cur INTEGER "Cursor") (param v ANY "The sequence"))
      (doc "The element at the cursor and the next cursor."
        (returns PAIR "(element . next-cursor)")
        (example "(VectorSequence step 0 (Vector of 7 8))" "(7 . 1)"))
      (pair (self ref cur v) (+ cur 1)))

    (method char->bytes (self (param el ANY "An element"))
      (doc "Refused: a Sequence's elements are values, not an encoding's units."
        (returns LIST "Never answers")
        (example "(guard (e #t) (VectorSequence char->bytes 1))" "#t"))
      (Err raise (lit type) "Sequence: elements are not bytes" ()))

    ; --- derived ---
    (method push! (self (param x ANY "Value to append") (param v ANY "The sequence"))
      (doc "Append x: insert! at the length."
        (returns ANY "v")
        (example "((ArraySequence push! 3 (Array of 1 2)) ->list)" "(1 2 3)"))
      (self insert! (self length v) x v))

    ; --- which subclass answers for a value ---
    (method of (self (param v ANY "Any value"))
      (doc "The Sequence subclass registered for v's class or type, or nil when v is no sequence anyone has registered."
        (returns ANY "A Sequence subclass, or nil")
        (example "(same? (Sequence of (Vector of 1)) VectorSequence)" "#t")
        (example "(null? (Sequence of 7))" "#t"))
      (TypeTable find %sq-table v))

    (method register! (self (param key ANY "A type handle, as type-of answers, or a class")
                            (param who ANY "A Sequence subclass, or a function of the value answering one or nil"))
      (doc "Record the subclass that answers for a type's values or a class's instances. A function is asked per value, for a type whose values are not all sequences."
        (returns ANY "who")
        (sample "(Sequence register! (type-of (Vector of 0)) VectorSequence)" "a vector is now reached through VectorSequence"))
      (TypeTable put! %sq-table key who))))

; --- a vector: fixed length ------------------------------------------------

(def-class VectorSequence (extends Sequence)
  (doc "Sequence over a vector. A vector's length is fixed: insert! and remove! raise a `type` error."
    (example "(VectorSequence ->list (Vector of 1 2 3))" "(1 2 3)"))
  (static
    (method length (self v) (Vector length v))
    (method ref (self i v)
      (Vector ref (%sq-index i (Vector length v) "VectorSequence ref") v))
    (method set! (self i x v)
      (Vector set! (%sq-index i (Vector length v) "VectorSequence set!") x v)
      v)
    (method insert! (self i x v)
      (Err raise (lit type) "VectorSequence insert!: a vector's length is fixed" ()))
    (method remove! (self i v)
      (Err raise (lit type) "VectorSequence remove!: a vector's length is fixed" ()))))

; --- an Array --------------------------------------------------------------

(def-class ArraySequence (extends Sequence)
  (doc "Sequence over an Array, which grows and shrinks at its end; insert! and remove! elsewhere move the elements after the index."
    (example "(ArraySequence ->list (Array of 1 2 3))" "(1 2 3)"))
  (static
    (method length (self v) (v length))
    (method ref (self i v)
      (v ref (%sq-index i (v length) "ArraySequence ref")))
    (method set! (self i x v)
      (v set! (%sq-index i (v length) "ArraySequence set!") x)
      v)
    (method insert! (self i x v)
      (let ((n (v length)))
        (if (if (< i 0) #t (> i n))
          (Err raise (lit index) "ArraySequence insert!: index out of range" ())
          (do
            (v push! x)
            (let loop ((j n))
              (when (> j i)
                (v set! j (v ref (- j 1)))
                (loop (- j 1))))
            (v set! i x)
            v))))
    (method remove! (self i v)
      (let ((n (v length)))
        (%sq-index i n "ArraySequence remove!")
        (let ((x (v ref i)))
          (let loop ((j i))
            (when (< j (- n 1))
              (v set! j (v ref (+ j 1)))
              (loop (+ j 1))))
          (v pop!)
          x)))))

; --- a list ----------------------------------------------------------------
;
; A list is its first pair, so a change in place keeps that pair: insert!
; before an element moves the element into a new pair behind it, and
; remove! pulls the next pair's contents forward.  The one change a pair
; cannot carry is a list losing its only element.

; The pair holding element I of list L, I known to be in range.
(def %sq-pair-at
  (fn (self i l) (if (= i 0) l (self (- i 1) (rest l)))))

(def %sq-list-length
  (fn (self l n) (if (null? l) n (self (rest l) (+ n 1)))))

(def-class ListSequence (extends Sequence)
  (doc "Sequence over a list. Changes are made in the list's own pairs, so every holder of the list sees them; a list of one element cannot lose it in place, and remove! then raises a `value` error."
    (example "(let ((l (list 1 2 3))) (ListSequence insert! 0 9 l) l)" "(9 1 2 3)"))
  (static
    (method length (self v) (%sq-list-length v 0))
    (method ref (self i v)
      (first (%sq-pair-at (%sq-index i (%sq-list-length v 0) "ListSequence ref") v)))
    (method set! (self i x v)
      (%set-first! (%sq-pair-at (%sq-index i (%sq-list-length v 0) "ListSequence set!") v) x)
      v)
    (method insert! (self i x v)
      (let ((n (%sq-list-length v 0)))
        (if (if (< i 0) #t (> i n))
          (Err raise (lit index) "ListSequence insert!: index out of range" ())
          (if (= i n)
            (%set-rest! (%sq-pair-at (- n 1) v) (pair x ()))
            (let ((p (%sq-pair-at i v)))
              (%set-rest! p (pair (first p) (rest p)))
              (%set-first! p x))))
        v))
    (method remove! (self i v)
      (let ((n (%sq-list-length v 0)))
        (%sq-index i n "ListSequence remove!")
        (let ((p (%sq-pair-at i v)))
          (let ((x (first p)))
            (if (null? (rest p))
              (if (= i 0)
                (Err raise (lit value) "ListSequence remove!: a list cannot lose its only element in place" ())
                (%set-rest! (%sq-pair-at (- i 1) v) ()))
              (do
                (%set-first! p (first (rest p)))
                (%set-rest! p (rest (rest p)))))
            x))))

    ; The walk follows the pairs: the cursor is the pair at the element.
    (method start (self v) v)
    (method done? (self cur v) (null? cur))
    (method step (self cur v) (pair (first cur) (rest cur)))))

(Sequence register! (type-of (Vector of 0)) VectorSequence)
(Sequence register! (type-of (pair 0 ())) ListSequence)
(Sequence register! Array ArraySequence)

(doc (provide x/protocol/sequence Sequence VectorSequence ArraySequence ListSequence)
  (note "A language registers a subclass for its own list type; a caller holding a value it does not know asks (Sequence of v) and goes through the answer.")
  (note "Nil has no entry: the empty list is absence, and nothing can be put into it in place.")
  (example "(let ((l (list 1 2))) ((Sequence of l) push! 3 l) l)" "(1 2 3)")
  "Sequence: the indexed, changeable sequence protocol, and the platform's own over a list, a vector and an Array.")
