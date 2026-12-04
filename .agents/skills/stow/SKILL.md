---
name: stow
description: >-
  Sweep the session for uncaptured durable knowledge and unfiled or wrong open work records, and curate startup memory.
  Use when the captain invokes /stow (e.g. "/stow", "stow what you've learned"), before a session reset or context compaction, or periodically to keep operational memory current.
user-invocable: true
metadata:
  internal: true
---

# stow

For the complete contract on an over-budget result, one-time migration, offload, or any checklist miss, read [the full reference](reference.md).
For the required pass and its order, follow [Required startup-memory pass](reference.md#required-startup-memory-pass); this checklist points into that unchanged procedure.
For homes with dated learnings entries, read the applicable [clock and marker rules](reference.md#memory-tiers-and-entry-markers), [optional pass horizon](reference.md#optional-pass-horizon-configstow-pass-horizon), and [required-pass steps](reference.md#required-startup-memory-pass).
For an unmarked-entry migration, read [One-time migration of unmarked entries](reference.md#one-time-migration-of-unmarked-entries).

## Required startup-memory pass

Every `/stow` invocation performs this complete pass, even when the session contains no new finding:

1. Run `bin/fm-startup-memory-budget.sh report` before considering a write.
   Record its effective budget and each file's estimated-token total.

For budget errors and accounting scope, follow [Required startup-memory pass, step 1](reference.md#required-startup-memory-pass).

2. Read every current memory file completely: `data/captain.md`, `data/captain-shared.md`, and `data/learnings.md`.

For memory layering, file ownership, and read-only constraints, follow [Required startup-memory pass, step 2](reference.md#required-startup-memory-pass).

3. Build one whole-file retention plan before editing, ordered by likelihood of informing a future session.

For retention priorities, follow [Required startup-memory pass, step 3](reference.md#required-startup-memory-pass).

4. Reinforce and stamp.

For reinforcement evidence and stamping, follow [Required startup-memory pass, step 4](reference.md#required-startup-memory-pass) and [Memory tiers and entry markers](reference.md#memory-tiers-and-entry-markers).

5. Evaluate every dated entry in each editable memory file against its tier clock.

For dated-entry evaluation, follow [Required startup-memory pass, step 5](reference.md#required-startup-memory-pass) and [Optional pass horizon](reference.md#optional-pass-horizon-configstow-pass-horizon).

6. Consolidate every editable memory file as needed, not only the file apparently related to a new finding.

For consolidation and declared-tier removal guards, follow [Required startup-memory pass, step 6](reference.md#required-startup-memory-pass); for archival, follow [The cold tier](reference.md#the-cold-tier-datamemory-archivemd).

When the total is still over budget after decay and consolidation, follow [Required startup-memory pass, step 7](reference.md#required-startup-memory-pass) and [Over-budget offload to JIT-loaded owners](reference.md#over-budget-offload-to-jit-loaded-owners).

8. Run `bin/fm-startup-memory-budget.sh report` again after the complete pass.

For the final budget result and any required decision or ownership routing, follow [Required startup-memory pass, step 8](reference.md#required-startup-memory-pass).

## Knowledge sweep and routing

For the knowledge sweep, destinations, and inspect-then-update, follow [Knowledge sweep and routing](reference.md#knowledge-sweep-and-routing).
For a finding that would need a skill destination, read [Scope exclusion: no skill storage by the pass](reference.md#scope-exclusion-no-skill-storage-by-the-pass).

## Open-record persistence

For open work held in this session, follow [Open-record persistence](reference.md#open-record-persistence).

## Completion receipt

For a primary home's cascade or a secondmate's reply to a cascaded request, follow [Automatic cascade to secondmates](reference.md#automatic-cascade-to-secondmates).
For the receipt's facts, action verbs, and reset-safe claim, follow [Completion receipt](reference.md#completion-receipt).
