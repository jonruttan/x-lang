; ownless.x -- marks (own NAME) with no (module) header: its definitions are
; the root's, so it has none to keep.
(provide scoped/ownless (own ownless-name))
(def ownless-name 1)
