/ the framework under the memory cap: each task type as one job, RUNS times; one CSV row per run printed as "ROW,..."
/ started by src/benchmarking/capped.sh once the primary is up inside its systemd-run scope; then tells the primary to exit
/ no warm-up job: run 1 is the first time the primary sees the task type, so with BENCH_ESTIMATE=0 it shows the first wave

h:hopen "J"$getenv`PRIMARY_PORT;
hdb:getenv`HDB_DIR;
runs:"J"$getenv`RUNS;
tasks:`$" " vs getenv`TASKS;
cfg:`gc`secondaries`threads`estimate!"J"$getenv each `BENCH_GC`BENCH_SECS`BENCH_THREADS`BENCH_ESTIMATE;

days:{x where not null x} "D"$string key hsym `$hdb;
args:`hold`ohlc!(("J"$getenv`HOLD_N)#enlist `mb`secs!"J"$getenv each `HOLD_MB`HOLD_SECS; days);
est:`hold`ohlc!"J"$getenv each `HOLD_EST`OHLC_EST;        / bytes per task, sent as memestimate when BENCH_ESTIMATE=1

/ wait for every secondary to register (up to a minute)
waitfree:{[n] i:0; while[(n>(h(`.primary.status;::))[`seccounts;`free]) and 300>i+:1; system "sleep 0.2"]; i<300};
if[not waitfree cfg`secondaries; -2 "not every secondary registered"; exit 1];

/ the primary's running totals: (times paused; seconds paused; the cgroup's oom kills)
counters:{h({(.primary.pausecount; 1e-9*`long$.primary.pausedtotal; 0^.primary.oomkills)}; ::)};

/ one job: (status; seconds; pauses; seconds paused; oom kills; retries; most tasks running at once), the counters as differences over the job
job:{[tt]
  p:$[cfg`estimate; (enlist`memestimate)!enlist est tt; ()!()];
  c0:counters[];
  t0:.z.p;
  r:@[h; (`.primary.newjob; tt; args tt; p); {[e] -2 "job refused: ",e; ([jobid:0N])}];
  secs:1e-9*`long$.z.p-t0;
  if[null r`jobid; :(`refused; secs; 0N; 0n; 0N; 0N; 0N)];
  c1:counters[];
  s:h({exec state, retrycount from tasks where jobid=x}; r`jobid);
  / +1 at each start, -1 at each finish, in time order (finishes first on a tie): the running count's peak
  m:h({t:select startedtime, finishedtime from tasks where jobid=x, not null startedtime; n:count t; max sums ((n#-1),n#1) iasc t[`finishedtime],t`startedtime}; r`jobid);
  (`ok`failed any `done<>s`state; secs; c1[0]-c0 0; c1[1]-c0 1; c1[2]-c0 2; sum s`retrycount; m)
 };

row:{[tt;run;x] -1 "ROW,","," sv string each (.z.p; `framework; tt; cfg`gc; cfg`secondaries; cfg`threads; cfg`estimate; run), x};

{[tt]
  {[tt;run]
    row[tt;run] x:job tt;
    -1 "framework ",string[cfg`secondaries]," secs -s ",string[cfg`threads]," estimate ",string[cfg`estimate]," ",string[tt]," run ",string[run],": ",string[x 0]," ",string[x 1],"s, oom kills ",string x 4;
   }[tt] each 1+til runs;
 } each tasks;

/ stop the primary: its .z.exit stops the secondaries
neg[h]"exit 0"; neg[h][];
exit 0