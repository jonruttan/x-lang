# Web: a window in a browser tab, over a WebSocket
# @weight 2

Each case plays the browser itself on the loopback: it connects before
the window serves, since connect finishes in the kernel's backlog, and
the window answers at its next poll.  No case names a port; each listens
on port 0 and reads the port back with local-port.

## the handshake's answer

### the key from RFC 6455's example gets the answer the RFC gives

```x
(do (import x/sys/web)
  (Web accept-key "dGhlIHNhbXBsZSBub25jZQ=="))
```
---
    "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="

## messages from the page

### a message's words make an event, numbers read as numbers

```x
(do (import x/sys/web)
  (list (Web %event (list 107 101 121 45 100 111 119 110 32 57 55 32 49 32 48))
        (Web %event (list 112 97 100 45 117 112 32 115 111 117 116 104 32 48))))
```
---
    (('key-down 97 1 0) ('pad-up 'south 0))

### the mouse's messages make Sdl's mouse events, a motion's flags the buttons held

```x
(do (import x/sys/web) (import x/core/doors char->int)
  (def w-msg (fn (_ s) (Web %event (List map char->int (Str8 ->list s)))))
  (list (w-msg "mouse-down left 3 4")
        (w-msg "mouse-up right -1 9")
        (w-msg "mouse-motion 12 5 5")
        (w-msg "mouse-motion 0 0 0")))
```
---
    (('mouse-down 'left 3 4) ('mouse-up 'right -1 9) ('mouse-motion 12 5 ('left 'right)) ('mouse-motion 0 0 ()))

### the wheel's message makes Sdl's mouse-wheel, its steps signed

```x
(do (import x/sys/web) (import x/core/doors char->int)
  (def w-msg (fn (_ s) (Web %event (List map char->int (Str8 ->list s)))))
  (list (w-msg "mouse-wheel 0 1 12 5")
        (w-msg "mouse-wheel -2 -3 0 -1")))
```
---
    (('mouse-wheel 0 1 12 5) ('mouse-wheel -2 -3 0 -1))

### a mask comes off four bytes round

```x
(do (import x/sys/web)
  (Web %unmask (list 106 103 120 101 104 107) (list 1 2 3 4)))
```
---
    (107 101 123 97 105 105)

## serving the page

### a GET of / is the page, anything else not found

```x
(do (import x/sys/web) (import x/sys/socket)
  (Web listen! "127.0.0.1" 0)
  (def w-win (Web open "t" 2 1 1))
  (def w-port (Socket local-port (Web %ref w-win (lit listener))))
  (def w-ask (fn (_ path)
             (def w-c (Socket tcp-connect "127.0.0.1" w-port))
             (Socket send w-c (Str8 append "GET " path " HTTP/1.1\r\nHost: x\r\n\r\n"))
             (Web poll)
             (def got (Socket recv w-c 64))
             (Socket close w-c)
             (Str8 sub 0 15 got)))
  (def w-page (w-ask "/"))
  (def w-other (w-ask "/nothing"))
  (Web close w-win)
  (list w-page w-other (Web available?)))
```
---
    ("HTTP/1.1 200 OK" "HTTP/1.1 404 No" #t)

### a connection that sends nothing holds up nothing: the page is served beside it

A browser opens spare connections and may send nothing on them.  The
silent one is kept pending, and the page asked for after it is served.

```x
(do (import x/sys/web) (import x/sys/socket)
  (Web listen! "127.0.0.1" 0)
  (def s-win (Web open "t" 2 1 1))
  (def s-port (Socket local-port (Web %ref s-win (lit listener))))
  (def s-quiet (Socket tcp-connect "127.0.0.1" s-port))
  (Web poll)
  (def s-c (Socket tcp-connect "127.0.0.1" s-port))
  (Socket send s-c "GET / HTTP/1.1\r\nHost: x\r\n\r\n")
  (Web poll)
  (def s-got (Socket recv s-c 64))
  (def s-waiting (List length (Web %ref s-win (lit pending))))
  (Socket close s-c)
  (Web close s-win)
  (Socket close s-quiet)
  (list (Str8 sub 0 15 s-got) s-waiting))
```
---
    ("HTTP/1.1 200 OK" 1)

### a request that comes in pieces is answered once it is whole

```x
(do (import x/sys/web) (import x/sys/socket)
  (Web listen! "127.0.0.1" 0)
  (def p-win (Web open "t" 2 1 1))
  (def p-port (Socket local-port (Web %ref p-win (lit listener))))
  (def p-c (Socket tcp-connect "127.0.0.1" p-port))
  (Socket send p-c "GET / HTT")
  (Web poll)
  (def p-early (List length (Web %ref p-win (lit pending))))
  (Socket send p-c "P/1.1\r\nHost: x\r\n\r\n")
  (Sys poll (list (pair (Vector ref 0 (first (Web %ref p-win (lit pending)))) (list 'in))) 1000)
  (Web poll)
  (def p-got (Socket recv p-c 64))
  (Socket close p-c)
  (Web close p-win)
  (list p-early (Str8 sub 0 15 p-got)))
```
---
    (1 "HTTP/1.1 200 OK")

### a connection that has not sent its request in time is closed unanswered

The deadline is moved into the past rather than waited out.

```x
(do (import x/sys/web) (import x/sys/socket)
  (Web listen! "127.0.0.1" 0)
  (def e-win (Web open "t" 2 1 1))
  (def e-port (Socket local-port (Web %ref e-win (lit listener))))
  (def e-c (Socket tcp-connect "127.0.0.1" e-port))
  (Socket send e-c "GET / HTTP/1.1\r\n")
  (Web poll)
  (Vector set! 2 0 (first (Web %ref e-win (lit pending))))
  (Web poll)
  (def e-left (Web %ref e-win (lit pending)))
  (def e-got (Socket recv e-c 64))
  (Socket close e-c)
  (Web close e-win)
  (list e-left e-got))
```
---
    (() ())

### a page served over https opens its socket as wss, so a browser does not block it

```x
(do (import x/sys/web)
  (not (null? (Str8 index-of "(location.protocol=='https:'?'wss://':'ws://')+location.host" (Web %page)))))
```
---
    #t

## the WebSocket

### the page's socket is told the window's state, its keys come back as events, and a frame goes to it

```x
(do (import x/sys/web) (import x/sys/socket) (import x/sys/posix) (import x/core/doors ptr-set! str->ptr str-make)
  (Web listen! "127.0.0.1" 0)
  (def w-win (Web open "Delve" 2 1 1))
  (def w-port (Socket local-port (Web %ref w-win (lit listener))))
  (def w-c (Socket tcp-connect "127.0.0.1" w-port))
  (Socket send w-c (Str8 append "GET /socket HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\n"
                              "Connection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
                              "Sec-WebSocket-Version: 13\r\n\r\n"))
  (def w-first-poll (Web poll))
  (def w-told (Socket recv w-c 4096))
  ; "key-down 97 1 0" in a masked text frame, the mask 1 2 3 4
  (def w-text (list 107 101 121 45 100 111 119 110 32 57 55 32 49 32 48))
  (def w-frame (str-make 22))
  (def w-p (str->ptr w-frame))
  (ptr-set! w-p 0 129 1) (ptr-set! w-p 1 (+ 128 15) 1)
  (ptr-set! w-p 2 1 1) (ptr-set! w-p 3 2 1) (ptr-set! w-p 4 3 1) (ptr-set! w-p 5 4 1)
  (let put ((l w-text) (i 0))
    (unless (null? l)
      (do (ptr-set! w-p (+ 6 i) (- (| (first l) (+ 1 (& i 3))) (& (first l) (+ 1 (& i 3)))) 1)
          (put (rest l) (+ i 1)))))
  (Socket send-run w-c w-frame 21)
  ; poll does not wait, and the frame may not have arrived when it is first
  ; asked, so it is asked again, 10 ms apart, for up to two seconds.
  (def w-event (let again ((n 200))
                 (let ((e (Web poll)))
                   (if (or (not (null? e)) (= n 0)) e
                     (do (Sys usleep 10000) (again (- n 1)))))))
  (def w-buf (Web canvas w-win))
  (ptr-set! (str->ptr w-buf) 0 200 1)
  (Web show! w-win w-buf)
  (def w-sent (let more ((got ())) (if (>= (List length got) 4) got (more (List append got (Socket recv-bytes w-c 16))))))
  (Web close w-win)
  (Socket close w-c)
  (list w-first-poll
        (not (null? (Str8 index-of "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=" w-told)))
        (not (null? (Str8 index-of "size 2 1" w-told)))
        (not (null? (Str8 index-of "title Delve" w-told)))
        w-event
        (List take 4 w-sent)))
```
---
    (() #t #t #t ('key-down 97 1 0) (130 9 70 200))

### a frame from the page that comes in pieces is an event once it is whole

The first piece is two bytes short of the frame; poll answers nil for it
and does not wait for the rest.

```x
(do (import x/sys/web) (import x/sys/socket) (import x/sys/posix) (import x/core/doors ptr-set! str->ptr str-make)
  (Web listen! "127.0.0.1" 0)
  (def f-win (Web open "t" 2 1 1))
  (def f-port (Socket local-port (Web %ref f-win (lit listener))))
  (def f-c (Socket tcp-connect "127.0.0.1" f-port))
  (Socket send f-c (Str8 append "GET /socket HTTP/1.1\r\nUpgrade: websocket\r\n"
                              "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"))
  (Web poll)
  (Socket recv f-c 4096)
  ; "quit" in a masked text frame, the mask 0 0 0 0
  (def f-frame (str-make 11))
  (def f-p (str->ptr f-frame))
  (ptr-set! f-p 0 129 1) (ptr-set! f-p 1 (+ 128 4) 1)
  (ptr-set! f-p 2 0 1) (ptr-set! f-p 3 0 1) (ptr-set! f-p 4 0 1) (ptr-set! f-p 5 0 1)
  (ptr-set! f-p 6 113 1) (ptr-set! f-p 7 117 1) (ptr-set! f-p 8 105 1) (ptr-set! f-p 9 116 1)
  (Socket send-run f-c f-frame 8)
  (Sys poll (list (pair (Web %ref f-win (lit page)) (list 'in))) 1000)
  (def f-part (Web poll))
  (Socket send f-c "it")
  (def f-event (let again ((n 200))
                 (let ((e (Web poll)))
                   (if (or (not (null? e)) (= n 0)) e
                     (do (Sys usleep 10000) (again (- n 1)))))))
  (Web close f-win)
  (Socket close f-c)
  (list f-part f-event))
```
---
    (() ('quit))

### a frame of 126 bytes or more carries a two-byte length

```x
(do (import x/sys/web) (import x/sys/socket)
  (Web listen! "127.0.0.1" 0)
  (def w-win (Web open "t" 64 64 1))
  (def w-port (Socket local-port (Web %ref w-win (lit listener))))
  (def w-c (Socket tcp-connect "127.0.0.1" w-port))
  (Socket send w-c (Str8 append "GET /socket HTTP/1.1\r\nUpgrade: websocket\r\n"
                              "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"))
  (Web poll)
  (Socket recv w-c 4096)
  (Web show! w-win (Web canvas w-win))
  (def w-sent (let more ((got ())) (if (>= (List length got) 4) (List take 4 got) (more (List append got (Socket recv-bytes w-c 4))))))
  (Web close w-win)
  (Socket close w-c)
  w-sent)
```
---
    (130 126 64 1)

### a page gets the whole frame first, then only the rows that changed, and nothing for a frame the same

```x
(do (import x/sys/web) (import x/sys/socket) (import x/core/doors ptr-set! str->ptr)
  (Web listen! "127.0.0.1" 0)
  (def r-win (Web open "t" 4 3 1))
  (def r-port (Socket local-port (Web %ref r-win (lit listener))))
  (def r-c (Socket tcp-connect "127.0.0.1" r-port))
  (Socket send r-c (Str8 append "GET /socket HTTP/1.1\r\nUpgrade: websocket\r\n"
                              "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"))
  (Web poll)
  (Socket recv r-c 4096)
  (def r-buf (Web canvas r-win))
  (Web show! r-win r-buf)
  (ptr-set! (str->ptr r-buf) 17 200 1)
  (Web show! r-win r-buf)
  (Web show! r-win r-buf)
  (Web %tell! r-win "ping")
  ; the whole frame is 2 + 1 + 48 bytes, the row 2 + 9 + 16, the text 2 + 4
  (def r-got (let more ((got ())) (if (>= (List length got) 84) got (more (List append got (Socket recv-bytes r-c 128))))))
  (Web close r-win)
  (Socket close r-c)
  (list (List take 3 r-got)
        (List take 27 (List drop 51 r-got))
        (List drop 78 r-got)))
```
---
    ((130 49 70) (130 25 82 0 0 0 1 0 0 0 1 0 200 0 0 0 0 0 0 0 0 0 0 0 0 0 0) (129 4 112 105 110 103))

### a page that goes away is waited for again, and poll answers nil

```x
(do (import x/sys/web) (import x/sys/socket)
  (Web listen! "127.0.0.1" 0)
  (def w-win (Web open "t" 2 1 1))
  (def w-port (Socket local-port (Web %ref w-win (lit listener))))
  (def w-c (Socket tcp-connect "127.0.0.1" w-port))
  (Socket send w-c (Str8 append "GET /socket HTTP/1.1\r\nUpgrade: websocket\r\n"
                              "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"))
  ; poll does not wait, so each poll below follows a wait of up to a second
  ; for the server's side to have something to read: the connection, then
  ; the end of the stream once the client has closed.
  (Sys poll (list (pair (Web %ref w-win (lit listener)) (list 'in))) 1000)
  (Web poll)
  (def w-had (not (null? (Web %ref w-win (lit page)))))
  (Socket close w-c)
  (Sys poll (list (pair (Web %ref w-win (lit page)) (list 'in))) 1000)
  (def w-after (Web poll))
  (def w-gone (null? (Web %ref w-win (lit page))))
  (Web close w-win)
  (list w-had w-after w-gone))
```
---
    (#t () #t)

### the page's density is kept, not queued; picture! sets the picture's size

```x
(do (import x/sys/web)
  (Web listen! "127.0.0.1" 0)
  (def d-win (Web open "spec" 4 2 1))
  (def d-before (Web density d-win))
  (Web %take! d-win (list (lit density) 2))
  (def d-after (Web density d-win))
  (def d-polled (Web poll))
  (Web picture! d-win 8 4)
  (def d-size (list (Web %ref d-win (lit w)) (Web %ref d-win (lit h))))
  (Web close d-win)
  (list d-before d-after d-polled d-size))
```
---
    (1 2 () (8 4))

### the tab's size is kept, not queued, and nil until the page says it

```x
(do (import x/sys/web)
  (Web listen! "127.0.0.1" 0)
  (def v-win (Web open "spec" 4 2 1))
  (def v-before (Web size v-win))
  (Web %take! v-win (list (lit view) 390 844))
  (def v-after (Web size v-win))
  (def v-polled (Web poll))
  (Web close v-win)
  (list v-before v-after v-polled))
```
---
    (() (390 844) ())

## sound

### audio-queued counts down from what was sent, by the clock

The stream plays 10 bytes a second, so the 100 sent last ten seconds: a
slow runner still reads a count above nothing.  The second reading
follows a wait of 200 ms, which plays at least 2 bytes, so it is below
the first at any speed.  The numbers are small because the count is
reckoned in microseconds, and 100 bytes times a million stays within a
32-bit engine's integers.

```x
(do (import x/sys/web)
  (Web listen! "127.0.0.1" 0)
  (def w-win (Web open "t" 2 1 1))
  (def w-s (Web audio-open 5 1))
  (def w-n 100)
  (def w-buf (Str8 make w-n))
  (Web audio-put! w-s w-buf w-n)
  (def w-first (Web audio-queued w-s))
  (Sys usleep 200000)
  (def w-later (Web audio-queued w-s))
  (Web audio-clear! w-s)
  (def w-cleared (Web audio-queued w-s))
  (Web audio-close w-s)
  (Web close w-win)
  (list (<= w-first w-n) (< w-later w-first) (> w-later 0) w-cleared))
```
---
    (#t #t #t 0)

### a stream's times hold at CD sound's rate on a 32-bit engine

A stream of CD sound plays 176400 bytes a second.  4096 bytes times a
million, or an hour's seconds times a million, does not fit a 32-bit
integer; each answer here is exact.

```x
(do (import x/sys/web)
  (Web listen! "127.0.0.1" 0)
  (def w-win (Web open "t" 2 1 1))
  (def w-s (Web audio-open 44100 2))
  (Web audio-put! w-s (Str8 make 4096) 4096)
  (def w-queued (Web audio-queued w-s))
  (Web audio-close w-s)
  (Web close w-win)
  (list (> w-queued 0) (<= w-queued 4096)
        (Web %after (pair 10 990000) 4096 176400)
        (Web %unplayed (pair 10 990000) (pair 11 13219) 176400)
        (Web %after (pair 1752861000 0) 635040000 176400)
        (Web %unplayed (pair 1752861000 0) (pair 1752864600 0) 176400)
        (Web %unplayed (pair 11 0) (pair 10 500000) 176400)))
```
---
    (#t #t (11 . 13219) 4095 (1752864600 . 0) 635040000 0)
