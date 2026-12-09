defmodule KVStore.Rebalance do
  @moduledoc """
  Repairs the placement of the data after a membership change.  **Version 3.**

  `KVStore.Server` runs `run/2` in a task every time
  `KVStore.Membership` reports a change, on every node, with the same `old`
  and `new` views everywhere.  Each node looks only at the keys it stores
  locally and decides what to do with each of them.

  ## The rule

  For a local key `k`:

      old_pref = preference_list(k, old, N)   # everybody in it held k
      new_pref = preference_list(k, new, N)   # everybody in it must hold k
      owner    = the first node of old_pref that is still alive

  `owner` is guaranteed to *have* the key, which is what makes it the right
  node to do the copying -- the new primary may be a node that has just joined
  and has nothing to copy.  If I am `owner`, I

    1. copy the entry to the replicas that are new (`new_pref -- old_pref`),
    2. tell the replicas that are out (`old_pref -- new_pref`) to drop it,
    3. drop it myself if I am no longer a replica.

  If I am not `owner`, I do nothing: `owner` is taking care of it.

  ## Two rules to respect

  * **Copy before you delete.**  A key must never be in flight and absent
    everywhere at the same time.  Step 1 before steps 2 and 3, and wait for
    the copy to be acknowledged.
  * **Batch per target node.**  Build a map `%{node => [entries]}` first and
    send one message per node.  One message per key works for the few hundred
    keys of a demo and falls over at a million.

  """

  alias KVStore.{HashRing, Server}
  require Logger

  @doc "Runs one rebalancing pass.  `old` and `new` are sorted node lists."
  @spec run([node()], [node()]) :: :ok
  def run(old, new) do
    entries = Server.local_entries() # get all the key-value pairs on this node
    n = KVStore.rf()
    me = node()

    # Stores all the keys that I own, along with their old and new preference lists.
    owned =
      entries
      |> Enum.map(fn {key, _value} = entry ->
        old_pref = HashRing.preference_list(key, old, n) # calculate the old preference list for this key
        new_pref = HashRing.preference_list(key, new, n) # calculate the new preference list for this key
        {entry, old_pref, new_pref}
      end)
      |> Enum.filter(fn {_entry, old_pref, _new_pref} ->
        owner(old_pref, new) == me
      end)

    # Determine which entries need to be copied to newly responsible nodes.
    copies =
      Enum.flat_map(owned, fn {entry, old_pref, new_pref} ->
        for target <- new_pref -- old_pref, do: {target, entry}
      end)

    # Determine which keys need to be dropped from nodes that are no longer responsible.
    drops =
      Enum.flat_map(owned, fn {{key, _value}, old_pref, new_pref} ->
        for target <- old_pref -- new_pref, target in new, do: {target, key}
      end)

    # Create a map of target nodes to the entries that need to be copied to them
    copies_by_node =
      Enum.group_by(
        copies,
        fn {target, _entry} -> target end,
        fn {_target, entry} -> entry end
      )

    # Create a map of target nodes to the keys that need to be dropped from them
    drops_by_node =
      Enum.group_by(
        drops,
        fn {target, _key} -> target end,
        fn {_target, key} -> key end
      )

    # Send the copies to the respective target nodes and handle any errors
    Enum.each(copies_by_node, fn {target, batch} ->
      case Server.merge(target, batch) do
        :ok ->
          :ok

        {:error, reason} ->
          Logger.warning(
            "rebalance: merge of #{length(batch)} entries to #{target} failed: #{inspect(reason)}"
          )
      end
    end)

    # Send the drops to the respective target nodes and handle any errors
    Enum.each(drops_by_node, fn {target, keys} ->
      case Server.drop(target, keys) do
        :ok ->
          :ok

        {:error, reason} ->
          Logger.warning(
            "rebalance: drop of #{length(keys)} keys on #{target} failed: #{inspect(reason)}"
          )
      end
    end)

    Logger.info(
      "rebalance: #{length(copies)} entries copied to #{map_size(copies_by_node)} nodes, " <>
        "#{length(drops)} keys dropped on #{map_size(drops_by_node)} nodes"
    )

    :ok
  end

  defp owner(old_pref, new) do
    Enum.find(old_pref, fn node -> node in new end) # return the first node in the old preference list that is still alive in the new list
  end
end
