; codec/css-select.x -- CSS selectors: read from tokens, matched against
; x/codec/dom's elements, as CSS Selectors Level 3 reads and matches them.
;
; (css-selectors TOKENS) reads a rule's prelude, a selector list, as a
; list with an entry a selector: a selector (SPECIFICITY . COMPLEX), or
; skip for one that selects a pseudo-element (::before, :first-line and
; the rest), or nil, an invalid list, when any selector in it is not one
; read here; a rule with an invalid list is dropped, as CSS drops one.
; SPECIFICITY is (A B C): A the ids, B the classes, attributes and
; pseudo-classes, C the element names.  COMPLEX is its compound selectors
; from the right, each (COMBINATOR . COMPOUND), COMBINATOR how the one
; before it relates -- descendant, child, next or later -- and nil for the
; leftmost.  A compound is (TAG IDS CLASSES ATTRS PSEUDOS): TAG a lowered
; name or nil for any, ATTRS each (NAME OP VALUE CASELESS?), OP has, =, ~=,
; |=, ^=, $= or *=, PSEUDOS each (NAME ARGS).
;
; Read here: element names and *, #id, .class, every attribute selector,
; the four combinators, :root, :empty, :first-child, :last-child,
; :only-child, :first-of-type, :last-of-type, :only-of-type, :nth-child,
; :nth-last-child, :nth-of-type and :nth-last-of-type with An+B, :link,
; :any-link, :checked, :disabled, :enabled and :not with compound
; selectors.  :visited, :hover, :active, :focus, :focus-within,
; :focus-visible and :target are read and never match: a page shown here
; has no pointer over it and no focus.  Element and attribute names match
; in any case, ids, classes and values as written.
;
; (css-match? COMPLEX ELEMENT) is whether the selector holds for the
; element.

(module x/codec/css-select)
(import x/codec/dom dom-kind dom-name dom-kids dom-parent dom-attr)
(import x/codec/css-syntax css-trim css-trim-start)
(import x/protocol/str/str8 str-find-byte)
(import x/core/doors char->int int+ int- int* int< int= obj-same? str-byte-len str-byte-ref str-byte-sub)

(def %cs-rev (fn (self l acc) (match ((eq? l ()) acc) (#t (self (rest l) (pair (first l) acc))))))
(def %cs-nth (fn (self k l) (match ((int= k 0) (first l)) (#t (self (int+ k -1) (rest l))))))
(def %cs-kind (fn (_ t) (first t)))
(def %cs-data (fn (_ t) (%cs-nth 3 t)))
(def %cs-delim? (fn (_ t c) (match ((eq? (first t) (lit delim)) (str=? (%cs-data t) c)) (#t #f))))
(def %cs-member? (fn (self s l) (match ((eq? l ()) #f) ((str=? s (first l)) #t) (#t (self s (rest l))))))
(def %cs-white? (fn (_ c) (match ((int= c 32) #t) ((int= c 10) #t) ((int= c 9) #t) ((int= c 13) #t) ((int= c 12) #t) (#t #f))))
(def %cs-lower
  (fn (_ s)
    (bytes->str ((fn (go i out)
                   (match ((int= i (str-byte-len s)) (%cs-rev out ()))
                          (#t ((fn (_ c) (go (int+ i 1) (pair (match ((int< c 65) c) ((int< 90 c) c) (#t (int+ c 32))) out)))
                               (char->int (str-byte-ref s i))))))
                 0 ()))))

; --- An+B ------------------------------------------------------------------
; The An+B of S, white space and case aside: (A . B), or nil.  odd, even,
; B, An and An+B with A or B signed or A left out.
(def %cs-anb
  (fn (_ s0)
    (def s (%cs-lower (bytes->str ((fn (go i out)
                                     (match ((int= i (str-byte-len s0)) (%cs-rev out ()))
                                            ((%cs-white? (char->int (str-byte-ref s0 i))) (go (int+ i 1) out))
                                            (#t (go (int+ i 1) (pair (char->int (str-byte-ref s0 i)) out)))))
                                   0 ()))))
    (def n (str-byte-len s))
    (def at (fn (_ i) (match ((int< i n) (char->int (str-byte-ref s i))) (#t -1))))
    (def digit? (fn (_ c) (match ((int< c 48) #f) ((int< 57 c) #f) (#t #t))))
    ; A signed integer from I: (VALUE DIGITS? . END).
    (def int (fn (_ i)
      (def sign (match ((int= (at i) 45) -1) (#t 1)))
      (def from (match ((match ((int= (at i) 45) #t) ((int= (at i) 43) #t) (#t #f)) (int+ i 1)) (#t i)))
      ((fn (go k v) (match ((digit? (at k)) (go (int+ k 1) (match ((int< v 100000) (int+ (int* v 10) (int- (at k) 48))) (#t v))))
                           (#t (list (int* sign v) (int< from k) k))))
       from 0)))
    (match ((str=? s "odd") (pair 2 1))
           ((str=? s "even") (pair 2 0))
           (#t ((fn (_ a)
                  (def end (%cs-nth 2 a))
                  (match ((int= (at end) 110)
                           ((fn (_ coef)
                              (match ((int= (int+ end 1) n) (pair coef 0))
                                     ((match ((int= (at (int+ end 1)) 43) #t) ((int= (at (int+ end 1)) 45) #t) (#t #f))
                                       ((fn (_ b) (match ((match ((%cs-nth 1 b) (int= (%cs-nth 2 b) n)) (#t #f)) (pair coef (first b))) (#t ())))
                                        (int (int+ end 1))))
                                     (#t ())))
                            (match ((%cs-nth 1 a) (first a)) ((int= (at 0) 45) -1) (#t 1))))
                         ((match ((%cs-nth 1 a) (int= end n)) (#t #f)) (pair 0 (first a)))
                         (#t ())))
                (int 0))))))
; Whether position P, from 1, is An+B for some n of 0 or more.
(def %cs-anb?
  (fn (_ ab p)
    (def a (first ab))
    (def d (int- p (rest ab)))
    (match ((int= a 0) (int= d 0))
           ((int< 0 a) (match ((int< d 0) #f) (#t (int= (int- d (int* a (%cs-div d a))) 0))))
           (#t (match ((int< 0 d) #f) (#t (int= (int- d (int* a (%cs-div d a))) 0)))))))
; D over A, rounded toward zero, D and A of the same sign or D zero.
(def %cs-div
  (fn (_ d a)
    (def ad (match ((int< d 0) (int- 0 d)) (#t d)))
    (def aa (match ((int< a 0) (int- 0 a)) (#t a)))
    ((fn (go q r) (match ((int< r aa) q) (#t (go (int+ q 1) (int- r aa))))) 0 ad)))

; --- reading ---------------------------------------------------------------
(def %cs-never (list "visited" "hover" "active" "focus" "focus-within" "focus-visible" "target"))
(def %cs-plain
  (list "root" "empty" "first-child" "last-child" "only-child" "first-of-type" "last-of-type" "only-of-type"
        "link" "any-link" "checked" "disabled" "enabled"))
(def %cs-nths (list "nth-child" "nth-last-child" "nth-of-type" "nth-last-of-type"))
(def %cs-elements (list "before" "after" "first-line" "first-letter"))
; The tokens of L to the ) that closes a function or bracket already open:
; (INSIDE . REST), REST past the ).
(def %cs-inside
  (fn (_ l close)
    ((fn (go l depth acc)
       (match ((eq? l ()) (pair (%cs-rev acc ()) ()))
              ((match ((int= depth 0) (eq? (%cs-kind (first l)) close)) (#t #f)) (pair (%cs-rev acc ()) (rest l)))
              ((match ((eq? (%cs-kind (first l)) (lit function)) #t) ((eq? (%cs-kind (first l)) (lit lparen)) #t) ((eq? (%cs-kind (first l)) (lit lbracket)) #t) (#t #f))
                (go (rest l) (int+ depth 1) (pair (first l) acc)))
              ((match ((eq? (%cs-kind (first l)) (lit rparen)) #t) ((eq? (%cs-kind (first l)) (lit rbracket)) #t) (#t #f))
                (go (rest l) (int- depth 1) (pair (first l) acc)))
              (#t (go (rest l) depth (pair (first l) acc)))))
     l 0 ())))
; The tokens of L parted at commas at depth 0.
(def %cs-commas
  (fn (_ l)
    ((fn (go l depth cur out)
       (match ((eq? l ()) (%cs-rev (pair (%cs-rev cur ()) out) ()))
              ((match ((int= depth 0) (eq? (%cs-kind (first l)) (lit comma))) (#t #f)) (go (rest l) 0 () (pair (%cs-rev cur ()) out)))
              ((match ((eq? (%cs-kind (first l)) (lit function)) #t) ((eq? (%cs-kind (first l)) (lit lparen)) #t) ((eq? (%cs-kind (first l)) (lit lbracket)) #t) (#t #f))
                (go (rest l) (int+ depth 1) (pair (first l) cur) out))
              ((match ((eq? (%cs-kind (first l)) (lit rparen)) #t) ((eq? (%cs-kind (first l)) (lit rbracket)) #t) (#t #f))
                (go (rest l) (int- depth 1) (pair (first l) cur) out))
              (#t (go (rest l) depth (pair (first l) cur) out))))
     l 0 () ())))
; An attribute selector's tokens, inside its brackets: (NAME OP VALUE
; CASELESS?), or nil.
(def %cs-attr
  (fn (_ toks)
    (def l (css-trim toks))
    (match
      ((match ((eq? l ()) #t) (#t (not (eq? (%cs-kind (first l)) (lit ident))))) ())
      (#t ((fn (_ name after)
             (match
               ((eq? after ()) (list name (lit has) "" #f))
               (#t ((fn (_ op more)
                      (match
                        ((null? op) ())
                        (#t ((fn (_ v)
                               (match ((not (match ((eq? v ()) #f) ((eq? (%cs-kind (first v)) (lit ident)) #t) (#t (eq? (%cs-kind (first v)) (lit string))))) ())
                                      (#t ((fn (_ flags)
                                             (match ((eq? flags ()) (list name op (%cs-data (first v)) #f))
                                                    ((match ((eq? (rest flags) ()) (eq? (%cs-kind (first flags)) (lit ident))) (#t #f))
                                                      (match ((str=? (%cs-lower (%cs-data (first flags))) "i") (list name op (%cs-data (first v)) #t))
                                                             ((str=? (%cs-lower (%cs-data (first flags))) "s") (list name op (%cs-data (first v)) #f))
                                                             (#t ())))
                                                    (#t ())))
                                           (css-trim (rest v))))))
                             (css-trim more)))))
                    (match ((%cs-delim? (first after) "=") (lit =))
                           ((match ((eq? (rest after) ()) #f) (#t (%cs-delim? (first (rest after)) "=")))
                             (match ((%cs-delim? (first after) "~") (lit ~=)) ((%cs-delim? (first after) "|") (lit |=))
                                    ((%cs-delim? (first after) "^") (lit ^=)) ((%cs-delim? (first after) "$") (lit $=))
                                    ((%cs-delim? (first after) "*") (lit *=)) (#t ())))
                           (#t ()))
                    (match ((%cs-delim? (first after) "=") (rest after)) (#t (match ((eq? (rest after) ()) ()) (#t (rest (rest after))))))))))
           (%cs-lower (%cs-data (first l))) (css-trim (rest l)))))))
; A compound selector from L: (COMPOUND SPEC . REST), COMPOUND skip for a
; pseudo-element, nil when invalid; REST the tokens after it.
(def %cs-compound
  (fn (_ l)
    ((fn (go l tag ids classes attrs pseudos a b c)
       (def done (fn (_ rest-l) (list (list tag (%cs-rev ids ()) (%cs-rev classes ()) (%cs-rev attrs ()) (%cs-rev pseudos ())) (list a b c) rest-l)))
       (def bad (list () () ()))
       (def first? (match ((null? tag) (match ((eq? ids ()) (match ((eq? classes ()) (match ((eq? attrs ()) (eq? pseudos ())) (#t #f))) (#t #f))) (#t #f))) (#t #f)))
       (match
         ((eq? l ()) (done ()))
         ((eq? (%cs-kind (first l)) (lit ident))
           (match (first? (go (rest l) (%cs-lower (%cs-data (first l))) ids classes attrs pseudos a b (int+ c 1))) (#t bad)))
         ((%cs-delim? (first l) "*") (match (first? (go (rest l) "*" ids classes attrs pseudos a b c)) (#t bad)))
         ((eq? (%cs-kind (first l)) (lit hash))
           (match ((%cs-nth 4 (first l)) (go (rest l) tag (pair (%cs-data (first l)) ids) classes attrs pseudos (int+ a 1) b c)) (#t bad)))
         ((%cs-delim? (first l) ".")
           (match ((match ((eq? (rest l) ()) #f) (#t (eq? (%cs-kind (first (rest l))) (lit ident))))
                    (go (rest (rest l)) tag ids (pair (%cs-data (first (rest l))) classes) attrs pseudos a (int+ b 1) c))
                  (#t bad)))
         ((eq? (%cs-kind (first l)) (lit lbracket))
           ((fn (_ in) ((fn (_ at) (match ((null? at) bad) (#t (go (rest in) tag ids classes (pair at attrs) pseudos a (int+ b 1) c)))) (%cs-attr (first in))))
            (%cs-inside (rest l) (lit rbracket))))
         ((eq? (%cs-kind (first l)) (lit colon))
           (match
             ((eq? (rest l) ()) bad)
             ((eq? (%cs-kind (first (rest l))) (lit colon)) (list (lit skip) (list a b c) ()))
             ((eq? (%cs-kind (first (rest l))) (lit ident))
               ((fn (_ name)
                  (match ((%cs-member? name %cs-elements) (list (lit skip) (list a b c) ()))
                         ((%cs-member? name %cs-never) (go (rest (rest l)) tag ids classes attrs (pair (list (lit never) ()) pseudos) a (int+ b 1) c))
                         ((%cs-member? name %cs-plain) (go (rest (rest l)) tag ids classes attrs (pair (list name ()) pseudos) a (int+ b 1) c))
                         (#t bad)))
                (%cs-lower (%cs-data (first (rest l))))))
             ((eq? (%cs-kind (first (rest l))) (lit function))
               ((fn (_ name in)
                  (match
                    ((%cs-member? name %cs-nths)
                      ((fn (_ ab) (match ((null? ab) bad) (#t (go (rest in) tag ids classes attrs (pair (list name ab) pseudos) a (int+ b 1) c))))
                       (%cs-anb (%cs-anb-text (first in)))))
                    ((str=? name "not")
                      ((fn (_ args)
                         (match ((null? args) bad)
                                (#t ((fn (_ s) (go (rest in) tag ids classes attrs (pair (list (lit not) (rest args)) pseudos) (int+ a (first s)) (int+ b (%cs-nth 1 s)) (int+ c (%cs-nth 2 s))))
                                     (first args)))))
                       (%cs-not-args (first in))))
                    (#t bad)))
                (%cs-lower (%cs-data (first (rest l)))) (%cs-inside (rest (rest l)) (lit rparen))))
             (#t bad)))
         (#t (match (first? bad) (#t (done l))))))
     l () () () () () 0 0 0)))
; An+B's text: the tokens' data and digits, joined.  The tokens carry no
; text of their own, so each is spelt back from what it holds.
(def %cs-anb-text
  (fn (_ l)
    (%str-concat
      (%cs-rev ((fn (go l out)
                  (match ((eq? l ()) out)
                         (#t ((fn (_ t)
                                (go (rest l)
                                    (pair (match ((eq? (%cs-kind t) (lit dimension)) (%str-concat (list (%cs-data t) (%cs-nth 4 t))))
                                                 ((eq? (%cs-kind t) (lit ws)) " ")
                                                 ((null? (rest (rest (rest t)))) "")
                                                 (#t (%cs-data t)))
                                          out)))
                              (first l)))))
                l ())
               ()))))
; :not's argument, compound selectors parted by commas: (SPEC . COMPOUNDS),
; SPEC the greatest of theirs, or nil.
(def %cs-not-args
  (fn (_ toks)
    ((fn (go parts best out)
       (match ((eq? parts ()) (match ((eq? out ()) ()) (#t (pair best (%cs-rev out ())))))
              (#t ((fn (_ r)
                     (match ((null? (first r)) ()) ((eq? (first r) (lit skip)) ())
                            ((not (eq? (css-trim (%cs-nth 2 r)) ())) ())
                            (#t (go (rest parts) (match ((%cs-greater? (%cs-nth 1 r) best) (%cs-nth 1 r)) (#t best)) (pair (first r) out)))))
                   (%cs-compound (css-trim (first parts)))))))
     (%cs-commas toks) (list 0 0 0) ())))
; Whether specificity X is greater than Y.
(def %cs-greater?
  (fn (self x y)
    (match ((eq? x ()) #f)
           ((int< (first y) (first x)) #t)
           ((int< (first x) (first y)) #f)
           (#t (self (rest x) (rest y))))))
; A complex selector from L: (SPEC . COMPLEX), skip, or nil.
(def %cs-complex
  (fn (_ l0)
    ((fn (go l comb acc spec)
       ((fn (_ r)
          (match
            ((null? (first r)) ())
            ((eq? (first r) (lit skip)) (lit skip))
            (#t ((fn (_ spec2 acc2 after)
                   ; After a compound: white space, a combinator or the end.
                   ((fn (_ ws? more)
                      (match
                        ((eq? more ()) (pair spec2 acc2))
                        ((%cs-delim? (first more) ">") (go (css-trim-start (rest more)) (lit child) acc2 spec2))
                        ((%cs-delim? (first more) "+") (go (css-trim-start (rest more)) (lit next) acc2 spec2))
                        ((%cs-delim? (first more) "~") (go (css-trim-start (rest more)) (lit later) acc2 spec2))
                        (ws? (go more (lit descendant) acc2 spec2))
                        (#t ())))
                    (match ((eq? after ()) #f) (#t (eq? (%cs-kind (first after)) (lit ws))))
                    (css-trim-start after)))
                 (list (int+ (first spec) (first (%cs-nth 1 r))) (int+ (%cs-nth 1 spec) (%cs-nth 1 (%cs-nth 1 r))) (int+ (%cs-nth 2 spec) (%cs-nth 2 (%cs-nth 1 r))))
                 (pair (pair comb (first r)) acc)
                 (%cs-nth 2 r)))))
        (%cs-compound l)))
     (css-trim l0) () () (list 0 0 0))))
(def %cs-complex-or-empty
  (fn (_ l) (match ((eq? (css-trim l) ()) ()) (#t (%cs-complex l)))))
; The compounds are kept as they are read, each pushed on the last, so the
; rightmost is first, each with the combinator that relates the compound to
; its left to it: what matching from the right asks for.
(def css-selectors
  (fn (_ toks)
    ((fn (go parts out)
       (match ((eq? parts ()) (%cs-rev out ()))
              (#t ((fn (_ s) (match ((null? s) ()) (#t (go (rest parts) (pair s out)))))
                   (%cs-complex-or-empty (first parts))))))
     (%cs-commas toks) ())))

; --- matching --------------------------------------------------------------
(def %cs-element? (fn (_ nd) (eq? (dom-kind nd) (lit element))))
; ND's element siblings, in order, ND among them.
(def %cs-siblings
  (fn (_ nd)
    ((fn (_ p) (match ((null? p) (list nd)) (#t ((fn (self l) (match ((eq? l ()) ()) ((%cs-element? (first l)) (pair (first l) (self (rest l)))) (#t (self (rest l))))) (dom-kids p)))))
     (dom-parent nd))))
; ND's place among L from 1, counting those KEEP? holds for, and their count.
(def %cs-place
  (fn (_ nd l keep?)
    ((fn (go l k at)
       (match ((eq? l ()) (pair at k))
              ((keep? (first l)) (go (rest l) (int+ k 1) (match ((obj-same? (first l) nd) (int+ k 1)) (#t at))))
              (#t (go (rest l) k at))))
     l 0 0)))
; Whether W is one of the words of S, parted by white space.  Each place W's
; first byte is in S is found by strchr, a call where a walk makes a call a
; byte, and most words asked for are not there at all.
(def %cs-word?
  (fn (_ w s)
    (def n (str-byte-len s))
    (def m (str-byte-len w))
    (def edge? (fn (_ i) (match ((int< i 0) #t) ((int= i n) #t) (#t (%cs-white? (char->int (str-byte-ref s i)))))))
    (match
      ((int= m 0) #f)
      (#t ((fn (go i)
             ((fn (_ k)
                (match ((null? k) #f)
                       ((int< n (int+ k m)) #f)
                       ((match ((edge? (int- k 1)) (match ((edge? (int+ k m)) (str=? (str-byte-sub s k m) w)) (#t #f))) (#t #f)) #t)
                       (#t (go (int+ k 1)))))
              (match ((int< n i) ()) (#t (str-find-byte s (char->int (str-byte-ref w 0)) i)))))
           0)))))
(def %cs-starts? (fn (_ p s) (match ((int< (str-byte-len s) (str-byte-len p)) #f) (#t (str=? (str-byte-sub s 0 (str-byte-len p)) p)))))
(def %cs-ends?
  (fn (_ p s) (match ((int< (str-byte-len s) (str-byte-len p)) #f) (#t (str=? (str-byte-sub s (int- (str-byte-len s) (str-byte-len p)) (str-byte-len p)) p)))))
(def %cs-contains?
  (fn (_ p s)
    (def m (str-byte-len p))
    ((fn (go i) (match ((int< (str-byte-len s) (int+ i m)) #f) ((str=? (str-byte-sub s i m) p) #t) (#t (go (int+ i 1))))) 0)))
(def %cs-attr?
  (fn (_ at nd)
    ((fn (_ v0)
       (match
         ((null? v0) #f)
         ((eq? (%cs-nth 1 at) (lit has)) #t)
         (#t ((fn (_ op v w)
                (match ((eq? op (lit =)) (str=? v w))
                       ((eq? op (lit ~=)) (match ((str=? w "") #f) (#t (%cs-word? w v))))
                       ((eq? op (lit |=)) (match ((str=? v w) #t) (#t (%cs-starts? (%str-concat (list w "-")) v))))
                       ((eq? op (lit ^=)) (match ((str=? w "") #f) (#t (%cs-starts? w v))))
                       ((eq? op (lit $=)) (match ((str=? w "") #f) (#t (%cs-ends? w v))))
                       (#t (match ((str=? w "") #f) (#t (%cs-contains? w v))))))
              (%cs-nth 1 at)
              (match ((%cs-nth 3 at) (%cs-lower v0)) (#t v0))
              (match ((%cs-nth 3 at) (%cs-lower (%cs-nth 2 at))) (#t (%cs-nth 2 at)))))))
     (dom-attr (first at) nd))))
(def %cs-form? (fn (_ name) (%cs-member? name (list "button" "input" "select" "textarea" "optgroup" "option" "fieldset"))))
(def %cs-pseudo?
  (fn (_ p nd)
    (def name (first p))
    (def same-type (fn (_ x) (str=? (dom-name x) (dom-name nd))))
    (def any (fn (_ x) #t))
    (match
      ((eq? name (lit never)) #f)
      ((eq? name (lit not)) (not ((fn (self l) (match ((eq? l ()) #f) ((%cs-compound? (first l) nd) #t) (#t (self (rest l))))) (%cs-nth 1 p))))
      ((str=? name "root") (match ((null? (dom-parent nd)) #f) (#t (eq? (dom-kind (dom-parent nd)) (lit document)))))
      ((str=? name "empty") (eq? (dom-kids nd) ()))
      ((str=? name "first-child") (int= (first (%cs-place nd (%cs-siblings nd) any)) 1))
      ((str=? name "last-child") ((fn (_ pc) (int= (first pc) (rest pc))) (%cs-place nd (%cs-siblings nd) any)))
      ((str=? name "only-child") (int= (rest (%cs-place nd (%cs-siblings nd) any)) 1))
      ((str=? name "first-of-type") (int= (first (%cs-place nd (%cs-siblings nd) same-type)) 1))
      ((str=? name "last-of-type") ((fn (_ pc) (int= (first pc) (rest pc))) (%cs-place nd (%cs-siblings nd) same-type)))
      ((str=? name "only-of-type") (int= (rest (%cs-place nd (%cs-siblings nd) same-type)) 1))
      ((str=? name "nth-child") (%cs-anb? (%cs-nth 1 p) (first (%cs-place nd (%cs-siblings nd) any))))
      ((str=? name "nth-last-child") ((fn (_ pc) (%cs-anb? (%cs-nth 1 p) (int+ (int- (rest pc) (first pc)) 1))) (%cs-place nd (%cs-siblings nd) any)))
      ((str=? name "nth-of-type") (%cs-anb? (%cs-nth 1 p) (first (%cs-place nd (%cs-siblings nd) same-type))))
      ((str=? name "nth-last-of-type") ((fn (_ pc) (%cs-anb? (%cs-nth 1 p) (int+ (int- (rest pc) (first pc)) 1))) (%cs-place nd (%cs-siblings nd) same-type)))
      ((match ((str=? name "link") #t) ((str=? name "any-link") #t) (#t #f))
        (match ((%cs-member? (dom-name nd) (list "a" "area")) (not (null? (dom-attr "href" nd)))) (#t #f)))
      ((str=? name "checked")
        (match ((str=? (dom-name nd) "input") (not (null? (dom-attr "checked" nd))))
               ((str=? (dom-name nd) "option") (not (null? (dom-attr "selected" nd))))
               (#t #f)))
      ((str=? name "disabled") (match ((%cs-form? (dom-name nd)) (not (null? (dom-attr "disabled" nd)))) (#t #f)))
      ((str=? name "enabled") (match ((%cs-form? (dom-name nd)) (null? (dom-attr "disabled" nd))) (#t #f)))
      (#t #f))))
(def %cs-all? (fn (self f l) (match ((eq? l ()) #t) ((f (first l)) (self f (rest l))) (#t #f))))
(def %cs-compound?
  (fn (_ c nd)
    (match
      ((not (%cs-element? nd)) #f)
      ((match ((null? (first c)) #f) ((str=? (first c) "*") #f) (#t (not (str=? (first c) (dom-name nd))))) #f)
      ((not (%cs-all? (fn (_ id) ((fn (_ v) (match ((null? v) #f) (#t (str=? v id)))) (dom-attr "id" nd))) (%cs-nth 1 c))) #f)
      ((not (%cs-all? (fn (_ k) ((fn (_ v) (match ((null? v) #f) (#t (%cs-word? k v)))) (dom-attr "class" nd))) (%cs-nth 2 c))) #f)
      ((not (%cs-all? (fn (_ at) (%cs-attr? at nd)) (%cs-nth 3 c))) #f)
      (#t (%cs-all? (fn (_ p) (%cs-pseudo? p nd)) (%cs-nth 4 c))))))
; The element before ND among its siblings, or nil.
(def %cs-before
  (fn (_ nd)
    ((fn (go l prev) (match ((eq? l ()) ()) ((obj-same? (first l) nd) prev) (#t (go (rest l) (first l))))) (%cs-siblings nd) ())))
(def %cs-up (fn (_ nd) ((fn (_ p) (match ((null? p) ()) ((%cs-element? p) p) (#t ()))) (dom-parent nd))))
; Whether COMPLEX, its compounds from the right, holds at ND.
(def css-match?
  (fn (self cx nd)
    (match
      ((not (%cs-compound? (rest (first cx)) nd)) #f)
      ((eq? (rest cx) ()) #t)
      (#t ((fn (_ comb more)
             (match
               ((eq? comb (lit child)) ((fn (_ p) (match ((null? p) #f) (#t (self more p)))) (%cs-up nd)))
               ((eq? comb (lit descendant)) ((fn (up p) (match ((null? p) #f) ((self more p) #t) (#t (up (%cs-up p))))) (%cs-up nd)))
               ((eq? comb (lit next)) ((fn (_ b) (match ((null? b) #f) (#t (self more b)))) (%cs-before nd)))
               (#t ((fn (back b) (match ((null? b) #f) ((self more b) #t) (#t (back (%cs-before b))))) (%cs-before nd)))))
           (first (first cx)) (rest cx))))))

(doc (provide x/codec/css-select css-selectors css-match?)
  (example "(do (import x/codec/css-syntax css-tokens) (import x/codec/css-select css-selectors) (first (first (css-selectors (css-tokens \"#a .b > p:first-child\")))))" "(1 2 1)")
  "CSS selectors as Selectors Level 3 reads and matches them: css-selectors reads a selector list from tokens, css-match? matches one against an element.")
