; env.x -- Env: environments as values, read by name.
;
; An environment is one pair, (bindings . parent).  A frame's bindings are
; an alist of (name . value) cells and its parent is the environment it was
; made in; the root's bindings are a tree whose nodes are
; (entry . (left . right)) and its parent is nil, and a module's are a tree
; too, behind a spine the language made with pair (docs/engine-laws.md, law
; 10).  The engine makes the others: a call makes a child of the closure's
; environment, an operative receives its caller's as a value, and (Fn env f)
; reads the one a closure was made in.  This class reads them by name.
;
; The cells are engine-built, so pair? answers #f for many of them; every
; walk here steps with first, rest and null? only, and what it answers is
; built from fresh pairs that the List and Assoc walkers accept.
;
; Not the process environment: Sys environ and Sys getenv read that.
(module x/type/env)

(import x/type/class)
(import x/type/base)
(import x/core/doors int->ptr obj->ptr ptr->int ptr->obj ptr-call ptr-set-word! str->ptr str-make)

(def-class Env ()
  (doc "Environments as values: one pair `(bindings . parent)`, as
        `(Env current)`, `(Env root)` and `(Fn env f)` answer.

        A frame's bindings are an alist of `(name . value)` and its parent the
        environment it was made in; the root's bindings are a tree and its
        parent nil, and a scoped module's are a tree under the root. Not the
        process environment, which `Sys environ` and `Sys getenv` read."
    (example "(eval 'k ((fn (_ k) (Env current)) 7))" "7")
    (example "(Env has? (Env root) 'first)" "#t"))
  (static
    ; The bindings of one environment as a fresh alist.  A tree node,
    ; (entry . (left . right)), and an alist cell, (entry . next), look alike
    ; for as far as a walk can see, so the two are told apart by the
    ; environment, not its bindings (law 10): the root has no parent, and a
    ; module's spine is a list pair, made by the language, where the engine
    ; makes its frames of its own cells; both keep a tree.  Every frame is
    ; copied: the engine's cells are not list pairs, and a caller holding
    ; the live alist could rebind a frame through set-rest!.
    (method %flatten (self e)
      (doc "The bindings of environment e as a fresh alist: a frame's copied,
            the root's and a module's tree walked in order."
        (example "(first (Env %flatten ((fn (_ k) (Env current)) 7)))" "('k . 7)"))
      (match
        ((null? (first e)) ())
        ((null? (rest e)) (Env %walk-tree (first e) ()))
        ((pair? e) (Env %walk-tree (first e) ()))
        (#t (Env %copy-alist (first e) ()))))
    (method %copy-alist (self l acc)
      (doc "A fresh copy of an alist of (name . value) cells, in the same order."
        (example "(Env %copy-alist (list (pair 'a 1) (pair 'b 2)) ())" "(('a . 1) ('b . 2))"))
      (match
        ((null? l) (List reverse acc))
        (#t (Env %copy-alist (rest l)
              (pair (pair (first (first l)) (rest (first l))) acc)))))
    (method %walk-tree (self node acc)
      (doc "Every entry of a (entry . (left . right)) tree, as fresh pairs, onto acc."
        (example "(Env %walk-tree (pair (pair 'b 2) (pair (pair (pair 'a 1) (pair () ())) (pair (pair 'c 3) (pair () ())))) ())" "(('a . 1) ('b . 2) ('c . 3))"))
      (match
        ((null? node) acc)
        (#t
          (Env %walk-tree (first (rest node))
            (pair (pair (first (first node)) (rest (first node)))
                  (Env %walk-tree (rest (rest node)) acc))))))
    (method bindings (self (param e ANY "An environment"))
      (doc "The bindings of e's own frame, as a fresh alist of
            `(name . value)`: a frame's in its own order, newest first; the
            root's tree flattened.

            The enclosing frames are not included -- `(Env parent e)` reaches
            them."
        (returns LIST "An alist of (name . value)")
        (example "(first (Env bindings ((fn (_ k) (Env current)) 7)))" "('k . 7)"))
      (Env %flatten e))
    (method names (self (param e ANY "An environment"))
      (doc "The names bound in e's own frame, in the order (Env bindings e) lists them."
        (returns LIST "Symbols")
        (example "(List includes? 'k (Env names ((fn (_ k) (Env current)) 7)))" "#t"))
      (List map (fn (_ entry) (first entry)) (Env bindings e)))
    (method parent (self (param e ANY "An environment"))
      (doc "The environment e was made in, or () for the root."
        (returns ANY "An environment, or ()")
        (example "(null? (Env parent (Env root)))" "#t"))
      (rest e))
    (method has? (self (param e ANY "An environment") (param name SYMBOL "A name"))
      (doc "Whether name resolves in e: in its own frame or any enclosing one,
            as lookup finds it. A name that is not a symbol raises a type
            error."
        (returns BOOL "#t when name is bound in e or an environment enclosing it")
        (example "(Env has? (Env root) 'first)" "#t")
        (example "(Env has? (Env root) 'no-such-name-zz)" "#f"))
      (if (symbol? name)
        (guard (_ #f) (do (eval name e) #t))
        (Err raise (lit type) "Env has?: a name is a symbol" name)))
    (method cell (self (param e ANY "An environment") (param name SYMBOL "A name"))
      (doc "The binding name resolves to in e, as the engine's lookup finds it,
            in its own frame or an enclosing one: the `(name . value)` cell
            itself, whose rest is the binding, so a later `set!` or `def` of
            the name in that frame is read through it. nil when name is unbound
            in e.

            A name that is not a symbol raises a type error."
        (returns ANY "The (name . value) cell, or nil")
        (example "(eq? (rest (Env cell (Env root) 'first)) first)" "#t")
        (example "(null? (Env cell (Env root) 'no-such-name-zz))" "#t"))
      (if (symbol? name)
        ; The engine's own lookup, through its slot: a run of two words,
        ; the environment and the name.
        ((fn (_ run)
           (ptr-set-word! (str->ptr run) 0 (ptr->int (obj->ptr e)))
           (ptr-set-word! (str->ptr run) %word-size (ptr->int (obj->ptr name)))
           (ptr->obj (ptr-call (int->ptr (Base slot (%base) (lit env-lookup)))
                               (obj->ptr (%base)) (str->ptr run))))
         (str-make (* 2 %word-size)))
        (Err raise (lit type) "Env cell: a name is a symbol" name)))
    (method root (self)
      (doc "The root environment of the running base: where top-level forms
            bind.

            During a boot it holds the library's names and has no parent. A
            dialect's entry ends its boot by giving the program an environment
            of its own, a child of the library's, which this then answers: a
            program's definition of a library name shadows it for the program
            and leaves the library's modules reading their own."
        (returns ANY "The root environment")
        (example "(Env has? (Env root) 'first)" "#t"))
      (%reflect-base-cell (lit env-root)))))

; (Env current) answers the environment the form is evaluated in.  It is an
; operative, installed over the class rather than declared in it: the class
; dispatcher evaluates a static method as a form in the caller's environment,
; so an operative stored as a method receives that environment, where a
; procedure would receive only its own frame.  (Block method! ...) installs
; its block forms the same way.
(Env def-static! (lit current) (op (self) e e))
(doc Env/current "The environment the form `(Env current)` is evaluated in: a
                  frame inside a closure body, the root at the top level."
  (returns ANY "An environment")
  (example "(eval 'k ((fn (_ k) (Env current)) 7))" "7"))

(doc (provide x/type/env Env)
  (note "An environment is read by name: `(Env bindings e)`, `(Env names e)`,
         `(Env parent e)`, `(Env has? e 'name)`, `(Env cell e 'name)`;
         `(Env current)` and `(Env root)` answer one.")
  (example "(Env has? (Env root) 'first)" "#t")
  "Env: environments as values -- one pair (bindings . parent) -- read by name.")
