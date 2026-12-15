#!/usr/bin/env bash
# the benchmark matrix: plain KDB-X (peach) and the framework, -g 0 by default, for 1/8/16/32 threads and secondaries,
# cold and warm, 10 runs each. Results are appended to bench/results.csv; summarise with: x src/benchmarking/summary.q
# usage (from anywhere): bash src/benchmarking/benchmarking.sh
# a subset, e.g.: GCS="1" SECS="8" THREADS_LIST="1" CACHES="warm" TASKS="sumtil" RUNS=1 bash src/benchmarking/benchmarking.sh
set -euo pipefail
cd "$(dirname "$0")/../.."                                 # the repo's top folder: src/benchmarking is two levels down
set -a; source config/default.env; source config/benchmarking.env; set +a
if [[ -z "${HDB_DIR:-}" ]]; then echo "set HDB_DIR in config/benchmarking.env first" >&2; exit 1; fi

BENCH=src/benchmarking
Q="$KDBX_HOME/bin/q"
export QHOME="$KDBX_HOME"
export OUT="${OUT:-$PWD/bench/results.csv}" RUNS="${RUNS:-10}"   # OUT=... to write to another file
export TASKS="${TASKS:-vwap sumtil}" CACHES="${CACHES:-cold warm}"
GCS="${GCS:-0}"; SECS="${SECS:-1 8 16 32}"; THREADS_LIST="${THREADS_LIST:-1 8 16 32}"   # GCS="0 1" to measure -g 1 too

mkdir -p bench logs/bench
[[ -f "$OUT" ]] || echo "time,mode,task,gc,secondaries,threads,cache,run,wallsecs,jobsecs" > "$OUT"

waitport() { for _ in $(seq 100); do (exec 3<>"/dev/tcp/localhost/$PRIMARY_PORT") 2>/dev/null && return 0; sleep 0.2; done; return 1; }

# plain KDB-X
for g in $GCS; do for t in $THREADS_LIST; do
  echo "== kdbx -s $t -g $g"
  "$Q" "$BENCH/baseline.q" -s "$t" -g "$g" -q < /dev/null
done; done

# the framework: a fresh primary for each configuration
for g in $GCS; do for n in $SECS; do for t in $THREADS_LIST; do
  echo "== framework: $n secondaries, -s $t each, -g $g"
  GC_MODE=$g NUM_SECONDARYS=$n THREADS=$t "$Q" src/primary.q -p "$PRIMARY_PORT" < /dev/null >> logs/bench/primary.log 2>&1 &
  ppid=$!
  if ! waitport; then echo "primary didn't start: see logs/bench/primary.log" >&2; kill "$ppid"; exit 1; fi
  BENCH_GC=$g BENCH_SECS=$n BENCH_THREADS=$t "$Q" "$BENCH/benchjob.q" -q < /dev/null || { kill "$ppid"; exit 1; }
  wait "$ppid" 2>/dev/null || true                         # benchjob told it to exit; it stops its secondaries first
  rm -rf "$RESULTS_DIR"                                    # each setup's task results aren't needed once timed
  sleep 1                                                  # let the port free up
done; done; done

echo "done: results in $OUT; summarise with: x $BENCH/summary.q"