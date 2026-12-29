; type-table.x -- TypeTable: which protocol class answers for a value.
;
; A protocol such as Sequence or Mapping is a class of static methods that
; take the value last.  A table records, per kind of value, the class that
; speaks the protocol for it, so a caller holding a value of a type it does
; not know can ask for the class and go through it.
;
; A table is a cell whose first is ((KEY . WHO) ...).  KEY is a type handle,
; as type-of answers, or a class, which stands for that class's instances
; and its subclasses'.  WHO is a protocol class, or a function of the value
; that answers one or nil, for a type whose values differ in kind.

(module x/protocol/type-table)
(import x/type/class)
(import x/core/doors type-of)

; The row whose key is KEY, or nil.
(def %tt-row
  (fn (self key rows)
    (if (null? rows) ()
      (if (eq? (first (first rows)) key) (first rows)
        (self key (rest rows))))))

; The row for class C, else for its nearest ancestor that has one.
(def %tt-class-row
  (fn (self c rows)
    (if (null? c) ()
      (let ((row (%tt-row c rows)))
        (if (null? row) (self (class-parent c) rows) row)))))

(def-class TypeTable ()
  (doc "A table from a kind of value to the protocol class that answers for it. A key is a type handle, as type-of answers, or a class, standing for its instances; an entry is a protocol class, or a function of the value that answers one or nil."
    (note "An instance is looked up by its class, then by each ancestor; any other value by its type. Nil has no entry.")
    (example "(let ((t (TypeTable make))) (TypeTable put! t (type-of 0) List) (same? (TypeTable find t 7) List))" "#t")
    (see make) (see put!) (see find))

  (static
    (method make (self)
      (doc "An empty table."
        (returns PAIR "A table")
        (example "(null? (TypeTable find (TypeTable make) 7))" "#t"))
      (pair () ()))

    (method put! (self (param table PAIR "A table")
                       (param key ANY "A type handle or a class")
                       (param who ANY "A protocol class, or a function of the value answering one or nil"))
      (doc "Record WHO as the answer for KEY, replacing an earlier answer."
        (returns ANY "WHO")
        (example "(let ((t (TypeTable make))) (TypeTable put! t (type-of 0) List) (TypeTable put! t (type-of 0) Vector) (same? (TypeTable find t 7) Vector))" "#t"))
      (let ((row (%tt-row key (first table))))
        (if (null? row)
          (%set-first! table (pair (pair key who) (first table)))
          (%set-rest! row who))
        who))

    (method find (self (param table PAIR "A table") (param v ANY "The value asked about"))
      (doc "The protocol class recorded for V's class or type, or nil. A function entry is called with V and its answer returned."
        (returns ANY "A protocol class, or nil")
        (example "(let ((t (TypeTable make))) (TypeTable put! t (type-of 0) (fn (_ v) (if (< v 0) () List))) (list (null? (TypeTable find t -1)) (same? (TypeTable find t 1) List)))" "(#t #t)"))
      (if (null? v) ()
        (let ((row (if (object? v)
                     (%tt-class-row (class-of v) (first table))
                     (%tt-row (type-of v) (first table)))))
          (if (null? row) ()
            (let ((who (rest row)))
              (if (class? who) who (who v)))))))))

(doc (provide x/protocol/type-table TypeTable)
  (note "Sequence and Mapping each keep one; `of` and `register!` on those classes are its find and put!.")
  (example "(null? (TypeTable find (TypeTable make) \"s\"))" "#t")
  "TypeTable: the protocol class that answers for a value, by class or type.")
