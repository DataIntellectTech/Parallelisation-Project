# Parallelisation-Project
Build a pure q parallelisation framework with a primary process that can spin up secondary processes to complete jobs


## Overview

One **primary** process and N **secondary** processes run on one machine.

- **The primary** owns the task queue. It decides which task runs where and watches memory against one cap for the primary and every secondary together (`GLOBAL_MEM_LIMIT`). It holds back new work while memory is over that cap.
- **The secondaries** run tasks, one at a time. They report back to the primary: status, memory, results. After each task they run `.Q.gc[]`, so its memory is returned before the next one.
- **Jobs:** work is submitted as a job, one task type and a list of args. The primary makes one task per arg and spreads them across the secondaries. Each secondary saves its result to disk and returns only the path, so results never pass through the primary.
- **Global memory cap:** the primary reads its own and every secondary's memory every second, busy secondaries included. While the total is over `GLOBAL_MEM_LIMIT`, no new task is sent; dispatch resumes once memory falls back under. Tasks already running carry on.

## Getting started

**Pre-requisites**
- KDB-X, with `KDBX_HOME` set. The framework uses its `kx.log`, `di.timer` and `di.os` modules.
- Linux. Memory figures are read from `/proc`, and the kernel's memory cap uses cgroups v2.
- For the kernel's memory cap, a systemd user session (`systemd-run --user`). This part is optional: without it, start with `USE_CGROUP=0` and only the framework's cap applies.

**Set up:**
```bash
git clone git@github.com:DataIntellectTech/Parallelisation-Project.git
cd Parallelisation-Project
```
Then edit `config/default.env`. These are the settings to look at first:

| Setting | What it is |
|---|---|
| `PRIMARY_PORT` | the port the primary listens on |
| `NUM_SECONDARYS` | how many secondaries the primary starts |
| `GLOBAL_MEM_LIMIT` | the framework's memory cap in bytes, for the primary and every secondary together; empty means no cap |
| `CGROUP_MEM_LIMIT` | the kernel's memory cap in bytes, used when starting under a cgroup: above it, the kernel kills a secondary. Must be above `GLOBAL_MEM_LIMIT`, roughly x1.25 |
| `RESULTS_DIR` | where task results are saved |
| `TASK_TYPES` | the task types users may run |
| `HDB_DIR` | an HDB for the secondaries to load, if your tasks need one |
| `LOCKDOWN` | `1` (default) limits what connecting processes can call: see [Access](#access) |
| `USER_FUNCS` | the functions users can call when `LOCKDOWN=1` |
| `SEC_CODE` | the code a secondary must send to register; change it from the default on a real deployment |

Settings for [restarts](#restarts) and [housekeeping](#housekeeping) are described in their own sections.

Run every command from the repo's top folder, as the scripts load files by relative path.

## Starting the primary

Load the config into the environment first, in every terminal you use:
```bash
# source env vars
set -a; source config/default.env; set +a

# start with no cap useful for development
x src/primary.q -p $PRIMARY_PORT

# start with cgroups and a memory cap
systemd-run --user --scope -p MemoryMax=$CGROUP_MEM_LIMIT -p MemorySwapMax=0 $KDBX_HOME/bin/q src/primary.q -p $PRIMARY_PORT
```

There are two caps. `GLOBAL_MEM_LIMIT` is the framework's: above it, dispatch pauses. `CGROUP_MEM_LIMIT` is the kernel's: above it, the kernel kills a process in the cgroup (a secondary, never the primary). The kernel's cap must be higher. With swap off, the kernel acts the moment a process tries to go past its cap, so if the two were equal, the framework would never get to pause. The gap gives tasks already running room to keep growing after dispatch has paused. Every secondary sets its `oom_score_adj` to 1000 when it starts, and the primary keeps 0, so when the cgroup runs out of memory the kernel picks a secondary.

Or use the scripts, which load the config themselves and run the primary in the background:
```bash
bin/startprimary.sh                  # under a cgroup capped at CGROUP_MEM_LIMIT
USE_CGROUP=0 bin/startprimary.sh     # without the kernel's cap
bin/startsecondary.sh 9              # start one more secondary by hand (it reads SEC_CODE from the config)
bin/stopall.sh                       # stop the primary and every secondary for this config
```
Each script takes the config file as its last argument (default `config/default.env`). Logs go to `logs/`, and the primary's pid to `logs/primary.pid`. To check the kernel's cap on a running primary:
```bash
cat /sys/fs/cgroup$(cut -d: -f3 /proc/$(cat logs/primary.pid)/cgroup)/memory.max
```

When the primary starts, it loads any saved jobs and tasks (see [Restarts](#restarts)), runs housekeeping, then spins up its secondaries itself: 8 by default.

To check that it's up, in the primary:
```q
.primary.showstatus[]      / memory, dispatch, every secondary and the task counts
```

### Stopping primary and secondaries
To stop everything, quit the primary (`\\`): it saves the `jobs` and `tasks` tables, asks its secondaries to exit, and kills any still running after `STOP_GRACE_PERIOD_SECS`. To start one more secondary from the primary, use `.primary.spawn <next available id>`. From a shell, `bin/stopall.sh` stops everything the same way, and kills anything still running after the grace period.

## Running a job

Work is submitted as **jobs**, from any q session connected to the primary. A job is one task type and a list of args: the primary makes one task per arg and runs them across the secondaries.
```q
h:hopen 45000

/ one job, three tasks: the call waits until the job finishes
r:h(`.primary.newjob; `sumtil; 1000 2000 3000; ()!())
r`jobid                          / the job's id
raze get each r`resultpaths      / the results: one file per task, in task order
r`helpmsg                        / how to load them, and how to get the paths again later

/ the paths again, any time later
h(`.primary.jobpaths; r`jobid)
```
- **A sync call (`h(...)`)** waits until the job finishes, then returns `jobid`, `resultpaths` and `helpmsg`. If the job fails, the call throws `job N failed: ...`, naming the task that failed and why. While you wait, the primary carries on as normal: dispatching, and answering other users.
- **An async call (`neg[h](...)`)** runs the job and returns nothing. Find the job in the `jobs` table (below), then get its paths with `.primary.jobpaths` once it's done. Use this for long jobs you don't want to wait for.
- **On the primary's console,** `.primary.newjob` returns the job id straight away.

For several inputs per task, pass a table: each row becomes one task's args, as a dict.

**Params,** for every task of the job (`()!()` for none):

| Param | Type | Default | Meaning |
|---|---|---|---|
| `priority` | int | 0 | higher goes first; ties go oldest first |
| `timeout` | time | `TASK_TIMEOUT_MS` | a task running longer than this has its secondary killed |
| `retriesmax` | int | `TASK_RETRIES_MAX` | how many retries, for the reasons in `RETRY_REASONS` |
| `memestimate` | long | learnt | the memory each task is expected to use, in bytes; learnt from earlier tasks of the type if not given |

For example:
```q
h(`.primary.newjob; `vwap; 2014.04.21 2014.04.22; ([priority:10; timeout:00:00:30.000]))
```

**Other calls:**
```q
h(`.primary.gettable; `jobs)                                          / the jobs table: query it in your own process
select taskid, state, reason, err from h(`.primary.gettable; `tasks) where jobid=7
h(`.primary.status; ::)                                               / the status as a dict
h(`.primary.spawn; 9)                                                 / start one more secondary
```
Only the functions in `USER_FUNCS` can be called: see [Access](#access).

**A job is refused before anything runs** (the call errors and no task is made) if:
- its task type isn't approved, or it has no args;
- a param is unknown, or of the wrong type (`priority` and `retriesmax` accept any whole number);
- earlier tasks of its type needed at least `GLOBAL_MEM_LIMIT`, so it could never fit;
- any of its args were killed for memory before, under a kernel cap (`CGROUP_MEM_LIMIT`) at least as
  high as now. Raising that cap lets them run again.

**A job fails** as soon as one of its tasks fails for good, that is, after any retries. Its queued tasks
are then cancelled and never sent; tasks already running finish. `err` on the job says which task failed
and why, and a user waiting on the job gets the same error.

**Results** are saved under `RESULTS_DIR/<jobid>/<taskid>`. A task made on the primary's console with
`.primary.newtask`, outside a job, goes under `RESULTS_DIR/nojob/<taskid>`. Old jobs and their results are
deleted by [housekeeping](#housekeeping).

Each job and its tasks record the user who submitted it (`.z.u`: the name the client gives, not checked).

More detail, including the memory estimate and every error message, is in [Jobs](docs/jobs.md).

**Adding a task type:**
1. Add the function to `src/approvedtasks.q`. It takes exactly one argument; for several inputs, use a dict.
2. Add its name to `TASK_TYPES`.
3. Restart.

## Access

With `LOCKDOWN=1` (the default), a process connecting to the primary can only call:
- **users:** the functions in `USER_FUNCS`;
- **secondaries:** `.primary.register`, `.primary.heartbeatcheck` and `.primary.taskupdate`. To register, a secondary must send `SEC_CODE`, and an id that's already running can't register again.

A call must be a function name and its args, e.g. `h(`.primary.status; ::)`. Anything else is refused, the reason is sent back, and the primary logs a warning:
- q code sent as a string (`h"..."`), or a lambda (`h({...}; x)`);
- a function that isn't on the caller's list.

HTTP to the primary's port always gets `403 Forbidden`. The primary's own console and its timers aren't affected.

| Setting | What it is |
|---|---|
| `LOCKDOWN` | `1` limits calls as above; `0` lets anyone connecting run anything (the integration tests use this) |
| `USER_FUNCS` | the functions users can call, comma separated |
| `SEC_CODE` | the code a secondary sends to register. `config/default.env` is in git, so on a real deployment set it in a config only the primary's OS user can read |

This limits what can be called, not who can connect: `.z.u` is whatever name the client sends, and anyone on the machine who knows `SEC_CODE` can register a secondary.

## Restarts

The `jobs` and `tasks` tables are saved to `TABLE_DIR` whenever a job finishes and when the primary stops. They're loaded back when it starts, so job ids, result paths and the learnt memory estimates survive a restart.
- Jobs and tasks that were running when the primary stopped are marked `failed`, with `err` "primary restarted" (their tasks get reason `restart`). Submit them again.
- New jobs and tasks carry on from the highest saved ids, so an id is never reused.
- `.primary.jobpaths` still works for a job that finished before the restart, until housekeeping deletes it.

| Setting | What it is |
|---|---|
| `TABLE_DIR` | where the tables are saved; empty means nothing is saved or loaded |
| `SAVED_TABLES` | which tables to save, comma separated (default `jobs,tasks`) |

## Housekeeping

Old jobs, their results and old logs are deleted when the primary starts, and every `PURGE_INTERVAL_SECS` after that.
- **Jobs and results:** first, any job that finished (done or failed) more than `JOBS_MAX_AGE_SECS` ago; then the oldest finished jobs over `JOBS_MAX_ROWS`. Deleting a job removes its `RESULTS_DIR/<jobid>` folder, its tasks and its row. A running job is never deleted.
- **Logs:** `.log` files directly in `LOG_DIR` that were last written more than `LOG_AGE_DAYS` whole days ago, except any a running process is still writing to.

Either can be run by hand on the primary's console:
```q
.primary.purgeresults[]      / returns how many jobs it deleted
.primary.purgelogs[]         / returns how many log files it deleted
```

| Setting | What it is | Empty means |
|---|---|---|
| `JOBS_MAX_AGE_SECS` | how long a finished job and its results are kept | no age limit |
| `JOBS_MAX_ROWS` | the most finished jobs kept | no row limit |
| `PURGE_INTERVAL_SECS` | how often the purge runs | only at start-up |
| `LOG_AGE_DAYS` | how old a log file can get | logs are never deleted |

## Status

`.primary.status[]` returns a snapshot of the primary as a dict, for code to read. From another process, call it as `h(`.primary.status; ::)`.

| Key | What it holds |
|---|---|
| `time`, `uptime` | when the snapshot was taken (UTC) and how long the primary has been running |
| `memory` | `total` in use (the primary plus every live secondary, RssAnon, bytes), `cap` (`GLOBAL_MEM_LIMIT`), `headroom` (cap minus total), `primary` (the primary's own) |
| `dispatch` | `paused`, `pausecount`, `pausedtotal` (includes the current pause), `pausedsince` |
| `secondaries` | one row per secondary: id, pid, status, spawned, current task, rssanon, restarts, time since its last heartbeat (`lastseen`) |
| `seccounts` | how many secondaries are free, busy, stale and closed |
| `taskcounts` | how many tasks are queued, dispatched, running, done and failed |

`.primary.showstatus[]` prints the same snapshot for a person at the console:

    == primary status 2026.11.13D13:51:09.408361778  uptime 0D00:01:29.987809969 ==
    memory: 17MB in use, 4096MB cap, 4079MB headroom
    dispatch: running, paused 0 times for 0D00:00:00.000000000
    secondaries: 8 free, 0 busy, 0 stale, 0 closed
    id pid     status spawned task memmb restarts lastseen
    ----------------------------------------------------------
    1  3775257 free   1            2.1   0        00:00:00.641
    ...
    tasks: 0 queued, 0 dispatched, 0 running, 1 done, 1 failed

A closed secondary keeps its last memory reading in the table but is not counted in the total.

## Failures

- **Errors** in a task's own code are reported (`failed`, reason `error`) and not retried.
- **A secondary that dies mid-task:** its task fails as `lost` and is retried on another
  secondary. The secondary is restarted, up to `RESPAWN_MAX` times.
- **A task that runs too long:** it fails as `timeout` and isn't retried. Its secondary is
  killed, since a busy q process can't be interrupted, and then restarted.
- **A secondary the kernel kills for memory** (over `CGROUP_MEM_LIMIT`): its task fails as `oom`
  and isn't retried, since the same args would need the same memory again. Its `memafter` records
  the kernel's cap. The secondary is restarted, up to `RESPAWN_MAX` times.
- **The primary stops** while jobs are running: on restart, those jobs and their unfinished tasks are
  marked `failed` (reason `restart`). See [Restarts](#restarts).

Per task, `timeout` and `retriesmax` can be set when it's submitted; otherwise
`TASK_TIMEOUT_MS` and `TASK_RETRIES_MAX` apply:
```q
.primary.newtask ([tasktype:`sleep; args:10; timeout:00:00:02.000; retriesmax:1i])
```
More detail, including the order things happen in, is in [How it works](docs/howitworks.md#failures), and how a memory kill is spotted is in [Memory kills](docs/howitworks.md#memory-kills).

## Memory polling

All memory figures come from the kernel, in `/proc/<pid>/status`, in bytes. The framework doesn't use `.Q.w[]`: the kernel's figures are what it actually enforces, and they can be read from outside a process, which matters because a secondary running a task can't answer.

| Figure | What it counts, in q terms |
|---|---|
| RssAnon | q's heap: vectors, tables, dicts and query results held in memory, plus IPC buffers. What `.Q.gc[]` gives back |
| RssFile | memory-mapped files: HDB column files a query has touched, and anything `get` maps rather than copies. Shared between processes, and the kernel can drop it under pressure |
| VmRSS | the two together |
| VmHWM | the highest VmRSS since the peak was last reset |

**Who reads what, and when**
- **The primary,** every second: its own RssAnon and every live secondary's, in one read, including busy secondaries, since nothing is asked of them. Each secondary's figure is kept in `secondaries`, and the total as a row in `memhistory` (the last `MEM_HISTORY_MAX` rows).
- **Each idle secondary,** every couple of seconds: sends its RssAnon with its heartbeat.
- **Each task,** recorded by its secondary:
  - `membefore`: RssAnon just before the task. The peak is reset (`clear_refs`) at the same moment
  - `memafter`: VmHWM at the end, the task's peak. RssAnon is only a snapshot of one moment, and would miss a spike while the task runs
  - `memaftergc`: RssAnon after the `.Q.gc[]` that follows the task. The primary uses it straight away, so freed memory counts before the next poll.

**The global cap.** While the total (the primary plus every live secondary) is over `GLOBAL_MEM_LIMIT`, dispatch sends nothing new. It resumes when the total falls back under. Each pause and resume is logged, and counted in `.primary.pausecount` and `.primary.pausedtotal`. Tasks already running are never stopped: the cap only holds back new ones. `.primary.pausedtotal` covers finished pauses; one still in progress started at `.primary.pausedsince`. Under a cgroup, the kernel's own cap (`CGROUP_MEM_LIMIT`) sits above this one, so the framework pauses before the kernel has to kill anything.

```q
-5#memhistory                                       / the last 5 readings: total, primary, secondaries, busy
select id, status, rssanon, memtime from secondaries
.primary.pausecount                                 / how many times dispatch has paused
```

**A known overstatement.** A task's `memafter − membefore` includes file pages it read: the peak counts them, but "before" doesn't. For a task that reads an HDB, that's the heap it used **plus** the pages it touched: on a 31-day query, about 145MB more. For tasks that only compute, it's accurate. The kernel keeps no peak for the heap alone, and q's `.Q.w[]`peak` can't be reset for each task, so VmHWM is the only per-task peak available. The error is on the safe side: the cgroup counts file pages too, and an estimate that's too high holds tasks back rather than letting too many run.


## Tests

```bash
tests/run.sh tests/unit          # unit specs (qspec)
bash tests/integration.sh        # end to end: starts a real primary and secondaries, using config/integration.env
```
The integration tests run with `LOCKDOWN=0` (in `config/integration.env`), except `lockdown_spec.q`, which switches it on.

## Benchmarks

The same work run as plain KDB-X with `peach`, and through the framework, on homer (64 logical CPUs: 32 physical cores on 2 sockets), with no framework memory cap. Every setup was run with q's default gc (`-g 0`) and again with `-g 1`.
- **Warm:** the HDB is already in the page cache.
- **Cold:** the page cache is emptied before each run, so the HDB is read from disk.

Each result is **median / mean** in seconds, from 10 runs. The median is the middle run, so a slow run caused by other work on the machine barely moves it; the mean includes every run. Where the two are close, the figure is steady. Where the mean is well above the median, some runs were much slower.

- **`vwap`:** the VWAP by `date,sym` for each of the HDB's 50 days, one day per task. It reads from disk.
- **`sumtil`:** `sum til 50000000`, 50 times. Pure compute, about 400MB per task, so cold and warm should be the same: a check that emptying the cache only affects disk reads.

**In short**
- **The best framework setups beat the best `peach` on `vwap`:** about 20 to 25% faster warm (0.39s to 0.41s against 0.51s), and about 1.4 times faster cold (24.93s against 35.91s).
- **`peach` is about twice as fast on `sumtil`** (0.41s against 0.80s), because each framework task gives its memory back to the OS after it finishes.
- **Threads per secondary matter most:** 8 is best for warm work, and more threads in fewer secondaries is best for cold, disk-heavy work.
- **gc mode makes no real difference to the framework.** It makes `peach` 3 to 6 times slower on `sumtil`.

**The main comparisons** (`-g 0`; median / mean, seconds):

| | `vwap`, warm | `vwap`, cold | `sumtil` |
|---|---|---|---|
| KDB-X, 1 thread | 3.18 / 3.18 | 55.72 / 55.69 | 4.20 / 4.20 |
| KDB-X, `-s 8` (`peach`) | 0.58 / 0.58 | 41.01 / 41.38 | 0.73 / 0.73 |
| KDB-X, `-s 16` (`peach`) | 0.51 / 0.51 | 40.96 / 41.06 | 0.47 / 0.47 |
| KDB-X, `-s 32` (`peach`) | 0.63 / 0.64 | 35.91 / 35.84 | 0.41 / 0.41 |
| Framework, 8 secondaries × 1 thread | 1.22 / 1.22 | 38.32 / 38.31 | 2.42 / 2.42 |
| Framework, 8 secondaries × 8 threads | 0.48 / 0.47 | 29.08 / 29.72 | 0.95 / 0.95 |
| Framework, 8 secondaries × 16 threads | 0.48 / 0.48 | 26.91 / 26.87 | 0.98 / 0.98 |
| Framework, 16 secondaries × 8 threads | 0.41 / 0.41 | 29.37 / 29.77 | 0.80 / 0.80 |
| Framework, 16 secondaries × 16 threads | 0.42 / 0.42 | 28.23 / 28.22 | 0.86 / 0.85 |
| Framework, 32 secondaries × 1 thread | 0.46 / 0.47 | 36.32 / 36.33 | 0.89 / 0.90 |
| Framework, 32 secondaries × 8 threads | 0.39 / 0.39 | 29.76 / 30.45 | 0.80 / 0.81 |
| Framework, 32 secondaries × 32 threads | 0.45 / 0.45 | 32.13 / 32.07 | 0.84 / 0.84 |

**gc mode: `-g 0` against `-g 1`** (median, seconds, shown as `-g 0` / `-g 1`):

| | `vwap`, warm | `vwap`, cold | `sumtil` |
|---|---|---|---|
| KDB-X, 1 thread | 3.18 / 3.18 | 55.72 / 56.08 | 4.20 / 13.92 |
| KDB-X, `-s 16` (`peach`) | 0.51 / 0.52 | 40.96 / 41.54 | 0.47 / 2.76 |
| KDB-X, `-s 32` (`peach`) | 0.63 / 0.57 | 35.91 / 36.46 | 0.41 / 2.54 |
| Framework, 8 secondaries × 8 threads | 0.48 / 0.48 | 29.08 / 30.97 | 0.95 / 0.98 |
| Framework, 8 secondaries × 32 threads | 0.54 / 0.57 | 24.93 / 29.17 | 1.06 / 1.10 |
| Framework, 16 secondaries × 8 threads | 0.41 / 0.41 | 29.37 / 31.91 | 0.80 / 0.84 |
| Framework, 32 secondaries × 8 threads | 0.39 / 0.38 | 29.76 / 32.75 | 0.80 / 0.80 |

**All results: KDB-X with `peach`** (median / mean, seconds)

| gc | threads (`-s`) | `vwap` warm | `vwap` cold | `sumtil` warm | `sumtil` cold |
|---|---|---|---|---|---|
| 0 | 1 | 3.18 / 3.18 | 55.72 / 55.69 | 4.20 / 4.20 | 4.24 / 4.25 |
| 0 | 8 | 0.58 / 0.58 | 41.01 / 41.38 | 0.73 / 0.73 | 0.74 / 0.76 |
| 0 | 16 | 0.51 / 0.51 | 40.96 / 41.06 | 0.47 / 0.47 | 0.46 / 0.48 |
| 0 | 32 | 0.63 / 0.64 | 35.91 / 35.84 | 0.41 / 0.41 | 0.42 / 0.46 |
| 1 | 1 | 3.18 / 3.18 | 56.08 / 56.00 | 13.92 / 13.90 | 13.91 / 13.92 |
| 1 | 8 | 0.58 / 0.58 | 41.17 / 41.26 | 3.41 / 3.32 | 3.27 / 3.27 |
| 1 | 16 | 0.52 / 0.52 | 41.54 / 41.66 | 2.76 / 2.76 | 2.78 / 2.76 |
| 1 | 32 | 0.57 / 0.56 | 36.46 / 37.11 | 2.54 / 2.53 | 2.53 / 2.53 |

**All results: the framework** (median / mean, seconds)

| gc | secondaries | threads each | `vwap` warm | `vwap` cold | `sumtil` warm | `sumtil` cold |
|---|---|---|---|---|---|---|
| 0 | 1 | 1 | 9.12 / 9.14 | 61.20 / 62.76 | 15.55 / 15.54 | 15.54 / 15.54 |
| 0 | 1 | 8 | 3.31 / 3.31 | 43.22 / 43.80 | 5.36 / 5.37 | 5.42 / 5.39 |
| 0 | 1 | 16 | 3.10 / 3.12 | 36.89 / 37.90 | 4.86 / 4.89 | 4.90 / 4.89 |
| 0 | 1 | 32 | 2.61 / 2.62 | 32.93 / 32.93 | 4.44 / 4.43 | 4.40 / 4.39 |
| 0 | 8 | 1 | 1.22 / 1.22 | 38.32 / 38.31 | 2.42 / 2.42 | 2.47 / 2.46 |
| 0 | 8 | 8 | 0.48 / 0.47 | 29.08 / 29.72 | 0.95 / 0.95 | 0.95 / 0.96 |
| 0 | 8 | 16 | 0.48 / 0.48 | 26.91 / 26.87 | 0.98 / 0.98 | 1.01 / 1.00 |
| 0 | 8 | 32 | 0.54 / 0.55 | 24.93 / 25.09 | 1.06 / 1.06 | 1.06 / 1.06 |
| 0 | 16 | 1 | 0.65 / 0.65 | 39.10 / 38.80 | 1.31 / 1.31 | 1.33 / 1.33 |
| 0 | 16 | 8 | 0.41 / 0.41 | 29.37 / 29.77 | 0.80 / 0.80 | 0.81 / 0.82 |
| 0 | 16 | 16 | 0.42 / 0.42 | 28.23 / 28.22 | 0.86 / 0.85 | 0.84 / 0.84 |
| 0 | 16 | 32 | 0.46 / 0.46 | 30.62 / 30.66 | 0.87 / 0.87 | 0.88 / 0.88 |
| 0 | 32 | 1 | 0.46 / 0.47 | 36.32 / 36.33 | 0.89 / 0.90 | 0.94 / 0.95 |
| 0 | 32 | 8 | 0.39 / 0.39 | 29.76 / 30.45 | 0.80 / 0.81 | 0.80 / 0.79 |
| 0 | 32 | 16 | 0.42 / 0.42 | 31.16 / 31.17 | 0.82 / 0.82 | 0.81 / 0.81 |
| 0 | 32 | 32 | 0.45 / 0.45 | 32.13 / 32.07 | 0.84 / 0.84 | 0.83 / 0.83 |
| 1 | 1 | 1 | 7.75 / 7.73 | 61.88 / 64.59 | 15.65 / 15.62 | 15.45 / 15.44 |
| 1 | 1 | 8 | 3.32 / 3.40 | 41.06 / 42.02 | 5.05 / 5.04 | 4.94 / 4.97 |
| 1 | 1 | 16 | 2.93 / 2.95 | 36.07 / 36.06 | 4.81 / 4.80 | 4.87 / 4.88 |
| 1 | 1 | 32 | 2.52 / 2.52 | 32.10 / 32.23 | 4.39 / 4.41 | 4.43 / 4.43 |
| 1 | 8 | 1 | 1.16 / 1.17 | 37.79 / 39.12 | 2.22 / 2.22 | 2.22 / 2.22 |
| 1 | 8 | 8 | 0.48 / 0.48 | 30.97 / 32.82 | 0.98 / 0.99 | 0.99 / 0.99 |
| 1 | 8 | 16 | 0.51 / 0.51 | 30.60 / 30.85 | 1.00 / 1.00 | 1.01 / 1.00 |
| 1 | 8 | 32 | 0.57 / 0.57 | 29.17 / 30.44 | 1.10 / 1.10 | 1.09 / 1.10 |
| 1 | 16 | 1 | 0.69 / 0.69 | 43.23 / 44.10 | 1.34 / 1.34 | 1.34 / 1.34 |
| 1 | 16 | 8 | 0.41 / 0.41 | 31.91 / 32.02 | 0.84 / 0.84 | 0.86 / 0.86 |
| 1 | 16 | 16 | 0.43 / 0.43 | 30.87 / 30.85 | 0.83 / 0.84 | 0.85 / 0.86 |
| 1 | 16 | 32 | 0.47 / 0.47 | 33.63 / 34.37 | 0.91 / 0.90 | 0.91 / 0.90 |
| 1 | 32 | 1 | 0.46 / 0.47 | 38.89 / 38.89 | 0.89 / 0.91 | 0.92 / 0.93 |
| 1 | 32 | 8 | 0.38 / 0.39 | 32.75 / 32.77 | 0.80 / 0.80 | 0.79 / 0.79 |
| 1 | 32 | 16 | 0.42 / 0.42 | 34.67 / 35.45 | 0.81 / 0.81 | 0.81 / 0.82 |
| 1 | 32 | 32 | 0.45 / 0.45 | 35.45 / 35.76 | 0.82 / 0.82 | 0.81 / 0.82 |

**What the numbers say**
- **Give each secondary 8 threads.** q runs operations such as `sum`, `til` and grouped aggregations over its own threads, so 8 secondaries with 8 threads each are more than twice as fast as with 1 (`vwap` 1.22s to 0.48s, `sumtil` 2.42s to 0.95s). More threads than 8 make warm work slower: 8 × 32 takes 0.54s for `vwap` and 1.06s for `sumtil`.
- **More secondaries help up to 16.** At 8 threads each, going from 8 to 16 secondaries takes warm `vwap` from 0.48s to 0.41s and `sumtil` from 0.95s to 0.80s. 32 secondaries add little more (0.39s and 0.80s).
- **Warm `vwap`: the framework is about 20 to 25% faster than the best `peach`** (0.39s to 0.41s at 16 or 32 × 8, against 0.51s at `-s 16`). `peach` gets slower again at `-s 32` (0.63s).
- **Cold `vwap`: the framework is the fastest,** about 1.4 times faster than the best `peach` (24.93s at 8 × 32, against 35.91s at `-s 32`). Reading the HDB from disk takes most of the time cold. Here the best setup is fewer secondaries with more threads: many secondaries reading at once slow each other down, and 32 × 32 takes 32.13s.
- **`sumtil`: `peach` is about twice as fast** (0.41s against 0.80s). This is the cost of the gc. Each framework task gives its 400MB back to the OS with `.Q.gc[]`, so the next one has to get it again, while `peach` threads keep their memory.
- **gc mode (`-g`) makes no real difference to the framework.** Warm times with `-g 1` were within about 5% of `-g 0`, either way, at every setup, because each secondary already runs `.Q.gc[]` after every task. Cold times were 6 to 17% slower with `-g 1`, but those runs took place on a busy working morning, with much wider ranges (up to 25s), while KDB-X's cold times, run shortly before, barely changed. So that's more likely the machine than gc.
- **In KDB-X, `-g 1` makes `sumtil` 3 to 6 times slower,** the more threads the worse (0.41s to 2.54s at `-s 32`), as each thread gives memory back and asks for it again. It doesn't change `vwap`. At `-g 1`, the framework is about 3 times faster than `peach` on `sumtil` (0.80s against 2.54s).
- **`sumtil`'s cold and warm times match,** so emptying the cache only changed what reads from disk.
- **Warm figures are steady:** the median and mean are within 0.01s for almost every setup. Cold figures vary more, as a disk read's time depends on whatever else is using the disk.
- **Every framework task pays a fixed cost:** reading memory from `/proc` and resetting the peak, IPC, writing its result to disk, and a `.Q.gc[]`. On 1 secondary this makes the framework slower than plain KDB-X on 1 thread (warm `vwap` 9.12s against 3.18s). The cost is per task, so it matters less as tasks get longer.
- **What that cost buys:**
  - a task killed for memory takes out one secondary, not the whole process;
  - a hung task is killed at its timeout;
  - a global memory cap is enforced, and dispatch only sends what fits;
  - each task's memory is measured and freed;
  - results are on disk, and still there after the primary stops.

  With `peach`, one memory kill or one error loses every thread's work.


To rerun these benchmarks, see [Benchmarking](docs/Benchmarking.md).

## Tuning performance

What the benchmark results say about setting up the framework, roughly in order of how much each setting matters. All figures are medians, with `-g 0` unless they say otherwise.

### 1. Give each secondary 8 threads (`THREADS=8`)

This is the biggest single gain. q runs large operations such as `sum`, `til` and grouped aggregations over its own threads, so a secondary with `-s 8` finishes each task much sooner than one with `-s 1`. More than 8 makes warm work slower:

| 8 secondaries | 1 thread each | 8 | 16 | 32 |
|---|---|---|---|---|
| `vwap`, warm | 1.22s | **0.48s** | 0.48s | 0.54s |
| `sumtil` | 2.42s | **0.95s** | 0.98s | 1.06s |

Each thread can use some memory of its own. After changing `THREADS`, compare a few tasks' `memafter` in `tasks` against before, as it affects the memory estimates.

### 2. Choose the number of secondaries by memory, then by CPU

More secondaries help up to about 16:

| 8 threads each | 8 secondaries | 16 | 32 |
|---|---|---|---|
| `vwap`, warm | 0.48s | **0.41s** | 0.39s |
| `sumtil` | 0.95s | **0.80s** | 0.80s |

But they only help if their tasks can all run at once:
- **Memory first:** dispatch holds tasks back once memory would go over `GLOBAL_MEM_LIMIT`, so secondaries beyond what fits under the cap sit idle. A rough guide:

  `NUM_SECONDARYS ≈ GLOBAL_MEM_LIMIT ÷ a typical task's peak memory`

  You can read a task type's peak from `memafter` in `tasks`. With the 4GB cap and `sumtil` at about 400MB a task, that's about 8. At 30GB it's 16 or more.
- **Then CPU:** 16 × 8 is 128 threads on homer's 64 logical CPUs. It was fast here, but on a shared machine going well past the CPU count slows everyone else down too. 32 × 8 gains almost nothing over 16 × 8 for twice the processes.
- **The task count matters too.** A job's tasks go out in rounds of one per secondary, so 50 tasks take 7 rounds on 8 secondaries, 4 on 16 and 2 on 32. A job splits most evenly when its task count is a multiple of the secondaries.
- **Never use 1 secondary:** it's slower than plain KDB-X on one thread, even with 32 threads.

If dispatch pauses often (`.primary.pausecount` rising, `.primary.pausedtotal` large), there are more secondaries than the cap can feed. Either raise `GLOBAL_MEM_LIMIT`, if the machine has the memory, or reduce `NUM_SECONDARYS`.

### 3. Leave gc at q's default (`GC_MODE` empty)

Each secondary already runs `.Q.gc[]` after every task, so `-g 1` only changes when memory is given back *during* a task. Measured at every setup, it made no real difference to speed: warm times were within about 5% either way (16 × 8: 0.41s with both; `sumtil` 0.80s against 0.84s).

What hasn't been measured is whether `-g 1` lowers a task's peak memory (`memafter`). For tasks that build and drop large intermediate tables, it could, and under a memory cap that would let more tasks run at once. If you're running close to the cap, compare `memafter` for a task type with `GC_MODE=0` and `GC_MODE=1`.

### 4. For jobs that read a lot from disk, use fewer secondaries with more threads

When the HDB isn't in the page cache, most of the time is spent reading it. Many secondaries reading at once slow each other down, while more threads in each one help:

| Cold `vwap` | |
|---|---|
| 8 × 32 | **24.93s** |
| 8 × 16 | 26.91s |
| 16 × 16 | 28.23s |
| 8 × 8 | 29.08s |
| 32 × 32 | 32.13s |
| Best `peach` (`-s 32`) | 35.91s |

If most jobs read data that isn't already cached, use 8 secondaries with `THREADS=16` or 32. The second run over the same data is much faster anyway, once it's cached (under 0.5s warm, against about 25s cold).

### 5. Make tasks big enough to be worth sending

Every task pays a fixed cost: reading memory from `/proc`, IPC, writing its result to disk, and a `.Q.gc[]`. On one secondary, against plain KDB-X on one thread, that came to roughly:
- **0.12s per task for `vwap`;**
- **0.23s per task for `sumtil`,** most of it getting 400MB back from the OS after each gc.

Tasks that take a second or less spend a large share of their time on this. Where you can, give each task more work: several days per task rather than one, for example. Each task should take several seconds, or longer.

### 6. Don't over-reserve memory

`MIN_HEADROOM` (memory kept spare) and `ESTIMATE_MARGIN` (extra added to each task's estimate) both make dispatch hold tasks back sooner. They're safety margins against the kernel's cap. Raise them only if tasks are being killed for memory (`reason` of `oom` in `tasks`), because higher values leave secondaries idle.

### Settings for homer

| Workload | `NUM_SECONDARYS` | `THREADS` | `GC_MODE` |
|---|---|---|---|
| General, under the 4GB cap (the default) | 8 | 8 | empty |
| General, with enough memory (e.g. a 30GB cap) | 16 | 8 | empty |
| Mostly reading data not already cached | 8 | 16 or 32 | empty |

### Checking a change

To compare settings on your own tasks:
1. Add the task type to `src/approvedtasks.q` and to `TASK_TYPES`.
2. Add its args to the `args` dictionary in both `src/benchmarking/baseline.q` and `src/benchmarking/benchjob.q`.
3. Run it with `TASKS="<your task>"`, and the settings you're comparing in `SECS` and `THREADS_LIST`. See [Benchmarking](docs/Benchmarking.md).

## AI usage

This project was built with the help of Claude


**What it did:**
- **Code:** Code was written mostly by me checking functions against Claude with the exception of when we needed to get meory stats from the kernal and start with cgroups. Anything in the code that I used Claude for is marked with a `// Claude`.
- **Tests:** most of the specs were AI-written, I made some corrections and fixes. Claude helped install qspec. I started off reviewing teh unit and integreation tests but along the way it seemed it was only style issues so just ran them and reported errors back to Claude for it to fix
- **Docs:** first drafts of these docs
- **Benchmarking:** used for benchmarking scripts and analysis