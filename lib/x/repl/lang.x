; repl/lang.x -- Lang: the languages a session can switch between.
;
; A session's prompt is a bundle of seams: the prompt string, the
; continuation prompt, the printer, the painter, the bracket marks, Tab's
; candidate source and what a finished line means.  repl/loop.x defines each
; as a global a lang sets, and that is enough for a lang that owns the
; session from boot to exit.  Switching languages mid-session needs the
; bundle as a value: what x-lang's prompt is, what Python's is, and one call
; that installs either.  A registered lang is that bundle, keyed by name.
;
; The platform's own is registered here as "x", from what boot knows -- the
; two prompts and the plain printer -- and each file that owns another part
; registers it as it loads: repl/ansi.x the coloured printer, repl/paint.x
; the painter and the marks, repl/line.x the completer and the line
; evaluator.  Registration merges, so "x" is complete once the editor has
; loaded and each part stays with the file that defines it.  The same calls
; run again from the image recache hooks, so a state image loaded into a
; different process registers that process's closures.
;
; A lang that does not say what a seam is inherits x's answer for it.  Nil
; is an answer -- no painter, Tab off -- so a lang that wants neither says
; so rather than leaving the key out.
;
; One seam serves a caller with no prompt at all: %repl-eval-input, which
; reads the reader's input to its end and answers the last value.  `run`
; and `run-file` push a source on the reader's input stack (x/reader/reader)
; and call a named lang's without installing the lang, so a caller holding
; sources in several languages runs each in turn in the one session.  The
; source is never gathered: the reader takes it a byte at a time, and the
; value comes back as it is, not as its text.  There the inheritance rule
; stops: x's evaluator reads x-lang, and a source in another language
; handed to it is a wrong answer rather than a default, so `run` refuses a
; lang that registered none.

(def-class Lang ()
  (doc "The languages a session can switch between, each a bundle of the REPL's seams keyed by name: the prompt, the continuation prompt, the printer, the painter, the bracket marks, Tab's candidate source, what a finished line means and what a whole source means. x-lang's own is \"x\"; a lang registers its own as it loads, `(lang NAME)` installs one, and `(Lang run NAME FD)` and `(Lang run-file NAME PATH)` run a source in one without installing it."
    (note "A bundle is an alist from seam name to value, over the closed vocabulary `keys` answers: %repl-prompt, %repl-prompt-more, %repl-print, %repl-paint, %repl-marks, %repl-complete, %repl-eval-line, %repl-eval-input, %lang-name and %lang-version. An unknown key is an error at registration.")
    (note "%repl-eval-input is a function of no arguments, called with a source already on the reader's input stack: it reads the input to its end a form or statement at a time, evaluates each in the session, sends what the source prints to the current output, raises rather than asking for more, and answers the last value, or nil when the input has none.")
    (note "Installing a lang sets every seam it names, and every seam it does not name to x's value for it. Nil is a value -- no painter, Tab off -- so a lang that wants neither says so.")
    (note "Registering a name again merges: keys given replace, keys omitted stay. This is how \"x\" is assembled by the files that own its parts, and re-assembled after a state image loads.")
    (example "(Lang current)" "\"x\"")
    (see register!) (see use!) (see run) (see run-file) (see get) (see names) (see current) (see keys))

  (static
    ; ((name . alist) ...), in registration order; "x" first.
    (%lang-table-cell (pair () ()))
    (%lang-current-cell (pair "x" ()))
    (%lang-vocabulary
      (list (lit %repl-prompt) (lit %repl-prompt-more) (lit %repl-print)
            (lit %repl-paint) (lit %repl-marks) (lit %repl-complete)
            (lit %repl-eval-line) (lit %repl-eval-input)
            (lit %lang-name) (lit %lang-version)))

    ; A registered lang's %repl-eval-input, or a raise: no lang has the
    ; name, or the lang registered none.
    (method %lang-evaluator (self name)
      (let ((name (Lang %lang-str name)))
        (let ((entry (Lang %lang-entry name)))
          (when (null? entry)
            (Err raise (lit lang) (%str-append "no such lang: " name) ()))
          (let ((f (Assoc get (lit %repl-eval-input) (rest entry))))
            (when (null? f)
              (Err raise (lit lang) (%str-append "lang has no input evaluator: " name) ()))
            f))))

    ; A name as a string, whichever spelling arrived: `(lang python)` hands
    ; the op a symbol, `(Lang use! "python")` a string.
    (method %lang-str (self v)
      (if (symbol? v) (Str8 str v) v))

    ; The table entry for a name, or nil.  Strings, not symbols, so the
    ; lookup is by content.
    (method %lang-entry (self name)
      (let ((go (fn (self rows)
                  (if (null? rows) ()
                    (if (str=? (first (first rows)) name) (first rows)
                      (self (rest rows)))))))
        (go (first (Lang %lang-table-cell)))))

    ; Every key of an alist is a symbol in the vocabulary, or this raises.
    (method %lang-check (self alist)
      (List for-each
        (fn (_ entry)
          (unless (pair? entry)
            (Err raise (lit lang) "Lang register!: a bundle is an alist of (seam . value)" entry))
          (unless (%memq? (first entry) (Lang %lang-vocabulary))
            (Err raise (lit lang) "Lang register!: not a REPL seam" (first entry))))
        alist))

    ; One seam, set by name.  The seams are globals of repl/loop.x, and a
    ; set! through eval! reaches them from here as it would from the prompt.
    (method %lang-set (self key val)
      (eval! (list (lit set!) key (list (lit lit) val))))

    (method register! (self (param name ANY "The lang's name, a string or a symbol")
                            (param alist LIST "((seam . value) ...) over `keys`"))
      (doc "Register a lang, or merge into one already registered under the name: keys given replace, keys omitted stay. Raises on a key outside the vocabulary."
        (returns LIST "The lang's alist after the merge")
        (sample "(Lang register! \"logo\" (list (pair '%repl-prompt \"? \") (pair '%repl-paint ())))" "the alist, and (lang logo) now installs it"))
      (Lang %lang-check alist)
      (let ((name (Lang %lang-str name)))
        (let ((entry (Lang %lang-entry name)))
          (let ((merged (if (null? entry) alist
                          (List fold (fn (_ acc e) (Assoc put (first e) (rest e) acc))
                                     (rest entry) alist))))
            (if (null? entry)
              (%set-first! (Lang %lang-table-cell)
                (%append (first (Lang %lang-table-cell)) (list (pair name merged))))
              (%set-rest! entry merged))
            merged))))

    (method use! (self (param name ANY "A registered name, a string or a symbol"))
      (doc "Install a registered lang: every seam it names is set to its value, and every seam it does not name to x's. Raises when no lang has the name."
        (returns NIL "Nothing; the next line the editor reads is in the lang installed")
        (sample "(Lang use! \"python\")" "the prompt, painter and line evaluator are Python's"))
      (let ((name (Lang %lang-str name)))
        (let ((entry (Lang %lang-entry name)))
          (when (null? entry)
            (Err raise (lit lang) (%str-append "no such lang: " name) ()))
          (let ((mode (rest entry)) (base (Lang get "x")))
            (List for-each
              (fn (_ key)
                (if (Assoc has? key mode)
                  (Lang %lang-set key (Assoc get key mode))
                  (when (Assoc has? key base)
                    (Lang %lang-set key (Assoc get key base)))))
              (Lang %lang-vocabulary))
            (%set-first! (Lang %lang-current-cell) name)
            ()))))

    ; x-lang's own answer to %repl-eval-input: every form the reader's
    ; input holds, evaluated as it is read.  An input that ends inside a
    ; form raises from the reader.
    (method %lang-x-eval-input (self)
      (import x/reader/reader)
      (Reader each (fn (_ form) (eval! form))))

    (method run (self (param name ANY "A registered name, a string or a symbol")
                      (param fd INTEGER "A descriptor open for reading, holding a source in that lang: a file, a pipe, a socket"))
      (doc "Run a source in a registered lang, in this session, without installing the lang: fd is pushed on the reader's input stack and the lang's %repl-eval-input reads it to its end. The reader takes the source a byte at a time, as each form needs it, so its length costs nothing. What the source prints goes to the current output. Raises when no lang has the name, when the lang registered no input evaluator, and whatever the source itself raises."
        (returns ANY "The last value, as it is, or nil when the source has none")
        (sample "(Lang run \"x\" fd)" "21, an integer, when fd holds the text (def n 20) (+ n 1)")
        (note "The current lang is left as it was: the prompt, the painter and the line evaluator are not touched.")
        (note "A lang inherits x's seams when it is installed, and not here: x's input evaluator reads x-lang, so a lang that registered none is refused.")
        (note "The descriptor is the caller's and is left open, read to its end. A raise is the exception: the guard that catches it restores the input stack and closes the descriptor.")
        (see run-file))
      (import x/reader/reader)
      (let ((f (Lang %lang-evaluator name)))
        (Reader with-fd fd (fn (_) (f)))))

    (method run-input (self (param name ANY "A registered name, a string or a symbol"))
      (doc "Run the source the reader is on in a registered lang: the lang's %repl-eval-input reads from where the reader is to the end of its input. Nothing is pushed, so the caller says where the source ends: a descriptor's end, or a closing fence put on with Reader with-fence."
        (returns ANY "The last value, as it is, or nil when the source has none")
        (sample "(Reader with-fence \"```\" (fn (_) (Lang run-input \"x\")))" "the value of the last form before the closing fence")
        (see run) (see run-file))
      ((Lang %lang-evaluator name)))

    (method run-file (self (param name ANY "A registered name, a string or a symbol")
                           (param path STRING "A file holding a source in that lang"))
      (doc "Run a file in a registered lang, as run does a descriptor: the file is opened, pushed on the reader's input stack, read to its end by the lang's %repl-eval-input, popped and closed. A form read from it knows its path and line. Raises as run does, and when path cannot be opened."
        (returns ANY "The last value, as it is, or nil when the file has none")
        (sample "(Lang run-file \"x\" \"defs.x\")" "the value of the last form of defs.x")
        (see run))
      (import x/reader/reader)
      (let ((f (Lang %lang-evaluator name)))
        (Reader with-file path (fn (_) (f)))))

    (method get (self (param name ANY "A name, a string or a symbol"))
      (doc "A registered lang's alist, or nil when none has the name."
        (returns LIST "((seam . value) ...)")
        (example "(Assoc has? '%repl-prompt (Lang get \"x\"))" "#t")
        (example "(null? (Lang get \"no-such-lang\"))" "#t"))
      (let ((entry (Lang %lang-entry (Lang %lang-str name))))
        (if (null? entry) () (rest entry))))

    (method names (self)
      (doc "Every registered name, in registration order; \"x\" is first."
        (returns LIST "Strings")
        (example "(first (Lang names))" "\"x\""))
      (List map (fn (_ row) (first row)) (first (Lang %lang-table-cell))))

    (method current (self)
      (doc "The name of the lang last installed; \"x\" until one is."
        (returns STRING "A registered name")
        (example "(Lang current)" "\"x\""))
      (first (Lang %lang-current-cell)))

    (method keys (self)
      (doc "The seams a lang may set: the closed vocabulary `register!` checks against."
        (returns LIST "Symbols")
        (example "(first (Lang keys))" "'%repl-prompt"))
      (Lang %lang-vocabulary))

    (method symbols-bare! (self)
      (doc "Write symbols bare from here on: a token list renders as ((word \"a\")), where x's own writer quotes each symbol so the echo pastes back. For a lang whose values are token lists and whose specs read them bare. A write handler is pushed onto the symbol type, so write-to-str follows; symbols-quoted! takes it off again."
        (returns NIL "Nothing")
        (example "(let ((s (do (Lang symbols-bare!) (Io write-to-str (list 'word \"a\"))))) (Lang symbols-quoted!) s)" "\"(word \\\"a\\\")\""))
      ((Type wrap (Type of (lit q))) push-write (fn (_ o) (display (symbol->str o))))
      ())

    (method symbols-quoted! (self)
      (doc "Undo symbols-bare!: the handler it pushed comes off the symbol type, and symbols write with the quote again."
        (returns NIL "Nothing")
        (example "(do (Lang symbols-bare!) (Lang symbols-quoted!) (Io write-to-str 'word))" "\"'word\""))
      (Type pop-write ((Type wrap (Type of (lit q))) raw))
      ())))

; What boot knows of x-lang's own prompt.  The rest of "x" arrives as the
; files that own it load; see the module note.
(let ((run-input (fn (_) (Lang %lang-x-eval-input))))
  (Lang register! "x"
    (list (pair (lit %repl-prompt) %repl-prompt)
          (pair (lit %repl-prompt-more) %repl-prompt-more)
          (pair (lit %repl-print) %repl-print)
          (pair (lit %repl-eval-input) run-input)))
  (set! %repl-eval-input run-input))

(doc (def lang
  (op names _
    (if (null? names)
      (do (display "current: " (Lang current) "  registered:")
          (List for-each (fn (_ n) (display " " n)) (Lang names))
          (newline))
      (Lang use! (first names)))))
  (param name SYMBOL "Optional: the lang to switch to, bare or as a string; omit to list")
  (sample "(lang python)" "the next line is read as Python")
  (sample "(lang \"x\")" "and this one, from Python's own spelling, comes back")
  (sample "(lang)" "current: x  registered: x python")
  (note "The switch takes effect on the next line the editor reads; the line it was typed on finishes in the lang it was typed in.")
  "Switch the session to a registered lang, or list them.")

(doc (provide x/repl/lang Lang lang)
  (note "x-lang's own prompt is registered as \"x\" by the files that own its parts, merging as each loads: this file the prompts, the plain printer and the input evaluator, repl/ansi.x the coloured printer, repl/paint.x the painter and marks, repl/line.x the completer and the line evaluator.")
  (note "A lang registers itself from its entry, then installs itself with use! if it owns the session, or leaves the platform's prompt in place if it was loaded beside another lang.")
  (example "(Lang current)" "\"x\"")
  "Lang: the languages a session can switch between, and `lang`, the switch.")
