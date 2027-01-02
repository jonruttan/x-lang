; codec/plist.x -- Plist: XML property lists.
;
; A property list is the format of macOS preference files and TextMate
; themes: one value in a <plist> element.  (Plist parse TEXT) answers it:
;
;   dict             a Dict, string keys
;   array            a list
;   string           a string
;   integer          an INTEGER
;   true, false      #t, #f
;   real, date, data the element's text as written
;
; The binary form is not read.  The reader takes the elements above and
; refuses any other, so a file that is not a property list is an error
; rather than an empty value.  Comments, the XML declaration and the
; document type are skipped; a CDATA section is text.

(module x/codec/plist)
(import x/type/class)
(import x/type/str)
(import x/type/list)
(import x/type/dict)
(import x/reader/lexer)
(import x/codec/entity entity-decode)

(def %pl-to (prim-ref 'convert 'to))

(def %pl-fail (fn (_ why what) (Err raise 'value (Str8 append "Plist: " why) what)))

; The lexer, made on first use.  A comment or a CDATA section may hold a >,
; so each has a rule ahead of the tag's.
(def %pl-lexer (pair () ()))
(def %pl-tokens
  (fn (_ text)
    (when (null? (first %pl-lexer))
      (%set-first! %pl-lexer
        (Lexer make
          (list (Lexer until () "<!--" "-->")
                (Lexer until 'cdata "<![CDATA[" "]]>")
                (Lexer until 'tag "<" ">" 'take)
                (Lexer run 'text (list (pair 1 59) (pair 61 255) (pair -128 -1))
                                 (list (pair 1 59) (pair 61 255) (pair -128 -1)))
                (Lexer any 'bad)))))
    ((first %pl-lexer) read-str text)))

; A tag's name: what is between its < and > as far as the first white space.
(def %pl-name
  (fn (_ inner)
    (first (Str8 split " " (Str8 trim (Str8 replace "\t" " " (Str8 replace "\n" " " inner)))))))

; A token as marks, each (open . NAME), (close . NAME) or (text . TEXT).  An
; empty element, <NAME/>, is an open and a close.
(def %pl-marks
  (fn (_ token)
    (def text (List ref 1 token))
    (def size (Str8 length text))
    (match
      ((eq? (first token) 'text)  (list (pair 'text (entity-decode text))))
      ((eq? (first token) 'cdata) (list (pair 'text (Str8 sub 9 (- size 12) text))))
      ((eq? (first token) 'tag)
        (let ((inner (Str8 sub 1 (- size 2) text)))
          (match
            ((or (Str8 starts? "?" inner) (Str8 starts? "!" inner)) ())
            ((Str8 starts? "/" inner)
              (list (pair 'close (%pl-name (Str8 sub 1 (- size 3) inner)))))
            ((Str8 ends? "/" inner)
              (let ((name (%pl-name (Str8 sub 0 (- size 3) inner))))
                (list (pair 'open name) (pair 'close name))))
            (#t (list (pair 'open (%pl-name inner)))))))
      (#t (%pl-fail "a < that starts no tag" text)))))

; MARKS from the first that is not white space between elements.
(def %pl-skip
  (fn (self marks)
    (if (and (pair? marks) (eq? (first (first marks)) 'text)
             (= (Str8 length (Str8 trim (rest (first marks)))) 0))
      (self (rest marks))
      marks)))

(def %pl-at?
  (fn (_ kind name marks)
    (and (pair? marks) (eq? (first (first marks)) kind) (Str8 =? (rest (first marks)) name))))

; MARKS past the one of KIND and NAME they must start with.
(def %pl-expect
  (fn (_ kind name marks)
    (def at (%pl-skip marks))
    (if (%pl-at? kind name at)
      (rest at)
      (%pl-fail (Str8 append "expected " (if (eq? kind 'open) "<" "</") name ">")
                (if (null? at) "the end" (rest (first at)))))))

; The text up to element NAME's close: (TEXT . MARKS), MARKS past the close.
(def %pl-text
  (fn (_ name marks)
    ((fn (self marks pieces)
       (if (and (pair? marks) (eq? (first (first marks)) 'text))
         (self (rest marks) (pair (rest (first marks)) pieces))
         (pair (Str8 join "" (List reverse pieces)) (%pl-expect 'close name marks))))
     marks ())))

(def %pl-integer
  (fn (_ text)
    (def n (%pl-to (Str8 trim text) (Type named 'INTEGER) 10))
    (if (number? n) n (%pl-fail "not an integer" text))))

; The value MARKS start with: (VALUE . MARKS), MARKS past it.
(def %pl-value
  (fn (value marks)
    (def at (%pl-skip marks))
    (unless (and (pair? at) (eq? (first (first at)) 'open))
      (%pl-fail "expected a value" (if (null? at) "the end" (rest (first at)))))
    (def name (rest (first at)))
    (def is? (fn (_ other) (Str8 =? name other)))
    (match
      ((is? "dict")
        (let ((dict (Dict make)))
          ((fn (self marks)
             (def at (%pl-skip marks))
             (if (%pl-at? 'close "dict" at)
               (pair dict (rest at))
               (let ((key (%pl-text "key" (%pl-expect 'open "key" at))))
                 (def held (value (rest key)))
                 (dict set! (first key) (first held))
                 (self (rest held)))))
           (rest at))))
      ((is? "array")
        ((fn (self marks items)
           (def at (%pl-skip marks))
           (if (%pl-at? 'close "array" at)
             (pair (List reverse items) (rest at))
             (let ((item (value at)))
               (self (rest item) (pair (first item) items)))))
         (rest at) ()))
      ((is? "true")  (pair #t (%pl-expect 'close name (rest at))))
      ((is? "false") (pair #f (%pl-expect 'close name (rest at))))
      ((is? "integer")
        (let ((text (%pl-text name (rest at)))) (pair (%pl-integer (first text)) (rest text))))
      ((or (is? "string") (is? "real") (is? "date") (is? "data")) (%pl-text name (rest at)))
      (#t (%pl-fail "no such element" name)))))

(def-class Plist ()
  (doc "XML property lists, the format of macOS preference files and TextMate themes."
    (note "The binary form is not read; plutil -convert xml1 makes an XML one of it.")
    (example "(Plist parse \"<plist><array><integer>1</integer><false/></array></plist>\")" "(1 #f)"))
  (static
    (method parse (self (param text STRING "The property list's text"))
      (doc "The value a property list holds: a dict as a Dict with string keys, an array as a list, a string, an integer, and true and false as #t and #f. A real, a date and data are their text as written. Text that is not a property list raises a label 'value Err."
        (returns ANY "Dict, list, string, integer, #t or #f")
        (example "(Plist parse \"<plist><array><string>a &amp; b</string><integer>3</integer><true/></array></plist>\")" "(\"a & b\" 3 #t)")
        (example "((Plist parse \"<plist><dict><key>name</key><string>Dawn</string></dict></plist>\") get \"name\")" "\"Dawn\""))
      (def marks
        (List fold-right (fn (_ after token) (List append (%pl-marks token) after)) () (%pl-tokens text)))
      (def held (%pl-value (%pl-expect 'open "plist" marks)))
      (def after (%pl-skip (%pl-expect 'close "plist" (rest held))))
      (unless (null? after) (%pl-fail "text after </plist>" (rest (first after))))
      (first held))))

(doc (provide x/codec/plist Plist)
  (example "(Plist parse \"<plist><string>a</string></plist>\")" "\"a\"")
  "Plist: read XML property lists.")
