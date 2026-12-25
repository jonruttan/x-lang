#!/bin/sh
# spec-runner-job-fds.sh -- a spec job under PARALLEL holds none of the runner's descriptors.
#
# tests/spec-runner.sh reads its heavy and light queues on descriptors 3 and
# 4 while it starts the jobs.  A job that held them would take the queue
# files for its own descriptors: a spec that serves on fd 3 reads a queue
# instead of its socket, and a read there takes the queue's lines, so whole
# spec files are never run.  Held here: three spec files, one heavy and two
# light, run as a glob under PARALLEL, each case reading fds 3 and 4, which
# must both fail as closed, and all three files run.
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$PROJECT_DIR" || exit 1

TMP=$(mktemp -d)
TMP=$(cd "$TMP" && pwd)
trap 'rm -rf "$TMP"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "$TMP/specs"
for f in heavy:4 light-a:1 light-b:1; do
	cat > "$TMP/specs/${f%%:*}.spec.md" <<EOF
# ${f%%:*}
# @weight ${f#*:}

### fds 3 and 4 are closed in the job

\`\`\`x
(do (import x/sys/file) (let ((b ((prim-ref 'str 'make) 64))) (list (if (< (File read 3 b 64) 0) 0 1) (if (< (File read 4 b 64) 0) 0 1))))
\`\`\`
---
    (0 0)
EOF
done

out=$(SPEC_PATH="$TMP/specs" X_BIN="$PROJECT_DIR/x-bin" LANG_LIB="$PROJECT_DIR/lib/x-core.x" \
	PARALLEL=1 PARALLEL_JOBS=3 SPEC_HEAVY_JOBS=1 SPEC_HEAVY_MIN=4 \
	sh tests/spec-runner.sh 2>&1) && st=0 || st=$?
case "$st:$out" in
	0:*"3 tests, 0 failed"*) echo "spec-runner-job-fds: each PARALLEL job runs without the runner's queue descriptors." ;;
	*) printf 'spec-runner-job-fds: a job held the runner'"'"'s descriptors, or a file did not run:\n%s\n' "$out" >&2
	   exit 1 ;;
esac
