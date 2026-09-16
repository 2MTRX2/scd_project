# 1. Background

## 1.1 What a key-value store is

A key-value store is the simplest useful database: a big mutable dictionary.

```
put(key, value) -> :ok
get(key)        -> {:ok, value} | {:error, :not_found}
delete(key)     -> :ok
```

No schema, no joins, no query language, no secondary indexes.  In exchange you
get an operation that is trivially parallelisable: two requests for two
different keys have *nothing* to do with each other, so they can be handled by
different machines at the same time.  That is the property the whole design
rests on, and it is why key-value stores (Dynamo, Cassandra, Riak, Redis
Cluster, memcached, etcd, FoundationDB...) are the backbone of most large
systems.

The interesting questions are therefore not about the data model, they are
about *distribution*:

1. **Placement.** Given a key, which machine stores it?
2. **Replication.** How many copies do we keep, and where?
3. **Reconfiguration.** What happens to the placement when a machine joins,
   leaves, or dies?
4. **Consistency.** What does a client see when several clients write at once?

This project is about those four questions.  You will answer them in that
order.

## 1.2 Placement: why the obvious answer is wrong

The obvious way to spread `K` keys over `n` machines is

```
node = hash(key) mod n
```

It is perfectly balanced and costs nothing to compute.  It also has a fatal
flaw: **`n` appears in the formula**.  Add one machine, and `hash(key) mod 11`
has essentially nothing to do with `hash(key) mod 10`: about 10 keys out of 11
change owner.  Growing a 10-node cluster to 11 nodes would move 91% of your
data over the network, for a 10% capacity increase.  Losing a node is just as
bad.

What we want is a placement function that is

* **balanced** -- every node gets its fair share;
* **deterministic and local** -- every node computes it alone, from the
  membership list, with no coordination and no lookup table;
* **minimally disruptive** -- adding or removing one node out of `n` moves
  about `1/n` of the keys and *nothing else*.

Two classical answers: consistent hashing (Karger et al., 1997; the one Dynamo
and Cassandra use, with a ring and virtual nodes) and **rendezvous hashing**,
which is what we use here because it is simpler, needs no ring, no virtual
nodes and no tuning, and gives a better balance out of the box.

## 1.3 Rendezvous hashing (Highest Random Weight)

Thaler and Ravishankar, 1996.  The whole algorithm is one sentence:

> For a key `k`, compute a score `w(k, n)` for **every** node `n`, and put the
> key on the node with the highest score.

```elixir
def primary(key, nodes) do
  Enum.max_by(nodes, fn node -> hash({key, node}) end)
end
```

For `N` copies of the key, do not stop at the maximum: sort the nodes by
decreasing score and keep the first `N`.  That ordered list is the
**preference list** of the key.

```
key "user:42", nodes A B C D E, N = 3

    score(user:42, A) = 0x9f3a...      ranking:  B  D  A  C  E
    score(user:42, B) = 0xe712...                ^^^^^^^
    score(user:42, C) = 0x41cd...                preference list
    score(user:42, D) = 0xb008...
    score(user:42, E) = 0x2a55...
```

### Why it has the properties we want

**Balanced.** If `hash` mixes its input properly, then for a fixed key the `n`
scores are `n` independent uniform values, so each node is the maximum with
probability `1/n`.  Over many keys, every node gets `1/n` of them.  Unlike a
consistent-hashing ring, there are no "arcs" of wildly different sizes, so no
virtual nodes are needed to fix the balance.

**Deterministic and local.** The function takes the key and the membership
list, nothing else.  Two nodes with the same membership list always agree.
This is what lets the router, the servers and the rebalancing code all compute
the same answer independently -- the membership view is the *only* thing that
must be kept in sync.

**Minimally disruptive.** Add a node `X`.  The scores of the other nodes do
not change -- `w(k, A)` does not depend on who else is in the cluster.  The
ranking of `A, B, C, D, E` is therefore exactly what it was; the only thing
that can happen is that `X` slots in somewhere.  For a key, that matters only
if `X` lands in the top `N`, which happens with probability `N/(n+1)`.  So:

* about `N/(n+1)` of the keys gain `X` as a replica and drop their former
  `N`-th replica;
* **every other key stays exactly where it is**;
* no key ever moves from one old node to another old node.

Removing a node is the mirror image: only the keys that node held move, and
each of them is taken over by the node that was ranked `N+1` for it.

**Cost.** `O(n)` hashes per lookup instead of `O(log n)` for a ring.  For the
cluster sizes in this project (and for most real ones -- a few dozen nodes)
this is nothing; a SHA-256 of a short binary is ~1 µs.

### Choosing the hash

The only real requirement is that `w(k, n)` mixes the key *and* the node well.
`:erlang.phash2/1` is fast but its default range is 27 bits and it mixes
tuples less aggressively, which shows up as visible imbalance on small
clusters.  A cryptographic hash truncated to 64 bits is simple and good:

```elixir
<<weight::unsigned-integer-size(64), _rest::binary>> =
  :crypto.hash(:sha256, :erlang.term_to_binary({key, node}))
```

Ties essentially never happen with 64 bits, but break them anyway (by node
name) so that the function is a total order -- otherwise two nodes could
disagree about the order of two equal scores, and one of them would look for a
key where the other did not put it.

## 1.4 Replication

One copy per key means one node failure loses data.  We therefore store each
key on the first `N` nodes of its preference list -- `N = 3` in this project,
which is what Dynamo, Cassandra and HDFS use by default: it tolerates two
simultaneous failures.

Replication forces two decisions:

* **Where does a write go?**  To all `N` replicas, or to some of them?
* **Where does a read go?**  To one replica, or to several?

The classical framing is the *quorum*: write to `W` replicas, read from `R`,
and if `R + W > N` a read always sees the latest write.  Dynamo-style systems
pick `N=3, R=2, W=2`.  The two extremes are also valid: `W = N, R = 1`
("write-all, read-one") gives fast reads and slow writes; `W = 1, R = N` the
opposite.

This project assumes **reliable synchronous communication, no partitions and
accurate failure detection**, which removes most of the difficulty: a node
that does not answer is really dead, and a message that was sent is really
delivered.  Write-all/read-one is then the obvious choice, and the one this
assignment is built around: every acknowledged write has reached every live
replica, so *any* replica can serve a read.  That is what will let a read
survive a node failure -- you just try the next replica.

## 1.5 Reconfiguration

When the membership changes, the preference list of some keys changes with it,
and the data must follow:

* a node **joined**: it must receive the keys it is now a replica of, and the
  nodes that are no longer replicas must let go of them;
* a node **left gracefully**: it must hand its keys over *before* leaving;
* a node **died**: the survivors must notice, and re-create the copies that
  died with it -- otherwise a second failure loses data.

One rule keeps this safe, and it is worth writing on a post-it:

> **Copy before you delete.**  A key must never be in flight and absent
> everywhere at the same time.

There is a second problem, and this project makes it go away by assumption.  A
node that has just joined is a replica -- possibly *the* primary -- of keys
whose data is still on its way to it.  A read for such a key would miss.  Two
ways out:

* the thorough one: copy the data **before** announcing the new node as a
  member, so that it is never a replica for anything it does not already hold;
* the one we take here: **reads try the replicas in order**, so a read that
  misses on the new node simply asks the next replica, which still has the
  data.

That fixes reads.  It does not fix writes -- a write to the new node could be
overwritten a moment later by the copy arriving from an old replica -- so this
project assumes **quiescent reconfiguration**: the cluster does not change
shape while writes are in flight.  Everything is graded under that assumption.
Removing it is the single biggest step from this project to a real system, and
[chapter 5](05-version-3-dynamic.md) ends with what it would take.

## 1.6 The architecture of this project

```
                        +----------------------+
   client ------------> |     router node      |
   client ------------> |   KVStore.Router     |
   client ------------> |  KVStore.Membership  |
                        +----------+-----------+
                                   |
             +---------------------+---------------------+
             |                     |                     |
     +-------v-------+     +-------v-------+     +-------v-------+
     |  kv1@host     |     |  kv2@host     |     |  kv3@host     |
     | KVStore.Server|     | KVStore.Server|     | KVStore.Server|
     | Membership    |     | Membership    |     | Membership    |
     +---------------+     +---------------+     +---------------+
              \_________________  |  _________________/
                                \ | /
                     every server knows every server
```

* All client requests go through a single **router**.  That is a
  simplification -- a real system lets any node route, or lets the client do
  it -- but it keeps the failure model small.  The router stores nothing.
  It is also a single point of failure, on purpose.
* Every **server** node holds a slice of the data and knows the full
  membership, so it can compute preference lists on its own.
* Nodes are Erlang/OTP nodes of one cluster; "sending a message to another
  machine" is `GenServer.call({name, node}, msg)` or `:erpc.call/5`.

## 1.7 Further reading

* D. G. Thaler, C. V. Ravishankar, *Using name-based mappings to increase hit
  rates*, IEEE/ACM Transactions on Networking, 1998 -- rendezvous hashing.
* D. Karger et al., *Consistent hashing and random trees*, STOC 1997.
* G. DeCandia et al., *Dynamo: Amazon's Highly Available Key-value Store*,
  SOSP 2007 -- preference lists, quorums, hinted hand-off, anti-entropy.
* A. Lakshman, P. Malik, *Cassandra -- A Decentralized Structured Storage
  System*, 2010.

---

Next: [2. Getting started](02-getting-started.md)
