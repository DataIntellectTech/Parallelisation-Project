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

The same work run as plain KDB-X with `peach`, and through the framework, on homer (64 logical CPUs: 32 physical cores on 2 sockets), with no framework memory cap.
- **Warm:** the HDB is already in the page cache.
- **Cold:** the page cache is emptied before each run, so the HDB is read from disk.

Where the median and mean are close and the range is small, the figure is steady. Where the mean is well above the median, some runs were much slower.

- **`vwap`:** the VWAP by `date,sym` for each of the HDB's 50 days, one day per task. It reads from disk.
- **`sumtil`:** `sum til 50000000`, 50 times. Pure compute, about 400MB per task, so cold and warm should be the same: a check that emptying the cache only affects disk reads.

**The main comparisons** (`-g 0`; median / mean / range  all in seconds):

| | `vwap`, warm | `vwap`, cold | `sumtil` |
|---|---|---|---|
| KDB-X, 1 thread | 3.24 / 4.90 / 14.54 | 55.60 / 55.73 / 3.08 | 4.70 / 4.71 / 0.15 |
| KDB-X, `-s 8` (`peach`) | 0.61 / 0.61 / 0.07 | 41.32 / 41.54 / 1.78 | 0.63 / 0.69 / 0.33 |
| KDB-X, `-s 16` (`peach`) | 0.49 / 0.51 / 0.12 | 42.13 / 43.01 / 6.64 | 0.49 / 0.49 / 0.15 |
| Framework, 8 secondaries × 1 thread | 1.17 / 1.18 / 0.13 | 38.15 / 39.50 / 9.28 | 2.22 / 2.22 / 0.10 |
| Framework, 8 secondaries × 8 threads | 0.50 / 0.53 / 0.19 | 29.53 / 29.50 / 0.38 | 0.98 / 0.97 / 0.10 |
| Framework, 8 secondaries × 16 threads | 0.52 / 0.54 / 0.20 | 26.93 / 26.96 / 0.48 | 0.99 / 0.99 / 0.04 |
| Framework, 16 secondaries × 8 threads | 0.43 / 0.50 / 0.24 | 28.51 / 29.78 / 5.15 | 0.86 / 0.87 / 0.17 |
| Framework, 16 secondaries × 16 threads | 0.43 / 0.49 / 0.22 | 27.77 / 27.79 / 2.09 | 0.84 / 0.86 / 0.15 |

**All results: KDB-X with `peach`** (median / mean / range, seconds)

| gc | threads (`-s`) | `vwap` warm | `vwap` cold | `sumtil` warm | `sumtil` cold |
|---|---|---|---|---|---|
| 0 | 1 | 3.24 / 4.90 / 14.54 | 55.60 / 55.73 / 3.08 | 4.70 / 4.71 / 0.15 | 4.72 / 4.75 / 0.22 |
| 0 | 8 | 0.61 / 0.61 / 0.07 | 41.32 / 41.54 / 1.78 | 0.63 / 0.69 / 0.33 | 0.74 / 0.75 / 0.33 |
| 0 | 16 | 0.49 / 0.51 / 0.12 | 42.13 / 43.01 / 6.64 | 0.49 / 0.49 / 0.15 | 0.49 / 0.55 / 0.32 |
| 1 | 1 | 3.27 / 3.27 / 0.15 | 55.48 / 55.37 / 1.00 | 13.65 / 13.71 / 0.30 | 13.83 / 13.79 / 0.29 |
| 1 | 8 | 0.66 / 0.64 / 0.18 | 41.14 / 41.99 / 6.73 | 3.35 / 3.37 / 0.47 | 3.32 / 3.32 / 0.38 |
| 1 | 16 | 0.50 / 0.50 / 0.14 | 41.64 / 41.62 / 0.86 | 2.71 / 2.75 / 0.36 | 2.85 / 2.85 / 0.39 |

**All results: the framework** (median / mean / range, seconds)

| gc | secondaries | threads each | `vwap` warm | `vwap` cold | `sumtil` warm | `sumtil` cold |
|---|---|---|---|---|---|---|
| 0 | 1 | 1 | 7.94 / 8.22 / 1.99 | 63.42 / 63.21 / 4.02 | 15.57 / 16.00 / 1.92 | 15.63 / 15.62 / 0.11 |
| 0 | 1 | 8 | 3.47 / 3.46 / 0.46 | 44.09 / 44.08 / 5.62 | 5.53 / 5.52 / 0.35 | 5.50 / 5.50 / 0.16 |
| 0 | 1 | 16 | 3.09 / 3.09 / 0.23 | 36.55 / 36.71 / 1.15 | 4.67 / 4.70 / 0.35 | 4.81 / 4.78 / 0.28 |
| 0 | 8 | 1 | 1.17 / 1.18 / 0.13 | 38.15 / 39.50 / 9.28 | 2.22 / 2.22 / 0.10 | 2.24 / 2.23 / 0.02 |
| 0 | 8 | 8 | 0.50 / 0.53 / 0.19 | 29.53 / 29.50 / 0.38 | 0.98 / 0.97 / 0.10 | 1.00 / 0.99 / 0.07 |
| 0 | 8 | 16 | 0.52 / 0.54 / 0.20 | 26.93 / 26.96 / 0.48 | 0.99 / 0.99 / 0.04 | 0.95 / 0.95 / 0.08 |
| 0 | 16 | 1 | 0.69 / 0.71 / 0.10 | 37.22 / 37.26 / 0.77 | 1.35 / 1.36 / 0.22 | 1.36 / 1.37 / 0.18 |
| 0 | 16 | 8 | 0.43 / 0.50 / 0.24 | 28.51 / 29.78 / 5.15 | 0.86 / 0.87 / 0.17 | 0.86 / 0.86 / 0.15 |
| 0 | 16 | 16 | 0.43 / 0.49 / 0.22 | 27.77 / 27.79 / 2.09 | 0.84 / 0.86 / 0.15 | 0.88 / 0.89 / 0.14 |
| 1 | 1 | 1 | 8.18 / 8.29 / 0.89 | 62.33 / 63.57 / 7.37 | 15.36 / 16.05 / 2.66 | 16.54 / 16.63 / 2.49 |
| 1 | 1 | 8 | 3.28 / 3.33 / 0.44 | 42.73 / 42.89 / 3.51 | 5.36 / 5.36 / 0.40 | 5.26 / 5.28 / 0.31 |
| 1 | 1 | 16 | 3.02 / 3.01 / 0.34 | 36.64 / 36.85 / 1.36 | 4.68 / 4.70 / 0.38 | 4.70 / 4.67 / 0.43 |
| 1 | 8 | 1 | 1.17 / 1.19 / 0.14 | 38.23 / 39.23 / 6.33 | 2.27 / 2.25 / 0.20 | 2.26 / 2.25 / 0.09 |
| 1 | 8 | 8 | 0.49 / 0.52 / 0.22 | 28.88 / 28.94 / 0.58 | 0.97 / 0.96 / 0.14 | 0.93 / 0.94 / 0.12 |
| 1 | 8 | 16 | 0.53 / 0.57 / 0.25 | 26.55 / 26.58 / 0.90 | 0.99 / 0.99 / 0.11 | 0.96 / 0.96 / 0.08 |
| 1 | 16 | 1 | 0.73 / 0.73 / 0.18 | 37.85 / 38.42 / 5.46 | 1.34 / 1.37 / 0.18 | 1.43 / 1.43 / 0.25 |
| 1 | 16 | 8 | 0.44 / 0.50 / 0.27 | 29.22 / 29.90 / 5.54 | 0.84 / 0.93 / 0.37 | 0.95 / 0.96 / 0.33 |
| 1 | 16 | 16 | 0.44 / 0.49 / 0.24 | 28.25 / 28.36 / 2.94 | 0.82 / 0.88 / 0.25 | 0.91 / 0.91 / 0.21 |

**What the numbers say**
- **Give each secondary 8 threads.** q runs operations such as `sum`, `til` and grouped aggregations over its own threads, so 8 secondaries with 8 threads each are more than twice as fast as with 1 (`vwap` 1.17s to 0.50s, `sumtil` 2.22s to 0.98s). Beyond 8 threads each, more threads help little, but more secondaries do: 16 × 8 is the fastest setup on homer, about 10 to 15% faster than 8 × 8 by median.
- **Warm `vwap`: the framework is slightly faster than the best `peach` by median** (0.43s at 16 × 8, against 0.49s at `-s 16`), and level by mean (0.50s against 0.51s). Its runs vary more: a range of 0.24s against 0.12s, as some sessions were noticeably slower than others.
- **Cold `vwap`: the framework is the fastest,** about 1.5 times faster than the best `peach` by both median and mean (26.93s against 41.32s). Reading the HDB from disk takes most of the time cold. `peach` stops improving after 8 threads, while more secondaries and threads keep more of the HDB being read at once.
- **Cold runs vary the most,** with ranges of up to about 9s, because a disk read's time depends on whatever else is using the disk. The steadiest cold setups are the framework's 8 × 8 and 8 × 16, with ranges under half a second.
- **`sumtil`: `peach` is about 1.7 times as fast** (0.49s against 0.84s). This is the cost of the gc. Each framework task gives its 400MB back to the OS with `.Q.gc[]`, so the next one has to get it again, while `peach` threads keep their memory. KDB-X run with `-g 1`, which also gives memory back straight away, takes 2.71s on 16 threads: 3 times slower than the framework.
- **`-g` makes no difference to the framework,** since it already gives memory back after every task. In KDB-X, `-g 1` makes `sumtil` 3 to 6 times slower, and doesn't change `vwap`.
- **`sumtil`'s cold and warm times match,** so emptying the cache only changed what reads from disk.
- **The biggest gap between median and mean,** KDB-X on 1 thread with warm `vwap` (3.24s against 4.90s, range 14.54s), is one run of 17.7s while the machine was busy. The other eight were 3.19s to 3.33s.
- **Every framework task pays a fixed cost:** reading memory from `/proc` and resetting the peak, IPC, writing its result to disk, and a `.Q.gc[]`. On 1 secondary this makes the framework slower than plain KDB-X on 1 thread (`vwap` 7.94s against 3.24s). The cost is per task, so it matters less as tasks get longer.
- **What that cost buys:**
  - a task killed for memory takes out one secondary, not the whole process;
  - a hung task is killed at its timeout;
  - a global memory cap is enforced, and dispatch only sends what fits;
  - each task's memory is measured and freed;
  - results are on disk, and still there after the primary stops.

  With `peach`, one memory kill or one error loses every thread's work.

To rerun these benchmarks, see [Benchmarking](docs/Benchmarking.md).

## Tuning performance

What the results above say about setting up the framework, roughly in order of how much each setting matters.

### 1. Give each secondary 8 threads (`THREADS=8`)

This is the biggest single gain. q runs large operations such as `sum`, `til` and grouped aggregations over its own threads, so a secondary with `-s 8` finishes each task much sooner than one with `-s 1`:

| 8 secondaries | 1 thread each | 8 threads each |
|---|---|---|
| `vwap`, warm | 1.17s | 0.50s |
| `sumtil` | 2.22s | 0.98s |

Beyond 8, more threads per secondary help little, except for tasks that read a lot from disk (see 4).

Each thread can use some memory of its own. After changing `THREADS`, compare a few tasks' `memafter` in `tasks` against before, as it affects the memory estimates.

### 2. Choose the number of secondaries by memory, then by CPU

More secondaries only help if their tasks can all run at once.

- **Memory first:** dispatch holds tasks back once memory would go over `GLOBAL_MEM_LIMIT`, so secondaries beyond what fits under the cap sit idle. A rough guide:

  `NUM_SECONDARYS ≈ GLOBAL_MEM_LIMIT ÷ a typical task's peak memory`

  You can read a task type's peak from `memafter` in `tasks`. With the 4GB cap and `sumtil` at about 400MB a task, that's about 8. At 30GB it would be 16 or more.
- **Then CPU:** keep `NUM_SECONDARYS × THREADS` around the number of logical CPUs (64 on homer). 16 × 8 (128 threads) was the fastest setup on a quiet homer, about 10 to 15% faster than 8 × 8. But homer is shared, and going past the CPU count slows everyone else down too, and made the cold times less steady.
- **Never use 1 secondary:** it's slower than plain KDB-X on one thread.

If dispatch pauses often (`.primary.pausecount` rising, `.primary.pausedtotal` large), there are more secondaries than the cap can feed. Either raise `GLOBAL_MEM_LIMIT`, if the machine has the memory, or reduce `NUM_SECONDARYS`.

### 3. Leave gc at q's default (`GC_MODE` empty)

`-g 1` made no difference to the framework, because each secondary already runs `.Q.gc[]` after every task.

### 4. For jobs that read a lot from disk, use more threads

When the HDB isn't in the page cache, most of the time is spent reading it. More secondaries and threads keep more reads going at once: cold `vwap` took 29.5s at 8 × 8 and 26.9s at 8 × 16, against 41s for the best `peach`. If most jobs read data that isn't already cached, try `THREADS=16`. The second run of the same data is much faster anyway, once it's cached (about 0.5s warm, against about 27s cold).

### 5. Make tasks big enough to be worth sending

Every task pays a fixed cost: reading memory from `/proc`, IPC, writing its result to disk, and a `.Q.gc[]`. On one secondary, against plain KDB-X on one thread, that came to roughly:
- **0.1s per task for `vwap`;**
- **0.2s per task for `sumtil`,** most of it getting 400MB back from the OS after each gc.

Tasks that take a second or less spend a large share of their time on this. Where you can, give each task more work: several days per task rather than one, for example. Each task should take several seconds, or longer.

### 6. Don't over-reserve memory

`MIN_HEADROOM` (memory kept spare) and `ESTIMATE_MARGIN` (extra added to each task's estimate) both make dispatch hold tasks back sooner. They're safety margins against the kernel's cap. Raise them only if tasks are being killed for memory (`reason` of `oom` in `tasks`), because higher values leave secondaries idle.

### Settings for homer

| Workload | `NUM_SECONDARYS` | `THREADS` | `GC_MODE` |
|---|---|---|---|
| General (the default) | 8 | 8 | empty |
| Mostly reading data not already cached | 8 | 16 | empty |
| A quiet machine with a large memory cap (30GB) | 16 | 8 | empty |

### Checking a change

To compare settings on your own tasks:
1. Add the task type to `src/approvedtasks.q` and to `TASK_TYPES`.
2. Add its args to the `args` dictionary in both `baseline.q` and `benchjob.q`.
3. Run it with `TASKS="<your task>"`, and the settings you're comparing in `SECS` and `THREADS_LIST`.

## AI usage

This project was built with the help of Claude


**What it did:**
- **Code:** Code was written mostly by me checking functions against Claude with the exception of when we needed to get meory stats from the kernal and start with cgroups. Anything in the code that I used Claude for is marked with a `// Claude`.
- **Tests:** most of the specs were AI-written, I made some corrections and fixes. Claude helped install qspec. I started off reviewing teh unit and integreation tests but along the way it seemed it was only style issues so just ran them and reported errors back to Claude for it to fix
- **Docs:** first drafts of these docs