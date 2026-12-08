; lua.x -- the Lua highlighting grammar
;
; x/tool/syntax's catalogue names this module for .lua files and a #! line
; running lua, and imports it the first time a file needs the grammar.
;
; A comment is a comment: -- to the line's end, or --[[ to ]] and its
; levels --[=[ to ]=] up to three =s.  A string is a string: in quotes with
; \ escapes, or in long brackets, [[ to ]] and its levels.  A --[ with no
; second [ is a line comment, but a --[= that opens no long comment reads
; as -- and the code after it.  A keyword is a keyword, true, false
; and nil constants, and self a name.  A number is a number, hex and
; exponents included.  A bracket, a comma or a semicolon is punctuation,
; every other operator an operator, :: around a label too.  A long comment
; or a long string still open at the end of the text runs to it; they span
; lines, so a text is read from its start.

(module x/tool/syntax/lua)
(import x/type/list)
(import x/type/str)
(import x/reader/lexer)
(import x/tool/syntax)

(def %sxl-keywords
  (list "and" "break" "do" "else" "elseif" "end" "for" "function" "goto" "if"
        "in" "local" "not" "or" "repeat" "return" "then" "until" "while"))

(def %sxl-ops
  (list "{" "}" "(" ")" "[" "]" ";" ","
        "+" "-" "*" "/" "//" "%" "^" "#" "&" "~" "|" "<<" ">>" "=" "==" "~="
        "<" "<=" ">" ">=" "." ".." "..." ":" "::"))

; a space, a tab, a carriage return, a newline and a form feed
(def %sxl-blanks (list 32 9 13 10 12))
(def %sxl-start (list (pair 65 90) (pair 97 122) 95))
(def %sxl-rest (list (pair 48 57) (pair 65 90) (pair 97 122) 95))
; a line comment's first byte after --: any but a [ and a newline
(def %sxl-after (list (pair 0 9) (pair 11 90) (pair 92 255) (pair -128 -1)))
(def %sxl-line (list (pair 0 9) (pair 11 255) (pair -128 -1)))
; the byte after a --[ that opens no long comment: any but [, = and a newline
(def %sxl-not-long (list (pair 0 9) (pair 11 60) (pair 62 90) (pair 92 255) (pair -128 -1)))

; The long bracket rules for a tag from prefix: one a level, [[ ]] to [===[ ]===].
(def %sxl-long
  (fn (_ tag prefix)
    (List map
      (fn (_ eqs)
        (Lexer until tag (Str8 append prefix (Str8 append "[" (Str8 append eqs "[")))
          (Str8 append "]" (Str8 append eqs "]")) (lit to-end)))
      (list "" "=" "==" "==="))))

(def %sxl-quoted
  (fn (_ open)
    (Lexer nested (lit string) open (lit body)
      (list (list (lit body) (if (Str8 =? open "'") 39 34) 92 ())) (lit to-end))))

(def %sxl-rules
  (fn (_)
    (List append
      (list (Lexer run (lit blank) %sxl-blanks %sxl-blanks)
            (Lexer until (lit comment) "#!" "\n" (lit to-end))
            (Lexer pattern (lit comment) (list (list "-" 2 2) (list %sxl-after 1 1) (list %sxl-line 0 ())))
            (Lexer pattern (lit comment)
              (list (list "-" 2 2) (list "[" 1 1) (list %sxl-not-long 1 1) (list %sxl-line 0 ())))
            (Lexer table (lit comment) (list "--" "--[")))
      (%sxl-long (lit comment) "--")
      (%sxl-long (lit string) "")
      (list (%sxl-quoted "\"")
            (%sxl-quoted "'")
            (Lexer run (lit name) %sxl-start %sxl-rest)
            (Lexer number (lit number) ())
            (Lexer table (lit op) %sxl-ops)
            (Lexer any (lit other))))))

(def %sxl-name
  (fn (_ t)
    (match ((List includes? t %sxl-keywords) (lit keyword))
           ((List includes? t (list "true" "false" "nil")) (lit constant))
           ((Str8 =? t "self") (lit name))
           (#t ()))))

(def %sxl-op
  (fn (_ t)
    (if (List includes? t (list "{" "}" "(" ")" "[" "]" ";" ",")) (lit punct) (lit operator))))

(Syntax register!
  (let ((g (Syntax make (lit lua) (%sxl-rules)
             (list (pair (lit comment) (lit comment)) (pair (lit string) (lit string))
                   (pair (lit number) (lit number)) (pair (lit name) %sxl-name)
                   (pair (lit op) %sxl-op)))))
    (g files (list ".lua"))
    (g interpreters (list "lua" "luajit"))
    g))

(doc (provide x/tool/syntax/lua)
  (note "Imported by x/tool/syntax the first time a .lua file, or a #! line running lua, needs the grammar; (Syntax named 'lua) loads it.")
  (example "((Syntax named 'lua) spans \"local t = {[[a]]} -- c\")" "((0 5 'keyword) (8 1 'operator) (10 1 'punct) (11 5 'string) (16 1 'punct) (18 4 'comment))")
  "The Lua highlighting grammar: keywords, constants, numbers, quoted and long strings, line and long comments.")
