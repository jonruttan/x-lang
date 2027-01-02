; dict.x -- Dict: a mutable hash table (buckets over a raw slot vector).
;
; THE associative container with O(1) expected lookup -- Assoc (alists) is
; O(n) and eq?-keyed, so string keys don't work there at all. Dict hashes
; symbol, string, integer, and char keys by CONTENT (FNV-1a) and compares
; them with equal?. Class instances are IDENTITY keys: hashed by address
; (sound: the mark-sweep GC frees in place, never relocates, and a live key
; is rooted by the table itself) and compared with eq?, so equal-but-distinct
; instances stay distinct keys. Anything else errors loudly instead of
; misbehaving silently.
;
; Internals: `store` is a vector (slot 0 = capacity, the raw-obj pattern)
; whose slots 1..cap each hold an alist bucket of (key . val) pairs; `n`
; counts entries; set! doubles the table past a 3/4 load factor.

(module x/type/dict)
(import x/core/logic equal?)
(import x/type/class)
(import x/type/hash)
(import x/type/vector)
(import x/type/list)

; Fetch the raw slot prims from the catalogue (ns `obj` is de-registered, R5).
(import x/core/doors char->int int% int& int* int+ int- int< int>> obj->ptr obj-ref obj-set! ptr->int type-of)
; Fetch the char cast (ns `char` utility members de-registered, R5).
; Cached int arithmetic (#334): ambient + - * % re-route through the
; tower's op dispatch once x/num loads (the tower-division trap),
; and %slot's index math ran on every get/set!/has?/del!.
; Fetch the address casts (ffi.c) for instance identity keys.

; A bucket's entries, each copied, onto acc: a snapshot must not alias the
; live (key . val) pairs, which set! mutates.
(def %dict-copy-onto
  (fn (self es acc)
    (if (eq? es ()) acc
      (self (rest es) (pair (pair (first (first es)) (rest (first es))) acc)))))

(def %dict-mask31 2147483647)  ; FNV-1a is 64-bit SIGNED -- mask before %

; Machine-INT test, boot-safe (type handles are C-static atoms, so eq? is
; pointer-stable). `number?` is too wide to gate the bitwise mask below:
; a float is a number but `&` on a boxed float is not an operation.
(def %dict-int-type (type-of 0))
(def %dict-int? (fn (_ n) (if (eq? n ()) #f (eq? (type-of n) %dict-int-type))))

; Content hash per supported key type; instances hash by address (identity).
; The address is stable: mark-sweep frees in place, and a keyed instance is
; rooted by its bucket entry, so its address cannot be freed and reused while
; the entry lives. >>4 drops the malloc-alignment zero bits before bucketing.
; Non-negative by construction, so the bucket index (% h cap) never goes
; negative (C-truncating % keeps the sign).
; Hash fnv-1a's closure, fetched once: (Hash fnv-1a k) is a class dispatch
; on every key hashed, and the closure called with its class is the same
; call without one.
(def %dict-fnv (class-static-ref Hash 'fnv-1a))

(def %dict-hash
  (fn (_ k)
    (match
      ((symbol? k) (int& (%dict-fnv Hash (symbol->str k)) %dict-mask31))
      ((str? k) (int& (%dict-fnv Hash k) %dict-mask31))
      ((%dict-int? k) (int& k %dict-mask31))
      ((char? k) (char->int k))
      ((object? k) (int& (int>> (ptr->int (obj->ptr k)) 4) %dict-mask31))
      (#t (Err raise 'type "Dict: unhashable key -- use a symbol, string, integer, char, or class instance" ())))))

; Bucket slot index (1-based; slot 0 is the capacity) on a PASSED cap:
; the old (self %slot k) method paid a class dispatch plus TWO field
; walks per public operation -- the guard read `cap` and the index math
; immediately re-read it -- with the arithmetic riding the ambient
; tower dispatchers (#334).  Callers bind cap and store ONCE and guard
; via %dict-uninit! below.
(def %dict-slot
  (fn (_ cap k) (int+ 1 (int% (%dict-hash k) cap))))

; Uninitialized guard: an instance built outside make (raw new-from)
; has nil fields; fail loudly instead of feeding nil to the raw slot
; layer (otherwise a segfault).
(def %dict-uninit!
  (fn (_) (Err raise 'state "Dict: uninitialized instance (use Dict make / from-*)" ())))

; Bucket key equality: instances are identity keys, compared with same? --
; strict object identity; NEVER eq?, which compares value words, and NEVER
; equal?, which would recurse into the field box and loop on cyclic
; instances -- while content keys keep structural equality.
;
; equal? rather than `equal?`: the name is rebindable, and a bucket search
; that followed a rebinding would miss without failing.  core/logic.x states
; the rule; this file already caches its other dependencies, for speed.
(def %dict-key=
  (fn (_ a b)
    (match
      ; a string key, the common one, is compared as equal? would compare
      ; it, without equal?'s walk through the kinds of value it is not
      ((str? a) (if (str? b) (str=? a b) #f))
      ((object? a) (same? a b))
      (#t (equal? a b)))))

; Find the (key . val) entry pair in a bucket, or (). Returning the ENTRY
; (a box), not the value, keeps presence distinguishable from a stored nil.
(def %dict-find
  (fn (self k bucket)
    (match
      ((eq? bucket ()) ())
      ((%dict-key= k (first (first bucket))) (first bucket))
      (#t (self k (rest bucket))))))

(def %dict-remove
  (fn (self k bucket)
    (match
      ((eq? bucket ()) ())
      ((%dict-key= k (first (first bucket))) (rest bucket))
      (#t (pair (first bucket) (self k (rest bucket)))))))

(def-class Dict ()
  (doc "A mutable hash table: O(1) expected get/set!/del! over content-hashed keys."
    (note "Keys may be symbols, strings, integers, or chars (hashed by content,
           compared with `equal?`), or class instances (identity keys: hashed
           by address, compared with `same?`); anything else errors.")
    (note "Mutators (`set!`/`del!`) return the dict for chaining. `get-or` is
           presence-based: a stored nil is returned, not the default.")
    (note "The verb rule (#358): mutating operations carry the bang
           (`set!`/`del!`); the persistent twins live on Assoc with bare verbs
           (`put`/`del`). Same underlying representation, opposite update
           models.")
    (note "Every association representation has a named door: `from-alist`
           `((k . v) ...)`, `from-plist` `(k v k v ...)`, `from-bindings`
           `((k v) ...)` -- and `->alist`/`->plist`/`->bindings` back out.")
    (example "((Dict from-plist (list 'a 1 'b 2)) get 'b)" "2")
    (see make) (see get) (see set!) (see from-plist))

  store  ; bucket vector: slot 0 = cap, slots 1..cap = (key . val) alists
  cap    ; bucket count; the operations read it from the store's slot 0,
         ; one field read where reading both fields was two
  n      ; entry count

  (static
    (method dict? (self (param x ANY "Value to test"))
      (doc "Test whether a value is a Dict."
        (returns BOOL "#t when x is a Dict instance")
        (example "(Dict dict? (Dict make))" "#t")
        (example "(Dict dict? (list 1 2))" "#f"))
      (if (object? x) (instance-of? x self) #f))

    (method make (self . opt)
      (doc "An empty dict. Pass a capacity to pre-size the bucket table."
        (param opt INTEGER "Optional (capacity) -- initial bucket count, default 8")
        (returns Dict "A new empty dict")
        (example "((Dict make) empty?)" "#t"))
      (def c (if (pair? opt) (first opt) 8))
      (new-from self (list 'store (Vector make c ()) 'cap c 'n 0)))

    ; Constructor adjudication (one meaning per name): `make` is THE public
    ; constructor (positional, sizing args); `new` is the class system's
    ; field-init record door, which cannot build a container's internal
    ; state.  No refusal method here -- documenting a door only to slam it
    ; is worse than the disease.  The generic new builds an inert instance
    ; and the %slot uninitialized guard below raises the teaching 'state
    ; Err at first USE, which is where the harm would happen.

    (method from-plist (self (param plist LIST "Flat (k v k v ...) plist"))
      (doc "Build a dict from a flat plist -- the simplest literal representation."
        (returns Dict "A dict of the plist's pairs")
        (example "((Dict from-plist (list 'a 1 'b 2)) get 'b)" "2"))
      (def d (self make))
      (let go ((ps plist))
        (match
          ((null? ps) d)
          ((null? (rest ps)) (Err raise 'value "Dict from-plist: odd-length plist" ()))
          (#t (do (d set! (first ps) (first (rest ps))) (go (rest (rest ps))))))))

    (method from-bindings (self (param bindings LIST "Bindings list:
                                                      `((key value) ...)`, as `let`
                                                      writes them"))
      (doc "Build a dict from a bindings list."
        (returns Dict "A dict of the bindings")
        (example "((Dict from-bindings (list (list 'a 1))) get 'a)" "1"))
      (def d (self make))
      (List for-each (fn (_ b) (d set! (first b) (first (rest b)))) bindings)
      d)

    (method from-alist (self (param alist LIST "Alist ((key . val) ...) to load"))
      (doc "Build a dict from an alist (later duplicates overwrite earlier)."
        (returns Dict "A dict holding the alist's assocs")
        (example "((Dict from-alist (list (pair \"a\" 1))) get \"a\")" "1"))
      (def d (self make))
      (List for-each (fn (_ e) (d set! (first e) (rest e))) alist)
      d))

  ; --- internals ----------------------------------------------------------
  ; Double the table and rehash. Entry pairs are reused (rehash moves them
  ; between buckets; it does not copy), so this is O(n) with no reallocation
  ; of the entries themselves.
  (method %grow! (self)
    (def old (field 'store))
    (def oldcap (field 'cap))
    (def newcap (int* 2 oldcap))
    (def new (Vector make newcap ()))
    (set-field! 'store new)
    (set-field! 'cap newcap)
    ; each entry of a bucket into its new bucket
    (def move
      (fn (move es)
        (if (eq? es ()) ()
          (do
            (def j (%dict-slot newcap (first (first es))))
            (obj-set! new j (pair (first es) (obj-ref new j)))
            (move (rest es))))))
    (def go
      (fn (go i)
        (if (int< oldcap i) ()
          (do (move (obj-ref old i)) (go (int+ i 1))))))
    (go 1))

  ; --- lookup -------------------------------------------------------------
  (method get (self k)
    (doc "The value stored under a key, or nil when absent."
      (param k ANY "Key (symbol, string, integer, or char)")
      (returns ANY "Stored value, or nil")
      (example "(let ((d (Dict make))) (d set! 'a 1) (d get 'a))" "1"))
    (def %store (field 'store))
    (if (eq? %store ()) (%dict-uninit!))
    (def hit (%dict-find k (obj-ref %store (%dict-slot (obj-ref %store 0) k))))
    (if (eq? hit ()) () (rest hit)))

  (method get-or (self d k)
    (doc "The value stored under a key, or a default only when the key is ABSENT."
      (param d ANY "Default for an absent key")
      (param k ANY "Key to look up")
      (returns ANY "Stored value (a stored nil included), or the default")
      (example "((Dict from-plist (list 'a 1)) get-or 0 'b)" "0")
      (example "(null? ((Dict from-plist (list 'a ())) get-or 0 'a))" "#t"))
    (def %store (field 'store))
    (if (eq? %store ()) (%dict-uninit!))
    (def hit (%dict-find k (obj-ref %store (%dict-slot (obj-ref %store 0) k))))
    (if (eq? hit ()) d (rest hit)))

  (method get-or-else (self thunk k)
    (doc "The value stored under a key, or `(thunk)` only when the key is
          ABSENT -- `get-or`'s lazy twin (mirrors `Assoc opt-get-or-else`)."
      (param thunk CALLABLE "Nullary default producer; runs only on a miss")
      (param k ANY "Key to look up")
      (returns ANY "Stored value (a stored nil included), or (thunk)")
      (example "((Dict make) get-or-else (fn (_) 42) 'a)" "42"))
    (def %store (field 'store))
    (if (eq? %store ()) (%dict-uninit!))
    (def hit (%dict-find k (obj-ref %store (%dict-slot (obj-ref %store 0) k))))
    (if (eq? hit ()) (thunk) (rest hit)))

  (method has? (self k)
    (doc "Test whether a key is present."
      (param k ANY "Key to test")
      (returns BOOL "#t when the key is stored")
      (example "((Dict from-plist (list 'a 1)) has? 'a)" "#t")
      (example "((Dict from-plist (list 'a 1)) has? 'b)" "#f"))
    (def %store (field 'store))
    (if (eq? %store ()) (%dict-uninit!))
    (pair? (%dict-find k (obj-ref %store (%dict-slot (obj-ref %store 0) k)))))

  ; --- mutation -----------------------------------------------------------
  (method set! (self k v)
    (doc "Store a value under a key (overwriting any previous value); returns
          the dict for chaining."
      (param k ANY "Key (symbol, string, integer, or char)")
      (param v ANY "Value to store")
      (returns Dict "self")
      (example "(((Dict make) set! 'a 1) get 'a)" "1"))
    (def %store (field 'store))
    (if (eq? %store ()) (%dict-uninit!))
    (def %cap (obj-ref %store 0))
    (def i (%dict-slot %cap k))
    (def bucket (obj-ref %store i))
    (def hit (%dict-find k bucket))
    (if (eq? hit ())
      (do (obj-set! %store i (pair (pair k v) bucket))
          (def %n (int+ (field 'n) 1))
          (set-field! 'n %n)
          (if (int< (int* 3 %cap) (int* 4 %n))
            (self %grow!)))
      (%set-rest! hit v))
    self)

  (method del! (self k)
    (doc "Remove a key (a no-op when absent); returns the dict for chaining."
      (param k ANY "Key to remove")
      (returns Dict "self")
      (example "(((Dict from-plist (list 'a 1 'b 2)) del! 'a) has? 'a)" "#f"))
    (def %store (field 'store))
    (if (eq? %store ()) (%dict-uninit!))
    (def %cap (obj-ref %store 0))
    (def i (%dict-slot %cap k))
    (def bucket (obj-ref %store i))
    (if (pair? (%dict-find k bucket))
      (do (obj-set! %store i (%dict-remove k bucket))
          (set-field! 'n (int- (field 'n) 1))))
    self)

  ; --- size ---------------------------------------------------------------
  (method length (self)
    (doc "The number of stored entries (a stored property, O(1))."
      (returns INTEGER "Entry count")
      (example "((Dict from-plist (list 'a 1 'b 2)) length)" "2"))
    (field 'n))

  (method empty? (self)
    (doc "Test whether the dict holds no entries." (returns BOOL "#t when empty")
      (example "((Dict from-plist (list 'a 1)) empty?)" "#f"))
    (= 0 (field 'n)))

  ; --- extraction ---------------------------------------------------------
  (method ->alist (self)
    (doc "A fresh alist snapshot of the entries (unordered)."
      (returns LIST "((key . val) ...) -- new assocs, detached from the table")
      (example "((Dict from-plist (list 'a 1)) ->alist)" "(('a . 1))"))
    ; copy each entry: the live (key . val) pairs are mutated by set!, so a
    ; snapshot must not alias them
    (def %store (field 'store))
    (if (eq? %store ()) (%dict-uninit!))
    (def %cap (obj-ref %store 0))
    (def go
      (fn (go i acc)
        (if (int< %cap i) acc
          (go (int+ i 1) (%dict-copy-onto (obj-ref %store i) acc)))))
    (go 1 ()))

  (method ->plist (self)
    (doc "The entries as a flat (k v k v ...) plist snapshot (unordered)."
      (returns LIST "Plist of the entries")
      (example "((Dict from-plist (list 'a 1)) ->plist)" "('a 1)"))
    (List fold (fn (_ acc e) (pair (first e) (pair (rest e) acc))) () (self ->alist)))

  (method ->bindings (self)
    (doc "The entries as a bindings list ((key value) ...) snapshot (unordered)."
      (returns LIST "Bindings list of the entries")
      (example "((Dict from-plist (list 'a 1)) ->bindings)" "(('a 1))"))
    (List map (fn (_ e) (list (first e) (rest e))) (self ->alist)))

  (method keys (self)
    (doc "All stored keys (unordered)." (returns LIST "List of keys")
      (example "(List sort < ((Dict from-plist (list 3 \"c\" 1 \"a\" 2 \"b\")) keys))" "(1 2 3)"))
    (List map first (self ->alist)))

  (method vals (self)
    (doc "All stored values (unordered)." (returns LIST "List of values")
      (example "(List sort < ((Dict from-plist (list 'a 3 'b 1 'c 2)) vals))" "(1 2 3)"))
    (List map rest (self ->alist)))

  (method for-each (self f)
    (doc "Apply f to each (key . val) entry pair, for side effects."
      (param f CALLABLE "Applied to each (key . val) pair")
      (returns ANY "nil")
      (sample "((Dict from-plist (list 'a 1)) for-each (fn (_ e) (display (rest e))))" "prints 1"))
    (List for-each f (self ->alist)))

  ; Type-preserving, like List/Vector/Set/Gen map -- a dict maps to a dict.
  ; The callback receives the whole ENTRY, matching for-each above, and its
  ; result is the new VALUE: keys are carried over unchanged, so the result
  ; always has exactly this dict's keys and no image can collapse two entries.
  ; Rewriting keys is deliberately not this method's job -- that is
  ; (Dict from-alist (List map f (d ->alist))), where a collision is the
  ; caller's to mean.
  (method map (self f)
    (doc "A new dict with the same keys, each value replaced by (f (key . val))."
      (param f CALLABLE "Applied to each `(key . val)` pair; its result becomes
                         the new value")
      (returns Dict "A fresh dict: this dict's keys, mapped values")
      (note "The callback receives the ENTRY, as `for-each` does, so the key is
             available; the RESULT is the value. To rewrite keys, map the
             `->alist` and rebuild with `from-alist`.")
      (example "(((Dict from-plist (list 'a 1 'b 2)) map (fn (_ e) (* (rest e) 10))) get 'b)" "20"))
    (def out (Dict make (self cap)))
    (List for-each (fn (_ e) (out set! (first e) (f e))) (self ->alist))
    out))


; --- Block forms ------------------------------------------------------------
; (d for-each (k v) ...) alongside (d for-each f); see x/type/block.x.  The
; PAIR shape, not the default: this callback receives one (key . value) pair,
; so a second name is the value -- never an index.  An instance method, so the
; receiver is self and the trailing count is 0.
(import x/type/block)
(Block method! Dict (lit for-each) (lit pair) 0)
(Block method! Dict (lit map) (lit pair) 0)
; get-or-else takes a THUNK -- the binding list is (), and the body is the
; default, computed only on a miss: (d get-or-else () (expensive) k).
(Block method! Dict (lit get-or-else) (lit thunk) 1)

(doc (provide x/type/dict Dict)
  (note "Buckets over a raw slot vector; content hashing (FNV-1a) + `equal?`
         keys, instances by identity (address hash + `eq?`); doubles past a 3/4
         load factor.")
  (example "(let ((d (Dict make))) (d set! \"k\" 1) (d get \"k\"))" "1")
  "Dict: a mutable content-hashed table -- the O(1) associative container.")
