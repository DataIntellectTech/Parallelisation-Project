# Benchmarking

Scripts that time the same work run two ways, plain KDB-X with `peach` and the framework, across a range of settings, so the framework's speed can be compared fairly and the effect of each setting seen on its own.

All the scripts are in `src/benchmarking/`. Results go to `bench/results.csv`. The latest results, and what they mean for setting up the framework, are in the README: [Benchmarks](../README.md#benchmarks) and [Tuning performance](../README.md#tuning-performance).

## What it tests

Each question below is answered by changing one setting while the others stay the same.

| Question | Setting changed | Values |
|---|---|---|
| How much faster is the framework with more secondaries? | secondaries (`NUM_SECONDARYS`) | 1, 8, 16, 32 |
| Do extra threads help, in `peach` and in each secondary? | threads (`-s`, `THREADS`) | 1, 8, 16, 32 |
| Does garbage collection mode matter? | gc (`-g`, `GC_MODE`) | 0 (q's default) by default; 1 as well with `GCS="0 1"` |
| How much of the time is reading from disk? | page cache | cold (emptied before each run), warm (filled by an untimed run first) |
| How does it compare with plain KDB-X? | mode | `kdbx` (one process, `peach`), `framework` |

Two workloads, the same ones as the README's benchmark tables:

| Task | What it does | Why |
|---|---|---|
| `vwap` | VWAP by `date,sym`, one HDB day per task, over every day in the HDB (50) | reads from disk: shows the effect of the page cache |
| `sumtil` | `sum til 50000000`, 50 times | pure compute, about 400MB per task: shows the cost of each task and of the gc. It reads nothing from disk, so its cold and warm times should match, which makes it a control |

The full set, by default, is:
- **plain KDB-X:** 4 thread counts = 4 configurations;
- **the framework:** 4 secondary counts × 4 thread counts = 16 configurations.

Each one runs both tasks, cold and warm, 10 timed runs each. That's 800 timed runs, about 2.5 to 3 hours: nearly all of it cold `vwap`, which reads the whole HDB from disk each time (about 25 to 60 seconds a run, against under 10 seconds warm). Run it overnight. The largest configuration, 32 secondaries × 32 threads, is 1,024 threads, far more than a shared machine's CPUs. `GCS="0 1"` adds the `-g 1` configurations and doubles the time.

## The files

| File | What it does |
|---|---|
| `src/benchmarking/benchmarking.sh` | Runs the whole matrix. Loads `config/default.env`, then `config/bench.env`, then runs `baseline.q` once for each KDB-X configuration. For each framework configuration it starts a fresh primary with that many secondaries, threads and gc mode, runs `benchjob.q` against it, waits for the primary to exit, and deletes the task results. |
| `src/benchmarking/baseline.q` | Plain KDB-X, started with the `-s` and `-g` being tested. Loads `src/approvedtasks.q` and the HDB, then runs each task with `peach` over its args and appends one row per timed run to the CSV. |
| `src/benchmarking/benchjob.q` | The framework client. Connects to the running primary, waits for every secondary to register, then submits each task as one job (`.primary.newjob`, which waits until the job is done) and appends one row per timed run. At the end it tells the primary to exit, which stops its secondaries. |
| `src/benchmarking/dropcache.sh` | Empties the page cache before each cold run, so the HDB has to be read from disk again. With passwordless sudo it drops the whole page cache. Otherwise it asks the kernel to drop each HDB file's pages (`posix_fadvise`), which needs no root. `baseline.q` and `benchjob.q` run it with `bash`. |
| `src/benchmarking/summary.q` | Reads the CSV (or a file given after the script name). Prints `summarised`, each configuration's median and mean with cold and warm side by side; then `spread`, each configuration's run count, median, mean, fastest, slowest and range; then the README's three benchmark tables, ready to paste. All three tables, and `rawresults` (every run), stay in the q session to query. |
| `config/bench.env` | The benchmark's settings, loaded after `default.env`. See below. |

### What happens in one framework configuration

1. `benchmarking.sh` starts `src/primary.q` on `PRIMARY_PORT` (45100), with `NUM_SECONDARYS`, `THREADS` and `GC_MODE` set for this configuration.
2. The primary spawns its secondaries, each with `-s <THREADS>`, and with `-g <GC_MODE>` when `GC_MODE` is set.
3. `benchjob.q` waits until every secondary has registered as free.
4. For each task, cold then warm:
   - **warm:** one untimed job first, so the HDB pages are cached and the secondaries have run once;
   - **`RUNS` timed jobs** (10 by default). Before each cold one, `dropcache.sh` empties the page cache. Each job's two times are appended to the CSV.
5. `benchjob.q` tells the primary to exit. Its `.z.exit` stops the secondaries, then `benchmarking.sh` deletes `bench/taskresults` and moves on to the next configuration.

The KDB-X runs follow the same pattern without a primary: one q process, started with the `-s` and `-g` being tested, using `peach` over the same args.

## Settings: `config/bench.env`

| Setting | Value | Why |
|---|---|---|
| `PRIMARY_PORT` | 45100 | away from a primary you may already have running on 45000 |
| `GLOBAL_MEM_LIMIT` | empty (no cap) | measures parallel speed. Under the 4GB cap, 16 `sumtil` tasks (about 6.4GB) would pause dispatch, so you'd be timing the gating instead |
| `LOCKDOWN` | 0 | `benchjob.q` reads each job's times with a lambda, and stops the primary with `exit` |
| `TABLE_DIR` | empty | jobs aren't saved or loaded, so each configuration starts clean |
| `PURGE_INTERVAL_SECS`, `JOBS_MAX_*`, `LOG_AGE_DAYS` | empty | nothing is deleted part-way through a run |
| `LOG_DIR` | `logs/bench` | keeps the benchmark's logs apart |
| `RESULTS_DIR` | `bench/taskresults` | deleted after each configuration |
| `TASK_TIMEOUT_MS` | 600000 (10 minutes) | a slow cold run on 1 secondary mustn't time out |
| `HDB_DIR` | your HDB | `vwap` needs it; the secondaries and `baseline.q` both load it |

`benchmarking.sh` sets `NUM_SECONDARYS`, `THREADS` and `GC_MODE` itself for each configuration.

## Running it

From the repo's top folder. A quick check first, of one small configuration (about a minute):
```bash
SECS="8" THREADS_LIST="1" CACHES="warm" TASKS="sumtil" RUNS=1 bash src/benchmarking/benchmarking.sh
x src/benchmarking/summary.q
rm bench/results.csv                       # so the check's rows don't mix with the real run
```

Then the full matrix, in the background (about 2.5 to 3 hours). Check homer is quiet first with `uptime`: a load average well under the CPU count (64) means little else is running.
```bash
uptime
nohup bash src/benchmarking/benchmarking.sh > logs/bench/run.out 2>&1 &
tail -f logs/bench/run.out                 # Ctrl-C stops watching; the run carries on
x src/benchmarking/summary.q               # once the log ends with "done: results in ..."
```

To check progress without watching:
```bash
grep -c "run " logs/bench/run.out          # timed runs done so far
grep "^==" logs/bench/run.out | tail -1    # the configuration it's on now
```

Any part of the matrix can be narrowed with these variables:

| Variable | Default | Example |
|---|---|---|
| `GCS` | `0` | `GCS="0 1"` |
| `SECS` | `1 8 16 32` | `SECS="8 16"` |
| `THREADS_LIST` | `1 8 16 32` | `THREADS_LIST="8"` |
| `CACHES` | `cold warm` | `CACHES="warm"` |
| `TASKS` | `vwap sumtil` | `TASKS="vwap"` |
| `RUNS` | `10` | `RUNS=5` |

Cold runs take most of the time, so to shorten a full run, give them fewer runs. The two halves run one after the other and append to the same CSV:
```bash
nohup bash -c 'CACHES=warm bash src/benchmarking/benchmarking.sh; CACHES=cold RUNS=5 bash src/benchmarking/benchmarking.sh' > logs/bench/run.out 2>&1 &
```

Results from separate runs can be combined into one file, and `summary.q` will then work over all of them:
```bash
{ head -1 bench/results.run1.csv; awk -F, 'FNR>1 && NF==10' bench/results.run1.csv bench/results.run2.csv; } > bench/combined.csv
x src/benchmarking/summary.q bench/combined.csv
```

To check `-g` reached the secondaries, look at the spawn commands in the primary's log:
```bash
grep "running system command" logs/bench/primary.log | tail
```

## Output

`bench/results.csv` has one row per timed run:

| Column | What it is |
|---|---|
| `time` | when the run finished |
| `mode` | `kdbx` or `framework` |
| `task` | `vwap` or `sumtil` |
| `gc` | the `-g` setting |
| `secondaries` | how many secondaries (0 for `kdbx`) |
| `threads` | the `-s` setting: `peach`'s threads, or each secondary's |
| `cache` | `cold` or `warm` |
| `run` | 1 to `RUNS` |
| `wallsecs` | what the user waits: from sending the job to getting the reply |
| `jobsecs` | the job's own `finishedtime - submittedtime` (the measure in the README's tables). For `kdbx`, the same as `wallsecs` |

`summary.q` reports the median, mean and range (slowest run minus fastest) of `jobsecs` for each configuration:
- **The median** is the typical figure.
- **A large range, or a mean well above the median,** means some runs were slowed down, often by other work on the machine.

## Reading the results

- **Threads in the framework:** no task calls `peach`. Extra threads in a secondary help where q spreads a single operation over its threads on its own: `sum`, `til` and grouped aggregations on large data. In practice 8 per secondary is best for warm work, and more only helps cold, disk-heavy work.
- **Oversubscription:** 16 × 8 is already twice homer's 64 logical CPUs, and 32 × 32 is 16 times. Those configurations are there on purpose, to show where adding more stops helping.
- **gc in the framework:** the secondaries already run `.Q.gc[]` after every task, so `-g 1` only changes when memory is given back *during* a task. In an earlier run it made no difference.
- **Cold vs warm:** only `vwap` reads from disk. `sumtil`'s cold and warm times should be about the same; if they're not, something else is affecting the runs.
- **Cold without sudo:** dropping each file's pages works on files no process is still mapping. To check a run really was cold, `fincore <a column file>` (from util-linux) shows how much of a file is in the cache.
- **The per-task cost:** every framework task pays for memory reads from `/proc`, the IPC, writing its result to disk and a `.Q.gc[]`. That cost is the same whatever the task, so it matters less as tasks get longer.
- **No memory cap:** these numbers show the framework's best case. To see the effect of the cap, run again with `GLOBAL_MEM_LIMIT` set in `bench.env`.
- **A shared machine:** other people's work on homer slows some runs down. That's why `summary.q` reports the median as well as the mean, and why it's best to run when `uptime` shows a low load.

## If something goes wrong

| Message | Cause |
|---|---|
| `set HDB_DIR in config/bench.env first` | `HDB_DIR` is empty: `default.env` sets it empty, so it has to be set in `bench.env` |
| `primary didn't start` | see `logs/bench/primary.log`. Usually port 45100 is still in use from an earlier run: `ss -ltnp \| grep 45100` |
| `not every secondary registered` | a secondary failed to start: see `logs/bench/sec*.log` |
| `'.task` in a KDB-X run | `src/approvedtasks.q` names its tasks differently: change `run1` in `baseline.q` to use those names |
| `Segmentation fault` in `summary.q`'s session | showing all of `rawresults` at once (hundreds of rows, wide console). Look at part of it instead, e.g. `20#rawresults` |