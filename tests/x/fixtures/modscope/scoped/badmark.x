(module scoped/badmark)
; badmark.x -- an export that is not a name, (global name) or (own name).
(def badmark-one 1)
(provide scoped/badmark (other badmark-one))
