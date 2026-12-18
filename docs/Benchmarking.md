# Benchmarking

Scripts that time the same work run two ways, plain KDB-X with `peach` and the framework, so the framework's speed can be compared fairly and the effect of each setting seen on its own. There are two tests:
- **Speed** (`benchmarking.sh`): no memory cap; changes secondaries, threads, gc mode and page cache.
- **Memory cap** (`capped.sh`): everything inside the same hard memory cap (a cgroup), recording whether each run finished or was killed.

`runall.sh` runs every test, one after the other. All the scripts are in `src/benchmarking/`. The latest results, and what they mean for setting up the framework, are in the README: [Benchmarks](../README.md#benchmarks) and [Tuning performance](../README.md#tuning-performance).

## Quick start

Run everything from the repo's top folder.

### Everything at once

```bash
cd ~/internalWork/Parallelisation-Project

# 1. check every step works: one run of one small setup each (about 15 to 20 minutes)
QUICK=1 bash src/benchmarking/runall.sh

# 2. check the machine is quiet: a load average well under the CPU count (64)
uptime

# 3. the full set, in the background: about 9 to 10 hours, so overnight
nohup bash src/benchmarking/runall.sh > logs/bench/runall.out 2>&1 &
tail -f logs/bench/runall.out                    # one line as each step starts and finishes; Ctrl-C stops watching only

# 4. once it ends with "all done": every step's results and summary are in one folder
ls bench/2026.*/
cat bench/<that folder>/ohlc.summary.txt
```

### One task at a time

| Task | Test | Command | Time |
|---|---|---|---|
| `vwap` | speed, cold and warm, `-g 0`, 10 runs | `OUT=$PWD/bench/vwap.csv TASKS="vwap" bash src/benchmarking/benchmarking.sh` | about 2.5 hours |
| `sumtil` | speed, warm, `-g 0`, 10 runs | `OUT=$PWD/bench/sumtil.csv TASKS="sumtil" CACHES="warm" bash src/benchmarking/benchmarking.sh` | about 15 minutes |
| `ohlc` | speed, warm, `-g 0` and `-g 1`, 3 runs | `OUT=$PWD/bench/ohlc.csv TASKS="ohlc" CACHES="warm" SECS="8 16 32" THREADS_LIST="8 16 32 64" GCS="0 1" RUNS=3 bash src/benchmarking/benchmarking.sh` | about 1 hour |
| `ohlc` | speed, cold, `-g 0`, 3 runs | `OUT=$PWD/bench/ohlccold.csv TASKS="ohlc" CACHES="cold" SECS="8 16 32" THREADS_LIST="8 32 64" RUNS=3 bash src/benchmarking/benchmarking.sh` | about 1.5 hours |
| `hold` | under the memory cap | `OUT=$PWD/bench/hold.csv TASKS="hold" bash src/benchmarking/capped.sh` | about 15 minutes |
| `ohlc` | under the memory cap | `OUT=$PWD/bench/ohlccapped.csv TASKS="ohlc" bash src/benchmarking/capped.sh` | about 20 to 30 minutes |

- **`sumtil` reads nothing from disk,** so its cold and warm times match. Warm is enough, unless you want the check that they do: drop `CACHES="warm"` to run both (about 30 minutes).
- **`hold` only runs under the cap.** It does no real work, so it has no speed test.
- **Add `GCS="0 1"`** to any speed command to time `-g 1` as well. It doubles the time.
- **For a long one, use `nohup`,** so it carries on if your session drops:
  ```bash
  nohup env OUT=$PWD/bench/vwap.csv TASKS="vwap" bash src/benchmarking/benchmarking.sh > logs/bench/vwap.out 2>&1 &
  ```

Then summarise:
```bash
x src/benchmarking/summary.q bench/vwap.csv              # speed results
x src/benchmarking/cappedsummary.q bench/hold.csv        # memory-cap results
```

Run one test at a time: every test starts its primaries on the same port (45100).

## Everything at once: `runall.sh`

`runall.sh` runs four steps, one after the other. Each writes its CSV, its progress log and its summary into one new folder, `bench/<UTC date and time>/`, so a run's results never mix with older files.

| Step | What it runs | Settings | Time |
|---|---|---|---|
| `small` | speed: `vwap` and `sumtil` | `-g 0` and `-g 1`; `peach` 1/8/16/32; framework 1/8/16/32 × 1/8/16/32; cold and warm; 10 runs | about 5 to 6 hours |
| `ohlc` | speed: `ohlc`, warm | `-g 0` and `-g 1`; `peach` 8/16/32/64; framework 8/16/32 × 8/16/32/64; 3 runs | about 1 hour |
| `ohlccold` | speed: `ohlc`, cold | `-g 0`; `peach` 8/32/64; framework 8/16/32 × 8/32/64; 3 runs | about 1.5 hours |
| `capped` | memory cap: `hold` and `ohlc` | `peach` `-g 0` and `-g 1` at 8/16/32/64; framework 32 × 8 with and without `memestimate`; 3 runs | about 1 hour |

| Variable | Default | What it does |
|---|---|---|
| `STEPS` | `small ohlc ohlccold capped` | which steps to run, e.g. `STEPS="ohlc capped"` |
| `QUICK` | `0` | `1`: one run of one small setup per step, to check everything works |
| `DIR` | `bench/<UTC date and time>` | where the step files go |

Each step's files, in that folder:

| File | What it is |
|---|---|
| `<step>.csv` | the results |
| `<step>.out` | the step's progress log |
| `<step>.summary.txt` | the summary: `summarised` and `spread`, or `bysetup` and `runs` for `capped` |

If a step fails, the rest still run, and the last line of the log names any that failed. The `small` step takes most of the time. To shorten it, change its `"RUNS=10"` in `runall.sh` to `"RUNS=5"` (about 3 hours).

## The speed test

### What it tests

Each question below is answered by changing one setting while the others stay the same.

| Question | Setting changed | Values |
|---|---|---|
| How much faster is the framework with more secondaries? | secondaries (`NUM_SECONDARYS`) | 1, 8, 16, 32 |
| Do extra threads help, in `peach` and in each secondary? | threads (`-s`, `THREADS`) | 1, 8, 16, 32 by default; 64 with `THREADS_LIST` |
| Does garbage collection mode matter? | gc (`-g`, `GC_MODE`) | 0 (q's default) by default; 1 as well with `GCS="0 1"` |
| How much of the time is reading from disk? | page cache | cold (emptied before each run), warm (filled by an untimed run first) |
| How does it compare with plain KDB-X? | mode | `kdbx` (one process, `peach`), `framework` |

The workloads, all in `src/approvedtasks.q`:

| Task | What it does | Why |
|---|---|---|
| `vwap` | VWAP by `date,sym`, one HDB day per task, over every day in the HDB (50) | light, reads from disk: shows the effect of the page cache |
| `sumtil` | `sum til 50000000`, 50 times | pure compute, about 400MB per task: shows the cost of each task and of the gc. It reads nothing from disk, so its cold and warm times should match, which makes it a control |
| `ohlc` | one HDB day per task: as-of joins of trades to quotes, then 1-minute bars with spreads and markouts | heavy and realistic, about 12s and 1.8GB per task on one thread: shows how the framework does when the work, not the per-task cost, dominates |

With no settings changed, `benchmarking.sh` runs:
- **plain KDB-X:** 4 thread counts = 4 configurations;
- **the framework:** 4 secondary counts × 4 thread counts = 16 configurations.

Each one runs `vwap` and `sumtil`, cold and warm, 10 timed runs each. That's 800 timed runs, about 2.5 to 3 hours: nearly all of it cold `vwap`, which reads the whole HDB from disk each time (about 25 to 60 seconds a run, against under 10 seconds warm). The largest configuration, 32 secondaries × 32 threads, is 1,024 threads, far more than a shared machine's CPUs. `GCS="0 1"` adds the `-g 1` configurations and doubles the time.

`ohlc` isn't in the default set: at about 12s per task, one KDB-X run on 1 thread takes 10 minutes. Run it with fewer setups, as in [Quick start](#one-task-at-a-time).

### The files

| File | What it does |
|---|---|
| `src/benchmarking/runall.sh` | Runs every test, one after the other, into one folder. See [Everything at once](#everything-at-once-runallsh). |
| `src/benchmarking/benchmarking.sh` | Runs the speed matrix. Loads `config/default.env`, then `config/benchmarking.env`, then runs `baseline.q` once for each KDB-X configuration. For each framework configuration it starts a fresh primary with that many secondaries, threads and gc mode, runs `benchjob.q` against it, waits for the primary to exit, and deletes the task results. |
| `src/benchmarking/baseline.q` | Plain KDB-X, started with the `-s` and `-g` being tested. Loads `src/approvedtasks.q` and the HDB, then runs each task with `peach` over its args and appends one row per timed run to the CSV. |
| `src/benchmarking/benchjob.q` | The framework client. Connects to the running primary, waits for every secondary to register, then submits each task as one job (`.primary.newjob`, which waits until the job is done) and appends one row per timed run. At the end it tells the primary to exit, which stops its secondaries. |
| `src/benchmarking/dropcache.sh` | Empties the page cache before each cold run, so the HDB has to be read from disk again. With passwordless sudo it drops the whole page cache. Otherwise it asks the kernel to drop each HDB file's pages (`posix_fadvise`), which needs no root. `baseline.q` and `benchjob.q` run it with `bash`. |
| `src/benchmarking/summary.q` | Reads the CSV (or a file given after the script name). Prints `summarised`, each configuration's median and mean with cold and warm side by side; then `spread`, each configuration's run count, median, mean, fastest, slowest and range; then the README's three benchmark tables, ready to paste. All three tables, and `rawresults` (every run), stay in the q session to query. |
| `config/benchmarking.env` | The benchmark's settings, loaded after `default.env`. See below. |

Each task's args, one task per item, are in the `args` dictionary at the top of both `baseline.q` and `benchjob.q`: `vwap` and `ohlc` take the HDB's dates, `sumtil` takes `50#50000000`.

### What happens in one framework configuration

1. `benchmarking.sh` starts `src/primary.q` on `PRIMARY_PORT` (45100), with `NUM_SECONDARYS`, `THREADS` and `GC_MODE` set for this configuration.
2. The primary spawns its secondaries, each with `-s <THREADS>`, and with `-g <GC_MODE>` when `GC_MODE` is set.
3. `benchjob.q` waits until every secondary has registered as free.
4. For each task, cold then warm:
   - **warm:** one untimed job first, so the HDB pages are cached and the secondaries have run once;
   - **`RUNS` timed jobs** (10 by default). Before each cold one, `dropcache.sh` empties the page cache. Each job's two times are appended to the CSV.
5. `benchjob.q` tells the primary to exit. Its `.z.exit` stops the secondaries, then `benchmarking.sh` deletes `bench/taskresults` and moves on to the next configuration.

The KDB-X runs follow the same pattern without a primary: one q process, started with the `-s` and `-g` being tested, using `peach` over the same args.

### Settings: `config/benchmarking.env`

| Setting | Value | Why |
|---|---|---|
| `PRIMARY_PORT` | 45100 | away from a primary you may already have running on 45000 |
| `GLOBAL_MEM_LIMIT` | empty (no cap) | measures parallel speed. Under the 4GB cap, 16 `sumtil` tasks (about 6.4GB) would pause dispatch, so you'd be timing the gating instead |
| `LOCKDOWN` | 0 | `benchjob.q` and `cappedjob.q` read each job's figures with a lambda, and stop the primary with `exit` |
| `TABLE_DIR` | empty | jobs aren't saved or loaded, so each configuration starts clean |
| `PURGE_INTERVAL_SECS`, `JOBS_MAX_*`, `LOG_AGE_DAYS` | empty | nothing is deleted part-way through a run |
| `LOG_DIR` | `logs/bench` | keeps the benchmark's logs apart |
| `RESULTS_DIR` | `bench/taskresults` | deleted after each configuration |
| `TASK_TIMEOUT_MS` | 600000 (10 minutes) | a slow cold run on 1 secondary mustn't time out |
| `HDB_DIR` | your HDB | `vwap` and `ohlc` need it; the secondaries and `baseline.q` both load it |

`benchmarking.sh` sets `NUM_SECONDARYS`, `THREADS` and `GC_MODE` itself for each configuration.

### Running it

A quick check first, of one small configuration (about a minute):
```bash
OUT=$PWD/bench/check.csv SECS="8" THREADS_LIST="1" CACHES="warm" TASKS="sumtil" RUNS=1 bash src/benchmarking/benchmarking.sh
x src/benchmarking/summary.q bench/check.csv
rm bench/check.csv
```

Then the default matrix (`vwap` and `sumtil`), in the background, about 2.5 to 3 hours:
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
| `OUT` | `bench/results.csv` | `OUT=$PWD/bench/ohlc.csv` (an absolute path: loading the HDB changes directory) |
| `GCS` | `0` | `GCS="0 1"` |
| `SECS` | `1 8 16 32` | `SECS="8 16"` |
| `THREADS_LIST` | `1 8 16 32` | `THREADS_LIST="8 16 32 64"` |
| `CACHES` | `cold warm` | `CACHES="warm"` |
| `TASKS` | `vwap sumtil` | `TASKS="ohlc"` |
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

### Output

The CSV has one row per timed run:

| Column | What it is |
|---|---|
| `time` | when the run finished |
| `mode` | `kdbx` or `framework` |
| `task` | `vwap`, `sumtil` or `ohlc` |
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

Its README tables at the end only cover `vwap` and `sumtil`. On a file without both, they stop with `'type`, after `summarised` and `spread` have printed: read the figures from those two.

### Reading the results

- **Threads in the framework:** no task calls `peach`. Extra threads in a secondary help where q spreads a single operation over its threads on its own: `sum`, `til`, grouped aggregations and joins on large data. A task run by `peach` can't use threads itself, which is part of why the framework does well on heavy tasks. In practice 8 per secondary is best for warm work, and more only helps cold, disk-heavy work.
- **Oversubscription:** 16 × 8 is already twice homer's 64 logical CPUs, and 32 × 32 is 16 times. Those configurations are there on purpose, to show where adding more stops helping.
- **gc:** the secondaries already run `.Q.gc[]` after every task, so `-g 1` only changes when memory is given back *during* a task: within 5% on `vwap` and `sumtil`, 14 to 20% on `ohlc`. For `peach`, `-g 1` costs more the more threads it has, as they all share one process.
- **Cold vs warm:** only `vwap` and `ohlc` read from disk. `sumtil`'s cold and warm times should be about the same; if they're not, something else is affecting the runs.
- **Cold without sudo:** dropping each file's pages works on files no process is still mapping. To check a run really was cold, `fincore <a column file>` (from util-linux) shows how much of a file is in the cache.
- **The per-task cost:** every framework task pays for memory reads from `/proc`, the IPC, writing its result to disk and a `.Q.gc[]`. That cost is the same whatever the task, so it matters less as tasks get longer.
- **No memory cap:** these numbers show the framework's best case. The memory-cap test below shows what happens under a hard cap.
- **A shared machine:** other people's work on homer slows some runs down. That's why `summary.q` reports the median as well as the mean, and why it's best to run when `uptime` shows a low load.

## The memory-cap test

### What it tests

Whether each setup finishes under a hard memory cap, and how fast. Every setup runs inside a cgroup with the same `MemoryMax` (32GB by default) and no swap, so a process that goes over is killed by the kernel (exit code 137) rather than swapping.

| Setup | Settings |
|---|---|
| plain KDB-X | `peach`, `-g 0` and `-g 1`, at 8, 16, 32 and 64 threads by default |
| the framework, with an estimate | 32 secondaries × 8 threads, `-g 0`, `GLOBAL_MEM_LIMIT` 26GB; each job passes `memestimate` |
| the framework, without one | the same, but the primary has to learn each task's size from its first job |

Two workloads:

| Task | What it does | Why |
|---|---|---|
| `hold` | holds `HOLD_MB` (2048) for `HOLD_SECS` (5), `HOLD_N` (32) times | exact, known memory per task: a clean "killed or not". 32 at once is about 64GB |
| `ohlc` | as in the speed test, about 1.8GB per task, 50 tasks | real work under the same cap |

The KDB-X runs use their own `hold`, defined in `cappedbase.q`, which waits in q: a `peach` thread can't call `system "sleep"` (`'sys`). The framework's secondaries run tasks on their main thread, so they use the one in `approvedtasks.q`.

The full default set is 48 KDB-X runs (most killed within seconds) and 12 framework runs: about an hour.

### The files

| File | What it does |
|---|---|
| `src/benchmarking/capped.sh` | Runs the test. Starts each KDB-X run in a fresh `systemd-run --user --scope` with the cap, and records `ok` (exit 0), `killed` (137) or `error`. For each framework setup, starts the primary in a capped scope (its secondaries inherit the cgroup) with `GLOBAL_MEM_LIMIT` and `CGROUP_MEM_LIMIT` set, then runs `cappedjob.q` against it. |
| `src/benchmarking/cappedbase.q` | Plain KDB-X: loads the tasks and the HDB, runs one task type with `peach` once, and prints the seconds taken. If the kernel kills it, nothing is printed. |
| `src/benchmarking/cappedjob.q` | The framework client. For each task type, submits `RUNS` jobs, with or without `memestimate`. For each job it records the time, and from the primary: how many times dispatch paused and for how long, the cgroup's OOM kills, retries, and the most tasks running at once. There's no warm-up job, so run 1 is the first time the primary sees the task type. |
| `src/benchmarking/cappedsummary.q` | Reads `bench/capped.csv` (or a file given after the script name). Prints `bysetup`, each setup's runs, how many finished, were killed or errored, the median and slowest of the runs that finished, and the framework's pauses, kills, retries and most tasks at once; then `runs`, every run. |

### Settings

| Variable | Default | What it is |
|---|---|---|
| `OUT` | `bench/capped.csv` | the results file |
| `TASKS` | `hold ohlc` | which tasks |
| `RUNS` | `3` | runs per setup |
| `CAP` | `34359738368` (32GB) | the cgroup's `MemoryMax`, for every setup |
| `FWCAP` | `27917287424` (26GB) | the framework's `GLOBAL_MEM_LIMIT`, below the cap so it pauses before the kernel kills |
| `GCS` | `0 1` | KDB-X's gc modes |
| `THREADS_LIST` | `8 16 32 64` | KDB-X's thread counts; `""` skips KDB-X |
| `FWGC`, `SECS`, `FWTHREADS` | `0`, `32`, `8` | the framework's gc, secondaries and threads |
| `ESTIMATES` | `1 0` | `1`: jobs pass `memestimate`; `0`: they don't; `""` skips the framework |
| `HOLD_N`, `HOLD_MB`, `HOLD_SECS` | `32`, `2048`, `5` | the `hold` job |
| `HOLD_EST`, `OHLC_EST` | `2300000000`, `2000000000` | the `memestimate` sent for each, in bytes: a task's peak plus about 10%. Measure a new task with `\ts` on one task on a q console |

### Running it

It needs a systemd user session that can cap memory. To check, this should print `Killed` and exit with 137:
```bash
systemd-run --user --scope -p MemoryMax=1G -p MemorySwapMax=0 env QHOME=$KDBX_HOME $KDBX_HOME/bin/q -q <<< 'a:til 500000000; -1 "survived"; exit 0'
echo $?
```
`systemd-run` starts programs directly, so a shell alias like `x` won't work there: use `$KDBX_HOME/bin/q`.

`RETRY_REASONS` in `config/default.env` must include `oom`, or a framework task killed in a first job fails instead of being retried.

A quick check, then the full test:
```bash
OUT=$PWD/bench/cappedcheck.csv TASKS="hold" GCS="0" THREADS_LIST="32" ESTIMATES="1" RUNS=1 bash src/benchmarking/capped.sh
x src/benchmarking/cappedsummary.q bench/cappedcheck.csv      # peach killed, the framework ok in about 17s
rm bench/cappedcheck.csv

uptime
nohup bash src/benchmarking/capped.sh > logs/bench/capped.out 2>&1 &
tail -f logs/bench/capped.out
x src/benchmarking/cappedsummary.q                            # once it ends with "done: results in ..."
```

Only part of it:
```bash
TASKS="hold" bash src/benchmarking/capped.sh                            # one task
ESTIMATES="" bash src/benchmarking/capped.sh                            # KDB-X only
THREADS_LIST="" bash src/benchmarking/capped.sh                         # the framework only
THREADS_LIST="" SECS="16" ESTIMATES="1" bash src/benchmarking/capped.sh # another framework setup: 16 x 8, with an estimate
```
Without `OUT`, each of these appends to `bench/capped.csv`, so the summary shows them alongside earlier runs.

### Output

`bench/capped.csv` has one row per run:

| Column | What it is |
|---|---|
| `time`, `mode`, `task`, `gc`, `secondaries`, `threads`, `run` | as in the speed test |
| `estimate` | `1` if the job passed `memestimate`; always `0` for `kdbx` |
| `status` | `ok`, `killed` (the kernel's OOM killer), `failed` (a framework task failed for good), `refused` (the primary refused the job) or `error` |
| `secs` | the run's time; empty if it didn't finish |
| `pauses`, `pausedsecs` | framework only: how many times dispatch paused, and for how long, during the job |
| `oomkills` | framework only: secondaries the kernel killed during the job |
| `retries` | framework only: tasks retried during the job |
| `maxrunning` | framework only: the most tasks running at once |

### Reading the results

- **`killed` for `kdbx`** means the whole process was killed: every thread's work was lost.
- **The framework with an estimate** should show `oomkills` 0 and `maxrunning` about `framework cap ÷ the estimate`: dispatch only sends what fits. `pauses` stays 0 when the estimate holds it back before real memory reaches `framework cap`.
- **Without an estimate,** run 1 of each task type sends a task to every secondary. If that goes over the cap, you'll see `oomkills` and `retries`, and a slower run 1: the killed tasks are retried one at a time. Later runs use what the primary learned and match the runs with an estimate.
- **`maxrunning` reads low for jobs with retries:** a retried task's start time is replaced by its retry's, so its first attempt drops out of the count.
- **Page cache counts towards the cgroup.** The test runs warm, so the HDB is already cached by earlier runs outside the cgroup, and the cap measures the tasks' own memory.

## If something goes wrong

| Message | Cause |
|---|---|
| `set HDB_DIR in config/benchmarking.env first` | `HDB_DIR` is empty: `default.env` sets it empty, so it has to be set in `benchmarking.env` |
| `primary didn't start` | see `logs/bench/primary.log`. Usually port 45100 is still in use from an earlier run, or two tests are running at once: `ss -ltnp \| grep 45100` |
| `not every secondary registered` | a secondary failed to start: see `logs/bench/sec*.log` |
| `FAILED: see bench/<folder>/<step>.out` from `runall.sh` | that step stopped part-way; the rest still ran. Its `.out` says why |
| `'.task` in a KDB-X run | `src/approvedtasks.q` names its tasks differently: change `run1` in `baseline.q` to use those names |
| `'length` in `baseline.q` or `benchjob.q` | the `args` dictionary has a different number of keys and values: every task type needs its args |
| `Segmentation fault` in `summary.q`'s session | showing all of `rawresults` at once (hundreds of rows, wide console). Look at part of it instead, e.g. `20#rawresults` |
| `'type` at the end of `summary.q` | its README tables only cover `vwap` and `sumtil`; `summarised` and `spread` above it are complete |
| `Failed to find executable x` from `systemd-run` | `x` is a shell alias: use `$KDBX_HOME/bin/q` |
| `error` rows in `capped.csv` with `'sys` in `logs/bench/capped.log` | a task called `system` inside a `peach` thread. `cappedbase.q` redefines `hold` to avoid this; a new task must avoid `system` too |
| the framework's run 1 is slow, with `oomkills` and `retries` | no `memestimate`, and the first job went over the cap: see [Reading the results](#reading-the-results-1) |