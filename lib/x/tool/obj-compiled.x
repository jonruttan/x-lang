; obj-compiled.x -- (obj ref), (obj set!), null?, and, or, < and >, and the
; code-point counter, compiled where they stand
;
; Every vector, record and object field access in the library reads or
; writes one data word through (obj ref) or (obj set!), every list walk ends
; on null?, and and and or run per arm of every test written with them.
; All five are interpreted (boot/reflect.x, boot/data.x, core/predicates.x,
; core/boolean.x).  The library binds each once, as the doors of
; x/core/doors, the prim-ref forms beside them and the globals, so a
; compiled version bound to a new name would reach no caller.  Here each is
; compiled through the assembler lane's cache door (compile-asm's own
; function) and installed into the object itself (Compiled in-place): every
; holder calls the compiled version, and the interpreted one stays on
; Compiled's list for an image write, an engine without a JIT, or a compile
; that raises.  x-core imports this module last, beside x/core/first-rest,
; so every dialect runs the compiled versions; it needs only the lane x-core
; already carries, never the cc lane's x/tool/compile.
;
; Data word I of an object is word (%obj-meta-len + I) from its address,
; and I arrives as an integer object whose value is its own first data
; word.  The bodies read and write that word as the interpreted versions
; do, with no check of either operand.  Nil is the null pointer, so null?
; compares its operand with 0 and answers the #t or #f object.
;
; and and or are operatives: each compiles as one (compile-asm's operative
; world), whose parameter is the argument list as the call wrote it, and
; evaluates an argument with %eval only when it is reached.  They answer as
; core/boolean.x's do: and gives #t for no arguments, #f at the first false
; one, and the last value otherwise; or gives nil for no arguments, the
; first true value, or the last value when none is true.

(module x/tool/obj-compiled)
(import x/tool/asm-cache asm-compile-cached)
(import x/tool/compiled)

(def %obj-compiled-ref
  (prim-ref (lit obj) (lit ref)))
(def %obj-compiled-set!
  (prim-ref (lit obj) (lit set!)))

; (o i) -> the word of O that I names, as an address offset in words.
(def %obj-compiled-word
  (list (lit +) (list (lit %mem-ref) (lit i) %obj-meta-len) %obj-meta-len))

(Compiled in-place (lit obj-ref) %obj-compiled-ref
  (fn (_)
    (asm-compile-cached
      (list (lit fn) (lit (_ o i)) (list (lit %mem-ref-at) (lit o) %obj-compiled-word))
      () (lit object))))

(Compiled in-place (lit obj-set!) %obj-compiled-set!
  (fn (_)
    (asm-compile-cached
      (list (lit fn) (lit (_ o i v)) (list (lit %mem-set-at!) (lit o) %obj-compiled-word (lit v)))
      () (lit object))))

(Compiled in-place (lit null?) null?
  (fn (_)
    (asm-compile-cached (lit (fn (_ x) (if (= x ()) t f)))
      (list (pair (lit t) #t) (pair (lit f) #f)) (lit object))))

(Compiled in-place (lit and) and
  (fn (_)
    (asm-compile-cached
      (lit (fn (self l)
             (match
               ((= l ()) t)
               ((= (rest l) ()) (%eval (first l)))
               ((%eval (first l)) (self (rest l)))
               (#t f))))
      (list (pair (lit t) #t) (pair (lit f) #f)) (lit operative))))

(Compiled in-place (lit or) or
  (fn (_)
    (asm-compile-cached
      (lit (fn (self l)
             (match
               ((= l ()) ())
               ((= (rest l) ()) (%eval (first l)))
               (#t (or (%eval (first l)) (self (rest l)))))))
      () (lit operative))))

; < and >, each a nil test of both operands before the engine's < (the
; prim behind x/core/doors' int<), which dispatches every number type
; itself.  Interpreted, each is a closure call of ~10 objects on top of the
; prim's 0, and they sit under every loop bound; <= and >= call <.  A raise
; names the operator the caller wrote, as the interpreted versions' do.
; <= and >= stay interpreted: a body that reads its parameters again after
; a call, (if (lt a b) t (eq a b)), raises on float operands in this world.
(def %obj-compiled-lt (prim-ref (lit int) (lit <)))
(def %obj-compiled-order
  (fn (_ body name text)
    (Compiled in-place name (eval name)
      (fn (_)
        (asm-compile-cached body
          (list (pair (lit error) error) (pair (lit m) text) (pair (lit lt) %obj-compiled-lt))
          (lit object))))))

(%obj-compiled-order (lit (fn (_ a b) (if (= a 0) (error m) (if (= b 0) (error m) (lt a b)))))
  (lit <) "<: needs two operands, neither nil")
(%obj-compiled-order (lit (fn (_ a b) (if (= a 0) (error m) (if (= b 0) (error m) (lt b a)))))
  (lit >) ">: needs two arguments")

; The code-point counter behind (StrUtf8 length s) and the printer's
; cp-len (x/type/str-utf8's %cp-count-at): an integer function over the
; bytes' address, a byte load and a jump a code point, where the
; interpreted version is a closure call and a pointer a step.
(Compiled in-place (lit cp-count-at) (prim-ref (lit str) (lit cp-count-at))
  (fn (_)
    (asm-compile-cached
      (lit (fn (self a n i c)
             (if (< i n)
               (self a n
                 (+ i (if (< (%mem-byte-ref-at a i) 192) 1
                        (if (< (%mem-byte-ref-at a i) 224) 2
                          (if (< (%mem-byte-ref-at a i) 240) 3 4))))
                 (+ c 1))
               c))))))

(doc (provide x/tool/obj-compiled)
  (sample "(import x/tool/obj-compiled)" "(null? ()), (and ...), (or ...), (obj ref), (obj set!), < and >, and the code-point counter behind (StrUtf8 length s), now run the compiled versions; their answers are unchanged")
  "Compiles (obj ref), (obj set!), null?, and, or, < and >, and the code-point counter behind (StrUtf8 length s), and installs each into its own object, so every holder of any of them calls the compiled version.")
