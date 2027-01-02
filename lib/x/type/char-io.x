; char-io.x -- UTF-8-aware CHARACTER write/display handlers (x-lang)
;
; A CHARACTER holds a Unicode code point. The type's IO stacks boot EMPTY
; (the C write/display handlers are gone with the C print stack), so until
; this file loads a char renders as the bounded #<obj:CHARACTER> form.
; The handlers pushed here own the full behaviour, so UTF-8 lives in
; x-lang, not C:
;   display  -> the code point's UTF-8 bytes (via x/codec/utf8 + bytes->str)
;   write    -> #\ prefix, then a named char (#\newline, ...) or the glyph
;
; Loaded right after the codec and string layer at boot, before any
; character is printed.

(module x/type/char-io)
(import x/codec/utf8)
; Fetch the type-system helpers from the catalogue (registered by sys/type.x).
(import x/core/doors char->int int->char type-by-atom type-of type-push-write)
(def %type-push-display (prim-ref (lit type) (lit push-display)))
; Fetch the type prims from the catalogue (ns `type` is de-registered, R5).
; Fetch the char/int casts from the catalogue (ns `char`/`int` utility members de-registered, R5).




; The code point's UTF-8 byte string -- a CHARACTER is a 1-code-point string.
; (str from-list), which x/type/str-utf8 publishes, already encodes a
; code-point char to its bytes; it is fetched once, here.
(def %char->str
  (let ((from-list (prim-ref (lit str) (lit from-list))))
    (fn (_ ch) (from-list (list ch)))))

; --- display: raw glyph bytes ---

(def %char-display
  (fn (_ ch) (display (%char->str ch))))

; --- write: #\ prefix + named char or glyph ---

; Named characters, by code point. Mirrors the C type's data alist so
; (write #\newline) stays "#\newline", not a literal newline.
(def %char-names
  (lit
    ((0 . "null") (7 . "alarm") (8 . "backspace") (9 . "tab")
     (10 . "newline") (13 . "return") (27 . "escape") (32 . "space")
     (127 . "delete"))))

(def %char-name
  (fn (_ cp)
    (let loop ((al %char-names))
      (unless (null? al)
        (if (= (first (first al)) cp)
          (rest (first al))
          (loop (rest al)))))))

(def %char-write
  (fn (_ ch)
    (display "#\\")
    (let ((name (%char-name (char->int ch))))
      (if (null? name)
        (display (%char->str ch))   ; glyph: the char's UTF-8 bytes
        (display name)))))          ; named: #\newline etc.

; --- install (onto the empty boot stacks) ---

(let ((ct (type-by-atom (type-of (int->char 0)))))
  (%type-push-display ct %char-display)
  (type-push-write   ct %char-write))

(doc (provide x/type/char-io)
  (example "(Io write-to-str #\\a)" "\"#\\\\a\"")
  (example "(Str8 length (Io display-to-str #\\é))" "2")
  "UTF-8-aware write/display handlers for CHARACTER values, so a code point
   renders as its glyph.")
