# Project ExKV: Distributed Key-Value Store

| | |
|---|---|
| **Group Members** | Robin Saint-Ghislain, Dominic Dietrich, Janis Käser |
| **Course** | Systèmes concurrents et distribués |
| **University** | University of Fribourg |
| **Project Type** | Guided: Elixir Key-Value Store |
| **Date** | December 2026 |

### Overview of what we did
---

### Placement
---
We implemented Rendezvous Hashing (Highest Random Weight) using `:crypto.hash(:sha256, :erlang.term_to_binary({key, node}))`, extracting the first 64 bits as an unsigned integer. This hash method depends on both the key and the node, enabling us to rank the participating nodes. Furthermore, it is a deterministic function that always calculates the same score for a given `{key, node}` pair. This is important so that participants in the cluster can independently agree where a key belongs without extra coordination. The most important characteristic of this hash function is its uniform key distribution. As SHA-256 is a cryptographic hash function, it provides a strong avalanche effect, distributing keys evenly across the nodes. This is important to ensure that we can utilise the system's full capacity. Otherwise, we would encounter clusters in which a high percentage of keys are loaded onto one participant, meaning the system's capacity is not being used to its full potential. While this characteristic obviously compromises the speed of calculation, for our system it is far more important to achieve an even load distribution than to save minimal CPU resources per lookup. 

It is possible that the scores for a given key and two nodes will collide. To keep it deterministic, we sort the scores in the preference list, using the score and the node name as the criteria. Another benefit of this hash implementation is that the output space consists of $2^{64}$ possible values. This makes the probability of a score collision — where two different nodes receive the same weight for a given key — negligible.

- **Why is the obvious** *hash(key) mod n* **placement flawed?** 
This simple approach has a major scaling flaw: it directly couples key placement to the total number of nodes (`n`). Whenever a node joins or leaves the cluster, `n` changes, which alters the modulo result for almost every key. Consequently, nearly the entire dataset must be reshuffled and transferred across the network, causing severe performance degradation.

- **Why not** *:erlang.phash2({key, node})***?** 
Although :erlang.phash2 is faster than :sha256 because it is optimized for speed rather than cryptographic security, it has two major drawbacks for our use case. First, it defaults to a 27-bit integer output, which significantly increases the risk of score collisions (ties) between nodes. Second, as a non-cryptographic hash function, it offers weaker distribution guarantees, which may lead to uneven load balancing (hotspots) across the cluster. Although the assignment notes that `:erlang.phash2/1` causes visible imbalance on small clusters, mix test still passed. This is likely because the specific test configuration (node names and the 15% threshold) may represent a favorable case for this hash function.

### Replication
---
**Quorum**: For a replication factor of `N = 3`, we chose a quorum configuration of `W = 3` and `R = 1` `(W = N, R = 1)`. This satisfies the strict quorum condition `R + W > N` (1 + 3 > 3), guaranteeing strong consistency. Under our **system assumptions** — **reliable message delivery, no network partitions, and accurate failure detection** — writing to all live replicas and reading from a single one is the natural choice.

**Reading/Writing**: Every write operation is sent concurrently to all `N = 3` replicas in the key's preference list and is acknowledged as soon as **at least one live replica confirms the write** (*non-strict acknowledgement*). Under our failure model (see above system assumptions) any replica that fails to respond is considered dead rather than merely delayed. This allows the write to succeed without blocking while delegating the restoration of missing copies to the rebalancing mechanism. **Because every acknowledged write is guaranteed to have reached all surviving replicas, any live replica holds the latest value**. Consequently, read operations only need to query `R = 1` replica. If the first requested replica is unreachable or does not hold the key (`:not_found`), the router sequentially queries the next node in the preference list until the value is found or all replicas have been checked.

**Fault Tolerance**: With `N = 3` replicas, the system tolerates up to two simultaneous node crashes (`N - 1`) without losing data, as the remaining live replica still holds the complete, up-to-date state. However, if all three replicas storing a particular key-value pair crash simultaneously, that data is permanently lost.

**Acknowledgement Writing Operation**: Requiring *strict* `W = 3` means **write latency is bound by the slowest replica**. In real-world environments with unreliable networks or potential partitions, a single unreachable or slow node would block write operations indefinitely. In such scenarios, a majority quorum like `W = 2, R = 2` would be preferable to maintain write availability during failures. However, since `W < N` allows replicas to temporarily diverge, that approach would require additional conflict-resolution mechanisms — such as vector clocks — during reads. 

- **Why does** *Router.keys/0* **need** *Enum.uniq/1* **?** <!-- 3.5, 4.2 -->
`Router.keys/0` queries every active server in the cluster in parallel (via `:erpc.multicall`) to return its locally stored keys. Because each key-value pair is replicated across multiple nodes (replication factor `N = 3`), the combined list contains up to three copies of the same key. `Enum.uniq/1` deduplicates this aggregated list so that each key is returned only once.


### Reconfiguration
---
...

- **Why does** *Rebalance.run/2* **pick the first alive node of** *old_pref* **as** *owner*, **and why is it guaranteed to exist?** <!-- 5.4 -->
    ...
- **Why must we copy before we delete and batch entries per target node?** <!-- 1.5, 5.5 -->
    ...
- **Why is there a deadlock?** <!-- 5.6 -->
    ...
- **How does graceful departure work?** <!-- 5.7 -->
    ...

### The quiescence assumption
---
...

- **Why do clients not write during cluster changes, but they can read?** <!-- 1.5, 5.9 -->

- What it would take to remove it — worth a paragraph in your report, and a question at the defence????
    have a joining node copy its share of the data before it is announced as a member, so it is never a replica for data it does not hold; and
    attach a version to every entry (a per-key counter allocated by the primary, say) so that "write this entry if it is newer than what I have" makes every copy idempotent and out-of-order delivery harmless.


### Measurements
---
...
- **Do the replica writes happen one after another?** <!-- 4.3 -->
    ... <!-- 4.3 -->

-  put and get latency on your cluster, and where the time goes.
-  Show the key distribution you measure on a running cluster. <!-- Für Abschnitt Placement -->

### Known limitations
---
...


---

- **What did we use AI assistants for?**
    ...