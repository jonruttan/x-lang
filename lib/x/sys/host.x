; host.x -- Host: what the running kernel reports about the machine
;
; Boot time, load, memory, CPU time, the system-wide counters, disk,
; network and interrupt totals, the process table and the logged-in users,
; as records that read the same on Linux and Darwin.  Programs such as
; uptime, free, ps, top, vmstat and iostat format these and never ask which
; kernel answered.
;
; Linux reads what BusyBox reads: sysinfo(2) for uptime, load and the
; memory totals; /proc/meminfo for cached, reclaimable and available;
; /proc/stat for CPU time, the boot time and the event counts; /proc/vmstat
; for paging; /proc/loadavg for the run queue; /proc/diskstats,
; /proc/net/dev, /proc/interrupts and /proc/softirqs for the devices;
; /proc/PID/stat for a process, /proc/PID/task for its threads,
; /proc/PID/smaps for its mappings and /proc/PID/fd for its open files.
; Darwin reads sysctl (kern.boottime, vm.loadavg, hw.memsize, vm.swapusage,
; kern.proc.all, kern.procargs2, NET_RT_IFLIST2), the Mach host and
; processor statistics, IOKit's block storage statistics, proc_pidinfo and
; proc_pidfdinfo, all through the dlopen FFI.  Both read utmpx through
; libc's getutxent, as BusyBox does.
;
; A record is an alist keyed by symbols.  A field the kernel does not
; report, or will not report to this user, is nil: Darwin refuses another
; user's process memory and CPU time without root, which is why its
; ps and top are setuid.
;
; Times of day are unix seconds; CPU times are nanoseconds; sizes are
; bytes.
;
; Two static fields choose the source: `source` ('linux or 'darwin; nil
; means this kernel's) and `proc-root` (the /proc the Linux reader opens).
; A spec points them at a fixture tree to run the Linux reader anywhere.

(module x/sys/host)
(import x/type/class)
(import x/core/list)
(import x/sys/posix)
(import x/sys/file)
(import x/num/float)
(import x/codec/struct)
(import x/platform/syscall stat-layout)
(import x/core/doors int+ int- int* int< int= str-make str-append str-byte-ref str-byte-len str-byte-sub image-recache-hook!)
; CPU times are nanoseconds and byte totals pass 2^31 within seconds of
; boot: on a 4-byte word they are bigints, which the tower's * and + make
; once bigint is loaded.  An 8-byte word holds them all.
(when (< %word-size 8) (import x/num/bigint))

; --- reading /proc text ---------------------------------------------------
;
; A process record reads two files and dozens of numbers, for every
; process, every sample.  These are plain functions over the doors, every
; closure made once here: a class dispatch, a Str8 call or a closure made
; per call costs thousands of objects, and the tower's comparisons and
; arithmetic allocate on every digit.

; A 4-byte word's counters pass it: there the sums are the tower's, with
; bigint loaded.
(def %wide? (int= %word-size 8))
(def %acc+ (if %wide? int+ +))
(def %acc* (if %wide? int* *))

(def %digit-at? (fn (_ s j n) (if (int< j n) (if (int< 47 (str-byte-ref s j)) (int< (str-byte-ref s j) 58) #f) #f)))

; The digits from byte j onto acc: (value . the byte after them).
(def %digits
  (fn (self s j n acc)
    (if (%digit-at? s j n) (self s (int+ j 1) n (%acc+ (%acc* acc 10) (int- (str-byte-ref s j) 48))) (pair acc j))))

(def %negated (fn (_ r) (pair (if %wide? (int- 0 (first r)) (- 0 (first r))) (rest r))))

; The decimal at byte i of s, before byte n: (value . the byte after its
; digits), or nil when no digit is there.  A leading - negates it.
(def %number-at
  (fn (_ s i n)
    (match
      ((%digit-at? s i n) (%digits s i n 0))
      ((if (int< i n) (if (int= (str-byte-ref s i) 45) (%digit-at? s (int+ i 1) n) #f) #f)
        (%negated (%digits s (int+ i 1) n 0)))
      (#t ()))))

; The first byte at or after i, before n, that is not a space or a tab.
(def %past-blanks
  (fn (self s i n)
    (if (if (int< i n) (if (int= (str-byte-ref s i) 32) #t (int= (str-byte-ref s i) 9)) #f) (self s (int+ i 1) n) i)))

(def %reverse-onto (fn (self l acc) (if (null? l) acc (self (rest l) (pair (first l) acc)))))

; A field's value as read: nil for no digits, negated for a leading -.
(def %signed (fn (_ v neg) (if (null? v) () (if neg (if %wide? (int- 0 v) (- 0 v)) v))))

; One pass over a stat line, a call a byte: k the fields still wanted, acc
; the values so far, reversed; v the field's digits so far, nil before one;
; neg its sign; at 0 between fields, 1 reading digits, 2 past them.
; match, not let, at every byte: a let costs several times a match clause.
(def %stat-scan
  (fn (self s j n k acc v neg at)
    (match
      ((if (int< j n) (if (int< 0 k) (int= (str-byte-ref s j) 10) #t) #t)
        (%reverse-onto (if (if (int= at 0) #t (int< k 1)) acc (pair (%signed v neg) acc)) ()))
      ((int= (str-byte-ref s j) 32)
        (if (int= at 0) (self s (int+ j 1) n k acc () #f 0)
          (self s (int+ j 1) n (int- k 1) (pair (%signed v neg) acc) () #f 0)))
      ((%digit-at? s j n)
        (if (int= at 2) (self s (int+ j 1) n k acc v neg 2)
          (self s (int+ j 1) n k acc (%acc+ (%acc* (if (null? v) 0 v) 10) (int- (str-byte-ref s j) 48)) neg 1)))
      ((if (int= (str-byte-ref s j) 45) (int= at 0) #f) (self s (int+ j 1) n k acc () #t 1))
      (#t (self s (int+ j 1) n k acc v neg 2)))))

; The first k fields of a /proc stat line from byte i, before n or its
; newline, as the integers each one spells, nil for a field that spells
; none (the state letter).  A field is read up to its first byte that is
; not a digit, as %int reads one.
(def %stat-numbers (fn (_ s i n k) (%stat-scan s i n k () () #f 0)))

(def %same-at
  (fn (self key s at j m)
    (if (int= j m) #t (if (int= (str-byte-ref s (int+ at j)) (str-byte-ref key j)) (self key s at (int+ j 1) m) #f))))
; the first byte compared here, the rest only where it matches
(def %index-walk
  (fn (self key b s at last m)
    (if (int< last at) ()
      (if (if (int= (str-byte-ref s at) b) (%same-at key s at 1 m) #f) at (self key b s (int+ at 1) last m)))))

; The byte index of key in s, before n, at or after i; nil when absent.
(def %bytes-index
  (fn (_ key s i n) (let ((m (str-byte-len key))) (%index-walk key (str-byte-ref key 0) s i (int- n m) m))))

; The last byte index of the byte b in s, before n; nil when absent.
(def %byte-last
  (fn (self s b i) (if (int< i 1) () (if (int= (str-byte-ref s (int- i 1)) b) (int- i 1) (self s b (int- i 1))))))

; The device and inode of a stat, cut from the platform's layout as File
; stat's fields are (x/sys/file): the two kept, everything before and between
; them a pad, and the reader compiled once.
(def %dev-ino-fields
  (let go ((rows stat-layout) (gap 0) (acc ()))
    (match
      ((null? rows) (List reverse acc))
      ((or (eq? (first (first rows)) (lit dev)) (eq? (first (first rows)) (lit ino)))
        (go (rest rows) 0 (pair (first rows) (if (> gap 0) (pair (list (lit pad) gap) acc) acc))))
      (#t (go (rest rows) (+ gap (Struct length (list (first rows)))) acc)))))
(def %dev-ino-read (Struct reader %dev-ino-fields))

; The uid's and the gid's (name offset reader) in the platform's struct
; stat: a process's owner is two reads at their offsets, not a record.
(def %stat-owner
  (let ((fs (Struct %fields (Struct %plan stat-layout))))
    (pair (List find (fn (_ f) (eq? (first f) (lit uid))) fs)
          (List find (fn (_ f) (eq? (first f) (lit gid))) fs))))

; The stat call, resolved once: syscall-door searches the platform's table,
; and holders stats every link and descriptor of every process.
(def %stat-door (syscall-door (if os-darwin? (lit stat64) (lit stat))))

; --- a process's record from /proc ------------------------------------------
;
; The bodies of Host %read, %owner, %real-ids and %linux-record-at, as plain
; functions, so a walk over every process pays no dispatch per record.

(def %read-parts
  (fn (self fd buf acc)
    (let ((n (File read fd buf 4096)))
      (if (> n 0) (self fd buf (pair (str-byte-sub buf 0 n) acc)) acc))))

; A /proc file whole, or nil when it cannot be opened.
(def %proc-read
  (fn (_ path)
    (let ((fd (File open path (lit rdonly))))
      (if (< fd 0) ()
        (let ((parts (%read-parts fd (str-make 4096) ())))
          (File close fd)
          ; a process's stat and status files come in one read
          (match
            ((null? parts) "")
            ((null? (rest parts)) (first parts))
            (#t (Str8 join "" (%reverse-onto parts ())))))))))

; The uid and gid owning a path, or nil when it will not stat.
(def %proc-owner
  (fn (_ path)
    (let ((b (str-make 160)))
      (if (< (%stat-door path b) 0) ()
        (pair ((first (rest (rest (first %stat-owner)))) b (first (rest (first %stat-owner))))
              ((first (rest (rest (rest %stat-owner)))) b (first (rest (rest %stat-owner)))))))))

; The first number past the key found at byte k of s, before n.
(def %number-past
  (fn (_ key s k n)
    (let ((r (%number-at s (%past-blanks s (int+ k (str-byte-len key)) n) n)))
      (if (null? r) () (first r)))))

; The real uid and gid from a /proc/PID/status, found in place, not by
; splitting the file into lines: Uid: and Gid: are never the first line,
; and Gid: is looked for from Uid:, the line before it.
(def %proc-real-ids
  (fn (_ dir)
    (let ((s (%proc-read (str-append dir "/status"))))
      (if (null? s) ()
        (let ((n (str-byte-len s)))
          (let ((ku (%bytes-index "\nUid:" s 0 n)))
            (let ((kg (if (null? ku) () (%bytes-index "\nGid:" s ku n))))
              (if (null? kg) ()
                (let ((u (%number-past "\nUid:" s ku n)) (g (%number-past "\nGid:" s kg n)))
                  (if (if (null? u) #t (null? g)) () (pair u g)))))))))))

; Where a stat line's comm ends: the last ) a comm's length can reach past
; the ( at open, the kernel keeping a comm to 15 bytes.
(def %comm-close
  (fn (_ s open n) (%byte-last s 41 (if (int< (int+ open 17) n) (int+ open 17) n))))

(def %nth (fn (self i l) (if (null? l) () (if (int= i 0) (first l) (self (int- i 1) (rest l))))))
(def %no-tty? (fn (_ t) (if (null? t) #t (= t 0))))

; The record of a /proc/PID or /proc/PID/task/TID directory, or nil when it
; is gone; HZ and PAGE are the clock ticks a second and the page size.
(def %proc-record
  (fn (_ btime hz page dir id)
    (let ((s (%proc-read (str-append dir "/stat"))))
      (let ((n (if (null? s) 0 (str-byte-len s))))
        (let ((open (if (null? s) () (%bytes-index "(" s 0 n))))
          (let ((close (if (null? open) () (%comm-close s open n))))
            (if (if (null? close) #t (int< close open)) ()
              (let ((from (%past-blanks s (int+ close 1) n)))
                ; the fields after comm, the state letter (nil here) first,
                ; to the processor, field 39 of the line and the last read
                (let ((f (%stat-numbers s from n 37)))
                  (let ((tty (%nth 4 f)) (start (%nth 19 f)) (rss (%nth 21 f))
                        (ut (%nth 11 f)) (st (%nth 12 f))
                        (owner (%proc-owner dir)) (real (%proc-real-ids dir)))
                    (list (pair (lit pid) id)
                          (pair (lit ppid) (%nth 1 f))
                          (pair (lit pgid) (%nth 2 f))
                          (pair (lit sid) (%nth 3 f))
                          (pair (lit uid) (if (null? owner) () (first owner)))
                          (pair (lit gid) (if (null? owner) () (rest owner)))
                          (pair (lit ruid) (if (null? real) () (first real)))
                          (pair (lit rgid) (if (null? real) () (rest real)))
                          (pair (lit state) (if (int< from n) (str-byte-sub s from 1) ()))
                          (pair (lit comm) (str-byte-sub s (int+ open 1) (int- close (int+ open 1))))
                          (pair (lit tty) (if (%no-tty? tty) () tty))
                          ; tty_nr: the major in bits 8-19, the minor in 0-7 and 20-31
                          (pair (lit tty-major) (if (%no-tty? tty) () (& (>> tty 8) 4095)))
                          (pair (lit tty-minor) (if (%no-tty? tty) () (| (& tty 255) (& (>> tty 12) 1048320))))
                          (pair (lit nice) (%nth 16 f))
                          (pair (lit start) (if (null? start) () (+ btime (/ start hz))))
                          (pair (lit threads) (%nth 17 f))
                          (pair (lit vsz) (%nth 20 f))
                          (pair (lit rss) (if (null? rss) () (* rss page)))
                          (pair (lit utime) (if (null? ut) () (/ (* ut 1000000000) hz)))
                          (pair (lit stime) (if (null? st) () (/ (* st 1000000000) hz)))
                          ; field 39, past rss and fourteen more, as BusyBox's top reads it
                          (pair (lit processor) (%nth 36 f)))))))))))))

(def-class Host ()
  (doc "The machine as the kernel reports it: boot time, load, memory, CPU
        time, system-wide counters, disk, network and interrupt totals,
        processes and logged-in users, the same records on Linux and Darwin."
    (note "A field the kernel does not report is nil. Darwin reports another
           user's process memory and CPU time only to root.")
    (see boot-time) (see load) (see tasks) (see memory) (see cpu) (see cpus) (see counters) (see disks) (see interfaces) (see interrupts) (see processes) (see process) (see args) (see exe) (see threads) (see maps) (see regions) (see files) (see holders) (see utmp) (see users)
    (example "(List length (Host load))" "3")
    (sample "(Assoc get 'comm (Host process (Sys getpid)))" "\"x-bin\""))
  (static
    (source    ()      "'linux or 'darwin: which reader answers; nil means this kernel's")
    (proc-root "/proc" "The /proc tree the Linux reader opens")
    (types     ()      "The STRING, POINTER and INTEGER type handles, once %types has looked them up")
    (hz        ()      "Clock ticks a second, once %hz has asked; cleared when an image is loaded")
    (page-size ()      "The page size, once %page-size has asked; cleared when an image is loaded")
    (ctx       ()      "What %darwin-ctx resolves, once it has; cleared when an image is loaded")

    ; --- plumbing -------------------------------------------------------------

    (method %backend (self)
      (doc "The reader that answers: the source field, or this kernel's."
        (returns SYMBOL "'linux or 'darwin")
        (example "(List includes? (Host %backend) (list 'linux 'darwin))" "#t")
        (sample "(Host %backend)" "darwin on a Mac"))
      (if (null? (Host source)) (if os-darwin? (lit darwin) (lit linux)) (Host source)))

    (method %sym (self (param name STRING "libc function name"))
      (doc "The named libc function, resolved through the process's own handle."
        (returns POINTER "The function pointer")
        (sample "(Host %sym \"getpid\")" "the address of libc's getpid, for ptr call"))
      ((prim-ref (lit ffi) (lit dlsym)) ((prim-ref (lit ffi) (lit dlopen)) () 1) name))

    (method %call (self (param name STRING "libc function name")
                      . (param argv ANY "Its arguments"))
      (doc "Call a libc function and fold its int result to a signed value."
        (returns INTEGER "The result, negative on failure")
        (example "(= (Host %call \"getpid\") (Sys getpid))" "#t"))
      (Sys %sign-fold (apply (prim-ref (lit ptr) (lit call)) (pair (Host %sym name) argv))))

    (method %buf (self (param n INTEGER "Size in bytes"))
      (doc "A GC-owned region of n bytes. Its contents are not zeroed: read
            only what a call wrote."
        (returns STRING "The region")
        (sample "(Host %buf 160)" "a 160-byte region, room for a struct stat"))
      ((prim-ref (lit str) (lit make)) n))

    (method %ptr (self (param buf STRING "A region from %buf"))
      (doc "The region's address, for a C argument."
        (returns POINTER "The address")
        (example "(Host %cstr-ptr (Host %ptr \"hi\"))" "\"hi\""))
      ((prim-ref (lit str) (lit ->ptr)) buf))

    (method %int-at (self (param buf STRING "A region")
                          (param off INTEGER "Byte offset")
                          (param n INTEGER "Width: 1, 2, 4 or 8"))
      (doc "The unsigned little-endian integer of n bytes at off."
        (returns INTEGER "The value")
        (example "(Host %int-at \"AB\" 0 2)" "16961")
        (example "(Host %int-at \"AB\" 1 1)" "66"))
      ((prim-ref (lit ptr) (lit ref)) (Host %ptr buf) off n))

    (method %signed-at (self (param buf STRING "A region")
                             (param off INTEGER "Byte offset")
                             (param n INTEGER "Width: 1, 2 or 4"))
      (doc "The two's-complement integer of n bytes at off."
        (returns INTEGER "The value")
        (example "(Host %signed-at (bytes->str (list 255 255)) 0 2)" "-1")
        (example "(Host %signed-at \"AB\" 0 2)" "16961"))
      (def v (Host %int-at buf off n))
      (def top (<< 1 (- (* 8 n) 1)))
      (if (< v top) v (- v (* 2 top))))

    (method %types (self)
      (doc "The STRING, POINTER and INTEGER type handles, looked up once: a
            `(Type named)` lookup costs tens of thousands of objects, and a C
            string is read for every argument of every process."
        (returns LIST "(STRING POINTER INTEGER)")
        (example "(List length (Host %types))" "3"))
      (when (null? (Host types))
        (Host types (list (Type named STRING) (Type named POINTER) (Type named INTEGER))))
      (Host types))

    (method %cstr-at (self (param buf STRING "A region")
                           (param off INTEGER "Byte offset")
                           (param n INTEGER "Most bytes to read"))
      (doc "The NUL-terminated string at off, at most n bytes. Read through its
            address: a region's own length stops at its first NUL, so a
            substring of it cannot reach past one."
        (returns STRING "The string")
        (example "(Host %cstr-at \"hello\" 1 3)" "\"ell\"")
        (example "(Host %cstr-at (bytes->str (list 97 98 0 99)) 0 4)" "\"ab\""))
      (def cvt (prim-ref (lit convert) (lit to)))
      (def t (Host %types))
      (def at (cvt (+ (cvt ((prim-ref (lit str) (lit ->ptr)) buf) (first (rest (rest t)))) off) (first (rest t))))
      (def s (cvt at (first t)))
      ; the primitives, not Str8: s is a C string, so its byte length is its
      ; length, and a Str8 call on it costs a hundred thousand objects
      (if (> ((prim-ref (lit str) (lit byte-len)) s) n) ((prim-ref (lit str) (lit byte-sub)) s 0 n) s))

    (method %cstr-ptr (self (param p POINTER "Address of a NUL-terminated string"))
      (doc "The C string at an address."
        (returns STRING "The string")
        (example "(Host %cstr-ptr (Host %ptr \"hi\"))" "\"hi\""))
      ((prim-ref (lit convert) (lit to)) p (first (Host %types))))
    (method %int (self (param s STRING "Decimal digits, optionally signed"))
      (doc "The integer a decimal field spells; nil when it spells none."
        (returns ANY "INTEGER, or nil")
        (example "(Host %int \"-42\")" "-42")
        (example "(null? (Host %int \"x\"))" "#t"))
      (def r (%number-at s 0 (str-byte-len s)))
      (if (null? r) () (first r)))

    (method %hex (self (param s STRING "Hexadecimal digits"))
      (doc "The integer a run of hex digits spells, read up to the first byte
            that is not one; 0 for none.

            Sixteen digits are its 64 bits, through the int doors whether or
            not the tower is loaded, so a value past the signed range, such as
            an address in the top half of the address space, is negative."
        (returns INTEGER "The value")
        (example "(Host %hex \"ff\")" "255")
        (example "(Host %hex \"1fz\")" "31"))
      (def at (prim-ref (lit str) (lit byte-ref)))
      (def n ((prim-ref (lit str) (lit byte-len)) s))
      (def i+ (prim-ref (lit int) (lit +)))
      (def i* (prim-ref (lit int) (lit *)))
      (def digit
        (fn (_ b)
          (match
            ((if (>= b 48) (<= b 57) #f) (- b 48))
            ((if (>= b 97) (<= b 102) #f) (- b 87))
            ((if (>= b 65) (<= b 70) #f) (- b 55))
            (#t ()))))
      ; a 4-byte word reads through the tower, with bigint loaded, and folds
      ; past 2^63 to the signed value an 8-byte word's wrap gives
      (def wide (= %word-size 8))
      (def a+ (if wide i+ +))
      (def a* (if wide i* *))
      (def go
        (fn (self i acc)
          (if (>= i n) acc
            (let ((d (digit (at s i))))
              (if (null? d) acc (self (+ i 1) (a+ (a* acc 16) d)))))))
      (def v (go 0 0))
      (if wide v
        (let ((top (* 65536 65536 65536 32768)))
          (if (< v top) v (- v (* top 2))))))

    (method %fold-lines (self (param path STRING "A file")
                              (param f CALLABLE "`(f line acc)` answers the next
                                                 acc; line has no newline")
                              (param init ANY "The first acc"))
      (doc "Fold f over a file's lines, read a piece at a time, so a long /proc
            file is never held whole."
        (returns ANY "The last acc, or nil when the file cannot be opened")
        (example "(Host %fold-lines \"/dev/null\" (fn (_ line n) (+ n 1)) 0)" "0")
        (example "(null? (Host %fold-lines \"/nonexistent/file\" (fn (_ line n) (+ n 1)) 0))" "#t")
        (sample "(Host %fold-lines \"/proc/stat\" (fn (_ line n) (+ n 1)) 0)" "the number of lines in /proc/stat"))
      (def fd (File open path (lit rdonly)))
      (if (< fd 0) ()
        (let ((buf (Host %buf 4096)))
          ; the lines of one piece, all but its last, which the next piece may finish
          (def most
            (fn (me ps acc) (if (null? (rest ps)) (pair (first ps) acc) (me (rest ps) (f (first ps) acc)))))
          ; carry is the start of a line the last piece cut off
          (def go
            (fn (self carry acc)
              (def n (File read fd buf 4096))
              (if (<= n 0)
                (if (str=? carry "") acc (f carry acc))
                (let ((r (most (Str8 split "\n" (Str8 append carry (Str8 sub 0 n buf))) acc)))
                  (self (first r) (rest r))))))
          (def r (go "" init))
          (File close fd)
          r)))

    (method %read (self (param path STRING "A file under /proc"))
      (doc "The whole of a /proc file, or nil when it cannot be opened. /proc
            files stat as empty, so this reads to end of file rather than
            sizing by stat. Text only: a NUL ends the string."
        (returns ANY "STRING, or nil")
        (example "(null? (Host %read \"/nonexistent/file\"))" "#t")
        (sample "(Host %read \"/proc/loadavg\")" "\"0.52 0.58 0.59 2/913 48213\\n\""))
      (%proc-read path))

    (method %fields (self (param s STRING "A line"))
      (doc "The line's fields, split on runs of spaces."
        (returns LIST "Field strings")
        (example "(Host %fields \"  cpu0  12 34 \")" "(\"cpu0\" \"12\" \"34\")"))
      (List reject (fn (_ f) (str=? f "")) (Str8 split " " s)))

    (method %line-value (self (param lines LIST "Lines of a /proc file")
                              (param key STRING "Leading word, e.g. \"btime\" or
                                                 \"Cached:\""))
      (doc "The integer after a line's leading key, or nil when no line has it."
        (returns ANY "INTEGER, or nil")
        (example "(Host %line-value (list \"cpu 1 2\" \"btime 1700000000\") \"btime\")" "1700000000")
        (example "(null? (Host %line-value (list \"cpu 1 2\") \"btime\"))" "#t"))
      (def hit (List find (fn (_ l) (Str8 starts? (Str8 append key " ") l)) lines))
      (if (null? hit) () (Host %int (first (rest (Host %fields hit))))))

    (method %lines (self (param name STRING "File under the /proc root"))
      (doc "A /proc file's lines, or nil when it cannot be read."
        (returns LIST "Line strings")
        (example "(null? (Host %lines \"no-such-file\"))" "#t")
        (sample "(first (Host %lines \"stat\"))" "\"cpu  4705 150 1120 16250 520 0 30 0 0 0\" on Linux"))
      (def s (Host %read (Str8 append (Host proc-root) "/" name)))
      (if (null? s) () (Str8 split "\n" s)))

    (method %sysconf (self (param linux INTEGER "The name's number on Linux")
                           (param darwin INTEGER "Its number on Darwin"))
      (doc "A sysconf value; the name numbers differ between the two libcs."
        (returns INTEGER "The value")
        (example "(= (Host %sysconf 30 29) (Host %page-size))" "#t")
        (sample "(Host %sysconf 84 58)" "10, the processors online"))
      (Host %call "sysconf" (if os-darwin? darwin linux)))

    (method %hz (self)
      (doc "Clock ticks a second (_SC_CLK_TCK), the unit of /proc's CPU times."
        (returns INTEGER "Ticks a second")
        (example "(< 0 (Host %hz))" "#t")
        (sample "(Host %hz)" "100"))
      (when (null? (Host hz)) (Host hz (Host %sysconf 2 3)))
      (Host hz))

    (method %ticks->ns (self (param t ANY "Clock ticks, or nil"))
      (doc "Clock ticks in nanoseconds; nil for nil, a field a short line lacks."
        (returns ANY "INTEGER nanoseconds, or nil")
        (example "(Host %ticks->ns (Host %hz))" "1000000000")
        (example "(null? (Host %ticks->ns ()))" "#t"))
      (if (null? t) () (/ (* t 1000000000) (Host %hz))))

    ; --- Linux: sysinfo(2) ----------------------------------------------------

    (method %sysinfo (self)
      (doc "struct sysinfo as an alist of the fields read here."
        (returns ALIST "uptime, three loads (scaled by 65536), memory fields in
                        units, unit")
        (sample "(Assoc get 'uptime (Host %sysinfo))" "86400, a day after boot, on Linux"))
      (def b (Host %buf 128))
      (if (< (Host %call "sysinfo" (Host %ptr b)) 0) ()
        (let ((unit (Host %int-at b 104 4)))
          (list (pair (lit uptime) (Host %int-at b 0 8))
                (pair (lit loads) (list (Host %int-at b 8 8) (Host %int-at b 16 8) (Host %int-at b 24 8)))
                (pair (lit totalram) (Host %int-at b 32 8)) (pair (lit freeram) (Host %int-at b 40 8))
                (pair (lit sharedram) (Host %int-at b 48 8)) (pair (lit bufferram) (Host %int-at b 56 8))
                (pair (lit totalswap) (Host %int-at b 64 8)) (pair (lit freeswap) (Host %int-at b 72 8))
                (pair (lit unit) (if (= unit 0) 1 unit))))))

    ; --- Darwin: sysctl -------------------------------------------------------

    (method %sysctl (self (param name STRING "A sysctl name, e.g.
                                              \"vm.loadavg\"")
                          (param n INTEGER "Buffer size"))
      (doc "The value of a sysctl name as a region, or nil when the kernel refuses."
        (returns ANY "STRING region, or nil")
        (sample "(Host %int-at (Host %sysctl \"hw.ncpu\" 4) 0 4)" "10, on Darwin"))
      (def b (Host %buf n))
      (def len (Host %buf 8))
      ((prim-ref (lit ptr) (lit set-word!)) (Host %ptr len) 0 n)
      (if (< (Host %call "sysctlbyname" name (Host %ptr b) (Host %ptr len) 0 0) 0) () b))

    (method %sysctl-size (self (param name STRING "A sysctl name"))
      (doc "How many bytes the sysctl name's value currently needs."
        (returns INTEGER "Bytes, 0 when the kernel refuses")
        (sample "(Host %sysctl-size \"vm.loadavg\")" "24, on Darwin"))
      (def len (Host %buf 8))
      (if (< (Host %call "sysctlbyname" name 0 (Host %ptr len) 0 0) 0) 0 (Host %int-at len 0 8)))

    (method %page-size (self)
      (doc "The page size (sysconf `_SC_PAGESIZE`), the unit of /proc's rss and
            of the Mach page counts."
        (returns INTEGER "Bytes")
        (example "(< 0 (Host %page-size))" "#t")
        (sample "(Host %page-size)" "16384 on Apple silicon, 4096 on most Linux machines"))
      (when (null? (Host page-size)) (Host page-size (Host %sysconf 30 29)))
      (Host page-size))

    (method %mach-ns (self (param t INTEGER "Mach absolute time units"))
      (doc "Mach time units in nanoseconds, by mach_timebase_info."
        (returns INTEGER "Nanoseconds")
        (sample "(Host %mach-ns 24)" "1000 on Apple silicon, whose timebase is 125/3"))
      (def tb (Host %buf 8))
      (Host %call "mach_timebase_info" (Host %ptr tb))
      ; the int door: the tower's / would answer a fraction for a timebase like 125/3
      ((prim-ref (lit int) (lit /)) (* t (Host %int-at tb 0 4)) (Host %int-at tb 4 4)))

    ; --- boot time and load ---------------------------------------------------

    (method boot-time (self)
      (doc "When the machine booted, in unix seconds. Linux answers now less
            sysinfo's uptime, as BusyBox's `uptime -s` does; Darwin answers
            kern.boottime."
        (returns INTEGER "Unix seconds")
        (sample "(Host boot-time)" "1790652922"))
      (if (eq? (Host %backend) (lit darwin))
        (Host %int-at (Host %sysctl "kern.boottime" 16) 0 8)
        (- (Sys now) (Assoc get (lit uptime) (Host %sysinfo)))))

    (method load (self)
      (doc "The 1, 5 and 15 minute load averages. Each is the kernel's
            fixed-point value divided by its scale, so it is exact: sysinfo's
            65536 on Linux, vm.loadavg's fscale on Darwin."
        (returns LIST "Three floats")
        (sample "(Host load)" "(3.85 4.5 6.27)"))
      (if (eq? (Host %backend) (lit darwin))
        (Host %darwin-loads)
        (List map (fn (_ l) (Float / l 65536)) (Assoc get (lit loads) (Host %sysinfo)))))

    (method %darwin-loads (self)
      (doc "vm.loadavg's three averages, each divided by its fscale."
        (returns LIST "Three floats")
        (sample "(Host %darwin-loads)" "(3.85 4.5 6.27), on Darwin"))
      ; struct loadavg: three fixpt_t, then the long fscale at 16
      (def b (Host %sysctl "vm.loadavg" 24))
      (def scale (Host %int-at b 16 8))
      (list (Float / (Host %int-at b 0 4) scale)
            (Float / (Host %int-at b 4 4) scale)
            (Float / (Host %int-at b 8 4) scale)))

    (method tasks (self)
      (doc "The scheduler's counts: running (entities runnable now), total
            (entities that exist) and last-pid (the pid most recently handed
            out).

            Linux reads /proc/loadavg's fourth and fifth fields, which top
            prints after the load averages; Darwin reports none of them."
        (returns ALIST "((running . N) (total . N) (last-pid . N)); a field not
                        reported is nil")
        (sample "(Assoc get 'running (Host tasks))" "2"))
      (def record
        (fn (_ running total last)
          (list (pair (lit running) running) (pair (lit total) total) (pair (lit last-pid) last))))
      (def s (if (eq? (Host %backend) (lit darwin)) ()
               (Host %read (Str8 append (Host proc-root) "/loadavg"))))
      (def f (if (null? s) () (Host %fields (first (Str8 split "\n" s)))))
      (if (< (List length f) 5) (record () () ())
        (let ((rt (Str8 split "/" (List ref 3 f))))
          (record (Host %int (first rt))
                  (if (null? (rest rt)) () (Host %int (first (rest rt))))
                  (Host %int (List ref 4 f))))))

    ; --- memory ---------------------------------------------------------------

    (method memory (self)
      (doc "Memory and swap in bytes: total free shared buffers cached
            reclaimable available swap-total swap-free anon mapped slab dirty
            writeback.

            Linux takes the totals from sysinfo and cached (Cached),
            reclaimable (SReclaimable), available (MemAvailable), anon
            (AnonPages), mapped (Mapped), slab (Slab), dirty (Dirty) and
            writeback (Writeback) from /proc/meminfo, as BusyBox's free and
            `top -m` do.

            Darwin takes total from hw.memsize, free, cached (file-backed
            pages) and anon (anonymous pages) from the Mach VM statistics and
            swap from vm.swapusage; it reports no shared, buffers, reclaimable,
            available, mapped, slab, dirty or writeback."
        (returns ALIST "((total . N) (free . N) ... (swap-free . N)); a field
                        not reported is nil")
        (sample "(Assoc get 'total (Host memory))" "17179869184"))
      (if (eq? (Host %backend) (lit darwin)) (Host %darwin-memory) (Host %linux-memory)))

    (method %linux-memory (self)
      (doc "memory, from sysinfo and /proc/meminfo."
        (returns ALIST "The memory record")
        (sample "(Assoc get 'total (Host %linux-memory))" "8221675520, on Linux"))
      (def si (Host %sysinfo))
      (def u (Assoc get (lit unit) si))
      (def m (Host %lines "meminfo"))
      (def kb (fn (_ key) (let ((v (Host %line-value m key))) (if (null? v) () (* v 1024)))))
      (list (pair (lit total) (* u (Assoc get (lit totalram) si)))
            (pair (lit free) (* u (Assoc get (lit freeram) si)))
            (pair (lit shared) (* u (Assoc get (lit sharedram) si)))
            (pair (lit buffers) (* u (Assoc get (lit bufferram) si)))
            (pair (lit cached) (kb "Cached:"))
            (pair (lit reclaimable) (kb "SReclaimable:"))
            (pair (lit available) (kb "MemAvailable:"))
            (pair (lit swap-total) (* u (Assoc get (lit totalswap) si)))
            (pair (lit swap-free) (* u (Assoc get (lit freeswap) si)))
            (pair (lit anon) (kb "AnonPages:"))
            (pair (lit mapped) (kb "Mapped:"))
            (pair (lit slab) (kb "Slab:"))
            (pair (lit dirty) (kb "Dirty:"))
            (pair (lit writeback) (kb "Writeback:"))))

    (method %darwin-memory (self)
      (doc "memory, from sysctl and host_statistics64 (HOST_VM_INFO64)."
        (returns ALIST "The memory record")
        (sample "(Assoc get 'total (Host %darwin-memory))" "17179869184, on Darwin"))
      (def page (Host %page-size))
      (def vm (Host %darwin-vm))
      (def ok (not (null? vm)))
      (def swap (Host %sysctl "vm.swapusage" 32))
      (list (pair (lit total) (Host %int-at (Host %sysctl "hw.memsize" 8) 0 8))
            (pair (lit free) (if ok (* page (Host %int-at vm 0 4)) ()))
            (pair (lit shared) ()) (pair (lit buffers) ())
            (pair (lit cached) (if ok (* page (Host %int-at vm 136 4)) ()))
            (pair (lit reclaimable) ()) (pair (lit available) ())
            (pair (lit swap-total) (if (null? swap) () (Host %int-at swap 0 8)))
            (pair (lit swap-free) (if (null? swap) () (Host %int-at swap 8 8)))
            ; internal_page_count, the anonymous pages
            (pair (lit anon) (if ok (* page (Host %int-at vm 140 4)) ()))
            (pair (lit mapped) ()) (pair (lit slab) ()) (pair (lit dirty) ()) (pair (lit writeback) ())))

    (method %darwin-vm (self)
      (doc "host_statistics64's HOST_VM_INFO64, a struct vm_statistics64, or
            nil when the kernel refuses."
        (returns ANY "STRING region, or nil")
        (sample "(Host %int-at (Host %darwin-vm) 0 4)" "free_count, the free pages, on Darwin"))
      (def vm (Host %buf 416))
      (def count (Host %buf 8))
      ((prim-ref (lit ptr) (lit set-word!)) (Host %ptr count) 0 104)
      (if (= 0 (Host %call "host_statistics64" (Host %call "mach_host_self") 4
                 (Host %ptr vm) (Host %ptr count)))
        vm ()))

    ; --- system-wide counters -------------------------------------------------

    (method counters (self)
      (doc "The kernel's running totals since boot: context-switches interrupts
            softirqs forks running blocked paged-in paged-out swap-ins
            swap-outs faults major-faults open-files max-files. running and
            blocked are the processes runnable now and waiting on I/O now (the
            running count includes the reader); paged-in and paged-out are
            bytes; swap-ins and swap-outs are pages; open-files is the file
            handles in use and max-files the kernel's limit.

            Linux reads /proc/stat (ctxt intr softirq processes procs_running
            procs_blocked), /proc/vmstat (pgpgin pgpgout pswpin pswpout pgfault
            pgmajfault) and /proc/sys/fs/file-nr, as BusyBox's vmstat and
            nmeter do.

            Darwin reads the Mach VM statistics (pageins pageouts swapins
            swapouts faults) and kern.num_files and kern.maxfiles; it reports
            no context switches, interrupts, softirqs, forks, run queue or
            major faults. Differences between two readings give the rates
            vmstat shows."
        (returns ALIST "((context-switches . N) (interrupts . N) ...
                        (max-files . N)); a field not reported is nil")
        (sample "(< 0 (Assoc get 'faults (Host counters)))" "#t"))
      (if (eq? (Host %backend) (lit darwin)) (Host %darwin-counters) (Host %linux-counters)))

    (method %linux-counters (self)
      (doc "counters, from /proc/stat, /proc/vmstat and /proc/sys/fs/file-nr."
        (returns ALIST "The counters record")
        (sample "(Assoc get 'forks (Host %linux-counters))" "48213, on Linux"))
      (def st (Host %lines "stat"))
      (def vm (Host %lines "vmstat"))
      (def from-vm (fn (_ k) (Host %line-value vm k)))
      ; pgpgin and pgpgout count KiB
      (def kb (fn (_ k) (let ((v (from-vm k))) (if (null? v) () (* v 1024)))))
      ; file-nr: allocated, allocated but unused, the maximum; tab-separated
      (def nr (let ((s (Host %read (Str8 append (Host proc-root) "/sys/fs/file-nr"))))
                (if (null? s) () (List map (fn (_ f) (Host %int f)) (Host %fields (Str8 join " " (Str8 split "\t" (Str8 trim s))))))))
      (def files (if (< (List length nr) 3) () nr))
      (list (pair (lit context-switches) (Host %line-value st "ctxt"))
            (pair (lit interrupts) (Host %line-value st "intr"))
            (pair (lit softirqs) (Host %line-value st "softirq"))
            (pair (lit forks) (Host %line-value st "processes"))
            (pair (lit running) (Host %line-value st "procs_running"))
            (pair (lit blocked) (Host %line-value st "procs_blocked"))
            (pair (lit paged-in) (kb "pgpgin"))
            (pair (lit paged-out) (kb "pgpgout"))
            (pair (lit swap-ins) (from-vm "pswpin"))
            (pair (lit swap-outs) (from-vm "pswpout"))
            (pair (lit faults) (from-vm "pgfault"))
            (pair (lit major-faults) (from-vm "pgmajfault"))
            (pair (lit open-files) (if (null? files) () (- (first files) (first (rest files)))))
            (pair (lit max-files) (if (null? files) () (first (rest (rest files)))))))

    (method %darwin-counters (self)
      (doc "counters, from host_statistics64's HOST_VM_INFO64 and sysctl."
        (returns ALIST "The counters record")
        (sample "(Assoc get 'faults (Host %darwin-counters))" "912845113, on Darwin"))
      (def page (Host %page-size))
      (def vm (Host %darwin-vm))
      ; struct vm_statistics64: pageins at 32, pageouts 40, faults 48, swapins
      ; 112, swapouts 120, each a 64-bit count of pages
      (def at (fn (_ off) (if (null? vm) () (Host %int-at vm off 8))))
      (def bytes (fn (_ off) (if (null? vm) () (* page (at off)))))
      (def int (fn (_ name) (let ((b (Host %sysctl name 4))) (if (null? b) () (Host %int-at b 0 4)))))
      (list (pair (lit context-switches) ()) (pair (lit interrupts) ()) (pair (lit softirqs) ())
            (pair (lit forks) ()) (pair (lit running) ()) (pair (lit blocked) ())
            (pair (lit paged-in) (bytes 32))
            (pair (lit paged-out) (bytes 40))
            (pair (lit swap-ins) (at 112))
            (pair (lit swap-outs) (at 120))
            (pair (lit faults) (at 48))
            (pair (lit major-faults) ())
            (pair (lit open-files) (int "kern.num_files"))
            (pair (lit max-files) (int "kern.maxfiles"))))

    (method interrupts (self)
      (doc "The interrupt counts since boot, one record a source: name counts
            total description soft?. name is the kernel's label (an IRQ number,
            or NMI, LOC, TIMER and the like); counts pairs each processor's
            number with its count, nil for a source the kernel counts only
            once; total is their sum; description is the rest of the line
            (controller, trigger, devices), nil when there is none; soft? is
            `#t` for a softirq.

            Linux reads /proc/interrupts and then /proc/softirqs, as BusyBox's
            `mpstat -I` does. Darwin reports none, and answers nil."
        (returns ANY "LIST of interrupt records, or nil")
        (sample "(Assoc get 'name (first (Host interrupts)))" "\"0\""))
      (if (eq? (Host %backend) (lit darwin)) ()
        (List append (Host %irq-table "interrupts" #f) (Host %irq-table "softirqs" #t))))

    (method %irq-table (self (param name STRING "interrupts or softirqs, under
                                                 the /proc root")
                             (param soft BOOL "Whether its sources are softirqs"))
      (doc "The records of one /proc interrupt table: a header naming the
            processors (CPU0 CPU1 ...), then a line a source, NAME: then a
            count a processor."
        (returns LIST "Interrupt records")
        (sample "(Assoc get 'name (first (Host %irq-table \"softirqs\" #t)))" "\"HI\", on Linux"))
      (def ls (Host %lines name))
      (if (null? ls) ()
        (let ((columns (List map (fn (_ f) (Host %int (Str8 sub 3 (- (Str8 length f) 3) f)))
                      (Host %fields (first ls)))))
          (def n (List length columns))
          ; the leading counts of a line's fields, at most n: (counts . rest)
          (def take
            (fn (self fs k acc)
              (if (if (null? fs) #t (if (>= k n) #t (not (Host %digits? (first fs)))))
                (pair (List reverse acc) fs)
                (self (rest fs) (+ k 1) (pair (Host %int (first fs)) acc)))))
          (def one
            (fn (_ l)
              (def colon (Str8 index-of ":" l))
              (if (null? colon) ()
                (let ((r (take (Host %fields (Str8 sub (+ colon 1) (- (Str8 length l) (+ colon 1)) l)) 0 ())))
                  (def counts (first r))
                  (list (pair (lit name) (Str8 trim (Str8 sub 0 colon l)))
                        (pair (lit counts) (if (= (List length counts) n) (List zip columns counts) ()))
                        (pair (lit total) (List fold + 0 counts))
                        (pair (lit description) (if (null? (rest r)) () (Str8 join " " (rest r))))
                        (pair (lit soft?) soft))))))
          (List reject null? (List map one (rest ls))))))

    (method %digits? (self (param s STRING "A field"))
      (doc "Whether a field is all decimal digits, and at least one."
        (returns BOOL "#t or #f")
        (example "(Host %digits? \"123\")" "#t")
        (example "(Host %digits? \"12a\")" "#f")
        (example "(Host %digits? \"\")" "#f"))
      (def at (prim-ref (lit str) (lit byte-ref)))
      (def n ((prim-ref (lit str) (lit byte-len)) s))
      (def go (fn (self i) (if (>= i n) #t (if (if (>= (at s i) 48) (<= (at s i) 57) #f) (self (+ i 1)) #f))))
      (if (= n 0) #f (go 0)))

    (method disks (self)
      (doc "The block devices' I/O totals since boot, one record a device: name
            major minor reads reads-merged read-bytes read-time writes
            writes-merged write-bytes write-time in-flight io-time queue-time.

            Times are nanoseconds: read-time and write-time the time spent on
            each, io-time the time the device was busy, queue-time the busy
            time weighted by the requests in flight.

            Linux reads /proc/diskstats, as BusyBox's iostat and nmeter do,
            every device and partition it lists (a sector there is 512 bytes);
            an old kernel's four-figure partition line gives only reads,
            read-bytes, writes and write-bytes.

            Darwin reads each IOBlockStorageDriver's Statistics through IOKit,
            named by its media's BSD name, and reports no merges, in-flight,
            io-time or queue-time."
        (returns LIST "Disk records")
        (sample "(Assoc get 'name (first (Host disks)))" "\"disk0\""))
      (if (eq? (Host %backend) (lit darwin)) (Host %darwin-disks) (Host %linux-disks)))

    (method %disk-record (self (param name STRING "Device name")
                               (param v LIST "major minor and the twelve
                                              totals, in disks' order"))
      (doc "The disk record for a name and its figures."
        (returns ALIST "The disk record")
        (example "(Assoc get 'reads (Host %disk-record \"sda\" (list 8 0 120)))" "120")
        (example "(null? (Assoc get 'writes (Host %disk-record \"sda\" (list 8 0 120))))" "#t"))
      (def go (fn (self ks vs) (if (null? ks) () (pair (pair (first ks) (if (null? vs) () (first vs))) (self (rest ks) (if (null? vs) () (rest vs)))))))
      (pair (pair (lit name) name)
        (go (lit (major minor reads reads-merged read-bytes read-time writes writes-merged write-bytes
                  write-time in-flight io-time queue-time))
            v)))

    (method %linux-disks (self)
      (doc "disks, from /proc/diskstats: major minor name, then reads merged
            sectors ms, writes merged sectors ms, in-flight, io ms and weighted
            ms."
        (returns LIST "Disk records")
        (sample "(Assoc get 'name (first (Host %linux-disks)))" "\"sda\", on Linux"))
      (def sectors (fn (_ v) (if (null? v) () (* v 512))))
      (def ms (fn (_ v) (if (null? v) () (* v 1000000))))
      (def one
        (fn (_ l)
          (def f (Host %fields l))
          (def n (List length f))
          (def at (fn (_ i) (if (< i n) (Host %int (List ref i f)) ())))
          (match
            ((< n 7) ())
            ((< n 14)
              (Host %disk-record (List ref 2 f)
                (list (at 0) (at 1) (at 3) () (sectors (at 4)) () (at 5) () (sectors (at 6)))))
            (#t
              (Host %disk-record (List ref 2 f)
                (list (at 0) (at 1) (at 3) (at 4) (sectors (at 5)) (ms (at 6))
                      (at 7) (at 8) (sectors (at 9)) (ms (at 10))
                      (at 11) (ms (at 12)) (ms (at 13))))))))
      (List reject null? (List map one (Host %lines "diskstats"))))

    (method %darwin-disks (self)
      (doc "disks, from IOKit: each IOBlockStorageDriver's Statistics
            dictionary (Operations, Bytes and Total Time, read and write, the
            times in nanoseconds), and the BSD Name, Major and Minor of the
            media under it.

            A driver with no media, an empty reader, is left out. nil when
            IOKit will not load."
        (returns LIST "Disk records")
        (sample "(Assoc get 'name (first (Host %darwin-disks)))" "\"disk0\", on Darwin"))
      (def h ((prim-ref (lit ffi) (lit dlopen)) "/System/Library/Frameworks/IOKit.framework/IOKit" 1))
      (if (not h) ()
        (let ((call (prim-ref (lit ptr) (lit call))) (dlsym (prim-ref (lit ffi) (lit dlsym))))
          ; a CoreFoundation or IOKit function, by name: dlsym on IOKit's
          ; handle also searches the frameworks it loads
          (def c (fn (_ name args) (apply call (pair (dlsym h name) args))))
          ; mach ports and kern_return_t are 32 bits wide
          (def u32 (fn (_ v) (& v 0xFFFFFFFF)))
          (def release (fn (_ p) (if (= p 0) () (c "CFRelease" (list p)))))
          ; a CFString of an ASCII name (kCFStringEncodingUTF8)
          (def cfstr (fn (_ s) (c "CFStringCreateWithCString" (list 0 s 134217984))))
          (def prop
            (fn (_ e key)
              (def k (cfstr key))
              (def v (c "IORegistryEntryCreateCFProperty" (list e k 0 0)))
              (release k)
              v))
          ; a CFNumber as a 64-bit integer (kCFNumberSInt64Type)
          (def number
            (fn (_ v)
              (def b (Host %buf 8))
              (if (= v 0) () (if (= 0 (& 255 (c "CFNumberGetValue" (list v 4 (Host %ptr b))))) () (Host %int-at b 0 8)))))
          (def owned-number (fn (_ v) (def r (number v)) (release v) r))
          (def stat
            (fn (_ d key)
              (if (= d 0) ()
                (let ((k (cfstr key)))
                  (def v (c "CFDictionaryGetValue" (list d k)))
                  (release k)
                  (number v)))))
          (def bsd-name
            (fn (_ m)
              (def s (prop m "BSD Name"))
              (def b (Host %buf 64))
              (def ok (if (= s 0) #f (not (= 0 (& 255 (c "CFStringGetCString" (list s (Host %ptr b) 64 134217984)))))))
              (release s)
              (if ok (Host %cstr-at b 0 64) ())))
          (def one
            (fn (_ d)
              (def mb (Host %buf 8))
              (def media (if (= 0 (u32 (c "IORegistryEntryGetChildEntry" (list d "IOService" (Host %ptr mb)))))
                           (Host %int-at mb 0 4) 0))
              (def name (if (= media 0) () (bsd-name media)))
              (def r
                (if (null? name) ()
                  (let ((st (prop d "Statistics")))
                    (def v (list (owned-number (prop media "BSD Major")) (owned-number (prop media "BSD Minor"))
                                 (stat st "Operations (Read)") () (stat st "Bytes (Read)") (stat st "Total Time (Read)")
                                 (stat st "Operations (Write)") () (stat st "Bytes (Write)") (stat st "Total Time (Write)")))
                    (release st)
                    (Host %disk-record name v))))
              (if (= media 0) () (c "IOObjectRelease" (list media)))
              r))
          (def itb (Host %buf 8))
          (if (not (= 0 (u32 (c "IOServiceGetMatchingServices"
                               (list 0 (c "IOServiceMatching" (list "IOBlockStorageDriver")) (Host %ptr itb))))))
            ()
            (let ((it (Host %int-at itb 0 4)))
              (def go
                (fn (self acc)
                  (def d (u32 (c "IOIteratorNext" (list it))))
                  (if (= d 0) (List reverse acc)
                    (let ((r (one d)))
                      (c "IOObjectRelease" (list d))
                      (self (if (null? r) acc (pair r acc)))))))
              (def all (go ()))
              (c "IOObjectRelease" (list it))
              all)))))

    (method interfaces (self)
      (doc "The network interfaces' traffic totals since boot, one record an
            interface: name rx-bytes rx-packets rx-errors rx-dropped rx-fifo
            rx-frame rx-compressed rx-multicast tx-bytes tx-packets tx-errors
            tx-dropped tx-fifo tx-collisions tx-carrier tx-compressed. rx
            counts what arrived, tx what was sent.

            Linux reads /proc/net/dev, as BusyBox's nmeter and ifconfig do.
            Darwin reads each interface's ifmibdata sysctl, as `netstat -i`
            does, with tx-dropped its send queue's drops; it reports no fifo,
            frame, compressed or carrier counts."
        (returns LIST "Interface records")
        (sample "(Assoc get 'name (first (Host interfaces)))" "\"lo0\""))
      (if (eq? (Host %backend) (lit darwin)) (Host %darwin-interfaces) (Host %linux-interfaces)))

    (method %interface-record (self (param name STRING "Interface name")
                                    (param v LIST "The sixteen totals, in
                                                   interfaces' order"))
      (doc "The interface record for a name and its totals."
        (returns ALIST "The interface record")
        (example "(Assoc get 'tx-bytes (Host %interface-record \"lo\" (list 1 2 3 4 5 6 7 8 900)))" "900"))
      (def go (fn (self ks vs) (if (null? ks) () (pair (pair (first ks) (if (null? vs) () (first vs))) (self (rest ks) (if (null? vs) () (rest vs)))))))
      (pair (pair (lit name) name)
        (go (lit (rx-bytes rx-packets rx-errors rx-dropped rx-fifo rx-frame rx-compressed rx-multicast
                  tx-bytes tx-packets tx-errors tx-dropped tx-fifo tx-collisions tx-carrier tx-compressed))
            v)))

    (method %linux-interfaces (self)
      (doc "interfaces, from /proc/net/dev: two header lines, then NAME: and
            sixteen totals, received then sent. The first total may follow the
            colon with no space."
        (returns LIST "Interface records")
        (sample "(Assoc get 'name (first (Host %linux-interfaces)))" "\"lo\", on Linux"))
      (def one
        (fn (_ l)
          (def colon (Str8 index-of ":" l))
          (if (null? colon) ()
            (Host %interface-record (Str8 trim (Str8 sub 0 colon l))
              (List map (fn (_ f) (Host %int f))
                (Host %fields (Str8 sub (+ colon 1) (- (Str8 length l) (+ colon 1)) l)))))))
      (def ls (Host %lines "net/dev"))
      (List reject null? (List map one (if (< (List length ls) 2) () (rest (rest ls))))))

    (method %darwin-interfaces (self)
      (doc "interfaces, as `netstat -i` reads them: the indexes from the
            RTM_IFINFO2 messages of sysctl CTL_NET PF_ROUTE 0 0 NET_RT_IFLIST2
            0, then each interface's struct ifmibdata from CTL_NET PF_LINK
            NETLINK_GENERIC IFMIB_IFDATA INDEX IFDATA_GENERAL.

            The routing messages' own if_data64 counts bytes in 32 bits for a
            user without privileges; the ifmibdata's counts are whole."
        (returns LIST "Interface records")
        (sample "(Assoc get 'name (first (Host %darwin-interfaces)))" "\"lo0\", on Darwin"))
      (def r (Host %sysctl-mib (list 4 17 0 0 6 0) ()))
      ; ifmibdata: the name at 0, snd_drops at 32, if_data64 at 52; in that,
      ; the 64-bit counts from ipackets at 24
      (def one
        (fn (_ i)
          (def m (Host %sysctl-mib (list 4 18 0 2 i 1) 180))
          (if (null? m) ()
            (let ((b (first m)))
              (def at (fn (_ off) (Host %int-at b (+ 52 off) 8)))
              (Host %interface-record (Host %cstr-at b 0 16)
                (list (at 64) (at 24) (at 32) (at 96) () () () (at 80)
                      (at 72) (at 40) (at 48) (Host %int-at b 32 4) () (at 56) () ()))))))
      (if (null? r) ()
        (let ((b (first r)) (end (rest r)))
          ; if_msghdr2: msglen at 0, type at 3 (RTM_IFINFO2 is 18), index at 12
          (def go
            (fn (self o acc)
              (if (>= o end) (List reverse acc)
                (let ((len (Host %int-at b o 2)))
                  (if (= len 0) (List reverse acc)
                    (self (+ o len)
                      (if (= 18 (Host %int-at b (+ o 3) 1))
                        (let ((rec (one (Host %int-at b (+ o 12) 2)))) (if (null? rec) acc (pair rec acc)))
                        acc)))))))
          (go 0 ()))))

    ; --- CPU time -------------------------------------------------------------

    (method cpu (self)
      (doc "CPU time since boot across all processors, in nanoseconds: user
            nice system idle iowait irq softirq steal guest guest-nice.

            Linux reads /proc/stat's cpu line; Darwin reads HOST_CPU_LOAD_INFO,
            which reports the first four. Differences between two readings give
            the percentages top shows."
        (returns ALIST "((user . NS) (nice . NS) ... (guest-nice . NS)); a
                        field not reported is nil")
        (sample "(Assoc get 'idle (Host cpu))" "1566821170000000"))
      (Host %cpu-record
        (if (eq? (Host %backend) (lit darwin))
          (Host %darwin-ticks)
          (let ((hit (List find (fn (_ l) (Str8 starts? "cpu " l)) (Host %lines "stat"))))
            (if (null? hit) () (List map (fn (_ f) (Host %int f)) (rest (Host %fields hit))))))))

    (method cpus (self)
      (doc "CPU time since boot for each processor, one record each in the
            kernel's order, with cpu's fields.

            Linux reads /proc/stat's cpuN lines; Darwin reads
            host_processor_info's PROCESSOR_CPU_LOAD_INFO, which reports user,
            nice, system and idle."
        (returns LIST "One cpu record a processor")
        (sample "(List length (Host cpus))" "12"))
      (if (eq? (Host %backend) (lit darwin))
        (List map (fn (_ t) (Host %cpu-record t)) (Host %darwin-cpu-ticks))
        (List map (fn (_ l) (Host %cpu-record (List map (fn (_ f) (Host %int f)) (rest (Host %fields l)))))
          (List filter (fn (_ l) (if (Str8 starts? "cpu" l) (not (Str8 starts? "cpu " l)) #f))
            (Host %lines "stat")))))

    (method %cpu-record (self (param ticks LIST "Tick counts in /proc/stat's
                                                 order; fewer than ten leave the
                                                 rest nil"))
      (doc "A cpu record from clock ticks: user nice system idle iowait irq
            softirq steal guest guest-nice, in nanoseconds. guest and
            guest-nice are also counted in user and nice, as the kernel counts
            them."
        (returns ALIST "The cpu record")
        (example "(Assoc get 'user (Host %cpu-record (list (Host %hz))))" "1000000000")
        (example "(null? (Assoc get 'idle (Host %cpu-record (list 1 2))))" "#t"))
      (def go
        (fn (self ks ts)
          (if (null? ks) ()
            (pair (pair (first ks) (if (null? ts) () (Host %ticks->ns (first ts))))
                  (self (rest ks) (if (null? ts) () (rest ts)))))))
      (go (list (lit user) (lit nice) (lit system) (lit idle)
                (lit iowait) (lit irq) (lit softirq) (lit steal) (lit guest) (lit guest-nice))
          ticks))

    (method %darwin-cpu-ticks (self)
      (doc "host_processor_info's PROCESSOR_CPU_LOAD_INFO ticks for each
            processor, in cpu's order: user, nice, system, idle.

            The kernel hands back an array it allocated, which is returned to
            it with vm_deallocate."
        (returns LIST "Four tick counts a processor")
        (sample "(first (Host %darwin-cpu-ticks))" "(1206744 0 712934 9847120), on Darwin"))
      (def ref (prim-ref (lit ptr) (lit ref)))
      (def cvt (prim-ref (lit convert) (lit to)))
      (def pointer-type (first (rest (Host %types))))
      (def count (Host %buf 8))
      (def info (Host %buf 8))
      (def info-count (Host %buf 8))
      (if (not (= 0 (Host %call "host_processor_info" (Host %call "mach_host_self") 2
                      (Host %ptr count) (Host %ptr info) (Host %ptr info-count))))
        ()
        (let ((n (Host %int-at count 0 4)) (at (Host %int-at info 0 8)))
          (def p (cvt at pointer-type))
          ; [CPU_STATE_MAX] natural_t a processor: USER, SYSTEM, IDLE, NICE
          (def one (fn (_ i) (def o (* i 16))
                     (list (ref p o 4) (ref p (+ o 12) 4) (ref p (+ o 4) 4) (ref p (+ o 8) 4))))
          (def go (fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (one i) acc)))))
          (def r (go (- n 1) ()))
          ; mach_task_self() is the value of the mach_task_self_ port variable
          (Host %call "vm_deallocate" (ref (Host %sym "mach_task_self_") 0 4) at
            (* 4 (Host %int-at info-count 0 4)))
          r)))

    (method %darwin-ticks (self)
      (doc "HOST_CPU_LOAD_INFO's ticks, in cpu's order: user, nice, system, idle."
        (returns LIST "Four tick counts")
        (sample "(Host %darwin-ticks)" "(9654340 0 5703912 78776960), on Darwin"))
      (def b (Host %buf 16))
      (def count (Host %buf 8))
      ((prim-ref (lit ptr) (lit set-word!)) (Host %ptr count) 0 4)
      (Host %call "host_statistics" (Host %call "mach_host_self") 3 (Host %ptr b) (Host %ptr count))
      ; the kernel's order is CPU_STATE_USER, SYSTEM, IDLE, NICE
      (list (Host %int-at b 0 4) (Host %int-at b 12 4) (Host %int-at b 4 4) (Host %int-at b 8 4)))

    ; --- processes ------------------------------------------------------------

    (method processes (self)
      (doc "Every process, one record each: pid ppid pgid sid uid gid ruid rgid
            state comm tty tty-major tty-minor nice start threads vsz rss utime
            stime processor. uid and gid are the effective ids, ruid and rgid
            the real ones. state is a Linux state letter (R S D T Z); start is
            unix seconds; vsz and rss are bytes; utime and stime are
            nanoseconds; tty is the terminal's device number, nil for none, and
            tty-major and tty-minor its two halves as this kernel packs them;
            processor is the CPU it last ran on.

            Darwin answers state (unless zombie or stopped), threads, vsz, rss,
            utime and stime only for this user's processes unless running as
            root, and reports no processor."
        (returns LIST "Process records")
        (sample "(List length (Host processes))" "772"))
      (if (eq? (Host %backend) (lit darwin)) (Host %darwin-processes) (Host %linux-processes)))

    (method process (self (param pid INTEGER "Process ID"))
      (doc "One process's record, as processes gives it, or nil when there is
            no such process."
        (returns ANY "A process record, or nil")
        (sample "(Assoc get 'comm (Host process 1))" "\"launchd\""))
      (if (eq? (Host %backend) (lit darwin))
        (let ((b (Host %sysctl-mib (list 1 14 1 pid) 648)))
          (if (null? b) () (Host %darwin-record (first b) 0 (Host %darwin-ctx))))
        (Host %linux-record (Host %linux-btime) (Str8 str pid))))

    (method args (self (param pid INTEGER "Process ID"))
      (doc "The process's argument vector, or nil when the kernel will not give
            it: a kernel thread on Linux, another user's process on Darwin."
        (returns ANY "LIST of strings, or nil")
        (sample "(Host args (Sys getpid))" "(\"x-bin\" \"--batch\")"))
      (if (eq? (Host %backend) (lit darwin)) (Host %darwin-args pid) (Host %linux-args pid)))

    (method exe (self (param pid INTEGER "Process ID"))
      (doc "The process's executable, as an absolute path, or nil when the
            kernel will not give it.

            Linux reads the /proc/PID/exe link, which only the process's owner
            or root may read; Darwin asks proc_pidpath, which answers for any
            process."
        (returns ANY "STRING, or nil")
        (sample "(Host exe 1)" "\"/sbin/launchd\""))
      (if (eq? (Host %backend) (lit darwin))
        (let ((b (Host %buf 4096)))
          (def n (Host %call "proc_pidpath" pid (Host %ptr b) 4096))
          (if (<= n 0) () (Host %cstr-at b 0 n)))
        (guard (e ()) (File readlink (Str8 append (Host proc-root) "/" (Str8 str pid) "/exe")))))

    (method threads (self (param pid INTEGER "Process ID"))
      (doc "The process's threads, one record each with the process record's
            fields, pid the thread's id and comm its name.

            Linux reads /proc/PID/task/TID/stat, so each thread's state, CPU
            time and processor are its own; Darwin lists the threads with
            proc_pidinfo and reads each one's state, name and CPU time, the
            other fields being the process's, and answers only for this user's
            processes unless running as root. nil when the process is gone or
            the kernel will not say."
        (returns ANY "LIST of thread records, or nil")
        (sample "(List length (Host threads (Sys getpid)))" "1"))
      (if (eq? (Host %backend) (lit darwin))
        (Host %darwin-threads pid)
        (let ((dir (Str8 append (Host proc-root) "/" (Str8 str pid) "/task"))
              (btime (Host %linux-btime)))
          (def tids (guard (e ()) (List filter (fn (_ n) (not (null? (Host %int n)))) (File list-dir dir))))
          (if (null? tids) ()
            (List sort-by (fn (_ r) (Assoc get (lit pid) r))
              (List reject null?
                (List map (fn (_ n) (Host %linux-record-at btime (Str8 append dir "/" n) (Host %int n))) tids)))))))

    (method %darwin-threads (self (param pid INTEGER "Process ID"))
      (doc "threads, from proc_pidinfo: PROC_PIDLISTTHREADIDS for the ids, then
            PROC_PIDTHREADID64INFO for each thread's struct proc_threadinfo."
        (returns ANY "LIST of thread records, or nil")
        (sample "(List length (Host %darwin-threads (Sys getpid)))" "1, on Darwin"))
      ; the context's primitives and the int doors, as %darwin-maps reads: a
      ; class call a field cost a thread hundreds of thousands of objects
      (def c (Host %darwin-ctx))
      (def ref (first c))
      (def call (first (rest c)))
      (def make (first (rest (rest c))))
      (def ->ptr (first (rest (rest (rest c)))))
      (def pidinfo (first (rest (rest (rest (rest c))))))
      (def more (rest (rest (rest (rest (rest (rest (rest (rest (rest (rest c))))))))))) ; from cvt on
      (def cvt (first more))
      (def string-type (first (rest more)))
      (def pointer-type (first (rest (rest more))))
      (def integer-type (first (rest (rest (rest more)))))
      (def byte-len (first (rest (rest (rest (rest more))))))
      (def i+ (prim-ref (lit int) (lit +)))
      (def i- (prim-ref (lit int) (lit -)))
      (def i* (prim-ref (lit int) (lit *)))
      (def i< (prim-ref (lit int) (lit <)))
      (def i= (prim-ref (lit int) (lit =)))
      (def proc (Host process pid))
      (def n (if (null? proc) () (Assoc get (lit threads) proc)))
      (if (null? n) ()
        (let ((ids (make (i* 8 (i+ n 16)))) (ti (make 112)))
          (def ip (->ptr ids))
          (def tp (->ptr ti))
          (def got (call pidinfo pid 28 0 ip (i* 8 (i+ n 16))))
          (def states (lit ((1 . "R") (2 . "T") (3 . "S") (4 . "D") (5 . "Z"))))
          ; pth_name: a C string of at most 64 bytes, read through its address
          (def name
            (fn (_)
              (def s (cvt (cvt (i+ (cvt tp integer-type) 48) pointer-type) string-type))
              (if (i< 64 (byte-len s)) ((prim-ref (lit str) (lit byte-sub)) s 0 64) s)))
          ; the process record with the thread's own fields in its place
          (def thread
            (fn (self es tid nm)
              (if (null? es) ()
                (let ((k (first (first es))))
                  (pair (match
                          ((eq? k (lit pid)) (pair k tid))
                          ((eq? k (lit state)) (pair k (Assoc get (ref tp 24 4) states)))
                          ((eq? k (lit comm)) (if (str=? nm "") (first es) (pair k nm)))
                          ((eq? k (lit utime)) (pair k (ref tp 0 8)))
                          ((eq? k (lit stime)) (pair k (ref tp 8 8)))
                          (#t (first es)))
                        (self (rest es) tid nm))))))
          ; pth_user_time, pth_system_time (ns), pth_run_state at 24, pth_name at 48
          (def one
            (fn (_ tid)
              (if (i= 112 (call pidinfo pid 15 tid tp 112)) (thread proc tid (name)) ())))
          (def go
            (fn (self i acc)
              (if (i< i 0) acc
                (self (i- i 1) (let ((r (one (ref ip (i* 8 i) 8)))) (if (null? r) acc (pair r acc)))))))
          ; got is the bytes PROC_PIDLISTTHREADIDS wrote, a uint64 an id
          (if (if (i< 0 got) (i< got 1000000000) #f) (go (i- ((prim-ref (lit int) (lit /)) got 8) 1) ()) ()))))

    (method maps (self (param pid INTEGER "Process ID"))
      (doc "The process's memory mappings, summed as BusyBox's `top -m` sums
            /proc/PID/smaps, in bytes: mapped-rw and mapped-ro, the size of the
            writable mappings and of the readable or executable rest (a device
            mapping other than /dev/zero, and a ---p guard gap, counted in
            neither); stack, the `[stack]` mapping's size; and the resident
            shared-clean, shared-dirty, private-clean and private-dirty.

            Darwin walks the regions with proc_pidinfo's PROC_PIDREGIONINFO,
            takes protection, the stack tag and the private and shared resident
            pages from the kernel, and counts a region's dirtied pages as
            private for a private or copy-on-write region and shared otherwise;
            it answers only for this user's processes unless running as root.
            nil when the process is gone or the kernel will not say."
        (returns ANY "((mapped-ro . B) (mapped-rw . B) (stack . B)
                      (shared-clean . B) (shared-dirty . B) (private-clean . B)
                      (private-dirty . B)), or nil")
        (sample "(< 0 (Assoc get 'mapped-ro (Host maps (Sys getpid))))" "#t"))
      (if (eq? (Host %backend) (lit darwin)) (Host %darwin-maps pid) (Host %linux-maps pid)))

    (method %maps-record (self (param v LIST "mapped-ro mapped-rw stack
                                              shared-clean shared-dirty
                                              private-clean private-dirty,
                                              bytes"))
      (doc "The maps record for seven sums in its order."
        (returns ALIST "The maps record")
        (example "(Assoc get 'stack (Host %maps-record (list 1 2 3 4 5 6 7)))" "3"))
      (def go (fn (self ks vs) (if (null? ks) () (pair (pair (first ks) (first vs)) (self (rest ks) (rest vs))))))
      (go (lit (mapped-ro mapped-rw stack shared-clean shared-dirty private-clean private-dirty)) v))

    (method %linux-maps (self (param pid INTEGER "Process ID"))
      (doc "maps, from /proc/PID/smaps, read a line at a time, BusyBox's
            procps_read_smaps over the same lines."
        (returns ANY "The maps record, or nil")
        (sample "(< 0 (Assoc get 'mapped-ro (Host %linux-maps (Sys getpid))))" "#t, on Linux"))
      ; the byte primitives and the int doors: a Str8 or class call on each of
      ; thousands of lines cost a process millions of objects
      (def len (prim-ref (lit str) (lit byte-len)))
      (def sub (prim-ref (lit str) (lit byte-sub)))
      (def at (prim-ref (lit str) (lit byte-ref)))
      (def i+ (prim-ref (lit int) (lit +)))
      (def i- (prim-ref (lit int) (lit -)))
      (def i* (prim-ref (lit int) (lit *)))
      (def i< (prim-ref (lit int) (lit <)))
      (def i= (prim-ref (lit int) (lit =)))
      ; L begins with P, compared a byte at a time
      (def starts?
        (fn (_ p l)
          (def n (len p))
          (def go (fn (self i) (if (i< i n) (if (i= (at p i) (at l i)) (self (i+ i 1)) #f) #t)))
          (if (i< (len l) n) #f (go 0))))
      ; the first byte at or after I that is (or, with SPACE? #f, is not) a space
      (def skip
        (fn (self l i space?)
          (if (i< i (len l)) (if (eq? (i= (at l i) 32) space?) (self l (i+ i 1) space?) i) i)))
      ; the decimal at I's first digit, past the spaces
      (def num
        (fn (self l i acc)
          (if (i< i (len l))
            (let ((b (at l i)))
              (if (if (i< b 48) #t (i< 57 b)) acc (self l (i+ i 1) (i+ (i* acc 10) (i- b 48)))))
            acc)))
      (def kb (fn (_ l key) (i* 1024 (num l (skip l (len key) #t) 0))))
      ; the sums, in %maps-record's order; ADD answers them with one grown by n
      (def add
        (fn (self i n v)
          (if (i= i 0) (pair (i+ n (first v)) (rest v)) (pair (first v) (self (i- i 1) n (rest v))))))
      (def dash
        (fn (self l i) (if (i< i (len l)) (if (i= (at l i) 45) i (self l (i+ i 1))) ())))
      ; a mapping's header: START-END PERMS OFFSET DEV INODE [PATH]
      (def header
        (fn (_ l d v)
          (def size (i- (Host %hex (sub l (i+ d 1) (i- (len l) (i+ d 1)))) (Host %hex l)))
          (def perms (skip l (skip l 0 #f) #t))
          ; past PERMS, OFFSET, DEV and INODE and the spaces after each
          (def field (fn (self i k) (if (i= k 0) i (self (skip l (skip l i #f) #t) (i- k 1)))))
          (def from (field perms 4))
          (def path (sub l from (i- (len l) from)))
          (def device? (if (starts? "/dev/" path) (not (str=? path "/dev/zero")) #f))
          (def v2
            (match
              (device? v)
              ((i= (at l (i+ perms 1)) 119) (add 1 size v))
              ((if (i= (at l perms) 114) #t (i= (at l (i+ perms 2)) 120)) (add 0 size v))
              (#t v)))
          (if (str=? path "[stack]") (add 2 size v2) v2)))
      (def line
        (fn (_ l v)
          (match
            ((starts? "Private_Dirty:" l) (add 6 (kb l "Private_Dirty:") v))
            ((starts? "Private_Clean:" l) (add 5 (kb l "Private_Clean:") v))
            ((starts? "Shared_Dirty:" l) (add 4 (kb l "Shared_Dirty:") v))
            ((starts? "Shared_Clean:" l) (add 3 (kb l "Shared_Clean:") v))
            (#t (let ((d (dash l 0))) (if (null? d) v (header l d v)))))))
      (def sums (Host %fold-lines (Str8 append (Host proc-root) "/" (Str8 str pid) "/smaps") line
                  (list 0 0 0 0 0 0 0)))
      (if (null? sums) () (Host %maps-record sums)))

    (method %darwin-maps (self (param pid INTEGER "Process ID"))
      (doc "maps, from proc_pidinfo's PROC_PIDREGIONINFO, one struct
            proc_regioninfo a region from address 0 up."
        (returns ANY "The maps record, or nil")
        (sample "(< 0 (Assoc get 'mapped-ro (Host %darwin-maps (Sys getpid))))" "#t, on Darwin"))
      ; straight off the context's primitives and the int doors: a class call
      ; a field cost a region thousands of objects, and a process has hundreds
      ; of regions
      (def c (Host %darwin-ctx))
      (def ref (first c))
      (def call (first (rest c)))
      (def pidinfo (first (rest (rest (rest (rest c))))))
      (def i+ (prim-ref (lit int) (lit +)))
      (def i- (prim-ref (lit int) (lit -)))
      (def i* (prim-ref (lit int) (lit *)))
      (def i< (prim-ref (lit int) (lit <)))
      (def i= (prim-ref (lit int) (lit =)))
      (def i& (prim-ref (lit int) (lit &)))
      (def page (Host %page-size))
      (def ri ((first (rest (rest c))) 96))
      (def p ((first (rest (rest (rest c)))) ri))
      (def at (fn (_ off n) (ref p off n)))
      (def least (fn (_ a b) (if (i< a b) a b)))
      ; one region onto the sums; then the next, from the end of this one
      (def region
        (fn (_ next ro rw stack sc sd pc pd)
          (def prot (at 0 4))
          (def size (at 88 8))
          (def mode (at 60 4))
          (def priv-res (i* page (at 64 4)))
          (def shared-res (i* page (at 68 4)))
          (def dirty (i* page (at 48 4)))
          ; SM_COW 1, SM_PRIVATE 2, SM_EMPTY 3, SM_PRIVATE_ALIASED 6: the region's own pages
          (def private? (if (i= mode 1) #t (if (i= mode 2) #t (if (i= mode 3) #t (i= mode 6)))))
          (def pdirty (if private? (least dirty priv-res) 0))
          (def sdirty (if private? 0 (least dirty shared-res)))
          (def writable? (not (i= 0 (i& prot 2))))
          (next (i+ (at 80 8) size)
            (if writable? ro (if (i= 0 (i& prot 5)) ro (i+ ro size)))
            (if writable? (i+ rw size) rw)
            ; VM_MEMORY_STACK
            (if (i= 30 (at 32 4)) (i+ stack size) stack)
            (i+ sc (i- shared-res sdirty)) (i+ sd sdirty)
            (i+ pc (i- priv-res pdirty)) (i+ pd pdirty)
            #t)))
      (def go
        (fn (self addr ro rw stack sc sd pc pd seen)
          ; proc_pidinfo answers the bytes it wrote: a whole struct, or
          ; nothing; the walk ends there, or at a region that does not end
          ; past the address asked for, which would ask for it again
          (if (if (i= 96 (call pidinfo pid 7 addr p 96)) (i< addr (i+ (at 80 8) (at 88 8))) #f)
            (region self ro rw stack sc sd pc pd)
            (if seen (Host %maps-record (list ro rw stack sc sd pc pd)) ()))))
      (go 0 0 0 0 0 0 0 0 #f))

    (method files (self (param pid INTEGER "Process ID")
                      . (param uses SYMBOL "The uses to read, of
                                            `'cwd 'root 'exe 'fd 'map`; every
                                            one when none is named"))
      (doc "What the process has open, one record each: its current directory,
            its root, its executable, each file descriptor in descriptor order,
            and each file it maps. use is `'cwd`, `'root`, `'exe`, `'fd` or
            `'map`; fd is the descriptor's number, nil for the others; dev and
            ino are the device and inode of what it holds; type is `'file` for
            a path and otherwise the kernel's own word
            (`'socket 'pipe 'anon_inode` on Linux;
            `'socket 'pipe 'kqueue 'pshm 'psem 'fsevents 'netpolicy 'channel 'nexus`
            on Darwin); name is the kernel's name for it; id is the kernel's
            number for a socket or pipe.

            An internet socket adds proto (`'tcp 'udp 'raw` or `'icmp`), family
            (4 or 6) and port, its local port.

            Linux reads the /proc/PID cwd, root, exe and fd links and the maps
            lines, so a descriptor's name is its link's text whatever the type
            (`socket:[INODE]`, `anon_inode:[eventfd]`), and joins a socket to
            /proc/net by its inode; Darwin asks proc_pidinfo and
            proc_pidfdinfo, names only a file, by its path, gives a socket its
            kernel handle as both id and ino, and reports a root only for a
            chrooted process. Only the process's owner or root may read them.
            nil when the process is gone or the kernel will not say."
        (returns ANY "LIST of file records, or nil")
        (sample "(Assoc get 'fd (first (Host files (Sys getpid) 'fd)))" "0")
        (sample "(Assoc get 'name (first (Host files (Sys getpid) 'cwd)))" "\"/Users/me/src\""))
      (def want (if (null? uses) (lit (cwd root exe fd map)) uses))
      (if (eq? (Host %backend) (lit darwin)) (Host %darwin-files pid want) (Host %linux-files pid want)))

    (method %file-record (self (param use SYMBOL "cwd root exe fd or map")
                               (param fd ANY "Descriptor, or nil")
                               (param dev ANY "INTEGER, or nil")
                               (param ino ANY "INTEGER, or nil")
                               (param type ANY "SYMBOL, or nil")
                               (param name ANY "STRING, or nil")
                               (param id ANY "INTEGER, or nil")
                               (param inet LIST "proto family port fields, or nil"))
      (doc "The files record for one thing a process has open."
        (returns ALIST "The record")
        (example "(Assoc get 'fd (Host %file-record 'fd 3 () () 'pipe () 7 ()))" "3")
        (example "(Assoc get 'id (Host %file-record 'fd 3 () () 'pipe () 7 ()))" "7"))
      (pair (pair (lit use) use)
        (pair (pair (lit fd) fd)
          (pair (pair (lit dev) dev)
            (pair (pair (lit ino) ino)
              (pair (pair (lit type) type)
                (pair (pair (lit name) name) (pair (pair (lit id) id) inet))))))))

    (method %file-set (self)
      (doc "A set of files by device and inode, for a walk that meets the same
            file many times: answers `(seen? dev ino)`, `#t` when the pair was
            already given and `#f` the first time, when it is added.

            The pairs sit in one zeroed region of 16-byte slots, opened by
            address: a list scanned per region made a walk over Firefox's 7,000
            regions and 2,000 files quadratic. A table holding 16,384 files
            answers `#f` for any more."
        (returns CALLABLE "(seen? dev ino)")
        (example "((fn (_ seen?) (seen? 1 2)) (Host %file-set))" "#f")
        (example "((fn (_ seen?) (seen? 1 2) (seen? 1 2)) (Host %file-set))" "#t"))
      (def slots 16384)
      (def b (Host %buf (* 16 slots)))
      (Host %call "memset" (Host %ptr b) 0 (* 16 slots))
      (def ->ptr (prim-ref (lit str) (lit ->ptr)))
      (def ref (prim-ref (lit ptr) (lit ref)))
      (def set (prim-ref (lit ptr) (lit set!)))
      (def i+ (prim-ref (lit int) (lit +)))
      (def i- (prim-ref (lit int) (lit -)))
      (def i* (prim-ref (lit int) (lit *)))
      (def i= (prim-ref (lit int) (lit =)))
      (def i& (prim-ref (lit int) (lit &)))
      (def i>> (prim-ref (lit int) (lit >>)))
      (def mask (i- slots 1))
      ; a slot is (ino dev); ino 0 marks it empty, and a walk gives no file inode 0
      (fn (_ dev ino)
        (def p (->ptr b))
        (def probe
          (fn (self i left)
            (def at (i* 16 i))
            (def k (ref p at 8))
            (match
              ((i= left 0) #f)
              ((i= k 0) (do (set p at ino 8) (set p (i+ at 8) dev 8) #f))
              ((if (i= k ino) (i= dev (ref p (i+ at 8) 8)) #f) #t)
              (#t (self (i& (i+ i 1) mask) (i- left 1))))))
        (probe (i& (i+ ino (i>> ino 14)) mask) slots)))

    (method %dev-ino (self (param path STRING "A path, followed through links"))
      (doc "The device and inode stat(2) reports for path, or nil when it
            cannot be stat'd, read where the platform's stat layout puts them."
        (returns ANY "PAIR (dev . ino), or nil")
        (example "(null? (Host %dev-ino \"/nonexistent/file\"))" "#t")
        (sample "(Host %dev-ino \"/\")" "(16777233 . 2)"))
      (def b (Host %buf 160))
      (if (< (%stat-door path b) 0) ()
        (let ((d (%dev-ino-read b 0)))
          (pair (Assoc get (lit dev) d) (Assoc get (lit ino) d)))))

    (method %linux-dev (self (param s STRING "MAJ:MIN in hexadecimal, as
                                              /proc/PID/maps writes it"))
      (doc "The device number this platform's makedev packs from a major and
            minor, so a maps line compares equal to stat(2)'s dev for the same
            file: glibc's on Linux, `major << 24 | minor` on Darwin, where a
            spec runs the Linux reader over a fixture."
        (returns INTEGER "The device")
        (example "(Host %maps-dev (Host %linux-dev \"08:01\"))" "\"08:01\"")
        (sample "(Host %linux-dev \"08:01\")" "2049 on Linux, 134217729 on Darwin"))
      (def colon (Str8 index-of ":" s))
      (def maj (Host %hex s))
      (def min (Host %hex (Str8 sub (+ colon 1) (Str8 length s) s)))
      (if os-darwin? (+ (* maj 16777216) min)
        (+ (* (& maj 4095) 256) (* (- maj (& maj 4095)) 4294967296)
           (& min 255) (* (- min (& min 255)) 4096))))

    (method %linux-sockets (self)
      (doc "The internet sockets /proc/net lists, by inode: an alist from each
            inode to its proto, family and local port, from tcp, udp, raw and
            icmp and their 6 twins.

            A table the kernel does not have is skipped."
        (returns ALIST "inode -> (proto family port) fields")
        (sample "(Assoc get 'port (Assoc get 21734 (Host %linux-sockets)))" "22, sshd's listening socket, on Linux"))
      ; sl local_address rem_address st queues tr tm->when retrnsmt uid timeout inode
      (def table
        (fn (_ name proto family acc)
          (def r (Host %fold-lines (Str8 append (Host proc-root) "/net/" name)
                   (fn (_ line acc)
                     (def f (Host %fields line))
                     (if (if (null? f) #t (str=? (first f) "sl")) acc
                       (let ((local (List ref 1 f)) (ino (Host %int (List ref 9 f))))
                         (if (null? ino) acc
                           (pair (pair ino (list (pair (lit proto) proto) (pair (lit family) family)
                                                 (pair (lit port) (Host %hex (Str8 sub (+ (Str8 index-of ":" local) 1) 4 local)))))
                                 acc)))))
                   acc))
          (if (null? r) acc r)))
      ((fn (self ts acc)
         (if (null? ts) acc
           (let ((t (first ts))) (self (rest ts) (table (first t) (first (rest t)) (first (rest (rest t))) acc)))))
       (lit (("tcp" tcp 4) ("tcp6" tcp 6) ("udp" udp 4) ("udp6" udp 6) ("raw" raw 4) ("raw6" raw 6) ("icmp" icmp 4) ("icmp6" icmp 6)))
       ()))

    (method %linux-files (self (param pid INTEGER "Process ID")
                               (param uses LIST "The uses to read"))
      (doc "files, from the /proc/PID cwd, root, exe and fd links and the maps
            lines: a link to a path is a file; any other spells its type before
            a colon and, for a socket or pipe, its inode between brackets. dev
            and ino are stat(2)'s through the link."
        (returns ANY "LIST of file records, or nil")
        (sample "(Assoc get 'use (first (Host %linux-files (Sys getpid) (list 'cwd))))" "cwd, on Linux"))
      (def dir (Str8 append (Host proc-root) "/" (Str8 str pid)))
      (def on? (fn (_ u) (List includes? u uses)))
      ; a link's record; socks is the /proc/net table, read once a process
      ; and only when one of its descriptors is a socket
      (def linked
        (fn (_ use fd path link socks)
          (def colon (if (null? link) () (Str8 index-of ":" link)))
          (def di (if (null? link) () (Host %dev-ino path)))
          (def at (fn (_ f) (if (null? di) () (f di))))
          (match
            ((null? link) ())
            ((Str8 starts? "/" link) (Host %file-record use fd (at first) (at rest) (lit file) link () ()))
            ((null? colon) (Host %file-record use fd (at first) (at rest) () link () ()))
            (#t (let ((type (Str8 ->sym (Str8 sub 0 colon link)))
                      (id (if (Str8 starts? "[" (Str8 sub (+ colon 1) 1 link))
                            (Host %int (Str8 sub (+ colon 2) (Str8 length link) link)) ())))
                  (Host %file-record use fd (at first) (at rest) type link id
                    (if (if (eq? type (lit socket)) (not (null? id)) #f) (Assoc get id socks) ())))))))
      (def read-link (fn (_ path) (guard (e ()) (File readlink path))))
      (def one
        (fn (_ use name)
          (def path (Str8 append dir "/" name))
          (if (on? use) (let ((r (linked use () path (read-link path) ()))) (if (null? r) () (list r))) ())))
      (def fds
        (if (on? (lit fd))
          (let ((fd-dir (Str8 append dir "/fd")))
            ; (fd path link) for each descriptor the kernel lists
            (def links
              (List reject null?
                (List map (fn (_ n)
                            (let ((fd (Host %int n)) (path (Str8 append fd-dir "/" n)))
                              (if (null? fd) () (list fd path (read-link path)))))
                  (guard (e ()) (File list-dir fd-dir)))))
            (def socks
              (if (List any? (fn (_ l) (let ((t (first (rest (rest l))))) (if (null? t) #f (Str8 starts? "socket:" t)))) links)
                (Host %linux-sockets) ()))
            (List sort-by (fn (_ r) (Assoc get (lit fd) r))
              (List reject null?
                (List map (fn (_ l) (linked (lit fd) (first l) (first (rest l)) (first (rest (rest l))) socks)) links))))
          ()))
      ; addr perms offset MAJ:MIN inode path: a file mapped more than once is one record
      (def maps
        (if (on? (lit map))
          (let ((seen? (Host %file-set)))
            (def r (Host %fold-lines (Str8 append dir "/maps")
                     (fn (_ line acc)
                       (def f (Host %fields line))
                       (def ino (if (< (List length f) 6) () (Host %int (List ref 4 f))))
                       (def slash (Str8 index-of "/" line))
                       (if (if (null? ino) #t (if (= ino 0) #t (null? slash))) acc
                         (let ((dev (Host %linux-dev (List ref 3 f))))
                           (if (seen? dev ino) acc
                             (pair (Host %file-record (lit map) () dev ino (lit file) (Str8 sub slash (Str8 length line) line) () ()) acc)))))
                     ()))
            (List reverse r))
          ()))
      (List append (one (lit cwd) "cwd") (one (lit root) "root") (one (lit exe) "exe") fds maps))

    (method %darwin-files (self (param pid INTEGER "Process ID")
                                (param uses LIST "The uses to read"))
      (doc "files: proc_pidinfo's PROC_PIDVNODEPATHINFO for the current and
            root directories, proc_pidpath for the executable, PROC_PIDLISTFDS
            for the descriptors, a struct proc_fdinfo (fd, type) each, then
            proc_pidfdinfo for a file's struct vnode_fdinfowithpath or a
            socket's struct socket_fdinfo or a pipe's struct pipe_fdinfo, and
            PROC_PIDREGIONPATHINFO's regions from address 0 up for the mapped
            files."
        (returns ANY "LIST of file records, or nil")
        (sample "(Assoc get 'use (first (Host %darwin-files (Sys getpid) (list 'cwd))))" "cwd, on Darwin"))
      ; straight off the context's primitives and the int doors, with no class
      ; call a record and a path read only for a file not already seen: a
      ; process can hold thousands of descriptors and map a few hundred files
      ; across thousands of regions
      (def c (Host %darwin-ctx))
      (def ref (first c))
      (def call (first (rest c)))
      (def make (first (rest (rest c))))
      (def ->ptr (first (rest (rest (rest c)))))
      (def pidinfo (first (rest (rest (rest (rest c))))))
      (def more (rest (rest (rest (rest (rest (rest (rest (rest (rest (rest c))))))))))) ; from cvt on
      (def cvt (first more))
      (def string-type (first (rest more)))
      (def pointer-type (first (rest (rest more))))
      (def integer-type (first (rest (rest (rest more)))))
      (def byte-len (first (rest (rest (rest (rest more))))))
      (def i+ (prim-ref (lit int) (lit +)))
      (def i- (prim-ref (lit int) (lit -)))
      (def i* (prim-ref (lit int) (lit *)))
      (def i< (prim-ref (lit int) (lit <)))
      (def i= (prim-ref (lit int) (lit =)))
      (def i& (prim-ref (lit int) (lit &)))
      (def i>> (prim-ref (lit int) (lit >>)))
      (def on? (fn (self u l) (if (null? l) #f (if (eq? u (first l)) #t (self u (rest l))))))
      (def rec
        (fn (_ use fd dev ino type name id inet)
          (pair (pair (lit use) use) (pair (pair (lit fd) fd) (pair (pair (lit dev) dev) (pair (pair (lit ino) ino)
            (pair (pair (lit type) type) (pair (pair (lit name) name) (pair (pair (lit id) id) inet)))))))))
      (def info (make 2352))
      (def ip (->ptr info))
      (def base (cvt ip integer-type))
      ; the C string in info at off, nil when empty
      (def path-at
        (fn (_ off)
          (def s (cvt (cvt (i+ base off) pointer-type) string-type))
          (if (i= 0 (byte-len s)) () s)))
      ; struct proc_vnodepathinfo: the current directory's vnode_info_path, then
      ; the root's, 1176 bytes each, its stat's dev at 0 and ino at 8, the path at 152
      (def dir
        (fn (_ use off)
          (def p (if (on? use uses) (path-at (i+ off 152)) ()))
          (if (null? p) () (list (rec use () (ref ip off 4) (ref ip (i+ off 8) 8) (lit file) p () ())))))
      (def dirs
        (if (if (if (on? (lit cwd) uses) #t (on? (lit root) uses)) (i= 2352 (call pidinfo pid 9 0 ip 2352)) #f)
          (let ((cwd (dir (lit cwd) 0))) (if (null? cwd) (dir (lit root) 1176) (pair (first cwd) (dir (lit root) 1176))))
          ()))
      (def exe
        (let ((p (if (on? (lit exe) uses) (Host exe pid) ())))
          (if (null? p) ()
            (let ((di (Host %dev-ino p)))
              (list (rec (lit exe) () (if (null? di) () (first di)) (if (null? di) () (rest di)) (lit file) p () ()))))))
      ; PROX_FDTYPE_*
      (def types (lit ((0 . atalk) (1 . file) (2 . socket) (3 . pshm) (4 . psem) (5 . kqueue)
                       (6 . pipe) (7 . fsevents) (9 . netpolicy) (10 . channel) (11 . nexus))))
      (def fdinfo (if (on? (lit fd) uses) (Host %sym "proc_pidfdinfo") ()))
      ; struct vnode_fdinfowithpath is 1200 bytes: its stat's dev at 24 and
      ; ino at 32, the path at 176
      (def file
        (fn (_ fd)
          (if (i= 1200 (call fdinfo pid fd 2 ip 1200))
            (rec (lit fd) fd (ref ip 24 4) (ref ip 32 8) (lit file) (path-at 176) () ())
            (rec (lit fd) fd () () (lit file) () () ()))))
      ; struct socket_fdinfo is 792 bytes: soi_so at 160, soi_type 176,
      ; soi_protocol 180, soi_family 184, soi_kind 256; an internet socket's
      ; in_sockinfo at 264, its local port at 268 in network order.  A
      ; SOCK_RAW socket is raw whatever its protocol, as Linux lists every
      ; one in /proc/net/raw, and only a datagram ICMP socket is icmp
      (def socket
        (fn (_ fd)
          (if (i= 792 (call fdinfo pid fd 3 ip 792))
            (let ((so (ref ip 160 8)) (proto (ref ip 180 4)) (family (ref ip 184 4)) (kind (ref ip 256 4)))
              (def port (ref ip 268 2))
              (rec (lit fd) fd () so (lit socket) () so
                (if (if (if (i= kind 1) #t (i= kind 2)) (if (i= family 2) #t (i= family 30)) #f)
                  (list (pair (lit proto)
                              (match ((i= 3 (ref ip 176 4)) (lit raw))
                                     ((i= proto 6) (lit tcp)) ((i= proto 17) (lit udp))
                                     ((if (i= proto 1) #t (i= proto 58)) (lit icmp)) (#t (lit raw))))
                        (pair (lit family) (if (i= family 2) 4 6))
                        (pair (lit port) (i+ (i* 256 (i& port 255)) (i>> port 8))))
                  ())))
            (rec (lit fd) fd () () (lit socket) () () ()))))
      ; struct pipe_fdinfo is 184 bytes, pipe_handle at 160
      (def pipe
        (fn (_ fd)
          (rec (lit fd) fd () () (lit pipe) () (if (i= 184 (call fdinfo pid fd 6 ip 184)) (ref ip 160 8) ()) ())))
      (def one
        (fn (_ fd t)
          (match
            ((i= t 1) (file fd))
            ((i= t 2) (socket fd))
            ((i= t 6) (pipe fd))
            (#t (rec (lit fd) fd () () (Assoc get t types) () () ())))))
      ; with no buffer the kernel answers the table's size; room for a few
      ; more, since descriptors can open between the two calls
      (def want (if (null? fdinfo) 0 (call pidinfo pid 1 0 0 0)))
      (def fds
        (if (if (i< 0 want) (i< want 100000000) #f)
          (let ((b (make (i+ want 128))))
            (def bp (->ptr b))
            (def got (call pidinfo pid 1 0 bp (i+ want 128)))
            (def go
              (fn (self i acc)
                (if (i< i 0) acc
                  (self (i- i 1) (pair (one (ref bp (i* 8 i) 4) (ref bp (i+ (i* 8 i) 4) 4)) acc)))))
            ; got is the bytes PROC_PIDLISTFDS wrote, a struct proc_fdinfo of 8 a descriptor
            (if (if (i< 0 got) (i< got (i+ want 129)) #f) (go (i- ((prim-ref (lit int) (lit /)) got 8) 1) ()) ()))
          ()))
      ; struct proc_regionwithpathinfo is 1272 bytes: pri_address at 80 and
      ; pri_size at 88, then the vnode_info_path at 96, its stat's dev at 96
      ; and ino at 104, the path at 248.  A file is one record however many
      ; regions map it, its path read the first time; a region with no file
      ; has inode 0
      (def maps
        (if (on? (lit map) uses)
          (let ((seen? (Host %file-set)))
            (def go
              (fn (self addr acc)
                (if (if (i= 1272 (call pidinfo pid 8 addr ip 1272)) (i< addr (i+ (ref ip 80 8) (ref ip 88 8))) #f)
                  (let ((next (i+ (ref ip 80 8) (ref ip 88 8))) (dev (ref ip 96 4)) (ino (ref ip 104 8)))
                    (if (if (i= ino 0) #t (seen? dev ino)) (self next acc)
                      (let ((p (path-at 248)))
                        (self next (if (null? p) acc (pair (rec (lit map) () dev ino (lit file) p () ()) acc))))))
                  acc)))
            (List reverse (go 0 ())))
          ()))
      (List append dirs exe fds maps))

    (method holders (self (param path STRING "A path, followed through links")
                        . (param mount? BOOL "`#t` to ask for its whole file
                                              system instead"))
      (doc "The processes that hold a path: as their working directory, root or
            executable, through a descriptor or a mapping, in pid order; with
            `mount?` `#t`, those that hold anything on the path's file system.

            Darwin asks the kernel, with proc_listpidspath
            (PROC_LISTPIDSPATH_PATH_IS_VOLUME for the file system); Linux reads
            each process's files records and compares the device and inode. A
            process whose files this user may not read is not among them. nil
            when the path will not stat."
        (returns ANY "LIST of pids, or nil")
        (sample "(List includes? (Sys getpid) (Host holders \".\"))" "#t"))
      (def whole (if (null? mount?) #f (first mount?)))
      (if (null? (Host %dev-ino path)) ()
        (if (eq? (Host %backend) (lit darwin)) (Host %darwin-holders path whole) (Host %linux-holders path whole))))

    (method %darwin-holders (self (param path STRING "A path that stats")
                                  (param whole BOOL "Its file system rather than the
                                                     path"))
      (doc "holders, from proc_listpidspath over PROC_ALL_PIDS: the kernel
            walks each process's descriptors, directories, text and mappings.

            The buffer has room for the process table proc_listpids reports,
            and a few hundred more."
        (returns LIST "Pids")
        (sample "(List includes? (Sys getpid) (Host %darwin-holders \".\" #f))" "#t, on Darwin"))
      (def ref (prim-ref (lit ptr) (lit ref)))
      (def want (Host %call "proc_listpids" 1 0 0 0))
      (def size (+ (if (< want 0) 0 want) 1024))
      (def b (Host %buf size))
      (def p (Host %ptr b))
      (def got (Host %call "proc_listpidspath" 1 0 path (if whole 1 0) p size))
      (def go (fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (ref p (* 4 i) 4) acc)))))
      (if (<= got 0) () (List sort < (go (- (/ got 4) 1) ()))))

    (method %linux-holders (self (param path STRING "A path that stats")
                                 (param whole BOOL "Its file system rather than the
                                                    path"))
      (doc "holders, from each /proc/PID: the cwd, root and exe links and the
            fd links stat'd, then the maps text searched for the path's
            ` MAJ:MIN INODE ` (or with whole, ` MAJ:MIN `) as the kernel prints
            it, one strstr over the file.

            A process is read only as far as its first match."
        (returns LIST "Pids")
        (sample "(List includes? (Sys getpid) (Host %linux-holders \".\" #f))" "#t, on Linux"))
      (def id (Host %dev-ino path))
      (def root (Host proc-root))
      (def hit?
        (fn (_ p)
          (def di (Host %dev-ino p))
          (if (null? di) #f (if (= (first di) (first id)) (if whole #t (= (rest di) (rest id))) #f))))
      (def key (Str8 append " " (Host %maps-dev (first id)) (if whole " " (Str8 append " " (Str8 str (rest id)) " "))))
      (def holds?
        (fn (_ pid)
          (def dir (Str8 append root "/" pid))
          (def fds (guard (e ()) (File list-dir (Str8 append dir "/fd"))))
          (match
            ((List any? (fn (_ n) (hit? (Str8 append dir "/" n))) (lit ("cwd" "root" "exe"))) #t)
            ((List any? (fn (_ n) (hit? (Str8 append dir "/fd/" n))) fds) #t)
            (#t (let ((text (Host %read (Str8 append dir "/maps"))))
                  (if (null? text) #f (not (= 0 (Host %call "strstr" text key)))))))))
      (def pids (List filter (fn (_ n) (not (null? (Host %int n)))) (guard (e ()) (File list-dir root))))
      (List sort < (List map (fn (_ n) (Host %int n)) (List filter holds? pids))))

    (method %maps-dev (self (param dev INTEGER "A device number, as stat(2)
                                                reports it"))
      (doc "The device as /proc/PID/maps prints it, MAJ:MIN in lower-case
            hexadecimal, two digits at least: `%linux-dev` read backwards, in
            this platform's encoding."
        (returns STRING "MAJ:MIN")
        (example "(Host %maps-dev (Host %linux-dev \"fd:1a\"))" "\"fd:1a\"")
        (sample "(Host %maps-dev 2049)" "\"08:01\" on Linux"))
      ; the int doors: a caller's dialect may read / as the tower's division
      (def i/ (prim-ref (lit int) (lit /)))
      (def i& (prim-ref (lit int) (lit &)))
      (def i+ (prim-ref (lit int) (lit +)))
      (def i- (prim-ref (lit int) (lit -)))
      (def i< (prim-ref (lit int) (lit <)))
      ; glibc's major takes the word's bits from 32 up; a 4-byte word has none
      (def hi (if (< %word-size 8) 0 (let ((h (i/ dev (<< 65536 16)))) (i- h (i& h 4095)))))
      (def maj (if os-darwin? (i/ dev 16777216) (i+ (i& (i/ dev 256) 4095) hi)))
      (def min (if os-darwin? (i& dev 16777215) (i+ (i& dev 255) (i- (i/ dev 4096) (i& (i/ dev 4096) 255)))))
      (def digits "0123456789abcdef")
      (def hex
        (fn (self n acc)
          (def s (Str8 append (Str8 sub (i& n 15) 1 digits) acc))
          (if (i< n 16) (if (i< (Str8 length s) 2) (Str8 append "0" s) s) (self (i/ n 16) s))))
      (Str8 append (hex maj "") ":" (hex min "")))

    (method regions (self (param pid INTEGER "Process ID"))
      (doc "The process's memory mappings one record a region, in address
            order, as BusyBox's pmap reads /proc/PID/smaps: start, the region's
            address, its 64 bits as a signed integer (negative in the top half
            of the address space, as Linux's `[vsyscall]` is); size, its length
            in bytes; mode, four characters of permissions (r, w, x or a dash,
            then p for private or s for shared); name, the mapped file's path
            or the kernel's name for the region, nil for an anonymous one; and
            pss, private-dirty and swap in bytes.

            Darwin walks the regions with proc_pidinfo's
            PROC_PIDREGIONPATHINFO, takes the path of the file a region maps,
            counts a region's dirtied pages as private for a private or
            copy-on-write region, and reports no pss; it answers only for this
            user's processes unless running as root. nil when the process is
            gone or the kernel will not say."
        (returns ANY "LIST of ((start . ADDR) (size . B) (mode . STRING)
                      (name . STRING) (pss . B) (private-dirty . B)
                      (swap . B)), or nil")
        (sample "(< 0 (List length (Host regions (Sys getpid))))" "#t"))
      (if (eq? (Host %backend) (lit darwin)) (Host %darwin-regions pid) (Host %linux-regions pid)))

    (method %region-record (self (param v LIST "start size mode name pss
                                                private-dirty swap"))
      (doc "The region record for seven fields in its order."
        (returns ALIST "The region record")
        (example "(Assoc get 'mode (Host %region-record (list 4096 8192 \"r-xp\" \"/bin/sh\" 0 0 0)))" "\"r-xp\""))
      (def go (fn (self ks vs) (if (null? ks) () (pair (pair (first ks) (first vs)) (self (rest ks) (rest vs))))))
      (go (lit (start size mode name pss private-dirty swap)) v))

    (method %linux-regions (self (param pid INTEGER "Process ID"))
      (doc "regions, from /proc/PID/smaps, read a line at a time, BusyBox's
            pmap over the same lines."
        (returns ANY "LIST of region records, or nil")
        (sample "(Assoc get 'mode (first (Host %linux-regions (Sys getpid))))" "\"r--p\", on Linux"))
      ; the byte primitives and the int doors, as %linux-maps reads
      (def len (prim-ref (lit str) (lit byte-len)))
      (def sub (prim-ref (lit str) (lit byte-sub)))
      (def at (prim-ref (lit str) (lit byte-ref)))
      (def i+ (prim-ref (lit int) (lit +)))
      (def i- (prim-ref (lit int) (lit -)))
      (def i* (prim-ref (lit int) (lit *)))
      (def i< (prim-ref (lit int) (lit <)))
      (def i= (prim-ref (lit int) (lit =)))
      (def starts?
        (fn (_ p l)
          (def n (len p))
          (def go (fn (self i) (if (i< i n) (if (i= (at p i) (at l i)) (self (i+ i 1)) #f) #t)))
          (if (i< (len l) n) #f (go 0))))
      (def skip
        (fn (self l i space?)
          (if (i< i (len l)) (if (eq? (i= (at l i) 32) space?) (self l (i+ i 1) space?) i) i)))
      (def num
        (fn (self l i acc)
          (if (i< i (len l))
            (let ((b (at l i)))
              (if (if (i< b 48) #t (i< 57 b)) acc (self l (i+ i 1) (i+ (i* acc 10) (i- b 48)))))
            acc)))
      (def kb (fn (_ l key) (i* 1024 (num l (skip l (len key) #t) 0))))
      ; the region being read heads ACC, as its seven fields; SET answers
      ; ACC with field I of that region replaced
      (def put
        (fn (self i n v) (if (i= i 0) (pair n (rest v)) (pair (first v) (self (i- i 1) n (rest v))))))
      (def set (fn (_ i n acc) (if (null? acc) acc (pair (put i n (first acc)) (rest acc)))))
      (def dash
        (fn (self l i) (if (i< i (len l)) (if (i= (at l i) 45) i (self l (i+ i 1))) ())))
      ; a region's header: START-END PERMS OFFSET DEV INODE [PATH]
      (def header
        (fn (_ l d acc)
          (def start (Host %hex l))
          (def perms (skip l (skip l 0 #f) #t))
          (def field (fn (self i k) (if (i= k 0) i (self (skip l (skip l i #f) #t) (i- k 1)))))
          (def from (field perms 4))
          (pair (list start (i- (Host %hex (sub l (i+ d 1) (i- (len l) (i+ d 1)))) start)
                      (sub l perms 4) (if (i< from (len l)) (sub l from (i- (len l) from)) ())
                      0 0 0)
                acc)))
      (def line
        (fn (_ l acc)
          (match
            ((starts? "Pss:" l) (set 4 (kb l "Pss:") acc))
            ((starts? "Private_Dirty:" l) (set 5 (kb l "Private_Dirty:") acc))
            ((starts? "Swap:" l) (set 6 (kb l "Swap:") acc))
            (#t (let ((d (dash l 0))) (if (null? d) acc (header l d acc)))))))
      (def rs (Host %fold-lines (Str8 append (Host proc-root) "/" (Str8 str pid) "/smaps") line ()))
      (def go (fn (self rs acc) (if (null? rs) acc (self (rest rs) (pair (Host %region-record (first rs)) acc)))))
      (go rs ()))

    (method %darwin-regions (self (param pid INTEGER "Process ID"))
      (doc "regions, from proc_pidinfo's PROC_PIDREGIONPATHINFO, one struct
            proc_regionwithpathinfo a region from address 0 up."
        (returns ANY "LIST of region records, or nil")
        (sample "(Assoc get 'mode (first (Host %darwin-regions (Sys getpid))))" "\"r-xp\", on Darwin"))
      ; the context's primitives and the int doors, as %darwin-maps reads
      (def c (Host %darwin-ctx))
      (def ref (first c))
      (def call (first (rest c)))
      (def pidinfo (first (rest (rest (rest (rest c))))))
      (def i+ (prim-ref (lit int) (lit +)))
      (def i* (prim-ref (lit int) (lit *)))
      (def i< (prim-ref (lit int) (lit <)))
      (def i= (prim-ref (lit int) (lit =)))
      (def i& (prim-ref (lit int) (lit &)))
      (def page (Host %page-size))
      (def ri ((first (rest (rest c))) 1272))
      (def p ((first (rest (rest (rest c)))) ri))
      (def at (fn (_ off n) (ref p off n)))
      (def least (fn (_ a b) (if (i< a b) a b)))
      (def bit (fn (_ prot b ch) (if (i= 0 (i& prot b)) "-" ch)))
      ; one region's record: struct proc_regioninfo, then vip_path at 248
      (def region
        (fn (_)
          (def prot (at 0 4))
          (def mode (at 60 4))
          ; SM_COW 1, SM_PRIVATE 2, SM_EMPTY 3, SM_PRIVATE_ALIASED 6: the region's own pages
          (def private? (if (i= mode 1) #t (if (i= mode 2) #t (if (i= mode 3) #t (i= mode 6)))))
          ; SM_SHARED 4, SM_TRUESHARED 5, SM_SHARED_ALIASED 7
          (def shared? (if (i= mode 4) #t (if (i= mode 5) #t (i= mode 7))))
          (def path (Host %cstr-at ri 248 1024))
          (Host %region-record
            (list (at 80 8) (at 88 8)
                  (Str8 append (bit prot 1 "r") (bit prot 2 "w") (bit prot 4 "x") (if shared? "s" "p"))
                  (if (str=? path "") () path)
                  ()
                  (if private? (least (i* page (at 48 4)) (i* page (at 64 4))) 0)
                  (i* page (at 44 4))))))
      ; the walk ends where proc_pidinfo writes no whole struct, or at a
      ; region that does not end past the address asked for
      (def go
        (fn (self addr acc)
          (if (if (i= 1272 (call pidinfo pid 8 addr p 1272)) (i< addr (i+ (at 80 8) (at 88 8))) #f)
            (let ((r (region))) (self (i+ (at 80 8) (at 88 8)) (pair r acc)))
            acc)))
      (def rs (go 0 ()))
      (def rev (fn (self rs acc) (if (null? rs) acc (self (rest rs) (pair (first rs) acc)))))
      (if (null? rs) () (rev rs ())))

    (method %linux-btime (self)
      (doc "The boot time /proc/stat records, the base of a process's start time."
        (returns INTEGER "Unix seconds")
        (sample "(Host %linux-btime)" "1790652922, on Linux"))
      (Host %line-value (Host %lines "stat") "btime"))

    (method %linux-processes (self)
      (doc "processes, from /proc/PID/stat; a process that exits mid-walk is left out."
        (returns LIST "Process records")
        (sample "(Assoc get 'comm (first (Host %linux-processes)))" "\"init\", on Linux"))
      ; the walk's constants asked once, and each record read by the plain
      ; function: a Host call costs thousands of objects, a process a dozen
      (def btime (Host %linux-btime))
      (def hz (Host %hz))
      (def page (Host %page-size))
      (def root (str-append (Host proc-root) "/"))
      (def go
        (fn (self names acc)
          (if (null? names) acc
            (let ((id (%number-at (first names) 0 (str-byte-len (first names)))))
              (if (null? id) (self (rest names) acc)
                (let ((r (%proc-record btime hz page (str-append root (first names)) (first id))))
                  (self (rest names) (if (null? r) acc (pair r acc)))))))))
      (%reverse-onto (go (File list-dir (Host proc-root)) ()) ()))

    (method %linux-record (self (param btime INTEGER "Boot time, unix seconds")
                                (param name STRING "The pid, as its /proc directory
                                                    is named"))
      (doc "One process's record from /proc/PID/stat, or nil when it is gone."
        (returns ANY "A process record, or nil")
        (sample "(Assoc get 'comm (Host %linux-record (Host %linux-btime) \"1\"))" "\"init\", on Linux"))
      (Host %linux-record-at btime (str-append (str-append (Host proc-root) "/") name) (Host %int name)))

    (method %linux-record-at (self (param btime INTEGER "Boot time, unix seconds")
                                   (param dir STRING "A /proc/PID or
                                                      /proc/PID/task/TID directory")
                                   (param id INTEGER "The pid or thread id the
                                                      directory is named for"))
      (doc "A record from a directory's stat file, or nil when it is gone:
            unreadable, or read empty or cut short before comm's ) by a process
            that exited mid-read. comm is read between the first ( and the last
            ), since a name may hold either.

            A field past the end of a short line is nil."
        (returns ANY "A process record, or nil")
        (sample "(Assoc get 'pid (Host %linux-record-at (Host %linux-btime) \"/proc/1/task/1\" 1))" "1, on Linux"))
      (%proc-record btime (Host %hz) (Host %page-size) dir id))

    (method %owner (self (param path STRING "A /proc/PID directory"))
      (doc "The uid and gid owning a path, as BusyBox's ps reads a process's
            user and group."
        (returns ANY "PAIR (uid . gid), or nil")
        (example "(null? (Host %owner \"/nonexistent/file\"))" "#t")
        (sample "(Host %owner \"/\")" "(0 . 0)"))
      (%proc-owner path))

    (method %real-ids (self (param dir STRING "A /proc/PID directory"))
      (doc "The real uid and gid, the first number of /proc/PID/status's Uid:
            and Gid: lines, as BusyBox's ps reads ruser and rgroup."
        (returns ANY "PAIR (ruid . rgid), or nil")
        (sample "(Host %real-ids \"/proc/1\")" "(0 . 0), on Linux"))
      (%proc-real-ids dir))

    (method %linux-args (self (param pid INTEGER "Process ID"))
      (doc "args, from /proc/PID/cmdline: the strings between its NUL bytes,
            split as each read lands, since a string holding a NUL cannot be
            carried whole."
        (returns ANY "LIST of strings, or nil")
        (sample "(Host %linux-args (Sys getpid))" "(\"x-bin\" \"--batch\"), on Linux"))
      (def fd (File open (Str8 append (Host proc-root) "/" (Str8 str pid) "/cmdline") (lit rdonly)))
      (if (< fd 0) ()
        (let ((buf (Host %buf 4096)) (at (prim-ref (lit str) (lit byte-ref))))
          ; one read's bytes onto (cur . done): cur is the argument being
          ; built, reversed bytes; done the finished ones, reversed
          (def chunk
            (fn (self i n cur done)
              (match
                ((>= i n) (pair cur done))
                ((= (at buf i) 0) (self (+ i 1) n () (pair (bytes->str (List reverse cur)) done)))
                (#t (self (+ i 1) n (pair (at buf i) cur) done)))))
          (def go
            (fn (self cur done)
              (def n (File read fd buf 4096))
              (if (> n 0)
                (let ((r (chunk 0 n cur done))) (self (first r) (rest r)))
                (List reverse (if (null? cur) done (pair (bytes->str (List reverse cur)) done))))))
          (def r (go () ()))
          (File close fd)
          (if (null? r) () r))))

    (method %nul-split (self (param s STRING "Bytes holding NUL-terminated strings")
                             (param from INTEGER "Where to start")
                             (param end INTEGER "Where to stop")
                             (param most INTEGER "Most strings to take"))
      (doc "The first most NUL-terminated strings between from and end."
        (returns LIST "Strings")
        (example "(Host %nul-split (bytes->str (list 97 0 98 99 0 100 0)) 0 7 2)" "(\"a\" \"bc\")"))
      (def go
        (fn (self i k acc)
          (if (if (>= i end) #t (>= k most)) (List reverse acc)
            (let ((piece (Host %cstr-at s i (- end i))))
              (self (+ i (Str8 length piece) 1) (+ k 1) (pair piece acc))))))
      (go from 0 ()))

    (method %sysctl-mib (self (param mib LIST "The name as integers")
                              (param n ANY "Buffer size, or nil to ask the
                                            kernel how much the value needs"))
      (doc "A sysctl value by numeric name, as `(region . length)`, or nil when
            the kernel refuses or answers nothing (no such process).

            With no size, the kernel is asked first, so the region is as large
            as the value and no larger."
        (returns ANY "PAIR (region . length), or nil")
        (sample "(rest (Host %sysctl-mib (list 6 3) 4))" "4, hw.ncpu's four bytes, on Darwin"))
      (def set (prim-ref (lit ptr) (lit set!)))
      (def set-word (prim-ref (lit ptr) (lit set-word!)))
      (def words ((fn (self l n) (if (null? l) n (self (rest l) (+ n 1)))) mib 0))
      (def name (Host %buf (* 4 words)))
      ; the name a word at a time, by hand: a List method costs a call tens of
      ; thousands of objects to enter
      (def put (fn (self ns off) (if (null? ns) () (do (set (Host %ptr name) off (first ns) 4) (self (rest ns) (+ off 4))))))
      (put mib 0)
      (def len (Host %buf 8))
      (def ask
        (fn (_ b size)
          (set-word (Host %ptr len) 0 size)
          (Host %call "sysctl" (Host %ptr name) words (if (null? b) 0 (Host %ptr b)) (Host %ptr len) 0 0)))
      (def size (if (null? n) (if (< (ask () 0) 0) 0 (Host %int-at len 0 8)) n))
      (if (= size 0) ()
        (let ((b (Host %buf size)))
          (if (< (ask b size) 0) ()
            (let ((got (Host %int-at len 0 8))) (if (= 0 got) () (pair b got)))))))

    (method %darwin-processes (self)
      (doc "processes, from kern.proc.all and proc_pidinfo. The table is asked
            for its size first and given room for a few more processes, since
            it can grow between the two calls."
        (returns LIST "Process records")
        (sample "(List length (Host %darwin-processes))" "772, on Darwin"))
      (def need (+ (Host %sysctl-size "kern.proc.all") (* 64 648)))
      (def len (Host %buf 8))
      (def b (Host %buf need))
      ((prim-ref (lit ptr) (lit set-word!)) (Host %ptr len) 0 need)
      (if (< (Host %call "sysctlbyname" "kern.proc.all" (Host %ptr b) (Host %ptr len) 0 0) 0) ()
        (let ((ctx (Host %darwin-ctx)) (n (/ (Host %int-at len 0 8) 648)))
          (def go (fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (Host %darwin-record b (* i 648) ctx) acc)))))
          (go (- n 1) ()))))

    (method %darwin-ctx (self)
      (doc "What reading Darwin's process records needs, fetched once a process
            rather than once a field: the pointer and conversion primitives,
            the type handles, proc_pidinfo, getsid and sysctl resolved, and the
            Mach timebase.

            Cached in ctx; the image recache hook clears it, since a resolved
            symbol is a fact of the process that resolved it."
        (returns LIST "(ref call make ->ptr proc_pidinfo getsid numer denom
                       sysctl set! cvt string-type pointer-type integer-type
                       byte-len byte-ref)")
        (sample "(List length (Host %darwin-ctx))" "16, on Darwin"))
      (when (null? (Host ctx))
        (let ((ref (prim-ref (lit ptr) (lit ref)))
              (call (prim-ref (lit ptr) (lit call)))
              (make (prim-ref (lit str) (lit make)))
              (->ptr (prim-ref (lit str) (lit ->ptr)))
              (t (Host %types)))
          (def tb (make 8))
          (call (Host %sym "mach_timebase_info") (->ptr tb))
          (Host ctx
            (list ref call make ->ptr (Host %sym "proc_pidinfo") (Host %sym "getsid")
                  (ref (->ptr tb) 0 4) (ref (->ptr tb) 4 4)
                  (Host %sym "sysctl") (prim-ref (lit ptr) (lit set!))
                  (prim-ref (lit convert) (lit to))
                  (first t) (first (rest t)) (first (rest (rest t)))
                  (prim-ref (lit str) (lit byte-len)) (prim-ref (lit str) (lit byte-ref))))))
      (Host ctx))

    (method %darwin-record (self (param b STRING "kinfo_proc rows")
                                 (param o INTEGER "This row's offset")
                                 (param ctx LIST "What %darwin-ctx answers"))
      (doc "One process's record from its kinfo_proc row, with proc_pidinfo's
            task info where the kernel gives it. state is Z or T from p_stat
            (SZOMB, SSTOP); otherwise p_stat reads SRUN for nearly every
            process, so R or S comes from the task info's running-thread count,
            as Darwin's ps decides it, and is nil where the task info is
            refused."
        (returns ALIST "A process record")
        (sample "(Assoc get 'comm (Host process 1))" "\"launchd\": process reads its row through this, on Darwin"))
      ; every field a ptr ref at its offset: a class call a field cost a
      ; record hundreds of thousands of objects
      (def ref (first ctx))
      (def call (first (rest ctx)))
      (def make (first (rest (rest ctx))))
      (def ->ptr (first (rest (rest (rest ctx)))))
      (def more (rest (rest (rest (rest ctx)))))
      (def p (->ptr b))
      (def at (fn (_ off n) (ref p (+ o off) n)))
      (def signed (fn (_ v top) (if (< v top) v (- v (* 2 top)))))
      (def pid (at 40 4))
      (def stat (at 36 1))
      (def tdev (signed (at 572 4) 2147483648))
      (def ti (make 96))
      (def tp (->ptr ti))
      (def ok (= 96 (Sys %sign-fold (call (first more) pid 4 0 tp 96))))
      (def task (fn (_ off n) (if ok (ref tp off n) ())))
      (def numer (first (rest (rest more))))
      (def denom (first (rest (rest (rest more)))))
      ; whole nanoseconds, by the int door: with the tower loaded / answers a fraction
      (def ns (fn (_ t) (if ok ((prim-ref (lit int) (lit /)) (* t numer) denom) ())))
      (def sid (Sys %sign-fold (call (first (rest more)) pid)))
      (list (pair (lit pid) pid)
            (pair (lit ppid) (at 560 4))
            (pair (lit pgid) (at 564 4))
            (pair (lit sid) (if (< sid 0) () sid))
            ; e_ucred's uid and first group are the effective ids; e_pcred
            ; holds the real ones
            (pair (lit uid) (at 420 4))
            (pair (lit gid) (at 428 4))
            (pair (lit ruid) (at 392 4))
            (pair (lit rgid) (at 400 4))
            (pair (lit state) (match ((= stat 5) "Z") ((= stat 4) "T") ((not ok) ()) ((> (task 88 4) 0) "R") (#t "S")))
            (pair (lit comm) (Host %cstr-at b (+ o 243) 17))
            (pair (lit tty) (if (= tdev -1) () tdev))
            ; dev_t: the major in the top 8 bits, the minor in the low 24
            (pair (lit tty-major) (if (= tdev -1) () (& (>> tdev 24) 255)))
            (pair (lit tty-minor) (if (= tdev -1) () (& tdev 16777215)))
            (pair (lit nice) (signed (at 242 1) 128))
            (pair (lit start) (at 0 8))
            (pair (lit threads) (task 84 4))
            (pair (lit vsz) (task 0 8))
            (pair (lit rss) (task 8 8))
            (pair (lit utime) (ns (task 16 8)))
            (pair (lit stime) (ns (task 24 8)))
            (pair (lit processor) ())))

    (method %darwin-args (self (param pid INTEGER "Process ID"))
      (doc "args, from kern.procargs2: argc, the executable's path, padding
            NULs, then the argc strings."
        (returns ANY "LIST of strings, or nil")
        (sample "(Host %darwin-args (Sys getpid))" "(\"x-bin\" \"--batch\"), on Darwin"))
      ; straight off the context's primitives: ps reads this for every
      ; process, and a class call a step cost each read tens of thousands
      ; of objects
      (def c (Host %darwin-ctx))
      (def ref (first c))
      (def call (first (rest c)))
      (def make (first (rest (rest c))))
      (def ->ptr (first (rest (rest (rest c)))))
      (def more (rest (rest (rest (rest (rest (rest (rest (rest c)))))))))
      (def sysctl (first more))
      (def set (first (rest more)))
      (def cvt (first (rest (rest more))))
      (def string-type (first (rest (rest (rest more)))))
      (def pointer-type (first (rest (rest (rest (rest more))))))
      (def integer-type (first (rest (rest (rest (rest (rest more)))))))
      (def byte-len (first (rest (rest (rest (rest (rest (rest more))))))))
      (def byte-at (first (rest (rest (rest (rest (rest (rest (rest more)))))))))
      (def name (make 12))
      (set (->ptr name) 0 1 4) (set (->ptr name) 4 49 4) (set (->ptr name) 8 pid 4)
      (def len (make 8))
      (def ask
        (fn (_ b size)
          ((prim-ref (lit ptr) (lit set-word!)) (->ptr len) 0 size)
          (Sys %sign-fold (call sysctl (->ptr name) 3 (if (null? b) 0 (->ptr b)) (->ptr len) 0 0))))
      (def size (if (< (ask () 0) 0) 0 (ref (->ptr len) 0 8)))
      (def b (if (= size 0) () (make size)))
      (if (if (null? b) #t (< (ask b size) 0)) ()
        (let ((end (ref (->ptr len) 0 8)) (base (cvt (->ptr b) integer-type)))
          ; the path is a C string: its length is one byte-len, not a walk
          (def skip-path (fn (_ i) (+ i (byte-len (cvt (cvt (+ base i) pointer-type) string-type)))))
          (def skip-nuls (fn (self i) (if (if (< i end) (= (byte-at b i) 0) #f) (self (+ i 1)) i)))
          ; each argument a C string at its address; its byte length is
          ; its length, and the next starts one past its NUL
          (def go
            (fn (self i k acc)
              (if (if (>= i end) #t (= k 0)) (List reverse acc)
                (let ((s (cvt (cvt (+ base i) pointer-type) string-type)))
                  (self (+ i (byte-len s) 1) (- k 1) (pair s acc))))))
          (go (skip-nuls (skip-path 4)) (ref (->ptr b) 0 4) ()))))

    ; --- users ----------------------------------------------------------------

    (method users (self)
      (doc "The logged-in sessions: utmp's user-process entries, as BusyBox's
            who and uptime count them: user tty host time pid. time is the
            login, in unix seconds."
        (returns LIST "Session records")
        (sample "(List map (fn (_ u) (Assoc get 'tty u)) (Host users))" "(\"console\" \"ttys000\")"))
      (List map (fn (_ e) (List reject (fn (_ f) (eq? (first f) (lit type))) e))
        (List filter (fn (_ e) (eq? (Assoc get (lit type) e) (lit user-process))) (Host utmp))))

    (method utmp (self)
      (doc "Every entry in libc's utmpx database with a user name
            (setutxent/getutxent, as BusyBox's `who -a` reads it): user tty
            host time pid type. type is the entry's kind: run-level, boot-time,
            new-time, old-time, init-process, login-process, user-process,
            dead-process, accounting, signature or shutdown-time (the last two
            Darwin's), or nil for one this table does not know. time is unix
            seconds."
        (returns LIST "Entry records")
        (sample "(List map (fn (_ e) (Assoc get 'type e)) (Host utmp))" "(user-process user-process)"))
      ; struct utmpx, (field offset width): Darwin's and glibc's differ
      (def lay
        (if os-darwin?
          (lit ((type 296 2) (pid 292 4) (line 260 32) (user 0 256) (host 320 256) (sec 304 8)))
          (lit ((type 0 2) (pid 4 4) (line 8 32) (user 44 32) (host 76 256) (sec 340 4)))))
      ; ut_type's numbers: the two libcs swap OLD_TIME and NEW_TIME
      (def types
        (if os-darwin?
          (lit ((1 . run-level) (2 . boot-time) (3 . old-time) (4 . new-time) (5 . init-process)
                (6 . login-process) (7 . user-process) (8 . dead-process) (9 . accounting)
                (10 . signature) (11 . shutdown-time)))
          (lit ((1 . run-level) (2 . boot-time) (3 . new-time) (4 . old-time) (5 . init-process)
                (6 . login-process) (7 . user-process) (8 . dead-process) (9 . accounting)))))
      (def row (fn (_ k) (rest (Assoc entry k lay))))
      ; getutxent answers its record's address as an integer, 0 at the end
      (def cvt (prim-ref (lit convert) (lit to)))
      (def pointer-type (first (rest (Host %types))))
      (def ->ptr (fn (_ a) (cvt a pointer-type)))
      (def int-at (fn (_ p k) (def r (row k)) ((prim-ref (lit ptr) (lit ref)) (->ptr p) (first r) (first (rest r)))))
      (def str-at (fn (_ p k)
        (def r (row k))
        (def s (Host %cstr-ptr (->ptr (+ p (first r)))))
        (if (> (Str8 length s) (first (rest r))) (Str8 sub 0 (first (rest r)) s) s)))
      (Host %call "setutxent")
      (def go
        (fn (self acc)
          (def p ((prim-ref (lit ptr) (lit call)) (Host %sym "getutxent")))
          (if (= 0 p) (List reverse acc)
            (self
              (if (str=? "" (str-at p (lit user))) acc
                (pair (list (pair (lit user) (str-at p (lit user)))
                            (pair (lit tty) (str-at p (lit line)))
                            (pair (lit host) (str-at p (lit host)))
                            (pair (lit time) (int-at p (lit sec)))
                            (pair (lit pid) (int-at p (lit pid)))
                            (pair (lit type) (Assoc get (int-at p (lit type)) types)))
                      acc))))))
      (def all (go ()))
      (Host %call "endutxent")
      all)))

; A resolved symbol is a fact of the process that resolved it: a process
; restored from an image resolves its own the first time it asks.
(image-recache-hook! (fn (_) (Host ctx ()) (Host hz ()) (Host page-size ())))

(doc (provide x/sys/host Host)
  (note "Linux reads sysinfo(2) and /proc; Darwin reads sysctl, the Mach host
         statistics, IOKit and proc_pidinfo over the dlopen FFI; both read
         utmpx through libc.")
  (sample "(Host load)" "(3.85 4.5 6.27)")
  "Host: boot time, load, memory, CPU time, counters, disks, interfaces,
   interrupts, processes and users, the same records on Linux and Darwin.")
