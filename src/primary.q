// this is the primary process that monitors secondaries and assigns tasks
// start from top level dir with
// x src/primary.q -p 45000

// load in schema
system"l schemas/primarytables.q";

// load in common code libs
// todo: change this in the future to load in the entire common code or all files with an each
// also look at resolving the dir name for a full file path use an env var in the config file
system"l src/common/log.q";
system"l src/common/timer.q";
system"l src/common/os.q";
system"l src/common/mem.q";
system"l src/common/cgroup.q";
system"l src/common/housekeeping.q";
system"l src/common/access.q";

// get env vars and set intial value for variables
.primary.starttime:0Np;
.primary.stale:00:00:00.001*"J"$getenv`STALE_MS;
.primary.heartbeat:00:00:00.001*"J"$getenv`HEARTBEAT_MS;
.primary.logdir:getenv`LOG_DIR;
.primary.logagedays:"J"$getenv`LOG_AGE_DAYS;
.primary.spawnsecondaries:"B"$getenv`SPAWN_SECONDARY;
.primary.numsecondaries:"J"$getenv`NUM_SECONDARYS;
.primary.stopgraceperiod:"J"$getenv`STOP_GRACE_PERIOD_SECS;
.primary.qbin:getenv[`KDBX_HOME],"/bin/q";
.primary.secondarythreads:1|"J"$getenv`THREADS;
.primary.gcmode:getenv`GC_MODE;                             // each secondary's -g: 0 deferred (q's default), 1 immediate; empty: not passed
.primary.tasktimeout:`time$"J"$getenv `TASK_TIMEOUT_MS;
.primary.taskretries:"I"$getenv`TASK_RETRIES_MAX;
.primary.tasktypes:`$"," vs getenv`TASK_TYPES;
.primary.lasttaskid:0;
.primary.resultsroot:getenv `RESULTS_DIR;
.primary.memhistorymax:3600^"J"$getenv`MEM_HISTORY_MAX;
.primary.selfmem:0N;                                        // the primary's own rssanon, bytes, from the last poll
.primary.memcap:"J"$getenv`GLOBAL_MEM_LIMIT;                // the global cap in bytes
.primary.paused:0b;                                         // is dispatching new tasks held back by the mem cap
.primary.pausedsince:0Np;                                   // when the current pause started
.primary.pausedtotal:0D;                                    // total time spent paused
.primary.pausecount:0;                                      // how many times dispatch has paused
.primary.secondarystates:`free`busy`stale`closed;
.primary.taskstates:`queued`dispatched`running`done`failed;
.primary.retryreasons:`$"," vs getenv`RETRY_REASONS;
.primary.respawnmax:"J"$getenv`RESPAWN_MAX;                 // restarts allowed per spawned secondary; 0 or unset = never
.primary.cgroupcap:"J"$getenv`CGROUP_MEM_LIMIT;             // the kernel's cap (MemoryMax), recorded as an oom-killed task's memafter
.primary.oomkills:0N;                                       // the cgroup's oom_kill count at the last check
.primary.lastjobid:0;
.primary.minheadroom:0f^"F"$getenv`MIN_HEADROOM;
.primary.estimatemargin:1f^"F"$getenv`ESTIMATE_MARGIN;
.primary.savedtables:(`$"," vs getenv`SAVED_TABLES) except `;
.primary.tabledir:getenv`TABLE_DIR;
.primary.jobsmaxrows:"J"$getenv`JOBS_MAX_ROWS;
.primary.jobsmaxage:`second$"J"$getenv`JOBS_MAX_AGE_SECS;
.primary.purgeinterval:"J"$getenv`PURGE_INTERVAL_SECS;
.primary.lockdown:"B"$getenv`LOCKDOWN;
.primary.userfuncs:(`$"," vs getenv`USER_FUNCS) except `;
.primary.seccode:getenv`SEC_CODE; 

// dict of secondaries ids to their pids that the primary started
.primary.spawned:(`long$())!`int$();

// defaults for the optional task fields, newtask fills any missing field from here
.primary.taskdefaults:([priority:0i; memestimate: 0N; timeout: .primary.tasktimeout; retriesmax: .primary.taskretries]);

// what each task status can move to
.primary.taskchange:([queued: `dispatched`failed; dispatched: `running`failed; running: `done`failed; done:`$(); failed:enlist `queued]);

// the time column that gets updated at each task status
.primary.statustime:([dispatched: `dispatchedtime; running: `startedtime; done: `finishedtime; failed: `finishedtime]);

// restarts so far, by secondary id
.primary.respawns:(`long$())!`long$();

// jobs waiting to be completed mapping job id to the handle that called it
.primary.waiting:(`long$())!`int$();

// when a secondary starts add it to the secondaries table
// example run:
// .primary.register ([id:5; pid:4000i; host:`localhost])
.primary.register:{[info]
  if[info[`id] in .primary.usedids[]; '"secondary ",string[info`id]," is already registered"];
  `secondaries upsert ([id: info`id; handle: .z.w; pid: info`pid; host: info`host; status: `free;
    lastheartbeat: .z.p; consecutivefails: 0i; healthy: 1b; spawned: info[`id] in key .primary.spawned;
    starttime: .z.p; registeredtime: .z.p; tasktypes: (); currenttask: 0N; rssanon: 0N; vmrss: 0N; memtime: 0Np]);
  .log.info "secondary ", string[info`id], " registered at: ", string .z.p;
  .primary.resultsroot
 };

// called by each secondary to let the primary know it is not idle
// called from the secondary like:
// neg[.secondary.handle](`.primary.heartbeatcheck; .secondary.rssanon[])
.primary.heartbeatcheck:{[mem]
  update lastheartbeat:.z.p, rssanon:mem, memtime:.z.p from `secondaries where handle=.z.w;
  update status:`free from `secondaries where handle=.z.w, status=`stale;
 };

// mark secondaries that arent sending updates as stale
.primary.check:{
  if[not count secondaries; :()];
  stale: exec id from secondaries where status=`free, lastheartbeat < .z.p - .primary.stale;
  if[count stale;
    update status:`stale from `secondaries where id in stale;
    .log.warn "no heartbeat from secondary ",(", " sv string stale)];
 };

// how many of each state appear in the status col, done like this so can have 0 for failed say if no failed in the status col
.primary.countby:{[states;statuscol] states!sum each statuscol=/:states};

// a snapshot of the primarys status
// memory is in bytes headroom how far under the cap we are
.primary.status:{
  secs:select id, pid, status, spawned, currenttask, rssanon, restarts:0^.primary.respawns id, lastseen:`time$.z.p-lastheartbeat from 0!secondaries;
  tot:.primary.totalmem[];
  mem:([total:tot; cap:.primary.memcap; headroom:.primary.memcap-tot; primary:.primary.selfmem]);
  pt:.primary.pausedtotal+$[.primary.paused; .z.p-.primary.pausedsince; 0D];
  disp:([paused:.primary.paused; pausecount:.primary.pausecount; pausedtotal:pt; pausedsince:.primary.pausedsince]);
  ([time: .z.p; uptime: .z.p - .primary.starttime; memory: mem; dispatch: disp; secondaries: secs; seccounts: .primary.countby[.primary.secondarystates;exec status from secondaries]; taskcounts: .primary.countby[.primary.taskstates;exec state from tasks]])
 };

// the same snapshot, printed for a person at the console
.primary.showstatus:{
  pristatus:.primary.status[];
  fmt:{[d] ", " sv {[d;k] string[d k]," ",string k}[d] each key d};
  -1 "== primary status ",string[pristatus`time],"  uptime ",string[pristatus`uptime]," ==";
  m:pristatus`memory;
  -1 "memory: ",.primary.mb[m`total]," in use, ",$[null m`cap; "no cap"; .primary.mb[m`cap]," cap, ",.primary.mb[m`headroom]," headroom"];
  d:pristatus`dispatch;
  -1 "dispatch: ",$[d`paused; "PAUSED (memory over the cap) since ",string d`pausedsince; "running"],", paused ",string[d`pausecount]," times for ",string d`pausedtotal;
  -1 "secondaries: ",fmt pristatus`seccounts;
  show `id xasc select id, pid, status, spawned, task:currenttask, memmb:0.1*floor 0.5+10*rssanon%1048576, restarts, lastseen from pristatus`secondaries;
  -1 "tasks: ",fmt pristatus`taskcounts;
 };

// used to start a secondary process
.primary.spawncmd:{
  " " sv (.primary.qbin; "src/secondary.q"; "-id"; string x; "-s"; string .primary.secondarythreads),$[count .primary.gcmode; ("-g"; .primary.gcmode); ()]
 };

// ids taken right now: registered and still connected
.primary.usedids:{
  exec id from secondaries where status<>`closed
 };

// the lowest id not in use, e.g. 3 when 1, 2 and 4 are taken
.primary.nextid:{
  ids:.primary.usedids[];
  min (1+til 1+count ids) except ids
 };

// bring up a secondary with a given id
// example usage:
// .primary.spawn 1
.primary.spawn:{
  if[not (type x) in -5 -6 -7h; '"a secondary's id must be a whole number"];
  if[not x within 1 1000; '"a secondary's id must be from 1 to 1000"];
  if[x in .primary.usedids[];
    .log.warn "secondary ",string[x]," already exists; next available id is ",string .primary.nextid[];
    :()];
  .os.mkdir .primary.logdir;
  logfile:.primary.logdir,"/sec",string[x],".",ssr[19#string .z.p;":";"."],".log";
  startcmd:.primary.spawncmd[x]," < /dev/null >> ",logfile," 2>&1 & echo $!";
  pid:"I"$first system startcmd;
  .log.info "running system command: ", startcmd;
  .primary.spawned[x]:pid;
  .log.info "spawned secondary ",string[x]," , pid ",string pid;
 };

// used to shut down all spawned secondaries
// used when the primary is shut down to stop any secondaries it started
.primary.stop:{
  .log.info "stopping secondaries";
  handles:exec handle from secondaries where not null handle, not status=`closed;
  {[h] @[{[h] neg[h](`.secondary.stop;::); neg[h][]}; h; {[e] ::}]} each handles;
  .os.sleep .primary.stopgraceperiod;
  left:p where .os.exists each "/proc/",/:string p:value .primary.spawned;
  if[count left;
    .log.warn "killing secondaries that didn't exit: pids ",", " sv string left;
    {[p] @[.os.kill9;p;{[e] ::}]} each left];
  .primary.spawned:(`long$())!`int$();
  .log.info "stopped";
 };

// keep track of task ids
.primary.nexttaskid:{
  .primary.lasttaskid+::1;
  .primary.lasttaskid
 };

// add a new task to the tasks table
// task is a dict with tasktype and args always required every other col is optional
// example run:
// .primary.newtask ([tasktype:`sumtil; args:1000])
.primary.newtask:{[task]
  if[not 99h=type task;
    .log.warn "newtask: a task must be a dict"; :0N];
  if[not all `tasktype`args in key task;
    .log.warn "newtask: tasktype and args are required"; :0N];
  if[not task[`tasktype] in .primary.tasktypes;
    .log.warn "newtask: unknown task type ",string task`tasktype; :0N];  // this can be rejected here before it gets to a secondary
  if[count bad:key[task] except `tasktype`args,key .primary.taskdefaults;
    .log.warn "newtask: unknown fields ",", " sv string bad; :0N];
  tid:.primary.nexttaskid[];
  data:.primary.taskdefaults,task,
    ([taskid:tid; args:enlist task`args; submittedtime:.z.p; retrycount:0i; state:`queued; secondaryid:0N; dispatchedtime:0Np; startedtime:0Np;
    finishedtime:0Np; membefore:0N; memafter:0N; memaftergc:0N; err:""; reason:`; resultpath:`; resultbytes:0N; jobid:0N; user:`]);
  `tasks upsert data;
  .log.debug "new task ",string[tid]," ",string task`tasktype;
  tid
 };

// splits a job up into individual tasks, when called over a handle it will make the user wait until the job is complete
// then .primary.reply will send the result back to the user
// .primary.newjob[`vwap; 2026.01.01 2026.01.02 2026.01.03; ([priority:1])]
// .primary.newjob[`vwap; 2026.01.01 2026.01.02 2026.01.03; ()!()]
.primary.newjob:{[tasktype; args; params]
  args:$[(0>type args) or 99h=type args; enlist args; args];
  if[not tasktype in .primary.tasktypes; '"unknown task type ",string tasktype];
  if[not count args; '"no args: a job needs at least one task"];
  if[count bad:key[params] except key .primary.taskdefaults; '"unknown params ",(", " sv string bad),"; optional params are: ",", " sv string key .primary.taskdefaults];
  params:@[.primary.taskdefaults, params; `priority`retriesmax; {$[(abs type x) in 5 6 7h; `int$x; x]}];
  if[count bad:where not (type each params)=type each .primary.taskdefaults; '"wrong type for ",", " sv {string[x]," (should be like ",.Q.s1[.primary.taskdefaults x],")"} each bad];
  est:.primary.estimatemem[tasktype; args];
  if[not est`run;
    .log.warn "job refused for ",string[.z.u],": ",est`reason;
    '"job refused: ",est`reason];
  if[null params`memestimate; params[`memestimate]:est`estimate];
  ids:.primary.newtask each {y,([tasktype: x; args: z])}[tasktype;params] each args;
  if[any null ids;
    delete from `tasks where taskid in ids;
    '"could not create every task for the job, see the log"];
  jid:.primary.lastjobid+:1;
  update jobid:jid, user:.z.u from `tasks where taskid in ids;
  pri:params`priority;
  `jobs upsert (jid; tasktype; .z.u;`int$count ids; pri; `running; .z.p; 0Np; 0N; "");
  .log.info "new job ",string[jid]," for ",string[.z.u],": ",string[count ids]," ",string[tasktype]," tasks (",string[first ids],"..",string[last ids],"), priority ",string pri;
  if[0<>.z.w;
    .primary.waiting[jid]:.z.w;
    if[not @[{-30!x; 1b}; (::); 0b]; .primary.waiting _: jid]];
  .primary.dispatch[];
  jid
 };

// checks if a job has completed, if yes updates the total size of the result of it
// if it fails anywhere cancels the rest of the job
.primary.jobcheck:{[tid]
  jid:first exec jobid from tasks where taskid = tid;
  if[null jid; :()];
  if[not `running ~ first exec state from jobs where jobid = jid; :()];
  states:exec state from tasks where jobid = jid;
  if[`failed in states;
    fail:first 0!select taskid, reason, err from tasks where jobid = jid, state = `failed;
    error:"task ",string[fail`taskid]," failed (",string[fail`reason],"): ",fail`err;
    update state:`failed, finishedtime:.z.p, err:enlist error from `jobs where jobid = jid;
    .primary.canceljob jid;
    .primary.save[];
    .primary.reply jid;
    :.log.warn "job ",string[jid]," failed: ",error];
  if[all states=`done;
    bytesize:exec sum resultbytes from tasks where jobid=jid;
    update state:`done, finishedtime:.z.p, resultbytes:bytesize from `jobs where jobid = jid;
    .log.info "job ",string[jid]," is done: ",string[count states]," tasks, ",.primary.mb bytesize;
    .primary.save[];
    .primary.reply jid];
 };

// if a task fails that is part of a bigger job it will cancel the remaining tasks for that job that havent started
.primary.canceljob:{[jid]
  qdtasks:exec taskid from tasks where jobid = jid, state = `queued;
  if[not count qdtasks; :()];
  .primary.taskupdate[; `failed; ([err:"cancelled: another part of job ",string[jid]," failed"; reason:`cancelled])] each qdtasks;
  .log.warn "job ",string[jid],": cancelled ",string[count qdtasks]," queued tasks";
 };

// get the paths to where the result was saved for all tasks under the same jobid
// example run; raze get each .primary.jobpaths 1
.primary.jobpaths:{[jid]
  state:first exec state from jobs where jobid = jid;
  if[not `done ~ state; '"job ",string[jid]," is ",string state];
  exec resultpath from tasks where jobid = jid, not null resultpath
 };

// Claude
// what earlier tasks say about a job's memory, checked for the whole job at once; history is the in-memory tasks table
// returns ([estimate: bytes, 0N if unknown; run: 1b if the job may run; reason: "" or why not])
// refused if the type has needed at least the kernel's cap (it couldn't run even on its own), or if an arg was killed
// for memory while running on its own; an arg killed while sharing the machine is estimated at the cap, so V2 runs it alone
.primary.estimatemem:{[ttype; jobargs]
  h:0!select args, state, reason, used:memafter-membefore, memafter, memestimate from tasks where tasktype=ttype, state in `done`failed;
  if[not count h; :([estimate:0N; run:1b; reason:""])];   // never run before: nothing to go on, so let it run and learn from it
  est:$[count u:exec used from h where state=`done, not null used; max u; 0N];
  kcap:.primary.memcap^.primary.cgroupcap;                // the kernel's cap: CGROUP_MEM_LIMIT, or GLOBAL_MEM_LIMIT if that isn't set
  if[(not null kcap) and est>=kcap;
    :([estimate:est; run:0b; reason:string[ttype]," tasks need about ",.primary.mb[est],", at or over the kernel's cap of ",.primary.mb kcap])];
  seen:select from h where (-8!'first each args) in -8!'jobargs;
  if[(not null kcap) and count kills:select from seen where reason=`oom, memafter>=kcap, memestimate>=memafter;
    :([estimate:est; run:0b; reason:string[count distinct -8!'first each kills`args]," of this job's ",string[ttype],
      " args were killed for memory while running on their own, under a ",.primary.mb[max kills`memafter]," cap (e.g. ",(-3!first first kills`args),"); the kernel's cap is ",.primary.mb kcap])];
  ([estimate:est|max 0N,exec memafter from seen where reason=`oom; run:1b; reason:""])
 };

// update task status using .primary.taskchange and .primary.statustime
// params allows us to update other columns eg. retriesmax and retrycount
// if nothing for params it should be an empty dict
.primary.taskupdate:{[tid; newstate; params]
  if[null tasks[tid]`state; 
    .log.warn"the task id ",string[tid]," is not present in the tasks table";
    :0b];
  oldstate: tasks[tid]`state;
  if[not newstate in .primary.taskchange oldstate; 
    .log.warn"the new task state ",string[newstate]," is not a valid option, choose one of the following: ",", " sv string .primary.taskchange oldstate;
    :0b];
  timecol: $[newstate in key .primary.statustime; (enlist .primary.statustime newstate)!enlist .z.p; ()!()];
  params: params, timecol, ([taskid: tid; state: newstate]);
  upsert[`tasks; params];
  .log.info "updated task id ",string[tid]," from ",string[oldstate]," to ",string newstate;
  if[newstate in `done`failed;
    sid:tasks[tid]`secondaryid;
    update status:`free, currenttask:0N, lastheartbeat:.z.p from `secondaries where id=sid, currenttask=tid, status=`busy;
    // Claude as part of bench-401
    // the secondary has just given its memory back (.Q.gc[]): use its own after-gc figure until the next poll,
    // so dispatch sees the freed memory straight away instead of the last poll's reading
    if[`memaftergc in key params;
      if[not null params`memaftergc; update rssanon:params`memaftergc from `secondaries where id=sid]];
    if[newstate=`failed; .primary.retry tid];
    .primary.jobcheck tid;
    .primary.dispatch[]];  // prevents us waiting on the timer, when benchmarking this was the biggest this was biggest bottleneck so added it
  1b
 };

// sends the task to the secondary, if sending fails early exit and mark as stale
.primary.sendtask:{[sid; tid]
  if[not (`free~secondaries[sid]`status) and `queued~tasks[tid]`state; :()];
  h:first exec handle from secondaries where id=sid;
  t:tasks tid;
  update status:`busy, currenttask:tid from `secondaries where id=sid;
  .primary.taskupdate[tid; `dispatched; ([secondaryid: sid])];
  savepath:$[null t`jobid; "nojob/",string tid; string[t`jobid],"/",string tid];
  res:@[neg[h]; (`.secondary.runtask; tid; t`tasktype; first t`args; savepath); {[error] (`sendfailed; error)}];
  if[`sendfailed~ first res;
    .log.warn "cannot send task ",string[tid]," to secondary ",string sid;
    update status:`stale, currenttask: 0N from `secondaries where id=sid;
    :.primary.taskupdate[tid; `failed; ([err:"send failed with error: ",last res; reason:`sendfailed])];
   ];
  .log.info "sent task ",string[tid]," (",string[t`tasktype],") to secondary ",string sid;
 };

// hand a queued task to a secondary, do it by priority then by oldest first
// nothing new runs when total mem is over the cap
// will run on a timer every 1 sec
.primary.dispatch:{
  if[.primary.overcap[]; :()];
  freesec: exec id from secondaries where status=`free;
  if[not count freesec; :()];
  failedjobs:exec jobid from jobs where state=`failed;
  qtasks: exec taskid from `priority xdesc 0!select taskid, priority from tasks where state=`queued, not jobid in failedjobs;
  if[not count qtasks; :()];
  qtasks:.primary.fit[qtasks; count freesec];
  n:min count[freesec], count qtasks;
  .primary.sendtask'[n#freesec; n#qtasks];
 };

// rerun a failed task if its reason is in RETRY_REASONS and it has retries left
.primary.retry:{[tid]
  t:tasks tid;
  if[not t[`reason] in .primary.retryreasons; :0b];
  if[not null t`jobid; if[not `running~jobs[t`jobid]`state;
    .log.info "not retrying task ",string[tid],": its job ",string[t`jobid]," has already failed";
    :0b]];
  if[t[`retrycount]>=t`retriesmax;
    .log.warn "task ",string[tid]," has used all ",string[t`retriesmax]," retries, leaving it failed";
    :0b];
  oom:`oom=t`reason;
  kernalcap:.primary.memcap^.primary.cgroupcap;
  if[oom and t[`memestimate]>=kernalcap;
    .log.warn "task ",string[tid]," was killed for memory while running on its own, leaving it failed";
    :0b];
  .log.info "retrying task ",string[tid],", retry ",string[1+t`retrycount]," of ",string[t`retriesmax],$[oom; ", on its own"; ""];
  .primary.taskupdate[tid; `queued; ([retrycount:1i+t`retrycount; memestimate:$[oom; kernalcap; t`memestimate]; secondaryid:0N; dispatchedtime:0Np; startedtime:0Np; finishedtime:0Np; membefore:0N; memafter:0N; memaftergc:0N; err:""; reason:`])];
 };

// Claude
// memory in use, or about to be, in bytes: the primary, plus each live secondary's memory now or, for a busy one,
// its task's estimate if that's more: a task that has just started hasn't grown yet
.primary.committedmem:{
  s:select rssanon, currenttask from secondaries where status<>`closed;
  taskest:0^(exec taskid!memestimate from tasks) s`currenttask;   // 0 for a free secondary or a task with no estimate
  (0^.primary.selfmem) + sum (0^s`rssanon)|taskest
 };

// Claude with edits from me
// V2: which of the queued tasks (already in dispatch order) to send now, at most n. Each goes only if what it needs
// (its estimate times ESTIMATE_MARGIN) fits in what's left under the cap, keeping MIN_HEADROOM of the cap
// spare; what's sent is reserved, so one dispatch can't hand out the same memory twice. A task that doesn't fit
// waits and a smaller one behind it can go. A task with no estimate goes while any memory is left (it's how a new
// type is learnt). With nothing running, the first task always goes, so it can't wait for ever. No cap: first n go
.primary.fit:{[qtasks; n]
  if[null .primary.memcap; :n sublist qtasks];
  headroom:.primary.memcap-.primary.committedmem[]+.primary.minheadroom*.primary.memcap;
  need:0^`long$ceiling .primary.estimatemargin*(exec taskid!memestimate from tasks) qtasks;
  if[not count select from secondaries where status=`busy; headroom:headroom|first need];
  left:headroom {[room;x] $[x<=room; room-x; room]}\ need;   // what's left after each task: one that fits uses its need
  n sublist qtasks where need<=headroom,-1_left                  // a task fits if it needs no more than was left before it
 };

// Claude with minor edits from me
// fail tasks that have run past their timeout. A busy secondary can't be interrupted, so its process is killed.
// Counts from startedtime, or dispatchedtime if the secondary never reported running
.primary.checktimeouts:{
  late:0!select taskid, secondaryid, timeout from tasks where state in `dispatched`running, .z.p>timeout + dispatchedtime^startedtime;
  if[not count late; :()];
  .primary.timeout'[late`taskid; late`secondaryid; late`timeout];
 };

// Claude with minor edits from me
// time out one task: take its secondary out of use and fail the task first, then kill the process.
// .z.pc fires once the process is dead, finds no task to fail as lost, and restarts the secondary
.primary.timeout:{[tid;sid;t]
  pid:first exec pid from secondaries where id=sid;
  .log.warn "task ",string[tid]," on secondary ",string[sid]," has run past its timeout of ",string[t],", killing pid ",string pid;
  update status:`closed, currenttask:0N from `secondaries where id=sid;
  .primary.taskupdate[tid; `failed; ([err:"timed out after ",string t; reason:`timeout])];
  @[.os.kill9; pid; {[e] .log.warn "could not kill secondary: ",e}];
 };

// restart a spawned secondary that has died, at most RESPAWN_MAX times each
.primary.respawnsecondary:{[sid]
  if[not sid in key .primary.spawned; :()];
  n:0^.primary.respawns sid;
  if[not n < .primary.respawnmax;
    .log.warn "secondary ",string[sid]," has been restarted ",string[n]," times already, max secondary restarts is ",string .primary.respawnmax;
    :()];
  .primary.respawns[sid]:n+1;
  .log.info "restarting secondary ",string[sid],", restart ",string[n+1]," of ",string .primary.respawnmax;
  .primary.spawn sid;
 };

// checks if the kernal has killed a process in our cgroup since the last check
.primary.oomkilled:{
  n:.cgroup.oomkills .primary.cgroupdir;
  if[null n; :0b];
  if[n<=.primary.oomkills; :0b];
  .primary.oomkills+:1;
  1b
 };

// Claude with minor edits from me
// read our own memory and every live secondary's from /proc in one call, store it, and add a history row
// works for busy secondaries too: nothing is asked of them. A pid that has gone gets nulls until .z.pc closes it
.primary.pollmem:{
  m:.mem.read .z.i, exec pid from secondaries where status<>`closed;
  .primary.selfmem:first exec rssanon from m where pid=.z.i;
  ra:exec pid!rssanon from m;
  rs:exec pid!vmrss from m;
  update rssanon:ra pid, vmrss:rs pid, memtime:.z.p from `secondaries where status<>`closed;
  sec:exec sum rssanon from secondaries where status<>`closed;
  `memhistory insert (.z.p; .primary.selfmem+sec; .primary.selfmem; sec; exec `int$count i from secondaries where status=`busy);
  if[.primary.memhistorymax<n:count memhistory; delete from `memhistory where i<n-.primary.memhistorymax];
 };

// Claude with minor edits from me
// bytes as whole MB, for logs
.primary.mb:{string[`long$x%1048576],"MB"};

// Claude with minor edits from me
// total memory in use: the primary plus every live secondary, from the last poll, in bytes
.primary.totalmem:{(0^.primary.selfmem) + exec sum rssanon from secondaries where status<>`closed};

// Claude with minor edits from me
// 1b if dispatch should hold back because total memory is over the cap; logs and times each pause and resume
.primary.overcap:{
  if[null .primary.memcap; :0b];
  // the last poll can be up to a second old: if it says we're over, read again so a task that just finished counts
  if[.primary.memcap<.primary.totalmem[]; .primary.pollmem[]];
  tot:.primary.totalmem[];
  overcap:tot>.primary.memcap;
  if[overcap and not .primary.paused;
    .primary.paused:1b; .primary.pausedsince:.z.p; .primary.pausecount+:1;
    .log.warn "pausing dispatch: memory ",.primary.mb[tot]," is over the cap of ",.primary.mb .primary.memcap];
  if[.primary.paused and not overcap;
    .primary.paused:0b; .primary.pausedtotal+:.z.p-.primary.pausedsince;
    .log.info "resuming dispatch: memory ",.primary.mb[tot]," is under the cap of ",.primary.mb[.primary.memcap],", was paused for ",string .z.p-.primary.pausedsince];
  overcap
 };

// for users connecting via ipc and sync msg, it will send a user the job id and the results paths once it is done
.primary.reply:{[jid]
  if[not jid in key .primary.waiting; :()];
  h:.primary.waiting jid;
  .primary.waiting:.primary.waiting _ jid;
  help:"to load the result run: raze get each h(`.primary.jobpaths; ",string[jid],")";
  respath:$[`done=jobs[jid]`state; 
    (h; 0b; ([jobid: jid; resultpaths: .primary.jobpaths jid; helpmsg: help])); 
    (h; 1b; "job ",string[jid]," failed: ",jobs[jid]`err)];
  @[{-30!x}; respath; {[error] .log.warn "could not send a job's result to its user: ",error}];
  .log.info "sent the result of job ",string[jid]," to handle ",string h;
 };

// just so we can have users query the jobs and tasks tables as whitelisted functions. Can also query the other tables if needed
.primary.gettable:{[tab] 
  if[not tab in tables[]; '"not a table, tables are: ",", " sv string tables[]];
  0!value tab
 };


// if a secondary loses connection mark it as closed, fail its task and try to respawn it if under RESPAWN_MAX
// a task killed for memory (oom) is retried once, on its own: see .primary.retry
.z.pc:{[h]
  // a user waiting on a result who disconnects can be removed
  .primary.waiting:(where not .primary.waiting=h)#.primary.waiting;
  secid: first exec id from secondaries where handle=h;
  if[null secid; :()];
  tid: first exec currenttask from `secondaries where id=secid;
  update status:`closed, handle:0Ni, currenttask: 0N from `secondaries where id=secid;
  oom:.primary.oomkilled[];
  .log.info "secondary ",string[secid]," has closed its connection to the primary",$[oom; ": killed by the kernel for using too much memory"; ""];
  if[not null tid;
    r:$[oom;
      ([err:"secondary killed by the kernel for using too much memory"; reason:`oom; memafter:.primary.memcap^.primary.cgroupcap]);
      ([err:"secondary lost"; reason:`lost])];
    .primary.taskupdate[tid; `failed; r];
    .log.warn"task ",string[tid]," was on secondary ",string[secid]," marked it as failed due to ",string r`reason;
   ];
  .primary.respawnsecondary secid;
 };

// quitting the primary saves jobs and tasks tables to disk then kills any spawned secondaries
.z.exit:{.primary.save[]; if[count .primary.spawned; .primary.stop[]]};


// start sequence
.primary.start:{
  .primary.starttime:: .z.p;
  if[not count .primary.resultsroot; '"RESULTS_DIR is not set"];
  if[not .primary.minheadroom within 0 0.99; '"MIN_HEADROOM must be from 0 to 0.99"];
  if[not .primary.estimatemargin>0; '"ESTIMATE_MARGIN must be above 0"];
  if[count bad:.primary.savedtables except tables[]; '"SAVED_TABLES has tables that don't exist: ",", " sv string bad];
  if[not null .primary.purgeinterval; if[not .primary.purgeinterval>0; '"PURGE_INTERVAL_SECS must be above 0"]];
  .log.info $[.primary.lockdown; "lockdown on, users can call: ",", " sv string .primary.userfuncs; "lockdown off: anyone connecting can run anything"];
  .os.mkdir .primary.resultsroot;
  .log.info "task results will be saved in ",.primary.resultsroot;
  .primary.pollmem[];
  .primary.cgroupdir:: .cgroup.dir[];
  .primary.oomkills:: .cgroup.oomkills .primary.cgroupdir;
  if[count .primary.tabledir; .os.mkdir .primary.tabledir; .primary.loadtable each .primary.savedtables];  // load in the jobs and tasks tables
  .primary.purgeresults[];                                                                                 // delete any expired jobs/tasks
  .primary.lastjobid::max .primary.lastjobid, 0,"J"$string key hsym `$.primary.resultsroot;
  if[.primary.spawnsecondaries; .primary.spawn each 1+til .primary.numsecondaries];
  .primary.purgelogs[];
  .timer.addjob.custom[`stalecheck; {.primary.check[]}; (); 1; 2; ()!()];
  .timer.addjob.custom[`dispatch; {.primary.dispatch[]}; (); 1; 2; ()!()];
  .timer.addjob.custom[`mempoll; {.primary.pollmem[]}; (); 1; 2; ()!()];
  .timer.addjob.custom[`timeoutcheck; {.primary.checktimeouts[]}; (); 1; 2; ()!()];
  if[not null .primary.purgeinterval; .timer.addjob.custom[`purge; {.primary.purgeresults[]; .primary.purgelogs[]}; (); .primary.purgeinterval; 2; ()!()]];
  .log.info "primary started, listening on ",string system "p";
 };

// start primary
.primary.start[];