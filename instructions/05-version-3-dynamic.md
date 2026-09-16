# 5. Version 3 — dynamic membership and fault tolerance

This is the heart of the project, and the last part of it.

Budget: **about 40 % of the project**.  Start it no later than the beginning
of week 3.

## 5.1 Goal

Server nodes can be added and removed at any time — on purpose or by dying —
and the data follows: no key is lost, every key ends up with `N` copies again,
and no more keys move than rendezvous hashing requires.

## 5.2 What you do *not* have to write

`KVStore.Membership` is given.  It already:

* notices that a node appeared (`{:nodeup, …}`) or died (`{:nodedown, …}`);
* gossips one `{:hello, node, role, reply?}` message so that every node ends
  up with the same list of live servers;
* ignores nodes that are connected without being part of the store — a client,
  your `iex` shell, the grading harness;
* publishes the view so that `KVStore.Membership.servers()` is free to read;
* sends your storage server **`{:membership_changed, old_servers, new_servers}`**
  on every change;
* implements `leave/0`, which calls **your** `KVStore.Server.handoff_all/1`
  first and announces the departure afterwards;
* and, less obviously, **reports the membership only once it has heard from
  every peer**.  A node discovers its peers one answer at a time; if it
  reported each step, you would rebalance against `[me]`, then `[me, A]`, then
  `[me, A, B]`… — half-discovered views whose preference lists are not the real
  ones.  Since the other nodes are copying your share of the data to you at
  that very moment, you would cheerfully copy keys to nodes that their rightful
  owner has just told to drop them, and end up with four copies of those keys
  instead of three.

Read it before you start — 200 commented lines — and note two things: the
paragraph on joining, which explains the trap above, and the one thing the
module deliberately does *not* do, at the end of its `@moduledoc`.

## 5.3 What you write

Three things, all about moving data:

1. `KVStore.Server.merge/2` and `drop/2` — the receiving side: store a batch
   of entries, forget a batch of keys.  Ten lines.
2. `KVStore.Rebalance.run/2` — the decision: given the old and the new view,
   what do I copy, and to whom, and what do I then forget?
3. `KVStore.Server.handoff_all/1` — a graceful departure: push everything to
   the nodes that own it once I am gone.

## 5.4 The rebalancing rule

Every node runs `run/2` independently, with the *same* `old` and `new` lists,
and looks only at the keys it stores locally.  For each local key `k`:

```
old_pref = preference_list(k, old, N)     # everybody in it held k
new_pref = preference_list(k, new, N)     # everybody in it must hold k
owner    = the first node of old_pref that is still alive
```

* **if I am `owner`**: copy the entry to `new_pref -- old_pref` (the replicas
  that are new), tell `old_pref -- new_pref` (the replicas that are out) to
  drop it, and drop it myself if I am not in `new_pref`;
* **otherwise**: nothing.  `owner` is handling it.

Two questions worth answering before you write a line:

**Why `owner`, and why the first *old* replica?**  Because it is the one node
that is guaranteed to *have* the key.  "The new primary pulls its data" sounds
natural and deadlocks the first time the new primary is a node that just
joined and has nothing.  And picking exactly one node to do the work is what
stops all three replicas from copying the same entry to the same place.

**Why does `owner` still exist?**  Every node of `old_pref` held the key — that
is the invariant version 2 maintains — so unless *all* `N` of them died at
once, at least one is still there.  Losing `N` replicas simultaneously loses
the key, and with `N = 3` that is the documented limit of the system.

## 5.5 Two rules to respect

> **Copy before you delete.**  A key must never be in flight and absent
> everywhere at the same time.  Send the copies, wait for them to be
> acknowledged, and only then send the drops.

> **Batch per target node.**  Build a `%{node => [entries]}` map first and send
> one message per node.  One message per key works for the 400 keys of the
> harness and falls over at a million — and the harness has a timeout.

## 5.6 Deadlock: the one you will hit

Rebalancing does remote calls.  If node A runs it inside its
`handle_info({:membership_changed, …})` and so does node B, and each calls the
other, both `GenServer`s are blocked waiting for a process that is blocked
waiting for them.  Five seconds later both calls time out and both servers
crash.

The template already avoids this for you: `handle_info/2` starts a **task**
and returns immediately.  Look at it, understand why it is there, and do not
"simplify" it away.

## 5.7 Graceful departure

`Membership.leave/0` calls `KVStore.Server.handoff_all(remaining)` and blocks
until it returns; the node is stopped immediately afterwards.  So
`handoff_all/1` must be *synchronous and complete*: for every local key,
compute `preference_list(key, remaining, N)` and `merge/2` the entry to each of
those nodes.  Anything still in flight when it returns is lost.

You do not have to be clever here — pushing every local key to its new
preference list is correct even when some of those nodes already have it.

## 5.8 How to check yourself

The demo script tears the cluster down at the end, so start the nodes by hand
for this (three `server.sh`, one `router.sh`), write some data, and then:

* **join** — start a fourth node, `./scripts/server.sh kv4 "kv1@host,kv2@host"`,
  and watch the key counts move: `KVStore.Client.info(router)`.  Every key must
  still read, and every key must have three copies again.
* **crash** — Ctrl-C a node twice.  Reads must keep working *immediately*, and
  a few seconds later the third copy must be back somewhere else.
* **leave** — `:erpc.call(node, KVStore.Membership, :leave, [])`, then stop the
  node.  Nothing lost.
* **repeat** — do all three, several times, in a row.  Count the keys at the
  end; `KVStore.Client.keys(router) |> elem(1) |> length()` must not have
  changed.

A one-liner that is worth its weight, in an `iex` attached to the cluster:

```elixir
iex> counts = fn r ->
...>   for n <- KVStore.Client.servers(r), into: %{},
...>     do: {n, length(:erpc.call(n, KVStore.Server, :local_keys, []))}
...> end
iex> counts.(r)
```

Run it before and after every change and the picture is immediate.

## 5.9 The assumption you are allowed to make

**Reconfigurations are quiescent**: no client writes are in flight while the
cluster changes shape.  The harness respects this — it never writes during a
join, a leave or a crash, though it *does* read throughout.

Why this is needed, concretely: a node that just joined is announced before
its data arrives.  If a client writes key `k` to it at that moment, the copy
that the old replica is about to push will overwrite that fresh write a
millisecond later, and the write is silently lost.

What it would take to remove it — worth a paragraph in your report, and a
question at the defence:

* have a joining node copy its share of the data **before** it is announced as
  a member, so it is never a replica for data it does not hold; and
* attach a **version** to every entry (a per-key counter allocated by the
  primary, say) so that "write this entry if it is newer than what I have"
  makes every copy idempotent and out-of-order delivery harmless.

Neither is out of reach — they are what a production store does — but together
they are about as much work again as the whole of version 3, which is why they
are out of scope here.

## 5.10 What the harness checks

Level `dynamic`, 30 points, starting from four servers:

| check | points |
|---|---|
| a new node joins and takes over its share of the keys | 8 |
| joining moves close to the minimum number of keys | 4 |
| a node can leave gracefully without losing data | 6 |
| a crashed node's copies are recreated elsewhere | 7 |
| data survives repeated joins and failures | 5 |

After every reconfiguration the harness waits for `servers/0` to agree on
every node and for the placement to stop changing, then requires **exactly**
`min(N, #servers)` copies of every key.  Too few is data loss waiting to
happen; too many means your rebalancing copies but never drops.

The "joining moves close to the minimum" check compares how many keys changed
replicas against the `K·N/(n+1)` that rendezvous hashing requires.  It is what
catches a placement that is not really hash-based.

Commit and tag `v3`.

---

Next: [6. Deliverables and grading](06-deliverables-and-grading.md)
