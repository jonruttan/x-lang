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

## a token at a time

`(l with-input thunk)` lends the input for the length of a thunk, and inside
it `(l read-token)` answers the next token. Between two tokens the bytes read
ahead are the session reader's, so another reader may take the next read.

### the reader's own reads come between two tokens

```x
(let ((fd (li-pipe "ab cd\nrest of line\nxy\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (li-l with-input
                 (fn (_)
                   (let ((a (li-l read-token)) (b (li-l read-token)))
                     (let ((c (Reader line)) (d (Reader line)))
                       (let ((e (li-l read-token)))
                         (list a b c d e (Reader eof? (li-l read-token))))))))))))
    (File close fd)
    r))
```
---
    (('word "ab") ('word "cd") "" "rest of line" ('word "xy") #t)

### another lexer reads a token of the same input

```x
(let ((fd (li-pipe "ab ;; cd\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (li-l with-input
                 (fn (_)
                   (let ((a (li-l read-token)))
                     (let ((b (li-m with-input (fn (_) (li-m read-token)))))
                       (list a b (li-l read-token))))))))))
    (File close fd)
    r))
```
---
    (('word "ab") ('op ";;") ('word "cd"))

### text put back on the reader is the next token

```x
(let ((fd (li-pipe "ab cd\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (li-l with-input
                 (fn (_)
                   (let ((a (li-l read-token)))
                     (Reader unread! "xy")
                     (let ((b (li-l read-token)))
                       (list a b (li-l read-token))))))))))
    (File close fd)
    r))
```
---
    (('word "ab") ('word "xy") ('word "cd"))

### a token asked for with no input lent is refused

```x
(guard (e (Err label e)) (li-l read-token))
```
---
    'lexer

### text put back after the reads ran to the fence meets the fence again

```x
(let ((fd (li-pipe "ab cd\n~~~\nafter\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((toks (Reader with-fence "~~~"
                             (fn (_)
                               (li-l with-input
                                 (fn (_)
                                   (let ((a (li-l read-token)) (b (li-l read-token)))
                                     (let ((c (Reader eof? (li-l read-token))))
                                       (li-l unread! "cd\n")
                                       (let ((d (li-l read-token)))
                                         (list a b c d (Reader eof? (li-l read-token))))))))))))
                 (list toks (Reader line) (Reader line)))))))
    (File close fd)
    r))
```
---
    ((('word "ab") ('word "cd") #t ('word "cd") #t) "" "after")

## the end of a descriptor

A token is taken when a byte that is no part of it is seen, and a descriptor
ends with no such byte: the end stands for one.

### a token that touches the end is taken

```x
(list (li-read "ab cd") (li-read "x = 12") (li-read "ab ;"))
```
---
    ((('word "ab") ('word "cd")) (('word "x") ('op "=") ('num "12" 1)) (('word "ab") ('op ";")))

### the longest rule reads the last token, not a shorter one that needs no byte after

```x
(do (def li-e (Lexer make (list
      (Lexer run 'nl (list 10) (list 10))
      (Lexer run 'word (list (pair 97 122)) (list (pair 97 122)))
      (Lexer any 'bad))))
    (let ((fd (li-pipe "ab\n")))
      (let ((r (Reader with-fd fd (fn (_) (li-e read-input)))))
        (File close fd)
        r)))
```
---
    (('word "ab") ('nl "\n"))

### text put back past the end is read to the end again

```x
(let ((fd (li-pipe "ab cd")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (li-l with-input
                 (fn (_)
                   (let ((a (li-l read-token)) (b (li-l read-token)))
                     (let ((c (Reader eof? (li-l read-token))))
                       (li-l unread! "xy")
                       (let ((d (li-l read-token)))
                         (list a b c d (Reader eof? (li-l read-token))))))))))))
    (File close fd)
    r))
```
---
    (('word "ab") ('word "cd") #t ('word "xy") #t)

### an input read to its end leaves nothing for the reader

```x
(let ((fd (li-pipe "ab cd")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((toks (li-l read-input)))
                 (list toks (Reader eof? (Reader line)) (Reader eof? (Reader read))))))))
    (File close fd)
    r))
```
---
    ((('word "ab") ('word "cd")) #t #t)

### a span its close never ended is taken where its rule says so

```x
(do (def li-t (Lexer make (list
      (Lexer skip " \n")
      (Lexer until 'rem "--" "\n" 'to-end)
      (Lexer until 'blk "/*" "*/" 'to-end)
      (Lexer run 'word (list (pair 97 122)) (list (pair 97 122)))
      (Lexer table 'op (list "-" "/" "*")))))
    (def li-tr
      (fn (_ text)
        (let ((fd (li-pipe text)))
          (let ((r (Reader with-fd fd (fn (_) (li-t read-input)))))
            (File close fd)
            r))))
    (list (li-tr "ab --cd") (li-tr "ab /* cd") (li-tr "ab - cd --")))
```
---
    ((('word "ab") ('rem "--cd")) (('word "ab") ('blk "/* cd")) (('word "ab") ('op "-") ('word "cd") ('rem "--")))

### a dropped span and the blanks at the end are taken, and nothing is left for the reader

```x
(do (def li-d (Lexer make (list
      (Lexer skip " \n")
      (Lexer until () "--" "\n" 'to-end)
      (Lexer run 'word (list (pair 97 122)) (list (pair 97 122)))
      (Lexer table 'op (list "-")))))
    (def li-dr
      (fn (_ text)
        (let ((fd (li-pipe text)))
          (let ((r (Reader with-fd fd
                     (fn (_) (let ((toks (li-d read-input))) (list toks (Reader eof? (Reader line)))))))) 
            (File close fd)
            r))))
    (list (li-dr "ab --cd") (li-dr "ab \n \n") (li-dr "ab - --cd\n")))
```
---
    (((('word "ab")) #t) ((('word "ab")) #t) ((('word "ab") ('op "-")) #t))

### an input that had ended is read from what the reader holds, to its fence

```x
(let ((fd (li-pipe "ab")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((a (li-t read-input)))
                 (Reader unread! "cd --x\n~~~\nrest\n")
                 (let ((b (Reader with-fence "~~~" (fn (_) (li-t read-input)))))
                   (let ((c (Reader line)))
                     (list a b c (Reader line)))))))))
    (File close fd)
    r))
```
---
    ((('word "ab")) (('word "cd") ('rem "--x")) "" "rest")
