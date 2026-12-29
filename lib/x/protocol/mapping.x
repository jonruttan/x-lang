; mapping.x -- Mapping: the keyed, changeable collection protocol.
;
; The counterpart of Sequence (x/protocol/sequence) for a value read by key:
; a dictionary held by one language is used from another through the
; protocol, on the one object.
;
; A subclass supplies four methods for its own kind of value, the value
; last:
;
;   (self get k v)      -> the value stored under K, or (Mapping missing)
;   (self set! k x v)   -> store X under K; answers V
;   (self del! k v)     -> remove K, present or not; answers V
;   (self keys v)       -> a list of the keys
;
; has?, length, for-each and ->alist are derived.  A miss is its own marker
; and not nil, so a key stored with a nil value is told from an absent one.
;
; (Mapping of V) answers the subclass registered for V's class or type, or
; nil.  The platform's own, over a Dict, is registered at the foot of this
; file.

(module x/protocol/mapping)
(import x/protocol/type-table)
(import x/type/class)
(import x/type/dict)

(def %mp-table (TypeTable make))

; What get answers for an absent key: one object, told by identity.
(def %mp-missing (pair (lit missing) ()))

(def-class Mapping ()
  (doc "The keyed, changeable collection protocol: a subclass supplies get, set!, del! and keys for its own kind of value, and has?, length, for-each and ->alist are derived. `of` answers the subclass registered for a value."
    (note "Every method takes the value last. get answers (Mapping missing) for an absent key; missing? tests for it.")
    (note "A value changed through the protocol is changed in place: every holder of it sees the change.")
    (example "(let ((d (Dict make))) ((Mapping of d) set! 1 10 d) (d get 1))" "10")
    (see of) (see register!) (see missing?))

  (interface get set! del! keys)

  (static
    ; --- the contract ---
    (method get (self (param k ANY "Key") (param v ANY "The mapping"))
      (doc "Contract method: the value stored under k, or (Mapping missing) when k is absent."
        (returns ANY "The stored value, or the missing marker")
        (example "(DictMapping get 1 (Dict from-plist (list 1 10)))" "10")
        (example "(Mapping missing? (DictMapping get 2 (Dict from-plist (list 1 10))))" "#t"))
      (Err raise (lit type) "Mapping: get is abstract" ()))

    (method set! (self (param k ANY "Key") (param x ANY "Value to store") (param v ANY "The mapping"))
      (doc "Contract method: store x under k, in place, replacing what k held."
        (returns ANY "v")
        (example "((DictMapping set! 1 10 (Dict make)) get 1)" "10"))
      (Err raise (lit type) "Mapping: set! is abstract" ()))

    (method del! (self (param k ANY "Key") (param v ANY "The mapping"))
      (doc "Contract method: remove k, in place; an absent k is no error."
        (returns ANY "v")
        (example "((DictMapping del! 1 (Dict from-plist (list 1 10 2 20))) length)" "1"))
      (Err raise (lit type) "Mapping: del! is abstract" ()))

    (method keys (self (param v ANY "The mapping"))
      (doc "Contract method: the keys, in the value's own order."
        (returns LIST "The keys")
        (example "(DictMapping keys (Dict from-plist (list 1 10)))" "(1)"))
      (Err raise (lit type) "Mapping: keys is abstract" ()))

    ; --- the miss marker ---
    (method missing (self)
      (doc "The marker get answers for an absent key."
        (returns ANY "The marker")
        (example "(Mapping missing? (Mapping missing))" "#t"))
      %mp-missing)

    (method missing? (self (param x ANY "What get answered"))
      (doc "Test whether x is the marker for an absent key."
        (returns BOOL "#t for the marker")
        (example "(Mapping missing? 0)" "#f"))
      (same? x %mp-missing))

    ; --- derived ---
    (method has? (self (param k ANY "Key") (param v ANY "The mapping"))
      (doc "Test whether k is present."
        (returns BOOL "#t when k is stored")
        (example "(list (DictMapping has? 1 (Dict from-plist (list 1 10))) (DictMapping has? 2 (Dict from-plist (list 1 10))))" "(#t #f)"))
      (not (same? (self get k v) %mp-missing)))

    (method length (self (param v ANY "The mapping"))
      (doc "The number of keys."
        (returns INTEGER "Key count")
        (example "(DictMapping length (Dict from-plist (list 1 10 2 20)))" "2"))
      (let loop ((ks (self keys v)) (n 0))
        (if (null? ks) n (loop (rest ks) (+ n 1)))))

    (method for-each (self (param f CALLABLE "Called (f key value) for each entry") (param v ANY "The mapping"))
      (doc "Call f with each key and its value, in keys' order, for its side effects."
        (returns ANY "nil")
        (example "(let ((n 0)) (DictMapping for-each (fn (_ k x) (set! n (+ n x))) (Dict from-plist (list 1 10 2 20))) n)" "30"))
      (let loop ((ks (self keys v)))
        (if (null? ks) ()
          (do
            (f (first ks) (self get (first ks) v))
            (loop (rest ks))))))

    (method ->alist (self (param v ANY "The mapping"))
      (doc "The entries as ((key . value) ...), in keys' order."
        (returns LIST "An alist")
        (example "(DictMapping ->alist (Dict from-plist (list 1 10)))" "((1 . 10))"))
      (let loop ((ks (self keys v)) (acc ()))
        (if (null? ks) (%reverse acc)
          (loop (rest ks) (pair (pair (first ks) (self get (first ks) v)) acc)))))

    ; --- which subclass answers for a value ---
    (method of (self (param v ANY "Any value"))
      (doc "The Mapping subclass registered for v's class or type, or nil when v is no mapping anyone has registered."
        (returns ANY "A Mapping subclass, or nil")
        (example "(same? (Mapping of (Dict make)) DictMapping)" "#t")
        (example "(null? (Mapping of 7))" "#t"))
      (TypeTable find %mp-table v))

    (method register! (self (param key ANY "A type handle, as type-of answers, or a class")
                            (param who ANY "A Mapping subclass, or a function of the value answering one or nil"))
      (doc "Record the subclass that answers for a type's values or a class's instances. A function is asked per value, for a type whose values are not all mappings."
        (returns ANY "who")
        (sample "(Mapping register! Dict DictMapping)" "a Dict is now reached through DictMapping"))
      (TypeTable put! %mp-table key who))))

; --- a Dict ----------------------------------------------------------------

(def-class DictMapping (extends Mapping)
  (doc "Mapping over a Dict."
    (example "(DictMapping ->alist (Dict from-plist (list 1 10)))" "((1 . 10))"))
  (static
    (method get (self k v) (if (v has? k) (v get k) %mp-missing))
    (method set! (self k x v) (v set! k x) v)
    (method del! (self k v) (v del! k) v)
    (method keys (self v) (v keys))))

(Mapping register! Dict DictMapping)

(doc (provide x/protocol/mapping Mapping DictMapping)
  (note "A language registers a subclass for its own dictionary type; a caller holding a value it does not know asks (Mapping of v) and goes through the answer.")
  (example "(let ((d (Dict make))) ((Mapping of d) set! 1 10 d) ((Mapping of d) ->alist d))" "((1 . 10))")
  "Mapping: the keyed, changeable collection protocol, and the platform's own over a Dict.")
