#!/usr/bin/env bash
# the memory-cap test: plain KDB-X (peach, -g 0 and -g 1) and the framework under the same hard cap (a cgroup's MemoryMax,
# no swap), recording whether each run finished or was killed. Results go to bench/capped.csv; summarise with:
#   x src/benchmarking/cappedsummary.q
# usage (from anywhere): bash src/benchmarking/capped.sh
# a subset, e.g.: TASKS="hold" GCS="0" THREADS_LIST="32" ESTIMATES="1" RUNS=1 bash src/benchmarking/capped.sh
# KDB-X only: ESTIMATES="" ...   the framework only: THREADS_LIST="" ...
set -euo pipefail
cd "$(dirname "$0")/../.."                                 # the repo's top folder
set -a; source config/default.env; source config/benchmarking.env; set +a
if [[ -z "${HDB_DIR:-}" ]]; then echo "set HDB_DIR in config/benchmarking.env first" >&2; exit 1; fi

BENCH=src/benchmarking
Q="$KDBX_HOME/bin/q"
export QHOME="$KDBX_HOME"
export OUT="${OUT:-$PWD/bench/capped.csv}" RUNS="${RUNS:-3}" TASKS="${TASKS:-hold ohlc}"
CAP="${CAP:-34359738368}"                                  # the kernel's cap for every setup: 32GB
FWCAP="${FWCAP:-27917287424}"                              # the framework's own limit (GLOBAL_MEM_LIMIT): 26GB, under the kernel's
# "-" not ":-" for these three: unset gets the default, but set to "" means none, so a run can skip KDB-X or the framework
GCS="${GCS-0 1}"; THREADS_LIST="${THREADS_LIST-8 16 32 64}"           # plain KDB-X; THREADS_LIST="" skips it
FWGC="${FWGC:-0}"; SECS="${SECS:-32}"; FWTHREADS="${FWTHREADS:-8}"    # the framework
ESTIMATES="${ESTIMATES-1 0}"                               # 1: jobs pass memestimate; 0: the primary learns from the first wave; "" skips the framework
export HOLD_N="${HOLD_N:-32}" HOLD_MB="${HOLD_MB:-2048}" HOLD_SECS="${HOLD_SECS:-5}"
export HOLD_EST="${HOLD_EST:-2300000000}" OHLC_EST="${OHLC_EST:-2000000000}"   # bytes per task: measured with \ts, plus a margin
LOG=logs/bench/capped.log
CAPRUN=(systemd-run --user --scope --quiet -p MemoryMax="$CAP" -p MemorySwapMax=0)

mkdir -p bench logs/bench
[[ -f "$OUT" ]] || echo "time,mode,task,gc,secondaries,threads,estimate,run,status,secs,pauses,pausedsecs,oomkills,retries,maxrunning" > "$OUT"

waitport() { for _ in $(seq 100); do (exec 3<>"/dev/tcp/localhost/$PRIMARY_PORT") 2>/dev/null && return 0; sleep 0.2; done; return 1; }

# plain KDB-X: a fresh process for each run, since a killed one can't carry on
for task in $TASKS; do for g in $GCS; do for t in $THREADS_LIST; do for run in $(seq "$RUNS"); do
  rc=0
  res=$(env TASK="$task" "${CAPRUN[@]}" "$Q" "$BENCH/cappedbase.q" -s "$t" -g "$g" -q < /dev/null 2>>"$LOG") || rc=$?
  case $rc in
    0)   status=ok; secs=$(tail -1 <<< "$res") ;;
    137) status=killed; secs= ;;                           # SIGKILL: the kernel's OOM killer
    *)   status=error; secs=; echo "kdbx exited $rc: see $LOG" >&2 ;;
  esac
  # pauses, pausedsecs, oomkills, retries and maxrunning are framework-only, so empty here
  echo "$(date -u +%Y.%m.%dD%H:%M:%S),kdbx,$task,$g,0,$t,0,$run,$status,$secs,,,,," >> "$OUT"
  echo "kdbx -s $t -g $g $task run $run: $status $secs"
done; done; done; done

# the framework: a fresh primary for each configuration, the primary and its secondaries in one capped scope
for e in $ESTIMATES; do for n in $SECS; do for t in $FWTHREADS; do
  echo "== framework: $n secondaries, -s $t each, -g $FWGC, memestimate $e"
  env GC_MODE="$FWGC" NUM_SECONDARYS="$n" THREADS="$t" GLOBAL_MEM_LIMIT="$FWCAP" CGROUP_MEM_LIMIT="$CAP" \
    "${CAPRUN[@]}" "$Q" src/primary.q -p "$PRIMARY_PORT" < /dev/null >> logs/bench/primary.log 2>&1 &
  ppid=$!
  if ! waitport; then echo "primary didn't start: see logs/bench/primary.log" >&2; kill "$ppid"; exit 1; fi
  # ROW, lines are results: into the CSV without the prefix; anything else is progress: printed
  BENCH_GC=$FWGC BENCH_SECS=$n BENCH_THREADS=$t BENCH_ESTIMATE=$e "$Q" "$BENCH/cappedjob.q" -q < /dev/null 2>>"$LOG" \
    | tee -a "$LOG" \
    | while IFS= read -r line; do
        if [[ $line == ROW,* ]]; then echo "${line#ROW,}" >> "$OUT"; else echo "$line"; fi
      done || { kill "$ppid"; exit 1; }
  wait "$ppid" 2>/dev/null || true
  rm -rf "$RESULTS_DIR"
  sleep 1
done; done; done

echo "done: results in $OUT; summarise with: x $BENCH/cappedsummary.q"