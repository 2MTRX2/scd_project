defmodule KVStore.Router do
  @moduledoc """
  The entry point for clients, running on the router node.

  The router owns no data.  For every request it

    1. asks `KVStore.Membership` which servers are alive,
    2. asks `KVStore.HashRing` which of them should hold the key,
    3. forwards the request to those nodes and combines the answers.

  ## TODO

  * **version 2** -- the same four functions, now that `replicas/1` returns
    three nodes instead of one.  Where does a write go?  Where does a read go
    when a replica is down?
  """

  alias KVStore.{HashRing, Membership, Server}

  @type key :: term()
  @type value :: term()

  @doc "Stores `value` under `key`."
  @spec put(key(), value()) :: :ok | {:error, term()}
  def put(key, value) do
    # v1: send the value to the node responsible for the key.
    case replicas(key) do # replicas(key) = preference list of key (list of servers starting with most probable to contain it)
      [] -> {:error, :no_servers} # no server contains key
      # v2: send it to all N replicas.
      nodes ->
        # take all the addresses of replicas and send them a message simultaneously to store the key and the value
        # request a timeout via the timeout function until each node has answered or the timer has expired
        # during the timeout, do nothing
        nodes
        |> Task.async_stream(
          fn node -> Server.put(node, key, value) end,
          timeout: KVStore.request_timeout() + 1000, # Add a small buffer to the timeout
          on_timeout: :kill_task
        )
        # iterating through each incoming element and check if at least one put-operation was successful
        # assuming a negative start with {:error, :unavailable}
        # once an :ok is recognised, the acc variable preserves the :ok state
        |> Enum.reduce({:error, :unavailable}, fn
          {:ok, :ok}, _acc -> :ok
          {:ok, {:error, _reason}}, acc -> acc
          {:exit, _reason}, acc -> acc
        end)
    end
  end

  @doc "Reads `key`."
  @spec get(key()) :: {:ok, value()} | {:error, :not_found | term()}
  def get(key) do
    # v1: read from the node responsible for the key.
    case replicas(key) do # replicas(key) = preference list of key
      [] -> {:error, :no_servers} # no server contains key
      # v2: if that node does not answer, try the next replica.
      # call the private function to check if the key exists in one of the N nodes in order of the replicas list
      nodes -> try_get(nodes, key, :unavailable)
    end
  end

  # if every node of the N replicas list was checked, return the last recorded error (:not_found if at least one server responded, :unavailable if all were unreachable)
  defp try_get([], _key, last_error), do: {:error, last_error}

  # ask one node after another of the N replicas list, if it can deliver the value to the corresponding key
  # if the request was successful, we get {:ok, value}
  # if the server has an error, we try to find the key at the next server
  # catch the :exit case (server not reachable) so that the router continues to work
  # (if a server, who is alive, doesn't contain the key, remember :not_found as last_error and still check the remaining replicas)
  defp try_get([node | rest], key, last_error) do
    try do
      case Server.get(node, key) do
        {:ok, value} -> {:ok, value}
        {:error, :not_found} -> try_get(rest, key, :not_found)
        {:error, _reason} -> try_get(rest, key, last_error)
      end
    catch
      :exit, _reason -> try_get(rest, key, last_error)
    end
  end


  @doc "Removes `key`.  Succeeds whether or not the key existed."
  @spec delete(key()) :: :ok | {:error, term()}
  def delete(key) do
    # v1: remove key from server.
    case replicas(key) do # replicas(key) = preference list of key
      [] -> {:error, :no_servers} # no server contains key
      # v2: delete key in all N servers that contain it (like put/2.)
      nodes ->
        # take all the addresses of replicas and send them a message simultaneously to delete the key and the value
        # request a timeout via the timeout function until each node has answered or the timer has expired
        # during the timeout, do nothing
        nodes
        |> Task.async_stream(
          fn node -> Server.delete(node, key) end,
          timeout: KVStore.request_timeout() + 1000, # Add a small buffer to the timeout
          on_timeout: :kill_task
        )
        # iterating through each incoming element and check if at least one delete-operation was successful
        # assuming a negative start with {:error, :unavailable}
        # once an :ok is recognised, the acc variable preserves the :ok state
        |> Enum.reduce({:error, :unavailable}, fn
          {:ok, :ok}, _acc -> :ok
          {:ok, {:error, _reason}}, acc -> acc
          {:exit, _reason}, acc -> acc
        end)
    end
  end

  @doc """
  Every key currently stored in the cluster, each one once, sorted.

  Hint: `:erpc.multicall(nodes, module, function, args, timeout)` runs the same
  call on many nodes in parallel and returns one `{:ok, result}` or
  `{:error, reason}` per node.  It never raises, which is what you want when
  talking to a cluster where a node might be missing.
  """
  @spec keys() :: {:ok, [key()]} | {:error, term()}
  def keys do
    # v1: collect every key currently stored in the cluster, each one once, sorted.
    case Membership.servers() do
      [] -> # if no servers were found, there is an error and also no keys to be found
        {:error, :no_servers}

      servers -> # every key is read out of every server and put in a flat list, dublicates are removed, list is sorted
        keys =
          servers
          |> :erpc.multicall(Server, :local_keys, [], KVStore.request_timeout()) # put keys in list for every server parallel
          |> Enum.flat_map(fn # flatten list
            {:ok, keys} when is_list(keys) -> keys
            _ -> []
          end)
          |> Enum.uniq() # remove dublicates (because each key is stored on multiple servers after v2)
          |> Enum.sort() # sort list

        {:ok, keys} # return tuple of :ok and list of all the keys
    end
  end

  @doc "The nodes that should hold `key`, most preferred first."
  @spec replicas(key()) :: [node()]
  def replicas(key), do: HashRing.preference_list(key, Membership.servers(), KVStore.rf())

  @doc "The live server nodes, as seen by this router."
  @spec servers() :: [node()]
  defdelegate servers(), to: Membership

  @doc "Per-node summary of the cluster; handy from a remote shell."
  @spec info() :: map()
  def info do
    nodes = Membership.servers()

    per_node =
      nodes
      |> :erpc.multicall(Server, :info, [], KVStore.request_timeout())
      |> Enum.zip(nodes)
      |> Map.new(fn
        {{:ok, info}, node} -> {node, info}
        {other, node} -> {node, other}
      end)

    %{router: node(), servers: nodes, replication_factor: KVStore.rf(), nodes: per_node}
  end
end
