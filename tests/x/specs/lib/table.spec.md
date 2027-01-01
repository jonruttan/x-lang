# tables of named columns (Table, Column)
# @weight 2

A `Table` is columns of one length, each under a name; a `Column` is a
run of values of one encoding. Every operation answers a new value. The
numbers in these cases are Floats, so a column's encoding is f64 on any
word.

## Columns

### numbers are held as a Tensor, any other values as they are

```x
(import x/num/float/literal)
(import x/data/table)
(list ((Column from '(1.5 2.5)) encoding)
      ((Column from '("Ann" "Bo")) encoding)
      ((Column from '(1.5 "two")) encoding)
      ((Column from ()) encoding))
```
---
    ('f64 'any 'any 'any)

### size, ref and ->list, for either kind

```x
(import x/num/float/literal)
(import x/data/table)
(let ((n (Column from '(1.5 2.5 4.0))) (s (Column from '("Ann" "Bo"))))
  (list (n size) (n ref 1) (n ref -1) (n ->list)
        (s size) (s ref 1) (s ->list)))
```
---
    (3 2.5 4.0 (1.5 2.5 4.0) 2 "Bo" ("Ann" "Bo"))

### a column of numbers answers its statistics

```x
(import x/num/float/literal)
(import x/data/table)
(let ((c (Column from '(2.0 4.0 4.0 4.0 5.0 5.0 7.0 9.0))))
  (list (c sum) (c mean) (c min) (c max) (c median)
        (c variance 0) (c deviation 0) (c quantile 0.5)))
```
---
    (40.0 5.0 2.0 9.0 4.5 4.0 2.0 4.5)

### a Tensor, a Vector and a Column are taken as values too

```x
(import x/num/float/literal)
(import x/data/table) (import x/num/tensor) (import x/type/vector)
(let ((c (Column from '(1.5 2.5))))
  (list ((Column from (Tensor from '(1.5 2.5))) ->list)
        ((Column from (Vector from-list '("a" "b"))) ->list)
        (same? (Column from c) c)))
```
---
    ((1.5 2.5) ("a" "b") #t)

### a column of encoding any has no Tensor

```x
(import x/data/table)
(list (guard (e (Err label e)) ((Column from '("Ann")) tensor))
      (guard (e (Err label e)) ((Column from '("Ann")) mean)))
```
---
    ('value 'value)

## Making a table

### from a list for each column: names, extent and the columns

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((age (31.0 45.0 28.0)) (name ("Ann" "Bo" "Cy"))))))
  (list (t names) (t extent) ((t column 'age) ->list) ((t column 'name) ->list)))
```
---
    (('age 'name) (3 2) (31.0 45.0 28.0) ("Ann" "Bo" "Cy"))

### a name given as a string is the same name

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '(("unit price" (2.5 4.0)) (item ("pen" "cup"))))))
  (list ((t column "unit price") ->list)
        ((t column "item") ->list)
        (same? (t column 'item) (t column "item"))))
```
---
    ((2.5 4.0) ("pen" "cup") #t)

### from csv text: a column of numbers becomes f64, any other stays strings

```x
(import x/data/table)
(let ((t (Table read 'csv "name,age,code\nida,7,a1\nbo,9.5,22\n")))
  (list (t names) (t extent)
        ((t column 'age) ->list) ((t column 'age) encoding)
        ((t column 'name) ->list)
        ((t column 'code) ->list)))
```
---
    (('name 'age 'code) (2 3) (7.0 9.5) 'f64 ("ida" "bo") ("a1" "22"))

### csv text of names alone is a table of no rows

```x
(import x/data/table)
(let ((t (Table read 'csv "name,age\n")))
  (list (t names) (t extent)))
```
---
    (('name 'age) (0 2))

### ->list answers what from takes

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((age (31.0 45.0)) (name ("Ann" "Bo"))))))
  (list (t ->list) (((Table from (t ->list)) column 'name) ->list)))
```
---
    ((('age (31.0 45.0)) ('name ("Ann" "Bo"))) ("Ann" "Bo"))

## Rows and columns

### row answers one row's values, in column order

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((age (31.0 45.0 28.0)) (name ("Ann" "Bo" "Cy"))))))
  (list (t row 0) (t row -1)))
```
---
    ((31.0 "Ann") (28.0 "Cy"))

### keys answers a table whose rows get finds by a column's value

```x
(import x/data/table)
(import x/num/float/literal)
(let ((t ((Table from '((name ("Ann" "Bo" "Ann")) (age (31.5 45.5 28.5)) (n (7.0 8.0 9.0)))) keys 'name)))
  (list (t keys) ((Table from '((a (1.5)))) keys)
        (t get "Bo") (t get "Ann") (t get "Cy") (t get 7) (t get ())
        ((t keys "age") get 45.5) ((t keys 'age) get 45.0)
        ((t keys 'n) get 8.0) ((t keys 'n) get 8.5) ((t keys 'n) get "x")))
```
---
    ('name () ("Bo" 45.5 8.0) ("Ann" 31.5 7.0) () () () ("Bo" 45.5 8.0) () ("Bo" 45.5 8.0) () ())

### a missing value is found by no get, and the rows past it are

```x
(import x/data/table)
(import x/num/float/literal)
(let ((t (Table from (list (list 'name (list "Ann" () "Cy")) (list 'age (list 31.5 () 28.5))))))
  (list ((t keys 'name) get ()) ((t keys 'name) get "Cy") ((t keys 'age) get 28.5)))
```
---
    (() ("Cy" 28.5) ("Cy" 28.5))

### the tables made of a keyed table's rows and columns keep its keys

```x
(import x/data/table)
(import x/num/float/literal)
(let ((t ((Table from '((name ("Ann" "Bo" "Cy")) (age (31.5 45.5 28.5)) (city ("Ely" "Ayr" "Ely")))) keys 'name)))
  (list ((t sort 'age) get "Cy")
        ((t filter 'age (fn (_ a) (< 30.0 a))) get "Cy")
        ((t filter 'age (fn (_ a) (< 30.0 a))) get "Bo")
        ((t select '(age name)) get "Bo") ((t select '(age)) keys)
        ((t put 'n '(1.5 2.5 3.5)) get "Bo")
        ((t derive 'half '(age) (fn (_ a) (Float / a 2.0))) keys)
        ((t remove 'city) keys) ((t remove 'name) keys)
        ((t rename 'name 'who) keys) ((t rename 'age 'years) keys)
        ((rest (first (t split 'city))) get "Cy")
        ((t aggregate 'city (list (list 'n 'age (fn (_ c) (c sum))))) keys)
        ((t join (Table from '((city ("Ely")) (pop (9.5)))) 'city) keys)))
```
---
    (("Cy" 28.5 "Ely") () ("Bo" 45.5 "Ayr") (45.5 "Bo") () ("Bo" 45.5 "Ayr" 2.5) 'name 'name () 'who 'name ("Cy" 28.5 "Ely") () ())

### keys refuses a name the table does not have, and get a table with no keys

```x
(import x/data/table)
(let ((t (Table from '((name ("Ann"))))))
  (list (guard (e (Err label e)) (t keys 'age))
        (guard (e (Err label e)) (t get "Ann"))))
```
---
    ('value 'value)

### select keeps the named columns, in the order named

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((age (31.0)) (name ("Ann")) (city ("Ely"))))))
  (let ((s (t select '(city age))))
    (list (s names) (s row 0) (t names))))
```
---
    (('city 'age) ("Ely" 31.0) ('age 'name 'city))

### filter keeps the rows a column's value passes, in every column

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((age (31.0 45.0 28.0)) (name ("Ann" "Bo" "Cy"))))))
  (let ((f (t filter 'age (fn (_ a) (< 30 a)))))
    (list (f extent) ((f column 'age) ->list) ((f column 'name) ->list)
          ((f column 'age) encoding) (t extent))))
```
---
    ((2 2) (31.0 45.0) ("Ann" "Bo") 'f64 (3 2))

### filter by a column of strings, and a filter that keeps no row

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((age (31.0 45.0 28.0)) (name ("Ann" "Bo" "Cy"))))))
  (let ((one (t filter 'name (fn (_ n) (equal? n "Bo"))))
        (none (t filter 'age (fn (_ a) (< 100 a)))))
    (list (one row 0) (none extent) ((none column 'age) encoding) ((none column 'age) ->list))))
```
---
    ((45.0 "Bo") (0 2) 'f64 ())

### sort orders the rows by a column, least first, or by a before of its own

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((age (31.0 45.0 28.0)) (name ("Ann" "Bo" "Cy"))))))
  (list (((t sort 'age) column 'name) ->list)
        (((t sort 'age (fn (_ a b) (< b a))) column 'name) ->list)
        ((t column 'name) ->list)))
```
---
    (("Cy" "Ann" "Bo") ("Bo" "Ann" "Cy") ("Ann" "Bo" "Cy"))

### rows whose values are equal keep their order

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((rank (2.0 1.0 2.0 1.0)) (name ("a" "b" "c" "d"))))))
  (((t sort 'rank) column 'name) ->list))
```
---
    ("b" "d" "a" "c")

### sort answers the same once the kernels are compiled, equal values in their order

```x
(import x/num/float/literal)
(import x/data/table) (import x/num/tensor)
(let ((t (Table from '((age (31.0 45.0 28.0 45.0 -2.5 31.0 0.0)) (name ("a" "b" "c" "d" "e" "f" "g"))
                       (n (1.0 2.0 3.0 4.0 5.0 6.0 7.0)))))
      (two (Table from '((x (2.0 1.0)))))
      (one (Table from '((x (2.0))))))
  (let ((run (fn (_) (list (((t sort 'age) column 'name) ->list) (((t sort 'age) column 'n) ->list)
                           (((t select '(n age)) sort 'age) ->list)
                           (((t sort 'age (fn (_ a b) (< b a))) column 'name) ->list)
                           ((two sort 'x) ->list) ((one sort 'x) ->list)))))
    (let ((before (run)))
      (Tensor jit!)
      (list (equal? before (run)) (first before) (List ref 3 before)))))
```
---
    (#t ("e" "g" "c" "a" "f" "b" "d") ("b" "d" "a" "f" "c" "g" "e"))

## Column arithmetic and map

### add, sub, mul and div, by a column or by a number

```x
(import x/num/float/literal)
(import x/data/table)
(let ((a (Column from '(3.0 5.0))) (b (Column from '(2.0 4.0))))
  (list ((a add b) ->list) ((a sub b) ->list) ((a mul b) ->list) ((a div b) ->list)
        ((a add 1.5) ->list) ((a mul 2.0) ->list) (a ->list)))
```
---
    ((5.0 9.0) (1.0 1.0) (6.0 20.0) (1.5 1.25) (4.5 6.5) (6.0 10.0) (3.0 5.0))

### map answers a column of what the function answers, its encoding read from them

```x
(import x/num/float/literal)
(import x/data/table)
(let ((names (Column from '("Ann" "Bo"))) (nums (Column from '(1.5 2.5))))
  (list ((names map (fn (_ s) (equal? s "Bo"))) ->list)
        ((nums map (fn (_ x) (Float * x x))) ->list)
        ((nums map (fn (_ x) (Float * x x))) encoding)
        ((nums map (fn (_ x) (< 2 x))) encoding)))
```
---
    ((#f #t) (2.25 6.25) 'f64 'any)

### arithmetic on a column of encoding any is refused

```x
(import x/num/float/literal)
(import x/data/table)
(guard (e (Err label e)) ((Column from '("Ann")) add 1.0))
```
---
    'value

## Adding and changing columns

### put adds a new column last, and replaces one where it stands

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((age (31.0 45.0)) (name ("Ann" "Bo"))))))
  (let ((added (t put 'city '("Ely" "Ayr")))
        (replaced (t put 'age '(1.0 2.0))))
    (list (added names) (added row 0)
          (replaced names) (replaced row 0)
          (t names) (t row 0))))
```
---
    (('age 'name 'city) (31.0 "Ann" "Ely") ('age 'name) (1.0 "Ann") ('age 'name) (31.0 "Ann"))

### put takes a Column, so a column worked out from others goes straight in

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((w (8.0 18.0)) (h (2.0 3.0))))))
  (((t put 'r ((t column 'w) div ((t column 'h) mul (t column 'h)))) column 'r) ->list))
```
---
    (2.0 2.0)

### derive calls a function with each row's values of the named columns

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((w (8.0 18.0)) (h (2.0 3.0)) (name ("Ann" "Bo"))))))
  (list (((t derive 'r '(w h) (fn (_ w h) (Float / w (Float * h h)))) column 'r) ->list)
        (((t derive 'big '(w) (fn (_ w) (< 10 w))) column 'big) ->list)
        ((t derive 'big '(w) (fn (_ w) (< 10 w))) names)
        (((t derive 'w '(w) (fn (_ w) (Float * w 2.0))) column 'w) ->list)))
```
---
    ((2.0 2.0) (#f #t) ('w 'h 'name 'big) (16.0 36.0))

### remove and rename

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((age (31.0)) (name ("Ann")) (city ("Ely"))))))
  (list ((t remove 'name) names) ((t remove 'name) row 0)
        ((t rename 'age 'years) names) (((t rename 'age "years") column 'years) ->list)
        (t names)))
```
---
    (('age 'city) (31.0 "Ely") ('years 'name 'city) (31.0) ('age 'name 'city))

### a column of the wrong length, an unknown name, a name taken, and derive of no columns are refused

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((age (31.0 45.0)) (name ("Ann" "Bo"))))))
  (list (guard (e (Err label e)) (t put 'city '("Ely")))
        (guard (e (Err label e)) (t remove 'height))
        (guard (e (Err label e)) (t rename 'height 'h))
        (guard (e (Err label e)) (t rename 'age 'name))
        (guard (e (Err label e)) (t derive 'x '() (fn (_) 1.0)))
        (guard (e (Err label e)) (t derive 'x '(height) (fn (_ h) h)))))
```
---
    ('value 'value 'value 'value 'value 'value)

## Parting and summarizing by a column

### split answers each distinct value with the table of its rows, in first-seen order

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((city ("Ely" "Ayr" "Ely" "Usk")) (age (31.0 45.0 28.0 60.0))))))
  (let ((parts (t split 'city)))
    (list (List map first parts)
          (List map (fn (_ p) (((rest p) column 'age) ->list)) parts)
          (List map (fn (_ p) ((rest p) names)) parts)
          (t extent))))
```
---
    (("Ely" "Ayr" "Usk") ((31.0 28.0) (45.0) (60.0)) (('city 'age) ('city 'age) ('city 'age)) (4 2))

### aggregate answers a row for each distinct value and a column for each spec

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((city ("Ely" "Ayr" "Ely" "Usk")) (age (31.0 45.0 29.0 60.0)) (pay (10.0 20.0 30.0 40.0))))))
  (let ((a (t aggregate 'city
             (list (list 'mean-age 'age (fn (_ c) (c mean)))
                   (list 'top-pay 'pay (fn (_ c) (c max)))
                   (list 'total-pay 'pay (fn (_ c) (c sum)))))))
    (list (a names) (a extent) (a ->list))))
```
---
    (('city 'mean-age 'top-pay 'total-pay) (3 4) (('city ("Ely" "Ayr" "Usk")) ('mean-age (30.0 45.0 60.0)) ('top-pay (30.0 20.0 40.0)) ('total-pay (40.0 20.0 40.0))))

### the distinct values may be numbers, and a summary may be any value

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((year (2020.0 2021.0 2020.0)) (name ("Ann" "Bo" "Cy"))))))
  (let ((a (t aggregate 'year (list (list 'names 'name (fn (_ c) (c ->list)))))))
    (list ((a column 'year) ->list) ((a column 'year) encoding) ((a column 'names) ->list))))
```
---
    ((2020.0 2021.0) 'f64 (("Ann" "Cy") ("Bo")))

### whole numbers, numbers with fractions, and values of mixed kinds all part the same way

```x
(import x/num/float/literal)
(import x/data/table)
(let ((whole (Table from '((k (3.0 1.0 3.0 2.0 1.0)) (v (1.0 2.0 3.0 4.0 5.0)))))
      (parts (Table from '((k (0.5 1.5 0.5)) (v (1.0 2.0 3.0)))))
      (mixed (Table from (list (list 'k (list "a" () "a" 2.5 ())) (list 'v '(1.0 2.0 3.0 4.0 5.0))))))
  (let ((sums (fn (_ t) ((t aggregate 'k (list (list 's 'v (fn (_ c) (c sum))))) ->list))))
    (list (sums whole) (sums parts) (sums mixed))))
```
---
    ((('k (3.0 1.0 2.0)) ('s (4.0 7.0 4.0))) (('k (0.5 1.5)) ('s (4.0 2.0))) (('k ("a" () 2.5)) ('s (4.0 7.0 4.0))))

### many distinct values come in first-seen order, each with all its rows

```x
(import x/num/float/literal)
(import x/data/table)
(let ((keys (List map (fn (_ i) (Float from (% (* i 7) 50))) (List range 0 200))))
  (let ((t (Table from (list (list 'k keys) (list 'one (List map (fn (_ i) 1.0) keys))))))
    (let ((a (t aggregate 'k (list (list 'n 'one (fn (_ c) (c sum)))))))
      (list (a extent)
            (List take 4 ((a column 'k) ->list))
            ((a column 'n) min) ((a column 'n) max) ((a column 'n) sum)))))
```
---
    ((50 2) (0.0 7.0 14.0 21.0) 4.0 4.0 200.0)

### a count of the rows with each value

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((city ("Ely" "Ayr" "Ely")) (age (31.0 45.0 28.0))))))
  (List map (fn (_ n) (= n 2))
    (((t aggregate 'city (list (list 'rows 'age (fn (_ c) (c size))))) column 'rows) ->list)))
```
---
    (#t #f)

### a reduction may be named in place of a function, and answers what the function does

```x
(import x/num/float/literal)
(import x/data/table) (import x/num/tensor)
(let ((f (Table from (list (list 'k (list 2.0 1.0 2.0 () 1.0 3.0 () 3.0))
                           (list 'v (list 1.0 4.0 () 2.0 8.0 5.0 6.0 7.0)))))
      (s (Table from (list (list 'k (list "b" "a" "b" "a" "c" "c")) (list 'v (list 3.0 1.0 2.0 9.0 4.0 4.0)))))
      (folds '((s v sum) (m v mean) (lo v min) (hi v max)))
      (stats '((var v variance) (dev v deviation) (med v median))))
  (let ((written
          (fn (_ specs)
            (List map
              (fn (_ sp)
                (list (first sp) (List ref 1 sp)
                  (let ((r (List ref 2 sp)))
                    (match ((eq? r 'sum) (fn (_ c) (c sum))) ((eq? r 'mean) (fn (_ c) (c mean)))
                           ((eq? r 'min) (fn (_ c) (c min))) ((eq? r 'max) (fn (_ c) (c max)))
                           ((eq? r 'variance) (fn (_ c) (c variance))) ((eq? r 'deviation) (fn (_ c) (c deviation)))
                           (#t (fn (_ c) (c median)))))))
              specs))))
    (let ((same? (fn (_ t specs) (equal? ((t aggregate 'k specs) write 'json) ((t aggregate 'k (written specs)) write 'json)))))
      (let ((run (fn (_) (list (same? f folds) (same? s folds) (same? s stats)))))
        (let ((before (run)))
          (Tensor jit!)
          (list before (run) ((f aggregate 'k folds) write 'json)))))))
```
---
    ((#t #t #t) (#t #t #t) "[[\"k\",[2.0,1.0,null,3.0]],[\"s\",[null,12.0,8.0,12.0]],[\"m\",[null,6.0,4.0,6.0]],[\"lo\",[null,4.0,2.0,5.0]],[\"hi\",[null,8.0,6.0,7.0]]]")

### specs named and written as functions stand together over a text key, in their order

```x
(import x/num/float/literal)
(import x/data/table) (import x/num/tensor)
(let ((t (Table from (list (list 'k (list "b" "a" "b" () "a" "b")) (list 'v (list 3.0 1.0 2.0 9.0 4.0 4.0)))))
      (specs (list '(s v sum) '(m v median) (list 'hi 'v (fn (_ c) (c max))) '(lo v min))))
  (Tensor jit!)
  (list ((t aggregate 'k specs) write 'json)
        (List map (fn (_ g) (((rest g) column 'v) ->list)) (t split 'k))))
```
---
    ("[[\"k\",[\"b\",\"a\",null]],[\"s\",[9.0,5.0,9.0]],[\"m\",[3.0,2.5,9.0]],[\"hi\",[4.0,4.0,9.0]],[\"lo\",[2.0,1.0,9.0]]]" ((3.0 2.0 4.0) (1.0 4.0) (9.0)))

### a name that is not a reduction is refused

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((city ("Ely" "Ayr")) (age (31.0 45.0))))))
  (guard (e (Err label e)) (t aggregate 'city '((x age oldest)))))
```
---
    'value

### no specs answers the distinct values alone, and a table of no rows answers none

```x
(import x/data/table)
(let ((t (Table from '((city ("Ely" "Ayr" "Ely"))))) (none (Table read 'csv "city,age\n")))
  (list ((t aggregate 'city ()) ->list)
        (none split 'city)
        ((none aggregate 'city (list (list 'mean-age 'age (fn (_ c) (c mean))))) extent)))
```
---
    ((('city ("Ely" "Ayr"))) () (0 2))

### a column the table does not have is refused, as the one parted by or as a source

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((city ("Ely" "Ayr")) (age (31.0 45.0))))))
  (list (guard (e (Err label e)) (t split 'height))
        (guard (e (Err label e)) (t aggregate 'height ()))
        (guard (e (Err label e)) (t aggregate 'city (list (list 'm 'height (fn (_ c) (c mean))))))
        (guard (e (Err label e)) (t aggregate 'city (list (list 'city 'age (fn (_ c) (c mean))))))))
```
---
    ('value 'value 'value 'value)

### split and aggregate answer the same once the kernels are compiled

```x
(import x/num/float/literal)
(import x/data/table) (import x/num/tensor)
(let ((t (Table from '((k (2.5 1.0 2.5 -3.0 1.0 2.5 0.25)) (name ("a" "b" "c" "d" "e" "f" "g"))
                       (n (1.0 2.0 3.0 4.0 5.0 6.0 7.0)))))
      (one (Table from '((k (4.0)) (n (9.0))))))
  (let ((run (fn (_) (list (List map (fn (_ c) (list (first c) ((rest c) ->list))) (t split 'k))
                           (List map (fn (_ c) (list (first c) ((rest c) ->list))) ((t select '(k n)) split 'k))
                           ((t aggregate 'k (list (list 'total 'n (fn (_ c) (c sum)))
                                                  (list 'first-name 'name (fn (_ c) (first (c ->list)))))) ->list)
                           (List map first (t split 'name))
                           ((one aggregate 'k (list (list 'total 'n (fn (_ c) (c sum))))) ->list)))))
    (let ((before (run)))
      (Tensor jit!)
      (list (equal? before (run)) (List ref 2 before)))))
```
---
    (#t (('k (2.5 1.0 -3.0 0.25)) ('total (10.0 7.0 4.0 7.0)) ('first-name ("a" "b" "d" "g"))))

## Masks

### a column's comparisons answer masks, columns of 1.0 and 0.0

```x
(import x/num/float/literal)
(import x/data/table)
(let ((c (Column from '(1.5 2.5 4.0))))
  (list (List map (fn (_ m) (m ->list))
          (list (c less 2.5) (c greater 2.5) (c at-most 2.5) (c at-least 2.5) (c equal 2.5) (c differ 2.5)
                (c less (Column from '(2.0 2.0 5.0)))))
        ((c less 2.5) encoding)))
```
---
    (((1.0 0.0 0.0) (0.0 0.0 1.0) (1.0 1.0 0.0) (0.0 1.0 1.0) (0.0 1.0 0.0) (1.0 0.0 1.0) (1.0 0.0 1.0)) 'f64)

### a column of encoding any answers equal and differ, against a value or a column

```x
(import x/data/table)
(let ((c (Column from '("Ann" "Bo" "Cy"))))
  (list ((c equal "Bo") ->list) ((c differ "Bo") ->list) ((c equal (Column from '("Ann" "Bo" "Di"))) ->list)))
```
---
    ((0.0 1.0 0.0) (1.0 0.0 1.0) (1.0 1.0 0.0))

### filter keeps the rows where a mask is not 0; mul is both masks, max either, and sum the count

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((age (31.0 45.0 28.0 52.0)) (name ("Ann" "Bo" "Cy" "Di")) (height (1.5 1.75 1.5 2.0))))))
  (let ((age (t column 'age)) (height (t column 'height))
        (names (fn (_ t) ((t column 'name) ->list))))
    (list (names (t filter (age greater 30)))
          (names (t filter ((age greater 30) mul (height less 2))))
          (names (t filter ((age less 30) max (height equal 2))))
          (names (t filter ((t column 'name) equal "Bo")))
          (names (t filter ((age greater 30) tensor)))
          ((t filter (age greater 99)) extent)
          ((age greater 30) sum))))
```
---
    (("Ann" "Bo" "Di") ("Ann" "Bo") ("Cy" "Di") ("Bo") ("Ann" "Bo" "Di") (0 3) 3.0)

### a mask keeps the rows a function keeps, before and once the kernels are compiled

```x
(import x/num/float/literal)
(import x/data/table) (import x/num/tensor)
(let ((t (Table from '((k (2.5 1.0 2.5 -3.0 1.0 2.5 0.25)) (name ("a" "b" "c" "d" "e" "f" "g"))))))
  (let ((run (fn (_) ((t filter ((t column 'k) at-least 1)) ->list)))
        (by-function ((t filter 'k (fn (_ k) (not (< k 1)))) ->list)))
    (let ((before (run)))
      (Tensor jit!)
      (list (equal? before by-function) (equal? before (run)) (((t filter ((t column 'k) at-least 1)) column 'name) ->list)))))
```
---
    (#t #t ("a" "b" "c" "e" "f"))

### an order on a column of encoding any, a mask of another size, and a mask that is neither a Column nor a Tensor are refused

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((age (31.0 45.0)) (name ("Ann" "Bo"))))))
  (list (guard (e (Err label e)) ((t column 'name) less "Bo"))
        (guard (e (Err label e)) ((t column 'name) equal (Column from '("Ann"))))
        (guard (e (Err label e)) (t filter ((Column from '(1.0 2.0 3.0)) greater 1)))
        (guard (e (Err label e)) (t filter 'age))))
```
---
    ('value 'value 'value 'type)

## Missing values

### an empty csv field is missing: a NaN among numbers, nil among strings

```x
(import x/data/table)
(let ((t (Table read 'csv "name,age\nida,7\n,\ncy,9\n")))
  (list ((t column 'age) encoding) (((t column 'age) missing) ->list)
        ((t column 'name) ->list) (((t column 'name) present) ->list)))
```
---
    ('f64 (0.0 1.0 0.0) ("ida" () "cy") (1.0 0.0 1.0))

### a nil among numbers is missing, and a list with no number stays as it is

```x
(import x/data/table)
(list ((Column from (list 1 () 3)) encoding)
      (((Column from (list 1 () 3)) present) ->list)
      ((Column from (list () ())) encoding)
      ((Column from (list "a" () "c")) ->list)
      (((Column from '(1.5 2.5)) missing) ->list))
```
---
    ('f64 (1.0 0.0 1.0) 'any ("a" () "c") (0.0 0.0))

### the statistics answer a NaN for a missing number; filter by present leaves the row out

```x
(import x/data/table) (import x/num/float)
(let ((t (Table read 'csv "name,age\nida,7\nbo,\ncy,9\n")))
  (let ((age (t column 'age)) (kept (t filter ((t column 'age) present))))
    (list (List map (fn (_ x) (Float nan? x)) (list (age sum) (age mean) (age min) (age max) (age median)))
          ((kept column 'name) ->list) ((kept column 'age) mean) ((age missing) sum))))
```
---
    ((#t #t #t #t #t) ("ida" "cy") 8.0 1.0)

### fill-missing puts a value where one is missing and leaves the rest

```x
(import x/data/table)
(let ((c (Column from (list 1.5 () 4.0))))
  (list ((c fill-missing 0.5) ->list) ((c fill-missing 0.5) sum)
        (((Column from (list "a" () "c")) fill-missing "?") ->list)
        (((Column from '(1.5 2.5)) fill-missing 9.0) ->list)
        (guard (e (Err label e)) (c fill-missing "none"))))
```
---
    ((1.5 0.5 4.0) 6.0 ("a" "?" "c") (1.5 2.5) 'type)

### missing values read the same once the kernels are compiled

```x
(import x/data/table) (import x/num/tensor) (import x/num/float)
(let ((c (Column from (list 2.5 () 1.0 () 4.0))))
  (let ((run (fn (_) (list ((c missing) ->list) ((c present) ->list) ((c fill-missing 0.0) ->list)
                           (Float nan? (c min)) (Float nan? (c max))))))
    (let ((before (run)))
      (Tensor jit!)
      (list (equal? before (run)) before))))
```
---
    (#t ((0.0 1.0 0.0 1.0 0.0) (1.0 0.0 1.0 0.0 1.0) (2.5 0.0 1.0 0.0 4.0) #t #t))

### sort puts the rows with a missing value last, in their own order

```x
(import x/data/table)
(let ((t (Table from (list (list 'k (list 2 () 1 2 () 3)) (list 'name (list "a" "b" "c" "d" "e" "f")))))
      (s (Table from (list (list 'k (list "ccc" () "a" "bb" ())) (list 'n (list 1 2 3 4 5))))))
  (list (((t sort 'k) column 'name) ->list)
        (((t sort 'k (fn (_ a b) (< b a))) column 'name) ->list)
        (((s sort 'k (fn (_ a b) (< (Str8 length a) (Str8 length b)))) column 'k) ->list)))
```
---
    (("c" "a" "d" "f" "b" "e") ("f" "a" "d" "c" "b" "e") ("a" "bb" "ccc" () ()))

### split and aggregate make one category of the rows with a missing value

```x
(import x/data/table) (import x/num/float) (import x/num/tensor)
(let ((t (Table from (list (list 'k (list 2 () 1 2 () 3)) (list 'name (list "a" "b" "c" "d" "e" "f")))))
      (s (Table from (list (list 'k (list "x" () "y" "x" ())) (list 'name (list "a" "b" "c" "d" "e")))))
      (gone (Table from (list (list 'k (list () ())) (list 'name (list "a" "b")))))
      (key (fn (_ k) (if (Float nan? k) 'missing k)))
      (names (list (list 'names 'name (fn (_ c) (c ->list))))))
  (let ((parts (fn (_ t) (List map (fn (_ p) (list (key (first p)) (((rest p) column 'name) ->list))) (t split 'k))))
        (rows (fn (_ t) (let ((a (t aggregate 'k names))) (list (((a column 'k) missing) ->list) ((a column 'names) ->list))))))
    (let ((run (fn (_) (list (parts t) (rows t) (parts s) (rows s) (parts gone)))))
      (let ((before (run)))
        (Tensor jit!)
        (list (equal? before (run)) before)))))
```
---
    (#t (((2.0 ("a" "d")) ('missing ("b" "e")) (1.0 ("c")) (3.0 ("f"))) ((0.0 1.0 0.0 0.0) (("a" "d") ("b" "e") ("c") ("f"))) (("x" ("a" "d")) (() ("b" "e")) ("y" ("c"))) ((0.0 1.0 0.0) (("a" "d") ("b" "e") ("c"))) ((() ("a" "b")))))

## Joining two tables

### join pairs each row with the rows of the other that share its value

```x
(import x/num/float/literal)
(import x/data/table)
(let ((a (Table from '((city ("Ely" "Ayr" "Ely" "Usk")) (age (31.0 45.0 28.0 52.0)))))
      (b (Table from '((city ("Ayr" "Ely" "Oban")) (pop (46.0 20.0 8.0))))))
  (list ((a join b 'city) ->list) ((a join b "city") names)
        ((a join (Table from '((city ("Oban")) (pop (8.0)))) 'city) extent)))
```
---
    ((('city ("Ely" "Ayr" "Ely")) ('age (31.0 45.0 28.0)) ('pop (20.0 46.0 20.0))) ('city 'age 'pop) (0 3))

### left keeps every row of self, and full every row of both, with missing values where there is no partner

```x
(import x/num/float/literal)
(import x/data/table)
(let ((a (Table from '((city ("Ely" "Ayr" "Ely" "Usk")) (age (31.0 45.0 28.0 52.0)))))
      (b (Table from '((city ("Ayr" "Ely" "Oban")) (pop (46.0 20.0 8.0))))))
  (let ((left (a join b 'city 'left)) (full (a join b 'city 'full)))
    (list ((left column 'city) ->list) (((left column 'pop) missing) ->list) ((left column 'age) ->list)
          ((full column 'city) ->list) (((full column 'age) missing) ->list) (((full column 'pop) missing) ->list)
          (((full column 'pop) fill-missing 0.0) ->list))))
```
---
    (("Ely" "Ayr" "Ely" "Usk") (0.0 0.0 0.0 1.0) (31.0 45.0 28.0 52.0) ("Ely" "Ayr" "Ely" "Usk" "Oban") (0.0 0.0 0.0 0.0 1.0) (0.0 0.0 0.0 1.0 0.0) (20.0 46.0 20.0 0.0 8.0))

### a row is paired with every partner it has, in self's order and then the other's

```x
(import x/data/table)
(let ((a (Table from '((k ("x" "y" "x")) (v ("1" "2" "3")))))
      (b (Table from '((k ("x" "z" "x")) (w ("a" "b" "c"))))))
  (let ((j (a join b 'k)))
    (list ((j column 'v) ->list) ((j column 'w) ->list))))
```
---
    (("1" "1" "3" "3") ("a" "c" "a" "c"))

### a missing text value has no partner either

```x
(import x/data/table)
(let ((a (Table from (list (list 'k (list "x" () "y" "x")) (list 'v (list "1" "2" "3" "4")))))
      (b (Table from (list (list 'k (list () "x" "z")) (list 'w (list "a" "b" "c"))))))
  (let ((full (a join b 'k 'full)))
    (list (((a join b 'k) column 'v) ->list) ((full column 'k) ->list) ((full column 'w) ->list))))
```
---
    (("1" "4") ("x" () "y" "x" () "z") ("b" () () "b" "a" "c"))

### join answers the same once the kernels are compiled

```x
(import x/num/float/literal)
(import x/data/table) (import x/num/tensor)
(let ((a (Table from (list (list 'k (list 2.0 1.0 () 2.0 5.0)) (list 'c (list "x" "y" "x" "z" "y"))
                           (list 'v (list 1.0 2.0 3.0 4.0 5.0)))))
      (b (Table from (list (list 'k (list 2.0 7.0 () 1.0 2.0)) (list 'c (list "x" "q" "x" "y" "z"))
                           (list 'w (list "p" "q" "r" "s" "t")))))
      (c (Table from '((k (3.0 1.0 3.0)) (v (1.0 2.0 3.0)))))
      (d (Table from '((k (3.0 3.0 4.0)) (w (5.0 6.0 7.0)))))
      (none (Table from '((k (9.0 8.0)) (w (5.0 6.0))))))
  (let ((run (fn (_)
               (List map (fn (_ t) (t write 'json))
                 (list (c join d 'k) (c join d 'k 'left) (c join d 'k 'full) (c join none 'k) (c join none 'k 'full)
                       (a join (b select '(k w)) 'k 'full) ((a select '(c v)) join (b select '(c w)) 'c 'left)
                       (a join b '(k c)) (a join b '(k c) 'full))))))
    (let ((before (run)))
      (Tensor jit!)
      (let ((after (run)))
        (list (equal? before after) (List ref 2 after) (List ref 8 after))))))
```
---
    (#t "[[\"k\",[3.0,3.0,1.0,3.0,3.0,4.0]],[\"v\",[1.0,1.0,2.0,3.0,3.0,null]],[\"w\",[5.0,6.0,null,5.0,6.0,7.0]]]" "[[\"k\",[2.0,1.0,null,2.0,5.0,7.0,null]],[\"c\",[\"x\",\"y\",\"x\",\"z\",\"y\",\"q\",\"x\"]],[\"v\",[1.0,2.0,3.0,4.0,5.0,null,null]],[\"w\",[\"p\",\"s\",null,\"t\",null,\"q\",\"r\"]]]")

### a list of names matches by every one of them

```x
(import x/num/float/literal)
(import x/data/table)
(let ((a (Table from '((city ("Ely" "Ely" "Ayr")) (year (1.0 2.0 1.0)) (n ("p" "q" "r")))))
      (b (Table from '((year (2.0 1.0 3.0)) (city ("Ely" "Ayr" "Ely")) (m ("u" "v" "w"))))))
  (let ((j (a join b '(city year))) (full (a join b '(city year) 'full)))
    (list (j names) ((j column 'n) ->list) ((j column 'm) ->list)
          ((full column 'city) ->list) ((full column 'year) ->list) ((full column 'm) ->list))))
```
---
    (('city 'year 'n 'm) ("q" "r") ("u" "v") ("Ely" "Ely" "Ayr" "Ely") (1.0 2.0 1.0 3.0) (() "u" "v" "w"))

### a missing value has no partner, and whole numbers match whatever their encoding

```x
(import x/num/float/literal)
(import x/data/table)
(let ((a (Table from (list (list 'k (list 1.0 () 2.0)) (list 'x (list "a" "b" "c")))))
      (b (Table from (list (list 'k (list () 1.0)) (list 'y (list "p" "q")))))
      (whole (Table from (list (list 'k (list 2 3)) (list 'z (list "two" "three"))))))
  (let ((full (a join b 'k 'full)))
    (list (((a join b 'k) column 'x) ->list) (((a join b 'k) column 'y) ->list)
          ((full column 'x) ->list) ((full column 'y) ->list) (((full column 'k) missing) ->list)
          (((a join whole 'k) column 'z) ->list))))
```
---
    (("a") ("q") ("a" "b" "c" ()) ("q" () () "p") (0.0 1.0 0.0 1.0) ("two"))

### a name in both tables, a column neither has, a keep that is neither word, and no name to match by are refused

```x
(import x/num/float/literal)
(import x/data/table)
(let ((a (Table from '((city ("Ely")) (age (31.0)))))
      (b (Table from '((city ("Ely")) (age (9.0))))))
  (list (guard (e (Err label e)) (a join b 'city))
        (guard (e (Err label e)) (a join b 'height))
        (guard (e (Err label e)) ((a select '(city)) join b 'city 'right))
        (guard (e (Err label e)) (a join b ()))))
```
---
    ('value 'value 'value 'value)

## Reading and writing text

### write answers csv text, and read reads it back

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((name ("Ann" "Bo")) (age (31.0 45.5))))))
  (list (t write 'csv) ((Table read 'csv (t write 'csv)) ->list) (Table formats)))
```
---
    ("name,age\nAnn,31.0\nBo,45.5\n" (('name ("Ann" "Bo")) ('age (31.0 45.5))) ('csv 'json))

### a missing value is an empty field, and a field is quoted where it must be

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from (list (list 'name (list "Ann" () "C, \"D\"")) (list 'age (list 31.0 () 28.5))))))
  (let ((text (t write 'csv)))
    (let ((back (Table read 'csv text)))
      (list text (equal? text (back write 'csv))
            (((back column 'name) missing) ->list) (((back column 'age) missing) ->list)
            ((back column 'name) ref 2)))))
```
---
    ("name,age\nAnn,31.0\n,\n\"C, \"\"D\"\"\",28.5\n" #t (0.0 1.0 0.0) (0.0 1.0 0.0) "C, \"D\"")

### another separator, a tab among them, and a format named by a string

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((name ("Ann" "B|o")) (age (31.0 45.5))))))
  (let ((tabbed (t write "csv" "\t")))
    (list (t write 'csv "|")
          ((Table read "csv" (t write 'csv "|") "|") ->list)
          ((Table read 'csv tabbed "\t") ->list)
          (List length ((Table read 'csv tabbed) names)))))
```
---
    ("name|age\nAnn|31.0\n\"B|o\"|45.5\n" (('name ("Ann" "B|o")) ('age (31.0 45.5))) (('name ("Ann" "B|o")) ('age (31.0 45.5))) 1)

### a missing number reads back missing, and a table of no rows writes its names

```x
(import x/num/float/literal)
(import x/data/table)
(list ((Table read 'csv "name,age\nida,7\nbo,\n") write 'csv)
      ((Table read 'csv "a,b\n") write 'csv))
```
---
    ("name,age\nida,7.0\nbo,\n" "a,b\n")


### write answers json text, an array of columns, and read reads it back

```x
(import x/data/table)
(import x/num/float/literal)
(let ((text ((Table from '((name ("Ann" "Bo")) (age (31.5 45.0)))) write 'json)))
  (list text ((Table read "json" text) ->list)))
```
---
    ("[[\"name\",[\"Ann\",\"Bo\"]],[\"age\",[31.5,45.0]]]" (('name ("Ann" "Bo")) ('age (31.5 45.0))))

### json writes a missing value as null and reads a null as missing

```x
(import x/data/table)
(import x/num/float/literal)
(let ((text ((Table from (list (list 'name (list "Ann" ())) (list 'age (list () 45.5)))) write 'json)))
  (let ((back (Table read 'json text)))
    (list text ((back column 'name) ->list) (((back column 'age) missing) ->list))))
```
---
    ("[[\"name\",[\"Ann\",null]],[\"age\",[null,45.5]]]" ("Ann" ()) (1.0 0.0))

### json reads an array of objects, a row each, its columns in the order of their names

```x
(import x/data/table)
(let ((t (Table read 'json "[{\"name\":\"ida\",\"age\":7.5},{\"city\":\"Oslo\",\"name\":\"bo\"}]")))
  (list (t names) ((t column 'name) ->list) ((t column 'city) ->list) (((t column 'age) missing) ->list)))
```
---
    (('age 'city 'name) ("ida" "bo") (() "Oslo") (0.0 1.0))

### json refuses text that is neither an array of columns nor one of objects

```x
(import x/data/table)
(list (guard (e (Err label e)) (Table read 'json "{\"a\":[1.5]}"))
      (guard (e (Err label e)) (Table read 'json "[[\"a\",2.5]]"))
      ((Table read 'json "[]") names)
      (Table formats))
```
---
    ('value 'value () ('csv 'json))

### a format the table does not know, and one that is no name, are refused

```x
(import x/data/table)
(let ((t (Table from '((name ("Ann"))))))
  (list (guard (e (Err label e)) (Table read 'parquet "x"))
        (guard (e (Err label e)) (Table read 7 "x"))
        (guard (e (Err label e)) (t write 'parquet))
        (guard (e (Err label e)) (Table read 'csv ""))))
```
---
    ('value 'value 'value 'value)

## Handing a table to a model

### matrix answers the named columns as an f64 Matrix, a row for each row

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((a (1.0 2.0 3.0)) (b (4.0 5.0 6.0)) (name ("x" "y" "z"))))))
  (list ((t matrix '(b a)) ->list) ((t matrix '(a)) extent)))
```
---
    (((4.0 1.0) (5.0 2.0) (6.0 3.0)) (3 1))

### a table's columns fit a linear model

```x
(import x/data/table) (import x/num/model)
(let ((t (Table read 'csv "height,age,weight\n1,0,3\n0,1,4\n1,1,6\n2,1,8\n")))
  (let ((f ((Model linear) fit (t matrix '(height age)) (t column 'weight))))
    (list (f intercept) ((f coefficients) ->list))))
```
---
    (1.0 (2.0 3.0))

## Refusals

### columns of different lengths, a name twice, an unknown name, a bad name, text columns as a matrix, and a ragged csv row

```x
(import x/num/float/literal)
(import x/data/table)
(let ((t (Table from '((age (31.0)) (name ("Ann"))))))
  (list (guard (e (Err label e)) (Table from '((a (1.0 2.0)) (b (1.0)))))
        (guard (e (Err label e)) (Table from '((a (1.0)) (a (2.0)))))
        (guard (e (Err label e)) (t column 'height))
        (guard (e (Err label e)) (t column 7))
        (guard (e (Err label e)) (t matrix '(name)))
        (guard (e (Err label e)) (Table read 'csv "a,b\n1\n"))))
```
---
    ('value 'value 'value 'value 'value 'value)

## Other names

### other libraries' words find the table and its sort

```x
(import x/data/table)
(list ((Doc entry 'Table) known-as) ((Doc entry 'Table/sort) known-as)
      ((Doc entry 'Table/derive) known-as) ((Doc entry 'Table/put) known-as))
```
---
    (("DataFrame" "data frame") ("arrange" "order by") ("mutate" "transform") ("assign" "with column"))

### a column's comparisons carry the short names other libraries use

```x
(import x/data/table)
(List map (fn (_ n) ((Doc entry n) known-as))
  '(Column/less Column/greater Column/at-most Column/at-least Column/equal Column/differ))
```
---
    (("lt" "less than") ("gt" "greater than") ("le" "lte" "less than or equal") ("ge" "gte" "greater than or equal") ("eq" "equal to") ("ne" "neq" "not equal"))
