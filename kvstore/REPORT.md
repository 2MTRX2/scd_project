# Project ExKV: Distributed Key-Value Store

| | |
|---|---|
| **Group Members** | Robin Saint-Ghislain, Dominic Dietrich, Janis Käser |
| **Course** | Systèmes concurrents et distribués |
| **University** | University of Fribourg |
| **Project Type** | Guided: Elixir Key-Value Store |
| **Date** | December 2026 |

---

<!-- TODO: Beantworte Fragen von 06 bei den Auslassungspunkten nach Kapitelnamen. -->
<!-- Ergänze Antworten zu den zusätzlichen Fragen aus den Kapiteln. -->

### Overview of what we did
...


### Placement
...

- **Why is the obvious** *hash(key) mod n* **placement flawed?** <!-- 1.2 -->
    ...
- **Why not** *:erlang.phash2({key, node})***?** <!-- 1.3, 3.1 -->
    ...


### Replication
...

- **Where does a write go?** <!-- 1.4, 4.3 -->
    ...
- **Where does a read go?** <!-- 1.4, 4.3 -->
    ...
- **What if a replica does not answer?** <!-- 4.3 -->
    ...
- **Why does** *Router.keys/0* **need** *Enum.uniq/1* **?** <!-- 3.5, 4.2 -->
    ...


### Reconfiguration
...

- **Why does** *Rebalance.run/2* **pick the first alive node of** *old_pref* **as** *owner*, **and why is it guaranteed to exist?** <!-- 5.4 -->
    ...
- **Why must we copy before we delete and batch entries per target node?** <!-- 1.5, 5.5 -->
    ...
- **Why is there a deadlock?** <!-- 5.6 -->
    ...
- **How does graceful departure work?** <!-- 5.7 -->
    ...

### The quiescence assumption
...

- **Why do clients not write during cluster changes, but they can read?** <!-- 1.5, 5.9 -->

### Measurements
...

- **Do the replica writes happen one after another?** <!-- 4.3 -->
    ... <!-- 4.3 -->

### Known limitations
...

- **What did we use AI assistants for?**
    ...