; dns.x -- Dns: questions to a name server, over UDP and TCP.
;
; A stub resolver, as RFC 1035 has one: a question goes to the name servers
; /etc/resolv.conf names, and the first that answers is taken.  The servers
; are tried in order, each once a round, for as many rounds as the file's
; attempts option says; each waits as long as its timeout option.  An
; answer with the TC bit set is asked again over TCP (RFC 7766).  A server
; that answers SERVFAIL, REFUSED, NOTIMP or FORMERR is passed over for the
; next; NXDOMAIN is an answer.
;
; A reply is taken only from the address and port the question went to,
; with the question's ID, the QR bit set, and the question's name and type
; in its question section (RFC 5452 section 4); the ID is from the kernel's
; CSPRNG and the source port the kernel's own choice.  Anything else on the
; socket is read and dropped.
;
; Only IPv4 name servers are asked, since Socket speaks IPv4; an IPv6
; nameserver line is skipped.  Nothing is cached: each lookup asks.
;
;   (Dns lookup NAME TYPE [OPTS])  the data of NAME's records of TYPE
;   (Dns mx NAME [OPTS])           NAME's mail exchangers, by preference
;   (Dns ask NAME TYPE [OPTS])     the whole answer, parsed
;   (Dns query ID NAME TYPE)       a question's bytes
;   (Dns parse MESSAGE)            a message's fields
;   (Dns config [PATH])            what resolv.conf says

(module x/net/dns)

(import x/type/class)
(import x/core/math)
(import x/type/list)
(import x/type/assoc)
(import x/codec/bytes)
(import x/sys/socket)
(import x/sys/posix)
(import x/sys/file)
(import x/core/doors char->int int& int+ int- int< int<< int= int>> int| str-byte-len str-byte-ref str-byte-sub str-make)

; --- the message's fields
;
; RFC 1035 section 4.1.  Integers are big-endian; a read past the message's
; end raises a label 'value, since a short message is an error, never a
; zero.

(def %short (fn (_) (Err raise (lit value) "Dns: the message ends early" ())))

(def %u8 (fn (_ r i) (if (int< i (Bytes length r)) (Bytes ref r i) (%short))))

(def %u16 (fn (_ r i) (int| (int<< (%u8 r i) 8) (%u8 r (int+ i 1)))))

(def %u32 (fn (_ r i) (+ (* (%u16 r i) 65536) (%u16 r (int+ i 2)))))

; A TTL: RFC 2181 section 8 has one with its top bit set read as 0.
(def %ttl (fn (_ r i) (if (int< (%u16 r i) 32768) (%u32 r i) 0)))

; N bytes from AT as a string.
(def %text
  (fn (_ r at n)
    (if (int= n 0) ""
      (do (%u8 r (int+ at (int- n 1)))
          (str-byte-sub (first r) (int+ (first (rest r)) at) n)))))

(def %types
  (lit ((a . 1) (ns . 2) (cname . 5) (soa . 6) (ptr . 12) (mx . 15) (txt . 16) (aaaa . 28) (srv . 33))))

(def %rcodes (lit (noerror formerr servfail nxdomain notimp refused)))

; A type's number: a name %types has, or a number as it is.
(def %type-code
  (fn (_ type)
    (if (symbol? type)
      (let ((p (Assoc find type %types)))
        (if (null? p) (Err raise (lit value) (Str8 append "Dns: no such type: " (symbol->str type)) ()) (rest p)))
      type)))

; Whether two types, each a name or a number, are the same.
(def %same-type?
  (fn (_ a b)
    (match
      ((symbol? a) (eq? a b))
      ((symbol? b) #f)
      (#t (int= a b)))))

; A type's name, or its number where %types has no name for it.
(def %type-name
  (fn (_ code)
    (let go ((l %types))
      (match
        ((null? l) code)
        ((int= (rest (first l)) code) (first (first l)))
        (#t (go (rest l)))))))

(def %rcode-name
  (fn (_ code)
    (let go ((l %rcodes) (i 0))
      (match
        ((null? l) code)
        ((int= i code) (first l))
        (#t (go (rest l) (int+ i 1)))))))

; --- names
;
; On the wire a name is its labels, each led by its length, and a zero
; byte; a label is 1 to 63 bytes, the whole at most 255 (RFC 1035 section
; 2.3.4).  A length whose top two bits are set is a pointer: the name goes
; on at that offset in the message (section 4.1.4).  A pointer is followed
; only to somewhere before the one that led to it, so a name read ends.

(def %byte-of (fn (_ s i) (char->int (str-byte-ref s i))))

; NAME's labels; a trailing dot, and the root's lone dot, add none.
(def %labels
  (fn (_ name)
    (def n (str-byte-len name))
    (def end (if (if (int< 0 n) (int= (%byte-of name (int- n 1)) 46) #f) (int- n 1) n))
    (if (int= end 0) ()
      (let go ((i 0) (from 0) (acc ()))
        (match
          ((int= i end) (List reverse (pair (str-byte-sub name from (int- i from)) acc)))
          ((int= (%byte-of name i) 46) (go (int+ i 1) (int+ i 1) (pair (str-byte-sub name from (int- i from)) acc)))
          (#t (go (int+ i 1) from acc)))))))

(def %bad-name (fn (_ why name) (Err raise (lit value) (Str8 append "Dns: " why ": " name) ())))

(def %put-name!
  (fn (_ w name)
    (def total
      (List fold
        (fn (_ sum label)
          (def n (str-byte-len label))
          (when (int= n 0) (%bad-name "an empty label" name))
          (when (int< 63 n) (%bad-name "a label longer than 63 bytes" name))
          (Bytes put-u8 w n)
          (Bytes put w label)
          (int+ sum (int+ n 1)))
        1 (%labels name)))
    (when (int< 255 total) (%bad-name "a name longer than 255 bytes" name))
    (Bytes put-u8 w 0)))

; The name at AT: (NAME . NEXT), NEXT the offset past it where it is in the
; message.  The root is ".".
(def %name
  (fn (_ r at)
    (let go ((i at) (floor at) (labels ()) (next ()))
      (def len (%u8 r i))
      (match
        ((int= len 0)
          (pair (if (null? labels) "." (Str8 join "." (List reverse labels)))
                (if (null? next) (int+ i 1) next)))
        ((int= (int& len 192) 192)
          (let ((to (int| (int<< (int& len 63) 8) (%u8 r (int+ i 1)))))
            (if (int< to floor)
              (go to to labels (if (null? next) (int+ i 2) next))
              (Err raise (lit value) "Dns: a name's pointer does not point back" ()))))
        ((int= (int& len 192) 0)
          (go (int+ i (int+ len 1)) floor (pair (%text r (int+ i 1) len) labels) next))
        (#t (Err raise (lit value) "Dns: a label of an unknown kind" ()))))))

; --- record data

(def %quad
  (fn (_ r at)
    (Str8 join "." (List map (fn (_ k) (%number->str (%u8 r (int+ at k)))) (list 0 1 2 3)))))

; An IPv6 address as RFC 5952 section 4 writes one: lowercase hex, no
; leading zeros, and the longest run of two or more zero groups, the first
; of the longest, as "::".
(def %ipv6
  (fn (_ r at)
    (def groups (List map (fn (_ k) (%u16 r (int+ at (int<< k 1)))) (list 0 1 2 3 4 5 6 7)))
    ; (START . LENGTH) of the longest run of zeros
    (def run
      (let go ((l groups) (k 0) (from -1) (best (pair -1 0)))
        (def here (if (int< from 0) 0 (int- k from)))
        (def best2 (if (int< (rest best) here) (pair from here) best))
        (match
          ((null? l) best2)
          ((int= (first l) 0) (go (rest l) (int+ k 1) (if (int< from 0) k from) best2))
          (#t (go (rest l) (int+ k 1) -1 best2)))))
    (def hex (fn (_ l) (Str8 join ":" (List map (fn (_ g) (%number->str g 16)) l))))
    (if (int< (rest run) 2) (hex groups)
      (Str8 append (hex (List take (first run) groups)) "::"
                   (hex (List drop (int+ (first run) (rest run)) groups))))))

; TXT's strings, each led by its length, from AT to END.
(def %strings
  (fn (_ r at end)
    (let go ((i at) (acc ()))
      (if (int< i end)
        (let ((n (%u8 r i))) (go (int+ i (int+ n 1)) (pair (%text r (int+ i 1) n) acc)))
        (List reverse acc)))))

(def %need-length
  (fn (_ len want type)
    (unless (int= len want)
      (Err raise (lit value) (Str8 append "Dns: " (symbol->str type) " data of " (%number->str len) " bytes") ()))))

; A record's data, by its type: an address as text, a name, a list of
; fields, or the bytes as they are for a type not read here.
(def %rdata
  (fn (_ r type at len)
    (match
      ((int= type 1) (do (%need-length len 4 (lit a)) (%quad r at)))
      ((int= type 28) (do (%need-length len 16 (lit aaaa)) (%ipv6 r at)))
      ((int= type 2) (first (%name r at)))
      ((int= type 5) (first (%name r at)))
      ((int= type 12) (first (%name r at)))
      ((int= type 15) (pair (%u16 r at) (first (%name r (int+ at 2)))))
      ((int= type 16) (%strings r at (int+ at len)))
      ((int= type 33) (list (%u16 r at) (%u16 r (int+ at 2)) (%u16 r (int+ at 4)) (first (%name r (int+ at 6)))))
      ((int= type 6)
        (do (def m (%name r at))
            (def n (%name r (rest m)))
            (def i (rest n))
            (list (first m) (first n) (%u32 r i) (%u32 r (int+ i 4)) (%u32 r (int+ i 8)) (%u32 r (int+ i 12)) (%u32 r (int+ i 16)))))
      (#t (Bytes copy (Bytes sub r at len))))))

; The record at AT: (RECORD . NEXT).
(def %record
  (fn (_ r at)
    (def nm (%name r at))
    (def i (rest nm))
    (def type (%u16 r i))
    (def len (%u16 r (int+ i 8)))
    (def d (int+ i 10))
    (when (int< 0 len) (%u8 r (int+ d (int- len 1))))
    (pair (list (pair (lit name) (first nm)) (pair (lit type) (%type-name type))
                (pair (lit ttl) (%ttl r (int+ i 4))) (pair (lit data) (%rdata r type d len)))
          (int+ d len))))

; COUNT records from AT: (RECORDS . NEXT).
(def %records
  (fn (_ r at count)
    (let go ((i at) (k 0) (acc ()))
      (if (int< k count)
        (let ((rec (%record r i))) (go (rest rec) (int+ k 1) (pair (first rec) acc)))
        (pair (List reverse acc) i)))))

; COUNT questions from AT: (((NAME . TYPE) ...) . NEXT).
(def %questions
  (fn (_ r at count)
    (let go ((i at) (k 0) (acc ()))
      (if (int< k count)
        (let ((nm (%name r i)))
          (go (int+ (rest nm) 4) (int+ k 1) (pair (pair (first nm) (%type-name (%u16 r (rest nm)))) acc)))
        (pair (List reverse acc) i)))))

; --- resolv.conf
;
; resolv.conf(5): nameserver lines, the first three (MAXNS) used, and an
; options line's timeout:N and attempts:N.  Without a nameserver line the
; server on this machine is asked.  timeout is 5 seconds and attempts 2
; unless the file says otherwise, and the file's values are capped at 30
; and 5, as glibc's resolv/res_init.c caps them (RES_MAXRETRANS,
; RES_MAXRETRY).

(def %max-servers 3)

(def %digits
  (fn (_ s)
    (if (int= (str-byte-len s) 0) ()
      (let go ((i 0) (n 0))
        (if (int= i (str-byte-len s)) n
          (let ((b (%byte-of s i)))
            (if (if (int< 47 b) (int< b 58) #f) (go (int+ i 1) (+ (* n 10) (int- b 48))) ())))))))

; Whether S is a dotted quad: four numbers from 0 to 255.
(def %quad?
  (fn (_ s)
    (def parts
      (let go ((i 0) (from 0) (acc ()))
        (match
          ((int= i (str-byte-len s)) (pair (str-byte-sub s from (int- i from)) acc))
          ((int= (%byte-of s i) 46) (go (int+ i 1) (int+ i 1) (pair (str-byte-sub s from (int- i from)) acc)))
          (#t (go (int+ i 1) from acc)))))
    (if (int= (List length parts) 4)
      (List all? (fn (_ p) (let ((n (%digits p))) (if (null? n) #f (int< n 256)))) parts)
      #f)))

; LINE's words, split on spaces and tabs.
(def %words
  (fn (_ line)
    (let go ((i 0) (from ()) (acc ()))
      (def end? (int= i (str-byte-len line)))
      (def space? (if end? #t (let ((b (%byte-of line i))) (if (int= b 32) #t (int= b 9)))))
      (def acc2 (if (if space? (not (null? from)) #f) (pair (str-byte-sub line from (int- i from)) acc) acc))
      (match
        (end? (List reverse acc2))
        (space? (go (int+ i 1) () acc2))
        (#t (go (int+ i 1) (if (null? from) i from) acc2))))))

(def %option
  (fn (_ word key cap)
    (if (Str8 starts? key word)
      (let ((n (%digits (str-byte-sub word (str-byte-len key) (int- (str-byte-len word) (str-byte-len key))))))
        (if (null? n) () (if (int< cap n) cap n)))
      ())))

; CFG, (SERVERS TIMEOUT ATTEMPTS) with SERVERS backwards, after LINE.
(def %conf-line
  (fn (_ cfg line)
    (def words (%words line))
    (def servers (first cfg))
    (match
      ((null? words) cfg)
      ((Str8 starts? "#" (first words)) cfg)
      ((Str8 starts? ";" (first words)) cfg)
      ((str=? (first words) "nameserver")
        (if (if (null? (rest words)) #f (if (%quad? (first (rest words))) (int< (List length servers) %max-servers) #f))
          (pair (pair (first (rest words)) servers) (rest cfg))
          cfg))
      ((str=? (first words) "options")
        (List fold
          (fn (_ c w)
            (let ((t (%option w "timeout:" 30)) (a (%option w "attempts:" 5)))
              (list (first c)
                    (if (null? t) (first (rest c)) t)
                    (if (null? a) (first (rest (rest c))) a))))
          cfg (rest words)))
      (#t cfg))))

(def %block 4096)

; resolv.conf read a block at a time, each line taken as it comes.
(def %conf-read
  (fn (_ path)
    (def fd (File open path (lit rdonly)))
    (def start (list () 5 2))
    (if (int< fd 0) start
      (do
        (def buf (str-make %block))
        (def cfg
          (let go ((acc "") (cfg start))
            (def nl (Str8 index-of "\n" acc))
            (if (not (null? nl))
              (go (str-byte-sub acc (int+ nl 1) (int- (str-byte-len acc) (int+ nl 1)))
                  (%conf-line cfg (str-byte-sub acc 0 nl)))
              (let ((k (File read fd buf %block)))
                (if (int< 0 k)
                  (do (Heap collect) (go (Str8 append acc (str-byte-sub buf 0 k)) cfg))
                  (%conf-line cfg acc))))))
        (File close fd)
        cfg))))

; --- the exchange

; Milliseconds on the wall clock.
(def %now-ms
  (fn (_)
    (def t (Sys time-of-day))
    (+ (* (first t) 1000) (Num quotient (rest t) 1000))))

(def %opt (fn (_ key opts dflt) (let ((p (Assoc find key opts))) (if (null? p) dflt (rest p)))))

; Whether REPLY answers the question ID asked of NAME and TYPE.
(def %answers?
  (fn (_ reply id name type)
    (guard (_ #f)
      (if (if (int= (%u16 reply 0) id) (int= (int& (%u16 reply 2) 32768) 32768) #f)
        (let ((qs (first (%questions reply 12 (%u16 reply 4)))))
          (if (int= (List length qs) 1)
            (if (Str8 ci=? (first (first qs)) (if (null? (%labels name)) "." (Str8 join "." (%labels name))))
              (%same-type? (rest (first qs)) (%type-name (%type-code type)))
              #f)
            #f))
        #f))))

(def %truncated? (fn (_ reply) (int= (int& (%u16 reply 2) 512) 512)))

; Run THUNK with FD, then close FD, whatever THUNK does.
(def %with-fd
  (fn (_ fd thunk)
    (def r (guard (e (pair (lit %raised) e)) (pair (lit %value) (thunk))))
    (Socket close fd)
    (if (eq? (first r) (lit %raised))
      (Err raise (Err label (rest r)) (Err text (rest r)) ())
      (rest r))))

; Wait for FD to be readable until DEADLINE: #t, or #f once it passes.
(def %ready?
  (fn (self fd deadline)
    (def left (- deadline (%now-ms)))
    (if (int< left 1) #f
      (if (null? (Sys poll (list (pair fd (list (lit in)))) left)) (self fd deadline) #t))))

; The reply to Q from SERVER over UDP, or nil when none comes within
; WAIT ms.  RFC 1035 section 4.2.1 limits a UDP message to 512 bytes.
(def %udp
  (fn (_ server port q id name type wait)
    (def fd (Socket udp-bind 0))
    (%with-fd fd
      (fn (_)
        (Socket send-to-run fd (pair (first q) (Bytes length q)) server port)
        (def deadline (+ (%now-ms) wait))
        (let go ()
          (if (not (%ready? fd deadline)) ()
            (do (def got (Socket recv-from-run fd 512))
                (def run (first got))
                (def reply (list (first run) 0 (rest run)))
                (Heap collect)
                (if (if (str=? (first (rest got)) server) (int= (rest (rest got)) port) #f)
                  (if (%answers? reply id name type) reply (go))
                  (go)))))))))

; N bytes from FD by DEADLINE, as a region, or nil when the peer
; closes first or the deadline passes.
(def %read-n
  (fn (_ fd n deadline)
    (def w (Bytes writer))
    (let go ((have 0))
      (if (int< have n)
        (if (not (%ready? fd deadline)) ()
          (let ((run (Socket recv-run fd (int- n have))))
            (if (null? run) ()
              (if (int= (rest run) 0) ()
                (do (Bytes put w (list (first run) 0 (rest run)))
                    (Heap collect)
                    (go (int+ have (rest run))))))))
        (Bytes copy (Bytes written w))))))

; The reply to Q from SERVER over TCP, each message led by its length
; (RFC 1035 section 4.2.2), or nil.
(def %tcp
  (fn (_ server port q id name type wait)
    (def fd (guard (_ -1) (Socket tcp-connect server port)))
    (if (int< fd 0) ()
      (%with-fd fd
        (fn (_)
          (def w (Bytes writer))
          (Bytes put-u16 w (Bytes length q))
          (Bytes put w q)
          (def out (Bytes written w))
          (Socket send-run fd (first (Bytes copy out)) (Bytes length out))
          (def deadline (+ (%now-ms) wait))
          (def head (%read-n fd 2 deadline))
          (def reply (if (null? head) () (%read-n fd (%u16 head 0) deadline)))
          (if (null? reply) () (if (%answers? reply id name type) reply ())))))))

(def-class Dns ()
  (doc "A stub resolver: questions to the name servers resolv.conf names, over UDP, and over TCP when the answer is too long for a datagram. (Dns lookup) answers a name's records of one type, (Dns mx) its mail exchangers by preference, (Dns ask) the whole answer."
    (sample "(Dns lookup \"example.org\" 'a)" "(\"93.184.215.14\")")
    (see lookup) (see mx) (see ask) (see parse))
  (static
    (method query (self (param id INTEGER "The question's ID, below 2^16")
                        (param name STRING "The name asked about; a trailing dot is taken off")
                        (param type SYMBOL|INTEGER "a, ns, cname, soa, ptr, mx, txt, aaaa or srv, or a type's number"))
      (doc "A question's bytes, as RFC 1035 section 4.1 has them: one question of class IN, recursion desired. A label that is empty or longer than 63 bytes, or a name longer than 255, raises a label 'value."
        (returns LIST "The message, a region (BUF START LEN)")
        (example "(Bytes hex (Dns query 4660 \"a.bc\" 'mx))" "\"123401000001000000000000016102626300000f0001\"")
        (example "(guard (e (Err label e)) (Dns query 1 \"a..b\" 'a))" "'value"))
      (def w (Bytes writer))
      (List for-each (fn (_ n) (Bytes put-u16 w n)) (list id 256 1 0 0 0))
      (%put-name! w name)
      (Bytes put-u16 w (%type-code type))
      (Bytes put-u16 w 1)
      (Bytes copy (Bytes written w)))

    (method parse (self (param message LIST "A message, a region (BUF START LEN)"))
      (doc "A message's fields: id, response (the QR bit), truncated (TC), rcode (noerror, formerr, servfail, nxdomain, notimp or refused, or the number), questions ((NAME . TYPE) ...), and answers, authority and additional, each a list of records. A record is name, type, ttl and data: an address's text for a and aaaa, a name for ns, cname and ptr, (PREFERENCE . HOST) for mx, a list of strings for txt, (PRIORITY WEIGHT PORT TARGET) for srv, (MNAME RNAME SERIAL REFRESH RETRY EXPIRE MINIMUM) for soa, and for another type its bytes. A message that ends early or holds a name that does not end raises a label 'value."
        (returns ALIST "The fields")
        (example "(Assoc get 'answers (Dns parse (Bytes of-hex \"12348180000100010000000001610262630000010001c00c000100010000012c00040a000001\")))" "((('name . \"a.bc\") ('type . 'a) ('ttl . 300) ('data . \"10.0.0.1\")))")
        (example "(Assoc get 'rcode (Dns parse (Bytes of-hex \"123481830000000000000000\")))" "'nxdomain"))
      (def flags (%u16 message 2))
      (def qs (%questions message 12 (%u16 message 4)))
      (def an (%records message (rest qs) (%u16 message 6)))
      (def ns (%records message (rest an) (%u16 message 8)))
      (def ar (%records message (rest ns) (%u16 message 10)))
      (list (pair (lit id) (%u16 message 0))
            (pair (lit response) (int= (int& flags 32768) 32768))
            (pair (lit truncated) (int= (int& flags 512) 512))
            (pair (lit rcode) (%rcode-name (int& flags 15)))
            (pair (lit questions) (first qs))
            (pair (lit answers) (first an))
            (pair (lit authority) (first ns))
            (pair (lit additional) (first ar))))

    (method config (self . (param path STRING "The file; /etc/resolv.conf without one"))
      (doc "What resolv.conf says: servers, its first three IPv4 nameserver lines, or 127.0.0.1 where it has none; timeout, the seconds a server is waited for, 5 unless an options line says (at most 30); attempts, the rounds of the servers, 2 unless it says (at most 5). A file that cannot be read says nothing."
        (returns ALIST "((servers . LIST) (timeout . INTEGER) (attempts . INTEGER))")
        (sample "(Dns config)" "((servers \"192.168.1.1\") (timeout . 5) (attempts . 2))"))
      (def cfg (%conf-read (if (null? path) "/etc/resolv.conf" (first path))))
      (list (pair (lit servers) (if (null? (first cfg)) (list "127.0.0.1") (List reverse (first cfg))))
            (pair (lit timeout) (first (rest cfg)))
            (pair (lit attempts) (first (rest (rest cfg))))))

    (method ask (self (param name STRING "The name asked about")
                      (param type SYMBOL|INTEGER "The type asked for, as (Dns query) takes it")
                      . (param opts ALIST "Optional: servers, port (53), timeout in seconds, attempts; what (Dns config) says otherwise"))
      (doc "The answer to one question, parsed as (Dns parse) does: from the first server to answer noerror or nxdomain, asked over TCP when its UDP answer is truncated. Where every server answered with another rcode, the last of those answers. Raises a label 'io when no server answered at all."
        (returns ALIST "The answer's fields")
        (sample "(Assoc get 'rcode (Dns ask \"no-such-name.example\" 'a))" "'nxdomain"))
      (def o (if (null? opts) () (first opts)))
      (def cfg (if (if (Assoc find (lit servers) o) (if (Assoc find (lit timeout) o) (Assoc find (lit attempts) o) #f) #f) () (Dns config)))
      (def servers (%opt (lit servers) o (%opt (lit servers) cfg ())))
      (def port (%opt (lit port) o 53))
      (def wait (* 1000 (%opt (lit timeout) o (%opt (lit timeout) cfg 5))))
      (def attempts (%opt (lit attempts) o (%opt (lit attempts) cfg 2)))
      (def id (%u16 (Bytes random 2) 0))
      (def q (Dns query id name type))
      (def answer
        (let round ((k 0) (last ()))
          (if (int= k attempts) last
            (let each ((l servers) (last last))
              (if (null? l) (round (int+ k 1) last)
                (do (def server (first l))
                    (def udp (guard (_ ()) (%udp server port q id name type wait)))
                    (def reply (if (null? udp) () (if (%truncated? udp) (guard (_ ()) (%tcp server port q id name type wait)) udp)))
                    (def m (if (null? reply) () (guard (_ ()) (Dns parse reply))))
                    (match
                      ((null? m) (each (rest l) last))
                      ((eq? (Assoc get (lit rcode) m) (lit noerror)) m)
                      ((eq? (Assoc get (lit rcode) m) (lit nxdomain)) m)
                      (#t (each (rest l) m)))))))))
      (when (null? answer) (Err raise (lit io) (Str8 append "Dns: no server answered for " name) ()))
      answer)

    (method lookup (self (param name STRING "The name asked about")
                         (param type SYMBOL|INTEGER "The type asked for, as (Dns query) takes it")
                         . (param opts ALIST "Optional, as (Dns ask) takes them"))
      (doc "The data of the answer's records of TYPE, in the order the server gave them; nil when the name has none or does not exist. Raises a label 'io when no server could answer: none answered, or every one said servfail, refused, notimp or formerr."
        (returns LIST "Each record's data, as (Dns parse) gives it")
        (sample "(Dns lookup \"example.org\" 'aaaa)" "(\"2606:2800:21f:cb07:6820:80da:af6b:8b2c\")"))
      (def m (Dns ask name type (if (null? opts) () (first opts))))
      (def rcode (Assoc get (lit rcode) m))
      (match
        ((eq? rcode (lit nxdomain)) ())
        ((eq? rcode (lit noerror))
          (let ((want (%type-name (%type-code type))))
            (List map (fn (_ rec) (Assoc get (lit data) rec))
              (List filter (fn (_ rec) (%same-type? (Assoc get (lit type) rec) want)) (Assoc get (lit answers) m)))))
        (#t (Err raise (lit io) (Str8 append "Dns: the servers could not answer for " name ": " (if (symbol? rcode) (symbol->str rcode) (%number->str rcode))) ()))))

    (method mx (self (param name STRING "A mail domain")
                     . (param opts ALIST "Optional, as (Dns ask) takes them"))
      (doc "NAME's mail exchangers, (PREFERENCE . HOST) from the lowest preference, those with the same in the order the server gave them; nil when it has none, where RFC 5321 section 5.1 has mail go to the name's own address. A domain that takes no mail says so with one exchanger, (0 . \".\"), RFC 7505's null MX."
        (returns LIST "((PREFERENCE . HOST) ...)")
        (sample "(Dns mx \"example.org\")" "((0 . \".\"))"))
      (List sort-by first (Dns lookup name (lit mx) (if (null? opts) () (first opts)))))))

(doc (provide x/net/dns Dns)
  (example "(Assoc get 'rcode (Dns parse (Bytes of-hex \"123481830000000000000000\")))" "'nxdomain")
  "Dns: a stub resolver over UDP and TCP, as RFC 1035 has one, with RFC 7766's TCP and RFC 5452's checks on a reply.")
