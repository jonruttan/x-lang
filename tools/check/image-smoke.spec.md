# An installed tree's state image

tools/check/image-smoke.sh runs this file from a state image of x-base.x
that an installed tree wrote, through that tree's own runner.  The image
holds Hash fnv-1a's compiled entry armed, not yet compiled: the first call
after the load compiles it.

## an armed entry's first call after the load

### a lexer made from the image

The make keys the byte cache with Hash fnv-1a, the entry's first call.  On
v0.67.0 and v0.68.0 its compile called the entry again, without end, and
the process died with exit 139.

```x
(def nb (list (pair 0 8) (pair 11 31) (pair 33 255) (pair -128 -1)))
(display ((Lexer make (list (Lexer skip " \t\n") (Lexer run (lit run) nb nb))) read-str "a b"))
```
---
    ((run a) (run b))
