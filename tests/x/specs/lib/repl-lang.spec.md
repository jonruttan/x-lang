# Lang: the languages a session switches between
# @weight 1

A prompt is a bundle of the REPL's seams: `%repl-prompt`, `%repl-prompt-more`,
`%repl-print`, `%repl-paint`, `%repl-marks`, `%repl-complete` and
`%repl-eval-line`. `Lang` keeps such bundles by name, `(Lang use! NAME)`
installs one, and `(lang NAME)` is the same switch as a verb typed at the
prompt. x-lang's own is registered as `"x"` by the files that own its parts.

Every case that switches away switches back with `(lang x)`, so the seams a
later file reads are the platform's. The editor cases import `x/repl/line`,
which registers what it owns into `"x"` whether or not there is a terminal.

## the registry

### x is registered first, and is current until something else is installed

```x
(list (first (Lang names)) (Lang current))
```
---
    ("x" "x")

### the vocabulary is the seven seams, the text evaluator and the two banner names

```x
(list (List length (Lang keys)) (first (Lang keys)))
```
---
    (10 '%repl-prompt)

### what boot registers for x: the prompts and the printer

```x
(list (Assoc get '%repl-prompt (Lang get "x"))
      (Assoc get '%repl-prompt-more (Lang get "x"))
      (procedure? (Assoc get '%repl-print (Lang get "x"))))
```
---
    ("> " "..   " #t)

### register! keeps the alist, and get answers it

```x
(do (Lang register! "t1" (list (pair '%repl-prompt "t1> ") (pair '%repl-paint ())))
    (Lang get "t1"))
```
---
    (('%repl-prompt . "t1> ") ('%repl-paint))

### registering again merges: given keys replace, others stay

```x
(do (Lang register! "t1" (list (pair '%repl-prompt-more "t1.. ")))
    (list (Assoc get '%repl-prompt (Lang get "t1"))
          (Assoc get '%repl-prompt-more (Lang get "t1"))
          (Assoc has? '%repl-paint (Lang get "t1"))))
```
---
    ("t1> " "t1.. " #t)

### a symbol names a lang as well as a string

```x
(list (Lang get 't1) (Lang get "t1"))
```
---
    ((('%repl-prompt-more . "t1.. ") ('%repl-prompt . "t1> ") ('%repl-paint)) (('%repl-prompt-more . "t1.. ") ('%repl-prompt . "t1> ") ('%repl-paint)))

### a key outside the vocabulary is refused

```x
(guard (e (Err label e))
  (Lang register! "t2" (list (pair '%repl-nope 1))))
```
---
    'lang

### an entry that is not a pair is refused

```x
(guard (e (Err label e))
  (Lang register! "t2" (list '%repl-prompt)))
```
---
    'lang

### a name nobody registered is refused

```x
(guard (e (Err label e)) (Lang use! "nobody"))
```
---
    'lang

## installing one

### use! sets the seams the lang names

```x
(do (Lang use! "t1")
    (let ((r (list (Lang current) %repl-prompt %repl-prompt-more %repl-paint)))
      (lang x)
      r))
```
---
    ("t1" "t1> " "t1.. " ())

### a seam the lang does not name takes x's value

```x
(do (Lang register! "t3" (list (pair '%repl-prompt "t3> ")))
    (Lang use! "t3")
    (let ((r (list %repl-prompt %repl-prompt-more
                   (same? %repl-print (Assoc get '%repl-print (Lang get "x"))))))
      (lang x)
      r))
```
---
    ("t3> " "..   " #t)

### switching back restores x

```x
(do (lang t1)
    (lang x)
    (list (Lang current) %repl-prompt %repl-prompt-more
          (same? %repl-print (Assoc get '%repl-print (Lang get "x")))))
```
---
    ("x" "> " "..   " #t)

### (lang NAME) takes a bare name or a string

```x
(do (lang t1)
    (let ((a %repl-prompt))
      (lang "t3")
      (let ((b %repl-prompt))
        (lang x)
        (list a b %repl-prompt))))
```
---
    ("t1> " "t3> " "> ")

### (lang) lists the registered langs and names the current one

```x
(do (lang) ())
```
---
```output
current: x  registered: x t1 t3
```

## running a text

`%repl-eval-text` is the seam for a caller that holds a text and no prompt,
and `(Lang run NAME TEXT)` calls a registered lang's without installing it.

### x's own runs every form and answers the last value's text

```x
(Lang run "x" "(def rl-n 20)\n(+ rl-n 1)")
```
---
    "21"

### the text is written, so a string answers with its quotes

```x
(Lang run "x" "(Str8 append \"a\" \"b\")")
```
---
    "\"ab\""

### a text with no value answers nil

```x
(list (Lang run "x" "") (Lang run "x" "; a comment") (Lang run "x" "(do ())"))
```
---
    (() () ())

### a final atom and a final comment both end with the text

```x
(list (Lang run "x" "(def rl-m 7) rl-m") (Lang run "x" "8 ; eight"))
```
---
    ("7" "8")

### what the text prints goes to the current output

```x
(do (Lang run "x" "(display \"out \") 5") (newline))
```
---
```output
out 
```

### a text that ends inside a form raises, and reads no further

```x
(guard (e 'raised) (Lang run "x" "(+ 1"))
```
---
    'raised

### an error in the text reaches the caller

```x
(guard (e (Err label e)) (Lang run "x" "(Err raise 'rl-own \"no\" ())"))
```
---
    'rl-own

### a lang's own evaluator is called, and the current lang stays

```x
(do (Lang register! "t5" (list (pair '%repl-eval-text (fn (_ s) (Str8 append "t5:" s)))))
    (list (Lang run "t5" "abc") (Lang run 't5 "d") (Lang current)))
```
---
    ("t5:abc" "t5:d" "x")

### a lang that registered none is refused

```x
(guard (e (Err label e)) (Lang run "t1" "(+ 1 2)"))
```
---
    'lang

### a name nobody registered is refused

```x
(guard (e (Err label e)) (Lang run "nobody" "1"))
```
---
    'lang

### installing a lang sets the seam, and x's comes back

```x
(do (lang t5)
    (let ((during (%repl-eval-text "z")))
      (lang x)
      (list during (%repl-eval-text "(+ 2 3)"))))
```
---
    ("t5:z" "5")

## with the editor loaded

### the editor registers its line evaluator and completer as x's

```x
(do (import x/repl/line)
    (let ((%ln-eval-line (eval (lit %ln-eval-line) (module x/repl/line)))
          (%ln-candidates (eval (lit %ln-candidates) (module x/repl/line))))
      (list (same? (Assoc get '%repl-eval-line (Lang get "x")) %ln-eval-line)
            (same? (Assoc get '%repl-complete (Lang get "x")) %ln-candidates)
            (procedure? (Assoc get '%repl-paint (Lang get "x")))
            (procedure? (Assoc get '%repl-marks (Lang get "x"))))))
```
---
    (#t #t #t #t)

### a lang's line evaluator replaces the editor's, and x's comes back

```x
(do (import x/repl/line)
    (let ((%ln-eval-line (eval (lit %ln-eval-line) (module x/repl/line)))
          (%ln-candidates (eval (lit %ln-candidates) (module x/repl/line))))
      (let ((mine (fn (_ s) ())))
        (Lang register! "t4" (list (pair '%repl-eval-line mine) (pair '%repl-complete ())))
        (lang t4)
        (let ((during (list (same? %repl-eval-line mine) (null? %repl-complete)
                            (null? (Line completer)))))
          (lang x)
          (list during (same? %repl-eval-line %ln-eval-line)
                (same? %repl-complete %ln-candidates)
                (same? (Line completer) %ln-candidates))))))
```
---
    ((#t #t #t) #t #t #t)

### (Line completer f) sets the seam the lang bundle names

```x
(do (import x/repl/line)
    (let ((mine (fn (_ e) (pair "" ()))))
      (Line completer mine)
      (let ((r (same? %repl-complete mine)))
        (lang x)
        r)))
```
---
    #t

## symbols bare

### symbols-bare! writes a token list without the quote shorthand

Pushed onto the symbol's write stack for the session, so the case runs in
a child, whose stdout is the spec's.

```x
(do
  (def %b-child (Sys fork))
  (when (= %b-child 0)
    (Lang symbols-bare!)
    (write (list (list 'word "a") 'b 1))
    (newline)
    (Sys exit 0))
  (Sys wait %b-child)
  ())
```
---
    ((word "a") b 1)

### symbols-quoted! puts the quote back

```x
(do
  (def %q-child (Sys fork))
  (when (= %q-child 0)
    (Lang symbols-bare!)
    (Lang symbols-quoted!)
    (write (list 'word "a"))
    (newline)
    (Sys exit 0))
  (Sys wait %q-child)
  ())
```
---
    ('word "a")
