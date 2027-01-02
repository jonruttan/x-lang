; err.x -- Err: structured errors -- label + message + data (#20)
;
; An error VALUE is any x value (the C error prim raises whatever it is
; handed); Err is the structured convention on top:
;
;   (Err raise 'io "open failed" '((path . "/tmp/x")))
;
; The label vocabulary is BLESSED BUT OPEN (any symbol is legal; these are
; the words the stdlib itself uses -- see contributing.md):
;
;   'type   wrong structure/type of argument
;   'value  right type, bad content (parse failures, out of domain)
;   'index  out of range
;   'io     errno-backed OS boundary (see from-errno)
;   'state  wrong lifecycle state (uninitialized, already closed)
;   'user   everything unlabelled -- ALL legacy bare-string errors
;   'engine  the ENGINE raised it, not the library: an ERR value, whose
;            code and subject are reachable with (Err code-of) and
;            (Err subject-of).  Not in the blessed list above because a
;            library raise never uses it -- only the engine can.
;
; (Err label v) is TOTAL: an Err answers its label, an engine-raised ERR
; answers 'engine, and anything else (a legacy bare string) answers 'user
; -- so one match discriminates every error the system can raise:
;
;   (guard (e (match
;               ((eq? (Err label e) 'io) (retry))
;               (#t (error e))))          ; re-raise what we don't handle
;     body)
;
; Loaded in boot after the REPL (raise sites bind Err at CALL time, so
; late is fine); the errno table picks its per-OS column at load via
; os-darwin? (global since platform/syscall.x, itself boot-loaded).

(module x/type/err)
(import x/type/class)
(import x/core/alist)

; --- errno -> (sym message) ---
;
; Numbers 1-34 are identical on Darwin and Linux; the divergent tail is
; picked at load. Entries: (num sym message), strerror-style messages.

(def %errno-base
  '((1 eperm "Operation not permitted")
    (2 enoent "No such file or directory")
    (3 esrch "No such process")
    (4 eintr "Interrupted system call")
    (5 eio "Input/output error")
    (6 enxio "Device not configured")
    (7 e2big "Argument list too long")
    (8 enoexec "Exec format error")
    (9 ebadf "Bad file descriptor")
    (10 echild "No child processes")
    (12 enomem "Cannot allocate memory")
    (13 eacces "Permission denied")
    (14 efault "Bad address")
    (16 ebusy "Resource busy")
    (17 eexist "File exists")
    (18 exdev "Cross-device link")
    (19 enodev "Operation not supported by device")
    (20 enotdir "Not a directory")
    (21 eisdir "Is a directory")
    (22 einval "Invalid argument")
    (23 enfile "Too many open files in system")
    (24 emfile "Too many open files")
    (27 efbig "File too large")
    (28 enospc "No space left on device")
    (29 espipe "Illegal seek")
    (30 erofs "Read-only file system")
    (31 emlink "Too many links")
    (32 epipe "Broken pipe")
    (33 edom "Numerical argument out of domain")
    (34 erange "Result too large")))

(def %errno-darwin
  '((11 edeadlk "Resource deadlock avoided")
    (35 eagain "Resource temporarily unavailable")
    (36 einprogress "Operation now in progress")
    (48 eaddrinuse "Address already in use")
    (49 eaddrnotavail "Cannot assign requested address")
    (51 enetunreach "Network is unreachable")
    (54 econnreset "Connection reset by peer")
    (57 enotconn "Socket is not connected")
    (60 etimedout "Operation timed out")
    (61 econnrefused "Connection refused")
    (62 eloop "Too many levels of symbolic links")
    (63 enametoolong "File name too long")
    (65 ehostunreach "No route to host")
    (66 enotempty "Directory not empty")))

(def %errno-linux
  '((11 eagain "Resource temporarily unavailable")
    (35 edeadlk "Resource deadlock avoided")
    (36 enametoolong "File name too long")
    (39 enotempty "Directory not empty")
    (40 eloop "Too many levels of symbolic links")
    (98 eaddrinuse "Address already in use")
    (99 eaddrnotavail "Cannot assign requested address")
    (101 enetunreach "Network is unreachable")
    (104 econnreset "Connection reset by peer")
    (107 enotconn "Socket is not connected")
    (110 etimedout "Connection timed out")
    (111 econnrefused "Connection refused")
    (113 ehostunreach "No route to host")
    (115 einprogress "Operation now in progress")))

(def %errno-table
  (%append %errno-base (if os-darwin? %errno-darwin %errno-linux)))

; Lazily-resolved errno location for (Err errno-of): () = unresolved,
; 'missing = libc lacks the symbol, else the dlsym'd function pointer.
(def %errno-loc-cell (pair () ()))

; The primitives errno-of reads that location through, fetched once: a
; failed call reaches errno-of on every error path.
(import x/core/doors int->ptr ptr-call ptr-ref str-append)

(def %errno-find
  (fn (self n table)
    (match
      ((eq? table ()) ())
      ((= (first (first table)) n) (first table))
      (#t (self n (rest table))))))

(def-class Err ()
  (doc "Structured error value: label symbol + message string + data alist."
    (note "The label vocabulary is blessed but open:
           `'type 'value 'index 'io 'state 'user` (see contributing.md). Raise
           with `(Err raise ...)` or `(error (Err make ...))`; discriminate in
           a guard with `(Err label e)` -- total over all error values, legacy
           bare strings answer `'user`.")
    (example "((Err make 'io \"boom\" ()) label)" "'io")
    (example "(guard (e (Err label e)) (Err raise 'state \"closed\" ()))" "'state"))
  label
  msg
  data
  (method label? (self (param k SYMBOL "Label to test against"))
    (doc "Test this error's label."
      (returns BOOL "True when the error's label is k")
      (example "((Err make 'io \"x\" ()) label? 'io)" "#t"))
    (eq? (self label) k))
  (method %repr (self)
    (doc "Inspection form: #<err:LABEL MESSAGE>."
      (returns STRING "The repr string")
      (example "((Err make 'io \"boom\" ()) %repr)" "\"#<err:io boom>\""))
    (Str8 append "#<err:" (symbol->str (self label)) " " (self msg) ">"))
  ; display's form, the sentence a raise site wrote: what the engine prints
  ; for the same error uncaught, and what the REPL and the batch loop show.
  ; The static %str below is a different thing, an ERR slot's lift.
  (method %str (self)
    (doc "Display form: LABEL: MESSAGE, the sentence (Err raise ...) wrote."
      (returns STRING "The label, a colon and the message")
      (example "(Str8 str (Err make 'io \"boom\" ()))" "\"io: boom\""))
    (Str8 append (symbol->str (self label)) ": " (self msg)))
  (static
    ; --- engine errors ---------------------------------------------------
    ; The ERR type handle, resolved once from the base's own ERR -- the
    ; single instance every engine raise fills.  A static field and not a
    ; top-level %-global: the top level is sacred (#108), and a class is
    ; the namespace the rule points at.
    (%engine-type ((prim-ref (lit type) (lit of))
                   (first (%reflect-base-cell (lit err)))))

    (method %str (self (param a ANY "An ERR slot: a static-string atom"))
      (doc "Lift an ERR slot to a real STRING."
        (returns STRING "The slot's bytes")
        (example "(guard (e (Err %str (first e))) (no-such-binding))" "\"Unbound SYMBOL\"")
        (note "An ERR's code and subject are static-string ATOMS -- the engine
               repoints their string pointers per raise, which is what keeps a
               raise allocation-free -- so they carry no STRING type and Str8
               refuses them. Appending to `\"\"` copies the bytes out, the same
               lift the printer always used on a raw error atom."))
      (str-append "" a))

    (method make (self (param label SYMBOL "Error label, e.g. 'io")
                       (param msg STRING "Human-readable message")
                       (param data ALIST "Context alist (or ())"))
      (doc "Construct an Err value."
        (returns OBJECT "The Err instance")
        (example "(Err make 'value \"bad\" ())" "#<err:value bad>"))
      (new Err label label msg msg data data))

    (method raise (self (param label SYMBOL "Error label, e.g. 'io")
                        (param msg STRING "Human-readable message")
                        (param data ALIST "Context alist (or ())"))
      (doc "Construct an Err and raise it:
            `(error (Err make label msg data) \"label: msg\")`."
        (returns ANY "Does not return")
        (example "(guard (e (Err label e)) (Err raise 'value \"bad\" ()))" "'value")
        (example "(guard (e (e msg)) (Err raise 'value \"bad\" ()))" "\"bad\""))
      ; The second argument is the UNCAUGHT report.  A guard still
      ; receives the Err object -- (Err label e) depends on that -- but
      ; an uncaught object printed as the bare word "error", because the
      ; evaluator cannot render one and will not learn the class layout
      ; (x-lang#211).  So the prose travels with the raise: every message
      ; below is now visible when nothing catches it.
      (error (Err make label msg data)
             (Str8 append (symbol->str label) (Str8 append ": " msg))))

    (method err? (self (param v ANY "Any value"))
      (doc "Test whether v is an Err instance."
        (returns BOOL "True for Err instances only")
        (example "(Err err? 42)" "#f"))
      (if (object? v) (eq? (class-of v) Err) #f))

    (method label (self (param v ANY "Any error value"))
      (doc "The label of any error value -- TOTAL, so one match discriminates
            every error the system can raise: an Err answers its own label, an
            engine-raised ERR answers `'engine`, and anything else (a legacy
            bare string) answers `'user`."
        (returns SYMBOL "The Err's label, 'engine, or 'user")
        (example "(Err label \"bare string\")" "'user")
        (example "(Err label (Err make 'index \"oops\" ()))" "'index")
        (example "(guard (e (Err label e)) (no-such-binding))" "'engine"))
      (if (Err err? v) (v label) (if (Err engine? v) 'engine 'user)))

    (method text (self (param v ANY "Any error value"))
      (doc "The message of any error value -- TOTAL, like label: an Err answers
            its msg, an engine-raised ERR its code and subject joined by
            `\": \"` (the code alone when the raise named no subject), a bare
            string itself, and anything else \"an internal error\"."
        (returns STRING "The message")
        (example "(Err text (Err make 'io \"boom\" ()))" "\"boom\"")
        (example "(guard (e (Err text e)) (no-such-binding))" "\"Unbound SYMBOL: no-such-binding\"")
        (example "(Err text \"bare string\")" "\"bare string\""))
      (match
        ((Err err? v) (v msg))
        ((Err engine? v)
          (match
            ((str=? (self subject-of v) "") (self code-of v))
            (#t (Str8 append (self code-of v) ": " (self subject-of v)))))
        ((str? v) v)
        (#t "an internal error")))

    (method engine? (self (param v ANY "Any error value"))
      (doc "Test whether v is an ERR -- the value the ENGINE raises (an unbound
            symbol, a failed include), as opposed to an Err the library raised
            or a bare string."
        (returns BOOL "True for engine-raised errors only")
        (example "(guard (e (Err engine? e)) (no-such-binding))" "#t"))
      (eq? ((prim-ref (lit type) (lit of)) v) (self %engine-type)))

    (method code-of (self (param v ANY "An ERR value"))
      (doc "The raise site's message literal, as a STRING -- \"Unbound
            SYMBOL\", \"include: cannot open\". The engine's whole vocabulary
            is five of these; a lang keys its own wording off them."
        (returns STRING "The code, or \"\" for a non-ERR")
        (example "(guard (e (Err code-of e)) (no-such-binding))" "\"Unbound SYMBOL\""))
      (if (Err engine? v) (self %str (first v)) ""))

    (method subject-of (self (param v ANY "An ERR value"))
      (doc "What the raise was about -- the unbound symbol's name, the path
            that would not open -- as a STRING, separate from the code rather
            than quoted into it. Empty when the raise named no subject."
        (returns STRING "The subject, or \"\"")
        (example "(guard (e (Err subject-of e)) (no-such-binding))" "\"no-such-binding\""))
      (if (Err engine? v) (self %str (rest v)) ""))

    (method stop? (self (param v ANY "Any error value"))
      (doc "Test whether v is the interrupt error -- ctrl-c, which the engine
            raises with the code STOP."
        (returns BOOL "True for an interrupt, however it was delivered")
        (note "Total, and deliberately accepts both spellings: an engine raise
               arrives as an ERR whose code is STOP, while a bare
               `(error \"STOP\")` arrives as the string. The REPL's ctrl-c path
               tests this rather than lifting bytes out of the value -- reading
               an error's memory as a symbol name is what printed garbage for
               every structured error in #46, and an ERR is `atom?` too, so the
               same lift would have failed the same way.")
        (example "(guard (e (Err stop? e)) (error \"STOP\"))" "#t"))
      (str=? (if (str? v) v (Err code-of v)) "STOP"))

    (method errno-of (self (param r INTEGER "A failed call's raw return value
                                             (negative)"))
      (doc "Recover the CURRENT errno after a failed libc/syscall call.

            The syscall prim routes through libc on both OSes, returning a bare
            -1 with the reason parked behind the per-thread errno location --
            `__error()` on Darwin, `__errno_location()` on Linux; this derefs
            it (lazily resolving the symbol once). Falls back to `(- 0 r)` on a
            libc without the symbol. Fetch BEFORE any intervening call (a close
            on the error path clobbers errno)."
        (returns INTEGER "The positive errno")
        (sample "(Err errno-of r)" "2 (ENOENT) right after an open of a missing path returned -1"))
      (match
        ((null? (first %errno-loc-cell))
          (%set-first! %errno-loc-cell
            (let ((loc ((prim-ref 'ffi 'dlsym) ((prim-ref 'ffi 'dlopen) () 1)
                        (if os-darwin? "__error" "__errno_location"))))
              (if (null? loc) 'missing loc))))
        (#t ()))
      (match
        ((eq? (first %errno-loc-cell) 'missing) (- 0 r))
        (#t (ptr-ref (int->ptr (ptr-call (first %errno-loc-cell))) 0 4))))

    (method from-errno (self (param n INTEGER "errno, positive or the syscall
                                               layer's negative -errno")
                             (param op SYMBOL "The operation, e.g. 'open")
                             . (param detail ANY "Optional context value, e.g. the
                                                  path"))
      (doc "Translate an errno into a label `'io` Err.

            The message is strerror-style prefixed with op; data carries
            `((errno . N) (sym . ENOENT-style-symbol) (op . OP) (detail . D))`.
            Numbers are per-OS (picked at load via `os-darwin?`); unknown
            numbers get sym `'unknown`."
        (returns OBJECT "The Err instance")
        (example "((Err from-errno 2 'open \"/nope\") msg)" "\"open: No such file or directory\"")
        (example "(Assoc get 'errno ((Err from-errno -2 'open ()) data))" "2"))
      (def en (match ((< n 0) (- 0 n)) (#t n)))
      (def hit (%errno-find en %errno-table))
      (def sym (match ((null? hit) 'unknown) (#t (first (rest hit)))))
      (def text (match ((null? hit) "Unknown error") (#t (first (rest (rest hit))))))
      (def d (match ((null? detail) ()) (#t (first detail))))
      (Err make 'io
        (str-append (symbol->str op) (str-append ": " text))
        (list (pair 'errno en) (pair 'sym sym) (pair 'op op) (pair 'detail d))))))

(doc (provide x/type/err Err)
  (note "The structured-error convention: label + message + data over the
         untyped C error prim. See the header comment for the label vocabulary
         and the guard/match idiom.")
  (example "(guard (e (Err label e)) (Err raise 'io \"closed\" ()))" "'io")
  "Structured errors: the Err class, label taxonomy, errno translation.")
