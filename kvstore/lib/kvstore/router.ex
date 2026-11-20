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
      [primary | _] -> Server.put(primary, key, value) # put key,value in server that should contain it (in v2: put in N servers)
    end
    # end v1
    # TODO (version 2): send it to all N replicas.
  end

  @doc "Reads `key`."
  @spec get(key()) :: {:ok, value()} | {:error, :not_found | term()}
  def get(key) do
    # v1: read from the node responsible for the key.
    case replicas(key) do # replicas(key) = preference list of key
      [] -> {:error, :no_servers} # no server contains key
      [primary | _] -> Server.get(primary, key) # get key's value from first server that contains it
    end
    # end v1
    # TODO (version 2): if that node does not answer, try the next replica.
  end

  @doc "Removes `key`.  Succeeds whether or not the key existed."
  @spec delete(key()) :: :ok | {:error, term()}
  def delete(key) do
    # v1: remove key from server.
    case replicas(key) do # replicas(key) = preference list of key
      [] -> {:error, :no_servers} # no server contains key
      [primary | _] -> Server.delete(primary, key) # delete key in server that contains it
    end
    # end v1
    # TODO v2: delete key in all N servers that contain it (like put/2.)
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
    # end v1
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
