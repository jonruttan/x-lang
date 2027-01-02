; array.x -- Array: the growable container over a vector backing store.
;
; The VECTOR is the fundamental fixed-size structure (the atom is its 1-slot
; case, the pair its 2-slot case); an Array is NOT a vector -- it is a
; stateful container (Dict/Set layer: instance dispatch) that wraps a backing
; vector, doubling it on overflow, plus a live length. The stdlib itself
; wanted this -- random.x's shuffle was O(n^2) "because there is no
; vector-set!".

(module x/type/array)
(import x/type/class)
(import x/type/vector)
(import x/type/list)
; The fast index check: an INT passes without a call.
(import x/core/doors obj-ref obj-set! type-of)
(def %arr-int-type (type-of 0))

; Fetch the raw slot prims (ns `obj` is de-registered, R5). Slot 0 of the
; backing vector is its capacity; elements live in slots 1..len.

(def-class Array ()
  (doc "A growable container: amortized O(1) `push!`, O(1) `ref`/`set!`, backed
        by a doubling VECTOR."
    (note "Mutators (`push!`/`set!`) return the array for chaining; `pop!`
           returns the removed element.")
    (example "(let ((a (Array make))) (a push! 1) (a push! 2) (a ->list))" "(1 2)")
    (see push!) (see ref))

  store  ; backing VECTOR (slot 0 = capacity)
  len    ; live element count (<= capacity)

  (static
    (method make (self . opt)
      (doc "An empty array. Pass a capacity to pre-size the backing store."
        (param opt INTEGER "Optional (capacity) -- initial backing size, default 8")
        (returns Array "A new empty array")
        (example "((Array make) length)" "0")
        (example "((Array make 64) empty?)" "#t"))
      (def c (if (pair? opt) (first opt) 8))
      (new-from self (list 'store (Vector make c ()) 'len 0)))

    (method from-list (self (param lst LIST "Elements, in order"))
      (doc "Build an array from a list's elements."
        (returns Array "An array holding the list's elements")
        (example "((Array from-list (list 1 2 3)) length)" "3"))
      (def a (self make))
      (List for-each (fn (_ x) (a push! x)) lst)
      a)

    (method of (self . (param args ANY "Elements, in order"))
      (doc "Variadic literal: an array of the arguments."
        (returns Array "An array holding the arguments")
        (example "((Array of 1 2 3) ->list)" "(1 2 3)"))
      (self from-list args)))

  ; Uninitialized guard: an instance built outside make (generic new, raw
  ; new-from) has nil fields; %live raises the teaching 'state Err at
  ; first USE, before nil reaches the raw vector layer (otherwise a segfault).
  (method %live (self)
    (when (null? (field 'store))
      (Err raise 'state "Array: uninitialized instance (use Array make / from-list / of)" ())))

  ; Normalize an index (negative counts from the end) and bounds-check it.
  ; N5: coerces to INT through (Convert to-int); the probe is inlined so the
  ; dynamic message, and the class call, are only paid on the slow path.
  (method %index (self i what)
    (self %live)
    (def i2 (if (if (null? i) #f (eq? (type-of i) %arr-int-type)) i
      (Convert to-int i (Str8 append what ": index not convertible to INT"))))
    (def j (if (< i2 0) (+ (field 'len) i2) i2))
    (if (< j 0) (Err raise 'index (Str8 append what ": index out of range") ())
      (if (< j (field 'len)) j
        (Err raise 'index (Str8 append what ": index out of range") ()))))

  (method push! (self x)
    (doc "Append an element (doubling the backing store when full); returns the
          array for chaining."
      (param x ANY "Element to append")
      (returns Array "self")
      (example "(((Array of 1 2) push! 3) ->list)" "(1 2 3)"))
    (self %live)
    (def n (field 'len))
    (when (= n (obj-ref (field 'store) 0))
      (let ((bigger (Vector make (* 2 (obj-ref (field 'store) 0)) ())))
        (do (let go ((i 1))
              (unless (> i n)
                (do (obj-set! bigger i (obj-ref (field 'store) i))
                    (go (+ i 1)))))
            (set-field! 'store bigger))))
    (obj-set! (field 'store) (+ n 1) x)
    (set-field! 'len (+ n 1))
    self)

  (method pop! (self)
    (doc "Remove and return the last element; errors when empty."
      (returns ANY "The removed element")
      (example "(let ((a (Array of 1 2 3))) (list (a pop!) (a length)))" "(3 2)"))
    (self %live)
    (def n (field 'len))
    (if (= n 0) (Err raise 'value "Array pop!: empty" ())
      (let ((x (obj-ref (field 'store) n)))
        (do (obj-set! (field 'store) n ())   ; drop the reference
            (set-field! 'len (- n 1))
            x))))

  (method ref (self i)
    (doc "The element at index i (negative counts from the end); errors out of range."
      (param i INTEGER "Zero-based index")
      (returns ANY "Element at i")
      (example "((Array of 'a 'b 'c) ref 1)" "'b")
      (example "((Array of 'a 'b 'c) ref -1)" "'c"))
    (obj-ref (field 'store) (+ 1 (self %index i "Array ref"))))

  (method set! (self i x)
    (doc "Store x at index i (in place; negative counts from the end); errors
          out of range; returns the array for chaining."
      (param i INTEGER "Zero-based index")
      (param x ANY "Value to store")
      (returns Array "self")
      (example "(((Array of 1 2 3) set! 0 9) ->list)" "(9 2 3)"))
    (obj-set! (field 'store) (+ 1 (self %index i "Array set!")) x)
    self)

  (method length (self)
    (doc "The live element count." (returns INTEGER "Element count")
      (example "((Array of 1 2 3) length)" "3"))
    (self %live)
    (field 'len))

  (method empty? (self)
    (doc "Test whether the array holds no elements." (returns BOOL "#t when empty")
      (example "((Array make) empty?)" "#t")
      (example "((Array of 1) empty?)" "#f"))
    (self %live)
    (= 0 (field 'len)))

  (method ->list (self)
    (doc "The elements as a list, in order." (returns LIST "List of elements")
      (example "((Array of 'x 'y) ->list)" "('x 'y)"))
    (self %live)
    (let go ((i (field 'len)) (acc ()))
      (if (= i 0) acc
        (go (- i 1) (pair (obj-ref (field 'store) i) acc))))))

(doc (provide x/type/array Array)
  (note "Backing VECTOR doubles on overflow; slot 0 of the backing store is its
         capacity.")
  (example "((Array from-list (list 1 2)) pop!)" "2")
  "Array: the growable container -- amortized O(1) `push!`, O(1) indexed
   access, over a vector backing store.")
