/ plain KDB-X: each task over its args with peach, RUNS times, cold and warm, appended to OUT
/ started by src/benchmarking/benchmarking.sh as: q src/benchmarking/baseline.q -s <threads> -g <gc> -q

out:hopen hsym `$getenv`OUT;                               / absolute path: loading the HDB changes directory
dropcmd:"bash ",getenv[`PWD],"/src/benchmarking/dropcache.sh ",getenv`HDB_DIR;   / full path: loading the HDB changes directory
drop:{system dropcmd};
runs:"J"$getenv`RUNS;
tasks:`$" " vs getenv`TASKS;
caches:`$" " vs getenv`CACHES;

system "l src/approvedtasks.q";
system "l ",getenv`HDB_DIR;
args:`vwap`sumtil`ohlc!(date; 50#50000000; date);

/ one timed run: seconds
run1:{[tt] t0:.z.p; (.task tt) peach args tt; 1e-9*`long$.z.p-t0};

write:{[tt;cache;run;secs]
  out enlist "," sv (string .z.p; "kdbx"; string tt; string system "g"; string 0; string system "s"; string cache; string run; string secs; string secs);
 };

{[tt]
  {[tt;cache]
    if[cache=`warm; run1 tt];                              / one untimed run first, so the pages are cached
    {[tt;cache;run]
      if[cache=`cold; drop[]];
      write[tt;cache;run] s:run1 tt;
      -1 "kdbx -s ",string[system "s"]," -g ",string[system "g"]," ",string[tt]," ",string[cache]," run ",string[run],": ",string s;
     }[tt;cache] each 1+til runs;
   }[tt] each caches;
 } each tasks;

exit 0