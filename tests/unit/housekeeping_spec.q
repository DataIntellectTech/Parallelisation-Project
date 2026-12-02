/ unit specs for housekeeping: .primary.save, .primary.loadtable (a restart) and .primary.purge
/ loads primary.q once (spawning off). Uses its own TABLE_DIR and RESULTS_DIR under /tmp, so real saved tables and
/ results are never touched. No secondaries are registered: tasks are finished with .primary.taskupdate, as a secondary would
/ run: tests/run.sh tests/unit/housekeeping_spec.q

setenv[`SPAWN_SECONDARY;enlist "0"];
if[not `primary in key `; system "l src/primary.q"];

.ut.hkdir:"/tmp/qfw-housekeeping-spec";
.ut.hktables:.ut.hkdir,"/state";
.ut.hkresults:.ut.hkdir,"/results";

/ empty tables and ids, as a primary has when it starts; leaves the saved files alone
.ut.hkfresh:{[]
  system "l schemas/primarytables.q";
  .primary.lasttaskid:0;
  .primary.lastjobid:0;
 };

/ fresh tables and empty TABLE_DIR and RESULTS_DIR folders
.ut.hkreset:{[]
  .ut.hkfresh[];
  system "rm -rf ",.ut.hkdir;
  system "mkdir -p ",.ut.hktables," ",.ut.hkresults;
 };

/ logs silenced; settings pointed at the /tmp folders; no memory caps, so no job is refused
.ut.hkmocks:{[]
  .tst.mock[`.log.info; {[x] ::}];
  .tst.mock[`.log.warn; {[x] ::}];
  .tst.mock[`.log.debug; {[x] ::}];
  .tst.mock[`.primary.tasktypes; enlist `sumtil];
  .tst.mock[`.primary.memcap; 0N];
  .tst.mock[`.primary.cgroupcap; 0N];
  .tst.mock[`.primary.lastjobid; 0];
  .tst.mock[`.primary.tabledir; .ut.hktables];
  .tst.mock[`.primary.resultsroot; .ut.hkresults];
  .tst.mock[`.primary.savedtables; `jobs`tasks];
  .tst.mock[`.primary.jobsmaxage; `second$0N];
  .tst.mock[`.primary.jobsmaxrows; 0N];
 };

/ a job of n sumtil tasks, returns the job id
.ut.hkjob:{[n] .primary.newjob[`sumtil; 10*1+til n; ()!()]};

/ the task ids of job j
.ut.hktids:{[j] exec taskid from tasks where jobid=j};

/ finish task tid as done, its result saved at p
.ut.hkdoneat:{[tid;p]
  p set tid;
  .primary.taskupdate[tid;`dispatched;()!()];
  .primary.taskupdate[tid;`running;()!()];
  .primary.taskupdate[tid;`done;([resultpath:p; resultbytes:hcount p; membefore:0; memafter:0])];
 };

/ finish every task of job j, each result saved where a secondary would: RESULTS_DIR/<jobid>/<taskid>
.ut.hkfinish:{[j] {[j;t] .ut.hkdoneat[t; hsym `$.ut.hkresults,"/",string[j],"/",string t]}[j] each .ut.hktids j};

/ make job j look as if it finished age ago
.ut.hkage:{[j;age]
  update finishedtime:.z.p-age from `jobs where jobid=j;
  update finishedtime:.z.p-age from `tasks where jobid=j;
 };

/ 1b if a file or folder exists
.ut.hkexists:{[path] not ()~key hsym `$path};

.tst.desc[".primary.save"]{
  before{
    .ut.hkmocks[];
    .ut.hkreset[];
    };
  after{
    system "rm -rf ",.ut.hkdir;
    };
  should["do nothing when TABLE_DIR is empty"]{
    `.primary.tabledir mock "";
    .ut.hkjob 2;
    .primary.save[];
    0 musteq count key hsym `$.ut.hktables;
    };
  should["write each table in SAVED_TABLES to TABLE_DIR"]{
    .ut.hkjob 2;
    .primary.save[];
    `jobs`tasks mustmatch asc key hsym `$.ut.hktables;
    };
  should["save the tables as they are"]{
    .ut.hkjob 2;
    .primary.save[];
    jobs mustmatch get hsym `$.ut.hktables,"/jobs";
    tasks mustmatch get hsym `$.ut.hktables,"/tasks";
    };
  should["save when a job finishes"]{
    j:.ut.hkjob 2;
    .ut.hkfinish j;
    `done musteq (get hsym `$.ut.hktables,"/jobs")[j]`state;
    };
 };

.tst.desc[".primary.loadtable - a restart"]{
  before{
    .ut.hkmocks[];
    .ut.hkreset[];
    };
  after{
    system "rm -rf ",.ut.hkdir;
    };
  should["load nothing when there is no saved file"]{
    0 musteq .primary.loadtable`jobs;
    0 musteq count jobs;
    };
  should["bring back finished jobs and tasks unchanged"]{
    j:.ut.hkjob 2;
    .ut.hkfinish j;
    sj:jobs; st:tasks;
    .ut.hkfresh[];
    .primary.loadtable each `jobs`tasks;
    sj mustmatch jobs;
    st mustmatch tasks;
    };
  should["mark a job that was running as failed"]{
    j:.ut.hkjob 2;
    .primary.save[];
    .ut.hkfresh[];
    .primary.loadtable each `jobs`tasks;
    `failed musteq jobs[j]`state;
    "primary restarted" mustmatch jobs[j]`err;
    };
  should["mark its unfinished tasks as failed, with reason restart"]{
    j:.ut.hkjob 2;
    .primary.save[];
    .ut.hkfresh[];
    .primary.loadtable each `jobs`tasks;
    1b musteq all `failed=exec state from tasks where jobid=j;
    1b musteq all `restart=exec reason from tasks where jobid=j;
    };
  should["carry on the job and task ids, so a new job never reuses an old id"]{
    j:.ut.hkjob 3;
    .primary.save[];
    .ut.hkfresh[];
    .primary.loadtable each `jobs`tasks;
    j2:.ut.hkjob 1;
    (j+1) musteq j2;
    4 musteq first .ut.hktids j2;
    };
 };

.tst.desc[".primary.purge"]{
  before{
    .ut.hkmocks[];
    .ut.hkreset[];
    };
  after{
    system "rm -rf ",.ut.hkdir;
    };
  should["purge a finished job older than the max age, with its tasks and results folder"]{
    `.primary.jobsmaxage mock 01:00:00;
    j:.ut.hkjob 2;
    .ut.hkfinish j;
    .ut.hkage[j; 0D02];
    1 musteq .primary.purge[];
    0 musteq count jobs;
    0 musteq count select from tasks where jobid=j;
    0b musteq .ut.hkexists .ut.hkresults,"/",string j;
    };
  should["keep a job finished more recently than the max age"]{
    `.primary.jobsmaxage mock 01:00:00;
    j:.ut.hkjob 2;
    .ut.hkfinish j;
    0 musteq .primary.purge[];
    1 musteq count jobs;
    1b musteq .ut.hkexists .ut.hkresults,"/",string j;
    };
  should["never purge a running job"]{
    `.primary.jobsmaxage mock 01:00:00;
    `.primary.jobsmaxrows mock 0;
    j:.ut.hkjob 2;
    0 musteq .primary.purge[];
    `running musteq jobs[j]`state;
    };
  should["purge the oldest finished jobs over the row limit"]{
    `.primary.jobsmaxrows mock 2;
    js:{j:.ut.hkjob 1; .ut.hkfinish j; j} each 1 2 3;
    .ut.hkage'[js; 0D03 0D02 0D01];
    1 musteq .primary.purge[];
    (1_js) mustmatch exec jobid from jobs;
    };
  should["leave other jobs' results folders alone"]{
    `.primary.jobsmaxage mock 01:00:00;
    j1:.ut.hkjob 1;
    .ut.hkfinish j1;
    j2:.ut.hkjob 1;
    .ut.hkfinish j2;
    .ut.hkage[j1; 0D02];
    1 musteq .primary.purge[];
    0b musteq .ut.hkexists .ut.hkresults,"/",string j1;
    1b musteq .ut.hkexists .ut.hkresults,"/",string j2;
    (enlist j2) mustmatch exec jobid from jobs;
    };
  should["do nothing, and not save, when nothing has expired"]{
    `.primary.jobsmaxage mock 01:00:00;
    j:.ut.hkjob 1;
    .ut.hkfinish j;
    system "rm -f ",.ut.hktables,"/*";
    0 musteq .primary.purge[];
    0 musteq count key hsym `$.ut.hktables;
    };
 };