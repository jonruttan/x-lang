; git.x -- the highlighting grammars for git's own files
;
; x/tool/syntax's catalogue names this module for .gitignore files (the
; gitignore grammar), .gitattributes files (gitattributes) and the commit,
; merge and tag messages git opens an editor on (gitcommit), and imports it
; the first time a file needs one of them.  git's config files are ini's.
;
; A token is a line, so a window colours without reading from the start.
;
; In all three, a line whose first byte is a # is a comment.  In a
; gitignore pattern, a ! before it is an operator, a *, a ? and a [...]
; are operators, a \ and the byte after it an escape, and a / punctuation.
; A gitattributes line is a pattern so coloured, then its attributes: a
; set one (text) a name, an unset one (-diff) or an unspecified one
; (!eol) its sign an operator and its name a name, and one with a value
; (eol=lf) its name, an operator and the value a string.  A commit
; message's trailer (Signed-off-by: name) has its token a name and its
; colon punctuation; a token with no - in it (Fixes:) reads as text, so
; a subject's "fix: ..." is no trailer.  The subject line is plain, since
; a line alone cannot tell it is the first.

(module x/tool/syntax/git)
(import x/type/list)
(import x/type/str)
(import x/reader/lexer)
(import x/tool/syntax)
(import x/core/doors char->int int+ int- str-byte-len str-byte-ref)

(def %sxq-line-bytes (list (pair 0 9) (pair 11 255) (pair -128 -1)))

(def %sxq-rules
  (fn (_)
    (list (Lexer table (lit nl) (list "\n"))
          (Lexer run (lit line) %sxq-line-bytes %sxq-line-bytes)
          (Lexer any (lit other)))))

(def %sxq-byte (fn (_ t i n) (if (< i n) (char->int (str-byte-ref t i)) -1)))
(def %sxq-blank? (fn (_ c) (List includes? c (list 32 9 13))))

; The end of a [...] class whose [ is at i: past its ], or the end.
(def %sxq-class-end
  (fn (self t i n)
    (match ((>= i n) n) ((= (%sxq-byte t i n) 93) (int+ i 1)) (#t (self t (int+ i 1) n)))))

; A pattern's pieces from i to e, onto acc in reverse.
(def %sxq-pattern
  (fn (self t i e acc)
    (let ((c (%sxq-byte t i e)))
      (match ((>= i e) acc)
             ((= c 92) (let ((j (if (< (int+ i 1) e) (int+ i 2) e)))
                         (self t j e (pair (list i (int- j i) (lit escape)) acc))))
             ((= c 91) (let ((j (%sxq-class-end t (int+ i 2) e)))
                         (self t j e (pair (list i (int- j i) (lit operator)) acc))))
             ((List includes? c (list 42 63)) (self t (int+ i 1) e (pair (list i 1 (lit operator)) acc)))
             ((= c 47) (self t (int+ i 1) e (pair (list i 1 (lit punct)) acc)))
             (#t (self t (int+ i 1) e acc))))))

; Whether a line is a comment: its first byte a #.
(def %sxq-comment? (fn (_ t n) (= (%sxq-byte t 0 n) 35)))

(def %sxq-ignore-line
  (fn (_ t)
    (let ((n (str-byte-len t)))
      (List reverse
        (match ((%sxq-comment? t n) (list (list 0 n (lit comment))))
               ((= (%sxq-byte t 0 n) 33) (%sxq-pattern t 1 n (list (list 0 1 (lit operator)))))
               (#t (%sxq-pattern t 0 n ())))))))

; The end of a word from i: at a blank or the line's end.
(def %sxq-word-end
  (fn (self t i n) (if (if (< i n) (not (%sxq-blank? (%sxq-byte t i n))) #f) (self t (int+ i 1) n) i)))

(def %sxq-skip
  (fn (self t i n) (if (%sxq-blank? (%sxq-byte t i n)) (self t (int+ i 1) n) i)))

; The offset of byte c from i in t before e, else e.
(def %sxq-find
  (fn (self t i e c) (if (if (< i e) (not (= (%sxq-byte t i e) c)) #f) (self t (int+ i 1) e c) i)))

; An attribute's pieces, from i to e, onto acc.
(def %sxq-attribute
  (fn (_ t i e acc)
    (let ((c (%sxq-byte t i e)) (q (%sxq-find t i e 61)))
      (match ((List includes? c (list 45 33))
               (pair (list (int+ i 1) (int- e (int+ i 1)) (lit name)) (pair (list i 1 (lit operator)) acc)))
             ((< q e)
               (pair (list (int+ q 1) (int- e (int+ q 1)) (lit string))
                 (pair (list q 1 (lit operator)) (pair (list i (int- q i) (lit name)) acc))))
             (#t (pair (list i (int- e i) (lit name)) acc))))))

; The attributes' pieces from i, onto acc in reverse.
(def %sxq-attributes
  (fn (self t i n acc)
    (let ((s (%sxq-skip t i n)))
      (if (>= s n) acc
        (let ((e (%sxq-word-end t s n)))
          (self t e n (%sxq-attribute t s e acc)))))))

(def %sxq-attributes-line
  (fn (_ t)
    (let ((n (str-byte-len t)))
      (if (%sxq-comment? t n) (list (list 0 n (lit comment)))
        (let ((e (%sxq-word-end t 0 n)))
          (List reverse (%sxq-attributes t e n (%sxq-pattern t 0 e ()))))))))

; Whether t from 0 to c is a trailer's token: letters, digits and -s, a -
; among them, so a subject's "fix:" is none.
(def %sxq-token?
  (fn (_ t c)
    (let ((ok (fn (_ b) (match ((if (>= b 65) (<= b 90) #f) #t) ((if (>= b 97) (<= b 122) #f) #t)
                               ((if (>= b 48) (<= b 57) #f) #t) (#t (= b 45)))))
          (is (List range 0 c)))
      (if (List all? (fn (_ i) (ok (%sxq-byte t i c))) is)
        (List any? (fn (_ i) (= (%sxq-byte t i c) 45)) is)
        #f))))

(def %sxq-commit-line
  (fn (_ t)
    (let ((n (str-byte-len t)))
      (let ((c (%sxq-find t 0 n 58)))
        (match ((%sxq-comment? t n) (list (list 0 n (lit comment))))
               ((if (< c n) (if (%sxq-token? t c) (= (%sxq-byte t (int+ c 1) n) 32) #f) #f)
                 (list (list 0 c (lit name)) (list c 1 (lit punct))))
               (#t ()))))))

(def %sxq-grammar
  (fn (_ name line files names)
    (let ((g (Syntax make name (%sxq-rules) (list (pair (lit line) line)))))
      (g sync (fn (_ _ _) #t))
      (g files files)
      (g names names)
      g)))

(Syntax register! (%sxq-grammar (lit gitignore) %sxq-ignore-line (list ".gitignore") ()))
(Syntax register! (%sxq-grammar (lit gitattributes) %sxq-attributes-line (list ".gitattributes") ()))
(Syntax register! (%sxq-grammar (lit gitcommit) %sxq-commit-line ()
                    (list "COMMIT_EDITMSG" "MERGE_MSG" "TAG_EDITMSG" "SQUASH_MSG")))

(doc (provide x/tool/syntax/git)
  (note "Imported by x/tool/syntax the first time a .gitignore, a .gitattributes or a commit, merge or tag message needs its grammar; (Syntax named 'gitignore), (Syntax named 'gitattributes) and (Syntax named 'gitcommit) load it.")
  (example "((Syntax named 'gitignore) spans \"# c\\n!/build/*.o\\n\")" "((0 3 'comment) (4 1 'operator) (5 1 'punct) (11 1 'punct) (12 1 'operator))")
  (example "((Syntax named 'gitattributes) spans \"*.x text eol=lf -diff\\n\")" "((0 1 'operator) (4 4 'name) (9 3 'name) (12 1 'operator) (13 2 'string) (16 1 'operator) (17 4 'name))")
  (example "((Syntax named 'gitcommit) spans \"fix: a\\n\\nSigned-off-by: J\\n# c\\n\")" "((8 13 'name) (21 1 'punct) (25 3 'comment))")
  "The highlighting grammars for .gitignore, .gitattributes and commit messages: comments, patterns, attributes and trailers.")
