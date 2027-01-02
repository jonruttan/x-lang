; ansi.x -- Ansi: terminal color support, homed on the Ansi class.
; lint-known: Syntax ansi x
; (Syntax and its ansi and x, from x/tool/syntax, imported at CALL time in
;  Ansi highlight -- this file is boot-included)
;
; Detects terminal capabilities; the color codes live as Ansi static FIELDS
; (computed once at class definition -- empty strings when color is off, so
; every use is a zero-cost no-op). When stdout is not a terminal, or NO_COLOR
; is set, or TERM is "dumb", or --no-color was passed, color is off.
;
; A printed result is coloured by the theme in use (Theme, x/tool/syntax): a
; number, string, character, symbol, #t or #f in its class's colour.  A theme
; has no class for a function or nil, so those are always cyan and dim.
;
; Load-time wiring (by design, the module's integration job): fills doc.x's
; %c-* color stubs and installs the syntax-highlighted REPL printer.
;
; Requires: posix.x (Sys isatty/getenv), type.x (type-push-write)

(module x/repl/ansi)

(import x/sys/posix)

; Fetch the string prims from the catalogue (ns `str` is de-registered, R5).
(import x/core/doors str-append type-push-write image-recache-hook!)

; Fetch the type-system helpers from the catalogue (registered by sys/type.x).

(import x/type/struct)
(import x/type/class)

; --- Terminal detection ---

(def %no-color-env (Sys getenv "NO_COLOR"))
(def %term-env (Sys getenv "TERM"))
(def %no-color-arg
  (%fold
    (fn (_ acc a) (or acc (str=? a "--no-color")))
    ()
    (Sys %launch-options)))

(def %ansi?
  (and (Sys isatty 1)
       (null? %no-color-env)
       (not (and (not (null? %term-env)) (str=? %term-env "dumb")))
       (not %no-color-arg)))

; --- Escape sequence builder ---

(def %esc "\x1b")
(def %sgr (fn (_ code) (if %ansi? (str-append %esc (str-append "[" (str-append code "m"))) "")))

; --- The Ansi class: color fields + operations ---
; Fields evaluate once, here, at class definition. Methods referencing the
; %-helpers below resolve them at call time (deferred, the List precedent).

(def-class Ansi ()
  (static
    (reset   (%sgr "0")  "Reset all attributes")
    (bold    (%sgr "1")  "Bold")
    (dim     (%sgr "2")  "Dim")
    (inverse (%sgr "7")  "Inverse video: foreground and background swapped")
    (red     (%sgr "31") "Red foreground")
    (green   (%sgr "32") "Green foreground")
    (yellow  (%sgr "33") "Yellow foreground")
    (blue    (%sgr "34") "Blue foreground")
    (magenta (%sgr "35") "Magenta foreground")
    (cyan    (%sgr "36") "Cyan foreground")
    (bold-cyan   (str-append (%sgr "1") (%sgr "36")) "Bold cyan foreground")
    (bold-green  (str-append (%sgr "1") (%sgr "32")) "Bold green foreground")
    (bold-yellow (str-append (%sgr "1") (%sgr "33")) "Bold yellow foreground")
    (bold-red    (str-append (%sgr "1") (%sgr "31")) "Bold red foreground")
    (bold-blue   (str-append (%sgr "1") (%sgr "34")) "Bold blue foreground")
    (repl-own    ()  "The REPL printer this class installed, or nil -- how install/1 tells its own from a lang's")
    (method enabled? (self)
      (doc "Check whether ANSI color support is active."
        (returns BOOL "True if ANSI color output is enabled")
        (example "(boolean? (Ansi enabled?))" "#t")
        (sample "(Ansi enabled?)" "#t at a terminal; #f under NO_COLOR, TERM=dumb, --no-color or a pipe"))
      %ansi?)
    (method exact? (self)
      (doc "Whether the terminal shows exact, 24-bit colours: $COLORTERM is truecolor or 24bit. Asked of the environment each time."
        (returns BOOL "#t or #f")
        (example "(boolean? (Ansi exact?))" "#t")
        (sample "(Ansi exact?)" "#t under COLORTERM=truecolor"))
      (let ((c (Sys getenv "COLORTERM")))
        (if (null? c) #f (or (str=? c "truecolor") (str=? c "24bit")))))
    (method wrap (self (param style STRING "ANSI escape sequence") (param text STRING "Text to wrap"))
      (doc "Wrap text in an ANSI style code with automatic reset."
        (returns STRING "Text wrapped in ANSI codes, or plain text if colors disabled")
        (example "(Str8 sub 0 3 (Ansi wrap \"<\" \"hi\"))" "\"<hi\"")
        (sample "(Ansi wrap (Ansi bold) \"hi\")" "hi in bold, the reset after it; plain hi when colour is off"))
      (str-append style (str-append text (Ansi reset))))
    (method highlight (self (param code STRING "Source code string to highlight"))
      (doc "Display a code string coloured by the spans of (Syntax x), byte for byte as written."
        (returns ANY "Displays highlighted code to stdout")
        (note "x/tool/syntax is imported on the first coloured call: this file is boot-included and cannot import it at load.")
        (example "(Ansi highlight \"(def x 42)\")" "(def x 42)"))
      (if (not %ansi?)
        (display code)
        (do (import x/tool/syntax)
            (display (Syntax ansi code ((Syntax x) spans code) 0 (Str8 length code))))))
    (method enable-repl (self)
      (doc "Print REPL results in the colours of the theme in use."
        (sample "(Ansi enable-repl)" "results print in colour from the next line on; nothing changes when colour is off"))
      (unless (not %ansi?)
        (set! %repl-print
          (fn (_ result)
            (unless (null? result) (%ansi-theme!) (%ansi-write result))
            (newline)))
        ; Remembered, so `install` can tell a printer THIS class put there
        ; from one a lang installed for itself -- and registered as x's, so a
        ; session that switched to another lang and back prints in colour.
        (Ansi repl-own %repl-print)
        (Lang register! "x" (list (pair (lit %repl-print) %repl-print)))))
    (method disable-repl (self)
      (doc "Restore plain REPL output."
        (sample "(Ansi disable-repl)" "results print plain from the next line on"))
      (set! %repl-print %saved-repl-print)
      (Ansi repl-own ())
      (Lang register! "x" (list (pair (lit %repl-print) %saved-repl-print))))
    (method install (self)
      (doc "Detect the terminal and (re)install every colour this file owns -- the class statics, the printer's %c-* globals, doc.x's stubs and the REPL printer. Called when this file loads and again by the image recache hook, since whether there is a terminal is a fact of the PROCESS and the colours are strings a state image would otherwise carry from the writer's pipe."
        (returns NIL "Nothing; the colours are installed as a side effect")
        (sample "(Ansi install)" "the colours detected again, as when a state image loads at a terminal"))
      (do
        (set! %no-color-env (Sys getenv "NO_COLOR"))
        (set! %term-env (Sys getenv "TERM"))
        (set! %no-color-arg
          (%fold (fn (_ acc a) (or acc (str=? a "--no-color"))) () (Sys %launch-options)))
        (set! %ansi?
          (and (Sys isatty 1)
               (null? %no-color-env)
               (not (and (not (null? %term-env)) (str=? %term-env "dumb")))
               (not %no-color-arg)))
        ; The class statics, through the class's own setter.  %sgr answers ""
        ; for every code when colour is off, so one pass covers both ways.
        (Ansi reset       (%sgr "0"))
        (Ansi bold        (%sgr "1"))
        (Ansi dim         (%sgr "2"))
        (Ansi red         (%sgr "31"))
        (Ansi green       (%sgr "32"))
        (Ansi yellow      (%sgr "33"))
        (Ansi blue        (%sgr "34"))
        (Ansi magenta     (%sgr "35"))
        (Ansi cyan        (%sgr "36"))
        (Ansi bold-cyan   (str-append (%sgr "1") (%sgr "36")))
        (Ansi bold-green  (str-append (%sgr "1") (%sgr "32")))
        (Ansi bold-yellow (str-append (%sgr "1") (%sgr "33")))
        (Ansi bold-red    (str-append (%sgr "1") (%sgr "31")))
        (Ansi bold-blue   (str-append (%sgr "1") (%sgr "34")))
        ; The printer's colours that are not the theme's.
        (set! %c-nil-val  (Ansi dim))
        (set! %c-function (Ansi cyan))
        (set! %c-rst      (Ansi reset))
        ; doc.x's stubs (it defines them as "" and this file owns their value).
        (set! %c-reset   (Ansi reset))
        (set! %c-bold    (Ansi bold))
        (set! %c-dim     (Ansi dim))
        (set! %c-name    (Ansi bold-cyan))
        (set! %c-type    (Ansi green))
        (set! %c-param   (Ansi yellow))
        (set! %c-example (Ansi cyan))
        (set! %c-error   (Ansi bold-red))
        (set! %c-module  (Ansi bold))
        ; Both directions, so a re-run with no terminal puts the plain ones
        ; back rather than leaving a half-coloured session behind.
        (set! %highlight-code (if %ansi? (method-ref Ansi highlight) display))
        ;  AND THE REPL PRINTER IS ONLY EVER OURS TO MOVE.  A lang replaces
        ; %repl-print for itself -- every bundle's spec harness does -- and
        ; this runs again after a state image loads, which is AFTER that
        ; replacement is already in the imaged heap.  Enabling over it, or
        ; "restoring" the plain one under it, silently took the lang's
        ; printer away: x-krn's suite from an image printed ('b 'c) for
        ; (b c) and failed four specs, and the bundles whose values print
        ; the same either way passed while quietly using the wrong printer.
        ; So touch it only when it is the platform's own, or the one this
        ; class last installed.
        ((fn (_ ours)
           (if %ansi?
             (if ours (Ansi enable-repl) ())
             (if (same? %repl-print (Ansi repl-own)) (Ansi disable-repl) ())))
         (if (same? %repl-print %saved-repl-print) #t
           (same? %repl-print (Ansi repl-own))))
        ()))
))

; --- The printer's colours ---
; The theme's are set before each result is printed, so a theme chosen during
; a session colours the next one.

(def %c-number   "")
(def %c-string   "")
(def %c-symbol   "")
(def %c-char     "")
(def %c-bool     "")
(def %c-nil-val  (Ansi dim))
(def %c-function (Ansi cyan))
(def %c-rst      (Ansi reset))

; Take the theme's colours.  x/tool/syntax is imported here because this file
; is boot-included and cannot import it at load.
(def %ansi-theme!
  (fn (_)
    (import x/tool/syntax)
    (set! %c-number (Syntax code 'number))
    (set! %c-string (Syntax code 'string))
    (set! %c-symbol (Syntax code 'name))
    (set! %c-char   (Syntax code 'char))
    (set! %c-bool   (Syntax code 'constant))))

; --- Syntax-highlighted recursive writer ---
;
; Walks the value structure, emitting ANSI codes per type.
; Uses (write obj) for atomic values (delegates to C handlers),
; and (display ...) for color codes (bypasses type dispatch).

; Forward declaration for mutual recursion
(def %ansi-write ())

(def %ansi-write-list
  (fn (self obj)
    (if (null? (first obj))
      (do (display %c-nil-val "()" %c-rst))
      (%ansi-write (first obj)))
    (unless (null? (rest obj))
      (if (not (pair? (rest obj)))
        ; Dotted pair
        (do (display " . ") (%ansi-write (rest obj)))
        ; Continue list
        (do (display " ") (self (rest obj)))))))

(set! %ansi-write
  (fn (self obj)
    (match
      ((null? obj) (display %c-nil-val "()" %c-rst))
      ((eq? obj #t) (display %c-bool "#t" %c-rst))
      ((eq? obj #f) (display %c-bool "#f" %c-rst))
      ((pair? obj) (do (display "(") (%ansi-write-list obj) (display ")")))
      ((number? obj) (do (display %c-number) (write obj) (display %c-rst)))
      ((str? obj) (do (display %c-string) (write obj) (display %c-rst)))
      ((symbol? obj) (do (display %c-symbol) (write obj) (display %c-rst)))
      ((char? obj) (do (display %c-char) (write obj) (display %c-rst)))
      ((procedure? obj) (do (display %c-function) (write obj) (display %c-rst)))
      ; regex, custom types and the rest: written without colour
      (#t (write obj)))))

; --- REPL integration ---

(def %saved-repl-print %repl-print)

; --- Detection and installation, in ONE place ---------------------------
; WHETHER THERE IS A TERMINAL IS A FACT OF THE PROCESS, not of the heap, and
; every colour above is a STRING baked when this file loaded: the class
; statics at class definition, the %c-* globals here.  A state image carries
; those strings.  The writer's child has a pipe for stdout, so it decides
; `no colour` and bakes fourteen empty statics, and without this every boot
; from an image had colour off for good -- (help) came out plain in a
; terminal that could show it.  So detection and installation are one
; function: the load calls it, and an image's recache hook calls it again in
; the process that has the terminal, after the loader has put back the real
; `args` (which --no-color is read from).
(Ansi install)
(image-recache-hook! (fn (_) (Ansi install)))

(doc (provide x/repl/ansi Ansi)
  (note "REPL results are drawn in the theme in use (Theme, x/tool/syntax); functions are cyan and nil is dim in every theme.")
  (note "Colors are Ansi static fields ((Ansi red), (Ansi bold-cyan), ...); empty strings when color is off.")
  (note "Respects NO_COLOR and TERM=dumb; pass --no-color to disable.")
  (example "(Str8 sub 0 3 (Ansi wrap \"<\" \"hi\"))" "\"<hi\"")
  "ANSI terminal color support, homed on the Ansi class.")
