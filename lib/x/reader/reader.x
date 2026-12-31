; reader.x -- Reader: a source on the reader's input stack.
;
; The base's input is a stack.  The reader reads whatever is on top: bytes
; are taken from a descriptor one at a time into the token buffer, and each
; call for a form takes as many as that form needs.  `include` reads a file
; by pushing it, reading to its end and popping it, and the push is one
; function of the loader (x/boot/module, %module-read-from).  This class is
; that function for any descriptor: a file, a pipe, a socket.
;
; Nothing here reads.  A source is pushed for the length of a thunk, and
; inside the thunk the reader is asked for forms as it is anywhere else, so
; a source of any length costs one buffer and the form in hand.
;
; A source ends where its descriptor does.  A block of a larger source --
; the code between two fences of a Markdown file -- ends at a mark instead,
; and the reader is told so the way it is told everything else: by a token
; handler.  with-fence puts one on for the length of a thunk; meeting the
; mark, it sets the end-of-input latch the engine sets at a descriptor's
; end, and takes it off again when the thunk is done, so the source beneath
; goes on from just past the mark.
(module x/reader/reader)

(import x/sys/file)
(import x/type/class)
(import x/type/base)

(def-class Reader ()
  (doc "A source on the reader's input stack: (Reader with-file path thunk) and (Reader with-fd fd thunk) push a descriptor as the reader's input for the length of a thunk, and inside it (Reader read) answers the next form and (Reader each f) hands every form to f. The reader takes bytes from the descriptor one at a time, as each form needs them; the source is never held whole. (Reader with-fence mark thunk) ends the input at a closing mark for the length of a thunk, which is how one fenced block of a larger source is read."
    (note "The input is a stack, so a thunk may push another source; when a thunk ends its source is popped and the reader is back on the one beneath.")
    (note "A raise inside the thunk leaves nothing to undo: the guard that catches it restores the input stack and closes the descriptor.")
    (note "Forms are read by the types registered on the base, so a base that reads another syntax reads that syntax from the source.")
    (sample "(Reader with-file \"defs.x\" (fn (_) (Reader each (fn (_ form) (eval! form)))))" "every form of defs.x read and evaluated in turn; the last one's value")
    (see with-file) (see with-fd) (see with-fence) (see fence) (see line) (see unread!) (see read) (see each) (see eof?))

  (static
    ; The marks of the fences on, innermost first.
    (%reader-fences (pair () ()))
    ; Whether a fence has ended the input, so that what lies unread past
    ; it is not taken for the end of the source (line).
    (%reader-shut (pair #f ()))

    (method fence (self)
      (doc "The mark of the closing fence the reader's input is under, or nil when there is none. The fence is a token handler on this base's reader; a lang that reads the input through a tokenizer of its own asks here, and ends its input at the mark as well."
        (returns ANY "The innermost mark, a string, or nil")
        (example "(null? (Reader fence))" "#t")
        (sample "(Reader with-fence \"~~~\" (fn (_) (Reader fence)))" "\"~~~\"")
        (see with-fence))
      (let ((marks (first (Reader %reader-fences))))
        (if (null? marks) () (first marks))))

    (method with-fd (self (param fd INTEGER "A descriptor open for reading")
                          (param thunk CALLABLE "Zero-arg thunk to run with fd as the reader's input"))
      (doc "Push fd onto the reader's input stack, run thunk, and pop it. The descriptor is the caller's: it is left open."
        (returns ANY "thunk's result")
        (note "The reader takes a byte at a time and only as far as the token in hand needs, but finding where a token ends means looking past it: those bytes, as a rule the one that ended the last token, are in the token buffer and go with it when the source is popped. Go on reading through the reader, inside the thunk, and nothing is lost.")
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

    (method with-fence (self (param mark STRING "The text that closes the block, such as \"```\"")
                             (param thunk CALLABLE "Zero-arg thunk to run with the mark as the end of the reader's input"))
      (doc "Run thunk with a closing fence on the reader's input: where a token would begin with mark, the input ends there instead, so read answers the end marker and each stops. When thunk ends the fence is taken off and the input goes on from just past the mark. The source is not pushed, copied or measured: the fence is a token handler, on the type the quote readers sit on, for the length of the thunk."
        (returns ANY "thunk's result")
        (note "The fence is seen where a token begins. A mark inside a string or a comment is that token's text, and does not end the input.")
        (note "An input that ends before the mark ends as it would without the fence, and a mark met inside an unclosed form is an unterminated input, raised by the reader.")
        (note "A raise inside the thunk takes the fence off and reopens the input before it goes on to the caller.")
        (sample "(Reader with-fd fd (fn (_) (Reader with-fence \"```\" (fn (_) (Reader each (fn (_ form) (eval! form)))))))" "the value of the last form before the line ``` on fd, with the reader left just past the mark"))
      (let ((n (%str-length mark)))
        (when (= n 0)
          (Err raise (lit reader) "Reader with-fence: the mark is empty" ()))
        (let ((token (prim-ref (lit buf) (lit tok)))
              (last-char (prim-ref (lit buf) (lit last-char)))
              (ts ((prim-ref (lit type) (lit by-atom)) ((prim-ref (lit type) (lit of)) "x")))
              (end (%str-ref mark (- n 1)))
              ; The input cell the fence latched, or nil: the engine ends
              ; an input by writing the descriptor's complement into its
              ; cell, and the same write reopens it.
              (latched (pair () ()))
              (flip! (fn (_ cell) (%set-cell-int! cell (- (- 0 (%cell-int cell)) 1)))))
          (let ((analyse-cell ((prim-ref (lit type) (lit analyse-cell)) ts))
                (read-cell ((prim-ref (lit type) (lit read-cell)) ts))
                ; One state per character of the mark matched so far.  A
                ; reader callback: primitive `if` only.
                (state (fn (self i)
                         (fn (_ buffer score chr)
                           (if (= chr (%str-ref mark i))
                             (if (= (+ i 1) n)
                               (%score-set score 1 buffer)
                               (self (+ i 1)))
                             ()))))
                (read (fn (_ buffer . rest)
                        (if (= (last-char buffer) end)
                          (if (str=? (token buffer) mark)
                            (let ((cell (first (Base cell (%base) (lit filein)))))
                              (%set-first! latched cell)
                              (flip! cell)
                              (%set-first! (Reader %reader-shut) #t)
                              %token-eof)
                            ())
                          ())))
                (onto (fn (_ handler top)
                        (if (pair? top) (pair handler top) (list handler top)))))
            (let ((analysers (first analyse-cell)) (readers (first read-cell))
                  (shut (first (Reader %reader-shut))))
              (let ((fences (Reader %reader-fences))
                    (undo (fn (_)
                            (%set-first! (Reader %reader-fences) (rest (first (Reader %reader-fences))))
                            (%set-first! analyse-cell analysers)
                            (%set-first! read-cell readers)
                            (%set-first! (Reader %reader-shut) shut)
                            (unless (null? (first latched))
                              (flip! (first latched))
                              (%set-first! latched ())))))
                (%set-first! fences (pair mark (first fences)))
                (%set-first! analyse-cell
                  (pair (onto (state 0) (first analysers)) (rest analysers)))
                (%set-first! read-cell
                  (pair (onto read (first readers)) (rest readers)))
                (let ((value (guard (e (undo) (error e)) (thunk))))
                  (undo)
                  value)))))))

    (method unread! (self (param text STRING "Bytes to put back, the next the reader will read"))
      (doc "Put text back on the reader's input, ahead of what it has not yet read: the next read begins at text's first byte and runs on into the input as if the bytes had never been taken. A reader that looked ahead as one kind of token and finds it should have read another puts the text back and reads again."
        (returns ANY "Nil")
        (note "The bytes go into the reader's buffer, which holds one token and what was read past it: put back what was taken, not a source.")
        (sample "(Reader with-fd fd (fn (_) (let ((l (Reader line))) (Reader unread! \"(+ 1 2)\\n\") (Reader read))))" "(+ 1 2), with the reader left where the first line ended")
        (see line) (see read))
      (let ((buffer (first (Base cell (%base) (lit buffer))))
            (append (prim-ref (lit buf) (lit append)))
            (last-char (prim-ref (lit buf) (lit last-char)))
            (obj-ref (prim-ref (lit obj) (lit ref)))
            (obj->ptr (prim-ref (lit obj) (lit ->ptr)))
            (ptr->int (prim-ref (lit ptr) (lit ->int)))
            ; cursors are addresses: the word's own arithmetic, in any dialect
            (int+ (prim-ref (lit int) (lit +)))
            (int< (prim-ref (lit int) (lit <)))
            (n (%str-length text)))
        (let ((cur (rest buffer)))
          ; A buffer is its start, then a cell of its read and write cursors.
          ; The unread bytes are stepped over and read back as the last one
          ; read, the buffer emptied, and text written ahead of them.
          (let ((end (ptr->int (obj->ptr (obj-ref cur 1)))))
            (let ((held ((fn (self p acc)
                           (if (int< p end)
                             (do (%set-cell-int! cur (int+ p 1))
                                 (self (int+ p 1) (pair (last-char buffer) acc)))
                             acc))
                         (%cell-int cur) ())))
              ((prim-ref (lit buf) (lit reset)) buffer)
              ((fn (self i) (if (< i n) (do (append buffer (%str-ref text i)) (self (+ i 1))) ())) 0)
              ((fn (self l) (if (null? l) () (do (append buffer (first l)) (self (rest l)))))
               (%reverse held))
              ())))))

    (method line (self)
      (doc "The next line of the reader's input as a string, without its newline, or the end marker when the input is at its end. The line is read as one token, whatever it holds: prose is not read as forms, and a blank line is an empty string."
        (returns ANY "A string, or the end marker")
        (note "The line is taken from where the reader is, so a line read after a form begins just past that form.")
        (note "A line ends at its newline, and the last at the end of the input: text the input ends in with no newline is a line.")
        (note "Under a closing fence (with-fence) a line that begins with the mark is not a line: the input ends there, as it does for read, and the answer is the end marker until the fence is off.")
        (sample "(Reader with-fd fd (fn (_) (Reader line)))" "\"it's prose (so far\", when that is the first line on fd"))
      (let ((token (prim-ref (lit buf) (lit tok)))
            (last-char (prim-ref (lit buf) (lit last-char)))
            (cell-of (prim-ref (lit type) (lit analyse-cell)))
            (ts ((prim-ref (lit type) (lit by-atom)) ((prim-ref (lit type) (lit of)) "x")))
            (marks (first (Reader %reader-fences))))
        (let ((read-cell ((prim-ref (lit type) (lit read-cell)) ts))
              (mark (if (null? marks) () (first marks)))
              ; A reader callback: primitive `if` only.
              (state (fn (me buffer score chr)
                       (if (= chr #\newline) (%score-set score 1 buffer) me)))
              (read (fn (_ buffer . rest)
                      (let ((t (token buffer)))
                        (let ((n (%str-length t)))
                          (if (= n 0) t
                            (if (= (%str-ref t (- n 1)) #\newline) (%substring t 0 (- n 1)) t))))))
              ; the first K of L
              (take (fn (self l k) (if (if (= k 0) #t (null? l)) () (pair (first l) (self (rest l) (- k 1))))))
              ; Every type's analysers come off for the read, this one's
              ; put in their place: the longest token wins, and the run of
              ; whitespace a blank line begins is longer than the line.
              (quiet (fn (self l acc)
                       (if (null? l) acc
                         (let ((cell (cell-of (rest (first l)))))
                           (let ((was (first cell)))
                             (if (null? was) (self (rest l) acc)
                               (%seq (%set-first! cell (pair () (rest was)))
                                 (self (rest l) (pair (pair cell was) acc))))))))))
          ; UNDER A FENCE a line that begins with the mark is the fence's,
          ; not a line.  The fences' handlers head this type's lists, one a
          ; fence (with-fence): they stay on, and the line's own state
          ; declines where the innermost mark is spelled out, so the fence
          ; takes the mark and ends the input as it does for any reader.
          (let ((start
                  (if (null? mark) state
                    (let ((n (%str-length mark)))
                      ((fn (self i)
                         (fn (_ buffer score chr)
                           (if (= chr (%str-ref mark i))
                             (if (= (+ i 1) n)
                               ()
                               (self (+ i 1)))
                             (if (= chr #\newline) (%score-set score 1 buffer) state))))
                       0))))
                (fences ((fn (self l k) (if (null? l) k (self (rest l) (+ k 1)))) marks 0)))
            (let ((readers (first read-cell))
                  (analyse-cell (cell-of ts)))
              (let ((fence-states (take (let ((top (first (first analyse-cell)))) (if (pair? top) top ())) fences))
                    (fence-reads (take (let ((top (first readers))) (if (pair? top) top ())) fences))
                    (saved (quiet (first (Base cell (%base) (lit type-alist))) ())))
                (let ((undo (fn (_)
                              ((fn (self l)
                                 (if (null? l) ()
                                   (%seq (%set-first! (first (first l)) (rest (first l)))
                                     (self (rest l)))))
                               saved)
                              (%set-first! read-cell readers)))
                      ; THE END OF THE INPUT ends a line as a newline does.
                      ; A descriptor's end scores no token, so text the
                      ; input ends in with no newline is left unread in the
                      ; buffer: it is the last line.
                      (last-line
                        (fn (_)
                          (let ((buffer (first (Base cell (%base) (lit buffer)))))
                            (let ((cur (rest buffer)))
                              (let ((end ((prim-ref (lit ptr) (lit ->int)) ((prim-ref (lit obj) (lit ->ptr)) ((prim-ref (lit obj) (lit ref)) cur 1))))
                                    (int+ (prim-ref (lit int) (lit +)))
                                    (int< (prim-ref (lit int) (lit <))))
                                (let ((held ((fn (self p acc)
                                               (if (int< p end)
                                                 (%seq (%set-cell-int! cur (int+ p 1))
                                                   (self (int+ p 1) (pair (last-char buffer) acc)))
                                                 acc))
                                             (%cell-int cur) ())))
                                  ((prim-ref (lit buf) (lit reset)) buffer)
                                  (if (null? held) %token-eof (bytes->str (%reverse held))))))))))
                  (%set-first! analyse-cell
                    (pair (pair start fence-states) (rest (first analyse-cell))))
                  (%set-first! read-cell
                    (pair ((fn (self l) (if (null? l) (list read) (pair (first l) (self (rest l))))) fence-reads)
                          (rest readers)))
                  (let ((value (guard (e (undo) (error e)) ((prim-ref (lit io) (lit read))))))
                    (undo)
                    (if (if (eq? value %token-eof)
                          (if (first (Reader %reader-shut)) #f
                            (< (%cell-int (first (Base cell (%base) (lit filein)))) 0))
                          #f)
                      (last-line)
                      value)))))))))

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
