/ end to end with lockdown on: users can only call USER_FUNCS, while the secondaries and the primary's own timers
/ carry on working. The first test switches lockdown on (integration.env has it off); this file gets its own
/ primary, so that doesn't affect any other spec. From then on, only calls a real user could make are used
/ run: tests/integration.sh lockdown

system "l tests/helpers/it.q";

/ the primary's port, for the async test's own connection
.lk.port:`$"::",getenv`PRIMARY_PORT;

/ send msg to the primary: "" if it ran, otherwise the error that came back
.lk.err:{[msg] @[{.it.q x; ""}; msg; {[e] e}]};

/ the primary's status, through the user function
.lk.status:{.it.q (`.primary.status; ::)};

.tst.desc["lockdown: users are limited to USER_FUNCS, everything else keeps working"]{
  should["have every spawned secondary registered, then switch lockdown on"]{
    1b musteq .it.ready[];
    .it.q ({`.primary.lockdown set 1b}; ::);
    1b musteq 0<count .lk.err "1+1";
    };
  should["refuse strings, lambdas and functions not in USER_FUNCS"]{
    1b musteq 0<count .lk.err ".primary.lockdown:0b";
    1b musteq 0<count .lk.err ({`.primary.lockdown set 0b}; ::);
    1b musteq 0<count .lk.err (`.primary.purgeresults; ::);
    1b musteq 0<count .lk.err (`.primary.taskupdate; 1; `done; ()!());
    };
  should["allow .primary.status, with every secondary free"]{
    s:.lk.status[];
    1b musteq 0<count s`secondaries;
    1b musteq all `free=s[`secondaries]`status;
    };
  should["make newjob wait, then return the job id, result paths and help"]{
    r:.it.q (`.primary.newjob; `sumtil; 10 20 30; ()!());
    99h musteq type r;
    1b musteq all `jobid`resultpaths`helpmsg in key r;
    (sum each til each 10 20 30) mustmatch raze get each r`resultpaths;
    r[`resultpaths] mustmatch .it.q (`.primary.jobpaths; r`jobid);
    };
  should["throw a failed job's error, which only the timer's timeout check can give it"]{
    t:.z.p;
    e:.lk.err (`.primary.newjob; `sleep; 5; ([timeout:00:00:01.000; retriesmax:0i]));
    1b musteq e like "job *";
    1b musteq 0<count e ss "timeout";
    / failed by the timeout, not after the 5 second sleep: so the primary's timers still run under lockdown
    1b musteq (.z.p-t)<0D00:00:04;
    };
  should["run a job sent async to done, with no reply"]{
    d0:.lk.status[][`taskcounts;`done];
    h:hopen .lk.port;
    neg[h](`.primary.newjob; `sumtil; 10 20; ()!());
    neg[h][];
    1b musteq .it.waitfor[{[d;x] (d+2)<=.lk.status[][`taskcounts;`done]}[d0]; 20];
    / the connection still works afterwards
    99h musteq type h(`.primary.status; ::);
    hclose h;
    };
 };