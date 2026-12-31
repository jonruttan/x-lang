# Reader: a source on the reader's input stack
# @weight 1

The base's input is a stack, and the reader reads whatever is on top, a
byte at a time. `Reader` pushes a descriptor or a file for the length of a
thunk; inside it `(Reader read)` answers the next form and `(Reader each f)`
hands every form to `f`. `include` reads a file through the same push.

`rs-with` writes a text to a fresh file, calls a function with its path and
removes it.

## a file

### each hands every form over in turn and answers the last result

```x
(do (import x/reader/reader)
    (def rs-with
      (fn (_ text f)
        (let ((t (File temp "/tmp/x-spec-reader-")))
          (File close (first t))
          (File write-all (rest t) text)
          (let ((r (f (rest t))))
            (File unlink (rest t))
            r))))
    (rs-with "(def rs-a 5)\n(+ rs-a 1)\n"
      (fn (_ p) (Reader with-file p (fn (_) (Reader each (fn (_ form) (eval! form))))))))
```
---
    6

### read answers a form unevaluated, a () is a form, and the end has its own marker

```x
(rs-with "(a b)\n()\n"
  (fn (_ p)
    (Reader with-file p
      (fn (_)
        (let ((one (Reader read)) (two (Reader read)) (three (Reader read)))
          (list one two (Reader eof? two) (Reader eof? three)))))))
```
---
    (('a 'b) () #f #t)

### a file with no form answers nil

```x
(rs-with "; nothing here\n"
  (fn (_ p) (null? (Reader with-file p (fn (_) (Reader each (fn (_ form) form)))))))
```
---
    #t

### a form read from a file knows its path and its line

```x
(rs-with "\n\n(a b)\n"
  (fn (_ p)
    (let ((form (Reader with-file p (fn (_) (Reader read)))))
      (list (Source line form) (str=? (Source file form) p)))))
```
---
    (3 #t)

### a file that cannot be opened is refused

```x
(guard (e (Err label e)) (Reader with-file "/nonexistent/x-spec-reader" (fn (_) 1)))
```
---
    'io

## the stack

### a source pushed inside another is read, and the one beneath resumes

```x
(rs-with "1 2\n"
  (fn (_ outer)
    (rs-with "10\n"
      (fn (_ inner)
        (Reader with-file outer
          (fn (_)
            (let ((a (Reader read)))
              (let ((b (Reader with-file inner (fn (_) (Reader read)))))
                (list a b (Reader read))))))))))
```
---
    (1 10 2)

### the input beneath is the reader's again when the thunk ends

```x
(do (rs-with "99\n" (fn (_ p) (Reader with-file p (fn (_) (Reader read)))))
    (+ 1 2))
```
---
    3

## a descriptor

### with-fd reads a descriptor and leaves it open

```x
(rs-with "42\n"
  (fn (_ p)
    (let ((fd (File open p 'rdonly)))
      (list (Reader with-fd fd (fn (_) (Reader read))) (File close fd)))))
```
---
    (42 0)

### a pipe is a source

```x
(let ((p (Sys pipe)))
  (File write (rest p) "(+ 2 3)\n" 8)
  (File close (rest p))
  (let ((r (Reader with-fd (first p) (fn (_) (Reader each (fn (_ form) (eval! form)))))))
    (File close (first p))
    r))
```
---
    5

### a source is not read until a form is asked for

`/dev/zero` has no end; a push that read ahead would not come back.

```x
(let ((fd (File open "/dev/zero" 'rdonly)))
  (list (Reader with-fd fd (fn (_) 7)) (File close fd)))
```
---
    (7 0)

### a raise in the thunk reaches the caller, and the guard closes the descriptor

```x
(rs-with "1\n"
  (fn (_ p)
    (let ((fd (File open p 'rdonly)))
      (list (guard (e (Err label e)) (Reader with-fd fd (fn (_) (Err raise 'rs-own "no" ()))))
            (< (File close fd) 0)))))
```
---
    ('rs-own #t)

## include

### include reads a file through the same push

```x
(rs-with "(def rs-included 31)\n"
  (fn (_ p) (include p) rs-included))
```
---
    31

## a fence

`(Reader with-fence mark thunk)` ends the reader's input at a closing mark
for the length of a thunk. `rs-pipe` writes a text down a pipe and answers
the reading end.

### the input ends at the mark, and goes on past it when the thunk is done

```x
(do (def rs-pipe
      (fn (_ text)
        (let ((p (Sys pipe)))
          (File write (rest p) text (Str8 length text))
          (File close (rest p))
          (first p))))
    (def rs-eval (fn (_) (Reader each (fn (_ form) (eval! form)))))
    (let ((fd (rs-pipe "(def rs-f 5)\n(+ rs-f 1)\n~~~\nprose (after) it\n")))
      (let ((r (Reader with-fd fd
                 (fn (_)
                   (let ((v (Reader with-fence "~~~" rs-eval)))
                     (list v (Reader read) (Reader read)))))))
        (File close fd)
        r)))
```
---
    (6 'prose ('after))

### read answers the end marker at the mark, each time it is asked

```x
(let ((fd (rs-pipe "1 ~~~ 2\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (Reader with-fence "~~~"
                 (fn (_)
                   (let ((a (Reader read)) (b (Reader read)) (c (Reader read)))
                     (list a (Reader eof? b) (Reader eof? c)))))))))
    (File close fd)
    r))
```
---
    (1 #t #t)

### the reader goes on from just past the mark, with no space between

```x
(let ((fd (rs-pipe "7\n~~~rest\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((v (Reader with-fence "~~~" rs-eval)))
                 (list v (Reader read)))))))
    (File close fd)
    r))
```
---
    (7 'rest)

### two blocks of one source are read in turn

```x
(let ((fd (rs-pipe "1 2\n~~~\n10 20\n~~~\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((a (Reader with-fence "~~~" rs-eval)))
                 (list a (Reader with-fence "~~~" rs-eval)))))))
    (File close fd)
    r))
```
---
    (2 20)

### a mark inside a string is the string's text

```x
(let ((fd (rs-pipe "\"a ~~~ b\"\n~~~\n")))
  (let ((r (Reader with-fd fd (fn (_) (Reader with-fence "~~~" rs-eval)))))
    (File close fd)
    r))
```
---
    "a ~~~ b"

### a source that ends before the mark ends as it would without the fence

```x
(let ((fd (rs-pipe "3 4\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((v (Reader with-fence "~~~" rs-eval)))
                 (list v (Reader eof? (Reader read))))))))
    (File close fd)
    r))
```
---
    (4 #t)

### a mark inside an unclosed form is an unterminated input

```x
(guard (e 'raised)
  (Reader with-fd (rs-pipe "(+ 1\n~~~\n2)\n") (fn (_) (Reader with-fence "~~~" rs-eval))))
```
---
    'raised

### the fence is off when the thunk is done

Three backticks are three quasiquotes to x-lang, and read as that again.

```x
(let ((fd (rs-pipe "1\n```\n```a\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((v (Reader with-fence "```" rs-eval)))
                 (list v (Reader eof? (Reader read))))))))
    (File close fd)
    r))
```
---
    (1 #f)

### a raise in the thunk takes the fence off and reopens the input

```x
(let ((fd (rs-pipe "(Err raise 'rs-own \"no\" ())\n~~~\n8\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((label (guard (e (Err label e)) (Reader with-fence "~~~" rs-eval))))
                 (list label (Reader read) (Reader read)))))))
    (File close fd)
    r))
```
---
    ('rs-own '~~~ 8)

### a fence inside a fence ends its own block first

```x
(let ((fd (rs-pipe "1\n===\n2\n~~~\n3\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (Reader with-fence "~~~"
                 (fn (_)
                   (let ((inner (Reader with-fence "===" rs-eval)))
                     (list inner (rs-eval)))))))))
    (File close fd)
    r))
```
---
    (1 2)

### an empty mark is refused

```x
(guard (e (Err label e)) (Reader with-fence "" (fn (_) 1)))
```
---
    'reader

## a line

`(Reader line)` answers the next line of the reader's input as a string: a
line is one token, whatever it holds, so the prose around a block of code
is read without being read as forms.

### a line is read as it is, not as forms

```x
(let ((fd (rs-pipe "it's prose (so far\nnext\n")))
  (let ((r (Reader with-fd fd (fn (_) (Reader line)))))
    (File close fd)
    r))
```
---
    "it's prose (so far"

### a blank line is an empty string, and an indent is kept

```x
(let ((fd (rs-pipe "a\n\n  b\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((a (Reader line)) (b (Reader line)) (c (Reader line)))
                 (list a b c))))))
    (File close fd)
    r))
```
---
    ("a" "" "  b")

### a line read after a form begins just past the form

```x
(let ((fd (rs-pipe "(+ 1 2) tail\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((form (Reader read)))
                 (list form (Reader line)))))))
    (File close fd)
    r))
```
---
    (('+ 1 2) " tail")

### forms are read again once the line is

```x
(let ((fd (rs-pipe "prose (here\n(+ 1 2)\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((l (Reader line)))
                 (list l (eval! (Reader read))))))))
    (File close fd)
    r))
```
---
    ("prose (here" 3)

### the input's end ends the last line, and then is the end marker

```x
(let ((fd (rs-pipe "a\nlast")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((a (Reader line)))
                 (let ((b (Reader line)))
                   (list a b (Reader eof? (Reader line)) (Reader eof? (Reader line)))))))))
    (File close fd)
    r))
```
---
    ("a" "last" #t #t)

### an input that ends in a newline has no line after it

```x
(let ((fd (rs-pipe "a\n")))
  (let ((r (Reader with-fd fd
             (fn (_) (let ((a (Reader line))) (list a (Reader eof? (Reader line))))))))
    (File close fd)
    r))
```
---
    ("a" #t)

### under a fence the lines end where one begins with the mark

```x
(do (def rs-lines
      (fn (self acc)
        (let ((l (Reader line)))
          (if (Reader eof? l) (%reverse acc) (self (pair l acc))))))
    (let ((fd (rs-pipe "one\n~~x\n\ntwo\n~~~\nafter\n")))
      (let ((r (Reader with-fd fd
                 (fn (_)
                   (let ((in (Reader with-fence "~~~" (fn (_) (rs-lines ())))))
                     (let ((rest-of-mark (Reader line)))
                       (list in rest-of-mark (Reader line))))))))
        (File close fd)
        r)))
```
---
    (("one" "~~x" "" "two") "" "after")

### past the fence no line is read until the fence is off, and a mark that ends the input ends the lines

```x
(let ((fd (rs-pipe "one\n~~~\nafter")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((in (Reader with-fence "~~~"
                           (fn (_)
                             (let ((a (Reader line)))
                               (list a (Reader eof? (Reader line)) (Reader eof? (Reader line))))))))
                 (let ((rest-of-mark (Reader line)))
                   (list in rest-of-mark (Reader line))))))))
    (File close fd)
    r))
```
---
    (("one" #t #t) "" "after")

### lines and fenced blocks of one source are read in turn

```x
(do (def rs-doc
      (fn (self acc)
        (let ((l (Reader line)))
          (if (Reader eof? l) (%reverse acc)
            (if (str=? l "~~~x")
              (let ((v (Reader with-fence "~~~" rs-eval)))
                (Reader line)
                (self (pair (list v) acc)))
              (self (pair l acc)))))))
    (let ((fd (rs-pipe "A title\n\n~~~x\n(def rs-n 20)\n(+ rs-n 1)\n~~~\n\nMore, then:\n~~~x\n(* rs-n 2)\n~~~\nEnd.\n")))
      (let ((r (Reader with-fd fd (fn (_) (rs-doc ())))))
        (File close fd)
        r)))
```
---
    ("A title" "" (21) "" "More, then:" (40) "End.")

## the fence, asked for

`(Reader fence)` answers the mark the input is under, so a lang that reads
the input through a tokenizer of its own can end at it too.

### no fence is nil, and a fence is its mark for the length of the thunk

```x
(list (Reader fence)
      (Reader with-fence "~~~" (fn (_) (Reader fence)))
      (Reader fence))
```
---
    (() "~~~" ())

### the innermost fence is the one answered

```x
(Reader with-fence "~~~"
  (fn (_)
    (let ((inner (Reader with-fence "===" (fn (_) (Reader fence)))))
      (list inner (Reader fence)))))
```
---
    ("===" "~~~")

### a raise inside the thunk takes the mark off

```x
(list (guard (e 'raised) (Reader with-fence "~~~" (fn (_) (Err raise 'rs-own "no" ()))))
      (Reader fence))
```
---
    ('raised ())

## text put back

`(Reader unread! text)` puts bytes back ahead of what the reader has not
read.

### the text is read next, and the input goes on after it

```x
(let ((fd (rs-pipe "(1)\nrest\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((a (Reader read)))
                 (Reader unread! "(2 3)")
                 (let ((b (Reader read)))
                   (list a b (Reader line) (Reader line))))))))
    (File close fd)
    r))
```
---
    ((1) (2 3) "" "rest")

### the text goes ahead of a byte the reader had already taken

```x
(let ((fd (rs-pipe "7 8\n")))
  (let ((r (Reader with-fd fd
             (fn (_)
               (let ((a (Reader read)))
                 (Reader unread! "5")
                 (let ((b (Reader read)))
                   (list a b (Reader read))))))))
    (File close fd)
    r))
```
---
    (7 5 8)
