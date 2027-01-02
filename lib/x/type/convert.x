; convert.x -- Generic type conversion: the registered dispatcher + the
; Convert class.
;
; Three concerns, one mechanism each:
;   - The TYPE SYSTEM carries the data: each type's cvt fields hold a
;     from-alist (source-type -> converter) and a to-alist (target-type ->
;     converter), set with the %type-set-from! helper below.
;   - The CATALOGUE carries the implementation: %convert-to is registered as
;     (convert . to); hot consumers (the tower's coercions, reader and write
;     handlers) fetch-and-cache it at module load:
;       (def %cvt (prim-ref (lit convert) (lit to)))
;   - The Convert CLASS is the API: (Convert to val target . extra) for cold
;     call sites, and the no-match POLICY as the static field `missing`.
;
; The no-match policy is the dialect's call, not the mechanism's (SoC):
;   (Convert missing)                      -- read the handler
;   (Convert missing (fn (_ v tgt) ...))   -- set it: raise, coerce, log, ...
; The default handler returns () -- the historical contract. A type wanting
; totality instead registers a #t wildcard in its own from-alist (see PTR
; below); the wildcard dispatches as a conversion, so it wins over the miss
; handler.
;
; Lookup order: identity (already the target type), exact source match in the
; target's from-alist, the target's #t wildcard, target match in the source's
; to-alist, then (Convert missing). A nil VALUE converts to nil (absence stays
; absence; see the nil-handling specs).
;
; Type handles: this file's own, private to the module. Their public
; spelling is (Type named INTEGER), and so on for any registered name.
;
; Registered conversions:
;   INT  <- char (char->integer), string (%str->number), ptr (ptr->int)
;   CHAR <- int (integer->char)
;   STR  <- int (%number->str), symbol (symbol->str), list (list->str),
;           ptr (ptr->str)
;   SYM  <- string (str->sym)
;   PTR  <- int (int->ptr), string (str->ptr), any (obj->ptr)
;
; Examples:
;   (Convert to 65 (Type named CHARACTER))     -> #\A
;   (Convert to #\A (Type named INTEGER))      -> 65
;   (Convert to 255 (Type named STRING) 16)    -> "ff"
;   (Convert to "ff" (Type named INTEGER) 16)  -> 255 (hex parse)

(module x/type/convert)

; Fetch the type prims from the catalogue (ns `type` is de-registered, R5).
(import x/core/doors char->int int->char int->ptr obj->ptr ptr->int ptr->str str->ptr str->sym type-by-atom type-from-cell type-of)

; Fetch the char/int casts from the catalogue (ns `char`/`int` utility members de-registered, R5).

; Fetch the ptr/ffi prims from the catalogue (ns `ptr`/`ffi` are de-registered, R5).

(import x/type/class)
; Fetch the raw-object prims from the catalogue (ns `obj` is de-registered, R5).

; Fetch the string prims from the catalogue (ns `str` is de-registered, R5).

; Fetch the type-system helpers from the catalogue (registered by sys/type.x).
(def %type-to-cell (prim-ref (lit type) (lit to-cell)))


; --- Type navigation via type.x (loaded before us) ---

; Set the from alist on a type
(def %type-set-from!
  (fn (_ t alist) (%set-first! (type-from-cell t) alist)))


; --- Type handles ---
(def %int    (type-of 0))
(def %char   (type-of (int->char 0)))
(def %string (type-of ""))
(def %symbol (type-of (lit x)))
(def %ptr    (type-of (int->ptr 0)))
(def %pair   (type-of (list 0)))

; --- Register from alists (inbound conversions) ---

; INT: from char, string, ptr
(%type-set-from! (type-by-atom %int)
  (list
    (pair %char   (fn (_ v . extra) (char->int v)))
    (pair %string (fn (_ v . extra)
                    (if (null? extra)
                      (%str->number v)
                      (%str->number v (first extra)))))
    (pair %ptr    (fn (_ v . extra) (ptr->int v)))))

; CHAR: from int
(%type-set-from! (type-by-atom %char)
  (list
    (pair %int (fn (_ v . extra) (int->char v)))))

; STRING: from int, symbol, list (nil type-of), ptr (copies the C string,
; so FFI results like getenv survive; inverse of PTR <- string below)
(%type-set-from! (type-by-atom %string)
  (list
    (pair %int    (fn (_ v . extra)
                    (if (null? extra)
                      (%number->str v)
                      (%number->str v (first extra)))))
    (pair %symbol (fn (_ v . extra) (symbol->str v)))
    ; x/type/str-utf8 publishes the list conversion as (str from-list).
    (pair %pair   (let ((from-list (prim-ref (lit str) (lit from-list))))
                    (fn (_ v . extra) (from-list v))))
    (pair %ptr    (fn (_ v . extra) (ptr->str v)))))

; SYMBOL: from string
(%type-set-from! (type-by-atom %symbol)
  (list
    (pair %string (fn (_ v . extra) (str->sym v)))))

; PTR: from int, string, any (obj->ptr as wildcard -- the totality pattern:
; PTR opts out of the miss policy by accepting every source type)
(%type-set-from! (type-by-atom %ptr)
  (list
    (pair %int    (fn (_ v . extra) (int->ptr v)))
    (pair %string (fn (_ v . extra) (str->ptr v)))
    (pair %ptr    (fn (_ v . extra) v))
    (pair #t (fn (_ v . extra) (obj->ptr v)))))

; --- The dispatcher ---
; Entry lookup is the canonical %assq (core/alist.x, #227): this file
; loads at x-core.x:144, after alist.x:126, and the dispatcher only runs
; at call time anyway.

; Locals are bound with `let`, NOT `def`.  This body sits in the fn's tail
; position, and a `def` in a tail context runs *after* TCO has popped the
; closure frame -- so `def` would see an empty save-stack and bind GLOBALLY,
; silently clobbering any caller variable of the same name (e.g. a caller's
; `entry`).  `let` binds through parameters (a real frame), so source/entry/etc.
; stay local.  (See the def-in-tail-`do` scope hazard.)
(def %convert-to
  (fn (_ val target . extra)
    (if (null? val) ()
      (if (eq? (type-of val) target) val
        (let ((source (type-of val))
              (target-type (type-by-atom target))
              (entry ()))
          ; Exact match: source in target's from-alist
          (if (null? target-type) ()
            (let ((from-al (first (type-from-cell target-type))))
              (if (null? from-al) ()
                (do
                  (if (null? source) ()
                    (set! entry (%assq source from-al)))
                  ; Wildcard: #t key
                  (if (null? entry)
                    (set! entry (%assq #t from-al))
                    ())))))
          ; Outbound: target in source's to-alist
          (if (null? entry)
            (if (null? source) ()
              (let ((source-type (type-by-atom source)))
                (if (null? source-type) ()
                  (let ((to-al (first (%type-to-cell source-type))))
                    (if (null? to-al) ()
                      (set! entry (%assq target to-al)))))))
            ())
          ; Call converter: (fn (_ . val) . extra); a miss is the dialect's
          ; policy, not ours -- read it off the class (cold path only).
          (if (null? entry)
            ((Convert missing) val target)
            (apply (rest entry) (pair val extra))))))))

; Register the implementation: consumers fetch (convert . to) from the
; catalogue instead of assuming an ambient name.
(prim-reg! (lit convert) (lit to) %convert-to)

; --- The API ---
(def-class Convert ()
  (static
    (missing (fn (_ val target) ())
      "No-match policy handler `(fn (_ val target))`. The dialect sets it --
       raise, coerce, log, ... Default returns nil.")
    (method to (self (param val ANY "Value to convert")
                     (param target ANY "Target type handle (e.g. (Type of 0))")
                     . (param extra ANY "Converter-specific arguments (e.g. a radix)"))
      (doc "Convert VAL to the TARGET type via the type system's registered
            conversions."
        (returns ANY "The converted value; on no registered conversion,
                      `(Convert missing)`'s result (default nil)")
        (example "(Convert to \"42\" (Type named INTEGER))" "42")
        (example "(Convert to 255 (Type named STRING) 16)" "\"ff\""))
      (apply %convert-to (pair val (pair target extra))))
    ; An index or count seat: the value as an INT, or an error naming the
    ; seat (N5, implicit conversion).  A caller on a hot path tests
    ; (eq? (Type of v) INT) itself and reaches here only to convert.
    (method to-int (self (param v ANY "Value to use as an INT")
                         (param what STRING "The error's message when v does
                                             not convert"))
      (doc "V as an INT: V itself when it is one, else its registered
            conversion to INT; raises WHAT when there is none."
        (returns INTEGER "The integer")
        (example "(Convert to-int 7 \"no\")" "7")
        (example "(Convert to-int \"12\" \"no\")" "12")
        (example "(guard (e e) (Convert to-int 'x \"not an int\"))" "\"not an int\""))
      (if (if (null? v) #f (eq? (type-of v) %int)) v
        (let ((k (%convert-to v %int)))
          (if (if (null? k) #f (eq? (type-of k) %int)) k (error what)))))))

(doc (provide x/type/convert Convert)
  (note "Hot consumers fetch the dispatcher from the catalogue:
         `(prim-ref 'convert 'to)`. The no-match policy is the
         `(Convert missing)` static field.")
  (note "The base type handles have a public spelling: `(Type named INTEGER)`,
         `(Type named STRING)`, and so on for any registered name.")
  (example "(Convert to 42 (Type named STRING))" "\"42\"")
  "Generic type conversion: the Convert class over the type system's from/to alists.")
