; editor-grammars.x -- write the construct names into the editor grammars
;
;   sh x.sh --no-pin -q -f tools/dev/editor-grammars.x [-- [--check] [ROOT]]
;
; --check writes nothing and exits 1 if a grammar is stale.  ROOT is the
; checkout to work on, the current directory by default.  The grammars in
; editors/ are hand-written except for three alternations, which come from
; lib/x/constructs.x:
;
;   constructs     every construct name              keyword.control.x
;   binders        constructs of scope bind          entity.name.function.x
;   class-binders  constructs of scope class         entity.name.class.x
;
; The Sublime syntax holds each as a variable line, `  NAME: '(?:...)'`; the
; TextMate grammar has no variables, so each place it uses one opens with an
; inline comment, `(?#NAME)(?:...)`.  The Obsidian plugin holds each as a
; property, `"NAME": /^(?:...)$/`, and the Vim syntax as a match group,
; `syn match xConstruct /\v%(...)`, a binder's after a look back for its
; opening paren.  The tool replaces what stands between
; that opening and the next `)`, in every place, and refuses a grammar where
; a name has none.

(import x/sys/posix)
(import x/sys/file)
(import x/sys/stream)
(import x/codec/xon)
(import x/tool/contract)

(def-class EditorGrammars ()
  (static
    ; Regex metacharacters, the backslash first so later escapes stay single.
    (%specials (list "\\" "." "^" "$" "|" "?" "*" "+" "(" ")" "[" "]" "{" "}"))

    (method %fail (self msg)
      (Stream with-fd 2 (fn (_) (display "editor-grammars: " msg "\n")))
      (Sys exit 1))

    (method %path (self root rel) (Str8 append root (Str8 append "/" rel)))

    ; constructs.x is one list of (NAME (key . value) ...) entries; SCOPE nil
    ; is every entry.
    (method %names (self entries scope)
      (List map (fn (_ e) (Str8 str (first e)))
        (if (null? scope) entries
          (List filter (fn (_ e) (eq? (Assoc get 'scope (rest e)) scope)) entries))))

    (method %quote (self s)
      (List fold (fn (_ acc c) (Str8 replace c (Str8 append "\\" c) acc))
        s (EditorGrammars %specials)))

    (method %alternation (self entries scope)
      (Str8 join "|" (List map (fn (_ n) (EditorGrammars %quote n))
                       (EditorGrammars %names entries scope))))

    ; Replace the text after each OPEN, up to the next ")", with ALT.
    (method %splice (self text open alt where)
      (def pieces (Str8 split open text))
      (when (null? (rest pieces)) (EditorGrammars %fail (Str8 append where ": no " open)))
      (Str8 join open
        (pair (first pieces)
              (List map (fn (_ p)
                          (let ((close (Str8 index-of ")" p)))
                            (when (null? close)
                              (EditorGrammars %fail (Str8 append where ": unclosed " open)))
                            (Str8 append alt (Str8 sub close (- (Str8 length p) close) p))))
                        (rest pieces)))))

    ; Each name's opening in the Vim syntax.
    (%vim-openings '((constructs . "syn match xConstruct /\\v%(")
                     (binders . "syn match xBinder /\\v%(\\(\\s*)@<=%(")
                     (class-binders . "syn match xClassBinder /\\v%(\\(\\s*)@<=%(")))

    ; Each grammar: its path, how a name's opening is spelt, and how the
    ; alternation is escaped for the file's own string syntax.
    (method %grammars (self root)
      (list (list (EditorGrammars %path root "editors/sublime/x.sublime-syntax")
                  (fn (_ name) (Str8 append "  " (Str8 replace "-" "_" name) ": '(?:"))
                  (fn (_ s) (Str8 replace "'" "''" s)))
            (list (EditorGrammars %path root "editors/vscode/syntaxes/x.tmLanguage.json")
                  (fn (_ name) (Str8 append "(?#" name ")(?:"))
                  (fn (_ s) (Str8 replace "\"" "\\\"" (Str8 replace "\\" "\\\\" s))))
            (list (EditorGrammars %path root "editors/obsidian/main.js")
                  (fn (_ name) (Str8 append "\"" name "\": /^(?:"))
                  (fn (_ s) (Str8 replace "/" "\\/" s)))
            (list (EditorGrammars %path root "editors/vim/syntax/xlang.vim")
                  (fn (_ name) (Assoc get (Str8 ->sym name) (EditorGrammars %vim-openings)))
                  ; under \v these are operators too
                  (fn (_ s) (List fold (fn (_ acc c) (Str8 replace c (Str8 append "\\" c) acc))
                              s (list "/" "=" "<" ">" "@" "&" "~" "%"))))))

    ; #t when the grammar G differs from what the alternations make of it;
    ; written unless CHECK.
    (method %stale? (self g alternations check)
      (def path (first g))
      (def opening (first (rest g)))
      (def escape (first (rest (rest g))))
      (def old (File read-all path))
      (def new (List fold (fn (_ text a)
                            (EditorGrammars %splice text (opening (first a)) (escape (rest a)) path))
                 old alternations))
      (if (Str8 =? old new) #f
        (do (unless check (File write-all path new)) #t)))

    (method main! (self args)
      (def check (List includes? "--check" args))
      (def roots (List filter (fn (_ a) (not (Str8 =? a "--check"))) args))
      (def root (if (null? roots) "." (first roots)))
      (def entries (first (Xon parse (File read-all (EditorGrammars %path root "lib/x/constructs.x")))))
      (def alternations
        (list (pair "constructs" (EditorGrammars %alternation entries ()))
              (pair "binders" (EditorGrammars %alternation entries 'bind))
              (pair "class-binders" (EditorGrammars %alternation entries 'class))))
      (def stale (List filter (fn (_ g) (EditorGrammars %stale? g alternations check))
                   (EditorGrammars %grammars root)))
      (List for-each (fn (_ g) (display (if check "stale: " "wrote: ") (first g) "\n")) stale)
      (when (if check (not (null? stale)) #f) (Sys exit 1)))))

(EditorGrammars main! (Contract argv))
