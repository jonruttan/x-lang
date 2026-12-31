; lexer.x -- Lexer: a tokenizer base built from data rules, its analysers
; compiled
;
; A lexer is a child base ((Base make-tok)) carrying one tokenizer type a rule.
; The engine's token loop drives those types a character at a time, and an
; analyser state is native code when the assembler lane is open and the
; interpreted twin of the same form when it is not: 0.2 us a byte compiled,
; against 40-130 us for a byte walk written in x (x/lexing-survey.md).
;
; Rules are data.  Each is made by a static below and names the kind of
; token it reads; (Lexer make rules) turns the list into the base.  Every
; state is spelled as a (fn (me buffer score chr) ...) FORM in the assembler
; lane's dialect -- nested if, and, or, %seq, the %buffer-* and %score-*
; doors, `me` for the self loop, other states as free variables -- so one
; form serves both realizations: the assembler lane lowers it, and the twin is the
; same form evaluated with its free variables substituted.
;
; The token loop hands a tie to the type registered first, so the first
; rule in the list wins an equal-length match: list a keyword table before
; the identifier run that would also read it.  A longer match wins over a
; shorter one whatever the order.
;
; The base is process state: (Base make-tok) allocates it on a chain of its
; own that no state image can carry, and compiled code lives in a page this
; process mapped.  So make registers a transient that drops the base and
; the states before an image is written, and a recache hook that makes them
; again, from the rules, after a load.  A consumer holds the Lexer and
; nothing else.
(module x/reader/lexer)

(import x/type/class)
(import x/type/base)
(import x/type/buf)
(import x/protocol/str/str8)
(import x/core/doors buf-tok char->int heap-collect image-recache-hook! image-transient! int+ int- int< int= int>> obj->ptr obj-ref ptr->int str-byte-len str-byte-ref str-make tok-read-str)
(import x/type/dict)

(def-class Lexer ()
  (doc "A tokenizer base built from data rules, its analyser states compiled to native code when the assembler lane is open and interpreted otherwise. Make one with (Lexer make rules), where each rule is made by run, skip, table, quoted, until, number, nested, word, escape, pattern, any or record; read text with (l read-str s), a span of bytes with (l read-span s start len), the source the reader's input is on with (l read-input), or a token of it at a time with (l read-token) inside (l with-input thunk). A token is (tag text); from a number rule (tag text label), from a record rule (tag bytes length)."
    (note "The first rule in the list wins an equal-length tie; a longer match wins regardless. List a keyword table before the identifier run that would also read it.")
    (note "A character class is a list of byte codes, (lo . hi) pairs and strings (each byte a member), or one bare string; a character literal counts as its code.")
    (note "The base and its states are dropped before a state image is written and made again after a load: a consumer holds the Lexer, never its raw base.")
    (note "A make with every state compiled records a plan in its cache group, and a later make of the same rules -- in this heap, or in a process that reads the group file -- rebuilds the states from it with no form made, printed or checked; the replayed field says which make ran.")
    (note "The first make in a process imports x/tool/asm-cache. A bundle that writes a state image and makes its lexer outside it reads that module from source at the first make, which under a lang whose reader analysers make every later read dear (the numeric tower) costs seconds: import x/tool/asm-cache where the image is written.")
    (example "(let ((l (Lexer make (list (Lexer skip \" \") (Lexer run 'word (list (pair 97 122)) (list (pair 97 122))))))) (l read-str \"ab c\"))" "(('word \"ab\") ('word \"c\"))"))
  (doc (rules ()) "The rules the base is built from, in priority order"
    (example "(List length ((new Lexer rules (list (Lexer skip \" \"))) rules))" "1"))
  (doc (raw ()) "The raw tokenizer base, or nil between an image write and its load"
    (example "(null? ((new Lexer) raw))" "#t"))
  (doc (states ()) "Every state installed on the base -- the compiled ones as native code, the rest as closures; held so the collector keeps them"
    (example "(null? ((new Lexer) states))" "#t"))
  (doc (compiled 0) "How many states the assembler lane compiled in the last make; 0 when the lane is closed"
    (example "((new Lexer) compiled)" "0")
    (sample "(l compiled)" "the count from l's make, which differs with the lane"))
  (doc (replayed #f) "Whether the last make rebuilt the states from the plan its cache group holds, with no form made, rather than making them"
    (example "((new Lexer) replayed)" "#f"))
  (doc (reader ()) "The closure read-str calls: the tokenizing door and the raw base bound once, so a read costs no class dispatch. Made with the base, and nil while the base is"
    (example "(null? ((new Lexer) reader))" "#t"))
  (doc (resets ()) "A state for each nested and word rule that puts its return stack at depth 0, called before every read: a read that ended inside an open span leaves the depth where it stopped"
    (example "(null? ((new Lexer) resets))" "#t"))
  (doc (fence ()) "The analyser cell of the base's closing-fence type, which read-input fills for a read under a fence and empties after it; nil while the base is"
    (example "(null? ((new Lexer) fence))" "#t"))
  (doc (marks ()) "The fence marks read-input has met, as ((MARK . STATE) ...): the first analyser state of each, made once a mark"
    (example "(null? ((new Lexer) marks))" "#t"))
  (doc (hit ()) "A cell the closing-fence type's read handler sets when it ends an input; nil while the base is"
    (example "(null? ((new Lexer) hit))" "#t"))
  (doc (stop ()) "The base's stop type, which ends a read of a text after one token, as (CELL ANALYSER . SEEN): its analyser cell, the analyser the cell is given for such a read, and what the analyser noted; nil while the base is"
    (example "(null? ((new Lexer) stop))" "#t"))
  (doc (pull ()) "The closures read-token and unread! call, as (READ . UNREAD), made by with-input for the length of its thunk; nil outside one"
    (example "(null? ((new Lexer) pull))" "#t"))

  (method read-str (self (param s STRING "Text to tokenize"))
    (doc "The tokens of s, in order, each (tag text) or (tag text label); dropped tokens (skip, an until rule with no tag) do not appear. Nothing is appended: the end of the text ends the last token wherever its rule would end it before any byte."
      (returns LIST "The token list, nil for empty input")
      (example "(let ((l (Lexer make (list (Lexer skip \" \") (Lexer run 'word \"ab\" \"ab\"))))) (l read-str \"a b\"))" "(('word \"a\") ('word \"b\"))"))
    ; One field read and a call: the reader closes over everything a read
    ; needs, so a short read pays for the tokens, not for class dispatch.
    (def r (self reader))
    (if (null? r) (do (self remake!) ((self reader) s)) (r s)))

  (method read-span (self (param s STRING "Bytes, NULs included: a (str make) region, a file read whole")
                          (param start INTEGER "Byte offset of the span")
                          (param len INTEGER "Its length in bytes"))
    (doc "The tokens of the len bytes of s at start, in order. Nothing is appended, as read-str appends nothing: a record ends on its own last byte, and the read stops at the first byte no rule claims -- the end of the records. Needs an engine whose tok read-str takes a span (x-engine-c after v0.2.20); raises a label 'lexer Err on one that does not."
      (returns LIST "The token list, nil when the span starts with no token")
      (sample "(l read-span story pc 64)" "the instructions at pc, up to the first byte that starts none"))
    (Lexer %span-check)
    (if (null? (self raw)) (self remake!) ())
    ((fn (self rs) (if (null? rs) () (do ((first rs) () () () 0) (self (rest rs))))) (self resets))
    ((fn (self ts acc)
       (if (null? ts)
         ((fn (self xs out) (if (null? xs) out (self (rest xs) (pair (first xs) out)))) acc ())
         (self (rest ts) (if (eq? (first ts) (Lexer %dropped)) acc (pair (first ts) acc)))))
     (tok-read-str (self raw) s start len) ()))

  ; The base has an input of its own, so it is lent the session's descriptor
  ; for the length of a thunk: the bytes come off the descriptor a token at a
  ; time, and the session's input is left where the reads stopped -- ended,
  ; when the descriptor is, as the session's own reader leaves one it has
  ; read through.
  ;
  ; BYTES READ AHEAD ARE THE SESSION'S BETWEEN TOKENS.  Finding where a token
  ; ends means reading past it, and every rule that began at its first byte
  ; read as far as it could.  Those bytes are off the descriptor, in this
  ; base's buffer; after each token they go to the session's buffer, and
  ; before each they come back.  So between two tokens the input is whole
  ; where the session's reader looks for it: another lexer, (Reader line) or
  ; (Reader unread!) may take the next read.
  (method with-input (self (param thunk CALLABLE "Zero-arg thunk to run with the reader's input lent to this lexer"))
    (doc "Run thunk with the source the reader's input is on lent to this lexer: inside it (l read-token) answers the next token, taken off the descriptor as it is asked for. No text of the source is held. Under a closing fence (Reader with-fence) the tokens end where one would begin with the mark, and the reader is left just past it."
      (returns ANY "thunk's result")
      (note "Between two tokens nothing of the input is held back from the session's reader: the bytes this lexer read ahead are in the reader's buffer, so another lexer's with-input, (Reader line) or (Reader unread!) may come between two reads.")
      (note "The fence is seen where a token begins, and the longest match wins as it does between rules: a mark inside a string or a comment is that token's text, and a rule that reads the mark and more reads past it.")
      (note "The descriptor's end ends the last token as the end of a text does (read-str): a run with no byte after it is taken, and so is a span its close never ended, where its rule says so (until's to-end).")
      (sample "(Reader with-fd fd (fn (_) (l with-input (fn (_) (l read-token)))))" "the first token on fd")
      (see read-token) (see read-input))
    (import x/reader/reader)
    (if (null? (self raw)) (self remake!) ())
    ((fn (self rs) (if (null? rs) () (do ((first rs) () () () 0) (self (rest rs))))) (self resets))
    (let ((raw (self raw)) (mark (Reader fence)) (dropped (Lexer %dropped))
          (ev (Lexer %base-eval)) (form (list (prim-ref (lit io) (lit read))))
          (acell (self fence)) (hit (self hit)) (outer (self pull))
          (append (prim-ref (lit buf) (lit append)))
          (last-char (prim-ref (lit buf) (lit last-char))))
      (let ((in (first (Base cell (%base) (lit filein))))
            (own (first (Base cell raw (lit filein))))
            (sbuf (first (Base cell (%base) (lit buffer))))
            (cbuf (first (Base cell raw (lit buffer))))
            (stack (first acell))
            ; The unread bytes of buffer FROM go onto the end of buffer TO
            ; and come off FROM.  A buffer is its start, then a cell of its
            ; read and write cursors; each byte is stepped over and read
            ; back as the last one read, so no line is counted and no
            ; descriptor is asked.
            (pour (fn (_ from to)
                    (let ((cur (rest from)))
                      (let ((end (ptr->int (obj->ptr (obj-ref cur 1)))))
                        ((fn (self p)
                           (if (int< p end)
                             (do (%set-cell-int! cur (int+ p 1))
                                 (append to (last-char from))
                                 (self (int+ p 1)))
                             ()))
                         (%cell-int cur)))))))
        (let ((was (%cell-int own))
              ; THE END OF A DESCRIPTOR.  The engine takes a token at the end
              ; of a text wherever its rule scored it: a run with no byte
              ; after it, a span its close never ended (until's to-end).  A
              ; descriptor's end scores nothing, so the token that touches it
              ; is lost and a shorter rule reads its first byte.  Once the
              ; descriptor has ended, what is unread is all there is: it is
              ; read as a text (TAIL), a token a read, and ENDED says so.  A
              ; session whose input had ended before the lend starts there.
              (ended (pair (int< (%cell-int in) 0) ()))
              (stop (self stop))
              (flip (fn (_) (%set-cell-int! own (- (- 0 (%cell-int own)) 1)))))
          (def text-of
            (fn (_ t) (if (pair? t) (if (pair? (rest t)) (if (str? (first (rest t))) (first (rest t)) "") "") "")))
          ; The unread bytes of the session's buffer as a text, left unread.
          (def unread-text
            (fn (_)
              (let ((cur (rest sbuf)))
                (let ((end (ptr->int (obj->ptr (obj-ref cur 1)))) (at (%cell-int cur)))
                  (let ((held ((fn (self p acc)
                                 (if (int< p end)
                                   (do (%set-cell-int! cur (int+ p 1))
                                       (self (int+ p 1) (pair (last-char sbuf) acc)))
                                   acc))
                               at ())))
                    (%set-cell-int! cur at)
                    (bytes->str (%reverse held)))))))
          ; N unread bytes of the session's buffer taken.
          (def step
            (fn (_ n) (let ((cur (rest sbuf))) (%set-cell-int! cur (int+ (%cell-int cur) n)))))
          (def lexer self)
          ; One token of the text the session's buffer holds, or a span the
          ; rules drop.  The stop type (%stop-type!) is given its analyser
          ; for the read: it notes where the first token began, and takes
          ; the rest of the text where the second would begin, so the read
          ; ends there and what the first token took is known.  With no
          ; second token the first ran to the end of the text -- or no rule
          ; read its first byte, and nothing is taken: a skip rule's token
          ; leaves no trace, so a text whose first byte a skip rule reads
          ; was taken whole.
          (def tail
            (fn (self)
              (let ((text (unread-text)) (cell (first stop)) (seen (rest (rest stop))))
                (if (int= (str-byte-len text) 0) %token-eof
                  (let ((top (first cell)))
                    (%set-first! seen ())
                    (%set-first! (rest seen) ())
                    (%set-first! cell (pair (first (rest stop)) (rest top)))
                    (let ((ts (guard (e (do (%set-first! cell top) (error e)))
                                (tok-read-str raw text))))
                      (%set-first! cell top)
                      (let ((took (first (rest seen))) (fenced? (first hit)))
                        ; the fence's handler latched an input already ended
                        (if fenced? (flip) ())
                        (match
                          ; a fence where the second token would begin is
                          ; met again by the next read
                          ((not (null? took))
                            (do (%set-first! hit #f)
                                (step took)
                                (if (if (null? ts) #t (eq? (first ts) dropped)) (self) (first ts))))
                          (fenced? (do (step (str-byte-len mark)) %token-eof))
                          ((not (null? ts))
                            (do (step (str-byte-len text))
                                (if (eq? (first ts) dropped) %token-eof (first ts))))
                          ((Lexer %skips? (lexer rules) (char->int (str-byte-ref text 0)))
                            (do (step (str-byte-len text)) %token-eof))
                          (#t %token-eof)))))))))
          (def pull
            (fn (self)
              (match
                ; past a fence nothing is read: what lies there is the session's
                ((first hit) %token-eof)
                ((first ended) (tail))
                (#t
                  (do (pour sbuf cbuf)
                      (let ((t (ev raw form)))
                        (pour cbuf sbuf)
                        (if (if (first hit) #f (int< (%cell-int own) 0))
                          ; the descriptor ended under this read: what it
                          ; took goes back, to be read as the end of a text
                          (do (Reader unread! (text-of t))
                              (%set-first! ended #t)
                              (self))
                          (if (eq? t dropped) (self) t))))))))
          ; Text goes back on the session's reader (Reader unread!).  A fence
          ; the reads ran to took its mark off the input and ended it: the
          ; mark goes back behind the text and the input is open again, so
          ; the reads after this one meet the fence where it is.  A fence met
          ; past the descriptor's end left the input ended.
          (def back
            (fn (_ text)
              (if (first hit)
                (do (if (first ended) () (flip))
                    (%set-first! hit #f)
                    (Reader unread! (Str8 append text mark)))
                (Reader unread! text))))
          (def undo
            (fn (_)
              (lexer pull outer)
              (%set-first! acell stack)
              ; a fence ends this source and not the session's input: the
              ; latch comes off before the session takes the cell's word back
              (if (first hit)
                (do (if (first ended) () (flip)) (%set-first! hit #f))
                ())
              (%set-cell-int! in (%cell-int own))
              (%set-cell-int! own was)))
          (%set-first! hit #f)
          (%set-cell-int! own (%cell-int in))
          ; what a source before this one left unread is not this one's
          ((prim-ref (lit buf) (lit reset)) cbuf)
          (if (null? mark) ()
            (%set-first! acell (pair (list (Lexer %fence-state self mark)) (rest stack))))
          (self pull (pair pull back))
          (let ((value (guard (e (do (undo) (error e))) (thunk))))
            (undo)
            value)))))

  (method read-token (self)
    (doc "The next token of the input lent by with-input, as read-str answers one: (tag text) or (tag text label). Dropped tokens are passed over. At the end of the input, or at its closing fence, the answer is the end marker (Reader eof?)."
      (returns ANY "A token, or the end marker")
      (sample "(l with-input (fn (_) (list (l read-token) (l read-token))))" "the first two tokens of the reader's input")
      (see with-input))
    (def p (self pull))
    (if (null? p)
      (Err raise (lit lexer) "Lexer read-token: no input is lent to this lexer; call it inside with-input" ())
      ((first p))))

  (method unread! (self (param text STRING "Bytes to put back, the next this lexer will read"))
    (doc "Put text back on the input lent by with-input, ahead of what has not been read (Reader unread!): the next read-token begins at text's first byte. Where the reads had run to the closing fence, the fence is met again after the text. A parser that read ahead as one kind of token and finds it should have read another puts the text of what it read back and reads again."
      (returns ANY "Nil")
      (sample "(l with-input (fn (_) (let ((t (l read-token))) (l unread! (first (rest t))) (l read-token))))" "the first token of the input, read twice")
      (see with-input) (see read-token))
    (def p (self pull))
    (if (null? p)
      (Err raise (lit lexer) "Lexer unread!: no input is lent to this lexer; call it inside with-input" ())
      ((rest p) text)))

  (method read-input (self)
    (doc "The tokens of the source the reader's input is on, in order, as read-str answers a text's: every read-token of a with-input, to the end of the input or its closing fence."
      (returns LIST "The token list, nil for an input at its end")
      (sample "(Reader with-fd fd (fn (_) (l read-input)))" "the tokens of everything on fd")
      (sample "(Reader with-fence \"```\" (fn (_) (l read-input)))" "the tokens up to the line ```, with the reader left just past the mark")
      (see with-input) (see read-str))
    (self with-input
      (fn (_)
        (let ((pull (first (self pull))))
          ((fn (self acc)
             (let ((t (pull)))
               (if (same? t %token-eof)
                 ((fn (self xs out) (if (null? xs) out (self (rest xs) (pair (first xs) out)))) acc ())
                 (self (pair t acc)))))
           ())))))

  (method remake! (self)
    (doc "Make the base and its states again from the rules -- what the recache hook does after an image load; a consumer never needs to call it."
      (returns ANY "The raw base")
      (example "(let ((l (new Lexer rules (list (Lexer skip \" \") (Lexer run 'w \"a\" \"a\"))))) (l remake!) (l read-str \"a aa\"))" "(('w \"a\") ('w \"aa\"))"))
    (self states ())
    (self compiled 0)
    (self replayed #f)
    (self resets ())
    (self marks ())
    (self raw (Base raw-of (Base make-tok)))
    ; registered ahead of every rule, so the fence wins an equal-length tie
    (self fence (Lexer %fence-type! self))
    (self stop (Lexer %stop-type! self))
    ; One rule list makes the same states in every process, so their compiles
    ; run as one cache group keyed by the rules: a later
    ; process loads all of them in one read instead of hashing and reading
    ; each state's entry.  A make with every state compiled also records a
    ; plan in the group -- each state's entry and what its free variables
    ; are -- and a later make whose group holds every entry rebuilds the
    ; states from it, with no form made, printed or checked.
    (if (Lexer %jit?)
      ((prim-ref (lit compile) (lit asm-cache-group))
        (Lexer %group-key (self rules))
        (fn (_)
          (if (Lexer %replay! self)
            (self replayed #t)
            (Lexer %install-recording! self))))
      (Lexer %install! self (self rules)))
    (self reader (Lexer %reader-for self))
    (self raw))

  (static
    ; --- the one catalogue door x/core/doors does not carry ----------------------
    (%base-eval (prim-ref (lit base) (lit eval)))
    ; Is the assembler lane open?  Probed by one state in the form every state
    ; takes; probed again after an image load, when the compiler has its
    ; addresses back.
    (%jit-cell (pair () ()))
    ; what a dropped span's read handler answers; read-str leaves it out
    (%dropped (pair (lit dropped) ()))
    ; The version of the states a rule list makes.  It is part of every group
    ; key and every plan, so a change to how states are made -- a form, an
    ; fvar's name or value, a state added or dropped -- MUST bump it: a plan
    ; recorded by the old code would otherwise be replayed as the new.  The
    ; digest case in tests/x/specs/lib/lexer-plan.spec.md fails on any such
    ; change until both it and this number are updated.
    (%plan-version 8)
    ; Group keys made, as ((RULES . KEY) ...): a key is the rules printed,
    ; which costs a make more than its replay's types do, and
    ; a remake -- the recache hook after every image load -- asks again for
    ; the same rule list, the same object.
    (%keys (pair () ()))
    ; The recorder a full make runs under: on, then the states made, newest
    ; first, as (state text fvars names) -- TEXT the cache key, nil for a
    ; twin, NAMES the free variables its held entry patches, read as the
    ; state is made -- and the rules' first states, newest first.  %rec-names
    ; holds the door that reads the names, fetched once a make.
    (%rec-on (pair #f ()))
    (%rec-states (pair () ()))
    (%rec-entries (pair () ()))
    (%rec-names (pair () ()))
    ; The plans read so far, as (text . plan), newest first.  A group this heap
    ; already holds hands back the same text each time it is opened -- a remake,
    ; or a make in a process booted from an image the group was made in -- and
    ; its plan is not read again.
    (%plans (pair () ()))
    ; Each plan's states' held entries, in its states' order, as
    ; ((PLAN . ENTRIES) ...): found by text once in a heap, which an image
    ; carries, and poured with no text matched by every replay after.
    (%entries (pair () ()))

    (method make (self (param rules LIST "Rules in priority order, each from run, skip, table, quoted, until, number, nested, word, escape, pattern, any or record")
                       . (param more ANY "Nothing: an end text is refused"))
      (doc "A lexer over rules: a tokenizer base with one type a rule, its states compiled where the lane allows."
        (returns Lexer "The lexer")
        (note "No text is appended to a read, so no rule depends on a byte after the last token: the end of the text ends a token wherever its rule would end it before any byte. A line comment that may end the text says so with until's flag to-end. An end text, which earlier makes took, is refused.")
        (sample "(Lexer make (list (Lexer skip \" \\n\") (Lexer number 'num ()) (Lexer run 'id \"abc\" \"abc\")))" "a lexer of numbers and words"))
      (if (null? more) ()
        (Err raise (lit lexer) "Lexer make: no end text is appended to a read; the end of the text ends the last token (a line comment at the end wants until's to-end)" (first more)))
      (let ((raw ()) (states ()) (compiled 0) (replayed #f) (reader ()) (resets ())
            (fence ()) (marks ()) (hit ()) (pull ()) (stop ()))
        (def l (new Lexer rules rules raw raw states states compiled compiled replayed replayed reader reader resets resets
                          fence fence marks marks hit hit pull pull stop stop))
        (l remake!)
        ; Everything that holds a compiled state is dropped before an image is
        ; written -- native code cannot be written into one -- and remake!
        ; makes it again after the load.
        (image-transient! (fn (_) (l raw ()) (l states ()) (l reader ()) (l resets ())
                                  (l fence ()) (l marks ()) (l hit ()) (l pull ()) (l stop ())))
        (image-recache-hook! (fn (_) (Lexer %jit-probe!) (l remake!)))
        l))

    ; The assembler lane's door is the byte cache (x/tool/asm-cache), which
    ; registers itself in the catalogue as (compile asm-cached) and loads the
    ; compiler only on a miss.  compile.x's compile-asm is a stub over the same
    ; door, but importing compile.x also loads the C lane -- posix, proc, file,
    ; the emitter and the pipeline -- which a lexer never uses: 490 ms against
    ; 290 ms for the cache door alone.  Imported on first use, so a module that
    ; imports the Lexer and never makes one pays neither.
    (method %compile (self form fvars)
      (import x/tool/asm-cache)
      ((prim-ref (lit compile) (lit asm-cached)) form fvars #t))

    ; The read for lexer L, made when its base is: the tokenizing door and the
    ; raw base bound here rather than fetched per read.  Fetching them per
    ; read was nine tenths of a short read -- 1,049 us for ten bytes, the
    ; engine's own share 61 us.  A dropped span's
    ; handler answers the dropped marker, so only a rule list with one filters,
    ; and with a local loop: List's reverse is a class call per read.
    (method %reader-for (self l)
      (def drops?
        ((fn (self rs)
           (if (null? rs) #f
             (if (if (eq? (first (first rs)) (lit until)) (null? (first (rest (rest (first rs))))) #f)
               #t (self (rest rs)))))
         (l rules)))
      ; A nested or word rule's reset puts its return stack at depth 0 before
      ; each read, since a read that ended inside an open span leaves the depth
      ; where it stopped; a rule list with none has nothing to run.
      ((fn (_ read base dropped resets)
         (def tokens
           (if (null? resets)
             (fn (_ s) (read base s))
             (fn (_ s)
               ((fn (self rs) (if (null? rs) () (do ((first rs) () () () 0) (self (rest rs)))))
                resets)
               (read base s))))
         (if drops?
           (fn (_ s)
             ((fn (self ts acc)
                (if (null? ts)
                  ((fn (self xs out) (if (null? xs) out (self (rest xs) (pair (first xs) out)))) acc ())
                  (self (rest ts) (if (eq? (first ts) dropped) acc (pair (first ts) acc)))))
              (tokens s) ()))
           tokens))
       tok-read-str (l raw) (Lexer %dropped)
       (l resets)))

    ; --- the reader's closing fence -------------------------------------------
    ; A block of a larger source ends at a mark, and the session's reader is
    ; told so by a token handler (Reader with-fence).  A lexer's base never
    ; meets that handler, so it carries a type of its own for the mark the
    ; reader publishes (Reader fence).  The type is made with the base and has
    ; no analyser until read-input gives it one for a read under a fence, so a
    ; read with no fence pays nothing for it.  Its read handler answers the end
    ; marker and latches the base's input as the engine does at a descriptor's
    ; end, in the base that made the lexer: an object made in the child would
    ; register its built-in type there (%reader).
    (method %fence-type! (self l)
      (let ((ev (Lexer %base-eval)) (parent (%base)) (raw (l raw)) (hit (pair #f ())))
        (def latch
          (fn (_)
            (let ((cell (first (Base cell raw (lit filein)))))
              (%set-cell-int! cell (- (- 0 (%cell-int cell)) 1))
              (%set-first! hit #t))))
        (l hit hit)
        (Base make-type raw "lexer-fence"
          (list (pair (lit analyse) (fn (_ buffer score chr) ()))
                (pair (lit read)
                  (fn (_ . args) (%seq (ev parent (list (list (lit lit) latch))) %token-eof)))))
        ; the newest type heads the base's list; the cell holds a stack whose
        ; top the engine reads, and an empty top is a type it passes over
        (let ((cell ((prim-ref (lit type) (lit analyse-cell))
                      (rest (first (first (Base cell raw (lit type-alist))))))))
          (%set-first! cell (pair () (rest (first cell))))
          cell)))

    ; --- one token of a text ---------------------------------------------------
    ; The engine reads every token of a text in one call.  With-input reads
    ; what is left past a descriptor's end as a text, a token a read, so the
    ; base carries a type that ends such a read after its first token.  Like
    ; the fence it is made ahead of the rules and has no analyser but for
    ; such a read.  Its analyser is called where each token would begin: at
    ; the first it notes the place and declines; at the second it notes how
    ; far that is from the first and takes all that is left, which no rule
    ; outbids, and its read handler answers the end marker.  The noting is
    ; done in the base that made the lexer, as a token's construction is
    ; (%reader).  The answer is (CELL ANALYSER . SEEN), SEEN a two-cell list
    ; of the first place and the distance.
    (method %stop-type! (self l)
      (let ((ev (Lexer %base-eval)) (parent (%base)) (raw (l raw)) (seen (list () ())))
        (def note
          (fn (_ buffer score)
            (let ((at (%cell-int buffer)))
              (if (null? (first seen))
                (do (%set-first! seen at) #f)
                (do (%set-first! (rest seen) (int- at (first seen)))
                    (%set-cell-int! score (int- (ptr->int (obj->ptr (obj-ref (rest buffer) 1))) at))
                    #t)))))
        (Base make-type raw "lexer-stop"
          (list (pair (lit analyse)
                  (fn (_ buffer score chr)
                    (if (ev parent (list (list (lit lit) note) (list (lit lit) buffer) (list (lit lit) score)))
                      score ())))
                (pair (lit read) (fn (_ . args) %token-eof))))
        (let ((cell ((prim-ref (lit type) (lit analyse-cell))
                      (rest (first (first (Base cell raw (lit type-alist))))))))
          (let ((top (first (first cell))))
            (%set-first! cell (pair () (rest (first cell))))
            (pair cell (pair top seen))))))

    ; Whether a skip rule of RULES reads byte B first.
    (method %skips? (self rules b)
      (def code (fn (_ c) (let ((n (Lexer %code c))) (if (< n 0) (+ n 256) n))))
      (def byte (code b))
      (def in-str?
        (fn (self s i) (if (< i 0) #f (if (= (code (str-byte-ref s i)) byte) #t (self s (- i 1))))))
      (def in?
        (fn (self l)
          (if (null? l) #f
            (let ((x (first l)))
              (if (match
                    ((str? x) (in-str? x (- (str-byte-len x) 1)))
                    ((pair? x) (if (>= byte (code (first x))) (<= byte (code (rest x))) #f))
                    (#t (= byte (code x))))
                #t (self (rest l)))))))
      ((fn (self rs)
         (if (null? rs) #f
           (if (if (eq? (first (first rs)) (lit skip))
                 (let ((class (first (rest (rest (rest (first rs)))))))
                   (if (eq? class #t) #t (in? (if (str? class) (list class) class))))
                 #f)
             #t (self (rest rs)))))
       rules))

    ; The first state of MARK's analyser on lexer L, made once a mark: a state
    ; a byte, each handing to the next, the last taking its byte as the
    ; token's end.  Realized as every state is, and held on the lexer's list.
    (method %fence-state (self l mark)
      (def held
        ((fn (self al)
           (if (null? al) ()
             (if (str=? (first (first al)) mark) (rest (first al)) (self (rest al)))))
         (l marks)))
      (if (null? held)
        (let ((entry
                ((fn (self i next)
                   (if (< i 0) next
                     (let ((r (Lexer %realize
                                (Lexer %state-form
                                  (list (lit if) (list (lit =) (lit chr) (str-byte-ref mark i))
                                    (if (null? next) (Lexer %take) (lit next))
                                    ()))
                                (if (null? next) () (list (pair (lit next) next)))
                                (if (null? next) () (list (pair (lit next) next))))))
                       (l states (pair (first r) (l states)))
                       (self (- i 1) (first r)))))
                 (- (str-byte-len mark) 1) ())))
          (l marks (pair (pair mark entry) (l marks)))
          entry)
        held))

    (method %jit-probe! (self)
      (%set-first! (Lexer %jit-cell)
        (guard (_ #f)
          (do (Lexer %compile (lit (fn (me buffer score chr) (if (= chr 32) me k)))
                              (list (pair (lit k) 1)))
              #t))))

    ; Does the engine read a span?  One that does not ignores read-str's
    ; start and length and reads the whole string, which would hand a caller
    ; the wrong tokens without a word; so the first read-span asks: from
    ; "ab", the one byte at 1 is one token, the whole string two.
    (%span-cell (pair () ()))
    (method %span-check (self)
      (if (null? (first (Lexer %span-cell)))
        (let ((probe (Lexer make (list (Lexer any (lit b))))))
          (%set-first! (Lexer %span-cell)
            (if (= (List length (tok-read-str (probe raw) "ab" 1 1)) 1) (lit yes) (lit no))))
        ())
      (if (eq? (first (Lexer %span-cell)) (lit yes)) ()
        (Err raise (lit lexer) "Lexer read-span: this engine's tok read-str does not take a span" ())))

    (method %jit? (self)
      (if (null? (first (Lexer %jit-cell)))
        (do (Lexer %jit-probe!) (first (Lexer %jit-cell)))
        (first (Lexer %jit-cell))))

    ; --- rules --------------------------------------------------------------
    ; A rule is (kind name tag . args); %install! builds each one's states.

    (method run (self (param tag SYMBOL "The token's tag")
                      (param first LIST|STRING "Class of the first character")
                      (param rest LIST|STRING "Class of every following character")
                      . (param follow LIST|STRING "Optionally the class of the byte that must come next"))
      (doc "A rule for a run of characters: one of first, then any number of rest. Identifiers, words. Given follow, the run is a token only when the byte after it is in follow; that byte is left for the next token, and a run at the end of the text, which no byte follows, is no token."
        (returns LIST "The rule")
        (sample "(Lexer run 'id (list (pair 97 122) 95) (list (pair 97 122) (pair 48 57) 95))" "C-style identifiers")
        (sample "(Lexer run 'io (list (pair 48 57)) (list (pair 48 57)) \"<>\")" "a shell descriptor: the digits of 2>, not of 2 alone"))
      (list (lit run) (Str8 str tag) tag first rest follow))

    (method skip (self (param class LIST|STRING "Class of the characters to drop"))
      (doc "A rule that drops a run of characters: whitespace."
        (returns LIST "The rule")
        (sample "(Lexer skip \" \\t\\n\")" "drop blanks and newlines"))
      (list (lit skip) "SKIP" () class))

    (method table (self (param tag SYMBOL "The token's tag")
                        (param strings LIST "The literal strings to match"))
      (doc "A rule for a table of literals, longest match: operators, keywords."
        (returns LIST "The rule")
        (sample "(Lexer table 'op (list \"<\" \"<<\" \"<<=\"))" "three operators, the longest present wins"))
      (list (lit table) (Str8 str tag) tag strings))

    (method quoted (self (param tag SYMBOL "The token's tag")
                         (param open INTEGER "The opening byte")
                         (param close INTEGER "The closing byte")
                         (param esc ANY "The escape byte, the close byte for a doubled close, or nil for none"))
      (doc "A rule for a quoted literal: open, a body in which esc takes the next byte literally, close. When esc is the close byte, a close written twice is one byte of the body, as SQL and CSV write a quote inside a quoted literal. The token's text is the raw literal with its quotes; decoding escapes is the reader's work, done once per token rather than per character."
        (returns LIST "The rule")
        (sample "(Lexer quoted 'str 34 34 92)" "a C string literal")
        (sample "(Lexer quoted 'str 39 39 39)" "an SQL string literal, 'it''s' one token"))
      (list (lit quoted) (Str8 str tag) tag open close esc))

    (method until (self (param tag ANY "The token's tag, or nil to drop the token")
                        (param open STRING "The opening literal")
                        (param close STRING "The closing literal")
                        . (param flags SYMBOL "Optionally take, to-end, or both"))
      (doc "A rule for a span from open to close: comments, delimited patterns. A one-byte close is left for the next token (a newline ends a line comment and is then read on its own) unless the flag take is given, which makes it part of the token; a longer close is always taken, and ends the span at its first whole occurrence, so a `\"\"\"` span holds `\"\"` followed by another byte. With the flag to-end a span that meets no close runs to the end of the text and is a token all the same; without it, such a span is not a token."
        (returns LIST "The rule")
        (sample "(Lexer until () \"/*\" \"*/\")" "drop block comments")
        (sample "(Lexer until 'str \"\\\"\\\"\\\"\" \"\\\"\\\"\\\"\" 'to-end)" "a Python triple-quoted string, open to the end of the text while unclosed")
        (sample "(Lexer until 'pat \"/\" \"/\" 'take 'to-end)" "an ex-style /pattern/, whose closing / may be missing"))
      ((fn (self fs)
         (unless (null? fs)
           (do (unless (if (eq? (first fs) (lit take)) #t (eq? (first fs) (lit to-end)))
                 (Err raise (lit lexer) "Lexer until: a flag is take or to-end" (first fs)))
               (self (rest fs)))))
       flags)
      (list (lit until) (if (null? tag) "UNTIL" (Str8 str tag)) tag open close flags))

    (method number (self (param tag SYMBOL "The token's tag")
                         (param suffix LIST|STRING "Class of suffix bytes taken after the digits, or nil"))
      (doc "A rule for a number: decimal digits, an optional fraction and exponent, or 0x and hex digits, with an optional hex fraction and p exponent (0x1.8p3); then any bytes of suffix. The token carries a label: 1 integer, 2 fraction or exponent (hex ones too), 3 hex integer."
        (returns LIST "The rule")
        (sample "(Lexer number 'num \"uUlL\")" "C integer and floating literals"))
      (list (lit number) (Str8 str tag) tag suffix))

    (method any (self (param tag SYMBOL "The token's tag"))
      (doc "A rule for one byte that no other rule reads. The engine stops a read at the first byte no type claims, silently; listed last, this rule claims that byte as a one-byte token, so a reader can refuse it by name. It loses every tie, so it never takes a byte another rule reads."
        (returns LIST "The rule")
        (sample "(Lexer any 'bad)" "every stray byte becomes (bad \"@\")"))
      (list (lit any) (Str8 str tag) tag))

    (method nested (self (param tag SYMBOL "The token's tag")
                         (param open STRING "The opening literal")
                         (param start SYMBOL "The context the body after open is read in")
                         (param contexts LIST "Each (NAME CLOSE ESC OPENS): see the doc")
                         . (param flags SYMBOL "Optionally to-end"))
      (doc "A rule for a span whose body holds spans of its own: open, then a body read in the context start, to the byte that closes start. A context is (NAME CLOSE ESC OPENS): CLOSE the byte that ends it, ESC the byte that takes the next byte literally (nil for none), OPENS a list of (LITERAL . CONTEXT), each literal entering that context, whose close returns to the one it was entered from. The token's text is the whole span, raw; contexts nest up to 63 deep, and a deeper one ends the match there. With the flag to-end a span still open at the end of the text is a token all the same; without it, such a span is not a token."
        (returns LIST "The rule")
        (note "Within a context no opening literal may be a prefix of another, and none may start with the context's close or escape byte; make refuses such a rule.")
        (sample "(Lexer nested 'dq \"\\\"\" 'dq (list (list 'dq 34 92 (list (pair \"$(\" 'cmd))) (list 'cmd 41 92 (list (pair \"(\" 'cmd) (pair \"\\\"\" 'dq) (pair \"'\" 'sq))) (list 'sq 39 () ())))" "a shell double-quoted string, $(...) inside it read whole, quotes in that included"))
      (Lexer %to-end-only "Lexer nested: a flag is to-end" flags)
      (list (lit nested) (Str8 str tag) tag open start contexts flags))

    (method word (self (param tag SYMBOL "The token's tag")
                       (param start SYMBOL "The context the word is read in")
                       (param contexts LIST "Each (NAME CLOSE ESC OPENS), as nested takes them; start's CLOSE may be nil")
                       (param stop LIST|STRING "Class of the bytes that end the word, at depth 0")
                       . (param flags SYMBOL "Optionally to-end"))
      (doc "A rule for a word whose bytes may hold spans: a nested span with no opening literal, read in the context start from its first byte, and ending before a byte of stop met at depth 0 -- that byte is left for the next token. A first byte in stop is no word. Spans opened inside it read as nested reads them, a stop byte inside one being an ordinary byte. The end of the text ends a word at depth 0 as a stop byte would. With the flag to-end a word whose span is still open at the end of the text is a token all the same; without it, such a word is not a token."
        (returns LIST "The rule")
        (sample "(Lexer word 'word 'w (list (list 'w () 92 (list (pair \"\\\"\" 'dq) (pair \"$(\" 'cmd))) (list 'dq 34 92 (list (pair \"$(\" 'cmd))) (list 'cmd 41 92 (list (pair \"(\" 'cmd) (pair \"\\\"\" 'dq)))) \" \\t\\n;&|<>()\")" "a shell word: a\\ b\"c d\"$(e f) is one token")
        (sample "(Lexer word 'word 'w contexts \" \\t\\n\" 'to-end)" "an unclosed ${x at the end is the word ${x"))
      (Lexer %to-end-only "Lexer word: a flag is to-end" flags)
      (list (lit word) (Str8 str tag) tag start contexts stop flags))

    ; Refuse a flag other than to-end, naming the rule in WHY.
    (method %to-end-only (self why flags)
      (unless (null? flags)
        (do (unless (eq? (first flags) (lit to-end)) (Err raise (lit lexer) why (first flags)))
            (Lexer %to-end-only why (rest flags)))))

    (method escape (self (param tag SYMBOL "The token's tag")
                         (param byte ANY "The escaping byte, a code or a character"))
      (doc "A rule for an escape: byte, then whichever byte follows it, as one two-byte token."
        (returns LIST "The rule")
        (sample "(Lexer escape 'esc 92)" "a backslash and the byte it escapes"))
      (list (lit escape) (Str8 str tag) tag byte))

    (method record (self (param tag SYMBOL "The token's tag")
                         (param shapes LIST "Each (CLASS . STEPS): a first byte in CLASS starts a record whose following bytes STEPS count"))
      (doc "A rule for a binary record whose length is read from its own bytes: a machine instruction, a tagged field. Its first byte picks the first shape whose CLASS holds it, and that shape's steps count the bytes after it, in order: (bytes N), N more; (fields K SIZES), K bytes each read as four 2-bit fields from the high end, a field of value i adding (SIZES i) bytes and a field whose size is stop ending the fields (the K bytes are read all the same); (flag MASK N), one byte, then N more when it has no bit of MASK set; (units W BIT), W-byte units until one whose first byte has a bit of BIT set, that unit included. The record ends on its own last byte, so it needs nothing after it -- read-span reads a run of them -- and a first byte in no CLASS is no record. Its token is (tag bytes length): the bytes may hold a NUL, where a string's own length stops."
        (returns LIST "The rule")
        (note "A step is a plain list, as (lit (bytes 2)) or (list (lit fields) 1 (lit (2 1 1 stop)))) spells it.")
        (sample "(Lexer record 'insn (list (pair (list (pair 0 127)) (lit ((bytes 2)))) (pair (list (pair 192 255)) (lit ((fields 1 (2 1 1 stop)))))))" "a long-form instruction is two operand bytes; a variable-form one's operand-type byte says how many")
        (example "(let ((l (Lexer make (list (Lexer record 'rec (list (pair \"ab\" (lit ((bytes 1)))) (pair \"z\" (lit ((units 1 32)))))))))) (l read-str \"a1b2zDq\"))" "(('rec \"a1\" 2) ('rec \"b2\" 2) ('rec \"zDq\" 3))"))
      (Lexer %record-check shapes)
      (list (lit record) (Str8 str tag) tag shapes))

    ; Refuse a record rule whose steps its states could not count.
    (method %record-check (self shapes)
      (def bad (fn (_ why what) (Err raise (lit lexer) (Str8 append "Lexer record: " why) what)))
      (def n? (fn (_ x lo) (if (number? x) (>= x lo) #f)))
      (def mask? (fn (_ x) (if (number? x) (if (>= x 1) (<= x 255) #f) #f)))
      (def size? (fn (_ x) (if (eq? x (lit stop)) #t (n? x 0))))
      (def step
        (fn (_ s)
          (def kind (if (pair? s) (first s) ()))
          (def a (if (pair? s) (rest s) ()))
          (match
            ((eq? kind (lit bytes))
              (if (n? (first a) 0) () (bad "(bytes N) wants a count" s)))
            ((eq? kind (lit fields))
              (if (if (n? (first a) 1) (if (= (List length (first (rest a))) 4)
                    (List all? size? (first (rest a))) #f) #f)
                () (bad "(fields K SIZES) wants a count and four sizes" s)))
            ((eq? kind (lit flag))
              (if (if (mask? (first a)) (n? (first (rest a)) 0) #f) () (bad "(flag MASK N) wants a byte mask and a count" s)))
            ((eq? kind (lit units))
              (if (if (n? (first a) 1) (mask? (first (rest a))) #f) () (bad "(units W BIT) wants a width and a byte mask" s)))
            (#t (bad "a step is bytes, fields, flag or units" s)))))
      (List map
        (fn (_ shape)
          (if (pair? shape) () (bad "a shape is (CLASS . STEPS)" shape))
          (List map step (rest shape)))
        shapes)
      ())

    (method pattern (self (param tag SYMBOL "The token's tag")
                          (param steps LIST "Each (CLASS FEWEST MOST): a class, the fewest bytes of it, and the most, or nil for no bound; #t as a class is every byte"))
      (doc "A rule for a pattern: the steps in order, each a class and how many bytes of it, as many as there are. A step whose fewest is 0 may be absent. The token ends after the last step, the byte that completes a bounded last step taken: printf directives, numeric escapes."
        (returns LIST "The rule")
        (note "A step reads as many bytes of its class as there are and never gives one back, so a step's class should not run into the next step's; a pattern whose every step may be absent is refused, since it would read an empty token.")
        (sample "(Lexer pattern 'dir (list (list \"%\" 1 1) (list \"-+ #0123456789.\" 0 ()) (list #t 1 1)))" "a printf directive: %, flags, width and precision, the conversion byte")
        (sample "(Lexer pattern 'esc (list (list \"\\\\\" 1 1) (list \"01234567\" 1 3)))" "an octal escape, three digits at most"))
      (def step?
        (fn (_ s)
          (if (if (pair? s) (= (List length s) 3) #f)
            (let ((fewest (first (rest s))) (most (first (rest (rest s)))))
              (if (if (number? fewest) (>= fewest 0) #f)
                (if (null? most) #t
                  (if (number? most) (if (>= most 1) (>= most fewest) #f) #f))
                #f))
            #f)))
      ((fn (self ss)
         (unless (null? ss)
           (do (unless (step? (first ss))
                 (Err raise (lit lexer) "Lexer pattern: a step is (CLASS FEWEST MOST)" (first ss)))
               (self (rest ss)))))
       steps)
      (unless ((fn (self ss) (if (null? ss) #f (if (> (first (rest (first ss))) 0) #t (self (rest ss))))) steps)
        (Err raise (lit lexer) "Lexer pattern: a step must have a fewest of 1 or more" steps))
      (list (lit pattern) (Str8 str tag) tag steps))

    ; --- forms --------------------------------------------------------------
    ; The lane's dialect.  A class test is an or of ranges and codes; accept
    ; unreads the character that ended the token and scores; take keeps it.

    (method %code (self c)
      (if (char? c) (char->int c) c))

    (method %class-form (self class)
      (def one
        (fn (_ c)
          (if (pair? c)
            (list (lit and) (list (lit >=) (lit chr) (Lexer %code (first c)))
                            (list (lit <=) (lit chr) (Lexer %code (rest c))))
            (list (lit =) (lit chr) (Lexer %code c)))))
      (def bytes
        (fn (self s i acc)
          (if (< i 0) acc (self s (- i 1) (pair (one (str-byte-ref s i)) acc)))))
      (def tests
        (fn (self l acc)
          (if (null? l) acc
            (self (rest l)
              (if (str? (first l))
                (bytes (first l) (- (str-byte-len (first l)) 1) acc)
                (pair (one (first l)) acc))))))
      ; a bare string is the class of its bytes; #t is every byte, whichever
      ; way the engine hands a high one over
      (if (eq? class #t)
        (lit (and (>= chr -128) (<= chr 255)))
        (let ((ts (tests (if (str? class) (list class) class) ())))
          (if (null? ts) (lit (= chr -1))
            (if (null? (rest ts)) (first ts) (pair (lit or) ts))))))

    (%accept (lit (%seq (%buffer-unread buffer) (%score-set score 1 buffer))))
    (%take (lit (%score-set score 1 buffer)))
    (%drop (lit (%seq (%buffer-unread buffer) (%score-set score -1 buffer))))
    (method %accept-label (self k)
      (list (lit %seq) (lit (%buffer-unread buffer))
        (list (lit %seq) (list (lit %score-label!) (lit score) k) (lit (%score-set score 1 buffer)))))

    (method %state-form (self body)
      (list (lit fn) (lit (me buffer score chr)) body))

    ; --- the end of the text ------------------------------------------------
    ; Nothing is appended to a read.  At the end of the text the engine
    ; calls no state; it takes, with every byte read, a handler whose score
    ; is set, and drops one whose score is 0.  So a state's END MARK is what
    ; the token read so far is if the text ends there: #f none, #t a token,
    ; a number K a token with label K -- and a byte that moves the read from
    ; one mark to another sets the score to the new one on its way.  The
    ; engine clears the score for each handler, so an entry state's mark is
    ; #f.  The form going FROM a state marked FROM to TARGET marked TO:
    (method %mark-to (self from to target)
      (match
        ((if (number? from) (if (number? to) (= from to) #f) (eq? from to)) target)
        ((not to) (list (lit %seq) (lit (%score-set score 0 buffer)) target))
        ((eq? to #t) (list (lit %seq) (lit (%score-set score 1 buffer)) target))
        (#t (list (lit %seq) (list (lit %score-label!) (lit score) to)
              (list (lit %seq) (lit (%score-set score 1 buffer)) target)))))

    ; --- realizing a state --------------------------------------------------
    ; (Lexer %state l form fvars): the compiled state when the lane is open
    ; and the compile succeeds, the interpreted twin otherwise.  FVARS is an
    ; alist of (symbol . state); the twin binds each by substitution, so the
    ; form itself is what runs either way.  Every state goes on the lexer's
    ; list: a compiled state is not seen by the collector through the base.

    (method %state (self l form fvars . twin)
      ; TWIN, when given, binds names differently in the interpreted twin
      ; than FVARS does in the compiled form: the nested rule's stack is a
      ; scratch string there and a list of cells here.
      (def r (Lexer %realize form fvars (if (null? twin) fvars (List append (first twin) fvars))))
      (if (rest r) (l compiled (+ 1 (l compiled))) ())
      (l states (pair (first r) (l states)))
      (Lexer %rec-state! (first r)
        (if (rest r) ((prim-ref (lit compile) (lit asm-cache-last-text))) ())
        fvars)
      ; A compile the byte cache cannot answer leaves about 0.6M objects of
      ; garbage, and a make is one form, so the loader's sweep at the end of
      ; the file comes after all of them.  In an image writer's child the
      ; make sweeps after each such compile instead, once the state is on
      ; the lexer's list; elsewhere it never collects.
      (if (rest r)
        (if (guard (_ #f) (eval (lit %image-writing))) (heap-collect) ())
        ())
      (first r))

    ; FORM realized: (STATE . COMPILED?), the compiled state when the lane
    ; is open and the compile succeeds, the interpreted twin bound by
    ; TWIN-FVARS otherwise.
    (method %realize (self form fvars twin-fvars)
      (def made
        (if (Lexer %jit?)
          (guard (_ ())
            (Lexer %compile form fvars))
          ()))
      (if (null? made)
        (pair (eval (Lexer %subst form twin-fvars) (Lexer %env)) #f)
        (pair made #t)))

    (method state (self (param form LIST "A state, as a (fn (me buffer score chr) ...) form in the assembler lane's dialect")
                        (param fvars LIST "Alist of (SYMBOL . STATE): the states the form's free variables name"))
      (doc "An analyser state for a type built by hand on a tokenizer base -- one the rules cannot express: typed instances, a live stream, a read that recurses. The form is compiled to native code when the assembler lane is open and the compile succeeds, and is its own interpreted twin otherwise, the free variables substituted, so one form serves either way. Answers (STATE . COMPILED?)."
        (returns PAIR "The state and whether it was compiled")
        (note "The caller holds every state it makes: a compiled state is not seen by the collector through the base, and a collect frees it under the type. A state is process state, like a base: make it again after an image load.")
        (note "Only the lane's dialect: nested if, and, or, =, <, <=, >, >=, %seq, me for the self loop, the %buffer-* and %score-* doors, a free variable for another state; never match, a literal #f, or a call into x.")
        (sample "(Lexer state '(fn (me buffer score chr) (if (= chr 97) me (%seq (%buffer-unread buffer) (%score-set score 1 buffer)))) ())" "a run of a, accepted before the byte that ends it")
        (sample "(Lexer state '(fn (me buffer score chr) (if (= chr 34) body ())) (list (pair 'body (first string-body))))" "an opening quote handing to the body state made before it"))
      (Lexer %realize form fvars fvars))

    (%env ((op () e e)))

    (method %subst (self form fvars)
      (if (pair? form)
        (pair (Lexer %subst (first form) fvars) (Lexer %subst (rest form) fvars))
        (if (symbol? form)
          (let ((hit (Lexer %assoc form fvars)))
            (if (null? hit) form (list (lit lit) (rest hit))))
          form)))

    (method %assoc (self k al)
      (if (null? al) ()
        (if (eq? (first (first al)) k) (first al) (Lexer %assoc k (rest al)))))

    ; --- a rule's states ----------------------------------------------------
    ; Each builder answers the entry state; the entry runs at every token
    ; start and hands the body back for the rest.

    ; With a follow class the body refuses a byte in neither class, so the run
    ; is no token there, nor at the end of the text, where no byte follows.
    ; FOLLOW is the rule's optional tail, a one-member class list when given
    ; -- a class already.
    (method %run-states (self l first rest follow)
      (let ((body (Lexer %state l
                    (Lexer %state-form
                      (list (lit if) (Lexer %class-form rest) (lit me)
                        (if (null? follow) (Lexer %accept)
                          (list (lit if) (Lexer %class-form follow) (Lexer %accept) ()))))
                    ())))
        (Lexer %state l
          (Lexer %state-form
            (list (lit if) (Lexer %class-form first) (Lexer %mark-to #f (null? follow) (lit body)) ()))
          (list (pair (lit body) body)))))

    (method %skip-states (self l class)
      (let ((body (Lexer %state l
                    (Lexer %state-form
                      (list (lit if) (Lexer %class-form class) (lit me) (Lexer %drop)))
                    ())))
        ; a dropped token scores at entry as well, as x-python's blanks do
        (Lexer %state l
          (Lexer %state-form
            (list (lit if) (Lexer %class-form class)
              (lit (%seq (%score-set score -1 buffer) body)) ()))
          (list (pair (lit body) body)))))

    ; One byte, whatever it is, taken -- except a byte a skip rule drops: the
    ; engine lets a positive score beat a negative one whatever the order, so
    ; the skip classes are refused here rather than contested.
    (method %any-states (self l)
      (def refused
        ((fn (self rs acc)
           (if (null? rs) acc
             (self (rest rs)
               (if (eq? (first (first rs)) (lit skip))
                 (pair (Lexer %class-form (first (rest (rest (rest (first rs)))))) acc)
                 acc))))
         (l rules) ()))
      (Lexer %state l
        (Lexer %state-form
          (if (null? refused) (Lexer %take)
            (list (lit if) (pair (lit or) refused) () (Lexer %take))))
        ()))

    ; A trie node is (terminal? . kids), kids an alist of (code . node); a
    ; node's state dispatches on the next byte to a child's, and a terminal
    ; with no child for the byte accepts.  Children are the state's free
    ; variables, named a, b, c, ... in order.
    (method %trie-add (self node s i)
      (if (>= i (str-byte-len s))
        (pair #t (rest node))
        (let ((c (char->int (str-byte-ref s i))))
          (def kid (Lexer %assoc c (rest node)))
          (def sub (Lexer %trie-add (if (null? kid) (pair () ()) (rest kid)) s (+ i 1)))
          (def without
            ((fn (self ks acc)
               (if (null? ks) acc
                 (self (rest ks) (if (= (first (first ks)) c) acc (pair (first ks) acc)))))
             (rest node) ()))
          (pair (first node) (pair (pair c sub) without)))))

    ; A node's children are its state's free variables, one name each: k0,
    ; k1, ... as many as the node has (a C operator table's root has more
    ; than an alphabet's worth).
    (method %fvar-names (self n)
      ((fn (self i acc)
         (if (< i 0) acc
           (self (- i 1) (pair (Str8 ->sym (Str8 append "k" (%number->str i))) acc))))
       (- n 1) ()))

    ; HERE is the node's end mark: whether it is terminal, #f for the root,
    ; which is the entry.
    (method %trie-state (self l node here)
      (def kids
        ((fn (self ks acc)
           (if (null? ks) acc
             (self (rest ks)
               (let ((mark (if (first (rest (first ks))) #t #f)))
                 (pair (list (first (first ks)) (Lexer %trie-state l (rest (first ks)) mark) mark) acc)))))
         (rest node) ()))
      (def names (Lexer %fvar-names (List length kids)))
      (def dispatch
        (fn (self ks names tail)
          (if (null? ks) tail
            (list (lit if) (list (lit =) (lit chr) (first (first ks)))
              (Lexer %mark-to here (first (rest (rest (first ks)))) (first names))
              (self (rest ks) (rest names) tail)))))
      (def fvars
        (fn (self ks names acc)
          (if (null? ks) acc
            (self (rest ks) (rest names) (pair (pair (first names) (first (rest (first ks)))) acc)))))
      (Lexer %state l
        (Lexer %state-form
          (dispatch kids names (if (first node) (Lexer %accept) ())))
        (fvars kids names ())))

    (method %table-states (self l strings)
      (def root
        ((fn (self ss node)
           (if (null? ss) node (self (rest ss) (Lexer %trie-add node (first ss) 0))))
         strings (pair () ())))
      (Lexer %trie-state l root #f))

    ; A quoted body loops until close; esc hands the next byte, whatever it
    ; is, back to the body.  The closing byte is taken into the token.  When
    ; esc is the close itself, a close followed by another is one byte of the
    ; body: the state after a close goes back to the body on a second one,
    ; and otherwise ends the token before the byte it reads -- or at the end
    ; of the text, its end mark.
    (method %quoted-states (self l open close esc)
      (def body-cell (pair () ()))
      (def doubled? (if (null? esc) #f (= (Lexer %code esc) (Lexer %code close))))
      (def body
        (if doubled?
          (let ((closed (Lexer %state l
                          (Lexer %state-form
                            (list (lit if) (list (lit =) (lit chr) (Lexer %code close))
                              (Lexer %mark-to #t #f (lit (first cell))) (Lexer %accept)))
                          (list (pair (lit cell) body-cell)))))
            (Lexer %state l
              (Lexer %state-form
                (list (lit if) (list (lit =) (lit chr) (Lexer %code close)) (Lexer %mark-to #f #t (lit closed)) (lit me)))
              (list (pair (lit closed) closed))))
        (if (null? esc)
          (Lexer %state l
            (Lexer %state-form
              (list (lit if) (list (lit =) (lit chr) (Lexer %code close)) (Lexer %take) (lit me)))
            ())
          ; The escape state needs the body and the body the escape state, so
          ; the escape reads the body out of a cell when it runs -- (first
          ; cell), the lane's door for states that hand to each other -- and
          ; the cell is filled below.  Compiled like every other state: an
          ; interpreted state's one comparison registers the engine's INTEGER
          ; type on the child, with its s-expression analyser.
          (let ((after (Lexer %state l
                         (Lexer %state-form (lit (first cell)))
                         (list (pair (lit cell) body-cell)))))
            (Lexer %state l
              (Lexer %state-form
                (list (lit if) (list (lit =) (lit chr) (Lexer %code close)) (Lexer %take)
                  (list (lit if) (list (lit =) (lit chr) (Lexer %code esc)) (lit esc) (lit me))))
              (list (pair (lit esc) after)))))))
      (%set-first! body-cell body)
      ; the cell is reached only through the compiled states' baked address, so
      ; the lexer holds it, or a collect frees it under them
      (l states (pair body-cell (l states)))
      (Lexer %state l
        (Lexer %state-form
          (list (lit if) (list (lit =) (lit chr) (Lexer %code open)) (lit body) ()))
        (list (pair (lit body) body))))

    ; A span from open to close.  Open is matched byte by byte through a
    ; chain of states, and so is close: the state after k bytes of it reads
    ; the next, and on any other byte goes to the state after the longest
    ; start of the close that ends the bytes read, so inside a `"""` span
    ; `""` then `a` is body and `""` then `"` is the close.  The body is
    ; the state after none of it.
    ; A dropped span scores POSITIVE all the same: the engine lets a
    ; negative score lose to any positive one, so a comment scored -1 would
    ; lose to the `/` operator that opens it.  Its read handler answers the
    ; dropped marker, which %handlers arranges for a rule with no tag.
    ;
    ; TAKE makes a one-byte close part of the token; a longer close always
    ; is.  TO-END scores the span once its opener has matched, so that the
    ; engine, which accepts at the end of the text whatever has a score,
    ; takes a span the close never ended.  Without it such a span is no token.
    (method %until-states (self l tag open close take? to-end?)
      (def n (str-byte-len close))
      (def at (fn (_ i) (char->int (str-byte-ref close i))))
      ; Whether the first j bytes of the close end k bytes of it followed by b.
      (def ends?
        (fn (_ j k b)
          (if (not (= (at (- j 1)) b)) #f
            ((fn (self i)
               (if (>= i (- j 1)) #t
                 (if (= (at i) (at (+ (- (+ k 1) j) i))) (self (+ i 1)) #f)))
             0))))
      ; How many bytes of the close are matched after k of them and then b.
      (def after
        (fn (self j k b) (if (= j 0) 0 (if (ends? j k b) j (self (- j 1) k b)))))
      ; The distinct bytes of the close.
      (def has? (fn (self b bs) (if (null? bs) #f (if (= b (first bs)) #t (self b (rest bs))))))
      (def bytes
        ((fn (self i acc)
           (if (< i 0) acc (self (- i 1) (if (has? (at i) acc) acc (pair (at i) acc)))))
         (- n 1) ()))
      ; A cell a state, the states handing to each other through (first
      ; cell), as the escape state above does, whichever is made first.
      (def cells
        ((fn (self k acc) (if (< k 0) acc (self (- k 1) (pair (pair () ()) acc)))) (- n 1) ()))
      (def cell-of (fn (self k cs) (if (= k 0) (first cs) (self (- k 1) (rest cs)))))
      (def name-of (fn (_ k) (Str8 ->sym (Str8 append "s" (%number->str k)))))
      (def fvars
        ((fn (self k acc) (if (< k 0) acc (self (- k 1) (pair (pair (name-of k) (cell-of k cells)) acc))))
         (- n 1) ()))
      (def ref (fn (_ k) (list (lit first) (name-of k))))
      ; The state after k bytes of the close: a test for each byte of the
      ; close that keeps some of it matched, else back to the body; the body
      ; itself loops.
      (def form-of
        (fn (_ k)
          (Lexer %state-form
            ((fn (self bs)
               (if (null? bs) (if (= k 0) (lit me) (ref 0))
                 (let ((j (after (+ k 1) k (first bs))))
                   (if (= j 0) (self (rest bs))
                     (list (lit if) (list (lit =) (lit chr) (first bs))
                       (match
                         ((= j n) (if (if (= n 1) (not take?) #f) (Lexer %accept) (Lexer %take)))
                         ((= j k) (lit me))
                         (#t (ref j)))
                       (self (rest bs)))))))
             bytes))))
      ((fn (self k)
         (if (< k 0) ()
           (do (%set-first! (cell-of k cells) (Lexer %state l (form-of k) fvars))
               (self (- k 1)))))
       (- n 1))
      (def body (first (cell-of 0 cells)))
      ; the cells are reached only through the compiled states' baked
      ; addresses, so the lexer holds them, or a collect frees them under
      ; the states
      (l states (pair cells (l states)))
      ; the open chain, last byte first; the last byte of the opener hands to
      ; the body, scoring the span first when it may run to the end
      (def last (- (str-byte-len open) 1))
      ((fn (self i next)
         (if (< i 0) next
           (self (- i 1)
             (Lexer %state l
               (Lexer %state-form
                 (list (lit if) (list (lit =) (lit chr) (char->int (str-byte-ref open i)))
                   (if (if to-end? (= i last) #f)
                     (lit (%seq (%score-set score 1 buffer) next))
                     (lit next))
                   ()))
               (list (pair (lit next) next))))))
       last body))

    ; Numbers: digits, then a fraction or an exponent, or 0x then hex digits;
    ; then any suffix bytes.  Each accepting state declares its label.
    (method %number-states (self l suffix)
      (def digit (lit (and (>= chr 48) (<= chr 57))))
      (def xdigit (lit (or (and (>= chr 48) (<= chr 57)) (and (>= chr 97) (<= chr 102)) (and (>= chr 65) (<= chr 70)))))
      (def suffix? (not (null? suffix)))
      (def suffix-form (if suffix? (Lexer %class-form suffix) ()))
      ; the end of a literal with label K: suffix bytes if any, then accept
      (def ender
        (fn (_ k)
          (if suffix?
            (let ((s (Lexer %state l
                       (Lexer %state-form
                         (list (lit if) suffix-form (lit me) (Lexer %accept-label k)))
                       ())))
              (pair (lit s) s))
            ())))
      (def end-form
        (fn (_ k e)
          (if (null? e) (Lexer %accept-label k)
            (list (lit if) suffix-form (lit s) (Lexer %accept-label k)))))
      (def e1 (ender 1))
      (def e2 (ender 2))
      (def e3 (ender 3))
      (def fv (fn (_ e more) (if (null? e) more (pair e more))))
      ; the form moving to the state TARGET names, from a state marked FROM to
      ; one marked TO: each state's end mark is its label, #f where the
      ; literal is not whole yet
      (def go (fn (_ from to target) (Lexer %mark-to from to target)))
      (def exp-digits
        (Lexer %state l
          (Lexer %state-form (list (lit if) digit (lit me) (end-form 2 e2)))
          (fv e2 ())))
      (def exp-first
        (Lexer %state l
          (Lexer %state-form (list (lit if) digit (go #f 2 (lit k)) ()))
          (list (pair (lit k) exp-digits))))
      (def exp-sign
        (Lexer %state l
          (Lexer %state-form
            (list (lit if) digit (go #f 2 (lit k))
              (list (lit if) (lit (or (= chr 43) (= chr 45))) (lit f) ())))
          (list (pair (lit k) exp-digits) (pair (lit f) exp-first))))
      ; 0x and hex digits, an integer; a hex fraction (0x1.8, 0x.8) or a p
      ; exponent of decimal digits (0x1p4) makes it a floating literal, C99's
      ; and Python's float.fromhex text, labelled as a fraction
      (def p? (lit (or (= chr 112) (= chr 80))))
      (def hex-frac-digits
        (Lexer %state l
          (Lexer %state-form
            (list (lit if) xdigit (lit me) (list (lit if) p? (go 2 #f (lit es)) (end-form 2 e2))))
          (fv e2 (list (pair (lit es) exp-sign)))))
      (def hex-frac-first
        (Lexer %state l
          (Lexer %state-form (list (lit if) xdigit (go #f 2 (lit k)) ()))
          (list (pair (lit k) hex-frac-digits))))
      (def hex-digits
        (Lexer %state l
          (Lexer %state-form
            (list (lit if) xdigit (lit me)
              (list (lit if) (lit (= chr 46)) (go 3 2 (lit frac))
                (list (lit if) p? (go 3 #f (lit es)) (end-form 3 e3)))))
          (fv e3 (list (pair (lit frac) hex-frac-digits) (pair (lit es) exp-sign)))))
      (def hex-first
        (Lexer %state l
          (Lexer %state-form
            (list (lit if) xdigit (go #f 3 (lit k)) (list (lit if) (lit (= chr 46)) (lit dot) ())))
          (list (pair (lit k) hex-digits) (pair (lit dot) hex-frac-first))))
      (def frac-digits
        (Lexer %state l
          (Lexer %state-form
            (list (lit if) digit (lit me)
              (list (lit if) (lit (or (= chr 101) (= chr 69))) (go 2 #f (lit es)) (end-form 2 e2))))
          (fv e2 (list (pair (lit es) exp-sign)))))
      ; after a leading dot a digit must follow; after digits and a dot the
      ; literal is already a fraction (1. is 1.0 in C and Python)
      (def frac-first
        (Lexer %state l
          (Lexer %state-form (list (lit if) digit (go #f 2 (lit k)) ()))
          (list (pair (lit k) frac-digits))))
      (def frac-after-int
        (Lexer %state l
          (Lexer %state-form (list (lit if) digit (lit k) (end-form 2 e2)))
          (fv e2 (list (pair (lit k) frac-digits)))))
      (def int-digits
        (Lexer %state l
          (Lexer %state-form
            (list (lit if) digit (lit me)
              (list (lit if) (lit (= chr 46)) (go 1 2 (lit frac))
                (list (lit if) (lit (or (= chr 101) (= chr 69))) (go 1 #f (lit es)) (end-form 1 e1)))))
          (fv e1 (list (pair (lit frac) frac-after-int) (pair (lit es) exp-sign)))))
      (def zero
        (Lexer %state l
          (Lexer %state-form
            (list (lit if) (lit (or (= chr 120) (= chr 88))) (go 1 #f (lit hex))
              (list (lit if) digit (lit me)
                (list (lit if) (lit (= chr 46)) (go 1 2 (lit frac))
                  (list (lit if) (lit (or (= chr 101) (= chr 69))) (go 1 #f (lit es)) (end-form 1 e1))))))
          (fv e1 (list (pair (lit hex) hex-first) (pair (lit frac) frac-after-int) (pair (lit es) exp-sign)))))
      (Lexer %state l
        (Lexer %state-form
          (list (lit if) (lit (= chr 48)) (go #f 1 (lit zero))
            (list (lit if) digit (go #f 1 (lit body))
              (list (lit if) (lit (= chr 46)) (lit dot) ()))))
        (list (pair (lit zero) zero) (pair (lit body) int-digits) (pair (lit dot) frac-first))))

    ; An escape: its byte, then any byte, taken.
    (method %escape-states (self l byte)
      (let ((after (Lexer %state l (Lexer %state-form (Lexer %take)) ())))
        (Lexer %state l
          (Lexer %state-form
            (list (lit if) (list (lit =) (lit chr) (Lexer %code byte)) (lit next) ()))
          (list (pair (lit next) after)))))

    ; A pattern: the steps in order, each a class with the fewest and the
    ; most bytes of it.  A state is a step and how many of its bytes are
    ; read: a byte of the class reads on, and another byte, once the step has
    ; its fewest, is decided for the next step there and then -- the next
    ; step's opening decision is written into the state -- so each byte costs
    ; one state.  The byte that completes the last step is taken; a byte no
    ; remaining step reads, when every one of them may be absent, ends the
    ; token before it.  A bounded step has a state a byte; an unbounded one
    ; has a state a byte up to its fewest, and the last loops.  The states
    ; are named pI-K and made from the last back, each referring to later
    ; ones by name, so the alist of those made is every state's free
    ; variables.
    (method %pattern-states (self l steps)
      (def n (List length steps))
      (def nth (fn (self l i) (if (= i 0) (first l) (self (rest l) (- i 1)))))
      (def class (fn (_ s) (first s)))
      (def fewest (fn (_ s) (first (rest s))))
      (def most (fn (_ s) (first (rest (rest s)))))
      (def name
        (fn (_ i k)
          (Str8 ->sym (Str8 append "p" (Str8 append (%number->str i) (Str8 append "-" (%number->str k)))))))
      (def made (pair () ()))
      ; Whether every step from J on may be absent.
      (def optional?
        (fn (self j) (if (= j n) #t (if (= (fewest (nth steps j)) 0) (self (+ j 1)) #f))))
      ; A state's end mark: the pattern is whole once its step has its fewest
      ; and every step after it may be absent.
      (def mark
        (fn (_ i k) (if (>= k (fewest (nth steps i))) (optional? (+ i 1)) #f)))
      ; what a byte of step I, read with K of it already read, leads to, from
      ; the state at I and K: another state is named, the score set to its
      ; end mark on the way
      (def to
        (fn (_ i k ti tk) (Lexer %mark-to (mark i k) (mark ti tk) (name ti tk))))
      (def target
        (fn (_ i k j)
          (def s (nth steps j))
          (def jk (if (= i j) k 0))
          (match
            ((null? (most s)) (if (< jk (fewest s)) (to i k j (+ jk 1)) (lit me)))
            ((< (+ jk 1) (most s)) (to i k j (+ jk 1)))
            ((= j (- n 1)) (Lexer %take))
            (#t (to i k (+ j 1) 0)))))
      ; the decision for step J on a byte no step before it read, in the state
      ; at I and K
      (def open
        (fn (self i k j)
          (if (= j n) (Lexer %accept)
            (let ((s (nth steps j)))
              (list (lit if) (Lexer %class-form (class s)) (target i k j)
                (if (= (fewest s) 0) (self i k (+ j 1)) ()))))))
      (def form
        (fn (_ i k)
          (def s (nth steps i))
          (Lexer %state-form
            (list (lit if) (Lexer %class-form (class s)) (target i k i)
              (if (>= k (fewest s)) (open i k (+ i 1)) ())))))
      (def make-step
        (fn (self i k)
          (unless (< k 0)
            (do (%set-first! made
                  (pair (pair (name i k) (Lexer %state l (form i k) (first made))) (first made)))
                (self i (- k 1))))))
      ((fn (self i)
         (unless (< i 0)
           (let ((s (nth steps i)))
             (do (make-step i (if (null? (most s)) (fewest s) (- (most s) 1)))
                 (self (- i 1))))))
       (- n 1))
      (rest (first (first made))))

    ; A nested span.  Every context has a body state, an escape state when it
    ; has an escape byte, and a state for each byte inside an opening literal
    ; longer than one byte.  The states reach one another through cells --
    ; (first SLOT), each slot an fvar holding a cell set once every state
    ; exists -- so contexts may enter one another in any order.
    ;
    ; The return stack is a scratch buffer of 64 words, through the lane's
    ; %mem-* forms: word 0 the depth, word D the body to go back to when the
    ; context entered at depth D closes.  Opening a literal pushes the body
    ; it was read in and goes to its context's body; a close pops, or at
    ; depth 0 takes the byte and ends the token.  The interpreted twin keeps
    ; the same stack in a list of cells, its %mem-* forms bound to closures.
    ; MORE is (STOP TO-END?): a word's stop class, and whether a span still
    ; open at the end of the text is a token.  TO-END scores the span once it
    ; is committed -- a word at its first byte, a nested span at its opener's
    ; last -- so that the engine, which accepts at the end of the text
    ; whatever has a score, takes one the close never ended.
    ;
    ; A word without TO-END is whole at the end of the text where a stop byte
    ; would have ended it: at depth 0, not inside an escape.  Its score goes
    ; with the depth, which only the stack knows: set at its first byte,
    ; cleared by an opener and an escape byte, and set again by a close or an
    ; escaped byte that leaves the depth at 0.
    (method %nested-states (self l open start contexts . more)
      (def stop (if (null? more) () (first more)))
      (def to-end? (if (null? more) #f (if (null? (rest more)) #f (first (rest more)))))
      (def tracked? (if (null? stop) #f (not to-end?)))
      (def scored (fn (_ form) (if (or to-end? tracked?) (list (lit %seq) (lit (%score-set score 1 buffer)) form) form)))
      (def cleared (fn (_ form) (if tracked? (list (lit %seq) (lit (%score-set score 0 buffer)) form) form)))
      (def by-depth
        (fn (_ form)
          (if tracked?
            (list (lit %seq)
              (lit (if (= (%mem-ref (first stk) 0) 0) (%score-set score 1 buffer) (%score-set score 0 buffer)))
              form)
            form)))
      (Lexer %nested-check open start contexts stop)
      (def slots (pair () ()))
      (def count (pair 0 ()))
      (def slot!
        (fn (_)
          (%set-first! count (+ 1 (first count)))
          (def name (Str8 ->sym (Str8 append "s" (%number->str (first count)))))
          (%set-first! slots (pair (pair name (pair () ())) (first slots)))
          name))
      (def forms (pair () ()))
      ; The cells, the forms still to compile and the stacks are held on the
      ; lexer from the start: the compiler collects as it goes, and what only
      ; this frame holds is freed under it (and every cell is reached by the
      ; finished states only through baked addresses).
      (l states (pair slots (pair forms (l states))))
      (def emit! (fn (_ slot body) (%set-first! forms (pair (pair slot (Lexer %state-form body)) (first forms)))))
      (def ref (fn (_ slot) (list (lit first) slot)))
      (def bodies (List map (fn (_ c) (pair (first c) (slot!))) contexts))
      (def body-of (fn (_ name) (rest (Lexer %assoc name bodies))))
      ; an opener past the stack's 63 refuses, and puts the depth back at 0
      ; for the token the read goes on to
      (def push-form
        (fn (_ from to)
          (list (lit if) (lit (>= (%mem-ref (first stk) 0) 63)) (lit (%seq (%mem-set! (first stk) 0 0) ()))
            (list (lit %seq) (lit (%mem-set! (first stk) 0 (+ (%mem-ref (first stk) 0) 1)))
              (list (lit %seq) (list (lit %mem-set-at!) (lit (first stk)) (lit (%mem-ref (first stk) 0)) (ref (body-of from)))
                (cleared (ref (body-of to))))))))
      (def close-form
        (list (lit if) (lit (= (%mem-ref (first stk) 0) 0)) (lit (%score-set score 1 buffer))
          (list (lit %seq) (lit (%mem-set! (first stk) 0 (- (%mem-ref (first stk) 0) 1)))
            (by-depth (lit (%mem-ref-at (first stk) (+ (%mem-ref (first stk) 0) 1)))))))
      ; OPENS grouped by their byte at I, in order: ((code . opens) ...)
      (def groups
        (fn (_ opens i)
          ((fn (self os acc)
             (if (null? os) (List reverse acc)
               (let ((c (char->int (str-byte-ref (first (first os)) i))))
                 (def hit (Lexer %assoc c acc))
                 (self (rest os)
                   (if (null? hit) (pair (pair c (list (first os))) acc)
                     (List map (fn (_ g) (if (eq? g hit) (pair c (List append (rest g) (list (first os)))) g)) acc))))))
           opens ())))
      ; the tests on chr for the groups of OPENS at byte I, OTHER when none
      ; matches: a literal ending at I pushes, a longer one goes to the state
      ; for its next byte, whose own miss reads chr as the context's body would
      (def dispatch ())
      ; a literal's next-byte state is made once, found again by its context,
      ; its byte and the literals it reads: the miss of every such state
      ; reads chr through the context's dispatch, which names the same states
      (def made (pair () ()))
      (def key
        (fn (_ name opens i)
          (Str8 append (Str8 str name) ":" (%number->str i) ":"
            ((fn (self os acc) (if (null? os) acc (self (rest os) (Str8 append acc " " (first (first os))))))
             opens ""))))
      (def next-state
        (fn (_ tests name opens i)
          (def k (key name opens i))
          (def hit ((fn (self ms) (if (null? ms) () (if (Str8 =? (first (first ms)) k) (first ms) (self (rest ms))))) (first made)))
          (if (null? hit)
            (let ((s (slot!)))
              (%set-first! made (pair (pair k s) (first made)))
              (emit! s (tests name opens i (dispatch name (ref (body-of name)))))
              s)
            (rest hit))))
      (def opens-tests
        (fn (self name opens i other)
          ((fn (walk gs)
             (if (null? gs) other
               (let ((g (first gs)))
                 (list (lit if) (list (lit =) (lit chr) (first g))
                   (if (if (null? (rest (rest g))) (= (str-byte-len (first (first (rest g)))) (+ i 1)) #f)
                     (push-form name (rest (first (rest g))))
                     (ref (next-state self name (rest g) (+ i 1))))
                   (walk (rest gs))))))
           (groups opens i))))
      (def escs
        (List map (fn (_ c) (pair (first c) (if (null? (first (rest (rest c)))) () (slot!)))) contexts))
      ; a word's start context, at depth 0, ends before a stop byte, which it
      ; leaves for the next token
      (def stop-form (if (null? stop) () (Lexer %class-form stop)))
      (set! dispatch
        (fn (_ name other)
          (def c (Lexer %assoc name contexts))
          (def esc (rest (Lexer %assoc name escs)))
          (def tests (opens-tests name (Lexer %nested-opens c) 0 other))
          (def escaped
            (if (null? esc) tests
              (list (lit if) (list (lit =) (lit chr) (Lexer %code (first (rest (rest c))))) (cleared (ref esc)) tests)))
          (def closed
            (if (null? (first (rest c))) escaped
              (list (lit if) (list (lit =) (lit chr) (Lexer %code (first (rest c)))) close-form escaped)))
          (if (if (null? stop) #f (eq? name start))
            (list (lit if) (list (lit and) (lit (= (%mem-ref (first stk) 0) 0)) stop-form) (Lexer %accept) closed)
            closed)))
      (List map
        (fn (_ c)
          (emit! (body-of (first c)) (dispatch (first c) (lit me)))
          (def esc (rest (Lexer %assoc (first c) escs)))
          (if (null? esc) () (emit! esc (by-depth (ref (body-of (first c)))))))
        contexts)
      ; the stack, and the twin's
      (def buf (str-make 512))
      (def tstack ((fn (self k acc) (if (= k 0) acc (self (- k 1) (pair (pair 0 ()) acc)))) 64 ()))
      (def tcell (fn (self s i) (if (= i 0) (first s) (self (rest s) (- i 1)))))
      (def tref (fn (_ s i) (first (tcell s i))))
      (def tset (fn (_ s i v) (%set-first! (tcell s i) v) v))
      (def twin (list (pair (lit stk) (pair tstack ())) (pair (lit %mem-ref) tref) (pair (lit %mem-ref-at) tref)
                      (pair (lit %mem-set!) tset) (pair (lit %mem-set-at!) tset)))
      (def fvars (pair (pair (lit stk) buf) (first slots)))
      (l states (pair buf (pair twin (pair fvars (l states)))))
      (List map
        (fn (_ f) (%set-first! (rest (Lexer %assoc (first f) (first slots))) (Lexer %state l (rest f) fvars twin)))
        (first forms))
      ; the forms are compiled; the cells stay held through slots
      (%set-first! forms ())
      ; the state read-str calls first, which puts the stack at depth 0
      (l resets (pair (Lexer %state l (Lexer %state-form (lit (%mem-set! (first stk) 0 0))) fvars twin)
                      (l resets)))
      (def first-body (body-of start))
      ; A word has no opening literal: its first byte, unless it stops the
      ; word, starts the stack at depth 0 -- a word the read gave up on left
      ; it where that word stopped -- and is read as the start context's body
      ; reads a byte.  Otherwise the open chain, last byte first; its last
      ; byte starts the stack.
      (if (null? open)
        (Lexer %state l
          (Lexer %state-form
            (list (lit if) stop-form ()
              (list (lit %seq) (lit (%mem-set! (first stk) 0 0)) (scored (dispatch start (ref first-body))))))
          fvars twin)
      ((fn (self i next)
         (if (< i 0) next
           (self (- i 1)
             (Lexer %state l
               (Lexer %state-form
                 (list (lit if) (list (lit =) (lit chr) (char->int (str-byte-ref open i)))
                   (if (null? next)
                     (scored (list (lit %seq) (lit (%mem-set! (first stk) 0 0)) (ref first-body)))
                     (lit next))
                   ()))
               (if (null? next) fvars (pair (pair (lit next) next) fvars))
               twin))))
       (- (str-byte-len open) 1) ())))

    ; A record.  The entry state reads the first byte and picks its shape; the
    ; shape's steps are a chain of states, built from the last step back.  A
    ; continuation is (FORM . FVARS): what the state that reads a step's last
    ; byte does next -- take the token, or answer the next step's first state
    ; -- and the states FORM names.  A fields step keeps its running count in
    ; a two-word scratch buffer (word 0 the bytes still owed, word 1 set once a
    ; field said stop), through the lane's %mem-* forms; a units step loops
    ; back through a cell.  The twin keeps the two words in cells, as the
    ; nested rule's twin keeps its stack.  Bytes reach an analyser signed, so a
    ; class test reads (& chr 255).
    (method %record-states (self l shapes)
      (def cnt (str-make 16))
      (def tw (list (pair 0 ()) (pair 0 ())))
      (def tref (fn (_ s i) (first (if (= i 0) (first s) (first (rest s))))))
      (def tset (fn (_ s i v) (%set-first! (if (= i 0) (first s) (first (rest s))) v) v))
      (def twin (list (pair (lit cnt) (pair tw ())) (pair (lit %mem-ref) tref) (pair (lit %mem-set!) tset)))
      (def held (pair () ()))
      (l states (pair cnt (pair twin (pair held (l states)))))
      (def count (pair 0 ()))
      (def fresh
        (fn (_)
          (%set-first! count (+ 1 (first count)))
          (Str8 ->sym (Str8 append "r" (%number->str (first count))))))
      (def mk
        (fn (_ body fvars)
          (Lexer %state l (Lexer %state-form body) (pair (pair (lit cnt) cnt) fvars) twin)))
      (def take (pair (Lexer %take) ()))
      (def to (fn (_ st) (def nm (fresh)) (pair nm (list (pair nm st)))))
      ; N more bytes, then K
      (def bytes
        (fn (_ n k)
          (if (= n 0) k
            ((fn (self i st)
               (if (= i 1) (to st)
                 (self (- i 1) (mk (lit next) (list (pair (lit next) st))))))
             n (mk (first k) (rest k))))))
      (def owed (lit (%mem-ref (first cnt) 0)))
      ; one field of a fields byte: the field at SHIFT adds its size, unless
      ; a field before it said stop
      (def field
        (fn (_ shift sizes)
          (def f (list (lit &) (list (lit >>) (lit chr) shift) 3))
          (def add
            (fn (_ s)
              (if (eq? s (lit stop)) (lit (%mem-set! (first cnt) 1 1))
                (if (= s 0) () (list (lit %mem-set!) (lit (first cnt)) 0 (list (lit +) owed s))))))
          (list (lit if) (lit (= (%mem-ref (first cnt) 1) 0))
            (list (lit if) (list (lit =) f 0) (add (first sizes))
              (list (lit if) (list (lit =) f 1) (add (first (rest sizes)))
                (list (lit if) (list (lit =) f 2) (add (first (rest (rest sizes))))
                  (add (first (rest (rest (rest sizes))))))))
            ())))
      (def fields-form
        (fn (_ sizes then)
          (list (lit %seq) (field 6 sizes)
            (list (lit %seq) (field 4 sizes)
              (list (lit %seq) (field 2 sizes)
                (list (lit %seq) (field 0 sizes) then))))))
      (def fields
        (fn (_ n sizes k)
          ; owed bytes, one a call, then K
          (def skip
            (mk (list (lit if) (lit (= (%mem-ref (first cnt) 0) 1)) (first k)
                  (lit (%seq (%mem-set! (first cnt) 0 (- (%mem-ref (first cnt) 0) 1)) me)))
                (rest k)))
          (def sk (fresh))
          (def last
            (mk (fields-form sizes (list (lit if) (lit (= (%mem-ref (first cnt) 0) 0)) (first k) sk))
                (pair (pair sk skip) (rest k))))
          ; the field bytes between the first and the last
          (def middle
            ((fn (self i st)
               (if (< i 2) st
                 (self (- i 1) (mk (fields-form sizes (lit next)) (list (pair (lit next) st))))))
             (- n 1) last))
          ; the first fields byte starts the count
          (to (mk (list (lit %seq) (lit (%mem-set! (first cnt) 0 0))
                    (list (lit %seq) (lit (%mem-set! (first cnt) 1 0))
                      (fields-form sizes (if (= n 1) (list (lit if) (lit (= (%mem-ref (first cnt) 0) 0)) (first k) sk) (lit next)))))
                  (if (= n 1) (pair (pair sk skip) (rest k)) (list (pair (lit next) middle)))))))
      (def flag
        (fn (_ m n k)
          (def more (bytes n k))
          (to (mk (list (lit if) (list (lit =) (list (lit &) (lit chr) m) 0) (first more) (first k))
                  (List append (rest more) (rest k))))))
      (def units
        (fn (_ w b k)
          (def cell (pair () ()))
          (%set-first! held (pair cell (first held)))
          (def nm (fresh))
          (def again (bytes (- w 1) (pair (list (lit first) nm) (list (pair nm cell)))))
          (def done (bytes (- w 1) k))
          (def u (mk (list (lit if) (list (lit =) (list (lit &) (lit chr) b) 0) (first again) (first done))
                     (List append (rest again) (rest done))))
          (%set-first! cell u)
          (to u)))
      (def chain
        (fn (self steps k)
          (if (null? steps) k
            (do
              (def s (first steps))
              (def after (self (rest steps) k))
              (def a (rest s))
              (match
                ((eq? (first s) (lit bytes)) (bytes (first a) after))
                ((eq? (first s) (lit fields)) (fields (first a) (first (rest a)) after))
                ((eq? (first s) (lit flag)) (flag (first a) (first (rest a)) after))
                (#t (units (first a) (first (rest a)) after)))))))
      ; the entry: each shape's class, tested on the byte as unsigned
      (def unsigned
        (fn (self f)
          (if (pair? f) (pair (self (first f)) (self (rest f)))
            (if (eq? f (lit chr)) (lit (& chr 255)) f))))
      (def entry
        (fn (self ss)
          (if (null? ss) (pair () ())
            (do
              (def k (chain (rest (first ss)) take))
              (def others (self (rest ss)))
              (pair (list (lit if) (unsigned (Lexer %class-form (first (first ss)))) (first k) (first others))
                    (List append (rest k) (rest others)))))))
      (def e (entry shapes))
      (mk (first e) (rest e)))

    ; A context's opening literals, as (literal . context) pairs
    (method %nested-opens (self c) (first (rest (rest (rest c)))))

    ; Refuse a nested rule its states could not read: an unknown context, a
    ; literal that is a prefix of another in its context, or one that starts
    ; with the context's close or escape byte.
    (method %nested-check (self open start contexts stop)
      (def known? (fn (_ n) (not (null? (Lexer %assoc n contexts)))))
      (def bad (fn (_ why what) (Err raise (lit lexer) (Str8 append "Lexer nested: " why) what)))
      (if (not (known? start)) (bad "no context named start" start) ())
      (if (null? open)
        (if (null? stop) (bad "neither an opening literal nor a stop class" start) ())
        (if (< (str-byte-len open) 1) (bad "an empty opening literal" open) ()))
      (List map
        (fn (_ c)
          (def close (if (null? (first (rest c))) -1 (Lexer %code (first (rest c)))))
          (if (if (= close -1) (not (if (eq? (first c) start) (not (null? stop)) #f)) #f)
            (bad "a context with no close byte other than a word's start" (first c)) ())
          (def esc (first (rest (rest c))))
          (List map
            (fn (_ o)
              (def b (char->int (str-byte-ref (first o) 0)))
              (if (not (known? (rest o))) (bad "no context named" (rest o)) ())
              (if (= b close) (bad "a literal starts with its context's close" (first o)) ())
              (if (if (null? esc) #f (= b (Lexer %code esc))) (bad "a literal starts with its context's escape" (first o)) ())
              (List map
                (fn (_ p)
                  (if (if (eq? p o) #f (Lexer %prefix? (first o) (first p)))
                    (bad "a literal is a prefix of another" (first o)) ()))
                (Lexer %nested-opens c)))
            (Lexer %nested-opens c)))
        contexts)
      ())

    ; Is A a prefix of B?
    (method %prefix? (self a b)
      (def n (str-byte-len a))
      (if (> n (str-byte-len b)) #f
        ((fn (self i)
           (if (= i n) #t
             (if (= (char->int (str-byte-ref a i)) (char->int (str-byte-ref b i)))
               (self (+ i 1)) #f)))
         0)))

    ; --- installing ---------------------------------------------------------
    ; The read handler of a tagged rule: (tag text), with the label when one
    ; was declared.  A rule with no tag has no read handler, and its tokens
    ; are dropped.
    ; THE TOKEN IS MADE IN THE PARENT BASE.  The engine calls a read handler
    ; inside the tokenizer base, and an object made there registers its
    ; built-in type on that base -- with the type's s-expression analyser,
    ; so one integer label would have the child read `+1` as an integer from
    ; then on.  So the handler evaluates the token's construction in the
    ; base that made the lexer, through base-eval, whose allocations are the
    ; target's: the text, the label and the list are all parent objects, and
    ; the child registers nothing.  The doors are captured outside the
    ; closure: a static read is a class dispatch, and this runs once a token.
    (method %reader (self tag labelled?)
      (let ((tok buf-tok) (ev (Lexer %base-eval)) (parent (%base)))
        (def mk
          (if labelled?
            (fn (_ args) (list tag (tok (first args)) (%read-label args)))
            (fn (_ args) (list tag (tok (first args))))))
        (fn (_ . args)
          (ev parent (list (list (lit lit) mk) (list (lit lit) args))))))

    ; The read handler of a record rule: (tag text length).  A record's bytes
    ; may hold a NUL, and a string's length is counted to its first, so the
    ; length comes from the buffer: its read cursor (the inner object's first
    ; word) less its start (the buffer's own first), the token being the
    ; bytes between them.
    (method %reader-record (self tag)
      (let ((tok buf-tok) (ev (Lexer %base-eval)) (parent (%base)))
        (def mk
          (fn (_ args)
            (def b (first args))
            (list tag (tok b) (- (%cell-int (rest b)) (%cell-int b)))))
        (fn (_ . args)
          (ev parent (list (list (lit lit) mk) (list (lit lit) args))))))

    (method %handlers (self l rule)
      (def kind (first rule))
      (def tag (first (rest (rest rule))))
      (def args (rest (rest (rest rule))))
      ; an until rule's flags are its third argument, a list
      (def %until-flag?
        (fn (_ as f)
          ((fn (self fs) (if (null? fs) #f (if (eq? (first fs) f) #t (self (rest fs)))))
           (first (rest (rest as))))))
      ; whether a span may run to the end: an until rule's flags are its third
      ; argument, a nested or word rule's its fourth
      (def %to-end?
        (fn (_ k as)
          (match
            ((eq? k (lit until)) (%until-flag? as (lit to-end)))
            ((if (eq? k (lit nested)) #t (eq? k (lit word)))
              (not (null? (first (rest (rest (rest as)))))))
            (#t #f))))
      (def entry
        (match
          ((eq? kind (lit run)) (Lexer %run-states l (first args) (first (rest args)) (first (rest (rest args)))))
          ((eq? kind (lit skip)) (Lexer %skip-states l (first args)))
          ((eq? kind (lit table)) (Lexer %table-states l (first args)))
          ((eq? kind (lit quoted)) (Lexer %quoted-states l (first args) (first (rest args)) (first (rest (rest args)))))
          ((eq? kind (lit until))
            (Lexer %until-states l tag (first args) (first (rest args))
              (%until-flag? args (lit take)) (%until-flag? args (lit to-end))))
          ((eq? kind (lit number)) (Lexer %number-states l (first args)))
          ((eq? kind (lit any)) (Lexer %any-states l))
          ((eq? kind (lit nested))
            (Lexer %nested-states l (first args) (first (rest args)) (first (rest (rest args)))
              () (%to-end? kind args)))
          ((eq? kind (lit escape)) (Lexer %escape-states l (first args)))
          ((eq? kind (lit pattern)) (Lexer %pattern-states l (first args)))
          ((eq? kind (lit record)) (Lexer %record-states l (first args)))
          ((eq? kind (lit word))
            (Lexer %nested-states l () (first args) (first (rest args)) (first (rest (rest args)))
              (%to-end? kind args)))
          (#t (Err raise (lit lexer) "Lexer: unknown rule kind" kind))))
      (Lexer %rec-entry! entry)
      (Lexer %handlers-for l rule entry))

    ; The handlers of RULE's type around ENTRY, its first state: the analyser,
    ; and the read handler its kind and tag call for.
    (method %handlers-for (self l rule entry)
      (def kind (first rule))
      (def tag (first (rest (rest rule))))
      ; A rule with no tag is a skip, scored negative, which the engine never
      ; reads, or a dropped span, scored positive so that it beats the
      ; operator that opens it: the engine reads a positive match, and with
      ; no handler its default read would allocate in the child, so the
      ; handler answers the marker read-str filters out and allocates nothing.
      (if (null? tag)
        (if (eq? kind (lit skip))
          (list (pair (lit analyse) entry))
          (list (pair (lit analyse) entry)
                (pair (lit read) (let ((m (Lexer %dropped))) (fn (_ . args) m)))))
        (list (pair (lit analyse) entry)
              (pair (lit read)
                (if (eq? kind (lit record))
                  (Lexer %reader-record tag)
                  (Lexer %reader tag (eq? kind (lit number))))))))

    ; Register in list order: the type registered first wins a tie.
    (method %install! (self l rules)
      (if (null? rules) ()
        (do
          (Base make-type (l raw) (first (rest (first rules))) (Lexer %handlers l (first rules)))
          (Lexer %install! l (rest rules)))))

    ; --- the plan -----------------------------------------------------------
    ; A make with the lane open runs under the recorder, and when every state
    ; it made was compiled it leaves the group a PLAN: for each state, oldest
    ; first, the place of its cache key among the group's texts and what each
    ; of its free variables is -- an earlier state, a cell the make fills, a
    ; scratch buffer of a size, or an integer -- then what each cell holds,
    ; each rule's first state, and the reset states.  A later make whose group
    ; holds every entry pours the states from it in the same order, so each
    ; free variable is the object it was, and no form is made, printed or
    ; checked.  Anything the plan cannot name means no plan, and the next make
    ; is a full one again.

    ; A state's entry was held by the compile that made it, so it is at the
    ; head of the held list and its names are found in one step.  Read at
    ; the plan instead, the walk for each state passed every entry held
    ; after it.
    (method %rec-state! (self st text fvars)
      (when (first (Lexer %rec-on))
        (%set-first! (Lexer %rec-states)
          (pair (list st text fvars (if (null? text) () ((first (Lexer %rec-names)) text)))
                (first (Lexer %rec-states))))))

    (method %rec-entry! (self st)
      (when (first (Lexer %rec-on))
        (%set-first! (Lexer %rec-entries) (pair st (first (Lexer %rec-entries))))))

    (method %install-recording! (self l)
      (%set-first! (Lexer %rec-states) ())
      (%set-first! (Lexer %rec-entries) ())
      (%set-first! (Lexer %rec-names) (prim-ref (lit compile) (lit asm-cache-held-fvar-names)))
      (%set-first! (Lexer %rec-on) #t)
      (guard (e (do (%set-first! (Lexer %rec-on) #f) (error e)))
        (Lexer %install! l (l rules)))
      (%set-first! (Lexer %rec-on) #f)
      (def plan
        (guard (_ ())
          (Lexer %plan l (Lexer %rev (first (Lexer %rec-states)) ())
                         (Lexer %rev (first (Lexer %rec-entries)) ()))))
      (%set-first! (Lexer %rec-states) ())
      (%set-first! (Lexer %rec-entries) ())
      (unless (null? plan)
        ((prim-ref (lit compile) (lit asm-cache-group-extra!)) (Lexer %plan-text plan))))

    (method %rev (self l acc)
      (if (null? l) acc (Lexer %rev (rest l) (pair (first l) acc))))

    ; The list helpers the plan and the replay share, over the integer doors,
    ; as one closure each: the plan and the replay walk a list a state, and
    ; a class call or a generic operator a step would cost more than the
    ; forms they save.  Answers (nth pos map1 len rev append2).
    (method %kit (self)
      (def i+ int+)
      (def i- int-)
      (def i= int=)
      (list
        (fn (self l i) (if (i= i 0) (first l) (self (rest l) (i- i 1))))
        (fn (_ x l same?)
          ((fn (self l i) (if (null? l) -1 (if (same? x (first l)) i (self (rest l) (i+ i 1)))))
           l 0))
        (fn (self f l) (if (null? l) () (pair (f (first l)) (self f (rest l)))))
        (fn (_ l) ((fn (self l n) (if (null? l) n (self (rest l) (i+ n 1)))) l 0))
        (fn (self l acc) (if (null? l) acc (self (rest l) (pair (first l) acc))))
        (fn (self a b) (if (null? a) b (pair (first a) (self (rest a) b))))))

    ; The plan for RECS, the states made oldest first as (state text fvars
    ; names), and ENTRIES, each rule's first state; raises when a state is a
    ; twin or a free variable is a thing a plan cannot name.  A free variable
    ; is written (NAME KIND N) -- NAME its symbol's text, KIND 0 for the N-th
    ; state, 1 for the N-th cell, 2 for the N-th buffer, 3 for the integer N --
    ; so the plan is strings and integers only, which print and read back as
    ; themselves.
    ;
    ; A state, a cell and a buffer are found by address in a Dict, and each
    ; record carries its names, so the plan is one pass over the records.  A
    ; walk of the states for each free variable is quadratic in the states:
    ; for a 686-state lexer that is 43M objects, more than its compiles
    ; allocate.  Only the key texts are matched one against another, by
    ; content.
    (method %plan (self l recs entries)
      (def kit (Lexer %kit))
      (def pos (first (rest kit)))
      (def map1 (first (rest (rest kit))))
      (def len (first (rest (rest (rest kit)))))
      (def rev (first (rest (rest (rest (rest kit))))))
      (def i+ int+)
      (def i- int-)
      (def i< int<)
      (def no (fn (_ why) (Err raise (lit lexer) why ())))
      ; An object's key: its address, the alignment bits dropped, so that
      ; keys spread over a table whose size is a power of two
      (def key (fn (_ x) (int>> (ptr->int (obj->ptr x)) 4)))
      ; the key texts, oldest first, each once, and each record's place
      ; among them, newest first
      (def places (pair () ()))
      (def texts
        (rev ((fn (self rs acc n)
                (if (null? rs) acc
                  (do (def t (first (rest (first rs))))
                      (if (null? t) (no "a twin state") ())
                      (def at (pos t acc str=?))
                      (if (i< at 0)
                        (do (%set-first! places (pair n (first places)))
                            (self (rest rs) (pair t acc) (i+ n 1)))
                        (do (%set-first! places (pair (i- (i- n 1) at) (first places)))
                            (self (rest rs) acc n))))))
              recs () 0)
             ()))
      ; each state's place among the records
      (def sts (Dict make (i+ 1 (len recs))))
      ((fn (self rs n)
         (unless (null? rs)
           (do (sts set! (key (first (first rs))) n)
               (self (rest rs) (i+ n 1)))))
       recs 0)
      (def state-of
        (fn (_ v)
          (if (if (null? v) #t (number? v)) -1
            (do (def k (sts get (key v)))
                (if (null? k) -1 k)))))
      ; cells and buffers met, newest first, with how many: a thing's number
      ; is how many were met before it
      (def cells (list () 0 (Dict make)))
      (def bufs (list () 0 (Dict make)))
      (def number!
        (fn (_ seen x)
          (def met (first (rest (rest seen))))
          (def at (met get (key x)))
          (if (null? at)
            (do (def n (first (rest seen)))
                (%set-first! seen (pair x (first seen)))
                (%set-first! (rest seen) (i+ n 1))
                (met set! (key x) n)
                n)
            at)))
      (def recipe
        (fn (_ fv)
          (def v (rest fv))
          (def k (state-of v))
          (def name (symbol->str (first fv)))
          (match
            ((not (i< k 0)) (list name 0 k))
            ((pair? v) (list name 1 (number! cells v)))
            ((str? v) (list name 2 (number! bufs v)))
            ((number? v) (list name 3 v))
            (#t (no "a free variable a plan cannot name")))))
      ; A state is given every free variable its rule has, and its code patches
      ; in a few of them; the plan keeps those, in the order of the entry's
      ; slots, so a replay builds a handful of values a state and the pour
      ; takes them as they come, with no name matched.
      (def keep
        (fn (_ names fvs)
          (if (eq? names #f) (no "a state whose entry is not held") ())
          (map1
            (fn (_ nm)
              (def hit
                ((fn (self fs)
                   (if (null? fs) ()
                     (if (str=? (symbol->str (first (first fs))) nm) (first fs) (self (rest fs)))))
                 fvs))
              (if (null? hit) (no "a slot no free variable of the state names") hit))
            names)))
      (def states
        ((fn (self rs ps)
           (if (null? rs) ()
             (do (def r (first rs))
                 (pair (pair (first ps)
                             (map1 recipe (keep (first (rest (rest (rest r)))) (first (rest (rest r))))))
                       (self (rest rs) (rest ps))))))
         recs (rev (first places) ())))
      (def state-at
        (fn (_ s)
          (def k (state-of s))
          (if (i< k 0) (no "a state the make did not record") k)))
      (list (Lexer %plan-version) (len texts) states
            (map1 (fn (_ c) (if (null? (first c)) () (state-at (first c)))) (rev (first cells) ()))
            (map1 (fn (_ b) (str-byte-len b)) (rev (first bufs) ()))
            (map1 state-at entries)
            (map1 state-at (l resets))))

    ; The plan as the group keeps it: its integers and names as words between
    ; spaces, each list led by its length, a cell that holds nothing as `-`.
    ; Read back by one walk over the bytes, where the s-expression reader cost
    ; a make 42 us a byte of the plan -- half of a replayed make.  A name is a
    ; free variable's symbol text, which holds no space.
    (method %plan-text (self plan)
      (def kit (Lexer %kit))
      (def nth (first kit))
      (def len (first (rest (rest (rest kit)))))
      (def rev (first (rest (rest (rest (rest kit))))))
      (def out (pair () ()))
      (def put (fn (_ t) (%set-first! out (pair t (first out)))))
      (def int (fn (_ n) (put (%number->str n))))
      (def each (fn (_ l f) (int (len l)) ((fn (self l) (unless (null? l) (do (f (first l)) (self (rest l))))) l)))
      (int (nth plan 0))
      (int (nth plan 1))
      (each (nth plan 2)
        (fn (_ s)
          (int (first s))
          (each (rest s) (fn (_ fv) (put (first fv)) (int (nth fv 1)) (int (nth fv 2))))))
      (each (nth plan 3) (fn (_ c) (if (null? c) (put "-") (int c))))
      (each (nth plan 4) int)
      (each (nth plan 5) int)
      (each (nth plan 6) int)
      (Str8 join " " (rev (first out) ())))

    ; The plan %plan-text wrote, or () when S is not one: its words in one walk,
    ; an integer read as it is walked, then the lists rebuilt from their
    ; lengths.
    (method %plan-read (self s)
      (def rev (first (rest (rest (rest (rest (Lexer %kit)))))))
      (def i+ int+)
      (def i- int-)
      (def i< int<)
      (def i= int=)
      (def i* (prim-ref (lit int) (lit *)))
      (def n (str-byte-len s))
      (def bref str-byte-ref)
      (def cint char->int)
      (def byte (fn (_ i) (cint (bref s i))))
      (def sub (prim-ref (lit str) (lit byte-sub)))
      ; The end of the word at J, and its value while every byte is a digit:
      ; (end . value), value () once a byte is not one.
      (def scan
        (fn (self j v)
          (if (if (i< j n) (not (i= (byte j) 32)) #f)
            (do
              (def b (byte j))
              (self (i+ j 1)
                (if (null? v) ()
                  (if (if (i< b 48) #t (i< 57 b)) () (i+ (i* v 10) (i- b 48))))))
            (pair j v))))
      ; the words, newest first: an integer, a name, or () for `-`
      (def words
        ((fn (self i acc)
           (if (i< i n)
             (if (i= (byte i) 32) (self (i+ i 1) acc)
               (do
                 (def neg? (i= (byte i) 45))
                 (def from (if neg? (i+ i 1) i))
                 (def r (scan from 0))
                 (def end (first r))
                 (self end
                   (pair
                     (match
                       ((if (null? (rest r)) #f (i< from end)) (if neg? (i- 0 (rest r)) (rest r)))
                       ((i= end from) ())
                       (#t (sub s i (i- end i))))
                     acc))))
             acc))
         0 ()))
      (def at (pair (rev words ()) ()))
      (def take
        (fn (_)
          (if (null? (first at)) (Err raise (lit lexer) "plan: it ends early" ()) ())
          (def w (first (first at)))
          (%set-first! at (rest (first at)))
          w))
      (def int (fn (_) (def w (take)) (if (number? w) w (Err raise (lit lexer) "plan: an integer" w))))
      (def many (fn (_ f) ((fn (self k acc) (if (i= k 0) (rev acc ()) (self (i- k 1) (pair (f) acc)))) (int) ())))
      (guard (_ ())
        (do
          (def version (int))
          (def ntexts (int))
          (def states (many (fn (_) (pair (int) (many (fn (_) (def name (take)) (list name (int) (int))))))))
          (def cells (many (fn (_) (def w (take)) (if (null? w) () (if (number? w) w (Err raise (lit lexer) "plan: a cell" w))))))
          (def bufs (many int))
          (def entries (many int))
          (def resets (many int))
          (if (null? (first at))
            (list version ntexts states cells bufs entries resets)
            ()))))

    ; The plan in the group text S: the one read from this very text before,
    ; else read now and kept.
    ; The cache group key for RULES: printed once for a rule list, found
    ; again by identity.
    (method %group-key (self rules)
      (def hit
        ((fn (self l)
           (if (null? l) ()
             (if (eq? (first (first l)) rules) (first l) (self (rest l)))))
         (first (Lexer %keys))))
      (if (null? hit)
        (do
          (def key (Str8 append "lexer:" (%number->str (Lexer %plan-version)) ":"
                     ((prim-ref (lit io) (lit write-to-str)) rules)))
          (%set-first! (Lexer %keys) (pair (pair rules key) (first (Lexer %keys))))
          key)
        (rest hit)))

    (method %held-plan (self s)
      (def hit
        ((fn (self l) (if (null? l) () (if (eq? (first (first l)) s) (first l) (self (rest l)))))
         (first (Lexer %plans))))
      (if (null? hit)
        (do
          (def plan (Lexer %plan-read s))
          (unless (null? plan)
            (%set-first! (Lexer %plans) (pair (pair s plan) (first (Lexer %plans)))))
          plan)
        (rest hit)))

    ; The held entry of each of PLAN's states, in their order, TEXTS the
    ; group's: the ones found for this very plan before, else found now and
    ; kept; () when one is not held.
    (method %plan-entries (self plan texts)
      (def hit
        ((fn (self l) (if (null? l) () (if (eq? (first (first l)) plan) (first l) (self (rest l)))))
         (first (Lexer %entries))))
      (if (null? hit)
        (do
          (def kit (Lexer %kit))
          (def nth (first kit))
          (def map1 (first (rest (rest kit))))
          (def entry (prim-ref (lit compile) (lit asm-cache-held-entry)))
          (def es (map1 (fn (_ r) (entry (nth texts (first r)))) (nth plan 2)))
          (if ((fn (self l) (if (null? l) #f (if (null? (first l)) #t (self (rest l))))) es)
            ()
            (do (%set-first! (Lexer %entries) (pair (pair plan es) (first (Lexer %entries))))
                es)))
        (rest hit)))

    ; Rebuild L's states from the open group's plan; #f, with L as it was,
    ; when there is none or it does not fit.
    (method %replay! (self l)
      (def held ((prim-ref (lit compile) (lit asm-cache-group-held))))
      (def extra (if (null? held) () (rest held)))
      (def plan (if (str? extra) (Lexer %held-plan extra) ()))
      (def kit (Lexer %kit))
      (def nth (first kit))
      (def map1 (first (rest (rest kit))))
      (def len (first (rest (rest (rest kit)))))
      (def rev (first (rest (rest (rest (rest kit))))))
      (def append2 (first (rest (rest (rest (rest (rest kit)))))))
      (def i+ int+)
      (def i- int-)
      (def i= int=)
      (def texts (if (null? held) () (first held)))
      (def fits?
        (if (pair? plan)
          (if (i= (first plan) (Lexer %plan-version))
            (if (i= (nth plan 1) (len texts))
              (i= (len (nth plan 5)) (len (l rules)))
              #f)
            #f)
          #f))
      (def entries (if fits? (Lexer %plan-entries plan texts) ()))
      (if (null? entries) #f
        (do
          (def cells (map1 (fn (_ c) (pair () ())) (nth plan 3)))
          (def bufs (map1 (fn (_ n) (str-make n)) (nth plan 4)))
          (def pour (prim-ref (lit compile) (lit asm-cache-entry-pour)))
          ; the states poured so far, newest first, and how many; () when a
          ; pour misses.  Each state is poured from its entry, walked beside
          ; it, and given its free variables' values in the order of the
          ; entry's slots, which the plan keeps: no name is matched.
          (def made
            ((fn (self ss es acc n)
               (if (null? ss) acc
                 (do
                   (def r (first ss))
                   (def fvals
                     (map1
                       (fn (_ fv)
                         (def how (first (rest fv)))
                         (def at (first (rest (rest fv))))
                         (match
                           ((i= how 0) (nth acc (i- (i- n 1) at)))
                           ((i= how 1) (nth cells at))
                           ((i= how 2) (nth bufs at))
                           (#t at)))
                       (rest r)))
                   (def st (pour (first es) fvals))
                   (if (null? st) ()
                     (self (rest ss) (rest es) (pair st acc) (i+ n 1))))))
             (nth plan 2) entries () 0))
          (if (not (i= (len made) (len (nth plan 2)))) #f
            (do
              (def sts (rev made ()))
              ((fn (self cs ks)
                 (unless (null? cs)
                   (do (unless (null? (first ks)) (%set-first! (first cs) (nth sts (first ks))))
                       (self (rest cs) (rest ks)))))
               cells (nth plan 3))
              (l states (append2 sts (append2 cells bufs)))
              (l compiled (len sts))
              (l resets (map1 (fn (_ k) (nth sts k)) (nth plan 6)))
              ; A type registered and then a raise would leave the base half
              ; made: on any raise here the base is made again, empty, for
              ; the full make that follows.
              (guard (_ (do (l raw (Base raw-of (Base make-tok))) (l states ())
                            (l compiled 0) (l resets ()) #f))
                (do
                  ((fn (self rs ks)
                     (unless (null? rs)
                       (do (Base make-type (l raw) (first (rest (first rs)))
                             (Lexer %handlers-for l (first rs) (nth sts (first ks))))
                           (self (rest rs) (rest ks)))))
                   (l rules) (nth plan 5))
                  #t)))))))))

(doc (provide x/reader/lexer Lexer)
  (note "Rules are data: run, skip, table, quoted, until, number, nested, word, escape, pattern, any, record. (Lexer make rules) builds the base; (l read-str s) reads text, (l read-span s start len) a span of bytes.")
  (note "Every analyser state is one form, compiled through compile-asm when the lane is open and evaluated as the interpreted twin otherwise; the base is remade after an image load.")
  (note "With the lane closed the twins run inside the child base, and their first comparison registers the engine's INTEGER type there with its s-expression analyser: a signed digit run such as +1 then reads as an integer wherever it outranks a one-byte rule. Compiled states register nothing.")
  (example "(let ((l (Lexer make (list (Lexer skip \" \") (Lexer table 'op (list \"<\" \"<<\")))))) (l read-str \"<< <\"))" "(('op \"<<\") ('op \"<\"))")
  "Tokenizer bases from data rules, with compiled analysers.")
