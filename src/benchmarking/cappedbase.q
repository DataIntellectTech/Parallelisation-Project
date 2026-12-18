/ plain KDB-X under the memory cap: one job of TASK's tasks with peach, once; prints the seconds taken
/ started by src/benchmarking/capped.sh inside a systemd-run scope: if the kernel kills it, nothing is printed and capped.sh records it as killed

system "l src/approvedtasks.q";                           / before the HDB: loading the HDB changes directory
/ peach threads can't call system, so hold waits in q instead of with sleep: same memory, held for the same time
.task.hold:{[a] v:(a[`mb]*131072)#0; e:.z.p+a[`secs]*0D00:00:01; while[.z.p<e]; count v};
system "l ",getenv`HDB_DIR;
tt:`$getenv`TASK;

/ hold: HOLD_N tasks of HOLD_MB each, held for HOLD_SECS; ohlc: one HDB date per task
args:`hold`ohlc!(("J"$getenv`HOLD_N)#enlist `mb`secs!"J"$getenv each `HOLD_MB`HOLD_SECS; date);

t0:.z.p;
(.task tt) peach args tt;
-1 string 1e-9*`long$.z.p-t0;
exit 0