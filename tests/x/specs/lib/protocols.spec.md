# Sequence and Mapping: the container protocols
# @weight 1

## which class answers for a value

### a list, a vector and an Array each have a Sequence

```x
(do (import x/protocol/sequence)
  (list (same? (Sequence of (list 1)) ListSequence)
        (same? (Sequence of (Vector of 1)) VectorSequence)
        (same? (Sequence of (Array of 1)) ArraySequence)))
```
---
    (#t #t #t)

### nil, a number, a string and a Dict have none

```x
(do (import x/protocol/sequence) (import x/type/dict)
  (list (null? (Sequence of ())) (null? (Sequence of 7))
        (null? (Sequence of "s")) (null? (Sequence of (Dict make)))))
```
---
    (#t #t #t #t)

### a Dict has a Mapping, a list has none

```x
(do (import x/protocol/mapping)
  (list (same? (Mapping of (Dict make)) DictMapping)
        (null? (Mapping of (list 1)))))
```
---
    (#t #t)

### an instance of a subclass is answered by its ancestor's entry

```x
(do (import x/protocol/sequence)
  (def-class SpecArray (extends Array))
  (same? (Sequence of (SpecArray make)) ArraySequence))
```
---
    #t

### a function entry is asked per value

```x
(do (import x/protocol/sequence) (import x/protocol/type-table)
  (let ((t (TypeTable make)))
    (TypeTable put! t (type-of "s")
      (fn (_ v) (if (str=? v "seq") ListSequence ())))
    (list (same? (TypeTable find t "seq") ListSequence)
          (null? (TypeTable find t "other")))))
```
---
    (#t #t)

### a subclass that leaves a contract method out is refused when defined

```x
(do (import x/protocol/sequence)
  (guard (e 'refused)
    (eval (lit (def-class SpecShort (extends Sequence)
                 (static (method length (self v) 0)))))))
```
---
    'refused

## a list

### set!, insert! and push! change the list's own pairs

The list is bound once and never rebound: the changes are read back from
the same first pair.

```x
(do (import x/protocol/sequence)
  (let ((l (list 1 2 3)))
    (let ((s (Sequence of l)))
      (s set! 1 20 l)
      (s insert! 0 0 l)
      (s push! 4 l)
      (s insert! 2 15 l)
      (list l (s length l) (s ref 3 l)))))
```
---
    ((0 1 15 20 3 4) 6 20)

### remove! answers the element, from the front, the middle and the end

```x
(do (import x/protocol/sequence)
  (let ((l (list 1 2 3 4 5)))
    (list (ListSequence remove! 0 l) (ListSequence remove! 1 l)
          (ListSequence remove! 2 l) l)))
```
---
    (1 3 5 (2 4))

### a list cannot lose its only element in place

```x
(do (import x/protocol/sequence)
  (guard (e (Err label e)) (ListSequence remove! 0 (list 1))))
```
---
    'value

### an index outside the list is an index error

```x
(do (import x/protocol/sequence)
  (let ((l (list 1 2)))
    (list (guard (e (Err label e)) (ListSequence ref 2 l))
          (guard (e (Err label e)) (ListSequence set! -1 0 l))
          (guard (e (Err label e)) (ListSequence insert! 3 0 l)))))
```
---
    ('index 'index 'index)

### the walk comes from Seq

```x
(do (import x/protocol/sequence)
  (let ((l (list 1 2 3)))
    (list (ListSequence ->list l) (ListSequence count l)
          (ListSequence fold (fn (_ a x) (+ a x)) 0 l))))
```
---
    ((1 2 3) 3 6)

## an Array

### insert! moves the later elements up, remove! down

```x
(do (import x/protocol/sequence)
  (let ((a (Array of 1 2 3)))
    (let ((s (Sequence of a)))
      (s insert! 0 0 a)
      (s insert! 4 4 a)
      (s insert! 2 15 a)
      (list (a ->list) (s remove! 2 a) (s remove! 0 a) (s remove! 3 a) (a ->list)))))
```
---
    ((0 1 15 2 3 4) 15 0 4 (1 2 3))

### the walk is derived from length and ref

```x
(do (import x/protocol/sequence)
  (let ((a (Array of 5 6 7)))
    (list (ArraySequence ->list a) (ArraySequence count a)
          (ArraySequence fold (fn (_ acc x) (+ acc x)) 0 a))))
```
---
    ((5 6 7) 3 18)

## a vector

### ref and set! work, the length is fixed

```x
(do (import x/protocol/sequence)
  (let ((v (Vector of 1 2 3)))
    (VectorSequence set! 2 9 v)
    (list (VectorSequence ->list v) (VectorSequence ref 0 v)
          (guard (e (Err label e)) (VectorSequence insert! 0 0 v))
          (guard (e (Err label e)) (VectorSequence remove! 0 v))
          (guard (e (Err label e)) (VectorSequence ref 3 v)))))
```
---
    ((1 2 9) 1 'type 'type 'index)

## a Dict

### get, set!, del! and the derived methods

```x
(do (import x/protocol/mapping)
  (let ((d (Dict make)))
    (let ((m (Mapping of d)))
      (m set! 1 10 d)
      (m set! 2 20 d)
      (m del! 1 d)
      (m del! 7 d)
      (list (m get 2 d) (Mapping missing? (m get 1 d))
            (m has? 2 d) (m has? 1 d) (m length d) (m ->alist d)))))
```
---
    (20 #t #t #f 1 ((2 . 20)))

### a key stored with nil is present

```x
(do (import x/protocol/mapping)
  (let ((d (Dict make)))
    (DictMapping set! 1 () d)
    (list (DictMapping has? 1 d) (null? (DictMapping get 1 d))
          (Mapping missing? (DictMapping get 1 d)))))
```
---
    (#t #t #f)

### for-each hands each key and its value

```x
(do (import x/protocol/mapping)
  (let ((d (Dict from-plist (list 1 10 2 20))) (n 0))
    (DictMapping for-each (fn (_ k x) (set! n (+ n (* k x)))) d)
    n))
```
---
    50
