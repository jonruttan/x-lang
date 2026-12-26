; strip-highlights.x -- Write a copy of a PDF without its highlights
;
; Usage:
;   sh x.sh -q -f examples/x/strip-highlights.x -- IN.pdf [OUT.pdf] [--notes]
;
; Every /Highlight annotation on every page, and the pop-up attached to it,
; is written as null in an incremental update after the file's own bytes, so
; the pages and everything else stay as they were.  --notes takes the sticky
; notes (/Text) too.  OUT defaults to IN's name with -clean before .pdf.
; With no file named it prints how to run it.

(import x/codec/pdf)
(import x/codec/bytes)
(import x/sys/file)

; The output's name when none is given: book.pdf to book-clean.pdf
(def clean-name
  (fn (_ in)
    (Str8 append
      (if (Str8 ends? ".pdf" in) (Str8 sub 0 (- (Str8 length in) 4) in) in)
      "-clean.pdf")))

; An object is a tagged list, such as (name "Highlight") or (ref 12 0)
(def tagged? (fn (_ x tag) (if (pair? x) (eq? (first x) tag) #f)))

; The value of KEY in a dictionary as it is written, so that a reference
; stays one: (Pdf lookup) would answer the object it refers to.
(def entry
  (fn (_ dict key)
    (def found (List find (fn (_ e) (str=? (first e) key)) (rest dict)))
    (if (null? found) () (rest found))))

; A page's annotations whose subtype is one of SUBTYPES
(def marks
  (fn (_ f page subtypes)
    (def annots (Pdf lookup f page "Annots"))
    (List filter
      (fn (_ a)
        (def subtype (Pdf lookup f a "Subtype"))
        (if (tagged? subtype (lit name)) (List includes? (first (rest subtype)) subtypes) #f))
      (if (tagged? annots (lit array)) (rest annots) ()))))

; The references to take away for the annotation A: its own and its pop-up's.
; None for one written into its page directly, which has no number to update.
(def references
  (fn (_ f a)
    (if (tagged? a (lit ref))
      (List filter (fn (_ x) (tagged? x (lit ref))) (list a (entry (Pdf resolve f a) "Popup")))
      ())))

; Each reference once: an update writes an object's number once
(def once
  (fn (_ refs)
    (List fold
      (fn (_ kept r)
        (if (List any? (fn (_ k) (= (List ref 1 k) (List ref 1 r))) kept) kept (pair r kept)))
      () refs)))

(def write-region
  (fn (_ path region)
    (def fd (File open path (list (lit wronly) (lit creat) (lit trunc)) 420)) ; 0644
    (when (< fd 0) (Err raise (lit io) (Str8 append "cannot write " path) ()))
    (def size (List ref 2 region))
    (def written (File write fd (first region) size))
    (File close fd)
    (unless (= written size) (Err raise (lit io) (Str8 append "could not write all of " path) ()))))

(def strip
  (fn (_ in out subtypes)
    (def bytes (Bytes of-file in))
    (def f (Pdf open (first bytes) (List ref 2 bytes)))
    (def found (List flat-map (fn (_ page) (marks f page subtypes)) (Pdf pages f)))
    (def gone (once (List flat-map (fn (_ a) (references f a)) found)))
    (def left (List length (List filter (fn (_ a) (not (tagged? a (lit ref)))) found)))
    ; (NUMBER GENERATION BODY), the body nil: the object becomes null
    (write-region out
      (Pdf append f (List map (fn (_ r) (list (List ref 1 r) (List ref 2 r) ())) gone)))
    (display (Str8 append "removed " (Str8 str (List length gone)) " annotations -> " out))
    (newline)
    (when (< 0 left)
      (display (Str8 append (Str8 str left) " written into pages directly were left"))
      (newline))))

(def args (rest (Sys args (lit program))))
(def paths (List filter (fn (_ a) (not (Str8 starts? "--" a))) args))
(if (null? paths)
  (do
    (display "usage: sh x.sh -q -f examples/x/strip-highlights.x -- IN.pdf [OUT.pdf] [--notes]")
    (newline))
  (strip
    (first paths)
    (if (null? (rest paths)) (clean-name (first paths)) (first (rest paths)))
    (if (List includes? "--notes" args) (list "Highlight" "Text") (list "Highlight"))))
