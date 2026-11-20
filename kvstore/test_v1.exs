# v1:
# Additional test document for 3.4 of Version 1:
# AI was used to get an idea how this document should look like.
# This document calls the fcts implemented in router, but since they call the other implemented fcts, the whole Version 1 is tested.

# to execute, enter in terminal: mix run test_v1.exs
# this doc can also be used to test clusters by opening multiple terminals and using this doc in 1 terminal as router

alias KVStore.Router

# store new keys via the router
IO.puts("Test: Store keys")
IO.inspect(Router.put("user:1", "User 1"), label: "put user:1")
IO.inspect(Router.put("user:2", "User 2"), label: "put user:2")

# read the stored keys via the router
IO.puts("\nTest: Read keys")
IO.inspect(Router.get("user:1"), label: "get user:1")
IO.inspect(Router.get("user:2"), label: "get user:2")
IO.inspect(Router.get("unknown"), label: "get unknown (should produce :not_found)")

# list all keys via the router
IO.puts("\nTest: List all keys (router.keys())")
IO.inspect(Router.keys(), label: "keys")

# delete all keys via the router
IO.puts("\nTest: Delete all keys and list them again to check")
IO.inspect(Router.delete("user:1"), label: "delete user:1")
IO.inspect(Router.get("user:1"), label: "get user:1 after delete")
IO.inspect(Router.keys(), label: "keys nach delete")
# end v1
