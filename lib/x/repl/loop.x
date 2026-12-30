; repl.x -- Interactive read-eval-print loop
;
; Requires: operatives.x (if, do), string.x (newline, display)

; repl-read resets the source-line counter before reading, so error lines are
; relative to the current input rather than the whole boot+session stream.
; Fetch the string prims from the catalogue (ns `str` is de-registered, R5).
(import x/core/doors heap-collect io-write-to-str obj-same? str-append)
; Fetch the io plumbing prims from the catalogue (ns `io` partly de-registered, R5).
(def %error-line (prim-ref 'io 'error-line))
(def %error-file (prim-ref 'io 'error-file))

; The "Error [...]: " prefix for a caught error.  Prefer file:line when the
; raise site is known to be in a file (error-file is "" for stdin/REPL input);
; fall back to [line N] for a multi-line REPL entry (N > 1, worth locating);
; otherwise a bare "Error: " for a one-liner where the line adds nothing.
; The prims are cheap, idempotent base-cell reads, so they are called inline
; rather than def'd into fn-local names (which bind dynamically here).
(def %error-loc-prefix
  (fn (_)
    (if (not (str=? (%error-file) ""))
      (str-append "Error ["
        (str-append (%error-file) (str-append ":"
          (str-append (%number->str (%error-line)) "]: "))))
      (if (> (%error-line) 1)
        (str-append "Error [line "
          (str-append (%number->str (%error-line)) "]: "))
        "Error: "))))


; ns `io` is de-registered (R5): fetch the REPL reader from the catalogue.
(def %repl-read (prim-ref 'io 'repl-read))
; The turn sweep: collect at the TOP of every repl iteration, before
; the prompt/read -- the seat is quiet (the previous turn's eval
; finished and its print completed; no reader is mid-flight), so
; everything unreachable there is turn garbage.  The first iteration's
; sweep doubles as the boot sweep (~4.2M dead objects, ~98% of the
; boot heap); later sweeps keep a session's heap at its live set, so
; long-running interaction never grows past one turn's allocations.
; Ctrl-c cancel plumbing (see the read in `repl` below): identity test
; for the clean-EOF sentinel (%token-eof, bound by the C io register;
; same? is pointer identity -- eq? compares value words and could
; conflate a satom with an integer), and the buffer flush.
(def %repl-buf-reset (prim-ref 'buf 'reset))
; Private cancel marker: a fresh pair, identity-compared, so it can
; never collide with anything a read returns.
(def %repl-cancel (pair () ()))
; How a line is coloured: the third of the REPL's customisation points,
; beside %repl-prompt and %repl-print.  A function from the line's text to the
; text to display for it, normally the same bytes with SGR codes inserted.
;
; It is a hook because colouring is the part of a session that depends on the
; language.  Reading a key, moving a cursor and remembering a line are the same
; job whatever is being typed, and repl/line.x does them for every lang that
; has not replaced this loop.  Where the tokens begin and end is not: that is
; x-lang's grammar in x/repl/paint, Logo's in a lang that registers Logo token
; types, and Python's in a lang that parses Python itself and never touches the
; base tokenizer.  One painter cannot serve those, so the painter is a name a
; lang can set, as it sets its own printer.
;
; Nil means no painter installed, not no colour.  It starts nil because the
; boot has no painter in it; x/repl/paint installs the platform's when the line
; editor loads it, and an editable line with no painter is a complete answer in
; the meantime.
;
; A lang sets this to its own painter and the platform will not take it back:
; the install happens over nil, or over the painter x/repl/paint itself last
; put here, and over nothing else.  That holds whether the lang sets it before
; the editor loads or after, and across a state image reload.
;
; Colour is turned off by a different switch.  --no-color, NO_COLOR and
; TERM=dumb answer that question, and the platform painter honours all three by
; returning its argument untouched.  Setting this to nil to mean off does not
; work: the next install reads nil as nobody having set one.
;
; The editor passes two more arguments: the marks %repl-marks answered for this
; redraw, translated into the window being painted, and the text that comes
; before the window in the same entry -- the earlier lines of a multi-line
; entry, each followed by a newline, and the part of the line scrolled out of
; view.  A painter uses the last to know whether the window begins inside a
; string or a comment.  A painter written for fewer arguments ignores the rest.
(def %repl-paint ())

; Which characters to mark on a redraw: a function from (text point) to a list
; of (offset depth focused) marks, one per bracket, or nil to mark nothing.
; text is the entry so far -- the earlier lines of a multi-line entry and the
; line being edited, joined by newlines -- and point is the cursor's offset in
; it.  A bracket's depth is its nesting level from 0, shared by both halves of
; a pair, and -1 for a close with nothing to close; focused is true on the pair
; the cursor is beside.  x/repl/paint installs the platform's when the line
; editor loads it, under the same rule as %repl-paint.  A lang whose brackets
; are not x-lang's sets its own, or leaves it nil.
(def %repl-marks ())

; Tab's candidate source: a function from the editor's buffer to
; (typed . names), the text being completed and every name it could become,
; or nil for a Tab that does nothing.  x/repl/line installs the platform's,
; which prefix-searches the doc registry, under the rule %repl-paint states;
; a lang whose names are not in that registry sets its own.
(def %repl-complete ())

; What a finished line means: a function from the line's text to nothing,
; which reads it, evaluates what it holds and prints the results, asking for
; further lines itself when the entry is not complete.  The editor calls it
; once per turn and nothing else does, so it is nil until the editor loads.
; x/repl/line installs the platform's, which hands the text to the x reader
; and reads on under %repl-prompt-more while the reader says the form is
; unfinished; a lang whose syntax is not x-lang's sets its own, and with it
; the editor reads that lang.  The install rule is %repl-paint's.
(def %repl-eval-line ())

; What the reader's input means, read to its end: a function of no arguments
; that answers the last value, or nil when the input has none.  The source
; is already on the reader's input stack when it is called; it asks the
; reader for one form or statement at a time, evaluates each in the session
; and never asks for more: an input that ends inside a form is an error,
; raised like any other.  What the source prints goes to the current output.
; Nothing here calls it; a caller that holds a source rather than a prompt
; does -- a notebook cell, a script fragment -- through (Lang run NAME FD)
; and (Lang run-file NAME PATH), which push the source.  x/repl/lang
; registers the platform's.
(def %repl-eval-input ())

(def %repl-prompt "> ")
; The continuation prompt: the second and later lines of one entry, a form
; the reader could not finish or a block a lang is still collecting.  Beside
; %repl-prompt because a lang sets the two together.
(def %repl-prompt-more "..   ")
(def %repl-print
  (fn (_ result)
    (unless (null? result) (write result))
    (newline)))
; The audited gap: ctrl-d was the ONLY exit, documented nowhere -- a
; stranger who does not know the EOF convention was trapped in the
; session.  A callable spelling is discoverable from the banner and help.
(doc (def quit
  (fn (_ . args)
    (Sys exit (if (eq? args ()) 0 (first args)))))
  (param status INTEGER "Optional exit status; default 0")
  (sample "(quit)" "end the session with status 0")
  (note "Never returns: exits the process, same as ctrl-d at the prompt.")
  "End the session.")
(doc (def repl
  (op ()
    ()
    ; On first call, reclaim terminal stdin from fd 3 (saved by x.sh
    ; before the pipe, so stdin survives ctrl-c)
    (when (Sys isatty 3)
      (do (Sys dup2 3 0) (Sys close 3)))
    ; Turn sweep (see the module-top note).
    (heap-collect)
    (%set-cell-int! %sigint-flag 0)
    (display %repl-prompt)
    ; The SIGINT handler stays installed across the read (boot installed
    ; it; no SA_RESTART, so ctrl-c pops a blocking read as EOF with
    ; %sigint-flag set).  repl-read has THREE outcomes: a value (nil
    ; included -- `()` reads as nil and simply evaluates); the clean-EOF
    ; sentinel %token-eof (real EOF, and ctrl-c at the EMPTY prompt,
    ; which arrives as EINTR -> latch -> clean EOF) -> exit; and a raised
    ; "Unterminated input" (the reader hit end of input MID-FORM).  The
    ; guard below classifies the raise: ctrl-c -> cancel the pending
    ; form and reprompt; ctrl-d / truncated pipe -> report and exit 1.
    ; The interrupted read also trips the #90 EOF latch (buffer.c
    ; poisons the CURRENT filein cell to -1); snapshot the fd per read
    ; so the cancel branch can un-poison it.  Resolved per read: filein
    ; is a chain with a cell per include.
    (def %repl-filein-cell (%reflect-base-cell 'filein))
    (def %repl-filein-fd (%cell-int (first %repl-filein-cell)))
    (def %r
      (guard (err
          ; ctrl-c is visible on TWO channels: the raw flag (the read
          ; was interrupted), or a STOP error (the eval poll saw the
          ; flag while an x-level reader handler was mid-eval -- the
          ; poll CLEARS the flag before raising).
          (if (if (= 1 (%cell-int %sigint-flag)) #t
                (Err stop? err))
            (do
              (%set-cell-int! %sigint-flag 0)
              (%set-cell-int! (first %repl-filein-cell) %repl-filein-fd)
              ; Drop bytes the tokenizer had not consumed -- stale
              ; input must not leak into the next read.  Resolved
              ; inside the body: at load time the buffer-stack head is
              ; this file's include buffer, not the session's.
              (%repl-buf-reset (%reflect-base-cell 'buffer))
              (newline)
              %repl-cancel)
            ; Not ctrl-c: ctrl-d mid-form or a truncated pipe.  The
            ; input ended inside a form -- report and end, loudly.
            ; Bare "Error: " prefix: the loc snapshot cells hold stale
            ; boot metadata for an error raised from the C reader (no
            ; form was being evaluated), so a file:line here would lie.
            (do
              (%stderr #"Error: {(if (str? err) err (Str8 str err))}\n")
              (Sys exit 1))))
        (%repl-read)))
    (if (obj-same? %r %token-eof)
      (do (newline) (Sys exit 0))
      (if (obj-same? %r %repl-cancel)
        (repl)
      (%seq
        (guard (err
            (%set-cell-int! %sigint-flag 0)
            (if (Err stop? err)
              (display "\n")
              ; repl-read numbers lines relative to this input (line 1 = first
              ; line), so only show [line N] for N > 1 -- i.e. a multi-line
              ; entry where the line helps locate the error.  A one-liner just
              ; says "Error: ...".
              (%seq
                (%stderr
                  (str-append
                    (%error-loc-prefix)
                    ; A bare-string error reads naturally raw; EVERYTHING
                    ; else renders through the universal writer.  The old
                    ; (symbol->str err) coercion read an Err instance's
                    ; memory as a symbol name -- jon's REPL printed garbage
                    ; bytes (or strings from other subsystems) for every
                    ; structured error (#46).
                    (if (str? err) err (Str8 str err))))
                (%stderr "\n"))))
          (%repl-print (eval! %r)))
        (repl))))))
  (note "Customizable via %repl-prompt (default \"> \"), %repl-prompt-more, %repl-print, %repl-paint (nil, or a line-text -> display-text function used by the line editor), %repl-marks (nil, or a (text point) -> marks function naming the parens to highlight), %repl-complete (Tab's candidate source) and %repl-eval-line (what the editor does with a finished line). x/repl/lang bundles the seven, with %repl-eval-input (what the reader's input means read to its end, for a caller that holds a source rather than a prompt), as a named lang, and (lang NAME) installs one.")
  (note "Uses dynamic scoping so def persists across iterations.")
  (note "Uses eval! (no env save/restore) so definitions persist.")
  (sample "(repl)" "the > prompt: each form typed is evaluated and its value printed, until ctrl-d or (quit)")
  "Start the read-eval-print loop.")

; The platform's own repl, remembered by identity.  `repl` is the seam a lang
; replaces to read its own syntax, as x-python and x-ash do, and x/repl/line
; replaces it too when there is a terminal.  Two things installing over one
; global need a way to tell whose it currently is, or the last to load wins: a
; bundle's entry runs before the launcher that imports the line editor, so the
; editor must install only over a repl nobody else has moved.  Same rule as
; repl/ansi.x's %saved-repl-print.
(def %repl-platform-repl repl)

(doc (provide x/repl/loop repl quit)
  (sample "(repl)" "a session at the > prompt; (quit) ends it")
  "Start the read-eval-print loop.")
