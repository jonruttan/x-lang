# Ansi: terminal color + the REPL/help renderers
# @weight 1

## help renders code as written

### Ansi highlight writes (Syntax x)'s colours over the example's own bytes

help's examples go through `Ansi highlight`. It colours the text lexically,
so a quote form shows as the author wrote it: `'rdonly`, never the reader's
`(lit rdonly)`. Colour is forced on and the output read back through a pipe.

```x
(do (import x/repl/ansi) (import x/sys/posix) (import x/tool/syntax)
  (let ((was (Ansi enabled?)) (fds (Sys pipe)) (code "(open 'rdonly `(a ,b))"))
    (eval (lit (set! %ansi? #t)) (module x/repl/ansi))
    (Stream with-fd (rest fds) (fn (_) (Ansi highlight code)))
    (Sys close (rest fds))
    (let ((out (bytes->str (Sys fd-read (first fds) 4096))))
      (Sys close (first fds))
      (let ((want (Syntax ansi code ((Syntax x) spans code) 0 (Str8 length code))))
        (eval (list (lit set!) (lit %ansi?) was) (module x/repl/ansi))
        (list (Str8 =? out want) (null? (Str8 index-of "lit" out))
              (not (null? (Str8 index-of "'rdonly" out))))))))
```
---
    (#t #t #t)

## a printed result is drawn in the theme in use

### each value takes its class's colour, and a theme chosen later colours the next result

```x
(do (import x/repl/ansi) (import x/sys/posix) (import x/tool/syntax)
  (def was (Ansi enabled?)) (def theme (Theme current)) (def scope (module x/repl/ansi))
  (def printed
    (fn (_ value)
      (def fds (Sys pipe))
      (Stream with-fd (rest fds) (fn (_) (eval '(%ansi-theme!) scope) ((eval '%ansi-write scope) value)))
      (Sys close (rest fds))
      (def out (bytes->str (Sys fd-read (first fds) 4096)))
      (Sys close (first fds))
      out))
  (eval '(set! %ansi? #t) scope)
  (Theme use! (Theme default))
  (def a (printed (list 1 "s" 'n #\c #t)))
  (Theme use! (Theme make 'spec-results '((number () 1 ()) (name (bold) () ()))))
  (def b (printed (list 1 'n)))
  (eval (list 'set! '%ansi? was) scope)
  (Theme use! theme)
  (list (List map (fn (_ c) (not (null? (Str8 index-of c a)))) (list "\x1b[33m1" "\x1b[32m\"s\"" "\x1b[34m'n" "\x1b[35m#\\c" "\x1b[1;31m#t"))
        (List map (fn (_ c) (not (null? (Str8 index-of c b)))) (list "\x1b[31m1" "\x1b[1m'n"))))
```
---
    ((#t #t #t #t #t) (#t #t))
