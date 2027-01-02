; posix.x -- Sys: POSIX system calls as static methods, via FFI (ffi-dlsym + ptr-call)
(module x/sys/posix)

; The base type handles, from their public door, fetched once at load.
(def %int (Type named INTEGER))
(def %ptr (Type named POINTER))
(def %string (Type named STRING))

(import x/core/list)
; Fetch the conversion dispatcher from the catalogue (registered by sys/convert.x).
(def %cvt (prim-ref (lit convert) (lit to)))

(import x/type/class)
(import x/core/alist)
(import x/platform/syscall file-modes syscall-id)

; O_* open flags from the platform table (file-modes, x/platform/syscall) --
; the single source of platform truth, shared with sys/file.x.  Formerly
; C-bound constants; retired with the ISA audit.
(def %O_RDONLY (first (%assoc-get (lit rdonly) file-modes)))
(def %O_WRONLY (first (%assoc-get (lit wronly) file-modes)))
(def %O_CREAT  (first (%assoc-get (lit creat)  file-modes)))
(def %O_TRUNC  (first (%assoc-get (lit trunc)  file-modes)))
(def %O_APPEND (first (%assoc-get (lit append) file-modes)))

; Fetch the ptr/ffi prims from the catalogue (ns `ptr`/`ffi` are de-registered, R5).
(import x/core/doors ffi-dlopen ffi-dlsym int& int* int+ int- int< int| ptr-call ptr-ref ptr-ref-word ptr-set! ptr-set-word! str->ptr str-make)

; GC-owned byte regions for FFI out-params (pipe's fd pair, fd-read's read
; block): allocate as a string -- the collector owns the region, so there is
; no free call to miss and nothing leaks when an error unwinds mid-call --
; then hand libc its raw pointer via (str ->ptr).

; Sign-fold an FFI int return: on Linux, ptr-call hands libc's -1 back
; ZERO-EXTENDED (4294967295) -- an int-returning callee writes only the
; low 32 bits of the return register -- so (< r 0) reads failure as
; success (Darwin sign-extends; CI caught socket.x's tcp-connect
; "succeeding" against a closed port). Fold the u32 range's top half
; back to negative before any sign test. This is the canonical home;
; socket.x's %sk-fold aliases it. Int returns ONLY -- never fold a
; pointer return (malloc/getenv/mmap/__errno_location), those use the
; full register.
; r is the INT the FFI hands back, never nil, so the test and the fold run
; on the engine's integer < and -: the library's > and - are generic, and
; the fold runs on every system call.
(def %sys-fold
  (fn (_ r)
    (match
      ((int< 2147483647 r) (int- r 4294967296))
      (#t r))))

;
; Pure x-lang over the FFI layer; the libc resolves stay %-private. Loads after
; object.x (needs def-class) -- every caller (repl, ansi, logo, tools) is
; post-object.

; --- Resolve libc functions ---

(def %libc (ffi-dlopen () 1))

(def %resolve (fn (_ name) (ffi-dlsym %libc name)))

(def %c-fork (%resolve "fork"))

(def %c-setsid (%resolve "setsid"))

(def %c-execvp (%resolve "execvp"))

(def %c-pipe (%resolve "pipe"))


(def %c-dup2 (%resolve "dup2"))

(def %c-waitpid (%resolve "waitpid"))

(def %c-open (%resolve "open"))

(def %c-close (%resolve "close"))

(def %c-fchmod (%resolve "fchmod"))

(def %c-chdir (%resolve "chdir"))

(def %c-getenv (%resolve "getenv"))

(def %c-setenv (%resolve "setenv"))

(def %c-getpid (%resolve "getpid"))

(def %c-exit (%resolve "_exit"))

(def %c-malloc (%resolve "malloc"))

(def %c-free (%resolve "free"))

(def %c-isatty (%resolve "isatty"))

; The rest of the methods' symbols, resolved once like those above: a
; resolve is a dlsym and a call on every use, and an image records each
; pointer by its symbol and resolves it again at load.  A symbol the C
; library lacks is nil here, as a per-call resolve answered at the call.
; gettimeofday is the one left per call; time-of-day says why.
(def %c-kill (%resolve "kill"))
(def %c-signal (%resolve "signal"))
(def %c-write (%resolve "write"))
(def %c-read (%resolve "read"))
(def %c-access (%resolve "access"))
(def %c-getcwd (%resolve "getcwd"))
(def %c-unsetenv (%resolve "unsetenv"))
(def %c-environ (%resolve "environ"))
(def %c-getuid (%resolve "getuid"))
(def %c-geteuid (%resolve "geteuid"))
(def %c-getgid (%resolve "getgid"))
(def %c-getegid (%resolve "getegid"))
(def %c-getgroups (%resolve "getgroups"))
(def %c-getpwuid (%resolve "getpwuid"))
(def %c-gethostname (%resolve "gethostname"))
(def %c-uname (%resolve "uname"))
(def %c-sysconf (%resolve "sysconf"))
(def %c-sync (%resolve "sync"))
(def %c-fsync (%resolve "fsync"))
(def %c-nice (%resolve "nice"))
(def %c-chroot (%resolve "chroot"))
(def %c-sleep (%resolve "sleep"))
(def %c-usleep (%resolve "usleep"))
(def %c-poll (%resolve "poll"))
; The process clock, bound once: a caller that reads it every line of a
; long loop (x/tui/page) pays no class send and no lookup a read.
(def sys-clock (prim-ref (lit sys) (lit clock)))
(def %c-tzset (%resolve "tzset"))
(def %c-localtime-r (%resolve "localtime_r"))
(def %c-mktime (%resolve "mktime"))

(def-class Sys ()
  (static
    ; The sign-fold of an FFI int return (%sys-fold, above), for the other
    ; files that call libc themselves: x/repl/term and x/sys/socket.
    (method %sign-fold (self r)
      (%sys-fold r))
    ; --- Process control ---
    (method fork (self)
      (doc "Fork the current process."
        (returns INTEGER "PID of child in parent, 0 in child, -1 on error")
        (sample "(Sys fork)" "48214 in the parent, 0 in the child"))
      (%sys-fold (ptr-call %c-fork)))
    (method getpid (self)
      (doc "Return the current process ID." (returns INTEGER "Process ID")
        (example "(< 0 (Sys getpid))" "#t")
        (sample "(Sys getpid)" "48213"))
      (%sys-fold (ptr-call %c-getpid)))
    (method setsid (self)
      (doc "Start a new session with this process as its leader, as a daemon
            does after its fork: setsid(2), through libc since Darwin's syscall
            table has no number for it."
        (returns INTEGER "The new session id; negative when this process
                          already leads a process group")
        (sample "(Sys setsid)" "48214, in a forked child, which now leads its own session"))
      (%sys-fold (ptr-call %c-setsid)))
    (method exit (self (param status INTEGER "Exit status code"))
      (doc "Terminate the process with the given exit status."
        (sample "(Sys exit 1)" "the process ends; its parent sees status 1"))
      (ptr-call %c-exit status))
    ; --- Arguments ---
    ; A launcher starts the engine as `x-bin OPTION... -- ARG...`: its own
    ; options, then "--", then the program's arguments, so neither can be
    ; taken for the other.  The engine binds the whole list as `args`.
    (method args (self . (param which SYMBOL "`'program`: leave out the
                                              launcher's options"))
      (doc "The process's arguments as the engine was given them: the engine's
            path, then everything after it.

            With `'program`, the launcher's own options are left out: the
            engine's path, then what follows the first `\"--\"`, which a
            launcher writes between its options and the program's arguments. An
            engine started with no `\"--\"` has nothing left out."
        (returns LIST "Argument strings")
        (sample "(Sys args 'program)" "(\"/usr/local/libexec/x/x-bin\" \"status\" \"-s\") for x -l git -- status -s"))
      (match
        ((null? which) args)
        ((eq? (first which) (lit program)) (self %program-args))
        (#t (Err raise (lit value) "Sys args: the one option is 'program" which))))
    ; The engine's path, then what follows the first "--"; all of args when
    ; there is none.
    (method %program-args (self)
      (if (null? args) ()
        (let go ((xs (rest args)))
          (match
            ((null? xs) args)
            ((str=? (first xs) "--") (pair (first args) (rest xs)))
            (#t (go (rest xs)))))))
    ; The launcher's options: what comes after the engine's path and before
    ; the first "--"; everything after the path when there is none.  For the
    ; library's own readers (repl/banner, repl/ansi), never a program's.
    (method %launch-options (self)
      (if (null? args) ()
        (let go ((xs (rest args)) (acc ()))
          (match
            ((null? xs) (%reverse acc))
            ((str=? (first xs) "--") (%reverse acc))
            (#t (go (rest xs) (pair (first xs) acc)))))))
    (method wait (self (param pid INTEGER "Process ID to wait for"))
      (doc "Wait for a child and return how it ended."
        (returns INTEGER "Exit status 0-255 for a normal exit; `128+N` when
                          signal N killed the child (the shell convention)")
        (note "The old contract returned WEXITSTATUS unconditionally, so a
               signal-killed child reported 0 -- success (#226).")
        (note "A caught signal -- the engine's SIGINT, any catch-signal --
               interrupts waitpid, which then waits again; any other failure,
               such as a pid that is no child of this process, raises the io
               Err.")
        (sample "(Sys wait child)" "0 when the child exited 0; 137 when SIGKILL (9) ended it"))
      ; Status word lands in a GC-owned (str make) region (see pipe).
      ; Low 7 bits = the killing signal, 0 for a normal exit; the exit
      ; code rides bits 8-15.
      (let ((s (str-make 4)))
        (let ((buf (str->ptr s)))
          (let again ()
            (let ((r (%sys-fold (ptr-call %c-waitpid pid buf 0))))
              (if (>= r 0)
                (let ((raw (ptr-ref buf 0 4)))
                  (let ((sig (% raw 128)))
                    (if (= sig 0) (/ (% raw 65536) 256) (+ 128 sig))))
                (let ((errno (Err errno-of r)))
                  (if (= errno 4)                 ; EINTR, the same number on both
                    (again)
                    (error (Err from-errno errno (lit waitpid) pid))))))))))
    (method exec (self (param name STRING "Program name")
                       (param args LIST "List of argument strings"))
      (doc "Replace the current process with the named program. Does not return
            on success."
        (sample "(Sys exec \"ls\" (list \"-l\"))" "the process becomes ls -l, found on PATH; -1 only when it cannot"))
      (let ((all (pair name args)))
        (let ((n (%length all)))
          (let ((argv (%cvt (ptr-call %c-malloc (* (+ n 1) %word-size)) %ptr)))
            (def %fill
              (fn (self lst i)
                (if (null? lst)
                  (ptr-set-word! argv (* i %word-size) 0)
                  (do
                    (ptr-set-word!
                      argv
                      (* i %word-size)
                      (%cvt (%cvt (first lst) %ptr) %int))
                    (self (rest lst) (+ i 1))))))
            (%fill all 0)
            (%sys-fold (ptr-call %c-execvp name argv))))))
    ; --- Signals ---
    ; POSIX-fixed numbers (identical on Darwin and Linux); named here so
    ; call sites stop carrying magic 2/1/15 literals (#226).
    (sigint 2 "SIGINT: terminal interrupt (ctrl-c)")
    (sigkill 9 "SIGKILL: uncatchable, unignorable kill")
    (sigterm 15 "SIGTERM: polite termination request")
    (sig-dfl 0 "signal(2) disposition: restore the default action")
    (sig-ign 1 "signal(2) disposition: ignore the signal")
    (method kill (self (param pid INTEGER "Process ID")
                       (param sig INTEGER "Signal number, e.g. (Sys sigterm)"))
      (doc "Send a signal to a process." (returns INTEGER "0 on success, -1 on error")
        (example "(Sys kill (Sys getpid) 0)" "0")
        (sample "(Sys kill child (Sys sigterm))" "0, and the child is asked to end"))
      (%sys-fold (ptr-call %c-kill pid sig)))
    (method signal (self (param sig INTEGER "Signal number")
                         (param disposition INTEGER "`(Sys sig-ign)` or
                                                     `(Sys sig-dfl)` ONLY -- an
                                                     x-lang closure cannot be a C
                                                     signal handler"))
      (doc "Set a signal's disposition to ignore or default."
        (returns ANY "The previous disposition; meaningful only when it was one
                      of the two constants")
        (sample "(Sys signal 13 (Sys sig-ign))" "SIGPIPE is ignored from now on: a write to a closed pipe answers -1"))
      ; signal(2) returns a POINTER (the old handler) -- never %sys-fold
      ; a pointer return (see the fold's comment above).
      (ptr-call %c-signal sig disposition))
    (sigwinch 28 "SIGWINCH: the terminal's window changed size (28 on Darwin and Linux)")
    (sigttou 22 "SIGTTOU: a background process set or wrote to its terminal (22 on Darwin and Linux)")
    (method sigtstp (self)
      (doc "SIGTSTP, the terminal's stop key (^Z): 18 on Darwin, 20 on Linux."
        (returns INTEGER "The signal number")
        (example "(List includes? (Sys sigtstp) (list 18 20))" "#t")
        (sample "(Sys sigtstp)" "18 on Darwin"))
      (if os-darwin? 18 20))
    (method sigstop (self)
      (doc "SIGSTOP, the stop no handler can catch: 17 on Darwin, 19 on Linux."
        (returns INTEGER "The signal number")
        (example "(List includes? (Sys sigstop) (list 17 19))" "#t")
        (sample "(Sys sigstop)" "17 on Darwin"))
      (if os-darwin? 17 19))
    ; The numbers past the POSIX-fixed few are the kernel's own: Darwin
    ; numbers BUS, SYS, USR1 and USR2 and the job-control signals apart from
    ; Linux, and has EMT, IO and INFO where Linux has STKFLT, POLL and PWR.
    ; The names are those busybox's kill and pkill print, without SIG.
    (method signals (self)
      (doc "This kernel's signals 1 to 31, each `(NAME . NUMBER)` in number
            order, NAME without its SIG -- what `kill -l` and `pkill -l` list
            and a `-SIGNAL` names."
        (returns LIST "((\"HUP\" . 1) (\"INT\" . 2) ...)")
        (sample "(Sys signals)" "((\"HUP\" . 1) (\"INT\" . 2) (\"QUIT\" . 3) ...)"))
      (def names
        (if os-darwin?
          (list "HUP" "INT" "QUIT" "ILL" "TRAP" "ABRT" "EMT" "FPE" "KILL" "BUS"
                "SEGV" "SYS" "PIPE" "ALRM" "TERM" "URG" "STOP" "TSTP" "CONT" "CHLD"
                "TTIN" "TTOU" "IO" "XCPU" "XFSZ" "VTALRM" "PROF" "WINCH" "INFO"
                "USR1" "USR2")
          (list "HUP" "INT" "QUIT" "ILL" "TRAP" "ABRT" "BUS" "FPE" "KILL" "USR1"
                "SEGV" "USR2" "PIPE" "ALRM" "TERM" "STKFLT" "CHLD" "CONT" "STOP"
                "TSTP" "TTIN" "TTOU" "URG" "XCPU" "XFSZ" "VTALRM" "PROF" "WINCH"
                "POLL" "PWR" "SYS")))
      (def number (fn (self ns k) (if (null? ns) () (pair (pair (first ns) k) (self (rest ns) (+ k 1))))))
      (number names 1))
    (method catch-signal (self (param sig INTEGER "Signal number"))
      (doc "Catch a signal: from now on its arrival is recorded for
            `take-signal`, and nothing else happens -- what it means is the
            caller's to decide. A read or poll waiting when it arrives is
            interrupted."
        (returns INTEGER "0, or -1 when sig cannot be caught or this engine
                          records no signals")
        (sample "(Sys catch-signal (Sys sigwinch))" "0; (Sys take-signal (Sys sigwinch)) is #t after the terminal is resized"))
      (let ((catch (prim-ref (lit signal) (lit catch))))
        (if (null? catch) -1 (catch sig))))
    (method take-signal (self (param sig INTEGER "Signal number"))
      (doc "Whether a caught signal arrived since the last take, clearing the
            record; two arrivals between takes are one."
        (returns BOOL "True when it arrived")
        (sample "(Sys take-signal (Sys sigwinch))" "#t once after each resize, when catch-signal caught it; #f otherwise"))
      (let ((take (prim-ref (lit signal) (lit take))))
        (if (null? take) #f (= (take sig) 1))))
    ; --- File descriptors ---
    (method close (self (param fd INTEGER "File descriptor to close"))
      (doc "Close a file descriptor." (returns INTEGER "0 on success, -1 on error")
        (example "(Sys close -1)" "-1")
        (sample "(Sys close fd)" "0"))
      (%sys-fold (ptr-call %c-close fd)))
    (method dup2 (self (param old INTEGER "Source file descriptor")
                       (param new INTEGER "Target file descriptor"))
      (doc "Duplicate a file descriptor onto another."
        (returns INTEGER "New file descriptor, or -1 on error")
        (example "(Sys dup2 -1 -1)" "-1")
        (sample "(Sys dup2 (rest p) 1)" "1: stdout now writes into the pipe p"))
      (%sys-fold (ptr-call %c-dup2 old new)))
    (method pipe (self)
      (doc "Create a pipe and return a pair of file descriptors."
        (returns PAIR "Pair of `(read-fd . write-fd)`")
        (sample "(Sys pipe)" "(5 . 6)"))
      ; The two 4-byte fds land in a GC-owned (str make) region; the outer
      ; let keeps the backing string alive across the ptr reads.
      (let ((s (str-make 8)))
        (let ((buf (str->ptr s)))
          (ptr-call %c-pipe buf)
          (pair (ptr-ref buf 0 4) (ptr-ref buf 4 4)))))
    ; --- File I/O (O_* flags from the platform table, resolved at load above) ---
    (method open-read (self (param path STRING "File path to open"))
      (doc "Open a file for reading."
        (returns INTEGER "File descriptor, or -1 on error")
        (example "(Sys open-read \"/nonexistent/file\")" "-1")
        (sample "(Sys open-read \"/etc/hosts\")" "3"))
      (%sys-fold (ptr-call %c-open path %O_RDONLY)))
    (method open-write (self (param path STRING "File path to open"))
      (doc "Open a file for writing, creating or truncating it."
        (returns INTEGER "File descriptor, or -1 on error")
        (sample "(Sys open-write \"out.txt\")" "3, and out.txt is empty"))
      (let ((fd (%sys-fold (ptr-call %c-open path (+ %O_WRONLY (+ %O_CREAT %O_TRUNC)) 438))))
        (if (>= fd 0) (ptr-call %c-fchmod fd 438))
        fd))
    (method open-append (self (param path STRING "File path to open"))
      (doc "Open a file for appending, creating it if necessary."
        (returns INTEGER "File descriptor, or -1 on error")
        (sample "(Sys open-append \"log.txt\")" "3; writes land after what log.txt already holds"))
      (let ((fd (%sys-fold (ptr-call %c-open path (+ %O_WRONLY (+ %O_CREAT %O_APPEND)) 438))))
        (if (>= fd 0) (ptr-call %c-fchmod fd 438))
        fd))
    (method fd-write (self (param fd NUMBER "File descriptor")
                           (param s STRING "String to write"))
      (doc "Write a string to a file descriptor." (returns NUMBER "Bytes written")
        (example "(Sys fd-write -1 \"hi\")" "-1")
        (sample "(Sys fd-write 1 \"hi\\n\")" "3, after hi on standard output"))
      (%sys-fold (ptr-call %c-write fd s (%str-length s))))
    (method fd-read (self (param fd NUMBER "File descriptor to read from")
                          (param n NUMBER "Maximum number of bytes to read"))
      (doc "Read up to n bytes from a file descriptor (libc read via FFI)."
        (returns LIST "Byte values (0-255) in read order; () at EOF or on error")
        (sample "(Sys fd-read fd 4)" "(112 9 240 3)"))
      ; Read into a GC-owned (str make) region -- like `pipe`, no free call:
      ; the collector owns the backing string (bound in the outer let so it
      ; outlives the ptr walk). ptr-ref returns a signed cell, so mask each
      ; to a byte. got<=0 (EOF/error) leaves the loop at i<0 and yields ().
      (let ((s (str-make n)))
        (let ((buf (str->ptr s)))
          (let ((got (%sys-fold (ptr-call %c-read fd buf n))))
            (let go ((i (- got 1)) (acc ()))
              (if (< i 0) acc
                (go (- i 1) (pair (& (ptr-ref buf i 1) 255) acc))))))))
    (method file-exists? (self (param path STRING "File path to check"))
      (doc "Check if a file exists (via access with F_OK=0)."
        (returns BOOL "True if file exists")
        (note "Deliberately duplicated across profiles with `(File exists?)`
               (#361): boot/module.x resolves imports through THIS door before
               sys/file (stat + Err, the ergonomic sibling) can load. Post-boot
               callers doing file work generally want the File class.")
        (example "(Sys file-exists? \"/\")" "#t")
        (example "(Sys file-exists? \"/nonexistent/file\")" "#f"))
      (= (%sys-fold (ptr-call %c-access path 0)) 0))
    ; --- Environment ---
    (method chdir (self (param path STRING "Directory path"))
      (doc "Change the current working directory -- `(Sys getcwd)` reads it
            back."
        (returns INTEGER "0 on success, -1 on error")
        (example "(Sys chdir \"/nonexistent/dir\")" "-1")
        (sample "(Sys chdir \"/tmp\")" "0, and (Sys getcwd) now answers the /tmp directory"))
      (%sys-fold (ptr-call %c-chdir path)))
    (method getcwd (self)
      (doc "The current working directory (getcwd) -- the symmetric half of
            `(Sys chdir)` (#361)."
        (returns STRING "Absolute path, or nil on failure")
        (sample "(Sys getcwd)" "\"/home/user/project\""))
      ; POINTER return (the buffer on success, NULL on failure) -- must NOT
      ; go through %sys-fold (see its comment). Cold path: resolve per call.
      (let ((s (str-make 4096)))
        (let ((r (ptr-call %c-getcwd (str->ptr s) 4096)))
          (if (= r 0) () (%cvt (%cvt r %ptr) %string)))))
    (method setenv (self (param name STRING "Variable name")
                         (param val STRING "Variable value"))
      (doc "Set an environment variable, overwriting any existing value --
            `(Sys unsetenv)` removes it."
        (returns INTEGER "0 on success, -1 on error")
        (example "(Sys setenv \"X_HELP_SETENV\" \"on\")" "0")
        (example "((fn (_ r) (Sys getenv \"X_HELP_SETENV\")) (Sys setenv \"X_HELP_SETENV\" \"on\"))" "\"on\""))
      (%sys-fold (ptr-call %c-setenv name val 1)))
    (method getenv (self (param name STRING "Variable name"))
      (doc "Get the value of an environment variable."
        (returns STRING|NIL "Variable value, or nil if not set")
        (example "(null? (Sys getenv \"X_HELP_NO_SUCH_NAME\"))" "#t")
        (sample "(Sys getenv \"HOME\")" "\"/home/user\""))
      ; POINTER return -- must NOT go through %sys-fold (see its comment).
      (let ((result (ptr-call %c-getenv name)))
        (if (= result 0) () (%cvt (%cvt result %ptr) %string))))
    (method unsetenv (self (param name STRING "Variable name"))
      (doc "Remove an environment variable -- the symmetric half of
            `(Sys setenv)` (#361). Removing an absent name succeeds."
        (returns INTEGER "0 on success, -1 on error")
        (example "(Sys unsetenv \"X_HELP_NO_SUCH_NAME\")" "0"))
      (%sys-fold (ptr-call %c-unsetenv name)))
    (method environ (self)
      (doc "The whole environment as a list of `\"NAME=VALUE\"` strings, in
            table order (#361). Split an entry at its FIRST `'='` only --
            values may themselves contain `'='`."
        (returns LIST "\"NAME=VALUE\" strings")
        (sample "(Sys environ)" "(\"HOME=/home/user\" \"TERM=xterm-256color\" ...)"))
      ; environ is a DATA symbol: deref the char** once, then walk word by
      ; word (byte offsets, %word-size stride) to the NULL terminator; each
      ; entry is a C-string pointer. Pointer values throughout -- no fold.
      (let ((envp (ptr-ref %c-environ 0 %word-size)))
        (let go ((i 0) (acc ()))
          (let ((e (ptr-ref (%cvt envp %ptr) (* i %word-size) %word-size)))
            (if (= e 0) (%reverse acc)
              (go (+ i 1) (pair (%cvt (%cvt e %ptr) %string) acc)))))))
    ; --- Process identity and the machine ---
    ;
    ; The tool profile's remaining questions: who am I (id, whoami, groups),
    ; what am I running on (uname, arch, nproc), and the two process-state
    ; doors nice(1) and chroot(1).  All libc, so all portable -- no
    ; syscall numbers appear here.
    (method getuid (self)
      (doc "The process's REAL user id -- who invoked it, before any setuid."
        (returns INTEGER "User id")
        (sample "(Sys getuid)" "501"))
      (%sys-fold (ptr-call %c-getuid)))
    (method geteuid (self)
      (doc "The process's EFFECTIVE user id -- who it acts as, which is what a
            permission check reads."
        (returns INTEGER "User id")
        (example "(<= 0 (Sys geteuid))" "#t")
        (sample "(Sys geteuid)" "0 under sudo; otherwise the same as (Sys getuid)"))
      (%sys-fold (ptr-call %c-geteuid)))
    (method getgid (self)
      (doc "The process's real group id."
        (returns INTEGER "Group id")
        (example "(<= 0 (Sys getgid))" "#t")
        (sample "(Sys getgid)" "20"))
      (%sys-fold (ptr-call %c-getgid)))
    (method getegid (self)
      (doc "The process's effective group id."
        (returns INTEGER "Group id")
        (example "(<= 0 (Sys getegid))" "#t")
        (sample "(Sys getegid)" "20"))
      (%sys-fold (ptr-call %c-getegid)))
    (method getgroups (self)
      (doc "The process's supplementary group ids, as a list. getgroups is
            asked its own count first, so the buffer is never guessed."
        (returns LIST "Group ids")
        (sample "(Sys getgroups)" "(20 12 61 79)"))
      ; size 0 with a null list is the documented "how many?" call
      (let ((n (%sys-fold (ptr-call %c-getgroups 0 0))))
        (if (< n 1) ()
          (let ((buf (str-make (* n 4))))
            (let ((p (str->ptr buf)))
              (ptr-call %c-getgroups n p)
              (let go ((i 0) (acc ()))
                (if (= i n) (%reverse acc)
                  (go (+ i 1) (pair (ptr-ref p (* i 4) 4) acc)))))))))
    ; struct passwd opens with pw_name and pw_passwd, two char pointers,
    ; then pw_uid and pw_gid, two 4-byte ints, everywhere.  Linux (glibc
    ; and musl alike) follows with pw_gecos, pw_dir and pw_shell, so gecos
    ; sits 8 bytes past two words: 24 on an 8-byte word, 16 on a 4-byte one.
    ; Darwin puts pw_change (a time_t) and pw_class (a pointer) first,
    ; which moves gecos to 40; it ships on an 8-byte word only.  dir and
    ; shell follow gecos a word apart on both.  The two 4-byte id reads are
    ; widening (ptr ref)s -- host byte order, and unsigned, as uid_t is.
    ; constraint: endian = little -- widening (ptr ref) of pw_uid and pw_gid
    (method getpwuid (self (param uid INTEGER "User id to look up"))
      (doc "The password-database entry for a user id, from getpwuid(3): the
            login name, the ids, the gecos field as stored (commas and all),
            the home directory and the login shell.

            Answers nil when no entry has that id."
        (returns ALIST "((name . S) (uid . N) (gid . N) (gecos . S) (dir . S)
                        (shell . S)), or nil")
        (note "A field the C library leaves as a null pointer is nil.")
        (example "(= (rest (Assoc entry 'uid (Sys getpwuid (Sys getuid)))) (Sys getuid))" "#t")
        (sample "(Sys getpwuid (Sys getuid))" "((name . \"jon\") (uid . 501) (gid . 20) (gecos . \"Jonathan Ruttan\") (dir . \"/Users/jon\") (shell . \"/bin/zsh\"))"))
      ; POINTER return -- must NOT go through %sys-fold (see its comment).
      ; The strings live in the C library's static area, so each is copied
      ; out before anything else can call getpwuid again.
      (let ((pw (ptr-call %c-getpwuid uid)))
        (if (= pw 0) ()
          (let ((p (%cvt pw %ptr))
                (gecos (if os-darwin? 40 (+ (* 2 %word-size) 8))))
            (def %str-at
              (fn (_ off)
                (let ((s (ptr-ref-word p off)))
                  (if (= s 0) () (%cvt (%cvt s %ptr) %string)))))
            (list (pair (lit name) (%str-at 0))
                  (pair (lit uid) (ptr-ref p (* 2 %word-size) 4))
                  (pair (lit gid) (ptr-ref p (+ (* 2 %word-size) 4) 4))
                  (pair (lit gecos) (%str-at gecos))
                  (pair (lit dir) (%str-at (+ gecos %word-size)))
                  (pair (lit shell) (%str-at (+ gecos (* 2 %word-size)))))))))
    ; Darwin's MAXHOSTNAMELEN is 256 and Linux's HOST_NAME_MAX 64, so 256
    ; bytes holds either; the last is kept NUL, since POSIX leaves a
    ; truncated name unterminated.
    (method gethostname (self)
      (doc "This machine's host name, from gethostname(3) -- the name
            hostname(1) prints, which need not be fully qualified. Raises an io
            Err when the call fails."
        (returns STRING "The host name")
        (note "A fully qualified name for it, when the resolver knows one, is
               `(Socket canonical-name (Sys gethostname))`.")
        (example "(< 0 (Str8 length (Sys gethostname)))" "#t")
        (sample "(Sys gethostname)" "\"Mac\""))
      (let ((s (str-make 256)))
        (let ((p (str->ptr s)))
          (ptr-set! p 255 0 1)
          (let ((r (%sys-fold (ptr-call %c-gethostname p 255))))
            (when (< r 0) (error (Err from-errno (Err errno-of r) (lit gethostname) ())))
            (%cvt p %string)))))
    ; struct utsname is five fixed char arrays back to back, and the
    ; array WIDTH is the whole per-OS difference: Darwin's _SYS_NAMELEN
    ; is 256, Linux's is 65 (with a sixth domainname field after).
    (method uname (self)
      (doc "The running system, as an alist: ((sysname . S) (nodename . S)
            (release . S) (version . S) (machine . S)). sysname is \"Darwin\"
            or \"Linux\"; machine is the architecture `uname -m` prints."
        (returns ALIST "((sysname . S) (nodename . S) (release . S)
                        (version . S) (machine . S))")
        (sample "(Sys uname)" "((sysname . \"Darwin\") ... (machine . \"arm64\"))"))
      ; This module loads mid-x-core, before the Struct codec exists, so
      ; the five fields are read as C strings at their own offsets --
      ; each array is NUL-terminated and none needs the codec.
      (let ((w (if os-darwin? 256 65)))
        (let ((buf (str-make (* w 6))))
          (ptr-call %c-uname (str->ptr buf))
          (let ((base (%cvt (str->ptr buf) %int)))
            (def %at (fn (_ k) (%cvt (%cvt (+ base (* k w)) %ptr) %string)))
            (list (pair (lit sysname) (%at 0)) (pair (lit nodename) (%at 1))
                  (pair (lit release) (%at 2)) (pair (lit version) (%at 3))
                  (pair (lit machine) (%at 4)))))))
    (method cpu-count (self)
      (doc "How many processors are online (sysconf `_SC_NPROCESSORS_ONLN`) --
            what nproc(1) reports. Answers 1 when the query fails, never 0."
        (returns INTEGER "Processor count, at least 1")
        (sample "(Sys cpu-count)" "10"))
      ; _SC_NPROCESSORS_ONLN is one of the sysconf names that is NOT
      ; shared: 58 on Darwin, 84 on Linux.
      (let ((n (%sys-fold (ptr-call %c-sysconf (if os-darwin? 58 84)))))
        (if (< n 1) 1 n)))
    (method sync (self)
      (doc "Flush the filesystem write buffers (sync). Returns nil; there is
            nothing to fail."
        (returns ANY "nil")
        (sample "(Sys sync)" "nil, after the kernel is told to write its dirty buffers"))
      (ptr-call %c-sync)
      ())
    (method fsync (self (param fd INTEGER "File descriptor to flush"))
      (doc "Flush ONE open file's buffers to disk (fsync), rather than the
            whole system."
        (returns INTEGER "0 on success, -1 on error")
        (example "(Sys fsync -1)" "-1")
        (sample "(Sys fsync fd)" "0, once fd's writes are on the disk"))
      (%sys-fold (ptr-call %c-fsync fd)))
    (method nice (self (param increment INTEGER "Amount to add to the scheduling
                                                 priority"))
      (doc "Raise the process's nice value -- a HIGHER number means a LOWER
            priority, and only a privileged process may lower it."
        (returns INTEGER "The new nice value, or -1 on error")
        (sample "(Sys nice 5)" "5, from a process that ran at 0"))
      (%sys-fold (ptr-call %c-nice increment)))
    (method chroot (self (param path STRING "New filesystem root"))
      (doc "Change the process's filesystem root. Privileged: an unprivileged
            caller gets -1 with EPERM."
        (returns INTEGER "0 on success, -1 on error")
        (example "(Sys chroot \"/nonexistent/dir\")" "-1")
        (sample "(Sys chroot \"/srv/jail\")" "0 as root; -1 for anyone else"))
      (%sys-fold (ptr-call %c-chroot path)))
    ; --- Sleep (#361) ---
    (method sleep (self (param seconds INTEGER "Whole seconds to block"))
      (doc "Block for the given number of seconds (libc sleep). A signal can
            wake it early; sub-second waits are `(Sys usleep)`."
        (returns INTEGER "0 after the full interval; the seconds left unslept
                          when a signal woke it early")
        (example "(Sys sleep 0)" "0")
        (sample "(Sys sleep 2)" "0, two seconds later"))
      (%sys-fold (ptr-call %c-sleep seconds)))
    (method usleep (self (param micros INTEGER "Microseconds to block"))
      (doc "Block for the given number of microseconds (libc usleep) -- the
            sub-second door; whole seconds read better through `(Sys sleep)`."
        (returns INTEGER "0 on success, -1 on error")
        (example "(Sys usleep 1000)" "0"))
      (%sys-fold (ptr-call %c-usleep micros)))
    (method isatty (self (param fd NUMBER "File descriptor to test"))
      (doc "Test whether a file descriptor refers to a terminal (TTY)."
        (returns BOOL "True if fd refers to a terminal")
        (sample "(Sys isatty 1)" "#t"))
      (= 1 (%sys-fold (ptr-call %c-isatty fd))))

    ; --- Waiting on several descriptors ---
    ; struct pollfd is an int fd then two shorts, events and revents, eight
    ; bytes; the bits are the same on Darwin and Linux: POLLIN 1, POLLPRI 2,
    ; POLLOUT 4, POLLERR 8, POLLHUP 16, POLLNVAL 32.
    (method poll (self (param fds LIST "`((FD . EVENTS) ...)`: each descriptor
                                        and what to wait for, a list of in and
                                        out")
                       (param timeout INTEGER "Milliseconds to wait: -1 waits
                                               without end, 0 does not wait"))
      (doc "Wait until a descriptor is ready, through poll(2).

            Answers each one that is, with what it is ready for -- among in,
            out, hup (the other end closed), err and nval (not an open
            descriptor) -- or nil when the timeout passes first. A signal that
            interrupts the wait answers nil as well, so a caller's loop asks
            again; any other failure raises an io Err."
        (returns LIST "((FD . EVENTS) ...) for the ready descriptors, or nil")
        (sample "(Sys poll (list (pair 0 (list 'in)) (pair sock (list 'in))) 1000)" "((5 in)) -- the socket has bytes to read"))
      ; Runs every turn of an event loop: the ptr set! door is bound once
      ; (it was fetched per call), the loops are tail self-calls branching
      ; with match, and the offsets step on the int doors.
      (def n (%length fds))
      (def region (str-make (int* 8 (match ((eq? n 0) 1) (#t n)))))
      (def p (str->ptr region))
      ((fn (put l off)
         (match
           ((eq? l ()) ())
           (#t (do (ptr-set! p off (first (first l)) 4)
                   (ptr-set! p (int+ off 4) (self %poll-bits (rest (first l))) 2)
                   (ptr-set! p (int+ off 6) 0 2)
                   (put (rest l) (int+ off 8))))))
       fds 0)
      (def r (%sys-fold (ptr-call %c-poll p n timeout)))
      (match
        ((int< 0 r)
          ((fn (walk l off acc)
             (match
               ((eq? l ()) (%reverse acc))
               (#t (walk (rest l) (int+ off 8)
                         ((fn (_ rev)
                            (match
                              ((eq? rev 0) acc)
                              (#t (pair (pair (first (first l)) (self %poll-events rev)) acc))))
                          (ptr-ref p (int+ off 6) 2))))))
           fds 0 ()))
        ((eq? r 0) ())
        ((eq? (Err errno-of r) 4) ())             ; EINTR, the same number on both
        (#t (error (Err from-errno (Err errno-of r) (lit poll) ())))))

    (method %poll-bits (self (param events LIST "Symbols: in, out"))
      (doc "The pollfd events bits for a list of in and out."
        (returns INTEGER "POLLIN | POLLOUT as asked")
        (example "(Sys %poll-bits (list 'in))" "1")
        (example "(Sys %poll-bits (list 'in 'out))" "5"))
      ((fn (go l bits)
         (match
           ((eq? l ()) bits)
           ((eq? (first l) (lit in)) (go (rest l) (int| bits 1)))
           ((eq? (first l) (lit out)) (go (rest l) (int| bits 4)))
           (#t (Err raise (lit value) "Sys poll: an event is in or out" (first l)))))
       events 0))

    (method %poll-events (self (param rev INTEGER "A pollfd's revents"))
      (doc "The symbols for a revents word: in (POLLIN or POLLPRI), out, err,
            hup, nval."
        (returns LIST "The events, in that order")
        (example "(Sys %poll-events 1)" "('in)")
        (example "(Sys %poll-events 17)" "('in 'hup)"))
      (def bit (fn (_ mask name rest) (match ((eq? (int& rev mask) 0) rest) (#t (pair name rest)))))
      (bit 3 (lit in) (bit 4 (lit out) (bit 8 (lit err) (bit 16 (lit hup) (bit 32 (lit nval) ()))))))

    (method nonblock! (self (param fd INTEGER "Descriptor")
                            . (param on BOOL "`#f` makes it wait again; the
                                              default is `#t`"))
      (doc "Make reads and writes on fd answer at once rather than wait --
            O_NONBLOCK through fcntl(2) -- or, given `#f`, wait again.

            A read with nothing to read then fails with EAGAIN, and a connect
            that cannot finish at once with EINPROGRESS, for `poll` to wait on.
            Raises an io Err when fcntl fails."
        (returns BOOL "#t")
        (note "Reached as a SYSCALL, as Term's ioctl is: fcntl is variadic, and
               on Apple arm64 a variadic argument goes on the stack, where the
               fixed-signature ffi door never puts it.")
        (sample "(Sys nonblock! sock)" "#t"))
      (def id (syscall-id (lit fcntl)))
      (def nb (first (%assoc-get (lit nonblock) file-modes)))
      (def flags (%sys-fold (syscall id fd 3 0)))          ; F_GETFL
      (when (< flags 0) (error (Err from-errno (Err errno-of flags) (lit fcntl) fd)))
      (def has (not (= (& flags nb) 0)))
      (def want
        (match
          ((if (null? on) #t (first on)) (if has flags (+ flags nb)))
          (#t (if has (- flags nb) flags))))
      (def r (%sys-fold (syscall id fd 4 want)))           ; F_SETFL
      (when (< r 0) (error (Err from-errno (Err errno-of r) (lit fcntl) fd)))
      #t)
    ; clock was previously reached via the catalogue auto-class (ns sys); authored
    ; here as the catalogue bridge retires (R4).  sys-clock is the door bound once.
    (method clock (self)
      (doc "Current process CPU time in microseconds (the `(Sys time)` profiler
            reads this). WALL-clock time is `(Sys now)` / `(Sys time-of-day)`."
        (returns INTEGER "Microseconds of CPU time consumed")
        (example "(< 0 (Sys clock))" "#t")
        (sample "(Sys clock)" "184213"))
      (sys-clock))

    ; The verb seat (#108 rethink, ruled 2026-07-22): (Sys time thunk) TIMES;
    ; the wall-clock reading it displaced is (Sys now). A thunk parameter by
    ; necessity -- class dispatch evaluates arguments, so an op cannot ride a
    ; static seat (probed) -- and it RETURNS the measurement: mechanism
    ; returns data, printing is the caller's policy ((display (Sys time ...))
    ; is the chatty spelling). Need the thunk's result too? Capture it
    ; through the closure: (def r ()) (Sys time (fn () (set! r ...))).
    (method time (self (param thunk CALLABLE "Zero-argument fn to run and time"))
      (doc "Run THUNK and return its elapsed CPU time in microseconds. The
            thunk's result is discarded -- capture it via the closure when
            needed."
        (returns INTEGER "Elapsed CPU microseconds")
        (example "(number? (Sys time (fn () (List fold + 0 (List range 0 100)))))" "#t")
        (sample "(Sys time (fn () (heavy-computation)))" "1234"))
      (let ((t0 ((prim-ref (lit sys) (lit clock)))))
        (do (thunk)
            (- ((prim-ref (lit sys) (lit clock))) t0))))

    ; --- Wall clock (#21) ---
    ; libc gettimeofday into a GC-owned 16-byte buffer; the timeval decode
    ; is OS-shared: tv_sec is a time_t at 0, read as a word, and tv_usec
    ; follows it, below 1e6, so a 4-byte read holds it whatever its width
    ; (Darwin's field IS 32-bit; Linux's is a long).  On a 4-byte word the
    ; time_t is 4 bytes under glibc and 8 under musl, whose gettimeofday
    ; writes the 64-bit layout (its gmtime_r and localtime_r take the 32-bit
    ; one), so the call answers which: tv_usec's slot in the 64-bit layout
    ; is filled with -1, which a 32-bit call leaves and no microsecond count
    ; is.  The 4-byte usec read is a widening (ptr ref) -- host byte order.
    ; constraint: endian = little -- widening (ptr ref) of tv_usec
    (method time-of-day (self)
      (doc "Wall-clock time from gettimeofday: (unix-seconds . microseconds)."
        (returns PAIR "(seconds . microseconds)")
        (sample "(Sys time-of-day)" "(1752861000 . 123456)"))
      ; Runs on every clock read, so it binds with def, branches with
      ; match and compares on the int doors: each let, when and tower <
      ; costs objects a call.  s holds the region the pointer reads.
      (def s (str-make 16))
      (def buf (str->ptr s))
      (def narrow (int< %word-size 8))
      (match (narrow (ptr-set-word! buf 8 -1)) (#t ()))
      ; gettimeofday alone is resolved per call: under glibc it is an IFUNC
      ; that lands in the vDSO, whose name dladdr gives and dlsym does not
      ; take back, so a pointer held at load is one an image cannot name.
      (def r (%sys-fold (ptr-call (%resolve "gettimeofday") buf 0)))
      (match
        ((int< r 0) (error (Err from-errno (Err errno-of r) (lit gettimeofday) ())))
        (#t (pair (ptr-ref buf 0 %word-size)
                  (ptr-ref buf (match ((match (narrow (eq? (ptr-ref buf 8 4) -1)) (#t #f)) 4) (#t 8)) 4)))))

    (method now (self)
      (doc "Wall-clock time as unix seconds (UTC) -- the noun reading;
            `(Sys time thunk)` is the verb. CPU time is `(Sys clock)`; civil
            dates are the Date class (x/sys/date)."
        (returns INTEGER "Seconds since the unix epoch")
        (sample "(Sys now)" "1752861000"))
      (first (Sys time-of-day)))

    ; --- Time zone ---
    ; libc's localtime_r into a GC-owned struct tm, after tzset so a TZ set
    ; since the last call is read.  Glibc's, musl's and Darwin's struct tm
    ; share the fields read here: nine ints, tm_isdst the last at 32, then
    ; tm_gmtoff a long on the next word boundary (36 on a 4-byte word, 40 on
    ; an 8-byte one; an offset within a day, so its low 32 bits, sign-folded)
    ; and tm_zone a char* a word on.  The low half of tm_gmtoff is read as an
    ; int, in host byte order.  The time_t passed in is 8 bytes holding the
    ; seconds sign-extended, so a C library that reads 4 of them (glibc,
    ; and musl's localtime_r on a 4-byte word) and one that reads 8 agree.
    ; constraint: endian = little -- tm_gmtoff's low half read as an int
    (method zone (self (param secs INTEGER "Unix seconds: the instant whose
                                            zone to read"))
      (doc "The local time zone in force at unix second secs, from the C
            library's localtime_r: its offset from UTC in seconds east, its
            abbreviation, and whether it is daylight time.

            TZ in the environment chooses the zone, as it does for every C
            program; with none set, the system's."
        (returns ALIST "((offset . SECONDS-EAST) (name . STRING) (dst . BOOL))")
        (note "Civil fields in local time are (Date local secs).")
        (sample "(Sys zone (Sys now))" "((offset . -14400) (name . \"EDT\") (dst . #t))"))
      (let ((t (str-make 8)) (tm (str-make 64))
            (gmtoff (if (< %word-size 8) 36 40)))
        (ptr-set-word! (str->ptr t) 0 secs)
        (when (< %word-size 8) (ptr-set-word! (str->ptr t) %word-size (if (< secs 0) -1 0)))
        (ptr-call %c-tzset)
        (when (= 0 (ptr-call %c-localtime-r (str->ptr t) (str->ptr tm)))
          (Err raise (lit value) "Sys zone: localtime_r cannot convert the time" secs))
        (let ((p (str->ptr tm)))
          (list (pair (lit offset) (%sys-fold (ptr-ref p gmtoff 4)))
                (pair (lit name) (%cvt (%cvt (ptr-ref-word p (+ gmtoff %word-size)) %ptr) %string))
                (pair (lit dst) (> (ptr-ref p 32 4) 0))))))

    ; zone's inverse: libc's mktime over a struct tm of local fields, with
    ; tm_isdst -1 so the C library decides whether daylight time is in
    ; force -- and so resolves a time a change skips or repeats as it does
    ; for every C program.  The fields are ints at 0 to 20 and tm_isdst at
    ; 32, as zone reads them; the rest of the struct is zeroed first.
    (method local->unix (self (param year INTEGER "Year")
                              (param month INTEGER "Month, 1-12")
                              (param day INTEGER "Day of the month")
                              (param hour INTEGER "Hour, 0-23")
                              (param minute INTEGER "Minute")
                              (param second INTEGER "Second"))
      (doc "Unix seconds for a civil time in the local zone, from the C
            library's mktime: the zone TZ chooses, daylight time decided by the
            C library. Fields past their range carry into the next, as mktime's
            do."
        (returns INTEGER "Seconds since the unix epoch")
        (note "The inverse of the clock fields `(Date local)` reads;
               `(Date local->unix date)` takes a date alist.")
        (sample "(Sys local->unix 2026 9 21 10 13 20)" "1790000000, under TZ=EST5EDT,M3.2.0,M11.1.0"))
      (let ((tm (str-make 64)))
        (let ((p (str->ptr tm)))
          (ptr-set-word! p 0 0) (ptr-set-word! p 8 0) (ptr-set-word! p 16 0)
          (ptr-set-word! p 24 0) (ptr-set-word! p 32 0) (ptr-set-word! p 40 0)
          (ptr-set-word! p 48 0) (ptr-set-word! p 56 0)
          (ptr-set! p 0 second 4) (ptr-set! p 4 minute 4) (ptr-set! p 8 hour 4)
          (ptr-set! p 12 day 4) (ptr-set! p 16 (- month 1) 4) (ptr-set! p 20 (- year 1900) 4)
          (ptr-set! p 32 -1 4)
          (ptr-call %c-tzset)
          (ptr-call %c-mktime p))))))))

(doc (provide x/sys/posix Sys sys-clock)
  (note "POSIX via the Sys class: (Sys fork), (Sys exec name args), (Sys pipe),")
  (note "(Sys open-read path), (Sys getenv name), (Sys isatty fd), ...")
  (example "(Sys open-read \"/nonexistent/file\")" "-1")
  (sample "(Sys getenv \"HOME\")" "\"/home/user\"")
  "POSIX system call wrappers, homed on the Sys class.")
