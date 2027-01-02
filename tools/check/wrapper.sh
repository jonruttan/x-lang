#!/bin/sh
# wrapper.sh -- x.sh's own entry points still evaluate what they are handed.
#
# The spec suite cannot see this surface.  Every spec runs
# `cat $LANG_LIB $tmpfile | $X_BIN`: the runner talks to the engine, so a spec
# measures the language rather than the shell around it, and x.sh's argument
# handling goes untested there.
#
# The rule held here: each way in must evaluate what it is handed and say so in
# the exit status.  A route that quietly does nothing is the failure being
# gated, so every case asserts on output rather than on status alone.
#
# One engine boot per case, helium, no tower, so it can sit in gates-fast.
# Every capture carries `|| true`: set -e does not spare a command
# substitution, so a wrapper that died would otherwise abort this script
# without a word.
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$PROJECT_DIR" || exit 1

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

fails=0

# want NAME EXPECTED ACTUAL
want() {
	if [ "$2" = "$3" ]; then
		printf '  %s: ok\n' "$1"
	else
		printf 'wrapper: %s -- expected [%s], got [%s]\n' "$1" "$2" "$3" >&2
		fails=$((fails + 1))
	fi
}

got=$(sh x.sh -q -c '(write (+ 1 2))' 2>/dev/null || true)
want "-c evaluates an expression" "3" "$got"

# Repeatable and ORDERED: the second expression must see the first's def, so
# this fails both if -c stops after one and if the two arrive out of order.
got=$(sh x.sh -q -c '(def n 7)' -c '(write (* n 6))' 2>/dev/null || true)
want "-c is repeatable, in order" "42" "$got"

got=$(printf '(write (+ 1 2))\n' | sh x.sh -q 2>/dev/null || true)
want "stdin is program text" "3" "$got"

printf '(write "from-file")\n' > "$TMP/p.x"
got=$(sh x.sh -q -f "$TMP/p.x" 2>/dev/null || true)
want "-f evaluates a file" '"from-file"' "$got"

# -F loads and continues, so its file must be evaluated BEFORE the -c
# expressions that follow; the concatenation is the ordering assertion.
got=$(sh x.sh -q -F "$TMP/p.x" -c '(write "then-eval")' 2>/dev/null || true)
want "-F runs before -c" '"from-file""then-eval"' "$got"

# The engine is started as `x-bin OPTION... -- ARG...`, so the program's
# arguments and the wrapper's options never mix: an argument spelled like one
# of the wrapper's options reaches the program as written, and the wrapper's
# options are read from their side of the "--" alone.
got=$(sh x.sh -q -c '(write (rest (Sys args (lit program))))' -- a --no-color --batch 2>/dev/null || true)
want "the program's arguments arrive as written" '("a" "--no-color" "--batch")' "$got"
got=$(sh x.sh -q -c '(write (Sys %launch-options))' -- --no-color 2>/dev/null || true)
want "a program's argument is not the wrapper's option" '("--quiet" "--batch")' "$got"
got=$(sh x.sh -q --no-color -c '(write (rest (Sys args (lit program))))' 2>/dev/null || true)
want "the wrapper's option is not the program's argument" '()' "$got"

# The status half of the rule.  A raise must reach the shell as a failure and
# the message must reach stderr, or a script cannot tell a broken run from an
# empty one -- which is exactly what the silent no-op looked like.
if sh x.sh -q -c '(no-such-binding)' >/dev/null 2>&1; then
	printf 'wrapper: a raised error exited 0\n' >&2
	fails=$((fails + 1))
else
	printf '  a raised error exits non-zero: ok\n'
fi

# `|| true`: this command is SUPPOSED to fail, and set -e does not spare a
# command substitution.
err=$(sh x.sh -q -c '(no-such-binding)' 2>&1 >/dev/null || true)
case "$err" in
	*no-such-binding*) printf '  the error reaches stderr: ok\n' ;;
	*)
		printf 'wrapper: error text not on stderr, got [%s]\n' "$err" >&2
		fails=$((fails + 1))
		;;
esac

# The location half: a raise in a -f file names the file and the line, in
# the library's wording (lib/x/repl/batch.x), and the file's forms before
# it ran.  A -c expression has no file, so its report starts bare.
printf '(write "one")\n\n(no-such-binding)\n(write "never")\n' > "$TMP/e.x"
got=$(sh x.sh -q -f "$TMP/e.x" 2>/dev/null || true)
want "-f runs up to the raise" '"one"' "$got"
err=$(sh x.sh -q -f "$TMP/e.x" 2>&1 >/dev/null || true)
want "a raise in -f names the file and line" "Error [$TMP/e.x:3]: Unbound SYMBOL 'no-such-binding'" "$err"
err=$(sh x.sh -q -c '(no-such-binding)' 2>&1 >/dev/null || true)
want "a raise in -c is reported bare" "Error: Unbound SYMBOL 'no-such-binding'" "$err"

# With a lang leading, the -f file reaches the lang's own reader as text on
# stdin (x-logo's batch reader, x-python's loop), so it is cat'd whole and
# not wrapped in an include form: a raise in it carries no file and line,
# which is the visible half of that.  seamprobe stands in for a lang.
# --no-image: this is the first seamprobe boot here, and on a cold cache the
# notice that an image is being written would reach the captured stderr.
err=$(X_BUNDLE_DIR=tools/contract/bundles/ sh x.sh --no-pin --no-image -q -l seamprobe -f "$TMP/e.x" 2>&1 >/dev/null || true)
want "a lang's -f file is text for its reader, not an include form" "Error: Unbound SYMBOL 'no-such-binding'" "$err"

# An interactive session is no program, so its lang's entry runs with no guard
# around it, as the session it hands over to does.  A lang's REPL depends on
# that: the engine raises STOP on a ctrl-c only while a guard is active, so the
# lang's own handler for an interrupted read runs with the flag still set, and
# a batch loop's guard outside it would take the STOP and end the session.
# guardprobe's entry sets the flag and takes one step; a pty makes the session
# interactive, and the session reads back whether the entry got past it.
cat > "$TMP/session.x" <<'EOF'
(import x/sys/pty)
(import x/sys/file)
(def %drain
  (fn (_ fd)
    (def buf ((prim-ref 'str 'make) 256))
    (let go ((acc ""))
      (let ((n (File read fd buf 256)))
        (if (<= n 0) acc (go (Str8 append acc (Str8 sub 0 n buf))))))))
(def %line "(write (guard (_ 'unbound) (eval (lit guardprobe-unguarded) (Module env (lit guardprobe/run))))) (Sys exit 0)\n")
(def c (Pty spawn "/bin/sh" (list "-c" "X_BUNDLE_DIR=tools/contract/bundles/ exec sh x.sh --no-pin -q -l guardprobe") 80 24))
(File write (rest c) %line (Str8 length %line))
(def out (%drain (rest c)))
(File close (rest c))
(write (list (Sys wait (first c)) (Str8 ends? "#t\r\n" out)))
EOF
got=$(sh x.sh -q -f "$TMP/session.x" 2>/dev/null || true)
want "an interactive lang session runs with no guard around it" '(0 #t)' "$got"

# The dialect flag still selects: helium has no tower, xenon does.  One case,
# because a wrong dialect is the other way a route silently answers wrong.
got=$(sh x.sh -q -l xe -c '(write (+ 1/3 1/6))' 2>/dev/null || true)
want "-l selects the dialect" "1/2" "$got"

# A further -l loads a bundle beside the first lang.  The fixture bundle the
# seam gate uses is enough: what is under test is the wrapper's arrangement
# -- the root armed, the entry read, and %lang-lead naming the first.
got=$(X_BUNDLE_DIR=tools/contract/bundles/ sh x.sh --no-pin -q -l he -l seamprobe \
	-c '(write (list %lang-lead (Str8 ends? "seamprobe/lib/seamprobe/run.x" (%module-resolve (lit seamprobe/run))) (do (import x/sys/bundle) (Str8 ends? "bundles/seamprobe" (Bundle root "seamprobe")))))' 2>/dev/null || true)
want "a further -l loads a bundle beside a dialect" '("he" #t #t)' "$got"
# A missed import arms the installed bundle its first segment names: no -l,
# nothing declared, and the module is found.  (Bundle root ...) then answers
# where it was armed from.
got=$(X_BUNDLE_DIR=tools/contract/bundles/ sh x.sh --no-pin -q \
	-c '(import seamprobe/run) (write (Str8 ends? "bundles/seamprobe" (Bundle root "seamprobe")))' 2>/dev/null || true)
want "a missed import arms the bundle its name says" "#t" "$got"
err=$(X_BUNDLE_DIR=tools/contract/bundles/ sh x.sh --no-pin -q -c '(import nosuchbundle/thing)' 2>&1 >/dev/null || true)
case "$err" in
	*"import: no module nosuchbundle/thing"*) printf '  a module no installed bundle holds is still refused by name: ok\n' ;;
	*) printf 'wrapper: a miss with no bundle to arm was not refused by name: %s\n' "$err" >&2; fails=$((fails + 1)) ;;
esac
got=$(X_BUNDLE_DIR=tools/contract/bundles/ sh x.sh --no-pin -q -l seamprobe -c '(write %lang-lead)' 2>/dev/null || true)
want "the first -l is the lead" '"seamprobe"' "$got"
# X_BUNDLE_DIR with no trailing slash finds the same bundles: the wrapper
# appends the slash, since every bundle README spells the checkout form
# `X_BUNDLE_DIR=/path/to/x-NAME/..`.
got=$(X_BUNDLE_DIR=tools/contract/bundles sh x.sh --no-pin -q -l seamprobe -c '(write %lang-lead)' 2>/dev/null || true)
want "X_BUNDLE_DIR without a trailing slash finds a bundle" '"seamprobe"' "$got"
# A bundle's modules read %lang-lead, so it must be bound where they look: in
# the platform environment, not the program's, which (%module-program!) puts
# between the program and the library.  Read from the module's own
# environment, under a second -l, from source and from a state image: the
# image writer reads the same prefix, and a lead bound in the wrong place
# there is baked into the image.
for _route in --no-image ""; do
	got=$(X_BUNDLE_DIR=tools/contract/bundles/ sh x.sh --no-pin $_route -q -l he -l seamprobe \
		-c '(write (guard (_ "unbound") (eval (lit %lang-lead) (Module env (lit seamprobe/run)))))' 2>/dev/null || true)
	want "a bundle's module sees %lang-lead under a second -l${_route:+ ($_route)}" '"he"' "$got"
done
got=$(sh x.sh --no-pin -q -l he -c '(write (guard (_ "unbound") %lang-lead))' 2>/dev/null || true)
want "no bundle, no lead" '"unbound"' "$got"
if X_BUNDLE_DIR=tools/contract/bundles/ sh x.sh --no-pin -q -l he -l xe -c '()' >/dev/null 2>&1; then
	printf 'wrapper: a further -l naming a dialect was accepted\n' >&2
	fails=$((fails + 1))
else
	printf '  a further -l must name a bundle: ok\n'
fi

# A first bare word names an installed bundle: `x NAME ARG...` is
# `x -l NAME -- ARG...`.  What follows the word is the bundle's, options
# included; a word no installed bundle carries is refused by name; and with
# an expression given, a bare word is the program's argument as before.
got=$(X_BUNDLE_DIR=tools/contract/bundles/ sh x.sh --no-pin -q argprobe a -q --dir d </dev/null 2>/dev/null || true)
want "a bare word runs the bundle it names, the rest its arguments" '("a" "-q" "--dir" "d")' "$got"
got=$(X_BUNDLE_DIR=tools/contract/bundles/ sh x.sh --no-pin -q argprobe/run b </dev/null 2>/dev/null || true)
want "a bare NAME/ENTRY names the entry" '("b")' "$got"
err=$(X_BUNDLE_DIR=tools/contract/bundles/ sh x.sh --no-pin -q nosuchbundle a </dev/null 2>&1 >/dev/null || true)
case "$err" in
	"Error: 'nosuchbundle' is not an installed bundle"*) printf '  a bare word no bundle carries is refused by name: ok\n' ;;
	*) printf 'wrapper: an unknown bare word was not refused by name: %s\n' "$err" >&2; fails=$((fails + 1)) ;;
esac
got=$(X_BUNDLE_DIR=tools/contract/bundles/ sh x.sh --no-pin -q -c '(write (rest (Sys args (lit program))))' argprobe 2>/dev/null || true)
want "with an expression given, a bare word is the program's argument" '("argprobe")' "$got"

# A bundle's (requires-bundle ...) rows are walked to any depth, and every
# bundle on the way is armed: a chain chaina -> chainb -> chainc arms all
# three, and a diamond (dtop on dleft and dright, both on dbase) arms all four.
# The middle of a chain went missing once, when the walk's recursion
# overwrote the directory it was about to append.  The roots are read off the
# import path itself, since a missed import would arm a lost bundle on demand
# and hide that it had been lost.
mkbundle() {
	mkdir -p "$TMP/bundles/$1/lib/$1"
	printf '(name "%s")\n(dialect he)\n' "$1" > "$TMP/bundles/$1/bundle.xon"
	for _req in $2; do
		printf '(requires-bundle "%s")\n' "$_req" >> "$TMP/bundles/$1/bundle.xon"
	done
	if [ -n "$3" ]; then
		printf '(entry run)\n' >> "$TMP/bundles/$1/bundle.xon"
		printf '(module %s/run)\n(def main (fn (_) ()))\n(provide %s/run main)\n' "$1" "$1" \
			> "$TMP/bundles/$1/lib/$1/run.x"
	fi
}
mkbundle chainc ""
mkbundle chainb "chainc"
mkbundle chaina "chainb" entry
mkbundle dbase ""
mkbundle dleft "dbase"
mkbundle dright "dbase"
mkbundle dtop "dleft dright" entry
roots='(write (List length (List filter (fn (_ r) (Str8 index-of "/bundles/" r)) (first %import-roots-cell))))'
got=$(X_BUNDLE_DIR="$TMP/bundles/" sh x.sh --no-pin --no-image -q -l chaina -c "$roots" 2>&1 || true)
want "a chain of requires-bundle arms every bundle in it" "3" "$got"
got=$(X_BUNDLE_DIR="$TMP/bundles/" sh x.sh --no-pin --no-image -q -l dtop -c "$roots" 2>&1 || true)
want "a diamond of requires-bundle arms each bundle once" "4" "$got"

# What the walk refuses, it refuses before anything boots: a bundle that is
# not there, a cycle, two bundles of one name, and a version that is not the
# one a row names.  A shared bundle is armed once, and each requirer's version
# is still checked: vright asks for a release vleft's row did not name.
refuses() { # NAME LANG MESSAGE
	err=$(X_BUNDLE_DIR="$TMP/bundles/" sh x.sh --no-pin --no-image -q -l "$2" -c '()' 2>&1 >/dev/null || true)
	case "$err" in
		*"$3"*) printf '  %s: ok\n' "$1" ;;
		*)
			printf 'wrapper: %s -- expected [%s], got [%s]\n' "$1" "$3" "$err" >&2
			fails=$((fails + 1))
			;;
	esac
}
mkbundle needsgone "gone" entry
mkbundle cyca "cycb" entry
mkbundle cycb "cyca"
mkbundle needstwin "twin" entry
mkbundle twin ""
mkdir "$TMP/bundles/twin-2" && cp "$TMP/bundles/twin/bundle.xon" "$TMP/bundles/twin-2/"
mkbundle vbase ""
printf 'v0.1.0\n' > "$TMP/bundles/vbase/version"
mkbundle vleft ""
printf '(requires-bundle "vbase" "v0.1.0")\n' >> "$TMP/bundles/vleft/bundle.xon"
mkbundle vright ""
printf '(requires-bundle "vbase" "v0.2.0" "someone/x-lib-vbase")\n' >> "$TMP/bundles/vright/bundle.xon"
mkbundle vtop "vleft vright" entry
refuses "a required bundle that is not installed is refused" needsgone "lang 'gone' is required but not installed"
refuses "a cycle of requires-bundle is refused" cyca "langs require each other in a cycle: cyca cycb cyca"
refuses "a required name two bundles claim is refused" needstwin "two bundles both call themselves 'twin'"
refuses "every requirer of a shared bundle has its version checked" vtop "lang 'vbase' is v0.1.0, but v0.2.0 is required"

# --help lists every option the parser accepts.  The labels are read off the
# option loop's case arms, so an option added there without a help line fails
# here rather than staying undocumented, which is how --install-bundle,
# --share-dir and --engine-path went unlisted.
help=$(sh x.sh --help 2>/dev/null || true)
case "$help" in
	*"Usage: "*"[OPTION]... [-- ARG...]"*) printf '  --help names the program arguments: ok\n' ;;
	*)
		printf 'wrapper: --help usage line lacks [-- ARG...]\n' >&2
		fails=$((fails + 1))
		;;
esac
for opt in $(sed -n 's/^[[:space:]]*\(-[a-zA-Z] | \)\{0,1\}\(--[a-zA-Z-]*\)\( | --[a-zA-Z-]*\)*)$/\2/p' x.sh | sort -u); do
	case "$help" in
		*"$opt"*) ;;
		*)
			printf 'wrapper: --help does not list %s\n' "$opt" >&2
			fails=$((fails + 1))
			;;
	esac
done
if [ -n "$help" ]; then
	printf '  --help lists every option the parser accepts: ok\n'
fi

# An app's entry runs its command as it loads, so a boot that stood a state
# image in for the load ran nothing: `x -l bitwise -- NAME` wrote its image,
# booted from it and printed not a byte, status 0.  Twice, with a cache of
# its own: the second boot is the one an image would have taken, and both
# must print the same thing.
if [ -e apps/bitwise/run.x ]; then
	first=$(XDG_CACHE_HOME="$TMP/cache" sh x.sh -q -l bitwise -- x --json 2>/dev/null || true)
	again=$(XDG_CACHE_HOME="$TMP/cache" sh x.sh -q -l bitwise -- x --json 2>/dev/null || true)
	case "$first" in
		*'"'*) want "an app's command runs on every boot" "$first" "$again" ;;
		*)
			printf 'wrapper: -l bitwise printed nothing for its command\n' >&2
			fails=$((fails + 1))
			;;
	esac
fi

# A dialect's entry ends its boot with (%module-program!): the program is read
# into an environment of its own, a child of the library's.  A program that
# defines a library name has it for itself, and a module loaded after it --
# the fixture calls `note` as it loads, as x/tool/compile does -- reads the
# library's.  The library's modules read the process's own `args`, not the
# image writer's.  From source and from a state image, each with a cache of
# its own, since the two install the program environment by different paths.
cat > "$TMP/program-env.x" <<'EOF'
(def note (fn (_ . a) 'program))
(import-path! "tests/x/fixtures/progenv")
(import x/type/env)
(write (list (note "a section")
             ((fn (_) (import program/reads reads-noted) (reads-noted)))
             (null? (Env parent (Env root)))
             (null? (Env parent (Env parent (Env root))))
             (first (rest (Sys args 'program)))))
EOF
for boot in --no-image ""; do
	XDG_CACHE_HOME="$TMP/cache-pe" sh x.sh -q $boot -f "$TMP/program-env.x" -- arg >/dev/null 2>&1 || true
	got=$(XDG_CACHE_HOME="$TMP/cache-pe" sh x.sh -q $boot -f "$TMP/program-env.x" -- arg 2>&1 || true)
	want "a program's definitions shadow the library's and reach no module (${boot:-image})" \
		"('program #t #f #t \"arg\")" "$got"
done

# --prelude loads its file after the boot and before the program, from
# source and from a state image alike, and the program may shadow what it
# defined.  An edit to the prelude is a different image: the third boot reads
# the edited definition, not the one the first image carries.
printf '(def pre-note "prelude")\n(def pre-twice (fn (_ n) (* 2 n)))\n' > "$TMP/pre.x"
for boot in --no-image ""; do
	XDG_CACHE_HOME="$TMP/cache-pre" sh x.sh -q $boot --prelude "$TMP/pre.x" -c '()' >/dev/null 2>&1 || true
	got=$(XDG_CACHE_HOME="$TMP/cache-pre" sh x.sh -q $boot --prelude "$TMP/pre.x" \
		-c '(def pre-twice (fn (_ n) (* 3 n)))' -c '(write (list pre-note (pre-twice 2)))' 2>&1 || true)
	want "--prelude loads before the program, which may shadow it (${boot:-image})" '("prelude" 6)' "$got"
done
printf '(def pre-note "edited")\n' > "$TMP/pre.x"
got=$(XDG_CACHE_HOME="$TMP/cache-pre" sh x.sh -q --prelude "$TMP/pre.x" -c '(write pre-note)' 2>/dev/null || true)
want "an edited prelude is a new image" '"edited"' "$got"
if sh x.sh -q --prelude "$TMP/absent.x" -c '()' >/dev/null 2>&1; then
	printf 'wrapper: --prelude accepted a file that is not there\n' >&2
	fails=$((fails + 1))
else
	printf '  --prelude refuses a file that is not there: ok\n'
fi

# A state image is current only while every file it holds is as it was.  The
# key check runs here in a tree of its own, with a writer that writes nothing
# real, so a file of the library can be edited and no boot is needed.  Every
# edit keeps the file's size and its timestamp: the key reads content.
K="$TMP/keyed"
mkdir -p "$K/tree/tools/dev" "$K/tree/tools/lib" "$K/tree/lib/x" "$K/real/lib" "$K/needed/lib"
cp tools/dev/image-build.sh "$K/tree/tools/dev/"
cp tools/lib/digest.sh "$K/tree/tools/lib/"
ln -s real "$K/linked"
for _f in tree/tools/dev/image-write.x tree/lib/x/a.x tree/engine-bin real/lib/b.x \
	needed/lib/c.x needed/lib/d.scm manifest.xon boot.x; do
	printf '(def v 1)\n' > "$K/$_f"
done
cat > "$K/writer.sh" <<'EOF'
sed -n 's/.*(def %IMG-OUT "\([^"]*\)").*/\1/p' | while read -r _img; do echo image > "$_img"; done
echo 'unnameable: 0'
EOF
keyed() { # [IMG_CHECK] -- the exit status: 0 current or written, 4 stale
	_s=0
	IMG_CHECK="$1" IMG_KEY_EXT="x scm" X_BIN="$K/tree/engine-bin" X_SH="$K/writer.sh" \
		sh "$K/tree/tools/dev/image-build.sh" "$K/boot.x" "$K/images" \
		"$K/linked" "$K/needed" "$K/manifest.xon" >/dev/null 2>&1 || _s=$?
	echo "$_s"
}
want "an image not written yet is not current" "4" "$(keyed 1)"
want "a written image is current" "0 0" "$(keyed '') $(keyed 1)"
stales() { # NAME FILE
	cp -p "$K/$2" "$K/saved"
	printf '(def v 2)\n' > "$K/$2"
	touch -r "$K/saved" "$K/$2"
	want "$1 makes the image stale" "4" "$(keyed 1)"
	cp -p "$K/saved" "$K/$2"
}
stales "an edit to a library file" tree/lib/x/a.x
stales "an edit to the engine" tree/engine-bin
stales "an edit to the image writer" tree/tools/dev/image-write.x
stales "an edit to the boot" boot.x
stales "an edit through a symlinked bundle" real/lib/b.x
stales "an edit to a required bundle's file" needed/lib/c.x
stales "an edit to a module of another extension" needed/lib/d.scm
stales "an edit to a manifest" manifest.xon
want "the files put back, the image is current" "0" "$(keyed 1)"
: > "$K/needed/lib/e.x"
want "an added file makes the image stale" "4" "$(keyed 1)"
rm "$K/needed/lib/e.x"
mv "$K/needed/lib/c.x" "$K/needed/lib/c2.x"
want "a renamed file makes the image stale" "4" "$(keyed 1)"

# The wrapper names a required bundle to that check, however deep: chaina's
# image is used until chainc, two requirements down, is edited.
imaged() {
	X_IMAGE_NO_WRITE="$1" X_BUNDLE_DIR="$TMP/bundles/" XDG_CACHE_HOME="$TMP/cache-key" \
		sh x.sh --no-pin -v -q -l chaina -c '()' 2>&1 | grep -c 'booting from state image' || true
}
printf '(def c 1)\n' > "$TMP/bundles/chainc/lib/chainc/c.x"
want "a bundle's second boot is from its image" "1 1" "$(imaged '') $(imaged 1)"
printf '(def c 2)\n' > "$TMP/bundles/chainc/lib/chainc/c.x"
want "an edit to a bundle two requirements down makes the image stale" "0" "$(imaged 1)"

if [ "$fails" -gt 0 ]; then
	printf 'wrapper: %d failure(s).\n' "$fails" >&2
	exit 1
fi
printf 'wrapper: every entry point evaluates what it is handed.\n'
