// this is a file containing any approved task
// we define an empty dict at the top, then a task then after we add this to the approved task
// all tasks that needs several args should be passed as a dict

.secondary.approvedtasks:()!();

// these are the test tasks before we define ones that would actually be useful

.task.sumtil:{sum til x};
.secondary.approvedtasks[`sumtil]:.task.sumtil;

.task.sleep:{system"sleep ",string x};
.secondary.approvedtasks[`sleep]:.task.sleep;

.task.fail:{'`fail};
.secondary.approvedtasks[`fail]:.task.fail;

/claude for the kernal mem stuff
/ test task: take a`mb MB of memory and keep it for a`secs seconds, so the memory gate can see it; a is `mb`secs!(mb;secs)
/ 131072 longs = 1MB; filling with 0 writes every page, so the memory really is used (RssAnon)
// .task.hold ([mb:600; secs:10])
.task.hold:{[a] v:(a[`mb]*131072)#0; system "sleep ",string a`secs; count v};
.secondary.approvedtasks[`hold]:.task.hold;

// actual useful ones

// lets add in a vwap where each secondary will do it for a different month for a time period
// means if we start with 4 secondarys, the primary needs to spin up 8 more if we are doing it over a year
// we will also need to combine the results correctly
.task.vwap:{[d]
  select vwap: size wavg price by date,sym from trades where date = d
 };
.secondary.approvedtasks[`vwap]:.task.vwap;

// ohlc for 1 minute time buckets
//.task.ohlc:{[d]
//  t:aj[`sym`time; select from trades where date = d; select from quotes where date = d];
//  select open:first price, high:max price, low:min price, close:last price, avgspread:avg ask-bid by date, sym, minute:1 xbar time.minute from t
// };
//.secondary.approvedtasks[`ohlc]:.task.ohlc;

// Claude said this would take longer than mine above
// 1-minute bars from trades matched to quotes: ohlc, vwap, quoted and effective spread, and 1s/10s/60s markouts
.task.ohlc:{[d]
  q:select sym, time, bid, ask, mid:0.5*bid+ask from quotes where date = d;
  t:aj[`sym`time; select from trades where date = d; q];                       // the quote in force at each trade
  // the mid 1s, 10s and 60s after each trade: one more as-of join per horizon, at the trade's time plus the horizon
  m:{[t;q;s] aj[`sym`time; select sym, time:time+s from t; select sym, time, mid from q]`mid}[t;q] each 0D00:00:01 0D00:00:10 0D00:01:00;
  t:t,'flip `mid1s`mid10s`mid60s!m;
  t:update side:signum price-mid from t;                                       // above the mid = buy, below = sell
  select open:first price, high:max price, low:min price, close:last price, vwap:size wavg price,
    avgspread:avg ask-bid, effspread:size wavg 2*abs price-mid,
    markout1s:size wavg side*mid1s-price, markout10s:size wavg side*mid10s-price, markout60s:size wavg side*mid60s-price
    by date, sym, minute:1 xbar time.minute from t
 };
.secondary.approvedtasks[`ohlc]:.task.ohlc;