# Distributed key-value store — project

Build a distributed, replicated, fault-tolerant key-value store in Elixir,
using **rendezvous hashing** to decide where the data lives.

You start from a template that already runs, are guided through a first
version that works but does nothing clever, and then take it from there in two
more steps.

**Four weeks, groups of two, about 15–20 hours each.**

## The instructions

| | |
|---|---|
| [1. Background](instructions/01-background.md) | key-value stores, why `hash mod n` is wrong, rendezvous hashing, replication, reconfiguration |
| [2. Getting started](instructions/02-getting-started.md) | prerequisites, the template, running a cluster on your laptop |
| [3. Version 1 — static, single copy](instructions/03-version-1.md) | **guided**: the placement function, the storage server, the router |
| [4. Version 2 — replication](instructions/04-version-2-replication.md) | three copies of every key, reads that survive a failure |
| [5. Version 3 — dynamic and fault-tolerant](instructions/05-version-3-dynamic.md) | joins, graceful leaves, crashes, rebalancing |
| [6. Deliverables and grading](instructions/06-deliverables-and-grading.md) | what to hand in, how the points are counted, a four-week plan |

And the one document you must not deviate from:

* [**API contract**](docs/API_CONTRACT.md) — the function names, arities and
  return values the grading harness calls.  Everything else is your design.

## The short version

```sh
cp -r kvstore ~/my-kvstore && cd ~/my-kvstore
mix deps.get
mix compile          # clean
mix test             # red: the tests describe what you have to write
./scripts/demo.sh 3  # three servers, one router, one functional test run
```

Then open [chapter 3](instructions/03-version-1.md) and start with
`lib/kvstore/hash_ring.ex`.

## What the finished system must do

* **Replicated** — three copies of every key, and the data survives the loss of
  two nodes.
* **Dynamic and fault-tolerant** — nodes can be added and removed, on purpose
  or by dying, and the keys are copied or moved accordingly.

## The assumptions you are allowed to make

* Communication is **reliable and synchronous**: a message that is sent is
  delivered, and there are no network partitions.
* Failure detection is **accurate**: a node reported down really is down, and a
  node that is up is never reported down.
* All client requests go through a single **router** process.
* Every server node knows every other server node, and is notified when one
  joins or leaves — gracefully or by failing.  **`KVStore.Membership` is given
  to you**, complete, so you never have to implement this part.
* **Reconfigurations are quiescent**: no client writes are in flight while the
  cluster changes shape.  Reads happen throughout, and must keep working.
* Nothing is stored on disk, and clients are not concurrent with each other.

These are strong assumptions — that is what makes the project fit in four
weeks.  [Chapter 5](instructions/05-version-3-dynamic.md) ends with what it
would take to drop the last one.
