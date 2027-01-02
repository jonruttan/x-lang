; socket.x -- Socket: TCP over libc FFI, homed on the Socket class (#29).
;
; Extracted from logo/serve.x's proven plumbing (its constants were
; Darwin-only, hardcoded app-side; anyone wanting a TCP client rebuilt
; sockaddr packing from scratch). The FFI-libc route is deliberate: the
; syscall-number path would drag in Linux's socketcall indirection; libc
; socket()/bind()/... exist identically on both OSes.
;
; Blocking.  TCP is IPv4 or IPv6, `host` an address ("127.0.0.1", "::1"),
; never a name: resolve and resolve-all are the DNS doors.  UDP is IPv4 only.
; Failures raise label 'io Errs via (Err from-errno (Err errno-of r) ...).
(module x/sys/socket)

(import x/sys/posix)
(import x/type/class)
(import x/core/list)
(import x/type/gen)

; libc doors (cold: fetched once at load; calls go through ptr-call)
(import x/core/doors char->int ffi-dlopen ffi-dlsym int% int->ptr int/ mem-set ptr->str ptr-call ptr-ref ptr-ref-word ptr-set! str->ptr str-byte-ref str-make)
; Cached int prims (#335): port math is int-only; ambient % and /
; would ride the tower's op dispatch.
(def %sk-libc (ffi-dlopen () 1))
(def %sk (fn (_ name) (ffi-dlsym %sk-libc name)))
(def %c-socket (%sk "socket"))
(def %c-bind (%sk "bind"))
(def %c-listen (%sk "listen"))
(def %c-accept (%sk "accept"))
(def %c-connect (%sk "connect"))
(def %c-send (%sk "send"))
(def %c-recv (%sk "recv"))
(def %c-close (%sk "close"))
(def %c-setsockopt (%sk "setsockopt"))
(def %c-malloc (%sk "malloc"))
(def %c-free (%sk "free"))
; A region is zeroed with the engine's (mem set), not libc's memset.  glibc
; resolves memset to a routine picked for the processor, whose address has
; no name to look it up by again, and a state image cannot carry a pointer
; it cannot name: a library that loaded this module was refused its image
; on Linux.

; Per-OS socket-level constants. AF_INET=2 and SOCK_STREAM=1 agree on
; both; the SOL/SO pair does not.
(def %AF-INET 2)
(def %SOCK-STREAM 1)
(def %SOL-SOCKET (if os-darwin? 65535 1))
(def %SO-REUSEADDR (if os-darwin? 4 2))
; send(2)'s flag for a peer that has closed: EPIPE, not SIGPIPE, which would
; kill the process before any guard could see it
(def %MSG-NOSIGNAL (if os-darwin? 524288 16384))

(def %sk-set1! (fn (_ p off v) (ptr-set! p off v 1)))

; Sign-fold an FFI int return -- the canonical fold (and the full story:
; Linux ptr-call zero-extends libc's -1; Darwin sign-extends) is
; %sys-fold in x/sys/posix, imported above, which that module keeps private
; and serves as (Sys %sign-fold). One class call per socket syscall, beside
; the syscall itself; the name is kept for the call sites below.
(def %sk-fold (fn (_ r) (Sys %sign-fold r)))

; Parse a dotted quad into its four octets; label 'value Err on anything
; else (no DNS here by design).
(def %parse-quad
  (fn (_ host)
    (def parts (Str8 split "." host))
    (def octets
      (%map (fn (_ p)
             (if (str=? p "") (Err raise 'value (Str8 append "Socket: bad IPv4 address: " host) ())
               (%str->number p)))
           parts))
    (when (not (= (%length octets) 4))
      (Err raise 'value (Str8 append "Socket: bad IPv4 address: " host) ()))
    (List for-each
      (fn (_ o) (when (or (null? o) (< o 0) (> o 255))
                  (Err raise 'value (Str8 append "Socket: bad IPv4 address: " host) ())))
      octets)
    octets))

; Fill a fresh sockaddr_in (16 bytes, malloc'd -- caller frees): Darwin
; leads with a length byte + 1-byte family; Linux with a 2-byte family.
; Port is network order (big-endian) on both; addr defaults to INADDR_ANY.
(def %make-sockaddr-in
  (fn (_ port host)
    (def addr (int->ptr (ptr-call %c-malloc 16)))
    (mem-set addr 0 16)
    (if os-darwin?
      (do (%sk-set1! addr 0 16) (%sk-set1! addr 1 %AF-INET))
      (do (%sk-set1! addr 0 %AF-INET) (%sk-set1! addr 1 0)))
    (%sk-set1! addr 2 (int/ port 256))
    (%sk-set1! addr 3 (int% port 256))
    (unless (null? host)
      (let ((o (%parse-quad host)))
        (%sk-set1! addr 4 (List ref 0 o))
        (%sk-set1! addr 5 (List ref 1 o))
        (%sk-set1! addr 6 (List ref 2 o))
        (%sk-set1! addr 7 (List ref 3 o))))
    addr))

; Raise a label 'io Err for a failed call (fetch errno FIRST -- any
; intervening libc call clobbers it), freeing addr if given.
(def %sk-fail
  (fn (_ r op detail addr)
    (def en (Err errno-of r))
    (unless (null? addr) (ptr-call %c-free addr))
    (error (Err from-errno en op detail))))

; --- IPv6 -------------------------------------------------------------------
;
; An address is IPv6 when it has a colon in it, which no dotted quad has.
; libc reads and writes the text: getaddrinfo with AI_NUMERICHOST fills a
; sockaddr_in6 from it, a zone ("fe80::1%en0") and all, and getnameinfo
; with NI_NUMERICHOST says one back.
(def %AF-INET6 (if os-darwin? 30 10))
(def %NI-NUMERICHOST (if os-darwin? 2 1))

(def %v6? (fn (_ host) (if (null? host) #f (not (null? (Str8 index-of ":" host))))))

; A zeroed GC-owned region of n bytes, n a multiple of 4.
(def %sk-zeroed
  (fn (_ n)
    (def s (str-make n))
    (mem-set (str->ptr s) 0 n)
    s))

; getaddrinfo's nodes for name under a family (0 for any) and flags, for
; stream sockets so each address comes once: f's answer for each node's
; sockaddr, in the resolver's order, or getaddrinfo's code when it fails.
; The struct's layout is resolve's note, below.
(def %sk-addrinfo
  (fn (_ name family flags f)
    (def hints (%sk-zeroed (* 8 %word-size)))
    (ptr-set! (str->ptr hints) 0 flags 4)
    (ptr-set! (str->ptr hints) 4 family 4)
    (ptr-set! (str->ptr hints) 8 %SOCK-STREAM 4)
    (def rescell (%sk-zeroed %word-size))
    (def r (%sk-fold (ptr-call (%sk "getaddrinfo") name 0 (str->ptr hints) (str->ptr rescell))))
    (if (not (= r 0)) r
      (do
        (def head (ptr-ref-word (str->ptr rescell) 0))
        (def answers
          (let walk ((node head) (acc ()))
            (if (= node 0) (List reverse acc)
              (let ((sa (ptr-ref-word (int->ptr node) (+ 16 (* (if os-darwin? 2 1) %word-size)))))
                (walk (ptr-ref-word (int->ptr node) (+ 16 (* 3 %word-size)))
                      (if (= sa 0) acc (pair (f (int->ptr sa)) acc)))))))
        (ptr-call (%sk "freeaddrinfo") (int->ptr head))
        answers))))

(def %sk-byte (fn (_ p i) (& (ptr-ref p i 1) 255)))

; A sockaddr's family: its second byte on Darwin, its first on Linux.
(def %sk-family (fn (_ p) (%sk-byte p (if os-darwin? 1 0))))

; The address in a sockaddr, as text: IPv6 through getnameinfo, any other
; family read as a sockaddr_in's quad.
(def %sk-host
  (fn (_ p)
    (if (= (%sk-family p) %AF-INET6)
      (do
        (def buf (%sk-zeroed 128))
        (def r (%sk-fold (ptr-call (%sk "getnameinfo") p 28 (str->ptr buf) 128 0 0 %NI-NUMERICHOST)))
        (unless (= r 0) (Err raise 'io "Socket: getnameinfo failed" r))
        (ptr->str (str->ptr buf)))
      (Str8 append (%number->str (%sk-byte p 4)) "." (%number->str (%sk-byte p 5)) "."
                   (%number->str (%sk-byte p 6)) "." (%number->str (%sk-byte p 7))))))

; The socket address of a TCP host and port, (LENGTH . POINTER), malloc'd
; -- caller frees: a sockaddr_in6, 28 bytes, for an IPv6 host, else
; %make-sockaddr-in's.
(def %make-sockaddr
  (fn (_ port host)
    (if (not (%v6? host)) (pair 16 (%make-sockaddr-in port host))
      (do
        (def copies
          (%sk-addrinfo host %AF-INET6 4            ; AI_NUMERICHOST
            (fn (_ sa)
              (def addr (int->ptr (ptr-call %c-malloc 28)))
              (let copy ((i 0))
                (when (< i 28) (do (%sk-set1! addr i (%sk-byte sa i)) (copy (+ i 1)))))
              addr)))
        (unless (pair? copies)
          (Err raise 'value (Str8 append "Socket: bad IPv6 address: " host) ()))
        ; one numeric address, one node; any other is freed
        (List for-each (fn (_ a) (ptr-call %c-free a)) (rest copies))
        (def addr (first copies))
        (%sk-set1! addr 2 (int/ port 256))
        (%sk-set1! addr 3 (int% port 256))
        (pair 28 addr)))))

; One end of a connection through the libc call named, getsockname or
; getpeername: (HOST . PORT), the port at bytes 2-3 in either family.
(def %sk-end
  (fn (_ call op fd)
    (def addr (%sk-zeroed 128))
    (def alen (%sk-zeroed 4))
    (ptr-set! (str->ptr alen) 0 128 4)
    (def p (str->ptr addr))
    (def r (%sk-fold (ptr-call (%sk call) fd p (str->ptr alen))))
    (when (< r 0) (%sk-fail r op fd ()))
    (pair (%sk-host p) (+ (* 256 (%sk-byte p 2)) (%sk-byte p 3)))))

; Bind and listen on one port: socket + SO_REUSEADDR + bind + listen.
; An IPv6 host takes IPv6 alone (IPV6_V6ONLY), so "::" and an IPv4
; listener share a port on either system.  host is already checked.
(def %sk-listen-port
  (fn (_ host port backlog)
    (def fd (%sk-fold (ptr-call %c-socket (if (%v6? host) %AF-INET6 %AF-INET) %SOCK-STREAM 0)))
    (when (< fd 0) (%sk-fail fd 'socket port ()))
    ; SO_REUSEADDR: an int 1 (4 LE bytes) so quick restarts do not
    ; trip on TIME_WAIT.
    (def optval (int->ptr (ptr-call %c-malloc 4)))
    (mem-set optval 0 4)
    (%sk-set1! optval 0 1)
    (ptr-call %c-setsockopt fd %SOL-SOCKET %SO-REUSEADDR optval 4)
    ; IPPROTO_IPV6 is 41 on both; IPV6_V6ONLY 27 on Darwin, 26 on Linux
    (when (%v6? host) (ptr-call %c-setsockopt fd 41 (if os-darwin? 27 26) optval 4))
    (ptr-call %c-free optval)
    (def addr (%make-sockaddr port host))
    (def r (%sk-fold (ptr-call %c-bind fd (rest addr) (first addr))))
    (when (< r 0)
      (let ((en (Err errno-of r)))
        (ptr-call %c-close fd) (ptr-call %c-free (rest addr))
        (error (Err from-errno en 'bind port))))
    (ptr-call %c-free (rest addr))
    (def lr (%sk-fold (ptr-call %c-listen fd backlog)))
    (when (< lr 0) (do (ptr-call %c-close fd) (%sk-fail lr 'listen port ())))
    fd))

; Try each port a Gen's (step . state) yields until one binds. A port in
; use answers its Err out of the guard and the walk moves on; any other
; failure raises from the guard. tried is the ports so far, newest first;
; prev is the most recent eaddrinuse Err, nil before the first.
(def %sk-listen-first
  (fn (self step state host backlog tried prev)
    (def s (step state))
    (if (null? s)
      (if (null? prev)
        (Err raise 'value "Socket: no port to try" ())
        (error (Err from-errno (Assoc get 'errno (prev data)) 'bind (List reverse tried))))
      (do
        (def port (first s))
        (unless (number? port)
          (Err raise 'value "Socket: a port candidate is not an INTEGER" (list (pair 'detail port))))
        (def r (guard (e (if (and (Err err? e) (eq? (Assoc get 'sym (e data)) 'eaddrinuse)) e (error e)))
                 (%sk-listen-port host port backlog)))
        (if (number? r)
          r
          (self step (rest s) host backlog (pair port tried) r))))))

(def-class Socket ()
  (doc "Blocking TCP, IPv4 and IPv6, over libc FFI: listen/accept on the server
        side, connect on the client side, send/recv/close on both."
    (note "Hosts are addresses, dotted quads (`\"127.0.0.1\"`) or IPv6
           (`\"::1\"`); `resolve` and `resolve-all` look a name up. UDP is IPv4
           only. Failures raise label `'io` Errs with errno detail; `recv`
           answers nil at orderly EOF (absence, not a sentinel).")
    (sample "(let ((fd (Socket tcp-connect \"127.0.0.1\" 8080))) (Socket send fd \"ping\") (Socket recv fd 4096))" "the reply string"))
  (static
    (method tcp-listen (self (param ports INTEGER|LIST|Gen "Port to bind, or the candidates
                                                            to try in order")
                             . (param backlog INTEGER "Listen backlog; default 16"))
      (doc "Create a TCP server socket: socket + SO_REUSEADDR +
            bind(INADDR_ANY, port) + listen."
        (returns INTEGER "The listening file descriptor")
        (note "ports is walked as `tcp-listen-on` walks it; read the port bound
               with `local-port`.")
        (sample "(Socket tcp-listen 8080)" "a listening fd")
        (sample "(Socket tcp-listen (list 8080 (Gen range 9000 9010) 0))" "a listening fd on the first free port"))
      (if (null? backlog) (Socket tcp-listen-on () ports) (Socket tcp-listen-on () ports (first backlog))))

    (method tcp-listen-on (self (param host STRING "IPv4 or IPv6 address of a local
                                                    interface, `\"::\"` for every
                                                    IPv6 one; nil for every IPv4 one")
                                (param ports INTEGER|LIST|Gen "Port to bind, or the candidates
                                                               to try in order")
                                . (param backlog INTEGER "Listen backlog; default 16"))
      (doc "Create a TCP server socket bound to one local address: what
            `tcp-listen` does, with bind(host, port) in place of INADDR_ANY, so
            only connections to that address reach it.

            An IPv6 address takes IPv6 connections alone, so `\"::\"` and
            `tcp-listen` can share a port."
        (returns INTEGER "The listening file descriptor")
        (note "An INTEGER is the one port to bind. A list or a Gen is walked by
               `Gen flatten`, lazily, and each port is tried in turn until one
               binds; a port in use (eaddrinuse) moves on to the next, any
               other failure raises at once. When every candidate is in use the
               eaddrinuse Err carries the ports tried, in order, as its detail.
               0 lets the kernel choose, so a list ending in 0 always binds;
               `local-port` reads the port bound.")
        (note "An address no interface holds is a label `'io` Err from bind
               (eaddrnotavail); a host that is not an address, or a candidate
               that is not an INTEGER, raises `'value` before any syscall for
               it.")
        (sample "(Socket tcp-listen-on \"127.0.0.1\" 8080)" "a listening fd on the loopback only")
        (sample "(Socket tcp-listen-on \"127.0.0.1\" (list 8080 (Gen range 9000 9010) 0))" "a listening fd on the first free port"))
      (def bl (if (null? backlog) 16 (first backlog)))
      ; the address checked before any syscall
      (ptr-call %c-free (rest (%make-sockaddr 0 host)))
      (if (number? ports)
        (%sk-listen-port host ports bl)
        (let ((g (Gen flatten ports)))
          (%sk-listen-first (g step) (g state) host bl () ()))))

    (method accept (self (param fd INTEGER "Listening file descriptor"))
      (doc "Block until a client connects; the peer address is discarded (stat
            the fd's peer later if wanted)."
        (returns INTEGER "The connected client file descriptor")
        (sample "(Socket accept listen-fd)" "a client fd"))
      (def cfd (%sk-fold (ptr-call %c-accept fd 0 0)))
      (when (< cfd 0) (%sk-fail cfd 'accept fd ()))
      cfd)

    (method tcp-connect (self (param host STRING "IPv4 dotted quad or IPv6
                                                  address, `\"::1\"` or
                                                  `\"fe80::1%en0\"`")
                              (param port INTEGER "Port to connect to")
                              . (param from STRING "Local address to connect from,
                                                    of host's family; default the
                                                    system's choice"))
      (doc "Open a TCP connection to host:port (no DNS -- addresses only;
            `resolve` and `resolve-all` find a name's)."
        (returns INTEGER "The connected file descriptor")
        (note "A from no interface holds is a label `'io` Err whose op is
               `'bind`; one of the other family raises `'value`.")
        (sample "(Socket tcp-connect \"127.0.0.1\" 8080)" "a connected fd")
        (sample "(Socket tcp-connect \"::1\" 8080)" "a connected fd"))
      (def src (if (null? from) () (first from)))
      (unless (or (null? src) (eq? (%v6? src) (%v6? host)))
        (Err raise 'value (Str8 append "Socket: " src " and " host " are of different families") ()))
      (def addr (%make-sockaddr port host))
      (def local (if (null? src) ()
                   (guard (e (do (ptr-call %c-free (rest addr)) (error e))) (%make-sockaddr 0 src))))
      (def free-all (fn (_)
        (ptr-call %c-free (rest addr))
        (unless (null? local) (ptr-call %c-free (rest local)))))
      (def fd (%sk-fold (ptr-call %c-socket (if (%v6? host) %AF-INET6 %AF-INET) %SOCK-STREAM 0)))
      ; errno first: close and free may change it
      (def fail (fn (_ r op detail)
        (def en (Err errno-of r))
        (unless (< fd 0) (ptr-call %c-close fd))
        (free-all)
        (error (Err from-errno en op detail))))
      (when (< fd 0) (fail fd 'socket port))
      (unless (null? local)
        (let ((b (%sk-fold (ptr-call %c-bind fd (rest local) (first local)))))
          (when (< b 0) (fail b 'bind src))))
      (def r (%sk-fold (ptr-call %c-connect fd (rest addr) (first addr))))
      (when (< r 0) (fail r 'connect (list host port)))
      (free-all)
      fd)

    (method send (self (param fd INTEGER "Connected file descriptor")
                       (param s STRING "Bytes to send"))
      (doc "Send the whole string; raises on failure, a peer that has closed
            among them (epipe), where libc would otherwise end the process with
            SIGPIPE."
        (returns INTEGER "Bytes sent")
        (sample "(Socket send fd \"GET / HTTP/1.0\\r\\n\\r\\n\")" "18"))
      (def r (%sk-fold (ptr-call %c-send fd s (Str8 length s) %MSG-NOSIGNAL)))
      (when (< r 0) (%sk-fail r 'send fd ()))
      r)

    (method send-run (self (param fd INTEGER "Connected file descriptor")
                           (param s STRING "The bytes, NULs included")
                           (param n INTEGER "How many bytes of s to send"))
      (doc "Send the first n BYTES of s -- the lossless door, as `recv-run` is:
            `send` measures its string to the first NUL, and a binary packet
            has NULs inside.

            THE COUNT IS YOUR CLAIM AND IS NOT CHECKED. Raises on failure, a
            peer that has closed among them (epipe), as `send` does."
        (returns INTEGER "Bytes sent")
        (sample "(Socket send-run fd (first run) (rest run))" "the run's count, NUL bytes included"))
      (def r (%sk-fold (ptr-call %c-send fd s n %MSG-NOSIGNAL)))
      (when (< r 0) (%sk-fail r 'send fd ()))
      r)

    (method recv (self (param fd INTEGER "Connected file descriptor")
                       (param maxlen INTEGER "Maximum bytes to receive"))
      (doc "Receive up to maxlen bytes as a string; nil at orderly EOF (the
            peer closed); raises on failure."
        (returns ANY "The received string, or nil at EOF")
        (sample "(Socket recv fd 4096)" "\"pong\", or nil once the peer has closed"))
      (def buf (int->ptr (ptr-call %c-malloc (+ maxlen 1))))
      (def n (%sk-fold (ptr-call %c-recv fd buf maxlen 0)))
      (when (< n 0)
        (let ((en (Err errno-of n)))
          (ptr-call %c-free buf)
          (error (Err from-errno en 'recv fd))))
      (if (= n 0)
        (do (ptr-call %c-free buf) ())
        (let ((s (do (%sk-set1! buf n 0) (ptr->str buf))))
          (ptr-call %c-free buf)
          s)))

    (method resolve (self (param name STRING "Hostname to resolve"))
      (doc "The host's first IPv4 address as a dotted quad, via getaddrinfo
            (#412) -- the DNS door; the other methods take addresses.

            `resolve-all` answers every address, IPv6 among them. Raises a
            label `'io` with the gai code when resolution fails, label `'value`
            when the name has no IPv4 address."
        (returns STRING "A dotted quad, e.g. \"140.82.114.3\"")
        (sample "(Socket resolve \"localhost\")" "\"127.0.0.1\""))
      ; struct addrinfo: five 4-byte fields (ai_flags, ai_family @4,
      ; ai_socktype, ai_protocol, ai_addrlen) fill 20 bytes, and the three
      ; pointers follow on word boundaries, ai_next last: pointer k at
      ; 16 + (k + 1) words, 20, 24, 28 on a 4-byte word and 24, 32, 40 on
      ; an 8-byte one.  Darwin and glibc SWAP the first two -- ai_canonname,
      ; then ai_addr on Darwin; ai_addr, then ai_canonname on Linux.  The
      ; 4-byte ai_family read below is a widening (ptr ref) -- host byte order.
      ; constraint: endian = little -- widening (ptr ref) of ai_family
      (def addr-off (+ 16 (* (if os-darwin? 2 1) %word-size)))
      (def next-off (+ 16 (* 3 %word-size)))
      (def rescell-region (str-make %word-size))
      (def rescell (str->ptr rescell-region))
      (def r (%sk-fold (ptr-call (%sk "getaddrinfo") name 0 0 rescell)))
      (when (not (= r 0))
        (Err raise (lit io) (Str8 append "Socket resolve: getaddrinfo failed for " name) r))
      (def head (ptr-ref-word rescell 0))
      (def quad
        (let walk ((node head))
          (match
            ((= node 0) ())
            (#t
              (let ((np (int->ptr node)))
                (match
                  ((= (& (ptr-ref np 4 4) 65535) 2)          ; AF_INET
                    (let ((sa (ptr-ref-word np addr-off)))
                      (if (= sa 0) (walk (ptr-ref-word np next-off))
                        (let ((sp (int->ptr sa)))
                          (Str8 append
                            (%number->str (& (ptr-ref sp 4 1) 255)) "."
                            (%number->str (& (ptr-ref sp 5 1) 255)) "."
                            (%number->str (& (ptr-ref sp 6 1) 255)) "."
                            (%number->str (& (ptr-ref sp 7 1) 255)))))))
                  (#t (walk (ptr-ref-word np next-off)))))))))
      (ptr-call (%sk "freeaddrinfo") (int->ptr head))
      (when (null? quad)
        (Err raise (lit value) (Str8 append "Socket resolve: no IPv4 address for " name) ()))
      quad)

    (method resolve-all (self (param name STRING "Hostname to resolve, or an
                                                  address, which answers itself")
                              . (param family SYMBOL "inet for IPv4 alone, inet6 for
                                                      IPv6 alone; default both"))
      (doc "Every address of a host, IPv4 and IPv6, in the order the system's
            resolver prefers them -- the order to try them in.

            Raises a label `'io` with the gai code when resolution fails, a
            host with no address of the family among them."
        (returns LIST "Addresses as text, each one tcp-connect takes")
        (note "An IPv4 address asked for as `inet6` is the system's to answer:
               Darwin gives its mapped form, `\"::ffff:127.0.0.1\"`, Linux
               fails.")
        (example "(Socket resolve-all \"127.0.0.1\")" "(\"127.0.0.1\")")
        (example "(Socket resolve-all \"::1\" 'inet6)" "(\"::1\")")
        (sample "(Socket resolve-all \"localhost\")" "(\"::1\" \"127.0.0.1\")"))
      (def fam (if (null? family) () (first family)))
      (def af (match ((null? fam) 0) ((eq? fam 'inet) %AF-INET) ((eq? fam 'inet6) %AF-INET6)
                     (#t (Err raise 'value "Socket resolve-all: inet or inet6" fam))))
      (def r (%sk-addrinfo name af 0 %sk-host))
      (when (number? r)
        (Err raise 'io (Str8 append "Socket resolve-all: getaddrinfo failed for " name) r))
      r)

    (method canonical-name (self (param name STRING "Hostname to look up"))
      (doc "The canonical name the resolver gives for a host, via getaddrinfo
            with AI_CANONNAME -- for a short name the resolver can qualify, its
            fully qualified form.

            Answers nil when the resolver knows no such host, or knows no
            canonical name for it; raises a label `'io` with the gai code when
            resolution fails otherwise."
        (returns STRING "The canonical name, or nil")
        (note "What it answers is the resolver's: a name it cannot qualify may
               come back as given.")
        (example "(str? (Socket canonical-name \"localhost\"))" "#t")
        (sample "(Socket canonical-name (Sys gethostname))" "\"mac.home\""))
      ; The hints are a zeroed struct addrinfo (eight words covers it on
      ; either word size) with ai_flags, the 4-byte int at 0, set to
      ; AI_CANONNAME, which is 2 on Darwin and Linux.  The first node of
      ; the answer carries ai_canonname: pointer 0 after the five 4-byte
      ; fields on Darwin, pointer 1 on Linux -- see resolve's layout note.
      ; EAI_NONAME and EAI_NODATA, a miss, are 8 and 7 on Darwin, -2 and
      ; -5 under glibc and musl.
      (def hints-region (str-make (* 8 %word-size)))
      (def hints (str->ptr hints-region))
      (let zero ((off 0))
        (when (< off (* 8 %word-size))
          (ptr-set! hints off 0 4)
          (zero (+ off 4))))
      (ptr-set! hints 0 2 4)
      (def canon-off (+ 16 (* (if os-darwin? 1 2) %word-size)))
      (def rescell-region (str-make %word-size))
      (def rescell (str->ptr rescell-region))
      (def r (%sk-fold (ptr-call (%sk "getaddrinfo") name 0 hints rescell)))
      (match
        ((= r 0)
          (let ((head (ptr-ref-word rescell 0)))
            (let ((cn (if (= head 0) 0 (ptr-ref-word (int->ptr head) canon-off))))
              (let ((answer (if (= cn 0) () (ptr->str (int->ptr cn)))))
                (unless (= head 0) (ptr-call (%sk "freeaddrinfo") (int->ptr head)))
                answer))))
        ((List includes? r (if os-darwin? (list 8 7) (list -2 -5))) ())
        (#t (Err raise (lit io) (Str8 append "Socket canonical-name: getaddrinfo failed for " name) r))))

    (method recv-bytes (self (param fd INTEGER "Connected file descriptor")
                            (param maxlen INTEGER "Maximum bytes to receive"))
      (doc "Receive up to maxlen bytes as a BYTE LIST -- the lossless door
            (`recv`'s string return truncates at the first NUL; this one
            carries binary intact, #374); nil at orderly EOF; raises on
            failure."
        (returns ANY "Byte list (0-255 values), or nil at EOF")
        (sample "(Socket recv-bytes fd 4)" "(112 0 110 103), a NUL byte kept"))
      (def buf (int->ptr (ptr-call %c-malloc maxlen)))
      (def n (%sk-fold (ptr-call %c-recv fd buf maxlen 0)))
      (when (< n 0)
        (let ((en (Err errno-of n)))
          (ptr-call %c-free buf)
          (error (Err from-errno en 'recv fd))))
      (def out
        (let go ((i (- n 1)) (acc ()))
          (if (< i 0) acc
            (go (- i 1) (pair (& (ptr-ref buf i 1) 255) acc)))))
      (ptr-call %c-free buf)
      (if (= n 0) () out))

    (method recv-run (self (param fd INTEGER "Connected file descriptor")
                          (param maxlen INTEGER "Maximum bytes to receive"))
      (doc "Receive up to maxlen bytes as a RUN: `(STRING . COUNT)`, the bytes
            in a string buffer and how many there are, NUL bytes included.

            No list is built, so a read costs a few objects whatever its size,
            where `recv-bytes` builds one pair a byte. Write a run with
            `(File write fd (first r) (rest r))`. nil at orderly EOF; raises on
            failure."
        (returns ANY "(STRING . COUNT), or nil at EOF")
        (sample "(Socket recv-run fd 65536)" "(\"HTTP/1.1 200 OK...\" . 1460)"))
      (def region (str-make maxlen))
      (def n (%sk-fold (ptr-call %c-recv fd (str->ptr region) maxlen 0)))
      (when (< n 0) (error (Err from-errno (Err errno-of n) 'recv fd)))
      (if (= n 0) () (pair region n)))

    (method close (self (param fd INTEGER "File descriptor to close"))
      (doc "Close a socket file descriptor."
        (returns ANY "nil")
        (example "(null? (Socket close -1))" "#t")
        (sample "(Socket close fd)" "nil, the connection closed"))
      (ptr-call %c-close fd)
      ())

    ; --- The port the kernel chose. A bind to port 0 gets an ephemeral
    ; port, and getsockname is the only way to learn which: it fills a
    ; sockaddr_in whose port sits at bytes 2-3, network order, on both
    ; OSes. Cold path ((%sk ...) per call), like sendto/recvfrom below,
    ; so the module's %-globals budget stays flat.

    (method local-port (self (param fd INTEGER "A bound or listening file descriptor"))
      (doc "The local port fd is bound to -- the one the kernel chose when the
            bind asked for port 0. TCP and UDP alike."
        (returns INTEGER "The bound port, host order")
        (sample "(Socket local-port (Socket tcp-listen 0))" "an ephemeral port, e.g. 52341"))
      (rest (%sk-end "getsockname" 'getsockname fd)))

    (method local (self (param fd INTEGER "A connected or bound file descriptor"))
      (doc "The address at this end of a connection, through getsockname(2):
            what `peer` answers at the other end."
        (returns PAIR "(HOST . PORT)")
        (sample "(Socket local (Socket tcp-connect \"127.0.0.1\" 8080))" "(\"127.0.0.1\" . 52341)"))
      (%sk-end "getsockname" 'getsockname fd))

    (method shutdown (self (param fd INTEGER "Connected file descriptor")
                           . (param how SYMBOL "write (the default), read, or both"))
      (doc "Close one direction of a connection, through shutdown(2): after
            `write`, the peer reads end of input while what it sends still
            arrives -- how a client says it has sent everything and waits for
            the answer.

            The descriptor stays open; close it after."
        (returns ANY "nil")
        (sample "(Socket shutdown fd)" "nil -- the peer's next read answers EOF"))
      (def h (if (null? how) (lit write) (first how)))
      (def n (match ((eq? h (lit read)) 0) ((eq? h (lit write)) 1) ((eq? h (lit both)) 2)
                    (#t (Err raise (lit value) "Socket shutdown: read, write or both" h))))
      (def r (%sk-fold (ptr-call (%sk "shutdown") fd n)))
      (when (< r 0) (error (Err from-errno (Err errno-of r) 'shutdown fd)))
      ())

    (method peer (self (param fd INTEGER "A connected file descriptor"))
      (doc "The address at the other end of a connection, through
            getpeername(2): its address, a dotted quad or IPv6 text, and its
            port. What a server that accepted the connection says it came from."
        (returns PAIR "(HOST . PORT)")
        (sample "(Socket peer (Socket accept lfd))" "(\"127.0.0.1\" . 52341)"))
      (%sk-end "getpeername" 'getpeername fd))

    ; --- UDP (#364). SOCK_DGRAM = 2 on both OSes. Cold paths resolve
    ; sendto/recvfrom per call ((%sk ...)), keeping the module's %-globals
    ; budget flat.

    (method udp-bind (self (param port INTEGER "Port to bind (INADDR_ANY)"))
      (doc "Create a UDP socket bound to port on all interfaces -- the
            receiving end. Read with `(Socket recv-from fd n)` for sender
            identity, or plain `(Socket recv)` when it does not matter."
        (returns INTEGER "The bound datagram file descriptor")
        (sample "(Socket udp-bind 9999)" "a bound fd"))
      (def fd (%sk-fold (ptr-call %c-socket %AF-INET 2 0)))
      (when (< fd 0) (%sk-fail fd 'socket port ()))
      (def addr (%make-sockaddr-in port ()))
      (def r (%sk-fold (ptr-call %c-bind fd addr 16)))
      (when (< r 0) (do (ptr-call %c-close fd) (%sk-fail r 'bind port addr)))
      (ptr-call %c-free addr)
      fd)

    (method udp-connect (self (param host STRING "Dotted-quad IPv4 address")
                              (param port INTEGER "Destination port"))
      (doc "Create a CONNECTED UDP socket: the peer address is fixed once, and
            the plain `(Socket send)`/`(Socket recv)` pair then works
            datagram-wise -- the request/reply pattern.

            For unconnected sends use `(Socket send-to)`."
        (returns INTEGER "The connected datagram file descriptor")
        (sample "(Socket udp-connect \"127.0.0.1\" 9999)" "a connected fd"))
      (def fd (%sk-fold (ptr-call %c-socket %AF-INET 2 0)))
      (when (< fd 0) (%sk-fail fd 'socket port ()))
      (def addr (%make-sockaddr-in port host))
      (def r (%sk-fold (ptr-call %c-connect fd addr 16)))
      (when (< r 0) (do (ptr-call %c-close fd) (%sk-fail r 'connect (list host port) addr)))
      (ptr-call %c-free addr)
      fd)

    (method send-to (self (param fd INTEGER "Datagram file descriptor")
                          (param s STRING "Bytes to send (one datagram)")
                          (param host STRING "Dotted-quad IPv4 destination")
                          (param port INTEGER "Destination port"))
      (doc "Send one datagram to host:port through an unconnected UDP socket."
        (returns INTEGER "Bytes sent")
        (sample "(Socket send-to fd \"ping\" \"127.0.0.1\" 9999)" "4"))
      (def addr (%make-sockaddr-in port host))
      (def r (%sk-fold (ptr-call (%sk "sendto") fd s (Str8 length s) 0 addr 16)))
      (when (< r 0) (%sk-fail r 'sendto (list host port) addr))
      (ptr-call %c-free addr)
      r)

    (method recv-from (self (param fd INTEGER "Bound datagram file descriptor")
                            (param maxlen INTEGER "Maximum bytes to receive"))
      (doc "Block for one datagram; return it WITH the sender's identity. Like
            `recv`, the payload string truncates at the first NUL byte
            (`ptr->str`) -- fine for text protocols."
        (returns PAIR "(payload . (host . port))")
        (sample "(Socket recv-from fd 4096)" "(\"ping\" . (\"127.0.0.1\" . 51234))"))
      (def buf (int->ptr (ptr-call %c-malloc (+ maxlen 1))))
      (def addr (int->ptr (ptr-call %c-malloc 16)))
      (def alen (int->ptr (ptr-call %c-malloc 4)))
      (mem-set addr 0 16)
      (%sk-set1! alen 0 16)
      (%sk-set1! alen 1 0) (%sk-set1! alen 2 0) (%sk-set1! alen 3 0)
      (def %free-all (fn (_)
        (ptr-call %c-free buf)
        (ptr-call %c-free addr)
        (ptr-call %c-free alen)))
      (def n (%sk-fold (ptr-call (%sk "recvfrom") fd buf maxlen 0 addr alen)))
      (when (< n 0)
        (let ((en (Err errno-of n)))
          (%free-all)
          (error (Err from-errno en 'recvfrom fd))))
      (def %oct (fn (_ i) (& (ptr-ref addr i 1) 255)))
      (def sender
        (pair (Str8 append (%number->str (%oct 4)) "." (%number->str (%oct 5)) "."
                           (%number->str (%oct 6)) "." (%number->str (%oct 7)))
              (+ (* 256 (%oct 2)) (%oct 3))))
      (%sk-set1! buf n 0)
      (def payload (ptr->str buf))
      (%free-all)
      (pair payload sender))

    (method send-to-run (self (param fd INTEGER "Datagram file descriptor")
                              (param run PAIR "The datagram:
                                               `(STRING . COUNT)`, NUL bytes
                                               included")
                              (param host STRING "Dotted-quad IPv4 destination")
                              (param port INTEGER "Destination port"))
      (doc "Send one datagram of a run's COUNT bytes to host:port -- `send-to`
            for binary protocols, DNS and TFTP among them, whose packets carry
            NUL bytes a string's length stops at."
        (returns INTEGER "Bytes sent")
        (sample "(Socket send-to-run fd (pair packet 33) \"127.0.0.1\" 53)" "33"))
      (def addr (%make-sockaddr-in port host))
      (def r (%sk-fold (ptr-call (%sk "sendto") fd (str->ptr (first run)) (rest run) 0 addr 16)))
      (when (< r 0) (%sk-fail r 'sendto (list host port) addr))
      (ptr-call %c-free addr)
      r)

    (method recv-from-run (self (param fd INTEGER "Bound datagram file descriptor")
                                (param maxlen INTEGER "Maximum bytes to receive"))
      (doc "Block for one datagram; return it as a run, `(STRING . COUNT)`, NUL
            bytes included, WITH the sender's identity -- `recv-from` for
            binary protocols.

            A reply goes back with `(Socket send-to-run fd run host port)`."
        (returns PAIR "((STRING . COUNT) . (host . port))")
        (sample "(Socket recv-from-run fd 512)" "((\"...\" . 33) . (\"127.0.0.1\" . 51234))"))
      (def region (str-make (if (< maxlen 1) 1 maxlen)))
      (def addr (int->ptr (ptr-call %c-malloc 16)))
      (def alen (int->ptr (ptr-call %c-malloc 4)))
      (mem-set addr 0 16)
      (%sk-set1! alen 0 16)
      (%sk-set1! alen 1 0) (%sk-set1! alen 2 0) (%sk-set1! alen 3 0)
      (def %free-both (fn (_)
        (ptr-call %c-free addr)
        (ptr-call %c-free alen)))
      (def n (%sk-fold (ptr-call (%sk "recvfrom") fd (str->ptr region) maxlen 0 addr alen)))
      (when (< n 0)
        (let ((en (Err errno-of n)))
          (%free-both)
          (error (Err from-errno en 'recvfrom fd))))
      (def %oct (fn (_ i) (& (ptr-ref addr i 1) 255)))
      (def sender
        (pair (Str8 append (%number->str (%oct 4)) "." (%number->str (%oct 5)) "."
                           (%number->str (%oct 6)) "." (%number->str (%oct 7)))
              (+ (* 256 (%oct 2)) (%oct 3))))
      (%free-both)
      (pair (pair region n) sender))

    ; --- Unix-domain stream sockets (#364). AF_UNIX = 1 on both OSes;
    ; sockaddr_un = family header + NUL-terminated path (Darwin leads
    ; with a length byte, like sockaddr_in). accept/send/recv/close are
    ; the same methods TCP uses.

    (method %sockaddr-un (self (param path STRING "Filesystem socket path (under
                                                   100 bytes)"))
      (doc "Build a malloc'd sockaddr_un for path -- the caller frees. Raises a
            label `'value` past 99 bytes (the struct's path field is 104)."
        (returns POINTER "The packed address (110 bytes)")
        (sample "(Socket %sockaddr-un \"/tmp/app.sock\")" "the address of a sockaddr_un for /tmp/app.sock, to free after the call"))
      (def plen (Str8 length path))
      (when (> plen 99)
        (Err raise 'value "Socket: unix path exceeds sockaddr_un capacity" path))
      (def addr (int->ptr (ptr-call %c-malloc 110)))
      (mem-set addr 0 110)
      (if os-darwin?
        (do (%sk-set1! addr 0 (+ plen 3)) (%sk-set1! addr 1 1))
        (do (%sk-set1! addr 0 1) (%sk-set1! addr 1 0)))
      (let go ((i 0))
        (unless (= i plen)
          (do (%sk-set1! addr (+ 2 i) (char->int (str-byte-ref path i)))
              (go (+ i 1)))))
      addr)

    (method unix-listen (self (param path STRING "Filesystem socket path to create")
                              . (param backlog INTEGER "Listen backlog; default 16"))
      (doc "Create a unix-domain stream server socket at path: socket + bind +
            listen.

            The path must not already exist (bind refuses) -- unlink a stale
            one first; `accept`/`send`/`recv`/`close` are shared with TCP."
        (returns INTEGER "The listening file descriptor")
        (sample "(Socket unix-listen \"/tmp/app.sock\")" "a listening fd"))
      (def fd (%sk-fold (ptr-call %c-socket 1 %SOCK-STREAM 0)))
      (when (< fd 0) (%sk-fail fd 'socket path ()))
      (def addr (Socket %sockaddr-un path))
      (def r (%sk-fold (ptr-call %c-bind fd addr 110)))
      (when (< r 0) (do (ptr-call %c-close fd) (%sk-fail r 'bind path addr)))
      (ptr-call %c-free addr)
      (def lr (%sk-fold (ptr-call %c-listen fd (if (null? backlog) 16 (first backlog)))))
      (when (< lr 0) (do (ptr-call %c-close fd) (%sk-fail lr 'listen path ())))
      fd)

    (method unix-connect (self (param path STRING "Filesystem socket path to
                                                   connect to"))
      (doc "Open a unix-domain stream connection to the socket at path."
        (returns INTEGER "The connected file descriptor")
        (sample "(Socket unix-connect \"/tmp/app.sock\")" "a connected fd"))
      (def fd (%sk-fold (ptr-call %c-socket 1 %SOCK-STREAM 0)))
      (when (< fd 0) (%sk-fail fd 'socket path ()))
      (def addr (Socket %sockaddr-un path))
      (def r (%sk-fold (ptr-call %c-connect fd addr 110)))
      (when (< r 0) (do (ptr-call %c-close fd) (%sk-fail r 'connect path addr)))
      (ptr-call %c-free addr)
      fd)

    ; --- Unix-domain datagram sockets: what /dev/log is.  SOCK_DGRAM = 2,
    ; the pair udp-bind and udp-connect make for IPv4.

    (method unix-dgram-bind (self (param path STRING "Filesystem socket path to create"))
      (doc "Create a unix-domain datagram socket bound at path -- the receiving
            end, as a syslog daemon's /dev/log is.

            The path must not already exist (bind refuses) -- unlink a stale
            one first. Read with `(Socket recv)` or `(Socket recv-run)`: each
            read takes one datagram."
        (returns INTEGER "The bound datagram file descriptor")
        (sample "(Socket unix-dgram-bind \"/tmp/log.sock\")" "a bound fd"))
      (def fd (%sk-fold (ptr-call %c-socket 1 2 0)))
      (when (< fd 0) (%sk-fail fd 'socket path ()))
      (def addr (Socket %sockaddr-un path))
      (def r (%sk-fold (ptr-call %c-bind fd addr 110)))
      (when (< r 0) (do (ptr-call %c-close fd) (%sk-fail r 'bind path addr)))
      (ptr-call %c-free addr)
      fd)

    (method unix-dgram-connect (self (param path STRING "Filesystem socket path to send
                                                         to"))
      (doc "Create a unix-domain datagram socket CONNECTED to path:
            `(Socket send)` or `(Socket send-run)` then delivers one datagram a
            call, as syslog(3) writes to /dev/log.

            Connecting where nothing is bound is a structured failure."
        (returns INTEGER "The connected datagram file descriptor")
        (sample "(Socket unix-dgram-connect \"/dev/log\")" "a connected fd"))
      (def fd (%sk-fold (ptr-call %c-socket 1 2 0)))
      (when (< fd 0) (%sk-fail fd 'socket path ()))
      (def addr (Socket %sockaddr-un path))
      (def r (%sk-fold (ptr-call %c-connect fd addr 110)))
      (when (< r 0) (do (ptr-call %c-close fd) (%sk-fail r 'connect path addr)))
      (ptr-call %c-free addr)
      fd)))

(doc (provide x/sys/socket Socket)
  (note "First consumer: x/logo/serve.x (whose Darwin-only constants this
         replaces). Recv truncates at the first NUL byte (`ptr->str`) -- fine
         for text protocols; `recv-bytes` is the lossless byte-list door
         (#374).")
  (example "(null? (Socket close -1))" "#t")
  (sample "(Socket tcp-connect \"127.0.0.1\" 8080)" "a connected fd")
  "Blocking TCP, IPv4 and IPv6, on the Socket class, over libc FFI.")
