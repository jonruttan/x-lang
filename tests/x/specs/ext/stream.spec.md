# @lib ../tests/x/lib/stream.x
# @weight 1

Stream (`lib/x/sys/stream.x`) redirects output by pushing/popping the base's
`fileout` fd -- pure X, no syscall. These cases exercise the syscall-free
surface: construction, the redirect plumbing, and restore. The file-backed
methods (`to-file`, `write`, `with-file`) need the radon dialect and
are verified separately.

The redirect cases deliberately retarget output to the *current* fd, so nothing
actually moves -- they pin down the plumbing (set / run-thunk / restore / return
value) without performing real I/O.

## stream: construction

### to-fd wraps the given fd

```x
(do
  (def s (Stream to-fd 7))
  (eq? (s fd) 7))
```
---
    #t

### a wrapped fd is not owned -- close is a no-op returning nil

```x
(do
  (def s (Stream to-fd 7))
  (null? (s close)))
```
---
    #t

### stdout / stderr convenience constructors carry fd 1 / 2

```x
(and (eq? ((Stream stdout) fd) 1)
     (eq? ((Stream stderr) fd) 2))
```
---
    #t

## stream: redirect plumbing

### with-fd runs the thunk and returns its value

```x
(Stream with-fd (Stream output-fd) (fn (_) 42))
```
---
    42

### with-fd restores the previous output fd afterward

```x
(do
  (def before (Stream output-fd))
  (Stream with-fd before (fn (_) ()))
  (eq? (Stream output-fd) before))
```
---
    #t

### (s with thunk) redirects through the stream and returns the thunk's value

```x
(do
  (def s (Stream to-fd (Stream output-fd)))
  (s with (fn (_) 99)))
```
---
    99

## stream: the output is a stack

`with-fd` pushes its descriptor and pops it, so a thunk may push another and
is back on its own when the inner one ends. Nothing is written in these
cases: the descriptors are only read back with `output-fd`.

### an inner stream is on top for its thunk, and the outer one after it

```x
(Stream with-fd 7
  (fn (_)
    (let ((a (Stream output-fd)))
      (let ((b (Stream with-fd 8 (fn (_) (Stream output-fd)))))
        (list a b (Stream output-fd))))))
```
---
    (7 8 7)

### a thunk that raises leaves the stack as it was

```x
(do
  (def before (Stream output-fd))
  (guard (e ()) (Stream with-fd 7 (fn (_) (error (lit stream-spec)))))
  (eq? (Stream output-fd) before))
```
---
    #t

## stream: the error stream is a stack too

### with-error-fd pushes on the error stack and leaves the output alone

```x
(do
  (def out (Stream output-fd))
  (def err (Stream error-fd))
  (def in (Stream with-error-fd 9
            (fn (_) (list (Stream error-fd) (eq? (Stream output-fd) out)))))
  (list in (eq? (Stream error-fd) err)))
```
---
    ((9 #t) #t)

### with-fd leaves the error stack alone

```x
(do
  (def err (Stream error-fd))
  (Stream with-fd 7 (fn (_) (eq? (Stream error-fd) err))))
```
---
    #t

### (s with-error thunk) pushes the stream and returns the thunk's value

```x
(do
  (def s (Stream to-fd 9))
  (list (s with-error (fn (_) (Stream error-fd))) (eq? (Stream error-fd) 9)))
```
---
    (9 #f)

## stream: the descriptor on top is an integer

A program that writes its output itself hands `(Stream output-fd)` to
`File write`, with no stream pushed as with one.

### output-fd and error-fd are integers a caller can compute with

```x
(list (eq? (+ (Stream output-fd) 0) (Stream output-fd))
      (eq? (+ (Stream error-fd) 0) (Stream error-fd)))
```
---
    (#t #t)
