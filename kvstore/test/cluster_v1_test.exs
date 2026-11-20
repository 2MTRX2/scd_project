# v1: additional file for cluster test

defmodule KVStore.ClusterV1Test do
  use ExUnit.Case, async: false

  @moduletag :cluster

  alias KVStore.Test.Cluster

  setup do
    cluster = Cluster.start_cluster(3, rf: 1)
    on_exit(fn -> Cluster.stop_cluster(cluster) end)
    %{cluster: cluster}
  end

  test "put, get, overwrite, delete und keys über den Router", %{cluster: %{router: r}} do
    assert :ok = :erpc.call(r, KVStore.Router, :put, ["user:1", "Alice"])
    assert :ok = :erpc.call(r, KVStore.Router, :put, ["user:2", "Bob"])

    assert {:ok, "Alice"} = :erpc.call(r, KVStore.Router, :get, ["user:1"])
    assert {:ok, "Bob"} = :erpc.call(r, KVStore.Router, :get, ["user:2"])
    assert {:error, :not_found} = :erpc.call(r, KVStore.Router, :get, ["unknown"])

    # Überschreiben
    assert :ok = :erpc.call(r, KVStore.Router, :put, ["user:1", "Alice Updated"])
    assert {:ok, "Alice Updated"} = :erpc.call(r, KVStore.Router, :get, ["user:1"])

    # keys/0 liefert sortierte Liste aller Keys
    assert {:ok, ["user:1", "user:2"]} = :erpc.call(r, KVStore.Router, :keys, [])

    # Löschen (auch von nicht-existenten Keys)
    assert :ok = :erpc.call(r, KVStore.Router, :delete, ["user:1"])
    assert :ok = :erpc.call(r, KVStore.Router, :delete, ["nicht_da"])
    assert {:error, :not_found} = :erpc.call(r, KVStore.Router, :get, ["user:1"])
    assert {:ok, ["user:2"]} = :erpc.call(r, KVStore.Router, :keys, [])
  end

  test "in Version 1 existiert genau 1 Kopie pro Key auf dem berechneten Primary", %{cluster: cluster} do
    key = "user:42"
    assert :ok = :erpc.call(cluster.router, KVStore.Router, :put, [key, %{name: "Ada"}])

    # Genau 1 Server hält den Key
    assert Cluster.count_copies(cluster, key) == 1

    # Und zwar exakt der Primary aus HashRing.preference_list
    [expected_primary] = KVStore.HashRing.preference_list(key, cluster.servers, 1)
    assert Cluster.holders_of(cluster, key) == [expected_primary]
  end

  test "unterstützt verschiedene Erlang-Terms als Keys und Values", %{cluster: %{router: r}} do
    complex_key = {:session, 123, "abc"}
    complex_val = %{roles: [:admin, :user], blob: <<1, 2, 3, 4>>}

    assert :ok = :erpc.call(r, KVStore.Router, :put, [complex_key, complex_val])
    assert {:ok, ^complex_val} = :erpc.call(r, KVStore.Router, :get, [complex_key])
  end

  test "Cluster-Helper: Server hinzufügen und killen aktualisiert Membership", %{cluster: cluster} do
    {cluster, new_node} = Cluster.add_server(cluster)
    assert length(cluster.servers) == 4
    assert new_node in :erpc.call(cluster.router, KVStore.Router, :servers, [])

    cluster = Cluster.kill_server(cluster, new_node)
    assert length(cluster.servers) == 3
    refute new_node in :erpc.call(cluster.router, KVStore.Router, :servers, [])
  end
end
# end v1
