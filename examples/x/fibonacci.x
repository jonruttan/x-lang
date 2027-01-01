; fibonacci.x -- Fibonacci sequence
;
; Usage:
;   sh x.sh -f examples/x/fibonacci.x

; Three ways to write it: recursion, iteration, and a lazy generator.

(import x/type/gen)

; Recursion via the implicit self argument (every closure gets itself
; as argument 0).
(def fib
  (fn (self n)
    (if (<= n 1)
      n
      (+ (self (- n 1)) (self (- n 2))))))

; Print the first 20 Fibonacci numbers
(def print-fibs
  (fn (self i n)
    (if (> i n)
      ()
      (do
        (display "fib(" i ") = " (fib i) "\n")
        (self (+ i 1) n)))))

(print-fibs 0 19)

; Iteration: a and b are two neighbouring numbers, moved along n times.
(def fib-iter
  (fn (_ n)
    (let loop ((n n) (a 0) (b 1))
      (if (= n 0)
        a
        (loop (- n 1) b (+ a b))))))

(display "iteration: fib(40) = " (fib-iter 40) "\n")

; A generator of the whole sequence. Each step answers (value . next-state),
; and the state is the pair (a . b): yield a, move on to (b . a+b).
; fibs is infinite, so bound it before collecting its values.
(def fibs
  (Gen make (st)
    (pair (first st) (pair (rest st) (+ (first st) (rest st))))
    (pair 0 1)))

(display "generator: " ((fibs take 12) ->list) "\n")
(display "generator: fib(40) = " (fibs ref 40) "\n")

; The sum of the even numbers in the sequence below four million.
(def even-fibs (fibs filter (x) (= 0 (% x 2))))
(display "even sum: " ((even-fibs take-while (x) (< x 4000000)) sum) "\n")
