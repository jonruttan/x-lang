#!/bin/sh
# lint-hot.sh -- the linter reads the hot mark from a file's comments.
#
# `; lint: hot -- REASON` exempts what it stands above from the inlined or
# and and check (docs/code-quality.md 3.1).  It is a comment, so
# tools/dev/lint.sh hands it to the linter as a form, and the specs, which
# call the linter on forms, cannot hold that step.  Held here, on a fixture
# file linted through tools/dev/lint.sh:
#
#   - a mark above a definition, above a method and above a documented
#     method in a static clause exempts each;
#   - a mark with no reason exempts nothing;
#   - an unmarked definition and an unmarked method are reported;
#   - a mark in the header comment exempts the file.
#
# The fixture boots this tree's linter, once per case.
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$PROJECT_DIR" || exit 1

TMP=$(mktemp -d)
TMP=$(cd "$TMP" && pwd)
trap 'rm -rf "$TMP"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

fails=0

# The names the linter reports as inlined for FILE, sorted, on one line.
inlined() {
	sh tools/dev/lint.sh --lib --warnings "$1" 2>&1 </dev/null \
		| sed -n 's/^ *inlined: //p' | tr ' ' '\n' | sed '/^$/d' | sort | tr '\n' ' '
}

expect() {
	if [ "$2" = "$3" ]; then
		printf '  %s: ok\n' "$1"
	else
		printf 'lint-hot: %s: expected "%s", got "%s"\n' "$1" "$2" "$3" >&2
		fails=$((fails + 1))
	fi
}

cat > "$TMP/marks.x" <<'X'
; marks.x -- a fixture
; lint: hot
(def unreasoned (fn (_ a b) (if a #t b)))

; lint: hot -- runs once a byte
(def marked (fn (_ a b) (if a #t b)))

(def unmarked (fn (_ a b) (if a b #f)))

(def-class Marks ()
  ; lint: hot -- runs once a token
  (method marked-method (self a b) (if a #t b))
  (method unmarked-method (self a b) (if a b #f))
  (static
    ; lint: hot -- runs once a token
    (doc (method marked-static (self a b) (if a #t b)) "A marked static.")
    (method unmarked-static (self a b) (if a #t b))))
X
expect 'a mark with a reason exempts a definition and a method, and no other' \
	'unmarked-method/1 unmarked-static/1 unmarked/1 unreasoned/1 ' "$(inlined "$TMP/marks.x")"

cat > "$TMP/header.x" <<'X'
; header.x -- a fixture
; lint: hot -- every definition here runs once a byte

(def one (fn (_ a b) (if a #t b)))
(def two (fn (_ a b) (if a b #f)))
X
expect 'a mark in the header comment exempts the file' '' "$(inlined "$TMP/header.x")"

if [ "$fails" = 0 ]; then
	printf 'lint-hot: ok\n'
else
	exit 1
fi
