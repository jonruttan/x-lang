# Dns: a stub resolver over UDP and TCP
# @weight 2

Questions built and answers read as RFC 1035 has them, resolv.conf read
as resolv.conf(5) has it, and the exchange: a forked child on loopback
answers as a name server would, by datagram and over TCP.  The child never
returns to the runner: it execs a shell that exits, whatever happened.

## the fixture

### a message from a question's bytes and an answer's; a server in a child

```x
(do (import x/net/dns) (import x/codec/bytes) (import x/type/assoc) (import x/sys/posix) (import x/sys/socket) (import x/sys/file)
  ; The reply to QUERY: its ID and question, FLAGS, and ANSWERS, each
  ; (TYPE . RDATA-HEX) for the question's name, a TTL of 300.
  (def %dn-reply
    (fn (_ query flags answers)
      (def w (Bytes writer))
      (Bytes put-u16 w (Bytes get-u16 (Bytes reader query)))
      (Bytes put-u16 w flags)
      (Bytes put-u16 w 1)
      (Bytes put-u16 w (List length answers))
      (Bytes put-u16 w 0)
      (Bytes put-u16 w 0)
      (Bytes put w (Bytes sub query 12 (- (Bytes length query) 12)))
      (List for-each
        (fn (_ a)
          (def data (Bytes of-hex (rest a)))
          (Bytes put-u16 w 49164)
          (Bytes put-u16 w (first a))
          (Bytes put-u16 w 1)
          (Bytes put-u32 w 300)
          (Bytes put-u16 w (Bytes length data))
          (Bytes put w data))
        answers)
      (Bytes copy (Bytes written w))))
  ; The answers' data for a question about a.bc, its reply made by
  ; %dn-reply with noerror.
  (def %dn-data
    (fn (_ type answers)
      (List map (fn (_ r) (Assoc get 'data r))
        (Assoc get 'answers (Dns parse (%dn-reply (Dns query 1 "a.bc" type) 33152 answers))))))
  ; A child answering one question on a UDP socket: REPLIES takes the
  ; query and answers what to send back, in order.  Answers (PID . PORT).
  (def %dn-serve
    (fn (_ replies)
      (def fd (Socket udp-bind 0))
      (def port (Socket local-port fd))
      (def pid (Sys fork))
      (when (= pid 0)
        (do (guard (e ())
              (let ((got (Socket recv-from-run fd 512)))
                (List for-each
                  (fn (_ r) (Socket send-to-run fd (pair (first r) (Bytes length r)) (first (rest got)) (rest (rest got))))
                  (replies (list (first (first got)) 0 (rest (first got)))))))
            (Sys exec "/bin/sh" (list "-c" "exit 0"))))
      (Socket close fd)
      (pair pid port)))
  (def %dn-stop (fn (_ child) (do (Sys kill (first child) 9) (Sys wait (first child)))))
  (def %dn-opts (fn (_ port) (list (pair 'servers (list "127.0.0.1")) (pair 'port port) (pair 'timeout 2) (pair 'attempts 1))))
  (List length (%dn-data 'a (list (pair 1 "0a000001")))))
```
---
    1

## questions

### a question's bytes: its ID, recursion desired, the name's labels, the type, class IN

```x
(list (Bytes hex (Dns query 4660 "a.bc" 'mx))
      (Bytes hex (Dns query 4660 "a.bc." 'mx))
      (Bytes hex (Dns query 1 "." 'ns))
      (Bytes hex (Dns query 1 "a" 99)))
```
---
    ("123401000001000000000000016102626300000f0001" "123401000001000000000000016102626300000f0001" "0001010000010000000000000000020001" "00010100000100000000000001610000630001")

### an empty label, one past 63 bytes, a name past 255, or a type with no name raises 'value; 63 bytes and 255 do not

```x
(def a63 (Str8 repeat 63 "a"))
(def long (Str8 join "." (list a63 a63 a63 a63)))
(def most (Str8 join "." (list a63 a63 a63 (Str8 repeat 61 "a"))))
(list (List map (fn (_ q) (guard (e (Err label e)) (Dns query 1 (first q) (rest q))))
        (list (pair "a..b" 'a) (pair ".a" 'a) (pair (Str8 repeat 64 "a") 'a) (pair long 'a) (pair "a" 'bogus)))
      (Bytes length (Dns query 1 a63 'a))
      (Bytes length (Dns query 1 most 'a)))
```
---
    (('value 'value 'value 'value 'value) 81 271)

## answers

### a message's header fields and its records, the answer's name read through a pointer

```x
(def m (Dns parse (%dn-reply (Dns query 4660 "a.bc" 'a) 33152 (list (pair 1 "0a000001") (pair 1 "c0a80001")))))
(list (Assoc get 'id m) (Assoc get 'response m) (Assoc get 'truncated m) (Assoc get 'rcode m)
      (Assoc get 'questions m) (Assoc get 'answers m) (Assoc get 'authority m))
```
---
    (4660 #t #f 'noerror (("a.bc" . 'a)) ((('name . "a.bc") ('type . 'a) ('ttl . 300) ('data . "10.0.0.1")) (('name . "a.bc") ('type . 'a) ('ttl . 300) ('data . "192.168.0.1"))) ())

### the rcodes by name, the TC bit, and a number for an rcode with no name

```x
(List map
  (fn (_ flags) (let ((m (Dns parse (%dn-reply (Dns query 1 "a.bc" 'a) flags ())))) (list (Assoc get 'rcode m) (Assoc get 'truncated m))))
  (list 33153 33154 33155 33156 33157 33664 33158))
```
---
    (('formerr #f) ('servfail #f) ('nxdomain #f) ('notimp #f) ('refused #f) ('noerror #t) (6 #f))

### IPv6 addresses as RFC 5952 writes them: the first longest run of zeros as ::, one zero kept

```x
(%dn-data 'aaaa (List map (fn (_ h) (pair 28 h))
  (list "20010db8000000000000000000000001" "00000000000000000000000000000000" "00000000000000000000000000000001"
        "fe80000000000000000000000000abcd" "00010000000000020000000000000003" "00010000000000020000000000030004"
        "00010000000200030004000500060007")))
```
---
    ("2001:db8::1" "::" "::1" "fe80::abcd" "1:0:0:2::3" "1::2:0:0:3:4" "1:0:2:3:4:5:6:7")

### mx, cname, txt, srv and soa data, names in them read through pointers; another type's bytes as they are

```x
(def d (%dn-data 255 (list (pair 15 "000a026d78c00c") (pair 5 "03777777c00c") (pair 16 "0568656c6c6f0003616263")
                            (pair 33 "000100020019c00c") (pair 6 "c00c0561646d696ec00c7735940000000e100000038400093a800000012c")
                            (pair 99 "0102"))))
(list (List take 5 d) (Bytes hex (first (List drop 5 d))))
```
---
    (((10 . "mx.a.bc") "www.a.bc" ("hello" "" "abc") (1 2 25 "a.bc") ("a.bc" "admin.a.bc" 2000000000 3600 900 604800 300)) "0102")

### a TTL with its top bit set is 0

```x
(List map (fn (_ r) (Assoc get 'ttl r))
  (Assoc get 'answers (Dns parse (Bytes of-hex "00018180000100020000000001610000010001c00c000100018000000000040a000001c00c000100017fffffff00040a000002"))))
```
---
    (0 2147483647)

### a pointer to itself or forward, a label of an unknown kind, a message that ends early, an address of the wrong length raise 'value

```x
(List map (fn (_ h) (guard (e (Err label e)) (Dns parse (Bytes of-hex h))))
  (list "00018180000100010000000001610262630000010001c016000100010000012c00040a000001"
        "00018180000100010000000001610262630000010001c020000100010000012c00040a000001"
        "0001818000010001000000000161026263000001000140000100010000012c00040a000001"
        "00018180000100010000000001610262630000010001"
        "00018180000100010000000001610262630000010001c00c000100010000012c00030a0000"))
```
---
    ('value 'value 'value 'value 'value)

## resolv.conf

### the first three IPv4 nameservers, an options line's timeout and attempts capped; a file not there says nothing

```x
(def path (Str8 append "/tmp/x-dns-spec-" (%number->str (Sys getpid))))
(File write-all path "# a comment\n; another\nnameserver 10.0.0.1\nnameserver ::1\nnameserver  10.0.0.2 \n\tnameserver\t10.0.0.3\nnameserver 10.0.0.4\nsearch example.org\noptions ndots:2 timeout:40 attempts:3")
(def c (Dns config path))
(File unlink path)
(list c (Dns config "/no/such/resolv.conf"))
```
---
    ((('servers "10.0.0.1" "10.0.0.2" "10.0.0.3") ('timeout . 30) ('attempts . 3)) (('servers "127.0.0.1") ('timeout . 5) ('attempts . 2)))

## the exchange

### an A lookup over UDP: the records of the type asked for, a CNAME before them passed over

```x
(def child (%dn-serve (fn (_ q) (list (%dn-reply q 33152 (list (pair 5 "03777777c00c") (pair 1 "0a000001")))))))
(def r (guard (e (list (Err label e) (Err text e))) (Dns lookup "a.bc" 'a (%dn-opts (rest child)))))
(%dn-stop child)
r
```
---
    ("10.0.0.1")

### replies with another ID, for another name, or without the QR bit are dropped; the answer after them is taken

```x
(def child
  (%dn-serve
    (fn (_ q)
      (def id (Bytes get-u16 (Bytes reader q)))
      (list (%dn-reply (Dns query (if (= id 7) 8 7) "a.bc" 'a) 33152 (list (pair 1 "0a090909")))
            (%dn-reply (Dns query id "x.bc" 'a) 33152 (list (pair 1 "0a080808")))
            (%dn-reply q 256 (list (pair 1 "0a070707")))
            (%dn-reply q 33152 (list (pair 1 "0a000001")))))))
(def r (guard (e (list (Err label e) (Err text e))) (Dns lookup "a.bc" 'a (%dn-opts (rest child)))))
(%dn-stop child)
r
```
---
    ("10.0.0.1")

### NXDOMAIN answers nil; SERVFAIL from every server raises 'io

```x
(def nx (%dn-serve (fn (_ q) (list (%dn-reply q 33155 ())))))
(def a (guard (e (list (Err label e) (Err text e))) (Dns lookup "a.bc" 'a (%dn-opts (rest nx)))))
(%dn-stop nx)
(def sf (%dn-serve (fn (_ q) (list (%dn-reply q 33154 ())))))
(def b (guard (e (list (Err label e) (Err text e))) (Dns lookup "a.bc" 'a (%dn-opts (rest sf)))))
(%dn-stop sf)
(list a b)
```
---
    (() ('io "Dns: the servers could not answer for a.bc: servfail"))

### a truncated answer is asked again over TCP, each message led by its length

```x
(def ufd (Socket udp-bind 0))
(def port (Socket local-port ufd))
(def lfd (Socket tcp-listen-on "127.0.0.1" port))
; The fork and the child's work sit in one form: a child back at the
; top level would read the batch from the same stdin as its parent.
(def pid
  ((fn (_)
     (def p (Sys fork))
     (when (= p 0)
       (do (guard (e ())
             (do (def got (Socket recv-from-run ufd 512))
                 (def tc (%dn-reply (list (first (first got)) 0 (rest (first got))) 33664 ()))
                 (Socket send-to-run ufd (pair (first tc) (Bytes length tc)) (first (rest got)) (rest (rest got)))
                 (def c (Socket accept lfd))
                 (def head (Socket recv-run c 2))
                 (def n (Bytes get-u16 (Bytes reader (list (first head) 0 (rest head)))))
                 (def body (Socket recv-run c n))
                 (def full (%dn-reply (list (first body) 0 (rest body)) 33152 (list (pair 1 "0a000002"))))
                 (def w (Bytes writer))
                 (Bytes put-u16 w (Bytes length full))
                 (Bytes put w full)
                 (def out (Bytes copy (Bytes written w)))
                 (Socket send-run c (first out) (Bytes length out))
                 (Socket close c)))
           (Sys exec "/bin/sh" (list "-c" "exit 0"))))
     p)))
(Socket close ufd)
(Socket close lfd)
(def r (guard (e (list (Err label e) (Err text e))) (Dns lookup "a.bc" 'a (%dn-opts port))))
(%dn-stop (pair pid port))
r
```
---
    ("10.0.0.2")

### a server that never answers: 'io once its timeout passes

```x
(def fd (Socket udp-bind 0))
(def r (guard (e (list (Err label e) (Err text e)))
  (Dns lookup "a.bc" 'a (list (pair 'servers (list "127.0.0.1")) (pair 'port (Socket local-port fd)) (pair 'timeout 1) (pair 'attempts 1)))))
(Socket close fd)
r
```
---
    ('io "Dns: no server answered for a.bc")

### mail exchangers from the lowest preference, those with the same in the order given

```x
(def child (%dn-serve (fn (_ q) (list (%dn-reply q 33152 (list (pair 15 "00140162c00c") (pair 15 "000a0161c00c") (pair 15 "00140163c00c")))))))
(def r (guard (e (list (Err label e) (Err text e))) (Dns mx "a.bc" (%dn-opts (rest child)))))
(%dn-stop child)
r
```
---
    ((10 . "a.a.bc") (20 . "b.a.bc") (20 . "c.a.bc"))
