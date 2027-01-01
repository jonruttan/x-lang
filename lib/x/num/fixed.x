; fixed.x -- fixed-point arithmetic on plain integers, the same on any word.
;
; A fixed-point value is an integer holding a number times 2^K: K is its
; fraction bits, stated by the caller at each call, so a value is a word
; and nothing is allocated for it.  Operands and answers are 32-bit signed
; values; what lies between them is exact to 64 bits.  An 8-byte word holds
; that in one word and uses the integer doors as they are.  A 4-byte word
; cannot, and works in 16-bit limbs.  Both give the same answers.
;
; The reader literal for the values, 0.75q16, is x/num/fixed/literal's.
;
; @copyright 2026 Jon Ruttan
; @license MIT No Attribution (MIT-0)

(module x/num/fixed)
(import x/core/doors char->int int% int& int* int+ int- int/ int< int= int<< int>> int| str-byte-len str-byte-ref type-make)

(def %wide (int< 4 %word-size))
; the low 32 bits: every bit of a 4-byte word
(def %m32 0xFFFFFFFF)

; 32 bits shifted right N places, 1 to 31, zeros in from the top: x/num/u32's
; u32-srl, kept here so a 4-byte word does not load bigint for it
(def %srl
  (if %wide int>>
    (fn (_ x n) (int& (int>> x n) (int- (int<< 1 (int- 32 n)) 1)))))

(def %neg? (fn (_ a) (int< a 0)))
(def %abs (fn (_ a) (if (int< a 0) (int- 0 a) a)))
(def %lo16 (fn (_ p) (int& p 65535)))
(def %hi16 (fn (_ p) (int& (int>> p 16) 65535)))
; R at least D, both 32 bits unsigned, D under 2^31
(def %ge? (fn (_ r d) (if (int< (int& r %m32) 0) #t (if (int< (int& r %m32) d) #f #t))))

; --- 64 bits as two words of 32 ------------------------------------------
;
; A magnitude up to 2^64 is HI and LO, each 32 bits as u32-bits holds them.

; HI:LO shifted right K places, 0 to 32: its low 32 bits.
(def %shr
  (fn (_ hi lo k)
    (match
      ((int= k 0) lo)
      ((int= k 32) hi)
      (#t (int& (int| (%srl lo k) (int<< hi (int- 32 k))) %m32)))))

; The magnitude HI:LO divided by D, 1 to 2^31 - 1: the quotient's low 32
; bits, one bit a turn from the top.  ROUND adds one when twice the
; remainder reaches D.
(def %div-go
  (fn (self i hi lo d rem q round)
    (if (int< i 0)
      (if (if round (%ge? (int<< rem 1) d) #f) (int& (int+ q 1) %m32) q)
      ((fn (_ r)
         (if (%ge? r d)
           (self (int- i 1) hi lo d (int& (int- r d) %m32) (int& (int| (int<< q 1) 1) %m32) round)
           (self (int- i 1) hi lo d r (int& (int<< q 1) %m32) round)))
       (int| (int<< rem 1)
             (int& (if (int< i 32) (int>> lo i) (int>> hi (int- i 32))) 1))))))
(def %div (fn (_ hi lo d round) (%div-go 63 hi lo d 0 0 round)))

; A magnitude with its sign put back.
(def %signed (fn (_ neg m) (if neg (int- 0 m) m)))

; --- The 4-byte word's arithmetic, in limbs ---------------------------------
;
; |A| times |B| is four 16-bit limbs, R0 the lowest, summed so that no sum
; passes 2^18.  A negative product is shifted as its floor: 2^K - 1 goes
; onto the magnitude first, in limbs M0 and M1.
(def %mul-shift
  (fn (_ neg r0 r1 r2 r3 k)
    (def m0 (if neg (if (int< k 16) (int- (int<< 1 k) 1) 65535) 0))
    (def m1 (if neg (if (int< 16 k) (int- (int<< 1 (int- k 16)) 1) 0) 0))
    (def s0 (int+ r0 m0))
    (def s1 (int+ (int+ r1 m1) (int>> s0 16)))
    (def s2 (int+ r2 (int>> s1 16)))
    (def s3 (int+ r3 (int>> s2 16)))
    (%signed neg
      (%shr (int| (int<< (%lo16 s3) 16) (%lo16 s2))
            (int| (int<< (%lo16 s1) 16) (%lo16 s0))
            k))))

; The limbs of |A| times |B|, handed to THEN with what follows them.
(def %mul-limbs
  (fn (_ ua ub then neg x)
    (def p0 (int* (%lo16 ua) (%lo16 ub)))
    (def p1 (int* (%lo16 ua) (%hi16 ub)))
    (def p2 (int* (%hi16 ua) (%lo16 ub)))
    (def p3 (int* (%hi16 ua) (%hi16 ub)))
    (def t1 (int+ (int+ (%hi16 p0) (%lo16 p1)) (%lo16 p2)))
    (def t2 (int+ (int+ (int+ (int>> t1 16) (%hi16 p1)) (%hi16 p2)) (%lo16 p3)))
    (then neg (%lo16 p0) (%lo16 t1) (%lo16 t2) (int+ (int>> t2 16) (%hi16 p3)) x)))

(def %narrow*
  (fn (_ a b k)
    (%mul-limbs (%abs a) (%abs b) %mul-shift (if (eq? (%neg? a) (%neg? b)) #f #t) k)))

(def %narrow/
  (fn (_ a b k)
    (def ua (%abs a))
    (%signed (if (eq? (%neg? a) (%neg? b)) #f #t)
      (%div (if (int= k 0) 0 (if (int= k 32) (int& ua %m32) (%srl (int& ua %m32) (int- 32 k))))
            (if (int= k 32) 0 (int& (int<< ua k) %m32))
            (%abs b) #f))))

(def %mul-div
  (fn (_ neg r0 r1 r2 r3 uc)
    (%signed neg
      (%div (int| (int<< r3 16) r2) (int| (int<< r1 16) r0) uc #f))))
(def %narrow*/
  (fn (_ a b c)
    (%mul-limbs (%abs a) (%abs b) %mul-div
      (if (eq? (if (eq? (%neg? a) (%neg? b)) #f #t) (%neg? c)) #f #t)
      (%abs c))))

(def %narrow-ratio
  (fn (_ n d k)
    (def un (%abs n))
    (%signed (if (eq? (%neg? n) (%neg? d)) #f #t)
      (%div (if (int= k 0) 0 (if (int= k 32) (int& un %m32) (%srl (int& un %m32) (int- 32 k))))
            (if (int= k 32) 0 (int& (int<< un k) %m32))
            (%abs d) #t))))

; --- The 8-byte word's arithmetic: the doors ---------------------------------

(def %wide* (fn (_ a b k) (int>> (int* a b) k)))
(def %wide/ (fn (_ a b k) (int/ (int<< a k) b)))
(def %wide*/ (fn (_ a b c) (int/ (int* a b) c)))
(def %wide-ratio
  (fn (_ n d k)
    (def top (int<< (%abs n) k))
    (def ud (%abs d))
    (%signed (if (eq? (%neg? n) (%neg? d)) #f #t)
      (int+ (int/ top ud) (if (int< (int<< (int% top ud) 1) ud) 0 1)))))

; --- Roots ------------------------------------------------------------------
;
; The root of V at K fraction bits is the largest R with R^2 at most V * 2^K,
; found a bit at a time from bit 30 down: a bit stays when the square it
; makes is not past the operand.  Only the square test differs between the
; words.  The 8-byte word squares in one word: R is under 2^31, so R^2 is
; under 2^62.  The 4-byte word squares in 16-bit limbs (the product's limbs
; from %mul-limbs) and compares limb by limb from the top, every limb under
; 2^16, so no compare meets a sign.

; V * 2^K as four 16-bit limbs, lowest first.
(def %shifted-limbs
  (fn (_ v k)
    (def hi (if (int= k 0) 0 (if (int= k 32) (int& v %m32) (%srl (int& v %m32) (int- 32 k)))))
    (def lo (if (int= k 32) 0 (int& (int<< v k) %m32)))
    (list (%lo16 lo) (%hi16 lo) (%lo16 hi) (%hi16 hi))))

; Limbs A at most limbs B, both lowest first: from the top down.
(def %limbs<=
  (fn (_ a b)
    (def go
      (fn (self a b)
        (if (null? a) #t
          (if (int< (first a) (first b)) #t
            (if (int< (first b) (first a)) #f (self (rest a) (rest b)))))))
    (go (List reverse a) (List reverse b))))

(def %root-go
  (fn (self bit r fits?)
    (if (int< bit 0) r
      ((fn (_ t) (self (int- bit 1) (if (fits? t) t r) fits?))
       (int| r (int<< 1 bit))))))

(def %wide-sqrt
  (fn (_ v k)
    (def n (int<< v k))
    (%root-go 30 0 (fn (_ t) (if (int< n (int* t t)) #f #t)))))

(def %narrow-sqrt
  (fn (_ v k)
    (def n (%shifted-limbs v k))
    (%root-go 30 0
      (fn (_ t) (%mul-limbs t t (fn (_ neg r0 r1 r2 r3 x) (%limbs<= (list r0 r1 r2 r3) x)) #f n)))))

; --- Angles -------------------------------------------------------------------
;
; atan2 by CORDIC, in vectoring mode, on shifts and adds alone, so the two
; words give one answer without limbs.  The point is turned a quarter turn
; into the right half-plane if it lies left of the axis, then scaled, by a
; power of two, until its larger coordinate is from 2^28 up to 2^29: the
; turns that follow grow it by about 1.647, and it stays under 2^31.  Each
; of 29 turns, I from 0, rotates it by atan(2^-I) toward the axis, the way
; that brings Y toward zero (Y at or above zero turns it clockwise), and
; adds the angle to the sum.  The angles are radians times 2^29, written out
; here so that a port has the same table: each the nearest integer to
; atan(2^-I) * 2^29.  The sum, radians times 2^29, is rounded to K bits.
(def %atan-table
  (list 421657428 248918915 131521918 66762579 33510843 16771758 8387925 4194219 2097141
        1048575 524288 262144 131072 65536 32768 16384 8192 4096 2048 1024 512 256 128 64
        32 16 8 4 2))
; pi and pi/2 times 2^29, rounded to the nearest
(def %pi29 1686629713)
(def %half-pi29 843314857)

(def %scale-go
  (fn (self x y)
    (def m (if (int< (%abs x) (%abs y)) (%abs y) (%abs x)))
    (match ((int< m 268435456) (self (int<< x 1) (int<< y 1)))
           ((int< m 536870912) (pair x y))
           (#t (self (int>> x 1) (int>> y 1))))))

(def %cordic-go
  (fn (self x y z i table)
    (if (null? table) z
      (if (int< y 0)
        (self (int- x (int>> y i)) (int+ y (int>> x i)) (int- z (first table)) (int+ i 1) (rest table))
        (self (int+ x (int>> y i)) (int- y (int>> x i)) (int+ z (first table)) (int+ i 1) (rest table))))))

(def %atan2-29
  (fn (_ y x)
    (if (if (int= x 0) (int= y 0) #f) 0
      ((fn (_ start)
         ((fn (_ p) (%cordic-go (first p) (rest p) (first start) 0 %atan-table))
          (%scale-go (first (rest start)) (rest (rest start)))))
       (match ((not (int< x 0)) (pair 0 (pair x y)))
              ((int< y 0) (pair (int- 0 %half-pi29) (pair (int- 0 y) x)))
              (#t (pair %half-pi29 (pair y (int- 0 x)))))))))

; --- The surface ----------------------------------------------------------

(doc (def fixed-sqrt
  (fn (_ v k)
    (if (int< v 0) (Err raise 'value "fixed-sqrt: no real root of a negative" v)
      ((if %wide %wide-sqrt %narrow-sqrt) v k))))
  (param v INTEGER "A fixed-point value, 32 bits, at or above zero")
  (param k INTEGER "Its fraction bits, 0 to 32; the root has as many")
  (returns INTEGER "The root of v at k fraction bits, rounded down: the largest
                    r with r^2 at most v * 2^k, and at most 2^31 - 1")
  (example "(do (import x/num/fixed fixed-sqrt) (list (fixed-sqrt 131072 16) (fixed-sqrt 9 0) (fixed-sqrt 10 0)))" "(92681 3 3)")
  "The square root of a fixed-point value, exact: rounded down from the true
   root, the same on any word.")

(doc (def fixed-atan2
  (fn (_ y x k)
    (if (int< 29 k) (Err raise 'value "fixed-atan2: at most 29 fraction bits" k)
      ((fn (_ z) (if (int= k 29) z (int>> (int+ z (int<< 1 (int- 28 k))) (int- 29 k))))
       (%atan2-29 y x)))))
  (param y INTEGER "The point's y, 32 bits signed")
  (param x INTEGER "The point's x, on the same scale as y")
  (param k INTEGER "The answer's fraction bits, 0 to 29")
  (returns INTEGER "The angle of the point from the x axis, in radians at k
                    fraction bits, from -pi to pi; 0 for the origin")
  (example "(do (import x/num/fixed fixed-atan2) (list (fixed-atan2 1 1 16) (fixed-atan2 1 0 16) (fixed-atan2 0 -1 16)))" "(51472 102944 205887)")
  "The angle of a point, by 29 turns of CORDIC: shifts and adds, with its table
   of angles written in the module, the same on any word.")

(doc (def fixed*
  (if %wide %wide* %narrow*))
  (param a INTEGER "A fixed-point value, 32 bits signed")
  (param b INTEGER "A fixed-point value, 32 bits signed")
  (param k INTEGER "Places to shift the product down, 0 to 32: the fraction
                    bits one operand gives up")
  (returns INTEGER "a times b over 2^k, rounded down; the caller keeps it
                    within 32 bits")
  (example "(do (import x/num/fixed fixed*) (fixed* 98304 163840 16))" "245760")
  "The product of two fixed-point values, exact through its 64 bits and shifted down.")

(doc (def fixed/
  (if %wide %wide/ %narrow/))
  (param a INTEGER "A fixed-point value, 32 bits signed")
  (param b INTEGER "The divisor, not zero")
  (param k INTEGER "Places to shift a up before dividing, 0 to 32: the fraction
                    bits the quotient gains")
  (returns INTEGER "a times 2^k over b, rounded toward zero; the caller keeps
                    it within 32 bits")
  (example "(do (import x/num/fixed fixed/) (fixed/ 98304 163840 16))" "39321")
  "The quotient of two fixed-point values, the dividend shifted up through 64
   bits first.")

(doc (def fixed*/
  (if %wide %wide*/ %narrow*/))
  (param a INTEGER "A value, 32 bits signed")
  (param b INTEGER "A value, 32 bits signed")
  (param c INTEGER "The divisor, not zero")
  (returns INTEGER "a times b over c, rounded toward zero; the caller keeps it
                    within 32 bits")
  (example "(do (import x/num/fixed fixed*/) (fixed*/ 1000000 44100 1000))" "44100000")
  "A value scaled by a ratio, the product exact through its 64 bits.")

(doc (def fixed-ratio
  (if %wide %wide-ratio %narrow-ratio))
  (param n INTEGER "The numerator, 32 bits signed")
  (param d INTEGER "The denominator, not zero")
  (param k INTEGER "The fraction bits, 0 to 32")
  (returns INTEGER "n over d as a fixed-point value of k fraction bits, rounded
                    to the nearest")
  (example "(do (import x/num/fixed fixed-ratio) (fixed-ratio 3 4 16))" "49152")
  "A ratio as a fixed-point value.")

(doc (def fixed
  (fn (_ n k) (int<< n k)))
  (param n INTEGER "A whole number")
  (param k INTEGER "The fraction bits")
  (returns INTEGER "n as a fixed-point value of k fraction bits")
  (example "(do (import x/num/fixed fixed) (fixed 3 16))" "196608")
  "A whole number as a fixed-point value.")

(doc (def fixed-floor
  (fn (_ v k) (int>> v k)))
  (param v INTEGER "A fixed-point value")
  (param k INTEGER "Its fraction bits")
  (returns INTEGER "The whole number at or below v")
  (example "(do (import x/num/fixed fixed-floor) (fixed-floor -98304 16))" "-2")
  "A fixed-point value's whole part, rounded down.")

(doc (def fixed-round
  (fn (_ v k) (if (int= k 0) v (int>> (int+ v (int<< 1 (int- k 1))) k))))
  (param v INTEGER "A fixed-point value")
  (param k INTEGER "Its fraction bits")
  (returns INTEGER "The whole number nearest v, a half going up")
  (example "(do (import x/num/fixed fixed-round) (fixed-round 98304 16))" "2")
  "A fixed-point value rounded to the nearest whole number.")

(doc (def fixed-clamp
  (fn (_ v lo hi) (if (int< v lo) lo (if (int< hi v) hi v))))
  (param v INTEGER "A value")
  (param lo INTEGER "The least it may be")
  (param hi INTEGER "The most it may be")
  (returns INTEGER "v, or the bound it passed")
  (example "(do (import x/num/fixed fixed-clamp) (fixed-clamp 40000 -32768 32767))" "32767")
  "A value held within two bounds.")

(doc (provide x/num/fixed fixed fixed* fixed/ fixed*/ fixed-ratio fixed-floor fixed-round fixed-clamp fixed-sqrt fixed-atan2)
  (example "(do (import x/num/fixed fixed-ratio fixed*) (fixed* (fixed-ratio 3 4 16) (fixed-ratio 1 2 16) 16))" "24576")
  (note "The literal 0.75q16 is x/num/fixed/literal's: this module installs no
         reader syntax.")
  "Fixed-point arithmetic on plain integers: a value is a number times 2^k, k
   stated at each call, and products and quotients are exact through 64 bits on
   any word.")
