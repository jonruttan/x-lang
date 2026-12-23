# Tls13
# @weight 15
# @timeout-scale 4

The TLS 1.3 client written in x, against `openssl s_server` on a
certificate made for the run: the handshake, application data both ways,
and the server's close.  The server's certificate is self-signed RSA, so
the exchanges ask for ('insecure), and one without it is refused: its
CertificateVerify, RSA-PSS (scheme 2052), holds, and then the
certificate, made with a common name alone, names no host.  connect
builds every engine it uses before it dials (ready!), so the file
carries the weight and the timeout of engine builds.  A chain that ends
at a root made for the run is checked against the roots the caller
gives.  Last, accept, the
server's side, against `openssl s_client` and x's own client, and a
request for a client certificate, declined.

## connecting

### a GET over TLS 1.3, the reply read to the server's close

`s_server -www` answers a GET with a page about the session, which names
the protocol and the cipher suite it agreed; a second connection without
('insecure) is refused by the certificate check.

```x
(do (import x/net/tls13) (import x/sys/socket) (import x/sys/posix) (import x/sys/proc)
  (def %t13-dir (Str8 append "/tmp/x-lang-tls13-" (%number->str (Sys getpid))))
  (def %t13-probe (Socket tcp-listen 0))
  (def %t13-port (Socket local-port %t13-probe))
  (Socket close %t13-probe)
  (Proc run! (list "/bin/sh" "-c"
    (Str8 append "mkdir -p " %t13-dir " && cd " %t13-dir
      " && openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 1 -subj /CN=localhost >/dev/null 2>&1"
      " && { openssl s_server -quiet -www -tls1_3 -accept " (%number->str %t13-port)
      " -cert cert.pem -key key.pem >/dev/null 2>&1 & echo $! > pid; } && sleep 1")))
  (def %t13-read
    (fn (self s acc)
      (let ((r (Tls13 recv-run s 4096)))
        (if (null? r) acc (self s (Str8 append acc (Str8 slice 0 (rest r) (first r))))))))
  (def %t13-result
    (guard (e (list 'raised (Err label e) (e msg)))
      (let ((s (Tls13 connect "127.0.0.1" %t13-port (list (pair 'host "localhost") (list 'insecure)))))
        (do (Tls13 send s "GET / HTTP/1.0\r\n\r\n")
            (def page (%t13-read s ""))
            (Tls13 close s)
            (list (Str8 starts? "HTTP/1.0 200" page)
                  (Str8 includes? "TLSv1.3" page)
                  (Str8 includes? "CHACHA20" page)
                  (List length (Tls13 certificates s))
                  (guard (e (list (Err label e) (e msg)))
                    (Tls13 connect "127.0.0.1" %t13-port (list (pair 'host "localhost")))))))))
  (Proc run! (list "/bin/sh" "-c" (Str8 append "kill $(cat " %t13-dir "/pid) 2>/dev/null; rm -rf " %t13-dir)))
  (write %t13-result))
```
---
    (#t #t #t 1 ('io "Tls13: X509: the server's certificate does not name localhost"))

### over: the same session on descriptors the caller opened

`over` runs the handshake on a pair of descriptors already open: here the
socket a TCP connect made, read and written both, then a pair of pipes to
`nc`, which carries the bytes to the server -- a program between, as
busybox's `ssl_client -e` has it.  Each gets the page, and close leaves the
caller's descriptors open.  The pipe into `nc` is closed once the request
is sent, the client having nothing more to write: Debian's `nc` holds its
output open until its input ends, so the page would otherwise never end.

```x
(do (import x/net/tls13) (import x/sys/socket) (import x/sys/posix) (import x/sys/proc)
  (def %t13o-dir (Str8 append "/tmp/x-lang-tls13o-" (%number->str (Sys getpid))))
  (def %t13o-probe (Socket tcp-listen 0))
  (def %t13o-port (Socket local-port %t13o-probe))
  (Socket close %t13o-probe)
  (Proc run! (list "/bin/sh" "-c"
    (Str8 append "mkdir -p " %t13o-dir " && cd " %t13o-dir
      " && openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 1 -subj /CN=localhost >/dev/null 2>&1"
      " && { openssl s_server -quiet -www -tls1_3 -accept " (%number->str %t13o-port)
      " -cert cert.pem -key key.pem >/dev/null 2>&1 & echo $! > pid; } && sleep 1")))
  (def %t13o-read
    (fn (self s acc)
      (let ((r (Tls13 recv-run s 4096)))
        (if (null? r) acc (self s (Str8 append acc (Str8 slice 0 (rest r) (first r))))))))
  ; SENT runs once the request is out
  (def %t13o-page
    (fn (_ in out sent)
      (let ((s (Tls13 over in out (list (pair 'host "localhost") (list 'insecure)))))
        (do (Tls13 send s "GET / HTTP/1.0\r\n\r\n")
            (sent)
            (def page (%t13o-read s ""))
            (Tls13 close s)
            (list (Str8 starts? "HTTP/1.0 200" page) (Str8 includes? "TLSv1.3" page))))))
  (def %t13o-socket
    (guard (e (list 'raised (Err label e) (e msg)))
      (let ((fd (Socket tcp-connect "127.0.0.1" %t13o-port)))
        (let ((r (%t13o-page fd fd (fn (_) ()))))
          ; still open: close answers 0
          (list r (Sys close fd))))))
  (def %t13o-pipes
    (guard (e (list 'raised (Err label e) (e msg)))
      (let ((to (Sys pipe)) (from (Sys pipe)))
        (let ((pid (Sys fork)))
          (when (= pid 0)
            ; the pipes' own descriptors closed once they are 0 and 1,
            ; so nc's are the only copies
            (do (Sys close (rest to)) (Sys close (first from))
                (Sys dup2 (first to) 0) (Sys dup2 (rest from) 1)
                (Sys close (first to)) (Sys close (rest from))
                (Sys exec "/usr/bin/nc" (list "127.0.0.1" (%number->str %t13o-port)))
                (Sys exit 127)))
          (Sys close (first to))
          (Sys close (rest from))
          (let ((r (%t13o-page (first from) (rest to) (fn (_) (Sys close (rest to))))))
            (do (Sys close (first from)) (Sys wait pid) r))))))
  (Proc run! (list "/bin/sh" "-c" (Str8 append "kill $(cat " %t13o-dir "/pid) 2>/dev/null; rm -rf " %t13o-dir)))
  (write (list %t13o-socket %t13o-pipes)))
```
---
    (((#t #t) 0) (#t #t))

### a reply of many records, NULs and all, every byte in order

`s_server -WWW` serves a file of 100000 bytes, every value 0-255 in
turn, so it crosses six full 16384-byte records and a part, and its digest is
checked; the reader collects between records, as a caller of Tls13 does.

```x
(do (import x/net/tls13) (import x/sys/socket) (import x/sys/posix) (import x/sys/proc) (import x/codec/bytes) (import x/codec/sha256)
  (def %t13b-dir (Str8 append "/tmp/x-lang-tls13b-" (%number->str (Sys getpid))))
  (def %t13b-probe (Socket tcp-listen 0))
  (def %t13b-port (Socket local-port %t13b-probe))
  (Socket close %t13b-probe)
  (Proc run! (list "/bin/sh" "-c"
    (Str8 append "mkdir -p " %t13b-dir " && cd " %t13b-dir
      " && openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 1 -subj /CN=localhost >/dev/null 2>&1"
      " && LC_ALL=C awk 'BEGIN { for (i = 0; i < 100000; i++) printf \"%c\", i % 256 }' > big"
      " && { openssl s_server -quiet -WWW -tls1_3 -accept " (%number->str %t13b-port)
      " -cert cert.pem -key key.pem >/dev/null 2>&1 & echo $! > pid; } && sleep 1")))
  (def %t13b-result
    (guard (e (list 'raised (Err label e) (e msg)))
      (let ((s (Tls13 connect "127.0.0.1" %t13b-port (list (pair 'host "localhost") (list 'insecure)))))
        (do (Tls13 send s "GET /big HTTP/1.0\r\n\r\n")
            (def w (Bytes writer))
            ((fn (self)
               (let ((r (Tls13 recv-run s 16384)))
                 (unless (null? r)
                   (do (Bytes put w (list (first r) 0 (rest r))) (Heap collect) (self))))))
            (Tls13 close s)
            (def all (Bytes written w))
            ; the body follows the head's blank line
            (def body-at ((fn (self i) (if (and (= (Bytes ref all i) 13) (= (Bytes ref all (+ i 1)) 10)
                                                (= (Bytes ref all (+ i 2)) 13) (= (Bytes ref all (+ i 3)) 10))
                                          (+ i 4) (self (+ i 1)))) 0))
            (def body (Bytes copy (Bytes sub all body-at (- (Bytes length all) body-at))))
            ; the file's digest, as shasum -a 256 gives it
            (list (Bytes length body) (Sha256 hex-n (first body) (Bytes length body)))))))
  (Proc run! (list "/bin/sh" "-c" (Str8 append "kill $(cat " %t13b-dir "/pid) 2>/dev/null; rm -rf " %t13b-dir)))
  (write %t13b-result))
```
---
    (100000 "db8f1d69251d95e2c88268d3c540533cc5182e0e33065a6f3f322f606a574489")

## roots of the caller's own

### (roots . ROOTS): a private root accepted when given, and nothing else is

Two roots are made for the run, with one subject name and a key each, and
the first signs a certificate for `localhost`.  `s_server` sends that
certificate alone.  Given the first root -- as a list of parsed
certificates, or as a function from an issuer's name to the roots that
bear it -- the client takes the server and reads its page.  Without the
option the chain is walked to Mozilla's roots, which do not hold it; the
second root has the issuer's name and not its key; and an option that is
present and empty trusts nothing: each is refused.  The name is still
checked against a private root.

```x
(do (import x/net/tls13) (import x/net/x509) (import x/sys/socket) (import x/sys/posix) (import x/sys/proc) (import x/sys/file)
  (def %t13c-dir (Str8 append "/tmp/x-lang-tls13c-" (%number->str (Sys getpid))))
  (def %t13c-probe (Socket tcp-listen 0))
  (def %t13c-port (Socket local-port %t13c-probe))
  (Socket close %t13c-probe)
  (Proc run! (list "/bin/sh" "-c"
    (Str8 append "mkdir -p " %t13c-dir " && cd " %t13c-dir
      " && openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.crt -days 1 -subj /CN=x-lang-spec-root >/dev/null 2>&1"
      " && openssl req -x509 -newkey rsa:2048 -nodes -keyout other.key -out other.crt -days 1 -subj /CN=x-lang-spec-root >/dev/null 2>&1"
      " && openssl req -new -newkey rsa:2048 -nodes -keyout leaf.key -out leaf.csr -subj /CN=localhost >/dev/null 2>&1"
      " && echo subjectAltName=DNS:localhost > ext"
      " && openssl x509 -req -in leaf.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 1 -extfile ext -out leaf.crt >/dev/null 2>&1"
      " && { openssl s_server -quiet -www -tls1_3 -accept " (%number->str %t13c-port)
      " -cert leaf.crt -key leaf.key >/dev/null 2>&1 & echo $! > pid; } && sleep 1")))
  (def %t13c-roots
    (fn (_ name)
      (List map (fn (_ der) (X509 parse der)) (X509 from-pem (File read-all (Str8 append %t13c-dir "/" name))))))
  (def %t13c-read
    (fn (self s acc)
      (let ((r (Tls13 recv-run s 4096)))
        (if (null? r) acc (self s (Str8 append acc (Str8 slice 0 (rest r) (first r))))))))
  ; one connection with OPTS: #t when the page came, or the error raised
  (def %t13c-try
    (fn (_ opts)
      (guard (e (list (Err label e) (e msg)))
        (let ((s (Tls13 connect "127.0.0.1" %t13c-port opts)))
          (do (Tls13 send s "GET / HTTP/1.0\r\n\r\n")
              (def page (%t13c-read s ""))
              (Tls13 close s)
              (Str8 starts? "HTTP/1.0 200" page))))))
  (def %t13c-result
    (guard (e (list 'raised (Err label e) (e msg)))
      (let ((ca (%t13c-roots "ca.crt")) (other (%t13c-roots "other.crt")))
        (list (%t13c-try (list (pair 'host "localhost") (pair 'roots ca)))
              (%t13c-try (list (pair 'host "localhost") (pair 'roots (fn (_ name) ca))))
              (%t13c-try (list (pair 'host "localhost")))
              (%t13c-try (list (pair 'host "localhost") (pair 'roots other)))
              (%t13c-try (list (pair 'host "localhost") (pair 'roots ())))
              (%t13c-try (list (pair 'host "example.test") (pair 'roots ca)))))))
  (Proc run! (list "/bin/sh" "-c" (Str8 append "kill $(cat " %t13c-dir "/pid) 2>/dev/null; rm -rf " %t13c-dir)))
  (write %t13c-result))
```
---
    (#t #t ('io "Tls13: X509: no path to a trusted root") ('io "Tls13: X509: no path to a trusted root") ('io "Tls13: X509: no path to a trusted root") ('io "Tls13: X509: the server's certificate does not name example.test"))

## the engines

### ready! builds every engine a connect uses, and is idempotent

```x
(do (import x/net/tls13)
  (write (list (Tls13 ready!) (Tls13 ready!))))
```
---
    (#t #t)

### pending?: what the session read ahead, which poll does not see

`s_server -WWW` serves 100000 bytes in records of 16384: a recv-run of 100
leaves the rest of the first record in the session, so `pending?` holds;
once the reply is read to the server's close, nothing is.

```x
(do (import x/net/tls13) (import x/sys/socket) (import x/sys/posix) (import x/sys/proc)
  (def %t13p-dir (Str8 append "/tmp/x-lang-tls13p-" (%number->str (Sys getpid))))
  (def %t13p-probe (Socket tcp-listen 0))
  (def %t13p-port (Socket local-port %t13p-probe))
  (Socket close %t13p-probe)
  (Proc run! (list "/bin/sh" "-c"
    (Str8 append "mkdir -p " %t13p-dir " && cd " %t13p-dir
      " && openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 1 -subj /CN=localhost >/dev/null 2>&1"
      " && LC_ALL=C awk 'BEGIN { for (i = 0; i < 100000; i++) printf \"%c\", 97 + i % 26 }' > big"
      " && { openssl s_server -quiet -WWW -tls1_3 -accept " (%number->str %t13p-port)
      " -cert cert.pem -key key.pem >/dev/null 2>&1 & echo $! > pid; } && sleep 1")))
  (def %t13p-result
    (guard (e (list 'raised (Err label e) (e msg)))
      (let ((s (Tls13 connect "127.0.0.1" %t13p-port (list (pair 'host "localhost") (list 'insecure)))))
        (do (Tls13 send s "GET /big HTTP/1.0\r\n\r\n")
            ; the head may come in a record of its own: read past it into the body
            ((fn (self got) (when (< got 1000) (let ((r (Tls13 recv-run s 100))) (unless (null? r) (self (+ got (rest r))))))) 0)
            (def mid (Tls13 pending? s))
            ((fn (self) (let ((r (Tls13 recv-run s 16384))) (unless (null? r) (do (Heap collect) (self))))))
            (def after (Tls13 pending? s))
            (Tls13 close s)
            (list mid after)))))
  (Proc run! (list "/bin/sh" "-c" (Str8 append "kill $(cat " %t13p-dir "/pid) 2>/dev/null; rm -rf " %t13p-dir)))
  (write %t13p-result))
```
---
    (#t #f)

## Http over the session

### https: (insecure) reads from a self-signed server; verification refuses it

`openssl s_server` with a self-signed certificate made for the run: (insecure)
reads from it, and the certificate check refuses it without.  The case is
here and not in http.spec.md because a connect builds the engines when the
machine's compile cache does not hold them, and this file carries the
weight and the timeout of those builds.

```x
(do (import x/net/http) (import x/sys/posix) (import x/sys/proc)
  (def %ht-dir (Str8 append "/tmp/x-lang-http-tls-" (%number->str (Sys getpid))))
  (def %ht-probe (Socket tcp-listen 0))
  (def %ht-port (Socket local-port %ht-probe))
  (Socket close %ht-probe)
  (Proc run! (list "/bin/sh" "-c"
    (Str8 append "mkdir -p " %ht-dir " && cd " %ht-dir
      " && openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 1 -subj /CN=localhost >/dev/null 2>&1"
      " && { openssl s_server -quiet -www -accept " (%number->str %ht-port)
      " -cert cert.pem -key key.pem >/dev/null 2>&1 & echo $! > pid; } && sleep 1")))
  (def url (Str8 append "https://127.0.0.1:" (%number->str %ht-port) "/"))
  ; the server is stopped whatever the exchange does
  (def %ht-result
    (guard (e e)
      (let ((s (Http open "GET" url () () (list (list 'insecure)))))
        (let ((body (bytes->str (Http %drain s))))
          (do (Http close s)
              (list (s status) (Str8 includes? "s_server" body)
                    (guard (e (Err label e)) (Http open "GET" url () ()))))))))
  (Proc run! (list "/bin/sh" "-c" (Str8 append "kill $(cat " %ht-dir "/pid); rm -rf " %ht-dir)))
  %ht-result)
```
---
    (200 #t 'io)

## the server's side

### accept: openssl s_client against an RSA key and an Ed25519 key, x's own client, and the hellos it refuses

Each case listens on a free port of 127.0.0.1 and runs the client in a
child: `openssl s_client -quiet` sends "ping" and prints what comes back;
the server reads the ping, answers "pong" and closes.  The keys and their
self-signed certificates are made for the run, each key and certificate
in one PEM file, as busybox's `ssl_server -f` takes them.  x's own client
signs nothing and checks RSA-PSS but not Ed25519, so against the Ed25519
key it is refused; so is s_client offering AES-GCM alone, which would need
a HelloRetryRequest for a suite this server has.  The report is what the
server read, or the error it raised, and what the client printed.

```x
(do (import x/net/tls13) (import x/sys/socket) (import x/sys/posix) (import x/sys/proc) (import x/sys/file)
  (def %t13a-dir (Str8 append "/tmp/x-lang-tls13a-" (%number->str (Sys getpid))))
  (Proc run! (list "/bin/sh" "-c"
    (Str8 append "mkdir -p " %t13a-dir " && cd " %t13a-dir
      " && openssl req -x509 -newkey rsa:2048 -nodes -keyout rsa.key -out rsa.crt -days 1 -subj /CN=localhost >/dev/null 2>&1"
      " && cat rsa.key rsa.crt > rsa.pem"
      " && openssl req -x509 -newkey ed25519 -nodes -keyout ed.key -out ed.crt -days 1 -subj /CN=localhost >/dev/null 2>&1"
      " && cat ed.key ed.crt > ed.pem")))
  ; the engines built once, before any child is forked
  (Tls13 ready!)
  (def %t13a-pem (fn (_ name) (File read-all (Str8 append %t13a-dir "/" name))))
  ; one session: CLIENT run in a child with the port, then what the server read and what the client printed
  (def %t13a-one
    (fn (_ pem client)
      (def l (Socket tcp-listen-on "127.0.0.1" 0))
      (def port (Socket local-port l))
      (def pid (Sys fork))
      (when (= pid 0)
        (do (Socket close l)
            (Proc run! (list "/bin/sh" "-c" (Str8 append "rm -f " %t13a-dir "/out")))
            (client port)
            (Sys exit 0)))
      (def fd (Socket accept l))
      (Socket close l)
      (def read
        (guard (e (list (Err label e) (e msg)))
          (let ((s (Tls13 accept fd fd (list (pair 'pem (%t13a-pem pem))))))
            (do (def got (Tls13 recv-run s 100))
                (Tls13 send s "pong\n")
                (Tls13 close s)
                (Str8 slice 0 (rest got) (first got))))))
      (Socket close fd)
      (Sys wait pid)
      (list read (guard (e "") (%t13a-pem "out")))))
  (def %t13a-s-client
    (fn (_ opts)
      (fn (_ port)
        (Proc run! (list "/bin/sh" "-c"
          (Str8 append "cd " %t13a-dir " && printf 'ping\\n' | openssl s_client -quiet -connect 127.0.0.1:" (%number->str port)
            " " opts " > out 2> err"))))))
  (def %t13a-x-client
    (fn (_ port)
      (let ((s (guard (e ()) (Tls13 connect "127.0.0.1" port (list (pair 'host "localhost") (list 'insecure))))))
        (unless (null? s)
          (do (Tls13 send s "ping\n")
              (def r (Tls13 recv-run s 100))
              (File write-all (Str8 append %t13a-dir "/out") (Str8 slice 0 (rest r) (first r))))))))
  (def %t13a-result
    (list (%t13a-one "rsa.pem" (%t13a-s-client "-tls1_3"))
          (%t13a-one "ed.pem" (%t13a-s-client "-tls1_3"))
          (%t13a-one "rsa.pem" %t13a-x-client)
          (%t13a-one "ed.pem" %t13a-x-client)
          (%t13a-one "rsa.pem" (%t13a-s-client "-tls1_3 -ciphersuites TLS_AES_128_GCM_SHA256"))))
  (Proc run! (list "/bin/sh" "-c" (Str8 append "rm -rf " %t13a-dir)))
  (write %t13a-result))
```
---
    (("ping\n" "pong\n") ("ping\n" "pong\n") ("ping\n" "pong\n") (('io "Tls13: the client does not take the scheme this server's key signs with (2055)") "") (('io "Tls13: the client does not offer TLS_CHACHA20_POLY1305_SHA256") ""))

## a request for a client certificate

### declined by the client, asked for by accept

A server may ask the client for a certificate (CertificateRequest); the
client declines with a Certificate message that holds none, and the server
decides whether to go on.  `openssl s_server -verify 1` asks and goes on
without one: its `-www` page says no client certificate came.  accept asks
when given ('request-certificate): x's own client and `openssl s_client`
with no certificate both decline and are served, and `s_client` sending a
certificate is refused, accept checking none.  The report is as in the
case above: what the server read, or the error it raised, and what the
client printed.

```x
(do (import x/net/tls13) (import x/sys/socket) (import x/sys/posix) (import x/sys/proc) (import x/sys/file)
  (def %t13r-dir (Str8 append "/tmp/x-lang-tls13r-" (%number->str (Sys getpid))))
  (def %t13r-probe (Socket tcp-listen 0))
  (def %t13r-port (Socket local-port %t13r-probe))
  (Socket close %t13r-probe)
  (Proc run! (list "/bin/sh" "-c"
    (Str8 append "mkdir -p " %t13r-dir " && cd " %t13r-dir
      " && openssl req -x509 -newkey rsa:2048 -nodes -keyout rsa.key -out rsa.crt -days 1 -subj /CN=localhost >/dev/null 2>&1"
      " && cat rsa.key rsa.crt > rsa.pem"
      " && { openssl s_server -quiet -www -tls1_3 -verify 1 -accept " (%number->str %t13r-port)
      " -cert rsa.crt -key rsa.key >/dev/null 2>&1 & echo $! > pid; } && sleep 1")))
  (def %t13r-read
    (fn (self s acc)
      (let ((r (Tls13 recv-run s 4096)))
        (if (null? r) acc (self s (Str8 append acc (Str8 slice 0 (rest r) (first r))))))))
  (def %t13r-openssl
    (guard (e (list 'raised (Err label e) (e msg)))
      (let ((s (Tls13 connect "127.0.0.1" %t13r-port (list (pair 'host "localhost") (list 'insecure)))))
        (do (Tls13 send s "GET / HTTP/1.0\r\n\r\n")
            (def page (%t13r-read s ""))
            (Tls13 close s)
            (list (Str8 starts? "HTTP/1.0 200" page)
                  (Str8 includes? "TLSv1.3" page)
                  (Str8 includes? "no client certificate available" page))))))
  (Proc run! (list "/bin/sh" "-c" (Str8 append "kill $(cat " %t13r-dir "/pid) 2>/dev/null")))
  (def %t13r-pem (fn (_ name) (File read-all (Str8 append %t13r-dir "/" name))))
  ; one session of accept asking for a certificate: CLIENT run in a child
  ; with the port, then what the server read and what the client printed
  (def %t13r-one
    (fn (_ client)
      (def l (Socket tcp-listen-on "127.0.0.1" 0))
      (def port (Socket local-port l))
      (def pid (Sys fork))
      (when (= pid 0)
        (do (Socket close l)
            (Proc run! (list "/bin/sh" "-c" (Str8 append "rm -f " %t13r-dir "/out")))
            (client port)
            (Sys exit 0)))
      (def fd (Socket accept l))
      (Socket close l)
      (def read
        (guard (e (list (Err label e) (e msg)))
          (let ((s (Tls13 accept fd fd (list (pair 'pem (%t13r-pem "rsa.pem")) (list 'request-certificate)))))
            (do (def got (Tls13 recv-run s 100))
                (Tls13 send s "pong\n")
                (Tls13 close s)
                (Str8 slice 0 (rest got) (first got))))))
      (Socket close fd)
      (Sys wait pid)
      (list read (guard (e "") (%t13r-pem "out")))))
  (def %t13r-s-client
    (fn (_ opts)
      (fn (_ port)
        (Proc run! (list "/bin/sh" "-c"
          (Str8 append "cd " %t13r-dir " && printf 'ping\\n' | openssl s_client -quiet -connect 127.0.0.1:" (%number->str port)
            " " opts " > out 2> err"))))))
  (def %t13r-x-client
    (fn (_ port)
      (let ((s (guard (e ()) (Tls13 connect "127.0.0.1" port (list (pair 'host "localhost") (list 'insecure))))))
        (unless (null? s)
          (do (Tls13 send s "ping\n")
              (def r (Tls13 recv-run s 100))
              (File write-all (Str8 append %t13r-dir "/out") (Str8 slice 0 (rest r) (first r))))))))
  (def %t13r-result
    (list %t13r-openssl
          (%t13r-one %t13r-x-client)
          (%t13r-one (%t13r-s-client "-tls1_3"))
          (%t13r-one (%t13r-s-client "-tls1_3 -cert rsa.crt -key rsa.key"))))
  (Proc run! (list "/bin/sh" "-c" (Str8 append "rm -rf " %t13r-dir)))
  (write %t13r-result))
```
---
    ((#t #t #t) ("ping\n" "pong\n") ("ping\n" "pong\n") (('io "Tls13: the client sent a certificate, which this server does not check") ""))
