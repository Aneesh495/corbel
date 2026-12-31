# Finite State Transducer (FST) Theory and Algorithms

Corbel uses minimal acyclic finite-state transducers (FST) to represent segment term dictionaries. An FST maps input byte sequences (strings) to numerical outputs (file offsets into postings lists) while sharing both common prefixes and common suffixes.

---

## 1. Algorithmic Background

Traditional prefix tries only share leading prefixes ($O(N)$ state explosion for dictionary terms). Directed Acyclic Word Graphs (DAWG) and minimal FSTs (Daciuk et al., 2000) identify and merge equivalent right languages (suffixes), producing a minimal deterministic automaton.

### Key Characteristics in Corbel:
- **Input Alphabet**: Bytes ($\Sigma = [0..255]$).
- **Outputs**: Integer monoid $(\mathbb{N}_0, +, 0)$ where outputs are distributed along transitions and accumulated along paths.
- **Ordered Construction**: Terms must be presented to `FstBuilder` in strict lexicographical order.

---

## 2. Online Minimal Automata Compilation

The compilation algorithm uses a frontier stack (`_frontier`) representing unfinalized states for the current prefix, and a state registry (`_dedupCache`) mapping state signatures to canonical states.

```
Input: "car", output=20
Input: "cars", output=35
Input: "cat", output=10
```

When inserting string $W_{k+1}$ after $W_k$:
1. Compute the longest common prefix (LCP) between $W_k$ and $W_{k+1}$.
2. Freeze states on the frontier beyond the LCP, from right to left (deepest to shallowest).
3. For each frozen state, query the dedup cache:
   - If an identical state exists (same transitions, targets, outputs, and finality), point the incoming transition to the existing canonical state.
   - Otherwise, insert the new state into the cache.
4. Push new mutable states onto the frontier for characters in $W_{k+1}$ beyond the LCP.
5. Distribute outputs along transitions.

---

## 3. Levenshtein Automata Intersection

For fuzzy search queries within edit distance $K \in \{1, 2\}$, Corbel intersects the FST with a parametric Levenshtein automaton:

1. Rather than checking Levenshtein distance against every term sequentially ($O(N \cdot L)$), Corbel traverses the FST graph directly.
2. At each FST node, a dynamic programming vector representing edit distances for the search target is maintained.
3. If the minimum edit distance across all columns exceeds $K$, the entire subtree is pruned ($O(1)$ branch cutoff).
4. When a final state is reached with distance $\le K$, the accumulated term string and postings offset are emitted.

Pruning is exact for the bounded edit-distance recurrence; actual elapsed cost depends on term lengths, reachable branches and query limits. The implementation does not establish a universal latency bound.

## 4. Weighted prefix conservation

Each term's value is the sum of its traversed arc outputs and its final state's output. For an existing common-prefix arc of weight a and the new term's remaining value b, replace the arc with min(a,b), add a-min(a,b) to existing accepting suffixes, and carry forward b-min(a,b). The existing path total is unchanged because every accepting suffix crosses either its final output or exactly one adjusted outgoing arc. The new path's assigned prefix plus its remaining value is unchanged by subtraction. Continue through **every** common-prefix arc, even if the new residual becomes zero; a later existing arc can still carry positive weight.

For example, after aa=10 and ab=20, inserting aba=10 must reduce the shared b arc's residual to zero and preserve ab=20 in its final output. Breaking after the shared a arc has exhausted the new residual incorrectly gives aba=20. The literal-map test enumerates 243 dictionaries across five keys with three nonnegative weights, checks exact lookup and prefix results, and round-trips serialization. The empty key is a valid dictionary entry; a separate hasLast state enforces strict ordering for empty and nonempty keys alike. Negative values are rejected because the documented monoid is nonnegative; completed builders return their same canonical root and cannot be mutated by adding further terms.

The frontier is mutable only before freeze; equivalent frozen states are interned using their transitions, outputs and canonical target identities. This is a source-level dictionary invariant rather than a claim of a bounded LRU cache or measured performance.

## 5. Persisted dictionary structure

The on-disk record is a count followed by one record per state: final flag, final output, arc count, then sorted byte labels, nonnegative arc weights and target state indices. The root is state 0. All integers use canonical unsigned base-128 groups; counts and state indices fit 32 bits, native nonnegative output weights fit 63 bits. A valid builder dictionary can share a successor between multiple arcs.

The reader validates a positive count against remaining bytes before allocating, arc counts against the byte alphabet and remaining record, distinct increasing labels, valid final flags and targets. It then uses a rooted topological walk: compute each incoming-edge count, enqueue root only, and enqueue each successor when its incoming count reaches zero. Every reachable acyclic state must be consumed exactly once; an incoming arc to root, a cycle or an unreachable state is rejected. Inductively the maximum path output to a successor is the maximum over its already processed parents, so checking every arc plus each final output detects native integer overflow before publishing the root. Extra validation takes O(V+E) logical work and O(V+E) storage in addition to the decoded states; no recursion is needed for validation. This is a structural local file-format contract, not a general integrity/authentication guarantee.

The tiny invalid-record tests check malformed counts, flags, duplicate/unordered labels, truncated records, invalid target IDs, cycles and unreachable states. A valid DAG with a shared leaf preserves exact weights, serializes to the same bytes, and leaves the following stream byte unread.

## 6. Iterative traversal of deep valid terms

Dictionary lookup already advances iteratively per byte. Serialization and unbounded prefix/predicate enumeration now keep explicit stacks rather than one language call frame per byte. Serialization visits each state by identity in the same root-first, ascending-label preorder, preserving canonical builder wire bytes. A shared suffix is written only once. Enumeration separately tracks each term's path: using a visited-state set there would lose valid distinct prefixes and their accumulated weights. The frame emits a final term before descending into children, then resumes at its next sorted arc. It removes the last byte on return, preserving order and accumulated output. Stack depth is O(L) for a length-L path, aside from output storage and the serialized graph registry; it does not depend on interpreter recursion limits. The fuzzy edit-distance traversal uses an analogous explicit frame, described below.


## 7. Iterative Unicode fuzzy traversal

A fuzzy frame carries the current state, accumulated output, completed scalar depth, first column of the edit band, immutable row, UTF-8 continuation count and the offset of the current scalar's first byte. On arrival at a final state, check the final edit cost and emit before visiting children. Each frame advances its own sorted arc cursor. A continuation reuses the parent's edit row; completing a scalar creates the next band and descends only if the minimum is within the edit threshold. On branch rejection or frame completion, remove the corresponding path byte. Thus the path, prefix cost and UTF-8 state match the recursive recurrence at every frame, including when a shared suffix must be visited from different prefixes. No visited-state shortcut is valid for fuzzy paths with different edit histories or weights.

For L byte depth and K edits, the explicit stack stores at most L+1 frames. Each completed scalar retains at most 2K+1 dynamic-programming cells (clipped to the target length), and continuation frames reuse that row. Live space is O(L + L*K), excluding output and the target. Work remains proportional to visited arcs and the live band; this removes dependence on language stack depth, not the possible combinatorial cost of a broad query.

Native tests compare distance, scalar count, lexical result order and exact weights against a literal matrix oracle on small Unicode dictionaries. A constructed 20,000-byte prefix followed by multibyte scalars tests exact, substitution, insertion and deletion distances, rejected far terms, and persisted replay without constructing a quadratic oracle at that length.
