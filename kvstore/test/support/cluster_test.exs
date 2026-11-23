# v1: additional file for cluster tests
# AI was used to generate this file

defmodule KVStore.Test.Cluster do
  @moduledoc """
  Helper zum Starten und Steuern echter Multi-Node-Cluster in ExUnit-Tests.
  Funktioniert plattformunabhängig (Windows, macOS, Linux) über Erlang `:peer`
  mit `:longnames` (`@127.0.0.1`).
  """

  @cookie :kvstore_test

  @type cluster :: %{
          router: node(),
          servers: [node()],
          peers: %{node() => pid()},
          rf: pos_integer()
        }

  @doc """
  Stellt sicher, dass `epmd` läuft und der Test-Runner selbst als verteilter Node gestartet ist.
  """
  @spec ensure_distributed!() :: :ok
  def ensure_distributed! do
    unless Node.alive?() do
      System.cmd("epmd", ["-daemon"])
      wait_for_epmd(20)

      node_name = :"test_runner_#{System.unique_integer([:positive])}@127.0.0.1"
      {:ok, _} = :net_kernel.start(node_name, %{name_domain: :longnames})
    end

    Node.set_cookie(@cookie)
    :ok
  end

  defp wait_for_epmd(0), do: :ok

  defp wait_for_epmd(retries) do
    case :erl_epmd.names(~c"127.0.0.1") do
      {:ok, _} ->
        :ok

      {:error, _} ->
        Process.sleep(100)
        wait_for_epmd(retries - 1)
    end
  end

  @doc """
  Startet einen Cluster mit `n` Server-Nodes und einem Router-Node.
  Optionen:
    * `:rf` - Replication Factor (Standard: 1 für v1, später 3 für v2/v3)
  """
  @spec start_cluster(pos_integer(), keyword()) :: cluster()
  def start_cluster(n, opts \\ []) when n >= 1 do
    ensure_distributed!()
    rf = Keyword.get(opts, :rf, 1)

    prefix = "t#{System.unique_integer([:positive])}"
    server_names = for i <- 1..n, do: :"#{prefix}_kv#{i}@127.0.0.1"
    router_name = :"#{prefix}_router@127.0.0.1"

    server_peers =
      server_names
      |> Task.async_stream(
        fn name -> {name, start_peer(name, :server, server_names, rf)} end,
        timeout: 15_000
      )
      |> Map.new(fn {:ok, pair} -> pair end)

    router_pid = start_peer(router_name, :router, server_names, rf)

    cluster = %{
      router: router_name,
      servers: server_names,
      peers: Map.put(server_peers, router_name, router_pid),
      rf: rf
    }

    wait_until_converged(cluster)
    cluster
  end

  @doc """
  Fügt dem laufenden Cluster einen neuen Server-Node hinzu.
  Gibt `{updated_cluster, new_node_name}` zurück.
  """
  @spec add_server(cluster()) :: {cluster(), node()}
  def add_server(cluster) do
    new_name = :"t#{System.unique_integer([:positive])}_kv_new@127.0.0.1"
    pid = start_peer(new_name, :server, cluster.servers, cluster.rf)

    updated = %{
      cluster
      | servers: Enum.sort([new_name | cluster.servers]),
        peers: Map.put(cluster.peers, new_name, pid)
    }

    wait_until_converged(updated)
    {updated, new_name}
  end

  @doc """
  Simuliert einen harten Absturz (Crash ohne Hand-off) eines Server-Nodes.
  """
  @spec kill_server(cluster(), node()) :: cluster()
  def kill_server(cluster, target_node) do
    if pid = Map.get(cluster.peers, target_node) do
      try do
        :peer.stop(pid)
      catch
        :exit, _ -> :ok
      end
    end

    updated = %{
      cluster
      | servers: List.delete(cluster.servers, target_node),
        peers: Map.delete(cluster.peers, target_node)
    }

    wait_until_converged(updated)
    updated
  end

  @doc """
  Fährt alle Nodes des Clusters sauber herunter (für `on_exit` in Tests).
  """
  @spec stop_cluster(cluster()) :: :ok
  def stop_cluster(%{peers: peers}) do
    Enum.each(peers, fn {_node, pid} ->
      try do
        :peer.stop(pid)
      catch
        :exit, _ -> :ok
      end
    end)

    :ok
  end

  @doc """
  Zählt, auf wie vielen der aktuell laufenden Server-Nodes `key` tatsächlich gespeichert ist.
  """
  @spec count_copies(cluster(), term()) :: non_neg_integer()
  def count_copies(%{servers: servers}, key) do
    servers
    |> :erpc.multicall(KVStore.Server, :local_fetch, [key], 5_000)
    |> Enum.count(fn
      {:ok, {:ok, _val}} -> true
      _ -> false
    end)
  end

  @doc """
  Gibt alle Server-Nodes zurück, auf denen `key` aktuell liegt.
  """
  @spec holders_of(cluster(), term()) :: [node()]
  def holders_of(%{servers: servers}, key) do
    servers
    |> Enum.zip(:erpc.multicall(servers, KVStore.Server, :local_fetch, [key], 5_000))
    |> Enum.flat_map(fn
      {node, {:ok, {:ok, _val}}} -> [node]
      _ -> []
    end)
  end

  @doc """
  Wartet, bis Router und alle lebenden Server dieselbe `Membership.servers()`-Liste sehen.
  """
  @spec wait_until_converged(cluster(), timeout()) :: :ok
  def wait_until_converged(%{router: router, servers: servers}, timeout \\ 10_000) do
    expected = Enum.sort(servers)
    all_nodes = [router | expected]
    deadline = System.monotonic_time(:millisecond) + timeout

    do_wait(all_nodes, expected, deadline)
  end

  defp do_wait(all_nodes, expected, deadline) do
    converged? =
      Enum.all?(all_nodes, fn n ->
        try do
          :erpc.call(n, KVStore.Membership, :servers, [], 1_000) == expected
        catch
          _, _ -> false
        end
      end)

    cond do
      converged? ->
        :ok

      System.monotonic_time(:millisecond) >= deadline ->
        raise "Cluster hat nicht rechtzeitig konvergiert. Erwartet: #{inspect(expected)}"

      true ->
        Process.sleep(100)
        do_wait(all_nodes, expected, deadline)
    end
  end

  defp start_peer(full_node_name, role, seeds, rf) do
    [short_name, host] = full_node_name |> Atom.to_string() |> String.split("@")

    {:ok, pid, _node} =
      :peer.start_link(%{
        name: String.to_atom(short_name),
        host: String.to_charlist(host),
        longnames: true,
        args: [
          ~c"-setcookie",
          Atom.to_charlist(@cookie),
          ~c"-logger",
          ~c"level",
          ~c"warning"
        ]
      })

    :ok = :erpc.call(full_node_name, :code, :add_paths, [:code.get_path()])
    :ok = :erpc.call(full_node_name, Application, :put_env, [:kvstore, :role, role])
    :ok = :erpc.call(full_node_name, Application, :put_env, [:kvstore, :servers, seeds])
    :ok = :erpc.call(full_node_name, Application, :put_env, [:kvstore, :replication_factor, rf])

    {:ok, _} = :erpc.call(full_node_name, Application, :ensure_all_started, [:kvstore])
    pid
  end
end
