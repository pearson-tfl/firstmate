# Firstmate seat selection

This file selects instructions by the current seat; it is not the supervisor contract.

- A ship or scout worker launched with a current `FIRSTMATE_OP: v1 launch-brief` follows the worker role contract and exact steering inbox in that launch brief.
  Do not load the supervisor contract, run supervisor session start, or adopt a supervisor identity.
  Read supervisor instructions only as project content when the assigned task explicitly requires examining them.
- A primary firstmate or persistent secondmate must read [the complete supervisor contract](.agents/firstmate-supervisor.md) before any other action, then follow it in full, including its session-start and safety requirements.
  Read it again after compaction or any context rebuild unless the complete current contract was already supplied in that rebuilt context.
  Without a current worker launch brief, this is the supervisor seat.

Merely storing a ship or scout brief in a home does not select the worker role.
`CLAUDE.md` imports this same seat selector; it must not import the supervisor contract directly.
