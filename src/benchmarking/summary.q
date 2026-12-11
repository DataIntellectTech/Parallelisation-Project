/ results from a results csv (default bench/results.csv)
/ prints: summarised (each configuration's median and mean, cold and warm), spread (each configuration's runs, median,
/ mean, fastest, slowest and range), then the README's three benchmark tables, ready to paste
/ the median is the middle run, so a slow batch (another user busy on the machine) barely moves it; the mean includes
/ every run. Where the two are far apart, some runs were unusual: see the spread
/ run: x src/benchmarking/summary.q [file]
/ tables left in the session afterwards:
/   rawresults  every timed run (large: look at part of it, e.g. 20#rawresults)
/   summarised  one row per configuration: median and mean, cold and warm
/   spread      one row per configuration and cache state: runs, median, mean, fastest, slowest and range

csvfile:hsym `$$[count .z.x; first .z.x; "bench/results.csv"];
rawresults:("PSSJJJSJFF";enlist ",") 0: csvfile;
rawresults:select from rawresults where not null task;     / skip any line that didn't parse

summarised:`task`mode`gc`secondaries`threads xasc 0!select coldmed:med jobsecs where cache=`cold, coldavg:avg jobsecs where cache=`cold,
  warmmed:med jobsecs where cache=`warm, warmavg:avg jobsecs where cache=`warm
  by task, mode, gc, secondaries, threads from rawresults;

spread:`task`mode`gc`secondaries`threads`cache xasc 0!select runs:count i, medsecs:med jobsecs, avgsecs:avg jobsecs,
  minsecs:min jobsecs, maxsecs:max jobsecs, rangesecs:(max jobsecs)-min jobsecs
  by task, mode, gc, secondaries, threads, cache from rawresults;

-1 "summarised: median and mean, seconds";
show summarised;
-1 "\nspread: each configuration's runs, seconds";
show spread;

/ the README's tables: each result is "median / mean" to 2 decimal places, "-" if that combination wasn't run
cell:{[m;g;s;th;tk;c]
  r:select medsecs, avgsecs from spread where mode=m, gc=g, secondaries=s, threads=th, task=tk, cache=c;
  $[count r; .Q.f[2;first r`medsecs]," / ",.Q.f[2;first r`avgsecs]; "-"]
 };
mdrow:{[items] "| ",(" | " sv items)," |"};
alltasks:(`vwap`warm; `vwap`cold; `sumtil`warm; `sumtil`cold);

/ the main comparisons: gc 0, label, mode, secondaries, threads
main:(("KDB-X, 1 thread"; `kdbx; 0; 1);
  ("KDB-X, `-s 8` (`peach`)"; `kdbx; 0; 8);
  ("KDB-X, `-s 16` (`peach`)"; `kdbx; 0; 16);
  ("KDB-X, `-s 32` (`peach`)"; `kdbx; 0; 32);
  ("Framework, 8 secondaries × 1 thread"; `framework; 8; 1);
  ("Framework, 8 secondaries × 8 threads"; `framework; 8; 8);
  ("Framework, 8 secondaries × 16 threads"; `framework; 8; 16);
  ("Framework, 16 secondaries × 8 threads"; `framework; 16; 8);
  ("Framework, 16 secondaries × 16 threads"; `framework; 16; 16);
  ("Framework, 32 secondaries × 1 thread"; `framework; 32; 1);
  ("Framework, 32 secondaries × 8 threads"; `framework; 32; 8);
  ("Framework, 32 secondaries × 32 threads"; `framework; 32; 32));
mainrows:{[l;m;s;th] mdrow enlist[l],cell[m;0;s;th] .' (`vwap`warm; `vwap`cold; `sumtil`warm)} .' main;

kdbxconfigs:exec flip (gc; threads) from `gc`threads xasc distinct select gc, threads from spread where mode=`kdbx;
kdbxrows:{[g;th] mdrow (string g; string th),cell[`kdbx;g;0;th] .' alltasks} .' kdbxconfigs;

fwconfigs:exec flip (gc; secondaries; threads) from `gc`secondaries`threads xasc distinct select gc, secondaries, threads from spread where mode=`framework;
fwrows:{[g;s;th] mdrow (string g; string s; string th),cell[`framework;g;s;th] .' alltasks} .' fwconfigs;

-1 "\nREADME tables, ready to paste:\n";
-1 "**The main comparisons** (`-g 0`; median / mean, seconds):\n";
-1 "| | `vwap`, warm | `vwap`, cold | `sumtil` |";
-1 "|---|---|---|---|";
-1 mainrows;
-1 "\n**All results: KDB-X with `peach`** (median / mean, seconds)\n";
-1 "| gc | threads (`-s`) | `vwap` warm | `vwap` cold | `sumtil` warm | `sumtil` cold |";
-1 "|---|---|---|---|---|---|";
-1 kdbxrows;
-1 "\n**All results: the framework** (median / mean, seconds)\n";
-1 "| gc | secondaries | threads each | `vwap` warm | `vwap` cold | `sumtil` warm | `sumtil` cold |";
-1 "|---|---|---|---|---|---|---|";
-1 fwrows;