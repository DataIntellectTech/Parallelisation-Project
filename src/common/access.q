// script that controls who can call waht on the primary
// LOCKDOWN needs to be 1 and only functions defined in USER_FUNCS can bee called by users

// secondaries whitelist
.primary.secondaryfuncs:`.primary.register`.primary.heartbeatcheck`.primary.taskupdate;


// determines if an incoming msg from handle h is allowed to run
.primary.denied:{[h; msg]
  if[10h=abs type msg; :"strings are not allowed, call a function by name, e.g. h(`.primary.newjob; ...)"];
  if[not type[msg] in 0 11h; :"send a function name and its arguments, e.g. h(`.primary.newjob; ...)"];
  func:first msg;
  if[not -11h=type func; :"the first item must be the name of a function from the list: ",", " sv string .primary.userfuncs];
  if[func=`.primary.register;                                                                                                     // secondaries registering for first time need to be allowed to call .primary.register
    info:$[1<count msg; msg 1; ::];
    :$[(99h=type info) and .primary.seccode~info`seccode; ""; "sec code does not match, not a secondary"]];
  allowed:$[h in exec handle from secondaries where status<>`closed;
    .primary.secondaryfuncs;
    .primary.userfuncs];
  if[not func in allowed; :string[func]," is not allowed"];
  ""
 };

// any incoming message is evaluated here either it runs or if it cant send the reason back to the user
.primary.handler:{[msg]
  if[(0=.z.w) or not .primary.lockdown; :value msg];
  if[count error:.primary.denied[.z.w; msg];
    .log.warn "refused a call from ",string[.z.u],": ",error;
    'error];
  func:get first msg;
  $[1=count msg; func[]; func . 1_msg]
 };

.z.pg:.primary.handler;
.z.ps:.primary.handler;

// Claude 
// HTTP could run any q from a browser (http://host:port/?code), and nothing needs it, so always refuse it
.z.ph:{[x] .h.hn["403 Forbidden"; `txt; "HTTP access to the primary is not allowed"]};
.z.pp:.z.ph;