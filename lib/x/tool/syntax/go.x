; go.x -- the Go highlighting grammar
;
; x/tool/syntax's catalogue names this module for .go files and imports it
; the first time a file needs the grammar.
;
; A comment is a comment.  A string is a string, a raw string in back
; quotes too, and a rune a character.  A number is a number with its _s, a
; 0x, 0b or 0o and an i.  A keyword is a keyword, true, false, nil and iota
; constants, a predeclared type a class, and a built-in function (len,
; make, append...) a name.  A bracket, a comma or a semicolon is
; punctuation, every other operator an operator.  A name starting with a
; capital is exported, not a type, so it is plain.  A comment, a string or
; a raw string still open at the end of the text runs to it; a block
; comment and a raw string span lines, so a text is read from its start.

(module x/tool/syntax/go)
(import x/type/list)
(import x/reader/lexer)
(import x/tool/syntax)

(def %sxg-keywords
  (list "break" "case" "chan" "const" "continue" "default" "defer" "else"
        "fallthrough" "for" "func" "go" "goto" "if" "import" "interface" "map"
        "package" "range" "return" "select" "struct" "switch" "type" "var"))

(def %sxg-types
  (list "any" "bool" "byte" "comparable" "complex64" "complex128" "error"
        "float32" "float64" "int" "int8" "int16" "int32" "int64" "rune"
        "string" "uint" "uint8" "uint16" "uint32" "uint64" "uintptr"))

(def %sxg-builtins
  (list "append" "cap" "clear" "close" "complex" "copy" "delete" "imag" "len"
        "make" "max" "min" "new" "panic" "print" "println" "real" "recover"))

(def %sxg-ops
  (list "{" "}" "(" ")" "[" "]" ";" ","
        "+" "-" "*" "/" "%" "&" "|" "^" "<" ">" "=" "!" "." ":" "~"
        "<<" ">>" "&^" "+=" "-=" "*=" "/=" "%=" "&=" "|=" "^=" "<<=" ">>=" "&^="
        "&&" "||" "<-" "++" "--" "==" "!=" "<=" ">=" ":=" "..."))

; a space, a tab, a carriage return, a newline and a form feed
(def %sxg-blanks (list 32 9 13 10 12))
(def %sxg-start (list (pair 65 90) (pair 97 122) 95 (pair 128 255) (pair -128 -1)))
(def %sxg-rest (list (pair 48 57) (pair 65 90) (pair 97 122) 95 (pair 128 255) (pair -128 -1)))
(def %sxg-suffix (list (pair 48 57) (pair 65 90) (pair 97 122) 95))
; a rune's one byte: any but a quote, a backslash and a newline
(def %sxg-ascii (list (pair 0 9) (pair 11 38) (pair 40 91) (pair 93 127)))
(def %sxg-high (list (pair 128 255) (pair -128 -1)))
; an escape's bytes after the backslash: any but a quote and a newline
(def %sxg-escaped (list (pair 0 9) (pair 11 38) (pair 40 255) (pair -128 -1)))

(def %sxg-rules
  (fn (_)
    (list (Lexer run (lit blank) %sxg-blanks %sxg-blanks)
          (Lexer until (lit comment) "//" "\n" (lit to-end))
          (Lexer until (lit comment) "/*" "*/" (lit to-end))
          (Lexer nested (lit string) "\"" (lit body) (list (list (lit body) 34 92 ())) (lit to-end))
          (Lexer until (lit string) "`" "`" (lit take) (lit to-end))
          (Lexer pattern (lit char) (list (list "'" 1 1) (list %sxg-ascii 1 1) (list "'" 1 1)))
          (Lexer pattern (lit char) (list (list "'" 1 1) (list %sxg-high 2 4) (list "'" 1 1)))
          (Lexer pattern (lit char) (list (list "'" 1 1) (list "\\" 1 1) (list %sxg-escaped 1 10) (list "'" 1 1)))
          (Lexer table (lit char) (list "'\\''"))
          (Lexer run (lit name) %sxg-start %sxg-rest)
          (Lexer number (lit number) %sxg-suffix)
          (Lexer table (lit op) %sxg-ops)
          (Lexer any (lit other)))))

(def %sxg-name
  (fn (_ t)
    (match ((List includes? t %sxg-keywords) (lit keyword))
           ((List includes? t (list "true" "false" "nil" "iota")) (lit constant))
           ((List includes? t %sxg-types) (lit class))
           ((List includes? t %sxg-builtins) (lit name))
           (#t ()))))

(def %sxg-op
  (fn (_ t)
    (if (List includes? t (list "{" "}" "(" ")" "[" "]" ";" ",")) (lit punct) (lit operator))))

(Syntax register!
  (let ((g (Syntax make (lit go) (%sxg-rules)
             (list (pair (lit comment) (lit comment)) (pair (lit string) (lit string))
                   (pair (lit char) (lit char)) (pair (lit number) (lit number))
                   (pair (lit name) %sxg-name) (pair (lit op) %sxg-op)))))
    (g files (list ".go"))
    g))

(doc (provide x/tool/syntax/go)
  (note "Imported by x/tool/syntax the first time a .go file needs the grammar; (Syntax named 'go) loads it.")
  (example "((Syntax named 'go) spans \"func f(s string) int { return len(s) }\")" "((0 4 'keyword) (6 1 'punct) (9 6 'class) (15 1 'punct) (17 3 'class) (21 1 'punct) (23 6 'keyword) (30 3 'name) (33 1 'punct) (35 1 'punct) (37 1 'punct))")
  "The Go highlighting grammar: keywords, types, built-ins, constants, numbers, runes, strings and comments.")
