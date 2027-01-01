#!/bin/sh
# image-smoke.sh -- gate the installed tree's state-image path.
#
# Installs this checkout to a throwaway prefix, writes a state image of the
# installed x-base.x with the installed image-build.sh, and runs
# image-smoke.spec.md from that image through the installed spec runner, from
# an unrelated cwd.  That is the path a bundle's harness takes (x-awk's
# tests/spec-runner.sh), and no other job runs it: the specs jobs boot from
# the checkout, and the bundles' CI boots from a release.
#
# The prefix is x-awk's harness cut to what reproduces x-lang#1583's crash on
# v0.68.0: the lexer, the byte cache and its compiler in the image, and
# symbols printed bare (awk/printer's (Lang symbols-bare!)).  Without the
# last form the same image passes on v0.68.0.
#
# X_IMAGE_SMOKE_X=/path/to/bin/x runs the same check on that install instead
# of installing this checkout.
set -eu

cd "$(dirname "$0")/../.."
REPO="$(pwd)"

T="${TMPDIR:-/tmp}/image-smoke.$$"
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
fail() { echo "image-smoke: FAIL: $1" >&2; [ -f "$T/log" ] && sed 's/^/  /' "$T/log" >&2; exit 1; }

if [ -n "${X_IMAGE_SMOKE_X:-}" ]; then
	X="$X_IMAGE_SMOKE_X"
else
	# An install fails on a pinned official bundle that was not acquired.
	make -s bundles > "$T/log" 2>&1 || fail "make bundles exited nonzero"
	make -s install PREFIX="$T/prefix" > "$T/log" 2>&1 || fail "make install exited nonzero"
	X="$T/prefix/bin/x"
fi

# From $T, so the wrapper answers for the install and not for this checkout.
R=$( cd "$T" && "$X" --share-dir ) || fail "the installed x did not answer --share-dir"
B=$( cd "$T" && "$X" --engine-path ) || fail "the installed x did not answer --engine-path"
[ -f "$R/boot/x-base.x" ]              || fail "no boot/x-base.x under $R"
[ -f "$R/tools/dev/image-build.sh" ]   || fail "no tools/dev/image-build.sh under $R"
[ -f "$R/tests/spec-runner.sh" ]       || fail "no tests/spec-runner.sh under $R"

printf '(def %%install-root "%s")\n(include "%s/boot/x-base.x")\n' "$R" "$R" > "$T/base.x"
cat >> "$T/base.x" <<'EOF'
(import x/reader/lexer)
(import x/tool/asm-cache)
(import x/tool/asm-compile)
(import x/repl/lang)
(Lang symbols-bare!)
EOF

( cd "$T" && X_BIN="$B" sh "$R/tools/dev/image-build.sh" "$T/base.x" "$T/img" ) > "$T/log" 2>&1 \
	|| fail "image-build.sh exited nonzero"
# With no image the runner boots from source and the spec passes without
# taking the path under test.
[ -f "$T/img/base.x.ximg" ] || fail "no state image written"

rm -f "$T/log"
( cd "$T" && SPEC_RUNNER_DIR="$R/tests" X_IMG_DIR="$T/img" LANG_LIB="$T/base.x" X_BIN="$B" \
	sh "$R/tests/spec-runner.sh" "$REPO/tools/check/image-smoke.spec.md" ) \
	|| fail "the spec failed from the installed tree's image"

echo "image-smoke: ok"
