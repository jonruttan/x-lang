; collect.x -- collecting while a program runs: a pacer for (Heap collect).
;
; X COLLECTS ONLY WHEN ASKED (docs/bundle-checklist.md, G1).  A program a
; lang compiles runs its loops and calls with nothing asking, so whatever
; it makes stays until the process exits: in x-python, before it paced its
; collects, a loop of 100,000 small lists passed 4 GB.  A lang's runtime
; ticks where work repeats -- each pass of a loop, each call of a function,
; each statement its parser reads -- and the pacer decides when a tick
; collects.
;
; WHEN TO COLLECT is when the heap has grown past a mark: twice what the
; last collect left, and never less than the step past it, so a
; collect, whose cost is what it marks and sweeps (some 150 ms for a heap
; of 8.7M objects that leaves 0.4M), is paid for by the work that doubled
; the heap.  KNOWING it costs a walk: (Heap count) visits every object,
; some 80 ms at 8.7M, and there is no allocation counter to read instead.
; So the heap is counted every so many ticks, and that interval adapts:
; each count measures what the heap grew a tick since the last, and the
; next count is put halfway to the mark at that rate.  A cycle between
; collects counts the heap a few times, whatever a tick costs.
;
; The figures, and the numbers below, are x-python's (lib/python/util.x),
; where this pacer was measured: a step makes some 4,000 objects, and a
; statement the parser reads some 67,000, which ticks 64.
;
; A collect is atomic (mark and sweep in one C call) and an x frame is a
; root, so wherever x code runs is a safe place to tick -- but not inside
; a reader handler the C reader calls, whose hold on what it has read the
; collector cannot see.
;
;   (collect-tick!)      one unit of repeated work
;   (collect-ticks! K)   K units at once
;   (collect-now!)       collect, and mark from what it left
;   (collect-reset!)     forget the schedule, as at the start
;   (collect-step! N)    the least growth a collect waits for, in objects

(module x/sys/collect)
(import x/sys/gc)
(import x/core/doors heap-collect int+ int- int< int* int/)

; The least growth a collect waits for, in objects: x-python's, whose own
; live heap is millions; a lang with a smaller one may set its own
(def %collect-step (pair 3000000 ()))
; Ticks before the first count
(def %collect-first-every 64)
; An interval stays within these, in ticks
(def %collect-least-every 16)
(def %collect-most-every 1048576)

; Ticks since the last count, the ticks the next count waits for, the heap
; the next collect waits for (0 until the first count), and the last count
(def %collect-ticks (pair 0 ()))
(def %collect-every (pair %collect-first-every ()))
(def %collect-next (pair 0 ()))
(def %collect-last (pair 0 ()))
(def %collect-count (fn (_) (Heap count)))

(def collect-reset!
  (fn (_)
    (%set-first! %collect-ticks 0)
    (%set-first! %collect-every %collect-first-every)
    (%set-first! %collect-next 0)
    (%set-first! %collect-last 0)
    ()))

(def collect-now!
  (fn (_)
    (heap-collect)
    (let ((live (%collect-count)))
      (%set-first! %collect-last live)
      (%set-first! %collect-next (int+ live (if (int< live (first %collect-step)) (first %collect-step) live)))
      ())))

; The least growth a collect waits for set to N objects; answers the last
(def collect-step!
  (fn (_ n)
    (let ((was (first %collect-step)))
      (%set-first! %collect-step n)
      was)))

; The next interval: halfway to the mark at the rate the heap grew over the
; last one, within the least and the most, and never more than four times
; the last.  ONE SAMPLE IS NOT A RATE: a count just after a collect sees
; the heap hardly grown, and taking that at its word in x-python put the
; next count 200,000 ticks off, past the end of a 1,000-line module's
; parse, which then never collected.  Growing by at most four a count still
; reaches any interval in a few counts.
(def %collect-pace!
  (fn (_ n every)
    (let ((grew (int- n (first %collect-last))) (left (int- (first %collect-next) n)))
      (let ((e (if (int< grew 1) (int* every 2) (int/ (int* every left) (int* grew 2))))
            (most (int* every 4)))
        (let ((e (if (int< most e) most e)))
          (%set-first! %collect-every
            (if (int< e %collect-least-every) %collect-least-every
              (if (int< %collect-most-every e) %collect-most-every e))))))))

(def %collect-check!
  (fn (_)
    (let ((every (first %collect-every)) (n (%collect-count)))
      (%set-first! %collect-ticks 0)
      (if (int< (first %collect-next) 1)
        (do (%set-first! %collect-next (int+ n (first %collect-step))) (%set-first! %collect-last n))
        (if (int< n (first %collect-next))
          (do (%collect-pace! n every) (%set-first! %collect-last n))
          (do (collect-now!) (%set-first! %collect-every every)))))
    ()))

(def collect-ticks!
  (fn (_ k)
    (let ((t (int+ (first %collect-ticks) k)))
      (if (int< t (first %collect-every)) (do (%set-first! %collect-ticks t) ()) (%collect-check!)))))

(def collect-tick! (fn (_) (collect-ticks! 1)))

(doc (provide x/sys/collect collect-tick! collect-ticks! collect-now! collect-reset! collect-step!)
  (note "Collects once the heap has doubled since the last collect, and grown
         by at least three million objects; the heap is counted at an interval
         that adapts to how fast it grows a tick.")
  (note "A tick is a few objects at most between counts: a pair read, an add
         and a compare.")
  (see Heap/collect)
  (example "(do (import x/sys/collect collect-step!) (let ((was (collect-step! 5))) (collect-step! was)))" "5")
  (sample "(def loop (fn (self n) (unless (= n 0) (collect-tick!) (self (- n 1)))))" "a loop whose garbage the pacer collects as it runs")
  "Collecting while a program runs: `collect-tick!` where work repeats, and the
   pacer runs `(Heap collect)` once the heap has doubled since the last.")
