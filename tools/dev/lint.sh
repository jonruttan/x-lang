#!/bin/sh
# lint.sh -- x-lang linter wrapper
#
# Runs the x-lang linter on each target file. The linter uses
# the interpreter's own env-alist for known symbols -- no manual
# enumeration needed.
#
# Usage: sh tools/dev/lint.sh [--lib] [--constructs FILE] [file.x ...]
#   --lib: suppress unused warnings (for library/export files)
#   --warnings: also print advisory warnings for files that pass
#   --constructs FILE: a lang's own construct declarations (a bundle's
#     constructs.x), read after the platform's; X_LINT_CONSTRUCTS is the same
#   No args: lint lib/x-core.x, lib/x/*.x, and apps/*/*.x in --lib mode
#
# App files (apps/NAME/*.x) reference their sibling modules, so linting one
# in isolation reads every sibling export as "Undefined".  For an app target
# the wrapper LOADS the app's sibling modules (any sibling with a (provide),
# via import so the module registry dedups their cross-imports) ahead of the
# linter, exactly as the library itself is loaded; the target file is still
# analysed as DATA, never run -- which is also what keeps entry files
# (run.x/main.x, no provide) safe to lint: nothing forks a server.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# The root is overridable so an installed tree can drive this: a lang bundle
# lives outside the checkout and has no x-bin of its own.  Both default to the
# checkout, so `make lint-x` is unaffected.
PROJECT_DIR="${X_LINT_ROOT:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
X_BIN="${X_BIN:-$PROJECT_DIR/x-bin}"
LINTER="$SCRIPT_DIR/lint.x"
DRIVER="$SCRIPT_DIR/lint-run.x"
# The library, as this root can serve it.  lib/x-core.x opens with a
# ROOT-RELATIVE include, so it only loads with the checkout as the
# working directory; an installed tree ships the launcher-free boot
# amalgam instead, which carries the same library with no path in it.
# A checkout keeps x-core.x, so `make lint-x` is byte-for-byte as before.
LANG_LIB="$PROJECT_DIR/lib/x-core.x"
LANG_PRE=""
# The boot amalgam sits at boot/x-base.x in an installed tree and at
# build/boot/x-base.x in a checkout (`make install` copies one to the other).
# Both are probed, because either can be the root the caller drives this from:
# a lang bundle's CI checks x-lang out and points X at ./x.sh rather than
# installing it.  Without the amalgam the library below is lib/x-core.x, whose
# opening include is root-relative and does not resolve when the working
# directory is the bundle being linted.
for _b in "$PROJECT_DIR/boot/x-base.x" "$PROJECT_DIR/build/boot/x-base.x"; do
  [ -n "${X_LINT_ROOT:-}" ] && [ -f "$_b" ] || continue
  LANG_LIB="$_b"
  # The amalgam resolves its DEFERRED imports against %install-root, so
  # that has to be bound before it -- the same first line the bundle
  # spec harness writes for the same file.
  LANG_PRE="(def %install-root \"$PROJECT_DIR\")"
  break
done
CONSTRUCTS="$PROJECT_DIR/lib/x/constructs.x"

# The constructs the linter reads: the platform's, then a lang's own when one
# is given.  A lang bundle's constructs.x declares the lang's binding forms --
# Kernel's $lambda and $define!, Scheme's define -- so the linter reads a
# parameter they bind as bound; --constructs or X_LINT_CONSTRUCTS names it,
# and the bundle kit's shim sets the latter.  Both lint paths, per file and
# --group, read the same input from here.
_constructs_input() {
  if [ -n "${X_LINT_CONSTRUCTS:-}" ] && [ -f "$X_LINT_CONSTRUCTS" ]; then
    printf '%s %s' "$(cat "$CONSTRUCTS")" "$(cat "$X_LINT_CONSTRUCTS")"
  else
    printf '%s ()' "$(cat "$CONSTRUCTS")"
  fi
}

# THE BOOT, FROM A STATE IMAGE.  Every lint child used to evaluate the library
# and the linter from source before it read the first form of its target.
# In a checkout the child boots from an image of both instead
# (tools/dev/lint-image.x, written by tools/dev/image-build.sh and keyed on
# the library, the linter and the engine, so a current one is reused and an
# edit rewrites it), and then loads its preload and the driver.  The first
# lint run writes the image; every child after it, in that run and later
# ones, loads it.  LINT_IMG carries the answer to the children, "-" when
# there is no image: an installed tree (X_LINT_ROOT), X_LINT_IMAGE=0, or a
# write that failed or was refused.  Without one the boot is from source, as
# before.
_lint_image() {
  [ -z "${LINT_IMG:-}" ] || return 0
  LINT_IMG=-
  if [ -z "${X_LINT_ROOT:-}" ] && [ "${X_LINT_IMAGE:-1}" != 0 ]; then
    _idir="${X_LINT_IMG_DIR:-$PROJECT_DIR/.images}"
    # A current image is reused silently; a write, or a refusal, says so on
    # stderr.  The builder removes the image before it writes, so an image
    # on disk afterwards is a current one.
    ( cd "$PROJECT_DIR" && sh tools/dev/image-build.sh tools/dev/lint-image.x "$_idir" tools/dev/lint.x ) \
      2>&1 | grep -v ' is current$' >&2
    [ -f "$_idir/lint-image.x.ximg" ] && LINT_IMG="$(cd "$_idir" && pwd)/lint-image.x.ximg"
  fi
  export LINT_IMG
}
# The library and, with no image, the linter: what comes ahead of the preload,
# and what comes after it.  The image's loader is the spec runner's, rooted at
# this checkout on the way in.
_boot_lib() {
  if [ "${LINT_IMG:--}" != - ]; then
    printf '(def %%IMG-PATH "%s")\n' "$LINT_IMG"
    sed 's|^(include "\([^/]\)|(include "'"$PROJECT_DIR"'/\1|' "$PROJECT_DIR/lib/img.x" "$PROJECT_DIR/tools/dev/image-read.x"
  else
    printf '%s\n' "$LANG_PRE"; cat "$LANG_LIB"
  fi
}
_boot_linter() {
  [ "${LINT_IMG:--}" != - ] || cat "$LINTER"
}

LIB_MODE=0
# A target file's text, with each hot mark written as a form.  The mark is the
# comment `; lint: hot -- REASON` (docs/code-quality.md, "The hot marker"),
# and the reader drops comments, so the linter is handed a form on the same
# line instead, which keeps every later line where it was:
#   - (%lint-hot) for a mark in column 0 on the line above a top-level form,
#     and for an indented mark on the line above a method;
#   - (%lint-hot-file) for a mark in column 0 in the header comment, before
#     the file's first form.
# A mark with no reason, or anywhere else, stays the comment it is, and marks
# nothing.  lib/x/tool/lint.x takes the forms out again (Lint %hot-strip).
_lint_text() {
  awk '
    function emit(nextline) {
      if (held ~ /^;/ && nextline ~ /^\(/) print "(%lint-hot)"
      else if (held !~ /^;/ && nextline ~ /^[ \t]+\((method|doc \(method) /) {
        sub(/;.*/, "(%lint-hot)", held); print held
      }
      else if (held ~ /^;/ && !code) print "(%lint-hot-file)"
      else print held
    }
    {
      if (have) { emit($0); have = 0 }
      if ($0 ~ /^[ \t]*; lint: hot[ \t]+(--[ \t]*)?[^ \t-]/) { held = $0; have = 1; next }
      if ($0 ~ /^\(/) code = 1
      print
    }
    END { if (have) emit("") }
  ' "$1"
}

SHOW_WARNINGS=0

# Parse flags (before file args)
while [ $# -gt 0 ]; do
  case "$1" in
    --lib) LIB_MODE=1; shift ;;
    --warnings) SHOW_WARNINGS=1; shift ;;
    --group) GROUP_LIST="$2"; shift 2 ;;
    --constructs)
      [ -f "${2:-}" ] || { echo "Error: ${2:-} not found" >&2; exit 1; }
      X_LINT_CONSTRUCTS="$2"; export X_LINT_CONSTRUCTS; shift 2 ;;
    -*) echo "Usage: $0 [--lib] [--warnings] [--constructs FILE] [file.x ...]" >&2; exit 1 ;;
    *) break ;;
  esac
done
_lint_image

# FILE's (import ...) forms on one line, comments dropped.  A form may run
# over several lines, so it is read to its closing paren; an import's parts
# are symbols, so counting parens finds it.
# An import inside a body is taken as well as one at the top level: a module
# may load a sibling only when a function first needs it -- inflate.x's
# check streams import x/codec/hex inside %agrees? -- and the names that load
# binds are as much the file's as a top-level import's.  Such a line may
# close the forms around it, (import x/tool/asm/x86_64)), so the form is cut
# where its own parens balance.  A nested import may sit on one branch of a
# test that only one machine takes -- asm.x imports x/tool/asm/arm64 or
# x86_64 by the host's ISA, and the other cannot load here -- so a nested
# one is loaded under a guard and a load that fails binds nothing.
# Each import is followed by a collect.  The engine never collects on its
# own, so a preload's footprint was the SUM of its imports' load garbage:
# lib/x/num/tower.x's six (bigint 4.7M objects, float 28.9M, rational 8.8M,
# complex 10.5M, decimal 35.5M, generic 9.9M) put that child at a 9.4 GB
# footprint before the linter ran.  A module must not collect -- it cannot
# know what its importer holds (the note at the end of
# lib/x/boot/tower-compiled.x) -- but these forms are the TOP LEVEL of the
# stream the engine is fed, where an entry collects (lib/xe.x): the import
# has returned and nothing is in flight.  A load's own nested imports still
# pile up; the peak is the heaviest single import.
_import_forms() {
  sed 's/;.*$//' "$1" | awk '
    !open && /^[ \t]*\(import[ \t]/ {
      open = 1; form = ""; depth = 0
      nested = ($0 ~ /^[ \t]/)
      sub(/^[ \t]*/, "")
    }
    open {
      line = $0
      for (i = 1; i <= length(line); i++) {
        c = substr(line, i, 1)
        if (c == "(") depth++
        else if (c == ")") depth--
        if (depth == 0) break
      }
      form = form " " substr(line, 1, i)
      if (depth == 0) {
        if (nested) form = " (guard (_ ())" form ")"
        printf "%s ((prim-ref (lit heap) (lit collect))) ", form; open = 0
      }
    }'
}

# Compute the preload for one ABSOLUTE target path into _PRELOAD -- the
# imports executed ahead of the linter so the target's legitimate env is
# bound.  Factored out (#323): the per-file loop and the batch grouper
# both need it (the group KEY is the preload text, verbatim).
# The sibling preload for a directory of modules: the target reads its
# siblings' exports, so linting it alone would call every one of them
# Undefined.  Both an app under apps/NAME/ and a LANG BUNDLE under its
# own root have that layout -- a directory of (provide ...) modules plus
# an entry with none -- so the walk takes the modules root as an
# argument rather than matching one hard-coded path.
#
# Every file's own imports go into it.  A scoped module (one headed
# `(module NAME)`) takes a sibling's names by a selective import into its
# own environment, and the bare `(import NS/NAME)` below binds nothing of a
# scoped sibling but its classes -- so without its imports the target's
# every such name reads Undefined.  Taking every file's imports, rather
# than the target's alone, also keeps the preload the same whichever file
# of the directory --group computes it from.
# The roots of the langs a bundle requires, as import-path! forms: a module
# that imports from a required lang (sed's from grep's) resolves it there.
# The bundle kit's shim names them in X_LINT_MODULE_DEPS, space-separated.
_dep_paths() {
  for _d in ${X_LINT_MODULE_DEPS:-}; do printf ' (import-path! "%s")' "$_d"; done
}

_preload_siblings() {
  _MOD_DIR="$(cd "$(dirname "$1")" && pwd)"
  _ROOT="$(dirname "$_MOD_DIR")"
  _NS="$(basename "$_MOD_DIR")"
  _ABS_F="$_MOD_DIR/$(basename "$1")"
  _PRELOAD="(import-path! \"$_ROOT\")$(_dep_paths)"
  for _m in "$_MOD_DIR"/*.x; do
    _PRELOAD="$_PRELOAD $(_import_forms "$_m")"
  done
  # An assembler is preloaded whole rather than fragment by fragment.  A
  # bundle like x-coreutils or x-cc is one module built from files carrying
  # no provide of their own: an import reaches neither their definitions nor
  # the assembler's own un-exported top level (cc/base.x defines
  # %cc-x-write, which five fragments call).  Including the assembler binds
  # all of it, in the order the bundle loads.
  #
  # It also gives every file in the directory the SAME preload, which is
  # what --group requires: one preload is computed from the FIRST file
  # and applied to the rest, so a preload that omits its own target
  # leaves the other files without that file's definitions.
  #
  # An assembler both PROVIDES and INCLUDES.  That is what distinguishes
  # it from an ENTRY (apps/bitwise/run.x), whose top level RUNS and which
  # must never be preloaded: that would execute an app to lint its
  # library, into the stream the group driver is parsing.
  # An assembler includes its SIBLING .x files -- `(include-once "./text.x")`
  # in cu/base.x, `./pp.x` in cc/base.x.  Asking only whether a file contains
  # include-once at all catches modules that include something else entirely:
  # r5rs/base.x includes ./scm/*.scm, and r7rs/base.x includes ./x/*.x from a
  # subdirectory.  Neither assembles the directory it sits in, and both carry
  # a provide, so both were being pulled in whole instead of imported.
  _ASM=""
  for _m in "$_MOD_DIR"/*.x; do
    grep -qE '\(include-once "\./[^/"]*\.x"' "$_m" || continue
    grep -q '(provide ' "$_m" || continue
    _ASM="$_ASM $_m"
  done
  # A file headed with the name of another module is one of that module's
  # files, which the module's own file includes; an import of it is refused,
  # so it is left to the module.
  for _m in "$_MOD_DIR"/*.x; do
    [ "$_m" = "$_ABS_F" ] && continue
    grep -q '(provide ' "$_m" || continue
    case " $_ASM " in *" $_m "*) continue ;; esac
    _h=$(sed -n 's/^(module \([^ )]*\)).*/\1/p' "$_m" | head -1)
    [ -z "$_h" ] || [ "$_h" = "$_NS/$(basename "$_m" .x)" ] || continue
    _PRELOAD="$_PRELOAD (import $_NS/$(basename "$_m" .x))"
  done
  for _m in $_ASM; do
    _PRELOAD="$_PRELOAD (include-once \"$_m\")"
  done
}

# Append a file's `; lint-known: NAME...` declarations to _PRELOAD as
# bindings.  A declaration belongs to the file that carries it, so the group
# path calls this for every file in the group and the per-file path calls it
# once.  A name already bound is skipped.
_lint_known_from() {
  for _k in $(sed -n 's/^; lint-known:\(.*\)$/\1/p' "$1"); do
    case " $_PRELOAD " in *" (def $_k 0) "*) continue ;; esac
    _PRELOAD="$_PRELOAD (def $_k 0)"   # 0, not (): a nil binding would fail the value-subject test
  done
}

_preload_for() {
  _PRELOAD=""
  case "$1" in
    */lib/x/*.x)
      _PRELOAD="$(_import_forms "$1")"
      ;;
    */apps/*/*.x)
      _preload_siblings "$1"
      ;;
    *)
      # A bundle names its own module root; anything under it is
      # preloaded with its siblings; a file of the bundle outside that
      # root (a tool, a script) is analysed against the whole bundle.
      if [ -n "${X_LINT_MODULE_ROOT:-}" ]; then
        case "$1" in
          "$X_LINT_MODULE_ROOT"/*|"${X_LINT_MODULE_ROOT%/lib}"/*)
            if ls "$(dirname "$1")"/*.x >/dev/null 2>&1 &&
               grep -lq '(provide ' "$(dirname "$1")"/*.x 2>/dev/null; then
              _preload_siblings "$1"
            else
              # NOT a module directory: an entry, or a tool the bundle
              # loads ALONGSIDE itself (`x -l NAME -f tool.x`).  Either
              # way its environment is the whole bundle, so every module
              # the bundle provides is imported ahead of it.
              _PRELOAD="(import-path! \"$X_LINT_MODULE_ROOT\")$(_dep_paths)"
              for _m in "$X_LINT_MODULE_ROOT"/*/*.x; do
                [ -e "$_m" ] || continue
                grep -q '(provide ' "$_m" || continue
                _MD="$(basename "$(dirname "$_m")")"
                _h=$(sed -n 's/^(module \([^ )]*\)).*/\1/p' "$_m" | head -1)
                [ -z "$_h" ] || [ "$_h" = "$_MD/$(basename "$_m" .x)" ] || continue
                _PRELOAD="$_PRELOAD (import $_MD/$(basename "$_m" .x))"
              done
              _PRELOAD="$_PRELOAD $(_import_forms "$1")"
            fi
            ;;
        esac
      fi
      ;;
  esac
  # A file may name symbols the linter should take as known -- the
  # escape hatch for a reference no preload can bind.  This runs for
  # EVERY target, whatever branch above matched.
  _lint_known_from "$1"
}

# --group LISTFILE (#323): lint every file in LISTFILE (absolute paths,
# one per line, identical preloads by construction) in ONE engine.  The
# stream interleaves (%lint-next-file "NAME") markers with the file
# bodies; the driver emits a %%LINT%% block per file and the awk below
# reassembles the legacy per-file lines.  A file with no verdict (the
# engine died mid-group) reports as a failure, never a silent pass.
if [ -n "${GROUP_LIST:-}" ]; then
  _FIRST=$(head -1 "$GROUP_LIST")
  _preload_for "$_FIRST"
  # Imports come from the first file: a group's files share one import set by
  # construction.  Declarations do not -- a `; lint-known:` line names its own
  # file's references -- so they are collected from every file in the group.
  # A caller that groups by directory rather than by preload signature (the
  # bundle kit's driver does) otherwise leaves every file but the first without
  # its declarations.
  while IFS= read -r _gf; do
    [ "$_gf" = "$_FIRST" ] || _lint_known_from "$_gf"
  done < "$GROUP_LIST"
  _CONSTRUCTS_INPUT="$(_constructs_input)"
  _OUT=$({
      printf '%s\n' "$_CONSTRUCTS_INPUT"
      [ "$LIB_MODE" -eq 1 ] && printf '%%lint-lib\n'
      while IFS= read -r _f; do
        printf '(%%lint-next-file "%s")\n' "$(echo "$_f" | sed "s|$PROJECT_DIR/||")"
        _lint_text "$_f"
        printf '\n'
      done < "$GROUP_LIST"
    } | { _boot_lib; printf '%s\n' "$_PRELOAD"; _boot_linter; cat "$DRIVER" -; } | "$X_BIN" 2>&1)
  printf '%s\n' "$_OUT" | awk -v listfile="$GROUP_LIST" -v proj="$PROJECT_DIR/" '
    BEGIN {
      nf = 0
      while ((getline l < listfile) > 0) { sub(proj, "", l); want[l] = 1; order[++nf] = l }
      fail = 0
    }
    /^%%LINT%% / { name = substr($0, 10); buf = ""; next }
    # A clean file still has its warnings.  Printing the dot without buf
    # would discard every advisory finding -- ladder, depth, unused -- on a
    # file that otherwise passed, leaving visible only the warnings riding
    # on a failing one.  The per-file path prints both.
    /^%%OK%%$/   { printf "  \033[1;32m.\033[0m %s\n", name; printf "%s", buf; done[name] = 1; name = ""; next }
    /^%%FAIL%%$/ {
      fail = 1
      printf "  \033[1;31mF\033[0m %s\n", name
      printf "%s", buf
      done[name] = 1; name = ""; next
    }
    name != "" { if ($0 !~ /^\*\*\* ERROR/) buf = buf "    " $0 "\n"; next }
    { stray = stray "    " $0 "\n" }
    END {
      for (i = 1; i <= nf; i++) {
        if (!(order[i] in done)) {
          fail = 1
          printf "  \033[1;31mF\033[0m %s\n", order[i]
          printf "    (no verdict -- engine died mid-group)\n"
          if (stray != "") { printf "%s", stray; stray = "" }
        }
      }
      exit fail
    }'
  exit $?
fi

# Default targets: library files in --lib mode (skip data-only files),
# then every app file -- the sibling preload below makes those lintable.
if [ $# -eq 0 ]; then
  LIB_MODE=1
  _FILES="$LANG_LIB"
  for _f in "$PROJECT_DIR"/lib/x/*.x; do
    case "$_f" in */constructs.x) ;; *) _FILES="$_FILES $_f" ;; esac
  done
  # The library subdirectories -- formerly a sweep blind spot (#226 found
  # rn.x flagging a reference its unlinted importer shared).  The
  # dialect-entry preload arm below covers these too: a module's own
  # top-level (import ...) lines declare its env, and re-importing an
  # already-loaded module is a no-op.
  # Exclusions, each for a reason:
  #   tower-compiled.x   -- GENERATED tower amalgam, not a module
  #   tool/asm/*.x       -- per-arch include FRAGMENTS of tool/asm.x
  #   compile/pipeline.x -- include fragment of tool/compile.x's flow
  for _f in $(find "$PROJECT_DIR/lib/x" -mindepth 2 -name '*.x' | sort); do
    case "$_f" in
      */boot/tower-compiled.x|*/tool/asm/*|*/compile/pipeline.x) continue ;;
    esac
    _FILES="$_FILES $_f"
  done
  for _f in "$PROJECT_DIR"/apps/*/*.x; do
    [ -e "$_f" ] && _FILES="$_FILES $_f"
  done
  # PARALLEL=1: fan the sweep out via self-recursion, one file per child
  # (each file is one engine run either way).  xargs exits nonzero when
  # any child fails, so the gate verdict is preserved.  Child output is
  # per-line atomic; a failing file's block may interleave with others,
  # which a green gate never shows.
  #
  # Default fan-out: min(cores, 4).  A child is NOT small: measured
  # 2026-09-05 (engine v0.2.6, --lib --group, GNU time -v on the 8GB
  # x86-64 Linux guest of tools/dev/x86-vm.sh), the single-file children
  # class.x and pin.x peak at 6.2GB and 7.9GB maxrss (with lint.x's sweep
  # before the first file; 7.3GB and 7.9GB without it) -- so NPROC=2 on
  # a 16GB runner is already the edge, and one such child was OOM-killed
  # at 5.18GB anon-rss.  macOS reports the same runs anywhere between
  # 1GB and 3.6GB (the compressor takes pages out of the resident set;
  # read those as a floor).  The ~600MB figure this comment used to quote
  # (class.x, 2026-08-13) is history: 8-wide OOM-killed the 7GB ubuntu
  # CI runner (SIGTERM 143, ECHILD noise in make) back then, and at
  # today's sizes 4-wide OOM-killed the 16GB release runner twice at the
  # same file (#622 caps that gate at NPROC=2).  Raise NPROC explicitly
  # on machines with the memory for it -- and LOWER it where the memory
  # is the constraint: CI pins NPROC=2 on its ubuntu leg.  The
  # derivation below is min(cores, 4), so it tracks the RUNNER rather
  # than the workload; a caller that knows its box should say so.
  # Within a batch child the driver sweeps the heap before every file
  # (lint.x; x has no automatic GC), so a group costs its heaviest FILE,
  # not the sum of its files: the figures above are per file.  Within a
  # file it also sweeps between top-level forms, between a class's methods
  # (a lib file is one def-class, one form), and between forms while it
  # reads the batch, once the base's allocated count passes 20M objects
  # (%lint-sweep! in lib/x/tool/lint.x), so a file costs its heaviest form
  # or method: x-coreutils's 31-file group, one child, measured an 8.0 GB
  # footprint without those sweeps and 1.4 GB with them, the same
  # findings, and no more CPU (2026-09-30, macOS arm64).  What the sweeps
  # cannot reach is the PRELOAD, the target's imports, loaded before the
  # linter runs: lib/x/num/tower.x's (the whole numeric tower) alone is a
  # 9.4 GB footprint, and that child is lint-x's heaviest.
  # Batch by PRELOAD SIGNATURE (#323): one engine boot lints every file
  # that shares an identical mode+preload -- ~160 boots collapse to ~55
  # groups.  Identical preloads are the SOUNDNESS line: batching files
  # with different imports would union their environments and mask
  # missing-import bugs (the exact class this sweep has caught).  The
  # driver's (%lint-next-file ...) markers carry the per-file split;
  # lint-forms resets its analysis state per file.
  _GTMP=$(mktemp -d "${TMPDIR:-/tmp}/lint-groups.XXXXXX") || exit 1
  for _f in $_FILES; do
    _preload_for "$_f"
    _key=$(printf '%s|%s' "$LIB_MODE" "$_PRELOAD" | cksum | tr ' ' '-')
    printf '%s\n' "$_f" >> "$_GTMP/g$_key"
  done
  # Chunk big groups at LINT_BATCH (8) files: one 36-file group as a
  # single child serializes work four slots used to share -- the boots
  # saved were repaid in idle slots (measured ~neutral wall clock).
  # Chunks inherit the group key, so the identical-preload soundness
  # line is untouched.
  : "${LINT_BATCH:=8}"
  for _g in "$_GTMP"/g*; do
    if [ "$(grep -c '' "$_g")" -gt "$LINT_BATCH" ]; then
      split -l "$LINT_BATCH" "$_g" "${_g}-c"
      rm -f "$_g"
    fi
  done
  _NP="$NPROC"
  if [ -z "$_NP" ]; then
    _NP="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
    [ "$_NP" -gt 4 ] && _NP=4
  fi
  if [ -n "$PARALLEL" ]; then
    ls "$_GTMP"/g* | xargs -P "$_NP" -n 1 sh "$0" --lib --group
    _rc=$?
  else
    _rc=0
    for _g in "$_GTMP"/g*; do
      sh "$0" --lib --group "$_g" || _rc=1
    done
  fi
  rm -rf "$_GTMP"
  exit $_rc
fi

FAIL=0
for f in "$@"; do
  # Normalize to an absolute path: the preload arms below match on
  # */lib/x/*.x and */apps/*/*.x, which a relative argument like
  # lib/x/tool/pin.x never hits -- skipping the preload and producing
  # spurious Undefined findings the absolute-path sweep doesn't show.
  case "$f" in
    /*) ;;
    *) f="$(cd "$(dirname "$f")" && pwd)/$(basename "$f")" ;;
  esac
  _NAME=$(echo "$f" | sed "s|$PROJECT_DIR/||")

  # Constructs input: the platform's, then the lang's (see
  # _constructs_input).
  _CONSTRUCTS_INPUT="$(_constructs_input)"

  # Preload: factored into _preload_for (#323) -- the batch grouper
  # keys on the same text this loop executes.
  _preload_for "$f"

  # Run linter: library [+ app preload] + linter code, then constructs +
  # [mode flag] + target
  if [ "$LIB_MODE" -eq 1 ]; then
    _OUT=$({ printf '%s\n%%lint-lib\n' "$_CONSTRUCTS_INPUT"; _lint_text "$f"; } | { _boot_lib; printf '%s\n' "$_PRELOAD"; _boot_linter; cat "$DRIVER" -; } | "$X_BIN" 2>&1)
  else
    _OUT=$({ printf '%s\n' "$_CONSTRUCTS_INPUT"; _lint_text "$f"; } | { _boot_lib; printf '%s\n' "$_PRELOAD"; _boot_linter; cat "$DRIVER" -; } | "$X_BIN" 2>&1)
  fi
  # Decide pass/fail from the linter's own output, not $?: an uncaught
  # x-lang (error) now exits non-zero, but output-based detection also
  # catches a crash that never reaches the (error) call.  A clean file
  # prints "ok"; findings (Undefined:/Unused:) or a crash produce no
  # "ok" line.
  if printf '%s\n' "$_OUT" | grep -qx "ok"; then
    printf '  \033[1;32m.\033[0m %s\n' "$_NAME"
    # Advisory warnings (ladder, arity, shadow, ...) ride a file that still
    # verdicts "ok", so they are dropped with the rest of its output unless
    # asked for.  --warnings surfaces them without failing the lint, which
    # is what a report-only rule needs to be readable at all.
    if [ "$SHOW_WARNINGS" -eq 1 ]; then
      printf '%s\n' "$_OUT" | sed -n '/^Warnings:/,$p' | while IFS= read -r line; do
        case "$line" in
          ""|ok) ;;
          *) printf '    %s\n' "$line" ;;
        esac
      done
    fi
  else
    FAIL=1
    printf '  \033[1;31mF\033[0m %s\n' "$_NAME"
    # The linter signals a failing file by raising, and that raise renders as
    # the bare line below -- its own protocol, saying nothing a reader needs.
    # Every OTHER error is the engine dying, and is the only account of why:
    # dropping all of them left a bare `F` with nothing under it, which is
    # less than the group path prints for the same death.  Matched whole, so
    # `*** ERROR: Unbound SYMBOL ...` and its label still reach the reader.
    printf '%s\n' "$_OUT" | while IFS= read -r line; do
      case "$line" in
        "*** ERROR: error") ;;
        *) printf '    %s\n' "$line" ;;
      esac
    done
  fi
done

[ "$FAIL" -eq 0 ]
