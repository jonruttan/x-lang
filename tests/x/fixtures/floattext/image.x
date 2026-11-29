; image.x -- a library a state image is written of, by
; tests/x/specs/e2e/tower-jit.spec.md: x-base, with floats read from text
; after it loads, so num/float.x's text base and its handler lists are made
; from the entry tests the tower compiled.  The writer names every word of
; the image, or refuses it.
(include "lib/x-base.x")
(import x/num/float float-of)
(write (list (lit floats) (float-of "12.375") (float-of "-2.5")))
(newline)
