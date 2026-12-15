# Report on Project ExKV: Distributed Key-Value Store

| | |
|---|---|
| **Group Members** | Robin Saint-Ghislain, Dominic Dietrich, Janis Käser |
| **Course** | Systèmes concurrents et distribués |
| **University** | University of Fribourg |
| **Project Type** | Guided: Elixir Key-Value Store |
| **Date** | December 2026 |


## Table of Contents
- Overview of What We Did
- Placement
- Replication
- Reconfiguration
- The Quiescence Assumption
- Measurements
- Known Limitations
- Bibliography
- Appendix


### Overview of What We Did
---
We implemented a key-value store in Elixir. The aim of our code is to be able to generate distributed nodes and to store data in the form of key-value pairs on these nodes. Clients interact with the store via a router that queries the list of nodes and calculates the preference list so that the data can be found via the keys. The code works dynamically. The number of nodes can change: new nodes can join, old nodes can leave or even crash. Data can be added, modified or deleted. The data is stored securely: this means that every key-value pair is stored on $N$ different nodes. Hence, if a node crashes, the data is not lost because it still exists on $N-1$ different nodes. If new nodes are added or existing ones leave or crash, the data is redistributed between the nodes, called rebalancing. This process assures that there are again $N$ copies of each key-value pair and that each node contains a similar amount of data. In the following, we discuss in more detail the decisions we had to make such as how to redistribute the data while moving as little data as possible.

### Placement
---
We implemented Rendezvous Hashing (Highest Random Weight) using `:crypto.hash(:sha256, :erlang.term_to_binary({key, node}))`, extracting the first 64 bits as an unsigned integer. This hash method depends on both the key and the node, enabling us to rank the participating nodes. Furthermore, it is a deterministic function that always calculates the same score for a given `{key, node}` pair. This is important so that participants in the cluster can independently agree where a key belongs without extra coordination. The most important characteristic of this hash function is its uniform key distribution. As SHA-256 is a cryptographic hash function, it provides a strong avalanche effect, distributing keys evenly across the nodes. This is important to ensure that we can utilise the system's full capacity. Otherwise, we would encounter clusters in which a high percentage of keys are loaded onto one participant, meaning the system's capacity is not being used to its full potential. While this characteristic obviously compromises the speed of calculation, for our system it is far more important to achieve an even load distribution than to save minimal CPU resources per lookup. 

It is possible that the scores for a given key and two nodes will collide. To keep it deterministic, we sort the scores in the preference list, using the score and the node name as the criteria. Another benefit of this hash implementation is that the output space consists of $2^{64}$ possible values. This makes the probability of a score collision — where two different nodes receive the same weight for a given key — negligible.

- **Why is the obvious** *hash(key) mod n* **placement flawed?** 
This simple approach has a major scaling flaw: it directly couples key placement to the total number of nodes ($n$). Whenever a node joins or leaves the cluster, $n$ changes, which alters the modulo result for almost every key. Consequently, nearly the entire dataset must be reshuffled and transferred across the network, causing severe performance degradation.

- **Why not** *:erlang.phash2({key, node})***?** 
Although :erlang.phash2 is faster than :sha256 because it is optimized for speed rather than cryptographic security, it has two major drawbacks for our use case. First, it defaults to a 27-bit integer output, which significantly increases the risk of score collisions (ties) between nodes. Second, as a non-cryptographic hash function, it offers weaker distribution guarantees, which may lead to uneven load balancing (hotspots) across the cluster. Although the assignment notes that `:erlang.phash2/1` causes visible imbalance on small clusters, `mix test` still passed. This is likely because the specific test configuration (node names and the 15% threshold) may represent a favorable case for this hash function.

- *The key distribution of a running cluster is shown in the Measurements section.*


### Replication
---
**Quorum**: For a replication factor of $N = 3$, we chose a quorum configuration of $W = 3$ and $R = 1$ $(W = N, R = 1)$. This satisfies the strict quorum condition $R + W > N$ ($1 + 3 > 3$), guaranteeing strong consistency. Under our **system assumptions** — **reliable message delivery, no network partitions, and accurate failure detection** — writing to all live replicas and reading from a single one is the natural choice.

**Reading/Writing**: Every write operation is sent concurrently to all $N = 3$ replicas in the key's preference list and is acknowledged as soon as **at least one live replica confirms the write** (*non-strict acknowledgement*). Under our failure model (see above system assumptions) any replica that fails to respond is considered dead rather than merely delayed. This allows the write to succeed without blocking while delegating the restoration of missing copies to the rebalancing mechanism. **Because every acknowledged write is guaranteed to have reached all surviving replicas, any live replica holds the latest value**. Consequently, read operations only need to query $R = 1$ replica. If the first requested replica is unreachable or does not hold the key (`:not_found`), the router sequentially queries the next node in the preference list until the value is found or all replicas have been checked.

**Fault Tolerance**: With $N = 3$ replicas, the system tolerates up to two simultaneous node crashes ($N - 1$) without losing data, as the remaining live replica still holds the complete, up-to-date state. However, if all three replicas storing a particular key-value pair crash simultaneously, that data is permanently lost.

**Acknowledgement Writing Operation**: Requiring *strict* $W = 3$ means **write latency is bound by the slowest replica**. In real-world environments with unreliable networks or potential partitions, a single unreachable or slow node would block write operations indefinitely. In such scenarios, a majority quorum like $W = 2, R = 2$ would be preferable to maintain write availability during failures. However, since $W < N$ allows replicas to temporarily diverge, that approach would require additional conflict-resolution mechanisms — such as vector clocks — during reads. 

- **Why does** *Router.keys/0* **need** *Enum.uniq/1* **?**
`Router.keys/0` queries every active server in the cluster in parallel (via `:erpc.multicall`) to return its locally stored keys. Because each key-value pair is replicated across multiple nodes (replication factor $N = 3$), the combined list contains up to three copies of the same key. `Enum.uniq/1` deduplicates this aggregated list so that each key is returned only once.


### Reconfiguration
---
Whenever the cluster membership changes — either because a new server joins or an existing server leaves (via a graceful departure or a crash) — `membership.ex` notifies the server, which then triggers the reconfiguration process. First, for each local key-value pair, the server computes both the old preference list (based on the previous cluster membership) and the new preference list (based on the updated membership). The first node in the old preference list that is still present in the updated cluster is designated as the owner for that entry. Because this node already holds the data and remains alive in the updated cluster, it takes sole responsibility for coordinating the reconfiguration of this key-value pair. All other replicas remain passive for this entry, which avoids redundant network traffic. Next, the owner determines which nodes in the new preference list do not yet hold the key-value pair (new_pref -- old_pref) and sends them the entry in batched merge messages. Finally, the owner identifies which nodes in the old preference list previously held the key-value pair but are no longer part of the new preference list (old_pref -- new_pref), and sends them batched drop messages.

Within the system's fault-tolerance boundaries $(N = 3)$ and under normal reconfiguration (assuming a rebalance completes before another failure occurs), the system never loses a key because every entry is replicated across $N$ nodes and the cluster relies on accurate failure detection. As long as fewer than $N$ nodes fail simultaneously, at least one surviving replica is deterministically selected as the new owner to restore the missing copies. Furthermore, because the owner copies (`merge`) data to new replicas before deleting (`drop`) old ones - and gracefully departing nodes hand off all their data (`handoff_all/1`) before announcing their leave — there is never a window in which all copies of a key are deleted before new ones are safely stored.

If a second node dies while the first failure is still being repaired, the ongoing rebalancing task continues running (handling any unreachable targets gracefully via `safe_call/2`), while a new rebalancing task is spawned concurrently to handle the second membership change. Usually, a surviving original replica takes over as the new owner and restores the missing copies. However, there is a subtle race condition if a newly added replica happens to rank higher in the new preference list than the remaining original replicas: if the previous owner crashes before transferring the key-value pair to this newly designated owner, the new owner does not yet hold the entry in its local storage (`local_entries/0`) and therefore cannot forward it — while the remaining original replicas stay passive because they assume the new owner is handling it. 

- **Why does** *Rebalance.run/2* **pick the first alive node of** *old_pref* **as** *owner*, **and why is it guaranteed to exist?** 
Picking the first alive node in old_pref ensures deterministic coordination without extra network communication: every node computes the exact same preference list and independently agrees on a single owner, preventing duplicate merge and drop messages. This owner is guaranteed to exist under our system's fault-tolerance model: each key is replicated across $N$ nodes (`old_pref`), and the system assumes fewer than $N$ simultaneous failures (at most $N - 1$ nodes can fail at once). Combined with an accurate failure detector — which guarantees that the updated membership list (`new`) contains all surviving nodes — at least one node from old_pref must still be alive in new and hold a valid copy of the data.

- **Why must we copy before we delete and batch entries per target node?** 
We must copy (merge) before deleting (drop) to prevent data loss and preserve our replication factor $(N = 3)$ throughout the transition. If we deleted entries from old replicas first, there would be a vulnerability window where the data exists on fewer than $(N)$ nodes—or exclusively on the owner—before reaching the new replicas. If the owner crashed during that window, the data would be permanently lost. Batching entries per target node is essential for performance and scalability: instead of sending thousands of individual GenServer.call messages (each incurring network round-trip latency and serialization overhead), grouping entries by target node reduces network traffic to a single message per peer.

- **Why is there a deadlock?** 
Because a `GenServer` processes messages sequentially one at a time, running the rebalancing directly inside `handle_info` blocks the server while waiting for synchronous calls. Server A may send a merge message to B and block waiting for a reply, while B simultaneously sends a merge message to A and waits for its reply. Since neither server can process incoming messages from its mailbox while blocked, A and B are trapped in a deadlock. The solution is to offload the reconfiguration process into a separate child task (`Task.Supervisor`), allowing the `KVStore.Server` to keep answering incoming requests.

- **How does graceful departure work?** <!-- 5.7 -->
In the case of a graceful departure, the leaving node proactively copies all of its local key-value entries (`handoff_all/1`) to the nodes in the new preference list (computed over the remaining nodes). Only after the data has been transferred is the departure announced to the rest of the cluster, ensuring no data is lost and requests are smoothly routed to the new replicas. Afterward, the usual rebalancing process is triggered across the remaining nodes because membership has changed.

### The Quiescence Assumption
---
Our reconfiguration is only correct under a quiescence assumption. This means that clients do not write while rebalancing is running, and only one membership change happens at a time, finishing before the next one begins. The following example shows why this is necessary:

Setup: $N = 3$ with nodes A, B, C. The key k holds v1, and its preference list is [A, B, C]. Node D joins, and the preference list for k becomes [D, A, B]. With our rebalancing rules, the owner of k is the first node of the old list that is still alive in the new membership. In our case it's A. A has to copy k to D and drop it on C.

The interleaving that loses a write:
1. D is announced, the router's membership now includes D, and every server gets {:membership_changed, old, new}.
2. A's server starts a rebalance task. Its first line, Server.local_entries(), takes a snapshot of A's data: k = v1.
3. A client calls put(k, v2). The router already uses the new membership, so it sends the write to [D, A, B]. All of them store v2, and the client gets :ok.
4. A's task sends its merge([{k, v1}]) to D, built from the snapshot. merge does Map.merge(state.data, Map.new(entries)), so the incoming value overwrites the existing one and D goes back to v1.
5. A drops k on C.

The result is that D holds v1 while A and B hold v2. A client calling get(k) reads with R = 1 from the first node in the preference list, which is D, so it gets v1 even though v2 was acknowledged. That breaks the guarantee from the replication section that a reader never returns a value older than the acknowledged write. If A and B later fail, the write is lost for good.

**Solution**:
One fix would be to combine copy-before-announcing with entry versioning. When node D joins, it enters a joining state and first fetches its share of existing data from the current owners (such as A). During this transfer phase, the router already forwards any incoming client writes to D in addition to the active replicas, while still excluding D from read requests. As a result, D might receive both the older snapshot entry from A and the newer write from the router out of order. By attaching a monotonically increasing version counter (or a vector clock) to each entry, D can compare versions and safely discard the stale copy, ensuring no updates are lost before D is officially announced as an active member.

- **Why do clients not write during cluster changes, but they can read?** 

Reads don't change any state during a rebalance. As long as no write happens, every replica holds the same value. That way, whichever node answers returns the correct one. If a read reaches a new replica before the merge has arrived, D replies that it wasn't found and the router falls back to the next node in the preference list, which still holds it. Writes are not safe because the rebalance task copies from a snapshot taken at the start of the process, and merge overwrites unconditionally since entries carry no version (as seen in the example above). This breaks the guarantee that every live replica holds the latest acknowledged value. That's why no writes should happen while the cluster is reconfiguring.


### Measurements
---
#### Measuring Put and Get Latency
We created a test function to measure the put and get latency on a cluster. We performed each operation 1000 times and then took the average time per call.

Put came out to an average of 1723.652 microseconds per call.

Get came out to an average of 885.896 microseconds per call.

Repeated tests resulted in similar measurements. Thus, we can conclude that the put operation on average takes more time than get. This is the case because put must put the data in $N$ (in our case 3) nodes. Get only has to successfully read out 1 node. Put is performed on the $N$ nodes in parallel, therefore, the latency for the nodes is not added. But in the end, the latency is determined by the slowest node. For get, it is the amount of time for the first node. Regarding nodes A,B,C, one could simplify the situation into: latency(put) = max_latency(A,B,C) $\ge$ latency(A) = latency(get). This inequality tells us that put on average takes longer than get. We want to remark that the specific time it takes for put and get depends on the device it is running on and also on the number of nodes. More nodes would result in put taking even more time.

We measured the latency with the following code (analogously for get, the output is shortened for the report):
````
iex(test_shell@localhost)15> r = :"router@localhost"
	:"router@localhost"
	iex(test_shell@localhost)23> put_times =
        for i <- 1..1000 do
		    {time_us, :ok} = :timer.tc(fn -> KVStore.Client.put(r, "bench_#{i}", "val_#{i}") end)
		    time_us
	    end
	[4812, 2969, 2150, ...]
	iex(test_shell@localhost)24> avg_put = Enum.sum(put_times) / 1000
	1723.652
````

#### Measuring Key Distribution on a Running Cluster:
We created a cluster with 4 nodes and put 100 keys on them. Then we removed and added nodes and calculated the distributions between the steps via the counts function implemented as in 5.8.

4 nodes:

    %{
    "kv1@localhost": 85,
    "kv2@localhost": 74,
    "kv3@localhost": 77,
    "kv4@localhost": 64
    }

Crash 1 node -> 3 nodes:

    %{
    "kv2@localhost": 100,
    "kv3@localhost": 100,
    "kv4@localhost": 100
    }

Add 2 nodes -> 5 nodes:

    %{
    "kv1@localhost": 68,
    "kv2@localhost": 58,
    "kv3@localhost": 65,
    "kv4@localhost": 47,
    "kv5@localhost": 62
    }
    
Our measurements show that the rebalancing works: all the keys add up to 300 which means that the 100 keys are correctly stored 3 times. Ideally, each node should contain $100*3/M$ keys, where $100$ stands for the number of keys, $3$ for the number of replications per key and $M$ for the number of nodes. In all three cases, each node stores a similar amount of key-value pairs as the others and the values are relatively close to the ideal value ($4 \rightarrow 75$, $3 \rightarrow 100$, $5 \rightarrow 60$).

This is only a selection of our measurements - we checked it also for repeatedly adding, purposely removing and crashing nodes, and we also always checked how many different keys there were in total to verify if no keys were lost. We also checked for higher number of keys and nodes. Every measurement showed the expected results.

To see how the code for our measurements could be replicated, check the appendix.

### Known Limitations
---
-  In reality, network packets can be dropped, delayed, or duplicated. Additionally, network partitions can isolate nodes from one another. A production-grade system requires mechanisms such as timeouts, retries, and idempotent operations to prevent data inconsistencies caused by duplicate requests.
- Over a real network, you cannot tell if a server has actually crashed or is just responding very slowly (for example, due to high CPU load). If the system mistakenly thinks an active server is dead, a split-brain scenario can happen: two different servers both think they are in charge of the same data and accept conflicting updates.
- Because no state is persisted to disk, a simultaneous crash or power loss across all nodes results in permanent data loss. 
- In real-world deployments, thousands of clients read and write concurrently. Without proper concurrency control mechanisms, concurrent access would result in race conditions and lost updates.
- The distribution of the key-value pairs only considers the number of pairs, but not their size.
- Our code stores each key-value pair on $N$ nodes. If all $N$ nodes crash simultaneously, the data is lost.
- There is no automatic mechanism that adds new nodes if few are left. Hence, it is possible that there are less than $N$ nodes which means that our security standard of $N$ copies is not met anymore.
- While the code is created to survive the crash of a node (copy of data is still available), there is no backup solution if the router crashes. In this case, clients cannot access the nodes anymore. But the data could be accessed again if a new router is started (we tested it).
- Entries have no version, so if the router sends a put to all replicas in parallel, two clients write k = v1 and k = v2 at the same time, A may receive v1 then v2 while B receives v2 then v1. Nothing ever reconciles them.

---
### Bibliography
- Information given in the assignment.
- Information from the lecture Decentralised Lookup and Storage: DHTs.

#### What Did We Use AI Assistants For?
- To correctly use :timer.tc() for measuring the put and get latency.
- To receive indications when we did not know how to further code.
- To collect information on how one properly operates on VSC (to open multiple bash terminals in order to perform manual tests).
- To help spot errors in our code.
- To get a better understanding of the code and the task.
- Revising the grammar and spelling of the report. 
- Hints and explanations while implementing the server and rebalancing.

---


### Appendix - How to Test the Code
#### Automatic Tests:
The automatic tests already given can be tested via the commands <br>
    `mix test` <br>
and <br>
    `export KV_HOST=localhost` <br>
    `./scripts/demo.sh 5`. <br>
For the demo, the last number can be changed to change the number of nodes.

#### Manual Tests:
We provide here some examples of how one could test the code. These examples include multiple commands and methods that can be replicated in different ways. These manual tests also include the precise instructions on how to run the measurements discussed in this report.

**Open terminals:**
For manual tests, one can open multiple nodes, a router and a testing terminal.

Open 4 terminals to open 4 nodes:

    KV_HOST=localhost ./scripts/server.sh kv1 "kv1@localhost,kv2@localhost,kv3@localhost,kv4@localhost"

    KV_HOST=localhost ./scripts/server.sh kv2 "kv1@localhost,kv2@localhost,kv3@localhost,kv4@localhost"

    KV_HOST=localhost ./scripts/server.sh kv3 "kv1@localhost,kv2@localhost,kv3@localhost,kv4@localhost"

    KV_HOST=localhost ./scripts/server.sh kv4 "kv1@localhost,kv2@localhost,kv3@localhost,kv4@localhost"

Any number of nodes can be added by opening new terminals and adapting the name after sh to kvN, where N = the node's index. Also the total list of nodes must be adapted by adding *,kvN@localhost* before the last quotation mark.

In a new terminal, open a router:

    KV_HOST=localhost ./scripts/router.sh router "kv1@localhost,kv2@localhost,kv3@localhost,kv4@localhost"

The list of nodes must be adapted as before if one wants to use more nodes.

In a new terminal, start testing:

    iex --sname test_shell@localhost --cookie kvstore -S mix run --no-start

This allows us to use Elixir shell code to perform tests. The --no-start prevents the automatic code from starting nodes and router since we already did this manually.

**Test redistribution:**
We suppose the setup of terminals as above.
To test the redistribution, we define a function to calculate the number of keys per node, we put keys and then change the number of nodes. We can then use our function to check the distribution of keys after changes on the number of nodes. We also use a command to check how many different keys are left which allows us to verify if keys were lost.

In the following, we provide an example where we work with 100 keys and start with 4 nodes. Of course, we adapted these values and added more repetitions for further testing. Our example provides all the information to perform further testing. We demonstrate the use of the different commands and provide the results for this specific example.

Remark: In our results, we sometimes shorten unimportant outputs with "...".

In the testing terminal: Define the variable r as the router:

    r = :"router@localhost"

Define the function counts that displays the number of keys per node:

    counts = fn ->
		for n <- KVStore.Client.servers(r), into: %{},
		do: {n, length(:erpc.call(n, KVStore.Server, :local_keys, []))}
	end

Check the distribution and the number of total keys:

    counts.()
	KVStore.Client.keys(r) |> elem(1) |> length()

We will reference this check in the testing terminal later on as *-Do check-*.

Results:

    %{kv1@localhost: 0, kv2@localhost: 0, kv3@localhost: 0, kv4@localhost: 0}

    0

Put 100 key-value pairs in the cluster, called ("k_1", "v_1"), ..., ("k_100", "v_100"):
    
    for i <- 1..100, do: :ok = KVStore.Client.put(r, "k_#{i}", "v_#{i}")

Result:

    [:ok, ..., :ok]

Check the get command for the first 10 keys:

    for i <- 1..10, do: KVStore.Client.get(r, "k_#{i}")

Result:

    [ok: "v_1", ..., ok: "v_10"]

*-Do check-*

    %{kv1@localhost: 72, kv2@localhost: 78, kv3@localhost: 73, kv4@localhost: 77}

    100

Purposefully leave fourth node:

    :erpc.call(:"kv4@localhost", KVStore.Membership, :leave, [])

Open the fourth node's terminal to end it by typing twice ctrl+c.

*-Do check-*

    %{kv1@localhost: 100, kv2@localhost: 100, kv3@localhost: 100}

    100

Open the fourth node's terminal to add it back:

    KV_HOST=localhost ./scripts/server.sh kv4 "kv1@localhost,kv2@localhost,kv3@localhost,kv4@localhost"

Open a new terminal to add a fifth node:

    KV_HOST=localhost ./scripts/server.sh kv5 "kv1@localhost,kv2@localhost,kv3@localhost,kv4@localhost,kv5@localhost"

*-Do check-*

    %{
    kv1@localhost: 59,
    kv2@localhost: 57,
    kv3@localhost: 63,
    kv4@localhost: 60,
    kv5@localhost: 61
    }

    100

Open the third node's terminal to crash it by entering twice ctrl+c. This ends the third node without purposefully leaving.

*-Do check-*

    %{kv1@localhost: 72, kv2@localhost: 76, kv4@localhost: 72, kv5@localhost: 80}

    100

In the testing terminal: delete all 100 key-value pairs:

    for i <- 1..100, do: KVStore.Client.delete(r, "k_#{i}")

Result:

    [:ok, ..., :ok]

*-Do check-*

    %{kv1@localhost: 0, kv2@localhost: 0, kv4@localhost: 0, kv5@localhost: 0}

    0

**Test latency:**
We suppose the setup of terminals as above.

Perform the latency test on *put* by measuring the time of 1000 put operations, adding them up and dividing by 1000. This results in the average latency for one put operation. First measure the time of 1000 put operations:

    put_times =
        for i <- 1..1000 do
            {time_us, :ok} = :timer.tc(fn -> KVStore.Client.put(r, "bench_#{i}", "v_#{i}") end)
            time_us
        end

Result:

    [3379, 2457, 1740, 1536, 1536, 1433, 1536, 1433, 1433, ...]

Sum the measurements up and divide by 1000 to receive the average put latency:

    avg_put = Enum.sum(put_times) / 1000

The result is the average put latency in microseconds:

    1634.597

Perform the latency test on *get* the same way as before with *put*. It is essential that the put latency test above was executed before so that there are the 1000 stored values to read out in this get measurement. Measure the time of 1000 get operations:

    get_times =
        for i <- 1..1000 do
            {time_us, {:ok, _}} = :timer.tc(fn -> KVStore.Client.get(r, "bench_#{i}") end)
            time_us
        end

Result:

    [3788, 2252, 1228, 2150, 1126, 1331, 1126, 1126, 1126, 1536, 1433, ...]

Sum the measurements up and divide by 1000 to receive the average get latency:

    avg_get = Enum.sum(get_times) / 1000

The result is the average get latency in microseconds:

    898.147

Remark: The latency results computed in this example are not exactly identical to the ones in the Measurements section because this is another test (with the same code). But our conclusion that put on average takes longer than get holds for these values as well.

*-Do check-*

    %{
    "kv1@localhost": 761,
    "kv2@localhost": 774,
    "kv3@localhost": 759,
    "kv4@localhost": 706
    }

    1000



---