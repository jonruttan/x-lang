; tool/textmate.x -- Textmate: a TextMate theme as an x theme file.
;
; A .tmTheme, which TextMate, Sublime Text and others read, is a property
; list of rules, each a selector over scopes and the colours and font style
; of what it selects.  A scope is a dotted name a grammar gives a piece of
; text, string.quoted.double.x, and a piece has a stack of them, the
; outermost first.
;
; A terminal theme (Theme, x/tool/syntax) has a row a class instead.  So each
; class stands for the scopes the editor grammars in editors/ give it in x
; source, and its row is what the theme's rules say of those: for the
; foreground, the background and the font style apart, the rule that selects
; the scopes most closely, a later rule winning a tie.
;
; Selectors are read as far as themes use them: alternatives parted by
; commas, each scopes parted by spaces that must be met in that order, and
; after a - scopes that must not be.  An alternative written with any other
; operator is left out.

(module x/tool/textmate)
(import x/type/class)
(import x/type/str)
(import x/type/list)
(import x/type/dict)
(import x/codec/hex)
(import x/codec/plist)

; Each class of x/tool/syntax and its scopes, outermost first.
(def %tm-scopes
  '((comment  "source.x" "comment.line.semicolon.x")
    (string   "source.x" "string.quoted.double.x")
    (char     "source.x" "constant.character.x")
    (number   "source.x" "constant.numeric.x")
    (keyword  "source.x" "keyword.control.x")
    (constant "source.x" "constant.language.boolean.x")
    (class    "source.x" "support.class.x")
    (private  "source.x" "variable.other.private.x")
    (name     "source.x")
    (punct    "source.x" "punctuation.section.parens.x")
    (operator "source.x" "keyword.operator.macro.x")
    (escape   "source.x" "string.quoted.double.x" "constant.character.escape.x")
    (error    "source.x" "invalid.illegal.x")))

(def %tm-words
  (fn (_ text)
    (List filter (fn (_ word) (not (Str8 empty? word)))
      (Str8 split " " (Str8 replace "\t" " " (Str8 replace "\n" " " text))))))

; --- selectors ----------------------------------------------------------------

(def %tm-plain?
  (fn (_ word)
    (null? (List find (fn (_ operator) (Str8 includes? operator word)) (list "(" ")" "|" "&" ">" ":" "*")))))

; An alternative's words as (SCOPES EXCLUDED ...): the scopes before the
; first -, and those after each.
(def %tm-alternative
  (fn (_ words)
    (List map (fn (_ group) (List reverse group))
      (List reverse
        (List fold
          (fn (_ groups word)
            (match
              ((Str8 =? word "-") (pair () groups))
              ((Str8 starts? "-" word)
                (pair (list (Str8 sub 1 (- (Str8 length word) 1) word)) groups))
              (#t (pair (pair word (first groups)) (rest groups)))))
          (list ()) words)))))

; A selector's alternatives, those with an operator not read left out.
(def %tm-selector
  (fn (_ text)
    (List filter (fn (_ alternative) (pair? (first alternative)))
      (List map %tm-alternative
        (List filter (fn (_ words) (List all? %tm-plain? words))
          (List map %tm-words (Str8 split "," text)))))))

(def %tm-selects?
  (fn (_ selector scope)
    (or (Str8 =? selector scope) (Str8 starts? (Str8 append selector ".") scope))))

; How closely SCOPES select STACK, both innermost first: a (DEPTH . LENGTH) a
; scope, the depth in the stack it met and how many names it is written
; with; 'none when one is not met.
(def %tm-closeness
  (fn (self scopes stack)
    (match
      ((null? scopes) ())
      ((null? stack) 'none)
      ((%tm-selects? (first scopes) (first stack))
        (let ((outer (self (rest scopes) (rest stack))))
          (if (eq? outer 'none) 'none
            (pair (pair (List length stack) (List length (Str8 split "." (first scopes)))) outer))))
      (#t (self scopes (rest stack))))))

; Whether closeness A is at least B: the innermost scope decides, by depth
; and then by length, then the next out.
(def %tm-as-close?
  (fn (self a b)
    (match
      ((null? b) #t)
      ((null? a) #f)
      ((not (= (first (first a)) (first (first b)))) (> (first (first a)) (first (first b))))
      ((not (= (rest (first a)) (rest (first b))))   (> (rest (first a)) (rest (first b))))
      (#t (self (rest a) (rest b))))))

(def %tm-closer
  (fn (_ a b) (match ((eq? a 'none) b) ((eq? b 'none) a) ((%tm-as-close? b a) b) (#t a))))

; The closest of a selector's alternatives to STACK, 'none for none.
(def %tm-closest
  (fn (_ selector stack)
    (List fold
      (fn (_ best alternative)
        (if (List any? (fn (_ excluded) (not (eq? (%tm-closeness (List reverse excluded) stack) 'none)))
              (rest alternative))
          best
          (%tm-closer best (%tm-closeness (List reverse (first alternative)) stack))))
      'none selector)))

; --- rules --------------------------------------------------------------------

; A theme's rules as (SELECTOR . SETTINGS), SETTINGS a Dict.  The first entry
; has no scope: its settings are the editor's own, and answered apart.
(def %tm-settings (fn (_ entry) (entry get-or (Dict make) "settings")))
(def %tm-rules
  (fn (_ entries)
    (List map (fn (_ entry) (pair (%tm-selector (entry get "scope")) (%tm-settings entry)))
      (List filter (fn (_ entry) (str? (entry get-or () "scope"))) entries))))
(def %tm-global
  (fn (_ entries)
    (def entry (List find (fn (_ entry) (null? (entry get-or () "scope"))) entries))
    (if (null? entry) (Dict make) (%tm-settings entry))))

; The value of setting KEY the closest rule that has one gives STACK, or nil.
(def %tm-setting
  (fn (_ rules key stack)
    (rest
      (List fold
        (fn (_ best rule)
          (def value ((rest rule) get-or () key))
          (def close (if (null? value) 'none (%tm-closest (first rule) stack)))
          (if (or (eq? close 'none)
                  (and (not (eq? (first best) 'none)) (not (%tm-as-close? close (first best)))))
            best
            (pair close value)))
        (pair 'none ()) rules))))

; --- colours and font styles ----------------------------------------------------

; The bytes of #RGB, #RRGGBB or #RRGGBBAA, or nil for any other text.
(def %tm-bytes
  (fn (_ text)
    (if (not (and (str? text) (Str8 starts? "#" text))) ()
      (let ((digits (Str8 sub 1 (- (Str8 length text) 1) text)))
        (def size (Str8 length digits))
        (match
          ((= size 3)
            (guard (_ ()) (Hex decode-bytes (Str8 join "" (List map (fn (_ i) (Str8 repeat 2 (Str8 sub i 1 digits))) (list 0 1 2))))))
          ((or (= size 6) (= size 8)) (guard (_ ()) (Hex decode-bytes digits)))
          (#t ()))))))

; A theme's colour as "#rrggbb", or nil for none or one not written in hex.
; A fourth byte is how opaque it is: the colour is mixed with UNDER, the
; bytes of the theme's background, which a terminal cannot do.
(def %tm-colour
  (fn (_ text under)
    (def bytes (%tm-bytes text))
    (if (null? bytes) ()
      (let ((opacity (if (= (List length bytes) 4) (List ref 3 bytes) 255)))
        (Str8 append "#"
          (Hex encode-bytes
            (List map
              (fn (_ i) (/ (+ (* (List ref i bytes) opacity) (* (List ref i under) (- 255 opacity)) 127) 255))
              (list 0 1 2))))))))

(def %tm-attributes
  (fn (_ style)
    (List filter (fn (_ name) (not (null? name)))
      (List map
        (fn (_ word)
          (match ((Str8 =? word "bold") 'bold) ((Str8 =? word "italic") 'italic)
                 ((Str8 =? word "underline") 'underline) ((Str8 =? word "strikethrough") 'strike)
                 (#t ())))
        (%tm-words (if (null? style) "" style))))))

; --- the theme ------------------------------------------------------------------

; A name as a symbol a theme file can hold: letters and digits lowered, each
; run of anything else one -.
(def %tm-symbol
  (fn (_ name)
    (def kept
      (Str8 join ""
        (List map
          (fn (_ i)
            (def c (Str8 sub i 1 name))
            (if (Str8 includes? c "abcdefghijklmnopqrstuvwxyz0123456789") c " "))
          (List range 0 (Str8 length name)))))
    (def words (%tm-words kept))
    (when (null? words) (Err raise 'value "Textmate: the theme has no name; give one" name))
    (def text (Str8 join "-" words))
    (Str8 ->sym (if (Str8 includes? (Str8 sub 0 1 text) "0123456789") (Str8 append "theme-" text) text))))

(def %tm-read
  (fn (_ text)
    (def theme (Plist parse text))
    (unless (and (Dict dict? theme) (pair? (theme get-or () "settings")))
      (Err raise 'value "Textmate: not a theme, it has no settings" ()))
    theme))

(def %tm-form
  (fn (_ theme name)
    (def entries (theme get "settings"))
    (def rules (%tm-rules entries))
    (def global (%tm-global entries))
    (def under
      (let ((bytes (%tm-bytes (global get-or () "background")))) (if (null? bytes) (list 0 0 0) bytes)))
    (def row
      (fn (_ entry)
        (def stack (List reverse (rest entry)))
        (def foreground (%tm-colour (%tm-setting rules "foreground" stack) under))
        (list (first entry)
              (%tm-attributes (%tm-setting rules "fontStyle" stack))
              (if (null? foreground) (%tm-colour (global get-or () "foreground") under) foreground)
              (%tm-colour (%tm-setting rules "background" stack) under))))
    (pair 'theme
      (pair (if (null? name) (%tm-symbol (Str8 downcase (theme get-or "" "name"))) (first name))
            (List map row %tm-scopes)))))

(def %tm-row-text
  (fn (_ row)
    (def colour (fn (_ value) (if (null? value) "()" (Str8 append "\"" value "\""))))
    (Str8 append "  (" (symbol->str (first row))
      " (" (Str8 join " " (List map symbol->str (List ref 1 row))) ") "
      (colour (List ref 2 row)) " " (colour (List ref 3 row)) ")")))

(def-class Textmate ()
  (doc "TextMate themes, .tmTheme files, as x themes: the colours an editor draws x source in, for the terminal."
    (note "The terminal keeps its own background and the colours of its cursor and selection: a theme file says only how each class of text is drawn.")
    (note "An x theme has one class for every plain name, so a name being called or defined is drawn as any other is.")
    (see Theme)
    (example "(first (rest (Textmate form \"<plist><dict><key>name</key><string>Ink</string><key>settings</key><array><dict/></array></dict></plist>\")))" "'ink"))
  (static
    (method form (self (param text STRING "A .tmTheme's text")
                       . (param name SYMBOL "Optionally the theme's name; its own, lowered and hyphened, if left out"))
      (doc "The theme as a theme file's form, (theme NAME ROW ...), a row for every class. Text that is not a TextMate theme raises a label 'value Err."
        (returns LIST "The form")
        (sample "(first (rest (Textmate form (File read-all \"Sunburst.tmTheme\"))))" "'sunburst"))
      (%tm-form (%tm-read text) name))

    (method file (self (param text STRING "A .tmTheme's text")
                       . (param name SYMBOL "Optionally the theme's name; its own, lowered and hyphened, if left out"))
      (doc "The theme as a theme file's text: its form, a row a line, and a (use NAME) that draws with it."
        (returns STRING "The text, to write to ~/.config/x/theme.x")
        (sample "(display (Textmate file (File read-all \"Sunburst.tmTheme\")))" "the theme file, printed"))
      (def form (%tm-form (%tm-read text) name))
      (def called (symbol->str (List ref 1 form)))
      (Str8 append "(theme " called "\n"
        (Str8 join "\n" (List map %tm-row-text (rest (rest form)))) ")\n(use " called ")\n"))))

(doc (provide x/tool/textmate Textmate)
  (note "x/tool/syntax's Theme reads the theme file.")
  (example "(first (rest (Textmate form \"<plist><dict><key>name</key><string>Ink</string><key>settings</key><array><dict/></array></dict></plist>\")))" "'ink")
  "Textmate: import TextMate themes as x theme files.")
