; codec/css-syntax.x -- CSS text as tokens, and tokens as rules and
; declarations, as CSS Syntax Level 3 reads them.
;
; (css-tokens TEXT) answers TEXT's tokens in order, each a list (KIND START
; END DATA...), START and END the bytes of TEXT it was read from:
;
;   ident NAME, function NAME, at NAME   a name, a name and its (, an @name
;   hash NAME ID?                        #NAME, ID? whether NAME is an ident
;   string TEXT, url TEXT                a quoted string, an unquoted url()
;   bad-string, bad-url                  one that ran into a line end or a
;                                        character a url cannot hold
;   number TEXT, percentage TEXT,        a number as written, the number
;   dimension TEXT UNIT                  before a % or a unit
;   delim TEXT                           any other character
;   ws, cdo, cdc, colon, semicolon,      white space, <!--, -->, : ; , and
;   comma, lbracket, rbracket, lparen,   the brackets
;   rparen, lbrace, rbrace
;
; Comments are dropped; escapes are decoded into names and strings.
;
; (css-rules TOKENS) answers the rules at the top of a sheet, each
; (qualified PRELUDE BLOCK) or (at NAME PRELUDE BLOCK), PRELUDE and BLOCK
; lists of tokens, BLOCK nil for an at-rule ended by a semicolon.  A block
; holds every token to its matching }, nested blocks and functions with it.
; (css-declarations BLOCK) answers the declarations in a block, each (NAME
; IMPORTANT? VALUE), VALUE its tokens without white space at either end or
; its !important: a name lowered, but a custom property's, --NAME, as
; written.  Anything else in the block, a nested rule or at-rule among
; them, is skipped.

(module x/codec/css-syntax)
(import x/codec/utf8 utf8-encode)
(import x/core/doors char->int heap-collect int& int* int+ int- int< int= str-byte-len str-byte-ref str-byte-sub)

; --- bytes -----------------------------------------------------------------
(def %cy-at (fn (_ s n i) (match ((int< i n) (char->int (str-byte-ref s i))) (#t -1))))
(def %cy-sub (fn (_ s i j) (str-byte-sub s i (int- j i))))
(def %cy-rev (fn (self l acc) (match ((eq? l ()) acc) (#t (self (rest l) (pair (first l) acc))))))
(def %cy-nth (fn (self k l) (match ((int= k 0) (first l)) (#t (self (int+ k -1) (rest l))))))
(def %cy-nl? (fn (_ c) (match ((int= c 10) #t) ((int= c 13) #t) ((int= c 12) #t) (#t #f))))
(def %cy-ws? (fn (_ c) (match ((int= c 32) #t) ((int= c 9) #t) (#t (%cy-nl? c)))))
(def %cy-digit? (fn (_ c) (match ((int< c 48) #f) ((int< 57 c) #f) (#t #t))))
(def %cy-hex
  (fn (_ c)
    (match ((%cy-digit? c) (int- c 48))
           ((match ((int< c 65) #f) ((int< 70 c) #f) (#t #t)) (int- c 55))
           ((match ((int< c 97) #f) ((int< 102 c) #f) (#t #t)) (int- c 87))
           (#t -1))))
(def %cy-name-start?
  (fn (_ c)
    (match ((int< 127 c) #t) ((int= c 95) #t)
           ((match ((int< c 65) #f) ((int< 90 c) #f) (#t #t)) #t)
           ((match ((int< c 97) #f) ((int< 122 c) #f) (#t #t)) #t)
           (#t #f))))
(def %cy-name? (fn (_ c) (match ((%cy-name-start? c) #t) ((%cy-digit? c) #t) ((int= c 45) #t) (#t #f))))
; S in ASCII lower case; S itself when it has no upper-case letter.
(def %cy-lower
  (fn (_ s)
    (def n (str-byte-len s))
    ((fn (go i)
       (match ((int= i n) s)
              ((match ((int< (char->int (str-byte-ref s i)) 65) #f) ((int< 90 (char->int (str-byte-ref s i))) #f) (#t #t))
                (bytes->str ((fn (walk k out)
                               (match ((int= k n) (%cy-rev out ()))
                                      (#t ((fn (_ c) (walk (int+ k 1) (pair (match ((int< c 65) c) ((int< 90 c) c) (#t (int+ c 32))) out)))
                                           (char->int (str-byte-ref s k))))))
                             0 ())))
              (#t (go (int+ i 1)))))
     0)))

; --- the tokenizer ---------------------------------------------------------
; Whether a \ at I starts an escape; whether I starts an identifier; a
; number.
(def %cy-escape? (fn (_ s n i) (match ((int= (%cy-at s n i) 92) (match ((%cy-nl? (%cy-at s n (int+ i 1))) #f) ((int= (%cy-at s n (int+ i 1)) -1) #f) (#t #t))) (#t #f))))
(def %cy-ident-start?
  (fn (_ s n i)
    (def c (%cy-at s n i))
    (match ((int= c 45)
             ((fn (_ d) (match ((%cy-name-start? d) #t) ((int= d 45) #t) (#t (%cy-escape? s n (int+ i 1)))))
              (%cy-at s n (int+ i 1))))
           ((%cy-name-start? c) #t)
           (#t (%cy-escape? s n i)))))
(def %cy-number-start?
  (fn (_ s n i)
    (def c (%cy-at s n i))
    (match ((%cy-digit? c) #t)
           ((int= c 46) (%cy-digit? (%cy-at s n (int+ i 1))))
           ((match ((int= c 43) #t) ((int= c 45) #t) (#t #f))
             ((fn (_ d) (match ((%cy-digit? d) #t) ((int= d 46) (%cy-digit? (%cy-at s n (int+ i 2)))) (#t #f)))
              (%cy-at s n (int+ i 1))))
           (#t #f))))
; The escape whose \ is before I: (TEXT . END).  Up to six hex digits and
; one white space after them name a code point, U+FFFD for 0, a surrogate
; or one past U+10FFFF; any other character is itself.
(def %cy-escape
  (fn (_ s n i)
    (match
      ((int< -1 (%cy-hex (%cy-at s n i)))
        ((fn (go k cp)
           (match ((match ((int< (int- k i) 6) (int< -1 (%cy-hex (%cy-at s n k)))) (#t #f))
                    (go (int+ k 1) (int+ (int* cp 16) (%cy-hex (%cy-at s n k)))))
                  (#t (pair (bytes->str (utf8-encode (match ((int= cp 0) 65533)
                                                            ((match ((int< cp 55296) #f) ((int< 57343 cp) #f) (#t #t)) 65533)
                                                            ((int< 1114111 cp) 65533)
                                                            (#t cp))))
                            (match ((%cy-ws? (%cy-at s n k)) (int+ k 1)) (#t k))))))
         i 0))
      ((int= (%cy-at s n i) -1) (pair (bytes->str (utf8-encode 65533)) i))
      (#t ((fn (_ c)
             ((fn (_ len) (pair (%cy-sub s i (int+ i len)) (int+ i len)))
              (match ((int< c 128) 1) ((int< c 224) 2) ((int< c 240) 3) (#t 4))))
           (%cy-at s n i))))))
; The name from I: (TEXT . END), runs of name characters and escapes.
(def %cy-name
  (fn (_ s n i)
    ((fn (go k from parts)
       (match ((%cy-name? (%cy-at s n k)) (go (int+ k 1) from parts))
              ((%cy-escape? s n k)
                ((fn (_ e) (go (rest e) (rest e) (pair (first e) (pair (%cy-sub s from k) parts))))
                 (%cy-escape s n (int+ k 1))))
              ((eq? parts ()) (pair (%cy-sub s from k) k))
              (#t (pair (%str-concat (%cy-rev (pair (%cy-sub s from k) parts) ())) k))))
     i i ())))
; The number from I: its end.
(def %cy-number-end
  (fn (_ s n i)
    (def digits (fn (self k) (match ((%cy-digit? (%cy-at s n k)) (self (int+ k 1))) (#t k))))
    (def a (match ((match ((int= (%cy-at s n i) 43) #t) ((int= (%cy-at s n i) 45) #t) (#t #f)) (int+ i 1)) (#t i)))
    (def b (digits a))
    (def c (match ((match ((int= (%cy-at s n b) 46) (%cy-digit? (%cy-at s n (int+ b 1)))) (#t #f)) (digits (int+ b 1))) (#t b)))
    (match ((match ((int= (%cy-at s n c) 101) #t) ((int= (%cy-at s n c) 69) #t) (#t #f))
             ((fn (_ d)
                (match ((%cy-digit? (%cy-at s n d)) (digits d))
                       ((match ((int= (%cy-at s n d) 43) #t) ((int= (%cy-at s n d) 45) #t) (#t #f))
                         (match ((%cy-digit? (%cy-at s n (int+ d 1))) (digits (int+ d 1))) (#t c)))
                       (#t c)))
              (int+ c 1)))
           (#t c))))
; A string from I, past its opening quote Q: (TOKEN . END).
(def %cy-string
  (fn (_ s n i q)
    ((fn (go k from parts)
       (def c (%cy-at s n k))
       (def done (fn (_ end) (pair (list (lit string) (int+ i -1) end
                                         (%str-concat (%cy-rev (pair (%cy-sub s from k) parts) ())))
                                   end)))
       (match ((int= c q) (done (int+ k 1)))
              ((int= c -1) (done k))
              ((%cy-nl? c) (pair (list (lit bad-string) (int+ i -1) k) k))
              ((int= c 92)
                (match ((int= (%cy-at s n (int+ k 1)) -1) (go (int+ k 1) (int+ k 1) (pair (%cy-sub s from k) parts)))
                       ((%cy-nl? (%cy-at s n (int+ k 1))) (go (int+ k 2) (int+ k 2) (pair (%cy-sub s from k) parts)))
                       (#t ((fn (_ e) (go (rest e) (rest e) (pair (first e) (pair (%cy-sub s from k) parts))))
                            (%cy-escape s n (int+ k 1))))))
              (#t (go (int+ k 1) from parts))))
     i i ())))
; What is left of a bad url from I: its end, past the ) or at the end.
(def %cy-bad-url-end
  (fn (self s n i)
    (def c (%cy-at s n i))
    (match ((int= c -1) i) ((int= c 41) (int+ i 1))
           ((%cy-escape? s n i) (self s n (rest (%cy-escape s n (int+ i 1)))))
           (#t (self s n (int+ i 1))))))
; An unquoted url( from I, the url's first byte, START where url( began:
; (TOKEN . END).
(def %cy-url
  (fn (_ s n i start)
    (def skip (fn (self k) (match ((%cy-ws? (%cy-at s n k)) (self (int+ k 1))) (#t k))))
    ((fn (go k from parts)
       (def c (%cy-at s n k))
       (def text (fn (_) (%str-concat (%cy-rev (pair (%cy-sub s from k) parts) ()))))
       (match ((int= c 41) (pair (list (lit url) start (int+ k 1) (text)) (int+ k 1)))
              ((int= c -1) (pair (list (lit url) start k (text)) k))
              ((%cy-ws? c)
                ((fn (_ w) (match ((int= (%cy-at s n w) 41) (pair (list (lit url) start (int+ w 1) (text)) (int+ w 1)))
                                  ((int= (%cy-at s n w) -1) (pair (list (lit url) start w (text)) w))
                                  (#t ((fn (_ e) (pair (list (lit bad-url) start e) e)) (%cy-bad-url-end s n w)))))
                 (skip k)))
              ((match ((int= c 34) #t) ((int= c 39) #t) ((int= c 40) #t) ((int< c 32) #t) ((int= c 127) #t) (#t #f))
                ((fn (_ e) (pair (list (lit bad-url) start e) e)) (%cy-bad-url-end s n k)))
              ((int= c 92)
                (match ((%cy-escape? s n k)
                         ((fn (_ e) (go (rest e) (rest e) (pair (first e) (pair (%cy-sub s from k) parts))))
                          (%cy-escape s n (int+ k 1))))
                       (#t ((fn (_ e) (pair (list (lit bad-url) start e) e)) (%cy-bad-url-end s n k)))))
              (#t (go (int+ k 1) from parts))))
     (skip i) (skip i) ())))
; An identifier, function or url from I: (TOKEN . END).
(def %cy-ident-like
  (fn (_ s n i)
    ((fn (_ nm)
       (def name (first nm))
       (def e (rest nm))
       (match ((int= (%cy-at s n e) 40)
                (match ((str=? (%cy-lower name) "url")
                         ((fn (_ w)
                            (match ((match ((int= (%cy-at s n w) 34) #t) ((int= (%cy-at s n w) 39) #t) (#t #f))
                                     (pair (list (lit function) i (int+ e 1) name) (int+ e 1)))
                                   (#t (%cy-url s n (int+ e 1) i))))
                          ((fn (self k) (match ((%cy-ws? (%cy-at s n k)) (self (int+ k 1))) (#t k))) (int+ e 1))))
                       (#t (pair (list (lit function) i (int+ e 1) name) (int+ e 1)))))
              (#t (pair (list (lit ident) i e name) e))))
     (%cy-name s n i))))
; A number, percentage or dimension from I: (TOKEN . END).
(def %cy-numeric
  (fn (_ s n i)
    ((fn (_ e)
       (def text (%cy-sub s i e))
       (match ((%cy-ident-start? s n e)
                ((fn (_ u) (pair (list (lit dimension) i (rest u) text (first u)) (rest u))) (%cy-name s n e)))
              ((int= (%cy-at s n e) 37) (pair (list (lit percentage) i (int+ e 1) text) (int+ e 1)))
              (#t (pair (list (lit number) i e text) e))))
     (%cy-number-end s n i))))
(def %cy-single
  (list (pair 40 (lit lparen)) (pair 41 (lit rparen)) (pair 91 (lit lbracket)) (pair 93 (lit rbracket))
        (pair 123 (lit lbrace)) (pair 125 (lit rbrace)) (pair 44 (lit comma)) (pair 58 (lit colon)) (pair 59 (lit semicolon))))
(def %cy-assq (fn (self k al) (match ((eq? al ()) ()) ((int= k (first (first al))) (first al)) (#t (self k (rest al))))))
; The token at I: (TOKEN . END), TOKEN nil for a comment.
(def %cy-token
  (fn (_ s n i)
    (def c (%cy-at s n i))
    (def delim (fn (_ len) (pair (list (lit delim) i (int+ i len) (%cy-sub s i (int+ i len))) (int+ i len))))
    (match
      ((match ((int= c 47) (int= (%cy-at s n (int+ i 1)) 42)) (#t #f))
        (pair () ((fn (self k) (match ((int= (%cy-at s n k) -1) k)
                                      ((match ((int= (%cy-at s n k) 42) (int= (%cy-at s n (int+ k 1)) 47)) (#t #f)) (int+ k 2))
                                      (#t (self (int+ k 1)))))
                  (int+ i 2))))
      ((%cy-ws? c) ((fn (self k) (match ((%cy-ws? (%cy-at s n k)) (self (int+ k 1))) (#t (pair (list (lit ws) i k) k)))) i))
      ((match ((int= c 34) #t) ((int= c 39) #t) (#t #f)) (%cy-string s n (int+ i 1) c))
      ((int= c 35)
        (match ((match ((%cy-name? (%cy-at s n (int+ i 1))) #t) (#t (%cy-escape? s n (int+ i 1))))
                 ((fn (_ nm) (pair (list (lit hash) i (rest nm) (first nm) (%cy-ident-start? s n (int+ i 1))) (rest nm)))
                  (%cy-name s n (int+ i 1))))
               (#t (delim 1))))
      ((not (null? (%cy-assq c %cy-single))) (pair (list (rest (%cy-assq c %cy-single)) i (int+ i 1)) (int+ i 1)))
      ((%cy-digit? c) (%cy-numeric s n i))
      ((match ((int= c 43) #t) ((int= c 46) #t) (#t #f))
        (match ((%cy-number-start? s n i) (%cy-numeric s n i)) (#t (delim 1))))
      ((int= c 45)
        (match ((%cy-number-start? s n i) (%cy-numeric s n i))
               ((match ((int= (%cy-at s n (int+ i 1)) 45) (int= (%cy-at s n (int+ i 2)) 62)) (#t #f))
                 (pair (list (lit cdc) i (int+ i 3)) (int+ i 3)))
               ((%cy-ident-start? s n i) (%cy-ident-like s n i))
               (#t (delim 1))))
      ((int= c 60)
        (match ((match ((int= (%cy-at s n (int+ i 1)) 33) (match ((int= (%cy-at s n (int+ i 2)) 45) (int= (%cy-at s n (int+ i 3)) 45)) (#t #f))) (#t #f))
                 (pair (list (lit cdo) i (int+ i 4)) (int+ i 4)))
               (#t (delim 1))))
      ((int= c 64)
        (match ((%cy-ident-start? s n (int+ i 1))
                 ((fn (_ nm) (pair (list (lit at) i (rest nm) (first nm)) (rest nm))) (%cy-name s n (int+ i 1))))
               (#t (delim 1))))
      ((int= c 92) (match ((%cy-escape? s n i) (%cy-ident-like s n i)) (#t (delim 1))))
      ((%cy-name-start? c) (%cy-ident-like s n i))
      (#t (delim (match ((int< c 128) 1) ((int< c 224) 2) ((int< c 240) 3) (#t 4)))))))
; S's tokens; the heap is collected every 1024.
(def css-tokens
  (fn (_ s)
    (def n (str-byte-len s))
    ((fn (go i out count)
       (match ((int< i n)
                ((fn (_ t)
                   (match ((int= (int& count 1023) 1023) (heap-collect)) (#t ()))
                   (go (rest t) (match ((null? (first t)) out) (#t (pair (first t) out))) (int+ count 1)))
                 (%cy-token s n i)))
              (#t (%cy-rev out ()))))
     0 () 0)))

; --- rules -----------------------------------------------------------------
(def %cy-kind (fn (_ t) (first t)))
(def %cy-opens? (fn (_ t) (match ((eq? (first t) (lit lbrace)) #t) ((eq? (first t) (lit lbracket)) #t) ((eq? (first t) (lit lparen)) #t) ((eq? (first t) (lit function)) #t) (#t #f))))
(def %cy-closes? (fn (_ t) (match ((eq? (first t) (lit rbrace)) #t) ((eq? (first t) (lit rbracket)) #t) ((eq? (first t) (lit rparen)) #t) (#t #f))))
; The tokens of L before the first at depth 0 that STOP? holds for:
; (BEFORE . FROM), FROM nil or starting with that token.  A closer at depth
; 0 that STOP? does not hold for is kept, as a stray one.
(def %cy-until
  (fn (_ l stop?)
    ((fn (go l depth acc)
       (match ((eq? l ()) (pair (%cy-rev acc ()) ()))
              ((match ((int= depth 0) (stop? (first l))) (#t #f)) (pair (%cy-rev acc ()) l))
              ((%cy-opens? (first l)) (go (rest l) (int+ depth 1) (pair (first l) acc)))
              ((%cy-closes? (first l)) (go (rest l) (match ((int= depth 0) 0) (#t (int- depth 1))) (pair (first l) acc)))
              (#t (go (rest l) depth (pair (first l) acc)))))
     l 0 ())))
(def %cy-is (fn (_ kind) (fn (_ t) (eq? (first t) kind))))
; A block's tokens from L, just past its {: (BLOCK . REST).
(def %cy-block
  (fn (_ l) ((fn (_ r) (pair (first r) (match ((eq? (rest r) ()) ()) (#t (rest (rest r)))))) (%cy-until l (%cy-is (lit rbrace))))))
(def css-rules
  (fn (_ toks)
    ((fn (go l out)
       (match
         ((eq? l ()) (%cy-rev out ()))
         ((match ((eq? (%cy-kind (first l)) (lit ws)) #t) ((eq? (%cy-kind (first l)) (lit cdo)) #t) ((eq? (%cy-kind (first l)) (lit cdc)) #t) (#t #f))
           (go (rest l) out))
         ((eq? (%cy-kind (first l)) (lit at))
           ((fn (_ r)
              (match ((eq? (rest r) ()) (go () (pair (list (lit at) (%cy-lower (%cy-nth 3 (first l))) (first r) ()) out)))
                     ((eq? (%cy-kind (first (rest r))) (lit semicolon))
                       (go (rest (rest r)) (pair (list (lit at) (%cy-lower (%cy-nth 3 (first l))) (first r) ()) out)))
                     (#t ((fn (_ b) (go (rest b) (pair (list (lit at) (%cy-lower (%cy-nth 3 (first l))) (first r) (first b)) out)))
                          (%cy-block (rest (rest r)))))))
            (%cy-until (rest l) (fn (_ t) (match ((eq? (first t) (lit semicolon)) #t) ((eq? (first t) (lit lbrace)) #t) (#t #f))))))
         (#t ((fn (_ r)
                (match ((eq? (rest r) ()) (%cy-rev out ()))
                       (#t ((fn (_ b) (go (rest b) (pair (list (lit qualified) (first r) (first b)) out)))
                            (%cy-block (rest (rest r)))))))
              (%cy-until l (%cy-is (lit lbrace)))))))
     toks ())))

; --- declarations ----------------------------------------------------------
; L without white space at its start; at its end.
(def css-trim-start (fn (self l) (match ((eq? l ()) ()) ((eq? (%cy-kind (first l)) (lit ws)) (self (rest l))) (#t l))))
(def css-trim (fn (_ l) (%cy-rev (css-trim-start (%cy-rev (css-trim-start l) ())) ())))
; The pieces of L parted by semicolons at depth 0.
(def %cy-pieces
  (fn (self l)
    (match ((eq? l ()) ())
           (#t ((fn (_ r) (pair (first r) (match ((eq? (rest r) ()) ()) (#t (self (rest (rest r)))))))
                (%cy-until l (%cy-is (lit semicolon))))))))
; VALUE, reversed and trimmed, without a trailing !important: (IMPORTANT? . VALUE).
(def %cy-important
  (fn (_ rev)
    (match ((match ((eq? rev ()) #f)
                   ((eq? (%cy-kind (first rev)) (lit ident)) (str=? (%cy-lower (%cy-nth 3 (first rev))) "important"))
                   (#t #f))
             ((fn (_ before)
                (match ((match ((eq? before ()) #f) ((eq? (%cy-kind (first before)) (lit delim)) (str=? (%cy-nth 3 (first before)) "!")) (#t #f))
                         (pair #t (%cy-rev (css-trim-start (rest before)) ())))
                       (#t (pair #f (%cy-rev rev ())))))
              (css-trim-start (rest rev))))
           (#t (pair #f (%cy-rev rev ()))))))
(def css-declarations
  (fn (_ block)
    ((fn (go ps out)
       (match ((eq? ps ()) (%cy-rev out ()))
              (#t ((fn (_ p)
                     (match ((match ((eq? p ()) #f) (#t (eq? (%cy-kind (first p)) (lit ident))))
                              ((fn (_ after)
                                 (match ((match ((eq? after ()) #f) (#t (eq? (%cy-kind (first after)) (lit colon))))
                                          ((fn (_ iv)
                                             (def raw (%cy-nth 3 (first p)))
                                             (def name (match ((match ((int< 1 (str-byte-len raw)) (match ((int= (char->int (str-byte-ref raw 0)) 45) (int= (char->int (str-byte-ref raw 1)) 45)) (#t #f))) (#t #f)) raw)
                                                              (#t (%cy-lower raw))))
                                             (go (rest ps) (pair (list name (first iv) (rest iv)) out)))
                                           (%cy-important (css-trim-start (%cy-rev (css-trim-start (rest after)) ())))))
                                        (#t (go (rest ps) out))))
                               (css-trim-start (rest p))))
                            (#t (go (rest ps) out))))
                   (css-trim-start (first ps))))))
     (%cy-pieces block) ())))
; The text of S that the tokens L were read from, "" for none.
(def css-text
  (fn (_ s l)
    (match ((eq? l ()) "")
           (#t (%cy-sub s (%cy-nth 1 (first l)) (%cy-nth 2 (first (%cy-rev l ()))))))))

(doc (provide x/codec/css-syntax css-tokens css-rules css-declarations css-trim css-trim-start css-text)
  (example "(do (import x/codec/css-syntax css-tokens) (List map first (css-tokens \"a{b:1px}\")))" "('ident 'lbrace 'ident 'colon 'dimension 'rbrace)")
  "CSS text as tokens, rules and declarations, as CSS Syntax Level 3 reads them: css-tokens, css-rules, css-declarations, css-trim, css-trim-start and css-text.")
