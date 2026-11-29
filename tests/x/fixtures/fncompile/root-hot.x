; root-hot.x -- a library a state image is written of and loaded from, by
; tests/x/specs/ext/fn-compile.spec.md: compile-root! compiles the root's hot
; closures (str=?, %rev-onto, %fold-go, %tab-find!), which compile again as
; the image loads, and a class is made whose instances the loaded image
; makes and sends to.
(include "lib/x-core.x")
(import x/tool/fn-compile compile-root!)
(def %fch-entries (compile-root! "tests/x/fixtures/fncompile/none"))
(def-class FchK () (x 1)
  (method %hid (self) (pair (lit hid) (self x)))
  (method pub (self) (self %hid))
  (method a4 (self) 4))
