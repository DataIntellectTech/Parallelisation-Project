// this is a secondary process: it runs tasks the primary sends it and reports back
// example run
// x src/secondary.q -id 1

// load in common code libs
// todo: change this in the future to load in the entire common code or all files with an each
// also look at resolving the dir name for a full file path use an env var in the config file
system"l src/common/log.q";
system"l src/common/timer.q";
system"l src/common/os.q";
system"l src/approvedtasks.q";
system"l src/common/mem.q";

// if hdb set load it in
if[count .secondary.hdb:getenv `HDB_DIR;
  system "l ",getenv `HDB_DIR;
 ];

// get the id from start cmd
.secondary.opts: .Q.opt .z.x;
.secondary.id: "J"$first .secondary.opts`id;
.secondary.seccode: getenv `SEC_CODE;
.secondary.info:([id: .secondary.id; pid: .z.i; host: .z.h; seccode: .secondary.seccode]);

// used to connect and register with primary
.secondary.connect:{
  pri:`$"::",getenv `PRIMARY_PORT;
  .log.info "trying to open a handle to primary process on: ",string pri;
  sechandle:@[hopen;  pri; {.log.error "the secondary has failed to connect to the primary, failed with error: ",x,". Will exit the process now"; exit 1}];
  sechandle
 };

// this secondary's memory as the kernel counts it (RssAnon, bytes)
.secondary.rssanon:{first exec rssanon from .mem.read enlist .z.i};

// send hb and mem updates to primary
.secondary.heartbeat:{
  .secondary.send (`.primary.heartbeatcheck; .secondary.rssanon[]);
 };

// called by the primary to kill spawned secondaries
.secondary.stop:{
  .log.info "told to stop by the primary, exiting";
  exit 0;
 };

// send an async message to the primary and flush it straight away
// used mainly for updating the primary on tasks and memory 
.secondary.send:{[msg] neg[.secondary.handle] msg; neg[.secondary.handle][]};

// for when a secondary fails a task
.secondary.fail:{[tid; reason; err; mem]
  .log.warn "task ",string[tid]," failed (",string[reason],"): ",err;
  .secondary.send (`.primary.taskupdate; tid; `failed; ([err:err; reason:reason]),mem)
 };

// secondary tells primary it is starting, record mem before, run task, record mem after result, .Q.gc[], save result, returns where result is saved and its size
.secondary.runtask:{[tid; tasktype; args; savepath]
  .secondary.send (`.primary.taskupdate; tid; `running; ()!());
  membefore:.mem.readandclear[]`rssanon;
  if[not tasktype in at: key .secondary.approvedtasks;
    :.secondary.fail[tid; `error; "unknown tasktype: ",string tasktype; ([membefore:membefore; memafter:membefore])]];
  // (1b; result) is a success, (0b; error) is a failure
  res:@[{(1b; .secondary.approvedtasks[x] y)}[tasktype;]; args; {[error] (0b; error)}];
  memafter:first exec vmhwm from .mem.read enlist .z.i;
  if[not first res;
    .Q.gc[];
    memaftergc:.secondary.rssanon[];
    :.secondary.fail[tid; `error; last res; ([membefore:membefore; memafter:memafter; memaftergc:.secondary.rssanon[]])]];
  saved:.secondary.save[savepath; last res];
  res:(::);
  .Q.gc[];
  memaftergc:.secondary.rssanon[];
  if[not first saved;
    :.secondary.fail[tid; `savefailed; "could not save the result: ",last saved; ([membefore:membefore; memafter:memafter; memaftergc:memaftergc])]];
  .log.info "task ",string[tid]," is complete, result saved to ",string saved 1;
  .secondary.send (`.primary.taskupdate; tid; `done; ([resultpath: saved 1; resultbytes: saved 2; membefore: membefore; memafter: memafter; memaftergc: memaftergc]));
 };

// save a task's result under the run's results folder, at savepath: <jobid>/<taskid>, or nojob/<taskid> for a task not ran through a job
// returns (1b; path; bytes), or (0b; error) if it couldn't be saved
.secondary.save:{[savepath; res]
  if[(::)~res; :(1b; `; 0)];
  path:hsym `$.secondary.resultsdir,"/",savepath;
  @[{[p;r] p set r; (1b; p; hcount p)}[path]; res; {[e] (0b; e)}]
 };

// we will set any secondarys oom_score to 1000 so it will be shut down first if the OS is out of memory
.secondary.oomscore:{
  oomscorepath:"/proc/",string[.z.i],"/oom_score_adj";
  system "sh -c 'echo 1000 > ",oomscorepath,"'";
  score:first system "cat ",oomscorepath;
  $[score~"1000"; .log.info "oom_score_adj set to 1000"; .log.warn "could not set oom_score_adj, it is ",score];
 };


// if the primary's connection closes kill the secondary
.z.pc:{[h]
  if[not h~.secondary.handle; :()];
  .log.error "lost the connection to the primary, exiting";
  exit 1;
 };

// start sequence
.secondary.start:{
  .secondary.oomscore[];
  .secondary.handle:: .secondary.connect[];
  .secondary.resultsdir:: @[.secondary.handle; (`.primary.register; .secondary.info); {[error] .log.error "registering with the primary failed with error: ",error,". Will exit the process now"; exit 1}];
  .log.info "registered with the primary, saving results in ",.secondary.resultsdir;
  .timer.addjob.custom[`heartbeat; {.secondary.heartbeat[]}; (); 1; 2; ()!()];
  .log.info "secondary ",string[.secondary.id]," started";
 };

.secondary.start[];