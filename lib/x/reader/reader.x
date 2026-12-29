; reader.x -- Reader: a source on the reader's input stack.
;
; The base's input is a stack.  The reader reads whatever is on top: bytes
; arrive from a descriptor through a buffer, and each call for a form takes
; as many as that form needs.  `include` reads a file by pushing it, reading
; to its end and popping it, and the push is one function of the loader
; (x/boot/module, %module-read-from).  This class is that function for any
; descriptor: a file, a pipe, a socket.
;
; Nothing here reads.  A source is pushed for the length of a thunk, and
; inside the thunk the reader is asked for forms as it is anywhere else, so
; a source of any length costs one buffer and the form in hand.
(module x/reader/reader)

(import x/sys/file)
(import x/type/class)

(def-class Reader ()
  (doc "A source on the reader's input stack: (Reader with-file path thunk) and (Reader with-fd fd thunk) push a descriptor as the reader's input for the length of a thunk, and inside it (Reader read) answers the next form and (Reader each f) hands every form to f. The reader takes bytes from the descriptor a buffer at a time, as each form needs them; the source is never held whole."
    (note "The input is a stack, so a thunk may push another source; when a thunk ends its source is popped and the reader is back on the one beneath.")
    (note "A raise inside the thunk leaves nothing to undo: the guard that catches it restores the input stack and closes the descriptor.")
    (note "Forms are read by the types registered on the base, so a base that reads another syntax reads that syntax from the source.")
    (sample "(Reader with-file \"defs.x\" (fn (_) (Reader each (fn (_ form) (eval! form)))))" "every form of defs.x read and evaluated in turn; the last one's value")
    (see with-file) (see with-fd) (see read) (see each) (see eof?))

  (static
    (method with-fd (self (param fd INTEGER "A descriptor open for reading")
                          (param thunk CALLABLE "Zero-arg thunk to run with fd as the reader's input"))
      (doc "Push fd onto the reader's input stack, run thunk, and pop it. The descriptor is the caller's: it is left open, at wherever the reader's last buffer ended."
        (returns ANY "thunk's result")
        (note "The reader reads ahead by a buffer, so what it took from fd and did not use is not given back: read a descriptor to its end, or do not read it again.")
        (sample "(Reader with-fd fd (fn (_) (Reader read)))" "the first form on fd"))
      (%module-read-from fd () thunk))

    (method with-file (self (param path STRING "File to read")
                            (param thunk CALLABLE "Zero-arg thunk to run with the file as the reader's input"))
      (doc "Open path, push it onto the reader's input stack, run thunk, pop it and close it. The file is filed as include files one, so a form read from it knows its path and line. Raises when path cannot be opened."
        (returns ANY "thunk's result")
        (sample "(Reader with-file \"data.x\" (fn (_) (Reader read)))" "the first form of data.x"))
      (let ((fd (File open path (lit rdonly))))
        (when (< fd 0)
          (Err raise (lit io) (%str-append "Reader with-file: cannot open " path) ()))
        (let ((result (%module-read-from fd path thunk)))
          (File close fd)
          result)))

    (method read (self)
      (doc "The next form from the reader's input, or the end marker when the input is at its end. A () in the input is a form; test the answer with eof?."
        (returns ANY "A form, unevaluated, or the end marker")
        (sample "(Reader with-fd fd (fn (_) (Reader read)))" "(+ 1 2), unevaluated, when fd holds the text (+ 1 2)"))
      ((prim-ref (lit io) (lit read))))

    (method eof? (self (param v ANY "An answer from read"))
      (doc "Whether v is the marker read answers at the end of the input."
        (returns BOOL "#t for the end marker")
        (example "(Reader eof? ())" "#f"))
      (same? v %token-eof))

    (method each (self (param f CALLABLE "(fn (_ form) ...), called with each form in turn"))
      (doc "Read the reader's input to its end, handing each form to f as it is read: the form before is done with before the next is read. Answers what f answered for the last form, or nil for an input with none."
        (returns ANY "f's last result, or nil")
        (sample "(Reader with-file \"defs.x\" (fn (_) (Reader each (fn (_ form) (eval! form)))))" "the value of the last form of defs.x"))
      (let ((next (prim-ref (lit io) (lit read))))
        (let go ((value ()))
          (let ((form (next)))
            (if (same? form %token-eof) value
              (go (f form)))))))))

(doc (provide x/reader/reader Reader)
  (note "The push is the loader's own (x/boot/module): include reads a file through the same function.")
  (example "(Reader eof? ())" "#f")
  "Reader: push a descriptor or a file onto the reader's input stack for the length of a thunk, and read forms from it.")
