# API contract

This is the interface between a submission and the grading harness.  Your
implementation may look however you like **as long as these names, arities and
return values stay exactly as described**.  The harness never looks at your
source code: it starts your nodes, configures them, and calls the functions
below with `:erpc`, the way a real client would.

The template already contains every module and function listed here, so if you
start from the template and do not rename anything, you are fine.

---

## 1. Application and configuration

The application is called `:kvstore`.  The harness

1. starts an Erlang node with your compiled code on the code path,
2. sets the application environment with `Application.put_env/3`,
3. calls `Application.ensure_all_started(:kvstore)`.

**Read your configuration at start time**, from `Application.get_env/3` --
never with `Application.compile_env/2`, which would freeze the values at
compile time and make every node identical.

| key | type | meaning |
|---|---|---|
| `:role` | `:server \| :router` | what this node runs.  Exactly one router node is started. |
| `:servers` | `[node()]` | the server nodes.  A static list in version 1; a list of seeds to join through afterwards. |
| `:replication_factor` | `pos_integer()` | N, the number of copies of each key.  The harness sets 3. |

The harness also opens the distribution connections between the nodes itself,
so you never have to retry `Node.connect/1` -- and the given
`KVStore.Membership` handles that part anyway.

## 2. Client API -- on the router node

```elixir
KVStore.Router.put(key :: term(), value :: term()) :: :ok | {:error, term()}
KVStore.Router.get(key :: term()) :: {:ok, value} | {:error, :not_found} | {:error, term()}
KVStore.Router.delete(key :: term()) :: :ok | {:error, term()}
KVStore.Router.keys() :: {:ok, [term()]} | {:error, term()}
KVStore.Router.servers() :: [node()]
```

* Keys and values are **arbitrary Erlang terms** -- binaries, atoms, tuples,
  maps, 100 kB blobs.  Do not assume they are strings.
* `put/2` overwrites silently, `delete/1` on a missing key returns `:ok`, and
  `get/1` on a missing key returns `{:error, :not_found}`.
* `keys/0` returns every key that currently holds a value, each key **once**,
  sorted.  Deleted keys must not appear.

## 3. Introspection API -- on every server node

The grader uses these to look at where your data actually is.  They must
answer for the **local node only** and never forward the question.

```elixir
KVStore.Server.local_keys() :: [term()]           # keys stored on this node
KVStore.Server.local_fetch(key) :: {:ok, value} | :error
```

## 4. Membership API -- on every node, routers included

`KVStore.Membership` is **given to you, complete**.  Do not rename these; the
harness calls them.

```elixir
KVStore.Membership.role() :: :server | :router
KVStore.Membership.servers() :: [node()]          # live server nodes
KVStore.Membership.leave(timeout \\ 60_000) :: :ok
```

* `servers/0` returns the same set on every node once the cluster has settled.
  The harness waits (up to 20 s) for that after every membership change.
* `leave/0` is the graceful departure.  The given implementation hands the
  data over by calling **`KVStore.Server.handoff_all/1`**, which you write, and
  only then announces the departure.  Immediately after `leave/0` returns, the
  harness stops the application and kills the node -- so anything
  `handoff_all/1` has not finished sending is lost.

Joining is not a function call: the harness starts a new node with `:servers`
pointing at the existing ones and expects the cluster to absorb it.

Node failures are simulated with `:erlang.halt/1` -- no warning, no hand-off.

## 5. Rendezvous hashing

```elixir
KVStore.HashRing.preference_list(key :: term(), nodes :: [node()], n :: pos_integer()) :: [node()]
```

Returns the `n` nodes that should hold `key`, best first.  It is a **pure
function**: the harness calls it on a node where the application is not even
running, with node names that do not exist.

It must satisfy:

| property | meaning |
|---|---|
| deterministic | same arguments, same answer, on every node and after a restart |
| order independent | the result must not depend on the order of `nodes` |
| prefix stable | `preference_list(k, nodes, 5)` starts with `preference_list(k, nodes, 3)` |
| complete | exactly `min(n, length(nodes))` distinct nodes taken from `nodes` |
| balanced | over many keys, every node gets roughly the same share |
| minimally disruptive | adding a node moves about `n/(#nodes+1)` of the keys and never reshuffles keys between the nodes that stayed; removing a node only moves the keys it held |

## 6. What the harness assumes about your system

* **Reconfigurations are quiescent.**  The harness never writes while the
  cluster is changing shape.  It *does* read throughout, including in the
  instant after a crash and before any repair.
* Nothing is stored on disk, and no client is concurrent with another.

## 7. Quick self-check

```elixir
# on the router node
KVStore.Router.put("k", %{a: 1})     #=> :ok
KVStore.Router.get("k")              #=> {:ok, %{a: 1}}
KVStore.Router.get("nope")           #=> {:error, :not_found}
KVStore.Router.delete("k")           #=> :ok
KVStore.Router.keys()                #=> {:ok, []}
KVStore.Router.servers()             #=> [:kv1@host, :kv2@host, :kv3@host]

# on a server node
KVStore.Server.local_keys()          #=> ["some", "keys"]
KVStore.Server.local_fetch("some")   #=> {:ok, ...}
KVStore.Membership.servers()         #=> [:kv1@host, :kv2@host, :kv3@host]

# anywhere
KVStore.HashRing.preference_list("k", [:a@h, :b@h, :c@h], 2)  #=> [:b@h, :c@h]
```
