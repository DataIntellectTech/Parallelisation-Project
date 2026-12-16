/ one framework configuration: each task as one job, RUNS times, cold and warm, appended to OUT
/ started by src/benchmarking/benchmarking.sh once the primary is up; then tells the primary to exit

h:hopen "J"$getenv`PRIMARY_PORT;
out:hopen hsym `$getenv`OUT;                                                    // handle to the results CSV, opened for appending; write (below) sends each row to it
hdb:getenv`HDB_DIR;
drop:{system "bash src/benchmarking/dropcache.sh ",hdb};                        // string command for emptying the cache used for cold runs
runs:"J"$getenv`RUNS;                                                           // number of runs per task
tasks:`$" " vs getenv`TASKS;                                                    // what task types to run
caches:`$" " vs getenv`CACHES;                                                  // what cache types to run warm/cold
cfg:`gc`secondaries`threads!"J"$getenv each `BENCH_GC`BENCH_SECS`BENCH_THREADS; // configuration for what we are testing

/ each task type's args: one task per item. vwap and ohlc take one HDB date per task
days:{x where not null x} "D"$string key hsym `$hdb;
args:`vwap`sumtil`ohlc!(days; 50#50000000; days);

/ wait for every secondary to register (up to a minute)
waitfree:{[n] 
  i:0;
  while[( n>(h(`.primary.status;::))[`seccounts;`free]) and 300>i+:1; system "sleep 0.2"];   // stops loop after 300 attempts/ 60 seconds
  i<300
 };
if[not waitfree cfg`secondaries; -2 "not every secondary registered"; exit 1];

/ one timed job: (wall seconds as the user sees it, the job's own finishedtime - submittedtime)
job:{[tt]
  t0:.z.p;
  r:h(`.primary.newjob; tt; args tt; ()!());
  wall:1e-9*`long$.z.p-t0;
  (wall; 1e-9*`long$h({first exec finishedtime-submittedtime from jobs where jobid=x}; r`jobid))
 };

// appends one csv row for one timed run, in the same column order as benchmarking.sh's header
write:{[tt;cache;run;t]
  out enlist "," sv (string .z.p; "framework"; string tt; string cfg`gc; string cfg`secondaries; string cfg`threads; string cache; string run; string t 0; string t 1);
 };

// the runs for each task and each cache type
{[tt]
  {[tt;cache]
    if[cache=`warm; job tt];                               / one untimed job first: pages cached, secondaries warmed up
    {[tt;cache;run]
      if[cache=`cold; drop[]];
      write[tt;cache;run] t:job tt;
      -1 "framework ",string[cfg`secondaries]," secs -s ",string[cfg`threads]," -g ",string[cfg`gc]," ",string[tt]," ",string[cache]," run ",string[run],": ",string t 1;
     }[tt;cache] each 1+til runs;
   }[tt] each caches;
 } each tasks;

/ stop the primary: its .z.exit stops the secondaries
neg[h]"exit 0"; neg[h][];
exit 0