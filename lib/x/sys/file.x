; file.x -- File: file I/O via POSIX syscalls, homed on the File class.
; One of the four I/O profiles -- Io holds the verbs, Stream redirects
; output, File is the filesystem, Buf is the reader's side; the full
; statement lives in x/type/io.x's header (#365).
;
; Wraps low-level syscalls with symbolic mode flags. The open-mode and stat
; flag tables are exposed as the (File file-modes) / (File stat-flags) methods
; (evaluate either to see the whole table); the I/O ops are methods too
; ((File open), close, read, write, getc, seek, tell, truncate).
;
; Lifecycle: (File open path mode) hands back a file descriptor (a small
; non-negative integer); pass it to read/write/getc; (File close fd) releases
; it. Every op returns the raw syscall result -- a negative value signals an
; error (the kernel's -errno), (File read) returns 0 at end-of-file.
;
;   (let ((fd (File open "/etc/hostname" 'rdonly)))
;     (let ((buf ((prim-ref 'str 'make) 64)))
;       (let ((n (File read fd buf 64)))    ; n bytes now live in buf
;         (File close fd)
;         n)))
;
; Dependencies: this module imports x/platform/syscall for `syscall-door` (a
; call resolved by name for this platform). Read buffers come from (str make n) -- a GC-owned
; n-byte string region (fetched below as str-make) -- so File runs under
; plain x-core; no extra dialect is needed.
(module x/sys/file)

(import x/core/list)
(import x/core/alist)
(import x/platform/syscall file-modes stat-layout)
(import x/platform/dirent)
(import x/codec/struct)   ; the stat-buffer decode rides a field spec (#371)
(import x/type/class)

; GC-owned read buffers: (str make n) allocates an n-byte string region the
; collector owns (no free needed). Fetched once here; getc allocates per call.
(import x/core/doors char->int int& int< str-byte-len str-byte-ref str-make)

; The calls this module makes, each resolved once through the platform's door:
; a number on its own does not say how a call is made, and on arm64 Linux the
; path calls are made through their -at forms.  Darwin's stat trio and statfs
; are the 64-bit-inode variants, and its directory reader has its own name.
(def %sys-open      (syscall-door 'open))
(def %sys-close     (syscall-door 'close))
(def %sys-read      (syscall-door 'read))
(def %sys-write     (syscall-door 'write))
(def %sys-lseek     (syscall-door 'lseek))
(def %sys-ftruncate (syscall-door 'ftruncate))
(def %sys-stat      (syscall-door (if os-darwin? 'stat64 'stat)))
(def %sys-lstat     (syscall-door (if os-darwin? 'lstat64 'lstat)))
(def %sys-statfs    (syscall-door (if os-darwin? 'statfs64 'statfs)))
(def %sys-dirents   (syscall-door (if os-darwin? 'getdirentries64 'getdents64)))
(def %sys-mkdir     (syscall-door 'mkdir))
(def %sys-unlink    (syscall-door 'unlink))
(def %sys-rmdir     (syscall-door 'rmdir))
(def %sys-rename    (syscall-door 'rename))
(def %sys-chmod     (syscall-door 'chmod))
(def %sys-chown     (syscall-door 'chown))
(def %sys-link      (syscall-door 'link))
(def %sys-symlink   (syscall-door 'symlink))
(def %sys-readlink  (syscall-door 'readlink))
(def %sys-utimes    (syscall-door 'utimes))
(def %sys-mknod     (syscall-door 'mknod))

; The fields (File stat) answers with, cut from the platform's layout: each
; one kept, and everything between two of them folded into a pad.
(def %stat-fields
  (let go ((rows stat-layout) (gap 0) (acc ()))
    (match
      ((null? rows) (List reverse acc))
      (#t
        (let ((row (first rows)))
          (match
            ((or (eq? (first row) 'mode) (eq? (first row) 'size)
                 (eq? (first row) 'mtime) (eq? (first row) 'atime)
                 (eq? (first row) 'uid) (eq? (first row) 'gid)
                 (eq? (first row) 'nlink))
              (go (rest rows) 0
                  (pair row (if (> gap 0) (pair (list 'pad gap) acc) acc))))
            (#t (go (rest rows) (+ gap (Struct length (list row))) acc))))))))

; The fields' reader, compiled once: a stat pays for reading seven fields,
; not for building the plan.
(def %stat-read (Struct reader %stat-fields))

; The mode alone, cut the same way, for (File type) and (File ltype).
(def %stat-mode-fields
  (let go ((rows stat-layout) (gap 0))
    (match
      ((eq? (first (first rows)) 'mode)
        (if (> gap 0) (list (list 'pad gap) (first rows)) (list (first rows))))
      (#t (go (rest rows) (+ gap (Struct length (list (first rows)))))))))

(def %stat-mode-read (Struct reader %stat-mode-fields))

; The file type a stat or lstat CALL finds at PATH, or nil when it finds
; nothing there.
(def %stat-type
  (fn (_ call path)
    (def buf (str-make 160))
    (match
      ((= (call path buf) 0)
        (%mode-file-type (%stat-field 'mode (%stat-mode-read buf 0))))
      (#t ()))))

; --- The flag tables (surfaced via the methods below) ---
; Static value fields can't carry help text, so the tables live as data and
; the (File file-modes)/(File stat-flags) methods expose + document them.
; The O_* open-flag tables (file-modes) are PLATFORM truth and live in
; x/platform/syscall.x (imported above), shared with sys/posix.x.  The S_*
; stat flags below are POSIX-standard and identical across Linux/macOS, so
; they are not split per platform and stay here.

; Stat mode flags (Linux S_* constants)
(def %stat-flags (list
  (list 'ifmt   61440)  ; 0170000 - these bits determine file type
  (list 'ifdir  16384)  ; 0040000 - directory
  (list 'ifchr  8192)   ; 0020000 - character device
  (list 'ifblk  24576)  ; 0060000 - block device
  (list 'ifreg  32768)  ; 0100000 - regular file
  (list 'ififo  4096)   ; 0010000 - fifo
  (list 'iflnk  40960)  ; 0120000 - symbolic link
  (list 'ifsock 49152)  ; 0140000 - socket
  (list 'isuid  2048)   ; 04000 - set user id on execution
  (list 'isgid  1024)   ; 02000 - set group id on execution
  (list 'isvtx  512)    ; 01000 - save swapped text (sticky)
  (list 'iread  256)    ; 00400 - read by owner
  (list 'iwrite 128)    ; 00200 - write by owner
  (list 'iexec  64)))   ; 00100 - execute by owner

; Resolve an open-mode argument to a single numeric flag set:
;   a number   -> passed straight through (e.g. 577)
;   a symbol   -> looked up in file-modes (e.g. 'rdwr -> 2)
;   a list     -> each element resolved and bitwise-OR'd together, so callers
;                 can write (list 'wronly 'creat 'trunc) -> 577
(def %mode->int
  (fn (_ mode)
    (match
      ((number? mode) mode)
      ((pair? mode) (%fold (fn (_ acc flag) (| acc (%mode->int flag))) 0 mode))
      (#t (first (Assoc get mode file-modes))))))

; --- errno recovery (#22) ---
; Homed on the Err class ((Err errno-of r), lazily resolving the per-OS
; errno location -- CI once caught a wrong -(-1) guess here as
; enoent-pinned-eperm on Linux).  Thin local alias; fetch errno BEFORE
; any intervening syscall (a close on the error path would clobber it).
(def %fs-errno (fn (_ r) (Err errno-of r)))

; Boundary guard for the ergonomic profile: a path must be a string.  The
; class dispatch binds a MISSING argument as nil, and a nil path fed to
; the raw syscall layer surfaces as a baffling EFAULT ("Bad address") --
; or worse through the REPL error path.  Fail as 'type at the door.
(def %fs-path
  (fn (_ path what)
    (unless (str? path)
      (Err raise 'type (Str8 append what ": path must be a string") ()))
    path))

; --- directory listing ---
; The descriptor, byte counts and name lengths a listing compares are never
; nil, so the integer primitive serves where the tower's `<` would check and
; dispatch on every call.
(def %o-rdonly (%mode->int 'rdonly))

; A read error mid-listing: errno is taken before the close clobbers it.
(def %dir-fail
  (fn (_ fd n path)
    (def en (%fs-errno n))
    (%sys-close fd)
    (error (Err from-errno en 'readdir path))))

; Every name left to read from the directory open on fd, consed onto acc a
; getdents batch at a time.  basep is Darwin getdirentries64's position
; cookie; Linux's call declares three arguments and reads three.
(def %dir-batches
  (fn (loop fd buf basep path acc)
    (def n (%sys-dirents fd buf 4096 basep))
    (match
      ((= n 0) acc)
      ((int< n 0) (%dir-fail fd n path))
      (#t (loop fd buf basep path (dirent-names buf n acc))))))

; names without "." and "..", in the order given: kept names cons onto acc,
; which is reversed at the end.  A name longer than two bytes is neither,
; and one length read settles that for nearly every name.
(def %drop-dots
  (fn (loop names acc)
    (match
      ((eq? names ()) (%reverse acc))
      ((int< 2 (str-byte-len (first names)))
        (loop (rest names) (pair (first names) acc)))
      ((str=? (first names) ".") (loop (rest names) acc))
      ((str=? (first names) "..") (loop (rest names) acc))
      (#t (loop (rest names) (pair (first names) acc))))))

; --- Struct decoding helpers (#22: stat + dirent are per-OS byte layouts) ---
; Little-endian byte peeks over a (str make N) buffer filled by a syscall.

; File type from the S_IFMT bits of a stat mode.  A decoded mode is never
; nil, so the integer primitive masks it.
(def %fmt-file-type
  (fn (_ fmt)
    (match
      ((= fmt 32768) 'file)
      ((= fmt 16384) 'dir)
      ((= fmt 40960) 'link)
      ((= fmt 8192)  'char)
      ((= fmt 24576) 'block)
      ((= fmt 4096)  'fifo)
      ((= fmt 49152) 'socket)
      (#t 'unknown))))
(def %mode-file-type (fn (_ mode) (%fmt-file-type (int& mode 61440))))

; The value a decoded stat record holds for name.
(def %stat-field
  (fn (loop name d)
    (match
      ((eq? d ()) ())
      ((eq? (first (first d)) name) (rest (first d)))
      (#t (loop name (rest d))))))

; A stat64/stat buffer as the public metadata alist.  The stat struct's
; layout is the platform's (stat-layout, in x/platform/syscall);
; %stat-fields is the seven fields of it this decode reads, through the
; Struct codec (#371).  Every layout there is a 64-bit one and nothing
; branches on the width, so a 32-bit build decodes neighbouring fields.
; constraint: word-size = 8 -- stat/stat64 field offsets are 64-bit
(def %stat-decode
  (fn (_ buf)
    (def d (%stat-read buf 0))
    (def mode (%stat-field 'mode d))
    (list (pair 'size (%stat-field 'size d))
          (pair 'mode mode)
          (pair 'file-type (%mode-file-type mode))
          (pair 'mtime (%stat-field 'mtime d))
          (pair 'atime (%stat-field 'atime d))
          (pair 'uid (%stat-field 'uid d))
          (pair 'gid (%stat-field 'gid d))
          (pair 'nlink (%stat-field 'nlink d)))))



(def-class File ()
  (doc "Blocking file I/O over raw POSIX syscalls (open/close/read/write/seek)."
    (note "Lifecycle: `(File open path mode)` -> a file descriptor; thread it
           through `(File read)`/`(File write)`/`(File getc)`/`(File seek)`;
           `(File close fd)` when done.")
    (note "Return values are the raw syscall results: a negative number is an
           error (-errno). `(File read)` returns the byte count, 0 at EOF;
           `(File getc)` returns -1 at EOF.")
    (note "read/write/getc operate on a caller-allocated string buffer --
           allocate one with `(str make N)`, fetched via
           `(prim-ref 'str 'make)`: read fills it and returns how many bytes
           landed; write sends `size` bytes out of it.")
    (note "`(File open)`'s mode is flexible: a number passes straight through;
           a single symbol (rdonly, wronly, ...) resolves via
           `(File file-modes)`; a list of symbols is OR'd together --
           `(list 'wronly 'creat 'trunc)` is 577. Call `(File file-modes)` for
           the full table, or `(File stat-flags)` for the stat `S_*` flags.")
    (note "`syscall-door` is pulled in automatically (imports
           x/platform/syscall); `syscall` and `(str make)` are core primitives,
           so File runs under plain x-core.")
    (sample "(let ((fd (File open \"/etc/hostname\" 'rdonly))) (let ((buf ((prim-ref 'str 'make) 64))) (let ((n (File read fd buf 64))) (File close fd) n)))" "the byte count read into buf, with the fd closed afterward"))
  (static
    (method file-modes (self)
      (doc "The file open-mode table: an alist mapping each symbolic `O_*` flag
            name to its numeric Linux value. Use a key as `(File open)`'s mode
            argument; OR numeric values together for combined flags."
        (returns LIST "Alist of (symbol value) for: accmode rdonly wronly rdwr
                       creat excl noctty trunc append nonblock dsync fasync
                       direct largefile directory nofollow noatime cloexec sync
                       path")
        (sample "(File file-modes)" "the full (symbol value) table")
        (sample "(first (Assoc get 'rdwr (File file-modes)))" "2"))
      file-modes)

    (method stat-flags (self)
      (doc "The stat mode-flag table: an alist mapping each symbolic `S_*` name
            to its numeric Linux value, for decoding a stat result's st_mode
            (the ifmt bits select the file type; the rest are permission and
            set-id/sticky bits)."
        (returns LIST "Alist of (symbol value) for: ifmt ifdir ifchr ifblk
                       ifreg ififo iflnk ifsock isuid isgid isvtx iread iwrite
                       iexec")
        (sample "(File stat-flags)" "the full (symbol value) table")
        (sample "(first (Assoc get 'ifdir (File stat-flags)))" "16384"))
      %stat-flags)

    (method open (self (param pathname STRING "File path to open")
                       (param mode ANY "Open mode -- a number (e.g. 577), one
                                        symbol from `(File file-modes)` (e.g.
                                        `'rdonly`), or a list of symbols OR'd
                                        together (e.g.
                                        `(list 'wronly 'creat 'trunc)`)")
                       . (param perm ANY "Permission bits for a newly created
                                          file when the mode includes creat;
                                          default 0644. Ignored when the file
                                          is not created."))
      (doc "Open a file, returning a file descriptor."
        (returns INTEGER "File descriptor, or negative on error")
        (sample "(File open \"/etc/hostname\" 'rdonly)" "a file descriptor opened read-only")
        (sample "(File open \"out.svg\" (list 'wronly 'creat 'trunc))" "an fd opened for writing, new file mode 0644 (577 = O_WRONLY|O_CREAT|O_TRUNC)")
        (sample "(File open \"x\" 'creat 511)" "create with mode 0777 (511)"))
      ; Always pass the 3rd open() arg: the kernel ignores it unless O_CREAT is
      ; set, so it is harmless for non-creating opens and correct for creating
      ; ones. 420 = 0644 (rw-r--r--).
      (%sys-open pathname (%mode->int mode)
                 (if (null? perm) 420 (first perm))))

    (method close (self (param fd INTEGER "File descriptor to close"))
      (doc "Close a file descriptor."
        (returns INTEGER "0 on success, negative on error")
        (sample "(File close fd)" "0"))
      (%sys-close fd))

    (method read (self (param fd INTEGER "File descriptor to read from")
                       (param buffer STRING "Buffer to read into")
                       (param size INTEGER "Maximum bytes to read"))
      (doc "Read bytes from a file descriptor into a buffer."
        (returns INTEGER "Bytes read, 0 at EOF, negative on error")
        (sample "(File read fd buf 64)" "bytes read into buf (0 at EOF)"))
      (%sys-read fd buffer size))

    (method write (self (param fd INTEGER "File descriptor to write to")
                        (param buffer STRING "Data to write")
                        (param size INTEGER "Number of bytes to write"))
      (doc "Write bytes from a buffer to a file descriptor."
        (returns INTEGER "Bytes written, or negative on error")
        (sample "(File write fd \"hello\" 5)" "5"))
      (%sys-write fd buffer size))

    (method getc (self (param fd INTEGER "File descriptor to read from"))
      (doc "Read a single character from a file descriptor."
        (returns CHARACTER "Character read, or -1 at EOF")
        (sample "(File getc fd)" "the next byte as a char, or -1 at EOF"))
      (let ((buffer (str-make 1)))
        (let ((bytes-read (File read fd buffer 1)))
          (if (<= bytes-read 0)
            -1
            (Str8 ref 0 buffer)))))

    ; The seek trio (#360). Raw-layer contract like read/write: the raw
    ; syscall result comes back, negative = -errno. i386's lseek syscall
    ; takes 32-bit offsets (llseek is the 64-bit door there; not wired).
    (method %whence (self (param whence ANY "Seek origin -- symbol or number"))
      (doc "Resolve a seek origin to its POSIX `SEEK_*` value (identical across
            Linux/macOS): `'set` -> 0, `'cur` -> 1, `'end` -> 2; a number
            passes through.

            Raises a label `'type` Err on anything else -- an unknown origin
            must not reach the kernel."
        (returns INTEGER "0, 1, 2, or the number given")
        (example "(File %whence 'end)" "2")
        (example "(File %whence 7)" "7"))
      (match
        ((number? whence) whence)
        ((eq? whence 'set) 0)
        ((eq? whence 'cur) 1)
        ((eq? whence 'end) 2)
        (#t (Err raise 'type "File seek: whence must be 'set, 'cur, 'end, or a number" whence))))

    (method seek (self (param fd INTEGER "File descriptor")
                       (param offset INTEGER "Byte offset, interpreted per whence")
                       . (param whence ANY "Origin -- `'set` (absolute, the
                                            default), `'cur` (relative to the
                                            current offset), `'end` (relative
                                            to end of file); or the numeric
                                            0/1/2"))
      (doc "Reposition a file descriptor's read/write offset (lseek). Seeking
            past end of file is allowed; a later write there leaves a hole that
            reads back as zero bytes."
        (returns INTEGER "The new offset from the start of the file, or
                          negative on error")
        (sample "(File seek fd 16)" "16 -- absolute seek")
        (sample "(File seek fd 0 'end)" "the file's size, with the offset now at end")
        (sample "(File seek fd -1 'cur)" "steps the offset back one byte"))
      (%sys-lseek fd offset
                  (File %whence (if (null? whence) 'set (first whence)))))

    (method tell (self (param fd INTEGER "File descriptor"))
      (doc "The file descriptor's current offset -- (File seek fd 0 'cur)."
        (returns INTEGER "Current offset from the start of the file, or
                          negative on error")
        (sample "(File tell fd)" "the current offset"))
      (File seek fd 0 'cur))

    (method truncate (self (param fd INTEGER "File descriptor, opened writable")
                           . (param size INTEGER "New size in bytes; default the
                                                  current offset"))
      (doc "Truncate (or extend) the open file to size bytes (ftruncate). The
            offset does not move -- seek explicitly if it now lies past the
            end."
        (returns INTEGER "0 on success, negative on error")
        (sample "(File truncate fd 3)" "0 -- the file is now 3 bytes")
        (sample "(File truncate fd)" "0 -- cut at the current offset"))
      (%sys-ftruncate fd
                      (if (null? size) (File tell fd) (first size))))

    ; ======================================================================
    ; The ergonomic profile (#22): whole-file and filesystem operations that
    ; RAISE a label 'io Err (via Err from-errno, #20) instead of returning
    ; the raw layer's negative -errno.  The five raw ops above keep their
    ; documented raw contract (absence-model rule 5).
    ; ======================================================================

    (method stat (self (param path STRING "Path to stat"))
      (doc "File metadata as an alist: ((size . BYTES) (mode . RAW)
            (file-type . SYM) (mtime . UNIX-SECONDS) (atime . UNIX-SECONDS)
            (uid . N) (gid . N) (nlink . N)). file-type is one of
            `'file 'dir 'link 'char 'block 'fifo 'socket` (from the S_IFMT
            bits).

            Raises a label `'io` Err on failure."
        (returns ALIST "((size . N) (mode . M) (file-type . K) (mtime . T)
                        (atime . T) (uid . U) (gid . G) (nlink . L))")
        (sample "(File stat \"lib/x.x\")" "((size . 461) (mode . 33188) (file-type . file) (mtime . 1752861000) (atime . 1752861000) (uid . 501) (gid . 20) (nlink . 1))"))
      (%fs-path path "File stat")
      (def buf (str-make 160))
      (def r (%sys-stat path buf))
      (when (< r 0) (error (Err from-errno (%fs-errno r) 'stat path)))
      (%stat-decode buf))

    (method exists? (self (param path STRING "Path to test"))
      (doc "Does path name an existing filesystem entry? (Any file type --
            file, directory, link target...)"
        (returns BOOL "True when stat succeeds")
        (note "Deliberately duplicated across layers with `(Sys file-exists?)`
               (#361): that access(2) door is what boot/module.x can reach
               before this module loads. Post-boot file work belongs here.")
        (sample "(File exists? \"lib/x.x\")" "#t"))
      ; stat(2) answers 0 on success; a miss needs no Err built and caught
      (match
        ((str? path) (= (%sys-stat path (str-make 160)) 0))
        (#t #f)))

    (method type (self (param path ANY "Path to look at, symlinks followed"))
      (doc "The file type of what path names:
            `'file 'dir 'link 'char 'block 'fifo 'socket`, as `(File stat)`
            gives it under file-type -- or nil when nothing is there or path is
            not a string. Never raises."
        (returns ANY "A file-type symbol, or nil")
        (note "`(File stat)` decodes the whole record and raises a label `'io`
               Err for a path that is not there; this reads the mode alone and
               answers nil, for the callers that ask only what kind of thing a
               path is -- a shell's `test -e`, -f and -d.")
        (sample "(File type \"lib\")" "dir")
        (sample "(File type \"no/such/path\")" "()"))
      (match
        ((str? path) (%stat-type %sys-stat path))
        (#t ())))

    (method ltype (self (param path ANY "Path to look at, symlinks NOT followed"))
      (doc "The file type of path itself, as `(File type)` answers it, but a
            symbolic link reports `'link` instead of its target's type -- nil
            when nothing is there or path is not a string. Never raises."
        (returns ANY "A file-type symbol, or nil")
        (note "`(File type)` is to `(File stat)` what this is to
               `(File lstat)`: a shell's `test -L` and -h.")
        (sample "(File ltype \"some-symlink\")" "link")
        (sample "(File ltype \"no/such/path\")" "()"))
      (match
        ((str? path) (%stat-type %sys-lstat path))
        (#t ())))

    (method read-all (self (param path STRING "File to read"))
      (doc "The whole file as one string (stat for the size, one read). Raises
            a label `'io` Err on open/read failure."
        (returns STRING "The file's bytes")
        (sample "(File read-all \"/etc/hostname\")" "the file's contents as a string"))
      (%fs-path path "File read-all")
      (def size (Assoc get 'size (File stat path)))
      (def fd (File open path 'rdonly))
      (when (< fd 0) (error (Err from-errno (%fs-errno fd) 'open path)))
      (def buf (str-make size))
      (def n (File read fd buf size))
      (def en (if (< n 0) (%fs-errno n) ()))  ; before close clobbers errno
      (File close fd)
      (when (< n 0) (error (Err from-errno en 'read path)))
      (if (= n size) buf (Str8 sub 0 n buf)))

    (method write-all (self (param path STRING "File to write (created/truncated)")
                       (param s STRING "Contents"))
      (doc "Write s as the entire contents of path (create or truncate, mode
            0644). Raises a label `'io` Err on failure; returns the byte count
            written."
        (returns INTEGER "Bytes written")
        (sample "(File write-all \"out.txt\" \"hi\\n\")" "3"))
      (%fs-path path "File write-all")
      (unless (str? s) (Err raise 'type "File write-all: contents must be a string" ()))
      ; symbolic modes: the O_* numbers differ per OS (file-modes is per-OS)
      (def fd (File open path (list 'wronly 'creat 'trunc) 420))
      (when (< fd 0) (error (Err from-errno (%fs-errno fd) 'open path)))
      (def n (File write fd s (Str8 length s)))
      (def en (if (< n 0) (%fs-errno n) ()))  ; before close clobbers errno
      (File close fd)
      (when (< n 0) (error (Err from-errno en 'write path)))
      n)

    (method read-lines (self (param path STRING "File to read"))
      (doc "The file as a list of lines (split on newline; a trailing final
            newline yields no empty last line)."
        (returns LIST "List of line strings")
        (sample "(File read-lines \"/etc/hosts\")" "(\"127.0.0.1 localhost\" ...)"))
      (%fs-path path "File read-lines")
      (def s (File read-all path))
      (def all (Str8 split "\n" s))
      (if (null? all) all
        (let ((lastc (List last all)))
          (if (str=? lastc "") (List init all) all))))

    (method list-dir (self (param path STRING "Directory to list"))
      (doc "The directory's entry names as a list of strings, `'.'` and `'..'`
            excluded. Per-OS dirent decoding over getdents64 (Linux) /
            getdirentries64 (Darwin). Raises a label `'io` Err on failure."
        (returns LIST "Entry-name strings")
        (sample "(File list-dir \"lib\")" "(\"x-core.x\" \"x.x\" ...)"))
      (%fs-path path "File list-dir")
      (def fd (%sys-open path %o-rdonly 420))
      (match
        ((int< fd 0) (error (Err from-errno (%fs-errno fd) 'open path)))
        (#t ()))
      (def names (%dir-batches fd (str-make 4096) (str-make 8) path ()))
      (%sys-close fd)
      (%drop-dots names ()))

    (method mkdir (self (param path STRING "Directory to create")
                        . (param perm INTEGER "Permission bits; default 0755"))
      (doc "Create a directory (default mode 0755). Raises a label `'io` Err on
            failure; returns nil."
        (returns ANY "nil")
        (sample "(File mkdir \"build/out\")" "creates the directory"))
      (%fs-path path "File mkdir")
      (def r (%sys-mkdir path (if (null? perm) 493 (first perm))))
      (when (< r 0) (error (Err from-errno (%fs-errno r) 'mkdir path)))
      ())

    (method unlink (self (param path STRING "File to remove"))
      (doc "Remove a file (not a directory -- see `rmdir`). Raises a label
            `'io` Err on failure; returns nil."
        (returns ANY "nil")
        (sample "(File unlink \"out.txt\")" "removes the file"))
      (%fs-path path "File unlink")
      (def r (%sys-unlink path))
      (when (< r 0) (error (Err from-errno (%fs-errno r) 'unlink path)))
      ())

    (method rmdir (self (param path STRING "Empty directory to remove"))
      (doc "Remove an empty directory. Raises a label 'io Err on failure; returns nil."
        (returns ANY "nil")
        (sample "(File rmdir \"build/out\")" "removes the directory"))
      (%fs-path path "File rmdir")
      (def r (%sys-rmdir path))
      (when (< r 0) (error (Err from-errno (%fs-errno r) 'rmdir path)))
      ())

    (method rename (self (param from STRING "Existing path")
                         (param to STRING "New path"))
      (doc "Rename/move a filesystem entry. Raises a label `'io` Err on
            failure; returns nil."
        (returns ANY "nil")
        (sample "(File rename \"a.txt\" \"b.txt\")" "moves a.txt to b.txt"))
      (%fs-path from "File rename")
      (%fs-path to "File rename")
      (def r (%sys-rename from to))
      (when (< r 0) (error (Err from-errno (%fs-errno r) 'rename (list from to))))
      ())

    ; --- The metadata doors ---
    ;
    ; A tool profile needs more of the filesystem than reading and writing:
    ; chmod(1) and install -m want the mode, ln(1) wants both link
    ; calls, readlink(1) and realpath(1) want the target, touch(1) wants
    ; the timestamps, and df(1) wants the mount's block counts.  All six
    ; are syscalls the platform table already names.

    (method chmod (self (param path STRING "Path whose mode to set")
                        (param mode INTEGER "Permission bits, e.g. 420 for 0644"))
      (doc "Set a path's permission bits (chmod). Raises a label `'io` Err on
            failure; returns nil."
        (returns ANY "nil")
        (sample "(File chmod \"run.sh\" 493)" "makes it 0755"))
      (%fs-path path "File chmod")
      (def r (%sys-chmod path mode))
      (when (< r 0) (error (Err from-errno (%fs-errno r) 'chmod path)))
      ())

    (method chown (self (param path STRING "Path whose owner to set")
                        (param uid INTEGER "Owning user id, or -1 to leave it")
                        (param gid INTEGER "Owning group id, or -1 to leave it"))
      (doc "Set a path's owning user and group (chown). Either id may be -1 to
            leave that half alone. Raises a label `'io` Err on failure; returns
            nil."
        (returns ANY "nil")
        (sample "(File chown \"out.txt\" 501 20)" "sets both")
        (sample "(File chown \"out.txt\" -1 20)" "sets only the group"))
      (%fs-path path "File chown")
      (def r (%sys-chown path uid gid))
      (when (< r 0) (error (Err from-errno (%fs-errno r) 'chown path)))
      ())

    (method link (self (param target STRING "Existing path")
                       (param path STRING "New name for it"))
      (doc "Create a hard link: a second directory entry for the SAME inode, so
            both names share the file's bytes and it survives until the last
            one goes. Raises a label `'io` Err on failure; returns nil."
        (returns ANY "nil")
        (sample "(File link \"a.txt\" \"b.txt\")" "b.txt is now a.txt"))
      (%fs-path target "File link")
      (%fs-path path "File link")
      (def r (%sys-link target path))
      (when (< r 0) (error (Err from-errno (%fs-errno r) 'link (list target path))))
      ())

    (method symlink (self (param target STRING "What the link should point at")
                          (param path STRING "The link to create"))
      (doc "Create a symbolic link at path pointing at target. The target is
            stored as WRITTEN and is never resolved here, so it need not exist.
            Raises a label `'io` Err on failure; returns nil."
        (returns ANY "nil")
        (sample "(File symlink \"../lib/x.x\" \"here.x\")" "creates the link"))
      (%fs-path target "File symlink")
      (%fs-path path "File symlink")
      (def r (%sys-symlink target path))
      (when (< r 0) (error (Err from-errno (%fs-errno r) 'symlink (list target path))))
      ())

    (method readlink (self (param path STRING "Symbolic link to read"))
      (doc "The text a symbolic link holds, exactly as it was written --
            relative targets come back relative. Raises a label `'io` Err when
            the path is not a link."
        (returns STRING "The link's target")
        (sample "(File readlink \"here.x\")" "\"../lib/x.x\""))
      (%fs-path path "File readlink")
      (def buf (str-make 4096))
      (def n (%sys-readlink path buf 4096))
      (when (< n 0) (error (Err from-errno (%fs-errno n) 'readlink path)))
      ; readlink does NOT terminate what it writes; the length is the answer
      (Str8 sub 0 n buf))

    (method utimes (self (param path STRING "Path to stamp"))
      (doc "Set a path's access and modification times to the current clock
            (utimes with a null times pointer) -- what touch(1) means for a
            file that already exists.

            Raises a label `'io` Err on failure; returns nil."
        (returns ANY "nil")
        (note "Given times are (File set-times path atime mtime).")
        (sample "(File utimes \"out.txt\")" "bumps both stamps to now"))
      (%fs-path path "File utimes")
      (def r (%sys-utimes path ()))
      (when (< r 0) (error (Err from-errno (%fs-errno r) 'utimes path)))
      ())

    (method set-times (self (param path STRING "Path to stamp")
                       (param atime INTEGER "Access time, seconds since the epoch")
                       (param mtime INTEGER "Modification time, seconds since
                                             the epoch"))
      (doc "Set a path's access and modification times to given whole seconds
            (utimes with a pair of timevals) -- what `touch -d` and `cp -p`
            mean. Raises a label `'io` Err on failure; returns nil."
        (returns ANY "nil")
        (note "Each time is a word of seconds then a zero word: a timeval's
               microseconds, or a timespec's nanoseconds where the platform
               stands utimensat in for utimes, which is why whole seconds are
               the door.")
        (sample "(File set-times \"out.txt\" 1700000000 1700000000)" "stamps both to 2023-11-14T22:13:20Z"))
      (%fs-path path "File set-times")
      (def times (str-make 32))
      (def p ((prim-ref 'str '->ptr) times))
      (def set-word (prim-ref 'ptr 'set-word!))
      (def w %word-size)
      (set-word p 0 atime) (set-word p w 0)
      (set-word p (* 2 w) mtime) (set-word p (* 3 w) 0)
      (def r (%sys-utimes path times))
      (when (< r 0) (error (Err from-errno (%fs-errno r) 'set-times path)))
      ())

    (method mkfifo (self (param path STRING "FIFO to create")
                    . (param perm INTEGER "Permission bits; default 0644"))
      (doc "Create a named pipe (mknod with the S_IFIFO bit). Raises a label
            `'io` Err on failure; returns nil."
        (returns ANY "nil")
        (sample "(File mkfifo \"work.pipe\")" "creates the FIFO"))
      (%fs-path path "File mkfifo")
      ; S_IFIFO is 0010000; mknod's device argument is unused for a FIFO
      (def r (%sys-mknod path
               (| 4096 (if (null? perm) 420 (first perm))) 0))
      (when (< r 0) (error (Err from-errno (%fs-errno r) 'mkfifo path)))
      ())

    (method statfs (self (param path STRING "Any path on the filesystem to measure"))
      (doc "The filesystem holding path, as an alist: ((bsize . BYTES)
            (blocks . N) (bfree . N) (bavail . N) (files . N) (ffree . N)).

            Multiply a block count by bsize for bytes. Raises a label `'io` Err
            on failure."
        (returns ALIST "((bsize . B) (blocks . N) (bfree . N) (bavail . N)
                        (files . N) (ffree . N))")
        (sample "(File statfs \"/\")" "((bsize . 4096) (blocks . 242837545) ...)"))
      (%fs-path path "File statfs")
      ; Darwin's struct carries two 1024-byte mount names after the counts
      (def buf (str-make 2304))
      (def r (%sys-statfs path buf))
      (when (< r 0) (error (Err from-errno (%fs-errno r) 'statfs path)))
      ; The field spec per platform: Darwin's f_bsize is a u32 leading the
      ; struct, 64-bit Linux's is the second of eleven longs, and 32-bit
      ; arm's statfs64 (the call statfs stands in for there) has a u32
      ; type and bsize before 64-bit counts.  Only the block and inode
      ; counts are decoded -- Darwin puts two 1024-byte mount names after
      ; them.
      (Struct unpack
        (match
          (os-darwin?
            (list (list 'bsize 'u32) (list 'iosize 'i32)
                  (list 'blocks 'u64) (list 'bfree 'u64) (list 'bavail 'u64)
                  (list 'files 'u64) (list 'ffree 'u64)))
          (arch-arm?
            (list (list 'pad 4) (list 'bsize 'u32)
                  (list 'blocks 'u64) (list 'bfree 'u64) (list 'bavail 'u64)
                  (list 'files 'u64) (list 'ffree 'u64)))
          (#t
            (list (list 'pad 8) (list 'bsize 'i64)
                  (list 'blocks 'u64) (list 'bfree 'u64) (list 'bavail 'u64)
                  (list 'files 'u64) (list 'ffree 'u64))))
        buf))

    ; --- The coverage tail (#364) ---

    (method lstat (self (param path STRING "Path to stat, symlinks NOT followed"))
      (doc "File metadata like `(File stat)`, but a symbolic link reports
            itself (file-type `'link`) instead of its target -- the door
            `(File walk)` uses to avoid following link cycles.

            Raises a label `'io` Err on failure."
        (returns ALIST "((size . N) (mode . M) (file-type . K) (mtime . T)
                        (atime . T) (uid . U) (gid . G) (nlink . L))")
        (sample "(File lstat \"some-symlink\")" "((size . 11) (mode . 41453) (file-type . link) (mtime . ...) (atime . ...) (uid . ...) (gid . ...) (nlink . 1))"))
      (%fs-path path "File lstat")
      (def buf (str-make 160))
      (def r (%sys-lstat path buf))
      (when (< r 0) (error (Err from-errno (%fs-errno r) 'lstat path)))
      (%stat-decode buf))

    (method copy (self (param from STRING "Source file")
                       (param to STRING "Destination (created/truncated, mode
                                         0644)"))
      (doc "Copy a file's bytes, binary-safe: a 64KB fd-level read/write loop
            driven by the raw byte counts, never by string length (a string's
            observable bytes end at the first NUL, so `read-all->write-all`
            corrupts binary).

            Raises a label `'io` Err on failure; returns the byte count copied."
        (returns INTEGER "Bytes copied")
        (sample "(File copy \"a.bin\" \"b.bin\")" "1048576"))
      (%fs-path from "File copy")
      (%fs-path to "File copy")
      (def in (File open from 'rdonly))
      (when (< in 0) (error (Err from-errno (%fs-errno in) 'open from)))
      (def out (File open to (list 'wronly 'creat 'trunc) 420))
      (when (< out 0)
        (let ((en (%fs-errno out)))
          (File close in)
          (error (Err from-errno en 'open to))))
      (def buf (str-make 65536))
      (def %die (fn (_ r op path)
        (let ((en (%fs-errno r)))
          (File close in)
          (File close out)
          (error (Err from-errno en op path)))))
      (def total
        (let go ((acc 0))
          (let ((n (File read in buf 65536)))
            (match
              ((< n 0) (%die n 'read from))
              ((= n 0) acc)
              (#t (let ((w (File write out buf n)))
                    (match
                      ((< w 0) (%die w 'write to))
                      ; the raw write contract can return short; refuse the
                      ; partial copy loudly rather than looping into it
                      ((< w n) (%die -5 'write to))            ; -EIO
                      (#t (go (+ acc n))))))))))
      (File close in)
      (File close out)
      total)

    (method temp (self . (param prefix STRING "Path prefix for the new file;
                                               default \"/tmp/x-\""))
      (doc "Create a fresh temporary file that did not exist before the call:
            `O_CREAT|O_EXCL|O_RDWR`, mode 0600, name = prefix + random suffix
            (bytes from /dev/urandom), retrying on collision.

            Returns `(fd . path)`; closing and unlinking are the caller's."
        (returns PAIR "(open-fd . path)")
        (sample "(File temp)" "(5 . \"/tmp/x-k29vq1x0\")")
        (sample "(File temp \"/tmp/build-\")" "(6 . \"/tmp/build-8shd02mm\")"))
      (def base (if (null? prefix) "/tmp/x-" (first prefix)))
      (def %rand-name (fn (_)
        ; 8 suffix chars from /dev/urandom, mapped into [a-z0-9]
        (def rfd (File open "/dev/urandom" 'rdonly))
        (when (< rfd 0) (error (Err from-errno (%fs-errno rfd) 'open "/dev/urandom")))
        (def rbuf (str-make 8))
        (def got (File read rfd rbuf 8))
        (File close rfd)
        (when (< got 8) (error (Err from-errno -5 'read "/dev/urandom")))
        (let go ((i 0) (acc ()))
          (if (= i 8) (bytes->str (%reverse acc))
            (let ((v (% (char->int (str-byte-ref rbuf i)) 36)))
              (go (+ i 1) (pair (if (< v 26) (+ 97 v) (+ 22 v)) acc)))))))
      (let attempt ((left 16))
        (when (= left 0)
          (Err raise 'io "File temp: could not create a fresh name (16 collisions)" base))
        (let ((path (Str8 append base (%rand-name))))
          (let ((fd (File open path (list 'rdwr 'creat 'excl) 384)))
            (if (< fd 0) (attempt (- left 1)) (pair fd path))))))

    (method walk (self (param path STRING "Directory to walk"))
      (doc "Every non-directory entry under path, recursively, as paths
            RELATIVE to path (files, links, sockets, fifos alike -- filter on
            `(File lstat)` file-type for finer policy).

            Recursion decisions ride lstat, so a symlinked directory is
            REPORTED as its link, never followed (no cycle risk). Order follows
            the directory tables; treat it as unspecified. Raises a label `'io`
            Err on failure."
        (returns LIST "Relative path strings")
        (sample "(File walk \"lib/x/num\")" "(\"bigint.x\" \"complex.x\" ...)"))
      (%fs-path path "File walk")
      (let go ((rel "") (names (File list-dir path)) (acc ()))
        (match
          ((null? names) acc)
          (#t
            (let ((name (first names)))
              (let ((r (if (str=? rel "") name (Str8 append rel "/" name))))
                (let ((file-type (Assoc get 'file-type (File lstat (Str8 append path "/" r)))))
                  (match
                    ((eq? file-type 'dir)
                      (go rel (rest names)
                          (go r (File list-dir (Str8 append path "/" r)) acc)))
                    (#t (go rel (rest names) (pair r acc)))))))))))))

(doc (provide x/sys/file File)
  (note "Imports x/platform/syscall for syscall-door; read buffers come from
         the `(str make)` core primitive, so File runs under plain x-core. Call
         `(File file-modes)` / `(File stat-flags)` for the symbolic flag
         tables.")
  (example "(File %whence 'cur)" "1")
  (sample "(File read-all \"notes.txt\")" "the file's contents as a string")
  "File I/O via POSIX syscalls, homed on the File class.")
