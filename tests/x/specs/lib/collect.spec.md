# collect: a pacer for (Heap collect)

# @weight 5
A loop that ticks has its garbage collected as it runs.  Each pass of the
loops here makes a list of 100 cells and drops it, so the passes make at
least 100 objects each; with nothing collecting, the heap would end that
many objects larger.  The cases set the least growth a collect waits for
to 100,000 objects and put the platform's back after: 8,000 passes make
800,000 objects, past that step and past twice the heap a spec process
leaves after a collect, so the pacer must have collected.

## ticks

### a loop that ticks each pass ends with less on the heap than it made

```x
(do (import x/sys/collect collect-tick! collect-now! collect-step!)
  (def was (collect-step! 100000))
  (collect-now!)
  (def before (Heap count))
  (List for-each (fn (_ i) (List range 0 100) (collect-tick!)) (List range 0 8000))
  (def grew (- (Heap count) before))
  (collect-step! was)
  (< grew (* 8000 100)))
```
---
    #t

### a loop that ticks a hundred a pass does the same

```x
(do (import x/sys/collect collect-ticks! collect-now! collect-step!)
  (def was (collect-step! 100000))
  (collect-now!)
  (def before (Heap count))
  (List for-each (fn (_ i) (List range 0 100) (collect-ticks! 100)) (List range 0 8000))
  (def grew (- (Heap count) before))
  (collect-step! was)
  (< grew (* 8000 100)))
```
---
    #t

### collect-step! answers the step it replaced

```x
(do (import x/sys/collect collect-step!)
  (def was (collect-step! 5))
  (list (collect-step! was) (= (collect-step! was) was)))
```
---
    (5 #t)

### the rest answer nil

```x
(do (import x/sys/collect collect-tick! collect-ticks! collect-now! collect-reset!)
  (list (collect-reset!) (collect-tick!) (collect-ticks! 3) (collect-now!)))
```
---
    (() () () ())
