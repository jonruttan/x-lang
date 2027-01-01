# @lib ../tests/x/lib/io.x
# @weight 1

# Real file I/O round-trips (Sys / File / Stream)

Actual end-to-end file I/O: write a temp file, read it back, assert the bytes,
and unlink. Previously untested -- `ext/file.spec.md` and `ext/stream.spec.md`
stub the syscall or only test fd-wrapping. `Sys` reads via libc FFI and returns
a list of byte values; `File` writes via raw syscall; `Stream` redirects
displayed output to a file. Each test takes a fresh `/tmp` file from
`File temp`, so overlapping runs never share one, and unlinks it.

(Bytes are asserted directly: "abc" = `(97 98 99)`, "hello" =
`(104 101 108 108 111)`, "hi" = `(104 105)`.)

## Sys (libc FFI)

### write then read round-trips the bytes

```x
(do
  (def %t (File temp "/tmp/x-spec-io-sys-"))
  (File close (first %t))
  (def %p (rest %t))
  (def %w (Sys open-write %p)) (Sys fd-write %w "abc") (Sys close %w)
  (def %r (Sys open-read %p)) (def %b (Sys fd-read %r 8)) (Sys close %r)
  ((syscall-door 'unlink) %p)
  %b)
```
---
    (97 98 99)

### fd-read returns nil at end of file

```x
(do
  (def %t (File temp "/tmp/x-spec-io-eof-"))
  (File close (first %t))
  (def %p (rest %t))
  (def %w (Sys open-write %p)) (Sys fd-write %w "z") (Sys close %w)
  (def %r (Sys open-read %p))
  (Sys fd-read %r 8)
  (def %eof (Sys fd-read %r 8))
  (Sys close %r)
  ((syscall-door 'unlink) %p)
  (null? %eof))
```
---
    #t

### file-exists? tracks create then unlink

```x
(do
  (def %t (File temp "/tmp/x-spec-io-exists-"))
  (File close (first %t))
  (def %p (rest %t))
  ((syscall-door 'unlink) %p)
  (def %before (Sys file-exists? %p))
  (def %w (Sys open-write %p)) (Sys fd-write %w "x") (Sys close %w)
  (def %after (Sys file-exists? %p))
  ((syscall-door 'unlink) %p)
  (def %gone (Sys file-exists? %p))
  (list %before %after %gone))
```
---
    (#f #t #f)

## File (raw syscall) write + Sys read

### File write lands bytes that read back

```x
(do
  (def %t (File temp "/tmp/x-spec-io-file-"))
  (File close (first %t))
  (def %p (rest %t))
  (def %w (File open %p (list 'wronly 'creat 'trunc)))
  (File write %w "hello" 5)
  (File close %w)
  (def %r (Sys open-read %p)) (def %b (Sys fd-read %r 16)) (Sys close %r)
  ((syscall-door 'unlink) %p)
  %b)
```
---
    (104 101 108 108 111)

## File (raw syscall) read

Reads fill a caller-allocated buffer; `(str make)` provides the GC-owned
region (File read/getc were blocked before it existed).

### File read fills a (str make) buffer

```x
(do
  (def %t (File temp "/tmp/x-spec-io-fread-"))
  (File close (first %t))
  (def %p (rest %t))
  (def %w (Sys open-write %p)) (Sys fd-write %w "abc") (Sys close %w)
  (def %r (File open %p 'rdonly))
  (def %buf ((prim-ref 'str 'make) 8))
  (def %n (File read %r %buf 8))
  (File close %r)
  ((syscall-door 'unlink) %p)
  (list (> %n 0) (%str-ref %buf 0)))
```
---
    (#t #\a)

### File getc returns the first byte as a char

```x
(do
  (def %t (File temp "/tmp/x-spec-io-getc-"))
  (File close (first %t))
  (def %p (rest %t))
  (def %w (Sys open-write %p)) (Sys fd-write %w "Q") (Sys close %w)
  (def %r (File open %p 'rdonly))
  (def %c (File getc %r))
  (File close %r)
  ((syscall-door 'unlink) %p)
  %c)
```
---
    #\Q

## Stream (redirect display to a file)

### with-file writes the displayed output

```x
(do
  (def %t (File temp "/tmp/x-spec-io-stream-"))
  (File close (first %t))
  (def %p (rest %t))
  (Stream with-file %p (fn (_) (display "hi")))
  (def %r (Sys open-read %p)) (def %b (Sys fd-read %r 8)) (Sys close %r)
  ((syscall-door 'unlink) %p)
  %b)
```
---
    (104 105)

### a stream pushed inside another takes the output, and the outer one has the rest

`a` and `c` are displayed with the outer file on top of the output stack,
`b` with the inner one pushed over it.

```x
(do
  (def %t1 (File temp "/tmp/x-spec-io-stream-")) (File close (first %t1))
  (def %t2 (File temp "/tmp/x-spec-io-stream-")) (File close (first %t2))
  (Stream with-file (rest %t1)
    (fn (_)
      (display "a")
      (Stream with-file (rest %t2) (fn (_) (display "b")))
      (display "c")))
  (def %r1 (Sys open-read (rest %t1))) (def %b1 (Sys fd-read %r1 8)) (Sys close %r1)
  (def %r2 (Sys open-read (rest %t2))) (def %b2 (Sys fd-read %r2 8)) (Sys close %r2)
  ((syscall-door 'unlink) (rest %t1)) ((syscall-door 'unlink) (rest %t2))
  (list %b1 %b2))
```
---
    ((97 99) (98))

### with-error-file takes what is written to the error stream

```x
(do
  (def %t (File temp "/tmp/x-spec-io-stream-"))
  (File close (first %t))
  (def %p (rest %t))
  (Stream with-error-file %p (fn (_) (File write (Stream error-fd) "no" 2)))
  (def %r (Sys open-read %p)) (def %b (Sys fd-read %r 8)) (Sys close %r)
  ((syscall-door 'unlink) %p)
  %b)
```
---
    (110 111)

### (Stream output-fd) is a descriptor File write takes, with no stream pushed

Nothing is written: the call is made with no bytes, and answers their count.

```x
(list (File write (Stream output-fd) "" 0) (File write (Stream error-fd) "" 0))
```
---
    (0 0)
