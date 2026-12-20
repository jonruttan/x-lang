# Transformer: generate's kept positions, and release
# @weight 3

`generate` keeps each block's queries, keys and values from one prediction
to the next, and works out one new position for each id it adds; on a host
with a GPU the weights are held there until `release`. The model is the
small one of `tests/x/lib/transformer-fixture.x`: 11 items, 8 positions, a
width of 8, 2 blocks and 2 heads. These cases are a file of their own
because each runs the forward pass, which on a host whose kernels all run
pure costs seconds.

## generate

### generate's kept positions agree with predicting from every id

Each id generate adds is the one predict answers from all the ids before
it.

```x
(import x/num/transformer)
(include "tests/x/lib/transformer-fixture.x")
(do
  (def m (transformer-fixture-model))
  (def by-predict
    (fn (go ids k) (if (= k 0) ids (go (List append ids (list (m predict ids))) (- k 1)))))
  (equal? (m generate (list 1 5) 2) (by-predict (list 1 5) 2)))
```
---
    #t

### each layout of a layer's columns agrees with predicting from every id

On the GPU a layer's thread takes four columns or eight, side by side
or spread across the layer, whichever the device runs fastest. Metal
takes four only. Each layout the device may take is set in turn here,
and the default, measured, last. A width of 6
gives layers of 24, 18 and 6 columns, so the last thread of those of 18
and of 6 takes fewer columns than its count. On a host with no GPU the
layout is not used, and only the default is run.

```x
(import x/num/transformer)
(include "tests/x/lib/transformer-fixture.x")
(do
  (def tmp (File temp "/tmp/x-transformer-fixture-"))
  (File close (first tmp))
  (transformer-fixture-of (rest tmp) 6)
  (def agrees
    (fn (_ layout)
      (Transformer %layout layout)
      (let ((m (Transformer from-file (rest tmp) 2)))
        (def by-predict
          (fn (go ids k) (if (= k 0) ids (go (List append ids (list (m predict ids))) (- k 1)))))
        (let ((same (equal? (m generate (list 1 5) 3) (by-predict (list 1 5) 3))))
          (m release)
          same))))
  (def out (List all? agrees (if (Gpu available?) (List append (Transformer %layouts) (list ())) (list ()))))
  (Transformer %layout ())
  (File unlink (rest tmp))
  out)
```
---
    #t

### Metal is not given a layer thread of eight columns

A pass on Metal that runs the kernel of eight columns can stop with a
GPU hang error, so there the layouts are those of four, and asking for
eight raises when work is made. Other devices take both.

```x
(import x/num/transformer)
(import x/sys/darwin/metal)
(include "tests/x/lib/transformer-fixture.x")
(do
  (def counts (List map first (Transformer %layouts)))
  (def out
    (if (same? (Gpu %backend) Metal)
      (do
        (def tmp (File temp "/tmp/x-transformer-fixture-"))
        (File close (first tmp))
        (transformer-fixture-of (rest tmp) 6)
        (Transformer %layout (list 8 (lit spread)))
        (let ((m (Transformer from-file (rest tmp) 2)))
          (def refused (guard (e (eq? (Err label e) (lit value))) (do (m generate (list 1 5) 3) #f)))
          (Transformer %layout ())
          (m release)
          (File unlink (rest tmp))
          (if refused (equal? counts (list 4 4)) #f)))
      (equal? counts (list 4 4 8 8))))
  out)
```
---
    #t

### each way of working out a score agrees with predicting from every id

On the GPU a score is worked out a row to a team, a row to a thread,
four rows to a thread, or as a layer, whichever the device runs fastest.
Each way is set in turn here, and the default, measured, last. The
model's 11 items leave the last thread of four rows three, and the last
of a layer's fewer than its count. On a host with no GPU the way is not
used, and only the default is run.

```x
(import x/num/transformer)
(include "tests/x/lib/transformer-fixture.x")
(do
  (def m0 (transformer-fixture-model))
  (def want (m0 generate (list 1 5) 3))
  (def tmp (File temp "/tmp/x-transformer-fixture-"))
  (File close (first tmp))
  (transformer-fixture (rest tmp))
  (def agrees
    (fn (_ way)
      (Transformer %score-way way)
      (let ((m (Transformer from-file (rest tmp) 2)))
        (let ((same (equal? (m generate (list 1 5) 3) want)))
          (m release)
          same))))
  (def out (List all? agrees (if (Gpu available?) (list (lit score) (lit score-row) (lit score-rows) (lit score-layer) ()) (list ()))))
  (Transformer %score-way ())
  (File unlink (rest tmp))
  out)
```
---
    #t

### generate fills the positions and no more

The model has 8 positions. Seven ids and two more feed back eight; seven
and three would feed back nine, and are refused before any position is
worked out.

```x
(import x/num/transformer)
(include "tests/x/lib/transformer-fixture.x")
(do
  (def m (transformer-fixture-model))
  (list (List length (m generate (list 1 2 3 4 5 6 7) 2))
        (guard (e (Err label e)) (m generate (list 1 2 3 4 5 6 7) 3))))
```
---
    (9 'value)

## release

### release gives the weights back, and a released model refuses

On a host with a GPU the weights are held there, and a released model
raises a label state when used; on one without, release has nothing to
give back and the model goes on working. This case runs last: it releases
the kept model and drops it.

```x
(import x/num/transformer)
(import x/num/gpu)
(include "tests/x/lib/transformer-fixture.x")
(do
  (def m (transformer-fixture-model))
  (m release)
  (def r (guard (e (Err label e)) (m predict (list 1 2))))
  (m release)
  (set! transformer-fixture-kept ())
  (if (Gpu available?) (eq? r 'state) (number? r)))
```
---
    #t
