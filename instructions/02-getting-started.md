# 2. Getting started

## 2.1 Prerequisites

* **Elixir 1.15 or later** on **Erlang/OTP 26 or later**.  Check with
  `elixir --version`.  On macOS `brew install elixir`, on Debian/Ubuntu use
  [asdf](https://asdf-vm.com) or the Erlang Solutions packages.
* A POSIX shell.  Everything below works on Linux and macOS; on Windows use
  WSL.
* Network access the first time, to fetch the two dependencies.

## 2.2 Getting the template

Copy `kvstore/` into your own Git repository -- you will hand in your own.

```sh
cp -r kvstore ~/my-kvstore
cd ~/my-kvstore
git init && git add -A && git commit -m "project template"
mix deps.get
mix compile
```

`mix compile` must be clean.  `mix test` must *fail*: the tests describe what
you are about to write.

```
Result: 5/21 passed
Failed: 16 tests
```

## 2.3 What is in the box

```
kvstore/
├── mix.exs                     project definition (libcluster is the only dep)
├── config/
│   ├── config.exs              defaults for every node
│   └── runtime.exs             maps KV_* environment variables onto the config
├── lib/
│   ├── kvstore.ex              the facade, plus rf/0 and request_timeout/0
│   └── kvstore/
│       ├── application.ex      supervision tree; differs per role       [given]
│       ├── membership.ex       who is in the cluster                    [given]
│       ├── client.ex           client library + smoke test              [given]
│       ├── hash_ring.ex        rendezvous hashing                  [version 1]
│       ├── server.ex           the storage server               [versions 1, 3]
│       ├── router.ex           the client-facing dispatcher     [versions 1, 2]
│       └── rebalance.ex        moving data after a change          [version 3]
├── test/
│   ├── hash_ring_test.exs      properties of your placement function
│   └── server_test.exs         the storage server on its own
└── scripts/
    ├── server.sh               start one server node
    ├── router.sh               start the router node
    ├── client.sh               run the functional test against a cluster
    └── demo.sh                 start a whole cluster, test it, tear it down
```

Every `TODO` in `lib/` is labelled with the version it belongs to.  The rest is
scaffolding you may of course change -- but keep the names and return values
listed in [`docs/API_CONTRACT.md`](../docs/API_CONTRACT.md), because the
grading harness calls them.

### `membership.ex` is given to you

Cluster membership -- noticing that a node appeared or died, and making every
node agree on the list -- is a genuinely fiddly piece of distributed code, and
it is not what this project is about.  You get it finished.

**Read it anyway**, once, with chapter 5 open: it is about 150 lines, it is
commented, and you will be asked about it at the defence.  It is also where
the `{:membership_changed, old, new}` message that drives your version 3 comes
from.

## 2.4 One node, several machines

An Erlang **node** is one BEAM virtual machine with a name.  Nodes of the same
cluster talk over TCP, transparently: `GenServer.call({Foo, :other@host}, msg)`
looks exactly like a local call.  For this project all nodes run on your
laptop, but nothing in the code knows that -- point the scripts at other
machines and it works unchanged.

Two things every node needs:

* a **name**, `--sname kv1` (short name, same host) or `--name kv1@1.2.3.4`
  (long name, anywhere);
* a **cookie**, `--cookie kvstore`.  Nodes only talk to nodes with the same
  cookie.

Useful from any `iex`:

```elixir
node()           # my own name
Node.list()      # who I am connected to
Node.connect(:"kv2@laptop")
:erpc.call(:"kv2@laptop", KVStore.Server, :local_keys, [])
```

## 2.5 Running a cluster

Four terminals, or one `demo.sh`.

```sh
# terminal 1..3 -- the servers
./scripts/server.sh kv1 "kv1@$(hostname -s),kv2@$(hostname -s),kv3@$(hostname -s)"
./scripts/server.sh kv2 "kv1@$(hostname -s),kv2@$(hostname -s),kv3@$(hostname -s)"
./scripts/server.sh kv3 "kv1@$(hostname -s),kv2@$(hostname -s),kv3@$(hostname -s)"

# terminal 4 -- the router
./scripts/router.sh router "kv1@$(hostname -s),kv2@$(hostname -s),kv3@$(hostname -s)"

# terminal 5 -- a client
./scripts/client.sh
```

Or, all at once:

```sh
./scripts/demo.sh 3      # 3 servers + router + the functional test; logs in ./log
```

The scripts pass the configuration through environment variables (`KV_ROLE`,
`KV_SERVERS`, `KV_RF`), which `config/runtime.exs` turns into application
environment.  Read that file once; it is short.

If the nodes start but never find each other (a firewall or a VPN blocking
your LAN address), run everything on the loopback interface by setting
`KV_HOST=localhost`, e.g. `KV_HOST=localhost ./scripts/demo.sh 3`.  The
scripts then name every node `name@localhost`; use `@localhost` in the seed
lists and in `iex --sname shell@localhost` as well.

## 2.6 An interactive shell on a running cluster

```sh
iex --sname shell --cookie kvstore -S mix
```

```elixir
iex> router = :"router@#{elem(:inet.gethostname(), 1)}"
iex> KVStore.Client.put(router, "hello", "world")
:ok
iex> KVStore.Client.get(router, "hello")
{:ok, "world"}
iex> KVStore.Client.info(router)
%{router: :router@laptop, servers: [...], nodes: %{...}}
iex> KVStore.Client.smoke_test(router)
```

`KVStore.Client` is given to you; it is a thin `:erpc` wrapper plus the
functional test you saw in `demo.sh`.

## 2.7 How you will be graded

An automated harness starts your nodes, drives them through a series of
scenarios and produces a report.  It only uses the functions in
[`docs/API_CONTRACT.md`](../docs/API_CONTRACT.md).  See
[6. Deliverables and grading](06-deliverables-and-grading.md) for the point
breakdown -- read it now, not the day before the deadline.

---

Next: [3. Version 1 -- a static, single-copy store](03-version-1.md)
