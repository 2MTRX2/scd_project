# 6. Deliverables and grading

## 6.1 What to hand in

A Git repository containing

```
your-repo/
├── mix.exs                 buildable with `mix deps.get && mix compile`
├── lib/ …                  your code
├── test/ …                 your tests
├── scripts/ …              the boot scripts (keep them working)
└── REPORT.md               2 to 4 pages
```

`mix deps.get && mix compile && mix test` must work from a clean clone, on
Elixir 1.15+/OTP 26+, with no manual step.  If your code does not compile, the
harness stops there and the grade is the 5 points of the `build` level.

Tag your commits `v1`, `v2`, `v3` as you go.  It costs nothing and it is the
best insurance against "it worked last week".

### REPORT.md

Not a description of your code — the code is there to be read.  Answer these:

1. **Placement.** Which hash did you use for the score, and why?  Show the key
   distribution you measure on a running cluster.
2. **Replication.** Which `R`/`W` did you choose?  Argue that a read cannot
   return a value older than an acknowledged write.
3. **Reconfiguration.** Describe your rebalancing rule and argue that it never
   loses a key.  What happens if a second node dies while the first failure is
   still being repaired?
4. **The quiescence assumption.** Give a concrete interleaving that loses a
   write if a client writes during a join, and say what you would change to
   fix it.
5. **Measurements.** `put` and `get` latency on your cluster, and where the
   time goes.
6. **Known limitations.**  An honest list is worth more than a pretended
   absence.  Every real system has one.

Two pages of real answers beat six pages of narration.

## 6.2 How the grading works

An automated harness starts your nodes with `:peer`, configures them with
`Application.put_env/3`, starts `:kvstore` and drives them through a series of
scenarios using **only** the functions in
[`docs/API_CONTRACT.md`](../docs/API_CONTRACT.md).  It never reads your source.

Ask your teacher to run it on your repository before the deadline if you want
to check that nothing is misnamed — this is the single most common way to lose
points for code that actually works.

### Points

| level | what it checks | points |
|---|---|---|
| `build` | the project compiles | 5 |
| `hash` | the properties of `preference_list/3` | 15 |
| `basic` | it is a correct key-value store (version 1) | 20 |
| `replication` | N copies, data survives N-1 failures (version 2) | 30 |
| `dynamic` | joins, graceful leaves, crashes, repair (version 3) | 30 |
| | **total** | **100** |

The levels are cumulative and all run against your final code: the `basic`
level does not check that there is only one copy of each key, so making
version 2 work does not break it.  Keep every version working.

The final mark also takes the report and the quality of the code into account
(structure, naming, comments where they are needed, tests).  A submission that
passes every check but is unreadable will not get full marks; neither will a
beautiful one that loses data.

## 6.3 Rules

* Work in **groups of two** (or alone if you prefer).  One repository per
  group, both names in `REPORT.md`.
* Use the standard library and `libcluster`.  Anything else — a ready-made
  hash ring, a distributed store — defeats the purpose; ask first if unsure.
* You may read Dynamo, Cassandra, Riak, `libring`, and any paper you like.
  Cite what you took inspiration from.
* AI assistants: allowed for learning and for boilerplate, but you must
  understand and be able to defend every line you hand in.  You will be asked
  to.  Note in the report what you used them for.

## 6.4 Planning

Four weeks, about 15–20 hours each.  A schedule that works:

| week | what |
|---|---|
| 1 | chapters 1–2, the template runs, **version 1 done** (`demo.sh` green, tag `v1`) |
| 2 | **version 2**, replication (tag `v2`) |
| 3 | **version 3**: `merge`/`drop`, then `Rebalance.run/2`, then joins and crashes |
| 4 | graceful leave, churn testing, the report, cleanup (tag `v3`) |

The mistake that costs groups their grade is spending two weeks polishing
version 1.  It is worth 20 points; version 3 is worth 30 and is four times the
work.

## 6.5 Advice

* **The demo script is your friend.**  `./scripts/demo.sh 5` after every change
  takes 20 seconds and catches most regressions.
* **Write the failing test first** for the distributed bugs: "kill a node while
  reading" is a two-line test and a week of debugging if you do not have it.
* **Logs.** The given membership logs every change.  Add one line per rebalance
  with what you copied and dropped, and you will debug version 3 by reading
  instead of guessing.
* **Ask.** A design question answered in five minutes in the lab beats two days
  of rewriting.

---

Back to [the index](../README.md)
