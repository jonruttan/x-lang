# @no-seam-collect
<!-- A child tokenizer base, as in lexer.spec.md: objects reachable only
     through it are invisible to the parent's mark. -->
# @weight 5
# @timeout-scale 4

Lexer read-input (`lib/x/reader/lexer.x`): the tokens of the source the
reader's input is on. The lexer's base reads the descriptor itself, a token a
read, so no text of the source is held; under a closing fence
(`Reader with-fence`) the read ends at the mark and the reader goes on from
just past it.

`li-pipe` answers the read end of a pipe holding a text.

## a source on a descriptor

### the tokens are the ones the text gives

```x
(do (import x/reader/lexer)
    (import x/reader/reader)
    (def li-pipe
      (fn (_ text)
        (let ((p (Sys pipe)))
          (File write (rest p) text (Str8 length text))
          (File close (rest p))
          (first p))))
    (def li-l (Lexer make (list
      (Lexer skip " \n")
      (Lexer quoted 'str 34 34 92)
      (Lexer number 'num ())
      (Lexer run 'word (list (pair 97 122)) (list (pair 97 122)))
      (Lexer table 'op (list "+" "=" ";")))))
    (def li-read
      (fn (_ text)
        (let ((fd (li-pipe text)))
          (let ((r (Reader with-fd fd (fn (_) (li-l read-input)))))
            (File close fd)
            r))))
    (li-read "ab = 12 + c;\n"))
```
---
    (('word "ab") ('op "=") ('num "12" 1) ('op "+") ('word "c") ('op ";"))

### a second source is read from its own start

```x
(list (li-read "ab cd\n") (li-read "x = 1\n"))
```
---
    ((('word "ab") ('word "cd")) (('word "x") ('op "=") ('num "1" 1)))

### an input read to its end is left ended

```x
(let ((fd (li-pipe "ab cd\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((toks (li-l read-input)))
                 (list toks (null? (li-l read-input)) (Reader eof? (Reader read))))))))
    (File close fd)
    r))
```
---
    ((('word "ab") ('word "cd")) #t #t)

### a byte the reader took to end its own token is the lexer's first

```x
(let ((fd (li-pipe "7\"s\" x\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((form (Reader read)))
                 (list form (li-l read-input)))))))
    (File close fd)
    r))
```
---
    (7 (('str "\"s\"") ('word "x")))

## under a closing fence

### the read ends at the mark and the reader goes on from just past it

```x
(let ((fd (li-pipe "ab 12\n~~~\nprose (after\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((toks (Reader with-fence "~~~" (fn (_) (li-l read-input)))))
                 (list toks (Reader line) (Reader line)))))))
    (File close fd)
    r))
```
---
    ((('word "ab") ('num "12" 1)) "" "prose (after")

### a mark inside a string is the string's text

```x
(let ((fd (li-pipe "\"a~~~b\" x\n~~~\nafter\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((toks (Reader with-fence "~~~" (fn (_) (li-l read-input)))))
                 (list toks (Reader line) (Reader line)))))))
    (File close fd)
    r))
```
---
    ((('str "\"a~~~b\"") ('word "x")) "" "after")

### a mark that is a rule's token ends the input all the same

```x
(do (def li-m (Lexer make (list
      (Lexer skip " \n")
      (Lexer run 'word (list (pair 97 122)) (list (pair 97 122)))
      (Lexer table 'op (list ";" ";;")))))
    (let ((fd (li-pipe "ab ; cd\n;;\nafter\n")))
      (let ((r (Reader with-fd fd
                 (fn (_)
                   (let ((toks (Reader with-fence ";;" (fn (_) (li-m read-input)))))
                     (list toks (Reader line) (Reader line)))))))
        (File close fd)
        r)))
```
---
    ((('word "ab") ('op ";") ('word "cd")) "" "after")

### the base registers no type of the engine's during a read

```x
(let ((types (fn (_) ((fn (self l n) (if (null? l) n (self (rest l) (+ n 1))))
                      (first (Base cell (li-l raw) 'type-alist)) 0))))
  (let ((before (types)) (fd (li-pipe "ab 12 \"s\" + 7\n~~~\n")))
    (Reader with-fd fd (fn (_) (Reader with-fence "~~~" (fn (_) (li-l read-input)))))
    (File close fd)
    (= before (types))))
```
---
    #t

### blocks of two readers in one source are read in turn

```x
(do (def li-doc
      (fn (self acc)
        (let ((l (Reader line)))
          (if (Reader eof? l) (%reverse acc)
            (if (str=? l "~~~w")
              (let ((v (Reader with-fence "~~~" (fn (_) (li-l read-input)))))
                (Reader line)
                (self (pair v acc)))
              (if (str=? l "~~~x")
                (let ((v (Reader with-fence "~~~" (fn (_) (Reader each (fn (_ form) (eval! form)))))))
                  (Reader line)
                  (self (pair (list v) acc)))
                (self (pair l acc))))))))
    (let ((fd (li-pipe "Title\n~~~w\nab = 3\n~~~\nBetween.\n~~~x\n(+ 1 2)\n~~~\n~~~w\ncd\n~~~\nEnd.\n")))
      (let ((r (Reader with-fd fd (fn (_) (li-doc ())))))
        (File close fd)
        r)))
```
---
    ("Title" (('word "ab") ('op "=") ('num "3" 1)) "Between." (3) (('word "cd")) "End.")
