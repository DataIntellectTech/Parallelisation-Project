// file used for managing old jobs, results and logs

// save the tables in SAVED_TABLES to TABLE_DIR
.primary.save:{
  if[0=min count each (.primary.tabledir; .primary.savedtables); :()];
  .log.info "saving tables ",(", " sv string .primary.savedtables), " down to ",.primary.tabledir;
  {[t] (hsym `$.primary.tabledir,"/",string t) set value t} each .primary.savedtables;
 };

// reads in a saved table
.primary.loadtable:{[t]
  f:hsym `$.primary.tabledir,"/",string t;
  if[()~key f; :0];
  t set get f;
  if[t=`jobs;
    r:exec jobid from jobs where state=`running;
    update state:`failed, finishedtime:.z.p, err:(count i)#enlist "primary restarted" from `jobs where jobid in r;
    .primary.lastjobid:0|exec max jobid from jobs;
    if[count r; .log.warn "marked ",string[count r]," jobs as failed, they were running when the primary stopped: ",", " sv string r]];
  if[t=`tasks;
    r:exec taskid from tasks where state in `queued`dispatched`running;
    update state:`failed, reason:`restart, finishedtime:.z.p, err:(count i)#enlist "primary restarted" from `tasks where taskid in r;
    .primary.lasttaskid:0|exec max taskid from tasks;
    if[count r; .log.warn "marked ",string[count r]," tasks as failed, they were unfinished when the primary stopped"]];
  .log.info "loaded ",string[count value t]," rows into ",string[t]," from ",.primary.tabledir;
  count value t
 };

// deletes old results from disk
// deletes any jobs what have been finished longer than .z.P - .primary.jobsmaxage
// deletes jobs when table greater than .primary.jobsmaxrows
.primary.purgeresults:{
  fin:`finishedtime xasc select jobid, finishedtime from jobs where state in `done`failed;
  oldjobs:exec jobid from fin where finishedtime < .z.p - .primary.jobsmaxage;
  fin:delete from fin where jobid in oldjobs;
  rowjobs:exec jobid from fin where i < count[fin] - .primary.jobsmaxrows;
  jids: oldjobs,rowjobs;
  if[not count jids; :0];
  tids:exec taskid from tasks where jobid in jids;
  // delete the old results on disk
  paths:exec resultpath from tasks where taskid in tids, not null resultpath;
  dirs:distinct {first ` vs x} each paths;
  {@[.os.deldir; x; {[dir;error] .log.warn "could not delete ",string[dir],": ",error} x]} each dirs;
  // delete old tasks and jobs
  delete from `tasks where taskid in tids;
  .log.info "purge: deleted ",string[count tids]," tasks";
  delete from `jobs where jobid in jids;
  .log.info "purge: deleted ",string[count jids]," jobs: ",", " sv string jids;
  .primary.save[];
  count jids
 };

// delete old log files for primary and secondaries
.primary.purgelogs:{
  if[null .primary.logagedays; :0];
  if[not .os.isdir .primary.logdir; :0];
  oldlogs:system "find ",.os.realpath[.primary.logdir]," -maxdepth 1 -type f -name '*.log' -mtime +",string .primary.logagedays;
  currentlogs:{@[{.os.realpath "/proc/",string[x],"/fd/1"}; x; ""]} each .z.i, exec pid from secondaries where status<>`closed;
  oldlogs:oldlogs except currentlogs;
  if[not count oldlogs; :0];
  .log.info "deleting log files older than ",string[.primary.logagedays]," days: ",", " sv oldlogs;
  {@[.os.del; x; {[file;error] .log.warn "could not delete ",file,": ",error} x]} each oldlogs;
  count oldlogs
 };