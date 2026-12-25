#!/bin/sh
# tools/dev/images.sh -- write every state image the suite boots from, in parallel.
#
#   sh tools/dev/images.sh OUT-DIR [JOBS]
#
# The list is the six library entries plus every harness a spec names with
# `# @lib ../tests/x/lib/NAME.x`.  Each image is written by image-build.sh,
# which skips a current one (its key matches) and refuses a marked one
# (exit 3); the refusal is not a failure here, any other status is.
#
# The writes run in parallel: each images a fresh child that loaded one
# library, so they are independent.
#
# Concurrency is bounded by memory as well as by cores.  A writer's peak is
# its library's source boot, and most of that is the compiler, loaded when
# the byte cache is empty (2026-12-25, one at a time):
#
#                    empty cache   filled cache
#   Linux arm64      995 MB        326 MB
#   Linux x86-64     --            326 MB
#   macOS arm64      971 MB        --
#
# With four running on macOS one reached 1645 MB.  A writer is budgeted
# 3.5GB, over twice that: four at once on
# a 16GB box, two on a 7GB macOS runner, and room left for what else the
# machine is running.  A box whose size cannot be read gets one: the spec
# runner's rule (tests/spec-runner.sh), unknown reads as small.  JOBS on the
# command line, or IMG_JOBS through make, overrides.
set -e
cd "$(dirname "$0")/../.."
out="${1:-.images}"
jobs="${2:-}"
if [ -z "$jobs" ]; then
  cpus=$( (command -v nproc >/dev/null 2>&1 && nproc) || sysctl -n hw.ncpu 2>/dev/null || echo 1)
  memb=$( (sysctl -n hw.memsize 2>/dev/null) \
          || (awk '/^MemTotal:/ {print $2 * 1024; exit}' /proc/meminfo 2>/dev/null) )
  case "$memb" in ''|*[!0-9]*) memb=0 ;; esac
  budget=3758096384   # 3.5GB a writer (see above)
  bymem=$(( memb / budget ))
  [ "$bymem" -ge 1 ] || bymem=1
  jobs=$cpus; [ "$bymem" -lt "$jobs" ] && jobs=$bymem
fi
mkdir -p "$out"
# Every writer's host is helium, booted through the wrapper (image-build.sh).
# A host boots from the per-user cache image of x.x when one is current (0.4s)
# and from source when not (2.3s on arm64, more on x86-64), once per image.  A
# fresh checkout has no such image, so one plain boot is taken first to write
# it and the rest hit the cache; that boot is the wrapper's ordinary path,
# refusals included.
sh x.sh -q -c 1 > /dev/null 2>&1 || true
{ printf '%s\n' lib/x-core.x lib/x.x lib/he.x lib/x-base.x lib/ne.x lib/xe.x lib/rn.x
  grep -rho '^# @lib \.\./tests/x/lib/[a-z-]*\.x' tests/x/specs | sed 's|^# @lib \.\./||' | sort -u
} | IMG_OUT="$out" xargs -P "$jobs" -n 1 sh -c '
  sh tools/dev/image-build.sh "$1" "$IMG_OUT"; s=$?
  [ "$s" -eq 0 ] || [ "$s" -eq 3 ] || { echo "images: $1 failed ($s)" >&2; exit 1; }' images-one
