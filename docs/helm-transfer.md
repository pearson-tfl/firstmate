# Receipt-managed primary transfer

`bin/fm-helm-transfer.sh` owns an opt-in Claude primary's admission and reversible tmux-to-native-Orca transfer.
It does not select a worker startup policy, change an Orca global command override, or authorize a live-home move.
Unmanaged homes retain the existing `fm-lock.sh` and SessionStart behavior.
An existing legacy claim is never displaced by a cold `run`.

## Operator commands

Run from a separate operator process, not inside the outgoing coordinator.
Supply an explicit absolute home with `FM_HOME` or `--home`; there is no code-root fallback.
Use a private scratch home/socket for rehearsal, with operator-coordinated access to the bot's existing Home Chat.
Handoffs land in firstmate's Home Chat, not a newly created sidebar chat.
Do not repin, stop, or send a scratch admission request to an existing live Home provider; coordinate its safe availability with the current holder first.

```sh
FM_HOME=/absolute/scratch-home bin/fm-helm-transfer.sh forward \
  --socket /absolute/private-tmux.sock --pane %0 \
  --bot firstmate --prompt-file /absolute/scratch-handoff.md
FM_HOME=/absolute/scratch-home bin/fm-helm-transfer.sh rollback
env -u FM_HOME -u FM_LOCK_HOLDER -u FM_LOCK_RECEIPT \
  bin/fm-helm-transfer.sh status --home /absolute/scratch-home
```

## Visibility prerequisite

A transition first checks kernel arguments and environment visibility for every live process whose effective UID is the home owner's.
Zombies, and on macOS a process the kernel flags as exiting (`P_WEXIT`), cannot act and are skipped; executable names and worker markers never exempt a process.
Transient unreadable observations are retried for a bounded interval against the same PID and fresh birth identity.
A persistent unreadable process refuses before bot-slot, journal, helm, pane or claim mutations, naming the PID in its diagnostic.
On Linux, a persistent unreadable process that root code provably created - the user manager PID 1 names for `user@UID.service`, its PAM helper, or a child of a live root-owned parent other than PID 1 - is skipped instead; `bin/fm_helm_process.py` owns that proof and its residual risks.
On macOS the kernel hides Apple binaries' environments, so such a process counts as a home consumer only when its live parent chain reaches a recorded seat root or a home-bound process, or it sits in the recorded seat session; otherwise it counts outside.
A readable home-bound process outside the attributed seat and operator trees refuses rather than being ignored or killed.
The read-only `visibility` action reports the actual effective-UID and OS scope; it does not grant admission.
Read-only observers select their resource with `--home` and must not inherit coordinator `FM_HOME`, holder or receipt.

Forward first checks that this caller can send a handoff: a live Orca sender terminal must exist, and a dispatched worker must not be the sender.
It refuses before fencing, stopping the original seat, or moving the bot pin when that check fails.
Forward then captures the exact original process generation, trusted conversation, tmux server/pane, argv and working directory.
Of the original environment it journals only the allow-list `RESUME_ENV` in `bin/fm_helm_transfer.py` owns.
For a managed original, its recorded identity must match a live birth-bound actor inside that pane, its exact claim, home environment and adopted conversation.
A descendant inheriting the same executable name is not a second coordinator; names alone never replace those identity checks.
It fences the home under the existing `.main-launch-guard`, sets helm to none, ends the bound pane session and requires a clear home census before conditional release through `fm-lock.sh`.
Detached or escaped consumers outside that session block completion; the controller does not chase them.
Unknown consumers or PID reuse refuse release; no generic `pkill` or global tmux shutdown occurs.
The original pane is bound by kernel PID/birth, SID and PGIDs to the exact receipt and pane id.
It receives TERM by PGID, a flush grace, then KILL for surviving groups, repeating over that SID until no members remain.
The tmux server and other panes are never signalled. STOP is not an outgoing tmux strategy: tmux resumes stopped pane children.
The subsequent strict home census refuses any outside or `setsid`-escaped consumer without chasing it; release occurs only after that census is clear.
The exception is an escaped Apple binary whose seat parent has died: macOS hides its environment and nothing places it, so it counts outside.
Bot-tree stops instead repeatedly discover descendants and verify kernel-stopped state until the birth-bound tree is quiescent, then end it.
Every handled bot-tree retirement failure retains the claim and resumes only surviving birth-verified identities observed running before freeze; pre-stopped and replacement actors are never resumed.
This cleanup also covers journal, identity/read and signal refusals after quiescence, not just freeze or census failure.
If cleanup itself cannot verify/resume an actor, the refusal names it alongside the original failure.
The original pane is retained for reverse.
The native bootstrap reserves its own new receipt but cannot exec Claude until the operator correlates its real SDK session with the existing Home Chat, the exact generation-bearing handoff body and returned message id, and grants that bootstrap generation.
The handoff uses a stable subject; its private body and retained routing binding carry the transfer generation, not a random chat title.
Exactly one existing open Home Chat is required before any outgoing mutation; the controller never creates one.
A published owner record is discovery, not completion of the producer's fenced transaction.
Operator transitions wait up to five seconds for that common fence, then revalidate controller, generation, live kernel identity and exact claim before granting; persistent contention refuses without bypassing the fence.
Cold launch admission remains nonblocking.
SessionStart's documented JSON stdin supplies the native `session_id`/`hook_event_name`; the admitted kernel/ancestry and receipt bind that event to its producer.
The sole `fm-lock.sh` writer publishes that journaled conversation, retaining the receipt, without manufacturing undocumented native identity environment variables.
A bare acquire, copied same-holder receipt outside the admitted ancestry, and ordinary native acquire before SessionStart cannot take ownership.

Reverse revokes any older controller, stops the exact incoming generation, conditionally releases its claim, restores the saved pin/helm configuration and resumes the original conversation in its original pane.
The resumed seat starts from the tmux server environment plus the journaled allow-list, so a variable exported only into the original seat is not restored.
The resumed process and receipt are fresh; neither an old PID nor an old receipt is fabricated as restored.
A repeated completed reverse leaves a live restored seat alone, including a seat that has since advanced its conversation.
No ordinary Chat-card closure is claimed: the retired provider tree is stopped and its retained routing binding prevents later retries from following a restored pin.

## Recovery and durable records

The home owns a private, mode-0700 `state/.helm` journal.
It never records the inherited seat environment, but it still holds receipts and tokens and must not be attached to an issue or committed as public evidence.
Only the existing `fm-lock.sh` writes operational lock/session/receipt sidecars.
The planned receipt is durable before reservation and is minted under that writer's existing mutex.
For a managed home's claim mutex only, a kernel-proven zombie publisher is dead even while `kill -0` succeeds; stopped or unreadable holders remain conservative.
The existing mutex API performs retirement; the transfer controller never deletes a claim mutex or fabricates a writer identity.
A native SID-adoption intent is durable before sidecar publication, so reverse distinguishes an interrupted native publication from an unrelated claim.

Use the same one-command reverse after an incoming bootstrap dies before exec, during native adoption, after a send reply is lost, or after Orca rejects the send outright.
A definite rejection is an Orca error code with no message id, no exact generation handoff in the observed Home mailbox and no incoming owner or pending bootstrap; reverse treats that as not sent and restores the original seat.
An ambiguous send is never retried as a fresh send.
Exactly one durable Home handoff with the complete journaled generation-bearing body, correlated with the exact bootstrap session, can resolve a lost response using its observed message id.
A returned message id must match that durable mail; unrelated or duplicate handoffs cannot resolve the outcome.
A full bounded mailbox result cannot prove absence and therefore cannot establish a definite rejection.
Existing new-Chat journals retain their original nonce-Chat recovery protocol.
If correlation, process identity, sidecars or consumers remain ambiguous, the command refuses and retains the fence rather than guessing or starting another coordinator.

A distinct new native Chat may retire a completely dead, fully adopted bot epoch and receive a fresh receipt.
It may not displace a live root or detached consumer, or reactivate the same retired Chat ID.
Native rotation observers must carry their explicit read/report target without inheriting coordinator `FM_HOME`, holder or receipt; Agent-Harness-Reconfig's native self-rotation waiter supplies that boundary.
This preserves the original tmux reverse endpoint across bot rotations.

## Caller and deployment boundary

The native launch caller is Agent-Harness-Reconfig's tracked `ops/firstmate-orca-bot/claude-launch.sh` plus `managed-route.py`.
Deploy those committed sources together through the normal checkout deployment; never redirect a global Orca override to a disposable worktree.
The bridge resolves owned routing metadata before legacy PID handling, preserves an explicitly pinned account or the SDK-selected account, and delegates to this fork entry.
A retained `.helm-chat-bindings.json` in the bot folder wins over the mutable pin.
After a completed reverse, Home may be reused for a fresh generation of the same home and code root; the binding retains retired generation subjects, and a provider carrying a retired subject cannot follow the new generation.
Rebinding Home to a different home or code root refuses rather than silently redirecting an existing chat.
Routing metadata is not permission: the fork still checks the exact kernel generation, ancestry, SDK descriptor, transaction phase, inode/device, receipt and trusted conversation.
A retired binding, missing fork entry, malformed namespace or incompatible runtime refuses instead of using legacy admission.
The bridge does not change how an unrelated unmanaged Claude seat starts.

Native exec merges generation-specific admission hooks into existing CLI settings, preserving other settings and launch arguments.
Managed hook entries are regenerated unconditionally, preserving unrelated caller hooks but replacing owned entries with synchronous, unfiltered policy.
Their commands bind the admission generation, so an earlier settings source's identical handler cannot deduplicate away the new guard.
Managed launch refuses explicit `disableAllHooks` and requires Claude Code 2.x at least 2.1.333; rerun the native guard on runtime/SDK upgrades.
SessionStart exit 2 alone is nonblocking: separate `UserPromptSubmit`, `PreToolUse` and `PreSkillShellCommand` guards use `onFailure: block`.
The vendor [hook contract](https://code.claude.com/docs/en/hooks#block-the-action-when-a-hook-fails) owns those semantics; supported deployment must permit these command hooks.
Existing account, permission and plugin configuration remains the caller's responsibility, not a policy invented by this controller.
Legacy launchers that do not speak managed admission refuse rather than silently replacing a managed epoch.

## Verification scope

```sh
bin/fm-test-run.sh tests/fm-helm-transfer.test.sh
```

The portable suite uses real disposable processes and a private tmux server, with a synthetic Claude protocol executable and an Orca adapter at the external CLI seam.
Its declared CLI version and emitted hook JSON are fixture data, not vendor evidence or fabricated production grants.
The real private-tmux checks exercise an actively forking child, an untouched other pane/server, a synthetic TERM-flushed session file, and a `setsid` escapee retained for strict-census refusal.
Synthetic flush evidence is not proof of the installed Claude build's conversation-file behavior; that remains a post-deployment native check.
Positive receipt state is created by the product's public commands, not by writing permission/owner fixtures.
It covers receipt preservation, foreign same-holder refusal, legacy refusal compatibility, the real SessionStart seam, Home Chat forward/reverse and reuse, retired Home generation refusal, dead-bot epoch retirement, idempotent reverse after context progression, lost accepted replies, exact message-id correlation, unrelated or duplicate mail refusal, definite send rejection reverse, pre-stop sender/handoff refusal, and kill windows around receipt/SID publication.
These are portable protocol results only.
Where the shared Linux host has protected same-effective-UID processes, portable positives may run in a fresh scratch PID namespace with its own procfs:

```sh
unshare --user --map-root-user --pid --fork --mount-proc -- \
  bash bin/fm-test-run.sh tests/fm-helm-transfer.test.sh
```

That evidence covers only the reported namespace and private scratch homes, never visibility or native operation on the host.
A missing namespace capability or a persistently unreadable in-scope process is a reported limitation, not a skipped consumer or a positive result.
Native Claude/Orca normal/crash peer round trips and rendered Chat verification remain a separate post-deployment guard, as recorded in [runtime verification](verification/runtime-backends.md#receipt-managed-primary-transfer).
No portable result authorizes a live-home handover.
