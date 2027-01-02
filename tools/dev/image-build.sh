#!/bin/sh
# tools/dev/image-build.sh -- write a state image of a library, if it is stale.
#
#   sh tools/dev/image-build.sh LIB-FILE OUT-DIR [KEY-PATH...]
#       e.g. lib/x-core.x .images
#       e.g. /path/x-awk/tests/lib/harness.gen.x /path/x-awk/tests/lib/.images /path/x-awk/awk
#   IMG_CHECK=1 answers without writing: 0 current, 3 refused (marked), 4 stale
#   or absent.  X_SH names the wrapper; unset, one is found -- ./x.sh in a
#   checkout, else <prefix>/bin/x beside an install, else the x on PATH.
#
# Writes OUT-DIR/<lib file name>.ximg with tools/dev/image-write.x imaging a
# child base that loaded LIB-FILE, and OUT-DIR/<name>.key beside it.  The key
# is what the image depends on: the library file, every .x under lib/,
# tests/x/lib/ and the engine's contract directory, the writer (the walk and
# the namer it imports are under lib/), the engine binary -- an image is a heap laid out by one
# engine release and holds every definition the library made, so a change to
# any of those is a different image -- and every .x under each KEY-PATH,
# which is how a lang bundle's harness names the bundle's own modules: the
# platform rule hashes the platform, and the caller adds what it loaded on
# top.  A matching key skips the write; a write takes a few seconds, a load a
# third of one.
#
# Needs an engine carrying (image rebuild!); x.sh honours X_BIN.  Runs from a
# checkout: the writer's includes and the key's directories are repo-relative.
# X_IMG_WHO=1 makes a refused write name the holders of each unnameable word
# (minutes on a dialect-sized heap; the census alone is seconds).
#
# Exit 0: the image is current or was written.  Exit 3: this library holds
# words no image can carry (the unnameable rule below) and boots from
# source.  Anything else: the write failed and OUT-DIR/<name>.log says how.
#
# @author [Jon Ruttan](jonruttan@gmail.com)
# @copyright 2026 Jon Ruttan
# @license MIT No Attribution (MIT-0)
set -e
lib="$1"; out="$2"
[ -n "$lib" ] && [ -n "$out" ] || { echo "usage: image-build.sh LIB-FILE OUT-DIR [KEY-PATH...]" >&2; exit 2; }
shift 2
case "$0" in */*) cd "${0%/*}/../.." ;; *) cd ../.. ;; esac
root="$PWD"
. tools/lib/digest.sh
name="${lib##*/}"
img="$out/$name.ximg"; keyf="$out/$name.key"
engine="${X_BIN:-$root/x-bin}"
# The key is a listing: one digest over the files named outright -- the
# library, the writer, the engine and each KEY-PATH that is a file -- then a
# `DIGEST  PATH` line for every source file the image can hold.  Every file is
# read on every check, so an edit is seen whatever its timestamp says, and a
# file renamed, added or removed changes the key too.  Two keys differ in the
# lines of the files that changed.
#
# A check runs on every start that can boot from an image, and its cost is the
# processes it starts more than the bytes it reads: one find covers every
# directory and hands the files to the digest tool itself.
#
# The test libraries and the two engine contract files they include sit
# outside lib/, so the key reads those directories too.  An installed tree has
# no tests/x/lib; a directory that is not there is left out.
#
# A KEY-PATH is a bundle's source.  Every directory is searched for .x files
# and for each extension in IMG_KEY_EXT.  A bundle whose modules are written in
# another extension sets it: modules outside the key leave the key unchanged
# when they are edited, so this answers "is current" and the suite runs
# against the library the image holds rather than the one on disk.
#
# A KEY-PATH that is a symbolic link to a directory is walked as the
# directory: find -H follows the link it is given, where plain find (BSD's)
# lists the link alone, and every edit under it would leave the key, and the
# image, as they were.
_key_named() {
	for p in "$@"; do
		shift
		[ ! -f "$p" ] || set -- "$@" "$p"
	done
	cat "$lib" tools/dev/image-write.x "$engine" "$@" | x_sha1
}
_key_found() {
	for p in "$@"; do
		shift
		[ -f "$p" ] || set -- "$@" "$p"
	done
	for p in lib tests/x/lib engine/tools/contract; do
		[ ! -d "$p" ] || set -- "$@" "$p"
	done
	set -- "$@" \( -name '*.x'
	for e in ${IMG_KEY_EXT:-}; do set -- "$@" -o -name "*.$e"; done
	x_sha1_find -H "$@" \) | LC_ALL=C sort
}
key="$(_key_named "$@"; _key_found "$@")"
# A library the writer could not name (see the unnameable rule below) is
# remembered by a marker beside the key, so the answer is not re-derived by
# a failed write on every run: the marker holds until the key changes.
skip="$out/$name.unnameable"
if [ -f "$keyf" ] && [ "$(cat "$keyf")" = "$key" ]; then
	if [ -f "$img" ]; then
		echo "image-build: $img is current"
		exit 0
	elif [ -f "$skip" ]; then
		echo "image-build: $lib has unnameable words -- boots from source"
		exit 3
	fi
fi
# A caller that only wants the answer -- the wrapper, for a bundle whose
# image is its installer's to write -- stops here.
[ -n "${IMG_CHECK:-}" ] && exit 4
mkdir -p "$out"
# Only the write needs a wrapper, so one is found here rather than at the top:
# a check answers from the key alone and must not fail for want of an x.
#
# X_SH names the wrapper when the caller knows it.  Callers generally do not
# set it -- the lang bundles that run this from their spec runners do not --
# so the search below has to work from an installed tree as well as a
# checkout, which has no ./x.sh.  Without it the write fails, the failure goes
# to the log beside the image, and the suite boots from source instead.
if [ -z "${X_SH:-}" ]; then
	if [ -f "$root/x.sh" ]; then
		X_SH="$root/x.sh"
	elif [ -x "$root/../../bin/x" ]; then
		# An install: the tree is <prefix>/share/x and the wrapper
		# <prefix>/bin/x.
		X_SH="$root/../../bin/x"
	else
		X_SH="$(command -v x 2>/dev/null || true)"
	fi
	[ -n "$X_SH" ] || {
		echo "image-build: no x wrapper found for the writer -- set X_SH to one" >&2
		exit 2
	}
fi
echo "image-build: writing $img from $lib"
rm -f "$img" "$keyf" "$skip"
# The writer runs on helium, booted through the wrapper, and that boot is most
# of a write.  X_IMAGE_NO_WRITE keeps the boot from recursing into a write of
# its own: a current image is used, and a stale or absent one is neither
# written nor used, so the writer boots from source only when it has to.
# How the writer ended, kept for the reports below: a shell names a signal
# only sometimes (bash says "Killed", dash says nothing), and a child the
# kernel ended for memory leaves no other trace.  128 and up is a signal.
rc=0
{ printf '(def %%IMG-LIB "%s") (def %%IMG-OUT "%s")\n' "$lib" "$img"; [ -n "${X_IMG_WHO:-}" ] && printf '(def %%IMG-WHO #t)\n'; cat tools/dev/image-write.x; } \
	| X_IMAGE_NO_WRITE=1 sh "$X_SH" -q > "$out/$name.log" 2>&1 || rc=$?
grep 'objects:\|IMAGE TOTAL\|ERROR\|fault' "$out/$name.log" || true
# A refusal the writer states -- a type it cannot describe, a transient that
# raised in the child -- is exit 3 like an unnameable word: the caller
# boots from source, and the log says why.  The marker holds until the key
# changes, as below.
if grep -q '^image: refused\|^image: clearing a transient raised' "$out/$name.log"; then
	grep '^image: ' "$out/$name.log" >&2
	printf '%s\n' "$key" > "$keyf"
	: > "$skip"
	exit 3
fi
# A raise in the writer itself is the writer's bug, and is reported as one.
if grep -q '^\*\*\* ERROR' "$out/$name.log"; then
	echo "image-build: the writer raised: $(grep '^\*\*\* ERROR' "$out/$name.log" | head -1) -- see $out/$name.log" >&2
	exit 1
fi
# The writer died of a signal: its own bug, or an object it walked into that
# it should have refused, and the log's last lines are the shell's report.
if grep -q 'Segmentation fault\|Bus error\|Killed:\|Abort trap\|Illegal instruction' "$out/$name.log"; then
	echo "image-build: the writer crashed -- $(grep -o 'Segmentation fault\|Bus error\|Killed:[^|]*\|Abort trap\|Illegal instruction' "$out/$name.log" | head -1) -- see $out/$name.log" >&2
	exit 1
fi
# The writer began and neither a census nor a refusal nor a crash followed, so
# the library ended the writer: an entry that reads stdin at load consumed the
# writer's own script, or exited.  The child is told -- %image-writing is bound
# there -- so a lang that loads and stops while it is bound images like any
# other.
if grep -q '^image: writer begins' "$out/$name.log" && ! grep -q '^objects:' "$out/$name.log"; then
	if [ "$rc" -ge 128 ]; then
		how="killed by signal $((rc - 128))"
	else
		how="exit $rc"
	fi
	echo "image: refused -- $lib ended the writer while loading ($how; an entry that reads stdin or exits at load, or the kernel ending a child it has no memory for; check %image-writing and load only)" >&2
	printf '%s\n' "$key" > "$keyf"
	: > "$skip"
	exit 3
fi
# The writer is the left side of a pipe, so its death is invisible to set -e;
# the image on disk is the only witness that counts.
if [ ! -s "$img" ]; then
	echo "image-build: no image written -- see $out/$name.log" >&2
	exit 1
fi
# An unnameable is a word the loader will restore as nil -- a JIT entry
# point, a lent object.  An image carrying one is a crash waiting for the
# call that reaches it; it is not written.  Exit 3 tells a caller building
# the whole set apart from a failed write: this library boots from source.
if ! grep -q 'unnameable: 0' "$out/$name.log"; then
	echo "image-build: $img has unnameable words -- not kept; see $out/$name.log" >&2
	rm -f "$img"
	printf '%s\n' "$key" > "$keyf"
	: > "$skip"
	exit 3
fi
printf '%s\n' "$key" > "$keyf"
