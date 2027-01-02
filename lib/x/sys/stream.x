; stream.x -- Stream: the base's output and error streams (pure X).
; One of the four I/O profiles -- Io holds the verbs, Stream redirects
; output, File is the filesystem, Buf is the reader's side; the full
; statement lives in x/type/io.x's header (#365).
;
; THE OUTPUT AND THE ERROR STREAM ARE STACKS, as the input is.  Among the
; base's io `files` fields (filein fileout fileerr write-buf buffer, whose
; rows the layout contract names) each of the three is a list of descriptors,
; and the engine reads or writes the one on top: display and write go to the
; top of fileout, and the engine's error report to the top of fileerr.  The
; base is a pair tree, so a stream is put in place by pushing its descriptor
; and taken off by popping it -- no C primitive.  A thunk that pushes another
; is back on the one beneath when it ends.
;
; A pushed descriptor is a FRESH integer, as the loader's pushed input is
; (x/boot/module): a frame on the stack is no other value's.
;
; File-backed streams go through File (x/sys/file), which this module imports,
; so they work in every dialect.
(module x/sys/stream)

(import x/sys/file)
(import x/type/class)
(import x/core/doors int+)

; --- the stacks -----------------------------------------------------------
; The `files` row, then the node whose first slot holds each stack: a stack
; is pushed by replacing that slot, as the engine replaces the field.
(def %files (fn (_) (%reflect-base-cell (lit files))))
(def %out-holder (fn (_) (rest (%files))))
(def %err-holder (fn (_) (rest (rest (%files)))))

; The descriptor on top of a stack, as an integer of its own.  The frame
; itself is the engine's: the one a base starts with is not a value a caller
; can compute with or hand to File write, so its word is read out.
(def %top-fd (fn (_ holder) (%cell-int (first (first holder)))))

; Run THUNK with FD pushed on the stack HOLDER holds, and the stack put back
; as it was afterward -- even if THUNK errors (guard restores, then re-raises
; via (error e)), and whatever THUNK left pushed.
(def %with-pushed
  (fn (_ holder fd thunk)
    (let ((was (first holder)))
      (%set-first! holder (pair (int+ fd 0) was))
      (guard (e (%set-first! holder was) (error e))
        (let ((result (thunk)))
          (%set-first! holder was)
          result)))))

(def %output-fd (fn (_) (%top-fd (%out-holder))))
(def %with-fd (fn (_ fd thunk) (%with-pushed (%out-holder) fd thunk)))

(def-class Stream ()
  (doc "A first-class output stream over a file descriptor: write to it, or
        push it onto the base's output or error stream for the length of a
        thunk.

        The output and the error stream are stacks, as the input is: display
        and write go to the descriptor on top of the output stack, the engine's
        error report to the one on top of the error stack, and a thunk that
        pushes another is back on the one beneath when it ends."
    (note "Pure X: the stacks are the base's fileout and fileerr fields (among
           the io `files` fields, whose rows the layout contract names); a
           Stream pushes its descriptor and pops it.")
    (note "What a program prints is captured by pushing a descriptor for the
           length of its run: a file's, or a pipe's. None of the output is held
           in memory.")
    (note "`(Stream to-fd fd)` wraps an existing fd (not owned).
           `(Stream to-file path)` opens path for writing and OWNS it --
           `(close)` closes it. `(Stream stdout)`/`(Stream stderr)` are
           conveniences.")
    (note "File-backed streams (`to-file`, `write`, `with-file`) go through
           File, which this module imports; they work in every dialect.")
    (sample "(Stream with-file \"grid.svg\" (fn (_) (grid ->svg)))" "saves whatever (grid ->svg) displays into grid.svg")
    (sample "(let ((s (Stream to-file \"out.txt\"))) (s with (fn (_) (display \"hi\"))) (s close))" "writes \"hi\" to out.txt, then closes it"))

  fd        ; the target file descriptor (set by every constructor)
  owned?    ; #t if this stream opened the fd, so (close) should close it

  (static
    ; --- constructors ---
    (method to-fd (self (param fd INTEGER "An already-open file descriptor"))
      (doc "Wrap an already-open fd in a stream. Not owned -- (close) is a no-op."
        (returns Stream "A stream writing to FD")
        (sample "(Stream to-fd 2)" "a stream onto stderr"))
      (new-from self (list 'fd fd 'owned? ())))

    (method to-file (self (param path STRING "File path to open for writing"))
      (doc "Open PATH for writing (`wronly|creat|trunc`) and wrap its fd in an
            OWNED stream -- `(close)` closes the file."
        (returns Stream "An owned stream writing to PATH")
        (note "A newly created file gets mode 0644 (`File open`'s default
               perm); open via File directly if you need other permission bits.")
        (sample "(Stream to-file \"grid.svg\")" "an owned stream that truncates/creates grid.svg"))
      (new-from self
        (list 'fd (File open path (list 'wronly 'creat 'trunc))
              'owned? #t)))

    (method stdout (self)
      (doc "A stream onto stdout (fd 1)." (returns Stream "stdout stream")
        (example "((Stream stdout) fd)" "1"))
      (Stream to-fd 1))
    (method stderr (self)
      (doc "A stream onto stderr (fd 2)." (returns Stream "stderr stream")
        (example "((Stream stderr) fd)" "2"))
      (Stream to-fd 2))

    ; --- introspection ---
    (method output-fd (self)
      (doc "The file descriptor on top of the output stack: the one
            display/write emit to. A program that writes its output itself
            writes to this one, so that a stream pushed around it takes what it
            prints."
        (returns INTEGER "the current output fd")
        (sample "(Stream output-fd)" "1 (stdout), normally"))
      (%output-fd))
    (method error-fd (self)
      (doc "The file descriptor on top of the error stack: the one the engine's
            error report goes to. A program that writes its diagnostics itself
            writes to this one."
        (returns INTEGER "the current error fd")
        (sample "(Stream error-fd)" "2 (stderr), normally")
        (see with-error-fd))
      (%top-fd (%err-holder)))

    ; --- thunk redirect helpers ---
    (method with-fd (self (param fd INTEGER "Target file descriptor")
                                    (param thunk CALLABLE "Zero-arg thunk to run"))
      (doc "Push FD onto the output stack, run THUNK, and pop it: display/write
            go to FD for the length of THUNK, and the stack is as it was
            afterward (even if THUNK errors)."
        (returns ANY "THUNK's result")
        (sample "(Stream with-fd 2 (fn (_) (display \"to stderr\")))" "displays to stderr, returns nil"))
      (%with-fd fd thunk))

    (method with-file (self (param path STRING "File path to write")
                                      (param thunk CALLABLE "Zero-arg thunk to run"))
      (doc "Open PATH for writing, run THUNK with all output going to it, then
            restore the previous output and close PATH (even if THUNK errors).
            The one-call way to save streamed output to a file."
        (returns ANY "THUNK's result")
        (sample "(Stream with-file \"grid.svg\" (fn (_) (grid ->svg)))" "saves (grid ->svg)'s output to grid.svg"))
      (let ((s (Stream to-file path)))
        (guard (e (s close) (error e))
          (let ((result (s with thunk)))
            (s close)
            result))))

    (method with-error-fd (self (param fd INTEGER "Target file descriptor")
                                (param thunk CALLABLE "Zero-arg thunk to run"))
      (doc "Push FD onto the error stack, run THUNK, and pop it: the engine's
            error report, and what a program writes to `(Stream error-fd)`, go
            to FD for the length of THUNK, and the stack is as it was afterward
            (even if THUNK errors)."
        (returns ANY "THUNK's result")
        (sample "(Stream with-error-fd fd (fn (_) (run-block)))" "run-block's diagnostics on fd")
        (see error-fd) (see with-fd))
      (%with-pushed (%err-holder) fd thunk))

    (method with-error-file (self (param path STRING "File path to write")
                                  (param thunk CALLABLE "Zero-arg thunk to run"))
      (doc "Open PATH for writing, run THUNK with PATH's descriptor pushed on
            the error stack, then pop it and close PATH (even if THUNK errors)."
        (returns ANY "THUNK's result")
        (sample "(Stream with-error-file \"errors.txt\" (fn (_) (run-block)))" "run-block's diagnostics in errors.txt")
        (see with-error-fd) (see with-file))
      (let ((s (Stream to-file path)))
        (guard (e (s close) (error e))
          (let ((result (s with-error thunk)))
            (s close)
            result)))))

  ; --- instance methods ---
  (method fd (self)
    (doc "The file descriptor this stream writes to." (returns INTEGER "the fd")
      (example "((Stream to-fd 5) fd)" "5"))
    (field 'fd))

  (method with (self (param thunk CALLABLE "Zero-arg thunk to run"))
    (doc "Push this stream onto the output stack, run THUNK, and pop it (even
          if THUNK errors)."
      (returns ANY "THUNK's result")
      (sample "(s with (fn (_) (display x)))" "displays x to the stream s"))
    (%with-fd (field 'fd) thunk))

  (method with-error (self (param thunk CALLABLE "Zero-arg thunk to run"))
    (doc "Push this stream onto the error stack, run THUNK, and pop it (even if
          THUNK errors)."
      (returns ANY "THUNK's result")
      (sample "(s with-error (fn (_) (run-block)))" "run-block's diagnostics on the stream s"))
    (%with-pushed (%err-holder) (field 'fd) thunk))

  (method write (self (param data STRING "Bytes to write")
                      (param size INTEGER "Number of bytes"))
    (doc "Write SIZE bytes of DATA directly to the stream's fd, through File write."
      (returns INTEGER "Bytes written, or negative on error")
      (sample "((Stream stderr) write \"oops\\n\" 5)" "5, with oops on stderr"))
    (File write (field 'fd) data size))

  (method display (self (param v ANY "Value to render"))
    (doc "Render V (display form) to this stream."
      (returns ANY "nil")
      (example "((Stream stdout) display \"hi\")" "hi")
      (sample "((Stream stderr) display (list 1 2))" "(1 2) on stderr"))
    (%with-fd (field 'fd) (fn (_) (display v))))

  (method close (self)
    (doc "Close the stream's fd if it owns it (opened via `to-file`); a no-op
          for wrapped fds (`to-fd`/`stdout`/`stderr`)."
      (returns ANY "File close result, or nil when not owned")
      (example "(null? ((Stream to-fd 2) close))" "#t")
      (sample "((Stream to-file \"out.txt\") close)" "0, out.txt closed"))
    (if (field 'owned?) (File close (field 'fd)) ())))

(doc (provide x/sys/stream Stream)
  (note "Pure X -- a descriptor is pushed on the base's `fileout` or `fileerr`
         stack and popped (the io `files` fields); no C primitive. File targets
         go through File, imported here.")
  (example "((Stream stderr) fd)" "2")
  (sample "(Stream with-file \"out.txt\" (fn (_) (display \"hi\")))" "writes hi to out.txt")
  "The output and error streams as stacks of first-class Streams:
   `to-fd`/`to-file`/`stdout`/`stderr`,
   `(s with thunk)`/`(s with-error thunk)`/`write`/`display`/`close`,
   `output-fd`/`error-fd`, plus the `with-fd` / `with-file` / `with-error-fd` /
   `with-error-file` helpers.")
