(module scoped/kept)
; kept.x -- exports a class under the name alpha's class has, marked (own
; NAME): it stays this module's, and alpha's keeps the root.
(import x/type/class)
(def-class Alpha ()
  (static (method twice (self n) (* n 2))))
(provide scoped/kept (own Alpha))
