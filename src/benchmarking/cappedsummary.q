/ summarise the memory-cap test: one row per setup, then every run
/ usage: x src/benchmarking/cappedsummary.q [file]   (default bench/capped.csv)
system "c 200 300";                                         / wide enough to show every column
f:hsym `$$[count .z.x; first .z.x; "bench/capped.csv"];
runs:select from ("PSSJJJJJSFJFJJJ";enlist",") 0: f where not null task;

/ max and sum ignoring nulls; null (of the right type) if there are none, so kdbx rows stay blank in framework-only columns
nmax:{$[count v:x where not null x; max v; first 0#x]};
nsum:{$[count v:x where not null x; sum v; first 0#x]};

-1 "\nbysetup: what happened to each setup's runs; seconds are for the runs that finished";
show bysetup:select runs:count i, ok:sum status=`ok, killed:sum status=`killed, other:sum not status in `ok`killed,
  medsecs:med secs where status=`ok, maxsecs:nmax secs where status=`ok, pauses:nsum pauses, pausedsecs:nsum pausedsecs,
  oomkills:nsum oomkills, retries:nsum retries, maxrunning:nmax maxrunning
  by task, mode, gc, secondaries, threads, estimate from runs;

-1 "\nruns: every run";
show select task, mode, gc, secondaries, threads, estimate, run, status, secs, pauses, pausedsecs, oomkills, retries, maxrunning from runs;