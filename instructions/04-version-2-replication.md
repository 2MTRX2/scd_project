# 4. Version 2 — replication

From here on you get requirements and hints, not code.

Budget: **about a quarter of the project**.  This is the easy half of what is
left; version 3 is the hard one, so do not spend three weeks here.

## 4.1 Goal

Every key is stored on **three** distinct nodes, and reads keep working when
up to two of them are gone.

Set `replication_factor: 3` in `config/config.exs`.  From now on `replicas/1`
returns three nodes, and `put/2`, `get/1` and `delete/1` have to deal with
that.

## 4.2 Requirements

1. `put/2` makes the value appear on exactly `min(N, #servers)` distinct nodes.
2. All copies of a key hold the same value.
3. `delete/1` removes every copy.
4. `get/1` keeps working when one or two nodes are down.
5. `keys/0` still reports each key once.
6. The copies are spread evenly: with `K` keys and `n` servers, each node
   holds about `K·N/n` of them.

Note what is *not* here: re-creating the copies that a failure destroyed.  The
data is still readable after a failure — that is requirement 4 — but the
cluster is left with two copies instead of three.  Repairing that is
[version 3](05-version-3-dynamic.md).

## 4.3 Decisions you have to make

### Where does a write go, where does a read go?

The classical knobs are `W` (replicas written before acknowledging) and `R`
(replicas read); `R + W > N` guarantees that a read sees the latest write.

This project assumes reliable delivery, no partitions and accurate failure
detection, which makes **`W = N, R = 1`** — write to all, read from one — the
natural choice: every acknowledged write has reached every live replica, so
any replica can serve a read, and reads cost one message.  You may choose
differently; if you do, say why in the report and argue that a read cannot
return a value older than an acknowledged write.

### What if a replica does not answer?

Under our failure model it is dead.  Decide what `put/2` returns: if you
insist on all `N` replicas, a single dead node makes a third of your key space
unwritable, which is worse than useless.  Succeeding as long as *some* replica
took the write is the defensible choice — and it is the reason version 3 has
to repair the placement afterwards.

For `get/1`, "the primary did not answer" must not become "not found".  Walk
down the preference list until a node answers.  That one line is what makes
requirement 4 work, and it is also what will save you when a node joins in
version 3 and is briefly a replica for data it has not received yet.

### Do the replica writes happen one after another?

Three sequential `GenServer.call/3` triple the latency of a write for no
reason.  `Task.async/1` + `Task.await/2`, or `:erpc.multicall/5`, send them
all at once.  Measure both — the harness prints a `put` latency, and the
difference is visible.

## 4.4 Hints

* Keep the `Server` API node-addressed (`Server.put(node, key, value)`); the
  router decides *who*, the server decides *what*.  You will thank yourself in
  version 3, where the rebalancer needs the same style.
* `KVStore.rf()` reads the configured replication factor.  Never hard-code 3:
  the harness runs your code with three, four and five servers, and the
  expected number of copies is `min(N, #servers)`.
* `Task.await/2` raises on timeout, which kills the router.  Give it more time
  than `KVStore.request_timeout()`, and make sure the operation itself returns
  a tagged tuple rather than raising (that is what `safe_call/2` is for).

## 4.5 How to check yourself

```sh
./scripts/demo.sh 5     # five servers, replication factor 3
```

Then, in a shell attached to the cluster:

```elixir
iex> r = :"router@#{elem(:inet.gethostname(), 1)}"
iex> KVStore.Client.put(r, "k", "v")
iex> for n <- KVStore.Client.servers(r), do: {n, :erpc.call(n, KVStore.Server, :local_fetch, ["k"])}
```

Exactly three nodes must answer `{:ok, "v"}` and the other two `:error`.  And
those three must be `KVStore.HashRing.preference_list("k", servers, 3)` — if
they are not, your router and your servers disagree about placement, which is
a bug that only shows up later, in the worst possible way.

Kill one server (Ctrl-C twice in its terminal) and read every key back:
nothing should be lost.  Kill a second one: still nothing.  Kill a third: now
some keys are gone, and that is expected with `N = 3`.

## 4.6 What the harness checks

Level `replication`, 30 points, on a five-server cluster with `N = 3`:

| check | points |
|---|---|
| every key is stored on exactly N nodes | 10 |
| all copies of a key hold the same value | 5 |
| the copies are spread evenly over the cluster | 3 |
| all data survives the loss of one node | 7 |
| all data survives the loss of N-1 nodes | 5 |

"Exactly N" — too many copies fails too.  If your `put/2` writes to more nodes
than the preference list, or your version 3 copies without ever dropping, this
is where it shows.

Commit and tag `v2`.

---

Next: [5. Version 3 — dynamic membership and fault tolerance](05-version-3-dynamic.md)
