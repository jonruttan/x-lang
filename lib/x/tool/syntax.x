; syntax.x -- Syntax: lexical highlighting, a grammar a language
;
; A grammar is a Lexer whose rules read every byte, and a table from each
; token's tag to its class: what the token is (comment, string, keyword ...)
; in one vocabulary every renderer shares.  A grammar answers spans, each
; (offset length class) in source order, and a renderer turns them into what
; its output needs: ANSI codes for a terminal, Rouge's span markup for HTML,
; or a class byte a text byte for a screen editor that lays out its own rows.
;
; A grammar reads from a line its lexer can start at, one outside any string
; or comment.  Its sync test names such lines, and spans walks back to one
; from the first byte asked for, a bounded number of lines; a grammar with no
; sync test reads from the start of the text.  So a string opened above a
; window colours the window's start.
;
; x-lang's own grammar is (Syntax x).  An atom's class is the reader's
; answer: the bytes are read on the base and the value's type decides, so a
; colour cannot disagree with the evaluator, and a literal a lang adds
; classifies without this file knowing its syntax.  The constructs are
; lib/x/constructs.x, the list the formatter, the linter and the
; documentation read.
;
; Other languages' grammars come from their bundles: a bundle.xon's
; (grammar ...) forms are the catalogue, with the formats' grammars x-lang
; ships, and a grammar's module is imported the first time a
; file needs it.  A file's grammar is the one its modeline names, else the
; one a rule in the user's syntax file gives it, else its #! line's
; interpreter's, else its name's.
;
; How a terminal draws each class is a theme: a Style (x/tui/style) a class,
; data apart from any grammar.  The theme in use is the default unless the
; user's theme file names another; the file is read on first use, so a
; process that never colours does not open it.

(module x/tool/syntax)
(import x/type/class)
(import x/type/str)
(import x/type/dict)
(import x/type/list)
(import x/reader/lexer)
(import x/repl/ansi)
(import x/sys/posix)
(import x/sys/file)
(import x/sys/stream)
(import x/tui/style Style style-nearest)

; The walks run per token and per byte, so they ride cached prims: a class
; door costs a dispatch and allocates.
(import x/core/doors char->int int+ int- str-append str-byte-len str-byte-ref str-byte-sub tok-read-str image-recache-hook!)
(def %sx-bytes  (prim-ref (lit str)  (lit from-list)))
(def %sx-byte (fn (_ s i) (char->int (str-byte-ref s i))))

; --- the classes --------------------------------------------------------------

; Each class and its Rouge token class.  A class's index is its place here
; from 1, the byte a cell row holds being 64 plus it; a byte of no class is a
; space.
(def %sx-table
  (list (list (lit comment)  "c1")
        (list (lit string)   "s")
        (list (lit char)     "sc")
        (list (lit number)   "m")
        (list (lit keyword)  "k")
        (list (lit constant) "kc")
        (list (lit class)    "nc")
        (list (lit private)  "nv")
        (list (lit name)     "n")
        (list (lit punct)    "p")
        (list (lit operator) "o")
        (list (lit escape)   "se")
        (list (lit error)    "err")))

; The default theme, each row (CLASS ATTRIBUTES FOREGROUND BACKGROUND) as
; Style make takes them; punct and operator are drawn plain.
(def %sx-default-rows
  (list (list (lit comment)  (lit (dim))  () ())
        (list (lit string)   ()           2  ())
        (list (lit char)     ()           5  ())
        (list (lit number)   ()           3  ())
        (list (lit keyword)  (lit (bold)) 5  ())
        (list (lit constant) (lit (bold)) 1  ())
        (list (lit class)    (lit (bold)) 6  ())
        (list (lit private)  (lit (dim))  () ())
        (list (lit name)     ()           4  ())
        (list (lit escape)   ()           5  ())
        (list (lit error)    (lit (bold)) 1  ())))

(def %sx-row
  (fn (self cls rows)
    (match
      ((null? rows) ())
      ((eq? cls (first (first rows))) (first rows))
      (#t (self cls (rest rows))))))

(def %sx-index
  (fn (self cls rows i)
    (match
      ((null? rows) 0)
      ((eq? cls (first (first rows))) i)
      (#t (self cls (rest rows) (int+ i 1))))))

(def %sx-reset "\x1b[0m")

; --- themes -------------------------------------------------------------------

; A class's sequence sets its style over the plain one: every renderer resets
; after a span, so the reset Style's sequence starts with is left off, and a
; plain style has no sequence.
(def %sx-code
  (fn (_ style)
    (if (= style 0) ""
      (let ((s (Style sgr style)))
        (str-append "\x1b[" (str-byte-sub s 4 (int- (str-byte-len s) 4)))))))

; A hex digit's value, nil for any other byte.
(def %sx-hex-digit
  (fn (_ b)
    (match
      ((and (<= 48 b) (<= b 57))  (- b 48))
      ((and (<= 65 b) (<= b 70))  (- b 55))
      ((and (<= 97 b) (<= b 102)) (- b 87))
      (#t ()))))

(def %sx-to (prim-ref 'convert 'to))
(def %sx-decimal (fn (_ n) (%sx-to n (Type named 'STRING) 10)))

; The RED, GREEN and BLUE of an exact colour, "#RRGGBB".
(def %sx-rgb
  (fn (_ text)
    (def digits
      (if (and (= (str-byte-len text) 7) (= (%sx-byte text 0) 35))
        (List map (fn (_ i) (%sx-hex-digit (%sx-byte text i))) (list 1 2 3 4 5 6))
        (list ())))
    (when (List includes? () digits)
      (Err raise 'value "Theme: an exact colour is #RRGGBB" text))
    (List map (fn (_ i) (+ (* 16 (List ref i digits)) (List ref (+ i 1) digits)))
      (list 0 2 4))))

; A row's colour as Style make takes it: an exact one is its nearest of the
; 256.
(def %sx-indexed (fn (_ colour) (if (str? colour) (style-nearest (%sx-rgb colour)) colour)))

; The SGR parameters that set an exact colour, KIND 38 for the foreground and
; 48 for the background; nil for a colour that is not exact.
(def %sx-exact-parameters
  (fn (_ kind colour)
    (when (str? colour)
      (Str8 join ";" (pair kind (pair "2" (List map %sx-decimal (%sx-rgb colour))))))))

; A row's sequence on a terminal that shows exact colours.
(def %sx-exact-code
  (fn (_ attributes foreground background)
    (def base
      (%sx-code (Style make attributes (if (str? foreground) () foreground)
                                       (if (str? background) () background))))
    (def exact
      (Str8 join ";"
        (List filter (fn (_ p) (not (null? p)))
          (list (%sx-exact-parameters "38" foreground) (%sx-exact-parameters "48" background)))))
    (match
      ((= (str-byte-len exact) 0) base)
      ((= (str-byte-len base) 0) (Str8 append "\x1b[" exact "m"))
      (#t (Str8 append (str-byte-sub base 0 (- (str-byte-len base) 1)) ";" exact "m")))))

; Each (CLASS . SEQUENCE) of rows, the exact colours kept.
(def %sx-exact-codes
  (fn (_ rows)
    (List map (fn (_ row) (pair (first row) (apply %sx-exact-code (rest row)))) rows)))

; Each (CLASS . STYLE) of rows (CLASS ATTRIBUTES FOREGROUND BACKGROUND).
(def %sx-styles
  (fn (_ rows)
    (List map
      (fn (_ row)
        (if (= (%sx-index (first row) %sx-table 1) 0)
          (Err raise (lit value) "Theme: no such class" (first row))
          (pair (first row)
                (Style make (first (rest row))
                            (%sx-indexed (first (rest (rest row))))
                            (%sx-indexed (first (rest (rest (rest row)))))))))
      rows)))

; Styles over base's: a class in over replaces base's.
(def %sx-over
  (fn (_ base over)
    (List append over (List filter (fn (_ p) (null? (%sx-row (first p) over))) base))))

; The SGR sequence of a class in the codes a theme holds, empty for a class
; drawn plain.
(def %sx-sgr
  (fn (_ codes cls)
    (let ((row (%sx-row cls codes))) (if (null? row) "" (rest row)))))

(def %sx-theme (pair () ()))
(def %sx-default (pair () ()))
; Themes register! added, kept in an image; and the user's file's, read on
; first use and dropped by forget!, as (THEMES) once read.
(def %sx-themes (pair () ()))
(def %sx-user (pair () ()))

; A user file: $VAR, else $XDG_CONFIG_HOME/x/NAME, else ~/.config/x/NAME;
; nil for an empty VAR or no home.
(def %sx-config-file
  (fn (_ var name)
    (let ((o (Sys getenv var)))
      (if (not (null? o)) (if (= (str-byte-len o) 0) () o)
        (let ((c (Sys getenv "XDG_CONFIG_HOME")) (h (Sys getenv "HOME")))
          (if (not (null? c)) (Str8 append c "/x/" name)
            (if (null? h) () (Str8 append h "/.config/x/" name))))))))

(def %sx-theme-file (fn (_) (%sx-config-file "X_THEME" "theme.x")))

; The user's file, read once.  No file is no themes; one that does not read
; is one line on stderr and the default, as an unreadable construct list is.
(def %sx-read-user!
  (fn (_)
    (if (null? (first %sx-user))
      (let ((path (%sx-theme-file)))
        (%set-first! %sx-user (list ()))
        (if (if (null? path) #f (File exists? path))
          (guard (e (Stream with-fd 2
                      (fn (_)
                        (display "x/tool/syntax: theme file " path " unreadable (" e
                                 ") -- the default theme is used\n"))))
            (Theme load! path))
          ()))
      ())))

; The themes and the theme to use a theme file's forms name, (THEMES . USE),
; nothing registered yet: each (theme NAME ROW ...) is ROWS over the theme of
; that name the file or the registry already has, else over the default, and
; (use NAME) the theme to use.
(def %sx-theme-forms
  (fn (self forms themes use)
    (if (null? forms) (pair themes use)
      (let ((f (first forms)))
        (match
          ((if (pair? f) (eq? (first f) (lit theme)) #f)
            (let ((name (first (rest f))))
              (def base (let ((t (List find (fn (_ t) (eq? (t name) name)) themes)))
                          (if (null? t) (Theme named name) t)))
              (self (rest forms)
                    (pair ((if (null? base) (Theme default) base) with (rest (rest f)) name)
                          themes)
                    use)))
          ((if (pair? f) (eq? (first f) (lit use)) #f)
            (self (rest forms) themes (first (rest f))))
          (#t (Err raise (lit value) "Theme: a theme file holds (theme NAME ROW ...) and (use NAME)" f)))))))

; --- reading ------------------------------------------------------------------

; The start of the line holding byte i.
(def %sx-line-start
  (fn (self s i)
    (match
      ((<= i 0) 0)
      ((= (%sx-byte s (int- i 1)) 10) i)
      (#t (self s (int- i 1))))))

; One past the end of the line holding byte i, its newline included, and
; never past lim.
(def %sx-line-end
  (fn (self s i lim)
    (match
      ((>= i lim) lim)
      ((= (%sx-byte s i) 10) (int+ i 1))
      (#t (self s (int+ i 1) lim)))))

; Where to read from to colour byte at: a line start the sync test passes,
; at most `lines` lines back, or the line that many back; the text's start
; when the grammar has no test.
(def %sx-sync-from
  (fn (_ g s at)
    (def ok? (g sync))
    (if (null? ok?) 0
      ((fn (self ls k)
         (match
           ((= ls 0) 0)
           ((ok? s ls) ls)
           ((>= k (g lines)) ls)
           (#t (self (%sx-line-start s (int- ls 1)) (int+ k 1)))))
       (%sx-line-start s at) 0))))

; A token's class from the grammar's table: the entry's class, or a function
; of the token's text answering one, or answering the token's pieces, each
; (offset length class) inside the text, in order; nil for a tag with no
; entry.
(def %sx-class-of
  (fn (_ table tag text)
    (def hit
      ((fn (self es) (if (null? es) () (if (eq? (first (first es)) tag) (first es) (self (rest es)))))
       table))
    (if (null? hit) ()
      (let ((c (rest hit))) (if (if (null? c) #t (symbol? c)) c (if (str? c) c (c text)))))))

; One span (offset length class) clipped to [lo, hi) onto acc; a span with
; no class or none of its bytes in range is left off.
(def %sx-clip
  (fn (_ o n cls lo hi acc)
    (def e (int+ o n))
    (if (if (null? cls) #t (if (<= e lo) #t (>= o hi))) acc
      (let ((s0 (if (< o lo) lo o)) (e0 (if (> e hi) hi e)))
        (pair (list s0 (int- e0 s0) cls) acc)))))

; The pieces of a token at offset at, each moved to the text's offsets.
(def %sx-pieces
  (fn (self ps at lo hi acc)
    (if (null? ps) acc
      (let ((p (first ps)))
        (self (rest ps) at lo hi
          (%sx-clip (int+ at (first p)) (first (rest p)) (first (rest (rest p))) lo hi acc))))))

; The tokens' spans inside [lo, hi), each (offset length class), offsets
; counted in the text the tokens were read from from base.  A token with no
; class is left out; bytes after the lexer stops are plain.
(def %sx-walk
  (fn (self table toks at lo hi acc)
    (if (if (null? toks) #t (>= at hi)) (%reverse acc)
      (let ((tag (first (first toks))) (text (first (rest (first toks)))))
        (let ((n (str-byte-len text)))
          (if (<= (int+ at n) lo) (self table (rest toks) (int+ at n) lo hi acc)
            (let ((cls (%sx-class-of table tag text)))
              (self table (rest toks) (int+ at n) lo hi
                (if (pair? cls)
                  (%sx-pieces cls at lo hi acc)
                  (%sx-clip at n cls lo hi acc))))))))))

(def %sx-spans
  (fn (_ g s start len lim)
    (def from (%sx-sync-from g s start))
    (def hi (int+ start len))
    (def to (if (>= hi lim) lim (%sx-line-end s hi lim)))
    (def whole? (if (= from 0) (= to (str-byte-len s)) #f))
    (def toks ((g %lexer) read-str (if whole? s (str-byte-sub s from (int- to from)))))
    (%sx-walk (g classes) toks from start hi ())))

; --- rendering ----------------------------------------------------------------

; Each renderer walks the spans over [start, start + len), the pieces it
; makes in order: (plain at n) for the bytes between spans, (styled span at n)
; for a span's, cut at the edges of the range.
(def %sx-render
  (fn (self spans pos hi plain styled acc)
    (def sp (if (null? spans) () (first spans)))
    (def o (if (null? sp) hi (first sp)))
    (def e (if (null? sp) hi (int+ o (first (rest sp)))))
    (match
      ((if (null? sp) #t (>= o hi))
        (%reverse (if (< pos hi) (pair (plain pos (int- hi pos)) acc) acc)))
      ((<= e pos) (self (rest spans) pos hi plain styled acc))
      (#t
        (let ((o0 (if (< o pos) pos o)) (e0 (if (> e hi) hi e)))
          (self (rest spans) e0 hi plain styled
            (pair (styled sp o0 (int- e0 o0))
                  (if (< pos o0) (pair (plain pos (int- o0 pos)) acc) acc))))))))

(def %sx-html-escape
  (fn (_ s)
    (Str8 replace ">" "&gt;" (Str8 replace "<" "&lt;" (Str8 replace "&" "&amp;" s)))))

; A run of n copies of byte b, from a run string grown as long as asked.
(def %sx-runs (pair () ()))
(def %sx-run
  (fn (_ b n)
    (def hit ((fn (self rs) (if (null? rs) () (if (= (first (first rs)) b) (first rs) (self (rest rs)))))
              (first %sx-runs)))
    (def have (if (null? hit) "" (rest hit)))
    (if (<= n (str-byte-len have)) (str-byte-sub have 0 n)
      (let ((grown ((fn (self r) (if (< (str-byte-len r) n) (self (str-append r r)) r))
                    (if (= (str-byte-len have) 0) (%sx-bytes (list b)) have))))
        (%set-first! %sx-runs (pair (pair b grown) (first %sx-runs)))
        (str-byte-sub grown 0 n)))))

; --- x-lang's grammar -----------------------------------------------------------

; The constructs, as a Dict used as a set.  An unreadable file yields an empty
; set and one line on stderr: losing a colour is not worth refusing to start
; a session over, and an empty set otherwise looks like a line with no
; construct on it.
(def %sx-load-keywords
  (fn (_)
    (guard (e (do (Stream with-fd 2
                    (fn (_)
                      (display "x/tool/syntax: construct vocabulary unreadable ("
                               e ") -- constructs will not colour\n")))
                  (Dict make)))
      (let ((path (%module-resolve-file "x/constructs.x")) (d (Dict make)))
        (List for-each
          (fn (_ entry) (d set! (Str8 str (first entry)) #t))
          (first (tok-read-str (%base) (File read-all path))))
        d))))

; The construct set and the memo of atom classes, made on first use and
; dropped by forget!: a lang that registers literal syntax changes what the
; reader answers.
(def %sx-kw (pair () ()))
(def %sx-memo (pair () ()))

(def %sx-keywords
  (fn (_)
    (if (null? (first %sx-kw)) (%set-first! %sx-kw (%sx-load-keywords)) ())
    (first %sx-kw)))

; A name's class by the conventions the library follows: a leading % marks
; a private, a leading capital a class.
(def %sx-name-class
  (fn (_ text)
    (def b0 (if (= 0 (str-byte-len text)) 0 (%sx-byte text 0)))
    (match
      ((= b0 37) (lit private))
      ((if (>= b0 65) (<= b0 90) #f) (lit class))
      (#t (lit name)))))

; Ask the reader what an atom is.  The trailing space ends the token, which
; a read otherwise drops as unfinished; an atom the reader refuses -- half a
; literal, as a line being typed often holds -- is a name.
(def %sx-ask
  (fn (_ text)
    (if ((%sx-keywords) get-or #f text) (lit keyword)
      (let ((v (guard (_ (lit %unreadable)) (first (tok-read-str (%base) (str-append text " "))))))
        (match
          ((eq? v (lit %unreadable)) (lit name))
          ((number? v) (lit number))
          ((str? v)    (lit string))
          ((char? v)   (lit char))
          ((eq? v #t)  (lit constant))
          ((eq? v #f)  (lit constant))
          ((null? v)   (lit constant))
          (#t (%sx-name-class text)))))))

(def %sx-atom-class
  (fn (_ text)
    (if (null? (first %sx-memo)) (%set-first! %sx-memo (Dict make)) ())
    (let ((hit ((first %sx-memo) get-or () text)))
      (if (null? hit)
        (let ((cls (%sx-ask text))) ((first %sx-memo) set! text cls) cls)
        hit))))

; An atom runs to a blank, a paren or a semicolon, and does not start with a
; quote; a byte above 127 is part of one, whichever sign the engine reads it
; with.
(def %sx-atom-first (list (pair 33 33) (pair 35 39) (pair 42 58) (pair 60 255) (pair -128 -1)))
(def %sx-atom-rest  (list (pair 33 39) (pair 42 58) (pair 60 255) (pair -128 -1)))
(def %sx-dq (list (list (lit dq) 34 92 ())))

(def %sx-x-rules
  (fn (_)
    (list (Lexer until (lit comment) ";" "\n" (lit to-end))
          (Lexer nested (lit string) "\"" (lit dq) %sx-dq (lit to-end))
          (Lexer nested (lit string) "#\"" (lit dq) %sx-dq (lit to-end))
          (Lexer pattern (lit char) (list (list "#" 1 1) (list "\\" 1 1) (list #t 1 1)
                                          (list %sx-atom-rest 0 ())))
          (Lexer run (lit blank) (list (pair 0 32)) (list (pair 0 32)))
          (Lexer table (lit paren) (list "(" ")"))
          (Lexer run (lit atom) %sx-atom-first %sx-atom-rest)
          (Lexer any (lit bad)))))

; A line that opens a top-level form starts outside any string or comment.
(def %sx-x-sync (fn (_ s ls) (= (%sx-byte s ls) 40)))

(def %sx-x (pair () ()))
(def %sx-registry (pair () ()))

; --- the catalogue --------------------------------------------------------------

; A grammar a lang bundle declares in its bundle.xon, as
; (grammar NAME (module MODULE) (files SUFFIX ...) (names NAME ...)
;               (interpreters INTERPRETER ...)),
; is a row (NAME MODULE ROOT FILES NAMES INTERPRETERS): ROOT the bundle's
; directory, and MODULE imported from it the first time a file needs the
; grammar.  A registered grammar is a row with no module.  The bundles are
; read once, on the first lookup.
;
; x-lang's own grammars for formats no bundle owns are forms of the same
; shape, here: each module is in x-lang's library, so its row has no root.
; A bundle's grammar of the same name is asked first.
(def %sx-bundle-rows (pair () ()))

(def %sx-own-grammars
  (lit ((grammar json (module x/tool/syntax/json) (files ".json"))
        (grammar markdown (module x/tool/syntax/markdown) (files ".md" ".markdown"))
        (grammar html (module x/tool/syntax/html) (files ".html" ".htm" ".xhtml"))
        (grammar xml (module x/tool/syntax/html) (files ".xml" ".svg" ".xsl" ".xslt" ".xsd" ".plist"))
        (grammar css (module x/tool/syntax/css) (files ".css"))
        (grammar yaml (module x/tool/syntax/yaml) (files ".yaml" ".yml"))
        (grammar toml (module x/tool/syntax/toml) (files ".toml"))
        (grammar ini (module x/tool/syntax/toml) (files ".ini" ".cfg" ".gitconfig" ".gitmodules" ".git/config" ".editorconfig"))
        (grammar diff (module x/tool/syntax/diff) (files ".diff" ".patch"))
        (grammar rust (module x/tool/syntax/rust) (files ".rs"))
        (grammar javascript (module x/tool/syntax/javascript) (files ".js" ".mjs" ".cjs") (interpreters "node"))
        (grammar typescript (module x/tool/syntax/javascript) (files ".ts" ".mts" ".cts") (interpreters "deno" "ts-node" "tsx"))
        (grammar go (module x/tool/syntax/go) (files ".go"))
        (grammar lua (module x/tool/syntax/lua) (files ".lua") (interpreters "lua" "luajit"))
        (grammar gitignore (module x/tool/syntax/git) (files ".gitignore"))
        (grammar gitattributes (module x/tool/syntax/git) (files ".gitattributes"))
        (grammar gitcommit (module x/tool/syntax/git) (names "COMMIT_EDITMSG" "MERGE_MSG" "TAG_EDITMSG" "SQUASH_MSG"))
        (grammar csv (module x/tool/syntax/csv) (files ".csv"))
        (grammar tsv (module x/tool/syntax/csv) (files ".tsv"))
        (grammar roff (module x/tool/syntax/roff) (files ".1" ".2" ".3" ".4" ".5" ".6" ".7" ".8" ".9" ".man" ".mdoc" ".roff" ".ms" ".me" ".mm" ".tr"))
        (grammar containerfile (module x/tool/syntax/containerfile) (files ".containerfile" ".dockerfile") (names "Containerfile" "Dockerfile")))))

(def %sx-warn
  (fn (_ parts)
    (Stream with-fd 2
      (fn (_) (display (Str8 join "" (pair "x/tool/syntax: " (List map (fn (_ p) (Str8 str p)) parts))) "\n")))))

; The bundles directory, as x.sh finds it: $X_BUNDLE_DIR, else the install's
; bundles, else deps/bundles in a checkout.
(def %sx-bundle-dir
  (fn (_)
    (let ((d (Sys getenv "X_BUNDLE_DIR")))
      (if (if (null? d) #f (< 0 (str-byte-len d))) d
        (guard (_ "deps/bundles") (%path-join %install-root "bundles"))))))

(def %sx-grammar-keys (list (lit module) (lit files) (lit names) (lit interpreters)))
(def %sx-rule-keys (rest %sx-grammar-keys))

(def %sx-grammar-bad
  (fn (_ form why) (Err raise (lit value) (str-append "Syntax: a grammar form " why) form)))

; Each of KEYS' clause in a (grammar NAME ...) form, nil for one it leaves
; out; a clause of another key is refused, saying the form HOLDS.
(def %sx-grammar-clauses
  (fn (_ form keys holds)
    (if (if (pair? (rest form)) (symbol? (first (rest form))) #f) ()
      (%sx-grammar-bad form "needs a name"))
    (List for-each
      (fn (_ c)
        (if (if (pair? c) (List includes? (first c) keys) #f) () (%sx-grammar-bad form holds)))
      (rest (rest form)))
    (List map
      (fn (_ key)
        (let ((c (List find (fn (_ c) (eq? (first c) key)) (rest (rest form)))))
          (if (null? c) () (rest c))))
      keys)))

; The row of a (grammar ...) form from the bundle at ROOT.
(def %sx-grammar-row
  (fn (_ form root)
    (def cs (%sx-grammar-clauses form %sx-grammar-keys
              "holds (module M), (files ...), (names ...) and (interpreters ...)"))
    (def module (first cs))
    (if (if (pair? module) (symbol? (first module)) #f) ()
      (%sx-grammar-bad form "needs (module NAME)"))
    (pair (first (rest form)) (pair (first module) (pair root (rest cs))))))

; The row of a rule in the user's syntax file: a grammar's name and the
; files, names and interpreters it is for, as a row with no module or root.
(def %sx-rule-row
  (fn (_ form)
    (pair (first (rest form))
          (pair () (pair () (%sx-grammar-clauses form %sx-rule-keys
                              "in the syntax file holds (files ...), (names ...) and (interpreters ...)"))))))

; The user's syntax file, (Syntax rules-file), and its rows, read once.
(def %sx-rules (pair () ()))

(def %sx-rules-file (fn (_) (%sx-config-file "X_SYNTAX" "syntax.x")))

; The user's rules: each (grammar NAME ...) form in the syntax file.  No file
; is no rules; one that does not read is one line on stderr and no rules.
(def %sx-user-rules
  (fn (_)
    (if (null? (first %sx-rules))
      (let ((path (%sx-rules-file)))
        (%set-first! %sx-rules
          (list (if (if (null? path) #t (not (File exists? path))) ()
                  (guard (e (do (%sx-warn (list "syntax file " path " unreadable (" e ") -- its rules are left out"))
                                ()))
                    (List map
                      (fn (_ f)
                        (if (if (pair? f) (eq? (first f) (lit grammar)) #f) (%sx-rule-row f)
                          (Err raise (lit value) "Syntax: a syntax file holds (grammar NAME ...) forms" f)))
                      (tok-read-str (%base) (File read-all path))))))))
      ())
    (first (first %sx-rules))))

; Every bundle's rows; a bundle.xon that does not read is one line on stderr
; and its grammars left out.
(def %sx-read-bundles
  (fn (_)
    (def dir (%sx-bundle-dir))
    (List flat-map
      (fn (_ k)
        (let ((root (%path-join dir k)))
          (def manifest (%path-join root "bundle.xon"))
          (if (not (File exists? manifest)) ()
            (guard (e (do (%sx-warn (list manifest " unreadable (" e ") -- its grammars are left out"))
                          ()))
              ; A row's root is the bundle's import root, its lib/.
              (List map (fn (_ f) (%sx-grammar-row f (%path-join root "lib")))
                (List filter (fn (_ f) (if (pair? f) (eq? (first f) (lit grammar)) #f))
                  (tok-read-str (%base) (File read-all manifest))))))))
      (guard (_ ()) (File list-dir dir)))))

(def %sx-bundles
  (fn (_)
    (if (null? (first %sx-bundle-rows))
      (let ((rows (%sx-read-bundles)))
        (%set-first! %sx-bundle-rows
          (list (List append rows
                  (List filter (fn (_ r) (null? (%sx-row (first r) rows)))
                    (List map (fn (_ f) (%sx-grammar-row f ())) %sx-own-grammars))))))
      ())
    (first (first %sx-bundle-rows))))

(def %sx-registered
  (fn (_ name) (List find (fn (_ g) (eq? (g name) name)) (first %sx-registry))))

; Every row: the registered grammars', then the bundles' not registered.
(def %sx-rows
  (fn (_)
    (def own (List map (fn (_ g) (list (g name) () () (g files) (g names) (g interpreters)))
               (first %sx-registry)))
    (List append own
      (List filter (fn (_ r) (null? (%sx-row (first r) own))) (%sx-bundles)))))

; A row's grammar: its root, where it has one, made an import root and its module
; imported, which registers the grammar.  The bundle.xon's files, names and
; interpreters are the grammar's where it sets none.  One that does not load
; is one line on stderr, and the row is dropped so it is not tried again.
(def %sx-load
  (fn (_ row)
    (def root (first (rest (rest row))))
    (guard (e (do (%sx-warn (list "grammar " (first row) " did not load (" e ")"))
                  (%set-first! %sx-bundle-rows
                    (list (List filter (fn (_ r) (not (eq? r row))) (%sx-bundles))))
                  ()))
      (if (if (null? root) #t (List includes? root (first %import-roots-cell))) () (import-path! root))
      (eval (list (lit import) (first (rest row))))
      (let ((g (%sx-registered (first row))))
        (if (null? g)
          (Err raise (lit value) "Syntax: the module registers no grammar of that name"
                     (first (rest row)))
          (do (if (null? (g files)) (g files (List ref 3 row)) ())
              (if (null? (g names)) (g names (List ref 4 row)) ())
              (if (null? (g interpreters)) (g interpreters (List ref 5 row)) ())
              g))))))

; --- what a file is: modeline, interpreter, name ----------------------------------

; The offset past the Nth newline from the start, or the text's end.
(def %sx-head-end
  (fn (self s i n)
    (match ((= n 0) i)
           ((>= i (str-byte-len s)) i)
           ((= (%sx-byte s i) 10) (self s (int+ i 1) (int- n 1)))
           (#t (self s (int+ i 1) n)))))

; The offset of the start of the Nth line from the end.
(def %sx-tail-start
  (fn (self s i n)
    (match ((<= i 0) 0)
           ((= (%sx-byte s (int- i 1)) 10)
             (if (= n 1) i (self s (int- i 1) (int- n 1))))
           (#t (self s (int- i 1) n)))))

; The words of a line, split at blanks and colons.
(def %sx-words
  (fn (_ line)
    (List filter (fn (_ w) (< 0 (str-byte-len w)))
      (List flat-map (fn (_ a) (List flat-map (fn (_ b) (Str8 split "\t" b)) (Str8 split ":" a)))
        (Str8 split " " line)))))

(def %sx-modeline-marks (list "vi" "vim" "ex"))
(def %sx-modeline-keys (list "ft=" "filetype=" "syn=" "syntax="))

; The grammar name a modeline in LINE gives: after vi:, vim: or ex:, the
; value of ft, filetype, syn or syntax; nil for none.
(def %sx-modeline-in
  (fn (_ line)
    (def after
      (fn (self ws)
        (match ((null? ws) ())
               ((List includes? (first ws) %sx-modeline-marks) (rest ws))
               (#t (self (rest ws))))))
    (def value
      (fn (self ws)
        (if (null? ws) ()
          (let ((k (List find (fn (_ k) (Str8 starts? k (first ws))) %sx-modeline-keys)))
            (if (null? k) (self (rest ws))
              (Str8 ->sym (str-byte-sub (first ws) (str-byte-len k) (int- (str-byte-len (first ws)) (str-byte-len k)))))))))
    (value (after (%sx-words line)))))

; The modeline's grammar name in the first or last five lines, as vi reads
; them; nil for none.
(def %sx-modeline
  (fn (_ text)
    (def n (str-byte-len text))
    (def head (str-byte-sub text 0 (%sx-head-end text 0 5)))
    (def from (%sx-tail-start text n 5))
    (def lines (List append (Str8 split "\n" head)
                            (Str8 split "\n" (str-byte-sub text from (int- n from)))))
    (def hit (List find (fn (_ l) (not (null? (%sx-modeline-in l)))) lines))
    (if (null? hit) () (%sx-modeline-in hit))))

(def %sx-base-name
  (fn (_ path)
    (let ((i (Str8 last-index-of "/" path)))
      (if (null? i) path (str-byte-sub path (int+ i 1) (int- (str-byte-len path) (int+ i 1)))))))

; The interpreter a #! line names: the program's name, or for env the first
; word after it that is not an option; nil for no #! line.
(def %sx-interpreter
  (fn (_ text)
    (if (if (< 1 (str-byte-len text)) (Str8 starts? "#!" text) #f)
      (let ((ws (%sx-words (Str8 trim (str-byte-sub text 2 (int- (%sx-head-end text 0 1) 2))))))
        (if (null? ws) ()
          (let ((prog (%sx-base-name (first ws))))
            (if (not (str=? prog "env")) prog
              (let ((w (List find (fn (_ w) (not (= (%sx-byte w 0) 45))) (rest ws))))
                (if (null? w) () (%sx-base-name w)))))))
      ())))

; An interpreter's name without a trailing version: python3.12 is python.
(def %sx-unversioned
  (fn (self s)
    (let ((n (str-byte-len s)))
      (if (if (< 0 n) (let ((c (%sx-byte s (int- n 1)))) (if (= c 46) #t (if (< 47 c) (< c 58) #f))) #f)
        (self (str-byte-sub s 0 (int- n 1)))
        s))))

; The row among ROWS for a file: the one whose interpreters hold the #! line's
; interpreter, else the one whose files the name ends with or whose names
; hold its base name.
(def %sx-row-match
  (fn (_ rows path interp)
    (def by-interp
      (if (null? interp) ()
        (let ((plain (%sx-unversioned interp)))
          (List find
            (fn (_ r) (List any? (fn (_ i) (if (str=? i interp) #t (str=? i plain)))
                        (first (rest (rest (rest (rest (rest r))))))))
            rows))))
    (def base (%sx-base-name path))
    (if (not (null? by-interp)) by-interp
      (List find
        (fn (_ r)
          (if (List any? (fn (_ suffix) (Str8 ends? suffix path)) (first (rest (rest (rest r))))) #t
            (List any? (fn (_ nm) (str=? nm base)) (first (rest (rest (rest (rest r))))))))
        rows))))

; The row for a file: a modeline's name, else the user's rule for it, else
; the grammars' own, each by the #! line's interpreter, then the name's
; ending or the whole base name.
(def %sx-row-for
  (fn (_ rows path text)
    (def mode (if (null? text) () (%sx-modeline text)))
    (def by-mode (if (null? mode) () (List find (fn (_ r) (eq? (first r) mode)) rows)))
    (def interp (if (null? text) () (%sx-interpreter text)))
    (if (not (null? by-mode)) by-mode
      (let ((by-rule (%sx-row-match (%sx-user-rules) path interp)))
        (if (not (null? by-rule)) by-rule (%sx-row-match rows path interp))))))

; --- the Theme class ------------------------------------------------------------

(def-class Theme ()
  (doc "How a terminal draws each class: a Style (x/tui/style) a class, a class the theme leaves out drawn plain. The theme in use, (Theme current), is what Syntax ansi, sgr and code draw with."
    (note "The user's theme file is $X_THEME, else $XDG_CONFIG_HOME/x/theme.x, else ~/.config/x/theme.x, and an empty X_THEME reads none. It is data, read and never evaluated: each (theme NAME ROW ...) is a theme, its rows over the theme of that name already known, else over the default, and (use NAME) the theme to use. A row is (CLASS ATTRIBUTES FOREGROUND BACKGROUND) as Style make takes them, so (theme default (comment (italic) 8 ())) changes only comments.")
    (note "A colour is 0-255, nil for the terminal's own, or an exact one as \"#RRGGBB\". An exact colour is drawn as written when $COLORTERM says the terminal shows them (Ansi exact?), and as the nearest of the 256 otherwise.")
    (note "The file is read on the first use of a theme, and again after forget!; one that does not read is one line on stderr and the default theme.")
    (example "((Theme default) style 'keyword)" "1537")
    (example "((Theme default) sgr 'number)" "\"\\x1b[33m\""))
  (doc (name ()) "The theme's name, a symbol"
    (example "((Theme default) name)" "'default"))
  (doc (styles ()) "Each (CLASS . STYLE): STYLE a Style integer"
    (example "((Theme make 'mono '((keyword (bold) () ()))) styles)" "(('keyword . 1))"))
  (doc (codes ()) "Each (CLASS . SEQUENCE): the SGR sequence that draws the class on a terminal of 256 colours"
    (example "((Theme make 'mono '((keyword (bold) () ()))) codes)" "(('keyword . \"\\x1b[1m\"))"))

  (doc (exact ()) "Each (CLASS . SEQUENCE): the SGR sequence that draws the class on a terminal that shows exact colours"
    (example "((Theme make 'warm '((keyword (bold) \"#E28964\" ()))) exact)" "(('keyword . \"\\x1b[1;38;2;226;137;100m\"))"))

  (method style (self (param cls SYMBOL "A class"))
    (doc "The Style the theme draws a class with, 0 (plain) for one it leaves out. A Style holds an exact colour as its nearest of the 256."
      (returns INTEGER "A Style")
      (example "((Theme default) style 'punct)" "0"))
    (let ((row (%sx-row cls (self styles)))) (if (null? row) 0 (rest row))))

  (method drawn (self)
    (doc "Each (CLASS . SEQUENCE) for the terminal in use: exact's when it shows exact colours (Ansi exact?), else codes'."
      (returns LIST "The table sgr looks a class up in")
      (example "((Theme make 'mono '((keyword (bold) () ()))) drawn)" "(('keyword . \"\\x1b[1m\"))"))
    (if (Ansi exact?) (self exact) (self codes)))

  (method sgr (self (param cls SYMBOL "A class"))
    (doc "The SGR sequence that draws a class over the plain style, empty for a class drawn plain. A renderer resets after each span, so the sequence does not reset first."
      (returns STRING "The escape sequence")
      (example "((Theme default) sgr 'keyword)" "\"\\x1b[1;35m\""))
    (%sx-sgr (self drawn) cls))

  (method with (self (param rows LIST "Rows (CLASS ATTRIBUTES FOREGROUND BACKGROUND), as make takes them")
                     . (param name SYMBOL "Optionally the new theme's name; the same name if left out"))
    (doc "A theme with the rows over this one's: a class in rows is drawn as they say, every other as before."
      (returns Theme "The theme")
      (example "(((Theme default) with '((number (bold) 3 ()))) sgr 'number)" "\"\\x1b[1;33m\""))
    (let ((styles (%sx-over (self styles) (%sx-styles rows)))
          (called (if (null? name) (self name) (first name))))
      (def codes (List map (fn (_ p) (pair (first p) (%sx-code (rest p)))) styles))
      (def exact (%sx-over (self exact) (%sx-exact-codes rows)))
      (new Theme name called styles styles codes codes exact exact)))

  (static
    (method make (self (param name SYMBOL "The theme's name")
                       (param rows LIST "Rows (CLASS ATTRIBUTES FOREGROUND BACKGROUND), ATTRIBUTES, FOREGROUND and BACKGROUND as Style make takes them, a colour also as \"#RRGGBB\""))
      (doc "A theme drawing each class in rows as it says, and every other plain. Register it to have named and the theme file find it."
        (returns Theme "The theme")
        (example "((Theme make 'mono '((keyword (bold) () ()))) sgr 'string)" "\"\""))
      ((new Theme name name) with rows))

    (method default (self)
      (doc "The default theme: comments and privates dim; strings green, numbers yellow, names blue, characters and escapes magenta; keywords, constants and classes bold in magenta, red and cyan; errors bold red; punctuation and operators plain."
        (returns Theme "The theme")
        (example "((Theme default) sgr 'string)" "\"\\x1b[32m\""))
      (if (null? (first %sx-default))
        (%set-first! %sx-default (Theme make (lit default) %sx-default-rows))
        ())
      (first %sx-default))

    (method register! (self (param t Theme "A theme"))
      (doc "Add a theme to the ones named finds; one of the same name is replaced. A theme file's themes are found before registered ones."
        (returns Theme "The theme")
        (example "((Theme register! (Theme make 'mono ())) name)" "'mono"))
      (%set-first! %sx-themes
        (pair t (List filter (fn (_ h) (not (eq? (h name) (t name)))) (first %sx-themes))))
      t)

    (method named (self (param name SYMBOL "A theme's name"))
      (doc "The theme of that name: the user's theme file's, else a registered one, else the default for default; nil for none."
        (returns Theme "The theme, or nil")
        (example "(eq? (Theme named 'default) (Theme default))" "#t"))
      (%sx-read-user!)
      (let ((t (List find (fn (_ t) (eq? (t name) name))
                 (List append (first (first %sx-user)) (first %sx-themes)))))
        (match ((not (null? t)) t) ((eq? name (lit default)) (Theme default)) (#t ()))))

    (method names (self)
      (doc "The names named answers a theme for, the default's last."
        (returns LIST "Theme names")
        (example "(List last (Theme names))" "'default"))
      (%sx-read-user!)
      (List distinct
        (List append (List map (fn (_ t) (t name)) (List append (first (first %sx-user)) (first %sx-themes)))
                     (list (lit default)))))

    (method current (self)
      (doc "The theme in use: the one use! set, else the one the user's theme file names with (use NAME), else the default."
        (returns Theme "The theme")
        (sample "((Theme current) name)" "'default, unless use! or the theme file chose another"))
      (%sx-read-user!)
      (if (null? (first %sx-theme)) (%set-first! %sx-theme (Theme default)) ())
      (first %sx-theme))

    (method use! (self (param t Theme "A theme"))
      (doc "Draw with a theme from now on."
        (returns Theme "The theme")
        (example "((Theme use! (Theme default)) name)" "'default"))
      (%sx-read-user!)
      (%set-first! %sx-theme t)
      t)

    (method file (self)
      (doc "The user's theme file: $X_THEME, else $XDG_CONFIG_HOME/x/theme.x, else ~/.config/x/theme.x; nil for an empty X_THEME or no home. The file need not exist."
        (returns STRING "The path, or nil")
        (sample "(Theme file)" "\"/home/me/.config/x/theme.x\" with neither X_THEME nor XDG_CONFIG_HOME set"))
      (%sx-theme-file))

    (method load! (self (param path STRING "A theme file"))
      (doc "Read a theme file: its themes join the ones named finds, ahead of any of the same name, and its (use NAME) becomes the theme in use. Nothing changes when the file does not read."
        (returns LIST "The file's themes")
        (sample "(Theme load! \"/home/me/.config/x/theme.x\")" "its themes"))
      (let ((r (%sx-theme-forms (tok-read-str (%base) (File read-all path)) () ())))
        (def themes (List reverse (first r)))
        (def use (if (null? (rest r)) ()
                   (let ((t (List find (fn (_ t) (eq? (t name) (rest r))) themes)))
                     (if (null? t) (Theme named (rest r)) t))))
        (if (if (null? use) (not (null? (rest r))) #f)
          (Err raise (lit value) "Theme: use names no theme" (rest r))
          ())
        (def known (if (null? (first %sx-user)) () (first (first %sx-user))))
        (%set-first! %sx-user
          (list (List append themes
                  (List filter (fn (_ h) (null? (List find (fn (_ t) (eq? (t name) (h name))) themes)))
                    known))))
        (if (null? use) () (%set-first! %sx-theme use))
        themes))

    (method forget! (self)
      (doc "Drop the theme in use and the theme file's themes, read again on next use; registered themes stay."
        (returns NIL "Nothing")
        (example "(null? (Theme forget!))" "#t"))
      (%set-first! %sx-theme ())
      (%set-first! %sx-user ())
      ())))

; --- the Syntax class: the API -------------------------------------------------

(def-class Syntax ()
  (doc "A lexical grammar for highlighting: a Lexer whose rules read every byte, and a table from each token's tag to its class. spans answers (offset length class) for a stretch of text; ansi, html and cells render spans for a terminal, a web page and a screen editor. (Syntax x) is x-lang's own grammar."
    (note "The classes are one vocabulary, (Syntax classes), so a renderer knows every grammar's output: comment string char number keyword constant class private name punct operator escape error.")
    (note "A grammar's lexer is made on its first read, not when the grammar is: making a Lexer compiles its states, which a process that never highlights should not pay for.")
    (note "The user's syntax file, (Syntax rules-file), gives files grammars their own do not: each (grammar NAME (files ...) (names ...) (interpreters ...)) is a rule, as a bundle.xon's grammar form is without its module, asked before every grammar's own and after a modeline. It is data, read and never evaluated, on the first for-file and again after forget!; one that does not read is one line on stderr and no rules.")
    (sample "; ~/.config/x/syntax.x\n(grammar sh (files \".zsh\" \".env\") (names \"PKGBUILD\"))" "a .zsh file, a .env file and a PKGBUILD read as sh")
    (example "((Syntax x) spans \"(def x 42) ; hi\")" "((0 1 'punct) (1 3 'keyword) (5 1 'name) (7 2 'number) (9 1 'punct) (11 4 'comment))"))
  (doc (name ()) "The grammar's name, a symbol"
    (example "((Syntax x) name)" "'x"))
  (doc (rules ()) "The Lexer rules, each token's tag looked up in classes"
    (example "((Syntax make 'plain (list (Lexer any 'text)) ()) rules)" "(('any \"text\" 'text))"))
  (doc (classes ()) "Each (TAG . CLASS): CLASS a class symbol, nil to leave the token plain, or a function of the token's text answering one, or answering the token's pieces, each (offset length class) inside the text, in order, a piece of class nil left plain"
    (example "(List map (fn (_ p) (first p)) ((Syntax x) classes))" "('comment 'string 'char 'paren 'atom 'bad)"))
  (doc (sync ()) "A test (fn (_ text offset)) of a line start, true where the lexer can start outside any string or comment; nil to read from the text's start"
    (example "(((Syntax x) sync) \"a\\n(b\" 2)" "#t"))
  (doc (lines 100) "How many lines spans walks back looking for a line the sync test passes"
    (example "((Syntax x) lines)" "100"))
  (doc (files ()) "The file name endings the grammar is for, as \".x\""
    (example "((Syntax x) files)" "(\".x\" \".xon\")"))
  (doc (names ()) "The whole file names the grammar is for, as \"Makefile\""
    (example "(null? ((Syntax x) names))" "#t"))
  (doc (interpreters ()) "The programs a #! line names for the grammar's files, as \"sh\"; a version after the name is ignored, so \"python\" is for python3.12"
    (example "((Syntax x) interpreters)" "(\"x\")"))
  (doc (lexer ()) "The Lexer, made from the rules on the first read"
    (example "(null? ((Syntax make 'plain (list (Lexer any 'text)) ()) lexer))" "#t"))

  (method spans (self (param text STRING "The text")
                      . (param range INTEGER "Optionally the start, the length, and the end of the meaningful text"))
    (doc "The spans of text from start for length bytes, each (offset length class) in order, offsets into text and clipped to the range. The lexer reads from a line the sync test passes, so a string or comment opened before start colours the range's start, and to the end of the line the range ends in, never past the end given. Tokens with no class are left out."
      (returns LIST "((offset length class) ...)")
      (example "((Syntax x) spans \"\\\"a b\\\" c\" 3 4)" "((3 2 'string) (6 1 'name))"))
    (def n (str-byte-len text))
    (def start (if (null? range) 0 (first range)))
    (def len (if (if (null? range) #t (null? (rest range))) (int- n start) (first (rest range))))
    (def lim (if (if (null? range) #t (if (null? (rest range)) #t (null? (rest (rest range))))) n
               (first (rest (rest range)))))
    (%sx-spans self text start len lim))

  (method class-of (self (param tag SYMBOL "A token's tag") (param text STRING "The token's text"))
    (doc "The class the grammar gives a token, or nil for one it leaves plain; a class function may answer the token's pieces instead, each (offset length class) inside the text."
      (returns SYMBOL "A class, or the pieces")
      (example "((Syntax x) class-of 'atom \"Str8\")" "'class"))
    (%sx-class-of (self classes) tag text))

  (method %lexer (self)
    (if (null? (self lexer)) (self lexer (Lexer make (self rules))) ())
    (self lexer))

  (static
    (method make (self (param name SYMBOL "The grammar's name")
                       (param rules LIST "Lexer rules that read every byte: blanks a run, comments tagged")
                       (param classes LIST "Each (TAG . CLASS), as the classes field takes them"))
      (doc "A grammar. Set sync, lines and files on it after, and register! it to have for-file find it."
        (returns Syntax "The grammar")
        (sample "(Syntax make 'ini (list (Lexer until 'comment \";\" \"\\n\" 'to-end) (Lexer run 'blank \" \\t\\n\" \" \\t\\n\") (Lexer any 'text)) (list (pair 'comment 'comment)))" "comments coloured, everything else plain"))
      (let ((lexer ()) (sync ()) (lines 100) (files ()) (names ()) (interpreters ()))
        (new Syntax name name rules rules classes classes sync sync lines lines files files
                    names names interpreters interpreters lexer lexer)))

    (method over (self (param l Lexer "A Lexer whose rules read every byte")
                       (param classes LIST "Each (TAG . CLASS), as the classes field takes them"))
      (doc "A grammar over a Lexer already made, reading from the text's start."
        (returns Syntax "The grammar")
        (example "((Syntax over (Lexer make (list (Lexer run 'w \"ab\" \"ab\"))) (list (pair 'w 'name))) spans \"ab\")" "((0 2 'name))"))
      (let ((g (Syntax make (lit lexer) (l rules) classes))) (g lexer l) g))

    (method x (self)
      (doc "x-lang's grammar: comments, strings, character literals and parens by their syntax, and every other atom by what the reader reads it as -- a keyword when lib/x/constructs.x lists it, a number, string, character or constant by its value, and otherwise a name, a private (a leading %) or a class (a leading capital)."
        (returns Syntax "The grammar")
        (example "((Syntax x) class-of 'atom \"3\")" "'number"))
      (if (null? (first %sx-x))
        (let ((g (Syntax make (lit x) (%sx-x-rules)
                   (list (pair (lit comment) (lit comment)) (pair (lit string) (lit string))
                         (pair (lit char) (lit char)) (pair (lit paren) (lit punct))
                         (pair (lit atom) %sx-atom-class) (pair (lit bad) (lit error))))))
          (g sync %sx-x-sync)
          (g files (list ".x" ".xon"))
          (g interpreters (list "x"))
          (%set-first! %sx-x g)
          (Syntax register! g))
        (first %sx-x)))

    (method register! (self (param g Syntax "A grammar"))
      (doc "Add a grammar to the ones named and for-file finds; one of the same name is replaced. A grammar module a bundle's bundle.xon names registers its grammar this way when it loads."
        (returns Syntax "The grammar")
        (example "(eq? (Syntax register! (Syntax x)) (Syntax named 'x))" "#t"))
      (%set-first! %sx-registry
        (pair g (List filter (fn (_ h) (not (eq? (h name) (g name)))) (first %sx-registry))))
      g)

    (method named (self (param name SYMBOL "A grammar's name"))
      (doc "The grammar of that name: a registered one, else one a bundle's bundle.xon declares or x-lang ships (json, markdown, html, xml, css, yaml, toml, ini, diff, rust, javascript, typescript, go, lua, csv, tsv, roff, containerfile, gitignore, gitattributes, gitcommit), its module loaded now; nil for none."
        (returns Syntax "The grammar, or nil")
        (example "(eq? (Syntax named 'x) (Syntax x))" "#t"))
      (Syntax x)
      (let ((g (%sx-registered name)))
        (if (not (null? g)) g
          (let ((row (List find (fn (_ r) (eq? (first r) name)) (%sx-bundles))))
            (if (null? row) () (%sx-load row))))))

    (method for-file (self (param path STRING "A file name")
                           . (param text STRING "Optionally the file's text"))
      (doc "The grammar for a file: with its text, the one a modeline in the first or last five lines names (vi: set ft=NAME, or filetype, syn or syntax); else the one a rule in the user's syntax file gives it; else the one whose interpreters hold the program the #! line runs; else the one whose files the name ends with or whose names hold its base name. Registered grammars are asked before bundles' and loaded as named loads them; nil for none, and for a rule naming a grammar none knows."
        (returns Syntax "The grammar, or nil")
        (example "((Syntax for-file \"lib/x/tool/syntax.x\") name)" "'x")
        (example "((Syntax for-file \"build\" \"#!/usr/bin/env x\\n\") name)" "'x"))
      (Syntax x)
      (let ((row (%sx-row-for (%sx-rows) path (if (null? text) () (first text)))))
        (if (null? row) () (Syntax named (first row)))))

    (method rules-file (self)
      (doc "The user's syntax file: $X_SYNTAX, else $XDG_CONFIG_HOME/x/syntax.x, else ~/.config/x/syntax.x; nil for an empty X_SYNTAX or no home. The file need not exist."
        (returns STRING "The path, or nil")
        (sample "(Syntax rules-file)" "\"/home/me/.config/x/syntax.x\" with neither X_SYNTAX nor XDG_CONFIG_HOME set"))
      (%sx-rules-file))

    (method catalogue (self)
      (doc "Every grammar named and for-file can find, as (NAME MODULE ROOT FILES NAMES INTERPRETERS): the registered ones with no module or root, then each bundle's (grammar ...) forms in its bundle.xon, read once, then x-lang's own, whose modules are in its library and so have no root, but for a name a bundle declares too."
        (returns LIST "The rows")
        (example "(first (Syntax catalogue))" "('x () () (\".x\" \".xon\") () (\"x\"))"))
      (Syntax x)
      (%sx-rows))

    (method classes (self)
      (doc "Every class a grammar's table may answer, in index order."
        (returns LIST "Class symbols")
        (example "(Syntax classes)" "('comment 'string 'char 'number 'keyword 'constant 'class 'private 'name 'punct 'operator 'escape 'error)"))
      (List map (fn (_ row) (first row)) %sx-table))

    (method index (self (param cls SYMBOL "A class"))
      (doc "The class's index, from 1 in classes order; 0 for nil or a symbol not among them."
        (returns INTEGER "The index")
        (example "(Syntax index 'string)" "2"))
      (%sx-index cls %sx-table 1))

    (method rouge (self (param cls SYMBOL "A class"))
      (doc "The Rouge token class a class is written with in HTML, nil for none."
        (returns STRING "The token class")
        (example "(Syntax rouge 'keyword)" "\"k\""))
      (let ((row (%sx-row cls %sx-table))) (if (null? row) () (first (rest row)))))

    (method sgr (self (param cls SYMBOL "A class"))
      (doc "The SGR sequence a class is drawn with in the theme in use, whether or not standard output takes colour: for a screen editor that writes to its own terminal. Empty for a class drawn plain."
        (returns STRING "The escape sequence")
        (sample "(Syntax sgr 'number)" "\"\\x1b[33m\" in the default theme"))
      ((Theme current) sgr cls))

    (method code (self (param cls SYMBOL "A class"))
      (doc "The SGR sequence a class is drawn with in the theme in use when standard output takes colour (Ansi enabled?), else empty."
        (returns STRING "The escape sequence, or empty")
        (sample "(Syntax code 'number)" "\"\\x1b[33m\" in the default theme on a terminal, \"\" when output is a pipe"))
      (if (Ansi enabled?) ((Theme current) sgr cls) ""))

    (method ansi (self (param text STRING "The text the spans index")
                       (param spans LIST "Spans, as spans answers them")
                       (param start INTEGER "The first byte to draw")
                       (param len INTEGER "How many bytes")
                       . (param code-of CALLABLE "Optionally (fn (_ span)) answering a span's escape sequence, or nil for its class's"))
      (doc "The bytes of text from start, each span's wrapped in its class's sequence and a reset, the rest plain. The sequences are code's, the theme in use's and empty when colour is off, unless code-of answers one."
        (returns STRING "The text with escape sequences inserted")
        (sample "(Syntax ansi s ((Syntax x) spans s) 0 (Str8 length s))" "s coloured as x-lang"))
      (def own (if (null? code-of) () (first code-of)))
      (def on? (Ansi enabled?))
      (def codes ((Theme current) drawn))
      (Str8 join ""
        (%sx-render spans start (int+ start len)
          (fn (_ a n) (str-byte-sub text a n))
          (fn (_ sp a n)
            (def t (str-byte-sub text a n))
            (let ((c (let ((o (if (null? own) () (own sp))))
                       (if (null? o) (if on? (%sx-sgr codes (first (rest (rest sp)))) "") o))))
              (if (= (str-byte-len c) 0) t (str-append c (str-append t %sx-reset)))))
          ())))

    (method html (self (param text STRING "The text the spans index")
                       (param spans LIST "Spans, as spans answers them")
                       (param start INTEGER "The first byte to write")
                       (param len INTEGER "How many bytes"))
      (doc "The bytes of text from start as HTML: each span's in a span element whose class is its Rouge token class, so a Rouge or Pygments stylesheet styles it; every byte escaped."
        (returns STRING "The markup")
        (example "(let ((s \"(f 1)\")) (Syntax html s ((Syntax x) spans s) 0 5))" "\"<span class=\\\"p\\\">(</span><span class=\\\"n\\\">f</span> <span class=\\\"m\\\">1</span><span class=\\\"p\\\">)</span>\""))
      (Str8 join ""
        (%sx-render spans start (int+ start len)
          (fn (_ a n) (%sx-html-escape (str-byte-sub text a n)))
          (fn (_ sp a n)
            (def t (str-byte-sub text a n))
            (let ((r (Syntax rouge (first (rest (rest sp))))))
              (if (null? r) (%sx-html-escape t)
                (Str8 append "<span class=\"" r "\">" (%sx-html-escape t) "</span>"))))
          ())))

    (method cells (self (param spans LIST "Spans, as spans answers them")
                        (param start INTEGER "The first byte")
                        (param len INTEGER "How many bytes"))
      (doc "A byte a text byte from start: 64 plus the index of the byte's class, a space for a byte of none. A screen editor that lays out its own rows -- tabs widened, control bytes shown as ^X -- carries a row of these beside its text and draws each cell in its class's sgr."
        (returns STRING "len bytes")
        (example "(let ((s \"(f 1)\")) (Syntax cells ((Syntax x) spans s) 0 5))" "\"JI DJ\""))
      (Str8 join ""
        (%sx-render spans start (int+ start len)
          (fn (_ a n) (%sx-run 32 n))
          (fn (_ sp a n) (%sx-run (int+ 64 (%sx-index (first (rest (rest sp))) %sx-table 1)) n))
          ())))

    (method cell-class (self (param b ANY "A byte from cells, as a code or a character"))
      (doc "The class a cell byte stands for, nil for a space."
        (returns SYMBOL "The class, or nil")
        (example "(Syntax cell-class 66)" "'string"))
      ((fn (self rows i) (if (null? rows) () (if (= i 1) (first (first rows)) (self (rest rows) (int- i 1)))))
       %sx-table (int- (if (char? b) (char->int b) b) 64)))

    (method classify (self (param text STRING "One atom's bytes"))
      (doc "The class x-lang's grammar gives an atom: the reader's answer for its bytes, a construct a keyword. Memoised per distinct atom; forget! drops the memo."
        (returns SYMBOL "The class")
        (example "(List map (fn (_ s) (Syntax classify s)) (list \"def\" \"-\" \"#t\" \"%x\"))" "('keyword 'name 'constant 'private)"))
      (%sx-atom-class text))

    (method keywords (self)
      (doc "x-lang's constructs, as a Dict used as a set."
        (returns Dict "Construct name -> #t")
        (example "((Syntax keywords) get \"def\")" "#t"))
      (%sx-keywords))

    (method forget! (self)
      (doc "Drop the construct set, the memo of atom classes, the bundles' catalogue rows and the syntax file's rules, read again on next use: a lang that registers literal syntax changes what the reader answers, and an image runs where other bundles are installed and for another user."
        (returns NIL "Nothing")
        (example "(null? (Syntax forget!))" "#t"))
      (%set-first! %sx-rules ())
      (%set-first! %sx-kw ())
      (%set-first! %sx-memo ())
      (%set-first! %sx-bundle-rows ())
      ())))

; A run string holds no state an image cannot carry, but what the reader
; answers can change across a load, so the memo goes with it.  The theme in
; use goes too: the theme file an image is made under is not its user's.
(image-recache-hook!
  (fn (_) (do (Syntax forget!) (Theme forget!))))

(doc (provide x/tool/syntax Syntax Theme)
  (note "One vocabulary of classes, one span shape, three renderers: a grammar never writes markup, and a renderer never reads text.")
  (note "Theme says how a terminal draws each class; the user's theme file chooses one.")
  (note "x/repl/paint colours the REPL line and x/tool/highlight the documentation from (Syntax x).")
  (example "((Syntax x) spans \"(f 1)\")" "((0 1 'punct) (1 1 'name) (3 1 'number) (4 1 'punct))")
  "Syntax: lexical grammars and the renderers that draw their spans.")
