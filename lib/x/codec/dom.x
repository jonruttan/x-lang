; codec/dom.x -- Dom: a page's element tree, as (Html tree) answers it.
;
; A node is the document at the root, an element or a run of text.  An
; element has its name, lowered, its attributes in the order written, each
; (NAME . VALUE), and its children in document order; a run of text has
; its text; every node but the root has a parent.  (Dom name) answers
; "#document" for the root and "#text" for a run of text, as a browser's
; nodeName does.
;
; A node is a vector read by slot: 1 its kind (document, element or text),
; 2 its name, 3 its attributes or its text, 4 its children, 5 a closure
; answering its parent, or nil, 6 its style, set by x/codec/css, or nil.
; The parent is held in a closure so that writing a node does not walk
; back up to it; (Dom outline) writes one.
;
; (Dom text!), (Dom attr!), (Dom append!) and (Dom remove!) change a tree,
; and (Dom element) and (Dom run) make a node to add to one.  A style
; x/codec/css worked out is not kept in step: its caller works the styles
; out again after a change.
;
; A codec makes a tree with dom-node, children before their parent, and
; reads it with dom-kind, dom-name, dom-attr, dom-kids and dom-parent, which
; cost a call where a class send costs hundreds of objects.  x/codec/css
; keeps an element's style with it by dom-style!.

(module x/codec/dom)
(import x/type/class)
(import x/type/vector)
(import x/core/doors char->int heap-collect int& int+ int= int< io-write-to-str obj-ref obj-set! obj-make obj-same? str-byte-len str-byte-ref)
(def %dm-vector ((prim-ref (lit type) (lit of)) (Vector make 0 ())))

; A node of KIND, named NAME, holding DATA, its attributes or its text, over
; the list of nodes KIDS, each given the node as its parent.
(def dom-node
  (fn (_ kind name data kids)
    (def v (obj-make %dm-vector 7))
    (obj-set! v 0 6) (obj-set! v 1 kind) (obj-set! v 2 name) (obj-set! v 3 data) (obj-set! v 4 kids) (obj-set! v 5 ()) (obj-set! v 6 ())
    ((fn (self l) (match ((eq? l ()) ()) (#t (do (obj-set! (first l) 5 (fn (_) v)) (self (rest l)))))) kids)
    v))
(def %dm-kind (fn (_ nd) (obj-ref nd 1)))
(def %dm-name (fn (_ nd) (obj-ref nd 2)))
(def %dm-data (fn (_ nd) (obj-ref nd 3)))
(def %dm-kids (fn (_ nd) (obj-ref nd 4)))
(def %dm-parent (fn (_ nd) ((fn (_ p) (match ((null? p) ()) (#t (p)))) (obj-ref nd 5))))
(def %dm-element? (fn (_ nd) (eq? (%dm-kind nd) (lit element))))
(def %dm-text? (fn (_ nd) (eq? (%dm-kind nd) (lit text))))

; ND's attribute NAME, or nil.
(def %dm-attr
  (fn (_ name nd)
    (match ((%dm-element? nd)
             ((fn (self al) (match ((eq? al ()) ()) ((str=? name (first (first al))) (rest (first al))) (#t (self (rest al)))))
              (%dm-data nd)))
           (#t ()))))
(def dom-kind %dm-kind)
(def dom-name %dm-name)
(def dom-kids %dm-kids)
(def dom-parent %dm-parent)
(def dom-attr %dm-attr)
(def dom-style (fn (_ nd) (obj-ref nd 6)))
(def dom-style! (fn (_ nd style) (obj-set! nd 6 style)))

(def %dm-reverse (fn (self l acc) (match ((eq? l ()) acc) (#t (self (rest l) (pair (first l) acc))))))
; F called on ND and each node below it, in document order.
(def %dm-walk
  (fn (self f nd)
    (f nd)
    ((fn (go l) (match ((eq? l ()) ()) (#t (do (self f (first l)) (go (rest l)))))) (%dm-kids nd))))
; The nodes at or below ND that KEEP? holds for, in document order.
(def %dm-all
  (fn (_ keep? nd)
    (def out ())
    (%dm-walk (fn (_ x) (match ((keep? x) (set! out (pair x out))) (#t ()))) nd)
    (%dm-reverse out ())))
; The first node at or below ND that KEEP? holds for, or nil.
(def %dm-first
  (fn (self keep? nd)
    (match ((keep? nd) nd)
           (#t ((fn (go l)
                  (match ((eq? l ()) ())
                         (#t ((fn (_ hit) (match ((null? hit) (go (rest l))) (#t hit))) (self keep? (first l))))))
                (%dm-kids nd))))))

; The texts at or below ND, in document order, joined.
(def %dm-text
  (fn (_ nd)
    (match ((%dm-text? nd) (%dm-data nd))
           (#t (%str-concat (%dm-reverse ((fn (self x out)
                                             (match ((%dm-text? x) (pair (%dm-data x) out))
                                                    (#t ((fn (go l o) (match ((eq? l ()) o) (#t (go (rest l) (self (first l) o)))))
                                                         (%dm-kids x) out))))
                                           nd ())
                                          ()))))))

; Whether W is one of the words of S, words parted by white space.
(def %dm-white?
  (fn (_ c) (match ((int= c 32) #t) ((int= c 10) #t) ((int= c 9) #t) ((int= c 13) #t) ((int= c 12) #t) (#t #f))))
(def %dm-word?
  (fn (_ w s)
    (def n (str-byte-len s))
    (def m (str-byte-len w))
    ; Whether W is at I of S, from W's byte K.
    (def at? (fn (self i k)
      (match ((int= k m) #t)
             ((int= (char->int (str-byte-ref s (int+ i k))) (char->int (str-byte-ref w k))) (self i (int+ k 1)))
             (#t #f))))
    ((fn (go i)
       (match ((int< n (int+ i m)) #f)
              ((int< i n) (match ((%dm-white? (char->int (str-byte-ref s i))) (go (int+ i 1)))
                                 ((match ((at? i 0) (match ((int= (int+ i m) n) #t) (#t (%dm-white? (char->int (str-byte-ref s (int+ i m)))))))
                                         (#t #f))
                                   #t)
                                 (#t ((fn (skip j) (match ((int< j n) (match ((%dm-white? (char->int (str-byte-ref s j))) (go j)) (#t (skip (int+ j 1))))) (#t #f)))
                                      i))))
              (#t #f)))
     0)))
; Whether S is all white space.
(def %dm-blank?
  (fn (_ s)
    ((fn (go i) (match ((int= i (str-byte-len s)) #t) ((%dm-white? (char->int (str-byte-ref s i))) (go (int+ i 1))) (#t #f))) 0)))

; ND and the nodes below it, a line each, indented two spaces a level from
; DEPTH: an element its name and attributes, a run of text its text as
; written (write), a run that is all white space left out.  The document
; itself has no line; its children are at DEPTH.
(def %dm-outline
  (fn (_ nd)
    (def out ())
    (def lines 0)
    (def line! (fn (_ depth s)
      (def pad (%str-concat ((fn (go k acc) (match ((int= k 0) acc) (#t (go (int+ k -1) (pair "  " acc))))) depth ())))
      (set! out (pair "\n" (pair s (pair pad out))))
      (set! lines (int+ lines 1))
      (match ((int= (int& lines 1023) 0) (heap-collect)) (#t ()))))
    (def attrs (fn (self al acc)
      (match ((eq? al ()) acc)
             (#t (self (rest al) (pair (io-write-to-str (rest (first al))) (pair "=" (pair (first (first al)) (pair " " acc)))))))))
    ((fn (self x depth)
       (def below (fn (_ d) ((fn (go l) (match ((eq? l ()) ()) (#t (do (self (first l) d) (go (rest l)))))) (%dm-kids x))))
       (match ((%dm-text? x) (match ((%dm-blank? (%dm-data x)) ()) (#t (line! depth (io-write-to-str (%dm-data x))))))
              ((%dm-element? x)
                (do (line! depth (%str-concat (pair (%dm-name x) (%dm-reverse (attrs (%dm-data x) ()) ()))))
                    (below (int+ depth 1))))
              (#t (below depth))))
     nd 0)
    (%str-concat (%dm-reverse out ()))))

; ND taken out of its parent's children, its parent then nil.
(def %dm-detach!
  (fn (_ nd)
    ((fn (_ p)
       (match ((null? p) ())
              (#t (do (obj-set! p 4 ((fn (self l) (match ((eq? l ()) ()) ((obj-same? (first l) nd) (rest l)) (#t (pair (first l) (self (rest l)))))) (%dm-kids p)))
                      (obj-set! nd 5 ())))))
     (%dm-parent nd))))
; Whether X is ND or a node above it.
(def %dm-above? (fn (self x nd) (match ((null? nd) #f) ((obj-same? x nd) #t) (#t (self x (%dm-parent nd))))))
; KID made the last child of ND, taken from where it was.
(def %dm-append!
  (fn (_ kid nd)
    (match ((%dm-text? nd) (Err raise (lit value) "Dom append!: a run of text has no children" ()))
           ((eq? (%dm-kind kid) (lit document)) (Err raise (lit value) "Dom append!: the document is no node's child" ()))
           ((%dm-above? kid nd) (Err raise (lit value) "Dom append!: a node is not its own child, nor a child of one below it" ()))
           (#t (do (%dm-detach! kid)
                   (obj-set! nd 4 (%dm-reverse (pair kid (%dm-reverse (%dm-kids nd) ())) ()))
                   (obj-set! kid 5 (fn (_) nd))
                   kid)))))
; ND's attributes AL with NAME set to VALUE where it stands, or last; with
; NAME left out when VALUE is nil.
(def %dm-attr-set
  (fn (self name value al)
    (match ((eq? al ()) (match ((null? value) ()) (#t (pair (pair name value) ()))))
           ((str=? name (first (first al))) (match ((null? value) (rest al)) (#t (pair (pair name value) (rest al)))))
           (#t (pair (first al) (self name value (rest al)))))))
; ND's text made TEXT: a run of text its own, any other node's children
; one run of text, or none when TEXT is empty.
(def %dm-text!
  (fn (_ text nd)
    (match ((%dm-text? nd) (obj-set! nd 3 text))
           (#t (do ((fn (self l) (match ((eq? l ()) ()) (#t (do (obj-set! (first l) 5 ()) (self (rest l)))))) (%dm-kids nd))
                   (obj-set! nd 4 ())
                   (match ((int= (str-byte-len text) 0) ())
                          (#t (%dm-append! (dom-node (lit text) "#text" text ()) nd))))))
    text))

(def-class Dom ()
  (doc "A page's element tree, as (Html tree) answers it: each node the document, an element or a run of text, read by (Dom name), (Dom attr), (Dom children), (Dom parent) and (Dom text), searched by (Dom by-id), (Dom by-tag) and (Dom by-class), and changed by (Dom text!), (Dom attr!), (Dom append!) and (Dom remove!)."
    (example "(do (import x/codec/html) (Dom name (first (Dom children (Html tree \"<p>hi</p>\")))))" "\"p\"")
    (see Html/tree) (see outline))
  (static
    (method kind (self (param node ANY "A node"))
      (doc "What NODE is: document, element or text."
        (returns SYMBOL "document, element or text")
        (example "(do (import x/codec/html) (Dom kind (first (Dom children (first (Dom children (Html tree \"<p>hi</p>\")))))))" "'text"))
      (%dm-kind node))
    (method name (self (param node ANY "A node"))
      (doc "An element's name, lowered; \"#text\" for a run of text and \"#document\" for the root."
        (returns STRING "The node's name")
        (example "(do (import x/codec/html) (Dom name (first (Dom children (Html tree \"<DIV>x</DIV>\")))))" "\"div\""))
      (%dm-name node))
    (method attrs (self (param node ANY "A node"))
      (doc "An element's attributes in the order written, each (NAME . VALUE), the name lowered and the value's character references decoded; nil for any other node."
        (returns LIST "The attributes")
        (example "(do (import x/codec/html) (Dom attrs (first (Dom children (Html tree \"<a HREF='/u' title=t>x</a>\")))))""((\"href\" . \"/u\") (\"title\" . \"t\"))"))
      (match ((%dm-element? node) (%dm-data node)) (#t ())))
    (method attr (self (param name STRING "An attribute name, lower case") (param node ANY "A node"))
      (doc "The value of NODE's attribute NAME, or nil when it has none; \"\" for an attribute written without a value."
        (returns ANY "The value, or nil")
        (example "(do (import x/codec/html) (Dom attr \"href\" (first (Dom children (Html tree \"<a href=/u>x</a>\")))))""\"/u\""))
      (%dm-attr name node))
    (method children (self (param node ANY "A node"))
      (doc "NODE's children in document order: elements and runs of text."
        (returns LIST "The children")
        (example "(do (import x/codec/html) (List map (fn (_ n) (Dom name n)) (Dom children (first (Dom children (Html tree \"<p>a<b>b</b></p>\"))))))""(\"#text\" \"b\")"))
      (%dm-kids node))
    (method parent (self (param node ANY "A node"))
      (doc "The node NODE is a child of, or nil for the root."
        (returns ANY "The parent, or nil")
        (example "(do (import x/codec/html) (Dom name (Dom parent (first (Dom by-tag \"b\" (Html tree \"<p>a<b>b</b></p>\"))))))""\"p\""))
      (%dm-parent node))
    (method text (self (param node ANY "A node"))
      (doc "The text of NODE and every node below it, in document order, joined as written: white space kept, a script's or style's text with the rest."
        (returns STRING "The text")
        (example "(do (import x/codec/html) (Dom text (Html tree \"<p>one <b>two</b></p>\")))""\"one two\""))
      (%dm-text node))
    (method walk (self (param f CALLABLE "(f node), called for each node") (param node ANY "A node"))
      (doc "Call F on NODE and on each node below it, in document order: a node before its children.  Answers nil."
        (returns ANY "nil")
        (example "(do (import x/codec/html) (def n 0) (Dom walk (fn (_ x) (set! n (+ n 1))) (Html tree \"<p>a<b>b</b></p>\")) n)" "5"))
      (%dm-walk f node) ())
    (method by-id (self (param id STRING "An id") (param node ANY "A node"))
      (doc "The first element at or below NODE, in document order, whose id attribute is ID, or nil."
        (returns ANY "The element, or nil")
        (example "(do (import x/codec/html) (Dom text (Dom by-id \"b\" (Html tree \"<p id=a>one<p id=b>two\"))))""\"two\""))
      (%dm-first (fn (_ x) ((fn (_ v) (match ((null? v) #f) (#t (str=? v id)))) (%dm-attr "id" x))) node))
    (method by-tag (self (param name STRING "An element name, lower case") (param node ANY "A node"))
      (doc "The elements at or below NODE named NAME, in document order."
        (returns LIST "The elements")
        (example "(do (import x/codec/html) (List map (fn (_ n) (Dom text n)) (Dom by-tag \"li\" (Html tree \"<ul><li>a<li>b</ul>\"))))""(\"a\" \"b\")"))
      (%dm-all (fn (_ x) (match ((%dm-element? x) (str=? (%dm-name x) name)) (#t #f))) node))
    (method by-class (self (param name STRING "A class name") (param node ANY "A node"))
      (doc "The elements at or below NODE that have NAME among the words of their class attribute, in document order."
        (returns LIST "The elements")
        (example "(do (import x/codec/html) (List map (fn (_ n) (Dom text n)) (Dom by-class \"x\" (Html tree \"<p class='x y'>a<p class=xy>b<p class=' y x'>c\"))))""(\"a\" \"c\")"))
      (%dm-all (fn (_ x) ((fn (_ v) (match ((null? v) #f) (#t (%dm-word? name v)))) (%dm-attr "class" x))) node))
    (method element (self (param name STRING "An element name, lower case"))
      (doc "A new element named NAME, with no attributes, no children and no parent: (Dom append!) puts it in a tree."
        (returns ANY "The element")
        (example "(Dom name (Dom element \"p\"))" "\"p\""))
      (dom-node (lit element) name () ()))
    (method run (self (param text STRING "The text"))
      (doc "A new run of text, with no parent."
        (returns ANY "The run of text")
        (example "(Dom text (Dom run \"hi\"))" "\"hi\""))
      (dom-node (lit text) "#text" text ()))
    (method text! (self (param text STRING "The new text") (param node ANY "A node"))
      (doc "Make NODE's text TEXT: a run of text takes it as its own, and any other node's children become one run of text, or none when TEXT is empty."
        (returns STRING "text")
        (example "(do (import x/codec/html) (def t (Html tree \"<p>one <b>two</b></p>\")) (Dom text! \"three\" (first (Dom children t))) (Dom outline t))" "\"p\\n  \\\"three\\\"\\n\""))
      (%dm-text! text node))
    (method attr! (self (param name STRING "An attribute name, lower case") (param value ANY "The value, or nil to take the attribute away") (param node ANY "An element"))
      (doc "Set NODE's attribute NAME to VALUE, where it stands among the attributes or after them; nil takes it away.  A node that is not an element is left as it is."
        (returns ANY "value")
        (example "(do (import x/codec/html) (def p (first (Dom children (Html tree \"<p id=a class=x>hi</p>\")))) (Dom attr! \"id\" \"b\" p) (Dom attr! \"title\" \"t\" p) (Dom attr! \"class\" () p) (Dom attrs p))" "((\"id\" . \"b\") (\"title\" . \"t\"))"))
      (match ((%dm-element? node) (obj-set! node 3 (%dm-attr-set name value (%dm-data node)))) (#t ()))
      value)
    (method append! (self (param child ANY "The node to add") (param node ANY "The node to add it to"))
      (doc "Make CHILD the last child of NODE, taking it from the parent it had.  Refused for a NODE that is a run of text, a CHILD that is the document, and a CHILD that is NODE or above it."
        (returns ANY "child")
        (example "(do (import x/codec/html) (def t (Html tree \"<ul><li>a</ul>\")) (def li (Dom element \"li\")) (Dom text! \"b\" li) (Dom append! li (first (Dom children t))) (Dom outline t))" "\"ul\\n  li\\n    \\\"a\\\"\\n  li\\n    \\\"b\\\"\\n\""))
      (%dm-append! child node))
    (method remove! (self (param node ANY "A node"))
      (doc "Take NODE out of its parent's children; it keeps its own children and has no parent.  A node with no parent is left as it is."
        (returns ANY "node")
        (example "(do (import x/codec/html) (def t (Html tree \"<p>a<b>b</b>c</p>\")) (Dom remove! (first (Dom by-tag \"b\" t))) (Dom text t))" "\"ac\""))
      (%dm-detach! node)
      node)
    (method outline (self (param node ANY "A node"))
      (doc "NODE and the nodes below it as text, a line each, indented two spaces a level: an element its name and its attributes, each NAME=\"VALUE\"; a run of text its text written as a string, a run of white space alone left out.  The root itself has no line."
        (returns STRING "The outline")
        (example "(do (import x/codec/html) (Dom outline (Html tree \"<p class=x>one <b>two</b></p>\")))""\"p class=\\\"x\\\"\\n  \\\"one \\\"\\n  b\\n    \\\"two\\\"\\n\""))
      (%dm-outline node))))

(doc (provide x/codec/dom Dom dom-node dom-kind dom-name dom-kids dom-parent dom-attr dom-style dom-style!)
  (example "(do (import x/codec/html) (Dom name (first (Dom children (Html tree \"<p>hi</p>\")))))" "\"p\"")
  "Dom, a page's element tree as (Html tree) answers it; dom-node, which a codec makes one with; dom-kind, dom-name, dom-kids, dom-parent and dom-attr, which read one a call; dom-style and dom-style!, an element's style as x/codec/css keeps it.")
