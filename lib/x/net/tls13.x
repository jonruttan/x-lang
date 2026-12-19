; net/tls13.x -- Tls13: TLS 1.3 written in x (RFC 8446), the client and the server.
;
; The handshake and the record layer, over a socket connect dials or a pair
; of descriptors over is handed (a pipe to a program): a ClientHello offering
; TLS 1.3 alone, TLS_CHACHA20_POLY1305_SHA256 and an X25519 key share; the
; ServerHello's share; the key schedule (x/net/tls-keys); the server's
; encrypted flight -- EncryptedExtensions, Certificate, CertificateVerify,
; Finished -- with its Finished checked; then the client's Finished and
; application data both ways.  A server that asks for a client certificate
; (CertificateRequest) is declined, as 4.4.2 allows: the client answers
; with a Certificate message holding no certificate, and no
; CertificateVerify, before its Finished.  The interface is x/net/tls's:
; connect, send, recv-run, recv-bytes, close, so Http can take either.
;
; The server is authenticated before connect returns: its CertificateVerify
; signature (RFC 8446 4.4.3) by the leaf certificate's key over the
; transcript, and its chain to one of Mozilla's roots for the host asked
; for (x/net/x509, x/net/roots).  The check runs after the client's
; Finished and before any application data is sent: the first check on a
; curve builds its compiled engines, a few seconds a process, and a
; server waits that long for a request where it may not for a handshake.
; Signatures are ECDSA over P-256 and P-384 and RSA (PSS on the
; CertificateVerify, PKCS#1 v1.5 on certificates).  ('insecure) skips the
; check, for a self-signed development endpoint; (roots . ROOTS) names the
; roots the chain may end at, in place of Mozilla's, for a certificate
; authority of one's own.
;
; accept is the server's side over descriptors already open: the client's
; hello taken when it offers TLS 1.3, ChaCha20-Poly1305 and an X25519
; share (no HelloRetryRequest is sent), then ServerHello, the encrypted
; flight -- EncryptedExtensions, Certificate, CertificateVerify signed with
; an RSA key (PSS) or an Ed25519 key, Finished -- and the client's Finished
; checked.  The client is not asked for a certificate unless
; ('request-certificate) is given: then a CertificateRequest is sent, and
; the client's Certificate must hold none, since none would be checked.
;
; Bytes are regions (BUF START LEN), as x/codec/bytes has them.  The
; session is a vector of slots, written as the handshake and the records
; move it on.
(module x/net/tls13)

(import x/type/vector)
(import x/sys/socket)
(import x/sys/file)
(import x/codec/bytes)
(import x/codec/hmac)
(import x/codec/x25519)
(import x/codec/chacha20-poly1305)
(import x/codec/sha256)
(import x/codec/sha512)
(import x/codec/chacha20)
(import x/codec/poly1305)
(import x/net/tls-keys)
(import x/net/x509)
(import x/net/roots)
(import x/codec/ecdsa)
(import x/codec/rsa)
(import x/codec/ed25519)
; The engines connect builds, imported here rather than left to their
; codecs' first use: a state image that holds this module then holds
; them, and a process that pours them loads no source at all.
(import x/codec/x25519-jit)
(import x/codec/sha-jit)
(import x/codec/sha512-jit)
(import x/codec/chacha20-jit)
(import x/codec/poly1305-jit)
(import x/codec/base64)
(import x/codec/base64-jit)
(import x/codec/mont-jit mont-jit-ready!)
(import x/sys/posix)

(import x/core/doors int& int+ int- int<< int= int>> int| obj-ref obj-set! ptr-ref ptr-set!)

(def %hash (lit sha256))
(def %key-len 32)
(def %max-plaintext 16384)

; Content types (5.1) and handshake types (4).
(def %ct-ccs 20)
(def %ct-alert 21)
(def %ct-handshake 22)
(def %ct-data 23)
(def %hs-client-hello 1)
(def %hs-server-hello 2)
(def %hs-new-session-ticket 4)
(def %hs-encrypted-extensions 8)
(def %hs-certificate 11)
(def %hs-certificate-request 13)
(def %hs-certificate-verify 15)
(def %hs-finished 20)
(def %hs-key-update 24)

; A ServerHello whose random is this is a HelloRetryRequest (4.1.3).
(def %hrr-random "cf21ad74e59a6111be1d8c021e65b891c2a211167abb8c5e079e09e2c8a8339c")

; --- the session's slots --------------------------------------------------

(def %fd 1)                     ; read from
(def %in-buf 2)
(def %in-pos 3)
(def %in-end 4)
(def %read-key 5)
(def %read-iv 6)
(def %read-seq 7)
(def %write-key 8)
(def %write-iv 9)
(def %write-seq 10)
(def %hs-pending 11)
(def %app-pending 12)
(def %read-secret 13)
(def %write-secret 14)
(def %closed 15)
(def %certs 16)
(def %verify 17)
(def %host 18)
(def %out 19)                   ; written to: %fd itself when connect dialled
(def %dialled 20)               ; #t when the session owns its socket
(def %serving 21)               ; #t on accept's side of the handshake
(def %slots 21)

(def %get (fn (_ s i) (obj-ref s i)))
(def %set! (fn (_ s i v) (obj-set! s i v)))

(def %fail (fn (_ what payload) (Err raise (lit io) (Str8 append "Tls13: " what) payload)))

; --- reading the wire -----------------------------------------------------

; More bytes read after what is unread -- read(), a socket's or a pipe's;
; #f at the peer's close.
(def %recv-more!
  (fn (_ s)
    (def buf ((prim-ref (lit str) (lit make)) 65536))
    (def n (File read (%get s %fd) buf 65536))
    (when (< n 0) (error (Err from-errno (Err errno-of n) 'read (%get s %fd))))
    (if (= n 0) #f
      (do (def left (list (%get s %in-buf) (%get s %in-pos) (int- (%get s %in-end) (%get s %in-pos))))
          (def joined (Bytes join left (list buf 0 n)))
          (%set! s %in-buf (first joined))
          (%set! s %in-pos 0)
          (%set! s %in-end (Bytes length joined))
          #t))))

; At least n unread bytes, or #f when the peer closed first.
(def %have!
  (fn (self s n)
    (if (>= (int- (%get s %in-end) (%get s %in-pos)) n) #t
      (if (%recv-more! s) (self s n) #f))))

; The next record as (TYPE HEADER BODY), header and body regions of the
; input; nil when the peer closed between records.
(def %read-record
  (fn (_ s)
    (if (not (%have! s 5)) ()
      (do (def pos (%get s %in-pos))
          (def rd (Bytes reader (list (%get s %in-buf) pos 5)))
          (def type (Bytes get-u8 rd))
          (Bytes get-u16 rd)
          (def len (Bytes get-u16 rd))
          (when (> len (int+ %max-plaintext 256)) (%fail "a record longer than the protocol allows" len))
          (unless (%have! s (int+ 5 len)) (%fail "the connection closed inside a record" len))
          ; the buffer may have moved
          (def at (%get s %in-pos))
          (def buf (%get s %in-buf))
          (%set! s %in-pos (int+ at (int+ 5 len)))
          (list type (Bytes copy (list buf at 5)) (Bytes copy (list buf (int+ at 5) len)))))))

; The per-record nonce (5.3): the IV with the sequence number, big-endian,
; XORed into its last eight bytes.
(def %nonce
  (fn (_ iv seq)
    (def n (Bytes copy iv))
    (def p ((prim-ref (lit str) (lit ->ptr)) (first n)))
    ; the sequence number's eight bytes, big-endian, into bytes 4..11,
    ; through the int doors: a ^ b is (a | b) - (a & b)
    ((fn (self i)
       (unless (int= i 12)
         (do (def a (ptr-ref p i 1))
             (def b (int& (int>> seq (int<< (int- 11 i) 3)) 255))
             (ptr-set! p i (int- (int| a b) (int& a b)) 1)
             (self (int+ i 1)))))
     4)
    n))

; A protected record opened: (TYPE CONTENT), the inner type and content
; once the zero padding is stripped (5.4).  A plaintext record is itself.
(def %open
  (fn (_ s rec)
    (def type (first rec))
    (if (or (null? (%get s %read-key)) (not (= type %ct-data)))
      (list type (first (rest (rest rec))))
      (do (def seq (%get s %read-seq))
          (def inner (guard (e (%fail "a record did not authenticate" seq))
                       (ChaCha20Poly1305 open (%get s %read-key) (%nonce (%get s %read-iv) seq)
                                          (first (rest rec)) (first (rest (rest rec))))))
          (%set! s %read-seq (int+ seq 1))
          (def end ((fn (self i) (if (< i 0) -1 (if (= (Bytes ref inner i) 0) (self (int- i 1)) i)))
                    (int- (Bytes length inner) 1)))
          (when (< end 0) (%fail "a record with no content type" ()))
          (list (Bytes ref inner end) (Bytes sub inner 0 end))))))

; --- writing the wire -----------------------------------------------------

; The bytes of region R written out: a dialled socket's send (a peer that
; has closed raises rather than signalling), otherwise write() until all
; of them are taken
(def %send-region
  (fn (_ s r)
    (def flat (Bytes copy r))
    (if (%get s %dialled)
      (Socket send-run (%get s %out) (first flat) (Bytes length flat))
      ((fn (self at)
         (if (>= at (Bytes length flat)) at
           (do (def part (Bytes copy (Bytes sub flat at (int- (Bytes length flat) at))))
               (def n (File write (%get s %out) (first part) (Bytes length part)))
               (when (< n 0) (error (Err from-errno (Err errno-of n) 'write (%get s %out))))
               (self (int+ at n)))))
       0))))

(def %plain-record
  (fn (_ type legacy body)
    (def w (Bytes writer))
    (Bytes put-u8 w type)
    (Bytes put-u16 w legacy)
    (Bytes put-u16 w (Bytes length body))
    (Bytes put w body)
    (Bytes written w)))

; content sealed as one record of the given inner type (5.2).
(def %send-sealed
  (fn (_ s type content)
    (def inner (Bytes join content (Bytes of-list (list type))))
    (def hw (Bytes writer))
    (Bytes put-u8 hw %ct-data)
    (Bytes put-u16 hw 771)
    (Bytes put-u16 hw (int+ (Bytes length inner) 16))
    (def aad (Bytes written hw))
    (def seq (%get s %write-seq))
    (def sealed (ChaCha20Poly1305 seal (%get s %write-key) (%nonce (%get s %write-iv) seq) aad inner))
    (%set! s %write-seq (int+ seq 1))
    (%send-region s (Bytes join aad sealed))))

; --- handshake messages ---------------------------------------------------

; The next handshake message as (TYPE BODY WHOLE): whole is the message
; with its four-byte header, what the transcript takes.
(def %next-handshake
  (fn (self s)
    (def pending (%get s %hs-pending))
    (if (>= (Bytes length pending) 4)
      (do (def rd (Bytes reader pending))
          (def type (Bytes get-u8 rd))
          (def len (Bytes get-u24 rd))
          (if (>= (Bytes length pending) (int+ 4 len))
            (do (%set! s %hs-pending (Bytes copy (Bytes sub pending (int+ 4 len) (int- (Bytes length pending) (int+ 4 len)))))
                (list type (Bytes copy (Bytes sub pending 4 len)) (Bytes copy (Bytes sub pending 0 (int+ 4 len)))))
            (do (%pull-handshake! s) (self s))))
      (do (%pull-handshake! s) (self s)))))

; Another record's worth of handshake bytes onto what is pending.
(def %pull-handshake!
  (fn (self s)
    (def rec (%read-record s))
    (when (null? rec) (%fail "the connection closed during the handshake" ()))
    (def opened (%open s rec))
    (def type (first opened))
    (match
      ((= type %ct-ccs) (self s))
      ((= type %ct-alert) (%alert! s (first (rest opened))))
      ((= type %ct-handshake)
        (%set! s %hs-pending (Bytes join (%get s %hs-pending) (first (rest opened)))))
      (#t (%fail "an unexpected record during the handshake" type)))))

(def %alert!
  (fn (_ s body)
    (def desc (if (>= (Bytes length body) 2) (Bytes ref body 1) -1))
    (if (= desc 0)
      (do (%set! s %closed #t) ())
      (%fail (Str8 append (if (%get s %serving) "the client" "the server") " sent alert " (Str8 str desc)) desc))))

(def %handshake-message
  (fn (_ type body)
    (def w (Bytes writer))
    (Bytes put-u8 w type)
    (Bytes put-u24 w (Bytes length body))
    (Bytes put w body)
    (Bytes written w)))

; An extension: its type, then its data with a u16 length.
(def %put-extension
  (fn (_ w type data)
    (Bytes put-u16 w type)
    (Bytes put-u16 w (Bytes length data))
    (Bytes put w data)))

(def %extension-data
  (fn (_ fill)
    (def w (Bytes writer))
    (fill w)
    (Bytes written w)))

(def %client-hello
  (fn (_ host public)
    (def w (Bytes writer))
    (Bytes put-u16 w 771)
    (Bytes put w (Bytes random 32))
    ; a legacy session id, which middleboxes expect (D.4)
    (Bytes put-u8 w 32)
    (Bytes put w (Bytes random 32))
    (Bytes put-u16 w 2)
    (Bytes put-u16 w 4867)
    (Bytes put-u8 w 1)
    (Bytes put-u8 w 0)
    (def ext (Bytes writer))
    (unless (null? host)
      (%put-extension ext 0
        (%extension-data (fn (_ e)
          (Bytes put-u16 e (int+ (Str8 length host) 3))
          (Bytes put-u8 e 0)
          (Bytes put-u16 e (Str8 length host))
          (Bytes put e host)))))
    ; supported_groups: x25519
    (%put-extension ext 10 (%extension-data (fn (_ e) (Bytes put-u16 e 2) (Bytes put-u16 e 29))))
    ; signature_algorithms: ECDSA P-256 and P-384, RSA-PSS, RSA PKCS#1
    (%put-extension ext 13
      (%extension-data (fn (_ e)
        (def algs (list 1027 1283 2052 2053 2054 1025 1281 1537))
        (Bytes put-u16 e (* 2 (List length algs)))
        ((fn (self l) (unless (null? l) (do (Bytes put-u16 e (first l)) (self (rest l))))) algs))))
    ; supported_versions: TLS 1.3
    (%put-extension ext 43 (%extension-data (fn (_ e) (Bytes put-u8 e 2) (Bytes put-u16 e 772))))
    ; key_share: one X25519 share
    (%put-extension ext 51
      (%extension-data (fn (_ e)
        (Bytes put-u16 e 36)
        (Bytes put-u16 e 29)
        (Bytes put-u16 e 32)
        (Bytes put e public))))
    (Bytes put-u16 w (Bytes size ext))
    (Bytes put w (Bytes written ext))
    (%handshake-message %hs-client-hello (Bytes written w))))

; The ServerHello's X25519 share, once it is checked to be TLS 1.3 with
; the suite and group offered.
(def %server-share
  (fn (_ body)
    (def rd (Bytes reader body))
    (Bytes get-u16 rd)
    (when (Bytes same? (Bytes get rd 32) (Bytes of-hex %hrr-random))
      (%fail "the server asked to retry the hello (HelloRetryRequest), which this client does not do" ()))
    (Bytes get rd (Bytes get-u8 rd))
    (def suite (Bytes get-u16 rd))
    (unless (= suite 4867) (%fail "the server chose a cipher suite not offered" suite))
    (Bytes get-u8 rd)
    (def ext (Bytes reader (Bytes get rd (Bytes get-u16 rd))))
    ((fn (self version share)
       (if (= (Bytes left ext) 0)
         (do (unless (= version 772) (%fail "the server did not choose TLS 1.3" version))
             (when (null? share) (%fail "the server sent no key share" ()))
             share)
         (do (def type (Bytes get-u16 ext))
             (def data (Bytes reader (Bytes get ext (Bytes get-u16 ext))))
             (match
               ((= type 43) (self (Bytes get-u16 data) share))
               ((= type 51)
                 (do (def group (Bytes get-u16 data))
                     (unless (= group 29) (%fail "the server chose a group not offered" group))
                     (def key (Bytes get data (Bytes get-u16 data)))
                     (unless (= (Bytes length key) 32) (%fail "an X25519 share of the wrong length" (Bytes length key)))
                     (self version (Bytes copy key))))
               (#t (self version share))))))
     0 ())))

; A CertificateRequest's certificate_request_context (4.3.2), which the
; client's Certificate echoes.
(def %request-context
  (fn (_ body)
    (def rd (Bytes reader body))
    (Bytes copy (Bytes get rd (Bytes get-u8 rd)))))

; The Certificate message's certificates, leaf first (4.4.2).
(def %certificates
  (fn (_ body)
    (def rd (Bytes reader body))
    (Bytes get rd (Bytes get-u8 rd))
    (def list-rd (Bytes reader (Bytes get rd (Bytes get-u24 rd))))
    ((fn (self acc)
       (if (= (Bytes left list-rd) 0) (List reverse acc)
         (do (def cert (Bytes copy (Bytes get list-rd (Bytes get-u24 list-rd))))
             (Bytes get list-rd (Bytes get-u16 list-rd))
             (self (pair cert acc)))))
     ())))

(def %set-keys!
  (fn (_ s key-slot iv-slot seq-slot secret)
    (def kv (TlsKeys traffic-keys %hash secret %key-len))
    (%set! s key-slot (Bytes copy (first kv)))
    (%set! s iv-slot (Bytes copy (first (rest kv))))
    (%set! s seq-slot 0)))

(def %transcript-hash (fn (_ tw) (TlsKeys transcript-hash %hash (Bytes written tw))))

; The handshake, from the TCP connection to application keys both ways.
(def %handshake!
  (fn (_ s priv public)
    (def hello (%client-hello (%get s %host) public))
    (%send-region s (%plain-record %ct-handshake 769 hello))
    (def tw (Bytes writer))
    (Bytes put tw hello)
    (def sh (%next-handshake s))
    (unless (= (first sh) %hs-server-hello) (%fail "the server did not answer with a ServerHello" (first sh)))
    (def share (%server-share (first (rest sh))))
    (Bytes put tw (first (rest (rest sh))))
    (def shared (list (X25519 scalarmult (first priv) (first share)) 0 32))
    (when (Bytes same? shared (Bytes of-list (List repeat 32 0)))
      (%fail "the X25519 shared secret is zero" ()))
    (def hs (TlsKeys handshake-secret %hash shared))
    (def hello-hash (%transcript-hash tw))
    (def c-hs (TlsKeys derive-secret %hash hs "c hs traffic" hello-hash))
    (def s-hs (TlsKeys derive-secret %hash hs "s hs traffic" hello-hash))
    (%set-keys! s %read-key %read-iv %read-seq s-hs)
    ; the server's encrypted flight, through its Finished; REQUEST is the
    ; context of a CertificateRequest once one is seen, and the answer
    (def request
     ((fn (self request)
       (def m (%next-handshake s))
       (def type (first m))
       (match
         ((= type %hs-finished)
           (do (def want (TlsKeys finished %hash s-hs (%transcript-hash tw)))
               (unless (Bytes same? want (first (rest m)))
                 (%fail "the server's Finished does not match the handshake" ()))
               (Bytes put tw (first (rest (rest m))))
               request))
         ((= type %hs-encrypted-extensions) (do (Bytes put tw (first (rest (rest m)))) (self request)))
         ((= type %hs-certificate)
           (do (%set! s %certs (%certificates (first (rest m))))
               (Bytes put tw (first (rest (rest m))))
               (self request)))
         ((= type %hs-certificate-verify)
           (do (def rd (Bytes reader (first (rest m))))
               (def alg (Bytes get-u16 rd))
               (def sig (Bytes copy (Bytes get rd (Bytes get-u16 rd))))
               ; what the signature covers: the transcript before it (4.4.3)
               (%set! s %verify (list alg sig (Bytes copy (%transcript-hash tw))))
               (Bytes put tw (first (rest (rest m))))
               (self request)))
         ((= type %hs-certificate-request)
           (do (def context (%request-context (first (rest m))))
               (Bytes put tw (first (rest (rest m))))
               (self context)))
         (#t (%fail "an unexpected handshake message" type))))
      ()))
    (def to-server-finished (%transcript-hash tw))
    (def master (TlsKeys master-secret %hash hs))
    (def c-ap (TlsKeys derive-secret %hash master "c ap traffic" to-server-finished))
    (def s-ap (TlsKeys derive-secret %hash master "s ap traffic" to-server-finished))
    ; a ChangeCipherSpec for middleboxes (D.4), then the client's Finished
    (%send-region s (%plain-record %ct-ccs 771 (Bytes of-list (list 1))))
    (%set-keys! s %write-key %write-iv %write-seq c-hs)
    ; a request for a certificate is declined (4.4.2): a Certificate with
    ; the request's context and no certificate, which the client's Finished
    ; then covers.  The application secrets above do not take it in.
    (unless (null? request)
      (do (def none (%certificate-message request ()))
          (%send-sealed s %ct-handshake none)
          (Bytes put tw none)))
    (%send-sealed s %ct-handshake
      (%handshake-message %hs-finished (TlsKeys finished %hash c-hs (%transcript-hash tw))))
    (%set! s %read-secret s-ap)
    (%set! s %write-secret c-ap)
    (%set-keys! s %read-key %read-iv %read-seq s-ap)
    (%set-keys! s %write-key %write-iv %write-seq c-ap)))

; A post-handshake message (4.6): session tickets are not kept; a
; KeyUpdate moves the read keys on, and answers in kind when asked.
(def %post-handshake!
  (fn (self s)
    (unless (< (Bytes length (%get s %hs-pending)) 4)
      (do (def rd (Bytes reader (%get s %hs-pending)))
          (def type (Bytes get-u8 rd))
          (def len (Bytes get-u24 rd))
          (when (>= (Bytes left rd) len)
            (do (def body (Bytes get rd len))
                (%set! s %hs-pending (Bytes copy (Bytes rest rd)))
                (when (= type %hs-key-update)
                  (do (def next (TlsKeys next-traffic-secret %hash (%get s %read-secret)))
                      (%set! s %read-secret next)
                      (%set-keys! s %read-key %read-iv %read-seq next)
                      (when (= (Bytes ref body 0) 1)
                        (do (%send-sealed s %ct-handshake (%handshake-message %hs-key-update (Bytes of-list (list 0))))
                            (def wnext (TlsKeys next-traffic-secret %hash (%get s %write-secret)))
                            (%set! s %write-secret wnext)
                            (%set-keys! s %write-key %write-iv %write-seq wnext)))))
                (self s)))))))

; The next application data as a region; nil at the peer's close.
(def %next-data
  (fn (self s)
    (if (%get s %closed) ()
      (do (def rec (%read-record s))
          (if (null? rec) (do (%set! s %closed #t) ())
            (do (def opened (%open s rec))
                (def type (first opened))
                (match
                  ((= type %ct-data) (first (rest opened)))
                  ((= type %ct-handshake)
                    (do (%set! s %hs-pending (Bytes join (%get s %hs-pending) (first (rest opened))))
                        (%post-handshake! s)
                        (self s)))
                  ((= type %ct-alert) (%alert! s (first (rest opened))))
                  (#t (self s)))))))))

; --- authenticating the server -------------------------------------------

; CertificateVerify's schemes this client checks (4.2.3): the key's kind
; and the hash -- an ECDSA signature over P-256 or P-384, or RSA-PSS
; under an rsaEncryption key.
(def %schemes
  (list (list 1027 (lit p256) (lit sha256))
        (list 1283 (lit p384) (lit sha384))
        (list 2052 (lit rsa) (lit sha256))
        (list 2053 (lit rsa) (lit sha384))
        (list 2054 (lit rsa) (lit sha512))))

; What CertificateVerify signs (4.4.3): sixty-four spaces, the context
; string, a zero byte, and the transcript hash before it.
(def %verify-content
  (fn (_ th)
    (Bytes join (Bytes of-list (List repeat 64 32)) "TLS 1.3, server CertificateVerify"
                (Bytes of-list (list 0)) th)))

; The server's certificate and its CertificateVerify, checked: raises a
; label 'io naming what failed.  ROOTS is what the chain may end at, as
; X509 verify-chain takes it.
(def %authenticate!
  (fn (_ s roots)
    (def host (%get s %host))
    (when (null? host) (%fail "no host name to check the certificate against" ()))
    (def certs (%get s %certs))
    (when (null? certs) (%fail "the server sent no certificate" ()))
    (def v (%get s %verify))
    (when (null? v) (%fail "the server sent no CertificateVerify" ()))
    (def scheme ((fn (self l) (if (null? l) () (if (= (first (first l)) (first v)) (first l) (self (rest l))))) %schemes))
    (when (null? scheme)
      (%fail (Str8 append "the server signs with a scheme this client does not check (" (Str8 str (first v)) ")") (first v)))
    (def leaf (guard (e (%fail (Str8 append "the server's certificate does not parse: " (e msg)) ())) (X509 parse (first certs))))
    (def key (X509 public-key leaf))
    (unless (eq? (first key) (first (rest scheme)))
      (%fail "the CertificateVerify scheme does not match the certificate's key" (first v)))
    (def hash (first (rest (rest scheme))))
    (def digest (list (Hmac digest hash (%verify-content (first (rest (rest v))))) 0 (Hmac size hash)))
    (unless (if (eq? (first key) (lit rsa))
              (Rsa verify-pss (first (first (rest key))) (first (rest (first (rest key)))) hash digest (first (rest v)))
              (Ecdsa verify-der (first key) (first (rest key)) digest (first (rest v))))
      (%fail "the server's CertificateVerify signature does not hold" ()))
    (guard (e (%fail (e msg) ()))
      ; the leaf as parsed above, not read a second time
      (X509 verify-chain (pair leaf (rest certs)) host (Sys now) roots))))

; --- the server's side ----------------------------------------------------

; A handshake_failure alert (6), in the clear, and the handshake ended: what
; a server answers a hello it cannot take.
(def %refuse!
  (fn (_ s what)
    (guard (e ()) (%send-region s (%plain-record %ct-alert 771 (Bytes of-list (list 2 40)))))
    (%fail what ())))

(def %u16s
  (fn (_ rd)
    ((fn (self acc) (if (< (Bytes left rd) 2) (List reverse acc) (self (pair (Bytes get-u16 rd) acc)))) ())))

; key_share's client_shares: the X25519 share's 32 bytes, or nil.
(def %x25519-share
  (fn (self rd)
    (if (< (Bytes left rd) 4) ()
      (do (def group (Bytes get-u16 rd))
          (def key (Bytes get rd (Bytes get-u16 rd)))
          (if (and (= group 29) (= (Bytes length key) 32)) (Bytes copy key) (self rd))))))

; A ClientHello's offer, as (SESSION-ID SHARE SCHEMES): the legacy session
; id to echo, the X25519 share, and the signature schemes the client takes.
; A hello this server cannot answer without a HelloRetryRequest -- not TLS
; 1.3, no ChaCha20-Poly1305, no X25519 share -- is refused.
(def %client-offer
  (fn (_ s body)
    (def rd (Bytes reader body))
    (Bytes get-u16 rd)
    (Bytes get rd 32)
    (def sid (Bytes copy (Bytes get rd (Bytes get-u8 rd))))
    (def suites (%u16s (Bytes reader (Bytes get rd (Bytes get-u16 rd)))))
    (Bytes get rd (Bytes get-u8 rd))
    (def ext (Bytes reader (if (< (Bytes left rd) 2) (Bytes of-list ()) (Bytes get rd (Bytes get-u16 rd)))))
    ((fn (self v13 share schemes)
       (if (< (Bytes left ext) 4)
         (match ((not v13) (%refuse! s "the client does not offer TLS 1.3"))
                ((not (List any? (fn (_ c) (= c 4867)) suites)) (%refuse! s "the client does not offer TLS_CHACHA20_POLY1305_SHA256"))
                ((null? share) (%refuse! s "the client sent no X25519 key share, and this server does not ask again (HelloRetryRequest)"))
                (#t (list sid share schemes)))
         (do (def type (Bytes get-u16 ext))
             (def data (Bytes reader (Bytes get ext (Bytes get-u16 ext))))
             (match
               ((= type 43) (self (List any? (fn (_ v) (= v 772)) (%u16s (Bytes reader (Bytes get data (Bytes get-u8 data))))) share schemes))
               ((= type 51) (self v13 (%x25519-share (Bytes reader (Bytes get data (Bytes get-u16 data)))) schemes))
               ((= type 13) (self v13 share (%u16s (Bytes reader (Bytes get data (Bytes get-u16 data))))))
               (#t (self v13 share schemes))))))
     #f () ())))

(def %server-hello
  (fn (_ sid public)
    (def w (Bytes writer))
    (Bytes put-u16 w 771)
    (Bytes put w (Bytes random 32))
    (Bytes put-u8 w (Bytes length sid))
    (Bytes put w sid)
    (Bytes put-u16 w 4867)
    (Bytes put-u8 w 0)
    (def ext (Bytes writer))
    ; supported_versions: TLS 1.3; key_share: the server's X25519 share
    (%put-extension ext 43 (%extension-data (fn (_ e) (Bytes put-u16 e 772))))
    (%put-extension ext 51 (%extension-data (fn (_ e) (Bytes put-u16 e 29) (Bytes put-u16 e 32) (Bytes put e public))))
    (Bytes put-u16 w (Bytes size ext))
    (Bytes put w (Bytes written ext))
    (%handshake-message %hs-server-hello (Bytes written w))))

; The Certificate message (4.4.2): the request's context -- empty in the
; server's -- then each certificate with no extensions.
(def %certificate-message
  (fn (_ context certs)
    (def l (Bytes writer))
    ((fn (self c)
       (unless (null? c)
         (do (Bytes put-u24 l (Bytes length (first c)))
             (Bytes put l (first c))
             (Bytes put-u16 l 0)
             (self (rest c)))))
     certs)
    (def w (Bytes writer))
    (Bytes put-u8 w (Bytes length context))
    (Bytes put w context)
    (Bytes put-u24 w (Bytes size l))
    (Bytes put w (Bytes written l))
    (%handshake-message %hs-certificate (Bytes written w))))

; CertificateRequest (4.3.2): no context, and the signature_algorithms
; extension the message must carry -- ECDSA P-256, RSA-PSS and Ed25519.
(def %certificate-request
  (fn (_)
    (def ext (Bytes writer))
    (%put-extension ext 13
      (%extension-data (fn (_ e) (Bytes put-u16 e 6) (Bytes put-u16 e 1027) (Bytes put-u16 e 2052) (Bytes put-u16 e 2055))))
    (def w (Bytes writer))
    (Bytes put-u8 w 0)
    (Bytes put-u16 w (Bytes size ext))
    (Bytes put w (Bytes written ext))
    (%handshake-message %hs-certificate-request (Bytes written w))))

; The scheme a key signs CertificateVerify with: rsa_pss_rsae_sha256 or ed25519.
(def %key-scheme (fn (_ key) (if (eq? (first key) (lit rsa)) 2052 2055)))

; CertificateVerify (4.4.3): the key's signature over the context string
; and the transcript hash so far.
(def %certificate-verify
  (fn (_ key th)
    (def content (%verify-content th))
    (def sig (if (eq? (first key) (lit rsa))
               (Rsa sign-pss (List ref 1 key) (List ref 3 key) (lit sha256) (list (Hmac digest (lit sha256) content) 0 32))
               (list (Ed25519 sign (first (List ref 1 key)) (first content) (first (rest content)) (Bytes length content)) 0 64)))
    (def w (Bytes writer))
    (Bytes put-u16 w (%key-scheme key))
    (Bytes put-u16 w (Bytes length sig))
    (Bytes put w sig)
    (%handshake-message %hs-certificate-verify (Bytes written w))))

; The server's handshake, from the client's hello to application keys both
; ways: ServerHello in the clear, then EncryptedExtensions, Certificate,
; CertificateVerify and Finished under the handshake keys, and the
; client's Finished checked.  With ASK?, a CertificateRequest follows
; EncryptedExtensions and the client's Certificate is read before its
; Finished: it must hold no certificate, this server checking none.
(def %accept!
  (fn (_ s priv public key certs ask?)
    (def ch (%next-handshake s))
    (unless (= (first ch) %hs-client-hello) (%refuse! s "the client did not open with a ClientHello"))
    (def offer (%client-offer s (first (rest ch))))
    (unless (List any? (fn (_ a) (= a (%key-scheme key))) (List ref 2 offer))
      (%refuse! s (Str8 append "the client does not take the scheme this server's key signs with (" (Str8 str (%key-scheme key)) ")")))
    (def tw (Bytes writer))
    (Bytes put tw (first (rest (rest ch))))
    (def sh (%server-hello (first offer) public))
    (%send-region s (%plain-record %ct-handshake 771 sh))
    (Bytes put tw sh)
    (def shared (list (X25519 scalarmult (first priv) (first (List ref 1 offer))) 0 32))
    (when (Bytes same? shared (Bytes of-list (List repeat 32 0)))
      (%fail "the X25519 shared secret is zero" ()))
    (def hs (TlsKeys handshake-secret %hash shared))
    (def hello-hash (%transcript-hash tw))
    (def c-hs (TlsKeys derive-secret %hash hs "c hs traffic" hello-hash))
    (def s-hs (TlsKeys derive-secret %hash hs "s hs traffic" hello-hash))
    ; a ChangeCipherSpec for middleboxes (D.4), then the encrypted flight
    (%send-region s (%plain-record %ct-ccs 771 (Bytes of-list (list 1))))
    (%set-keys! s %write-key %write-iv %write-seq s-hs)
    (%set-keys! s %read-key %read-iv %read-seq c-hs)
    (def flight (fn (_ m) (%send-sealed s %ct-handshake m) (Bytes put tw m)))
    (flight (%handshake-message %hs-encrypted-extensions (Bytes of-list (list 0 0))))
    (when ask? (flight (%certificate-request)))
    (flight (%certificate-message (Bytes of-list ()) certs))
    (flight (%certificate-verify key (%transcript-hash tw)))
    (flight (%handshake-message %hs-finished (TlsKeys finished %hash s-hs (%transcript-hash tw))))
    (def to-server-finished (%transcript-hash tw))
    (def master (TlsKeys master-secret %hash hs))
    (def c-ap (TlsKeys derive-secret %hash master "c ap traffic" to-server-finished))
    (def s-ap (TlsKeys derive-secret %hash master "s ap traffic" to-server-finished))
    (when ask?
      (do (def cc (%next-handshake s))
          (unless (= (first cc) %hs-certificate)
            (%fail "the client did not answer the request for a certificate" (first cc)))
          (unless (null? (%certificates (first (rest cc))))
            (%fail "the client sent a certificate, which this server does not check" ()))
          (Bytes put tw (first (rest (rest cc))))))
    (def fin (%next-handshake s))
    (unless (= (first fin) %hs-finished) (%fail "the client did not answer with its Finished" (first fin)))
    (unless (Bytes same? (TlsKeys finished %hash c-hs (%transcript-hash tw)) (first (rest fin)))
      (%fail "the client's Finished does not match the handshake" ()))
    (%set! s %read-secret c-ap)
    (%set! s %write-secret s-ap)
    (%set-keys! s %read-key %read-iv %read-seq c-ap)
    (%set-keys! s %write-key %write-iv %write-seq s-ap)))

; The engines and the key pair, (PRIV . PUBLIC), made before any server
; waits on them: pure x, an X25519 multiplication is about five seconds and
; a server gives up on a handshake that takes ten.  The compiled engines are
; built and proven once a process, poured from the cache after the first,
; and the key pair is made with them; after that the handshake's work is
; milliseconds.  An engine that cannot be built leaves its codec pure x,
; correct and slow.
(def %prepare
  (fn (_)
    (Tls13 ready!)
    (def priv (Bytes random 32))
    (pair priv (list (X25519 base (first priv)) 0 32))))

; A session reading IN and writing OUT -- DIALLED? when it owns them -- through
; the handshake and, unless OPTS ask ('insecure), the server's authentication
; -- against the roots OPTS give, or Mozilla's when they give none.  A roots
; option that is present and empty trusts nothing.
(def %session
  (fn (_ in out dialled?)
    (def s (Vector make %slots ()))
    (%set! s %fd in)
    (%set! s %out out)
    (%set! s %dialled dialled?)
    (%set! s %in-buf (first (Bytes of-list ())))
    (%set! s %in-pos 0)
    (%set! s %in-end 0)
    (%set! s %hs-pending (Bytes of-list ()))
    (%set! s %app-pending (Bytes of-list ()))
    (%set! s %closed #f)
    (%set! s %serving #f)
    s))

(def %start
  (fn (_ in out dialled? o keys)
    (def s (%session in out dialled?))
    (%set! s %host (let ((e (Assoc entry (lit host) o))) (if (null? e) () (rest e))))
    (%handshake! s (first keys) (rest keys))
    (when (null? (Assoc entry (lit insecure) o))
      (%authenticate! s (let ((e (Assoc entry (lit roots) o)))
                          (if (null? e) (fn (_ name) (Roots find name)) (rest e)))))
    s))

; Application data recv-run would hand out without reading the descriptor:
; bytes a smaller recv-run left over, or a whole record read ahead into the
; input buffer.  A record is its five-byte header and the length the header
; gives.
(def %pending?
  (fn (_ s)
    (def avail (int- (%get s %in-end) (%get s %in-pos)))
    (match
      ((> (Bytes length (%get s %app-pending)) 0) #t)
      ((< avail 5) #f)
      (#t (let ((rd (Bytes reader (list (%get s %in-buf) (%get s %in-pos) 5))))
            (do (Bytes get-u8 rd)
                (Bytes get-u16 rd)
                (>= avail (int+ 5 (Bytes get-u16 rd)))))))))

(def-class Tls13 ()
  (static
    (method ready! (self)
      (doc "Build every compiled engine a connect uses, now: X25519, SHA-256, ChaCha20, Poly1305, SHA-512 (it serves the SHA-384 that signs most intermediates), the base64 decoder (a trusted root is found as a PEM block) and the Montgomery runner (the signatures' arithmetic). Poured from the cache when they are there, built and proven when not; connect calls it before dialling, so nothing compiles while a server waits, and an image build calls it to fill the cache it ships with. Answers #t when every engine is compiled."
        (returns BOOL "#t when every engine is compiled")
        (sample "(Tls13 ready!)" "#t, every engine compiled or poured from the cache"))
      ((fn (self l) (if (null? l) #t (if (first l) (self (rest l)) #f)))
       (list (X25519 jit!) (Sha256 jit!) (ChaCha20 jit!) (Poly1305 jit!) (Sha512 jit!) (Base64 jit!) (mont-jit-ready!))))
    (method connect (self (param quad STRING "Dotted-quad IPv4 address (resolve names via (Socket resolve))")
                          (param port INTEGER "Port, usually 443")
                          . (param opts ALIST "Options: (host . NAME), the server's name, sent (SNI) and checked against its certificate; (roots . ROOTS), the roots the server's chain may end at in place of Mozilla's, as (X509 verify-chain) takes them: a list of parsed certificates, or a function from a name's DER bytes to the roots with that subject; ('insecure) to skip the check"))
      (doc "Open a TLS 1.3 session: TCP connect, the handshake (X25519, ChaCha20-Poly1305) with the server's Finished checked, then the server authenticated -- its CertificateVerify signature and its chain to one of Mozilla's roots for NAME, or to one of ROOTS when (roots . ROOTS) is given: a certificate authority of one's own. The name and the dates are checked either way. ('insecure) skips the authentication, for a self-signed development endpoint. A server that asks for a client certificate is declined: it is sent a Certificate message holding none (RFC 8446 4.4.2), and decides for itself whether to go on. A failure raises a label 'io naming it; the connection is closed."
        (returns OBJECT "The session")
        (sample "(Tls13 connect \"140.82.114.3\" 443 (list (pair 'host \"github.com\")))" "a verified session")
        (sample "(Tls13 connect \"10.0.0.5\" 5432 (list (pair 'host \"db.internal\") (pair 'roots (List map (fn (_ der) (X509 parse der)) (X509 from-pem (File read-all \"ca.pem\"))))))" "a session with a server whose chain ends at a root in ca.pem"))
      ; everything slow happens before the server is dialled
      (def keys (%prepare))
      (def fd (Socket tcp-connect quad port))
      (guard (e (do (Socket close fd) (Err raise (Err label e) (e msg) ())))
        (%start fd fd #t (if (null? opts) () (first opts)) keys)))
    (method over (self (param in INTEGER "Descriptor the server's bytes are read from: a socket, or a pipe from a program")
                       (param out INTEGER "Descriptor the client's bytes are written to: the same socket, or a pipe to the program")
                       . (param opts ALIST "As for (Tls13 connect): (host . NAME), (roots . ROOTS) and ('insecure)"))
      (doc "Open a TLS 1.3 session over a pair of descriptors already open -- read() from IN, write() to OUT -- as connect does over the socket it dials: the handshake, then the server authenticated unless ('insecure), against Mozilla's roots or those (roots . ROOTS) gives. The descriptors stay the caller's: close sends close_notify and leaves them open. A failure raises a label 'io naming it."
        (returns OBJECT "The session")
        (sample "(Tls13 over 0 1 (list 'insecure))" "a session over stdin and stdout"))
      (%start in out #f (if (null? opts) () (first opts)) (%prepare)))
    (method accept (self (param in INTEGER "Descriptor the client's bytes are read from: an accepted socket, or standard input under inetd or tcpsvd")
                         (param out INTEGER "Descriptor the server's bytes are written to: the same socket, or standard output")
                         . (param opts ALIST "(pem . TEXT): PEM text holding the private key -- RSA or Ed25519 -- and the certificates, leaf first; ('request-certificate) to ask the client for a certificate"))
      (doc "The server's side of a TLS 1.3 session over a pair of descriptors already open: the client's hello read, X25519 and ChaCha20-Poly1305 agreed, the certificates sent and the handshake signed with the key -- RSA-PSS with SHA-256, or Ed25519 -- and the client's Finished checked. A hello that would need a HelloRetryRequest (no X25519 share, no ChaCha20-Poly1305) is answered with a handshake_failure alert. The client is not asked for a certificate unless ('request-certificate) is given: then a CertificateRequest is sent and the client's answer read, which must hold no certificate -- none would be checked, so a client that sends one is refused. Signing is variable time, as all of x's arithmetic is. send, recv-run, pending? and close then work as on a client's session; close leaves the descriptors open. A failure raises a label 'io naming it."
        (returns OBJECT "The session")
        (sample "(Tls13 accept 0 1 (list (pair 'pem (File read-all \"server.pem\"))))" "a session over an accepted socket"))
      (def o (if (null? opts) () (first opts)))
      (def pem (Assoc entry (lit pem) o))
      (when (null? pem) (%fail "accept needs (pem . TEXT): the private key and its certificates" ()))
      (def key (guard (e (%fail (e msg) ())) (X509 private-key (rest pem))))
      (def certs (X509 from-pem (rest pem)))
      (when (null? certs) (%fail "the PEM text holds no certificate" ()))
      ; everything slow happens before the client's hello is read
      (when (eq? (first key) (lit ed25519)) (Ed25519 jit!))
      (def keys (%prepare))
      (def s (%session in out #f))
      (%set! s %serving #t)
      (%accept! s (first keys) (rest keys) key certs (not (null? (Assoc entry (lit request-certificate) o))))
      s)
    (method send (self (param session OBJECT "A (Tls13 connect) session")
                       (param data ANY "The bytes: a region (BUF START LEN), or a STRING up to its first NUL"))
      (doc "Send the bytes as application data, in records of at most 16384 bytes each."
        (returns INTEGER "Bytes sent")
        (sample "(Tls13 send s \"GET / HTTP/1.0\\r\\n\\r\\n\")" "18"))
      (def r (Bytes of data))
      ((fn (self at)
         (unless (>= at (Bytes length r))
           (do (def n (if (> (int- (Bytes length r) at) %max-plaintext) %max-plaintext (int- (Bytes length r) at)))
               (%send-sealed session %ct-data (Bytes sub r at n))
               (self (int+ at n)))))
       0)
      (Bytes length r))
    (method recv-run (self (param session OBJECT "A (Tls13 connect) session")
                           (param maxlen INTEGER "Maximum bytes to receive"))
      (doc "Receive up to maxlen bytes of application data as a RUN: (STRING . COUNT), NUL bytes included. nil at the server's close; raises a label 'io on a record that does not authenticate or an alert."
        (returns ANY "(STRING . COUNT), or nil at close")
        (sample "(Tls13 recv-run s 65536)" "(\"HTTP/1.0 200 OK...\" . COUNT), as much as one record carried"))
      (def pending (%get session %app-pending))
      (def r (if (> (Bytes length pending) 0) pending (%next-data session)))
      (if (null? r) ()
        (do (def n (if (> (Bytes length r) maxlen) maxlen (Bytes length r)))
            (%set! session %app-pending (Bytes sub r n (int- (Bytes length r) n)))
            (def out (Bytes copy (Bytes sub r 0 n)))
            (if (= n 0) (Tls13 recv-run session maxlen) (pair (first out) n)))))
    (method recv-bytes (self (param session OBJECT "A (Tls13 connect) session")
                             (param maxlen INTEGER "Maximum bytes to receive"))
      (doc "Receive up to maxlen bytes as a byte list; nil at the server's close."
        (returns ANY "Byte list, or nil at close")
        (sample "(Tls13 recv-bytes s 4)" "(72 84 84 80), the start of \"HTTP\""))
      (def run (Tls13 recv-run session maxlen))
      (if (null? run) ()
        ((fn (self i acc) (if (< i 0) acc (self (int- i 1) (pair (Bytes ref (list (first run) 0 (rest run)) i) acc))))
         (int- (rest run) 1) ())))
    (method pending? (self (param session OBJECT "A (Tls13 connect) or (Tls13 over) session"))
      (doc "Does the session hold application data it has already read -- bytes a smaller recv-run left, or a whole record read ahead? poll() on the descriptor cannot see these, so a loop that polls asks this first and receives while it holds. A whole record that carries no data (a session ticket) is taken by the next recv-run, which then reads on."
        (returns BOOL "#t when there is something to receive without reading the descriptor")
        (sample "(do (Tls13 recv-run s 10) (Tls13 pending? s))" "#t while the record that answered holds more than ten bytes"))
      (%pending? session))
    (method close (self (param session OBJECT "A (Tls13 connect) session"))
      (doc "Send close_notify, unless the server closed first, and close the socket connect dialled; a session over a caller's descriptors leaves them open."
        (returns ANY "nil")
        (sample "(Tls13 close s)" "nil, the session closed"))
      (unless (%get session %closed)
        (guard (e ()) (%send-sealed session %ct-alert (Bytes of-list (list 1 0)))))
      (%set! session %closed #t)
      (when (%get session %dialled) (Socket close (%get session %fd)))
      ())
    (method certificates (self (param session OBJECT "A (Tls13 connect) session"))
      (doc "The server's certificates as it sent them, leaf first, each a region of DER bytes -- what a chain check reads."
        (returns LIST "Regions")
        (sample "(List length (Tls13 certificates s))" "how many the server sent, often 2: the leaf and one intermediate"))
      (%get session %certs))
    (method signature (self (param session OBJECT "A (Tls13 connect) session"))
      (doc "The server's CertificateVerify: (ALGORITHM SIGNATURE TRANSCRIPT-HASH), what it signed over being the context string and that hash (RFC 8446 4.4.3)."
        (returns LIST "(INTEGER region region)")
        (sample "(first (Tls13 signature s))" "1027, ecdsa_secp256r1_sha256"))
      (%get session %verify))))

(doc (provide x/net/tls13 Tls13)
  (note "TLS 1.3 written in x: X25519, ChaCha20-Poly1305, SHA-256. The client authenticates the server before connect returns: its CertificateVerify signature and its chain to one of Mozilla's roots, or to the roots (roots . ROOTS) gives, for the host asked for. ('insecure) skips the check, for a self-signed development endpoint.")
  (sample "(Tls13 connect \"127.0.0.1\" 8443 (list 'insecure))" "a session with a self-signed development server")
  "TLS 1.3 in x (RFC 8446): a client -- connect, or over descriptors already open -- with send, recv-run, recv-bytes and close as x/net/tls has them, and accept, the server's side.")
