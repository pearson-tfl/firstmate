# Task intake, dispatch and start

Read this before task intake, authoring a brief, dispatch, start, or adapter verification.
For a launch, add the selected tool reference and `references/common/model-and-effort.md` for either profile axis.
`AGENTS.md` sections 4, 7 and 11 retain authority, safety and lifecycle invariants; this reference owns preparation procedures.

## Resolution

Use the router's detection and safety sections for static crew and secondmate harness resolution and all explicit overrides.
`config/crew-dispatch.json` can override that static default for one crewmate or scout with concrete harness, model, and effort axes.
For a profile array, load `quota-array-dispatch` after establishing harness and provider facts here.
Run `bin/fm-dispatch-resolve.sh` directly on the written brief in the same turn, with no preflight.
On `clear`, pass its `profile:` line to `fm-spawn` unless you state a reason to override; `ambiguous`, `escalate`, `error` and off return to the ordinary intake selection.
`docs/configuration.md` "Typed dispatch resolution" owns that contract.

## Prepare the delivery

Read `bin/fm-project-mode.sh --help` to resolve the project's mode, merge posture and registered branch prefix.
Read `bin/fm-brief.sh --help`, `bin/fm-spawn.sh --help`, and `bin/fm-promote.sh --help` before the corresponding operation.
Pass the resolved mode to the brief and both mode and yolo to spawn or promotion.
Resolve the registered branch prefix with `bin/fm-project-mode.sh --branch-prefix <project>` and pass it to the brief, ship spawn and promotion; the default `fm/` needs no flag.
Pass a non-default base branch to both the ship/scout brief and spawn; promotion reads it from task metadata.
For a ship targeting Firstmate itself, pass the project directory to the brief and any captain-approved one-task upstream consent to the brief, spawn and promotion.
Those scripts' help owns exact flag syntax and compatibility.

Before filling the scaffold, read its authoring instructions in `bin/fm-brief.sh --help`.
Before launch, run the typed resolver above and finish profile selection, then confirm the worker is processing the instructions under the selected harness's trust contract.
`bin/fm-spawn.sh` owns the atomic backlog transition when enabled; persistent secondmates belong in the secondmate registry and runtime records instead of the backlog.

`../secondmate-provisioning/SKILL.md` owns inherited local material.
Its harness consequence is that a secondmate's workers receive literal `config/crew-harness` and `config/crew-dispatch.json`, while the primary-only `config/secondmate-harness` is never inherited because secondmates do not spawn secondmates.
A concrete crew value such as `codex` carries that runtime into the secondmate home.
Unset or `default` carries no concrete value, so its workers use that home's own or detected harness rather than the primary's effective crew harness.
The inherited dispatch file applies the same best-fit profiles there.

## Owners

`../../../bin/fm-spawn.sh` owns launch, autonomy, concrete flags, task-kind compatibility, and worker turn-end wiring.
Natural-language rules stay with firstmate, while scripts receive concrete axes.

`../../../bin/fm-busy-lib.sh` owns semantic busy trust.
Composer shapes, glyphs, placeholders, popups, rendered delivery signals, and the `empty` / `pending` / `pending-unproven` / `unknown` decision belong only to `../../../bin/fm-composer-lib.sh`.
Tool references record empirical knowledge for those executable owners.

## Adapter verification

For an approved new adapter check, use the spawn owner's raw-launch escape hatch only for a trivial supervised task.
Verify detection in `../../../bin/fm-harness.sh`, launch in `../../../bin/fm-spawn.sh`, busy state in `../../../bin/fm-busy-lib.sh`, shared composer behavior in `../../../bin/fm-composer-lib.sh`, lifecycle in `../../../bin/fm-control-lib.sh`, and tmux liveness in `../../../bin/backends/tmux.sh` when secondmate use is supported.
Also verify primary integration through `references/common/primary-hooks.md`, model discovery through `references/common/model-and-effort.md`, and one tool record.
A value remains unreachable until its executable owner, portable regression, applicable credentialed live guard, and verification record land together.
`../firstmate-coding-guidelines/SKILL.md` owns harness-dependent proof.
