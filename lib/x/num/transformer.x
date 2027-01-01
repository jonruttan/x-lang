; transformer.x -- Transformer: a language model's forward pass, in GPT-2's layout.
;
; A transformer reads a list of ids, each an item of its vocabulary, and
; answers for every position a score for each item that might come next:
; the logits.  The item scored highest after the last id is the model's
; prediction, and generating is predicting again and again, each id joining
; the list the next is predicted from.
;
;   (Transformer from-file path heads)  -> a model, from a safetensors file
;   (m logits ids)                      -> a Matrix: a row for each id, a column for each item
;   (m predict ids)                     -> the id scored highest after the ids
;   (m generate ids n)                  -> the ids and n more, each the prediction
;                                          from those before it
;   (m release)                         -> the GPU buffers holding the weights given back
;
; The layout is the one GPT-2 is published in.  An id's row of the table
; wte and its position's row of wpe are added.  Each block h.N then adds
; two things to that: its attention, and its perceptron.  Last, the layer
; norm ln_f is taken, and a position's logits are its product with every
; row of wte.
;
;   attention    the layer norm ln_1; c_attn, a weight and a bias, makes a
;                query, a key and a value for each head, side by side; a
;                head's scores are its queries times its keys, over the
;                root of the head's width, masked so that no position sees
;                a later one, and softmaxed along each row; the scores
;                times the head's values are its answer, and the heads'
;                answers side by side go through c_proj
;   perceptron   the layer norm ln_2; c_fc; gelu in its tanh form; c_proj
;
; A weight here has a row for each input and a column for each output, so
; a layer is the input times the weight, plus the bias.
;
; Everything between c_attn and c_proj is one kernel, f32-attention, a
; word form registered with Tensor and run on its lanes.  A tensor
; operation costs its dispatch whatever its size, and a block's attention
; as products, slices and softmaxes is about ten of them for each head:
; in one kernel a block's attention is one.  For a position and a head it
; takes the scores of the positions up to it, keeping the greatest; then
; each score's exponential less that, and their sum; then each column of
; the answer, the values weighed by those and over the sum.
;
; A file does not say how many heads its attention has, so from-file is
; told.  Everything else is read from the tensors' extents.  Tensors are
; kept in f32, whatever the file holds them in.
;
; The products run on the GPU where there is one (x/num/gpu) and through
; Matrix's kernels otherwise.  On the GPU the weights are held there from
; the start, so a product reads them where they lie; only release gives
; their buffers back, and a model is not to be kept in a state image.  The GPU sums in single precision and Matrix
; in double, so logits differ in their last places from one host to
; another, as they do from one framework to another.  Matrix's product
; makes an f64 copy of each operand, wte among them: on a host with no GPU
; a large model costs that copy at every call.
;
; Each block keeps a cache: a row of queries, keys and values for each
; position worked out.  A pass writes its positions' rows there and
; attends to every row up to each, so generate works out the prompt once
; and then one position for each new id.  The pure-x steps between the
; kernels leave garbage, and nothing collects it during a call, so the
; heap is collected every %tf-collect-every blocks, and on the GPU once
; the positions worked out owe Tensor's window.
;
; A tensor operation's cost is mostly its making, and a run on the GPU
; costs its command buffer and its wait whatever it works out.  Where
; the weights are held, generate works out one position at a time, the
; prompt's as well, each as one command buffer of GPU kernels over
; buffers made once (%tf-work, below): nothing is made for a position,
; and the GPU is waited for once.
;
; @copyright 2026 Jon Ruttan
; @license MIT No Attribution (MIT-0)

(module x/num/transformer)
(import x/type/class)
(import x/type/list)
(import x/codec/safetensors)
(import x/num/float float-of fsqrt f-div f-lt)
(import x/num/random)
(import x/num/tensor)
(import x/num/matrix)
(import x/num/neural)
(import x/num/gpu)
(import x/sys/darwin/metal)
(import x/sys/gc)
(import x/tool/word-form word-form-pure)
(import x/core/doors int* int+ int- int/ int% int->ptr int< int= mem-cmp mem-copy mem-set obj-ref ptr->int ptr-ref-word ptr-set-word!
  str->ptr str-make type-of type?)

; --- the place of the greatest element ------------------------------------------
; A kernel of Tensor's lane convention over one contiguous run of singles:
; the run's address in word 0, its length in word 6, the element reached
; in word 7 and the budget in word 8.  The greatest element so far is the
; double 16 and its place word 13; of equal elements the first is kept.
(def %tf-max-at-form
  (let ((x (lit (f32-ref (%mem-ref s 0) (%mem-ref s 7)))))
    (list (lit fn) (lit (self s))
      (list (lit match)
        (lit ((= (%mem-ref s 8) 0) 0))
        (list (lit (< (%mem-ref s 7) (%mem-ref s 6)))
          (list (lit do)
            (list (lit if) (lit (= (%mem-ref s 7) 0))
              (list (lit do) (list (lit f-set!) (lit s) 16 x) (lit (%mem-set! s 13 0)))
              (list (lit if) (list (lit f<) (lit (f-ref s 16)) x)
                (list (lit do) (list (lit f-set!) (lit s) 16 x) (lit (%mem-set! s 13 (%mem-ref s 7))))
                0))
            (lit (%mem-set! s 7 (+ (%mem-ref s 7) 1)))
            (lit (%mem-set! s 8 (- (%mem-ref s 8) 1)))
            (lit (self s))))
        (lit (#t 1))))))

(def %tf-word! (fn (_ s k v) (ptr-set-word! (str->ptr s) (int* k %word-size) v)))
(def %tf-word (fn (_ s k) (ptr-ref-word (str->ptr s) (int* k %word-size))))

; The scratch after a kernel function has run over eight check singles.
(def %tf-check-run
  (fn (_ kern)
    (let ((in (Tensor %check-input (lit f32) (list 3 -2 7 0 -5 9 1 9))) (s (str-make 256)))
      (%tf-word! s 0 (rest in)) (%tf-word! s 6 8) (%tf-word! s 7 0) (%tf-word! s 8 1073741823) (%tf-word! s 13 0)
      (kern (ptr->int (str->ptr s)))
      ; in is held to here, so its address stayed good
      (do in s))))

; Whether the compiled kernel finds the place and the element the pure one does.
(def %tf-agrees?
  (fn (_ compiled)
    (let ((a (%tf-check-run (word-form-pure %tf-max-at-form))) (b (%tf-check-run compiled)))
      ; word 13, and the double 16, 128 bytes in
      (if (int= (%tf-word a 13) (%tf-word b 13))
        (int= (mem-cmp (int->ptr (int+ (ptr->int (str->ptr a)) 128))
                       (int->ptr (int+ (ptr->int (str->ptr b)) 128)) 8) 0)
        #f))))

(Tensor %register! (lit f32-max-at) %tf-max-at-form %tf-agrees?)

; The place of the greatest of COUNT singles at ADDR.
(def %tf-max-at
  (fn (_ addr count)
    ; over a vocabulary the pure kernel takes most of a second, so the
    ; compiled one is made before the first run and not after many
    (Tensor %jit (lit f32-max-at))
    (let ((s (str-make 256)))
      (%tf-word! s 0 addr) (%tf-word! s 6 count) (%tf-word! s 7 0) (%tf-word! s 13 0)
      ((obj-ref (Tensor %fast) 14) (lit f32-max-at) s)
      (%tf-word s 13))))

; --- a place drawn at random ----------------------------------------------------
; A kernel of the lane convention over one contiguous run of singles, the
; scores: each score's share is the exponential of its difference from the
; greatest, over the temperature, and a place is drawn with a chance in
; proportion to its share.  Scratch words: 0 the run's address, 5 the
; place of the least score kept, 6 the run's length, 7 the element
; reached, 8 the budget, 9 the phase, 10 how many scores are kept, 11 how
; many may be, 12 whether the draw is limited to the greatest, 13 the
; place, 14 the kept score reached, 15 the address of the scores kept,
; doubles.  Doubles: 16 the greatest score, 17 a sum, 18 the floor, 19 a
; number from 0 to 1 and then the sum it reaches, 20 the temperature.
;
; Phase 0 reads the scores once and keeps the greatest of them, as many
; as word 11 says and each a different score: 1 where there is no limit.
; A score above the least kept, or any while there is room, is looked
; for among those kept (phase 3); one not there is kept, in place of the
; least once there is no room, and the least is found again (phase 4).
; After the last score the greatest kept and the least, the floor, are
; found (phase 5).  Equal scores are kept once, so scores equal to the
; floor all pass it.  Phase 1 sums the shares of the scores not below the
; floor.  Phase 2 sums them again and stops at the first place where the
; sum passes word 19's part of the whole; the last place kept is the
; answer if rounding leaves none.
(def %tf-variate-form
  (let ((w (fn (_ k) (list (lit %mem-ref) (lit s) k)))
        (w! (fn (_ k v) (list (lit %mem-set!) (lit s) k v)))
        (d (fn (_ k) (list (lit f-ref) (lit s) k)))
        (d! (fn (_ k v) (list (lit f-set!) (lit s) k v))))
    (let ((x (list (lit f32-ref) (w 0) (w 7))) (zero (lit (i->f 0)))
          (kept-at (fn (_ i) (list (lit f-ref) (w 15) i)))
          (keep! (fn (_ i v) (list (lit f-set!) (w 15) i v)))
          (next (w! 7 (list (lit +) (w 7) 1)))
          (spend (w! 8 (list (lit -) (w 8) 1))))
      (let ((share (list (lit f-exp) (list (lit f/) (list (lit f-) x (d 16)) (d 20))))
            (kept (fn (_ then) (list (lit if) (list (lit =) (w 12) 0) then (list (lit if) (list (lit f<) x (d 18)) 0 then))))
            ; the score is looked for among those kept, from the first
            (look (list (lit do) (w! 14 0) (w! 9 3)))
            ; the least kept is found again, from the first
            (least (list (lit do) (w! 14 0) (w! 9 4)))
            ; on to the next score
            (on (list (lit do) (w! 9 0) next)))
        (list (lit fn) (lit (self s))
          (list (lit match)
            (list (list (lit =) (w 8) 0) 0)
            (list (list (lit =) (w 9) 3)
              (list (lit do)
                (list (lit if) (list (lit <) (w 14) (w 10))
                  (list (lit if) (list (lit f=) (kept-at (w 14)) x) on (w! 14 (list (lit +) (w 14) 1)))
                  (list (lit if) (list (lit <) (w 10) (w 11))
                    (list (lit do) (keep! (w 10) x) (w! 10 (list (lit +) (w 10) 1))
                      (list (lit if) (list (lit <) (w 10) (w 11)) on least))
                    (list (lit do) (keep! (w 5) x) least)))
                spend
                (lit (self s))))
            (list (list (lit =) (w 9) 4)
              (list (lit do)
                (list (lit if) (list (lit <) (w 14) (w 10))
                  (list (lit do)
                    (list (lit if) (list (lit =) (w 14) 0)
                      (list (lit do) (d! 18 (kept-at 0)) (w! 5 0))
                      (list (lit if) (list (lit f<) (kept-at (w 14)) (d 18))
                        (list (lit do) (d! 18 (kept-at (w 14))) (w! 5 (w 14)))
                        0))
                    (w! 14 (list (lit +) (w 14) 1)))
                  on)
                spend
                (lit (self s))))
            (list (list (lit =) (w 9) 5)
              (list (lit do)
                (list (lit if) (list (lit <) (w 14) (w 10))
                  (list (lit do)
                    (list (lit if) (list (lit =) (w 14) 0)
                      (list (lit do) (d! 16 (kept-at 0)) (d! 18 (kept-at 0)))
                      (list (lit do)
                        (list (lit if) (list (lit f<) (d 16) (kept-at (w 14))) (d! 16 (kept-at (w 14))) 0)
                        (list (lit if) (list (lit f<) (kept-at (w 14)) (d 18)) (d! 18 (kept-at (w 14))) 0)))
                    (w! 14 (list (lit +) (w 14) 1)))
                  (list (lit do) (w! 9 1) (d! 17 zero) (w! 7 0)))
                spend
                (lit (self s))))
            (list (list (lit <) (w 7) (w 6))
              (list (lit do)
                (list (lit if) (list (lit =) (w 9) 0)
                  (list (lit if) (list (lit <) (w 10) (w 11)) look
                    (list (lit if) (list (lit f<) (d 18) x) look 0))
                  (list (lit if) (list (lit =) (w 9) 1)
                    (kept (d! 17 (list (lit f+) (d 17) share)))
                    (kept (list (lit do)
                            (d! 17 (list (lit f+) (d 17) share))
                            (w! 13 (w 7))
                            (list (lit if) (list (lit f<) (d 19) (d 17)) (w! 7 (list (lit -) (w 6) 1)) 0)))))
                ; a score being looked for is not yet done with
                (list (lit if) (list (lit =) (w 9) 3) 0 next)
                spend
                (lit (self s))))
            (list (list (lit =) (w 9) 0)
              (list (lit do) (w! 14 0) (w! 9 5) (lit (self s))))
            (list (list (lit =) (w 9) 1)
              (list (lit do) (d! 19 (list (lit f*) (d 19) (d 17))) (d! 17 zero) (w! 9 2) (w! 7 0) (lit (self s))))
            (lit (#t 1))))))))

; A double stored at double I of address A: made the first time it is
; wanted and kept, since making it walks the form.
(def %tf-fset-cell (pair () ()))
(def %tf-fset
  (fn (_ a i v)
    (if (null? (first %tf-fset-cell))
      (%set-first! %tf-fset-cell (word-form-pure (lit (fn (_ a i v) (f-set! a i v)))))
      ())
    ((first %tf-fset-cell) a i v)))

; A scratch for the kernel: COUNT singles at ADDR, U a Float from 0 to 1,
; TEMPERATURE a Float, MAX how many of the greatest are kept, or nil.
; The scores the kernel keeps follow the scratch's 256 bytes, a double
; each: as many as MAX, and no more than there are scores.
(def %tf-variate-scratch
  (fn (_ addr count u temperature max)
    (let ((keep (if (null? max) 1 (if (int< count max) count max))))
      (let ((bytes (int+ 256 (int* 8 (if (int< keep 1) 1 keep)))))
        (let ((s (str-make bytes)))
          (mem-set (str->ptr s) 0 bytes)
          (%tf-word! s 0 addr) (%tf-word! s 6 count)
          (%tf-word! s 11 keep) (%tf-word! s 12 (if (null? max) 0 1))
          (%tf-word! s 15 (int+ (ptr->int (str->ptr s)) 256))
          (%tf-fset (ptr->int (str->ptr s)) 19 (first u))
          (%tf-fset (ptr->int (str->ptr s)) 20 (first temperature))
          s)))))

; The scratch after a kernel function has drawn among the three greatest
; of eight check singles, at a temperature of 2 and three fifths of the way.
(def %tf-variate-check-run
  (fn (_ kern)
    (let ((in (Tensor %check-input (lit f32) (list 3 -2 7 0 -5 9 1 9))))
      (let ((s (%tf-variate-scratch (rest in) 8 (f-div (float-of 3) (float-of 5)) (float-of 2) 3)))
        (%tf-word! s 8 1073741823)
        (kern (ptr->int (str->ptr s)))
        ; in is held to here, so its address stayed good
        (do in s)))))

; Whether the compiled kernel draws the place the pure one does, with the same sum.
(def %tf-variate-agrees?
  (fn (_ compiled)
    (let ((a (%tf-variate-check-run (word-form-pure %tf-variate-form))) (b (%tf-variate-check-run compiled)))
      ; word 13, and the double 17, 136 bytes in
      (if (int= (%tf-word a 13) (%tf-word b 13))
        (int= (mem-cmp (int->ptr (int+ (ptr->int (str->ptr a)) 136))
                       (int->ptr (int+ (ptr->int (str->ptr b)) 136)) 8) 0)
        #f))))

(Tensor %register! (lit f32-variate-at) %tf-variate-form %tf-variate-agrees?)

; A place drawn from COUNT singles at ADDR.
(def %tf-variate-at
  (fn (_ addr count u temperature max)
    (Tensor %jit (lit f32-variate-at))
    (let ((s (%tf-variate-scratch addr count u temperature max)))
      ((obj-ref (Tensor %fast) 14) (lit f32-variate-at) s)
      (%tf-word s 13))))

; The function that picks an id from scores, (fn (_ ADDR COUNT)): the
; greatest with no RANDOM and no OPTIONS, else a draw from RANDOM with
; OPTIONS, an optional temperature and max.
(def %tf-picking
  (fn (_ random options)
    (if (if (null? random) (null? options) #f) %tf-max-at (%tf-drawing random options))))

(def %tf-drawing
  (fn (_ random options)
    (let ((temperature (if (null? options) 1 (first options)))
          (max (if (if (null? options) #t (null? (rest options))) () (first (rest options)))))
      (if (if (object? random) (instance-of? random Random) #f) ()
        (Err raise (lit type) "Transformer: not a Random" random))
      (if (if (null? max) #t (if (type? max (type-of 0)) (int< 0 max) #f)) ()
        (Err raise (lit value) "Transformer: max is an integer above 0" max))
      (let ((t (guard (_ ()) (float-of temperature))))
        (if (if (null? t) #f (f-lt (float-of 0) t)) ()
          (Err raise (lit value) "Transformer: the temperature is a number above 0" temperature))
        (fn (_ addr count) (%tf-variate-at addr count (random float) t max))))))

; --- the pieces ---------------------------------------------------------------------
; a times b: on the GPU where there is one, else by Matrix's kernels, cast
; back to f32.  a has two axes; b has two, or one and is a column.
(def %tf-product
  (fn (_ a b)
    (if (Gpu available?) (Gpu product a b)
      (((Matrix %make (a %st)) product b) as (lit f32)))))

; A held product's buffer given back: a product of a held weight is held,
; and nothing else gives its buffer back.
(def %tf-done (fn (_ p) (if (Gpu held? p) (Gpu release p) ())))

; A layer: x times the weight, plus the bias along each row.  The sum is a
; fresh tensor, so the product is done with once it is made.
(def %tf-layer
  (fn (_ x layer)
    (let ((p (%tf-product x (first layer))))
      (let ((r (p add (rest layer))))
        (%tf-done p)
        r))))

; A tensor as f32.
(def %tf-f32 (fn (_ t) (if (eq? (t encoding) (lit f32)) t (t as (lit f32)))))

; --- attention ----------------------------------------------------------------------
; A kernel of Tensor's lane convention.  Scratch words: 0 the address of
; the queries, keys and values, a row for each position, the three side
; by side and each a head after another; 1 the address of a row of
; doubles, a score for each position; 2 the address of the answer, a row
; for each position worked out; 3 the positions; 4 the width; 5 a head's
; width; 8 the budget; 9 the phase; 10 the position; 11 the head; 12 the
; position attended to; 13 the column within the head; 14 the heads; 15
; the first position worked out, whose answer is the answer's row 0: the
; positions before it are attended to and not worked out.  Doubles: 16
; the sum being made, 17 the greatest score, 18 the exponentials' sum, 19
; the root of a head's width.
;
; Phase 0 makes a score for each position up to this one, a column of
; the head at a step, and keeps the greatest.  Phase 1 turns each score
; into its exponential less the greatest, and sums them.  Phase 2 makes
; each column of the answer, a position attended to at a step.  A step is
; one visit, and takes one from the budget.
(def %tf-attention-form
  (let ((w (fn (_ k) (list (lit %mem-ref) (lit s) k)))
        (w! (fn (_ k v) (list (lit %mem-set!) (lit s) k v)))
        (d (fn (_ k) (list (lit f-ref) (lit s) k)))
        (d! (fn (_ k v) (list (lit f-set!) (lit s) k v))))
    (let ((add (fn (_ a b) (list (lit +) a b))) (mul (fn (_ a b) (list (lit *) a b))))
      ; element (ROW, PART, the head's column) of the queries, keys and values
      (let ((qkv (fn (_ row part)
                   (list (lit f32-ref) (w 0)
                     (add (add (mul row (mul 3 (w 4))) (mul part (w 4))) (add (mul (w 11) (w 5)) (w 13))))))
            (score (fn (_) (list (lit f-ref) (w 1) (w 12))))
            (score! (fn (_ v) (list (lit f-set!) (w 1) (w 12) v)))
            (zero (lit (i->f 0)))
            (next (fn (_ k) (w! k (add (w k) 1))))
            (upto? (list (lit <) (w 12) (add (w 10) 1))))
        (list (lit fn) (lit (self s))
          (list (lit match)
            (list (list (lit =) (w 8) 0) 0)
            (list (list (lit =) (w 10) (w 3)) 1)
            (list (lit #t)
              (list (lit do)
                (list (lit if) (list (lit =) (w 9) 0)
                  (list (lit if) (list (lit <) (w 13) (w 5))
                    (list (lit do)
                      (d! 16 (list (lit f+) (d 16) (list (lit f*) (qkv (w 10) 0) (qkv (w 12) 1))))
                      (next 13))
                    (list (lit do)
                      (d! 16 (list (lit f/) (d 16) (d 19)))
                      (score! (d 16))
                      (list (lit if) (list (lit =) (w 12) 0) (d! 17 (d 16))
                        (list (lit if) (list (lit f<) (d 17) (d 16)) (d! 17 (d 16)) 0))
                      (d! 16 zero) (w! 13 0) (next 12)
                      (list (lit if) upto? 0
                        (list (lit do) (w! 9 1) (w! 12 0) (d! 18 zero)))))
                  (list (lit if) (list (lit =) (w 9) 1)
                    (list (lit if) upto?
                      (list (lit do)
                        (score! (list (lit f-exp) (list (lit f-) (score) (d 17))))
                        (d! 18 (list (lit f+) (d 18) (score)))
                        (next 12))
                      (list (lit do) (w! 9 2) (w! 12 0) (w! 13 0) (d! 16 zero)))
                    (list (lit if) (list (lit <) (w 13) (w 5))
                      (list (lit if) upto?
                        (list (lit do)
                          (d! 16 (list (lit f+) (d 16) (list (lit f*) (score) (qkv (w 12) 2))))
                          (next 12))
                        (list (lit do)
                          (list (lit f32-set!) (w 2)
                            (add (mul (list (lit -) (w 10) (w 15)) (w 4)) (add (mul (w 11) (w 5)) (w 13)))
                            (list (lit f/) (d 16) (d 18)))
                          (d! 16 zero) (w! 12 0) (next 13)))
                      (list (lit do)
                        (w! 9 0) (w! 12 0) (w! 13 0) (d! 16 zero) (next 11)
                        (list (lit if) (list (lit =) (w 11) (w 14))
                          (list (lit do) (w! 11 0) (next 10))
                          0)))))
                (w! 8 (list (lit -) (w 8) 1))
                (lit (self s))))))))))

; A scratch for the attention kernel: the queries, keys and values at
; address made, the answer at address out, for count positions, of which
; those from from on are worked out.  The row of scores is held in the
; scratch's pair, which the caller keeps.
(def %tf-attention-scratch
  (fn (_ made out count width heads from)
    (let ((s (str-make 256)) (scores (str-make (int* 8 (if (int< count 1) 1 count))))
          (fset (word-form-pure (lit (fn (_ a i v) (f-set! a i v))))))
      (mem-set (str->ptr s) 0 256)
      (%tf-word! s 0 made) (%tf-word! s 1 (ptr->int (str->ptr scores))) (%tf-word! s 2 out)
      (%tf-word! s 3 count) (%tf-word! s 4 width) (%tf-word! s 5 (int/ width heads)) (%tf-word! s 14 heads)
      (%tf-word! s 10 from) (%tf-word! s 15 from)
      (fset (ptr->int (str->ptr s)) 16 (first (float-of 0)))
      (fset (ptr->int (str->ptr s)) 19 (first (fsqrt (float-of (int/ width heads)))))
      (pair s scores))))

; The answer's bytes after a kernel function has run over the check
; problem: 3 positions, a width of 4 and 2 heads, the elements quarters.
(def %tf-attention-check-run
  (fn (_ kern)
    (let ((f (Tensor %fast)))
      (let ((made ((obj-ref f 4) (lit f32) (list 3 12))) (out ((obj-ref f 4) (lit f32) (list 3 4)))
            (put ((obj-ref f 6) (lit f32))))
        ((fn (go i)
           (if (int< i 36)
             (do (put ((obj-ref f 13) made) i (f-div (float-of (int- (int% (int+ 3 (int* 7 i)) 11) 5)) (float-of 4)))
                 (go (int+ i 1)))
             ()))
          0)
        (let ((sc (%tf-attention-scratch ((obj-ref f 13) made) ((obj-ref f 13) out) 3 4 2 0)))
          (%tf-word! (first sc) 8 1073741823)
          (kern (ptr->int (str->ptr (first sc))))
          ; made and the scratch are held to here, so their addresses stayed good
          (do made sc (List ref 4 out)))))))

(def %tf-attention-agrees?
  (fn (_ compiled)
    (int= (mem-cmp (str->ptr (%tf-attention-check-run (word-form-pure %tf-attention-form)))
                   (str->ptr (%tf-attention-check-run compiled)) 48)
          0)))

(Tensor %register! (lit f32-attention) %tf-attention-form %tf-attention-agrees?)

; One block's attention of x, whose rows are the positions from from on:
; attend, a (WEIGHT . BIAS), makes their queries, keys and values, which
; are written into the block's cache at those positions' rows; the kernel
; makes the heads' answers side by side for those positions, attending to
; every position the cache holds up to each; and project, another, takes
; them through c_proj.
(def %tf-attention
  (fn (_ x attend project heads cache from)
    (let ((f (Tensor %fast)) (made (%tf-f32 (%tf-layer x attend))))
      (let ((st (if ((obj-ref f 3) (made %st)) (made %st) ((obj-ref f 10) (made %st) (lit f32)))))
        (let ((count (first (List ref 1 st))) (across (first (rest (List ref 1 st)))))
          (let ((width (int/ across 3)) (row (int* 4 across)))
            (mem-copy (int->ptr (int+ ((obj-ref f 13) cache) (int* from row)))
                      (int->ptr ((obj-ref f 13) st)) (int* count row))
            (let ((out ((obj-ref f 4) (lit f32) (list count width))))
              (let ((sc (%tf-attention-scratch ((obj-ref f 13) cache) ((obj-ref f 13) out)
                          (int+ from count) width heads from)))
                ((obj-ref f 14) (lit f32-attention) (first sc))
                ; st, the cache and the scratch are held to here, so their addresses stayed good
                (do st cache sc (%tf-layer (Matrix %make out) project))))))))))

; A cache for each block: room for the queries, keys and values of rows
; positions, a row of them for each.
(def %tf-caches
  (fn (_ m rows)
    (let ((f (Tensor %fast)) (across (int* 3 (m %width))))
      (List map (fn (_ b) ((obj-ref f 4) (lit f32) (list rows across))) (m %blocks)))))

; The blocks between collections.  A block's operations leave about
; 700,000 objects behind on GPT-2, and Tensor's own window is 4,400,000.
(def %tf-collect-every 4)

; The model's last hidden rows, after ln_f, for ids at the positions from
; from on, one row for each; caches holds a cache for each block, with
; room for those positions, and the positions before them already in it.
(def %tf-hidden
  (fn (_ m ids from caches)
    (let ((count (List length ids)) (heads (m %heads)))
      (if (int= count 0) (Err raise (lit value) "Transformer: there are no ids" ()) ())
      (if (int< (m %context) (int+ from count))
        (Err raise (lit value) "Transformer: more ids than the model has positions" (list (int+ from count) (m %context))) ())
      ((fn (go blocks cs x n)
         (if (null? blocks)
           (Neural layer-norm x (first (m %norm)) (rest (m %norm)))
           (let ((b (first blocks)))
             (let ((x (x add (%tf-attention (Neural layer-norm x (first (List ref 0 b)) (rest (List ref 0 b)))
                                (List ref 1 b) (List ref 2 b) heads (first cs) from))))
               (let ((x (x add (%tf-layer
                                 (Neural gelu (%tf-layer (Neural layer-norm x (first (List ref 3 b)) (rest (List ref 3 b)))
                                                (List ref 4 b))
                                   (lit tanh))
                                 (List ref 5 b)))))
                 (if (int= (int% n %tf-collect-every) 0) (Heap collect) ())
                 (go (rest blocks) (rest cs) x (int+ n 1)))))))
        (m %blocks)
        caches
        ((Neural embed (m %items) ids) add (Neural embed (m %positions) (List range from (int+ from count))))
        1))))

; The id PICK takes from the scores after the last of the hidden rows h:
; PICK is (fn (_ ADDR COUNT)) over the scores as singles.
(def %tf-next
  (fn (_ m h pick)
    (let ((f (Tensor %fast)) (count (first (h extent))))
      (let ((scores (%tf-product (m %items) ((h slice 0 (int- count 1) count) reshape (list (m %width))))))
        (let ((st ((%tf-f32 scores) %st)))
          (let ((at (pick ((obj-ref f 13) st) ((obj-ref f 1) (List ref 1 st)))))
            (%tf-done scores)
            ; st is held to here, so its address stayed good
            (do st at)))))))

; --- one new position, on the GPU -------------------------------------------------
; A run on the GPU costs its command buffer and its wait whatever it works
; out, and a position's work is about 130 small steps.  Where the weights
; are held, generate makes the work for one position once (%tf-work),
; records it as a pass and runs the pass for each position (Gpu %pass): a
; kernel for each kind of step, over buffers made once.  The rows worked
; in are shared by every block, since the steps run in order.
;
;   embed    an id's row of the items plus its position's row
;   layer    a row times a weight: a column's sum in 32 parts
;   layer-store, layer-add, layer-gelu
;            the parts added up with the bias, and the row written into the
;            block's cache, added into the row, or its gelu taken
;   norm     a row less its mean and over its deviation, times a gain, plus a bias, by one team
;   attend   the position's attention over the cache's rows up to it, a head to a team
;   score    the normed row times each row of the items, a row to a team
;   best     the place of the greatest score: the greatest of each share, then of those
;
; The GPU works in single precision throughout, where the kernels of the
; general pass sum in double: a score differs in its last places between
; the two, as it does between one host and another.
;
; The work is (STEP . RELEASE).  STEP takes an id, its position and the
; function that picks the next id from the scores, or nil when none is
; wanted: it works the position out, and answers the id picked or nil.
; RELEASE gives the buffers back.  A model keeps its work from one
; generate to the next (%tf-work-for), and release gives it back.
; The kernels are grid forms (x/tool/grid-form), which each GPU backend
; turns into what its device takes.  norm, attend and score are each run
; by a team: a member takes a share of the sum, the elements
; member, member + team and on, and team-sum adds the shares up.
;
; A Float a kernel needs is named in its form and put there by %tf-form.
(def %tf-floats
  (list (pair (lit %half) (float-of "0.5")) (pair (lit %one) (float-of 1))
        (pair (lit %ten) (float-of 10)) (pair (lit %-ten) (float-of -10))
        (pair (lit %gelu-root) (float-of "0.7978845608028654"))
        (pair (lit %gelu-cube) (float-of "0.044715"))
        (pair (lit %norm-floor) (float-of "0.00001"))))
(def %tf-form
  (fn (self form)
    (match
      ((pair? form) (pair (self (first form)) (self (rest form))))
      ((symbol? form) (let ((e (Assoc entry form %tf-floats))) (if (null? e) form (rest e))))
      (#t form))))

; A half is a 16-bit float.  A device that reads a weight as halves
; reads half the bytes a weight of singles takes, and on Metal a
; position's time follows the bytes its weights take.  So where the
; device takes halves, a layer's first step and a score step read their
; weight from a copy made of halves, kept with the model
; (%tf-halves-of).  Every other buffer holds singles, and the sums are
; singles.  A half keeps about three decimal digits of a weight, so the
; scores differ a little from those worked out on singles.
(def %tf-halves-here
  (fn (_) (same? (Gpu %backend) Metal)))

; FORM with its loads and stores of the buffer NAME made a half's.
(def %tf-halved
  (fn (self form name)
    (if (pair? form)
      (let ((args (List map (fn (_ x) (self x name)) (rest form))))
        (match
          ((not (and (pair? (rest form)) (eq? (first (rest form)) name))) (pair (self (first form) name) args))
          ((eq? (first form) 'f32-ref) (pair 'f16-ref args))
          ((eq? (first form) 'f32-set!) (pair 'f16-set! args))
          (#t (pair (first form) args))))
      form)))

; A point for each single of FROM, which stores it in TO as a half.
(def %tf-to-f16-form
  '(fn (_ from to) (f16-set! to at-x (f32-ref from at-x))))

; A layer is two steps.  The first's grid is the layer's columns over a
; count across, rounded up, and 32 down: a thread takes that many columns
; and sums a share of their products, every 32nd, into a row of parts.
; Each float of the input it reads serves each of its columns, so a
; device that reads memory one float at a time, as V3D does, reads the
; input that many times less often than with a column to a thread, and
; has that many reads of the weight in flight at once.
;
; The count, and which columns a thread takes, are the device's to settle
; (%tf-layer-choice).  dims: the rows of the weight, its columns, BASE and
; STRIDE: a thread's first column is its place across times BASE, and the
; others are STRIDE apart.  Side by side, BASE the count and STRIDE 1, is
; the faster where memory is read a float at a time; spread, BASE 1 and
; STRIDE the columns over the count, keeps neighbouring threads on
; neighbouring floats of a weight's row, which is what Metal's devices
; want.  Each column's products are summed in the same order either way,
; so the two answer the same parts.  A column past the last is read as
; the thread's first and not written.

; The names a layer form gives a thread's columns and their sums: a
; thread of a count takes that many of each.
(def %tf-layer-column-names (lit (c c1 c2 c3 c4 c5 c6 c7)))
(def %tf-layer-sum-names (lit (s0 s1 s2 s3 s4 s5 s6 s7)))

; The layer form for a thread of COUNT columns, at most eight.
(def %tf-layer-form-of
  (fn (_ count)
    (let ((cs (List take count %tf-layer-column-names))
          (ss (List take count %tf-layer-sum-names))
          (later (List range 1 count))
          (at (fn (_ i) (list (lit +) (lit c) (list (lit *) i (lit stride))))))
      (let ((inside (fn (_ i) (list (lit <) (at i) (lit k)))))
        (list (lit fn) (lit (_ a w part dims))
          (list (lit let) (lit ((m (i32-ref dims 0)) (k (i32-ref dims 1)) (base (i32-ref dims 2)) (stride (i32-ref dims 3))))
            (list (lit let) (lit ((c (* base at-x)) (step (* 32 k))))
              (list (lit let)
                    (List map (fn (_ i) (list (List ref i cs) (list (lit if) (inside i) (at i) (lit c)))) later)
                    (list (lit let) (lit go)
                          (List append (lit ((j at-y) (r (* at-y k)))) (List map (fn (_ s) (list s (lit (i->f 0)))) ss))
                          (list (lit if) (lit (< j m))
                                (list (lit let) (lit ((v (f32-ref a j))))
                                      (List append (lit (go (+ j 32) (+ r step)))
                                        (List map (fn (_ i)
                                                    (list (lit f+) (List ref i ss)
                                                          (list (lit f*) (lit v) (list (lit f32-ref) (lit w) (list (lit +) (lit r) (List ref i cs))))))
                                                  (List range 0 count))))
                                (list (lit let) (lit ((o (* at-y k))))
                                      (pair (lit do)
                                            (pair (lit (f32-set! part (+ o c) s0))
                                                  (List map (fn (_ i)
                                                              (list (lit if) (inside i)
                                                                    (list (lit f32-set!) (lit part) (list (lit +) (lit o) (List ref i cs)) (List ref i ss))))
                                                            later))))))))))))))

; The counts a layer's thread may take, each with the name its kernel's
; pipeline is kept under and its form.  V3D runs a thread of 8 the faster
; than one of 4; 16 runs slower than 8 on V3D.
(def %tf-layer-counts
  (List map (fn (_ e) (list (first e) (rest e) (%tf-layer-form-of (first e))))
    (list (pair 4 (lit layer-4)) (pair 8 (lit layer-8)))))

; The same for a weight of halves.
(def %tf-layer-counts-halves
  (List map (fn (_ e) (list (first e) (rest e) (%tf-halved (%tf-layer-form-of (first e)) 'w)))
    (list (pair 4 'layer-4-f16) (pair 8 'layer-8-f16))))

; The most columns a layer's thread takes on Metal.  A pass there that
; runs the kernel of 8 can stop with a GPU hang error
; (kIOGPUCommandBufferCallbackErrorHang), and Metal runs 4 the faster, so
; Metal is never given the kernel of 8, to time or to run.
(def %tf-layer-metal-most 4)

; The entries this host's device may take: of %tf-layer-counts-halves
; where it reads a weight as halves, else of %tf-layer-counts.
(def %tf-layer-counts-here
  (fn (_)
    (let ((counts (if (%tf-halves-here) %tf-layer-counts-halves %tf-layer-counts)))
      (if (same? (Gpu %backend) Metal)
        (List filter (fn (_ e) (if (int< %tf-layer-metal-most (first e)) #f #t)) counts)
        counts))))

; A layer's choice is (ENTRY ADJACENT): an entry from
; %tf-layer-counts-here, and whether its columns are side by side.

; The threads across a layer step of COLS columns, COUNT to a thread.
(def %tf-layer-across
  (fn (_ cols count)
    (int/ (int+ cols (int- count 1)) count)))

; A layer's dims for ROWS by COLS, taken as CHOICE says.
(def %tf-layer-dims
  (fn (_ rows cols choice)
    (let ((count (first (first choice))))
      (if (List ref 1 choice)
        (list rows cols count 1)
        (list rows cols 1 (%tf-layer-across cols count))))))

; The first step of a layer of COLS columns, taken as CHOICE says: A the
; input row, W the weight, of halves where the device takes them, PART
; the parts, DIMS its dims.
(def %tf-layer-step
  (fn (_ choice a w part dims cols)
    (let ((e (first choice)))
      (Gpu %step (List ref 1 e) (List ref 2 e) (list a w part dims) (%tf-layer-across cols (first e)) 32))))

; The layout this host's layer steps take: nil to measure, or (COUNT
; LAYOUT), as (Transformer %layout) sets it.  The specs set it to run each.
(def %tf-layout (pair () ()))

; Microseconds from one (Sys time-of-day) to another.
(def %tf-elapsed
  (fn (_ from to)
    (int+ (int* 1000000 (int- (first to) (first from))) (int- (rest to) (rest from)))))

; The time of STEPS on the device, in microseconds: a pass of them is run
; once to be made ready, then three times, and the least of the three is
; their time.
(def %tf-steps-time
  (fn (_ steps)
    (let ((p (Gpu %pass steps)))
      (Gpu %pass-run p)
      (let ((least
              (let go ((i 0) (best ()))
                (if (int< i 3)
                  (let ((from (Sys time-of-day)))
                    (Gpu %pass-run p)
                    (let ((t (%tf-elapsed from (Sys time-of-day))))
                      (go (int+ i 1) (if (null? best) t (if (int< t best) t best)))))
                  best))))
        (Gpu %pass-done p)
        least))))

; The layer steps a choice is timed over, in one pass.  On Metal one step
; takes about the time a pass takes to start, so a pass of one step times
; the start and not the step; a model's pass has dozens of them.
(def %tf-layer-trial-steps 8)

; The choices measured on this host so far, each as ((ROWS . COLS) .
; CHOICE).  The device does not change, so work made later for a weight
; of the same extent takes the choice measured first.
(def %tf-layer-chosen (pair () ()))

; The choice the device runs a layer step fastest with: A the input row,
; W the weight, PART the parts, ROWS by COLS the weight's extent.  Only
; the counts the device may take are timed.  Of equal times the earlier
; in %tf-layer-counts is kept, side by side first.
(def %tf-layer-measure
  (fn (_ a w part rows cols)
    (let ((timed
            (List flat-map
              (fn (_ e)
                (List map
                  (fn (_ adjacent)
                    (let ((choice (list e adjacent)))
                      (let ((dims (Gpu %words (%tf-layer-dims rows cols choice))))
                        (let ((t (%tf-steps-time
                                   (let ((step (%tf-layer-step choice a w part dims cols)))
                                     (List map (fn (_ i) step) (List range 0 %tf-layer-trial-steps))))))
                          (Gpu %words-done dims)
                          (Heap collect)
                          (pair t choice)))))
                  (list #t #f)))
              (%tf-layer-counts-here))))
      (rest (List fold (fn (_ best x) (if (int< (first x) (first best)) x best))
              (first timed) (rest timed))))))

; The choice a layer step of a weight ROWS by COLS takes: the one
; (Transformer %layout) forced, else the one measured for that extent,
; measured now if it has not been.
(def %tf-layer-choice
  (fn (_ a w part rows cols)
    (let ((forced (first %tf-layout)))
      (if (null? forced)
        (let ((known (List find (fn (_ k) (if (= (first (first k)) rows) (= (rest (first k)) cols) #f))
                       (first %tf-layer-chosen))))
          (if (null? known)
            (let ((choice (%tf-layer-measure a w part rows cols)))
              (%set-first! %tf-layer-chosen (pair (pair (pair rows cols) choice) (first %tf-layer-chosen)))
              choice)
            (rest known)))
        (let ((e (List find (fn (_ e) (= (first e) (first forced))) %tf-layer-counts))
              (here (List find (fn (_ h) (= (first h) (first forced))) (%tf-layer-counts-here))))
          (match
            ((null? e)
             (Err raise (lit value) "Transformer: a layer's thread takes 4 or 8 columns" (first forced)))
            ((null? here)
             (Err raise (lit value) "Transformer: this device's layer threads do not take that many columns" (first forced)))
            (#t (list here (eq? (List ref 1 forced) (lit adjacent))))))))))

; The second adds a column's 32 parts up with its bias, and does with the
; sum v what the layer is for: BUFFERS are the kernel's own after the
; parts and the bias, and WRITE the form that stores v.
(def %tf-layer-end
  (fn (_ buffers write)
    (%tf-form
      (list (lit fn) (pair (lit _) (pair (lit part) (pair (lit bias) (List append buffers (lit (dims))))))
        (list (lit let)
              (lit ((v (f+ (let go ((i 0) (s (i->f 0)))
                             (if (< i 32) (go (+ i 1) (f+ s (f32-ref part (+ (* i (i32-ref dims 1)) at-x)))) s))
                           (f32-ref bias at-x)))))
              write)))))

; The place of the greatest score, for the pick that wants it, in two
; steps.  The first's grid is as many threads as dims says: each finds
; the greatest of a share of the scores, every so-manieth, and writes it
; and its place.  The second, one thread, finds the greatest of those.
; Of equal scores the first is kept, as f32-max-at keeps it.
; dims: the scores' count, the threads.
(def %tf-best-part-form
  (lit (fn (_ scores values places dims)
         (let ((n (i32-ref dims 0)) (c (i32-ref dims 1)))
           (if (< at-x n)
             (let go ((j (+ at-x c)) (v (f32-ref scores at-x)) (i at-x))
               (if (< j n)
                 (if (f< v (f32-ref scores j)) (go (+ j c) (f32-ref scores j) j) (go (+ j c) v i))
                 (do (f32-set! values at-x v) (i32-set! places at-x i)))))))))

(def %tf-best-form
  (lit (fn (_ values places best dims)
         (let ((n (i32-ref dims 0)) (c (i32-ref dims 1)))
           (let ((count (if (< n c) n c)))
             (let go ((k 1) (v (f32-ref values 0)) (i (i32-ref places 0)))
               (if (< k count)
                 (let ((ov (f32-ref values k)) (oi (i32-ref places k)))
                   (if (f< v ov) (go (+ k 1) ov oi)
                     (if (f= v ov)
                       (if (< oi i) (go (+ k 1) ov oi) (go (+ k 1) v i))
                       (go (+ k 1) v i))))
                 (i32-set! best 0 i))))))))


; The queries, keys and values, written into the block's cache at the
; position.  place: the position.
(def %tf-layer-store-form
  (%tf-layer-end (lit (cache place))
    (lit (f32-set! cache (+ (* (i32-ref place 0) (i32-ref dims 1)) at-x) v))))

; A layer whose row is added into the row x.
(def %tf-layer-add-form
  (%tf-layer-end (lit (x)) (lit (f32-set! x at-x (f+ (f32-ref x at-x) v)))))

; A layer whose row's gelu is taken, the tanh form.  tanh's argument is
; kept within 10 of 0: past that a single's tanh is 1 or -1 exactly, and a
; GPU's tanh of a large number can be not a number.
(def %tf-layer-gelu-form
  (%tf-layer-end (lit (h))
    (lit (let ((u (f* %gelu-root (f+ v (f* %gelu-cube (f* v (f* v v)))))))
           (let ((u (if (f< u %-ten) %-ten (if (f< %ten u) %ten u))))
             (f32-set! h at-x (f* (f* %half v) (f+ %one (f-tanh u)))))))))

; A score is a row of the items times the normed row.  It is worked out
; in one of four ways, as the device runs fastest (%tf-score-way): a row
; to a team, a row to a thread, four rows to a thread, or as a layer.  dims: the
; width, and the items' count.
;
; A row to a team: a member takes every team's-width-th four floats of
; the row, so neighbouring members read neighbouring floats, four at a
; time; the floats past the last four are taken one at a time.
(def %tf-score-form
  (lit (fn (_ items x out dims)
         (let ((w (i32-ref dims 0)))
           (let ((r (* at-x w)) (fours (/ w 4)))
             (let ((sum (team-sum
                          (let last ((j (+ (* 4 fours) member))
                                     (s (let go ((j member) (s (i->f 0)))
                                          (if (< j fours)
                                            (let ((at (* 4 j)))
                                              (go (+ j team)
                                                  (f+ s (f+ (f+ (f* (f32-ref items (+ r at)) (f32-ref x at))
                                                                (f* (f32-ref items (+ r (+ at 1))) (f32-ref x (+ at 1))))
                                                            (f+ (f* (f32-ref items (+ r (+ at 2))) (f32-ref x (+ at 2)))
                                                                (f* (f32-ref items (+ r (+ at 3))) (f32-ref x (+ at 3))))))))
                                            s))))
                            (if (< j w)
                              (last (+ j team) (f+ s (f* (f32-ref items (+ r j)) (f32-ref x j))))
                              s)))))
               (if (= member 0) (f32-set! out at-x sum))))))))

; A row to a thread, which sums it alone: no team-sum, whose shared
; memory a device such as V3D reads as slowly as any other.
(def %tf-score-row-form
  (lit (fn (_ items x out dims)
         (let ((w (i32-ref dims 0)))
           (let ((r (* at-x w)))
             (f32-set! out at-x
               (let go ((j 0) (s (i->f 0)))
                 (if (< j w) (go (+ j 1) (f+ s (f* (f32-ref items (+ r j)) (f32-ref x j)))) s))))))))

; Four rows to a thread: each float of the normed row it reads serves the
; four.  A row past the last is read as the thread's first and not
; written.
(def %tf-score-rows-form
  (lit (fn (_ items x out dims)
         (let ((w (i32-ref dims 0)) (n (i32-ref dims 1)))
           (let ((i (* 4 at-x)))
             (let ((i1 (if (< (+ i 1) n) (+ i 1) i)) (i2 (if (< (+ i 2) n) (+ i 2) i)) (i3 (if (< (+ i 3) n) (+ i 3) i)))
               (let ((r0 (* i w)) (r1 (* i1 w)) (r2 (* i2 w)) (r3 (* i3 w)))
                 (let go ((j 0) (s0 (i->f 0)) (s1 (i->f 0)) (s2 (i->f 0)) (s3 (i->f 0)))
                   (if (< j w)
                     (let ((v (f32-ref x j)))
                       (go (+ j 1) (f+ s0 (f* v (f32-ref items (+ r0 j)))) (f+ s1 (f* v (f32-ref items (+ r1 j))))
                                   (f+ s2 (f* v (f32-ref items (+ r2 j)))) (f+ s3 (f* v (f32-ref items (+ r3 j))))))
                     (do (f32-set! out i s0)
                         (if (< (+ i 1) n) (f32-set! out i1 s1))
                         (if (< (+ i 2) n) (f32-set! out i2 s2))
                         (if (< (+ i 3) n) (f32-set! out i3 s3))))))))))))

; As a layer: the items are copied once, turned so that each of their
; rows is a column, and the scores are that copy's layer steps, with no
; bias.  A layer's thread reads floats of the copy beside its
; neighbour's, where a row to a thread reads floats a row apart.  The
; copy is cut into tiles of %tf-score-tile columns, each a weight of its
; own: a weight of all the items' columns puts its rows so far apart
; that V3D reads it at half the rate it reads a layer's.  The copy costs
; as much memory as the items, and is made only for work that takes
; this way.

; The columns of a tile: the widest of GPT-2's layers, whose rows V3D
; reads at its full rate.
(def %tf-score-tile 3072)

; The tiles of MANY rows, each (FIRST . COUNT): its first row and how
; many rows it takes.
(def %tf-score-tiles
  (fn (_ many)
    (let go ((from 0) (tiles ()))
      (if (int< from many)
        (go (int+ from %tf-score-tile)
            (pair (pair from (if (int< (int- many from) %tf-score-tile) (int- many from) %tf-score-tile)) tiles))
        (List reverse tiles)))))

; A tile's copy: a point for each of its rows, which writes the row's
; floats down its column.  dims: the width, the tile's first row, and
; its count.
(def %tf-items-across-form
  (lit (fn (_ items tile dims)
         (let ((w (i32-ref dims 0)) (from (i32-ref dims 1)) (n (i32-ref dims 2)))
           (let ((r (* (+ from at-x) w)))
             (let go ((j 0))
               (if (< j w)
                 (do (f32-set! tile (+ (* j n) at-x) (f32-ref items (+ r j)))
                     (go (+ j 1))))))))))

; The same where the items and the tile are halves.
(def %tf-items-across-halves-form
  (%tf-halved (%tf-halved %tf-items-across-form 'items) 'tile))

; A tile's second step: a column's 32 parts added up, into its row's
; score.  dims: the tile's count, and its first row.
(def %tf-score-end-form
  (lit (fn (_ part out dims)
         (let ((n (i32-ref dims 0)))
           (f32-set! out (+ (i32-ref dims 1) at-x)
             (let go ((i 0) (s (i->f 0)))
               (if (< i 32) (go (+ i 1) (f+ s (f32-ref part (+ (* i n) at-x)))) s)))))))

; STEPS run once, in a pass of their own.
(def %tf-run-once
  (fn (_ steps)
    (let ((p (Gpu %pass steps)))
      (Gpu %pass-run p)
      (Gpu %pass-done p))))

; The turned tiles of MANY rows of ITEMS, made and copied: each ((FIRST
; . COUNT) . BUFFER), a tile and the buffer it is copied into, a buffer
; from %tf-room to give back with (Gpu %words-done).  Where the device
; takes halves, ITEMS is of halves and so are the tiles.
(def %tf-turned-tiles
  (fn (_ items width many)
    (let ((halves (%tf-halves-here)))
      (def tiles
        (List map (fn (_ t) (pair t (if halves (%tf-half-room width (rest t)) (%tf-room width (rest t)))))
          (%tf-score-tiles many)))
      (let ((dims (List map (fn (_ e) (Gpu %words (list width (first (first e)) (rest (first e))))) tiles)))
        (%tf-run-once
          (List map
            (fn (_ e d)
              (Gpu %step (if halves 'items-across-f16 (lit items-across))
                (if halves %tf-items-across-halves-form %tf-items-across-form)
                (list items (rest e) d) (rest (first e)) 1))
            tiles dims))
        (List for-each (fn (_ d) (Gpu %words-done d)) dims)
        tiles))))

; The steps of a score as a layer into OUT over TILES, from
; %tf-turned-tiles, of X the normed row, taken as the layer CHOICE says.
; PART is room for 32 rows of a tile's parts; WORD answers a buffer of
; the words it is given, for the caller to give back.
(def %tf-score-layer-steps
  (fn (_ choice tiles x part out width word)
    (List flat-map
      (fn (_ e)
        (let ((from (first (first e))) (count (rest (first e))))
          (let ((dims (word (%tf-layer-dims width count choice))))
            (list (%tf-layer-step choice x (rest e) part dims count)
                  (Gpu %step (lit score-end) %tf-score-end-form (list part out (word (list count from))) count 1)))))
      tiles)))

; M's turned tiles, for MANY rows of WIDTH of ITEMS: made the first time
; its work takes the score as a layer, and kept until the model is
; released.
(def %tf-turned-of
  (fn (_ m items width many)
    (let ((cell (m %turned)))
      (if (null? (first cell))
        (%set-first! cell (%tf-turned-tiles items width many))
        ())
      (first cell))))

; A buffer of the backend's own for ROWS by COLS floats, made on the
; device with no tensor behind it; it is given back as a buffer of words
; is, with (Gpu %words-done).
(def %tf-room
  (fn (_ rows cols)
    ((Gpu %need-backend) buffer (int* 4 (int* rows cols)))))

; The same for ROWS by COLS halves.
(def %tf-half-room
  (fn (_ rows cols)
    ((Gpu %need-backend) buffer (* 2 (* rows cols)))))

; The copy of M's held buffer FROM, of COUNT singles, as halves: made the
; first time it is asked for, and kept until the model is released.
(def %tf-halves-of
  (fn (_ m from count)
    (let ((cell (m %halves)))
      (let ((known (List find (fn (_ e) (= (first e) from)) (first cell))))
        (if (null? known)
          (let ((to (%tf-half-room 1 count)))
            (%tf-run-once (list (Gpu %step 'to-f16 %tf-to-f16-form (list from to) count 1)))
            (%set-first! cell (pair (pair from to) (first cell)))
            to)
          (rest known))))))

; The buffer a layer's first step or a score step reads M's weight T
; from: its copy as halves where the device takes them, else its own.
(def %tf-weight-buffer
  (fn (_ m t)
    (let ((b (Gpu %buffer-of t)))
      (if (%tf-halves-here)
        (%tf-halves-of m b (List fold (fn (_ n e) (* n e)) 1 (t extent)))
        b))))

; The ways a score is worked out: (NAME FORM ROWS-A-POINT KERNEL), the
; way's name, its step's form, how many rows a point of its grid takes,
; and the name its kernel's pipeline is kept under.  The layer,
; score-layer, has steps of its own (%tf-score-steps-of).
(def %tf-score-ways
  (list (list (lit score) %tf-score-form 1 (lit score))
        (list (lit score-row) %tf-score-row-form 1 (lit score-row))
        (list (lit score-rows) %tf-score-rows-form 4 (lit score-rows))
        (list (lit score-layer) () 1 ())))

; The same for items of halves.
(def %tf-score-ways-halves
  (list (list 'score (%tf-halved %tf-score-form 'items) 1 'score-f16)
        (list 'score-row (%tf-halved %tf-score-row-form 'items) 1 'score-row-f16)
        (list 'score-rows (%tf-halved %tf-score-rows-form 'items) 4 'score-rows-f16)
        (list 'score-layer () 1 ())))

; The ways for this host's device.
(def %tf-score-ways-here
  (fn (_) (if (%tf-halves-here) %tf-score-ways-halves %tf-score-ways)))

; The way the score step takes: nil to measure, or a way's name, as
; (Transformer %score-way) sets it.  The specs set it to run each.
(def %tf-score-choice (pair () ()))

; The rows a way is timed on: enough that the step's own time is well
; above a run's fixed cost on a slow device, few enough that timing all
; three is quick.
(def %tf-score-trial-rows 8192)

; A score step for COUNT rows of ITEMS times the row X into OUT, worked
; out the way WAY says.  ITEMS is of halves where the device takes them.
(def %tf-score-step
  (fn (_ way items x out dims count)
    (Gpu %step (List ref 3 way) (List ref 1 way) (list items x out dims)
      (int/ (int+ count (int- (List ref 2 way) 1)) (List ref 2 way)) 1)))

; The time of a score as a layer of the first ROWS of ITEMS, on turned
; tiles of those rows made for it and given back after.
(def %tf-score-layer-time
  (fn (_ items x out width rows choice)
    (let ((tiles (%tf-turned-tiles items width rows)) (part (%tf-room 32 %tf-score-tile)) (words (pair () ())))
      (let ((t (%tf-steps-time
                 (%tf-score-layer-steps choice tiles x part out width
                   (fn (_ v) (let ((b (Gpu %words v))) (%set-first! words (pair b (first words))) b))))))
        (List for-each (fn (_ b) (Gpu %words-done b)) (first words))
        (List for-each (fn (_ e) (Gpu %words-done (rest e))) tiles)
        (Gpu %words-done part)
        t))))

; The way this device works a score out fastest, of its ways: each
; is timed on the first %tf-score-trial-rows rows (all of them, when
; there are fewer), and the first of the fastest is taken.
;
; The layer's time has 1/%tf-score-layer-margin of itself added before it
; is compared, so it is taken only when it is clearly the fastest: its
; copy of the items takes as much memory again, and where it and another
; way time close, as on Metal, the trial picks either by chance and the
; layer runs slower in the work.
(def %tf-score-layer-margin 2)

(def %tf-score-measure
  (fn (_ items x out width many choice)
    (let ((rows (if (int< many %tf-score-trial-rows) many %tf-score-trial-rows)))
      (let ((dims (Gpu %words (list width rows))))
        (let ((best
                (List fold
                  (fn (_ best way)
                    (let ((t (if (eq? (first way) (lit score-layer))
                               (let ((t (%tf-score-layer-time items x out width rows choice)))
                                 (int+ t (int/ t %tf-score-layer-margin)))
                               (%tf-steps-time (list (%tf-score-step way items x out dims rows))))))
                      (if (if (null? best) #t (int< t (rest best))) (pair way t) best)))
                  () (%tf-score-ways-here))))
          (Gpu %words-done dims)
          (first best))))))

; The ways measured on this host so far, each as ((WIDTH . MANY) . WAY):
; work made later for items of the same extent takes the way measured
; first.
(def %tf-score-chosen (pair () ()))

; The way a score step for MANY items of WIDTH takes: the one (Transformer
; %score-way) forced, else the one measured for that extent, measured now
; if it has not been.
(def %tf-score-way
  (fn (_ items x out width many choice)
    (let ((forced (first %tf-score-choice)))
      (if (null? forced)
        (let ((known (List find (fn (_ k) (if (= (first (first k)) width) (= (rest (first k)) many) #f))
                       (first %tf-score-chosen))))
          (if (null? known)
            (let ((way (%tf-score-measure items x out width many choice)))
              (%set-first! %tf-score-chosen (pair (pair (pair width many) way) (first %tf-score-chosen)))
              way)
            (rest known)))
        (let ((found (List find (fn (_ way) (eq? (first way) forced)) (%tf-score-ways-here))))
          (if (null? found) (Err raise (lit value) "Transformer: no such way to work out a score" forced) found))))))

; The steps of M's score for MANY rows of ITEMS times X into OUT, the
; way %tf-score-way takes; CHOICE is the layer choice.  WORD is the
; work's own: what it keeps is given back with the work.
(def %tf-score-steps-of
  (fn (_ m items x out width many choice word)
    (let ((way (%tf-score-way items x out width many choice)))
      (if (eq? (first way) (lit score-layer))
        (%tf-score-layer-steps choice (%tf-turned-of m items width many) x (word (%tf-room 32 %tf-score-tile)) out width word)
        (list (%tf-score-step way items x out (word (list width many)) many))))))

; A norm's grid is one point: its team sums the row, then its squared
; distances from the mean, and each member writes its share of the row.
; dims: the width.
(def %tf-norm-form
  (%tf-form
    (lit (fn (_ x gain bias out dims)
           (let ((n (i32-ref dims 0)))
             (let ((mean (f/ (team-sum (let go ((i member) (s (i->f 0)))
                                         (if (< i n) (go (+ i team) (f+ s (f32-ref x i))) s)))
                             (i->f n))))
               (let ((spread (team-sum (let go ((i member) (s (i->f 0)))
                                         (if (< i n)
                                           (let ((d (f- (f32-ref x i) mean))) (go (+ i team) (f+ s (f* d d))))
                                           s)))))
                 (let ((deviation (f-sqrt (f+ (f/ spread (i->f n)) %norm-floor))))
                   (let go ((i member))
                     (if (< i n)
                       (do (f32-set! out i
                             (f+ (f* (f/ (f- (f32-ref x i) mean) deviation) (f32-ref gain i)) (f32-ref bias i)))
                           (go (+ i team)))))))))))))

; dims: the width, a head's width.  A cache row is the queries, the keys
; and the values side by side, each a head after another.  A head is a
; team's, each member a share of its channels; the softmax is taken as
; the rows are read, the sum so far scaled down whenever a higher score
; is met.
(def %tf-attend-form
  (lit (fn (_ cache out place dims)
         (let ((from (i32-ref place 0)) (w (i32-ref dims 0)) (hw (i32-ref dims 1)))
           (let ((row (* 3 w)) (head (* at-x hw)) (root (f-sqrt (i->f hw))))
             (let ((q (+ (* from row) head)))
               (let clear ((c member))
                 (if (< c hw) (do (f32-set! out (+ head c) (i->f 0)) (clear (+ c team)))))
               (let ((sum
                       (let each ((p 0) (top (i->f 0)) (sum (i->f 0)))
                         (if (< from p) sum
                           (let ((k (+ (+ (* p row) w) head)) (v (+ (+ (* p row) (* 2 w)) head)))
                             (let ((s (f/ (team-sum (let dot ((c member) (s (i->f 0)))
                                                      (if (< c hw)
                                                        (dot (+ c team)
                                                             (f+ s (f* (f32-ref cache (+ q c)) (f32-ref cache (+ k c)))))
                                                        s)))
                                          root)))
                               (let ((high (if (= p 0) s (if (f< top s) s top))))
                                 (let ((scale (if (= p 0) (i->f 0) (f-exp (f- top high))))
                                       (e (f-exp (f- s high))))
                                   (let mix ((c member))
                                     (if (< c hw)
                                       (do (f32-set! out (+ head c)
                                             (f+ (f* (f32-ref out (+ head c)) scale) (f* e (f32-ref cache (+ v c)))))
                                           (mix (+ c team)))))
                                   (each (+ p 1) high (f+ (f* sum scale) e))))))))))
                 (let share ((c member))
                   (if (< c hw)
                     (do (f32-set! out (+ head c) (f/ (f32-ref out (+ head c)) sum))
                         (share (+ c team))))))))))))

; place: the position, then the id.  dims: the width.
(def %tf-embed-form
  (lit (fn (_ items places x place dims)
         (let ((w (i32-ref dims 0)))
           (f32-set! x at-x (f+ (f32-ref items (+ (* (i32-ref place 1) w) at-x))
                                (f32-ref places (+ (* (i32-ref place 0) w) at-x))))))))

; The work for one position of M, for ROWS positions in all.
(def %tf-work
  (fn (_ m rows)
    ; a released model is refused before anything is made
    (Gpu %buffer-of (m %items))
    (let ((f (Tensor %fast)) (width (m %width)) (heads (m %heads))
          (holds (pair () ())) (words (pair () ())))
      (let ((hold (fn (_ t) (let ((h (Gpu hold t))) (%set-first! holds (pair h (first holds))) h)))
            ; a list of words, or a buffer from %tf-room, kept to be given back
            (word (fn (_ values) (let ((b (if (pair? values) (Gpu %words values) values)))
                                   (%set-first! words (pair b (first words))) b)))
            (buf (fn (_ t) (Gpu %buffer-of t)))
            ; what a layer's first step and a score step read a weight from
            (weight (fn (_ t) (%tf-weight-buffer m t))))
        (let ((zeros (fn (_ r c) (hold (Matrix %make ((obj-ref f 4) (lit f32) (list r c))))))
              (wide (int* 4 width)) (across (int* 3 width)))
          (let ((x (zeros 1 width)) (n (zeros 1 width)) (t (zeros 1 width))
                (h (zeros 1 wide)) (part (zeros 32 wide))
                (place (word (list 0 0))) (best (word (list 0)))
                (d-width (word (list width)))
                (d-attend (word (list width (int/ width heads)))))
           ; how the layer steps are taken, measured on the first block's c_fc
           (let ((choice (%tf-layer-choice (buf n) (weight (first (List ref 4 (first (m %blocks))))) (buf part)
                           width wide)))
            (let ((d-in (word (%tf-layer-dims width across choice)))
                  (d-same (word (%tf-layer-dims width width choice)))
                  (d-out (word (%tf-layer-dims width wide choice)))
                  (d-back (word (%tf-layer-dims wide width choice))))
            (let ((layer (fn (_ a l dims count name form buffers)
                           (list (%tf-layer-step choice (buf a) (weight (first l)) (buf part) dims count)
                                 (Gpu %step name form
                                   (List append (list (buf part) (buf (hold (rest l)))) buffers (list dims)) count 1))))
                  (norm (fn (_ g)
                          (Gpu %step (lit norm) %tf-norm-form
                            (list (buf x) (buf (hold (first g))) (buf (hold (rest g))) (buf n) d-width) 1 1))))
              (let ((blocks
                      (List flat-map
                        (fn (_ b)
                          (let ((cache (zeros rows across)))
                            (List append
                              (list (norm (List ref 0 b)))
                              (layer n (List ref 1 b) d-in across (lit layer-store) %tf-layer-store-form
                                     (list (buf cache) place))
                              (list (Gpu %step (lit attend) %tf-attend-form (list (buf cache) (buf t) place d-attend) heads 1))
                              (layer t (List ref 2 b) d-same width (lit layer-add) %tf-layer-add-form (list (buf x)))
                              (list (norm (List ref 3 b)))
                              (layer n (List ref 4 b) d-out wide (lit layer-gelu) %tf-layer-gelu-form (list (buf h)))
                              (layer h (List ref 5 b) d-back width (lit layer-add) %tf-layer-add-form (list (buf x))))))
                        (m %blocks)))
                    ; the scores: every row of the items times the normed row
                    (many (first ((m %items) extent))))
                (let ((body (pair (Gpu %step (lit embed) %tf-embed-form
                                    (list (buf (m %items)) (buf (hold (m %positions))) (buf x) place d-width) width 1)
                                  blocks))
                      (scores (hold (Tensor %make ((obj-ref f 4) (lit f32) (list many)))))
                      (best-values (hold (Tensor %make ((obj-ref f 4) (lit f32) (list 256)))))
                      (best-places (word (List map (fn (_ i) 0) (List range 0 256))))
                      (best-dims (word (list many 256))))
                  (let ((all (List append body
                               (list (norm (m %norm)))
                               (%tf-score-steps-of m (weight (m %items)) (buf n) (buf scores) width many choice word)
                               (list (Gpu %step (lit best-part) %tf-best-part-form
                                       (list (buf scores) (buf best-values) best-places best-dims) 256 1)
                                     (Gpu %step (lit best) %tf-best-form
                                       (list (buf best-values) best-places best best-dims) 1 1))))
                        (at-scores ((obj-ref f 13) (scores %st))))
                  ; each recorded once, and run for each position
                  (let ((no-scores (Gpu %pass body)) (with-scores (Gpu %pass all)))
                    (pair
                      (fn (_ id from pick)
                        (Gpu %word! place 0 from)
                        (Gpu %word! place 1 id)
                        (Gpu %pass-run (if (null? pick) no-scores with-scores))
                        ; the greatest is found on the GPU as the scores are;
                        ; same?, since any two functions are eq?
                        (let ((next (if (null? pick) ()
                                      (if (same? pick %tf-max-at) (Gpu %word best 0) (pick at-scores many)))))
                          ; the scores are held to here, so their address stayed good
                          (do scores next)))
                      (fn (_)
                        (Gpu %pass-done no-scores)
                        (Gpu %pass-done with-scores)
                        (List for-each (fn (_ b) (Gpu %words-done b)) (first words))
                        (%set-first! words ())
                        (List for-each (fn (_ r) (Gpu release r)) (first holds))
                        (%set-first! holds ())
                        ())))))))))))))))

; M's work for ROWS positions: the one it keeps when that has room, else
; one made now and kept, the last given back.  Making the work costs
; about what four positions do, so a model generates again without it.
(def %tf-work-for
  (fn (_ m rows)
    (let ((cell (m %work)))
      (if (if (null? (first cell)) #f (not (int< (first (first cell)) rows)))
        (rest (first cell))
        (do (%tf-work-done m)
            (let ((w (%tf-work m rows)))
              (%set-first! cell (pair rows w))
              w))))))

(def %tf-work-done
  (fn (_ m)
    (let ((cell (m %work)))
      (if (null? (first cell)) ()
        (do ((rest (rest (first cell))))
            (%set-first! cell ()))))))

; A position on the GPU leaves garbage, and nothing collects it during
; a call.  A collect walks the whole heap, the model's included, and
; costs several positions' time, and so does asking the heap its count.
; So a position owes the objects it is known to leave, as Tensor's lanes
; do, and the heap is collected once the debt passes Tensor's window.
; %tf-position-cost is what a position of GPT-2 small leaves, rounded
; up; a pick that reads the scores in x, any but %tf-max-at, which finds
; the greatest on the GPU, leaves about %tf-pick-cost more.
(def %tf-position-cost 16000)
(def %tf-pick-cost 10000)
(def %tf-debt (pair 0 ()))
(def %tf-collect-due
  (fn (_ pick)
    (let ((d (int+ (first %tf-debt)
               (if (if (null? pick) #t (same? pick %tf-max-at)) %tf-position-cost
                 (int+ %tf-position-cost %tf-pick-cost)))))
      (if (int< d (Tensor %window)) (%set-first! %tf-debt d)
        (do (%set-first! %tf-debt 0) (Heap collect))))))

; IDS and N more, each one PICK takes from the scores after those before
; it; EACH is called with each as it is made.
(def %tf-generate
  (fn (_ m ids n pick each)
    (if (int< n 1) ids
      (let ((count (List length ids)) (items (first ((m %items) extent))))
        (if (int= count 0) (Err raise (lit value) "Transformer: there are no ids" ()) ())
        (if (int< (m %context) (int- (int+ count n) 1))
          (Err raise (lit value) "Transformer: more ids than the model has positions"
            (list (int- (int+ count n) 1) (m %context)))
          ())
        (if (m %held)
          ; every position is worked out one at a time by the work made once
          (do
            (List for-each
              (fn (_ id)
                (if (if (type? id (type-of 0)) (if (int< id 0) #f (int< id items)) #f) ()
                  (Err raise (lit value) "Transformer: an id the model has no item for" id)))
              ids)
            (let ((step (first (%tf-work-for m (int- (int+ count n) 1)))))
              ; the ids not yet worked out, the position of the first of
              ; them, the ids generated so far, last first, and how many
              ; are still to be generated
              ((fn (go todo from made k)
                 (if (null? (rest todo))
                   (let ((id (step (first todo) from pick)))
                     (%tf-collect-due pick)
                     (each id)
                     (if (int= k 1) (List append ids (List reverse (pair id made)))
                       (go (list id) (int+ from 1) (pair id made) (int- k 1))))
                   (do (step (first todo) from ())
                       (%tf-collect-due ())
                       (go (rest todo) (int+ from 1) made k))))
                ids 0 () n)))
          ; with no GPU the first prediction works out every position of
          ; ids, and each one after it the one new position
          (let ((caches (%tf-caches m (int- (int+ count n) 1))))
            ((fn (go made new from k)
               (let ((id (%tf-next m (%tf-hidden m new from caches) pick)))
                 (each id)
                 (if (int= k 1)
                   (List append ids (List reverse (pair id made)))
                   (go (pair id made) (list id) (int+ from (List length new)) (int- k 1)))))
              () ids 0 n)))))))

(def-class Transformer ()
  (doc "A language model's forward pass, in the layout GPT-2 is published in:
        from a list of ids, a score for every vocabulary item at every
        position, and the ids predicted to follow."
    (note "`from-file` reads a safetensors file with GPT-2's tensor names. The
           file does not say how many heads the attention has, so the caller
           does.")
    (note "The products run on the GPU where there is one and through Matrix's
           kernels otherwise, so logits differ in their last places from one
           host to another.")
    (note "`generate` keeps each block's queries, keys and values from one
           prediction to the next, and works out one new position for each id.")
    (note "On a host with a GPU, `generate` works out each position, the
           prompt's as well, as one run of GPU kernels over buffers made once.
           The GPU works in single precision throughout, so a score differs in
           its last places from logits' and predict's.")
    (note "On Metal, `generate`, `each` and the draws read the layers' and the
           items' weights from copies made of 16-bit floats, which take half
           the bytes and about half as much GPU memory again as the weights.
           Their scores differ a little from those `logits` and `predict` work
           out on 32-bit floats, so where two items score almost equal the id
           taken can differ.")
    (note "On a host with a GPU the weights are held there; `(m release)` gives
           the buffers back.")
    (sample "((Transformer from-file \"model.safetensors\" 12) generate (list 15496 11 995 0) 8)" "the four ids and the eight GPT-2 predicts after them")
    (known-as "GPT" "decoder-only transformer")
    (see from-file) (see logits) (see predict) (see variate) (see generate) (see release))

  heads       ; how many heads each block's attention has
  width       ; the length of a position's hidden row
  context     ; how many positions the model has
  items       ; wte: a row for each vocabulary item
  positions   ; wpe: a row for each position
  blocks      ; each block: ((GAIN . BIAS) (WEIGHT . BIAS) ...) for ln_1,
              ; attn.c_attn, attn.c_proj, ln_2, mlp.c_fc and mlp.c_proj
  norm        ; ln_f: (GAIN . BIAS)
  held        ; #t when the weights are held on the GPU, to be given back by release
  work        ; a cell: nil, or (ROWS . WORK), the work kept for generate
  turned      ; a cell: nil, or the items' turned tiles, for a score worked out as a layer
  halves      ; a cell: the weights' copies as halves, each (BUFFER . COPY), where the device takes them

  (static
    (method from-file (self (param path STRING "A safetensors file with GPT-2's
                                                tensor names")
                            (param heads INTEGER "How many heads each block's
                                                  attention has: 12 for GPT-2"))
      (doc "A model from a safetensors file.

            The tensors are read into f32; the blocks are counted, and the
            width, the positions and the vocabulary are taken from the tensors'
            extents. A file that lacks a tensor, or a width the heads do not
            divide, raises a label `'value`."
        (returns Transformer "The model")
        (sample "(Transformer from-file \"model.safetensors\" 12)" "GPT-2, from its published weights"))
      (let ((f (Safetensors open path)))
        (guard (e (do (f close) (error e)))
          (let ((tensor
                  (fn (_ name)
                    (let ((t (f ref name)))
                      (if (null? t) (Err raise (lit value) "Transformer: the file lacks a tensor" name) (%tf-f32 t)))))
                (matrix (fn (_ t) (Matrix %make (t %st))))
                (held (Gpu available?)))
            ; A weight on the GPU is read where it lies by every product
            ; that uses it; an ordinary one is copied in for each.
            (def weight (fn (_ t) (if held (Gpu hold t) t)))
            (let ((pair-of (fn (_ stem) (pair (tensor (Str8 append stem ".weight")) (tensor (Str8 append stem ".bias")))))
                  (layer (fn (_ stem) (pair (weight (matrix (tensor (Str8 append stem ".weight")))) (tensor (Str8 append stem ".bias"))))))
              (let ((items (weight (matrix (tensor "wte.weight")))) (positions (matrix (tensor "wpe.weight"))))
                (let ((width (List ref 1 (items extent))))
                  (if (if (type? heads (type-of 0)) (if (int< 0 heads) (int= (int% width heads) 0) #f) #f) ()
                    (Err raise (lit value) "Transformer: the heads do not divide the width" (list heads width)))
                  (let ((blocks
                          ((fn (go n)
                             (let ((stem (Str8 append "h." (Str8 str n))))
                               (if (null? (f extent (Str8 append stem ".ln_1.weight"))) ()
                                 (let ((b (list (pair-of (Str8 append stem ".ln_1"))
                                                (layer (Str8 append stem ".attn.c_attn"))
                                                (layer (Str8 append stem ".attn.c_proj"))
                                                (pair-of (Str8 append stem ".ln_2"))
                                                (layer (Str8 append stem ".mlp.c_fc"))
                                                (layer (Str8 append stem ".mlp.c_proj")))))
                                   (pair b (go (int+ n 1)))))))
                            0))
                        (norm (pair-of "ln_f")))
                    (f close)
                    (new-from self
                      (list (lit heads) heads (lit width) width (lit context) (first (positions extent))
                            (lit items) items (lit positions) positions (lit blocks) blocks (lit norm) norm
                            (lit held) held (lit work) (pair () ()) (lit turned) (pair () ())
                            (lit halves) (pair () ())))))))))))

    (method %layout (self (param choice LIST|NIL "a count, 4 or 8, and 'adjacent
                                                  or 'spread; or nil to measure"))
      (doc "Set the layout the layer steps of work made from now on take: a
            layer's thread takes the count's columns, side by side
            (`'adjacent`) or spread across the layer (`'spread`). nil, the
            default, times each layout the device may take, once for each
            extent of weight, and takes the fastest.

            Metal takes 4 only. A count other than 4 or 8, or one the device
            may not take, raises a label `'value` when work is made."
        (returns ANY "nil")
        (sample "(Transformer %layout (list 4 (lit spread)))" "nil"))
      (%set-first! %tf-layout choice)
      ())

    (method %layouts (self)
      (doc "The layouts %layout may set on this host's device, each a count and
            `'adjacent` or `'spread`. The specs run each."
        (returns LIST "The layouts; on Metal those of 4 columns")
        (sample "(Transformer %layouts)" "((4 adjacent) (4 spread)) on Metal"))
      (List flat-map (fn (_ e) (list (list (first e) (lit adjacent)) (list (first e) (lit spread))))
        (%tf-layer-counts-here)))

    (method %score-way (self (param choice SYMBOL|NIL "'score, 'score-row, 'score-rows,
                                                       'score-layer, or nil to measure"))
      (doc "Set the way the score step of work made from now on works a score
            out: a row to a team (`'score`), a row to a thread (`'score-row`),
            four rows to a thread (`'score-rows`), or as a layer of a turned
            copy of the items (`'score-layer`), which takes as much memory
            again as the items. nil, the default, times the four on the device,
            once for each extent of the items, and takes the fastest.

            A name not among them raises a label `'value` when work is made."
        (returns ANY "nil")
        (sample "(Transformer %score-way (lit score-row))" "nil"))
      (%set-first! %tf-score-choice choice)
      ()))

  (method %heads (self) (field (lit heads)))
  (method %width (self) (field (lit width)))
  (method %context (self) (field (lit context)))
  (method %items (self) (field (lit items)))
  (method %positions (self) (field (lit positions)))
  (method %blocks (self) (field (lit blocks)))
  (method %norm (self) (field (lit norm)))
  (method %held (self) (field (lit held)))
  (method %work (self) (field (lit work)))
  (method %turned (self) (field (lit turned)))
  (method %halves (self) (field (lit halves)))

  (method logits (self (param ids LIST "Ids, at least one and no more than the
                                        model has positions"))
    (doc "Every position's score for every vocabulary item: row i is the
          model's scores for the item after ids 0 to i.

          No ids, more than the model has positions, or an id it has no item
          for raises a label `'value`."
      (returns Matrix "A fresh f32 Matrix, a row for each id and a column for
                       each item")
      (sample "((m logits (list 15496 11 995 0)) extent)" "(4 50257)"))
    ; items times the hidden rows as columns is a column of scores for each
    ; position; its transpose is a row for each
    (let ((p (%tf-product (field (lit items))
               ((%tf-hidden self ids 0 (%tf-caches self (List length ids))) transpose))))
      (let ((r ((p transpose) copy)))
        (%tf-done p)
        r)))

  (method predict (self (param ids LIST "Ids, at least one and no more than the
                                         model has positions"))
    (doc "The id the model scores highest after the ids; of equal scores, the least id."
      (returns INTEGER "An id")
      (sample "(m predict (list 15496 11 995 0))" "the id of the item most likely to follow"))
    (%tf-next self (%tf-hidden self ids 0 (%tf-caches self (List length ids))) %tf-max-at))

  (method generate (self (param ids LIST "Ids to begin from, at least one")
                         (param n INTEGER "How many ids to add"))
    (doc "The ids and n more, each the prediction from all those before it.

          Each block keeps its queries, keys and values from one prediction to
          the next, so a prediction works out the one new position. The ids and
          the n less one fed back must be no more than the model has positions,
          or a label `'value` is raised."
      (returns LIST "The ids, n longer")
      (sample "(m generate (list 15496 11 995 0) 8)" "the four ids and eight that follow"))
    (%tf-generate self ids n %tf-max-at (fn (_ id) ())))

  (method variate (self (param ids LIST "Ids, at least one and no more than the
                                         model has positions")
                        (param random Random "The source of the randomness, as
                                              `(Random sw 7)` or `(Random hw)`")
                        . (param options NUMBER "Optional (TEMPERATURE MAX): 1
                                                 and no limit by default"))
    (doc "An id drawn at random after the ids: each item's chance is in
          proportion to the exponential of its score over the temperature.

          A temperature below 1 favours the items scored highest and one above
          1 evens the chances. With max, the draw is among that many of the
          highest scores, and every item scored equal to the last of them. A
          temperature not above 0, or a max that is not an integer above 0,
          raises a label `'value`."
      (returns INTEGER "An id")
      (sample "(m variate (list 15496 11 995 0) (Random sw 7) 0.8 40)" "an id among the 40 scored highest")
      (known-as "sample" "temperature sampling" "top-k sampling")
      (see predict))
    ; the options are refused before any position is worked out
    (let ((pick (%tf-drawing random options)))
      (%tf-next self (%tf-hidden self ids 0 (%tf-caches self (List length ids))) pick)))

  (method %picking (self random options) (%tf-picking random options))
  (method %generate (self ids n pick each) (%tf-generate self ids n pick each))

  (method release (self)
    (doc "Give back the GPU buffers that hold the model's weights.

          The model is finished: using it afterwards raises a label `'state`. A
          model whose weights are not held, on a host with no GPU, has nothing
          to give back; releasing twice does nothing."
      (returns ANY "nil")
      (sample "(m release)" "the weights' buffers given back"))
    (if (field (lit held))
      (do (%tf-work-done self)
          (List for-each (fn (_ e) (Gpu %words-done (rest e))) (first (field (lit turned))))
          (%set-first! (field (lit turned)) ())
          (List for-each (fn (_ e) (Gpu %words-done (rest e))) (first (field (lit halves))))
          (%set-first! (field (lit halves)) ())
          (Gpu release (field (lit items)))
          (List for-each
            (fn (_ b) (List for-each (fn (_ k) (Gpu release (first (List ref k b)))) (list 1 2 4 5)))
            (field (lit blocks))))
      ())
    ()))

(doc (provide x/num/transformer Transformer)
  (sample "((Transformer from-file \"model.safetensors\" 12) predict (list 15496 11 995 0))" "the id GPT-2 scores highest after the four")
  "Transformer: a language model's forward pass in GPT-2's layout, from a
   safetensors file: logits for every position, the id predicted next, and the
   ids generated from a beginning.")
