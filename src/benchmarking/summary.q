/ averages from bench/results.csv, one row per configuration, with cold and warm side by side
/ run: x src/benchmarking/summary.q

r:("PSSJJJSJFF";enlist ",") 0: `:bench/results.csv;
s:0!select avgsecs:avg jobsecs, runs:count i by task, mode, gc, secondaries, threads, cache from r;
c:distinct s`cache;                                        / the cache states that were run: cold, warm or both
p:0!exec c#cache!avgsecs by task, mode, gc, secondaries, threads from s;
show `task`mode`gc`secondaries`threads xasc p;