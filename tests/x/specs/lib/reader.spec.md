# Reader: a source on the reader's input stack
# @weight 1

The base's input is a stack, and the reader reads whatever is on top, a
buffer at a time. `Reader` pushes a descriptor or a file for the length of a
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
