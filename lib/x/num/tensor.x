; tensor.x -- Tensor: an n-dimensional array of numbers packed in bytes.
;
; A tensor is an encoding, an extent, strides, an offset and a byte region.
; The encoding says how each element is stored: f64, an IEEE double; f32,
; an IEEE single; i64, a 64-bit integer; or c128, a complex number as two
; doubles, its real part first.  f64 and i64 take 8 bytes, f32 4 and c128
; 16.  The extent is the length of
; each axis, (2 3) for two rows of three, and its length is the rank.  The
; strides say how many elements to step along each axis, and the offset is
; the index of the first element in the region.  A fresh tensor is laid out
; row-major: the last axis is contiguous.
;
; A view shares another tensor's bytes and differs only in its extent,
; strides and offset: transpose, slice and reshape of a contiguous tensor
; are views, and writing through one is seen through the other.  So are a
; c128 tensor's real and imaginary parts: f64 views of every other double.
; Broadcasting is a view too: an axis of length 1 stretches to any length
; with a stride of 0, so (a add 1) and a row added to every row of a matrix
; run the same kernel as two tensors of one extent.
;
; The arithmetic is kernels, each written once as a word form
; (x/tool/word-form) over a run of elements, a start and a stride per
; operand: the element-wise operations, the reductions, fill, copy and the
; casts.  A c128 kernel reads and writes an element's two doubles; complex
; numbers have no order, so c128 has no min or max.  An operation walks
; the outer axes in x and hands each run of
; the last axis to its kernel; operands that are all contiguous and of one
; extent are one run.  A run costs far more than an element, so the axes
; are first made as few as the strides allow, and where the order of the
; elements does not matter the longest axis is the one run along: a number
; or a row against a tensor of a few columns is one run or a few, however
; many its rows.  A kernel runs pure until it has done about a
; compile's worth of steps, then compiles through compile-asm, and the
; compiled one is adopted only after it writes the bytes the pure one
; writes on the check inputs.  A pure step allocates, so a pure kernel runs
; in budgeted calls and the heap is collected between them once the churn
; passes %window, as x/num/frequency's are.
;
; DATA is the byte region, a (str make) string, or bytes another module
; keeps: a pair (ADDRESS . OWNER), as x/num/gpu makes for a tensor whose
; bytes are in a buffer the GPU shares.  Tensor reads and writes at
; ADDRESS and does nothing with OWNER but keep it; an ADDRESS of 0 says
; the bytes were given back, and using the tensor then raises.
;
; An instance holds one field, its state: the list (ENC EXTENT STRIDES
; OFFSET DATA).  The work is done by closures over states, made once and
; kept in %fast-cell, which call one another directly: a class dispatch
; costs about as much as a thousand objects, and an operation that went
; through one per step would cost more than its arithmetic.
;
; The statistics of every element -- variance, deviation, quantile and
; median -- are made from the reductions and a sorted list; variance and
; deviation divide by the count less 1 unless given another correction.
;
; An f32 kernel is the f64 kernel but for its loads and stores: an element
; is read as a double, which holds a single exactly, and a result is
; rounded to a single as it is stored.  For add, sub, mul and div that is
; the result single arithmetic gives.  A reduction keeps its accumulator a
; double, so an f32 sum answers a Float that was rounded to no single on
; the way.  In an operation of two encodings c128 wins, then f64, then
; f32: an f32 tensor stays f32 against a number or an i64 tensor.
;
; On a 4-byte word a double is two words: f64 and f32 tensors run their
; pure kernels only, and i64 is refused, since an element does not fit a
; word.
;
; @copyright 2026 Jon Ruttan
; @license MIT No Attribution (MIT-0)

(module x/num/tensor)
(import x/type/class)
(import x/type/vector)
(import x/type/list)
(import x/sys/gc)
(import x/num/float Float float float-of f-add f-sub f-mul f-div f-eq f-lt fsqrt libm-fn)
(import x/tool/word-form word-form-pure)
(import x/tool/compiled)
(import x/core/doors int+ int- int* int/ int% int< int= int->ptr mem-copy mem-cmp obj-ref ptr->int
  ptr-ref-word ptr-set-word! str->ptr str->sym str-make type-make-instance type-of type?)

(def-class Tensor ()
  (doc "An n-dimensional array of numbers packed in bytes, each element an f64
        (an IEEE double), an f32 (an IEEE single), an i64 (a 64-bit integer) or
        a c128 (a complex number, two doubles).

        Transpose, slice and reshape answer views that share the bytes; the
        element-wise operations broadcast, an axis of length 1 stretching to
        the other operand's; the arithmetic runs in kernels that compile once
        they have run long enough."
    (note "The extent is the length of each axis, `(2 3)` for two rows of
           three; rank is its length. Indexes are 0-based and a negative one
           counts from the end.")
    (example "((Tensor from '((1 2) (3 4)) 'f64) ->list)" "((1.0 2.0) (3.0 4.0))")
    (example "(((Tensor from '((1 2) (3 4.5))) add (Tensor from '(10 20))) ->list)" "((11.0 22.0) (13.0 24.5))")
    (see from) (see zeros) (see add) (see sum) (see slice) (see jit!))

  st        ; the state: (ENC EXTENT STRIDES OFFSET DATA)

  (static
    ; --- making tensors -----------------------------------------------------
    (method zeros (self (param extent INTEGER|LIST "Axis lengths, or one length for
                                                    rank 1")
                        . (param enc SYMBOL "Optional encoding: f64 (the
                                             default), f32, i64 or c128"))
      (doc "A tensor of the given extent, every element 0."
        (returns Tensor "A fresh row-major tensor")
        (example "((Tensor zeros '(2 2)) ->list)" "((0.0 0.0) (0.0 0.0))")
        (sample "((Tensor zeros 3 'i64) ->list)" "(0 0 0) on an 8-byte word; i64 is refused on a 4-byte word"))
      (self fill extent 0 (self %enc-or enc (lit f64))))

    (method fill (self (param extent INTEGER|LIST "Axis lengths, or one length for
                                                   rank 1")
                       (param x NUMBER "The value of every element")
                       . (param enc SYMBOL "Optional encoding; by default i64
                                            for an integer, else f64"))
      (doc "A tensor of the given extent, every element x."
        (returns Tensor "A fresh row-major tensor")
        (example "((Tensor fill '(2 3) 7.5) ->list)" "((7.5 7.5 7.5) (7.5 7.5 7.5))")
        (example "((Tensor fill 2 0.5) ->list)" "(0.5 0.5)"))
      (let ((f (self %fast)))
        (let ((st ((obj-ref f 4) (self %enc-or enc (self %enc-of (list x))) (self %extent extent))))
          ((obj-ref f 9) st x)
          (self %make st))))

    (method from (self (param x LIST|VECTOR|NUMBER "Numbers, nested as lists or
                                                    vectors, one level per axis")
                       . (param enc SYMBOL "Optional encoding; by default c128
                                            when an element is complex, i64
                                            when every element is an integer,
                                            else f64"))
      (doc "A tensor holding the numbers of x, its extent read off the nesting.
            Every list at one depth must have the same length."
        (returns Tensor "A fresh row-major tensor")
        (example "((Tensor from '((1 2 3) (4 5 6))) extent)" "(2 3)")
        (example "((Tensor from '(1 2.5)) ->list)" "(1.0 2.5)")
        (example "((Tensor from '(1 2) 'f64) ->list)" "(1.0 2.0)")
        (example "((Tensor from (list 1 (Complex make 0 2))) ->list)" "(1.0+0.0i 0.0+2.0i)"))
      (self %make ((obj-ref (self %fast) 20) x (if (null? enc) () (self %enc-or enc ())))))

    (method range (self (param n INTEGER "The count, at least 0")
                        . (param enc SYMBOL "Optional encoding: i64 (the
                                             default) or f64"))
      (doc "The rank-1 tensor 0, 1, ..., n - 1."
        (returns Tensor "A fresh tensor of extent (n)")
        (example "((Tensor range 3 'f64) ->list)" "(0.0 1.0 2.0)")
        (sample "((Tensor range 4) ->list)" "(0 1 2 3) on an 8-byte word, (0.0 1.0 2.0 3.0) on a 4-byte word"))
      (let ((f (self %fast)))
        (let ((st ((obj-ref f 4) (self %enc-or enc (if (int= %word-size 8) (lit i64) (lit f64))) (self %extent n))))
          (let ((a ((obj-ref f 13) st)) (put ((obj-ref f 6) (first st))))
            (def go (fn (go i) (if (int< i n) (do (put a i i) (go (int+ i 1))) ())))
            (go 0))
          (self %make st))))

    (method append (self . (param tensors Tensor "Tensors of one encoding, each of
                                                  rank 1 or more, alike in every
                                                  axis but the first"))
      (doc "One tensor of the tensors given, end to end along the first axis,
            in the order given: the elements of rank-1 tensors one after
            another, the rows of matrices, and so on up.

            Every tensor has the first's encoding and its extent after the
            first axis; another is refused, as are none and a rank-0 tensor."
        (known-as "concatenate" "concat" "vstack")
        (returns Tensor "A fresh row-major tensor, its first axis the sum of theirs")
        (example "((Tensor append (Tensor from '(1.0 2.0)) (Tensor from '(3.0))) ->list)" "(1.0 2.0 3.0)")
        (example "((Tensor append (Tensor from '((1 2)) 'f64) (Tensor from '((3 4) (5 6)) 'f64)) ->list)" "((1.0 2.0) (3.0 4.0) (5.0 6.0))"))
      (if (null? tensors) (Err raise (lit value) "Tensor append: no tensor is given" tensors) ())
      (let ((f (self %fast)) (sts (List map (fn (_ t) (t %st)) tensors)))
        (let ((enc (first (first sts))) (ext (List ref 1 (first sts))))
          (if (null? ext) (Err raise (lit value) "Tensor append: a rank-0 tensor has no axis" (first tensors)) ())
          (List map
            (fn (_ st)
              (match
                ((not (eq? (first st) enc)) (Err raise (lit value) "Tensor append: every tensor has the first's encoding" (first st)))
                ((null? (List ref 1 st)) (Err raise (lit value) "Tensor append: a rank-0 tensor has no axis" (List ref 1 st)))
                ((not (equal? (rest (List ref 1 st)) (rest ext)))
                  (Err raise (lit value) "Tensor append: every tensor has the first's extent after the first axis" (List ref 1 st)))
                (#t ())))
            sts)
          (let ((bytes (int* ((obj-ref f 1) (rest ext)) (match ((eq? enc (lit c128)) 16) ((eq? enc (lit f32)) 4) (#t 8))))
                (n (List fold (fn (_ acc st) (int+ acc (first (List ref 1 st)))) 0 sts)))
            (let ((out ((obj-ref f 4) enc (pair n (rest ext)))))
              (let ((to ((obj-ref f 13) out)))
                ; each tensor made contiguous where it is not, and its bytes
                ; copied after the ones before it; src is held to its copy
                (def go
                  (fn (go left at)
                    (if (null? left) ()
                      (let ((st (first left)))
                        (let ((src (if ((obj-ref f 3) st) st ((obj-ref f 10) st enc)))
                              (size (int* bytes (first (List ref 1 st)))))
                          (if (int< 0 size) (mem-copy (int->ptr (int+ to at)) (int->ptr ((obj-ref f 13) src)) size) ())
                          (go (rest left) (int+ at size)))))))
                (go sts 0))
              (self %make out))))))

    (method encodings (self)
      (doc "The encodings a tensor's elements can have."
        (returns LIST "The encoding symbols")
        (example "(Tensor encodings)" "('f64 'f32 'i64 'c128)"))
      (list (lit f64) (lit f32) (lit i64) (lit c128)))

    (method complex (self (param re Tensor|NUMBER "The real parts")
                          (param im Tensor|NUMBER "The imaginary parts,
                                                   broadcasting with re"))
      (doc "The c128 tensor whose real parts are re and imaginary parts im,
            broadcast as add is."
        (returns Tensor "A fresh c128 tensor of the broadcast extent")
        (example "((Tensor complex (Tensor from '(1 2)) (Tensor from '(3 -4))) ->list)" "(1.0+3.0i 2.0-4.0i)"))
      (let ((f (self %fast))
            (r (if (number? re) ((Tensor fill () re (lit f64)) %st) (re %st)))
            (i (if (number? im) ((Tensor fill () im (lit f64)) %st) (im %st))))
        (let ((out ((obj-ref f 4) (lit c128) ((obj-ref f 16) (List ref 1 r) (List ref 1 i)))))
          ((obj-ref f 17) (self %part out 0) r)
          ((obj-ref f 17) (self %part out 1) i)
          (self %make out))))

    ; The f64 view of the c128 state ST's real (PART 0) or imaginary (1) parts.
    (method %part (self st part)
      (list (lit f64) (List ref 1 st) (List map (fn (_ k) (int* 2 k)) (List ref 2 st))
            (int+ (int* 2 (List ref 3 st)) part) (List ref 4 st)))

    ; --- the kernels' lane --------------------------------------------------
    (method jit! (self)
      (doc "Build every kernel's compiled version (JIT; ARM64 and x86-64) now,
            adopting each one that writes the bytes its pure version does on
            the check inputs.

            Answers the names of the compiled kernels in use; the results are
            the same either way. A kernel does this on its own once it has run
            about as long as compiling it takes."
        (returns LIST "The names of the kernels running compiled, () where none
                       can be built")
        (sample "(Tensor jit!)" "every kernel's name where a JIT backend is, () elsewhere"))
      (List map (fn (_ k) (self %jit (first k))) (self %kernel-specs))
      (self %jit (lit gather))
      (self %jit (lit gather-check))
      (self %jit (lit f64-order))
      (self %jit (lit f64-runs))
      (self %jit (lit f64-places))
      (self %jit (lit f64-run-ids))
      (self %jit (lit row-pairs))
      (self %jit (lit group-folds))
      (self compiled))

    (method compiled (self)
      (doc "The names of the kernels that run compiled."
        (returns LIST "Kernel names, such as f64-add")
        (sample "(Tensor compiled)" "() until a kernel has run long enough or (Tensor jit!) is sent"))
      (List map first
        (List filter (fn (_ e) (first (rest e))) (first (self %lanes-cell)))))

    ; --- making and checking ----------------------------------------------
    (method %enc-or (self opts default)
      (let ((e (if (null? opts) default (first opts))))
        (match
          ((eq? e (lit f64)) e)
          ((eq? e (lit f32)) e)
          ((eq? e (lit c128)) e)
          ((eq? e (lit i64))
            (if (int= %word-size 8) e
              (Err raise (lit value) "Tensor: i64 needs an 8-byte word" e)))
          (#t (Err raise (lit value) "Tensor: no such encoding" e)))))

    ; c128 when an element is complex, i64 when every element is a machine
    ; integer and the word holds one, else f64.
    (method %enc-of (self xs)
      (match
        ((List any? (fn (_ x) (self %complex? x)) xs) (lit c128))
        ((if (int= %word-size 8) (List all? (fn (_ x) (type? x (type-of 0))) xs) #f) (lit i64))
        (#t (lit f64))))

    ; x/num/complex, loaded on first use as (TYPE . MAKE): a tensor of
    ; reals never needs it, and loading it would raise the peak of every
    ; program that uses Tensor.  No Complex value exists until it is
    ; loaded, so an integer or a Float is known not to be one without it.
    ; MAKE is read from the module's environment, where the load binds it.
    (%complex-cell (pair () ()))
    (method %complex (self)
      (if (null? (first (self %complex-cell)))
        (%set-first! (self %complex-cell)
          ((fn (_)
             (import x/num/complex)
             (let ((make (eval (lit make-complex) (Module env (lit x/num/complex)))))
               (pair (type-of (make 0 1)) make)))))
        ())
      (first (self %complex-cell)))
    (method %complex? (self x)
      (if (type? x (type-of 0)) #f (if (type? x float) #f (type? x (first (self %complex))))))
    (method %make-complex (self re im) ((rest (self %complex)) re im))

    (method %extent (self ext)
      (let ((e (if (type? ext (type-of 0)) (list ext) ext)))
        (if (List all? (fn (_ n) (if (type? n (type-of 0)) (not (int< n 0)) #f)) e) e
          (Err raise (lit value) "Tensor: an extent is axis lengths, integers of at least 0" ext))))

    ; --- the fast closures ------------------------------------------------
    ; Made once, kept in a vector; (obj-ref F K) is closure K:
    ;    1 size-of EXT          2 row-major EXT         3 contiguous? ST
    ;    4 new ENC EXT          5 get ENC -> (fn A I)   6 put ENC -> (fn A I X)
    ;    7 zip WHICH ST OTHER   8 reduce WHICH ST       9 fill! ST X
    ;   10 convert ST ENC      11 view ST EXT STR OFF  12 index ST IDX
    ;   13 addr ST             14 drive NAME S        15 bits X
    ;   16 broadcast EA EB      17 assign! DST SRC     18 base ST
    ;   19 compare WHICH ST OTHER SWAP                 20 from X ENC
    ; A state is (ENC EXTENT STRIDES OFFSET DATA); OTHER is a state or a number.
    (%fast-cell (pair () ()))
    (method %fast (self)
      (def cell (self %fast-cell))
      (match ((null? (first cell)) (%set-first! cell (self %make-fast))) (#t ()))
      (first cell))

    ; Scratch words: A 0, B 1, O 2 (addresses), AS 3, BS 4, OS 5 (strides),
    ; CNT 6, K 7, BUDGET 8, the i64 accumulator 13 and fill value 14; the f64
    ; and f32 accumulator and fill value are doubles 16 and 17, past the words on
    ; either word width, and c128's accumulator and fill value are the two
    ; doubles 16 and 17, real then imaginary.  An operand's SLOT is the words of its (address .
    ; stride): A (0 . 3), B (1 . 4), the output O (2 . 5).
    (method %make-fast (self)
      (let ((int-t (type-of 0)) (f64 (lit f64)) (f32 (lit f32)) (c128 (lit c128))
            (fget (word-form-pure (lit (fn (_ a i) (f-ref a i)))))
            (fset (word-form-pure (lit (fn (_ a i v) (f-set! a i v)))))
            (i->d (libm-fn (lit %tensor-i->d) "i->d" ()))
            (lanes (self %lanes-cell)) (debt (self %debt-cell))
            (window (self %window)) (step-cost (self %step-cost)) (run-cost (self %run-cost))
            (jit-after (self %jit-after)) (big 1073741823))
        ; --- lists, without a dispatch a call
        ; These closures run for every operation, however small its tensors,
        ; so they are written in match, def and fn: an if costs 10 objects
        ; a use and a let 58 or more (x/core/control), a match none and a
        ; def in a fn's body about 2.
        (def len (fn (go l n) (match ((null? l) n) (#t (go (rest l) (int+ n 1))))))
        (def nth (fn (go k l) (match ((int= k 0) (first l)) (#t (go (int- k 1) (rest l))))))
        (def rev (fn (go l acc) (match ((null? l) acc) (#t (go (rest l) (pair (first l) acc))))))
        (def every (fn (go p l) (match ((null? l) #t) ((p (first l)) (go p (rest l))) (#t #f))))
        (def map1 (fn (go f l) (match ((null? l) ()) (#t (pair (f (first l)) (go f (rest l)))))))
        (def map2 (fn (go f a b) (match ((null? a) ()) (#t (pair (f (first a) (first b)) (go f (rest a) (rest b)))))))
        (def same
          (fn (go a b)
            (match ((null? a) (null? b)) ((null? b) #f) ((int= (first a) (first b)) (go (rest a) (rest b))) (#t #f))))
        ; One X for each element of L.
        (def each-as (fn (go l x) (match ((null? l) ()) (#t (pair x (go (rest l) x))))))
        ; --- states
        (def enc-of (fn (_ st) (first st)))
        (def ext-of (fn (_ st) (first (rest st))))
        (def str-of (fn (_ st) (first (rest (rest st)))))
        (def off-of (fn (_ st) (first (rest (rest (rest st))))))
        (def data-of (fn (_ st) (first (rest (rest (rest (rest st)))))))
        (def size-of (fn (go ext) (match ((null? ext) 1) (#t (int* (first ext) (go (rest ext)))))))
        (def row-major-on (fn (_ ext r) (pair (match ((null? r) 1) (#t (int* (first (rest ext)) (first r)))) r)))
        (def row-major (fn (go ext) (match ((null? ext) ()) (#t (row-major-on ext (go (rest ext)))))))
        (def contig?
          (fn (_ st) (match ((int< (size-of (ext-of st)) 2) #t) (#t (same (row-major (ext-of st)) (str-of st))))))
        (def width (fn (_ enc) (match ((eq? enc c128) 16) ((eq? enc f32) 4) (#t 8))))
        ; f64 and f32 are the encodings whose elements a kernel holds as doubles.
        (def real? (fn (_ enc) (match ((eq? enc f64) #t) (#t (eq? enc f32)))))
        ; The address of element 0's region: a string's bytes, or the address
        ; of bytes another module keeps.
        (def base-of
          (fn (_ d)
            (match
              ((pair? d)
                (match ((int= (first d) 0) (Err raise (lit state) "Tensor: its bytes were given back" ()))
                       (#t (first d))))
              (#t (ptr->int (str->ptr d))))))
        (def base (fn (_ st) (base-of (data-of st))))
        (def addr (fn (_ st) (int+ (base st) (int* (width (enc-of st)) (off-of st)))))
        (def make (fn (_ enc ext str off data) (list enc ext str off data)))
        (def at-least-1 (fn (_ n) (match ((int< n 1) 1) (#t n))))
        (def new
          (fn (_ enc ext)
            (list enc ext (row-major ext) 0 (str-make (int* (width enc) (at-least-1 (size-of ext)))))))
        (def view (fn (_ st ext str off) (make (enc-of st) ext str off (data-of st))))
        ; --- elements
        (def bits
          (fn (_ x) (match ((type? x float) (first x)) ((type? x int-t) (i->d x)) (#t (first (float-of x))))))
        (def int-of
          (fn (_ x) (match ((type? x int-t) x) (#t (Err raise (lit type) "Tensor: an i64 element is an integer" x)))))
        (def cx-cell (pair () ()))
        (def cx
          (fn (_) (match ((null? (first cx-cell)) (%set-first! cx-cell (Tensor %complex))) (#t ())) (first cx-cell)))
        (def cx? (fn (_ x) (match ((type? x int-t) #f) ((type? x float) #f) (#t (type? x (first (cx)))))))
        (def make-complex (fn (_ re im) ((rest (cx)) re im)))
        (def re-of (fn (_ x) (match ((cx? x) (first (first x))) (#t x))))
        (def im-of (fn (_ x) (match ((cx? x) (rest (first x))) (#t 0))))
        (def no-complex
          (fn (_ x) (match ((cx? x) (Err raise (lit type) "Tensor: a complex number needs a c128 tensor" x)) (#t ()))))
        ; A single read as a double and a double stored as a single, (GET . SET),
        ; made at the first f32 element read or written here: making them
        ; makes the float stubs, which a tensor of integers never needs.
        (def single-cell (pair () ()))
        (def single
          (fn (_)
            (if (null? (first single-cell))
              (%set-first! single-cell
                (pair (word-form-pure (lit (fn (_ a i) (f32-ref a i))))
                      (word-form-pure (lit (fn (_ a i v) (f32-set! a i v))))))
              ())
            (first single-cell)))
        (def get
          (fn (_ enc)
            (match
              ((eq? enc f64) (fn (_ a i) (type-make-instance float (fget a i))))
              ((eq? enc f32)
                (let ((sget (first (single)))) (fn (_ a i) (type-make-instance float (sget a i)))))
              ((eq? enc c128)
                (fn (_ a i)
                  (make-complex (type-make-instance float (fget a (int* 2 i)))
                                (type-make-instance float (fget a (int+ (int* 2 i) 1))))))
              (#t (fn (_ a i) (ptr-ref-word (int->ptr a) (int* 8 i)))))))
        (def put
          (fn (_ enc)
            (match
              ((eq? enc f64) (fn (_ a i x) (no-complex x) (fset a i (bits x))))
              ((eq? enc f32)
                (let ((sset (rest (single))))
                  (fn (_ a i x) (no-complex x) (sset a i (bits x)))))
              ((eq? enc c128)
                (fn (_ a i x) (fset a (int* 2 i) (bits (re-of x))) (fset a (int+ (int* 2 i) 1) (bits (im-of x)))))
              (#t (fn (_ a i x) (ptr-set-word! (int->ptr a) (int* 8 i) (int-of x)))))))
        ; I as an index along an axis of N, counted from the end when negative.
        (def index-in
          (fn (_ i j n)
            (match ((int< j 0) (Err raise (lit value) "Tensor: index out of range" i))
                   ((int< j n) j)
                   (#t (Err raise (lit value) "Tensor: index out of range" i)))))
        (def index-go
          (fn (go idx ext str acc)
            (match
              ((null? idx) acc)
              (#t (go (rest idx) (rest ext) (rest str)
                    (int+ acc
                      (int* (first str)
                        (index-in (first idx)
                          (match ((int< (first idx) 0) (int+ (first idx) (first ext))) (#t (first idx)))
                          (first ext)))))))))
        (def index
          (fn (_ st idx)
            (match ((int= (len idx 0) (len (ext-of st) 0)) ())
                   (#t (Err raise (lit value) "Tensor: one index per axis" idx)))
            (index-go idx (ext-of st) (str-of st) (off-of st))))
        ; --- memory and the lane
        (def owe!
          (fn (_ k)
            (def d (int+ (first debt) k))
            (match ((int< d window) (%set-first! debt d))
                   (#t (do (%set-first! debt 0) (Heap collect))))))
        ; Kernel NAME's lane.  One found past the front is moved there: an
        ; operation uses a few kernels again and again, and there are dozens.
        (def lane-front
          (fn (_ before l)
            (%set-rest! before (rest l))
            (%set-rest! l (first lanes))
            (%set-first! lanes l)
            (first l)))
        (def lane-in
          (fn (go name before l)
            (match
              ((null? l) (Tensor %lane-new name))
              ((eq? (first (first l)) name) (lane-front before l))
              (#t (go name l (rest l))))))
        (def lane
          (fn (_ name)
            (def l (first lanes))
            (match
              ((null? l) (Tensor %lane-new name))
              ((eq? (first (first l)) name) (first l))
              (#t (lane-in name l (rest l))))))
        (def ran!
          (fn (_ name steps)
            (owe! (int* steps step-cost))
            (def e (lane name))
            (def t (int+ (nth 3 e) steps))
            (%set-first! (rest (rest (rest e))) t)
            (match ((int< t jit-after) ()) (#t (Tensor %jit name)))))
        (def set-word! (fn (_ s i v) (ptr-set-word! (str->ptr s) (int* i %word-size) v)))
        ; Kernel NAME run on the scratch S, at address SA, its budget in the
        ; word at AT, until its run is done.
        (def drive-on
          (fn (go name s sa at)
            (def e (lane name))
            (def c (nth 1 e))
            (def b (match (c big) (#t (int/ window step-cost))))
            (ptr-set-word! (str->ptr s) at b)
            (def r ((nth 2 e) sa))
            (match (c ()) (#t (ran! name (int- b (ptr-ref-word (str->ptr s) at)))))
            (match ((int= r 0) (go name s sa at)) (#t ()))))
        (def drive
          (fn (_ name s)
            (drive-on name s (ptr->int (str->ptr s)) (int* 8 %word-size))
            (owe! run-cost)))
        ; --- runs
        ; (each OFFS STRIDES COUNT) for each run: OFFS each state's element
        ; offset at the run's start, STRIDES its stride along the run.  STS
        ; share extent EXT.  Contiguous states are one run.
        ;
        ; Otherwise the axes are made as few as they can be before they are
        ; walked, a run costing more than its elements when they are few.
        ; An axis is (LENGTH . STEPS), STEPS each state's stride along it.
        ; An axis of length 1 is dropped.  Two axes next to each other are
        ; one when, for every state, a step along the outer is the inner's
        ; whole length: so a number stretched over a tensor, every stride 0,
        ; is one run with it.  Both keep the elements in row-major order.
        ; With FREE the order is the caller's to give up, and the longest
        ; axis is made the run: a row added to each of 13 rows of 2 is 2
        ; runs of 13.
        (def axes-on (fn (_ n steps more) (match ((int= n 1) more) (#t (pair (pair n steps) more)))))
        (def axes-of
          (fn (go ext strs)
            (match ((null? ext) ())
                   (#t (axes-on (first ext) (map1 first strs) (go (rest ext) (map1 rest strs)))))))
        ; Whether each of XS is N of the step beside it in YS.
        (def steps-of?
          (fn (go xs n ys)
            (match ((null? xs) #t) ((int= (first xs) (int* n (first ys))) (go (rest xs) n (rest ys))) (#t #f))))
        (def join (fn (_ a b r) (pair (pair (int* (first a) (first b)) (rest b)) (rest r))))
        (def joined-on
          (fn (_ a r) (match ((steps-of? (rest a) (first (first r)) (rest (first r))) (join a (first r) r)) (#t (pair a r)))))
        (def joined
          (fn (go axes)
            (match ((null? axes) axes) ((null? (rest axes)) axes) (#t (joined-on (first axes) (go (rest axes)))))))
        ; AXES with its longest last.
        (def most
          (fn (go l m)
            (match ((null? l) m) ((int< (first m) (first (first l))) (go (rest l) (first l))) (#t (go (rest l) m)))))
        (def without (fn (go l x) (match ((eq? (first l) x) (rest l)) (#t (pair (first l) (go (rest l) x))))))
        (def last-of (fn (go l) (match ((null? (rest l)) (first l)) (#t (go (rest l))))))
        (def longest-last-of (fn (_ axes m) (match ((eq? m (last-of axes)) axes) (#t (rev (pair m (rev (without axes m) ())) ())))))
        (def longest-last (fn (_ axes) (longest-last-of axes (most (rest axes) (first axes)))))
        ; The runs of the axes LEFT from the offsets OFFS: the last axis is
        ; the run, and each one before it is stepped along.
        (def walk-along
          (fn (go walk each inner offs n steps j)
            (match
              ((int< j n) (do (walk each inner offs) (go walk each inner (map2 int+ offs steps) n steps (int+ j 1))))
              (#t ()))))
        (def walk
          (fn (walk each left offs)
            (match
              ((null? (rest left)) (each offs (rest (first left)) (first (first left))))
              (#t (walk-along walk each (rest left) offs (first (first left)) (rest (first left)) 0)))))
        (def runs-of
          (fn (_ sts each free axes)
            (match
              ((null? axes) (each (map1 off-of sts) (each-as sts 0) 1))
              ((null? (rest axes)) (walk each axes (map1 off-of sts)))
              (free (walk each (longest-last axes) (map1 off-of sts)))
              (#t (walk each axes (map1 off-of sts))))))
        (def runs
          (fn (_ sts ext each free)
            (match
              ((int= (size-of ext) 0) ())
              ((every contig? sts) (each (map1 off-of sts) (each-as sts 1) (size-of ext)))
              (#t (runs-of sts each free (joined (axes-of ext (map1 str-of sts))))))))
        ; Each state's (ADDRESS . WIDTH), and a run's addresses and strides
        ; stored in the scratch S at the operands' slots.
        (def bases-of
          (fn (go sts)
            (match ((null? sts) ())
                   (#t (pair (pair (base (first sts)) (width (enc-of (first sts)))) (go (rest sts)))))))
        (def slot!
          (fn (_ s slot b off stride)
            (set-word! s (first slot) (int+ (first b) (int* (rest b) off)))
            (set-word! s (rest slot) stride)))
        (def slots!
          (fn (go s slots bases offs strides)
            (match
              ((null? slots) ())
              (#t (do (slot! s (first slots) (first bases) (first offs) (first strides))
                      (go s (rest slots) (rest bases) (rest offs) (rest strides)))))))
        ; FREE says the elements may be met in any order: no state shares
        ; another's bytes and nothing is added up along the way.
        (def apply-runs
          (fn (_ name s sts slots ext free)
            (def bases (bases-of sts))
            (runs sts ext
              (fn (_ offs strides cnt)
                (slots! s slots bases offs strides)
                (set-word! s 6 cnt)
                (set-word! s 7 0)
                (drive name s))
              free)))
        ; One contiguous state is one run, written to the scratch here with
        ; no list made for it.
        (def apply-one
          (fn (_ name s st slot n)
            (match
              ((int= n 0) ())
              (#t (do (set-word! s (first slot) (addr st))
                      (set-word! s (rest slot) 1)
                      (set-word! s 6 n)
                      (set-word! s 7 0)
                      (drive name s))))))
        (def apply-kernel
          (fn (_ name s sts slots ext free)
            (match
              ((null? (rest sts))
                (match
                  ((contig? (first sts)) (apply-one name s (first sts) (first slots) (size-of ext)))
                  (#t (apply-runs name s sts slots ext free))))
              (#t (apply-runs name s sts slots ext free)))))
        ; The operands' slots, made once.
        (def slot-a (pair 0 3))
        (def slot-b (pair 1 4))
        (def slot-o (pair 2 5))
        (def slots-o (list slot-o))
        (def slots-a (list slot-a))
        (def slots-ao (list slot-a slot-o))
        (def slots-abo (list slot-a slot-b slot-o))
        (def slots-bao (list slot-b slot-a slot-o))
        ; A kernel's name, made once and kept as (A B NAME): A-B for the
        ; kernel B of the encoding A, and A->B for the cast from A to B.  No
        ; kernel is named as an encoding is, so one list holds both.
        (def knames (pair () ()))
        (def kname-in
          (fn (go l a b)
            (match
              ((null? l) ())
              ((eq? (first (first l)) a)
                (match ((eq? (first (rest (first l))) b) (first (rest (rest (first l))))) (#t (go (rest l) a b))))
              (#t (go (rest l) a b)))))
        (def kname-new
          (fn (_ a b between)
            (def made (str->sym (Str8 append (symbol->str a) between (symbol->str b))))
            (%set-first! knames (pair (list a b made) (first knames)))
            made))
        (def kname-or (fn (_ k a b between) (match ((null? k) (kname-new a b between)) (#t k))))
        (def kname (fn (_ enc which) (kname-or (kname-in (first knames) enc which) enc which "-")))
        (def cast-name (fn (_ src dst) (kname-or (kname-in (first knames) src dst) src dst "->")))
        ; --- broadcasting
        (def broadcast-on
          (fn (go ea eb ra rb acc)
            (match
              ((null? ra) (match ((null? rb) acc) (#t (go ea eb ra (rest rb) (pair (first rb) acc)))))
              ((null? rb) (go ea eb (rest ra) rb (pair (first ra) acc)))
              ((int= (first ra) (first rb)) (go ea eb (rest ra) (rest rb) (pair (first ra) acc)))
              ((int= (first ra) 1) (go ea eb (rest ra) (rest rb) (pair (first rb) acc)))
              ((int= (first rb) 1) (go ea eb (rest ra) (rest rb) (pair (first ra) acc)))
              (#t (Err raise (lit value) "Tensor: the extents do not broadcast" (list ea eb))))))
        (def broadcast (fn (_ ea eb) (match ((same ea eb) ea) (#t (broadcast-on ea eb (rev ea ()) (rev eb ()) ())))))
        ; ST as a view of extent EXT: missing leading axes and stretched ones
        ; step 0.  A state of that extent is its own view.
        (def stretched
          (fn (go i pad ext es ss)
            (match
              ((null? ext) ())
              ((int< i pad) (pair 0 (go (int+ i 1) pad (rest ext) es ss)))
              (#t (pair (match ((int= (first es) 1) (match ((int= (first ext) 1) (first ss)) (#t 0))) (#t (first ss)))
                        (go (int+ i 1) pad (rest ext) (rest es) (rest ss)))))))
        (def stretch
          (fn (_ st ext)
            (match
              ((same ext (ext-of st)) st)
              (#t (view st ext
                    (stretched 0 (int- (len ext 0) (len (ext-of st) 0)) ext (ext-of st) (str-of st))
                    (off-of st))))))
        ; --- operations
        (def fill!
          (fn (_ st x)
            (def s (str-make 256))
            (def enc (enc-of st))
            (match
              ((real? enc) (fset (ptr->int (str->ptr s)) 17 (bits x)))
              ((eq? enc c128)
                (do (fset (ptr->int (str->ptr s)) 16 (bits (re-of x))) (fset (ptr->int (str->ptr s)) 17 (bits (im-of x)))))
              (#t (set-word! s 14 (int-of x))))
            (apply-kernel (kname enc (lit fill)) s (list st) slots-o (ext-of st) #t)
            st))
        (def convert
          (fn (_ st enc)
            (match
              ((eq? enc c128) ())
              ((eq? (enc-of st) c128)
                (Err raise (lit value) "Tensor: a c128 tensor has no real copy; take its real or imaginary part" enc))
              (#t ()))
            (def out (new enc (ext-of st)))
            (match
              ((eq? enc (enc-of st))
                (match
                  ((contig? st)
                    (mem-copy (str->ptr (data-of out)) (int->ptr (addr st)) (int* (width enc) (size-of (ext-of st)))))
                  (#t (apply-kernel (kname enc (lit copy)) (str-make 256) (list st out) slots-ao (ext-of st) #t))))
              (#t (apply-kernel (cast-name (enc-of st) enc) (str-make 256) (list st out) slots-ao (ext-of st) #t)))
            out))
        ; A number as a rank-0 state, in the encoding an operation with ENC needs.
        (def scalar-enc
          (fn (_ x enc)
            (match ((cx? x) c128)
                   ((eq? enc (lit i64)) (match ((type? x int-t) enc) (#t f64)))
                   ((eq? enc f32) f32)
                   (#t f64))))
        (def scalar-of (fn (_ x e st) ((put e) (addr st) 0 x) st))
        (def scalar (fn (_ x enc) (scalar-of x (scalar-enc x enc) (new (scalar-enc x enc) ()))))
        ; OTHER as a state beside A, and a state in the encoding ENC.
        (def beside (fn (_ a other) (match ((pair? other) other) (#t (scalar other (enc-of a))))))
        (def as-enc (fn (_ st enc) (match ((eq? (enc-of st) enc) st) (#t (convert st enc)))))
        ; The encoding of WHICH of two operands: c128 wins, then f64, then f32.
        (def zip-enc
          (fn (_ ea eb which)
            (match ((eq? ea c128) c128) ((eq? eb c128) c128)
                   ((eq? ea f64) f64) ((eq? eb f64) f64)
                   ((eq? ea f32) f32) ((eq? eb f32) f32)
                   ((eq? which (lit div)) f64)
                   (#t (lit i64)))))
        ; Kernel NAME over A and B broadcast to EXT, into OUT, which it answers.
        (def into
          (fn (_ name a b ext out slots)
            (apply-kernel name (str-make 256) (list (stretch a ext) (stretch b ext) out) slots ext #t)
            out))
        (def zip-as
          (fn (_ which enc a b)
            (def ext (broadcast (ext-of a) (ext-of b)))
            (into (kname enc which) a b ext (new enc ext) slots-abo)))
        (def zip
          (fn (_ which a other)
            (def b (beside a other))
            (def enc (zip-enc (enc-of a) (enc-of b) which))
            (match
              ((eq? enc c128)
                (match ((eq? which (lit min)) (Err raise (lit value) "Tensor: complex numbers have no order" which))
                       ((eq? which (lit max)) (Err raise (lit value) "Tensor: complex numbers have no order" which))
                       (#t ())))
              (#t ()))
            (zip-as which enc (as-enc a enc) (as-enc b enc))))
        ; WHICH of A against OTHER, element by element: an f64 state of 1s
        ; and 0s.  With SWAP the operands change sides, so greater is less
        ; swapped and at-least is at-most swapped.
        (def compare-enc
          (fn (_ ea eb)
            (match ((eq? ea f64) f64) ((eq? eb f64) f64) ((eq? ea f32) f32) ((eq? eb f32) f32) (#t (lit i64)))))
        (def compare-as
          (fn (_ which enc a b swap)
            (def ext (broadcast (ext-of a) (ext-of b)))
            (into (kname enc which) a b ext (new f64 ext) (match (swap slots-bao) (#t slots-abo)))))
        (def compare
          (fn (_ which a other swap)
            (def b (beside a other))
            (match
              ((eq? (enc-of a) c128) (Err raise (lit value) "Tensor: complex numbers are not compared" which))
              ((eq? (enc-of b) c128) (Err raise (lit value) "Tensor: complex numbers are not compared" which))
              (#t ()))
            (def enc (compare-enc (enc-of a) (enc-of b)))
            (compare-as which enc (as-enc a enc) (as-enc b enc) swap)))
        (def reduce-none
          (fn (_ which enc)
            (match
              ((eq? which (lit sum))
                (match ((real? enc) (float-of 0)) ((eq? enc c128) (make-complex (float-of 0) (float-of 0))) (#t 0)))
              (#t (Err raise (lit value) "Tensor: no least or greatest of no elements" ())))))
        (def reduce-over
          (fn (_ which st enc)
            (def s (str-make 256))
            (def init (match ((eq? which (lit sum)) 0) (#t ((get enc) (base st) (off-of st)))))
            (match
              ((real? enc) (fset (ptr->int (str->ptr s)) 16 (bits init)))
              ((eq? enc c128) (do (fset (ptr->int (str->ptr s)) 16 (bits 0)) (fset (ptr->int (str->ptr s)) 17 (bits 0))))
              (#t (set-word! s 13 init)))
            (apply-kernel (kname enc which) s (list st) slots-a (ext-of st) #f)
            (match
              ((real? enc) (type-make-instance float (fget (ptr->int (str->ptr s)) 16)))
              ((eq? enc c128)
                (make-complex (type-make-instance float (fget (ptr->int (str->ptr s)) 16))
                              (type-make-instance float (fget (ptr->int (str->ptr s)) 17))))
              (#t (ptr-ref-word (str->ptr s) (int* 13 %word-size))))))
        (def reduce
          (fn (_ which st)
            (match
              ((eq? which (lit sum)) ())
              ((eq? (enc-of st) c128) (Err raise (lit value) "Tensor: complex numbers have no order" which))
              (#t ()))
            (match
              ((int= (size-of (ext-of st)) 0) (reduce-none which (enc-of st)))
              (#t (reduce-over which st (enc-of st))))))
        ; SRC broadcast into DST, an f64 state, converted from f32 or i64 if it is one.
        (def assign!
          (fn (_ dst src)
            (apply-kernel
              (match ((eq? (enc-of src) f64) (kname f64 (lit copy))) (#t (cast-name (enc-of src) f64)))
              (str-make 256) (list (stretch src (ext-of dst)) dst) slots-ao (ext-of dst) #f)
            dst))
        ; --- from nested lists, with no dispatch an element
        ; A vector's elements as a list.  A list is asked nothing: a vector
        ; is neither a pair nor ().
        (def items (fn (_ x) (match ((pair? x) x) ((null? x) x) ((Vector vector? x) (Vector ->list x)) (#t x))))
        (def number? (fn (_ x) (match ((type? x int-t) #t) (#t (type? x float)))))
        ; The extent the nesting gives, read down the first elements.
        (def shape-of
          (fn (_ shape x) (match ((pair? x) (pair (len x 0) (shape (first x)))) ((null? x) (list 0)) (#t ()))))
        (def shape (fn (shape x) (match ((number? x) ()) (#t (shape-of shape (items x))))))
        ; What the elements of XS are: 0 integers all, 1 a real among them,
        ; 2 a complex number among them.
        (def kind-real (fn (_ k) (match ((int< k 1) 1) (#t k))))
        (def kind-within
          (fn (_ kind x k) (match ((pair? x) (kind x k)) ((null? x) k) ((cx? x) 2) (#t (kind-real k)))))
        (def kind-with
          (fn (_ kind x k)
            (match ((type? x int-t) k) ((type? x float) (kind-real k)) (#t (kind-within kind (items x) k)))))
        (def kind
          (fn (kind xs k)
            (match ((null? xs) k) ((int= k 2) 2) (#t (kind (rest xs) (kind-with kind (first xs) k))))))
        (def differ
          (fn (_ x) (Err raise (lit value) "Tensor from: the lists at one depth differ in length" x)))
        ; The siblings XS, each of extent EXT, stored from element I: the
        ; element after the last stored.  ROW, when not (), stores a list of
        ; elements itself.
        (def lay-within
          (fn (_ lay x ext i put a row)
            (match ((null? row) (lay x (rest ext) i put a row))
                   ((null? (rest ext)) (row x i put a))
                   (#t (lay x (rest ext) i put a row)))))
        (def lay-one
          (fn (_ lay x ext i put a row)
            (match
              ((null? ext) (match ((pair? x) (differ x)) ((null? x) (differ x)) (#t (do (put a i x) (int+ i 1)))))
              ((pair? x) (match ((int= (len x 0) (first ext)) (lay-within lay x ext i put a row)) (#t (differ x))))
              ((null? x) (match ((int= (first ext) 0) (lay-within lay x ext i put a row)) (#t (differ x))))
              (#t (differ x)))))
        (def lay
          (fn (lay xs ext i put a row)
            (match
              ((null? xs) i)
              (#t (lay (rest xs) ext
                    (lay-one lay (match ((number? (first xs)) (first xs)) (#t (items (first xs)))) ext i put a row)
                    put a row)))))
        ; An f64 tensor's row: a Float's double is stored as it is, and any
        ; other element goes the way lay takes it.
        (def reals
          (fn (go xs i put a)
            (match
              ((null? xs) i)
              ((type? (first xs) float) (do (fset a i (first (first xs))) (go (rest xs) (int+ i 1) put a)))
              (#t (go (rest xs) (lay (list (first xs)) () i put a ()) put a)))))
        ; The state holding the numbers of X; ENC () reads the encoding off them.
        (def kind-enc
          (fn (_ k)
            (match ((int= k 2) c128)
                   ((int= k 0) (match ((int= %word-size 8) (lit i64)) (#t f64)))
                   (#t f64))))
        (def from
          (fn (_ x enc)
            (def st (new (match ((null? enc) (kind-enc (kind (list x) 0))) (#t enc)) (shape x)))
            (lay (list x) (ext-of st) 0 (put (enc-of st)) (addr st) (match ((eq? (enc-of st) f64) reals) (#t ())))
            st))
        (Vector of size-of row-major contig? new get put zip reduce fill! convert view index addr drive bits
          broadcast assign! base compare from)))

    ; --- the lanes ----------------------------------------------------------
    ; As x/num/frequency's: what the pure kernels allocate is owed in objects
    ; and the heap collected once the debt passes %window.  A pure step
    ; makes %step-cost objects (arm64's first, armv7's second) and a run's
    ; dispatch %run-cost: a Matrix of 13 rows times a number, one run,
    ; makes 3,415 from the send to the result (arm64, kernels compiled).
    ; A kernel compiles once it has run %jit-after pure steps, about as
    ; long as compiling it takes.
    (%window 4400000)
    (%step-cost (if (int= %word-size 8) 280 2200))
    (%run-cost 3400)
    (%jit-after 50000)
    (%debt-cell (pair 0 ()))
    ; Each kernel's lane: (NAME COMPILED? FN STEPS TRIED?).
    (%lanes-cell (pair () ()))

    (method %lane-new (self name)
      (let ((e (list name #f (word-form-pure (self %form-of name)) 0 #f)))
        (%set-first! (self %lanes-cell) (pair e (first (self %lanes-cell))))
        e))

    (method %lane (self name)
      (let ((e (Assoc entry name (first (self %lanes-cell)))))
        (if (null? e) (self %lane-new name) e)))

    ; Build kernel NAME's compiled version once, through Compiled, which
    ; installs it in the lane only when the check agrees, and puts the pure
    ; one back before a state image is written.
    (method %jit (self name)
      (let ((e (self %lane name)))
        (if (List ref 4 e) ()
          (let ((pure (List ref 2 e)) (form (self %form-of name)) (check (self %check-of name)))
            (%set-first! (List drop 4 e) #t)
            (Compiled make-on-demand (str->sym (Str8 append "tensor-" (symbol->str name))) pure
              (fn (_)
                (import x/tool/word-form-jit)
                (first ((prim-ref (lit word-form) (lit jit-make)) (list form)
                        (fn (_ engine) (check (first engine))))))
              (fn (_ v)
                (%set-first! (List drop 1 e) (not (eq? v pure)))
                (%set-first! (List drop 2 e) v)))))
        name))

    ; --- kernels from other modules --------------------------------------
    ; A module built on Tensor, x/num/matrix, registers its own kernels
    ; here and runs them on the same lanes: (NAME FORM CHECK), FORM the
    ; word form and CHECK (fn (_ compiled) -> BOOL), true when the compiled
    ; kernel writes what the pure one does.  A kernel keeps the lane's
    ; convention: BUDGET in scratch word 8, answering 1 when its run is
    ; done and 0 when the budget is spent.
    (%registered-cell (pair () ()))
    (method %register! (self name form check)
      (if (null? (Assoc entry name (first (self %registered-cell))))
        (%set-first! (self %registered-cell) (pair (list name form check) (first (self %registered-cell))))
        ())
      name)
    (method %form-of (self name)
      (let ((e (Assoc entry name (first (self %registered-cell)))))
        (if (null? e) (self %form name) (List ref 1 e))))
    (method %check-of (self name)
      (let ((e (Assoc entry name (first (self %registered-cell)))))
        (if (null? e) (fn (_ compiled) (Tensor %agrees? name compiled)) (List ref 2 e))))

    ; STEPS more of kernel NAME's work, done by a loop standing in for its
    ; pure form; the kernel compiles at the count it would have in its lane.
    (method %lane-credit! (self name steps)
      (let ((e (self %lane name)))
        (let ((t (int+ (List ref 3 e) steps)))
          (%set-first! (List drop 3 e) t)
          (if (int< t (self %jit-after)) () (self %jit name)))))

    ; --- gather's kernel ------------------------------------------------------
    ; Entries copied a machine word at a time: the source's address in word
    ; 0, the packed indexes' in word 1, the output's in word 2, an entry's
    ; length in words in word 3, the count of indexes in word 4, the index
    ; reached in word 6, the word reached within its entry in word 7 and the
    ; budget in word 8.  The indexes are %pack-indexes': resolved and in
    ; range.  It runs only once compiled; until then gather copies each
    ; entry itself, which costs less than this form run pure.
    (%gather-form
      (lit (fn (self s)
             (match
               ((= (%mem-ref s 8) 0) 0)
               ((< (%mem-ref s 7) (%mem-ref s 3))
                 (do (%mem-set-at! (%mem-ref s 2) (+ (* (%mem-ref s 6) (%mem-ref s 3)) (%mem-ref s 7))
                       (%mem-ref-at (%mem-ref s 0)
                         (+ (* (%mem-ref-at (%mem-ref s 1) (%mem-ref s 6)) (%mem-ref s 3)) (%mem-ref s 7))))
                     (%mem-set! s 7 (+ (%mem-ref s 7) 1))
                     (%mem-set! s 8 (- (%mem-ref s 8) 1))
                     (self s)))
               ((< (+ (%mem-ref s 6) 1) (%mem-ref s 4))
                 (do (%mem-set! s 6 (+ (%mem-ref s 6) 1))
                     (%mem-set! s 7 0)
                     (%mem-set! s 8 (- (%mem-ref s 8) 1))
                     (self s)))
               (#t 1)))))

    ; The output after KERN has gathered five entries of two words from four.
    (method %gather-check-run (self kern)
      (let ((src (str-make (int* 8 %word-size))) (idx (str-make (int* 5 %word-size)))
            (out (str-make (int* 10 %word-size))) (s (str-make 256)))
        (let ((w (fn (_ b i v) (ptr-set-word! (str->ptr b) (int* i %word-size) v))))
          (def fill (fn (go b i xs) (if (null? xs) () (do (w b i (first xs)) (go b (int+ i 1) (rest xs))))))
          (fill src 0 (list 11 12 21 22 31 32 41 42))
          (fill idx 0 (list 3 0 3 1 1))
          (fill out 0 (list 0 0 0 0 0 0 0 0 0 0))
          (fill s 0 (list (ptr->int (str->ptr src)) (ptr->int (str->ptr idx)) (ptr->int (str->ptr out))
                          2 5 0 0 0 1073741823))
          (kern (ptr->int (str->ptr s)))
          ; src and idx are held to here, so their addresses stayed good
          (do src idx out))))

    ; Whether the compiled kernel writes the words the pure one does.
    (method %gather-agrees? (self compiled)
      (let ((a (self %gather-check-run (word-form-pure (self %gather-form))))
            (b (self %gather-check-run compiled)))
        (int= (mem-cmp (str->ptr a) (str->ptr b) (int* 10 %word-size)) 0)))

    ; --- the check of gather's indexes ----------------------------------------
    ; Packed indexes resolved and checked where they lie: the indexes'
    ; address in word 0, their count in word 1, the axis's length in word
    ; 2, the index reached in word 5 and the budget in word 8.  A negative
    ; index has the length added.  At one outside the axis word 13 is set
    ; to 1 and the kernel stops, word 5 naming it.  It runs only once
    ; compiled; until then %pack-indexes checks each index itself.
    (%gather-check-form
      (lit (fn (self s)
             (match
               ((= (%mem-ref s 8) 0) 0)
               ((= (%mem-ref s 13) 1) 1)
               ((< (%mem-ref s 5) (%mem-ref s 1))
                 (do (if (< (%mem-ref-at (%mem-ref s 0) (%mem-ref s 5)) 0)
                       (%mem-set-at! (%mem-ref s 0) (%mem-ref s 5)
                         (+ (%mem-ref-at (%mem-ref s 0) (%mem-ref s 5)) (%mem-ref s 2)))
                       0)
                     (if (< (%mem-ref-at (%mem-ref s 0) (%mem-ref s 5)) 0)
                       (%mem-set! s 13 1)
                       (if (< (%mem-ref-at (%mem-ref s 0) (%mem-ref s 5)) (%mem-ref s 2))
                         (%mem-set! s 5 (+ (%mem-ref s 5) 1))
                         (%mem-set! s 13 1)))
                     (%mem-set! s 8 (- (%mem-ref s 8) 1))
                     (self s)))
               (#t 1)))))

    ; A scratch for the check kernel over the N words of BUF and an axis
    ; of ENTRIES.
    (method %gather-check-scratch (self buf n entries)
      (let ((s (str-make 256)))
        (def fill
          (fn (go i xs)
            (if (null? xs) () (do (ptr-set-word! (str->ptr s) (int* i %word-size) (first xs)) (go (int+ i 1) (rest xs))))))
        (fill 0 (list (ptr->int (str->ptr buf)) n entries 0 0 0 0 0 1073741823 0 0 0 0 0))
        s))

    ; (BUF . SCRATCH) after KERN has checked XS along an axis of three.
    (method %gather-check-try (self kern xs)
      (let ((buf (str-make (int* 5 %word-size))))
        (def fill
          (fn (go i xs)
            (if (null? xs) () (do (ptr-set-word! (str->ptr buf) (int* i %word-size) (first xs)) (go (int+ i 1) (rest xs))))))
        (fill 0 xs)
        (let ((s (self %gather-check-scratch buf 5 3)))
          (kern (ptr->int (str->ptr s)))
          (pair buf s))))

    ; Whether the compiled check leaves the indexes, the index reached and
    ; the refusal the pure one does, for indexes within the axis and for
    ; one beyond each end.
    (method %gather-check-agrees? (self compiled)
      (let ((pure (word-form-pure (self %gather-check-form))))
        (List all?
          (fn (_ xs)
            (let ((a (Tensor %gather-check-try pure xs)) (b (Tensor %gather-check-try compiled xs)))
              (let ((word (fn (_ r k) (ptr-ref-word (str->ptr (rest r)) (int* k %word-size)))))
                (if (int= (mem-cmp (str->ptr (first a)) (str->ptr (first b)) (int* 5 %word-size)) 0)
                  (if (int= (word a 5) (word b 5)) (int= (word a 13) (word b 13)) #f)
                  #f))))
          (lit ((2 -1 0 -3 1) (1 0 3 0 0) (0 -4 1 2 0))))))

    ; INDEXES along an axis of ENTRIES as machine words in a string, each
    ; resolved from the end where negative and refused where outside the
    ; axis: (WORDS . COUNT).  Once the check kernel has compiled the
    ; indexes are packed as they come and it resolves and checks them;
    ; the first refusal in the list's order is the one raised either way.
    (method %pack-indexes (self indexes entries)
      (let ((n (List length indexes)) (integer (type-of 0)))
        (let ((buf (str-make (int* (if (int< n 1) 1 n) %word-size))))
          (let ((p (str->ptr buf)))
            (if (List ref 1 (Tensor %lane (lit gather-check)))
              ; (K . REST): the integers before the first index that is none
              (let ((packed ((fn (go l k)
                               (if (null? l) (pair k l)
                                 (if (type? (first l) integer)
                                   (do (ptr-set-word! p (int* k %word-size) (first l)) (go (rest l) (int+ k 1)))
                                   (pair k l))))
                             indexes 0)))
                (let ((s (Tensor %gather-check-scratch buf (first packed) entries)))
                  (if (int< 0 (first packed)) ((obj-ref (Tensor %fast) 14) (lit gather-check) s) ())
                  (if (int= (ptr-ref-word (str->ptr s) (int* 13 %word-size)) 1)
                    (Err raise (lit value) "Tensor gather: no such index along the first axis"
                      (List ref (ptr-ref-word (str->ptr s) (int* 5 %word-size)) indexes))
                    ())
                  (if (null? (rest packed)) ()
                    (Err raise (lit type) "Tensor gather: an index is an integer" (first (rest packed))))))
              (do
                ((fn (go l k)
                   (if (null? l) ()
                     (let ((i (first l)))
                       (if (type? i integer) () (Err raise (lit type) "Tensor gather: an index is an integer" i))
                       (let ((r (if (int< i 0) (int+ entries i) i)))
                         (if (if (int< r 0) #t (not (int< r entries)))
                           (Err raise (lit value) "Tensor gather: no such index along the first axis" i) ())
                         (ptr-set-word! p (int* k %word-size) r)
                         (go (rest l) (int+ k 1))))))
                 indexes 0)
                (Tensor %lane-credit! (lit gather-check) n)))
            (pair buf n)))))

    ; ROWS packed as %pack-indexes packs them, unchecked: for a caller whose
    ; rows are whole numbers within the axis by the way it made them.
    (method %pack-rows (self rows)
      (let ((n (List length rows)))
        (let ((buf (str-make (int* (if (int< n 1) 1 n) %word-size))))
          (let ((p (str->ptr buf)))
            ((fn (go l k)
               (if (null? l) ()
                 (do (ptr-set-word! p k (first l)) (go (rest l) (int+ k %word-size)))))
             rows 0)
            (pair buf n)))))

    ; The rows PACKED holds, as a list.
    (method %unpack-rows (self packed)
      (let ((p (str->ptr (first packed))))
        ((fn (go k acc)
           (if (int< k 0) acc
             (go (int- k 1) (pair (ptr-ref-word p (int* k %word-size)) acc))))
         (int- (rest packed) 1) ())))

    ; --- the order kernel -----------------------------------------------------
    ; The places of a run of doubles in the order of their values, least
    ; first, places of equal values in their own order: a merge sort of
    ; the places, from runs of one upward, between two buffers of words.
    ; The doubles' address is in word 0, the buffer read in word 1 and the
    ; one written in word 2, the count in word 3 and the length of a sorted
    ; run in word 4.  Word 5 counts a first walk that writes each place
    ; into the buffer read and sets word 13 to 1 at a NaN, which has no
    ; order, and the kernel stops there.  In a merge the left run is read
    ; at word 6 up to word 10, the right at word 7 up to word 11, and word
    ; 9 is the place written; word 12 holds a buffer while the two change
    ; over.  The budget is word 8.  When it answers 1 the order is in the
    ; buffer word 2 names.  It runs only once compiled.
    (%order-form
      (let ((at (fn (_ k) (list (lit f-ref) (lit (%mem-ref s 0)) (list (lit %mem-ref-at) (lit (%mem-ref s 1)) k))))
            (take (fn (_ k)
                    (list (lit do)
                      (list (lit %mem-set-at!) (lit (%mem-ref s 2)) (lit (%mem-ref s 9))
                            (list (lit %mem-ref-at) (lit (%mem-ref s 1)) (list (lit %mem-ref) (lit s) k)))
                      (list (lit %mem-set!) (lit s) k (list (lit +) (list (lit %mem-ref) (lit s) k) 1)))))
            (spend (lit (%mem-set! s 8 (- (%mem-ref s 8) 1)))))
        (list (lit fn) (lit (self s))
          (list (lit match)
            (lit ((= (%mem-ref s 8) 0) 0))
            (list (lit (< (%mem-ref s 5) (%mem-ref s 3)))
              (list (lit do)
                (lit (%mem-set-at! (%mem-ref s 1) (%mem-ref s 5) (%mem-ref s 5)))
                (lit (if (f= (f-ref (%mem-ref s 0) (%mem-ref s 5)) (f-ref (%mem-ref s 0) (%mem-ref s 5)))
                       0 (%mem-set! s 13 1)))
                (lit (%mem-set! s 5 (+ (%mem-ref s 5) 1)))
                spend
                (lit (self s))))
            (lit ((= (%mem-ref s 13) 1) 1))
            (list (lit (< (%mem-ref s 9) (%mem-ref s 11)))
              (list (lit do)
                (list (lit if) (lit (< (%mem-ref s 6) (%mem-ref s 10)))
                  (list (lit if) (lit (< (%mem-ref s 7) (%mem-ref s 11)))
                    (list (lit if) (list (lit f<) (at (lit (%mem-ref s 7))) (at (lit (%mem-ref s 6))))
                      (take 7) (take 6))
                    (take 6))
                  (take 7))
                (lit (%mem-set! s 9 (+ (%mem-ref s 9) 1)))
                spend
                (lit (self s))))
            (list (lit (< (%mem-ref s 11) (%mem-ref s 3)))
              (list (lit do)
                (lit (%mem-set! s 6 (%mem-ref s 11)))
                (lit (%mem-set! s 9 (%mem-ref s 11)))
                (lit (%mem-set! s 10 (if (< (+ (%mem-ref s 11) (%mem-ref s 4)) (%mem-ref s 3))
                                       (+ (%mem-ref s 11) (%mem-ref s 4)) (%mem-ref s 3))))
                (lit (%mem-set! s 7 (%mem-ref s 10)))
                (lit (%mem-set! s 11 (if (< (+ (%mem-ref s 10) (%mem-ref s 4)) (%mem-ref s 3))
                                       (+ (%mem-ref s 10) (%mem-ref s 4)) (%mem-ref s 3))))
                spend
                (lit (self s))))
            (list (lit (< (* (%mem-ref s 4) 2) (%mem-ref s 3)))
              (list (lit do)
                (lit (%mem-set! s 12 (%mem-ref s 1)))
                (lit (%mem-set! s 1 (%mem-ref s 2)))
                (lit (%mem-set! s 2 (%mem-ref s 12)))
                (lit (%mem-set! s 4 (* (%mem-ref s 4) 2)))
                (lit (%mem-set! s 11 0))
                (lit (%mem-set! s 9 0))
                spend
                (lit (self s))))
            (lit (#t 1))))))

    ; A scratch for the order kernel over N doubles at ADDR, and its two
    ; buffers: (SCRATCH A B).
    (method %order-scratch (self addr n)
      (let ((a (str-make (int* n %word-size))) (b (str-make (int* n %word-size))) (s (str-make 256)))
        (def fill
          (fn (go i xs)
            (if (null? xs) () (do (ptr-set-word! (str->ptr s) (int* i %word-size) (first xs)) (go (int+ i 1) (rest xs))))))
        (fill 0 (list addr (ptr->int (str->ptr a)) (ptr->int (str->ptr b)) n 1 0 0 0 1073741823 0 0 0 0 0))
        (list s a b)))

    ; The order in the scratch SC after its kernel has run, packed as rows
    ; are; () where it met a NaN.
    (method %order-result (self sc n)
      (let ((s (str->ptr (first sc))))
        (if (int= (ptr-ref-word s (int* 13 %word-size)) 1) ()
          (pair (if (int= (ptr-ref-word s (int* 2 %word-size)) (ptr->int (str->ptr (List ref 1 sc))))
                  (List ref 1 sc) (List ref 2 sc))
                n))))

    ; Whether the compiled kernel orders eight doubles, two pairs of them
    ; equal, as the pure one does.
    (method %order-agrees? (self compiled)
      (let ((in (self %check-input (lit f64) (list 3 -2 7 0 -2 9 1 3))))
        (let ((run (fn (_ kern)
                     (let ((sc (Tensor %order-scratch (rest in) 8)))
                       (kern (ptr->int (str->ptr (first sc))))
                       (Tensor %order-result sc 8)))))
          (let ((a (run (word-form-pure (self %order-form)))) (b (run compiled)))
            ; in is held to here, so its address stayed good
            (do in (int= (mem-cmp (str->ptr (first a)) (str->ptr (first b)) (int* 8 %word-size)) 0))))))

    ; --- the runs kernel ------------------------------------------------------
    ; Where each run of equal values starts among doubles taken in an
    ; order that brings equal ones together: the doubles' address in word
    ; 0, the order's in word 1, the buffer the starts are written to in
    ; word 2, the count in word 3, the place reached in word 5, from 1,
    ; and the number of runs in word 6, from 1 with a 0 already written for
    ; the first.  The budget is word 8.  It runs only once compiled.
    (%runs-form
      (lit (fn (self s)
             (match
               ((= (%mem-ref s 8) 0) 0)
               ((< (%mem-ref s 5) (%mem-ref s 3))
                 (do (if (f= (f-ref (%mem-ref s 0) (%mem-ref-at (%mem-ref s 1) (%mem-ref s 5)))
                             (f-ref (%mem-ref s 0) (%mem-ref-at (%mem-ref s 1) (- (%mem-ref s 5) 1))))
                       0
                       (do (%mem-set-at! (%mem-ref s 2) (%mem-ref s 6) (%mem-ref s 5))
                           (%mem-set! s 6 (+ (%mem-ref s 6) 1))))
                     (%mem-set! s 5 (+ (%mem-ref s 5) 1))
                     (%mem-set! s 8 (- (%mem-ref s 8) 1))
                     (self s)))
               (#t 1)))))

    ; (STARTS . SCRATCH) for the runs kernel over N doubles at ADDR taken
    ; in the order of the words at ORDER.  After it has run, the scratch's
    ; word 6 is the number of runs.
    (method %runs-scratch (self addr order n)
      (let ((out (str-make (int* n %word-size))) (s (str-make 256)))
        (def fill
          (fn (go i xs)
            (if (null? xs) () (do (ptr-set-word! (str->ptr s) (int* i %word-size) (first xs)) (go (int+ i 1) (rest xs))))))
        (ptr-set-word! (str->ptr out) 0 0)
        (fill 0 (list addr order (ptr->int (str->ptr out)) n 0 1 1 0 1073741823))
        (pair out s)))

    ; Whether the compiled kernel finds the runs of eight doubles in their
    ; order, two pairs of them equal, that the pure one does.
    (method %runs-agrees? (self compiled)
      (let ((in (self %check-input (lit f64) (list 3 -2 7 0 -2 9 1 3))) (order (str-make (int* 8 %word-size))))
        (def fill
          (fn (go i xs)
            (if (null? xs) () (do (ptr-set-word! (str->ptr order) (int* i %word-size) (first xs)) (go (int+ i 1) (rest xs))))))
        (fill 0 (list 1 4 3 6 0 7 2 5))
        (let ((run (fn (_ kern)
                     (let ((r (Tensor %runs-scratch (rest in) (ptr->int (str->ptr order)) 8)))
                       (kern (ptr->int (str->ptr (rest r))))
                       r)))
              (runs (fn (_ r) (ptr-ref-word (str->ptr (rest r)) (int* 6 %word-size)))))
          (let ((a (run (word-form-pure (self %runs-form)))) (b (run compiled)))
            ; in and order are held to here, so their addresses stayed good
            (do in order
                (if (int= (runs a) (runs b))
                  (int= (mem-cmp (str->ptr (first a)) (str->ptr (first b)) (int* (runs a) %word-size)) 0)
                  #f))))))

    ; --- the run ids kernel ---------------------------------------------------
    ; Each place's run, numbered in the order the runs come: the order's
    ; address in word 0, the runs kernel's starts in word 1, the buffer the
    ; numbers are written to in word 2, at the places the order names, the
    ; count in word 3, the number of runs in word 4, the step reached in
    ; word 5 and the run reached in word 6.  The budget is word 8.
    (%run-ids-form
      (lit (fn (self s)
             (match
               ((= (%mem-ref s 8) 0) 0)
               ((< (%mem-ref s 5) (%mem-ref s 3))
                 (do (if (< (+ (%mem-ref s 6) 1) (%mem-ref s 4))
                       (if (= (%mem-ref-at (%mem-ref s 1) (+ (%mem-ref s 6) 1)) (%mem-ref s 5))
                         (%mem-set! s 6 (+ (%mem-ref s 6) 1))
                         0)
                       0)
                     (%mem-set-at! (%mem-ref s 2) (%mem-ref-at (%mem-ref s 0) (%mem-ref s 5)) (%mem-ref s 6))
                     (%mem-set! s 5 (+ (%mem-ref s 5) 1))
                     (%mem-set! s 8 (- (%mem-ref s 8) 1))
                     (self s)))
               (#t 1)))))

    ; (IDS . SCRATCH) for the run ids kernel: N places in the order at
    ; ORDER, M runs starting at the words at STARTS.
    (method %run-ids-scratch (self order starts n m)
      (let ((out (str-make (int* (if (int< n 1) 1 n) %word-size))) (s (str-make 256)))
        (def fill
          (fn (go i xs)
            (if (null? xs) () (do (ptr-set-word! (str->ptr s) (int* i %word-size) (first xs)) (go (int+ i 1) (rest xs))))))
        (fill 0 (list order starts (ptr->int (str->ptr out)) n m 0 0 0 1073741823))
        (pair out s)))

    ; Whether the compiled kernel numbers eight places in three runs as
    ; the pure one does.
    (method %run-ids-agrees? (self compiled)
      (let ((order (str-make (int* 8 %word-size))) (starts (str-make (int* 3 %word-size))))
        (def fill
          (fn (go buf i xs)
            (if (null? xs) () (do (ptr-set-word! (str->ptr buf) (int* i %word-size) (first xs)) (go buf (int+ i 1) (rest xs))))))
        (fill order 0 (list 1 4 3 6 0 7 2 5))
        (fill starts 0 (list 0 2 5))
        (let ((run (fn (_ kern)
                     (let ((r (Tensor %run-ids-scratch (ptr->int (str->ptr order)) (ptr->int (str->ptr starts)) 8 3)))
                       (kern (ptr->int (str->ptr (rest r))))
                       r))))
          (let ((a (run (word-form-pure (self %run-ids-form)))) (b (run compiled)))
            ; order and starts are held to here, so their addresses stayed good
            (do order starts
                (int= (mem-cmp (str->ptr (first a)) (str->ptr (first b)) (int* 8 %word-size)) 0))))))

    ; The places the run ids loop walks between collections of the heap,
    ; until its kernel has compiled.
    (%run-ids-collect-every 4096)

    ; --- the row pairs kernel -------------------------------------------------
    ; The rows of two tables that share a number, for Table join: N rows
    ; of one and then M of the other are numbered by the words at word 0,
    ; a row's number below the bound in word 18, or negative where it
    ; pairs with none.  Each row of the first is written with each row of
    ; the second that has its number, in the first's order and then the
    ; second's: the first's row to the words at word 5 and the second's to
    ; those at word 6, the count of pairs in word 12.  Word 13 is what is
    ; kept: with 1 a row of the first with no partner is written with -1
    ; for its partner, and with 2 the rows of the second with no partner
    ; follow as well, -1 before each; word 16 counts the former and word
    ; 17 the latter.  Nothing is written while word 14 is 0, so a first
    ; run counts the pairs and a second, from step 2, writes them.
    ;
    ; Word 3 holds, for each number, one more than the first row of the
    ; second with it, and word 4, for each row of the second, one more
    ; than the next row with its number; 0 is none.  Word 7 marks the
    ; numbers a row of the first has.  Word 9 is the step: 0 clears words
    ; 3 and 7, 1 chains the second's rows, 2 takes a row of the first, 3
    ; writes one partner, 4 walks the second's rows for those unmet, and
    ; 5 is done.  Word 10 is the row reached, word 11 the partner reached
    ; and word 15 the number in hand.  The budget is word 8.
    (%row-pairs-form
      (lit (fn (self s)
             (match
               ((= (%mem-ref s 8) 0) 0)
               ((= (%mem-ref s 9) 0)
                 (do (if (< 0 (%mem-ref s 10))
                       (do (%mem-set! s 10 (- (%mem-ref s 10) 1))
                           (%mem-set-at! (%mem-ref s 3) (%mem-ref s 10) 0)
                           (%mem-set-at! (%mem-ref s 7) (%mem-ref s 10) 0))
                       (do (%mem-set! s 9 1) (%mem-set! s 10 (%mem-ref s 2))))
                     (%mem-set! s 8 (- (%mem-ref s 8) 1))
                     (self s)))
               ((= (%mem-ref s 9) 1)
                 (do (if (< 0 (%mem-ref s 10))
                       (do (%mem-set! s 10 (- (%mem-ref s 10) 1))
                           (%mem-set! s 15 (%mem-ref-at (%mem-ref s 0) (+ (%mem-ref s 1) (%mem-ref s 10))))
                           (if (< (%mem-ref s 15) 0) 0
                             (do (%mem-set-at! (%mem-ref s 4) (%mem-ref s 10) (%mem-ref-at (%mem-ref s 3) (%mem-ref s 15)))
                                 (%mem-set-at! (%mem-ref s 3) (%mem-ref s 15) (+ (%mem-ref s 10) 1)))))
                       (do (%mem-set! s 9 2) (%mem-set! s 10 0)))
                     (%mem-set! s 8 (- (%mem-ref s 8) 1))
                     (self s)))
               ((= (%mem-ref s 9) 2)
                 (do (if (< (%mem-ref s 10) (%mem-ref s 1))
                       (do (%mem-set! s 15 (%mem-ref-at (%mem-ref s 0) (%mem-ref s 10)))
                           (if (< (%mem-ref s 15) 0)
                             (%mem-set! s 11 0)
                             (%mem-set! s 11 (%mem-ref-at (%mem-ref s 3) (%mem-ref s 15))))
                           (if (= (%mem-ref s 11) 0)
                             (do (if (= (%mem-ref s 13) 0) 0
                                   (do (if (= (%mem-ref s 14) 0) 0
                       (do (%mem-set-at! (%mem-ref s 5) (%mem-ref s 12) (%mem-ref s 10))
                           (%mem-set-at! (%mem-ref s 6) (%mem-ref s 12) (- 0 1))))
                     (%mem-set! s 12 (+ (%mem-ref s 12) 1))
                                     (%mem-set! s 16 (+ (%mem-ref s 16) 1))))
                                 (%mem-set! s 10 (+ (%mem-ref s 10) 1)))
                             (do (if (= (%mem-ref s 13) 2) (%mem-set-at! (%mem-ref s 7) (%mem-ref s 15) 1) 0)
                                 (%mem-set! s 9 3))))
                       (do (if (= (%mem-ref s 13) 2) (%mem-set! s 9 4) (%mem-set! s 9 5))
                           (%mem-set! s 10 0)))
                     (%mem-set! s 8 (- (%mem-ref s 8) 1))
                     (self s)))
               ((= (%mem-ref s 9) 3)
                 (do (if (= (%mem-ref s 14) 0) 0
                       (do (%mem-set-at! (%mem-ref s 5) (%mem-ref s 12) (%mem-ref s 10))
                           (%mem-set-at! (%mem-ref s 6) (%mem-ref s 12) (- (%mem-ref s 11) 1))))
                     (%mem-set! s 12 (+ (%mem-ref s 12) 1))
                     (%mem-set! s 11 (%mem-ref-at (%mem-ref s 4) (- (%mem-ref s 11) 1)))
                     (if (= (%mem-ref s 11) 0)
                       (do (%mem-set! s 9 2) (%mem-set! s 10 (+ (%mem-ref s 10) 1)))
                       0)
                     (%mem-set! s 8 (- (%mem-ref s 8) 1))
                     (self s)))
               ((= (%mem-ref s 9) 4)
                 (do (if (< (%mem-ref s 10) (%mem-ref s 2))
                       (do (%mem-set! s 15 (%mem-ref-at (%mem-ref s 0) (+ (%mem-ref s 1) (%mem-ref s 10))))
                           (if (< (%mem-ref s 15) 0)
                             (%mem-set! s 11 0)
                             (%mem-set! s 11 (%mem-ref-at (%mem-ref s 7) (%mem-ref s 15))))
                           (if (= (%mem-ref s 11) 0)
                             (do (if (= (%mem-ref s 14) 0) 0
                       (do (%mem-set-at! (%mem-ref s 5) (%mem-ref s 12) (- 0 1))
                           (%mem-set-at! (%mem-ref s 6) (%mem-ref s 12) (%mem-ref s 10))))
                     (%mem-set! s 12 (+ (%mem-ref s 12) 1))
                               (%mem-set! s 17 (+ (%mem-ref s 17) 1)))
                             0)
                           (%mem-set! s 10 (+ (%mem-ref s 10) 1)))
                       (%mem-set! s 9 5))
                     (%mem-set! s 8 (- (%mem-ref s 8) 1))
                     (self s)))
               (#t 1)))))

    ; The scratch for the row pairs kernel, its words in WORDS from word 0.
    (method %row-pairs-scratch (self words)
      (let ((s (str-make (int* 24 %word-size))))
        (def fill
          (fn (go i xs)
            (if (null? xs) () (do (ptr-set-word! (str->ptr s) (int* i %word-size) (first xs)) (go (int+ i 1) (rest xs))))))
        (fill 0 words)
        s))

    ; (LEFT RIGHT COUNT GAPS-RIGHT GAPS-LEFT) from the row pairs kernel,
    ; run by RUN, a function called with the scratch: the N + M numbers
    ; at address IDS, every one below BOUND, and KEEP as word 13 takes
    ; it.  LEFT and RIGHT are COUNT words each, a row of each table or -1,
    ; and the gaps count the -1s of each.
    (method %row-pairs-with (self run ids n m bound keep)
      (let ((w %word-size) (word (fn (_ s k) (ptr-ref-word (str->ptr s) (int* k %word-size)))))
        (let ((head (str-make (int* (int+ bound 1) w))) (met (str-make (int* (int+ bound 1) w)))
              (next (str-make (int* (int+ m 1) w))))
          (let ((s (self %row-pairs-scratch
                     (list ids n m (ptr->int (str->ptr head)) (ptr->int (str->ptr next)) 0 0 (ptr->int (str->ptr met))
                           1073741823 0 bound 0 0 keep 0 0 0 0 bound))))
            (run s)
            (let ((count (word s 12)))
              (let ((left (str-make (int* (int+ count 1) w))) (right (str-make (int* (int+ count 1) w))))
                (def put (fn (_ k v) (ptr-set-word! (str->ptr s) (int* k w) v)))
                (put 5 (ptr->int (str->ptr left))) (put 6 (ptr->int (str->ptr right)))
                (put 8 1073741823) (put 9 2) (put 10 0) (put 12 0) (put 14 1) (put 16 0) (put 17 0)
                (run s)
                ; head, met and next are held to here, so their addresses stayed good
                (do head met next (list left right count (word s 16) (word s 17)))))))))

    ; Whether the compiled kernel pairs four rows with five, two of them
    ; with no number, as the pure one does, kept each of the three ways.
    (method %row-pairs-agrees? (self compiled)
      (let ((ids (str-make (int* 9 %word-size))))
        (def fill
          (fn (go i xs)
            (if (null? xs) () (do (ptr-set-word! (str->ptr ids) (int* i %word-size) (first xs)) (go (int+ i 1) (rest xs))))))
        (fill 0 (list 2 0 -1 2  2 1 -1 0 2))
        (let ((run (fn (_ kern keep)
                     (self %row-pairs-with (fn (_ s) (kern (ptr->int (str->ptr s)))) (ptr->int (str->ptr ids)) 4 5 3 keep)))
              (same (fn (_ a b)
                      (if (equal? (List drop 2 a) (List drop 2 b))
                        (let ((bytes (int* (List ref 2 a) %word-size)))
                          (if (int= (mem-cmp (str->ptr (first a)) (str->ptr (first b)) bytes) 0)
                            (int= (mem-cmp (str->ptr (List ref 1 a)) (str->ptr (List ref 1 b)) bytes) 0)
                            #f))
                        #f)))
              (pure (word-form-pure (self %row-pairs-form))))
          (let ((ok (if (same (run pure 0) (run compiled 0))
                      (if (same (run pure 1) (run compiled 1)) (same (run pure 2) (run compiled 2)) #f)
                      #f)))
            ; ids is held to here, so its address stayed good
            (do ids ok)))))

    ; Table join's rows, paired by the kernel once it has compiled: the
    ; N + M numbers as PACKED, packed as rows are, or where that is nil
    ; as the list NUMBERS, and KEEP nil, left or full.  (LEFT RIGHT COUNT
    ; GAPS-RIGHT GAPS-LEFT), LEFT and RIGHT packed words; () until the
    ; kernel has compiled, when the caller pairs the rows itself and the
    ; kernel is credited with the steps.
    (method %row-pairs (self packed numbers n m bound keep)
      (if (List ref 1 (self %lane (lit row-pairs)))
        (let ((drive (obj-ref (self %fast) 14)) (ids (if (null? packed) (self %pack-rows numbers) packed)))
          (let ((r (self %row-pairs-with (fn (_ s) (drive (lit row-pairs) s)) (ptr->int (str->ptr (first ids))) n m bound
                         (match ((null? keep) 0) ((eq? keep (lit left)) 1) (#t 2)))))
            (do ids r)))
        (do (self %lane-credit! (lit row-pairs) (int* 2 (int+ n m))) ())))

    ; --- the group folds kernel ------------------------------------------------
    ; One fold of each group of a run of doubles, for Table aggregate: the
    ; doubles' address in word 0, and in word 1 the address of words that
    ; give each group its first double and its count, two words a group;
    ; each group's fold is written, a double, to the doubles at word 2.
    ; Word 3 is the number of groups and word 9 the fold: 0 the sum, 1 the
    ; least, 2 the greatest and 3 the mean, folded as Tensor's reductions
    ; fold, in order, a NaN kept once met.  Word 4 is the group reached,
    ; word 7 0 at a group's start and 1 within it, word 5 the double
    ; reached, word 6 the group's end and word 10 its count; the fold so
    ; far is the double 16.  The budget is word 8.
    (%group-folds-form
      (lit (fn (self s)
             (match
               ((= (%mem-ref s 8) 0) 0)
               ((< (%mem-ref s 4) (%mem-ref s 3))
                 (do (if (= (%mem-ref s 7) 0)
                       (do (%mem-set! s 5 (%mem-ref-at (%mem-ref s 1) (* 2 (%mem-ref s 4))))
                           (%mem-set! s 10 (%mem-ref-at (%mem-ref s 1) (+ (* 2 (%mem-ref s 4)) 1)))
                           (%mem-set! s 6 (+ (%mem-ref s 5) (%mem-ref s 10)))
                           (if (= (%mem-ref s 9) 1)
                             (f-set! s 16 (f-ref (%mem-ref s 0) (%mem-ref s 5)))
                             (if (= (%mem-ref s 9) 2)
                               (f-set! s 16 (f-ref (%mem-ref s 0) (%mem-ref s 5)))
                               (f-set! s 16 (i->f 0))))
                           (%mem-set! s 7 1))
                       (if (< (%mem-ref s 5) (%mem-ref s 6))
                         (do (f-set! s 16
                               (if (= (%mem-ref s 9) 1)
                                 (if (f< (f-ref (%mem-ref s 0) (%mem-ref s 5)) (f-ref s 16))
                                   (f-ref (%mem-ref s 0) (%mem-ref s 5))
                                   (if (f= (f-ref (%mem-ref s 0) (%mem-ref s 5)) (f-ref (%mem-ref s 0) (%mem-ref s 5)))
                                     (f-ref s 16)
                                     (f-ref (%mem-ref s 0) (%mem-ref s 5))))
                                 (if (= (%mem-ref s 9) 2)
                                   (if (f< (f-ref s 16) (f-ref (%mem-ref s 0) (%mem-ref s 5)))
                                     (f-ref (%mem-ref s 0) (%mem-ref s 5))
                                     (if (f= (f-ref (%mem-ref s 0) (%mem-ref s 5)) (f-ref (%mem-ref s 0) (%mem-ref s 5)))
                                       (f-ref s 16)
                                       (f-ref (%mem-ref s 0) (%mem-ref s 5))))
                                   (f+ (f-ref s 16) (f-ref (%mem-ref s 0) (%mem-ref s 5))))))
                             (%mem-set! s 5 (+ (%mem-ref s 5) 1)))
                         (do (if (= (%mem-ref s 9) 3)
                               (f-set! (%mem-ref s 2) (%mem-ref s 4) (f/ (f-ref s 16) (i->f (%mem-ref s 10))))
                               (f-set! (%mem-ref s 2) (%mem-ref s 4) (f-ref s 16)))
                             (%mem-set! s 4 (+ (%mem-ref s 4) 1))
                             (%mem-set! s 7 0))))
                     (%mem-set! s 8 (- (%mem-ref s 8) 1))
                     (self s)))
               (#t 1)))))

    ; The fold of each group, a fresh f64 tensor of one double a group,
    ; written by RUN, a function called with the scratch: the doubles at
    ; address VALUES, GROUPS packed words as word 1 takes them for N
    ; groups, and WHICH the fold as word 9 takes it.
    (method %group-folds-with (self run values groups n which)
      (let ((out ((obj-ref (self %fast) 4) (lit f64) (list n))) (s (str-make 256)))
        (def fill
          (fn (go i xs)
            (if (null? xs) () (do (ptr-set-word! (str->ptr s) (int* i %word-size) (first xs)) (go (int+ i 1) (rest xs))))))
        (fill 0 (list values (ptr->int (str->ptr (first groups)))
                      ((obj-ref (self %fast) 13) out) n 0 0 0 0 1073741823 which 0))
        (run s)
        ; groups is held to here, so its address stayed good
        (do groups (self %make out))))

    ; Whether the compiled kernel folds three groups of eight doubles, a
    ; NaN among them and one group of one, as the pure one does, each of
    ; the four folds.
    (method %group-folds-agrees? (self compiled)
      (let ((in (self %check-input (lit f64) (list 3 -1 7 0 -5 2 1 4)))
            (groups (self %pack-rows (list 0 3 3 1 4 4)))
            (pure (word-form-pure (self %group-folds-form))))
        (let ((a (rest in)))
          ; a NaN at element 5
          (((obj-ref (self %fast) 6) (lit f64)) a 5 (f-div (float-of 0) (float-of 0)))
          (let ((run (fn (_ kern which)
                       ((self %group-folds-with (fn (_ s) (kern (ptr->int (str->ptr s)))) a groups 3 which)
                        %st))))
            (def same
              (fn (_ x y)
                (int= (mem-cmp (str->ptr (List ref 4 x)) (str->ptr (List ref 4 y)) (int* 3 8)) 0)))
            (let ((ok (List all? (fn (_ w) (same (run pure w) (run compiled w))) (list 0 1 2 3))))
              ; in and groups are held to here, so their addresses stayed good
              (do in groups ok))))))

    ; The fold WHICH, sum, min, max or mean, of each group of the f64
    ; tensor VALUES, contiguous from its element 0, the groups being GROUPS,
    ; a list of (START . COUNT), each COUNT at least 1: a Tensor of a fold
    ; a group, in the order of GROUPS.  () until the kernel has compiled,
    ; when the caller folds the groups itself and the kernel is credited
    ; with the steps.
    (method %group-folds (self values groups which)
      (if (List ref 1 (self %lane (lit group-folds)))
        (let ((drive (obj-ref (self %fast) 14))
              (packed (self %pack-rows (List flat-map (fn (_ g) (list (first g) (rest g))) groups)))
              (st (values %st)))
          (self %group-folds-with (fn (_ s) (drive (lit group-folds) s))
            ((obj-ref (self %fast) 13) st) packed (List length groups)
            (match ((eq? which (lit sum)) 0) ((eq? which (lit min)) 1) ((eq? which (lit max)) 2) (#t 3))))
        (do (self %lane-credit! (lit group-folds) (int* 2 (values size))) ())))

    ; --- the places kernel ----------------------------------------------------
    ; The places of the doubles that are not 0, in order: the doubles'
    ; address in word 0, the buffer the places are written to in word 1,
    ; the count in word 3, the place reached in word 5 and the number
    ; written in word 6.  The budget is word 8.  A NaN is not 0.  It runs
    ; only once compiled.
    (%places-form
      (lit (fn (self s)
             (match
               ((= (%mem-ref s 8) 0) 0)
               ((< (%mem-ref s 5) (%mem-ref s 3))
                 (do (if (f= (f-ref (%mem-ref s 0) (%mem-ref s 5)) (i->f 0))
                       0
                       (do (%mem-set-at! (%mem-ref s 1) (%mem-ref s 6) (%mem-ref s 5))
                           (%mem-set! s 6 (+ (%mem-ref s 6) 1))))
                     (%mem-set! s 5 (+ (%mem-ref s 5) 1))
                     (%mem-set! s 8 (- (%mem-ref s 8) 1))
                     (self s)))
               (#t 1)))))

    ; (PLACES . SCRATCH) for the places kernel over N doubles at ADDR.
    ; After it has run, the scratch's word 6 is the number of places.
    (method %places-scratch (self addr n)
      (let ((out (str-make (int* (if (int< n 1) 1 n) %word-size))) (s (str-make 256)))
        (def fill
          (fn (go i xs)
            (if (null? xs) () (do (ptr-set-word! (str->ptr s) (int* i %word-size) (first xs)) (go (int+ i 1) (rest xs))))))
        (fill 0 (list addr (ptr->int (str->ptr out)) 0 n 0 0 0 0 1073741823))
        (pair out s)))

    ; Whether the compiled kernel finds the places of eight doubles, three
    ; of them 0, that the pure one does.
    (method %places-agrees? (self compiled)
      (let ((in (self %check-input (lit f64) (list 3 0 7 0 -5 0 1 4))))
        (let ((run (fn (_ kern)
                     (let ((r (Tensor %places-scratch (rest in) 8)))
                       (kern (ptr->int (str->ptr (rest r))))
                       r)))
              (kept (fn (_ r) (ptr-ref-word (str->ptr (rest r)) (int* 6 %word-size)))))
          (let ((a (run (word-form-pure (self %places-form)))) (b (run compiled)))
            ; in is held to here, so its address stayed good
            (do in
                (if (int= (kept a) (kept b))
                  (int= (mem-cmp (str->ptr (first a)) (str->ptr (first b)) (int* (kept a) %word-size)) 0)
                  #f))))))

    ; --- the class a result takes ------------------------------------------
    ; A subclass, Matrix, keeps its class through the operations that keep
    ; what makes it one.  %make builds an instance of this class from a
    ; state for the making methods; %result-class answers the class an
    ; operation's result takes, here the class itself.
    (method %make (self st) (new-from self (list (lit st) st)))
    (method %result-class (self st) self)

    ; The compiled kernel against the pure one: both run over the same
    ; check inputs, eight elements of A and B, each into an output and a
    ; scratch of its own, and the outputs and accumulators must agree to
    ; the byte.
    (method %agrees? (self name compiled)
      (let ((enc (List ref 2 (self %spec name))) (pure (word-form-pure (self %form name)))
            (out-bytes (match ((eq? (List ref 3 (self %spec name)) (lit c128)) 128)
                              ((eq? (List ref 3 (self %spec name)) (lit f32)) 32)
                              (#t 64))))
        (let ((a (self %check-input enc (list 3 -2 7 0 -5 9 1 4)))
              (b (self %check-input enc (list 2 8 -1 5 3 -4 6 2))))
          (let ((r1 (self %check-run pure a b)) (r2 (self %check-run compiled a b)))
            (if (int= (mem-cmp (str->ptr (first r1)) (str->ptr (first r2)) out-bytes) 0)
              (int= (mem-cmp (int->ptr (int+ (ptr->int (str->ptr (rest r1))) 104))
                             (int->ptr (int+ (ptr->int (str->ptr (rest r2))) 104)) 40) 0)
              #f)))))

    ; Eight elements in ENC, the address of their region: quarters for f64
    ; and f32, and for c128 quarters with an imaginary part of their own.
    (method %check-input (self enc xs)
      (let ((f (self %fast)))
        (let ((st ((obj-ref f 4) enc (list 8))))
          (let ((put ((obj-ref f 6) enc)) (a ((obj-ref f 13) st)))
            (def go
              (fn (go i xs)
                (if (null? xs) ()
                  (do (put a i
                        (match
                          ((self %real? enc) (f-div (float-of (first xs)) (float-of 4)))
                          ((eq? enc (lit c128))
                            (self %make-complex (f-div (float-of (first xs)) (float-of 4)) (f-div (float-of (int- 1 (first xs))) (float-of 8))))
                          (#t (first xs))))
                      (go (int+ i 1) (rest xs))))))
            (go 0 xs)
            (pair st a)))))

    ; (OUT . SCRATCH) after KERN has run over A and B on a fresh scratch.
    (method %check-run (self kern a b)
      (let ((out (str-make 128)) (s (str-make 256)) (fset (word-form-pure (lit (fn (_ a i v) (f-set! a i v))))))
        (let ((w (fn (_ i v) (ptr-set-word! (str->ptr s) (int* i %word-size) v))))
          (w 0 (rest a)) (w 1 (rest b)) (w 2 (ptr->int (str->ptr out)))
          (w 3 1) (w 4 1) (w 5 1) (w 6 8) (w 7 0) (w 8 1073741823) (w 13 3) (w 14 5)
          (fset (ptr->int (str->ptr s)) 16 (first (float-of 3)))
          (fset (ptr->int (str->ptr s)) 17 (first (float-of 5)))
          (kern (ptr->int (str->ptr s)))
          (pair out s))))

    ; --- the kernels, written once ------------------------------------------
    ; A kernel is named for its encoding and operation, f64-add, and its
    ; spec is (NAME KIND IN OUT WHICH).  map2 is O[k] = A[k] which B[k],
    ; fold is ACC = ACC which A[k] (sum, fold-min, fold-max), fill is O[k] = V,
    ; map1 is O[k] = A[k] converted from IN to OUT, and cmp is O[k] = 1 or
    ; 0, an f64, as A[k] which B[k] holds or not.  Each answers 1 when
    ; its run is done and 0 when its budget is spent.
    (method %kernel-specs (self)
      (let ((encs (if (int= %word-size 8) (list (lit f64) (lit f32) (lit i64)) (list (lit f64) (lit f32)))))
        (List append
          (List flat-map
            (fn (_ enc)
              (List append
                (List map (fn (_ which) (list (self %name enc which) (lit map2) enc enc which))
                  (if (self %real? enc) (list (lit add) (lit sub) (lit mul) (lit div) (lit min) (lit max))
                    (list (lit add) (lit sub) (lit mul) (lit min) (lit max))))
                (List map (fn (_ which) (list (self %name enc which) (lit fold) enc enc which))
                  (list (lit sum) (lit fold-min) (lit fold-max)))
                (List map (fn (_ which) (list (self %name enc which) (lit cmp) enc (lit f64) which))
                  (list (lit less) (lit at-most) (lit equal) (lit differ)))
                (list (list (self %name enc (lit fill)) (lit fill) enc enc ())
                      (list (self %name enc (lit copy)) (lit map1) enc enc ()))))
            encs)
          (List map (fn (_ which) (list (self %name (lit c128) which) (lit map2) (lit c128) (lit c128) which))
            (list (lit add) (lit sub) (lit mul) (lit div)))
          (list (list (lit c128-sum) (lit fold) (lit c128) (lit c128) (lit sum))
                (list (lit c128-fill) (lit fill) (lit c128) (lit c128) ())
                (list (lit c128-copy) (lit map1) (lit c128) (lit c128) ())
                (list (lit f64->c128) (lit map1) (lit f64) (lit c128) ())
                (list (lit f32->c128) (lit map1) (lit f32) (lit c128) ())
                (list (lit f32->f64) (lit map1) (lit f32) (lit f64) ())
                (list (lit f64->f32) (lit map1) (lit f64) (lit f32) ()))
          (if (int= %word-size 8)
            (list (list (lit i64->f64) (lit map1) (lit i64) (lit f64) ())
                  (list (lit f64->i64) (lit map1) (lit f64) (lit i64) ())
                  (list (lit i64->f32) (lit map1) (lit i64) (lit f32) ())
                  (list (lit f32->i64) (lit map1) (lit f32) (lit i64) ())
                  (list (lit i64->c128) (lit map1) (lit i64) (lit c128) ()))
            ()))))

    ; f64 and f32: the encodings whose elements a kernel holds as doubles.
    (method %real? (self enc) (if (eq? enc (lit f64)) #t (eq? enc (lit f32))))

    (method %name (self enc which) (str->sym (Str8 append (symbol->str enc) "-" (symbol->str which))))

    (method %spec (self name)
      (let ((e (Assoc entry name (self %kernel-specs))))
        (if (null? e) (Err raise (lit value) "Tensor: no such kernel" name) e)))

    (method %form (self name)
      (let ((spec (self %spec name)))
        (let ((kind (List ref 1 spec)) (in (List ref 2 spec)) (out (List ref 3 spec)) (which (List ref 4 spec)))
          (list (lit fn) (lit (self s))
            (list (lit match)
              (list (list (lit =) (self %w 8) 0) 0)
              (list (list (lit <) (self %w 7) (self %w 6))
                (list (lit do)
                  (match
                    ((eq? out (lit c128)) (self %c128-step kind which in))
                    ((eq? kind (lit map2))
                      (self %vset out 2 5 (self %op which in (self %vref in 0 3) (self %vref in 1 4))))
                    ((eq? kind (lit cmp))
                      (self %vset out 2 5 (self %cmp which in (self %vref in 0 3) (self %vref in 1 4))))
                    ((eq? kind (lit fold))
                      (self %acc! in (self %op which in (self %acc in) (self %vref in 0 3))))
                    ((eq? kind (lit fill)) (self %vset out 2 5 (self %v out)))
                    (#t (self %vset out 2 5 (self %conv in out (self %vref in 0 3)))))
                  (list (lit %mem-set!) (lit s) 7 (list (lit +) (self %w 7) 1))
                  (list (lit %mem-set!) (lit s) 8 (list (lit -) (self %w 8) 1))
                  (lit (self s))))
              (lit (#t 1)))))))

    (method %w (self k) (list (lit %mem-ref) (lit s) k))

    ; --- c128 steps --------------------------------------------------------
    ; Element K's real part is the double 2 K STRIDE from the operand's
    ; address, its imaginary part the double after.  PART is 0 or 1.
    (method %cref (self addr stride part)
      (list (lit f-ref) (self %w addr)
            (list (lit +) (list (lit *) 2 (list (lit *) (self %w 7) (self %w stride))) part)))
    (method %cset (self addr stride part v)
      (list (lit f-set!) (self %w addr)
            (list (lit +) (list (lit *) 2 (list (lit *) (self %w 7) (self %w stride))) part) v))
    (method %sd (self k) (list (lit f-ref) (lit s) k))

    ; One step of a kernel whose output is c128.  The quotient is Smith's,
    ; which divides by the larger part of the divisor, with its ratio at 18
    ; and denominator at 19.
    (method %c128-step (self kind which in)
      (let ((ar (self %cref 0 3 0)) (ai (self %cref 0 3 1)) (br (self %cref 1 4 0)) (bi (self %cref 1 4 1)))
        (match
          ((eq? kind (lit fill))
            (list (lit do) (self %cset 2 5 0 (self %sd 16)) (self %cset 2 5 1 (self %sd 17))))
          ((eq? kind (lit fold))
            (list (lit do)
              (list (lit f-set!) (lit s) 16 (list (lit f+) (self %sd 16) ar))
              (list (lit f-set!) (lit s) 17 (list (lit f+) (self %sd 17) ai))))
          ((eq? kind (lit map1))
            (if (eq? in (lit c128))
              (list (lit do) (self %cset 2 5 0 ar) (self %cset 2 5 1 ai))
              (list (lit do)
                (self %cset 2 5 0 (self %conv in (lit f64) (self %vref in 0 3)))
                (self %cset 2 5 1 (list (lit i->f) 0)))))
          ((if (eq? which (lit add)) #t (eq? which (lit sub)))
            (let ((op (if (eq? which (lit add)) (lit f+) (lit f-))))
              (list (lit do) (self %cset 2 5 0 (list op ar br)) (self %cset 2 5 1 (list op ai bi)))))
          ((eq? which (lit mul))
            (list (lit do)
              (self %cset 2 5 0 (list (lit f-) (list (lit f*) ar br) (list (lit f*) ai bi)))
              (self %cset 2 5 1 (list (lit f+) (list (lit f*) ar bi) (list (lit f*) ai br)))))
          (#t
            (let ((abs (fn (_ x) (list (lit if) (list (lit f<) x (list (lit i->f) 0)) (list (lit f-) (list (lit i->f) 0) x) x)))
                  (r (self %sd 18)) (d (self %sd 19)))
              (list (lit if) (list (lit f<) (abs br) (abs bi))
                (list (lit do)
                  (list (lit f-set!) (lit s) 18 (list (lit f/) br bi))
                  (list (lit f-set!) (lit s) 19 (list (lit f+) (list (lit f*) br r) bi))
                  (self %cset 2 5 0 (list (lit f/) (list (lit f+) (list (lit f*) ar r) ai) d))
                  (self %cset 2 5 1 (list (lit f/) (list (lit f-) (list (lit f*) ai r) ar) d)))
                (list (lit do)
                  (list (lit f-set!) (lit s) 18 (list (lit f/) bi br))
                  (list (lit f-set!) (lit s) 19 (list (lit f+) br (list (lit f*) bi r)))
                  (self %cset 2 5 0 (list (lit f/) (list (lit f+) ar (list (lit f*) ai r)) d))
                  (self %cset 2 5 1 (list (lit f/) (list (lit f-) ai (list (lit f*) ar r)) d)))))))))
    ; Element K of the operand whose address is word ADDR and stride word
    ; STRIDE.  An f32 element is read as a double and stored rounded to a
    ; single, so an f64 and an f32 kernel differ in these two forms alone.
    (method %vref (self enc addr stride)
      (list (match ((eq? enc (lit f64)) (lit f-ref)) ((eq? enc (lit f32)) (lit f32-ref)) (#t (lit %mem-ref-at)))
            (self %w addr) (list (lit *) (self %w 7) (self %w stride))))
    (method %vset (self enc addr stride v)
      (list (match ((eq? enc (lit f64)) (lit f-set!)) ((eq? enc (lit f32)) (lit f32-set!)) (#t (lit %mem-set-at!)))
            (self %w addr) (list (lit *) (self %w 7) (self %w stride)) v))
    (method %acc (self enc)
      (if (self %real? enc) (list (lit f-ref) (lit s) 16) (self %w 13)))
    (method %acc! (self enc v)
      (if (self %real? enc) (list (lit f-set!) (lit s) 16 v) (list (lit %mem-set!) (lit s) 13 v)))
    (method %v (self enc)
      (if (self %real? enc) (list (lit f-ref) (lit s) 17) (self %w 14)))
    (method %conv (self in out x)
      (match
        ((eq? in out) x)
        ((if (self %real? in) (self %real? out) #f) x)
        ((self %real? out) (list (lit i->f) x))
        (#t (list (lit f->i) x))))
    ; X which Y as a form answering the double 1 or 0: less, at-most, equal
    ; or differ.  A NaN is less than, at most and equal to nothing.
    (method %cmp (self which enc x y)
      (let ((lt (if (self %real? enc) (lit f<) (lit <))) (same (if (self %real? enc) (lit f=) (lit =)))
            (one (lit (i->f 1))) (zero (lit (i->f 0))))
        (match
          ((eq? which (lit less)) (list (lit if) (list lt x y) one zero))
          ((eq? which (lit equal)) (list (lit if) (list same x y) one zero))
          ((eq? which (lit differ)) (list (lit if) (list same x y) zero one))
          (#t (list (lit if) (list lt x y) one (list (lit if) (list same x y) one zero))))))
    ; X which Y as a form: the arithmetic, or the lesser or greater by <.
    (method %op (self which enc x y)
      (let ((f (self %real? enc)))
        (match
          ((eq? which (lit add)) (list (if f (lit f+) (lit +)) x y))
          ((eq? which (lit sum)) (list (if f (lit f+) (lit +)) x y))
          ((eq? which (lit sub)) (list (if f (lit f-) (lit -)) x y))
          ((eq? which (lit mul)) (list (if f (lit f*) (lit *)) x y))
          ((eq? which (lit div)) (list (lit f/) x y))
          ; A fold of doubles keeps a NaN once it meets one: X is the
          ; accumulator, and an element that is not less than it replaces
          ; it only where the element is a NaN.
          ((if f (eq? which (lit fold-min)) #f)
            (list (lit if) (list (lit f<) y x) y (list (lit if) (list (lit f=) y y) x y)))
          ((if f (eq? which (lit fold-max)) #f)
            (list (lit if) (list (lit f<) x y) y (list (lit if) (list (lit f=) y y) x y)))
          ((if (eq? which (lit min)) #t (eq? which (lit fold-min)))
            (list (lit if) (list (if f (lit f<) (lit <)) x y) x y))
          (#t (list (lit if) (list (if f (lit f<) (lit <)) y x) x y))))))

  ; --- the tensor -------------------------------------------------------------
  (method encoding (self)
    (doc "How each element is stored: f64, f32, i64 or c128."
      (known-as "dtype")
      (returns SYMBOL "The encoding")
      (example "((Tensor from '(1.5 2)) encoding)" "'f64"))
    (first (field (lit st))))

  (method extent (self)
    (doc "The length of each axis."
      (known-as "shape")
      (returns LIST "Axis lengths, outermost first")
      (example "((Tensor zeros '(2 3)) extent)" "(2 3)"))
    (first (rest (field (lit st)))))

  (method rank (self)
    (doc "The number of axes."
      (returns INTEGER "The extent's length")
      (example "((Tensor zeros '(2 3 4)) rank)" "3"))
    (List length (first (rest (field (lit st))))))

  (method size (self)
    (doc "The number of elements."
      (returns INTEGER "The product of the extent")
      (example "((Tensor zeros '(2 3)) size)" "6"))
    ((obj-ref (Tensor %fast) 1) (first (rest (field (lit st))))))

  (method strides (self)
    (doc "The elements stepped along each axis: row-major for a fresh tensor,
          otherwise whatever its view says. A broadcast axis steps 0."
      (returns LIST "One stride per axis")
      (example "((Tensor zeros '(2 3)) strides)" "(3 1)")
      (example "(((Tensor zeros '(2 3)) transpose) strides)" "(1 3)"))
    (first (rest (rest (field (lit st))))))

  (method contiguous? (self)
    (doc "Whether the elements lie row-major with nothing between them, so the
          tensor is one run of memory."
      (returns BOOL "#t for a fresh tensor, a reshape of one, or a slice of the
                     outermost axis")
      (example "((Tensor zeros '(2 3)) contiguous?)" "#t")
      (example "(((Tensor zeros '(2 3)) transpose) contiguous?)" "#f"))
    ((obj-ref (Tensor %fast) 3) (field (lit st))))

  (method ref (self . (param idx INTEGER "One index per axis; negative counts
                                          from the end"))
    (doc "The element at the given indexes."
      (returns NUMBER "A Float for f64 or f32, an integer for i64, a Complex for c128")
      (example "((Tensor from '((1 2) (3 4.5))) ref 1 0)" "3.0")
      (example "((Tensor from '(1.5 2.5)) ref -1)" "2.5"))
    (let ((f (Tensor %fast)) (st (field (lit st))))
      (((obj-ref f 5) (first st)) ((obj-ref f 18) st) ((obj-ref f 12) st idx))))

  (method set! (self . (param args NUMBER "One index per axis, then the value"))
    (doc "Store a value at the given indexes. A view shares its bytes, so the
          change shows through every tensor over them."
      (returns Tensor "self")
      (example "(((Tensor zeros 3) set! 1 9) ->list)" "(0.0 9.0 0.0)"))
    (let ((f (Tensor %fast)) (st (field (lit st)))
          (idx (List take (int- (List length args) 1) args)) (x (List last args)))
      (((obj-ref f 6) (first st)) ((obj-ref f 18) st) ((obj-ref f 12) st idx) x)
      self))

  (method ->list (self)
    (doc "The elements as lists nested one level per axis; a rank-0 tensor
          answers its one element."
      (returns LIST "Nested lists of numbers")
      (example "((Tensor range 4 'f64) ->list)" "(0.0 1.0 2.0 3.0)"))
    (let ((st (field (lit st))))
      (let ((get ((obj-ref (Tensor %fast) 5) (first st))) (a ((obj-ref (Tensor %fast) 18) st)))
        (def go
          (fn (go ext str off)
            (if (null? ext) (get a off)
              (let ((n (first ext)) (s (first str)))
                ; from the last element back, so the list is built with no
                ; call left waiting on each element: an axis may be long
                (def each
                  (fn (each j acc)
                    (if (int< j 0) acc
                      (each (int- j 1) (pair (go (rest ext) (rest str) (int+ off (int* j s))) acc)))))
                (each (int- n 1) ())))))
        (go (List ref 1 st) (List ref 2 st) (List ref 3 st)))))

  ; --- views ------------------------------------------------------------------
  (method transpose (self)
    (doc "The view with the axes in reverse order: element (i j) of a matrix's
          transpose is element (j i) of the matrix."
      (returns Tensor "A view sharing self's bytes")
      (example "(((Tensor from '((1 2 3) (4 5 6)) 'f64) transpose) ->list)" "((1.0 4.0) (2.0 5.0) (3.0 6.0))"))
    (let ((st (field (lit st))))
      (self %wrap ((obj-ref (Tensor %fast) 11) st (List reverse (List ref 1 st)) (List reverse (List ref 2 st)) (List ref 3 st)))))

  (method slice (self (param axis INTEGER "The axis to cut; negative counts
                                           from the end")
                      (param start INTEGER "The first index kept; negative
                                            counts from the end")
                      (param end INTEGER "The index after the last kept;
                                          negative counts from the end"))
    (doc "The view of indexes start up to end along one axis, every other axis whole."
      (returns Tensor "A view sharing self's bytes")
      (example "(((Tensor range 6 'f64) slice 0 1 4) ->list)" "(1.0 2.0 3.0)")
      (example "(((Tensor from '((1 2 3) (4 5 6)) 'f64) slice 1 1 3) ->list)" "((2.0 3.0) (5.0 6.0))"))
    ; The lists are walked here, with no send a step: a slice is taken of
    ; small tensors often, and a send costs more than the walk.
    (let ((st (field (lit st))))
      (def len (fn (go l n) (if (null? l) n (go (rest l) (int+ n 1)))))
      (def nth (fn (go k l) (if (int= k 0) (first l) (go (int- k 1) (rest l)))))
      (let ((ext (first (rest st))) (str (first (rest (rest st)))) (off (first (rest (rest (rest st))))))
        (let ((r (len ext 0)))
          (let ((ax (if (int< axis 0) (int+ axis r) axis)))
            (if (if (int< ax 0) #t (not (int< ax r)))
              (Err raise (lit value) "Tensor slice: no such axis" axis) ())
            (let ((n (nth ax ext)))
              (let ((s (if (int< start 0) (int+ start n) start)) (e (if (int< end 0) (int+ end n) end)))
                (if (if (int< s 0) #t (if (int< n e) #t (int< e s)))
                  (Err raise (lit value) "Tensor slice: the range is outside the axis" (list start end)) ())
                (def cut
                  (fn (go i l) (if (null? l) () (pair (if (int= i ax) (int- e s) (first l)) (go (int+ i 1) (rest l))))))
                (self %wrap
                  ((obj-ref (Tensor %fast) 11) st (cut 0 ext) str (int+ off (int* s (nth ax str))))))))))))

  (method reshape (self (param extent INTEGER|LIST "The new axis lengths; their
                                                    product must be the size"))
    (doc "The same elements in row-major order under another extent: a view
          when self is contiguous, else a view of a copy."
      (returns Tensor "A tensor of the new extent")
      (example "(((Tensor range 6 'f64) reshape '(2 3)) ->list)" "((0.0 1.0 2.0) (3.0 4.0 5.0))"))
    (let ((f (Tensor %fast)) (ext (Tensor %extent extent)) (st (field (lit st))))
      (if (int= ((obj-ref f 1) ext) (self size)) ()
        (Err raise (lit value) "Tensor reshape: the extent holds a different number of elements" extent))
      (let ((src (if ((obj-ref f 3) st) st ((obj-ref f 10) st (first st)))))
        (self %wrap ((obj-ref f 11) src ext ((obj-ref f 2) ext) (List ref 3 src))))))

  (method copy (self)
    (doc "A contiguous copy with bytes of its own."
      (returns Tensor "A fresh tensor of the same extent and encoding")
      (example "((((Tensor range 3 'f64) transpose) copy) ->list)" "(0.0 1.0 2.0)"))
    (let ((st (field (lit st)))) (self %wrap ((obj-ref (Tensor %fast) 10) st (first st)))))

  ; Each entry is one run of bytes in a contiguous tensor, so an index
  ; costs one copy of that run whatever the rank.  A tensor that is not
  ; contiguous is copied to one first, and held to the end so its
  ; address stays good.
  (method gather (self (param indexes LIST "Indexes along the first axis; a
                                            negative one counts from the end"))
    (doc "The entries along the first axis the indexes pick, in the indexes'
          order: the elements of a rank-1 tensor, the rows of a matrix, and so
          on up.

          An index may come more than once. An index outside the axis is
          refused."
      (known-as "take" "fancy indexing")
      (returns Tensor "A fresh tensor in self's encoding: an entry for each
                       index, each of self's extent after the first axis")
      (example "(((Tensor from '(10 20 30) 'f64) gather '(2 0 2)) ->list)" "(30.0 10.0 30.0)")
      (example "(((Tensor from '((1 2) (3 4) (5 6)) 'f64) gather '(-1 0)) ->list)" "((5.0 6.0) (1.0 2.0))"))
    (let ((ext (List ref 1 (field (lit st)))))
      (if (null? ext) (Err raise (lit value) "Tensor gather: a rank-0 tensor has no axis" ext) ())
      (self %gather-packed (Tensor %pack-indexes indexes (first ext)))))

  ; gather for indexes already packed by (Tensor %pack-indexes INDEXES N),
  ; N the length of self's first axis: one packing serves every tensor of
  ; that length.  An entry that is a whole number of machine words is
  ; copied by the kernel once that has compiled; until then, and for any
  ; other entry, each is copied here.
  (method %gather-packed (self packed)
    (let ((f (Tensor %fast)) (st (field (lit st))) (n (rest packed)))
      (let ((src (if ((obj-ref f 3) st) st ((obj-ref f 10) st (first st))))
            (bytes (int* ((obj-ref f 1) (rest (List ref 1 st)))
                         (match ((eq? (first st) (lit c128)) 16) ((eq? (first st) (lit f32)) 4) (#t 8)))))
        (let ((out ((obj-ref f 4) (first st) (pair n (rest (List ref 1 st)))))
              (words (int/ bytes %word-size)))
          (if (if (int< 0 n) (int< 0 bytes) #f)
            (let ((from ((obj-ref f 13) src)) (to ((obj-ref f 13) out)) (p (str->ptr (first packed)))
                  (whole? (int= (int* words %word-size) bytes)))
              (if (if whole? (List ref 1 (Tensor %lane (lit gather))) #f)
                (let ((s (str-make 256)))
                  (def w (fn (_ i v) (ptr-set-word! (str->ptr s) (int* i %word-size) v)))
                  (w 0 from) (w 1 (ptr->int p)) (w 2 to) (w 3 words) (w 4 n) (w 6 0) (w 7 0)
                  ((obj-ref f 14) (lit gather) s))
                (do
                  ((fn (go k)
                     (if (int< k n)
                       (do (mem-copy (int->ptr (int+ to (int* k bytes)))
                                     (int->ptr (int+ from (int* (ptr-ref-word p (int* k %word-size)) bytes)))
                                     bytes)
                           (go (int+ k 1)))
                       ()))
                   0)
                  (if whole? (Tensor %lane-credit! (lit gather) (int* n (int+ words 1))) ()))))
            ())
          (do src packed (self %wrap out))))))

  ; The places of a rank-1 f64 tensor's elements in the order of their
  ; values, least first and equal ones in their own order, packed as rows
  ; are; () where the order kernel does not answer: before it has
  ; compiled, for another encoding or rank, for fewer than two elements,
  ; and where an element is a NaN.  The caller then orders them itself.
  (method %order-packed (self)
    (let ((f (Tensor %fast)) (st (field (lit st))))
      (let ((ext (List ref 1 st)))
        (if (if (eq? (first st) (lit f64)) (if (null? ext) #f (null? (rest ext))) #f)
          (let ((n (first ext)))
            (match
              ((int< n 2) ())
              ((List ref 1 (Tensor %lane (lit f64-order)))
                (let ((src (if ((obj-ref f 3) st) st ((obj-ref f 10) st (first st)))))
                  (let ((sc (Tensor %order-scratch ((obj-ref f 13) src) n)))
                    ((obj-ref f 14) (lit f64-order) (first sc))
                    (do src (Tensor %order-result sc n)))))
              ; about the steps the kernel would have taken: a walk and four merges
              (#t (do (Tensor %lane-credit! (lit f64-order) (int* n 5)) ()))))
          ()))))

  ; The places of a rank-1 f64 tensor's elements parted by value: (ORDER
  ; . RUNS), ORDER every place in the order of the values, packed as rows
  ; are, places of equal values in their own order, and RUNS a (FIRST
  ; START . COUNT) for each distinct value, in the order the values first
  ; come: the first place it stands at, and where its places start in
  ; ORDER and how many there are.  () where %order-packed answers () or
  ; the runs kernel has not compiled; the caller then parts them itself.
  ; The runs kernel is built when the order kernel first answers.
  (method %runs (self)
    (let ((order (self %order-packed)))
      (match
        ((null? order) ())
        ((not (List ref 1 (Tensor %lane (lit f64-runs)))) (do (Tensor %jit (lit f64-runs)) ()))
        (#t
          (let ((f (Tensor %fast)) (st (field (lit st))) (n (rest order)))
            (let ((src (if ((obj-ref f 3) st) st ((obj-ref f 10) st (first st))))
                  (ord (str->ptr (first order))))
              (let ((r (Tensor %runs-scratch ((obj-ref f 13) src) (ptr->int ord) n)))
                ((obj-ref f 14) (lit f64-runs) (rest r))
                (let ((starts (str->ptr (first r)))
                      (m (ptr-ref-word (str->ptr (rest r)) (int* 6 %word-size))))
                  (def go
                    (fn (go j end acc)
                      (if (int< j 0) acc
                        (let ((start (ptr-ref-word starts (int* j %word-size))))
                          (go (int- j 1) start
                              (pair (pair (ptr-ref-word ord (int* start %word-size)) (pair start (int- end start))) acc))))))
                  (do src
                      (pair order (List sort (fn (_ a b) (int< (first a) (first b))) (go (int- m 1) n ()))))))))))))

  ; Each element's run of equal values, numbered in the order of the
  ; values, for a rank-1 f64 tensor: (COUNT IDS . N), every number below
  ; COUNT and IDS N words packed as rows are.  () where %runs would
  ; answer ().  Until its kernel has compiled the numbers are written here.
  (method %run-ids (self)
    (let ((order (self %order-packed)))
      (match
        ((null? order) ())
        ((not (List ref 1 (Tensor %lane (lit f64-runs)))) (do (Tensor %jit (lit f64-runs)) ()))
        (#t
          (let ((f (Tensor %fast)) (st (field (lit st))) (n (rest order)))
            (let ((src (if ((obj-ref f 3) st) st ((obj-ref f 10) st (first st))))
                  (ord (str->ptr (first order))))
              (let ((r (Tensor %runs-scratch ((obj-ref f 13) src) (ptr->int ord) n)))
                ((obj-ref f 14) (lit f64-runs) (rest r))
                (let ((m (ptr-ref-word (str->ptr (rest r)) (int* 6 %word-size))) (starts (str->ptr (first r))))
                  (let ((ids (Tensor %run-ids-scratch (ptr->int ord) (ptr->int starts) n m)))
                    (if (List ref 1 (Tensor %lane (lit f64-run-ids)))
                      ((obj-ref f 14) (lit f64-run-ids) (rest ids))
                      (let ((out (str->ptr (first ids))) (every (Tensor %run-ids-collect-every)))
                        (def go
                          (fn (go p k)
                            (if (int< p n)
                              (let ((k (if (int< (int+ k 1) m)
                                         (if (int= (ptr-ref-word starts (int* (int+ k 1) %word-size)) p) (int+ k 1) k)
                                         k)))
                                (ptr-set-word! out (int* (ptr-ref-word ord (int* p %word-size)) %word-size) k)
                                (if (int= (int% p every) (int- every 1)) (Heap collect) ())
                                (go (int+ p 1) k))
                              ())))
                        (go 0 0)
                        (Tensor %lane-credit! (lit f64-run-ids) n)))
                    (do src order r (pair m (pair (first ids) n))))))))))))

  ; The places of a rank-1 tensor's elements that are not 0, in order,
  ; packed as rows are.  Until the places kernel has compiled the elements
  ; are read one at a time.
  (method %mask-packed (self)
    (let ((f (Tensor %fast)) (st (field (lit st))))
      (let ((n (first (List ref 1 st)))
            (src (if (if (eq? (first st) (lit f64)) ((obj-ref f 3) st) #f) st ((obj-ref f 10) st (lit f64)))))
        (if (List ref 1 (Tensor %lane (lit f64-places)))
          (let ((r (Tensor %places-scratch ((obj-ref f 13) src) n)))
            (if (int< 0 n) ((obj-ref f 14) (lit f64-places) (rest r)) ())
            (do src (pair (first r) (ptr-ref-word (str->ptr (rest r)) (int* 6 %word-size)))))
          (let ((get ((obj-ref f 5) (lit f64))) (a ((obj-ref f 13) src)) (zero (float-of 0)))
            (let ((rows ((fn (go k acc)
                           (if (int< k 0) acc (go (int- k 1) (if (f-eq (get a k) zero) acc (pair k acc)))))
                         (int- n 1) ())))
              (Tensor %lane-credit! (lit f64-places) n)
              (do src (Tensor %pack-rows rows))))))))

  ; The view of COUNT elements of a rank-1 tensor from START, sharing its
  ; bytes, with no check: for a caller whose range lies within it by the
  ; way it was made.
  (method %rows (self start count)
    (let ((st (field (lit st))))
      (let ((strides (first (rest (rest st)))))
        (self %wrap (list (first st) (list count) strides
                          (int+ (first (rest (rest (rest st)))) (int* start (first strides)))
                          (first (rest (rest (rest (rest st))))))))))

  (method as (self (param enc SYMBOL "The encoding: f64, f32, i64 or c128"))
    (doc "A contiguous copy in another encoding. f64 to f32 rounds each element
          to the nearest single, and f32 to f64 is exact; f64 or f32 to i64
          truncates toward zero; a real encoding to c128 gives each element a 0
          imaginary part.

          A c128 tensor is refused: take its real or imaginary part."
      (returns Tensor "A fresh tensor of the same extent")
      (example "(((Tensor from '(1 2)) as 'f64) ->list)" "(1.0 2.0)")
      (example "(((Tensor from '(0.1 2.5)) as 'f32) ->list)" "(0.100000001490116 2.5)")
      (sample "(((Tensor from '(2.5 -2.5)) as 'i64) ->list)" "(2 -2) on an 8-byte word; i64 is refused on a 4-byte word"))
    (self %wrap ((obj-ref (Tensor %fast) 10) (field (lit st)) (Tensor %enc-or (list enc) (lit f64)))))

  ; --- complex parts ----------------------------------------------------------
  (method real (self)
    (doc "The real parts: for c128 an f64 view sharing self's bytes, so writing
          through it changes self; for any other encoding, self."
      (returns Tensor "An f64 view for c128, else self")
      (example "(((Tensor complex (Tensor from '(1 2)) 5) real) ->list)" "(1.0 2.0)"))
    (let ((st (field (lit st))))
      (if (eq? (first st) (lit c128)) (self %wrap (Tensor %part st 0)) self)))

  (method imaginary (self)
    (doc "The imaginary parts: for c128 an f64 view sharing self's bytes; for
          any other encoding, a fresh tensor of zeros."
      (returns Tensor "An f64 view for c128, else zeros of self's extent and encoding")
      (example "(((Tensor complex (Tensor from '(1 2)) 5) imaginary) ->list)" "(5.0 5.0)"))
    (let ((st (field (lit st))) (f (Tensor %fast)))
      (if (eq? (first st) (lit c128)) (self %wrap (Tensor %part st 1))
        (self %wrap ((obj-ref f 9) ((obj-ref f 4) (first st) (List ref 1 st)) 0)))))

  (method conjugate (self)
    (doc "The complex conjugates, each imaginary part negated: a fresh c128
          tensor for c128, a copy of self otherwise."
      (returns Tensor "A fresh tensor of self's extent and encoding")
      (example "(((Tensor complex (Tensor from '(1 2)) (Tensor from '(3 -4))) conjugate) ->list)" "(1.0-3.0i 2.0+4.0i)"))
    (if (eq? (first (field (lit st))) (lit c128))
      (self %wrap ((Tensor complex (self real) ((self imaginary) mul -1)) %st))
      (self copy)))

  ; --- arithmetic -------------------------------------------------------------
  (method add (self (param other Tensor|NUMBER "A tensor that broadcasts with
                                                self, or a number"))
    (doc "The element-wise sum.

          Extents broadcast from the last axis, an axis of length 1 stretching;
          a c128 operand makes the result c128, else an f64 operand makes it
          f64, else an f32 operand makes it f32. A number takes the tensor's
          encoding where that holds it: an f32 tensor and a number make f32."
      (returns Tensor "A fresh tensor of the broadcast extent")
      (example "(((Tensor from '(1 2 3) 'f64) add 10) ->list)" "(11.0 12.0 13.0)")
      (example "(((Tensor from '((1 2) (3 4))) add (Tensor from '(0.5 1))) ->list)" "((1.5 3.0) (3.5 5.0))")
      (example "(((Tensor from '(1 2) 'f32) add 0.5) encoding)" "'f32"))
    (self %zip (lit add) other))

  (method sub (self (param other Tensor|NUMBER "A tensor that broadcasts with
                                                self, or a number"))
    (doc "The element-wise difference, self minus other, broadcast as add is."
      (returns Tensor "A fresh tensor of the broadcast extent")
      (example "(((Tensor from '(5 7) 'f64) sub 2) ->list)" "(3.0 5.0)"))
    (self %zip (lit sub) other))

  (method mul (self (param other Tensor|NUMBER "A tensor that broadcasts with
                                                self, or a number"))
    (doc "The element-wise product, broadcast as add is. An i64 product wraps
          at 64 bits."
      (returns Tensor "A fresh tensor of the broadcast extent")
      (example "(((Tensor from '(1 2 3) 'f64) mul (Tensor from '(4 5 6))) ->list)" "(4.0 10.0 18.0)"))
    (self %zip (lit mul) other))

  (method div (self (param other Tensor|NUMBER "A tensor that broadcasts with
                                                self, or a number"))
    (doc "The element-wise quotient, self over other, broadcast as add is: c128
          when either operand is, else f64 when either is, else f32 when either
          is, and f64 for two i64 operands."
      (returns Tensor "A fresh f64, f32 or c128 tensor of the broadcast extent")
      (example "(((Tensor from '(1 2 3)) div 2) ->list)" "(0.5 1.0 1.5)"))
    (self %zip (lit div) other))

  (method min (self . (param other Tensor|NUMBER "Optional: a tensor that
                                                  broadcasts with self, or a
                                                  number"))
    (doc "Given other, the element-wise lesser, broadcast as add is; against a
          NaN the other operand is kept.

          Given nothing, the least element, or a NaN where an element is one.
          c128 is refused: complex numbers have no order."
      (returns Tensor|NUMBER "A fresh tensor of the broadcast extent; or the
                              least element, a raise for no elements")
      (example "(((Tensor from '(1 5 3) 'f64) min 2) ->list)" "(1.0 2.0 2.0)")
      (example "((Tensor from '(3 -1 2) 'f64) min)" "-1.0"))
    (if (null? other)
      ((obj-ref (Tensor %fast) 8) (lit fold-min) (field (lit st)))
      (self %zip (lit min) (first other))))

  (method max (self . (param other Tensor|NUMBER "Optional: a tensor that
                                                  broadcasts with self, or a
                                                  number"))
    (doc "Given other, the element-wise greater, broadcast as add is; against a
          NaN the other operand is kept.

          Given nothing, the greatest element, or a NaN where an element is
          one. c128 is refused: complex numbers have no order."
      (returns Tensor|NUMBER "A fresh tensor of the broadcast extent; or the
                              greatest element, a raise for no elements")
      (example "(((Tensor from '(1 5 3) 'f64) max 2) ->list)" "(2.0 5.0 3.0)")
      (example "((Tensor from '(3 -1 2) 'f64) max)" "3.0"))
    (if (null? other)
      ((obj-ref (Tensor %fast) 8) (lit fold-max) (field (lit st)))
      (self %zip (lit max) (first other))))

  ; --- comparisons ------------------------------------------------------------
  (method less (self (param other Tensor|NUMBER "A tensor that broadcasts with
                                                 self, or a number"))
    (doc "A mask: 1.0 where self's element is less than other's and 0.0 where
          it is not, broadcast as add is. The mask is f64 whatever the
          operands' encodings. A NaN is less than nothing. c128 is refused."
      (known-as "lt" "less than")
      (returns Tensor "A fresh f64 tensor of the broadcast extent")
      (example "(((Tensor from '(1 5 3)) less 3) ->list)" "(1.0 0.0 0.0)"))
    (self %compare (lit less) other #f))

  (method greater (self (param other Tensor|NUMBER "A tensor that broadcasts with
                                                    self, or a number"))
    (doc "A mask: 1.0 where self's element is greater than other's and 0.0
          where it is not, as less answers."
      (known-as "gt" "greater than")
      (returns Tensor "A fresh f64 tensor of the broadcast extent")
      (example "(((Tensor from '(1 5 3)) greater 3) ->list)" "(0.0 1.0 0.0)"))
    (self %compare (lit less) other #t))

  (method at-most (self (param other Tensor|NUMBER "A tensor that broadcasts with
                                                    self, or a number"))
    (doc "A mask: 1.0 where self's element is less than other's or equal to it
          and 0.0 where it is not, as less answers."
      (known-as "le" "lte" "less than or equal")
      (returns Tensor "A fresh f64 tensor of the broadcast extent")
      (example "(((Tensor from '(1 5 3)) at-most 3) ->list)" "(1.0 0.0 1.0)"))
    (self %compare (lit at-most) other #f))

  (method at-least (self (param other Tensor|NUMBER "A tensor that broadcasts with
                                                     self, or a number"))
    (doc "A mask: 1.0 where self's element is greater than other's or equal to
          it and 0.0 where it is not, as less answers."
      (known-as "ge" "gte" "greater than or equal")
      (returns Tensor "A fresh f64 tensor of the broadcast extent")
      (example "(((Tensor from '(1 5 3)) at-least 3) ->list)" "(0.0 1.0 1.0)"))
    (self %compare (lit at-most) other #t))

  (method equal (self (param other Tensor|NUMBER "A tensor that broadcasts with
                                                  self, or a number"))
    (doc "A mask: 1.0 where self's element equals other's and 0.0 where it does
          not, as less answers. A NaN equals nothing."
      (known-as "eq" "equal to")
      (returns Tensor "A fresh f64 tensor of the broadcast extent")
      (example "(((Tensor from '(1 5 3)) equal 3) ->list)" "(0.0 0.0 1.0)"))
    (self %compare (lit equal) other #f))

  (method differ (self (param other Tensor|NUMBER "A tensor that broadcasts with
                                                   self, or a number"))
    (doc "A mask: 1.0 where self's element does not equal other's and 0.0 where
          it does, as less answers. A NaN differs from everything."
      (known-as "ne" "neq" "not equal")
      (returns Tensor "A fresh f64 tensor of the broadcast extent")
      (example "(((Tensor from '(1 5 3)) differ 3) ->list)" "(1.0 1.0 0.0)"))
    (self %compare (lit differ) other #f))

  ; --- reductions -------------------------------------------------------------
  (method sum (self)
    (doc "The sum of every element: a Float for f64 or f32, an integer
          (wrapping at 64 bits) for i64, a Complex for c128. An f32 sum is
          added up in a double."
      (returns NUMBER "The sum; 0 for no elements")
      (example "((Tensor from '((1 2) (3 4)) 'f64) sum)" "10.0")
      (example "((Tensor range 4 'f64) sum)" "6.0"))
    ((obj-ref (Tensor %fast) 8) (lit sum) (field (lit st))))

  (method mean (self)
    (doc "The mean of every element: a Float, or a Complex for c128."
      (returns NUMBER "The sum over the size")
      (example "((Tensor from '(1 2 3 4)) mean)" "2.5"))
    (let ((n (self size)))
      (if (int= n 0) (Err raise (lit value) "Tensor mean: no elements" ())
        (if (eq? (self encoding) (lit c128))
          (Tensor %make-complex (f-div ((self real) sum) (float-of n)) (f-div ((self imaginary) sum) (float-of n)))
          (f-div (float-of (self sum)) (float-of n))))))

  (method variance (self . (param correction INTEGER "Optional, taken from the count
                                                      before dividing: 1 by default, 0
                                                      for the population variance"))
    (doc "The variance of every element: the sum of the squares of their
          differences from the mean, over the count less the correction.

          The default correction, 1, gives the sample variance; 0 gives the
          population variance. For c128 a difference's square is its squared
          magnitude."
      (returns FLOAT "The variance; a raise unless the count is greater than
                      the correction")
      (example "((Tensor from '(1 2 3 4) 'f64) variance)" "1.66666666666667")
      (example "((Tensor from '(1 2 3 4) 'f64) variance 0)" "1.25")
      (see deviation))
    (let ((n (self size)) (c (if (null? correction) 1 (first correction))))
      (if (int< c n) ()
        (Err raise (lit value) "Tensor variance: needs more elements than the correction" n))
      (let ((d (if (eq? (self encoding) (lit c128)) (self sub (self mean)) ((self as (lit f64)) sub (self mean))))
            (squares (fn (_ t) (float-of ((t mul t) sum)))))
        (f-div (if (eq? (self encoding) (lit c128)) (f-add (squares (d real)) (squares (d imaginary))) (squares d))
               (float-of (int- n c))))))

  (method deviation (self . (param correction INTEGER "Optional, as for variance: 1 by
                                                       default, 0 for the population"))
    (doc "The standard deviation of every element: the square root of the
          variance, with the same correction."
      (known-as "standard deviation" "std")
      (returns FLOAT "The standard deviation")
      (example "((Tensor from '(2 4 4 4 5 5 7 9) 'f64) deviation 0)" "2.0")
      (see variance))
    (fsqrt (if (null? correction) (self variance) (self variance (first correction)))))

  (method quantile (self (param q NUMBER "The fraction, from 0 to 1"))
    (doc "The value with the fraction q of the elements at or below it,
          interpolated linearly: at position `(n - 1) q` among the sorted
          elements, the element there, or between the two either side of it in
          proportion.

          This is Hyndman and Fan's seventh method, the default in numpy and R.
          c128 is refused: complex numbers have no order."
      (returns FLOAT "The quantile; a raise for no elements or a q outside 0 to 1")
      (example "((Tensor from '(1 2 3 4) 'f64) quantile 0.25)" "1.75")
      (see median))
    (let ((n (self size)) (q (float-of q)) (zero (float-of 0)) (one (float-of 1)))
      (if (eq? (self encoding) (lit c128)) (Err raise (lit value) "Tensor quantile: complex numbers have no order" ()) ())
      (if (int= n 0) (Err raise (lit value) "Tensor quantile: no elements" ()) ())
      (if (if (f-lt q zero) #t (f-lt one q)) (Err raise (lit value) "Tensor quantile: q is outside 0 to 1" q) ())
      (let ((xs (List sort (fn (_ a b) (f-lt a b)) (((self as (lit f64)) reshape (list n)) ->list)))
            (h (f-mul (float-of (int- n 1)) q)))
        (let ((lo (Float ->int h)))
          (let ((x (List ref lo xs)))
            (if (int= lo (int- n 1)) x
              (f-add x (f-mul (f-sub h (float-of lo)) (f-sub (List ref (int+ lo 1) xs) x)))))))))

  (method median (self)
    (doc "The middle element once sorted, or the mean of the middle two for an
          even count: the quantile at 1/2. c128 is refused."
      (returns FLOAT "The median; a raise for no elements")
      (example "((Tensor from '(3 1 4 1 5) 'f64) median)" "3.0")
      (example "((Tensor from '(1 2 3 4) 'f64) median)" "2.5")
      (see quantile))
    (self quantile (f-div (float-of 1) (float-of 2))))

  ; --- inside -----------------------------------------------------------------
  (method %st (self) (field (lit st)))
  (method %wrap (self st)
    (let ((c ((class-of self) %result-class st))) (new-from c (list (lit st) st))))
  (method %compare (self which other swap)
    (self %wrap
      ((obj-ref (Tensor %fast) 19) which (field (lit st))
        (if (if (object? other) (instance-of? other Tensor) #f) (other %st) other) swap)))
  (method %zip (self which other)
    (self %wrap
      ((obj-ref (Tensor %fast) 7) which (field (lit st))
        (if (if (object? other) (instance-of? other Tensor) #f) (other %st) other)))))

(Tensor %register! (lit gather) (Tensor %gather-form) (fn (_ compiled) (Tensor %gather-agrees? compiled)))
(Tensor %register! (lit gather-check) (Tensor %gather-check-form) (fn (_ compiled) (Tensor %gather-check-agrees? compiled)))
(Tensor %register! (lit f64-order) (Tensor %order-form) (fn (_ compiled) (Tensor %order-agrees? compiled)))
(Tensor %register! (lit f64-runs) (Tensor %runs-form) (fn (_ compiled) (Tensor %runs-agrees? compiled)))
(Tensor %register! (lit f64-places) (Tensor %places-form) (fn (_ compiled) (Tensor %places-agrees? compiled)))
(Tensor %register! (lit f64-run-ids) (Tensor %run-ids-form) (fn (_ compiled) (Tensor %run-ids-agrees? compiled)))
(Tensor %register! (lit row-pairs) (Tensor %row-pairs-form) (fn (_ compiled) (Tensor %row-pairs-agrees? compiled)))
(Tensor %register! (lit group-folds) (Tensor %group-folds-form) (fn (_ compiled) (Tensor %group-folds-agrees? compiled)))

(doc (provide x/num/tensor Tensor)
  "Tensor: n-dimensional arrays of f64, f32, i64 or c128 packed in bytes, with
   views that share them, broadcasting element-wise arithmetic and reductions
   run in kernels that compile once they have run long enough."
  (example "(((Tensor range 6 'f64) reshape '(2 3)) sum)" "15.0"))
