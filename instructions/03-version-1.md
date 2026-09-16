# 3. Version 1 — a static, single-copy store

This is the guided part.  At the end of it you have a working distributed
key-value store: three server nodes, one router, one copy of each key, no
replication and no failure handling.  Versions 2 and 3 are *changes* to it,
and they are much harder to make if the base is a black box — so take the time
to understand this one.

Work in this order; each step has a test.

| step | file | test |
|---|---|---|
| 3.1 | `lib/kvstore/hash_ring.ex` | `mix test test/hash_ring_test.exs` |
| 3.2 | `lib/kvstore/server.ex` | `mix test test/server_test.exs` |
| 3.3 | `lib/kvstore/router.ex` | `./scripts/demo.sh 3` |

Budget: **about a third of the project**.  If it takes much longer, ask.

---

## 3.1 The placement function

Open `lib/kvstore/hash_ring.ex`.  It contains a placeholder that ignores the
key and always returns the same nodes.  Run the tests to see what is wrong
with that:

```sh
mix test test/hash_ring_test.exs
```

### `score/2`

The score of a node for a key must depend on both, be identical everywhere,
and be well spread.  Hash the pair and take 64 bits of the result:

```elixir
def score(key, node) do
  <<weight::unsigned-integer-size(64), _rest::binary>> =
    :crypto.hash(:sha256, :erlang.term_to_binary({key, node}))

  weight
end
```

`:erlang.term_to_binary/1` serialises any term, so keys can be binaries,
tuples, maps — whatever the client uses.  `:crypto.hash/2` returns 32 bytes;
the binary pattern match peels the first 8 off as a big-endian unsigned
integer.

> **Why not `:erlang.phash2({key, node})`?**  It is four times faster, and for
> a project of this size that does not matter.  Its default range is 2²⁷ and
> it mixes tuples less aggressively, which shows up as a few percent of
> imbalance on a 10-node cluster.  Try it afterwards and look at what
> `mix test` says about the balance.

### `preference_list/3`

Rank the nodes by decreasing score and keep the first `n`:

```elixir
def preference_list(_key, [], _n), do: []

def preference_list(key, nodes, n) when is_list(nodes) and n > 0 do
  nodes
  |> Enum.uniq()
  |> Enum.sort_by(fn node -> {-score(key, node), node} end)
  |> Enum.take(n)
end
```

Three details the tests check, and that matter in a distributed system:

* **`Enum.sort_by` with a tuple.**  `{-score, node}` sorts by decreasing score
  and breaks ties by node name.  Without the tie-break, two nodes could
  disagree about the order of two equal scores and look for a key in different
  places.  (With 64-bit scores a tie is a once-in-a-universe event; code as if
  it were not.)
* **`Enum.uniq`.**  A duplicated node in the membership list would otherwise
  produce a preference list with two copies of the same node, and you would
  believe you have two copies of a key when you have one.
* **The result must not depend on the order of `nodes`.**  Sorting the whole
  list guarantees it.

Run the tests again.  All of them should pass, including "spreads the keys
evenly" and "adding a node only moves the keys that the new node takes over".
Those two are the whole point of the exercise — re-read
[chapter 1](01-background.md) if the second one surprises you.

## 3.2 The storage server

Open `lib/kvstore/server.ex`.  One `GenServer` per node; its state is a map.

### The callbacks

```elixir
@impl true
def handle_call({:put, key, value}, _from, state) do
  {:reply, :ok, %{state | data: Map.put(state.data, key, value)}}
end

def handle_call({:get, key}, _from, state) do
  case Map.fetch(state.data, key) do
    {:ok, value} -> {:reply, {:ok, value}, state}
    :error -> {:reply, {:error, :not_found}, state}
  end
end

def handle_call({:delete, key}, _from, state) do
  {:reply, :ok, %{state | data: Map.delete(state.data, key)}}
end
```

Deleting a key that is not there is `:ok`, not an error: the client asked for
the key to be gone, and it is gone.

### The client side of the server

The router runs on another node, so it needs functions that say *which* node
to talk to.  `GenServer.call({name, node}, message)` does exactly that — the
name is resolved on the remote node.

```elixir
def put(node, key, value), do: unwrap(safe_call(node, {:put, key, value}))
def get(node, key), do: unwrap(safe_call(node, {:get, key}))
def delete(node, key), do: unwrap(safe_call(node, {:delete, key}))
```

`safe_call/2` and `unwrap/1` are given at the bottom of the file.  `safe_call`
exists because a `GenServer.call/3` to a node that is gone does not return an
error — it **exits the calling process**:

```elixir
def safe_call(node, message) do
  {:ok, GenServer.call({@name, node}, message, KVStore.request_timeout())}
catch
  :exit, reason -> {:error, {:node_unavailable, node, reason}}
end
```

Version 1 assumes nothing ever fails, so this only saves you from a confusing
crash when you mistype a node name.  From version 2 on it is load-bearing.

```sh
mix test test/server_test.exs
```

The "version 3" tests in `server_test.exs` and `rebalance_test.exs` still fail.
That is expected; leave them.

## 3.3 The router

Open `lib/kvstore/router.ex`.  It owns no data; for every request it asks the
membership who is alive, asks the hash ring who should hold the key, and
forwards.

```elixir
def put(key, value) do
  case replicas(key) do
    [] -> {:error, :no_servers}
    [primary | _] -> Server.put(primary, key, value)
  end
end

def get(key) do
  case replicas(key) do
    [] -> {:error, :no_servers}
    [primary | _] -> Server.get(primary, key)
  end
end

def delete(key) do
  case replicas(key) do
    [] -> {:error, :no_servers}
    [primary | _] -> Server.delete(primary, key)
  end
end
```

`replicas/1` is already written:

```elixir
def replicas(key), do: HashRing.preference_list(key, Membership.servers(), KVStore.rf())
```

With `replication_factor: 1` (the default in `config/config.exs` for version 1)
this returns a single node: the primary.  When you raise it to 3 in the next
chapter, the same function returns three, and these three functions are where
you will have to do something with them.

`keys/0` has to ask everybody, in parallel:

```elixir
def keys do
  case Membership.servers() do
    [] ->
      {:error, :no_servers}

    servers ->
      keys =
        servers
        |> :erpc.multicall(Server, :local_keys, [], KVStore.request_timeout())
        |> Enum.flat_map(fn
          {:ok, keys} when is_list(keys) -> keys
          _ -> []
        end)
        |> Enum.uniq()
        |> Enum.sort()

      {:ok, keys}
  end
end
```

`:erpc.multicall/5` runs the same call on many nodes at once and returns one
result per node, tagged `{:ok, value}` or `{:error, reason}` — it never
raises, which is why it is the right tool for talking to a cluster where a
node might be missing.  `Enum.uniq/1` is not needed with one copy per key, but
it will be from the next chapter on.

## 3.4 Run it

```sh
./scripts/demo.sh 3
```

This compiles, starts `kv1`, `kv2`, `kv3` and `router`, waits for the cluster
to form, runs the functional test and shuts everything down.  Logs are in
`log/`.

```
  [  ok  ] put then get returns the value
  [  ok  ] put overwrites a previous value
  ...
      distribution: %{kv1@laptop: 334, kv2@laptop: 332, kv3@laptop: 336}
  [  ok  ] keys are spread evenly over the servers

  12 checks passed.
```

The distribution line is the one to look at: 1000 keys, three nodes, about a
third each, and you never told anybody which key goes where.

### Look around while it runs

Start the cluster by hand (three `server.sh`, one `router.sh`), then in a
fifth terminal:

```sh
iex --sname shell --cookie kvstore -S mix
```

```elixir
iex> r = :"router@#{elem(:inet.gethostname(), 1)}"
iex> KVStore.Client.put(r, "user:42", %{name: "Ada"})
iex> KVStore.Client.info(r)
iex> :erpc.call(:"kv1@laptop", KVStore.Server, :local_keys, [])
iex> KVStore.HashRing.preference_list("user:42", [:kv1@laptop, :kv2@laptop, :kv3@laptop], 1)
```

Find which node holds `"user:42"`, then check that `local_keys/0` on the other
two does not list it.  Then kill that node (Ctrl-C twice) and watch `get/1`
fail — that is the problem the next chapter fixes.

While you are there, look at what the membership did:

```elixir
iex> :erpc.call(:"kv2@laptop", KVStore.Membership, :view, [])
```

The dead node is gone from `servers`, and every surviving node agrees.  That
much you get for free; what to *do* about it is chapter 5.

## 3.5 Checkpoint

Before moving on, make sure that

* `mix compile` is warning-free, and `mix test` fails only on the
  "version 3" tests;
* `./scripts/demo.sh 3` passes all 12 checks;
* `./scripts/demo.sh 5` also passes (do not hard-code the number of nodes
  anywhere);
* you can explain why `keys/0` needs `Enum.uniq/1` from version 2 on.

Commit, and tag it `v1`.  This is what the `basic` level of the grading
harness tests, and it is worth 20 of the 100 points — keep it working.

---

Next: [4. Version 2 — replication](04-version-2-replication.md)
