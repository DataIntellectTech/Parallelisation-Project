/ unit specs for lockdown: .primary.denied decides whether a message from a handle may run, and .primary.register
/ refuses an id that's already live
/ denied takes the handle and the message as arguments, so no connection is needed. The handler's own checks (lockdown
/ off, handle 0 is this process) need a real connection, so they're covered in tests/integration/lockdown_spec.q
/ run: tests/run.sh tests/unit/access_spec.q

setenv[`SPAWN_SECONDARY;enlist "0"];
if[not `primary in key `; system "l src/primary.q"];

/ a user's handle, and a registered secondary's
.ut.acuser:7i;
.ut.acsec:8i;

/ empty tables, one secondary registered on .ut.acsec, and a fixed user list and registration code so the tests don't
/ depend on the config; logs silenced, as register logs
.ut.acreset:{[]
  system "l schemas/primarytables.q";
  `secondaries upsert ([id:1; handle:.ut.acsec; pid:101i; status:`free]);
  .tst.mock[`.primary.userfuncs; `.primary.newjob`.primary.jobpaths`.primary.status];
  .tst.mock[`.primary.seccode; "testcode"];
  .tst.mock[`.log.info; {[x] ::}];
 };

/ 1b if message msg from handle h may run
.ut.acallowed:{[h;msg] ""~.primary.denied[h;msg]};

.tst.desc[".primary.denied - refused for everyone"]{
  before{
    .ut.acreset[];
    };
  should["refuse q code sent as a string"]{
    0b musteq .ut.acallowed[.ut.acuser; "1+1"];
    0b musteq .ut.acallowed[.ut.acsec; "1+1"];
    };
  should["refuse a single character"]{
    0b musteq .ut.acallowed[.ut.acuser; "a"];
    };
  should["refuse a message that isn't a list"]{
    0b musteq .ut.acallowed[.ut.acuser; 42];
    0b musteq .ut.acallowed[.ut.acuser; `.primary.status];
    0b musteq .ut.acallowed[.ut.acuser; ([a:1])];
    };
  should["refuse a list that starts with a function rather than its name"]{
    0b musteq .ut.acallowed[.ut.acuser; ({system x}; "ls")];
    0b musteq .ut.acallowed[.ut.acuser; (.primary.status; ::)];
    };
  should["give the reason as a string"]{
    r:.primary.denied[.ut.acuser; "1+1"];
    10h musteq type r;
    1b musteq 0<count r;
    };
 };

.tst.desc[".primary.denied - users"]{
  before{
    .ut.acreset[];
    };
  should["allow the functions in USER_FUNCS"]{
    1b musteq .ut.acallowed[.ut.acuser; (`.primary.status; ::)];
    1b musteq .ut.acallowed[.ut.acuser; (`.primary.newjob; `sumtil; 10 20; ()!())];
    1b musteq .ut.acallowed[.ut.acuser; (`.primary.jobpaths; 1)];
    };
  should["allow a call sent as a symbol list"]{
    1b musteq .ut.acallowed[.ut.acuser; `.primary.jobpaths`x];
    };
  should["refuse a function not in USER_FUNCS"]{
    0b musteq .ut.acallowed[.ut.acuser; (`.primary.purgeresults; ::)];
    0b musteq .ut.acallowed[.ut.acuser; (`.primary.spawn; 9)];
    };
  should["refuse a secondary's functions"]{
    0b musteq .ut.acallowed[.ut.acuser; (`.primary.taskupdate; 1; `done; ()!())];
    0b musteq .ut.acallowed[.ut.acuser; (`.primary.heartbeatcheck; 0)];
    };
  should["follow USER_FUNCS as it is set"]{
    `.primary.userfuncs mock enlist `.primary.status;
    0b musteq .ut.acallowed[.ut.acuser; (`.primary.newjob; `sumtil; 10; ()!())];
    1b musteq .ut.acallowed[.ut.acuser; (`.primary.status; ::)];
    };
 };

.tst.desc[".primary.denied - secondaries"]{
  before{
    .ut.acreset[];
    };
  should["let a new secondary register with the registration code"]{
    1b musteq .ut.acallowed[99i; (`.primary.register; ([id:2; pid:102i; host:`localhost; seccode:"testcode"]))];
    };
  should["refuse register without the code, or with the wrong one"]{
    0b musteq .ut.acallowed[99i; (`.primary.register; ([id:2; pid:102i; host:`localhost]))];
    0b musteq .ut.acallowed[99i; (`.primary.register; ([id:2; pid:102i; host:`localhost; seccode:"guess"]))];
    0b musteq .ut.acallowed[99i; enlist `.primary.register];
    };
  should["allow a registered secondary its functions"]{
    1b musteq .ut.acallowed[.ut.acsec; (`.primary.heartbeatcheck; 1000)];
    1b musteq .ut.acallowed[.ut.acsec; (`.primary.taskupdate; 1; `running; ()!())];
    };
  should["refuse a secondary a user's function"]{
    0b musteq .ut.acallowed[.ut.acsec; (`.primary.newjob; `sumtil; 10; ()!())];
    };
  should["treat a closed secondary's handle as a user"]{
    update status:`closed from `secondaries where id=1;
    0b musteq .ut.acallowed[.ut.acsec; (`.primary.heartbeatcheck; 1000)];
    1b musteq .ut.acallowed[.ut.acsec; (`.primary.status; ::)];
    };
 };

.tst.desc[".primary.register - ids"]{
  before{
    .ut.acreset[];
    };
  should["refuse an id that's already registered and live, and leave the live secondary alone"]{
    e:@[.primary.register; ([id:1; pid:999i; host:`localhost]); {[e] e}];
    1b musteq e like "*already registered*";
    .ut.acsec musteq secondaries[1]`handle;
    101i musteq secondaries[1]`pid;
    };
  should["let a closed secondary's id register again, as a respawn does"]{
    update status:`closed from `secondaries where id=1;
    .primary.register ([id:1; pid:999i; host:`localhost]);
    999i musteq secondaries[1]`pid;
    };
 };