; operatives.x -- do and begin, the sequencing forms, and %root-def! (bootstrap)
;
; do is the engine's %seq: each form but the last is evaluated in the caller's
; environment, so a def in the body binds there, and the last is handed to the
; trampoline in tail position.  No forms answers nil; a dotted body raises
; where the walk reaches the dot, the forms before it evaluated.
(def do %seq)

(def begin do)

; (%root-def! name value) binds name to value in the root, from any
; environment.  A boot file that evaluates its body in an environment of its
; own (lib/x/boot/printer.x) binds with it the names other files read.  The
; value is quoted in the def form it builds, so a pair is bound as it is.
(def %root-def!
  ((fn (_ root)
     (fn (_ name value)
       (eval (pair (lit def) (pair name (pair (pair (lit lit) (pair value ())) ()))) root)))
   ((op () e e))))
