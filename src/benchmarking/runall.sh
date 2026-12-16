#!/usr/bin/env bash
# every benchmark, one after the other: the small tasks (vwap, sumtil), ohlc warm, ohlc cold, and the memory-cap test (hold, ohlc)
# each writes its own CSV, log and summary into one folder: bench/<UTC date and time>/
# usage (from anywhere): nohup bash src/benchmarking/runall.sh > logs/bench/runall.out 2>&1 &
#   QUICK=1 ...           one run of one small setup each: checks everything works (about 15-20 minutes)
#   STEPS="ohlc capped"   only some of: small ohlc ohlccold capped
set -uo pipefail                                           # no -e: one failed step shouldn't stop the rest
cd "$(dirname "$0")/../.."                                 # the repo's top folder
BENCH=src/benchmarking
QHOME="$(set -a; source config/default.env; source config/benchmarking.env; echo "$KDBX_HOME")"
Q="$QHOME/bin/q"; export QHOME
DIR="${DIR:-$PWD/bench/$(date -u +%Y.%m.%dT%H%M)}"
STEPS="${STEPS:-small ohlc ohlccold capped}"
QUICK="${QUICK:-0}"
mkdir -p "$DIR" logs/bench

# each step's settings: the full set as in the README, or QUICK=1 for one small setup each
if [[ $QUICK == 1 ]]; then
  SMALL=("TASKS=vwap sumtil" "GCS=0" "SECS=8" "THREADS_LIST=8" "RUNS=1")
  OHLC=("TASKS=ohlc" "CACHES=warm" "GCS=0" "SECS=8" "THREADS_LIST=8" "RUNS=1")
  OHLCCOLD=("TASKS=ohlc" "CACHES=cold" "GCS=0" "SECS=8" "THREADS_LIST=8" "RUNS=1")
  CAPPED=("GCS=0" "THREADS_LIST=32" "ESTIMATES=1" "RUNS=1")
else
  SMALL=("TASKS=vwap sumtil" "GCS=0 1" "RUNS=10")                                                 # 1/8/16/32 x 1/8/16/32, cold and warm
  OHLC=("TASKS=ohlc" "CACHES=warm" "GCS=0 1" "SECS=8 16 32" "THREADS_LIST=8 16 32 64" "RUNS=3")
  OHLCCOLD=("TASKS=ohlc" "CACHES=cold" "GCS=0" "SECS=8 16 32" "THREADS_LIST=8 32 64" "RUNS=3")
  CAPPED=("THREADS_LIST=8 16 32 64" "RUNS=3")                                                     # hold and ohlc, -g 0 and 1, with and without memestimate
fi

failed=()
# step <name> <summary script> <script> <settings...>: run one benchmark into $DIR/<name>.csv, then save its summary
step() {
  local name=$1 summary=$2 script=$3; shift 3
  [[ " $STEPS " == *" $name "* ]] || return 0
  echo "== $(date -u +%H:%M:%S) $name: $*"
  if env OUT="$DIR/$name.csv" "$@" bash "$BENCH/$script" > "$DIR/$name.out" 2>&1; then
    echo "   $(date -u +%H:%M:%S) done"
  else
    echo "   $(date -u +%H:%M:%S) FAILED: see $DIR/$name.out"; failed+=("$name")
  fi
  # the summary as text: -c widens the console; stdin from /dev/null so q exits once the script ends
  [[ -f "$DIR/$name.csv" ]] && "$Q" "$BENCH/$summary" "$DIR/$name.csv" -c 200 300 < /dev/null > "$DIR/$name.summary.txt" 2>&1
  return 0
}

echo "results in $DIR; load before starting: $(uptime)"
step small    summary.q       benchmarking.sh "${SMALL[@]}"
step ohlc     summary.q       benchmarking.sh "${OHLC[@]}"
step ohlccold summary.q       benchmarking.sh "${OHLCCOLD[@]}"
step capped   cappedsummary.q capped.sh       "${CAPPED[@]}"

echo "== $(date -u +%H:%M:%S) all done: results and summaries in $DIR"
(( ${#failed[@]} )) && echo "failed: ${failed[*]}" && exit 1
exit 0