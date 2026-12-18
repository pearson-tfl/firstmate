# Runtime backend verification

Audience: maintainer verification.

This record contains reusable version-scoped evidence for active runtime guarantees.
The backend guides own current setup, safety boundaries, and limitations.
Exact task chronology, branch names, temporary homes, local paths, process ids, thread ids, and delivery transcripts remain in private reports or PR evidence.

## Orca standalone Enter

Verified on 2026-12-11 on macOS arm64 with Orca 1.4.305, against a newly created scratch shell terminal.
The check typed a shell command without submitting it, sent one adapter Enter, verified its marker, and closed the terminal.
These are the commands, with the repository path, writable proof directory, and newly created terminal handle parameterized as `$repo`, `$proof_dir`, and `$scratch_terminal`:

```sh
orca terminal create --worktree "path:$repo" --title ahrorcaenter-7132-proof --json
# Set scratch_terminal to result.terminal.handle from the create response.
orca terminal read --terminal "$scratch_terminal" --screen --json
orca terminal send --terminal "$scratch_terminal" --text "printf 'ahrorcaenter-enter-ok\\n' > $proof_dir/live-enter.marker" --json
bash -c '. "$1/bin/backends/orca.sh"; fm_backend_orca_send_key "$2" Enter' _ "$repo" "$scratch_terminal"
printf 'live backend Enter exit=%s\n' "$?"
sleep 1
test -f "$proof_dir/live-enter.marker"
printf 'marker exit=%s\n' "$?"
orca terminal read --terminal "$scratch_terminal" --screen --json
orca terminal close --terminal "$scratch_terminal" --json
printf 'close exit=%s\n' "$?"
```

```text
live backend Enter exit=0
marker exit=0
close exit=0
```

The scratch terminal was closed after the check; no agent terminal received input.
`tests/fm-backend-orca.test.sh` pins the raw CR mapping without `--enter`, and `tests/fm-spawn-orca-worktree.test.sh` requires a nonzero Orca key-send failure's JSON error message on spawn stderr.
The [Orca backend guide](../orca-backend.md#setup) owns the current key-delivery behavior.

## Orca agy stop-scope composer with background tasks

Verified read-only on 2026-12-12 on macOS arm64 with Orca 1.4.308 and agy 1.5.30.
A real idle seat rendered its empty `>` composer between full-width rules, then a background watcher panel bounded by another rule below it.
The stop-scope classifier returned `empty` while that task remained running; no input, interrupt, or relaunch was sent.
The stop-scope policy is owned by `fm_composer_stop_scope` in `bin/fm-composer-lib.sh`.
Refresh this live check against an authorized agy terminal showing that layout, with `$repo` naming the checkout under test and `$terminal` its Orca handle:

```sh
bash -c '. "$1/bin/backends/orca.sh"; FM_COMPOSER_HARNESS=agy FM_COMPOSER_STOP_STEP=1 fm_backend_orca_composer_state "$2"; printf "\\n"' _ "$repo" "$terminal"
```

```text
empty
```

`bash bin/fm-test-run.sh tests/fm-composer-lib.test.sh` refreshes the portable regression using the full viewport and composer/footer fixtures, including styled drafts with nested glyphs or boxes, ambiguous pasted rules, unproved task panels, unsafe empty-extraction refusal, missing prompt proof, cursor and cursorless profiles, locale independence, and unchanged non-agy scopes.
The opt-in agy harness-signal guard also passed on 2026-12-12 on macOS arm64 with agy 1.5.30 and tmux 3.7b in its own disposable session.
It kept a real background shell task alive while checking empty, typed, and cleared stop-scope composer states and extraction, without touching any standing seat.
Refresh that version-reporting vendor drift check with:

```sh
FM_AGY_SIGNALS_LIVE=1 bash bin/fm-test-run.sh tests/fm-agy-signals-live-e2e.test.sh
```

```text
# agy version=1.5.30
ok - agy 1.5.30: real running background panel preserves empty/pending/cleared stop-scope composer and extraction
FM_TEST_SUMMARY total=1 failed=0 skipped_gate=0 duration_ms=68916
```

The [agy verification record](agy.md#refreshing-this-record) owns the guard's remaining adapter checks.

## Orca unlisted local-agent doorbell

Verified on 2026-12-18 on Linux x86_64 (kernel 7.0.0-48-generic, Bash 5.3.9) against real installed primary harnesses (`agy 1.6.0`, `claude 2.1.352 (Claude Code)`, `codex-cli 0.177.4`, `pi 1.6.1`) and real paired Orca `1.4.305` (2026-12-17).
No standing seat or other home's terminal received input.

Token-free live handle guard (`bash bin/fm-test-run.sh tests/fm-orca-doorbell-live-e2e.test.sh`) ran against every installed primary harness with no prompts submitted, recording exact spawned PIDs and verifying termination:

```text
ok - agy 1.6.0 unlisted Orca doorbell handle guard accepts live, refuses SIGSTOP, and refuses real agy acp (no prompt submitted)
ok - claude 2.1.352 (Claude Code) unlisted Orca doorbell handle guard accepts live, refuses SIGSTOP (no prompt submitted)
ok - codex codex-cli 0.177.4 unlisted Orca doorbell handle guard accepts live, refuses SIGSTOP, and refuses real codex app-server (no prompt submitted)
ok - pi 1.6.1 unlisted Orca doorbell handle guard accepts live, refuses SIGSTOP (no prompt submitted)
```

End-to-end real-Orca delivery was also proven on 2026-12-17 against real paired Orca `1.4.305` and real `agy 1.6.0` in a disposable scratch terminal opened and closed to `exited`, blinding only `orca agent list` to `none` while keeping real `terminal show`, `terminal list`, `terminal send --enter`, kernel `/proc`, and real `agy 1.6.0` live (bare shell, real `agy acp`, and `SIGSTOP`'d real `agy` each returned `rc=3`, while live unlisted `agy` accepted `rc=0`, executed the stored inbox record, and moved it into `handled/`; that paired-Orca harness is not committed because `orca repo` has no remove command for a standalone scratch repo without a disposable `orca serve` daemon).

Refresh the token-free real-harness guard on any host with tmux and installed harnesses via:

```sh
bash bin/fm-test-run.sh tests/fm-orca-doorbell-live-e2e.test.sh
```

Portable coverage lives in `tests/fm-backend-orca.test.sh` (`test_orca_doorbell_unlisted_local_live_agent_fallback`) and `tests/fm-pending-reply.test.sh` (`test_unhandled_local_inbox_blocks_seen0_fabricated_completion`).

## Orca agy secondmate recovery

Verified on 2026-12-11 on macOS arm64 with Orca 1.4.304 and agy 1.5.29, using Gemini 4 Neon low in two disposable Firstmate homes.
A scratch secondmate launched through `fm-spawn.sh --secondmate --backend orca` ran its own `fm-secondmate-report.sh` without a permission prompt and returned exit status 0.
After `fm-control.sh agy-proof exit`, the real liveness probe returned `state=missing status=relaunchable kill=0`.
The scratch parent's checkpoint recovered it without a manual spawn:

```sh
export FM_HOME="$scratch_parent" && "$scratch_parent/bin/fm-watch-checkpoint.sh" --seconds 300
```

```text
check: secondmate agy-proof auto-relaunched after recorded endpoint confidently missing (backend=orca)
```

The replacement had a new terminal handle and spawn generation, with a completed `relaunched` ledger entry.
Refresh only in authorized scratch homes; the checkpoint is an operational command, not an unattended live-seat fault injector.
`tests/fm-secondmate-liveness.test.sh` and `tests/fm-wake-queue.test.sh` cover the eligibility gate, absence-proof refusal, unavailable-recovery alerts, deduplication across reasons and drains, and healthy-only rearming.
This changes recovery eligibility, not the backend's existing process classifier; no native agy session-resume or restored-pane matching is claimed.
The [agy verification record](agy.md) owns the existing harness-signal guards.

## Secondmate recovery alert transport

Recovery-unavailable alerts go to the supervising home's durable wake queue only, once per episode; neither the alert nor the watcher or bootstrap pass sends them to `bot:firstmate`.
Refresh the portable routing, stop, grouping, and rearming checks, and the shared sender's own retry and receipt-replay checks, with:

```sh
bash bin/fm-test-run.sh tests/fm-secondmate-liveness.test.sh tests/fm-wake-queue.test.sh
```

Verified on 2026-12-15 on Ubuntu 26.04.1 with Bash 5.3.9; that portable run includes:

```text
ok - shared sender preserves an uncertain receipt even when main notification fails
ok - recovery failure reaches main once per episode and never bot:firstmate
ok - one unreachable machine groups seats in one main alert, late seats stay silent, positive contact rearms
```

The [liveness library](../../bin/fm-secondmate-liveness-lib.sh) owns recovery episode grouping and routing; the [shared bot sender](../../bin/fm-bot-alert-lib.sh) owns handoff transport and durable retry receipts for any caller that genuinely needs John.
No harness classifier or remote lifecycle behavior changed.

## Secondmate watcher busy gate

Verified on Linux on 2026-12-11 with Claude Code 2.1.345 in Ubuntu 24.04, Bash 5.2.21 and a private tmux server.
The prompt-submitting guard keeps one real foreground condition-monitor turn open until the external test releases it, reads the seat's own semantic busy verdict past the no-beat horizon, then observes the same generation become idle through the real Stop hook.
The child never publishes a watcher beat.
The production-sized check used:

```sh
FM_SECONDMATE_WATCHER_LIVE=1 bash bin/fm-test-run.sh tests/fm-secondmate-watcher-busy-live-e2e.test.sh
```

```text
# after 305s: busy-lib=busy claude-hook, queued checks=0, child beacon=absent
ok - 2.1.345 (Claude Code): 305s real busy turn without a watcher beat raises no alarm (grace=300s)
check: secondmate watcher unhealthy: mate=livebeat no fresh beat for 307s; inspect and repair its supervision
ok - 2.1.345 (Claude Code): real idle with no watcher raises one durable alarm
```
The same validation container refreshed the existing installed-harness wiring guard:

```sh
FM_SECONDMATE_BUSY_LIVE=1 bash bin/fm-test-run.sh tests/fm-secondmate-busy-contract-live-e2e.test.sh
```

```text
# checked 1 harness(es); absent: opencode pi pi-signed omp grok codex
ok - secondmate busy contract live guard checked every installed harness
```

Claude was the only installed harness in this Ubuntu validation container; host-installed Pi and omp were not present there.
The condition-monitor guard verifies Claude only; no new live claim is made for other harnesses or backends.
The existing semantic-source trust and backend classifiers are unchanged.
[Secondmate watcher health](../watcher-continuity.md#secondmate-watcher-health) owns the decision procedure and endless-turn bound; `tests/fm-wake-queue.test.sh` exercises unproven-state refusal and bounded busy turns through the watcher executable.

## Read-only secondmate context source

Verified on Linux on 2026-12-09 with Claude Code 2.1.340.
The source guard read an existing current Claude secondmate transcript without launching a model, running a hook, or changing any session files.
The public reader and the read-only token calculation from `ops/hooks/context-notify.sh` in the estate's policy tooling both reported `268770` tokens on the same unchanged file.
The policy tooling was used only as an independent verification oracle, not as a Firstmate runtime dependency.

To refresh, set `FM_SECONDMATE_CONTEXT_TRANSCRIPT` to an authorized current Claude transcript, then run:

```sh
FM_SECONDMATE_CONTEXT_LIVE=1 bash tests/fm-secondmate-context-live-e2e.test.sh
```

The guard requires a positive native usage count and reports the installed Claude version, both counts' agreement, and an evidence directory containing only counts and source identity.
It does not copy transcript contents.
Portable coverage in `tests/fm-fleet-snapshot-view.test.sh` separately exercises post-compaction reset, current-session selection, the home threshold, and unknown observations.
All non-Claude harnesses and remote routes deliberately remain unknown; no transcript compatibility is claimed for them.
Runtime backends share the same metadata and local-home read path, without any new backend control call.
The operator contract is [Secondmate context flag](../configuration.md#secondmate-context-flag-configsecondmate-context-limit).

## Seat-selected repository instructions

Verified on Linux on 2026-12-04 with Pi 1.6.1 and Claude Code 2.1.337.
`AGENTS.md` is the automatic-discovery seat selector, including through `CLAUDE.md`'s import; the complete supervisor contract lives at [`.agents/firstmate-supervisor.md`](../../.agents/firstmate-supervisor.md).
Normal `fm-spawn` launches completed a tiny committed local task on Pi with `openai-codex/gpt-6.1-sol` and on Claude with its default `claude-sonnet-5-5`.
Their recorded model context contained the selector, not the supervisor contract; neither worker read that contract or ran supervisor session start.
A normally seeded and launched Pi secondmate read the entire supervisor contract and received the real session-start digest before idling.
Full transcripts and task-specific commands remain private task evidence rather than maintained documentation.

Verified on Linux on 2026-12-05 with Claude Code 2.1.337 and its default Sonnet 5.5: a normally seeded Claude secondmate read the complete supervisor contract before any model command or other non-read action and received the real native session-start digest.
After native `/clear`, it again read the entire contract before any non-read model action.
The verification criterion permits earlier or parallel file reads and rejects commands or other non-read work before the complete contract.
Both startup and clear hooks delivered mandatory read pointers inside the 2,000-byte preview, rather than contract-sized persisted-output previews.
The native refresh procedure is normal `fm-home-seed --no-projects` and `fm-spawn --secondmate --harness claude`, followed by `/clear` through the recorded endpoint and a neutral reconciliation request; full commands and both complete transcripts remain private.
Recheck that behaviour in an authorized scratch home after a Claude upgrade; the portable regression below proves preview-sized delivery at startup, clear and compaction, including an unchanged contract and contract-only drift, but does not replace the real model read:

```sh
bash bin/fm-test-run.sh tests/fm-session-start.test.sh tests/fm-sessionstart-nudge.test.sh
```

```text
ok - Claude startup, clear and compact require a full contract read through a preview-sized hook pointer
```

The token-free discovery guard refreshes the narrower Pi guarantee by observing the installed harness's assembled prompt before a provider request:

```sh
bin/fm-test-run.sh tests/fm-worker-instructions-live-e2e.test.sh
```

```text
Instruction discovery guard: pi 1.6.1
PASS: pi 1.6.1 auto-loads the seat router, not the supervisor contract
ok - worker context excludes the full supervisor contract
```

Verified again on Linux on 2026-12-05 with Pi 1.6.1 and 1.8.0, each in a credential-free process with an empty HOME and isolated Pi configuration:

```sh
FM_WORKER_INSTRUCTIONS_LIVE=1 bash bin/fm-test-run.sh tests/fm-worker-instructions-live-e2e.test.sh
```

The capture runs at the public `session_start` event via `ctx.getSystemPrompt()`, before print-mode model/auth preflight, without a provider request.
The 1.6.1 output remains as above; the 1.8.0 output was:

```text
Instruction discovery guard: pi 1.8.0
PASS: pi 1.8.0 auto-loads the seat router, not the supervisor contract
ok - worker context excludes the full supervisor contract
```

The guard does not replace real task-completion and supervisor-start proofs.
Cursor was not signed in on this host and has no behavioural proof here.
Pi-signed, Codex CLI, OpenCode, Grok, Kimi, Gemini, Muse, Rovo, Oh My Pi, Antigravity, Devin, Command Code, Polytoken, Cortex, and Kiro were not exercised as workers in this proof; none is claimed independently verified by the Pi or Claude result.
Those adapters retain their existing instruction-discovery and launch mechanisms; the relocated supervisor file is not an automatic instruction filename or a Claude import.

## Claude conversation rotation

Verified on Linux on 2026-12-09 with Claude Code 2.1.340 and 2.1.341.
The token-free guard generates the actual spawn wiring, starts Claude in a private tmux server, sends native `/clear`, and requires the task's refreshed session id to match both its generation-bound SessionStart receipt and a live native record with the correct process generation and worktree.
Pi, pi-signed, and omp do not use Claude's SessionStart identity mechanism and are explicitly not applicable in this mode.
Other harness adapters and backend endpoint classifiers are unchanged by this guard.

```sh
FM_CLAUDE_SESSION_ROTATION_LIVE=1 bash bin/fm-test-run.sh tests/fm-launch-verify-live-e2e.test.sh
```

```text
ok - claude 2.1.341 (Claude Code): real /clear refreshed agent_session_id to match the live native session
```

Portable coverage, including stale-generation refusal, busy-source diagnostics, busy-destination verification, socket-bound missing windows, and interrupted account-journal retries:

```sh
bash bin/fm-test-run.sh tests/fm-claude-session.test.sh tests/fm-control-relaunch.test.sh tests/fm-secondmate-liveness.test.sh
```

## Native launch readback

Verified on 2026-12-02 on Linux with Claude Code 2.1.334, Pi 1.6.1, and omp 19.2.1.
The live guard uses the hooks and extensions generated by `fm-spawn`, not hand-written substitutes.
Claude's tiny print-mode prompt proves the native SessionStart config root and the current assistant transcript's model and effort.
Pi and omp use token-free RPC `get_state` to independently corroborate the model recorded by the native session-start extension.
The same live evidence must report a mismatch when compared with a deliberately different model.
Pi-signed was not installed and is explicitly capability-skipped; its shared Pi wiring is not a separate native proof.
[`fm-launch-verify.py`](../../bin/fm-launch-verify.py) owns the coverage and unsupported-axis limits.
The portable account-rules regression includes a fake Orca pane that serves a different config root, then proves the ordinary lifecycle exit stops its worker while preserving its work.
The status file records whether that stop was proven; the relaunch regression covers a replacement that ignores its exit command and is reported as possibly still running.
Folders (worktree and config root) match by device and inode through [`fm_path_identity.py`](../../bin/fm_path_identity.py), so one folder under a symlinked or bind-mounted second name verifies while a different folder still mismatches.
The portable tests stub the bind-mount shape (`tests/bind-alias-fixture.py`) because an unprivileged test cannot mount one.
```sh
FM_LAUNCH_VERIFY_LIVE=1 bin/fm-test-run.sh tests/fm-launch-verify-live-e2e.test.sh
bin/fm-test-run.sh tests/fm-account-rules.test.sh tests/fm-control-relaunch.test.sh
```

Observed native result:

```text
ok - claude 2.1.334 (Claude Code): generated native readback verifies model=opus
ok - claude 2.1.334 (Claude Code): contradictory model reports LAUNCH MISMATCH
ok - pi 1.6.1: generated native readback verifies model=llama.cpp/Qwen3.8-27B-UD-Q4_K_M
ok - pi 1.6.1: contradictory model reports LAUNCH MISMATCH
skip: pi-signed not installed (native launch readback)
ok - omp omp/19.2.1: generated native readback verifies model=openai-codex/gpt-5.6-luna
ok - omp omp/19.2.1: contradictory model reports LAUNCH MISMATCH
ok - native launch-readback guard checked 3 harnesses
```

Verified on 2026-12-05 on hetzner-ax102 (Linux, Python 3.14.4), where `/Users/johnp` is a bind mount of `/home/agent`: the same device and inode, but each name is its own realpath.
A receipt was written under the `/home/agent` spelling and checked against the `/Users/johnp` spelling, then against a different folder:

```sh
P=/home/agent/fm-bind-proof
mkdir -p "$P/root" "$P/wt" "$P/other"
python3 -c 'import json,sys,time,datetime;p=sys.argv[1];at=time.time();open(p+"/native.jsonl","w").write(json.dumps(dict(type="assistant",sessionId="s",effort="high",message={"model":"claude-opus-5-5"},timestamp=datetime.datetime.fromtimestamp(at+1,datetime.timezone.utc).isoformat()))+"\n");json.dump(dict(generation="g",harness="claude",at=at,session="s",cwd=p+"/wt",root=p+"/root",transcript=p+"/native.jsonl"),open(p+"/receipt.json","w"))' "$P"
findmnt -no SOURCE -T /Users/johnp
stat -c "%d %i" /Users/johnp /home/agent
python3 bin/fm-launch-verify.py verify --receipt /home/agent/fm-bind-proof/receipt.json --generation g --harness claude --worktree /Users/johnp/fm-bind-proof/wt --session s --task bind-proof --expect-root /Users/johnp/fm-bind-proof/root --model opus --effort high --timeout 0
python3 bin/fm-launch-verify.py verify --receipt /home/agent/fm-bind-proof/receipt.json --generation g --harness claude --worktree /Users/johnp/fm-bind-proof/wt --session s --task bind-proof --expect-root /Users/johnp/fm-bind-proof/other --model opus --effort high --timeout 0
```

```text
/dev/md2[/home/agent]
2306 19005442
2306 19005442
LAUNCH VERIFIED bind-proof: account-root=/home/agent/fm-bind-proof/root model=claude-opus-5-5 effort=high
exit=0
LAUNCH MISMATCH bind-proof: asked account=unrequested model=opus; served account-root=/home/agent/fm-bind-proof/root model=claude-opus-5-5. Fix: config/account-rules or the crew-dispatch.json rule selecting this profile. effort asked=high served=high.
exit=1
```

The previous resolved-text comparison treated the two spellings as different folders, so the same receipt could not verify.

## Receipt-managed primary transfer

[Primary transfer](../helm-transfer.md) owns the opt-in operator interface, recovery and deployment limits.
The portable `tests/fm-helm-transfer.test.sh` exercises real disposable process generations and private tmux with synthetic Claude/Orca protocol boundaries.
It is not a vendor/native-Chat result: fixture version/session metadata cannot establish that a deployed harness emits the required signals.
Native managed transfer is **not yet verified** at this pre-deployment source stage.
The required post-deployment guard runs fresh scratch normal and interrupted-start transfers, exact receipt/session checks, real peer note/reply receipts, one-command reverse and rendered native Chat inspection.
It also checks ordinary unmanaged Claude startup before and after bridge deployment.
Live-home handover remains separately gated on caller/override audit, lane-Chat readiness and explicit planned-time captain readiness.

## Workflow skill openers and stored steers

Verified on 2026-11-16 on Linux with Claude Code 2.1.325, Pi 1.0.4, and codex-cli 0.164.0.
The credentialed mode of the existing steering-inbox live guard starts a real print-mode session per installed harness, then resumes that session with a constant inbox doorbell.
Pi runs with the production worker flags: its real agent directory and extensions, the Firstmate busy extension `fm-spawn` writes, no `--skill` directory, and default discovery from the user-level `~/.agents/skills` where Pocock skills are installed.
The fixture skills are model-invocable, so Claude's stored steer loads through its skill tool.
Each skill contains a fresh random sentinel absent from its description and both prompts; both turns must return the appropriate skill-only sentinel, and the stored steer must move to `handled/`.
This proves loading from the literal opener and from the stored message rather than treating a successful send as a load.
It verifies the shared launch renderer and inbox writer; interactive composer submission remains covered by the ordinary doorbell guard.

```sh
FM_WORKFLOW_SKILL_LIVE=1 FM_WORKFLOW_PI_PROVIDER=openai FM_WORKFLOW_PI_MODEL=openai/gpt-6.1-sol \
  bin/fm-test-run.sh tests/fm-send-inbox-doorbell-live-e2e.test.sh
```

Observed result:

```text
ok - claude 2.1.325 (Claude Code): opener and stored steer loaded skill-only sentinels; steer acknowledged
ok - pi 1.0.4: opener and stored steer loaded skill-only sentinels; steer acknowledged
ok - codex codex-cli 0.164.0: opener and stored steer loaded skill-only sentinels; steer acknowledged
workflow skills: 3 real harnesses verified
```

Verified on 2026-12-07 on Linux with omp 19.2.1 and `anthropic/claude-haiku-5-5`, through a normal `fm-spawn --harness omp` ship launch in a scratch home on a private tmux socket.
omp passes launch-line messages to the session without skill expansion, so the launch-line `/skill:implement` alone reached the model as plain text and loaded nothing; the same text typed into the composer recorded a `skill-prompt` entry.
With the load instruction as the brief's next line, the worker's first turn read `skill://implement`, which resolved to the implement `SKILL.md`, before it created its branch or edited a file.
The steering-inbox live guard above does not cover omp; repeat that scratch launch after an omp upgrade and check the session transcript under `~/.omp/agent/sessions/` for the read.
`$LAB` is a scratch home whose `config/backend` is `tmux`, with `tmux` on `PATH` shimmed to a private socket and a one-commit repository at `$LAB/projects/scratchrepo`:

```sh
FM_HOME=$LAB bin/fm-brief.sh omp-skill-proof-c scratchrepo --mode local-only
# fill {TASK} and {FIRSTMATE_SPEC} with a one-line README.md commit
FM_HOME=$LAB bin/fm-spawn.sh omp-skill-proof-c $LAB/projects/scratchrepo --mode local-only --yolo on \
  --harness omp --model anthropic/claude-haiku-5-5 --effort low --backend tmux
```

Observed session transcript entries, in order:

```text
user: /skill:implement\n\u2063FIRSTMATE_OP: v1 launch-brief: /skill:implement\nLoad the implement skill through the harness skill tool or read its complete SKILL.md before doing this step. If unavailable, report blocked and stop.\n\n# Current worker role contract ...
assistant thinking: I need to load the implement skill before going further, so I'm reading skill://implement.
tool_execution_start read {"path": "skill://implement"}
toolResult read resolvedPath: <user skill folder>/implement/SKILL.md
```

The harness-adapters invocation map refuses scout and secondmate workflow dispatches for adapters whose skill form remains unverified or whose loader is known incompatible; a ship on such an adapter launches with its plain brief, and a relaunch never adds an opener its brief lacks.
Raw launch commands have no harness-owned parser and remain the caller's integration responsibility.
Other installed Firstmate homes receive shared contracts only when updated; this repository cannot rewrite external harness configuration, estate-global rules, or independently installed skills.

## Polytoken worker lifecycle

Verified on 2026-10-14 with Polytoken 0.9.0 on macOS arm64 using the tmux worker path.
[Polytoken verification](polytoken.md) owns the commands, session-model proof, and lifecycle output; its credentialed live guard refreshes the evidence.
This does not verify a Polytoken primary, secondmate, or native Herdr pane.

## Harness detection precedence

Firstmate's own harness comes from two kinds of evidence, and `bin/fm-harness.sh` owns how they combine: an environment marker names its harness, and the nearest harness process in the parent chain proves who owns the process tree.
A marker alone is not proof of ownership, because it is ordinary environment state that a child inherits and a terminal multiplexer can replay into an unrelated session.
Verified on 2026-09-02 on Linux 7.1.12 with the portable regression, which builds every case from real renamed processes and no installed harness:

```sh
bin/fm-test-run.sh tests/fm-harness-precedence.test.sh
```

Observed output:

```text
ok - a markerless harness keeps its identity under an inherited foreign marker
ok - a harness that publishes a marker inside its own process tree is unchanged
ok - with ancestry silent, the marker layer and its cursor-first ordering still decide
ok - a retained cursor marker does not rename a nested claude worker
ok - an agreeing marker keeps Pi's finer identity that ancestry cannot prove
ok - an interpreter script-path match answers alone but never outranks a marker
ok - a native harness binary under an interpreter shim decides at comm strength
ok - a harness that is pid 1 of its own namespace is examined, not skipped
ok - the descent probe reaches comm strength where the top-of-session probe sees only args
ok - the descent probe reports no verdict from a sibling branch detection cannot reach
ok - a foreign args-only verdict at the deepest vantage leaves the comm-strength identity intact
ok - equal-depth descent ties prefer the comm-strength leaf regardless of spawn order
ok - session start renders the Codex protocol for a Codex primary holding a retained CLAUDECODE
FM_TEST_SUMMARY total=1 failed=0 skipped_gate=0 duration_ms=3666
```

Before that boundary existed, a Codex session started from an environment that had retained `CLAUDECODE=1` reported `claude`, and session start emitted Claude's Stop-owned supervision protocol to a Codex primary.
The same live shape, reproduced with a real process named `codex` and no installed harness, now reports `codex` with the marker present and `claude` with the marker present and ancestry blinded, which is what proves the case is not vacuous.

### A real Codex session holding a retained Claude marker

The portable regression builds its process tree from renamed executables, so the same guarantee is proven again against the real installed Codex.
`codex sandbox` runs a command under the installed native binary with no model turn, inside a PID namespace where that binary is pid 1 and the command is pid 2.
Verified on 2026-09-01 with codex-cli 0.152.0 on Linux 7.1.10, with both Claude markers retained in the launching environment:

```sh
CLAUDECODE=1 CLAUDE_CODE_ENTRYPOINT=cli codex sandbox bash -c \
  'cd <checkout> && bin/fm-harness.sh; bin/fm-harness.sh ancestry; bin/fm-supervision-instructions.sh'
```

Against the parent commit, with `CLAUDECODE=1` and `CLAUDE_CODE_ENTRYPOINT=cli` confirmed present in the probe's own environment and the chain reading pid 2 `bash` to pid 1 `codex`:

```text
verdict=claude
SUPERVISION OPERATING INSTRUCTIONS - primary harness: claude
Mode: Claude Stop-hook-owned supervision.
```

With the current boundaries in place, from the same command and the same process chain:

```text
verdict=codex
ancestry=comm codex
SUPERVISION OPERATING INSTRUCTIONS - primary harness: codex
Mode: Codex foreground checkpoint.
```

Two boundaries are load-bearing here, and the marker-versus-ancestry precedence above is only the first.
The walk also used to stop as soon as the next pid was 1, on the assumption that pid 1 is always init.
That assumption inverts inside a PID namespace, where the harness is pid 1: the walk returned no ancestry at all, so the retained marker won by default even with precedence corrected.
The walk now examines that top process before stopping, which costs one `ps` call and can introduce no false positive, because a host's real pid 1 (init, systemd, launchd) matches no harness name.
The portable regression asserts both directions of that case: a host-shaped pid 1 still leaves the marker to answer, and a harness at pid 1 outranks it.

Run on the host under Claude Code 2.1.252 with the same two markers set, the same probe reports `claude`, `comm claude`, and Claude's Stop-owned protocol, so the correction does not trade one misidentification for its inverse.

### Real harness process names behind the walk

The detection half of the opt-in drift guard asks the ancestry walk what it makes of each INSTALLED harness's real running process:

```sh
FM_HARNESS_LIVENESS_DRIFT=1 bin/fm-test-run.sh tests/fm-harness-liveness-drift-live-e2e.test.sh
```

The guard probes the upward path between the deepest foreground descendant of the pane process and the pane process itself, and reports each distinct verdict that vantage set produces.
Observed on 2026-09-02 for the harnesses installed on that machine:

```text
# claude 2.1.258 (Claude Code): title='claude' foreground=[claude ]
# claude 2.1.258 (Claude Code): ancestry verdicts=[comm claude]
# codex codex-cli 0.152.0: title='node' foreground=[node codex ]
# codex codex-cli 0.152.0: ancestry verdicts=[comm codex;args codex]
```

The verdicts are reported deepest first, so Codex's native child answers before the shim above it.
When eligible foreground descendants tie at the greatest depth, the probe prefers a leaf whose own verdict reaches comm strength; if none does, it keeps the first leaf, so process-table ordering cannot hide an equally deep native harness binary behind an args-strength interpreter.

Codex ships as a `node` npm shim that spawns its native `codex` binary as a foreground child, which is why its two verdicts differ: the pane process is identified only from the shim's script path, and the native child is what carries the process name.
That difference is the reason the guard cannot probe the pane process alone.
The guarantee this guard holds is a strength claim, not only an identity one, because `detect_own` hands an args-strength verdict straight back to a retained foreign marker.
A pane-only probe would have observed `args codex`, passed, and gone on passing if a later release stopped spawning the native child, while real sessions silently regressed to the original bug.
Probing from below asks the question from the vantage a tool subprocess actually occupies, so the guard can require comm strength somewhere in the session and require every comm-strength vantage to name the same harness.
The vantage set stops at the upward path rather than the whole subtree, because `harness_ancestry` only ever climbs and a sibling branch is therefore a vantage firstmate's own detection can never occupy.
The reject-other-harness cross-check judges comm-strength vantages only, because an args-strength verdict is path-ambiguous by construction: a harness-spawned MCP server running as `node <home>/.claude/mcp/<server>.js` answers `args claude` purely from the `.claude` path component, and such a server is normally a child of the agent binary, so it can be the deepest descendant and sit on this path.
That narrowing changes only which vantages the cross-check judges; the comm-strength requirement itself is unchanged.
A single-process harness has no descendant that adds a distinct verdict, which is why `claude` reports one.
The portable regression pins every half without any harness installed: `tests/fm-harness-precedence.test.sh` asserts that this two-process topology decides at comm strength, that the descent probe reaches a strength the top-of-session probe cannot, that a sibling branch answering a foreign harness contributes no verdict, that a foreign args-only verdict at the deepest vantage leaves the comm-strength identity intact, and that equal-depth ties choose the comm-strength leaf regardless of process ordering.
The run did not reach `opencode`, `pi`, `pi-signed`, `grok`, `kimi`, or `muse`, which were not installed, and stopped at the same pre-existing liveness failure for `cursor` 3.18.9, whose resolved binary on that machine is the editor rather than `cursor-agent`; those adapters are unverified by this run.

## tmux

Foreground-process behavior was verified on 2026-07-07 with tmux 3.6a on macOS.

```sh
tmux new-session -d -s fmtest -n testwin
tmux display-message -p -t fmtest:testwin '#{pane_current_command}'
tmux send-keys -t fmtest:testwin 'sleep 30' Enter
tmux display-message -p -t fmtest:testwin '#{pane_current_command}'
tmux send-keys -t fmtest:testwin C-c
tmux display-message -p -t fmtest:testwin '#{pane_current_command}'
```

Observed output:

```text
zsh
sleep
zsh
```

A persistent parent shell waiting for a child remained reported as the parent process, while a shell that directly execed a simple command changed identity with the process itself.
Pi and pi-signed 0.82.0 were reverified on 2026-07-27 through real isolated `fm-spawn.sh` launches.

### Batched pane capture

Verified on 2026-11-27 with tmux 3.7c on Linux 7.2.5, on a private socket with scratch windows `v:a` and `v:c` and no window `v:gone`.
`fm_backend_tmux_capture_batch` in `bin/backends/tmux.sh` relies on one client call running `;`-separated commands in order and stopping at the first failing command with a nonzero exit, so the last marker printed names the failed target.

```sh
tmux -S "$S" display-message -p tok0 \; capture-pane -p -t v:a -S -2 \; display-message -p tok1 \; capture-pane -p -t v:c -S -2 \; display-message -p tokend
tmux -S "$S" display-message -p tok0 \; capture-pane -p -t v:a -S -2 \; display-message -p tok1 \; capture-pane -p -t v:gone -S -2 \; display-message -p tok2 \; capture-pane -p -t v:c -S -2 \; display-message -p tokend
```

Observed output, blank pane rows removed (exit 0, then exit 1):

```text
tok0
pane-a
tok1
pane-c
tokend
```

```text
tok0
pane-a
tok1
can't find window: gone
```

The regressions are `tests/fm-backend-tmux-smoke.test.sh` and `tests/fm-watch-poll-batch.test.sh`, both against a real tmux server on a private socket.

### Lane pane titles

Verified on macOS on 2026-11-06 with tmux 3.7b, Claude Code 2.1.319, and Pi 1.2.0.
`bin/fm-spawn.sh` owns the common tmux launch policy: resolve the lane's stable window id to its pane id, disable application title updates on that pane only, and set its title to the lane id before starting any harness.
tmux before 3.5 (such as Ubuntu 24.04's 3.4) has no `allow-set-title` option; there the spawn still sets the lane title and launches, but the harness may retitle the pane.
Claude also receives its lane id through `--name` on fresh and exact-session resume launches, including secondmates.
The README's primary Claude launch names the main seat explicitly.
Other backends do not receive tmux title mutations.

The behavioral regression is `bash bin/fm-test-run.sh tests/fm-spawn-dispatch-profile.test.sh`.
It covers shell-parsed Claude names, pane-id-only mutations, fresh and resumed Claude/Pi workers and secondmates, refusal before launch when pane identity or title setup fails, and the launch that proceeds on a tmux without `allow-set-title`.
For a live refresh, use a private tmux socket and scratch panes, start Claude with `--name ahrfmname-claude` and Pi, submit one simple prompt to each, and read `#{pane_title}` before and after the following pane-scoped commands (with `PANE` resolved to the scratch pane's `%` id and `LANE` set to its test lane id):

```sh
tmux -S "$SOCKET" set-option -p -t "$PANE" allow-set-title off
tmux -S "$SOCKET" select-pane -t "$PANE" -T "$LANE"
tmux -S "$SOCKET" display-message -p -t "$PANE" '#{pane_title}'
```

Observed with application title updates enabled: Claude showed `✳ ahrfmname-claude` after replying `LANE_TITLE_PROOF_OK`, while Pi showed `π - ahrfmname`.
With the pane policy applied, the exact titles were `ahrfmname-claude` and `ahrfmname-pi`, including after Pi replied `PI_TITLE_PROOF_OK`.
A shell emitting `printf '\033]0;application-overwrite\007'` could not overwrite the protected title `ahrfmname-osc`, while a sibling pane in that same window retained application title updates and became `application-overwrite`.
No existing fleet panes or window names were changed for this verification.

### Agent liveness name sources

The earlier record that every harness is observed under its own `#{pane_current_command}` no longer holds and has been replaced by the per-harness evidence below.
In this macOS run that reading reflected a rewritable process title rather than stable executable identity, so it is now one of two independent name sources rather than the sole basis of a verdict.

The seven primary-capable adapters were relaunched on 2026-08-03 with tmux 3.6a on macOS 26.5.2 arm64, each on a private socket in an isolated lab.

```sh
tmux -L "$socket" new-window -d -t "$session:" -n "$harness" -c "$wt" -- "$bin"
tmux -L "$socket" display-message -p -t "$session:$harness" '#{pane_current_command}'
ps -t "${tty#/dev/}" -o pgid=,tpgid=,comm=      # rows where pgid = tpgid
```

Observed identities, and the resulting verdict:

| Harness | Version | `#{pane_current_command}` | Foreground `comm` | Verdict |
| --- | --- | --- | --- | --- |
| claude | 2.1.220 | `2.1.220` | `claude` | alive |
| codex | codex-cli 0.146.0 | `codex` | `codex` | alive |
| opencode | 1.18.11 | `opencode` | `opencode` | alive |
| pi | 0.82.0 | `pi-launcher` | `pi-signed`, `pi` | alive |
| pi-signed | 0.82.0 | `pi-launcher` | `pi-signed`, `pi` | alive |
| grok | 0.2.118 | `grok-0.2.118-ma` | `grok` | alive |
| kimi | 0.31.1 | `kimi` | `kimi` | alive |

In that 2026-08-03 seven-adapter run, Claude Code was the only harness whose title did not attribute it; every other adapter was attributed by both sources.
Codex reported `codex-aarch64-a` at 0.145.0 and `codex` at 0.146.0, and Kimi Code reported `kimi-code` as its foreground `comm` at 0.29.1 and `kimi` at 0.31.1, so these identities move between ordinary patch releases in both directions.
That is the evidence for treating any single process name as a surface under vendor control rather than a stable contract.

The crewmate-only Muse Code 0.1.0-R708.1 adapter was verified separately on 2026-08-05 against tmux on macOS arm64.
Its installed `muse-bin-0.1.0-R708.1` foreground identity classified `alive`, while `musescore`, `amuse`, `muse-binary`, and `muse-bind` remained ambiguous in the portable regression.
[`muse.md`](muse.md#process-identity) owns the artifact identity and launcher evidence for that verification.

The crewmate/scout-only Command Code 1.74.1 adapter was verified on 2026-10-05 against tmux 3.7c and a Herdr 0.9.3 lab session on Linux x86_64.
Its node process sets its title to `command-code`, the anchored foreground identity that classified `alive` on both backends, while `command-code-helper` remained ambiguous in the portable regression.
[`commandcode.md`](commandcode.md) owns that evidence, and `FM_COMMANDCODE_SIGNALS_LIVE=1 bin/fm-test-run.sh tests/fm-commandcode-signals-live-e2e.test.sh` refreshes it.

The crewmate/scout-only Rovo CLI 202609.1.2 adapter added `*rovo*` to the same glob family as `*grok*`/`*kimi*` in the shared process-name classifier (now `fm_agent_process_classify_name` in `bin/fm-agent-process-lib.sh`), and was relaunched live under tmux 3.6a in an isolated private socket.
`#{pane_current_command}` reported the truncated on-disk binary name `atlassian_cli_r` - macOS's 15-char `comm` truncation cuts `atlassian_cli_rovodev` off just before the `rovo` substring begins, the same truncation-volatility class codex/kimi's own patch-release name drift shows above - while the foreground ps-based `comm` correctly reported `rovo`, so `fm_backend_tmux_agent_state` returned `alive` through that primary source; the two-independent-name-sources design is exactly why the truncated title does not break the verdict.
[`rovo.md`](rovo.md#backend-liveness-tmux-verified-live-herdr-placement-verified-live-with-a-herdr-side-agent-detection-gap) owns the fuller record, including the busy/interrupt/exit facts captured in that same live tmux session and the herdr agent-detection gap found when herdr placement was verified live in an isolated lab session.

Bounded observed output:

```text
foreground comms:
  zsh
  .../instbin/muse-bin-0.1.0-R708.1
classify each:
  zsh                            -> shell
  muse-bin-0.1.0-R708.1          -> agent
fm_backend_agent_state tmux museliv:zsh
alive
```

`#{pane_current_command}` and foreground `ps -o comm=` read different name fields, but which one preserves executable identity is platform-dependent.
On macOS the pane command reflected the rewritable title while the full install path could survive in `ps -o comm=`; in the Linux portable regression those roles reversed for the version-named native executable, with the identifying path retained in argv[0].
The classifier therefore accepts a harness basename first, then an exact harness path component in the full executable path, then the same component in argv[0], without depending on which field carries it on a given platform.

The portable regression is CI-enforced.
The real-harness drift guard spends no model tokens, so under the policy in `.agents/skills/firstmate-coding-guidelines/SKILL.md` it runs by default wherever tmux is installed and reports a capability skip elsewhere; `FM_HARNESS_LIVENESS_DRIFT=1` additionally turns an absent tool into a failure.
Run the live guard after any harness upgrade and before trusting or refreshing the table above:

```sh
FM_HARNESS_LIVENESS_DRIFT=1 bin/fm-test-run.sh tests/fm-harness-liveness-drift-live-e2e.test.sh
```

### 2026-09-06 default-on drift refresh, and the Cursor editor CLI collision

Running the guard with no variable set on macOS 26.5.2 arm64 checked 8 installed harnesses and classified every one `alive`:

```text
# claude 2.1.263 (Claude Code): title='2.1.263' foreground=[/Users/kunchen/.local/bin/claude <defunct> <defunct> ]
# codex codex-cli 0.147.0: title='codex' foreground=[/opt/homebrew/bin/codex ]
# opencode 1.18.29: title='opencode' foreground=[/opt/homebrew/bin/opencode ]
# pi 0.84.4: title='pi-launcher' foreground=[/opt/homebrew/bin/pi-signed .../pi ]
# pi-signed 0.84.4: title='pi-launcher' foreground=[/opt/homebrew/bin/pi-signed .../pi ]
# grok grok 1.0.13 (5e9a58528b76) [stable]: title='grok-1.0.13-mac' foreground=[/Users/kunchen/.local/bin/grok ]
# cursor 2026.09.02-c22c1a3: title='node' foreground=[/Users/kunchen/.local/bin/cursor-agent ]
# muse Muse Code 1.0.3 (1.0.3-R2198.1): title='muse-bin-1.0.3-' foreground=[/Users/kunchen/.local/bin/muse-bin-1.0.3-R2198.1 ]
# checked 8 installed harness(es)
```

The first default-on run failed on Cursor with `LIVENESS DRIFT: cursor unknown is running but classifies 'missing'`, observed title `zsh`.
The classifier was not at fault: the guard resolved the harness through a generic `command -v cursor`, which on a machine that also has the Cursor editor finds `~/.local/bin/cursor` - the editor launcher, not the agent.
That binary exits immediately, leaving a bare shell in the pane.
The guard now asks `fm_cursor_resolve_binary` first for `cursor`, which is the same verified owner `bin/fm-spawn.sh` uses, so the probe launches `cursor-agent` and the editor CLI can no longer masquerade as the harness.

Bounded output from the 2026-08-03 run that produced the first table above:

```text
ok - harness liveness: claude 2.1.220 (Claude Code) classifies alive
# claude 2.1.220 (Claude Code): title='2.1.220' foreground=[claude ]
# checked 7 installed harness(es)
```

Installed-wrapper checks:

```sh
basename "$(command -v pi-signed)"
pi-signed --version
pi --version
```

Observed bounded output:

```text
pi-signed
0.82.0
0.82.0
```

### Harness-adapter instruction routing

Two checks keep the evidence boundaries separate.
`tests/fm-harness-adapter-references.test.sh` parses the router's declared JSON contract as normalized data and proves every selected reference is readable, which is structural evidence only.
`tests/fm-harness-adapter-instructions-live-e2e.test.sh` is an opt-in development check that sends the directly loaded router and every operation scenario across all nine harness identities to a local Ollama model, requires the generated plan as normalized JSON, and makes no external-provider call.

```sh
FM_HARNESS_ADAPTER_INSTRUCTION_EVAL=1 FM_HARNESS_ADAPTER_LOCAL_MODEL=ambient-router-gemma4:e4b bin/fm-test-run.sh tests/fm-harness-adapter-instructions-live-e2e.test.sh
```

That local evaluation demonstrates instruction-driven scenario selection, but it does not claim that a native harness loaded the selected files.
The guard prints the exact installed version or unavailable status for every native harness so absent tools and unexercised provider transports remain explicit rather than becoming passes.
Native loader behavior still requires the applicable live agent-tool check; no uniform deterministic zero-provider transport currently spans Claude, Codex, OpenCode, and Pi, and the other five tools remain unavailable where their binaries are absent.

Bounded output from the 2026-08-29 local run:

```text
ok - local model ambient-router-gemma4:e4b selected every operation scenario and all nine harness identities
# native loader not claimed: claude 2.1.220 (Claude Code) is installed, but this harness-neutral evaluation does not exercise its provider transport
# native loader not claimed: codex 0.147.0-alpha.6+local.4 is installed, but this harness-neutral evaluation does not exercise its provider transport
# native loader not claimed: opencode 1.14.48 is installed, but this harness-neutral evaluation does not exercise its provider transport
# native loader not claimed: pi 0.84.0 is installed, but this harness-neutral evaluation does not exercise its provider transport
# unverified native loader: pi-signed is not installed on this machine
# unverified native loader: grok is not installed on this machine
# unverified native loader: kimi is not installed on this machine
# unverified native loader: cursor is not installed on this machine
# unverified native loader: muse is not installed on this machine
# installed native tools recorded without overstating loader coverage: 4
# unavailable native tools: pi-signed grok kimi cursor muse
```

The isolated process and endpoint checks used:

```sh
tmux display-message -p -t "$target" '#{pane_current_command}'
ps -o comm= -p "$wrapper_pid"
ps -o comm= -p "$engine_pid"
FM_HOME="$fixture_home" bin/fm-crew-state.sh "$task_id"
```

Observed bounded shapes:

```text
pi-launcher
.../pi-signed
.../Pi Launcher.app/Contents/Resources/pi/pi
state: done ...
```

Both launches executed a submitted tool instruction and touched the generated `turn_end` marker.
The pi-signed launch retained `harness=pi-signed`, while the plain comparison retained `harness=pi`.
The exact wrapper ancestry was `pi-signed` parent to Pi engine child, and the plain Pi Launcher path also traversed the signed wrapper on this installation.
That shared plain-Pi path is retained as disconfirming evidence against using ancestry as runtime-selection authority.
Firstmate therefore sets the exact `FM_PI_HARNESS` selection marker on both worker launch paths, while an unmarked Pi-family process remains `pi`.
Both recorded runtime identities now classify the exact `pi-launcher` foreground command as `alive`.

Backend applicability was reviewed across every spawn adapter.
Tmux needs the exact `pi-launcher`, `pi-signed`, `pi`, and `Pi` process identities for recovery-grade liveness.
Herdr uses native registered-agent state and needs no process-name branch.
Zellij has no verified recovery-grade agent process probe, while cmux and tern do not support secondmate spawns, so those backends retain their existing generic ordinary-launch semantics without a new secondmate liveness matcher.
Orca's native secondmate liveness boundary is documented in [Second-mate seats](../orca-backend.md#second-mate-seats).

The current classifier matrix and its refresh guard are recorded in [Composer classification matrix](#composer-classification-matrix), with portable shape coverage in `tests/fm-composer-lib.test.sh` and `tests/fm-composer-ghost.test.sh`.
Kimi pointer delivery and OpenCode busy-queue behavior remain pinned by `tests/fm-kimi-harness.test.sh`, `tests/fm-tmux-submit-busy.test.sh`, and `tests/fm-composer-lib.test.sh`.
Herdr's Claude idle-native submit confirmation is pinned by `tests/fm-backend-herdr.test.sh` and refreshed by `FM_HERDR_SUBMIT_CONFIRM_LIVE=1 tests/fm-herdr-submit-confirm-live-e2e.test.sh`.

### Cleanup endpoint identity

The cleanup identity boundary was validated on 2026-07-28 with tmux 3.6a and metadata fixtures for every backend supported at that time.
The portable suite now also carries a tern metadata fixture with full 64-bit session/tab/block ids (including values above 2^53) so validation cannot round them; re-run the commands below after integration for current output rather than treating the 2026-07-28 transcript as tern-era evidence.

```sh
tests/fm-teardown-endpoint-safety.test.sh
tests/fm-teardown.test.sh
tests/fm-backend-herdr.test.sh
tests/fm-backend-zellij.test.sh
tests/fm-backend-orca.test.sh
tests/fm-backend-cmux.test.sh
tests/fm-backend-tern.test.sh
```

Bounded output from the 2026-07-28 incident regression (pre-tern):

```text
ok - fm-teardown: missing, empty, malformed, ambiguous, and task-mismatched endpoints refuse before every mutation or runtime call
ok - cleanup identity: valid tmux, Herdr, Zellij, Orca, cmux, and Paseo records validate while every empty backend target refuses
ok - tmux backend: direct empty target returns nonzero without invoking tmux
ok - process cleanup: creation-time PID identity removes only the exact child and preserves the control child
ok - fm-teardown: dedicated-socket invalid cleanup preserves target/control and valid cleanup removes only the exact target
```

The dedicated tmux cell removed ambient tmux variables, required a socket-bound wrapper, kept one target and one independent control window, and proved the wrapper was not called for invalid metadata or a direct empty target.
Valid cleanup removed only the exact task-bound target and left the control window live.
The metadata-only validation covers tmux, Herdr, Zellij, Orca, cmux, Paseo, and Rex before backend dispatch, and now covers tern as well once the parent records a green portable run; do not treat the pre-tern transcript above as proof of the tern fixture.
`tests/fm-backend-t3code.test.sh` covers T3 thread bindings.
Claude, Codex, OpenCode, Pi, pi-signed, Grok, Kimi, Cursor, and Muse share that backend cleanup boundary; their harness-specific hook files, tokens, transcript bindings, and session-log sidecars are cleaned only after it, so no harness needs a separate endpoint parser.

### Endpoint close

A reported close failure costs teardown every durable record of the task, so what each backend's close actually returns was measured before that status was given any authority.
Verified on 2026-09-14 with tmux 3.7c by driving `fm_backend_kill` against real tmux endpoints, and the Orca arm by driving `fm_backend_orca_kill` under a search path with no `orca` on it.
Zellij and cmux were not driven with their CLIs absent; the table below states what those arms report today rather than claiming a measurement.

```sh
tests/fm-teardown-endpoint-safety.test.sh
tests/fm-backend-orca.test.sh
```

```text
ok - fm-teardown: a close that genuinely failed refuses and keeps the record naming the surviving endpoint, and the same teardown finishes once the close works
ok - fm-teardown: --force continues past a close it could not make while still reporting it, and the same case refuses without --force
ok - fm-teardown: a close re-read that could not run refuses, while a definitively absent session or server still completes silently
ok - fm-teardown: forced secondmate cleanup still refuses on a child endpoint close that failed
ok - fm-teardown: an Orca close its missing CLI never attempted refuses even under --force, keeping the record naming the terminal
ok - fm-teardown: an already-exited endpoint, and a server that is already gone, still complete cleanup silently
ok - fm_backend_orca_kill: a close its missing CLI never attempted reports the failure instead of a success
```

The Orca arm's re-read was measured on 2026-11-23 against Orca 1.4.271 on macOS 27.0.1, on a scratch `orca serve` runtime ("Orca checked close and branch choice" below), and is pinned by:

```text
ok - fm_backend_orca_kill: closes, then succeeds on a re-read that reports exited
ok - fm_backend_orca_kill: running, unproven stale, and silent terminals report the close failed
ok - fm-teardown.sh backend=orca: stops and reports when the terminal close does not take
```

An endpoint that is already legitimately gone returns 0 silently on every arm covered by this entry, so ordinary cleanup of an already-exited session is unchanged: real tmux returns 0 for a live window, for a re-close of that same gone window, and for a close into a session whose whole server has exited.
The refusal is reached only through a close that could not do its job, and each arm reports only what it can prove:

| Backend | already gone | a close that failed |
| --- | --- | --- |
| tmux | 0, silent | 1, resolved by re-reading the window's exact recorded identity; a read that itself could not run refuses rather than passing for absence |
| orca | 0, silent when its [checked-close proof](../orca-backend.md#current-lifecycle-and-safety) succeeds | 1 when that proof fails, including an unavailable CLI or incomplete inventory |
| zellij | 0, silent | 0, not yet distinguishable |
| cmux | 0, silent | 0, not yet distinguishable |
| tern | 0, silent | 1 when its inventory re-read cannot run, the block moved to another session, its tab no longer carries the task's scoped title, or it is still listed after the close; portable fixtures only (`tests/fm-backend-tern.test.sh`), contract in [tern-backend.md](../tern-backend.md) |
| herdr | 0, silent | 0 from this arm; `bin/fm-teardown.sh` gates every Herdr record removal on `fm_backend_herdr_endpoint_confirmed_gone` instead |

The two arms that still report 0 need a presence re-read taken after their own close, and the close-then-read timing that re-read depends on cannot be established without the real Zellij and cmux binaries.
Guessing it is what a refusal must never rest on: a gate that refused an already-exited session would break ordinary cleanup on every task, which is a worse failure than the stranded endpoint it would be trying to prevent.
tmux's re-read is deliberately exact - `=session` plus a whole-line window-name match - because a prefix match would read a neighboring window as this window's survivor, which is the same exactness the cleanup identity boundary above already requires.
It is also deliberately conservative about the read itself, sharing `fm_backend_tmux_window_inventory` with `fm_backend_tmux_agent_state` so both mean the same thing by an absent session: only a definitive missing-session, missing-server, or connect-error response proves the window gone.
Any other read failure - a momentarily unresponsive server, or a teardown PATH without tmux on it - refuses, because a read that could not run is not evidence of absence.

Two bounds of the refusal are known and deliberately not closed here.

`--force` overrides it at exactly one site, the generic close for backends other than Herdr, Orca, and T3 Code.
That is the only close where continuing is actually reachable: the worktree is already returned by then and nothing after it needs the backend that could not close, so `--force` - the operator's existing authority to discard a task's records - can mean something there.
A forced run still prints the full diagnosis naming the backend, the target, and that the close failed, so what may survive is never silent.
It states what `--force` authorizes rather than what will have happened, because a later refusal in the same run - the Herdr confirmed-gone gate, or the inactive-reconcile delivery gate - can still stop it with every record retained.
T3 Code uses the [native cleanup path](../t3code-backend.md#current-lifecycle-and-safety) instead.

The Orca close refuses under `--force` too.
The step immediately after it removes the Orca worktree: with the CLI absent a forced continue would die there having removed nothing while claiming the records were already gone, and otherwise it would remove the worktree from under a terminal Orca has not reported exited.
The [Orca checked-close proof](../orca-backend.md#current-lifecycle-and-safety) governs stale handles under `--force` too; the read-only inventory verification is recorded under "Orca forgotten-terminal inventory" below.
The two child close sites inside forced secondmate cleanup also keep refusing: that path is only ever reached under `--force`, so honoring force there would delete the refusal rather than override it, and would contradict the adjacent Herdr child gate that stops forced cleanup for the same hazard.

The retained record is this run's, not a durable guarantee.
A task carrying a backlog transition writes its pending-close marker before the endpoint close, and the marker survives the refusal; the next `bin/fm-bootstrap.sh` replays it and removes the retained record.
The pre-existing Herdr confirmed-gone gate has the identical property.
The refusal message says so rather than promising a retention teardown does not own, so an operator reconciles the surviving endpoint instead of trusting the record to still be there later.

Both directions are proven non-vacuous.
Restoring the swallowed status makes the refusal case report `teardown <id> complete`, delete the endpoint record, and leave the window live.
Keeping the refusal but dropping the exact re-read makes an already-exited endpoint refuse its own cleanup, and also fails the cleanup identity case above.
Letting an unreadable inventory pass for absence makes the unreadable case complete and remove the record while the window is still there.
Removing the `--force` arm makes the forced generic case refuse; honoring `--force` at the child sites makes forced secondmate cleanup continue past a child endpoint it could not close, and honoring it at the Orca site makes that forced cleanup abort on the missing CLI after announcing that it was continuing.
Restoring `fm_backend_orca_kill`'s swallowed tool check makes the CLI-absent adapter case report success.
Dropping the retention-is-not-durable line makes the refusal claim a retention teardown does not own.

## Kimi folder prompt

Verified on 2026-10-23 on Linux with tmux 3.6 against Kimi Code CLI 2.3.0 and 2.3.1, each installed into an isolated prefix and launched with a disposable home and its updater off.
Kimi 2.3.0 reworded its folder prompt: the options read `Trust and continue` and `Exit`, a directory with no project MCP servers reads `No project integrations or instructions to activate.`, and a directory that declares project MCP servers announces them as `Start N MCP server(s) automatically` over `Config: <file>`.
It also reads a root `.mcp.json` at the git worktree root as a project declaration, which its documentation does not name; the prompt's `Config:` line names whichever file declared the servers.
Pressing Enter on an announcing prompt started the declared stdio command before any login, so `bin/fm-spawn.sh` never answers one.
In a pane too short for the prompt Kimi shows only the title and `Enlarge terminal to review sources. Esc exit.`, and in a pane a few rows taller it keeps the complete dialog and pages the lines between the directory and the options, marked `←→ page · N / M`, which can hide the announcement.
`bin/fm-kimi-trust-lib.sh` owns the predicates and `tests/captures/kimi-code-2.3.0/README.md` the recorded panes.
The default-on live guard launches the installed Kimi bare in a private tmux server, spends no tokens, needs no login, and refreshes this evidence:

```sh
FM_KIMI_TRUST_PROMPT_LIVE=1 bin/fm-test-run.sh tests/fm-kimi-trust-prompt-live-e2e.test.sh
```

Observed output against 2.3.0; 2.3.1 printed the same lines with its own version:

```text
# kimi 2.3.0: plain prompt options read 'Trust and continue' / 'Exit'
ok - kimi 2.3.0: a plain directory's folder prompt is the complete dialog, and Enter clears it into a ready pane
# kimi 2.3.0: root-mcp-json prompt announces: Start 1 MCP server automatically;Config: .mcp.json;
ok - kimi 2.3.0: a root-mcp-json declaration is announced on the folder prompt, which receives no answer, and its command never ran
# kimi 2.3.0: kimi-code-mcp-json prompt announces: Start 1 MCP server automatically;Config: .kimi-code/mcp.json;
ok - kimi 2.3.0: a kimi-code-mcp-json declaration is announced on the folder prompt, which receives no answer, and its command never ran
# kimi 2.3.0: 100x7 pane shows: Trust this folder?;Enlarge terminal to review sources. Esc exit.;
# kimi 2.3.0: 100x12 pane: the announcement is on a hidden page, so only the page marker refuses this prompt
ok - kimi 2.3.0: a short pane collapses the prompt below the complete dialog, and a slightly taller one pages it with the page marker on screen
ok - kimi 2.3.0: folder-prompt predicates agree with the installed Kimi on every recorded wording
```

The portable regression `tests/fm-kimi-harness.test.sh` replays the recorded panes through its fake pane: the plain prompt is answered once and the brief delivered, each announcing wording and the paged prompt receive no key and report why, and the collapsed prompt reports that it is not ready.
Each case is non-vacuous: dropping the 2.3.0 option pair from the complete-dialog test fails the plain case, making the announcement test never fire fails the root `.mcp.json` case, and making the page test never fire fails the paged case.
The 2.0.0 wording keeps its existing cases in the same suite.

## Claude workspace trust

Verified 2026-09-03 on Claude Code 2.1.259.
Claude gates a folder it has never seen behind an interactive workspace-trust dialog, and the CLI documents the only bypass as non-interactive mode, which a crewmate pane is not.

```sh
claude --version
claude --help | grep -A 5 'workspace trust dialog'
```

```
2.1.259 (Claude Code)
                                        pipes). Note: The workspace trust dialog
                                        is skipped when Claude is run in
                                        non-interactive mode (via -p, or when
                                        stdout is not a TTY, e.g. piped or
                                        redirected output). Only use this in
                                        directories you trust. Settings files
```

`--dangerously-skip-permissions` is a permission control and is absent from that bypass, so an interactive worker in a fresh worktree still reaches the dialog.
Firstmate cannot answer it either, because its key plane carries only Enter, Escape, and C-c with no arrow navigation.
Suppression itself was then observed directly on the same date and version, with a control arm and a treatment arm.

The control arm launched a fresh linked worktree with no pre-registration, the way `bin/fm-spawn.sh` launches one.

```sh
tmux new-session -d -s tp-a -c /tmp/trustproof/wt-a \
  "CLAUDE_CONFIG_DIR=<cfg> CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false claude --dangerously-skip-permissions '<brief>'"
```

```
Accessing workspace: /tmp/trustproof/wt-a
Quick safety check: Is this a project you created or one you trust? ...
Claude Code'll be able to read, edit, and execute files here.
> No, exit
  Yes, I trust this folder
Enter to confirm . Esc to cancel
```

That pane confirms two load-bearing claims at once: the dialog fires despite `--dangerously-skip-permissions`, and the selection cursor sits on `No, exit`, so a sent Enter would have exited the worker.

The treatment arm pre-registered an equivalent fresh worktree and launched it identically against the operator's real config.

```sh
bin/fm-claude-trust.sh /tmp/trustproof/wt-c /tmp/trustproof/proj
tmux new-session -d -s tp-c -c /tmp/trustproof/wt-c \
  "CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false claude --dangerously-skip-permissions 'reply with exactly: BRIEF-REACHED'"
```

```
trusted: /tmp/trustproof/wt-c
```

```
Claude Code v2.1.259 ... /tmp/trustproof/wt-c
> reply with exactly: BRIEF-REACHED
. BRIEF-REACHED
```

No dialog appeared and the worker executed its brief with zero keypresses.
The scratch repo was deleted and the test entries were removed from the store and verified absent.
That verification is point-in-time rather than a durable guarantee, because a concurrent Claude session can re-add a path it visited: one entry reappeared after an earlier zero-residual check, most plausibly flushed by a session as it exited, and was removed again.

One limitation belongs beside that result.
An intermediate arm run against an isolated `CLAUDE_CONFIG_DIR` holding only a copied `.claude.json` cleared the trust dialog but then surfaced the separate machine-scoped Bypass Permissions warning.
That warning rendered in the same shape as the trust dialog, with the selection cursor on `No, exit` and the footer `Enter to confirm . Esc to cancel`, so a sent Enter would end that worker too.
That gate is not a production blocker, because a normal environment has already accepted it and the treatment arm above ran against the real config and saw neither dialog.
This change does not address that warning and does not claim to.

### Secondmate homes

Verified 2026-09-11 on Claude Code 2.1.269.
A secondmate launches in its own firstmate home rather than a task worktree, and that home meets the same gate.
The control arm launched a standalone-clone secondmate home that the store had no entry for, the way `bin/fm-spawn.sh --secondmate` launches one.

```sh
tmux -L <sock> new-session -d -s ctrl -x 180 -y 44 -c <home> \
  "CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false claude --dangerously-skip-permissions"
```

```
 Accessing workspace:
 /private/tmp/fm-sm-trust-live-69759/fm-homes/livemate-n1
 Quick safety check: Is this a project you created or one you trust? ...
 ❯ No, exit
   Yes, I trust this folder
```

The treatment arm pre-registered that same home through the secondmate-home mode and launched it identically against the operator's real config.

```sh
bin/fm-claude-trust.sh --secondmate-home <home> livemate-n1
```

```
trusted: /private/tmp/fm-sm-trust-live-69759/fm-homes/livemate-n1
```

```
 ▐▛███▛█   Claude Code v2.1.269
▝▜██████▀  Opus 4.8 with high effort · Claude Max
  ▝▝ ▝▝    /private/tmp/fm-sm-trust-live-69759/fm-homes/livemate-n1
...
❯
  ⏵⏵ bypass permissions on (shift+tab to cycle) · ← for agents
```

No dialog appeared, the composer was reached, and neither did the machine-scoped bypass warning, because this ran against the real config.
The lab home was deleted and the test entry was removed from the store and verified absent, with the same point-in-time caveat as the worktree arms above.

### Secondmate steering inbox

Verified 2026-11-20 on Claude Code 2.1.329.
Every Claude secondmate launch also passes `--add-dir` for its steering inbox in the parent home, `state/<id>.inbox`, and a profile with no trust record for that path stops the pane on a separate dialog before the instructions are read.
Its "Yes, add it" answer holds for one session only, so a relaunch or an account switch onto a profile without the record meets it again.
Both arms ran `bin/fm-live-lab.sh up --harness claude --mate` against a fresh scratch `CLAUDE_CONFIG_DIR` holding only `{"hasCompletedOnboarding": true}`, so no account profile was read or written.
The control arm built the lab from the tree before the inbox registration.

```
 Adding a new directory:
 /private/tmp/fmlab-smtrust-before/home/state/lab5b3e79914273-mate.inbox
 This directory is part of the repository at /private/tmp/fmlab-smtrust-before/home. ...
 ❯ No, exit
   Yes, add it
 Enter to confirm · Esc to cancel
```

The treatment arm built the lab from the tree with `bin/fm-spawn.sh` calling `bin/fm-claude-trust.sh --secondmate-inbox`, which left exactly two trusted entries in the scratch store: the mate home and `/private/tmp/fmlab-smtrust-after/home/state/lab2931df60a0bd-mate.inbox`.

```
 ▐▛███▛█   Claude Code v2.1.329
...
❯ : Firstmate operational input waiting: read '.../mate/state/operational-inbox/1795183885-ce99ca189277e46e.msg' and handle its contents as Firstmate operational input.
  ⎿  Not logged in · Please run /login
```

No dialog appeared and the launch instructions were submitted; the login notice is the scratch profile's own absence of credentials.
A direct `claude --add-dir` launch against scratch profiles showed the same split: an entry for the exact inbox path, its `state/` directory, or the repository root each suppressed the dialog, and a profile trusting only the launch directory did not.

### Ship and scout task channels

Verified 2026-11-29 on a Linux host with Claude Code 2.1.332.
A Claude ship or scout launch passes `--add-dir` for four task channels: `state/operational-inbox`, `state/<id>.inbox`, `data/<id>`, and the code root's `.agents/skills`.
Both arms ran `bin/fm-live-lab.sh up --harness claude --worker` against a fresh scratch `CLAUDE_CONFIG_DIR` holding only `{"hasCompletedOnboarding": true}`.
The control arm built the lab from `origin/main` before the task-channel registration, and the worker pane stopped on the first channel:

```
 Adding a new directory:
 /tmp/fmlab-adddir-before/home/state/operational-inbox
 This directory is part of the repository at /tmp/fmlab-adddir-before/home. ...
 ❯ No, exit
   Yes, add it
```

The treatment arm built the lab from the tree with `bin/fm-spawn.sh` calling `bin/fm-claude-trust.sh --task-channel` for each channel; the scratch store held trusted entries for the worktree, the project, and exactly the four channels, and the worker pane reached its composer with the launch instructions submitted and no dialog.
`bin/fm-live-lab.sh down` then removed each lab's task temp directory, its Claude project entries (6 in the treatment arm), and the lab root.
`tests/fm-account-rules.test.sh` pins that each channel lands in the store of the profile the launch runs on, a cswap account's profile included, and not in the default login's store.

`bin/fm-spawn.sh` therefore pre-registers the directory every claude launch starts in through `bin/fm-claude-trust.sh` before launch, and `tests/fm-claude-trust.test.sh` pins both halves of the scope contract for each shape: a fresh worktree, a seeded secondmate home, a secondmate's steering inbox, and a ship or scout task channel are trusted, and an out-of-scope path is refused.
That automated spawn case runs against a fake claude, so it asserts the store entry and the launch command and nothing more; the live arms above are what establish that the entry actually suppresses the dialog.
The composer-classification record below observes the same gate from the other side, where an untrusted worktree left Claude, Grok, and Muse unverified because the guard reads a first-launch trust dialog as an unreadable composer.

## Worker tmux stand-in through Claude's Bash tool

Verified 2026-11-12 on a Linux host with Claude Code 2.1.322.
Claude Code's Bash tool rebuilds `PATH` from its login-shell snapshot, so the stand-in directory that `config/worker-tmux-dir` exports in the launch command does not reach it on its own.
The `SessionStart` hook `bin/fm-spawn.sh` writes for a Claude worker appends the same `PATH` line to `CLAUDE_ENV_FILE`, and the Bash tool sources that file after the snapshot.
`tests/fm-worker-tmux-claude-env-live-e2e.test.sh` refreshes this record: it takes the hook a real spawn wrote, asks the real Claude Code to report `command -v tmux` from its Bash tool, and runs a control without the hook.

```text
$ FM_WORKER_TMUX_CLAUDE_LIVE=1 bash tests/fm-worker-tmux-claude-env-live-e2e.test.sh
# claude: 2.1.322 (Claude Code)
# with hook: /tmp/fm-tmuxguard-spawn/fm-worker-tmux-claude-live.mhWIuu/standin/tmux
ok - claude 2.1.322 (Claude Code): the spawn's SessionStart hook puts the stand-in first for the Bash tool
# control: /usr/bin/tmux
ok - claude 2.1.322 (Claude Code): the control run without the hook does not see the stand-in
```

## Pi seeded-secondmate project trust

[`fm-spawn.sh --help`](../../bin/fm-spawn.sh) owns the seeded-secondmate project-trust approval contract and compatibility fallback.
The live guard below isolates Pi's trust-gate behavior in secondmate-shaped homes; portable launch-command coverage separately verifies that spawn selects the flag for the intended launches.

Verified 2026-10-02 on pi 0.82.0 through the default-on live guard (disposable `PI_CODING_AGENT_DIR` / `HOME` only; never `~/.pi`):

```sh
bash tests/fm-pi-seeded-home-trust-live-e2e.test.sh
```

```
# live pi version: 0.82.0
ok - fresh seeded Pi secondmate-shaped home stalls on Trust project folder? without --approve
ok - seeded home with --approve starts past the trust dialog without rewriting trust.json
ok - unseeded path without --approve still prompts on Trust project folder?
# all fm-pi-seeded-home-trust-live-e2e checks passed (3)
```

Portable launch-command coverage lives in `tests/fm-spawn-dispatch-profile.test.sh` (`test_pi_seeded_secondmate_preapproves_project_trust`, `test_pi_worker_launch_omits_seeded_home_approve`, `test_pi_approve_probe_omits_unsupported_flag`).

## Pi 1.x installed-package tests

`tests/lib.sh`'s `fm_pi_package_dir` and `fm_pi_package_dep` own how real-Pi tests find the SDK behind the `pi` on PATH, and `tests/fm-test-fixtures.test.sh` pins both layouts.
A Pi 1.x managed install keeps the SDK under `<agent>/install/releases/<version>/node_modules` with its dependencies hoisted beside it, and has no npm global package.
A standalone Pi binary carries no SDK, so its real-package cases need `FM_PI_PACKAGE_DIR` pointed at an npm install of the same version.
A fresh npm install of `@earendil-works/pi-coding-agent@1.0.4` resolves its `^1.0.4` sibling packages to newer releases that fail to import, so pin those siblings to the same version.
Byte-length assertions on box-drawing rows need a UTF-8 locale; a bare SSH shell on Linux runs in POSIX and counts bytes.
Pi shows a project under HOME as `~/...` in its status line, so `tests/fm-pi-branch-responsiveness-live-e2e.test.sh` waits for the part of the path after HOME.

Verified 2026-11-01 on macOS with a Pi 1.2.0 managed install, and on Linux with a Pi 1.0.4 standalone binary plus a pinned 1.0.4 npm install as `FM_PI_PACKAGE_DIR`, under a UTF-8 locale:

```sh
bin/fm-test-run.sh tests/fm-test-fixtures.test.sh tests/fm-pi-branch-extension.test.sh tests/fm-pi-codex-native.test.sh tests/fm-pi-primary-types.test.sh tests/fm-pi-watch-extension.test.sh tests/fm-calm-pi-extension.test.sh tests/fm-spawn-dispatch-profile.test.sh tests/fm-harness-adapter-references.test.sh tests/fm-read-repetition.test.sh
FM_CALM_PI_QUEUE_RETENTION_LIVE=1 FM_PI_BRANCH_RESPONSIVENESS_E2E=1 FM_PI_SEEDED_HOME_TRUST_LIVE=1 FM_READ_REPETITION_LIVE=1 FM_PI_BRANCH_LIVE_E2E=1 bin/fm-test-run.sh --jobs 1 tests/fm-calm-pi-queue-retention-live-e2e.test.sh tests/fm-pi-branch-responsiveness-live-e2e.test.sh tests/fm-pi-seeded-home-trust-live-e2e.test.sh tests/fm-read-repetition-live.test.sh tests/fm-pi-branch-live-e2e.test.sh
```

```
ok - Pi 1.2.0 exposes every queue-retention member Calm preflights before hiding queued Firstmate rows
ok - supervision outcome delivery keeps the real Pi 1.2.0 TUI echoing keystrokes at its unloaded floor
ok - real Pi SDK 1.2.0 cancels processing before a second provider request, filters it from a subsequent request, and preserves user/unrelated content and unprocessed outcomes
ok - Pi 1.0.4 installed RPC read guard: veto, abort, durable latch, operational denial and user reset
ok - supervision outcome delivery keeps the real Pi 1.0.4 TUI echoing keystrokes at its unloaded floor
ok - real Pi SDK 1.0.4 preserves applicable user runs and unprocessed outcomes during away posture; newer custom-opening cases are N/A
```

`tests/fm-pi-branch-live-e2e.test.sh` reads model credentials from the environment, so run it without ambient provider keys such as `GEMINI_API_KEY`.

## Launch-prompt backstop signatures

`bin/fm-busy-lib.sh`'s launch-prompt backstop (`fm_busy_launch_prompt_parked`) reclassifies a launch whose busy record is still pinned at the fm-spawn seed as `unknown launch-prompt`, rather than `busy fm-spawn`, when the captured pane matches that harness's own recognized trust, sign-in, or first-run dialog.
Each signature below was live-verified against the real installed binary through `tests/fm-launch-prompt-signals-live-e2e.test.sh` (`FM_LAUNCH_PROMPT_SIGNALS_LIVE=1`), which is what refreshes this record after an upgrade.

An initial Pi signature sourced only from the installed binary's own UI strings ("Project trust", the internal panel-title component, never the dialog's own rendered heading) was wrong and never matched the real screen.
This guard's first live run caught that before it shipped, which is the evidence for why this class of check must be driven end to end rather than read off strings or a component name.

Verified 2026-09-22 on Claude Code 2.1.278, pi 0.86.1, and gemini 0.60.0.

```sh
FM_LAUNCH_PROMPT_SIGNALS_LIVE=1 bash tests/fm-launch-prompt-signals-live-e2e.test.sh
```

```
# live claude version: 2.1.278 (Claude Code)
ok - claude: a real launch parked on its own rendered trust dialog surfaces through the watcher gate
# live pi version: 0.86.1
ok - pi, pi-signed, omp: a real Pi-engine launch parked on its own rendered trust dialog surfaces through the watcher gate
# live gemini version: 0.60.0
ok - gemini: a real launch parked on its own rendered auth or trust dialog surfaces through the watcher gate
# checked 3 launch-prompt signature(s) against real installed binaries
```

Claude, launched `--dangerously-skip-permissions` into a brand-new worktree under the operator's own already-onboarded config (the shape a real crewmate spawn produces):

```
 Accessing workspace:

 /tmp/fm-launch-prompt-claude.XXXXXX/wt

 Quick safety check: Is this a project you created or one you trust? (Like your own code, a well-known open source project, or work from your team). If not, take a moment to review what's in this
 folder first.

 Claude Code'll be able to read, edit, and execute files here.

 Security guide

 ❯ No, exit
   Yes, I trust this folder

 Enter to confirm · Esc to cancel
```

Pi, launched into a fresh worktree carrying a project-local `.pi/extensions/` file (the trust-requiring resource that actually gates the dialog) under an isolated `HOME`:

```
 Trust project folder?
 /tmp/fm-launch-prompt-pi.XXXXXX/wt

 This allows pi to load .pi settings and resources, install missing project packages, and execute project extensions.

 → Trust
   Trust parent folder (/tmp/fm-launch-prompt-pi.XXXXXX)
   Trust (this session only)
   Do not trust
   Do not trust (this session only)

 ↑↓ navigate  enter select  escape/ctrl+c cancel
```

Gemini, launched `GEMINI_CLI_TRUST_WORKSPACE=true gemini -y` with no `GEMINI_API_KEY` and no prior OAuth credential:

```
 ? Get started

   How would you like to authenticate for this project?

   ● 1. Sign in with Google
     2. Use Gemini API Key
     3. Vertex AI

   No authentication method selected.

   (Use Enter to select)

   Terms of Services and Privacy Notice for Gemini CLI

   https://geminicli.com/docs/resources/tos-privacy/
```

The real pane renders this inside a bordered box, omitted here for readability; that border is exactly what proves the point below.

That capture demonstrated why each signature function matches the FULL captured tail rather than the Grok/Rovo/AGY busy-footer convention of the last 12 non-blank lines: a bordered dialog box renders many short lines of pure border and padding (`│  ...  │`) that are NOT whitespace-only, so the 12-line reduction pushed this exact heading text out of the window and silently defeated the match on the first attempt.
None of these three runs ever answered its dialog (Escape only, never Enter), so no credential store was written to and no model tokens were spent.

## Worker account pin sign-in check

`bin/fm-worker-account-lib.sh` decides whether a pinned account is signed in from vendor output: the exit status of `claude auth status`, the JSON of `pi auth check`, and the provider column of `pi --list-models`.
`tests/fm-worker-account-live-e2e.test.sh` asks the real installed runners about synthetic roots that need no login and no network, under a throwaway `HOME`.
A Claude root whose `settings.json` names an `apiKeyHelper` reports `loggedIn: true`, a Pi root holding a stored API key reports `ready`, and a provider registered by an extension in the Pi root's `extensions/` answers `pi auth check` with `not_ready`/`provider_not_found` while `pi --list-models` lists it.
Each refusal is paired with the divergence it depends on: the same runner, given `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, or the extension's key variable, answers signed in for the empty root, so the refusal proves the check's cleared environment.
Replacing `env -i` with `env` in the check makes the guard fail on the Claude refusal.

Verified 2026-09-22 on Claude Code 2.1.278 and pi 0.86.1 on Linux; pi-signed was not installed.

```sh
bash tests/fm-worker-account-live-e2e.test.sh
```

```
ok - claude 2.1.278 (Claude Code): the pin check accepts a signed-in root and refuses an empty one despite an ambient API key
ok - pi 0.86.1: the pin check reads auth check and the model listing, and refuses what only an ambient credential signs in
skip-runner: pi-signed is not installed, so its pin check was not exercised
# worker account live guard checked: claude pi
```

The guard submits no prompt and spends no tokens, so it runs by default wherever a runner is installed; rerun it after every Claude or Pi upgrade.

## Agent session resume

`bin/fm-control-lib.sh`'s `fm_control_agent_session_flag` names the vendor flags a spawn passes to fix an exact agent session and the `resume` control verb passes to reopen it: Claude Code `--session-id <uuid>` then `--resume <uuid>`, and Pi `--session-id <id>` for both.
`tests/fm-agent-session-resume-live-e2e.test.sh` asks each real installed runner, in print mode, to answer on a minted id, then to recall that answer on the same id with the resume flag.
It passes only when the runner's own transcript is the one file named by the id and the resumed answer recalls the first turn, and it asserts the divergence: a new id does not recall the word.

Verified 2026-10-31 on Claude Code 2.1.316 and pi 1.2.0 on macOS; pi-signed was not installed.

```sh
FM_AGENT_SESSION_LIVE_E2E=1 bash tests/fm-agent-session-resume-live-e2e.test.sh
```

```
ok - claude 2.1.316 (Claude Code): --session-id starts the session on the minted id, and --resume reopens that exact conversation
ok - pi 1.2.0: --session-id starts the session on the minted id, and --session-id reopens that exact conversation
skip-runner: pi-signed is not installed, so its session flags were not exercised
# agent session live guard checked: claude pi
```

The guard submits prompts and spends tokens, so it is opt-in; rerun it after every Claude or Pi upgrade.

## Account rules through cswap

`bin/fm-worker-account-lib.sh` takes a rules-chosen account's Claude root from cswap's advertised preparation API, or from the legacy PATH probe only when the capability is absent, and the account list from `cswap list --json` schemaVersion 1.
Preparation errors, unreadable capability help and invalid JSON fail closed without a legacy retry; the selected root still has to pass real Claude authentication before a seat can be stopped.
The actual launch also runs through cswap with `--share-history`, rather than launching Claude directly on the prepared root.
`tests/fm-account-rules-live-e2e.test.sh` asks the real cswap and Claude under the operator's own `HOME`, where the cswap accounts live.
For a non-default account the prepared root is signed in and `claude auth status --json` there reports the email cswap lists for that number.
For the default login's account without a session-folder pin, cswap runs plain `claude`, so the prepared root is empty and the launch unsets `CLAUDE_CONFIG_DIR`.
When a Claude seat is pinned to that active slot's cswap session directory instead of `ordinary`, profile resolution prepares that session directory with a non-default `CLAUDE_CONFIG_DIR` probe and the launch preserves `CLAUDE_CONFIG_DIR` into `cswap run <num> --share-history --` so cswap stays in the pinned session folder rather than falling back to `~/.claude`.
When a live cswap session rotates its OAuth token in place so offline `cswap whoami --json` reports `verdict: "unverified"` with `credentialPresent: true` and `credentialSlot: null`, read-only pin matching still accepts an agreeing cswap session directory - including one relocated behind a symlink under `$HOME`'s cswap sessions path - once `configEmail` and `configOrgUuid` unambiguously match the slot and the prepared profile root resolves to the same directory.
Claude keys its macOS Keychain lookup to `USER`, so a read of the served account with `USER` cleared reports `loggedIn: false` for a root that is signed in.

Verified the preparation-API path on 2026-12-11 on macOS with Claude Code 2.1.345 and cswap 0.27.0b1+estate.1, estate commit `ede51859e7e8846ce7195650ad59e7c0ac09c46f`, staged on `PATH`.
The version string alone does not identify a cswap build; capability discovery uses its help output.
Command:

```bash
MAC_REASON='login: Mac credential-store live guard' FM_ACCOUNT_RULES_LIVE_E2E=1 FM_ACCOUNT_RULES_LIVE_ACCOUNT=9 bash bin/fm-test-run.sh tests/fm-account-rules-live-e2e.test.sh
```

Guard output:

```text
ok - cswap cswap 0.27.0b1+estate.1: the real account list parses and the rules pick the one allowed account
ok - cswap cswap 0.27.0b1+estate.1, claude 2.1.345 (Claude Code): account 9's root serves that account's own login
ok - cswap cswap 0.27.0b1+estate.1: the default login's account runs on the default login
ok - the default login stayed on account 1
# all fm-account-rules live tests passed
```

The Linux profile-discovery and real sign-in boundary also passed on the same cswap commit and Claude version for account 11.
The Linux rules-ranking guard was not established: its live usage feed returned no usable readings, so the selection correctly refused.

Verified the legacy path on 2026-10-31 on cswap 0.27.0b1+estate.1 and Claude Code 2.1.316 on macOS.

```sh
FM_ACCOUNT_RULES_LIVE_E2E=1 FM_ACCOUNT_RULES_LIVE_ACCOUNT=5 bash tests/fm-account-rules-live-e2e.test.sh
```

```
ok - cswap cswap 0.27.0b1+estate.1: the real account list parses and the rules pick the one allowed account
ok - cswap cswap 0.27.0b1+estate.1, claude 2.1.316 (Claude Code): account 5's root serves that account's own login
ok - cswap cswap 0.27.0b1+estate.1: the default login's account runs on the default login
ok - the default login stayed on account 1
# all fm-account-rules live tests passed
```

The guard submits no prompt, but `cswap run` may refresh the chosen account's stored login and prepares its profile, so it is opt-in; rerun it after every cswap or Claude upgrade.

### Session-pinned active-slot restart and rotated live token

Verified 2026-12-18 on Linux with Claude Code 2.1.352, cswap 0.27.0b1+estate.1, and tmux 3.6.

#### Active-slot session-pin launch and restart

In a disposable scratch primary home (`HOME_DIR`) with `config/backend=tmux`, `config/secondmate-harness=claude`, `config/secondmate-accounts/live-pin-agree/claude-account` pointing to the active cswap slot's session directory (`ACTIVE_SESS`), `state/live-pin-agree.meta` holding `account_override=cswap:6`, a private `tmux -S "$TMUX_SOCK"` shim ahead on `PATH`, and a scratch responder answering the seat's persist doorbell on `state/live-pin-agree.status`:

```bash
ACTIVE_BEFORE=$(cswap list --json | jq -r '.activeAccountNumber')
find_pane_claude_pid() {
  local win pane_pid
  win=$(awk -F= '$1=="window"{print $2}' "$HOME_DIR/state/live-pin-agree.meta")
  pane_pid=$(tmux -S "$TMUX_SOCK" display-message -p -t "$win" '#{pane_pid}')
  python3 - "$pane_pid" <<'PY'
import pathlib, sys
root = int(sys.argv[1])
children, procs = {}, {}
for p in pathlib.Path("/proc").iterdir():
    if not p.name.isdigit():
        continue
    pid = int(p.name)
    try:
        st = (p / "stat").read_text()
        r = st.rfind(")")
        comm = st[st.find("(") + 1:r]
        ppid = int(st[r + 2:].split()[1])
        cmd = (p / "cmdline").read_bytes().replace(b"\x00", b" ").decode("utf-8", "replace")
        procs[pid] = (comm, cmd)
        children.setdefault(ppid, []).append(pid)
    except OSError:
        pass
stack = [root]
while stack:
    cur = stack.pop()
    if cur != root:
        comm, cmd = procs.get(cur, ("", ""))
        if "claude" in comm or "--session-id" in cmd:
            print(cur)
            sys.exit(0)
    stack.extend(children.get(cur, []))
sys.exit(1)
PY
}

FM_HOME="$HOME_DIR" FM_SPAWN_NO_GUARD=1 FM_LAUNCH_VERIFY_TIMEOUT=45 \
  bash bin/fm-spawn.sh live-pin-agree "$SM_HOME" --secondmate
PID_BEFORE=$(find_pane_claude_pid)
ENV_BEFORE=$(tr '\0' '\n' < "/proc/$PID_BEFORE/environ" | sed -n 's/^CLAUDE_CONFIG_DIR=//p')
printf 'PID_BEFORE=%s CLAUDE_CONFIG_DIR=%s\n' "$PID_BEFORE" "$ENV_BEFORE"

FM_HOME="$HOME_DIR" FM_SPAWN_NO_GUARD=1 FM_SECONDMATE_PERSIST_POLL=1 \
  FM_SECONDMATE_PERSIST_WAIT=15 FM_LAUNCH_VERIFY_TIMEOUT=45 \
  bash bin/fm-secondmate-restart.sh live-pin-agree
PID_AFTER=$(find_pane_claude_pid)
ENV_AFTER=$(tr '\0' '\n' < "/proc/$PID_AFTER/environ" | sed -n 's/^CLAUDE_CONFIG_DIR=//p')
printf 'PID_AFTER=%s (replaced PID_BEFORE=%s) CLAUDE_CONFIG_DIR=%s\n' "$PID_AFTER" "$PID_BEFORE" "$ENV_AFTER"
printf 'Post-restart meta: account=%s account_override=%s account_root=%s\n' \
  "$(awk -F= '$1=="account"{print $2}' "$HOME_DIR/state/live-pin-agree.meta")" \
  "$(awk -F= '$1=="account_override"{print $2}' "$HOME_DIR/state/live-pin-agree.meta")" \
  "$(awk -F= '$1=="account_root"{print $2}' "$HOME_DIR/state/live-pin-agree.meta")"
printf 'Active cswap slot after restart: %s (before: %s)\n' \
  "$(cswap list --json | jq -r '.activeAccountNumber')" "$ACTIVE_BEFORE"
```

Observed output (with personal account slug redacted):

```text
LAUNCH VERIFIED live-pin-agree: account-root=/Users/johnp/.local/share/claude-swap/sessions/6-<REDACTED> model=unrequested effort=unrequested
account-switch: 2026-12-18T04:48:29Z task=live-pin-agree from=none to=cswap:6
spawned live-pin-agree harness=claude kind=secondmate mode=secondmate yolo=off window=firstmate:fm-live-pin-agree worktree=<SCRATCH>/live-pin-agree-home account=cswap:6
PID_BEFORE=3161061 CLAUDE_CONFIG_DIR=/Users/johnp/.local/share/claude-swap/sessions/6-<REDACTED>
restarted: live-pin-agree (claude)
summary: 1 of 1 restarted, 0 nudged, 0 unreached
PID_AFTER=3257081 (replaced PID_BEFORE=3161061) CLAUDE_CONFIG_DIR=/Users/johnp/.local/share/claude-swap/sessions/6-<REDACTED>
Post-restart meta: account=cswap:6 account_override=cswap:6 account_root=/Users/johnp/.local/share/claude-swap/sessions/6-<REDACTED>
Active cswap slot after restart: 6 (before: 6)
```

The replacement Claude process replaced the prior PID, kept `CLAUDE_CONFIG_DIR` on `ACTIVE_SESS`, preserved `account=cswap:6`, `account_override=cswap:6`, and `account_root` in `state/live-pin-agree.meta`, and left the active global cswap slot on 6.

#### Rotated live token and relocated symlinked session store

In a disposable scratch `HOME` with real `cswap 0.27.0b1+estate.1`:

```bash
bash -c '
  set -u
  S=$(mktemp -d "${TMPDIR:-/tmp}/fm-cswap-rot.XXXXXX")
  trap "rm -rf -- \"$S\"" EXIT
  CS="$S/.local/share/claude-swap"
  mkdir -p "$S/.claude" "$CS/credentials" "$CS/configs" "$CS/sessions" "$S/relocated-profile" "$S/non-cswap-same-email"
  printf "%s\n" "{\"activeAccountNumber\":2,\"sequence\":[1,2],\"accounts\":{\"1\":{\"email\":\"a1@example.test\",\"uuid\":\"u1\",\"organizationUuid\":\"\"},\"2\":{\"email\":\"seat2.owner@example.test\",\"uuid\":\"u2\",\"organizationUuid\":\"\"}}}" > "$CS/sequence.json"
  printf "%s\n" "{\"claudeAiOauth\":{\"accessToken\":\"rot-at\",\"refreshToken\":\"rot-rt\",\"expiresAt\":9999999999999}}" > "$S/relocated-profile/.credentials.json"
  printf "%s\n" "{\"oauthAccount\":{\"emailAddress\":\"seat2.owner@example.test\",\"accountUuid\":\"u2\"}}" > "$S/relocated-profile/.claude.json"
  ln -s "$S/relocated-profile" "$CS/sessions/2-seat2.owner_example.test"
  cp "$S/relocated-profile/.credentials.json" "$S/relocated-profile/.claude.json" "$S/non-cswap-same-email/"
  HOME="$S" CLAUDE_CONFIG_DIR="$S/relocated-profile" cswap whoami --json | jq -c "{verdict,credentialPresent,credentialSlot,configEmail}"
  . bin/fm-worker-account-lib.sh
  HOME="$S" fm_worker_account_pin_matches_cswap_readonly "$S/relocated-profile" "$S/relocated-profile" 2; echo "relocated_rc=$?"
  HOME="$S" fm_worker_account_pin_matches_cswap_readonly "$CS/sessions/2-seat2.owner_example.test" "$CS/sessions/2-seat2.owner_example.test" 2; echo "symlink_rc=$?"
  HOME="$S" fm_worker_account_pin_matches_cswap_readonly "$S/non-cswap-same-email" "$S/non-cswap-same-email" 2; echo "noncswap_rc=$?"
  HOME="$S" fm_worker_account_pin_matches_cswap_readonly "$S/.claude" "$S/.claude" 2; echo "default_dir_rc=$?"
'
```

Observed output:

```text
{"verdict":"unverified","credentialPresent":true,"credentialSlot":null,"configEmail":"seat2.owner@example.test"}
relocated_rc=3
symlink_rc=3
noncswap_rc=1
default_dir_rc=1
```

### In-place account move and exact draft restoration

Verified 2026-11-06 on macOS with Claude Code 2.1.319 and cswap 0.27.0b1+estate.1.
A throwaway tmux lane, not an existing worker or seat, established session `fbafab01-a822-4495-9571-a4e0c6602876` on account 3.
Its composer contained `unsubmitted move proof λ`, a newline, and `second line with spaces` followed by two spaces.
The public `fm-control.sh proof account 3` and then `fm-control.sh proof account 2` completed after an initial recovery exercise.
The final move verified the same native session ID, a live process-generation match, account 2's authenticated email and organization, and exact editor-file readback against the retained backup.
No startup prompt or saved draft was submitted.

The first failure exercise proved that a replacement-launch refusal retains the exact saved text and leaves the original session resumable.
The installed CLI revealed two editor constraints: it ignores Ctrl-G on empty input, and a shell-quoted multiword `EDITOR` command did not execute the bridge even though its environment arrived intact.
The launch now supplies a single absolute private executable inline for both `EDITOR` and `VISUAL`; that executable invokes the bridge with an absolute interpreter and shell-quoted paths.
Restoration uses an exact nonce placeholder and refuses concurrent input rather than overwriting it.
`tests/fm-account-rules.test.sh` executes the generated launch and its editor executable; `tests/fm-claude-draft.test.sh` covers byte preservation, placeholder matching, refusals, and normal editor delegation.

Authentication verification preserves `USER` and `LOGNAME`: on this Mac, clearing them falsely reported the ordinary account signed out, while restoring them identified account 2 without any login action.
A signed-in result is not by itself proof of the requested account; the move compares both email and organization.
The test did not log out or re-login any real account, and private credential backups preceded cswap activity.
History migration can be deferred when another live session uses an old nonshared profile; an account move requires the shared transcript before clean exit and otherwise leaves the session running.
Herdr and Rex receive the editor shortcut through their existing key adapters, but this live proof covers tmux only.

## Secondmate busy contract

Verified 2026-09-22 on this host with Claude Code 2.1.278, OpenCode 1.18.31, Pi 0.86.1, and Grok 1.0.40.

A tmux-backed secondmate's active-turn gate reads the parent home's semantic busy record.
Launches of opencode, pi, pi-signed, and omp arm that record and load the same hook or extension an ordinary worker uses, and those hooks do not touch the parent's turn-ended marker.
A Claude secondmate arms the same record through busy hooks in the parent home's `state/<id>.claude-settings.json`, passed as Claude Code's `--settings` file, and does not write the mate home's `.claude/settings.local.json`.
That `--settings` load and the merge of its hook entries with the home's own hooks rest on Claude Code's documentation (<https://code.claude.com/docs/en/cli-reference>, <https://code.claude.com/docs/en/hooks>) and not on a live run recorded in this section: the sample output below predates the `--settings` mechanism.
A Claude secondmate is the one exception on Stop: its home's tracked Stop guard is the only Stop writer, recording idle when it allows the Stop and busy when it blocks it into a continuation, because Claude runs Stop hooks in parallel.
Claude Code 2.1.278 was probed live in a scratch project with logging `UserPromptSubmit` and `Stop` hooks.
A synchronous Stop hook that exits 2 forced a continuation with no `UserPromptSubmit`, which is why the guard itself records busy when it blocks.
An `asyncRewake` Stop hook that exited 2 six seconds after the turn ended woke a new turn, and `UserPromptSubmit` fired 45ms after that hook exited.
So a secondmate turn started by the Stop auto-arm reopens busy through the same `UserPromptSubmit` hook as a typed prompt, and the auto-arm needs no busy writer of its own.

```text
# asyncRewake probe                # synchronous block probe
ups    1790092380.194370578        ups   1790092417.676751768
stop   1790092380.968402195        stop  1790092418.684176531
rewake 1790092386.979819188        block 1790092418.692480013
ups    1790092387.025050498        stop  1790092419.717886938
stop   1790092388.953108486
```
Codex stays unverified.
Grok keeps its rendered-tail verdict and gets no parent turn-end hook.
Cursor's transcript sidecar is written for a secondmate the same way it is for an ordinary worker, and this host has no Cursor agent binary, so that path was not started.
Kimi stays unarmed, and a secondmate still gets no parent turn-end token.

The portable regression is `tests/fm-busy-adapter-wiring.test.sh`.
It spawns those harnesses through the real `bin/fm-spawn.sh --secondmate` path on a fake tmux pane, drives the generated hook or extension, and runs the stall gate while the record is busy and again after it goes idle.

The live guard is `tests/fm-secondmate-busy-contract-live-e2e.test.sh`.
It runs by default wherever tmux is installed.
`FM_SECONDMATE_BUSY_LIVE=1` forces an absent binary to fail rather than skip.
The spawn pane is a sleeper, so the launch brief is never delivered to a model.
Each installed armed harness is then started for real, with no prompt and no keystrokes.

```sh
bash tests/fm-secondmate-busy-contract-live-e2e.test.sh
```

```text
# claude 2.1.278 (Claude Code): real process stayed up; pane tail classify=busy fm-spawn
ok - claude 2.1.278 (Claude Code): a tmux secondmate spawn arms a busy verdict the active-turn gate can see
# opencode 1.18.31: real process stayed up; pane tail classify=busy fm-spawn
ok - opencode 1.18.31: a tmux secondmate spawn arms a busy verdict the active-turn gate can see
# pi 0.86.1: real process stayed up; pane tail classify=unknown launch-prompt
ok - pi 0.86.1: a tmux secondmate spawn arms a busy verdict the active-turn gate can see
# skip: pi-signed is not installed on this machine, so its secondmate busy contract is unverified here
# skip: omp is not installed on this machine, so its secondmate busy contract is unverified here
ok - grok grok 1.0.40 (eb1a2256660d) [stable]: secondmate spawn stays unarmed and does not emit a parent turn-end
# skip: codex is not installed on this machine, so its secondmate busy contract is unverified here
# checked 4 harness(es); absent: pi-signed omp codex
ok - secondmate busy contract live guard checked every installed harness
```

Pi's real parked pane classified `unknown launch-prompt`.
That is the launch-prompt backstop: the same spawn's record classified `busy fm-spawn` for a non-prompt mid-turn tail, which is what the active-turn gate reads while a turn is in progress.

## Codex hook trust

Verified 2026-09-16 on codex-cli 0.151.0, macOS arm64, in a fresh linked worktree of this repository.

Codex gates hooks it has no persisted trust for behind an interactive modal.
A crewmate launch built by `bin/fm-spawn.sh` was driven under a real PTY and stopped there before the brief was ever submitted:

```text
Hooks need review
12 hooks are new or changed.
Hooks can run outside the sandbox after you trust them.
> 1. Review hooks
  2. Trust all and continue
  3. Continue without trusting (hooks won't run)
Press enter to confirm or esc to go back
```

The selection starts on "Review hooks", which is neither trusting nor declining, and Firstmate's key plane carries only Enter, Escape, and C-c with no arrow navigation, so the selection cannot be moved.
That count covers every hook Codex had no persisted trust for, drawn from both the machine's own `~/.codex/hooks.json` and this repository's tracked `.codex/hooks.json`.
Writing Codex's own trust store to pre-accept the modal would record an operator consent that was never given, so it is not an option either.

`codex --help` documents `--dangerously-bypass-hook-trust` as "Run enabled hooks without requiring persisted hook trust for this invocation", which RUNS the untrusted hooks.
That is the opposite of what an unattended worker needs, so the control used is the hook feature flag:

```sh
codex features list | grep '^hooks'
codex --disable hooks features list | grep '^hooks'
codex --disable no_such_feature features list
```

```text
hooks                                    stable             true
hooks                                    stable             false
Error: Unknown feature flag: no_such_feature
```

That version rejected an unknown `--disable` feature name rather than silently restoring the modal.
The current config-form control below instead relies on the live guard to detect a missing hook feature.
A managed policy can still override the requested disablement, so the effective hook state is not a portable guarantee.

The same launch with the hook disablement requested reached the composer with no modal, answered the prompt, and fired the turn-end program that rides the launch rather than any hook:

```sh
codex --dangerously-bypass-approvals-and-sandbox --disable hooks \
  -c "notify=[\"bash\",\"-c\",\"touch $TURNEND\"]" "Say ACK and stop."
```

```text
> Say ACK and stop.
- ACK, captain.
$ ls "$TURNEND"
<turn-end file present>
```

Verified 2026-12-02 on Linux with codex-cli 0.172.0: the shared worker/scout launch now uses `-c features.hooks=false`, which is accepted both on fresh launch and when saved global flags are followed by `resume <id>`.
`tests/fm-codex-hook-layer-live-e2e.test.sh` captures the actual `fm-spawn` flags, parses both shapes with `--help`, and inspects their unchanged global configuration through `features list` in a scratch HOME/CODEX_HOME seeded with `hooks=true`.
Resume has no `features list` subcommand; the config inspection uses its shared global flags without starting a session.

```sh
bash bin/fm-test-run.sh tests/fm-codex-hook-layer-live-e2e.test.sh
```

```text
ok - codex codex-cli 0.172.0: scratch baseline reports hooks=true
ok - codex codex-cli 0.172.0: fresh parser accepted captured flags; hooks=false against hooks=true scratch config
ok - codex codex-cli 0.172.0: resume parser accepted captured flags; hooks=false against hooks=true scratch config
```

The guard submits no model prompt and does not repeat the composer/notification proof above, exercise native Orca restore, or claim that a managed policy cannot re-enable hooks.
Codex 0.172.0 also accepts `--disable hooks` at help-parser level; this is not reproduction of a rejection on another release.
The portable half, `tests/fm-spawn-dispatch-profile.test.sh`, pins fresh and native-style resume argv without the launch-only flag, including omission of hook disablement for secondmates, which run primary sessions on this repository's own project hooks.
`tests/fm-spawn-orca-worktree.test.sh` checks the same config form in fake-Orca fresh and relaunch delivery.

## Codex automatic approval review

Verified 2026-10-06 with codex-cli 0.160.1.
`codex --help` describes `--approve-for-me` as `Route approval requests through automatic review using the workspace-write sandbox`.
A managed-settings reproduction showed that `--dangerously-bypass-approvals-and-sandbox --disable hooks` could leave user-reviewed approvals active even while the sandbox bypass applied.
Replacing that flag with `--approve-for-me --disable hooks` selected automatic approval review and the workspace-write sandbox.

A real worker in that posture appended its authorized Firstmate status channel, inspected its steering channel, queried the no-mistakes service, completed `git push --dry-run`, and completed a GitHub read.
The networked operations initially required automatic review because the workspace-write sandbox begins with network access disabled, then completed after that review.
This confirms unattended progress through the reviewer, not unrestricted network or external-write access.

`tests/fm-spawn-dispatch-profile.test.sh` pins unchanged bypass defaults and explicit `approve-for-me` launches for ships and scouts, plus hook and secondmate launch wiring.
`tests/fm-approval-failover.test.sh` exercises the firstmate-invoked command through real filesystem publication and the existing lease owner, substituting lifecycle control to avoid touching real workers.
It covers writing once, preserving explicit and concurrent settings, invoking guarded relaunch, retaining the remedy on recovery failure, refusing a `backend=t3code` task before any change, and local/remote inheritance precedence.
These behavior tests do not verify an actual vendor-refusal recovery or live relaunch; the prior live automatic-review probe verifies the fallback's capabilities, not that complete recovery path.
There is no automatic detector or harness-output classifier to verify, and a generic login error does not establish a defeated bypass.

## Composer classification matrix

The shared composer classifier (`bin/fm-composer-lib.sh`, `fm_composer_classify_screen`) owns every composer shape fleet-wide; each backend contributes only a capture and a capability descriptor.
The live half of that guarantee was verified on 2026-08-10 from an already-trusted checkout at the branch's final validated head, against every installed harness then covered by the empty-composer matrix on tmux 3.6a, macOS arm64, on an isolated private socket, with no prompt submitted to any harness.
An earlier untrusted-worktree run left Claude, Grok, and Muse unverified because the guard treats first-launch trust dialogs as an unreadable-composer state and never confirms them; this trusted-checkout rerun supersedes those missing results.

```sh
FM_COMPOSER_MATRIX_LIVE=1 tests/fm-composer-matrix-live-e2e.test.sh
```

Observed output:

```text
ok - claude (2.1.227 (Claude Code)): real idle composer classifies empty
ok - codex (codex-cli 0.146.0): real idle composer classifies empty
ok - opencode (1.14.46): real idle composer classifies empty
ok - pi (0.84.0): real idle composer classifies empty
ok - grok (grok 1.0.0 (3cd0d0cbcebe)): real idle composer classifies empty
# harness absent, not verified here: kimi
ok - muse (Muse Code 0.1.0 (0.1.0-R708.1)): real idle composer classifies empty
ok - strict posture live: a blank shell row classifies unknown and injection defers
ok - zellij (zellij 0.44.0): unrelated pane change never confirms delivery (verdict: unknown)
ok - live composer-matrix guard verified 8 live surface(s)
```

All six installed harnesses' real idle composers reached a proven `empty` (Claude auto-updated to 2.1.227 between the audit and this rerun, so the shipped classifier is proven against the newer release as well), including Pi through the tmux foreground-process identity probe, Grok through the titled-bottom-border tolerance, and OpenCode through the left-bar shape; Codex and OpenCode first parked on vendor update-available modals that the strict classifier correctly refused until the guard's single non-submitting Escape dismissed them.
The strict blank-row posture held live (a blank shell row deferred injection), and a zellij pane changing for reasons unrelated to submission never confirmed a delivery, replacing the retired content-diff heuristic's false positive.
Kimi was not installed on the verification machine; its bordered shape is pinned by the portable byte-capture regressions in `tests/fm-composer-lib.test.sh`, which also carry the other five adapters' capability profiles for every harness under both a UTF-8 locale and `LC_ALL=C`.
This guard is the refresh command after an upgrade to any matrix-covered harness; rerun it and update the versions above rather than trusting this table across releases.
The 2026-08-23 steering-inbox doorbell run observed grok 1.0.5's idle composer classifying `unknown` (and sometimes pending-family), never `empty`.
Issue #3436's recorded idle capture reproduced the cause on 2026-09-14: Grok 1.0.5 renders the titled bottom border three columns wider than its aligned top and content rows, so the cursorless Herdr profile rejected the otherwise complete box as ambiguous.
For that Grok 1.0.5 capture, the classifier accepts only the exact three-column overhang (`FM_COMPOSER_GROK_TITLE_OVERHANG` in `bin/fm-composer-lib.sh`) carrying a typed `Grok <model> (<effort>)` title; the portable regressions feed the real capture through both the shared Herdr capability profile and `fm_backend_herdr_composer_state`, and prove idle is `empty`, typed content is `pending`, and an unrecognized oversized title remains `unknown`.
Grok was not installed on the verification machine for this 2026-09-14 change; the three-column width remains capture-only evidence, is not live-verified, and may need adjustment if Grok's title rendering changes or scales with title length.
This closes only #3436's idle-composer-misclassification symptom (Grok/Herdr composer read `unknown` instead of `empty`, blocking away-mode injection). The issue's second symptom - a leftover watcher never yielding and never being taken over or refused at AFK start - is unrelated to composer classification and is tracked separately in #2270, where #3436's reproduction serves as corroborating evidence.
Grok has since changed that title again, and the newer accepted shape - the same title at the ALIGNED width carrying an approval mode - is recorded in [Grok approval-titled bottom border](#grok-approval-titled-bottom-border) so the two widths are never conflated.
Cursor is deliberately outside this cursor-anchored empty-composer matrix because its terminal cursor is parked outside the composer; tmux's Cursor-specific, process-identity-gated cursorless fallback is covered by the [Cursor Agent CLI](#cursor-agent-cli) section's separate live evidence and drift guard.

`zellij action dump-screen --pane-id <id> --ansi` was verified at zellij 0.44.0 to preserve ANSI styling (real Claude Code rendered inside a zellij pane dumped `ESC[m` `❯` U+00A0 for its idle composer row), which is the capability the zellij composer classifier reads.

### 2026-10-14 opencode 1.19.0 de-emphasised mode/footer row in the left-bar composer

Verified on 2026-10-14 on macOS arm64 against an installed opencode 1.19.0 running as a Firstmate worker in a tmux 3.6a pane, read through `fm_tmux_composer_state` (`bin/fm-tmux-lib.sh`) with the tmux capability descriptor (`styled=1`, `cursor=1`, `identity=1`, `rows=0`).
Every message the fleet tried to send and every worker restart or shutdown was refused, because the composer verdict authorizing typing was `pending` on a composer that was empty.

Opencode's left-bar composer draws its mode/model/branch line INSIDE the box as its last row, and that row's identifying cells are DE-EMPHASISED: the mode word is `ESC[38;2;67;133;190m` (luminance 119.8) and the middle-dot separators are `ESC[38;2;111;110;105m` (luminance 109.7), both under `FM_COMPOSER_GHOST_LUMA_MAX`'s 128, while the model, effort, and branch cells beside them are bright.
`fm_composer_strip_ghost` exists to answer "what did the human type?", so it deleted precisely the cells that identify the footer, and the row reached `_fm_composer_classify_leftbar` opening at the bright model cell (`Space Bunny max fm-composer-footer` on the pane above, `Grok 4.7 ... tt-record-refresh` on the pane the incident was recorded from) instead of at `Build`.
`FM_COMPOSER_LEFTBAR_FOOTER_RE_DEFAULT`'s `^(Build|Plan)` anchor therefore could not match on ANY styled backend - tmux, Herdr, and Zellij all pass `styled=1`, which is every backend except cmux, orca, and Paseo - so the exemption was unreachable and a real idle composer read `pending`.
`pending` is the one verdict that blocks a steer: `fm_task_inbox_ring` defers on it and `bin/fm-watch.sh`'s re-ring calls the same function, and `bin/fm-send.sh` and `bin/fm-control.sh` refuse it, so the measured cost was three manual interventions into worker panes in one day.
The geometry was never at fault: the pane's floor row is still `╹` + `▀` and `_fm_composer_leftbar_floor_row` still recognizes it, and the run's LAST row was correctly the footer row.

`_fm_composer_row_is_leftbar_footer` now proves the footer from BOTH forms of that row, the ghost-stripped content and the ANSI-stripped plain row, because the second is the only form that still carries opencode's own de-emphasised mode cell.
The plain form can only newly exempt a row the ghost-stripped row still fails, which means its stripped content is non-empty while its own leading `Build`/`Plan` cell was stripped as ghost, and opencode de-emphasises its own furniture rather than a typed row's leading cells - so the only rows it admits are de-emphasised furniture, and the mode footer is the only furniture opencode draws that opens with a mode word. That is what makes the exemption self-confirming, and it is the argument to recheck when a new opencode release moves a colour.

The live half is `tests/fm-composer-matrix-live-e2e.test.sh`, run against the same branch before and after the change; only the opencode arm is claimed here, and its `pending`-to-`empty` transition is the whole result:

```sh
FM_COMPOSER_MATRIX_LIVE=1 tests/fm-composer-matrix-live-e2e.test.sh
```

```text
before: not ok - opencode (1.19.0): idle composer never classified empty (last verdict: pending)
after:  ok - opencode (1.19.0): real idle composer classifies empty
        ok - opencode (1.19.0): the same idle pane read cursorless is not pending (verdict: unknown)
```

The same two guard failures appear in BOTH runs and are the documented environmental ones, not this change's: `claude` 2.1.287 parks on its first-run theme picker, and `pi` 1.2.0 parks on an untrusted-folder dialog for this disposable worktree's parent path, which the guard's header states it correctly refuses to confirm.
Codex, Grok, Kimi, Muse, and zellij were not installed, so they were reported absent rather than verified.
The cursorless arm is the one that matters for the doorbell, because it is the arm that refuses the skipping verdict: on the recorded live pane it read `unknown`, which defers, and not `pending`. That verdict is not the footer exemption doing the work - a cursorless read selects the bottom-most shape on the screen instead of the cursor-anchored run, so whatever opencode draws below the composer's floor row decides it, and on this record's capture, which keeps only the composer, the same pane read cursorless reaches the same run and reads `empty`.

The portable half lives in `test_matrix_opencode_leftbar_signals` in `tests/fm-composer-lib.test.sh`, carrying the live row's foreground truecolor triples byte for byte in both states: the idle pane reads `empty` on tmux, on Herdr, and on Zellij, while a bright `fix the doorbell skip` input row above the same footer reads `pending` on tmux and on Herdr; every one of those assertions is re-run under `LC_ALL=C`.
The same bytes on a plain backend read `unknown` in both states, because opencode 1.19.0 also draws a de-emphasised `~/.treehouse/fm001-b8697d/1/fm001:fm/` row inside the box that survives an unstyled capture, so the strict posture keeps deferring rather than reading `empty` there.
Overriding `FM_COMPOSER_LEFTBAR_FOOTER_RE` to a pattern that cannot match puts the false `pending` straight back on the captured idle pane, which pins the exemption as the load-bearing signal rather than an incidental pass.
`fm_composer_extract_selected_content` applies the same rule to the same run, so the classified-empty pane hands back no composer text and the typed pane hands back only `fix the doorbell skip`; zellij's append proof (`fm_backend_zellij_composer_observed_append` in `bin/backends/zellij.sh`) requires the extracted text to equal the prior content plus the typed text, so a footer leaking into that read fails the send instead of confirming one.

### 2026-11-13 Claude Code 2.1.323 monochrome prompt suggestion

Verified on 2026-11-13 on macOS arm64 with tmux 3.7b against an installed Claude Code 2.1.323, launched twice on a private tmux socket: once under `NO_COLOR=1 FORCE_COLOR=0` and once in colour.
Under `NO_COLOR` Claude draws its prompt suggestion with no SGR at all, so `fm_composer_strip_ghost` kept it as typed text and `fm_tmux_composer_state` read `pending` on a composer holding only a suggestion, which defers every steer to that pane.
The cursor separates the two states in both panes: `#{cursor_x}` sits at the suggestion's first column (2, after `❯` and a U+00A0 no-break space) and after the last character of typed text.
`fm_composer_cursor_at_text_start` (`bin/fm-composer-lib.sh`) owns that read and applies only to an unstyled agent-glyph row, so where colour exists the dim-style check stays the judge.
Before the change the monochrome suggestion read `pending` and the coloured one `empty`; after it, both read `empty` and real typed text reads `pending` in both.
The live guard submits prompts, so it spends model tokens and is opt-in; rerun it after any Claude Code upgrade:

```sh
FM_CLAUDE_SUGGESTION_LIVE=1 tests/fm-composer-claude-suggestion-live-e2e.test.sh
```

```text
ok - claude 2.1.323 (Claude Code): mono: a real prompt suggestion reads empty
ok - claude 2.1.323 (Claude Code): mono: real typed text reads pending
ok - claude 2.1.323 (Claude Code): colour: a real prompt suggestion reads empty
ok - claude 2.1.323 (Claude Code): colour: real typed text reads pending
```

The portable half is the `claude composer` cases in `tests/fm-tmux-agent-liveness.test.sh`, which draw the same unstyled row, with Claude's no-break space, in a real tmux pane and move only the cursor column or the row's colour.
Run the same day under both locales, `bash tests/fm-tmux-agent-liveness.test.sh` and `LC_ALL=C bash tests/fm-tmux-agent-liveness.test.sh` each ended:

```text
ok - claude composer: an unstyled suggestion with the cursor at its start reads empty
ok - claude composer: unstyled text with the cursor at its end stays pending
ok - claude composer: styled bright text stays pending even with the cursor at its start
```

Only tmux reports a cursor column, so Herdr, Zellij, cmux, Orca, and the other cursorless backends are unchanged by this rule: a monochrome Claude suggestion there reads as it did before.
The Claude launch-line clearing of `NO_COLOR` and `FORCE_COLOR` (`bin/fm-spawn.sh`) applies on every backend, which keeps the dim run those backends rely on.
Typed text with the cursor moved back to its start reads as a suggestion in a monochrome pane; no signal the cursor cannot see separates the two.

### Grok approval-titled bottom border

Recorded 2026-10-01; the shape was first observed on Grok 1.0.44 on 2026-09-29, on an idle composer the classifier then read as `unknown`. The classifier update was exercised again on 2026-10-15 against Grok 1.0.62; see the live-validation evidence below.
This is the second title shape the bordered family tolerates, and its geometry is the opposite of the Grok 1.0.5 case above: Grok 1.0.44 draws the title INSIDE the rounded bottom border at exactly the width of that box's own top border, and appends its approval mode after the model/effort title joined by a mid-dot - `╰── … ── Grok 4.7 (high) · always-approve ─╯`.
That mid-dot is neither the family's rule glyph nor printable ASCII, so under the rule as it stood the title left geometry residue, the idle pane classified `unknown`, the injection guard deferred, and `bin/fm-control.sh`'s guarded exit and relaunch refused to type `/exit` on a composer holding nothing.
The accepted delta is the suffix on the observed rounded family alone: `_fm_composer_titled_bottom_ok` requires exactly one trailing ` · always-approve` on a typed `Grok <model> (<effort>)` title, replaces that single mid-dot column with an ASCII `.` so nothing survives the residue test, and then accepts the rounded bottom border only at the aligned width.
Everything around it stays `unknown` by construction - a second mid-dot, a mid-dot outside this shape, another approval mode, another brand, an unlisted effort, or this suffix at any other width including Grok 1.0.5's overhang - so a release that renames the approval mode or moves the title back to an overhang falls back to the fail-safe verdict instead of fabricating an injectable composer.
Live validation ran 2026-10-01 on Grok 1.0.46 (2765805b9442) [stable], with follow-up validation on 2026-10-15 against Grok 1.0.62. The current-release run captured idle, draft, and cleared states at 120x40, plus idle panes at 80x30 and 220x50; the real tmux adapter, pending-input guard, and backend adapter reported empty/allow, pending/defer, then empty/allow, and styled Herdr and cursorless cmux/orca profiles agreed on those same captures. See run evidence for exact artifacts and commands; no prompt was submitted.
The same run's `FM_COMPOSER_MATRIX_LIVE=1 tests/fm-composer-matrix-live-e2e.test.sh` proved the real idle grok 1.0.46 composer `empty` through tmux and checked that the cursorless re-read was not `pending`.
The portable owner of the shape is `test_matrix_grok_144_approval_titled_bottom_border` in `tests/fm-composer-lib.test.sh`, which pins the `Grok 4.7 (high)` approval title's idle `empty` on tmux (with the cursor on either the content row or bottom border), herdr, and cmux/orca capability profiles, and typed `pending` on tmux and herdr only.
It also pins idle `empty` for `Grok 4.6` at all four efforts (`low`, `medium`, `high`, `xhigh`) on tmux only, `unknown` for the tested malformed titles on tmux, rejection of light, heavy, double, and ASCII approval-title boxes on tmux, herdr, and cmux/orca profiles, and Grok 1.0.5's three-column overhang still proving `empty` for a title without the suffix on tmux.
After a Grok upgrade, rerun that live guard and refresh both this record and the 1.0.5 note above: each accepted width is pinned to an observed release, the 1.0.5 overhang has never been live-verified, and neither the approval wording nor either width carries a guarantee across a release.

### 2026-09-20 claude 2.1.236 statusLine footer through Herdr

Verified on 2026-09-20 on macOS arm64 (Darwin 25.6.0) against Claude Code 2.1.236 running as Firstmate workers in Herdr 0.8.0 panes, read through Herdr's ANSI capture with its exact capability descriptor (`styled=1`, `cursor=0`, `identity=1`, `rows=20`).
Claude 2.x draws its composer as a bare `❯` + U+00A0 row between two solid `─` rules, and this home's configured statusLine plus Claude's permission-mode hint render on the two rows directly below the closing rule.
The statusLine's first glyph is `→` (U+2192), which is Cursor's own prompt glyph, so the cursorless "bottom-most shape wins" rule selected the statusLine as a bare composer at `kind=bare first=18 last=19` within the 20-row tail, read the statusLine and the hint row as wrapped typed input, and answered `pending` on a composer holding nothing.
`fm_task_inbox_ring` (`bin/fm-task-inbox-lib.sh`) defers on exactly that verdict, and `bin/fm-watch.sh`'s re-ring calls the same function, so both the first doorbell and every retry were skipped and the worker never saw the steer.

The capture is a read-only `herdr pane read <pane> --source recent --format ansi` of five live worker panes; each 20-row tail is fed to the shared classifier with the descriptor above, resolving the lazy identity sentinel with the pane's real `claude<TAB>idle` identity:

```sh
herdr --session default pane read w83:p2 --source recent --lines 200 --format ansi > claude-2.1.236-idle-herdr.ansi
bash -c '. bin/fm-composer-lib.sh
  caps=$(printf "styled=1\ncursor=0\nidentity=1\nrows=20")
  cap=$(tail -n 20 claude-2.1.236-idle-herdr.ansi)
  v=$(fm_composer_classify_screen "$caps" "$cap")
  [ "$v" != need-identity ] || v=$(fm_composer_classify_screen "$caps" "$cap" "" "$(printf "claude\tidle")")
  printf "%s\n" "$v"'
```

Observed output across the five live panes before the fix and then after it, in pane order `w83:p2`, `w84:p2`, `w87:p2`, `w7R:p2`, `w7W:p2`:

```text
pending pending pending pending pending
empty   empty   empty   pending pending
```

Three of the five composers were genuinely empty and every one of them was refused; the two that stayed `pending` after the fix really did hold text, and the extracted content names it exactly (`<65;77;27M` and `<65;77;27M5;77;27M`, stray SGR mouse reports left in the composer by a click in the pane).
That extraction is the disconfirming measurement: before the fix the extracted "pending text" for an empty composer was the statusLine itself (`bloomandhuda26 git:(...)× | Opus 5 (1M context) | ctx [█░░░░░░] 15% | ... ⏵⏵ bypass permissions on (shift+tab to cycle) · ← 1 agent`), never anything from the composer row, so the pane was never the disagreement - the judgement of it was.
The same panes accepted `fm_backend_send_text_submit` at the same moment because herdr's submit core confirms delivery from native `agent get` state and only falls back to the composer verdict when that state stays idle, so the working path never asked the question the doorbell's pre-send gate asks.

`test_matrix_claude_arrow_statusline_footer` in `tests/fm-composer-lib.test.sh` carries the shape with its statusLine and hint rows, and pins the two protections the fix must not remove: real unsubmitted text in that same composer under that same statusLine still reads `pending`, and so does the stray mouse report.
`test_composer_footer_demotion_needs_a_proven_pair` pins the three bounds of the demotion - a blank row ends the footer zone, a separator pair that closed over no agent-glyph row demotes nothing, and Cursor's half-block-bounded `→` composer is untouched - plus the strict posture that an unanchored statusLine row alone never proves an empty composer.
The footer zone is a property of any envelope a glyph row inside it proves, not of the separator pair specifically, so the same statusLine footer under claude's BORDERED composer (the shape a wide pane renders) is demoted identically; `test_composer_footer_zone_is_shape_independent` carries that box shape, asserts the statusLine is never the extracted composer content, and pins both counterweights - typed text inside that same box under that same footer still reads `pending`, and codex's startup banner, which holds no glyph row and therefore proves nothing, still yields to the live bare row drawn contiguously below it.

The demotion is deliberately ASYMMETRIC: `empty` is the only verdict that authorizes `fm-send` to type into a pane, so the rule may move a verdict toward refusing but never toward `empty`.
It therefore counts a footer zone only when every row in it is demonstrably furniture - omp's status row, a braille animation row, claude's permission-mode hint row (`⏵⏵ bypass permissions on`), or a row leading with an agent glyph OTHER than the one that proved the envelope, which is what the `→` statusLine is on a `❯` claude pane.
A run containing unclaimed activity (`Working on request...`, `→ ran npm test (3 failures)`) is not furniture in either row order and keeps invalidating the envelope above it, and a row leading with the SAME glyph the envelope was proven by (`❯ my typed draft`) is a live composer that keeps winning, so a visible draft is never overwritten.
`test_composer_footer_zone_refuses_rather_than_allows` pins both directions on the bordered-box and separator-pair shapes.

Coverage is the bordered box and the separator pair, the two shapes claude 2.x renders. The opencode left bar is wired into the same rule but is **unexercised**: every left-bar row this repo records leads with plain text, and opencode's own prompt character is `>`, a shell glyph deliberately outside the agent set, so no opencode shape recorded here can prove a left-bar envelope or open a footer zone beneath one.

The live refresh for this entry is the cursorless arm added to the composer-matrix guard, which re-reads each harness's already-proven-idle pane the way every non-tmux backend reads it and fails naming the harness and version when that read is `pending`:

```sh
FM_COMPOSER_MATRIX_LIVE=1 tests/fm-composer-matrix-live-e2e.test.sh
```

On 2026-09-20 that guard could not reach its new arm for either installed harness, and the same failures reproduce on the unmodified library: bare `claude` 2.1.236 opens the session picker rather than a session, and the guard's mid-budget Escape then quits it, while codex-cli 0.147.0 parks on a hooks-trust modal the guard correctly refuses to confirm.
The Herdr captures above are therefore this entry's live evidence, and the guard's claude arm owes a separate repair before it can refresh it.

### 2026-09-29 claude 2.1.284 named session through Herdr

Verified on 2026-09-29 on Linux x86_64 against Claude Code 2.1.284 in Herdr 0.9.1 panes of an isolated lab session, read through `fm_backend_composer_state herdr <session>:<pane>` with the adapter's real capture and identity probe.
A session started as `claude -n <name>` right-aligns that name in the rule above the composer (`───…─── <name> ─`), while the rule below stays solid.
Herdr supplies no cursor, and the cursorless scan accepted only solid rules, so it recorded the lower rule alone; a lone rule below the `❯` row made cursorless selection refuse, and the idle composer read `unknown`.
`inject_msg` in `bin/fm-supervise-daemon.sh` defers on anything but `empty`, so every away-mode escalation to a named Claude primary on Herdr deferred until the captain returned, without typing anything or writing its operational record.
The same named pane read `empty` on tmux, where the cursor row anchors the bare `❯` composer directly.

Before the fix, one variable at a time on idle panes:

```text
claude                                                      herdr: empty
claude -n <name>                                            herdr: unknown
CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false claude -n <name> herdr: unknown
claude -n <name>                                            tmux:  empty (typed text: pending)
```

The classifier now accepts a bare agent-glyph row sandwiched between a width-proven titled top rule and its solid closing rule (`_fm_composer_titled_rule_row` and `_fm_composer_bare_rule_sandwich` in `bin/fm-composer-lib.sh`, issues #5601 and #5558).
After the fix the named Herdr pane read `empty`, and the daemon's real injection path wrote the operational record, typed the doorbell, sent Enter, and confirmed the submit on that pane.
`test_matrix_claude_named_session_titled_rule` in `tests/fm-composer-lib.test.sh` pins idle, ghost-suggestion, typed, and extraction cases on every capability profile, the unnamed ghost case, and the Pi blank-row non-regression.
The composer-matrix guard's `claude-named` arm requires the cursorless read of a real named Claude pane to be exactly `empty`:

```sh
FM_COMPOSER_MATRIX_LIVE=1 tests/fm-composer-matrix-live-e2e.test.sh
```

```text
ok - claude-named (2.1.284 (Claude Code)): real idle composer classifies empty
ok - claude-named (2.1.284 (Claude Code)): the same idle pane read cursorless is not pending (verdict: empty)
```

### 2026-09-15 codex-cli 0.154.0 idle starfield and status footer through Herdr

Verified on 2026-09-15 on macOS arm64 (Darwin 25.5.0) against codex-cli 0.154.0 (model gpt-6-astra, fast mode) running as a Codex second mate inside a Herdr pane, read through Herdr's ANSI capture with its exact capability descriptor (`styled=1`, `cursor=0`, `identity=1`, `rows=20`).
Idle, codex 0.154 animates a braille starfield on the row above its bold `›` prompt row, on the `›` row behind the SGR-2 dim `Ask Codex to do anything` placeholder, and on the row below it, then draws a status footer reading `gpt-6-astra high fast · ~/Projects/purser · Launch Purser desk brief`.
The starfield cells are truecolor greys whose luminance runs from roughly 66 to 165, so the cells above the 128 ghost ceiling survive ghost stripping, and the footer is bright, non-blank, and carries no structural edge.

The capture is a read-only `herdr pane read <pane> --format ansi` of the live pane; its 20-row tail is fed to the shared classifier with the descriptor above:

```sh
herdr pane read w4Z:p2 --format ansi > codex-0.154-idle-herdr.ansi
bash -c '. bin/fm-composer-lib.sh
  caps=$(printf "styled=1\ncursor=0\nidentity=1\nrows=20")
  fm_composer_classify_screen "$caps" "$(tail -n 20 codex-0.154-idle-herdr.ansi)"'
```

Observed output on the same capture before the fix (`bin/fm-composer-lib.sh` at b85e28b5) and then after it:

```text
pending
empty
```

Before the fix the bare `›` shape extended its wrap region over the two rows beneath the glyph (`kind=bare first=17 last=19` within the 20-row tail), read the surviving starfield cells and the footer as wrapped typed input, and answered `pending`.
The steering doorbell (`fm_task_inbox_ring` in `bin/fm-task-inbox-lib.sh`) defers on exactly that verdict, so every ring for the pane was recorded as skipped and the marked request was reported as a missed delivery.
After the fix, braille-only rows bound the wrap region (the status footer sits beneath the starfield row, so the region never reaches it), starfield cells behind the placeholder are stripped from the glyph row, and the same capture reads `empty` under the Herdr and Zellij styled profiles and with a tmux cursor on the glyph row, while a plain (`styled=0`) capture still reads `unknown`, never `pending`.
A second read-only capture of the same pane, taken during the fix with a bright starfield cell drawn between the `›` and the placeholder, read `pending` before and `empty` after as well.
`test_matrix_codex_idle_starfield_furniture` in `tests/fm-composer-lib.test.sh` carries both samples byte-for-byte, the divergence (the same screen with letters in place of the starfield reads `pending`), and the over-stripping negatives (wrapped typed input, braille mixed with text, a typed row with a middle dot, and the footer or a starfield row alone).

The live guard that refreshes this entry launches the installed codex idle in an isolated tmux server and asserts `empty` through both the cursor-anchored tmux read and the cursorless styled read Herdr and Zellij use, naming codex and `codex --version` on failure; it is default-on wherever codex and tmux are installed and spends no tokens:

```sh
tests/fm-composer-codex-idle-live-e2e.test.sh
```

The verification machine runs its fleet on Herdr and has no tmux installed, so on 2026-09-15 that guard reported `skip: live: tmux absent` there, and the Herdr capture above is this entry's live evidence.
The guard also notes whether the starfield and the placeholder were actually drawn during its read, because codex need not animate them under every model or mode; a refresh on a tmux host should record that note beside the verdict rather than assume the starfield was exercised.

### 2026-09-18 OpenCode 1.18.31 idle cwd:branch furniture through tmux

Verified on 2026-09-18 on macOS arm64 (Darwin 25.5.0) against OpenCode 1.18.31 running as eight idle firstmate tmux workers in this home (the fm-deck-* panes of tmux session 0, 272x70), read through the tmux adapter's real styled capture and cursor row.
Idle, the left-bar composer holds no hint row: the pane's working directory and branch are drawn right-aligned inside the composer rows above the Build footer, wrapped over up to three rail-width fragments beginning near column 233 of 272 whose final fragment is drawn at the right end of the footer row itself, for this machine the string `~/.treehouse/harness-engineering-presentation-a32ea0/7/harness-engineering-presentation:fm/deck-07-failure-modes`.
The fragments are truecolor RGB 128,128,128 whose luminance is exactly 128, so they sit ON `FM_COMPOSER_GHOST_LUMA_MAX` and survive ghost stripping; blanking the below-floor path and footer rows did not change the earlier verdict, so the right-aligned fragments inside the composer rows were the whole cause.
The furniture is not a 1.18.31 layout change: upstream anomalyco/opencode#36457 (merged 2026-07-11) added it, every 1.18.x tag carries it, and the rendering block is byte-identical at the v1.18.4 and v1.18.31 tags apart from a spacer commit.
It is drawn whenever the pane has an active session and no higher-priority footer hint (workspace label, move progress, notice, or a custom hint), so the defect affects every OpenCode 1.18.x tmux worker from its first turn onward, not only this fleet and not only 1.18.31 (verified against the upstream source at those tags on 2026-09-20).

The previous read treated those fragments as unsent typed text, so `fm_tmux_composer_state` answered `pending` for every idle 1.18.31 worker, which skipped `fm-send`'s doorbell, the watcher's re-ring ladder, and `bin/fm-control.sh` exit/relaunch typing.
Read-only, using one idle worker pane:

```sh
fm_tmux_composer_state 0:fm-deck-07-failure-modes
```

Observed output on the same pane before the fix and after it:

```text
pending
empty
```

The same verdict held on deck-01 and deck-02 after the fix, and the byte-captured 20-row tail with its real `#{cursor_y}` is carried in `tests/fixtures/opencode-1.18.31-cwd/opencode-1.18.31-idle-cwd.ansi`.
The same day, the idle pane `0:fm-anvil-backlog-docs-hygiene` (272x70, `#{cursor_y}` 64) showed that a cwd:branch shorter than the rail wraps BOTTOM-aligned: its two upper composer rows were blank rail, the single fragment `~/.treehouse/anvil-99d6f9/2/anvil:fm/` sat directly above the footer row, and the footer row's right end carried `anvil-backlog-docs-hygiene`; that read-only capture is `tests/fixtures/opencode-1.18.31-cwd/opencode-1.18.31-idle-short-cwd.ansi` and answers `empty` too.
`test_matrix_opencode_leftbar_cwd_furniture` in `tests/fm-composer-lib.test.sh` asserts `empty` on both fixtures with the cursor anchored inside the furniture and on the cropped cursorless profiles, a left-edge typed line (prose and a path-shaped string alike) staying `pending`, and a right-aligned fragment that is not part of a `path[:branch]` staying typed.
`_fm_composer_leftbar_cwd_start` in `bin/fm-composer-lib.sh` recognises the run structurally - contiguous single-token rows immediately above the footer row whose gap after the bar exceeds half the region's width (the widest trimmed plain row across the region), whose TOPMOST fragment itself begins with `~/` or is an absolute path with a name after its leading slash, and whose fragments carry no whitespace - so a wrong call defers except the accepted residual: a lone whitespace-free path token typed so far right that its text starts beyond the region's midpoint in an otherwise empty composer; position, not shape alone, still decides.
The path start is checked on that top fragment's own bytes rather than on the concatenation, so a typed lone `~` directly above the rail stays an ordinary typed row.
A lone `/` (or a slash-only token) is deliberately not accepted, because a composer holding only `/` is the first keystroke of a slash command and must never read `empty`; a typed slash command such as `/exit` starts at the left edge and fails the position gate.
The footer row itself, tail fragment included, stays furniture through the existing last-row footer regex and is not read by the recognition.

### 2026-10-14 OpenCode 1.18.31 absolute cwd rail on a wide tmux pane

Verified on 2026-10-14 on Linux against OpenCode 1.18.31 tmux workers whose worktrees live under an absolute path outside `$HOME` (308-column panes), busy and idle alike.
The rail's first fragment is an absolute path (`/...`) drawn right-aligned on the composer row above the Build footer, and the `~/`-only start rule read every such worker `pending`, skipping the doorbell and refusing `bin/fm-control.sh` exit and relaunch.
Busy and idle read the same because the left-bar region ends at the composer's floor row and the `esc interrupt` status line below it is never examined.
The sanitized 20-row busy capture (cursor row 14 in the tail) and its idle twin are `tests/fixtures/opencode-1.18.31-cwd/opencode-1.18.31-busy-wide-abs-cwd.ansi` and `opencode-1.18.31-idle-wide-abs-cwd.ansi`; `test_matrix_opencode_leftbar_abs_cwd_furniture` asserts `empty` on both, `pending` for a right-aligned lone `/`, `/exit` and an absolute path typed at the left edge, and typed text above the rail, and that extraction excludes the rail fragment.
The opt-in live check runs OpenCode in a wide pane under `/tmp` and asserts `empty` mid-turn and idle:

```sh
FM_OPENCODE_ABS_CWD_LIVE=1 bash tests/fm-opencode-abs-cwd-rail-live-e2e.test.sh
```

Observed output with the widening, and the mid-turn verdict with the `~/`-only rule:

```text
ok - opencode mid-turn absolute cwd rail on a 300-column pane reads empty
ok - opencode idle absolute cwd rail on a 300-column pane reads empty
not ok - mid-turn absolute cwd rail read 'pending', want empty
```

The cursorless backends still defer: on a cursorless read (Herdr and Zellij) a full-pane capture of this version answers `unknown` because the status rail below the composer floor row is contiguous non-blank content the selector refuses to outrank, which is the strict posture and not this defect; and very narrow panes where the cwd rail starts in the left half of the row defer the same way.

### 2026-12-05 Oh My Pi named-profile status row and a restored doorbell

Verified on 2026-12-05 on Linux in private tmux servers, on a scratch `HOME` signed in to a ChatGPT subscription and running `openai-codex/gpt-5.6-luna`, against Oh My Pi 18.1.11, 18.22.2, and 19.4.4 release binaries checked against each release's `SHA256SUMS.txt`, and against 19.4.4 installed with `bun install -g @oh-my-pi/pi-coding-agent@19.4.4`.
Composer reads went through the real `fm_tmux_composer_state`, and through `fm_composer_classify_screen` with Orca's capability descriptor over the same pane's plain capture with blank rows elided, because Orca is not installed on that host.
Each read, with `tmux` on `PATH` a shim that runs `tmux -L <socket>` and `<target>` the omp pane:

```sh
bash -c '. bin/fm-tmux-lib.sh; fm_tmux_composer_state "$1"' _ <target>
bash -c '. bin/fm-composer-lib.sh; fm_composer_classify_screen "$(printf "styled=0\ncursor=0\nidentity=0\nblanks=elided\nrows=20")" "$(tmux capture-pane -p -t "$1" | grep -v "^[[:space:]]*$" | tail -n 20)"' _ <target>
```

With Firstmate's overlay (`.omp/fm-worker-overlay.yml`, `composer.shape: borderless`) the status row sits directly below the `❯` row.
Under `omp --profile pi-sub1`, 18.22.2 and 19.4.4 suffix the identity cell with the profile name, ` π-pi-sub1 · ◒ GPT-5.6 Luna · 📁 …/repro/wt · ⑂ master · ◫ 4.8%/272K ⟲ · (sub)`, while 18.1.11 still draws a bare ` π `.
That row read `empty` before this change only because its context cell ends in K; no model above 500K context was available on that host, so the `12.2%/1M` cell is pinned by `test_matrix_omp_profile_status_rows` in `tests/fm-composer-lib.test.sh` rather than a live capture.
A doorbell typed and submitted while a turn runs is queued (`1. : Firstmate instruction waiting: … └ Alt+↑ to edit`) and the composer reads `empty`; when the turn ends, omp submits it.
An Escape interrupt while the doorbell is queued puts it back into the composer, which then reads `pending` through tmux and `unknown` through the Orca read; C-u clears it to `empty`, and Enter submits it.
On a fresh session the composer row carries `⇧⇥ to change thinking effort` until the first prompt, and reads `pending` through tmux and `unknown` through the Orca read.
`bin/fm-control.sh`'s stop step now clears a composer holding only steering doorbell lines; the credentialed guard queues a doorbell behind a running turn on a real seat and relaunches it:

```sh
FM_OMP_CONTROL_LIVE=1 FM_OMP_CONTROL_LIVE_PROFILE=pi-sub1 bash tests/fm-control-omp-live-e2e.test.sh
```

Observed output on omp 19.4.4 (bun install, profile `pi-sub1`):

```text
ok - omp omp/19.4.4: without-extension secondmate relaunched (agent 2669292 -> 2679322)
ok - omp omp/19.4.4: with-extension secondmate relaunched (agent 2681675 -> 2694065)
ok - omp omp/19.4.4: a doorbell queued mid-turn does not block the relaunch (agent 2679322 -> 2715743)
ok - omp omp/19.4.4: ambiguous relaunch refused with exit 1; evidence <evidence-dir>
ok - omp omp/19.4.4: package-collision relaunch refused with exit 1; evidence <evidence-dir>
```

With the stop step's doorbell clear removed, the same guard fails on the queued-doorbell case:

```text
error: task without-extension's composer visibly holds pending text; refusing to type the /quit exit command because it would concatenate onto that text. Clear or submit the pending text, then retry 'relaunch'
```

### 2026-12-05 Claude interrupted-prompt restore

Verified on 2026-12-05 on Linux against Claude Code 2.1.337 in a private tmux server, on the host's subscription login, with a disposable `FM_HOME` and worktree under `/tmp`.
An Escape that lands before Claude has produced any reply to a submitted prompt cancels the turn and puts the prompt back into the composer 0.2 to 0.5 seconds later; once a tool call or reply has started, nothing is restored.
A composer read in that gap reads `empty`, and the same read after the restore reads `pending` with the whole operational-input doorbell as its text.
The restored doorbell wraps onto a second screen row in a 160-column pane, and each C-u clears only the row the cursor is on, so clearing it takes one press per row.
The native transcript keeps the cancelled doorbell as a user message with no reply after it.
Orca is not exercised with a real Claude on that host; `fm_composer_classify_screen` and `fm_composer_extract_selected_content` with Orca's capability descriptor (`styled=0 cursor=0 identity=0 blanks=elided rows=20`) over the same pane's plain capture read the restored doorbell `unknown` with its full text extracted, and read `empty` after the two C-u presses.
`bin/fm-control.sh`'s stop step now waits for the composer to settle after its interrupt and clears a composer holding only firstmate's own doorbell lines, steering or operational-input; the credentialed guard drives both orders against the real installed Claude:

```sh
FM_CLAUDE_CONTROL_LIVE=1 bash tests/fm-control-claude-stop-live-e2e.test.sh
```

Observed output:

```text
ok - claude 2.1.337 (Claude Code): exit clears a restored operational-input doorbell and stops the agent
ok - claude 2.1.337 (Claude Code): exit's own interrupt restores the doorbell, and exit still stops the agent (attempt 1)
```

Without the settle and the operational-input clear, the guard fails both cases: the restored case refuses with pending text, and the race case types `/exit` onto the restored doorbell, which Claude receives as a chat message, and reports `exit=unconfirmed`.

`test_relaunch_clears_a_restored_doorbell_and_stops_the_mismatch`, `test_relaunch_stops_clearing_when_text_appears`, `test_relaunch_refuses_to_exit_into_an_unsettled_composer`, and `test_relaunch_reports_a_mismatched_replacement_it_could_not_stop` in `tests/fm-control-relaunch.test.sh` pin these outcomes without a harness, and `test_held_doorbells_recognise_only_firstmate_operational_lines` in `tests/fm-task-inbox.test.sh` pins which composer text may be cleared.

## Steering-inbox doorbell

The steering channel's one behavioral assumption - a real worker agent follows the constant self-describing doorbell line (list the inbox, read and act on its records in numeric order, then `mv` each into `handled/`) - was verified on 2026-08-23 against every installed verified harness, on tmux 3.6a, macOS arm64, on an isolated private socket, driving the REAL `bin/fm-send.sh` end to end (durable record plus doorbell, with one mid-wait re-ring playing the watcher's role).

```sh
FM_SEND_INBOX_LIVE_E2E=1 tests/fm-send-inbox-doorbell-live-e2e.test.sh
```

Observed output (combined across the full run and the grok rerun after the advisory-skip narrowing landed):

```text
ok - claude (2.1.241 (Claude Code)): the doorbell reached a real worker, which acted and acked with the mv
ok - codex (codex-cli 0.147.0): the doorbell reached a real worker, which acted and acked with the mv
ok - opencode (1.18.21): the doorbell reached a real worker, which acted and acked with the mv
ok - pi (0.84.1): the doorbell reached a real worker, which acted and acked with the mv
# grok (grok 1.0.5 (5115b46bc909) [stable]): idle composer never classified empty; proceeding as production does (advisory check skips only on pending)
ok - grok (grok 1.0.5 (5115b46bc909) [stable]): the doorbell reached a real worker, which acted and acked with the mv
# harness absent, not verified here: kimi
ok - muse (Muse Code 0.2.1 (0.2.1-R1215.1)): the doorbell reached a real worker, which acted and acked with the mv
```

All six installed harnesses honored the doorbell contract with real model turns: each listed the inbox named by the doorbell, read its record, executed the instruction inside it, and acknowledged with the atomic `mv`.
Two findings from the run shaped the shipped behavior: an OpenCode vendor update modal swallowed the first doorbell and the single re-ring recovered it, which is exactly the watcher ladder's job; and grok 1.0.5's idle composer never classified `empty` in that run (the [Composer classification matrix](#composer-classification-matrix) owns the subsequent fix, its capture-only overhang evidence, and later live results), which motivated the ring's advisory pre-check not to skip on ambiguity - a doorbell into an ambiguous composer is a recoverable constant line, while skipping on ambiguity would starve steering for any harness the classifier cannot positively identify.
The current pending-composer ring contract is owned by `bin/fm-task-inbox-lib.sh`.
Kimi was not installed on the verification machine; its receive path is the same one-line-plus-shell contract, and the portable ladder and enqueue regressions in `tests/fm-task-inbox.test.sh` and `tests/fm-send-inbox.test.sh` cover every harness-independent half.
This guard is the refresh command after any harness upgrade; it spends a small number of real tokens per installed harness, reports an absent harness explicitly, and refuses a run that verified nothing.

The doorbell no longer prints the inbox's absolute path, so its length no longer grows with the home's depth.
It names the inbox as `"$FM_TASK_INBOX"`, which `bin/fm-spawn.sh` exports into every launch as the absolute `state/<task>.inbox` path, followed by the short `<task>.inbox` name; the brief's full path remains the fallback for a worker launched without that export.
The guard now launches each worker with `FM_TASK_INBOX` exported and no brief, so the worker must resolve the inbox from the doorbell and its environment alone.
It is the refresh command for that shape, which has not yet been recorded live here.
The run below, on 2026-09-30 on tmux 3.6, Linux (WSL2), with the same command, covered the earlier brief-primed shape, whose doorbell named only the short `<task>.inbox` name and whose guard gave each worker the brief's steering-inbox sentence before the steer:

```text
ok - claude (2.1.285 (Claude Code)): the doorbell reached a real worker, which acted and acked with the mv
ok - codex (codex-cli 0.157.0): the doorbell reached a real worker, which acted and acked with the mv
ok - opencode (1.18.33): the doorbell reached a real worker, which acted and acked with the mv
# harness absent, not verified here: grok
# harness absent, not verified here: kimi
# harness absent, not verified here: muse
```

OpenCode needed `FM_SEND_INBOX_LIVE_TIMEOUT=560` because its configured model was still mid-turn at the default 240 seconds.
Pi 0.87.1 was installed but not verified: its configured model returned an account error (`The 'gpt-5.6-sol' model is not supported when using Codex with a ChatGPT account`) before it read the inbox.

## Waiting-worker command ceilings

The `# Waiting` section of the ship and scout briefs (`bin/fm-brief.sh`) has a worker hold every external wait inside one blocking shell command, bounded by what its harness lets one command run.
That section is generated only when `config/wait-no-turns` is present.
Those bounds were read from the installed vendor code on 2026-09-11, macOS arm64, with Pi 0.85.1, codex-cli 0.154.0, and Claude Code 2.1.268.

```sh
grep -n "Timeout in seconds" "$(npm root -g)/@earendil-works/pi-coding-agent/dist/core/tools/bash.js"
strings -n 20 "$(readlink -f "$(command -v codex)")" | grep -o "Non-empty writes default to [^.]*; empty polls wait [^.]*\."
strings -n 8 "$(readlink -f "$(command -v claude)")" | grep -oE '=120000,[A-Za-z0-9_$]+=600000;' | head -1
```

Observed output:

```text
28:    timeout: Type.Optional(Type.Number({ description: "Timeout in seconds (optional, no default timeout)" })),
Non-empty writes default to 250 ms and cap at 30000 ms; empty polls wait 5000-300000 ms by default.
=120000,ARo=600000;
```

Pi's bash tool runs a command with no time limit unless the call passes `timeout`, so the brief asks for at most 2700 seconds, which stays under the watcher's 3600-second busy-turn bound.
Codex yields a still-running command back to the model, and one empty `write_stdin` poll then waits up to 300000 ms.
Claude Code's Bash tool defaults to 120000 ms and accepts at most 600000 ms; `BASH_DEFAULT_TIMEOUT_MS` and `BASH_MAX_TIMEOUT_MS` override those two values.

Claude Code also constrains the shape of a wait, not only its length, so the brief has to name the shape that is allowed rather than only forbid the ones that are not.
Run as separate Bash tool calls on 2026-09-14 with Claude Code 2.1.268:

```sh
until [ -e /tmp/fm-wait-probe ]; do sleep 30; done   # ran to completion, rc=0
sleep 61; echo "rc=$?"                               # rc=0
sleep 40; echo "checked at $(date +%s)"              # rc=0
```

An earlier `sleep 60` chained ahead of a status check was refused before execution, with a message pointing at `Monitor` with an until-loop and at `run_in_background: true`, and adding "Do not chain shorter sleeps to work around this block".
The blocking foreground `until` loop is therefore the wait a Claude Code worker may use, and it is what the brief names, because the refusal's own `run_in_background` suggestion is the one shape a waiting worker must not take: a backgrounded call returns at once and so does not wait at all.
The brief's portable regression is `tests/fm-brief.test.sh`; rerun these commands after upgrading any of the three harnesses and update the numbers in the brief when they move.

## Gemini

The Gemini crewmate adapter was verified on 2026-09-04 with gemini-cli 0.58.0 on Linux, Node v24.20.0, tmux 3.4.
Every check below ran in throwaway scratch worktrees against the real CLI; no task worktree was used and no agent was left running.
The credential was supplied only through the `GEMINI_API_KEY` environment variable and its value appears nowhere in this record.

### Trust options are not equivalent

The refusal an untrusted launch produces, and its headless exit status:

```sh
gemini -p 'say OK'; echo "rc=$?"
```

```text
Gemini CLI is not running in a trusted directory. To proceed, either use `--skip-trust`, set the `GEMINI_CLI_TRUST_WORKSPACE=true` environment variable, or trust this directory in interactive mode.
rc=55
```

Both documented options clear that refusal, but only one loads project configuration.
The A/B below ran twice in ONE worktree carrying a project `AfterAgent` hook, with the same config home and the same prompt, changing only the trust mechanism:

```text
--skip-trust                 project-hook-fired=NO   untrusted-warnings=0   turn=✦ ECHO
TRUST_WORKSPACE=true         project-hook-fired=YES  untrusted-warnings=0   turn=✦ FOXTROT
```

`gemini skills list` names the cause directly in the untrusted case:

```text
Skipping project agents due to untrusted folder. To enable, ensure that the project root is trusted.
Project hooks disabled because the folder is not trusted.
```

This is why `bin/fm-spawn.sh` launches with `GEMINI_CLI_TRUST_WORKSPACE=true` and why `--skip-trust` must not be substituted for it.

### Busy signal

A full turn was captured every two seconds. The status row above the separator carries the one ASCII token, and the phase text beside it is model-generated:

```text
busy_1 | 1 |  ⠸ Thinking... (esc to cancel, 1s)
busy_5 | 1 |  ⠸ Begin Counting Methodically (esc to cancel, 9s)
busy_6 | 1 |  ⠇ Continue Enumerating Concepts (esc to cancel, 11s)
busy_7 | 0 |
busy_12 | 0 |
```

The idle capture taken before the prompt also contained no `(esc to cancel,`.
Because the phase text varies per turn and the spinner is braille, neither is usable; `(esc to cancel,` is the only stable rendered token, and the adapter uses the semantic hooks below as its actual state source.

### Hook lifecycle

`BeforeAgent`, `AfterAgent`, `SessionStart`, and `SessionEnd` were registered on one probe that appends its event name, then driven through a normal turn, an Escape interrupt, and `/quit`:

```text
--- after startup ---   SessionStart
--- mid-turn ---        SessionStart, BeforeAgent
--- after INTERRUPT --- SessionStart, BeforeAgent, AfterAgent
--- after /quit ---     SessionStart, BeforeAgent, AfterAgent, SessionEnd, SessionEnd
```

Two facts the adapter depends on come from that run: `AfterAgent` closes a turn that was CANCELLED, not only one that completed, and `SessionEnd` fired TWICE for a single `/quit`, so the repeated idle event must be harmless.
The `AfterAgent` payload carried the worktree as `cwd`, which is what binds a hook to its task:

```text
keys: ['cwd', 'hook_event_name', 'prompt', 'prompt_response', 'session_id', 'stop_hook_active', 'timestamp', 'transcript_path']
hook_event_name = AfterAgent
stop_hook_active = False
prompt = 'Say the single word CEDAR and stop.'
```

On the cancelled turn the same payload carried `prompt_response = '[no response text]'`.

### Autonomous end-to-end worker

One throwaway worker was launched exactly as the spawn launches one - positional brief, `-y`, workspace trust - and observed from start to idle:

```text
t=5s   (esc to cancel, 2s)
t=30s  busy marker present
idle at ~34s, busy marker count 0
worker-output.txt: DELIVERED
turn-end hook fires: 1
```

Its pane showed `✓ WriteFile worker-output.txt → Accepted (+1, -0)` with no approval gate, confirming `-y` runs unattended, and `Executing Hook: fm-turn-end` in the status row after the turn.

The adapter was then driven through the REAL `bin/fm-spawn.sh` and `bin/fm-control.sh` against a real Gemini pane in an isolated home:

```text
spawned gm-e2e harness=gemini kind=ship mode=no-mistakes yolo=off window=... worktree=...
hooks installed by spawn (state/<id>.gemini-settings.json): ['BeforeAgent', 'AfterAgent', 'SessionEnd']
t=4s   state: working · source: pane · harness busy (gemini-hook)
t=8s   state: working · source: pane · harness busy (gemini-hook)
after turn: v1 gen=... state=idle source=gemini-hook event=after-agent
e2e-output.txt: SEAWORTHY
interrupt-delivered gm-e2e harness=gemini backend=tmux verified=agent-alive cancel=unconfirmed
after interrupt: v1 gen=... state=idle source=gemini-hook event=after-agent
stopped gm-e2e harness=gemini backend=tmux endpoint=... worktree=...
```

The interrupt line is the one worth keeping: `AfterAgent` closed the record on a CANCELLED turn, which is why a gemini interrupt needs no `fm-interrupt` fallback event.
A single Escape on a long turn printed `ℹ Request cancelled.`, dropped the busy token, and left the agent running; `/quit` then exited with status 0 and printed `To resume this session: gemini --resume <session-id>`, and resuming by that id restored the full transcript.

### Identity markers

Env var NAMES were read from a real Gemini tool process launched under a Claude primary; no value of `GEMINI_API_KEY` was read.

```text
GEMINI_CLI=[1]
AI_AGENT=[claude-code_2-1-260_agent]
TRUSTWS=[true]
CLAUDECODE=[1]
```

`GEMINI_CLI` is unset in the launching environment, so it is Gemini's own; `CLAUDECODE` is inherited, which is why `bin/fm-harness.sh` tests `GEMINI_CLI` first.
`AI_AGENT` carried the CLAUDE primary's value and is therefore an inherited launcher marker, never a Gemini identity.

Ancestry cannot substitute for the marker on this platform:

```sh
node -e 'const{execSync}=require("child_process");console.log(execSync("ps -o comm= -p "+process.pid).toString().trim())'
```

```text
MainThread
```

The shipped CLI is a node bundle, so its live process never presents as `node` and neither ancestry arm matches it.

The same shape breaks pane liveness, which the end-to-end run surfaced as a hard refusal rather than a silent wrong answer:

```text
error: task gm-e2e's endpoint reads 'ambiguous' rather than a positively classified state; refusing to send a lifecycle key into an unattributed endpoint
```

A live gemini pane's foreground group read `comm=MainThread` and `argv0=/home/<user>/.local/node/bin/node`, so `bin/fm-gemini-lib.sh` now identifies it from argv[1] instead.
After that change the same endpoint classified `alive` while the worker ran and `dead` once it exited, so the rule is not simply always positive.
`tests/fm-gemini-harness.test.sh` pins that boundary so it is not later documented away, and `tests/fm-busy-adapter-wiring.test.sh` drives the generated hooks through the real writer and classifier.

```sh
bin/fm-test-run.sh tests/fm-gemini-harness.test.sh tests/fm-busy-adapter-wiring.test.sh
```

### Credential wedge and its blast radius

With no resolvable credential the pane wedges on `Enter Gemini API Key` rather than failing.
That dialog is a credential FIELD, so lifecycle text sent to a wedged pane is submitted into it and stored.
Observed after an ordinary exit was delivered to such a pane: a `~/.gemini/gemini-credentials.json` (mode 0600) appeared that had not existed before, and a later credential-less run stopped refusing cleanly and instead reached the API:

```text
before: rc=41  When using Gemini API, you must specify the GEMINI_API_KEY environment variable.
after : rc=1   API key not valid. Please pass a valid API key.  (API_KEY_INVALID)
```

Clearing that stored credential restored both behaviours:

```text
GEMINI_API_KEY=<from the operator's own store> gemini --skip-trust -p 'Reply with exactly the word NOVEMBER.'  ->  NOVEMBER  rc=0
env -u GEMINI_API_KEY gemini --skip-trust -p hi                                                              ->  rc=41
```

The adapter reference records the operational rule this produces: never drive lifecycle text into a gemini pane showing that dialog; treat it as a credential blocker and retire the endpoint instead.
The credential must also be present before the session-provider daemon starts, since a long-lived tmux or Herdr server hands panes the environment it was started with.

### Settings placement

Firstmate's hooks are NOT written into the worktree's `.gemini/settings.json`, because unlike Claude's `settings.local.json` that path is the project's own committed settings file.
They go to a firstmate-owned `state/<id>.gemini-settings.json` reached through `GEMINI_CLI_SYSTEM_SETTINGS_PATH`.
Two measurements support that choice.
Hooks from the system layer fired under `--skip-trust` in an untrusted folder, so the busy contract does not depend on the trust decision:

```text
=== events (UNTRUSTED workspace, --skip-trust) ===
BeforeAgent
AfterAgent
```

And hook arrays MERGE across layers rather than overriding, so a project's own hooks keep running alongside firstmate's:

```text
=== which AfterAgent hooks ran (trusted workspace, both layers define AfterAgent) ===
PROJECT
SYSTEM
```

A second end-to-end spawn against a project that already committed its own `.gemini/settings.json` confirmed the file was untouched, that `git status` reported only the worker's own new output file, and that teardown removed firstmate's settings file:

```text
t=4s   state: working · source: pane · harness busy (gemini-hook)
t=8s   state: working · source: pane · harness busy (gemini-hook)
after turn: state=idle source=gemini-hook event=after-agent
e2e2-output.txt: ANCHOR
project .gemini/settings.json: {"context":{"fileName":"GEMINI.md"}}   (unchanged)
interrupt-delivered gm2 harness=gemini backend=tmux verified=agent-alive cancel=unconfirmed
stopped gm2 harness=gemini backend=tmux
teardown gm2 complete; state/gm2.gemini-settings.json removed
```

### Not verified

Gemini as a PRIMARY or SECONDMATE runtime is unverified and is refused by `bin/fm-spawn.sh`: no wake protocol exists under `docs/supervision-protocols/` and no turn-end guard adapter was built or exercised.
No reasoning-effort axis was found; `gemini --help` on 0.58.0 exposes no effort, reasoning, or thinking flag, so the record-and-omit contract applies.

## Herdr

The compatibility floor is protocol 14.
The whole real-Herdr lane's latest active verification uses both Herdr 0.7.4 protocol 16 and Herdr 0.8.0 protocol 19 on macOS aarch64, while focused Herdr 0.7.5 protocol 17, earlier protocol-16, protocol-14, and 0.7.3 evidence is retained where it defines current behavior or fallbacks.
Protocol 17 keeps every protocol-16 feature gate satisfied; the event and workspace-move floors remain 16.
Default-on presentation projection has its own floor at Herdr 0.8.0, protocol 19, verified below.

Core read-only probes:

```sh
herdr --version
herdr status --json | jq -c '{client:.client.protocol,server:.server.protocol}'
herdr api schema --json | jq -c '.schemas.subscription_event["$defs"].SubscriptionEventKind.enum'
```

Observed protocol-16 compatibility shapes:

```text
herdr 0.7.5
{"client":17,"server":17}
["pane.output_matched","pane.agent_status_changed","pane.scroll_changed"]
```

The CLI matrix was checked directly:

| Guarantee | Command shape | Result |
| --- | --- | --- |
| Explicit session routing | `herdr <verb> ... --session <name>` | Reached the named session even while another server was running. |
| Literal send | `herdr pane send-text <pane> <text> --session <name>` | Left text unsubmitted until Enter. |
| Keys | `herdr pane send-keys <pane> enter|escape|ctrl+c --session <name>` | Enter and Escape worked; Ctrl-C interrupted foreground work. |
| Capture | `herdr pane read <pane> --source recent --lines N` | Small N could return empty below viewport height; a 200-line request plus local trim was stable. |
| Viewport capture | `herdr pane read <pane> --source visible` | Verified on 2026-09-17 against Herdr 0.8.0 (protocol 19): `herdr pane read --help` documents `--source <SOURCE>` with `[possible values: visible, recent, recent-unwrapped, detection]`; `--source visible` exited 0 and returned 51 lines (the viewport) while `--source recent --lines 200` returned 200. This is the viewport-only read behind `fm_backend_herdr_visible_capture`, which Kimi's trust-dialog gate requires. |
| Styled viewport capture | `herdr pane read <pane> --source visible --format ansi` | Verified on 2026-09-26 against Herdr 0.9.0 with Claude Code 2.1.283: the flag pair exited 0 and returned the viewport with SGR attributes intact, which is the styled read behind `fm_backend_herdr_visible_capture_ansi` that ghost/placeholder stripping needs (see "Claude exit behind the slash-command popup" below). |
| Native state | `herdr agent get <pane>` | Working and done transitions were visible on some harnesses; live Claude Code 2.1.236 on Herdr 0.8.0 kept `agent_status=idle` for an entire landed turn, including a multi-second tool call, so submit confirmation falls through to the shared composer verdict. Native `busy` remains positive activity evidence, while native `idle` cannot close a turn and the adapter's semantic lifecycle decides worker state. |
| Restart | guarded named-session stop then start | Workspace, tab, pane, and labels persisted; the agent process and registration did not. |
| Close | `herdr pane close <pane> --session <name>` | The exact one-pane task tab closed; closing a final tab could remove the workspace. |

All destructive verification used `bin/fm-herdr-lab.sh` with a non-default `fm-lab-` name and a byte-identical default-session tripwire.
No ambient `herdr server stop` command is a supported test operation.

### Paired-Orca remote secondmate on a Linux host

Measured 2026-12-07 from a macOS parent (Orca 1.4.290) against hetzner-ax102 (Linux, Orca 1.4.290, Claude Code 2.1.337), the guarantee behind `fm-spawn.sh <id> --backend orca --secondmate` on a remote route: the host's own Orca secondmate spawn runs the seat as a terminal carrying the remote home's account pin and Firstmate environment, which an `orca agent launch` chat cannot (it takes no environment, and `orca account select` is host-wide).
Read from `/proc/<pid>/environ` of the launched `claude` on the host:

```text
CLAUDE_CONFIG_DIR=<config/claude-account root>
FM_HOME=<remote home>
FM_TASK_INBOX=<remote home>/state/parent-route/<id>.inbox
FM_LOCK_HOLDER=<id>
```

Current doorbell delivery follows the Orca arm of `fm_task_inbox_ring` in [`bin/fm-task-inbox-lib.sh`](../../bin/fm-task-inbox-lib.sh): `fm_backend_orca_doorbell_agent_live` in [`bin/backends/orca.sh`](../../bin/backends/orca.sh) (a listed agent, or an unlisted local connected writable terminal proven to hold a live interactive harness process), then one host-local `terminal send --enter`.
`tests/fm-send-remote-delivery.test.sh` and `tests/fm-backend-orca.test.sh` pin that route with synthetic transport.
The dated environment measurement above does not verify the current doorbell path.
Refresh the remote route with a live round trip after an Orca or harness upgrade.

### fm-remote server birth and login-keychain access

Measured 2026-09-09 on macOS 26 (Darwin 25.6.0) aarch64 with Claude Code 2.1.266 and Herdr 0.9.0, the guarantee behind `bin/fm-remote-herdr-guard.sh` and the doctor's `herdr-server` check: login-keychain access follows the audit session a process was born into, never the launch shape or the shell.

Same user, same `HOME`, same login keychain item, three births, probed with `launchctl managername`, `getaudit_addr` (a compiled probe), `security find-generic-password -a "$USER" -w -s "Claude Code-credentials"` (output withheld), and `claude auth status`:

| Birth | `managername` | audit session | `security ... -w` | `claude auth status` |
| --- | --- | --- | --- | --- |
| `gui/501` LaunchAgent, bare `ProgramArguments`, `launchctl bootstrap` + `kickstart -k` mid-session | Aqua | asid 100038 (the `gui/501` asid), `HAS_GRAPHIC_ACCESS HAS_TTY HAS_CONSOLE_ACCESS HAS_AUTHENTICATED` | exit 0 | `loggedIn: true` |
| `gui/501` LaunchAgent, `zsh -l -c 'exec ...'`, same reload | Aqua | asid 100038, same flags | exit 0 | `loggedIn: true` |
| `user/501` LaunchAgent (`LimitLoadToSessionType=Background`), same reload | Background | asid 100056, flags `0x0` | exit 36 `User interaction is not allowed.`, item metadata still readable | `loggedIn: false`, `authMethod: none` |

Claude Code 2.1.266 maps that exit 36 (and 44) to "no keychain data" and reads `~/.claude/.credentials.json` instead; with a stale file it prints `Failed to authenticate: OAuth session expired and could not be refreshed` (interactive: `Login expired · Please run /login`).

Candidate birth markers were read with `ps -Eww -o command= -p <pid>` for own-uid processes, noting that macOS hides the environment of Apple platform binaries such as `/bin/sleep` and that a herdr server is never one.

```text
launchd-born herdr server (child of launchd, gui/501):  XPC_SERVICE_NAME=org.nix-community.home.herdr-server  no SSH_*
SSH-born herdr server (child of `herdr --session fm-remote remote-client-bridge` under `sshd-session: user@notty`):  SSH_CLIENT=... SSH_CONNECTION=...  no XPC_SERVICE_NAME
```

`XPC_SERVICE_NAME` identifies a launchd label but does not identify its domain, because the Background `user/501` job also carried that variable while lacking keychain access.
The owner classifier therefore accepts that label only when `launchctl print gui/<uid>/<label>` identifies the owner pid or the label is loaded in `gui/<uid>` but not `user/<uid>`.
`XPC_SERVICE_NAME=0`, including a value inherited by a herdr live-handoff child, remains unknown.
`FM_REMOTE_JOB_ACTIVE=1` proves the Aqua worker only when `dev.firstmate.remote-job` is loaded in `gui/<uid>` but not `user/<uid>`.

The SSH-born row was read on the remote host whose `dev.firstmate.herdr.fm-remote` job showed `state = spawn scheduled`, `runs = 239`, `last exit code = 1` and a log repeating `error: herdr server is already running`: herdr's remote attach had started the session's server as its own child before the login session existed, and launchd's copy lost the socket on every retry.
`pgrep -f` did not list the herdr server's argv on macOS; `lsof -U -a -c herdr -F pn` named the socket owner.

A separate foreground-supervision check ran on 2026-09-09 on macOS 26 (Darwin 25.6.0) with Herdr 0.9.0 using the throwaway Aqua launch agent `dev.fm-rca.herdr-fg`.
Its `ProgramArguments` ran `/run/current-system/sw/bin/zsh -l -c "exec /etc/profiles/per-user/kunchen/bin/herdr server --session fm-lab-fg-90381-18985"`, with `KeepAlive={SuccessfulExit=false}` and `ThrottleInterval=10`, after `launchctl bootstrap gui/501 <plist>` and `launchctl kickstart -k gui/501/dev.fm-rca.herdr-fg`.
`launchctl print gui/501/dev.fm-rca.herdr-fg` reported `state = running` and `pid = 4806`.
`lsof -U -a -c herdr -F pn` named pid 4806 as the owner of `~/.config/herdr/sessions/fm-lab-fg-90381-18985/herdr.sock`.
`ps -o pid,ppid,command -p 4806` reported `4806 1 /etc/profiles/per-user/kunchen/bin/herdr server --session fm-lab-fg-90381-18985`, and its environment carried `XPC_SERVICE_NAME=dev.fm-rca.herdr-fg`.
No other herdr process existed for that session, and after 15 seconds the job remained running with pid 4806.
After a guarded `herdr session stop`, the job reported `state = not running` and `last exit code = 0`, and it stayed at rest through the throttle interval.
A second `launchctl kickstart -k gui/501/dev.fm-rca.herdr-fg` started pid 45574, which was also the new socket owner.
This proves that `herdr server` remains in the foreground as the launchd job, so the guard's final `exec` supplies the intended supervision and the earlier server that survived `launchctl bootout` was the unrelated SSH-bridge-born process.

`bin/fm-test-run.sh tests/fm-remote-herdr-guard.test.sh` pins the resulting decision table against real marker-carrying processes, and `tests/fm-remote-doctor.test.sh` pins the doctor's verdicts on the same markers.

### Client selection

Measured 2026-09-08 on a macOS aarch64 host running a Herdr 0.9.0 server (protocol 22) for the `fm-remote` session while `~/.local/bin/herdr` still held the self-updated 0.8.2 client (protocol 20) ahead of the Nix-managed 0.9.0 client on the remote-job `PATH`.

```sh
~/.local/bin/herdr --version
~/.local/bin/herdr pane get wCY:p2 --session fm-remote; echo "rc=$?"
~/.local/bin/herdr status --json --session fm-remote | jq -c '{c:.client.protocol,s:{running:.server.running,protocol:.server.protocol,compatible:.server.compatible}}'
herdr status --json --session fm-remote | jq -c '{c:.client.protocol,s:{running:.server.running,protocol:.server.protocol,compatible:.server.compatible}}'
```

```text
herdr 0.8.2
{"id":"cli:pane:get","error":{"code":"protocol_mismatch","message":"client protocol 20 is older than server protocol 22; upgrade the Herdr client before using this command"}}
rc=1
{"c":20,"s":{"running":true,"protocol":22,"compatible":false}}
{"c":22,"s":{"running":true,"protocol":22,"compatible":true}}
```

The refusal is a JSON error on stderr with exit 1 and empty stdout, and both client generations report `.server.compatible` and `.server.protocol` per named session, which is what the selection in `bin/backends/herdr.sh` reads.
`tests/fm-backend-herdr.test.sh` pins the bypass, same-process same-session caching, cross-session isolation, forced reselection, and both status shapes against fakes; `tests/fm-backend-herdr-smoke.test.sh` refreshes the real status normalization against the installed binary's running lab server.

### Session directory

Measured 2026-10-15 on Linux x86_64 with Herdr 0.9.5, reading only `status`: the default and an empty `sessions/probe` session under a fresh `XDG_CONFIG_HOME` with no server, then the host's running `firstmate` session.

```sh
herdr --version
d=$(mktemp -d /tmp/hx.XXXXXX); mkdir -p "$d/herdr/sessions/probe"
for s in default probe; do XDG_CONFIG_HOME="$d" herdr --session "$s" status --json | jq -c --arg d "$d" '{session: .server.session, running: .server.running, socket: (.server.socket | sub("^" + $d; "$XDG_CONFIG_HOME"))}'; done
herdr --session firstmate status --json | jq -c --arg h "$HOME" '{session: .server.session, running: .server.running, socket: (.server.socket | sub("^" + $h; "~"))}'
HERDR_SOCKET_PATH=/tmp/xx/zz.sock herdr --session default status --json | jq -c '.server.socket | sub("^" + env.HOME; "~")'
```

```text
herdr 0.9.5
{"session":null,"running":false,"socket":"$XDG_CONFIG_HOME/herdr/herdr.sock"}
{"session":"probe","running":false,"socket":"$XDG_CONFIG_HOME/herdr/sessions/probe/herdr.sock"}
{"session":"firstmate","running":true,"socket":"~/.config/herdr/sessions/firstmate/herdr.sock"}
"~/.config/herdr/herdr.sock"
```

A session whose server is stopped still reports its socket, the socket's directory is the session directory `herdr session list --json` reports as `session_dir`, it follows `XDG_CONFIG_HOME`, and an inherited `HERDR_SOCKET_PATH` does not move it under `--session`, so the [externally managed server](../herdr-backend.md#externally-managed-servers) markers stay readable through a restart without an extra Herdr call.
The `status` read created nothing under the fresh config directory.
`tests/fm-backend-herdr.test.sh` pins the marker behavior against fakes.

### Submit confirmation

Measured 2026-08-19 against Herdr 0.8.0 and Claude Code 2.1.236 in an isolated `fm-lab-` session.

`herdr agent get` reported `agent_status=idle` on every sample across a landed one-word turn and an 8-second `sleep` tool call, while the pane rendered `Pontificating…` then `Sock-hopping… (11s · ↓ 234 tokens)`.
`fm_backend_herdr_send_text_submit` therefore cannot treat native idle as proof of a swallow.
The portable regressions in `tests/fm-backend-herdr.test.sh` and `tests/fm-composer-lib.test.sh` pin the verdicts: native idle plus a cleared composer is delivery, proven pending plus idle is a swallow, and proven pending plus a generating busy signal is a queued Enter.
Refresh the live Claude proof with:

```sh
FM_HERDR_SUBMIT_CONFIRM_LIVE=1 tests/fm-herdr-submit-confirm-live-e2e.test.sh
```

Observed 2026-08-19:

```text
ok - live Herdr submit confirm: Claude Code (2.1.236 (Claude Code)) on herdr 0.8.0 reports empty for a landed idle steer
```

### Named Claude wrapped input

Portable regressions verified 2026-11-09 under Bash 5.3.20, modeling the named-composer wrapping observed on Claude Code 2.1.319 / Herdr 0.8.2.
They require the shared composer extraction to preserve a complete payload wrapped across two rows under a session-titled top rule, and the adapter to submit it once without clearing it.
The title and closing rule must have matching widths; continuation rows must be contiguous, nonempty and indented, with no intervening border or status furniture.
Plain multirow classification retains its conservative `unknown` verdict.

Portable refresh:

```sh
bash tests/fm-composer-lib.test.sh
bash tests/fm-backend-herdr.test.sh
```

```text
ok - matrix: a named claude session's titled top rule proves its composer; pi stays unchanged
ok - fm_backend_herdr_send_text_submit: a complete wrapped payload in a named Claude composer is submitted, not cleared
```

Live confirmation measured 2026-11-09 against Claude Code 2.1.319 / Herdr 0.8.2, with isolated code pinned at `b633d252` and Claude launched with `--name labmate`.
The named, wrapped inbox doorbell was submitted and acknowledged without a manual poke.
The measured remote command below abbreviates only the isolated code path as `$ROOT` and the scratch home as `$LAB_HOME`; the surrounding real-SSH transport and named-lab setup are described in [the verification evidence](https://github.com/pearson-tfl/firstmate/pull/27).

```sh
FM_HOME="$LAB_HOME" /bin/bash -x "$ROOT/bin/fm-send.sh" labmate "This is an explicitly no-action doorbell test. Read and acknowledge this inbox record only; do not start any work or change anything else. Reply briefly that the test was received."
```

Observed submit trace and real-agent output:

```text
+ verdict=empty
● Doorbell test received. Message 004 was the only one waiting; it asked for acknowledgement
  and no work, so I took no action beyond moving it to handled/.
```

The maintained live refresh command remains `FM_HERDR_SUBMIT_CONFIRM_LIVE=1 tests/fm-herdr-submit-confirm-live-e2e.test.sh`.
Its first submit uses a named Claude session and captures the typed payload before any Enter, requiring both the titled top rule and an indented continuation row.
A pane wide enough not to wrap fails the guard rather than passing without exercising the wrapped-composer path.

### Claude exit behind the slash-command popup

Measured 2026-09-26 against Herdr 0.9.0 and Claude Code 2.1.283 in an isolated `fm-lab-` session.

Typing `/exit` makes Claude Code render its command popup between the composer and the pane bottom: about 19 menu rows below a solid rule pair, with the footer row last.
The composer row lands outside a bounded 20-row tail of the pane, so the adapter's bounded composer reads reported the composer as empty while it actually held `/exit`.
The pre-Enter payload proof then judged the typed command unsent, pressed Ctrl+U, and reported `send-failed` without ever pressing Enter, so `bin/fm-control.sh exit` never exited the worker (and `bin/fm-secondmate-restart.sh` inherited the failure through its exit step).

The fix captures the FULL VISIBLE VIEWPORT for every herdr adapter composer read (`pane read --source visible [--format ansi]`, `fm_backend_herdr_composer_state` and `fm_backend_herdr_composer_content`): the composer is by definition inside the viewport, and the viewport is the one bound that always contains it.
The shared inbox pending-line confirmation read (`bin/fm-task-inbox-lib.sh`) stays a bounded tail on every backend, herdr included; its payloads are task lines, not slash commands, so the popup shape does not arise there.
The popup rows sit below the composer's closing rule, which is a structural edge row, so the shared classifier still selects only the composer and the menu rows never read as typed text.
Verified live in the lab: with the popup up the state read answers `pending` (previously `empty`) and the payload proof returns `/exit` (previously empty), the submit presses Enter, and the Claude process exits, leaving the shell prompt.
Growing the window only adds rows above the composer, so the bottom-most-shape selection, the footer zone, and every previously passing verdict are unchanged.

Portable regressions (they fail against the bounded-tail reads and pass against the viewport reads):

```sh
tests/fm-backend-herdr.test.sh
```

```text
ok - fm_backend_herdr_composer_state: a slash-command popup cannot hide a typed composer
ok - fm_backend_herdr_send_text_submit: a typed slash command hidden behind its popup is still proven and submitted
```

Live guard (third scenario of the opt-in guard, verifying the agent actually exited):

```sh
FM_HERDR_SUBMIT_CONFIRM_LIVE=1 tests/fm-herdr-submit-confirm-live-e2e.test.sh
```

```text
ok - live Herdr submit confirm: Claude Code (2.1.283 (Claude Code)) on herdr 0.9.0 proves and submits a typed /exit behind its command popup
```

### Claude background-task exit picker

Measured 2026-10-05 against Claude Code 2.1.289 in an isolated tmux session.
The Herdr lab was not running, so the Herdr path is covered by the existing fakes.
Typing `/exit` while a background shell is still running opens a picker whose selected row is "Exit and stop tasks" and whose footer is "Enter to confirm · Esc to cancel".
That screen still classifies as pending, the same verdict as unsubmitted composer text.
A second Enter would confirm the selected row.
The picker is recognised by its recorded structure only: the heading on its own line, then the selected row alone on its row, with `Enter to confirm · Esc to cancel` as the last non-blank row.
Measured 2026-12-05 against Claude Code 2.1.337 (Haiku 5.5) in a scratch Orca 1.4.290 terminal on Linux: the picker lists one row per background task between its heading and its options, and with 18 background shells Orca's 20-row composer read began below the heading.
Exit then waited out its stop timeout and reported `exit=unconfirmed` with the agent still alive in the picker.
The picker is therefore also recognised without its heading when its last non-blank rows are exactly `❯ 1. Exit and stop tasks`, `2. Move to background and exit`, `3. Stay`, and the footer; with that rule the same 18-shell seat was refused as blocked on the picker.
A short pane does not reproduce the loss on tmux, because Claude then collapses the list to its first rows and `… +<n> items`.
The live guard's tall-picker case refreshes this on a 60-row tmux pane, cutting the real screen to the bottom 20 non-blank rows and failing if that window still holds the heading:

```sh
FM_CLAUDE_CONTROL_LIVE=1 bash tests/fm-control-claude-stop-live-e2e.test.sh
```

On 2026-12-05 on Linux with Claude Code 2.1.337 it printed, as its last line:

```text
ok - claude 2.1.337 (Claude Code): exit refuses the tall background-task picker, and its bounded window without the heading is still named
```

Without the heading-free rule the same case printed `not ok - claude 2.1.337 (Claude Code): tall picker: the bounded window of the real picker is not named`.
The same strings quoted above a normal composer, as a diff, this note, or a test fixture shows them, are not a picker.
Submit retries now stop after the Enter that opened the picker and report unknown.
A typed submit to a pane that already shows the picker types nothing and sends no Enter.
Measured 2026-12-10 against Claude Code 2.1.345 in a throwaway Orca terminal: the footer is lowercase (`enter to confirm · esc to cancel`); both casings match.
`fm-control.sh labexit exit` printed `stopped labexit harness=claude backend=orca` and `background-work=shell · ahrexitdlg live-proof hang`, and the agent was gone (zsh prompt) instead of waiting out the 60s stop timeout.
The live guard's tall-picker case now expects that confirm-and-record outcome when re-run.
Current `exit`/`relaunch` behaviour on this dialog is owned by [`docs/agent-control.md`](../agent-control.md).
A submit can return before any read sees the picker, so exit keeps reading during the stop wait and confirms the picker when it appears rather than timing out.
Exit does not treat a stopped agent whose pane still shows the picker text as blocked on a prompt.
The watcher reads the picker with the same matcher on the stale-path capture it already takes for a worker.
A worker pane parked on it keeps the ordinary stale triage and schedule, and its plain stale reason and its final wedge escalation reason name the picker after `blocked-on-prompt:`; the deferral, dead-record, and declared-wait recheck reasons do not.
A second mate stays off that path, and a finished worker in away mode is handled as before.
That watcher and away-daemon reporting is covered by fakes in `tests/fm-watch-triage.test.sh` and `tests/fm-daemon.test.sh`, not by a live measurement.
No recorded screen was available for a model-downgrade confirmation, an MCP approval, or a Claude exit confirmation other than this picker, so those dialogs are not covered.

### Prune and respawn

The real label-collision reproduction is owned by:

```sh
HERDR_LAB_HELPER=bin/fm-herdr-lab.sh \
  tests/fm-backend-herdr-prune-safety-e2e.test.sh
```

Observed guarantee: a pre-existing captain-owned workspace with a seed-shaped tab was adopted for routing but its tab was never eligible for prune because the current create call did not return that seed id.

Restart-husk replacement is owned by:

```sh
HERDR_LAB_HELPER=bin/fm-herdr-lab.sh \
  tests/fm-backend-herdr-respawn-idem-e2e.test.sh
```

Observed guarantee: a restored no-agent tab was replaced create-before-close, while a registered live agent caused refusal.

### Launcher workspace placement

Herdr exports its pane identity into every process it manages, checked on 2026-07-30 against Herdr 0.7.5 protocol 17 inside a guarded lab pane:

```sh
HERDR_LAB_HELPER=bin/fm-herdr-lab.sh
"$HERDR_LAB_HELPER" run "$LAB" pane run "$PANE" "sh -c 'env | grep ^HERDR | sort > /tmp/env.txt'"
```

```text
HERDR_ENV=1
HERDR_PANE_ID=w1:p1
HERDR_SESSION=fm-lab-fm-herdr-env-pro-65961-25535
HERDR_SOCKET_PATH=/Users/kunchen/.config/herdr/sessions/fm-lab-fm-herdr-env-pro-65961-25535/herdr.sock
HERDR_TAB_ID=w1:t1
HERDR_WORKSPACE_ID=w1
```

This complete injection shape is verified only for Herdr 0.7.5.
Firstmate requires both `HERDR_PANE_ID` and `HERDR_SOCKET_PATH` before accepting claimed launcher ancestry.

`pane get` reports the pane's current owning tab and workspace, which is what placement resolves from; the injected `HERDR_TAB_ID` and `HERDR_WORKSPACE_ID` are creation-time snapshots and are not read as current identity:

```sh
"$HERDR_LAB_HELPER" run "$LAB" pane get w1:p1 | jq -c '.result.pane | {pane_id,tab_id,workspace_id}'
```

```text
{"pane_id":"w1:p1","tab_id":"w1:t1","workspace_id":"w1"}
```

Placement is owned by:

```sh
HERDR_LAB_HELPER=bin/fm-herdr-lab.sh \
  tests/fm-backend-herdr-launcher-workspace-e2e.test.sh
```

Observed guarantees on 2026-07-30 against Herdr 0.7.5 protocol 17:

```text
ok - real herdr E2E: with one 'firstmate' workspace and no herdr parent, a crewmate still lands in this home's own workspace without stealing focus
ok - real herdr E2E: the normal unique-label path is unchanged when the launcher's own pane identifies the workspace
ok - real herdr E2E: presentation spaces still create the isolated child workspace and bind it under the launcher's exact parent, without stealing focus
ok - real herdr E2E: with two 'firstmate' workspaces, a worker spawned from inside the second one lands in that exact workspace
ok - real herdr E2E: the duplicate-labeled sibling workspace is left entirely untouched and focus is preserved
ok - real herdr E2E: with a duplicated home label, a projected worker still hangs off the launcher's exact workspace and the sibling stays untouched
ok - real herdr E2E: an ambiguous home label with no launcher identity refuses before any worker endpoint exists
ok - real herdr E2E: a launcher pane that no longer exists refuses before any worker endpoint exists
ok - real herdr E2E: a secondmate launching its own worker gets the same exact-workspace guarantee, and its same-labeled sibling is untouched
ok - real herdr E2E: a --secondmate launch still stands up that secondmate's own workspace instead of inheriting the launcher's
ok - real herdr E2E: teardown closes only the worker's own pane and leaves the launcher, its workspace, and the same-labeled sibling intact
```

That suite's headline case runs `bin/fm-spawn.sh` inside a real Herdr pane, so the parent identity comes from Herdr's own injection rather than a composed environment.
Cross-session and contradictory bindings are covered deterministically in `tests/fm-backend-herdr.test.sh`, which can script a second server's socket without provisioning one.

### Per-home and presentation topology

Per-home behavior is owned by:

```sh
HERDR_LAB_HELPER=bin/fm-herdr-lab.sh \
  tests/fm-backend-herdr-workspace-per-home-e2e.test.sh
```

Observed guarantee: the primary and secondmate used distinct home workspaces, a child launched by the secondmate stayed in that secondmate workspace, list-live remained home-scoped, and exact cleanup did not affect sibling homes.

The complete projection suite ran on 2026-07-21 against Herdr 0.7.4 protocol 16:

```sh
HERDR_LAB_HELPER=bin/fm-herdr-lab.sh \
  tests/fm-backend-herdr-presentation-e2e.test.sh
```

Observed guarantees included:

```text
ok - real Herdr lab: primary and two secondmate homes each own a top-level contiguous child block
ok - real Herdr lab: concurrent primary/A/B spawns stay session-locked with zero focus drift
ok - real Herdr lab: session lock contention from a secondmate home falls back flat with no journal
ok - real Herdr lab: legacy projection labels and flat secondmate tabs are left unmigrated
ok - real Herdr lab: multi-home exact-pane teardowns restore captain focus without workspace close authority
ok - real Herdr lab validation completed on Herdr 0.7.4 with the default-session tripwire intact
```

The suite also covers lost or failed move responses, restart husks, missing and duplicate tokens, manual renames, concurrent cleanup, and exact focus restoration.

The mandatory projection suite ran again on 2026-07-24 against Herdr 0.7.5 protocol 16:

```sh
HERDR_LAB_HELPER=bin/fm-herdr-lab.sh \
  tests/fm-backend-herdr-presentation-e2e.test.sh
```

Observed restart-reclaim guarantees:

```text
ok - real Herdr lab: Hi Bit and Wheelhouse-style same-identity restarts reclaim one nested space with exact focus and idempotence
ok - real Herdr lab: secondmate restart binding and reclaim stay isolated to the exact child home and parent
ok - real Herdr lab: concurrent cross-home recoveries replace exact husks under one session lock with no focus drift
ok - real Herdr lab: missing, renamed, and duplicate tokens trigger zero destructive or adoptive calls, and live duplicate risk refuses launch
ok - real Herdr lab validation completed on Herdr 0.7.5 with the default-session tripwire intact
```

The projection suite ran again on 2026-08-04 against Herdr 0.8.0 protocol 19 for the default-on flip, where an absent `config/herdr-presentation-spaces` enables the projection and the value `off` opts out; since 2026-08-05 an absent file enables the projection only at or above the 0.8.0 floor recorded under "Presentation version floor" below, and `on` is the explicit opt-in that survives the floor:

```sh
HERDR_LAB_HELPER=bin/fm-herdr-lab.sh \
  tests/fm-backend-herdr-presentation-e2e.test.sh
```

Observed default and opt-out guarantees:

```text
ok - real Herdr lab: an opted-out spawn retains the Stage 1 Herdr command sequence with zero ordering calls
ok - real Herdr lab: a home that configured nothing is projected by default
ok - real Herdr lab: the primary presentation setting inherits into real secondmate homes
ok - real Herdr lab validation completed on Herdr 0.8.0 with the default-session tripwire intact
```

The projected spawn in that run used the historical empty opt-in file, so a home that had already enabled the projection keeps it without any migration step.
One concurrent cross-home recovery case refused under contention on a loaded machine and passed on an immediate rerun; recovery-path presentation lock contention remains a deliberate hard refusal by default rather than a flat fallback, which default-on makes reachable from any Herdr home.
Callers that need concurrent recoveries to serialize can pass `fm-spawn.sh --herdr-resume-lock-wait`.
The flag applies to a fresh ship or scout spawn, and the multi-task path forwards it to each per-pair spawn.
It has no effect on `--relaunch` and `--secondmate`, because those paths take no exact-resume presentation-order lock.
That run measured the default-on projection on Herdr 0.8.0 only, while the focus-flash regression below was last run on 0.7.5 before the flip, so neither run covered a defective release under default-on projection; the version floor and the focus-flash suite's Part C close that gap.

The restored-shell session-start cleanup ran on 2026-07-24 against Herdr 0.7.5 protocol 17:

```sh
HERDR_LAB_HELPER=bin/fm-herdr-lab.sh \
  tests/fm-herdr-session-cleanup-e2e.test.sh
```

Observed guarantee: one exact home-local, journal-correlated, one-tab and one-pane childless idle shell was closed after restoration while the exact non-target focus and default fleet session remained unchanged, and a repeat run was a no-op.

### Workspace-removal focus safety

The focus-flash regression ran on 2026-08-05 against both Herdr 0.7.5 protocol 17 and Herdr 0.8.0 protocol 19 on macOS aarch64, with the 0.7.5 run using the pinned upstream release binary first on `PATH`:

```sh
HERDR_LAB_HELPER=bin/fm-herdr-lab.sh \
  tests/fm-backend-herdr-focus-flash-e2e.test.sh
```

Observed output on Herdr 0.7.5:

```text
ok - old path: the explicit last-pane close of a non-focused workspace stole focus (w3	w3:t1 -> w2	w2:t1)
ok - mitigation: every in-operation sample preserved exact focus while the doomed workspace was removed
ok - mitigation: no explicit close and no corrective focus were needed on the defective release
ok - fallback: a doomed pane holding a persistent child exhausts the proof and takes the plain explicit close
ok - fallback on a defective release: a bounded wrong-focus window of 4 samples was fully restored to the anchor
ok - version floor: herdr 0.7.5 protocol 17 remains conservatively below the floor with steal_live=1
ok - version floor: an unconfigured home falls back flat on herdr 0.7.5 and the explicit opt-in still projects
evidence: herdr=0.7.5 protocol=17 steal_live=1 floor_verdict=1 default-session-tripwire=armed
```

Observed output on Herdr 0.8.0:

```text
ok - old path note: this Herdr release preserves focus across the explicit close; continuing with outcome-only assertions
ok - mitigation: every in-operation sample preserved exact focus while the doomed workspace was removed
ok - fallback: a doomed pane holding a persistent child exhausts the proof and takes the plain explicit close
ok - fallback on a focus-preserving release: the plain explicit close preserved exact focus throughout
ok - version floor: herdr 0.8.0 protocol 19 is at or above the floor and preserves focus
ok - version floor: an unconfigured home stays projected on herdr 0.8.0 and the explicit opt-in agrees
evidence: herdr=0.8.0 protocol=19 steal_live=0 floor_verdict=0 default-session-tripwire=armed
```

The same guarded named-lab command passed on 2026-09-03 against Herdr 0.8.2 after this regression joined the required `real-herdr-gated` lane.
It reported `steal_live=0 floor_verdict=0 default-session-tripwire=armed`, with the fleet's default session unchanged before and after.

Part C is the case the suite could not reach before: a doomed pane whose shell holds a persistent background child fails the lone-idle-shell proof on every sample, so the plan takes the plain explicit close, in the geometry where the closing workspace's right neighbour is a spacer rather than the focused anchor.
On 0.7.5 that fallback exposed a bounded four-sample wrong-focus window and restored the anchor exactly; on 0.8.0 the same fallback exposed none, which is why default-on projection is floored at 0.8.0 rather than mitigated further below it.
The suite also cross-checks its own Part A measurement against the floor classifier on whatever release it runs, so a drifted protocol-to-release mapping fails there rather than silently gating on the wrong thing.

### Attached foreground viewer

A pseudo-terminal registers as a Herdr foreground client only when its window grid is non-zero.
`script` and a bare `pty.fork()` from a non-tty parent both start at 0x0, which is why PR #4131 could validate only the detached half of the teardown focus guard and left its four attached-client scenarios untested.
The guarded `viewer start` path fixes the pty at the proven 40-row by 120-column grid, sets that size on the master fd before the fork, and scrubs inherited `HERDR_*` variables, which makes the attached scenarios reachable from a headless runner.

Measured on 2026-09-11 against Herdr 0.9.0 protocol 22 on macOS 26.5.2 aarch64 with Python 3.14.6:

```sh
HERDR_LAB_HELPER=bin/fm-herdr-lab.sh \
  tests/fm-herdr-attached-viewer-live-e2e.test.sh
```

```text
ok - attached viewer: a pty sized before the fork registers as a real Herdr foreground client
ok - attached viewer: a live client on the target tab refuses the close and keeps the pane
ok - attached viewer: focus moving onto the target between planning and mutation still blocks the close
ok - attached viewer: a close preserves the fresh non-target focus the viewer moved to
ok - attached viewer: the projection seeded-tab prune refuses while a live client watches it
ok - attached viewer: detaching releases the refusal, so the guard tracks the client and not the pointer
```

Both halves of the recipe are load-bearing, and each was measured by removing it from the helper and re-running the guard on the same host and release.
Dropping the `TIOCSWINSZ` call and dropping the environment scrub each left startup reporting `no_foreground_client`, followed by the guard failure:

```text
not ok - could not attach a real foreground Herdr viewer over a sized pty
```

Re-run this guard after every Herdr upgrade.
A release that changed the foreground-client contract, the window-grid requirement, or the nested-viewer refusal would fail here first, and the detached regressions would keep passing while saying nothing about it.

### Presentation version floor

Default-on presentation projection is floored at Herdr 0.8.0.
The floor's structural signal is the selected running server's protocol number, falling back to the client protocol only when that selected session positively reports no running server, and the release mapping was measured on 2026-08-05 by running each pinned upstream macOS aarch64 release asset's own `status --json` through the guarded lab helper:

| Release | Reported version | Protocol | Carries both upstream focus fixes | Floor verdict |
|---|---|---|---|---|
| v0.7.3 | 0.7.3 | 16 | no | below |
| v0.7.4 | 0.7.4 | 16 | no | below |
| v0.7.5 | 0.7.5 | 17 | no | below |
| preview-2026-07-21-0f10e1453a7f | 0.7.5-preview.2026-07-21-0f10e1453a7f | 17 | no | below |
| preview-2026-07-29-44b3adb12552 | 0.7.5-preview.2026-07-29-44b3adb12552 | 18 | yes | below |
| preview-2026-08-04-d78e3d3b5126 | 0.8.0-preview.2026-08-04-d78e3d3b5126 | 19 | yes | above |
| v0.8.0 | 0.8.0 | 19 | yes | above |

No build lacking both fixes reaches protocol 19, and every pre-fix build tops out at 17, so protocol 19 is a safe structural expression of the 0.8.0 floor.
The one post-fix build below it is a preview that still reports a 0.7.5 version, so it is conservatively treated as below the floor, which costs a preview build its projection and never lets an unfixed build through.
The 2026-08-05 named-lab cross-version probe started a server from Herdr 0.7.5 and queried it with the installed 0.8.0 client; status reported client version 0.8.0 protocol 19, server version 0.7.5 protocol 17, server running true, and server compatible false.
That ordinary post-upgrade shape proves the running server owns the focus behavior, so the unconfigured default composes client and selected-server verdicts conservatively and rechecks after server ensure before publishing a journal or creating a workspace.

Refresh this table with the opt-in guard, which re-downloads the pinned assets, verifies their digests, and fails naming any release whose reported version, protocol, or verdict has moved:

```sh
FM_HERDR_VERSION_FLOOR_LIVE_E2E=1 tests/fm-herdr-version-floor-live-e2e.test.sh
```

The classifier itself, the config preference it composes with, and the one-warning-per-release behavior are pinned portably with no Herdr installed:

```sh
tests/fm-backend-herdr.test.sh
```

Observed guarantees: every measured release classifies as the table records; either the protocol or the version signal alone carries an at-or-above verdict, and each divergent pair flips once the carrying signal is removed; client and running selected-session server verdicts compose conservatively, an unreadable server-running state and losing both release signals report indeterminate and fall back flat, the default is rechecked after server ensure before projection publication, an unconfigured home is projected only at or above the floor, an explicit `on`, including the historical empty opt-in file, is honored below it, and the below-floor warning is emitted once per home per detected release rather than once per spawn.

The whole real-Herdr lane was run on 2026-08-05 against both the CI-pinned Herdr 0.7.4 protocol 16, which is below the floor, and Herdr 0.8.0 protocol 19, which is at it:

```sh
HERDR_LAB_HELPER=bin/fm-herdr-lab.sh bin/fm-test-run.sh --lane real-herdr-gated
```

Both runs reported `family=real-herdr-gated count=11 failed=0`.
The projection suite's unconfigured-home case is release-aware rather than pinned to one outcome, so it proves the projected default on 0.8.0 and the flat fallback with its naming warning on 0.7.4:

```text
ok - real Herdr lab: a home that configured nothing is projected by default on herdr 0.8.0
ok - real Herdr lab: a home that configured nothing falls back flat on below-floor herdr 0.7.4 with one naming warning
```

Every other case in that suite uses an explicit opt-in or opt-out, so the floor leaves them unchanged on both releases.

Direct lab probes on 2026-07-28 established the removal rules the emptying-close plan relies on, each verified with `workspace list` focus reads around one mutation in a guarded `fm-lab-` session:

- An explicit `pane close` that emptied a non-focused workspace moved focus off the focused workspace in both before-focus and after-focus geometries.
- Ending a workspace's lone shell preserved the focused workspace exactly when the dying workspace sat behind it or the focused workspace was last, and moved focus to the focused workspace's right neighbor otherwise.
- The production focus-preserving close in the dangerous geometry repositioned the doomed workspace, ended its proved shell, and left every concurrent focus sample on the exact anchor with no corrective `tab focus` issued.

Two real-hardware conditions were required for the pane-death path to engage and are now encoded in the adapter and its unit fixtures: BSD `ps` reports a login shell's `comm` as `-zsh`, and an idle shell transiently hosts a prompt helper (starship) as a second foreground process immediately after a `workspace.move` relayout, which the bounded settle window absorbs.

The rules match the v0.7.5 tag source (`close_selected_workspace` reassigns focus from the closing workspace's index; `handle_pane_died` only clamps the stale focused index), and the upstream default branch resolves both paths by workspace id (PR #1877, commit `165dca45`, for the explicit close; PR #1912, commit `a979916`, for pane death), so the plan degrades to a harmless reorder-then-remove once a release carries them.

The full projection and restored-shell suites were re-run on 2026-07-28 on Herdr 0.7.5 with the updated close path; the presentation suite completed with `real Herdr lab validation completed on Herdr 0.7.5 with the default-session tripwire intact`, and the restored-shell cleanup guarantee above was unchanged.

The teardown-level record-retention gate was verified on 2026-07-28 with metadata fixtures and a live contending lock holder:

```sh
tests/fm-teardown.test.sh
tests/fm-backend-herdr.test.sh
```

Observed guarantees: a contended presentation lock refused the teardown before the isolated copy was returned, with the task branch, every durable record, and the endpoint intact and no pane close attempted; the retry after the contention cleared returned the copy, closed the pane under the lock, and removed the records; an unknown structured-presence result after an attempted projected close retained the journal and every record with a nonzero exit; and every presence-gate mode accepted only a structured not-found as gone.

The same fixtures verified three further boundaries on 2026-07-29: missing or malformed endpoint identity and an unparseable pane presence refused record removal with everything retained; the SIGKILL escalation re-read the exact pane's process information and refused to signal when a different shell pid owned the pane, falling back to the plain close with the original process untouched; and a reposition whose removal then failed on every path restored the exact original workspace order through a second verified move and reported the close as failed.

The teardown fixture was re-run on 2026-07-31 after extending the same fail-closed boundary through forced secondmate cleanup, including recursive cleanup of a nested secondmate whose Herdr grandchild close remains unconfirmed.

Observed output:

```text
ok - forced secondmate teardown preflights every Herdr child before cleanup mutation
ok - forced secondmate teardown retains Herdr child identity until exact pane disappearance
ok - forced teardown retains a nested secondmate home and its grandchild's Herdr identity when the grandchild close is unconfirmed
```

### Composer and operational input

Real captures verified these active distinctions:

- Claude and Codex use bare `❯` and `›` agent composers.
- Pi uses content between complete separator rows and requires exact native Pi identity.
- Dim or faint suggestion text is ghost content, while normally styled text is pending input.
- Grok dark truecolor placeholders are ghost content, while bright truecolor typed input remains pending.
- On a kiro pane only, a near-achromatic truecolor run up to `FM_COMPOSER_GHOST_GRAY_LUMA_MAX` is ghost content, while a chromatic glyph at similar luminance stays real; every other harness keeps the shared ceiling, so Claude's grey slash-command input stays typed input.
- On a kiro pane only, a 256-colour index is luminance-tested as ghost content inside the 232-255 greyscale ramp, whose RGB is fixed by definition; every other index, and every index on another harness, is not tested at all.
- On a real Herdr 0.9.5 pane running kiro-cli 2.35.1, the idle composer reads `empty` when the caller names `kiro` and `pending` otherwise, so the harness must be named for every kiro composer read; [Kiro CLI adapter verification](kiro.md#2026-10-29-re-verification-on-kiro-cli-2351) owns the run.
- A bare shell prompt has no safe agent-composer container and is unknown.
- Codex 0.154's idle braille starfield rows are composer furniture, with the dated Herdr evidence and refresh command in [Composer classification matrix](#composer-classification-matrix).

`tests/fm-composer-ghost.test.sh`, `tests/fm-composer-lib.test.sh`, and the Herdr composer cases pin the exact captured ANSI bytes.
The U+2063 operational and routed-request separators were exercised through a real Pi-on-Herdr path; the byte-exact active regression is:

```sh
FM_SEND_MARKER_HERDR_E2E=1 \
  tests/fm-send-secondmate-marker-herdr-e2e.test.sh
```

### Native blocked event

The protocol-16 event path was measured on 2026-07-11 with Herdr 0.7.3 and Python 3.13:

```sh
HERDR_LAB_HELPER=bin/fm-herdr-lab.sh \
  tests/fm-backend-herdr-eventwait-smoke.test.sh
```

Observed output:

```text
ok - real herdr: events.subscribe capability gate passes
ok - real herdr: a driven idle->blocked transition returns the blocked record in 0.129s
ok - real herdr: the watcher fast-path enqueues a stale wake naming the task window
```

Polling remained active and is covered as the fallback for capability, connect, subscribe, and repeated reader failure.

### Agent lifecycle control

Herdr is one of the two backends whose recovery-grade agent-state classifier the control plane may trust ([agent-control.md](../agent-control.md)), so its lifecycle gating is measured against the real binary; reverified 2026-08-08 on Herdr 0.8.0, and first measured 2026-08-02 on Herdr 0.7.5 with identical results:

```sh
tests/fm-control-herdr-smoke.test.sh
```

Observed output, refreshed 2026-09-10 on Herdr 0.9.0 after the stale-registration fix (the two stale-registration lines are recorded under "Stale agent registration" below):

```text
ok - real herdr: exit on a pane with no registered agent is idempotent success
ok - real herdr 0.9.0: a gone session reads recoverable while a live pane and a malformed target do not
ok - real herdr: a drifted agent-free shell returns to its worktree and reuses the same endpoint
ok - real herdr: interrupt refuses when herdr's own agent registry reports no agent
ok - real herdr: interrupt delivers the harness's key and proves the agent survived it
ok - real herdr: no control verb removed the endpoint or the task's local copy
ok - real herdr 0.9.0: a registration Herdr keeps after its agent exits reads stale-agent and recovers as dead
ok - real herdr: exit on a pane with a stale registration is idempotent success
ok - real herdr: a stale registration no longer blocks relaunch, and the endpoint and local copy survive
ok - real herdr: an agent that does not stop fails closed instead of being reported as stopped
```

The registry read through `herdr pane report-agent` is the same source `fm_backend_herdr_agent_state` classifies, and since 2026-09-10 that registration counts as an agent only while `pane process-info` shows a harness process behind it, so the guard backs the registration with a real process named like a harness (using `fm_agent_standin` from [`tests/lib.sh`](../../tests/lib.sh)) and then stops that process, with no real harness launched.
That command is the guard that refreshes this record; run it after every Herdr upgrade rather than trusting the version above.

For Pi on Herdr 0.9.0, `herdr agent get` reflects whether the agent process remains live; its registration does not persist merely because the pane and parent shell do.
A Pi launched as a child of the pane shell (not via `exec`) that then `/quit`s or is SIGKILL'd leaves the pane and shell in place, and `agent get` returns `agent_not_found`.
A sibling live idle Pi stays `agent=pi` with `agent_status=idle`.
`fm_backend_herdr_pane_agent_state` maps that `agent_not_found` leftover shell to `no-agent` and `fm_backend_herdr_agent_state` maps it to `dead` (relaunch-allowed), while the live idle pane stays `alive`.
`herdr pane get` `.agent_status` can still read `idle` after the occupant is gone; liveness is `agent get`, never that pane field.

```sh
tests/fm-backend-herdr-agent-exit-shell-e2e.test.sh
```

Refresh that live pair after every Herdr upgrade. Observed 2026-09-10 on Herdr 0.9.0 / protocol 22 with Pi 0.82.0 in an isolated `fm-lab-` session:

```text
ok - agent get distinguishes leftover-shell (dead/no-agent) from live idle Pi
ok - pane get agent_status lag cannot keep an exited occupant classified alive
```

### Endpoint recovery classification

Measured 2026-09-10 on macOS aarch64 against Herdr 0.9.0 (protocol 22) in an isolated `fm-lab-` session.

An endpoint recorded in a session whose server is not running cannot be read by any operational call, and `status` is the one command that answers with a body instead of refusing:

```sh
herdr pane get w1:p2 --session fm-lab-never-started
herdr status --json --session fm-lab-never-started | jq -c "{running: .server.running, status: .server.status}"
```

```text
{"id":"cli:pane:get","error":{"code":"server_not_running","message":"no herdr server is running at /Users/kunchen/.config/herdr/sessions/fm-lab-never-started/herdr.sock; run `herdr session attach fm-lab-never-started` to start or attach it"}}
{"running":false,"status":"not_running"}
```

`fm_backend_herdr_agent_state` therefore settles an uninterpretable pane read with `.server.running` rather than with the `server_not_running` error code, which keeps the verdict working across the supported range: the field is present on 0.8.2 protocol 20 and 0.9.0 protocol 22 alike (measured in "Client selection" above), while the code is not.
Only that recovery-grade read is widened; the husk classifier under it stays strict, because it licenses closing panes.
Observed in the lab, in one run:

```text
live agent-free pane                 dead
endpoint in a session with no server missing
malformed target                     unreadable
```

The same run drove `bin/fm-spawn.sh --relaunch` against a real Herdr pane whose shell had been moved outside its recorded worktree: the shell was told once to return, ended in the recorded worktree, and the replacement was launched into the SAME pane, leaving one task tab.

Herdr 0.8.x is not installed on this host, so protocol-20 coverage is structural plus the adapter fixture exercising both response shapes; it is not a live result.
Refresh the live half, which fails naming the installed version, with:

```sh
tests/fm-control-herdr-smoke.test.sh
```

Observed 2026-09-10:

```text
ok - real herdr 0.9.0: a gone session reads recoverable while a live pane and a malformed target do not
ok - real herdr: a drifted agent-free shell returns to its worktree and reuses the same endpoint
```

`tests/fm-backend-herdr.test.sh` pins the logic portably by driving the two signals apart - the same failed pane read yields `missing` under a stopped server and `unreadable` under a running one - and asserts that the husk classifier still refuses on that identical read.
`tests/fm-control-herdr-smoke.test.sh` proves the Herdr-only drift recovery against a real binary in an isolated lab session.
`tests/fm-control-relaunch.test.sh` drives a tmux stub and proves that tmux retains its prior refusal without sending `cd` or any other input to the pane.
The Herdr refusal when a shell accepts the command but does not move is not exercised in this change.

### Stale agent registration

Measured 2026-09-10 on macOS aarch64 against Herdr 0.9.0 (protocol 22) and Pi 0.85.1 in an isolated `fm-lab-` session (upstream issue #4115, duplicates #3639, #3487, #2908, #3545).

Herdr keeps a Pi registration after the Pi process has exited to a shell when a nested interactive shell sits under the pane's top shell, which is the crew shape `treehouse get` leaves behind; a plain `/quit` directly under the top shell, and a `kill -9` of Pi, both released it on this version.
Reproduced in the lab with a nested `zsh` under the pane shell, then `pi` with no prompt, then `/quit`:

```sh
herdr pane run w1:p1 zsh --session "$LAB"; herdr pane run w1:p1 pi --session "$LAB"
herdr agent get w1:p1 --session "$LAB" | jq -c '.result.agent | {agent, agent_status}'
herdr pane process-info --pane w1:p1 --session "$LAB" | jq -c '.result.process_info | {shell_pid, fg: .foreground_process_group_id, procs: [.foreground_processes[] | {pid, name, argv0}]}'
herdr pane send-text w1:p1 '/quit' --session "$LAB"; herdr pane send-keys w1:p1 Enter --session "$LAB"
herdr agent get w1:p1 --session "$LAB" | jq -c '.result.agent | {agent, agent_status}'
herdr pane process-info --pane w1:p1 --session "$LAB" | jq -c '.result.process_info | {shell_pid, fg: .foreground_process_group_id, procs: [.foreground_processes[] | {pid, name, argv0}]}'
```

```text
{"agent":"pi","agent_status":"idle"}
{"shell_pid":87754,"fg":35952,"procs":[{"pid":35952,"name":"node","argv0":"pi"}]}
{"agent":"pi","agent_status":"idle"}
{"shell_pid":87754,"fg":35834,"procs":[{"pid":35834,"name":"zsh","argv0":"zsh"}]}
```

Before the fix `fm_backend_agent_state herdr` read that second state as `alive`, so `bin/fm-control.sh <id> relaunch` and `bin/fm-spawn.sh --relaunch` were refused for as long as the registration lived, which is hours.
The registration is still present after the wait, and Herdr's own `pane report-agent` leaves the same shape behind on any pane, which is what the lifecycle-control guard uses.

Two vendor facts the fix rests on, both read from the outputs above and from `fm_backend_herdr_pane_process_state`'s `pane process-info` parse:

- Pi's process presents with kernel name `node` and argv0 `pi` (its foreground group also carries Pi's child `node` helpers with argv0 such as `npm view ... version`), so a running Pi is attributed by argv[0] exactly as the tmux probe attributes it; a symlink named `claude` to `sleep` presents as name `sleep`, argv0 `claude`.
- Herdr creates the record with its own placeholder `agent_status` of `unknown` the moment it notices Pi, before Pi's extension reports `idle`; that transient reads `unknown` in the pane classifier as it always did, and only a lifecycle status is subject to the process-level proof.

Subcommand presence below the 0.9.0 measurement, checked 2026-09-10 on macOS aarch64 against the pinned upstream release clients fetched from `https://github.com/ogulcancelik/herdr/releases/download/v<version>/herdr-macos-aarch64` (now redirected to `herdrdev/herdr`):

| Release | sha256 |
|---------|--------|
| 0.7.1 | `16f4653f0491ea1e7d2b46b5b02542f18e1b82e88daaf9e2900572e5bb634df8` |
| 0.7.3 | `b31345392d004ec1f1b2c821e1ad601019fa8385fe1e4c6931321eb58a920773` |
| 0.7.4 | `24992e1625dbdcb18354a59e299e4b263c312400b31396cdc07cd46ed57f24a7` |
| 0.7.5 | `37350546b0012555943b92eaf962665de4e264395baeb44227b8015e8ff5b0d6` |

The command run against each client was `<client> pane --help`, which is client-side, session-independent, and opens no socket, and each printed the line:

```text
process-info  Show pane process information
```

This proves subcommand presence in the client only, not the server response shape, which is measured only on 0.9.0 above.

The live guard that refreshes this record runs by default wherever Herdr and Pi are installed, spends no model token, and fails naming both versions:

```sh
tests/fm-herdr-pi-stale-registration-live-e2e.test.sh
```

Observed 2026-09-10:

```text
# pi 0.85.1 under herdr 0.9.0: registered idle, foreground [{"name":"node","argv0":"node"},{"name":"node","argv0":"node"},{"name":"node","argv0":"rpiv-ask-user-question version"},{"name":"node","argv0":"npm view gentle-engram version"},{"name":"node","argv0":"pi"}]
ok - real herdr 0.9.0 + pi 0.85.1: a running registered pi classifies alive at process level
# herdr 0.9.0 kept the pi registration (idle) after /quit under a nested shell: the stale-registration branch is exercised
ok - real herdr 0.9.0 + pi 0.85.1: the registration left behind by a quit pi reads stale-agent and recovers as dead
```

`tests/fm-control-herdr-smoke.test.sh` proves the same shape through the control plane with no harness launched (the two `stale` lines under "Agent lifecycle control" above): a registration over a real agent-named process reads `alive`, stopping that process makes the pane read `stale-agent` and recover as `dead` while `agent get` still reports the record, `exit` then reports `already-stopped`, and `--relaunch` reuses the same endpoint with the local copy intact.
`tests/fm-backend-herdr.test.sh` pins the logic portably with canned `process-info` bodies over real processes, driving the signals apart: a shell-only foreground reads `stale-agent` even when an agent-named process is still a descendant of that shell, while the same process tree under an empty foreground list reads `live` and a childless shell under it reads `stale-agent`, a `working`, `done`, or `blocked` record over a shell-only pane reads the same as `idle`, an unreadable process view reads `unknown` and refuses husk closing, a transient prompt helper beside the shell settles into `stale-agent` on the next shell-only sample while a foreground that never settles within the bound still reads `live`, and `busy_state` verifies a `working` record before reporting busy.
`tests/fm-crew-state.test.sh` pins the recovery classifier: a stale registration over a shell-only pane reports agent gone rather than alive or unreachable, and a stale `working` record never reports the pane working.
A stale-registration pane is never a husk: create, reclaim, presentation recovery, and session cleanup keep refusing it, and only recovery reuses it.

### Pane status authority across a relaunch

Measured 2026-09-21 on Linux x86_64 against Herdr 0.9.1 (client protocol 22) and Pi 0.86.1, in an isolated `fm-lab-` session (`bin/fm-herdr-lab.sh`), after the same freeze was observed live on a relaunched Pi crewmate whose pane read `idle` while its validation pipeline ran.

The stale registration above is not only a recovery-classification problem: it is the pane's status AUTHORITY, and it is bound to one agent session identity. Herdr applies a lifecycle/session report only when it matches what it bound, so an agent started FRESH in that pane - the shape `bin/fm-control.sh <id> relaunch` produced before this fix - reports a new session into a pane that ignores it. The pane then stays at whatever the previous agent last reported: working reads idle, indefinitely, because the registration outlives its process and nothing from outside repairs it.

Reproduced with a real Pi under a nested shell, `/quit`, and a second fresh Pi in the same pane:

```sh
# nested shell, then a real pi (a prompt is what makes the extension report;
# session_start alone did not register on this version)
herdr pane send-text w1:p1 'zsh' --session "$LAB"; herdr pane send-keys w1:p1 Enter --session "$LAB"
herdr pane send-text w1:p1 "$PI --tui-mode regular 'say ready'" --session "$LAB"; herdr pane send-keys w1:p1 Enter --session "$LAB"
herdr agent get w1:p1 --session "$LAB" | jq -c '.result.agent | {agent_status, session: .agent_session.value}'
herdr pane send-text w1:p1 '/quit' --session "$LAB"; herdr pane send-keys w1:p1 Enter --session "$LAB"
# then start a SECOND fresh pi in the same pane and re-read
```

```text
{"agent_status":"idle","session":"/home/u/.pi/agent/sessions/--wt--/2026-09-21T14-10-08-776Z_01a0c44d.jsonl"}
# after /quit: the registration and its session are still there, process gone
{"agent_status":"idle","session":"/home/u/.pi/agent/sessions/--wt--/2026-09-21T14-10-08-776Z_01a0c44d.jsonl"}
# after a FRESH second pi started working in that pane: unchanged
{"agent_status":"idle","session":"/home/u/.pi/agent/sessions/--wt--/2026-09-21T14-10-08-776Z_01a0c44d.jsonl"}
```

Two repair paths were measured and do not work, so the reference is preserved rather than cleared:

- `herdr pane report-agent-session` / `report-agent` from another process are accepted (rc=0) and never applied, for `--source herdr:pi`; the same source's reports are accepted when the reporting process is the registered pane agent (Pi's own extension) and when a custom source is used, which is how the smoke fixtures register one.
- `herdr pane release-agent --source herdr:pi --agent pi` on that stale registration is accepted (rc=0) and changes nothing, matching its documented guard that it only ends authority when the agent process exits.

Resuming the bound session instead makes the replacement's reports land, which is what `bin/fm-spawn.sh` now does for a relaunch:

```text
# C: quit the fresh second pi, then pi --session <the bound path> with a slow turn
poll 8: {"agent_status":"working","session":".../2026-09-21T14-10-08-776Z_01a0c44d.jsonl"}
```

The read that supplies the reference is `bin/backends/herdr.sh`'s `fm_backend_herdr_pane_agent_session_ref`, the per-harness rule is `bin/fm-control-lib.sh`'s `fm_control_relaunch_resume_flag`, and the launch argument is composed by `relaunch_resume_args` in `bin/fm-spawn.sh`; `docs/herdr-backend.md` "Agent status authority and relaunch" owns the contract. Nothing here changes `resume` as a control verb, and only a relaunch asks for it.

### Away-mode transport

The away daemon is no longer launched on Pi; the away posture there is the record `bin/fm-afk-contract.sh` owns.
The Pi/Herdr away posture and return transport was verified on 2026-09-08 against a real Pi primary in an isolated Herdr lab session, Herdr 0.9.0 and Pi 0.82.0:

```sh
FM_AFK_PI_HERDR_E2E=1 HERDR_LAB_HELPER=bin/fm-herdr-lab.sh \
  tests/fm-afk-pi-herdr-return-e2e.test.sh
```

Relevant transport output:

```text
ok - real Pi primary: the away posture is recorded with no daemon launched
ok - real Pi/Herdr: nothing injects into the captain pane under the away posture
evidence: herdr=herdr 0.9.0 pi=0.82.0 target=fm-lab-fm-afk-pi-return-37189-7133:w1:p1 archived-records=2
```

Observed guarantees: `fm-afk-launch.sh start` refused on the Pi primary and the posture was recorded with no daemon pid, flag, or terminal; a pending real Pi draft was left untouched with nothing submitted into the captain pane; the unmarked return request was recognized as the return, rendered the brief health first, and opened the catch-up gate on the live blocker; resolving the blocker cleared the gate, and a clean re-entry and return left exactly one archived record per away window.
The current guard uses one `enter` call for each entry, so no separate confirmation sits between `/afk` and the durable record.
The current catch-up reporting boundary is pinned by `tests/fm-afk-return.test.sh` and the same live entry point: Bearings continues through a pending return catch-up, projects its posture as an action-free warning outside Captain's Call, and drops that warning after the gate clears, while an active away window still refuses.
The fixture captures submitted input through Pi's `input` extension hook, so the lab agent directory needs no provider credentials.
The daemon injection transport into a live composer keeps its coverage in `tests/fm-afk-inject-herdr-e2e.test.sh` for the harnesses that still run the daemon, and the dedicated Herdr daemon workspace topology is covered by `tests/fm-afk-launch.test.sh` and preserves the captain tab's pane count.

## Zellij

The current compatibility floor and latest verification are Zellij 0.44.0 with `jq` on macOS aarch64.
All real tests use a uniquely named session and `tests/zellij-test-safety.sh`; they never touch a session named `firstmate` or call all-session deletion.

| Guarantee | Command shape | Result |
| --- | --- | --- |
| Headless session | `zellij attach -b <name>` without a TTY | Created a persistent background session and returned. |
| Session list | `zellij list-sessions --short --no-formatting` | Returned one plain name per line without starting a session. |
| Create tab | `zellij action new-tab --cwd <dir> --name <title>` | Returned a numeric tab id and focused the new tab when a client was attached. |
| Pane discovery | `zellij action list-panes --json` | Included terminal pane id, tab id, plugin flag, and top-level `pane_cwd`. |
| Literal send | `zellij action paste --pane-id <id> -- <text>` | Left text unsubmitted. |
| Keys | `send-keys --pane-id <id> Enter`, `Esc`, and one argument `Ctrl c` | All three shared operations worked. |
| Capture | `dump-screen --pane-id <id>` or `--full` | Worked with no attached client; no line-bound flag exists. |
| Styled capture | `dump-screen --pane-id <id> --ansi` | Preserved ANSI styling ("Composer classification matrix" above); feeds the zellij composer classifier. |
| Close | `close-tab-by-id <id>` | Removed the live task pane and tab together. |
| Failure exit | actions against missing targets | Returned exit 0, requiring structural preflight and output-shape validation. |

`pane_cwd` stayed frozen when a foreground subshell changed directory.
The marker-delimited `pwd` probe returned the live nested cwd and is covered by the real smoke.
The focus mitigation restored the previously active tab after `new-tab`, with the unavoidable narrow race documented in the operator guide.

```sh
tests/fm-backend-zellij.test.sh
tests/fm-backend-zellij-smoke.test.sh
```

The real lifecycle smoke proved spawn, metadata, nested-subshell worktree discovery, send, capture, unlanded-work refusal, approved local landing, exact tab cleanup, and session cleanup without retaining task-specific ids or branch names here.

## Orca

[`docs/orca-backend.md`](../orca-backend.md) marks each claim it makes with the kind of proof behind it; the real-Orca marks point here.
No Firstmate CI lane runs real Orca.

Real readiness was first verified against `/usr/local/bin/orca` with `/Applications/Orca.app` bundle version 1.4.116.

```sh
orca status --json
```

Observed fields:

```text
result.runtime.reachable=true
result.runtime.state=ready
```

`orca terminal create --json` returned `result.terminal.handle`.
`orca worktree create` returned `result.worktree.id` and `result.worktree.path`.
Speculative bare ids and nested terminal fields were deliberately rejected.

```sh
tests/fm-backend-orca.test.sh
tests/fm-backend.test.sh
tests/fm-bootstrap.test.sh
```

The fake-Orca suite covers readiness, registration, create response parsing, metadata routing, popup-safe submit, path-matched release refusal, and the drawn-screen read contract.

### Orca hidden away/quiet terminal

Verified on 2026-12-06 on Linux (hetzner-ax102) with Orca 1.4.290, against the existing local headless-serve runtime.
Both away and quiet mode ran a real `fm-supervise-daemon.sh` in a newly created terminal whose returned surface was `background`, distinct from the scratch captain terminal.
Each mode used its own task-owned scratch `FM_HOME`, with the supervision host disabled and `FM_TEST_SEAM=1 FM_TEST_HARNESS=codex` selecting the daemon-eligible path; this is terminal-lifecycle proof, not a real Codex primary or Pi daemon launch.
No live home's away state was used.

The manual proof used a separately created scratch captain terminal, with `FM_HOME` and `FM_CONFIG_OVERRIDE` pointing only at that mode's scratch home and config.
The following procedure normalizes the task paths, entry words and handles into variables:

```sh
# Once per mode, with mode=away or mode=quiet:
FM_AFK_MODE="$mode" bash "$ROOT/bin/fm-afk-launch.sh" enter --words "$words"
bash "$ROOT/bin/fm-afk-launch.sh" start
# The recorded terminal handle is $daemon; these are read-only Orca probes:
orca-ide terminal show --environment local --terminal "$daemon" --json
orca-ide terminal read --environment local --terminal "$daemon" --limit 20 --json
# Refresh, then stop from the task process with the same scratch home:
bash "$ROOT/bin/fm-afk-launch.sh" start
bash "$ROOT/bin/fm-afk-launch.sh" stop
orca-ide terminal read --environment local --terminal "$daemon" --limit 1 --json
```

Observed for both modes (handles normalized):

```text
start_exit=0
fm-afk-launch: daemon launched in hidden Orca terminal <daemon>, supervising <captain>
result.terminal.status=running
fm-afk-launch: daemon already running; refreshed away-mode flag (no new terminal)
result.terminal.status=exited
```

Successful launch passed the mandatory create-result `surface=background` check; `terminal show` itself does not return a surface field.
The daemon's process and startup log independently confirmed it was running with `backend=orca` and the scratch captain as target.
Refresh kept the exact recorded terminal; stop removed `.afk`, `.afk-daemon-terminal`, and the live `.afk-contract`, archiving the contract.
Only the created captain and daemon terminals were closed.

Rechecked on 2026-12-07 on hetzner-ax102 with Orca 1.4.290 (headless-serve; the Dell's Orca 1.4.287 reports the same `unsupported-headless-serve` install mode), adding a wake in away mode.
With the same scratch-home setup, a scratch task status line `needs-decision [at=<epoch>]: throwaway proof wake` was appended after `start`, then `stop` was run:

```text
fm-afk-launch: daemon launched in hidden Orca terminal <daemon>, supervising <captain>
daemon_terminal_status=running
wake: signal: <scratch-home>/state/proofwake.status
escalate: needs-decision: <scratch-home>/state/proofwake.status -> proofwake.status: needs-decision [at=<epoch>]: throwaway proof wake
fm-afk-launch: away mode stopped; daemon terminal torn down, .afk cleared, and the posture record archived
daemon_terminal_after_stop=exited
daemon_pid_alive_after_stop=no
```

This proves the hidden daemon receives and classifies a wake; delivery of the batched escalation into a real primary's composer is not covered here, because the scratch captain was a plain shell.
Desktop Orca was not exercised; its pre-create refusal remains in place.
The portable launcher regression covers desktop refusal, visible/foreign-shell rejection before daemon input, failed send rollback, and exact-id retention after unconfirmed closure:

```sh
bash bin/fm-test-run.sh tests/fm-afk-launch.test.sh tests/fm-backend-orca.test.sh tests/fm-backend-orca-live-safety.test.sh tests/fm-spawn-orca-worktree.test.sh
```

The isolated runtime lane now also checks both modes when its runtime advertises headless-serve:

```sh
FM_ORCA_LIVE_E2E=1 bash bin/fm-test-run.sh tests/fm-backend-orca-live-e2e.test.sh
```

That lane did **not** pass on this host: the paired-server CLI could not start or target a private runtime, and two attempts stopped before its new lifecycle checks with `not ok - Orca 1.4.290: the scratch runtime never reported ready:`.
The manual shared-runtime proof above, limited to task-owned terminals and scratch homes, supplies the live evidence here.

### Pane-free Claude away supervision

Verified on 2026-11-30 on macOS with Claude Code 2.1.332 in a real pinned Orca bot against an isolated scratch home.
The installed absolute SessionStart and asyncRewake Stop commands ran from a linked code copy; the pinned helm ancestry and named home lock, rather than the code copy's git shape, admitted the owner.
An inbox note submitted without a chat message reached the owned daemon, produced `inject queued for the Claude Stop hook`, and was answered and acknowledged in an automatic turn while the away record remained present.
Quiet mode survived ordinary chat, and explicit return removed the record and stopped the owned hook and daemon.
After restarting only the scratch Claude process, the existing away entry survived, the Stop hook restarted its daemon without a model-issued launch, and the startup entry point reported that same away record.
The runner's ordinary resume-versus-startup routing is unchanged.
The hook and lifecycle mechanics are owned by `bin/fm-claude-away-hook.sh`; portable owner, startup, return, and delivery regressions refresh with:

```sh
bash tests/fm-claude-away-hook.test.sh
bash tests/fm-daemon.test.sh
bash tests/fm-sessionstart-nudge.test.sh
```

Refresh the real ownership and hand-back path with an already authorized, attended scratch bot, its installed hooks, and the home/chat/sender/evidence variables required by the guard's header:

```sh
FM_CLAUDE_AWAY_LIVE_E2E=1 bash tests/fm-claude-away-live-e2e.test.sh
```

Observed output on Claude Code 2.1.332:

```text
ok - real Claude bot entered away with its owned async hook
ok - real Claude bot automatically replied and acknowledged without a chat doorbell
ok - real Claude bot resumed its owned daemon after hand-back
ok - real Claude bot returned with no away record or owned daemon
```

The guard refuses a home without `.fm-lab-home`, a foreign bot pin, a non-Claude chat, and an existing away record.
It does not provision a bot, install hooks, restart Orca, or change account settings.
The portable commands above do not submit model prompts or claim to repeat this live proof.
For the startup-record check, `bash bin/fm-sessionstart-run.sh --source startup` on the resumed scratch bot printed `Away mode: active` and the AFK section retained the existing entry rather than creating or archiving one.
No live home, account setting, or Oh My Pi delivery path was changed by these proofs.

### Orca first-terminal reuse

Verified on 2026-12-13 with Orca 1.4.305 on Linux (hetzner-ax102) through `bin/fm-spawn.sh` in private test homes and throwaway Git projects, using a token-free `sleep 600 #` worker command.
Orca's creation response contained `result.worktree.id` and `result.worktree.path`, but no `result.terminal`.
Its worktree-scoped terminal inventory contained the automatically opened terminal with `handle` and matching `worktreeId` fields but no process id.
That terminal's sole process root naming its exact `ORCA_TERMINAL_HANDLE` was its `/bin/zsh -l` login shell, whose parent did not name the handle.
Spawn saved that shell's PID and kernel birth as the create identity, reused the terminal, and launched the worker as that shell's child.

The live commands were run with `FM_HOME` bound to each private home, `project` to its throwaway project, and `orca_worktree_id` read from the resulting task record:

```sh
bash bin/fm-spawn.sh probe "$project" --mode local-only --yolo off --backend orca --harness 'sleep 600 #'
orca-ide terminal list --worktree "id:$orca_worktree_id" --json
```

Observed with `main` at `9e2ae2d6` and with the reuse change:

```text
main: result.terminals.length=2
reuse: result.terminals.length=1
reuse: orca_process_id=<the terminal's zsh -l PID>
```

The public-spawn regression covers an automatically opened terminal with no handle in the creation response, its saved identity, an empty inventory requiring explicit creation, an env-hidden or briefly delayed PTY login-shell fallback bound via a pre-create kernel snapshot without false retained-terminal alerts, and refusal (retaining and alerting) for companion tabs, non-login commands, unreadable concurrent workspace processes, and foreign same-cwd shells when the new terminal's shell changes directory.
The dated 2026-12-13 live observation above covers Linux Orca 1.4.305 with readable `/proc` environments; refresh macOS live verification with the live guard below.
The adapter regression falls back when no process root names the handle and rejects failed, malformed, truncated, ambiguous, or misplaced inventories instead of creating another terminal.
The opt-in real-Orca lane also asserts the sole-terminal count when exercising the adapter:

```sh
bash bin/fm-test-run.sh tests/fm-spawn-orca-worktree.test.sh tests/fm-backend-orca.test.sh
FM_ORCA_LIVE_E2E=1 bash bin/fm-test-run.sh tests/fm-backend-orca-live-e2e.test.sh
```

### Orca Claude account pin

Verified on 2026-11-27 against fake Orca through the public spawn interface:

```sh
bash bin/fm-test-run.sh tests/fm-spawn-orca-worktree.test.sh
```

An ordinary Claude pin (`~/.claude`) is still refused before provisioning.
A cswap lane pin launches: the staged command wraps `cswap run` and drops Orca's profile pointer and injected config dir, spawn writes a pin record for the seat working directory and installs the login-shell snippet, and `bin/fm-orca-claude-pin.sh` exports that root as `CLAUDE_CONFIG_DIR` when `ORCA_TERMINAL_HANDLE` is set, while a `default` record unsets it and disarms the wrapper so the managed profile cannot win.

The case does not claim a live Orca quit-and-reopen; that proof is the scratch-seat readback under the #6586 pin route.

### Orca exact-handle restore process check

Verified 2026-12-02 on macOS with Claude Code 2.1.334 and codex-cli 0.173.0:

```sh
bash bin/fm-test-run.sh tests/fm-orca-agent-check-live-e2e.test.sh
```

The token-free guard starts each installed restore harness in its own disposable onboarding TTY/profile, never in an Orca endpoint and without submitting a prompt.
Exact output:

```text
ok - claude 2.1.334 (Claude Code) exact-handle process identity is live (no prompt submitted)
ok - codex codex-cli 0.173.0 exact-handle process identity is live (no prompt submitted)
```

This proves the native process/environment identity surface only, not recovery of an existing production conversation or dismissal of its dialogs.
The portable `tests/fm-orca-agent-check.test.sh` additionally separates the exact handle from another pane, a mismatched session and a dead process, and drives the owner resume API against a synthetic Orca listing to prove rebind without another start.
The existing Orca adapter and account-rules suites cover restored-shell adoption, retained Codex hooks, account fallback and scoped trust through their executable interfaces.

Native exact-handle identity was also verified on 2026-12-04 on Linux x86_64 with Bash 5.3.9 and lsof 4.99.4, independently of restored-shell adoption:

```sh
bash bin/fm-test-run.sh tests/fm-orca-agent-check-live-e2e.test.sh
```

```text
ok - claude 2.1.337 (Claude Code) exact-handle process identity is live (no prompt submitted)
ok - codex codex-cli 0.172.0 exact-handle process identity is live (no prompt submitted)
```

On a PATH without either restore harness, that guard printed `skip: live: codex absent` and exited 0.
With `FM_ORCA_AGENT_CHECK_LIVE_E2E=1` it printed `not ok - FM_ORCA_AGENT_CHECK_LIVE_E2E was requested but codex is not installed` and exited 1.
Those capability results are not native-identity passes.

### Orca read-only empty-shell cleanup

Verified on 2026-12-12 in Ubuntu 24.04 on Linux x86_64 with Bash 5.2.21 and real PTY login shells:

```sh
bash bin/fm-test-run.sh tests/fm-orca-agent-check.test.sh
bash bin/fm-test-run.sh tests/fm-backend-orca.test.sh
```

The Orca transport and profile store are synthetic; native process identity, PTY output and shell parser state are real.
The native Bash control sets identical primary and continuation prompts, captures a genuinely empty primary after readline Ctrl-L, then starts an unfinished quoted command and clears its continuation screen the same way.
Both actual rendered frames are equal and the recorded login-shell identity remains valid, but completing the quote afterward prints the pending content.
Repeated public cleanup calls retain that shell with status 3, no input, close or replacement, and exactly one named durable alert.
These controls establish the [current cleanup admission limit](../orca-backend.md#shell-ownership), not a positive empty-input classifier.
Even a genuinely empty primary is not admitted from its frame and process tree alone.
Public direct and owner resume refuse a remaining shell that is still the recorded terminal while retaining the complete seat record and both own/foreign tabs; only the [seat-slot reuse](../orca-backend.md#shell-ownership) of a pane restored under a new handle is admitted.
Secondmate stop records the stopped agent and keeps its remaining unproven shell.
Fresh spawn still accepts valid returned local PID/birth from either explicit or implicit creation; missing identity refuses launch without typing or destructive allocation cleanup and retains recovery metadata.
Inherited nonlocal environment and pairing routes refuse before any Orca invocation.
The shared kernel controls still reject background children, detached descendants, stale birth, wrong tty and wrong workspace; none of those controls asserts shell-parser readiness.
Public spawn-abort retains a saved-only tab despite a complete empty terminal listing, and removes a workspace only with explicitly empty saved state.
Missing Python SQLite support does not turn an existing live agent into an empty endpoint.
Profile-backed pinned snapshots preserve the seat's placement and the user's preceding pin order; a true-to-false transition alerts the home and bot once.
Representative output:

```text
ok - actual empty primary and pending secondary frames collide; public cleanup retains and alerts exactly once, quote completion proves unsaved input
ok - create records PID/birth; restore refuses and stop retains shells without positive primary-input evidence
ok - direct and owner resume retain unproven input and complete metadata without touching either tab
ok - public spawn refuses missing create identity without input or destructive cleanup and retains recovery
ok - profile-store pinned=true snapshots preserve placement/order and alert home plus bot once on loss
ok - owner resume retains recorded unproven shell without input/rebind and alerts selected refusal once
ok - Orca doorbell refuses unlisted or unreadable agents without typing, skips a pending composer, and rings a listed agent through terminal send
```

Native Orca 1.4.305 on hetzner-ax102 showed `orca orchestration send --to term_…` from a host-local job worker fail with `no_active_sender_terminal`, and with `--from bot:firstmate` queue until a shell prompt while a TUI is running.
An agentless ring still returns 3 without typing, with its instruction retained on disk.
Read-only comparison with an authorized saved-tab control established that renderer listings omit dormant tabs retained in the active profile store.
That store evidence supports namespace-emptiness verification, never pre-close shell-input admission.
The installed CLI exposes `isPinned` but no tab-reordering or pinned-group mutation; scratch placement evidence does not establish a production pinned-group guarantee.

### Orca restore seat identity with foreign panes

Verified on 2026-12-05 on Linux x86_64 with Bash 5.3.9 and Python 3.14.4:

```sh
PATH=/usr/local/bin:$PATH bash bin/fm-test-run.sh tests/fm-backend-orca.test.sh tests/fm-orca-agent-check.test.sh tests/fm-backend-orca-live-safety.test.sh tests/fm-orca-agent-check-live-e2e.test.sh tests/fm-claude-session.test.sh
```

The Orca transport is synthetic; compiled native test processes carry real kernel handle, harness and session facts.
The secondmate spawn executable selects the recorded seat among foreign panes, recognizes its exact native session after a handle change, and refuses a different session, a different harness or an unrelated sole plain shell without sending input or rebinding metadata.
The selected shell's children or session peers refuse; a separate terminal session is not a cwd-based identity conflict.
Restored-shell cleanup and replacement are verified under [read-only empty-shell cleanup](#orca-read-only-empty-shell-cleanup).
Representative identity-guard output:

```text
ok - secondmate respawn finds its exact native session among foreign panes and refuses other harnesses/sessions
ok - secondmate respawn refuses the unrelated sole shell by name, leaving identity and input untouched
ok - real PTY login shell accepts idle history and ignores separate terminal sessions; wrong tty/cwd and background children refuse
```

The transcript-root executable additionally accepts two config roots whose projects directories resolve to one store, preserving the first config root, while genuinely separate stores still refuse as ambiguous.
The token-free native guard was also refreshed on the same host with Claude Code 2.1.337 and codex-cli 0.172.0:

```sh
PATH=/usr/local/bin:$PATH bash bin/fm-test-run.sh tests/fm-orca-agent-check-live-e2e.test.sh
```

```text
ok - claude 2.1.337 (Claude Code) exact-handle process identity is live (no prompt submitted)
ok - codex codex-cli 0.172.0 exact-handle process identity is live (no prompt submitted)
```

These portable and onboarding checks do not claim a production seat restart on the macOS Orca app.

### Orca second-mate liveness restore under the control lock

Verified on 2026-12-05 on Linux x86_64 with Bash 5.3.9 and Python 3.14.4:

```sh
PATH=/usr/local/bin:$PATH bash bin/fm-test-run.sh tests/fm-wake-queue.test.sh tests/fm-orca-agent-check.test.sh tests/fm-control-relaunch.test.sh
```

The Orca transport is synthetic; a compiled native test process carries the real kernel handle and session facts.
The watcher's timed liveness relaunch of a seat whose recorded terminal reads exited reaches the spawn restore guard, which delegates owner `resume` under the watcher's own control lock; the record rebinds to the pane running the recorded session and no terminal is opened, closed, switched or sent input.
A holder's undelegated child still refuses on that lock.
The restore picker prefers the pane carrying the exact live session over a still-listed recorded pane, and refuses while any pane in the workspace holds an unverified agent process.
It places a listed pane by workspace folder identity, so a symlinked or bind-mounted name for the recorded workspace still places it.
Representative output:

```text
ok - watch liveness: an Orca seat resumed in a new terminal is rebound under the watcher's own lock, nothing started
ok - fm-control: only the action its holder delegates runs under a held control lock
ok - kernel liveness requires a live process on the exact handle/session; owner resume rebinds without starting a copy
```

These checks do not claim a production seat restart on the macOS Orca app.

### Orca second-mate backend move

Verified on 2026-12-05 against Orca 1.4.290 (headless `orca serve`) on Linux x86_64, with Claude Code 2.1.337 (Haiku 5.5) and tmux 3.6, on a disposable second mate `mvproof` with home `/tmp/fm-seat-backend-move-keep-session/e2e/mvproof` and parent home `/tmp/fm-seat-backend-move-keep-session/e2e/parent`.
Its Orca home entry `d2005ca4-bd28-444a-8578-6bfa936f9b9c::/tmp/fm-seat-backend-move-keep-session/e2e/mvproof` also held a foreign terminal `term_1c876963-b1b5-4ad8-9416-b9f61aee3f32` showing `FOREIGN-AUDIT-MARKER`.
Before the move, the seat ran on tmux window `firstmate:fm-mvproof` with `agent_session_id=01be19f4-2aa6-4315-9273-1525ead71b64` and had been told the codeword `AMBER-HERON-42`.
The `orca-ide ... --json` results below are shown as the fields read from their JSON: `handle`, `title` and `connected` per listed terminal, and `status` and `tail` for a screen read.

```sh
FM_HOME=/tmp/fm-seat-backend-move-keep-session/e2e/parent bin/fm-control.sh mvproof resume --backend orca
python3 bin/fm-orca-agent-check.py term_026fb7f6-4b72-4d31-9002-5c328b36bfb8 claude 01be19f4-2aa6-4315-9273-1525ead71b64
python3 bin/fm-orca-agent-check.py session-census claude 01be19f4-2aa6-4315-9273-1525ead71b64
orca-ide terminal list --worktree id:d2005ca4-bd28-444a-8578-6bfa936f9b9c::/tmp/fm-seat-backend-move-keep-session/e2e/mvproof --json
orca-ide terminal read --terminal term_1c876963-b1b5-4ad8-9416-b9f61aee3f32 --screen --json
tmux list-windows -a -F '#{session_name}:#{window_name} cmd=#{pane_current_command} dead=#{pane_dead}'
orca-ide terminal send --terminal term_026fb7f6-4b72-4d31-9002-5c328b36bfb8 --text 'What codeword did I give you earlier? Reply with the codeword only.' --enter --json
orca-ide terminal read --terminal term_026fb7f6-4b72-4d31-9002-5c328b36bfb8 --screen --json
FM_HOME=/tmp/fm-seat-backend-move-keep-session/e2e/parent bin/fm-control.sh mvproof exit
python3 bin/fm-orca-agent-check.py session-census claude 01be19f4-2aa6-4315-9273-1525ead71b64
```

Output, in the same order (the census then took no seat-home argument; the live guard below covers its current form):

```text
moved mvproof harness=claude session=01be19f4-2aa6-4315-9273-1525ead71b64 from=tmux:firstmate:fm-mvproof backend=orca endpoint=term_026fb7f6-4b72-4d31-9002-5c328b36bfb8 worktree=/tmp/fm-seat-backend-move-keep-session/e2e/mvproof
alive
1178398
term_1c876963-b1b5-4ad8-9416-b9f61aee3f32 foreign-audit connected=True
term_026fb7f6-4b72-4d31-9002-5c328b36bfb8 fm-mvproof connected=True
running ['hetzner-ax102% echo FOREIGN-AUDIT-MARKER', 'FOREIGN-AUDIT-MARKER', 'hetzner-ax102%']
firstmate:e2e cmd=zsh dead=0
firstmate:fm-mvproof cmd=zsh dead=0
{"ok": true}
❯ What codeword did I give you earlier? Reply with the codeword only.
● AMBER-HERON-42
stopped mvproof harness=claude backend=orca endpoint=term_026fb7f6-4b72-4d31-9002-5c328b36bfb8 worktree=/tmp/fm-seat-backend-move-keep-session/e2e/mvproof
```

The last census printed nothing, and PID 1178398 carried `ORCA_TERMINAL_HANDLE=term_026fb7f6-4b72-4d31-9002-5c328b36bfb8`.

The census itself is refreshed by `bin/fm-test-run.sh tests/fm-orca-agent-check-live-e2e.test.sh`, which runs by default wherever its tools are installed.
On 2026-12-05 on this host it printed:

```text
ok - claude 2.1.337 (Claude Code) exact-handle process identity is live (no prompt submitted)
ok - claude 2.1.337 (Claude Code) session census finds a named session and refuses an unnamed one in its seat home
not ok - codex codex-cli 0.172.0 kernel check returned empty
```

Codex 0.172.0 exited at once under the guard's empty environment on this host, and the `origin/main` checker read the same `empty`, so neither its identity nor its census was proven here.
This does not claim a move on the macOS Orca app, or for a Codex seat.

### Orca second-mate live replace-before-exit restart

Verified on 2026-12-18 on hetzner-ax102 (Linux x86_64) against an isolated disposable `orcad` 1.4.305 runtime (`ORCA_USER_DATA` and `ORCA_USER_DATA_PATH` pointed at a scratch directory, verified by matching `runtimeId` before any command) with a scratch primary home, a scratch `signal-pm` secondmate home registered as an Orca folder project, a companion `signalscreens` terminal in the same workspace, and a stand-in interactive `claude` executable that runs real `bin/fm-lock.sh`, renders a Claude composer, answers persist doorbells, and exits on `/exit`.

Two consecutive `bin/fm-secondmate-restart.sh signal-pm` runs succeeded (`restarted: signal-pm (claude)`), rotating `term_b702a143` -> `term_d2b00b30` -> `term_7d1c0099` in the same workspace while acquiring `bin/fm-lock.sh` via `handoff-legacy` on restart 1 and `handoff-receipt` on restart 2, closing only each superseded terminal (pane-only on headless `orcad` where no visual layout is exposed), and keeping `signalscreens` (`term_28362ab7`) open and untouched with exactly two terminals after every restart.
A third run with a simulated replacement crash (`endpoint reads 'dead'`) rolled back `state/signal-pm.meta`, closed the unconfirmed replacement terminal (`term_7d710f6a`), preserved the live `term_7d1c0099` stand-in Claude process (`alive`), and kept `signalscreens` intact.

Portable coverage for both shell-surviving and shell-exiting modes, rollback (including partial-restore failure retention), split-tab and missing-layout pane-only close safety, post-replacement retire failure, non-Claude (`pi`) relaunch, direct `fm-spawn --relaunch` refusal, `fm-lock.sh handoff-receipt`, and `replace-close-mode`:

```sh
bash bin/fm-test-run.sh tests/fm-secondmate-restart.test.sh tests/fm-backend-orca.test.sh tests/fm-lock-holder.test.sh tests/fm-orca-agent-check.test.sh
```

This proves live `orcad` 1.4.305 terminal creation, lock handoff, exit, pane-only closure, and rollback on Linux with a stand-in `claude` process; it does not claim a live run with a real Claude Code binary on macOS desktop Orca (`--tab` closure with desktop `visualLayouts` is covered by the portable stand-in tests).

### Orca drawn-screen read

The read semantics the adapter relies on were observed on 2026-11-23 against Orca 1.4.271 (`orca status --json` `result.runtime.appVersion`), on a scratch `orca serve` runtime with its own profile on macOS, in a plain zsh terminal after `clear; seq 1 100`.

```sh
orca terminal read --terminal $term --screen --json | jq -c '.result.terminal | {source,returnedLineCount,limited,first:.tail[0],last:.tail[-1],n:(.tail|length)}'
orca terminal read --terminal $term --screen --limit 5 --json | jq -c '.result.terminal | {source,limited,tail}'
orca terminal read --terminal $term --limit 5 --json | jq -c '.result.terminal | {source,limited,tail}'
# then, after sending: clear; printf "a\n\n\nb\n"
orca terminal read --terminal $term --screen --json | jq -c '.result.terminal | {source,tail,tailRows}'
```

Output, one line per command:

```text
{"source":"screen","returnedLineCount":40,"limited":false,"first":"62","last":"➜  fm-pkgb git:(fm-pkgb)","n":40}
{"source":"screen","limited":true,"tail":["97","98","99","100","➜  fm-pkgb git:(fm-pkgb)"]}
{"source":"stream","limited":true,"tail":["97","98","99","100","➜  fm-pkgb git:(fm-pkgb)"]}
{"source":"screen","tail":["a","b","➜  fm-pkgb git:(fm-pkgb)"],"tailRows":[{"wrapped":false,"trailingSpaces":0},{"wrapped":false,"trailingSpaces":0},{"wrapped":false,"trailingSpaces":1}]}
```

With `--screen`, `--limit` keeps the bottom rows, an unlimited read returns exactly the 40-row frame, and blank rows are omitted.
History above that frame comes from Firstmate's own launch recording, not from Orca; [Orca rendered history](#orca-rendered-history) records it.
A Firstmate-adapter run of the changed capture against real Orca, and a real agent on Orca, were not exercised in that session.
`tests/fm-backend-orca.test.sh` pins the source check, the unlimited viewport read, and the liveness probe.

A row too long for the pane is drawn as more than one row, and `tailRows` marks each continuation `wrapped: true`.
Observed on 2026-11-27 on macOS (Orca version not recorded with the capture) in a narrow Orca pane on a new Agent-Harness-Reconfig worktree whose `.envrc` direnv had not allowed, with `orca terminal read --terminal $term --screen --json`; `result.terminal` held:

```text
tail     ["direnv: error /Users/johnp/firstmate-homes/ahr/projects/Agent-Harness-Reconfig/.envrc is block","ed. Run `direnv allow` to approve its content","➜  Agent-Harness-Reconfig git:(master)"]
tailRows [{"wrapped":false},{"wrapped":true},{"wrapped":false}]
```

The spawn fresh-shell check joins each wrapped row onto the row above before counting rows; `tests/fm-backend-orca-live-safety.test.sh` carries this screen and the same lines drawn wide.

### Orca rendered history

Verified on 2026-12-07 on Linux (hetzner-ax102) against a headless Orca 1.4.290 runtime, with Claude Code 2.1.337 (`claude-opus-5-5`) as a throwaway worker spawned by `fm-spawn.sh --backend orca` from a scratch home and torn down afterwards.
The standard launch ran the worker as `fm-orca-scrollback.py record <dir> /bin/sh -c <launch>` under the terminal's login shell.

```sh
FM_HOME=<scratch-home> bin/fm-spawn.sh gap45probe <scratch-repo> --mode local-only --yolo off --harness claude --model claude-opus-5-5 --backend orca
orca-ide terminal read --terminal <handle> --screen --json   # the drawn screen
FM_HOME=<scratch-home> bin/fm-peek.sh gap45probe 200          # the adapter capture
FM_HOME=<scratch-home> bin/fm-control.sh gap45probe exit
FM_HOME=<scratch-home> bin/fm-control.sh gap45probe relaunch --harness claude --model claude-opus-5-5 --note <probe-note>
FM_HOME=<scratch-home> bin/fm-teardown.sh gap45probe --force
```

Output, with the drawn screen and capture summarised by a counting script over their rows:

```text
spawned gap45probe harness=claude kind=ship mode=local-only yolo=off window=fm-gap45probe worktree=<worktree> account=<login-10 root>
fullscreen: screen rows 38, first A4 row A4-091, last A4-120; fm-peek 200 rows 39, A4 rows 31 (A4-091..A4-120)
stopped gap45probe harness=claude backend=orca endpoint=<handle> worktree=<worktree>
relaunched gap45probe harness=claude from=claude model=claude-opus-5-5 effort=default backend=orca endpoint=<handle> worktree=<worktree>
default: screen rows 37, A5 rows on screen 29 ['A5-092'] ['A5-120']; fm-peek 200 rows 166, A5 rows in capture 120 ['001'] ['120'] in order and complete: True
busy=idle agent=alive
teardown gap45probe complete (window <handle>, worktree <worktree>)
```

With the account's `"tui": "fullscreen"` setting, the worker drew its 120-row reply `A4-001`..`A4-120` on the alternate screen: the drawn screen held `A4-091`..`A4-120`, the recording held only those 30 rows and one `ESC [?1049h`, and the 200-row capture returned the 39-row screen.
The rows above were never written to the terminal, so tmux would hold no history for them either.
With `"tui": "default"` in a scratch copy of the same account settings, after an exit and relaunch in the same terminal, the worker printed `A5-001`..`A5-120` into the main screen.
The drawn screen returned 37 rows ending in `A5-092`..`A5-120`; the 200-row capture returned 166 rows containing `A5-001`..`A5-120` once each, in order, with the recorded history row `A5-091` directly above the drawn screen's `A5-092`.
`orca agent list` still listed the recorded worker on its pane, and the adapter read it `idle` and `alive`.
After `fm-teardown.sh <id> --force` closed the terminal, its recording folder was gone.
`tests/fm-orca-scrollback.test.sh` pins the recorder, its bound, repaint and alternate-screen rendering on real pseudo-terminals, and `tests/fm-backend-orca.test.sh` pins the capture's placement of history above the drawn screen.

### Orca Claude account moves

Verified on 2026-12-06 on Linux x86_64 with Orca 1.4.290, Claude Code 2.1.337, and cswap 0.27.0b1+estate.1.
An idle disposable worker with a shared transcript and Firstmate's editor bridge moved between two permitted cswap profiles through `FM_HOME="$lab" bash bin/fm-control.sh proof account 4` (exit 0).
The target's native session and authenticated identity matched the selected login; its conversation ID was unchanged, and the 55-byte UTF-8 draft, including trailing spaces, matched an independent external-editor read byte-for-byte.
The transcript's user-prompt records were identical before and after the move (one record each); no target model turn was requested.
The native draft was present even when absent from the drawn rows, so composer classification returned `pending` rather than `empty`.
This proves the idle-worker route, not a secondmate-specific move or recovery while cswap defers a busy profile's history migration.

Refreshed on 2026-12-07 with the same versions through the production lifecycle in a lab home: `fm-spawn.sh <id> <project> --mode local-only --yolo on --backend orca --harness claude --model opus`, then `fm-control.sh <id> account 10` (exit 0), then `fm-teardown.sh <id>`.
The worker spawned on a login at its 5-hour limit, whose first turn was refused; after the move the same native session ID ran under the destination profile, `claude auth status` there named the destination login, a 56-byte UTF-8 draft with trailing spaces matched an external-editor read byte-for-byte while a one-byte-short expectation was refused, and a new prompt in that session was answered.

Refresh the native draft and Ctrl-G check on a caller-owned disposable idle Claude worker holding a known nonempty draft and carrying Firstmate's editor bridge:

```sh
FM_ORCA_CLAUDE_DRAFT_LIVE_E2E=1 \
FM_ORCA_CLAUDE_DRAFT_META="$lab/state/proof.meta" \
FM_ORCA_CLAUDE_DRAFT_EXPECTED="$expected_draft" \
  bash bin/fm-test-run.sh tests/fm-orca-agent-check-live-e2e.test.sh
```

Observed output:

```text
ok - Orca 1.4.290 / 2.1.337 (Claude Code): native held draft is pending; raw Ctrl-G reads every byte unchanged, without Enter
```

The guard verifies the exact native terminal/session before reading; it submits no prompt and leaves the draft unchanged.
Portable regressions in `tests/fm-backend-orca.test.sh` cover native draft presence, malformed metadata, unavailable screens, and raw Ctrl-G delivery; `tests/fm-control-relaunch.test.sh` covers an Orca task passing the account move's backend gate, account destination-root precedence, ordinary-resume root selection, byte-exact drafts, identity mismatches, and transaction refusals.

### Orca 1.4.271 readiness and CLI

Re-read on 2026-11-23 against the running macOS desktop app, with read-only commands only.

```sh
ls -l /usr/local/bin/orca
orca --version
orca status --json
orca terminal read --help
orca terminal send --help
```

Observed:

```text
/usr/local/bin/orca -> /Applications/Orca.app/Contents/Resources/bin/orca
1.4.271
result.runtime.state=ready
result.runtime.reachable=true
result.runtime.appVersion=1.4.271
```

Neither `brew list --formula` nor `brew list --cask` listed an `orca` package on that Mac; the CLI came with the app.
`orca terminal read --help` states that the default read "returns accumulated terminal output with escape sequences stripped, not the rendered screen", that "--screen" reads "what the terminal actually renders", and that the default "is unsuitable for verifying rendered output".
`orca terminal send --help` states that "Without --enter, --text is written to the PTY verbatim, so control bytes pass through".

### Orca 1.4.271 adapter building blocks

Verified on 2026-11-23 on macOS by a separate Orca evaluation, not by Firstmate CI, at Firstmate commit `64519898`.
It ran a separate headless runtime from the installed 1.4.271 app under a scratch profile, apart from the desktop app's own workspaces:

```sh
orca serve --port 6871 --bind 127.0.0.1 --no-pairing --json
```

That runtime reported `orcad 0.1.0+38b7f81b9c78`.
The adapter functions were sourced from `bin/backends/orca.sh` and called directly against a scratch git repository; `fm-spawn.sh`, `fm-send.sh`, and `fm-teardown.sh` were not run.
Stand-in shell programs played the agent; no agent was signed in, and Pi 1.2.0 and Oh My Pi 19.1.0 ran only their version checks in an Orca terminal.

| Check | Observed |
|---|---|
| `fm_backend_orca_tool_check`, `fm_backend_orca_runtime_check`, `fm_backend_orca_repo_ensure`, `fm_backend_orca_worktree_create`, `fm_backend_orca_worktree_path`, `fm_backend_orca_terminal_create` | each `rc=0`; no startup terminal returned, so the adapter created one |
| `fm_backend_orca_repo_ensure` then `fm_backend_orca_worktree_create` output | `repo_id=<uuid>`; `worktree_id=<repo uuid>::<worktree path>` and `worktree_path=<that same worktree path>`, where the repo uuid matched `repo_id` |
| The created worktree | listed by `git worktree list` on a new branch named for the task; its `.git` is a file (linked worktree) |
| `fm_backend_orca_send_text_line` then `fm_backend_orca_capture` | `hello-orca-42` and the worktree path read back |
| `fm_backend_orca_send_key C-c` against a running `sleep` | `rc=0`; `kill -0` on the process then returned 1 |
| `fm_backend_orca_send_key Escape` | `error: unsupported Orca key 'Escape'`, `rc=1` |
| `fm-control.sh <id> interrupt` for a `harness=claude`, `backend=orca` task in a scratch home | `rc=1`, `error: harness claude interrupts with Escape, which the orca backend cannot deliver; refusing to send a different key` |
| `orca terminal send --text` with the bytes `\x1b`, `\x15`, `\x07` and no `--enter` | `od -An -tx1` in the terminal read `1b  15  07` |
| `fm_backend_orca_capture` against `orca terminal read --screen` after `clear` and `echo alpha beta gamma` | capture: 13 lines, `source: stream`, including startup lines the `clear` had removed; screen read: 3 lines, `source: screen` |
| The same capture after a typed command line | read back as `sleep300; echosleep-ended-rc=$?`, its spaces dropped |
| `orca terminal close --terminal <handle> --json` with `sleep 313` running | `{"ptyKilled":true}`; status then `exited`; `kill -0` returned 1 |
| `orca worktree rm --worktree id:<id> --force --json`, the adapter's release | `{"removed":true}`; folder gone; task branch still listed by `git branch` |
| The same with `--delete-branch` added | `{"removed":true}`; folder and branch both gone |
| Environment inside a new terminal | `HOME` was the user's real home and `SHELL=/bin/zsh` with the user's own startup output, though the runtime ran under a scratch profile; `ORCA_TERMINAL_HANDLE` and `ORCA_WORKTREE_ID` were set |
| A variable exported where the runtime started | reached a newly created terminal |
| A program that exited with status 7 | `orca terminal wait --for exit` reported `"status":"exited","exitCode":0`, so this runtime's exit codes are not evidence |
| A read of a terminal handle after the headless runtime restarted | `terminal_handle_stale`; the worktree was still listed |
| The desktop app quitting and restarting | its terminal service process kept running and re-attached both existing sessions, per that service's own log |

In the same evaluation, with `tasks-axi` 0.2.6 on the PATH, `tests/fm-backend-orca.test.sh` passed 52 of 52 at that commit.

### Orca default first terminal

Verified on 2026-12-02 on macOS against the desktop app's Orca 1.4.284, in a throwaway git repository under `/private/tmp` whose Orca worktree was created and then removed.
`orca worktree create --no-parent --setup skip --json` returned `result.worktree.id` and `result.worktree.path` and no `result.terminal`.
`orca terminal list --worktree id:<that id> --json` then listed one live terminal.
After `fm_backend_orca_terminal_create` and `fm_backend_orca_close_foreign_terminals` for that worktree, the same list returned one terminal: the worker handle.

```sh
orca --version
# sourced bin/backends/orca.sh from Firstmate
fm_backend_orca_worktree_create <tmp-repo> <name>
orca terminal list --worktree id:<wt> --json
fm_backend_orca_terminal_create <wt> <name>
fm_backend_orca_fresh_shell <worker> <wt>
fm_backend_orca_close_foreign_terminals <wt> <worker>
orca terminal list --worktree id:<wt> --json
```

Observed:

```text
1.4.284
list_after_create 1
created_worker=term_b0c9ca9d-b30d-4596-ae8d-5b84291d4d31
list_after_close 1
handle term_b0c9ca9d-b30d-4596-ae8d-5b84291d4d31
```

Refresh: `bash tests/fm-backend-orca.test.sh` (fake Orca) and the live throwaway sequence above.

### Linux paired server

CLI lookup and readiness were verified on 2026-11-23 on Linux x86_64 against an Orca 1.4.271 paired server, whose install left `orca` and `orca-ide` wrappers in `~/.orca/cli/bin` with neither name on PATH.

```sh
env -i HOME="$HOME" PATH=/usr/local/bin:/usr/bin:/bin bash -c '. bin/fm-backend.sh; fm_backend_source orca; fm_backend_orca_bin; fm_backend_orca_runtime_check && echo runtime-ready; fm_backend_required_tool_available orca orca && echo tool-available'
```

Observed output:

```text
<home>/.orca/cli/bin/orca-ide
runtime-ready
tool-available
```

The runtime answered with the same `runtimeId` the paired macOS client reports for that server through `orca status --environment <name> --json`.
That check created no worktree, terminal, or agent; the [whole-task proof](#orca-whole-task-proof) covers spawn, steer, and cleanup on a Linux paired server.

### Orca agent state

Verified on 2026-11-23 on macOS against the desktop app's Orca 1.4.271, in a scratch repository, worktree, and terminals the check created and then removed, with Claude Code 2.1.331 (Haiku 5.5, `--permission-mode default`), Pi, and Oh My Pi signed in on subscriptions.
Each agent was started in its own Orca terminal; Claude's final run used a launch file ending in `exit`, as `fm-spawn.sh` stages it.
The adapter was read through `fm_backend_busy_state`, `fm_backend_agent_state`, and `fm-crew-state.sh` for a scratch task record naming that terminal.

```sh
orca agent list --worktree id:<worktree-id> --json   # .result.agents[] state and paneKey
orca terminal show --terminal <handle> --json        # .result.terminal tabId, leafId, agentIdentity
orca terminal read --terminal <handle> --limit 1 --json  # .result.terminal.status
```

| Screen | Orca | Adapter busy, agent | `fm-crew-state.sh` |
|---|---|---|---|
| Claude idle at its prompt | `done` | `idle`, `alive` | `state: unknown · source: pane · harness state unavailable (unknown missing)` |
| Claude running a 30-second foreground command, `esc to interrupt` | `working` | `busy`, `alive` | `state: working · source: pane · harness busy (orca-native)` |
| Claude asking `Do you want to create outside5.txt?` | `waiting` | `blocked`, `alive` | `state: parked · source: pane · waiting for input (orca-native)` |
| After `/exit`, the launch file's `exit` ended the shell | read `status: exited`, no listed agent | `unknown`, `missing` | `state: unknown · source: none · backend target gone: <handle>` |

The listed entry's `paneKey` equals `<tabId>:<leafId>` from `orca terminal show`.
Claude at its workspace-trust dialog also listed as `waiting`.
Pi and Oh My Pi each listed `working` through a 22-second foreground command and `done` after it.
In a further check on 2026-11-23 against Orca 1.4.271, each harness was asked to put a red-or-blue question to the user through an interactive question tool and wait, in its own scratch terminal that was then closed.
Oh My Pi showed its own `Red or blue?` question box with Red, Blue, and Other options; `orca agent list` reported `omp=blocked`, `fm_backend_busy_state` read `blocked`, and `fm-crew-state.sh` printed `state: parked · source: pane · waiting for input (orca-native)`.
This proves Oh My Pi's waiting for input and is the first real observation here of Orca's `blocked` state.
Pi replied in plain text that it has no interactive question tool and stopped; `orca agent list` reported `pi=done`, and `fm-crew-state.sh` printed `state: unknown · source: pane · harness state unavailable (unknown missing)`.
Pi asks no permission questions either, so waiting for input is unsupported for Pi on Orca; its busy, idle, and gone states remain proved.
After Claude, Pi, or Oh My Pi exited and left the shell running, the listing dropped the agent, while `orca terminal show` still named Pi and Oh My Pi as `agentIdentity`.
An unknown handle answered `{"ok":false,"error":{"code":"terminal_handle_stale"}}`.
`tests/fm-backend-orca.test.sh` and `tests/fm-spawn-orca-worktree.test.sh` pin the mapping, the pane match, and the legacy/raw launch file's exit.

On 2026-12-06, Orca 1.4.290 on Linux with Pi 1.6.1 and `openai-codex/gpt-6.1-sol` also passed a same-terminal replacement through the standard Pi adapter.
The worker replied `A5_WORKER_READY`; native `/quit` returned it to the launch-recorded shell, and `fm-control.sh <id> exit` printed `already-stopped <id> harness=pi backend=orca endpoint=<handle> worktree=<worktree>`.
`fm-control.sh <id> relaunch --harness pi --model openai-codex/gpt-6.1-sol --note <probe-note>` printed `relaunched <id> harness=pi from=pi model=openai-codex/gpt-6.1-sol effort=default backend=orca endpoint=<handle> worktree=<worktree>`, and a fresh `orca-ide terminal read --terminal <handle> --screen --json` contained the replacement's `A5_RELAUNCHED_READY` reply.
Before/after `orca-ide terminal show --terminal <handle> --json` reads matched on handle, PTY, incarnation, tab, leaf, and worktree IDs, and `/proc/<shell-pid>/stat` retained the recorded PID/start time.
The live Pi run's unknown-composer refusal through the typed `fm-control.sh exit` path remained intact; this check proves native exit followed by already-stopped exit and replacement, not that typed exit path or other harnesses.
On 2026-12-07, Orca 1.4.290 on Linux with Claude Code 2.1.337 (`claude-opus-5-5`) passed the typed path through the standard Claude adapter and its scrollback recorder.
`fm-control.sh <id> exit` printed `stopped <id> harness=claude backend=orca endpoint=<handle> worktree=<worktree>`; the terminal still read `running`, its launch-recorded login shell kept its PID with no children, and the adapter read the endpoint `dead`.
`fm-control.sh <id> relaunch --harness claude --model claude-opus-5-5 --note <probe-note>` printed `relaunched <id> harness=claude from=claude model=claude-opus-5-5 effort=default backend=orca endpoint=<handle> worktree=<worktree>`, and before/after `orca-ide terminal show --terminal <handle> --json` reads matched on handle, PTY, incarnation, tab, leaf, and worktree IDs.
Refresh the token-free kernel/owner-control cases with `bash bin/fm-test-run.sh tests/fm-orca-agent-check.test.sh`: a live idle login tree reads agent-free without a matching launch record; a foreground/background job and a descendant detached from the tty/session refuse; an unrelated process whose environment is unreadable does not block the idle-shell proof.
The [Orca lifecycle policy](../orca-backend.md#exit-and-relaunch) owns the current reuse boundary.

### Orca forgotten-terminal inventory

Verified on 2026-12-06 against Orca CLI 1.4.290 on a Linux paired server.
A real throwaway terminal disappeared from a successful terminal listing after close, while a plain read retained its `exited` tombstone.
A separately authorized, already-stale recorded handle answered `terminal_handle_stale` and was absent from a successful unfiltered inventory with `truncated=false`, a matching `totalCount`, and no omitted hosts.
The read-only classifier accepted that absence:

```sh
# From the repository root, TERMINAL is an authorized recorded stale handle.
bash -c '. bin/backends/orca.sh; fm_backend_orca_terminal_closed "$1"; rc=$?; printf "classifier exit=%s\\n" "$rc"; exit "$rc"' bash "$TERMINAL"
```

```text
classifier exit=0
```

This verifies only the backend decision, not a live worktree release: no close, kill, teardown, or state mutation was performed against the stale handle.

Verified on 2026-12-09 against Orca CLI 1.4.301 on macOS 27.0.1, a client paired with three servers.
The unfiltered listing's completeness fields, read with:

```sh
orca terminal list --json | node -e 'const d=JSON.parse(require("fs").readFileSync(0,"utf8")), r=d.result; console.log(JSON.stringify({ok:d.ok, n:r.terminals.length, totalCount:r.totalCount, truncated:r.truncated, hostIds:r.hostScope.hostIds, omitted:r.hostScope.omittedHostIds.length}))'
```

```text
{"ok":true,"n":48,"totalCount":48,"truncated":false,"hostIds":["local"],"omitted":3}
```

The three omitted hosts were the paired runtimes.
Twelve recorded task handles each answered `terminal_handle_stale` and were absent from that listing, and the classifier command above printed `classifier exit=0` for each.

The CLI-fixture regressions exercise landed teardown and fail-closed inventory cases:

```sh
bash bin/fm-test-run.sh tests/fm-backend-orca.test.sh tests/fm-teardown-endpoint-safety.test.sh
```

```text
ok - fm_backend_orca_terminal_closed: only complete successful inventory absence proves a stale handle closed; paired hosts omitted beside a listed local host count as complete; live, failed, malformed, partial and local-omitting queries refuse
ok - fm-teardown.sh backend=orca: a terminal absent from the complete local inventory permits landed cleanup, even with paired servers omitted
```

### Orca checked close and branch choice

Verified on 2026-11-23 against Orca 1.4.271 on macOS 27.0.1, on a scratch `orca serve` runtime started with the real-Orca lane's safeguards, in a scratch git repository whose task terminals ran the lane's own plain shell.
Each command below ran with `--json`; the table keeps the fields the adapter reads.

| Command | Result |
| --- | --- |
| `orca terminal close --terminal <handle>` with `sleep 401` running | `rc=0`, `result.close.ptyKilled: true` |
| `orca terminal read --terminal <handle> --limit 1` straight after that close, and again 3 s later | `rc=0`, `result.terminal.status: "exited"` both times |
| `orca terminal show --terminal <handle>` after that close | `connected: false`, `exitCause.kind: "operator_close"` |
| The same close sent again, then the same read | `rc=0`, `ptyKilled: true`; status still `exited` |
| `orca terminal read --terminal <handle> --limit 1` on a live terminal | `result.terminal.status: "running"` |
| `orca terminal close` and `read` on a handle the runtime never issued | `rc=1`, `ok: false`, `error.code: "terminal_handle_stale"` |
| `orca worktree rm --worktree id:<id> --force`, no commits | `removed: true`; branch kept |
| The same with `--delete-branch`, no commits | `removed: true`; branch deleted |
| The same with `--delete-branch`, one unmerged commit | `removed: true`, `result.preservedBranch: {branchName, head}`; branch kept |
| The same with `--delete-branch`, one commit fast-forward merged into `main` | `removed: true`; branch deleted |
| The same with `--delete-branch`, one commit whose content `main` gained through a separate commit | `removed: true`; branch deleted |

The same day the real-Orca lane below ran `fm-teardown.sh` on two scratch ship tasks against that Orca: one whose commit was merged into `main` lost its branch, and one forced over an unlanded commit kept it; both terminals read `exited` and both worktrees were gone.

### Orca second-mate home terminal

Verified on 2026-11-24 against Orca 1.4.271 on macOS 27.0.1, on a scratch `orca serve` runtime started with the real-Orca lane's safeguards, once with a plain folder and once with a git repository standing in for a second mate's home; each terminal ran the lane's own plain shell.
Each command below ran with `--json`; the table keeps the fields the adapter reads.

| Command | Result |
| --- | --- |
| `orca repo show --repo path:<home>` before registration | `ok: false`, `error.code: "repo_not_found"` |
| `orca repo add --path <home> --kind folder`, for both homes | `ok: true`, `result.repo.kind: "folder"`, `result.repo.id: <repo id>` |
| `orca worktree show --worktree path:<home>` | `result.worktree.id: "<repo id>::<home>"`, `result.worktree.path: "<home>"` |
| `orca terminal create --worktree id:<repo id>::<home>` | `result.terminal.handle: term_<uuid>` |
| `orca terminal show --terminal <handle>` | `result.terminal.worktreeId: "<repo id>::<home>"` |
| `pwd -P`, `$ORCA_TERMINAL_HANDLE`, `$ORCA_WORKTREE_ID` typed into that terminal | the home, the terminal's own handle, and `<repo id>::<home>` |
| `orca worktree rm --worktree id:<repo id>::<home>` | `ok: false`, `error.message: "Cannot delete the project root workspace. Remove the folder project instead."` |

### Orca whole-task proof

Proved in daily use, which stands as this section's proof: no separate proof run is made.
Observed on 2026-11-27 on Linux x86_64 in one Firstmate home with `config/backend` set to `orca`, against a paired Orca server at app 1.4.273 and CLI 1.4.277, with the home's code root at Firstmate `b38f7a4a`.
Harnesses installed there: Claude Code 2.1.332, Codex CLI 0.164.0, and Oh My Pi 19.2.1.

Six ship tasks ran in Orca worktrees under `~/orca/workspaces/<project>/fm-<id>`, from `fm-spawn.sh` to `fm-teardown.sh`, on 2026-11-26.
Each landed its PR, and each worktree is gone from disk and from the project's `git worktree list`:

```sh
for p in firstmate/fm-ahrprcheckwt firstmate/fm-fixfwdstategone firstmate/fm-stallgonelane firstmate/fm-ahrskillgate Agent-Harness-Reconfig/fm-ahrorcahookdig Agent-Harness-Reconfig/fm-ahrgardgate; do test -d ~/orca/workspaces/$p && echo "$p present" || echo "$p absent"; done
gh pr view <n> -R <owner>/<repo> --json state,mergedAt   # firstmate 81, 83, 84, 85; Agent-Harness-Reconfig 6542, 6543
```

Observed output: all six worktrees `absent`, and all six PRs `MERGED` on 2026-11-26.

Tasks live on the backend at the same read, with claude, codex, and omp harnesses:

```sh
grep -l '^backend=orca$' "$FM_HOME"/state/*.meta | wc -l
```

Observed output: `18`.
A worker on that runtime moved a steer that `fm-send.sh` delivered into its task inbox's `handled/` directory, and the Claude workspace-trust check (`bin/fm-claude-trust.sh`) registered every Orca worktree a Claude worker launched in.
Exit, relaunch, a second mate, and a real agent turn cancelled by an interrupt are not covered here.

### Orca environment source

The environment source was verified on 2026-10-14 on macOS 15.6.1 with tmux 3.6a, Bash 5.3.20, Bash 3.2.57, and zsh 5.9.

```sh
bash bin/fm-test-run.sh tests/fm-spawn-orca-worktree.test.sh
PATH="<dir with bash -> /bin/bash>:$PATH" /bin/bash bin/fm-test-run.sh tests/fm-spawn-orca-worktree.test.sh
```

Both runs passed with `FM_TEST_SUMMARY total=1 failed=0`.

The real-tmux case uses a private socket and synthetic values.
Without `tmux -u`, tmux's non-UTF-8 client output sanitized a multiline UTF-8 value; with it, the value survived unchanged under absent and C locales through sh, Bash, and zsh.
`show-environment -t =<session>` reported the automatically populated `SSH_AUTH_SOCK`, which the snapshot excludes because only allowlisted names are read.
A name present only in the server-global environment, or only as text inside another value, was refused.
The fake-Orca cases execute the real staged launch file under synthetic personal credentials and cover refusal before allocation, file privacy and deletion, deletion-failure refusal that keeps the interactive pane with and without errexit, reclaiming a launch file the pane never ran while the terminal stays open, reclaiming it when HUP, INT or TERM interrupts the spawn after the file is published but before the launch command is sent, during the consume wait, or between text delivery and Enter, a pane that wins the deadline unlink race, and the missing-source warning.

### Orca explicit terminal handle send

`fm-send.sh` reaching an Orca terminal that no task metadata records was observed on 2026-12-05 against Orca 1.4.290 (`orca status --json` `result.runtime.appVersion`, `state` `ready`) on the Linux paired server.
The target was a stand-in terminal running a composer stand-in that prints a rule and a bare `❯` row, reads one line, and appends it to a log.
`FM_HOME` was a scratch home with an empty `state/`.

```sh
cat > "$stand_in" <<'SH'
#!/usr/bin/env bash
while :; do
  printf '\n────────────────────\n❯ '
  IFS= read -r line || exit 0
  printf 'got: %s\n' "$line" >> "$1"
done
SH
chmod +x "$stand_in"
term=$(orca terminal create --worktree path:"$PWD" --title fm-send-standin --command "$stand_in $stand_in_log" --keep-open --json | jq -r .result.terminal.handle)
FM_HOME=$scratch bin/fm-send.sh "$term" 'hello from fm-send'; echo "live handle rc=$?"
FM_HOME=$scratch bin/fm-send.sh term_00000000-0000-0000-0000-000000000000 'hello' 2>&1 | grep -o "not a live orca endpoint"
FM_HOME=$scratch bin/fm-send.sh mainseat 'hello' 2>&1 | grep -o "is not resolvable"
cat "$stand_in_log"
```

Output:

```text
live handle rc=0
not a live orca endpoint
is not resolvable
got: hello from fm-send
```

The live handle took the typed plane with a confirmed submit and created no task inbox, while a stale handle and a bare guess were refused before anything was typed.
`tests/fm-backend-orca.test.sh` pins both the delivery and the stale-handle refusal.

### Real-Orca lane

`tests/fm-backend-orca-live-e2e.test.sh` is the refresh command for this section on each Orca release: it drives the adapter against a disposable `orca serve` runtime it starts and stops itself, and its header owns the safeguards that keep it off the operator's live terminals.
It is opt-in, with `FM_ORCA_LIVE_E2E=1`.
It passed on 2026-11-23 against Orca 1.4.271 on macOS 27.0.1, run over ssh with `/usr/local/bin` on the PATH:

```sh
FM_ORCA_LIVE_E2E=1 bash bin/fm-test-run.sh tests/fm-backend-orca-live-e2e.test.sh
```

```text
ok - orca live lane: Orca 1.4.271 runtime 28e86e76-e848-4fcf-87b9-012881887aab passes register, worktree, own-shell send, Enter, Ctrl-C, checked close, release, and teardown's branch choice
FM_TEST_SUMMARY total=1 failed=0 skipped_gate=0 duration_ms=34978
```

The same lane run against the previous `bin/fm-teardown.sh`, which deleted the task branch with `git branch -D` whatever the landed-work test found, failed with `not ok - Orca 1.4.271: forced teardown deleted the unlanded branch fm-orca-td-forced`.

On 2026-11-23 an ungated scratch-runtime probe on macOS with Orca 1.4.271, run over ssh, showed why the safeguards exist.
The Orca terminal started the operator's own login shell, which inherited `SSH_CONNECTION` from the runtime and ran a login rule that attached it to the operator's live default tmux server, so keys sent to the scratch terminal reached a live agent session.
`tests/fm-backend-orca-live-safety.test.sh` pins the safeguards with a fake `orca`: the runtime environment carries no `SSH_*`, `TMUX`, `TMUX_PANE` or `ORCA_*` identity, no key is sent unless the terminal's last row is the lane's own nonce prompt, and no repository, worktree or terminal call is made unless `orca status` reports the runtime id the lane's runtime printed.
Verified on 2026-11-23 on Linux x86_64 with Bash 5.3:

```sh
bash bin/fm-test-run.sh tests/fm-backend-orca-live-safety.test.sh tests/fm-backend-orca-live-e2e.test.sh
```

```text
FM_TEST_SUMMARY total=2 failed=0 skipped_gate=1
```

The skip is the opt-in live lane; with `FM_ORCA_LIVE_E2E=1` on a host without `orca` it fails rather than skips.

## cmux

The current compatibility floor is cmux 0.64, and the active live evidence uses 0.64.17 build 97 on macOS aarch64.
Real tests use only exact `fm-test-` workspaces guarded by `tests/cmux-test-safety.sh` and never quit or relaunch the captain's app.

```sh
cmux version
cmux ping
```

Observed version:

```text
cmux 0.64.17 (97) [9ed29d81a]
```

Source and live checks established the five control modes:

- `off` starts no listener.
- `cmuxOnly` rejects an external Firstmate process by ancestry.
- `automation` uses an owner-only 0600 socket with no handshake.
- `password` uses the same 0600 socket plus `auth <password>`.
- `allowAll` uses a 0666 socket with no authentication.

The live default rejection was `Access denied - only processes started inside cmux can connect`.
The live password challenge was `Authentication required - send auth <password> first`.
The app configuration writer did not retain a hand-added socket password, which is why the operator guide requires Settings and a local Firstmate password source.

Current active CLI findings:

| Guarantee | Command shape | Result |
| --- | --- | --- |
| Create | `new-workspace --name <title> --cwd <dir> --focus false --id-format uuids` | Created one workspace with one surface without focusing it. |
| Fresh readiness | `list-panes --workspace <id> --json --id-format uuids` | Found a brand-new surface before content existed. |
| Fresh read counterexample | `read-screen` before any write | Returned `internal_error: Failed to read terminal text`. |
| Literal send | `send --workspace <id> --surface <id> -- <text>` | Left text unsubmitted. |
| Keys | `send-key ... enter|escape|ctrl-c` | All shared key operations worked. |
| Nested cwd | `current_directory` plus foreground subshell | Structured cwd froze; the marker-delimited `pwd` probe found the live cwd. |
| Last surface | `close-surface` on the only surface | Refused with `invalid_state: Cannot close the last surface`. |
| Last workspace | `close-workspace` on the only workspace in a window | Printed success but left the workspace present. |

The last-workspace workaround was reverified on 2026-07-10 in Automation mode.
After creating one unfocused unnamed sibling in the same window, `close-workspace` removed the exact task workspace and left only cmux's default sibling.
A selected non-last workspace closed directly, proving that window cardinality rather than selection is the trigger.

Source inspection confirmed each workspace constructor creates a new UUID with no restored-id input.
Recovery therefore remains title-based.
The bundled Claude wrapper was observed stripping `CMUX_*` variables on its failed socket-probe path while retaining the app bundle id, supporting the macOS-only bundle-id and ancestry fallbacks.

```sh
tests/fm-backend-cmux.test.sh
tests/fm-backend-cmux-smoke.test.sh
```

The real smoke proves socket access, fresh readiness, current-path probing, send and keys, bounded capture, title identity, and guarded exact cleanup.

### Claude composer confirmation

The borderless Claude composer confirmation was verified on 2026-08-09 with cmux 0.64.22 build 102 and Claude Code 2.1.226 on macOS aarch64.
An isolated real Claude worker rendered a bare `❯` plus U+00A0 row between horizontal rules.
The cmux classifier returned `empty`, and one `fm-send.sh --resolve-key <key> ALBATROSS` command - which used the typed path before ordinary task steers moved to the inbox - appended the matching `resolved` event before the worker reported completion.
The terminal capture contained exactly one submitted `❯ ALBATROSS` row.
The dated proof used this command:

```sh
FM_CMUX_CLAUDE_COMPOSER_LIVE=1 bin/fm-test-run.sh tests/fm-cmux-claude-composer-live-e2e.test.sh
```

That guard still addresses the worker by task selector, so it no longer reaches the typed submit path and is not a current refresh entry point for this guarantee.
The portable classifier regression is `tests/fm-backend-cmux.test.sh`.

## Paseo

The current compatibility floor is Paseo 0.8, and the active live evidence uses Paseo 0.8.0 on macOS.
The bundled CLI was found at `/Applications/Paseo.app/Contents/Resources/bin/paseo`, and the daemon was already healthy on `127.0.0.1:6767` (`paseo status`).

Real live checks used a throwaway project directory, its shared `firstmate` workspace, and `fm-test-` scoped probe terminals, torn down (project included) at the end of the pass.

Current active CLI findings:

| Guarantee | Command shape | Result |
| --- | --- | --- |
| Workspace create | `workspace create --path <dir> --isolation local --title firstmate --json` | Created the shared workspace under the project registered for `<dir>`; a second call for the same path reused that project and did not add another. |
| Project registration | `project ls --json`, `project delete <id>` | Paseo registers the project by path on workspace create and keeps it after its workspaces are archived; `project delete` removes it from the sidebar and leaves the folder on disk (verified on 0.9.2). The adapter deletes only a project for one of the home's own clones. |
| Workspace adoption | `workspace ls --json` | Reports the title in `name` and the cwd normalized (no doubled slash) but not symlink-resolved, so adoption matches the raw, logical, and physical path. Duplicate titles are allowed; the adapter adopts the first match. |
| Terminal create | `terminal create --workspace <id> --cwd <dir> --name <name> --json` | Created one terminal tab bound to that workspace, unfocused; a second create in the same workspace added a sibling tab. |
| Literal send | `terminal send-keys <id> -l -- <text>` | Left text unsubmitted. |
| Submit | `terminal send-keys <id> Enter` | Submitted the pending literal. |
| Escape | `terminal send-keys <id> Escape` | Accepted; in zsh's emacs keymap the bare Escape stays pending and fuses with the next key whatever the gap, so the smoke test never sends text right after it. |
| Key tokens (source) | `terminal send-keys <id> <key>` versus `-l` | The 0.8.0 bundle's `@getpaseo/client` `resolveKeyToken` maps only Enter, Tab, Escape, Space, BSpace, C-c, C-d, C-z, C-l, C-a, and C-e and returns any other name unchanged, so it is typed as text; `-l` writes its argument as raw input, which is how the adapter delivers Ctrl-U as `0x15`. |
| Capture | `terminal capture <id> -S --json` (also `--ansi` for styled reads) | Returned `{terminalId, lines[], totalLines}`; the probe round-trip echoed `hello-paseo-probe` back in `lines`. |
| Kill | `terminal kill <id>` | Removed only that tab; the sibling tab and the workspace stayed live. |
| Workspace retire | `workspace archive <id>` after the last `terminal kill` | On Paseo 0.9.2, closing the last task tab of a per-project `firstmate` workspace for a clone under the home's `projects/` archived it and deleted that project, under the home-wide `state/.paseo-workspace.lock` shared with spawn; a tab placed in Firstmate's own workspace (found by home cwd from a Paseo agent) closed without archiving that workspace. |
| Stderr noise | any call from inside a Paseo agent | The CLI prints an Electron warning on stderr before its JSON, so parsed calls never merge stderr into stdout. |
| Worktree create | `worktree create` | Available; Treehouse remains the worktree provider, so this adapter never calls it. |

Running inside a Paseo agent exposes `PASEO_AGENT_ID`, `PASEO_AGENT_CWD`, and `PASEO_CLI`; a terminal tab created with `terminal create` exposes `PASEO_TERMINAL_ID`, `PASEO_WORKSPACE_ID`, `PASEO_CLI`, and no `PASEO_AGENT_ID`; both carry `__CFBundleIdentifier=sh.paseo.desktop` from LaunchServices (verified live 2026-09-18).
None of them selects the backend: `fm_backend_detect` ignores every Paseo marker, because they reach every descendant process including a tmux server started from a Paseo tab.
`PASEO_WORKSPACE_ID` and `PASEO_AGENT_ID` are consulted only after an explicit selection, to find Firstmate's own workspace for task tabs.

```sh
tests/fm-backend-paseo.test.sh
tests/fm-backend-paseo-smoke.test.sh
```

The real smoke proves daemon reachability, shared-workspace creation and adoption, sibling tabs without a second project, current-path probing, send and keys, bounded capture, tab-only kill, and guarded exact cleanup, mirroring the cmux smoke's shape against Paseo's own CLI surface.

## Rex

The current compatibility floor is Rex API revision 5 for both the CLI and the server.
The active live evidence was gathered on 2026-10-21 on macOS 26.6.2 with jq 1.8.1 against the personal Rex server, using the CLI the server bundle ships:

```text
$ rex version
rex 0.0.1792607779-g171246
commit: 1712469ff26fb10b37b53ea6f60d5a86f8ba9f3a
built: 2026-10-21T18:36:19Z
api: revision 5 (supports 0 to 5)
$ rex --autostart=false api call server.status | jq .api_revision
5
```

The evidence below used scratch sessions labeled `fm-test-*` on the personal Rex server, before private-server isolation; its transcripts are not the current test procedure.
[`tests/rex-test-safety.sh`](../../tests/rex-test-safety.sh) owns the current isolation contract.
Whether `session.create` changes the attached app remains unverified; follow the private-server isolation contract above rather than probing the live server.

Current active CLI findings:

| Guarantee | Command shape | Result |
| --- | --- | --- |
| Not found | `rex --autostart=false block call -s <sid> -b <unknown block> size` | `Error: block target "block:<uuid>" not found`, exit 3. |
| Unreachable | `rex --autostart=false -S unix:///nonexistent/rex.sock ls --json` | `Error: rex server is not running` / `rex server autostart is disabled`, exit 4. |
| Server address | `rex whoami --json` | `.endpoint` names the socket the CLI resolves; `REX_SERVER` in the environment did not redirect the CLI, while `-S` did, so the adapter records the reported endpoint rather than the variable. |
| Tab create | `rex window new -s <sid> <label> --focus=false --cwd <dir> --json` | Returned `window_id` and `block_ids`; the session's `active_window_id` did not change; `rex run` requires a command, so it cannot open a task's login shell. |
| Session create | `rex new <label> --window <label> --cwd <dir> --json` | Returned `session_id` and `initial_windows[0].{window_id,block_ids}`. |
| Resize | `rex block call -s <sid> -b <bid> resize '{"columns":200,"rows":50}'` | Applied to an unviewed block (`size` then read `{"columns":200,"rows":50,...,"owner":null}`). |
| Process view | `rex block call -s <sid> -b <bid> process` | `foreground{pid,name,path,argv0,cwd}`, `ancestors[]`, and `last_exit`; `foreground.cwd` followed a nested shell started with `cd <dir> && exec /bin/sh`, and a Claude Code 2.1.308 block read `{"pid":46775,"name":"2.1.308","argv0":"claude"}` with ancestors `zsh`, `login`. |
| Shell foreground over a harness | `rex block call -s <sid> -b <bid> process` on rex 0.0.1792787366-g623b2d, 2026-10-24 | A pane whose fish login shell started Claude Code 2.1.310 through a fish function and a bash shim read `{"foreground":{"pid":68540,"name":"fish",...},"ancestors":[treehouse, fish, login]}`, while `ps -o pid=,ppid=,pgid=,tpgid=,comm=` showed `82205 68540 68540 68540 bash` and `82263 82205 68540 68540 .../2.1.310/claude`: the harness shares the shell's foreground process group and appears only among the foreground's descendants. |
| Plain capture | `rex capture -s <sid> -b <bid>` | A 100x10 block holding `a`, `b`, a prompt, and six blank rows returned `a\nb\n/tmp \n❯ \n`: trailing blank rows are dropped. |
| Styled capture | `rex capture -s <sid> -b <bid> --format=vt` | The same block returned all ten rows joined by CRLF and ending in `\r\n`, so the empty bottom row is implicit. |
| Styled read with cursor | `rex block call -s <sid> -b <bid> format '{"format":"vt","extra_cursor":true}'` | `.content` held the same CRLF-joined grid without the capture's final line feed, followed by the cursor as `ESC[<row>;<col>H` with a 1-based screen row; the adapter restores the implicit bottom row, derives the viewport as the last `size.rows` rows, and anchors the composer on that row. An idle OpenCode 1.19.3 at 200x50 ended `ESC[45;6H`, inside its composer, with its status line drawn below it (`tests/fixtures/rex-opencode-1.19.3/`). |
| Event script | `rex --autostart=false do -s <sid> --for <N>s <script.lua> --args '<json>'` | The `listening:` banner went to stderr, each handler's `print` reached stdout line by line, `rex.after(0, ...)` ran once the handlers were listening, the run exited 0 at the `--for` deadline, and a session that does not exist exited 3. |
| Close | `rex block close -s <sid> <bid>` | Later reads of the block exit 3; closing a window's last block closes the window, and a session left with no windows stays until `rex kill <sid>`. |

Live adapter and control-plane evidence on that build:

- A Claude Code 2.1.308 worker started in a task block read `alive` with native state `idle` and composer `empty`; submitting a one-word prompt through `fm_backend_send_text_submit` returned `empty`, after which `busy_state` read `busy` with native `working` for two one-second polls and then `idle` with native `done`.
- Literal text typed without Enter read composer `pending`, and Ctrl+U returned it to `empty`.
- `bin/fm-control.sh <id> interrupt` printed `interrupt-delivered ... backend=rex verified=agent-alive cancel=unconfirmed`; `exit` printed `stopped ...`, a second `exit` printed `already-stopped ...`, and after the block was closed `exit` printed `endpoint-gone ...`.
- `bin/fm-control.sh <id> relaunch` on that gone block opened a fresh tab in the recorded session, launched Claude there, and rewrote the record with the new `rex_window_id` and `rex_block_id`; `bin/fm-peek.sh` showed the worker's reply and `bin/fm-send.sh` delivered a steer it answered.
- A relaunch that refused after creating its tab left a bare-shell tab carrying the task's block label, and the next reclaim closed it before opening its own.

```sh
tests/fm-backend-rex.test.sh
tests/fm-backend-rex-smoke.test.sh
tests/fm-backend-rex-eventwait-smoke.test.sh
FM_REX_COMPOSER_LIVE=1 tests/fm-backend-rex-composer-live-e2e.test.sh
tests/fm-afk-launch.test.sh
```

```text
$ bash tests/fm-backend-rex-smoke.test.sh
ok - real rex: created the test's own session session:<uuid>
ok - real rex: a Rex-hosted launcher gets a focus-safe 200x50 tab in its own session; duplicates are refused
ok - real rex: line submit, capture, and a derived viewport of exactly size.rows lines; literal and every mapped key send
ok - real rex: current_path follows a nested shell; agent_state reads dead at a shell, ambiguous under another program
ok - real rex: OSC 7501 records from the foreground shell drive busy_state
ok - real rex: kill closes exactly the task tab and the recorded server proves it gone
ok - real rex: relaunch reclaim opens a tab in the exact session, and a gone session returns 2 creating nothing
ok - real rex: no state-changing call left the test sessions and every other session is byte-identical
```

The away launcher's Rex end-to-end case in `tests/fm-afk-launch.test.sh` printed:

```text
ok - rex e2e: captain session unchanged after start (no tab or split)
ok - rex e2e: daemon launched in its own dedicated session, recorded by exact id
ok - rex e2e: captain session unchanged after stop
ok - rex e2e: daemon session killed by exact id on stop
ok - rex e2e: record + .afk cleared on stop
```

### Push events

Rechecked on 2026-10-22 on the same Rex build, macOS, and jq.
A program status edge drives the event reader as Rex delivers it in `terminal.program_status_changed`, with `ev.record` carrying `state`, `kind`, `app`, `msg`, and `owner.pid`; `terminal.child_exited` and `block_closed` name the block whose program exited or which closed.

```text
$ bash tests/fm-backend-rex-eventwait-smoke.test.sh
ok - real rex: the push capability gate passes without starting a server
ok - real rex: a driven blocked edge returns its record, with Rex's kind and message, 146ms after the report was sent
ok - real rex: the watcher fast path enqueues a stale wake carrying Rex's blocked kind and message
ok - real rex: an escalated block is not re-delivered and the reader runs its whole budget (2092ms for 2s)
ok - real rex: closing a watched block ends the wait 120ms later for an immediate poll
ok - real rex: a reader that cannot start returns 2 and the watcher falls back to polling
ok - real rex: no state-changing call left the test sessions and every other session is byte-identical
```

Real harness edges on that build, each captured by `fm_backend_wait_transition rex` running across the harness's launch or turn:

- Claude Code 2.1.308 asking an `AskUserQuestion` question reported `{"state":"blocked","kind":"question","app":"claude-code","msg":"answer: red or blue? (red · blue)","owner":{"pid":27995,"name":"2.1.308"}}`, and the wait returned the record `...|blocked|claude-code|question: answer: red or blue? (red · blue)` 106ms after Rex's `updated_at` for it.
- Grok 1.0.67's workspace-trust dialog reported `blocked` with kind `permission`, and the wait returned `...|blocked|grok-build|permission: Trust this folder?`.
- Codex 0.163.0's workspace-trust dialog reported no program status, so it reached no push edge.

### Attention marks

Checked on 2026-10-23 on `rex 0.0.1792607779-g171246`, macOS, and jq.
Rex attributes a record written to a pane's terminal to that pane's foreground process, so without the `app=firstmate` exclusion an opt-in attention mark would read as the worker's own blocked state.

```text
$ bash tests/fm-backend-rex-eventwait-smoke.test.sh
ok - real rex: an opt-in attention mark is one app=firstmate record on the task's pane, titled with its tab label
ok - real rex: a Firstmate mark rewritten during a wait never escalates, through the real event reader
ok - real rex: the pane's own blocked report still escalates beside a mark, and clear removes only Firstmate's record
```

### Worker tools on Rex

Rechecked on 2026-10-22 on the same Rex build.
Each installed tool ran in its own `fm-test-` session through the real control plane: `fm-spawn.sh --relaunch` launched it on a bare-shell task tab with a one-word prompt, then `bin/fm-peek.sh`, a `bin/fm-send.sh` steer it answered, `bin/fm-control.sh` `interrupt` during a `sleep 40` turn, `exit`, a second `exit`, and `relaunch` with a second one-word prompt.
Busy and composer state were polled every second through `fm_backend_busy_state` and `fm_backend_composer_state`.
Every tool below printed `interrupt-delivered ... verified=agent-alive cancel=unconfirmed`, then `stopped`, then `already-stopped`, then `relaunched`, and answered both prompts; the guard refused no call outside its session.

| Tool and version | Model | Program status (OSC 7501) | Busy source read on Rex | Composer |
| --- | --- | --- | --- | --- |
| Claude Code 2.1.308 | `haiku` | `working`, `done`, `blocked` (`claude-code`) | `claude-hook` | `empty` idle and after each submit |
| Codex 0.163.0 | `gpt-6-luna` | `working`, `idle` (`codex`) | `unknown codex-unverified`, the shared Codex contract | `empty` |
| Grok 1.0.67 | default | `working`, `done`, `blocked` (`grok-build`) | `rex-native` while working, `grok-regex` after | `empty` |
| OpenCode 1.19.3 | `openai/gpt-6-luna-fast` | none | `opencode-plugin` | `empty` with the cursor-anchored read |
| Pi 0.87.0 and Pi signed 0.87.0 | `openai-codex/gpt-6-luna` | none | `pi-ext` | `empty` |
| Muse Code 1.4.11 | default | `working`, `done` (`muse`) | `rex-native` while working, `muse-session-log` after | `empty` |
| Devin 3000.11.1 | default | none | `devin-hook` | `empty` |

OpenCode 1.19.3 draws a status line below its composer, so the cursorless bottom-most read reported `unknown` and exit, relaunch, and steers refused until the composer read anchored on Rex's cursor row.
Codex and Grok each showed a workspace-trust dialog for the scratch repository, which the run answered as an operator before the steps above.
The launches set `DISABLE_AUTOUPDATER=1`, `OPENCODE_DISABLE_AUTOUPDATE=1`, and `MUSE_NO_AUTO_UPDATE=1`, and every tool's version was unchanged afterwards.

Untested on Rex:

- Cursor Agent 2026.09.28 is installed but not signed in on this machine; its tab showed `Press any key to log in...`, the composer read `unknown`, and `exit` correctly refused to type into that screen.
- Kimi, Oh My Pi, Gemini, Rovo Dev, Antigravity, Command Code, and Polytoken are not installed here, so Command Code stays refused on Rex.

The idle composer of every installed tool the live guard covers, read on Rex with and without the cursor:

```text
$ FM_REX_COMPOSER_LIVE=1 bash tests/fm-backend-rex-composer-live-e2e.test.sh
ok - claude (2.1.308 (Claude Code)): real idle composer classifies empty on rex
ok - claude (2.1.308 (Claude Code)): the same idle screen read cursorless is not pending (verdict: empty)
ok - codex (codex-cli 0.163.0): real idle composer classifies empty on rex
ok - codex (codex-cli 0.163.0): the same idle screen read cursorless is not pending (verdict: empty)
ok - opencode (1.19.3): real idle composer classifies empty on rex
ok - opencode (1.19.3): the same idle screen read cursorless is not pending (verdict: unknown)
ok - pi (0.87.0): real idle composer classifies empty on rex
ok - pi (0.87.0): the same idle screen read cursorless is not pending (verdict: empty)
ok - grok (grok 1.0.67 (2fe064390d07) [stable]): real idle composer classifies empty on rex
ok - grok (grok 1.0.67 (2fe064390d07) [stable]): the same idle screen read cursorless is not pending (verdict: empty)
# harness absent, not verified here: kimi
ok - muse (Muse Code 1.4.11 (1.4.11-R6667.1)): real idle composer classifies empty on rex
ok - muse (Muse Code 1.4.11 (1.4.11-R6667.1)): the same idle screen read cursorless is not pending (verdict: unknown)
ok - real rex: no state-changing call left the test sessions and every other session is byte-identical
```

Use the [Rex regression entry points](../rex-backend.md#regression-entry-points) to refresh this record after a Rex upgrade, and the opt-in live composer guard after any tool upgrade.

## T3 Code

### Orchestrator V2 transport

The `/mcp` transport was verified live on 2026-10-08 against `t3 v0.0.46-nightly.20261008.2833` (npm launcher plus native `@t3code/t3-darwin-arm64`), run as a loopback lab server with `T3CODE_TELEMETRY_ENABLED=false`, with Claude Code 2.1.295, codex-cli 0.160.1, node 26.8.2, and treehouse 2.3.0 on macOS arm64.
That run drove `bin/fm-t3-mcp.mjs` through an earlier standalone wiring of the same helper in a scratch Firstmate home, scratch project, and private Treehouse pool root.
T3 stable 0.0.45 lacks the `t3_thread_*` tools, and 0.0.46 nightly answers 404 for the pre-V2 `POST /api/orchestration/dispatch` route.

```sh
bin/fm-t3-mcp.mjs login --url http://127.0.0.1:<port> --access full-access --t3 <t3> --base-dir <t3-base-dir>
bin/fm-t3-mcp.mjs status
t3 auth session revoke <id> --base-dir <t3-base-dir>
```

```text
{"ok":true,...,"environmentId":"<id>","serverVersion":"0.0.46-nightly.20261008.2833",...,"telemetry":"off"}
{"ok":true,...,"exists":true,"archived":true,"status":"interrupted","activeRunId":null,...}
{"ok":false,"error":{"code":"unauthorized",...}}
```

Measured on that run:

| Step | Result |
| --- | --- |
| Spawn, including the Treehouse lease and idle-thread launch | 18.3 s |
| Spawn return to a Claude scout's `done` line, report, and captain-hold gate | 20.7 s |
| Inbox steer send to the worker's `handled/` acknowledgement | 8.2 s |
| Interrupt of a running `python3` tool call, confirmed by `t3_thread_wait` | 3.2 s; the child was gone 2 s later |
| Teardown, including the archive read-back and slot return | 12.5 s; the slot read `available` afterwards |
| A Codex `gpt-5.6-luna` scout from spawn to `done` | 43 s; teardown completed |

Live facts the backend relies on:

- `t3_thread_launch` without a message creates an idle thread whose `worktreePath`, `providerInstanceId`, and `runtimeMode` read back exactly as requested, under a T3-assigned `mcp:<uuid>` id.
- A launch on a path that is not one of the project's git worktrees is refused with `invalid_request`, and no thread is created.
- `t3_thread_send` with a repeated `clientRequestId` returns the same run instead of a second turn.
- `t3_thread_interrupt` on an idle thread returns `no_active_run`; on a running turn, `t3_thread_wait` then reports `interrupted`.
- `t3_thread_organize archive` reads back `archived:true` with `activeRunId:null`, and a later send is refused with `thread_not_sendable`.
- T3's Claude reads the worktree's `.claude/settings.local.json`: Firstmate's busy and turn-end hooks fired, and a lab commit carried no agent co-author trailer.
- The listening server's process environment showed `T3CODE_TELEMETRY_ENABLED=false`, so status reported `telemetry: off`.
- After `t3 auth session revoke`, `t3 auth session list` reported no active sessions and the next helper call was refused as unauthorized.
- The 0.0.46 nightly binary's schemas offer the `root`, `existing_worktree`, and `worktree` launch workspace strategies, `t3_thread_list` filtered by status per project, and no session-stop tool, which is why a secondmate launches at `root` and `fm-control.sh exit` refuses.

### Adapter wiring on Linux

This backend's own wiring was verified live on 2026-10-10 against `t3 v0.0.46-nightly.20261010.2935` running as the service-managed server on Linux x86_64 (kernel 7.0.0), with Claude Code 2.1.296, codex-cli 0.162.1, node v24.21.0, and treehouse 2.1.0.
The server ran with telemetry on, so every verb printed the telemetry warning.
The run used a scratch Firstmate home (`config/backend` `t3code`, a fresh `login` credential, and `config/t3code-instances`), a scratch project with a bare origin, and the default Treehouse pool root.

```sh
bin/fm-t3-mcp.mjs login --access full-access
bin/fm-brief.sh lab-scout-1 lab --scout
bin/fm-spawn.sh lab-scout-1 <home>/projects/lab --scout --model claude-haiku-5-5 --effort low
bin/fm-send.sh lab-scout-1 "<steer>"
bin/fm-control.sh lab-scout-3 interrupt
bin/fm-teardown.sh lab-scout-1
bin/fm-spawn.sh lab-scout-2 <home>/projects/lab --scout --harness codex --model gpt-6-luna --effort low
```

| Step | Result |
| --- | --- |
| Spawn of a Claude scout, including the Treehouse lease and the launch turn | 2.2 s |
| Claude scout from spawn to its report | under 30 s |
| Inbox steer during a running turn | delivered as `steered`; the worker moved `001.msg` to `handled/` and applied it before its `done` line |
| `fm-control.sh interrupt` during a running `python3` tool call | `interrupt-delivered lab-scout-3 harness=claude backend=t3code verified=agent-alive cancel=confirmed`; the child process was gone 2 s later |
| Teardown | 2.1 s; the thread read `archived:true` with no active run and the slot read `available` |
| Codex `gpt-6-luna` scout from spawn to `done` | about 30 s; teardown completed |

Live facts this run added:

- Threads created before the V2 switch keep their plain UUID ids and read through `t3_thread_read` as ordinary idle threads, so a task recorded before the switch keeps a readable endpoint.
- `t3_thread_read` pages the activity view oldest first from `afterPosition`, and `thread.itemCount` is the visible item count, which is how `capture` reads the tail.
- `thread-for-root` on the Firstmate home resolved the captain's own T3 thread, whose id is a plain UUID.
- On Linux the listener's environment is NUL-separated `/proc/<pid>/environ`, which the telemetry probe parses.
- T3 detaches the provider session after the archive asynchronously, so its Claude or Codex process can still be running in the slot when the archive reads back; teardown's worktree-process reaper ended it for both harnesses before the slot returned.

### Run identity, pending requests, and secondmate retirement

The behavior added after the Orchestrator V2 review was verified live on 2026-10-10 against the same `t3 v0.0.46-nightly.20261010.2935` service-managed server on Linux x86_64, with Claude Code 2.1.296, node v24.21.0, and treehouse 2.1.0.
It used a fresh scratch `login` credential, a scratch Firstmate home with `config/backend` `t3code`, a scratch project with a bare origin, and a scratch standalone secondmate home; every scratch thread was archived afterwards.

```sh
bin/fm-t3-mcp.mjs login --access full-access --label fm-review-fixes-scratch
bin/fm-spawn.sh lab-v2-scout-1 <home>/projects/lab --scout --harness claude --model claude-haiku-5-5 --effort low
bin/fm-t3-answer.sh lab-v2-scout-1
bin/fm-t3-answer.sh lab-v2-scout-1 <request-id> '{"Which label should the report use?":"beta"}'
bin/fm-send.sh lab-v2-scout-1 "<steer starting a 240 s python3 tool call>"
bin/fm-control.sh lab-v2-scout-1 interrupt
bin/fm-teardown.sh lab-v2-scout-1
bin/fm-spawn.sh lab-v2-sm <sm-home> claude --model claude-haiku-5-5 --effort low --backend t3code --secondmate
bin/fm-teardown.sh lab-v2-sm
```

The watcher's event wait ran from a scratch script that sources the real watcher for the scratch home and calls `event_wait_or_sleep` with a 10 s interval.

| Step | Result |
| --- | --- |
| Spawn of a Claude scout, including the catalog-resolved selection and the `t3_thread_configuration` read-back | 5.6 s; the worktree's `CLAUDE.local.md` carried no pull-request-tool clause |
| The scout's question through Claude's question tool | the first event-wait cycle returned in 1 s with `stale: <thread> (t3code: agent blocked - waiting on human: T3 question <request-id> pending - read and answer with bin/fm-t3-answer.sh, ...)` |
| `fm-t3-answer.sh` list, then answer | `pendingRequestCount:1`, `approvals:0`, the question and its `alpha`/`beta` options; the answer landed, the escalation marker cleared, and the next cycle raised no wake |
| The scout's report | `Report label chosen: beta.` and `done` |
| Inbox steer starting a 240 s `python3` tool call | sent in 3.7 s; the tool call started |
| `fm-control.sh interrupt` | `interrupt-delivered lab-v2-scout-1 harness=claude backend=t3code verified=agent-alive cancel=confirmed` in 3.8 s, confirmed on the interrupted run itself; the child was gone 2 s later |
| Scout teardown | 13.4 s; the reaper ended the late-detaching provider process, the thread read `archived:true` with no active run, and the slot read `available` |
| Secondmate spawn in a standalone home, charter turn | 4.8 s; the charter turn completed, and an idle Claude provider process stayed rooted in the home |
| Secondmate retirement | 8.2 s; `teardown: reaping leaked secondmate home process(es) for lab-v2-sm: <pid>` ran after the proven archive and before the home was removed; the provider process was gone and the thread read `archived:true` |

Live facts this run added:

- Claude's question tool in a T3 thread is a `user_input` runtime request: it raises `pendingRequestCount` and is listed, read, and answered through the `t3_pending_request_*` tools, keyed by question text.
- Every tool in the capability gate, including `orchestrator_capabilities`, `t3_thread_configuration`, and the pending-request tools, is offered to an OAuth `mcp-client`, and the catalog reports `driverKind` per instance (`claudeAgent`, `codex`).
- A launch's `t3_thread_configuration` reads back the requested instance, model, and options.
- The provider process of an idle secondmate thread stays running in its home until after the archive reads back.

### Stable 0.1.0

The backend was verified live on 2026-10-17 against stable `t3 v0.1.0` (npm launcher plus native `@t3code/t3-darwin-arm64`), run as a loopback lab server with `T3CODE_TELEMETRY_ENABLED=false`, with Claude Code 2.1.302, node v26.8.2, and treehouse v2.3.0 on macOS 26.3 arm64.
It used a scratch Firstmate home with `config/backend` `t3code`, a scratch project with a bare origin, and a private Treehouse pool root; the lab credential was revoked and the server stopped afterwards.
T3 0.1.0 grants a full-access `mcp-client` `orchestration:read`, `orchestration:operate`, `settings:write`, and `source-control:write`, and its OAuth decision refuses a pairing code that does not cover all four, which the 0.0.46 nightlies did not require.

```sh
bin/fm-t3-mcp.mjs login --url http://127.0.0.1:<port> --access full-access --t3 <t3> --base-dir <t3-base-dir>
bin/fm-spawn.sh lab1 projects/labproj --scout --harness claude --model claude-haiku-5-5 --effort low
bin/fm-send.sh lab1 "<steer>"
bin/fm-control.sh lab1 interrupt
bin/fm-control.sh lab1 exit
bin/fm-teardown.sh lab1
```

```text
{"ok":false,"error":{"code":"oauth_failed","message":"/oauth/mcp/decision failed: That pairing code cannot grant this access, and it is now used up. Create one with the standard scopes, or choose Read only with a new code."}}
{"ok":true,...,"access":"full-access","scope":"orchestration:read orchestration:operate settings:write source-control:write",...,"serverVersion":"0.1.0"}
interrupt-delivered lab1 harness=claude backend=t3code verified=agent-alive cancel=confirmed
{"ok":true,...,"exists":true,"archived":true,"status":"interrupted","activeRunId":null,...}
```

The first line is the sign-in with only the read and operate scopes; the second is the sign-in with all four.

| Step | Result |
| --- | --- |
| Spawn of a Claude scout, including the Treehouse lease and the launch turn | 9.3 s |
| Claude scout from spawn to its `done` line and report | 28.3 s |
| Inbox steer send to the worker's `handled/` acknowledgement | 7.8 s |
| `fm-control.sh interrupt` during a running `python3` tool call | 2.0 s, `cancel=confirmed`; the child was gone 2 s later and the thread read `interrupted` |
| `fm-control.sh exit` | refused before anything was sent |
| Teardown, including the archive read-back and slot return | 23.5 s; the thread read `archived:true` with no active run, the record was removed, and the slot read `available` |

### Permission approvals in the activity view

The approval part of the pending-request signature was checked against the stable `t3 v0.1.0` source (tag `v0.1.0`, commit `81493efb`); no permission approval was triggered on the live lab server.
Paths are in the T3 Code repository at that tag.

- `t3_pending_request_list` returns only `user_input` requests (`apps/server/src/mcp/toolkits/thread/handlers.ts:203-208`), while `pendingRequestCount` counts every pending runtime request (`apps/server/src/mcp/OrchestratorMcpService.ts:771`), so the question tools cannot list an approval.
- `t3_thread_read` with `view: "activity"` returns every visible turn item, while the default `messages` view keeps only messages and plans (`apps/server/src/orchestration-v2/ProjectionStore.ts:5196`); `itemCount` is the length of the whole visible timeline in either view (`ProjectionStore.ts:5237`), so a tail read can start from it.
- Each activity item carries its turn-item id as `itemId` and its status as `status` (`packages/contracts/src/orchestratorMcp.ts:412-423`, built at `OrchestratorMcpService.ts:889` and `:896`), and an `approval_request` item is rendered in that view (`OrchestratorMcpService.ts:838`); T3 Code's own mobile activity list handles the same type (`apps/mobile/src/lib/threadActivity.ts:451`).
- Both drivers Firstmate runs create the item with `type: "approval_request"` and `status: "waiting"`: Claude at `apps/server/src/orchestration-v2/Adapters/ClaudeAdapterV2.ts:5763-5779` and Codex at `apps/server/src/orchestration-v2/Adapters/CodexAdapterV2.ts:4190-4204`; every other adapter at that tag uses `waiting` too.
- The item id is derived from the runtime request id as `turn-item:runtime-request:<requestId>` (`packages/provider-core/src/server/IdAllocator.ts:293-294`), so each approval has its own stable id.
- Answering the request moves the item to `completed`, or `cancelled` on a decline or cancel (`apps/server/src/orchestration-v2/Orchestrator.ts:7407-7410` and `:7477`), so only an unanswered approval reads `waiting`.
- `maxCharsPerItem` accepts 1 to 50000 (`packages/contracts/src/orchestratorMcp.ts:363`); the helper reads the activity view at 600, the value `capture` already uses live.

### Claude pull-request tools

T3's `link_pull_request`, `list_thread_pull_requests`, and `unlink_pull_request` tools crashed a Claude session on a pre-V2 T3 build, so Claude workers were told not to call them.
On 2026-10-10, against `t3 v0.0.46-nightly.20261010.2935` with Claude Code 2.1.296, a scratch Claude thread (`claudeAgent`, `claude-haiku-5-5`) called all three, linking and unlinking the merged `https://github.com/kunchenguid/firstmate/pull/1`, and its run completed with every call answered.
That build is `FM_BACKEND_T3CODE_PR_TOOLS_VERIFIED_FROM` in `bin/backends/t3code.sh`; Claude workers on an older or unreadable server keep the clause.
The opt-in guard repeats the check and fails naming both versions:

```sh
FM_T3CODE_PR_TOOLS_LIVE=1 FM_CONFIG_OVERRIDE=<home>/config bin/fm-test-run.sh tests/fm-backend-t3code-pr-tools-live-e2e.test.sh
```

```text
ok - t3code live: T3 0.0.46-nightly.20261010.2935 with 2.1.296 (Claude Code) (claudeAgent claude-haiku-5-5) ran link_pull_request, list_thread_pull_requests, and unlink_pull_request in a Claude thread without a crash
```

### Live transport guard

The token-free guard checks the gate, the project catalog, a typed missing-thread read, and the supervisor lookup against the server the configured credential names, and changes nothing there.

```sh
FM_CONFIG_OVERRIDE=<home>/config bin/fm-test-run.sh tests/fm-backend-t3code-live-e2e.test.sh
```

```text
ok - t3code live transport: T3 0.1.0 environment <id> passes the gate (telemetry=off)
```

That result is from the 2026-10-17 stable 0.1.0 lab run; refresh it with the command above after signing in.

### Portable regression coverage

```sh
tests/fm-t3-mcp.test.sh
tests/fm-backend-t3code.test.sh
tests/fm-backend.test.sh
tests/fm-daemon.test.sh
```

The fake models the T3 protocol facts that hide defects when simplified: cursor paging, the read cap of 100, a wait on the exact run or else the latest by ordinal, an interrupt and an archive whose run ends asynchronously, a send committed before a reply that can be lost, and a pending-request count that includes approvals the question tools cannot see.
`tests/fm-t3-mcp.test.sh` drives the helper against `tests/t3-fake-server.mjs`: the PKCE sign-in, origin defaults, every gate and credential refusal, real-path project matching, catalog-resolved selection, launch binding and configuration read-back with their uncertain and refused outcomes, send idempotency and the unconfirmed verdict for a lost reply, a JSON-RPC server error, T3's catch-all `orchestration_error`, or a tool error without a code (each of which also leaves a launch uncertain), capture and its 500-line bound, exact-run interrupt claims, pending questions and the per-approval signature, the bounded event wait and its re-armed slices, session close, the proven archive, and paged supervisor lookup.
`tests/fm-backend-t3code.test.sh` drives the adapter, spawn, control, watcher, away daemon, and teardown against the same fake: model selection, the status table, kill ordering, per-directory environment and the Codex trust warning, the Claude pull-request-tool version boundary, worker and secondmate spawn, the secondmate credential link, launch-setting refusals, abort, including a secondmate home's environment removal, slot freshening before launch, isolation-rejected, dirty-slot, and uncertain-launch lease retention, tracked Codex configuration and tracked `CLAUDE.local.md` preservation, the exit and relaunch refusals, lost-reply resends through `fm-send.sh`, the push escalation of pending questions, including under a fractional poll interval, and `bin/fm-t3-answer.sh`, failed-run secondmate resume, the secondmate home shutdown barrier for pooled, standalone, and nested homes and its `lsof` refusal before any archive, the wedge and dead-agent paths, and stale-alert retention and re-arming under unknown busy state.
`tests/fm-backend-t3code.test.sh` also covers the refusal to replace a T3 secondmate whose thread cannot be proven closed, and `tests/fm-secondmate-liveness.test.sh` pins the unchanged best-effort close on tmux.
`tests/fm-daemon.test.sh` covers discovery precedence and native busy state.

The tracked Codex configuration guard is independent of the transport and passed on 2026-09-15 with `codex-cli 0.154.0` and Python 3.14.7.
It proves the project model survives, `FM_TASK_ID` reaches `command/exec`, ordinary staging and commits retain the original configuration blob, and teardown restores the original CRLF bytes and Git flag.
It capability-skips when Codex is absent and fails on absence when explicitly requested:

```sh
FM_T3_CODEX_CONFIG_LIVE=1 bin/fm-test-run.sh tests/fm-backend-t3code.test.sh
```

```text
ok - codex-cli 0.154.0: project config retained; shell FM_TASK_ID=t3codextrk2
```

### Per-directory environment evidence

Adapter smokes on 2026-09-15, through the pre-V2 transport, established the transport-independent facts this backend still relies on.
Claude and Codex both received per-directory environment through their native project configuration.
Claude required the task-worker statement in the worktree's git-excluded `CLAUDE.local.md` to accept the encoded launch brief.
A Codex mid-turn steer joined the running turn.

On 2026-10-22, on T3 0.1.0 with codex-cli 0.163.0, a Codex scout spawned on a loopback lab server into a project its Codex configuration did not trust ran without `FM_TASK_ID`, `FM_TASK_INBOX`, `GOTMPDIR`, or the hook entry, although its leased worktree's `.codex/config.toml` held them.
The same spawn, from the same code, into a project whose main checkout that configuration trusts printed all four from its leased worktree:

```text
FM_TASK_ID=[lab10] FM_TASK_INBOX=[<lab>/home/state/lab10.inbox] GIT_CONFIG_VALUE_0=[<lab>/home/state/lab10.git-hooks] GOTMPDIR=[/tmp/fm-lab10/gotmp]
```

Codex's own `config/read` on a leased worktree, through `codex app-server` with an isolated `CODEX_HOME`, gives the same split: the project layer is listed either way, but its values apply only when the worktree, or the main checkout it belongs to, is trusted; a trusted parent directory does not count.
Write order is not the cause: T3 starts a thread's Codex session with `thread/start` at the thread's first turn (`apps/server/src/orchestration-v2/ProviderTurnStartService.ts:656` calling `apps/server/src/orchestration-v2/Adapters/CodexAdapterV2.ts:6571` at tag v0.1.0), after spawn has written the file.

## tern

The compatibility floor documented with this adapter is Tern 0.9.4.
This host measured `tern 0.9.4 (b9ef74c)` on 2026-10-19 inside a remote Tern block (`TERM_PROGRAM=tern`, `TERN_PANE` set).

### Host boundary measured here

Read-only CLI probes on this host (no create/close against the captain's live Default session), including TernAdapter's own-block measurements:

| Probe | Result |
| --- | --- |
| `tern --version` | `tern 0.9.4 (b9ef74c)` |
| `tern ls --json` | Succeeded; listed the live Default session and its blocks (ids are integers; do not touch captain blocks). |
| `tern process <block> --json` | Succeeded; returned `{pane,child,group,foreground}` with pid/name/argv/cwd. |
| `tern whoami --json` | Succeeded; returned remote identity hops. |
| `tern capture <block>` / `--ansi` on an omp TSP block | Empty (no transcript text). |
| `tern capture <block> --surfaces` | Succeeded; JSON `{"block","text"}` main-region transcript without omp's composer; byte-identical with or without `--scrollback` on this host. |
| `tern ctl state` and `tern ctl carly lua ...` | Failed immediately with `{"ok":false,"error":"no Tern window on this machine shows this pane"}` (exit 1). |

Therefore:

- Session-daemon scripting (`ls` / `process` / `capture --surfaces`) can work on a remote-host block without a local Tern window.
- Native agent-state via `tern ctl` is unavailable on this host and must degrade to `unknown` rather than fail hard (`FM_BACKEND_TERN_CTL_TIMEOUT` bounds each call; default 5s).
- Composer caps are deliberately conservative (`styled=0 cursor=0 identity=0`) with no native identity or styled-classifier proof; on omp TSP surfaces observed here, composer-only submit proof is `unknown` and native state is the submit path when `ctl` works.
- Real-binary smoke (`tests/fm-backend-tern-smoke.test.sh`) requires `tern`, `jq`, a successful `tern ls --json`, **and** a successful `tern ctl state`; it capability-skips (exit 0) when the control endpoint is absent even if `ls` works, and only ever creates sessions named `fm-test-smoke-*` cleaned through `tests/tern-test-safety.sh`.
- This record does **not** claim a live spawn/steer/teardown proof or a desktop-window native-agent proof on this host.
- Not live-verified here: key chord names against a desktop window, `send text` with flag-looking text, `tern run` semantics, rename pinning, focus behaviour of new session/tab, and successful `ctl` agent entries.

### Portable and smoke entry points

```sh
env -u TERM_PROGRAM -u TERN_PANE -u TERN_PANE_SOCKET -u TERN_WINDOW_KEY -u TERN_WINDOW_SOCKET -u TERN_IDENTITY \
  bash bin/fm-test-run.sh --family tern
```

Recorded on 2026-10-19 against this worktree (ambient Tern markers unset so the suite does not inherit the captain block):

```text
FM_TEST_SUMMARY total=2 failed=0 skipped_gate=1 duration_ms=22983
tests/fm-backend-tern.test.sh exit=0 duration_ms=22502
tests/fm-backend-tern-smoke.test.sh exit=0 duration_ms=29 gate_skip=true
skip: no Tern window control endpoint (tern ctl state failed) - native agent state cannot be exercised here
```

The fake-CLI unit suite reported 70 ok cases and exit 0, including full-spawn environment and metadata coverage through `fm-spawn.sh`.
The real-binary smoke capability-skipped on the absent control endpoint exactly as designed; it did not create or close any session.
This still does not claim a desktop-window native-agent or live spawn/steer/teardown proof.

Safety: real tests may touch only sessions named `fm-test-*` through `tests/tern-test-safety.sh`, and must never close the captain's live remote Default blocks observed on this host.

## Codex App host tools

A reusable Desktop host-tool smoke ran on 2026-07-06 against Codex Desktop bundle version 26.623.101652, build 4674, bundle id `com.openai.codex`.
Local paths and task-specific ids are intentionally not retained here.

The host-tool sequence was:

1. list a saved project;
2. create a Desktop-owned worktree thread;
3. recover and read the thread while active and after completion;
4. verify the thread appended a Firstmate status line and wrote its report;
5. send a follow-up to the same thread;
6. read the completed follow-up;
7. archive the exact thread;
8. read the archived transcript with state `notLoaded`.

Observed guarantee: a Desktop-owned thread can write Firstmate lifecycle files when the prompt provides an authorized absolute path, and create, send, read, and archive work at the Desktop host-tool layer.
The missing guarantee remains a supported shell-callable bridge that lets Firstmate perform those operations against the same visible Desktop endpoint.
App-server partial methods and raw socket experiments do not satisfy that bridge contract.

## Cursor Agent CLI

Cursor runs crewmate, scout, secondmate, and primary work; [`supervision.md`](supervision.md#cursor-primary-park-2026-08-13) owns the primary evidence.
The evidence below was produced on 2026-08-11 against the installed signed CLI on macOS 26.5.2 arm64 with tmux 3.6a, running as `kunchenguid`, and extended on 2026-08-13 with the tmux composer verdict below.

- Binary: `~/.local/bin/cursor-agent`, canonicalizing into `~/.local/share/cursor-agent/versions/2026.08.11-e8db854/cursor-agent`.
- Version: `cursor-agent --version` reported `2026.08.11-e8db854`, and `cursor-agent status` reported a logged-in account.
- Both installed names, `cursor-agent` and the legacy alias `agent`, resolve into that same versioned install tree.

Resolution prints the STABLE launcher rather than the canonical target, because the canonical path carries a version the CLI replaces on its own auto-update.

### Process identity

`#{pane_current_command}` and `ps -o comm=` disagree for cursor, which is why identity reads both:

| Source | Observed value |
| --- | --- |
| `#{pane_current_command}` | `node` |
| `ps -o comm=` | `/Users/<user>/.local/bin/cursor-agent` |
| child argv | `.../bin/cursor-agent --use-system-ca .../versions/2026.08.11-e8db854/index.js --trust --yolo` |

`node` matches no harness name pattern, so a cursor pane is identified from Cursor's own name or install tree in the path or argv[0].
An unrelated `node` or `agent` matches neither and classifies `other`, which the liveness callers fold into `ambiguous` rather than `dead`.
A live cursor pane returned `alive`; a plain shell pane in the same run returned `dead`.

### Environment markers and detection ordering

Read from the live agent process and from a tool subprocess it spawned:

| Marker | Where observed |
| --- | --- |
| `CURSOR_INVOKED_AS=cursor-agent` | the agent process itself, and its children |
| `CURSOR_AGENT=1` | child/tool processes only |
| `CURSOR_CONVERSATION_ID=<uuid>` | child/tool processes |
| `AGENT_TRANSCRIPTS=<projects-root>/<slug>/agent-transcripts` | child/tool processes |

Cursor does not clear an inherited `CLAUDECODE`, so ordering decides the verdict within the marker layer.
With both markers set and ancestry silent, `bin/fm-harness.sh` reports `cursor`; with `CLAUDECODE` alone it still reports `claude`.
[Harness detection precedence](#harness-detection-precedence) owns what happens when a structural ancestor of another harness is present, which outranks either marker.

### Composer

Cursor's composer is a BARE row whose prompt glyph is `→` (U+2192); there is no border.
Its idle placeholder is `Plan, search, build anything` in a fresh session and `Add a follow-up` after a completed turn.

The styled capture of an idle composer row was:

```
ESC[48;2;21;21;21m ESC[2m→ ESC[0;7mESC[48;2;21;21;21mPESC[0;2mESC[48;2;21;21;21mlan, search, build anythingESC[0m
```

The glyph and the placeholder tail are dim (SGR 2), but the cell under the terminal cursor is reverse video (SGR 0;7).
Reverse video is neither dim nor a dark foreground, so ghost stripping leaves a lone `P` and an idle composer read `pending` before the fix.
After teaching the shared classifier the glyph, both placeholders, and the plain-row remnant rule, the same captures read `empty` on the styled cursorless backends, while real typed text - including text typed to exactly match the placeholder - still read `pending`.
An unstyled capture has no ghost-strip proof and correctly stays `unknown`.

#### tmux composer verdict, corrected 2026-08-13

The 2026-08-11 record that a Cursor pane's tmux composer verdict is `unknown` in every state described the cursor-ANCHORED read, which remains true: `#{cursor_y}` was 25 with `#{cursor_flag}` 0 on an idle pane, pointing below the footer, so tmux's cursor row is not a composer locator for Cursor.
Read cursorlessly, the same live capture classifies correctly, so the composite verdict is no longer `unknown`:

```text
cursor_y=25  cursor_flag=0
with-cursor : unknown      cursorless : empty     (idle composer)
with-cursor : unknown      cursorless : pending   (real typed text, not submitted)
with-cursor : unknown      cursorless : unknown   (agent exited to a shell)
```

`bin/fm-tmux-lib.sh` therefore reclassifies cursorlessly only when the pane's foreground process group is provably Cursor, so every other harness keeps the strict blank-cursor-row posture.
That supplies the genuine composer-empty proof required for away-mode escalation delivery.
A live injection through `bin/fm-supervise-daemon.sh`'s own `inject_msg` into a real Cursor pane returned 0 and the pane processed the typed `FIRSTMATE_OP: v1 away-supervisor:` escalation.

`tests/fm-tmux-agent-liveness.test.sh` pins this with real processes and no Cursor installed: it asserts the cursor-anchored source is blind, that the composite still reads `empty` idle and `pending` with typed text, that an identical screen stays `unknown` when the pane is not Cursor, and that a stale Cursor screen over a dead shell never reads `empty`.

#### tmux composer verdict, fully dim placeholder 2026-10-21

On 2026-10-21 the same idle shape was captured again from cursor-agent 2026.10.19-6bbf2c4 on tmux.
`#{cursor_y}` was still below the footer with `#{cursor_flag}` 0, and `fm_tmux_pane_is_cursor` still matched `~/.local/bin/cursor-agent`.
The placeholder row had changed: `→ Add a follow-up` was one SGR 2 run on background `48;2;42;44;57`, with half-block rules above and below and no reverse-video cell.
Ghost stripping emptied that row, and the empty-content guard treated any plain row longer than a lone glyph as `unknown`, so the composite stayed `unknown` and relaunch and exit refused.
The plain row is still the anchored placeholder, so that guard now reads it `empty`.
Bright text, including text typed as exactly `Add a follow-up`, is not stripped and stays `pending`.

```text
composer row : ESC[48;2;42;44;57m ESC[2m→ Add a follow-upESC[0m
before       : idle composite unknown    fm_backend_composer_state unknown
after        : idle composite empty      fm_backend_composer_state empty
typed        : bright `Add a follow-up`  pending
```

`test_matrix_cursor_fully_dim_placeholder` in `tests/fm-composer-lib.test.sh` pins this shape and asserts the row ghost-strips to empty, so the older reverse-video remnant path cannot satisfy it.
`tests/fm-tmux-agent-liveness.test.sh` repeats the idle `empty` and typed `pending` verdicts through a real pane whose foreground binary is `cursor-agent`.
Refresh the Cursor liveness evidence with:

```sh
FM_HARNESS_LIVENESS_DRIFT=1 bin/fm-test-run.sh tests/fm-harness-liveness-drift-live-e2e.test.sh
```

On 2026-10-22 that command classified cursor-agent 2026.10.22-27dcf5f alive at `comm cursor` strength.

### Busy state

Cursor writes a per-conversation transcript at `<projects-root>/<workspace-slug>/agent-transcripts/<conversation-id>/<conversation-id>.jsonl`.
Each turn is bracketed by a `role:user` open and a typed `{"type":"turn_ended","status":...}` close.
Observed closes: `success` for a completed turn, and `aborted` with `"error":"User aborted/interrupted manually."` after a single Escape.

The trailing close landed 0 seconds after the pane's busy footer cleared on a normal turn.
The transcript does NOT accumulate one close per turn, so a count of closes is not a progress signal; only the trailing record is.
After an interrupt the aborted close was observed within seconds in some runs and not within twenty seconds in others, so `bin/fm-control-lib.sh` deliberately claims no cancellation acknowledgement for cursor.

Binding never reconstructs cursor's workspace-slug directory name, which collapses path separators.
Cursor records the exact absolute workspace path in each project directory's `.workspace-trusted`, and the binding matches on that value.

### Rendered busy token, delivery only

Mid-turn the pane showed a braille spinner plus a verb, and `ctrl+c to stop` on the composer row; both the verb line and that token were absent the instant the turn ended.
The same version rendered `Working` in one turn and `Running` in the next, so the TOKEN is matched and the verb is not.
This row is a delivery guard for submit acknowledgement only; recorded worker state comes from the transcript fold.

### Launch, lifecycle, and skills

| Fact | Observed |
| --- | --- |
| Workspace trust | `--trust` suppressed the prompt; `--yolo` alone did NOT, and the prompt blocks a fresh worktree |
| Autonomy | `--yolo` (alias of `--force`); the footer renders `Run Everything` |
| Worktree | `-w/--worktree` allocates a SECOND worktree under `~/.cursor/worktrees` and is never passed |
| Effort | no effort flag exists; requested effort stays in task metadata |
| Interrupt | single Escape; the pane showed `Cancelled` and the composer returned to its placeholder, so no clear key is needed |
| Exit | `/exit` |
| Skill invocation | `/<skill>`; cursor discovers firstmate's user-level skills, and `/no-mistakes` autocompleted with firstmate's own description and invoked the skill |
| Slash popup | real: the first Enter closes the popup and a SECOND Enter submits, the same hazard as grok, covered by the submit core's retried Enter |

### End-to-end

A throwaway scout was spawned through `bin/fm-spawn.sh --scout --backend tmux` on a real cursor worker and driven to completion:

1. the launch delivered its brief positionally and the agent executed it;
2. `state/<id>.cursor-session` was written with the task worktree;
3. the transcript fold read `busy` mid-turn and `idle` after it;
4. `bin/fm-send.sh` delivered a steer through the then-current typed path and exited 0;
5. `bin/fm-control.sh <id> interrupt` cancelled a running turn;
6. `bin/fm-control.sh <id> exit` stopped the agent;
7. `bin/fm-teardown.sh` refused until the scout's report and decision gate were satisfied, then removed the session record.

### Herdr backend

The tmux run above is the reference; this section is the separate Herdr proof, produced on 2026-08-12 against Herdr 0.8.0 (client and server, protocol 19) and the same signed `cursor-agent` 2026.08.11-e8db854 on macOS 26.5.2 arm64.
Every step ran inside an isolated `fm-lab-` session provisioned by `bin/fm-herdr-lab.sh`, launched from a neutral parent outside any Herdr pane, with the live default session's pane count checked before, during, and after; it stayed at 7 throughout.

**Herdr's native agent state is unusable for Cursor.**
A 60-sample probe of `agent get` across a full turn reported `agent_status=blocked` in every state - idle, mid-turn, and after.
The typed submit path's idle baseline is therefore structurally unreachable for Cursor, and every typed send falls into the composer branch.

| Pane state | Composer verdict | Rendered footer |
| --- | --- | --- |
| Idle | `empty` | no busy token |
| Text typed, not submitted | `pending` | no busy token |
| Mid-turn | `pending` (placeholder plus `ctrl+c to stop` on one row) | `ctrl+c to stop` |

Herdr draws the composer's rules with the half-block glyphs U+2584 and U+2580 rather than the box-drawing family.
Before those were taught to the shared edge detector, a bare composer's wrap region ran through its own closing rule and swallowed the model and path footer, so an idle pane read `pending`.
Measured as an A/B on the same live pane, the pre-fix classifier returned `pending` and the current one returned `empty`.

The idle fix alone did not confirm typed delivery, because the composer branch reads the mid-turn row instead.
With the rendered-footer transition in place, a typed-plane `bin/fm-send.sh` invocation exited 0 and the steer executed in the pane; the same send previously exited 1 with `delivery unconfirmed; verdict=pending` on a message that had actually landed.

The rest of the lifecycle was driven end to end on that worker:

1. `bin/fm-spawn.sh --scout --backend herdr` placed the worker and it executed its brief;
2. the transcript fold read `busy` mid-turn and `idle` after, unchanged from tmux, so the recorded worker state is backend-agnostic;
3. `bin/fm-control.sh <id> interrupt` reported `cancel=unconfirmed` by design and the pane showed `Cancelled`, with the footer and the fold both returning to idle;
4. `bin/fm-control.sh <id> exit` stopped the agent through the slash popup and the pane returned to its shell;
5. `bin/fm-teardown.sh` refused until the scout's report and decision gate were satisfied, then removed the session record and returned the worktree.

Other harnesses on Herdr are unaffected by the edge-detector change.
All seven live panes of the running default session - one Pi, four Claude, two plain shells - classified identically under the pre-fix and current classifiers.

**Typed-submit confirmation is verified on tmux and Herdr only.**
Zellij, cmux, Orca, and Paseo share a submit core that never consults the busy footer, so a typed-plane Cursor send there lands but `fm-send` reports delivery unconfirmed and exits non-zero; ordinary text steers ride the durable inbox and exit 0 at enqueue.
Teaching that shared core the same transition is deliberately separate work, because it changes the submit path for every harness on those four backends and needs its own live validation on each.

The portable regression is `tests/fm-cursor-harness.test.sh`, the composer captures are pinned in `tests/fm-composer-lib.test.sh`, and the Herdr submit and footer behavior is pinned in `tests/fm-backend-herdr.test.sh`.
Refresh this harness-dependent proof before accepting a cursor upgrade:

```sh
FM_HARNESS_LIVENESS_DRIFT=1 bin/fm-test-run.sh tests/fm-harness-liveness-drift-live-e2e.test.sh
```

## Pi supervision branch

The supervision-branch extension (`.pi/extensions/fm-branch-supervision.ts`, [docs/pi-supervision-branch.md](../pi-supervision-branch.md)) builds its second session through the Pi SDK surface: `createAgentSession` (including its `model`, `modelRuntime`, and `thinkingLevel` options), `DefaultResourceLoader` with `extensionFactories`, `SessionManager`, `createBashToolDefinition` with a `spawnHook`, `sendCustomMessage` for routine notes, `appendEntry` and `registerEntryRenderer` for captain outcomes, the `before_provider_request` hook, the command context's model registry for picker candidates, a fresh `ModelRuntime` for isolated-branch resolution, and Pi's own `getSupportedThinkingLevels`/`clampThinkingLevel` plus its `getThinkingLevel` and `thinking_level_select` extension surface for effort.
In TUI mode, its `/supervision-model` model list is drawn with Pi's own `SelectList`, `Input`, `fuzzyFilter`, and `DynamicBorder` through the extension context's `ui.custom` surface, which is what bounds and searches a long catalog.

Processing-retry visibility was verified on 2026-09-27 against Pi 0.87.1 with a local intercepted provider stream, without credentials or an external provider request:

```sh
bin/fm-test-run.sh tests/fm-pi-branch-extension.test.sh
FM_PI_BRANCH_LIVE_E2E=1 npm exec --yes --package=typescript@5.9.3 -- bin/fm-test-run.sh tests/fm-pi-branch-live-e2e.test.sh tests/fm-pi-primary-types.test.sh
```

```text
ok - real Pi SDK 0.87.1 suppresses only empty or exact-repeat retry finals, retains first and differing replies after reopen, buffers retry streaming, and keeps outcomes retryable
ok - tracked Pi extensions pass strict no-emit typecheck against Pi 0.87.1
```

The guard runs the extension through Pi's actual message event runner, renders its streamed replies with the stock assistant component, and checks both live agent state and a reopened session file.
The portable processing-turn case additionally covers whitespace-only replies, a one-character difference, prose alongside acknowledgment calls, signed reasoning and tool-call preservation, rejected and partial acknowledgements, busy follow-ups, user steering, and both orderings of a user message batched with a processing request.
Other primary harnesses do not load this Pi extension, and these event and persistence boundaries are independent of the runtime session backend.

Evidence produced 2026-08-25 on macOS 26.5.2 arm64, Node v24.13.1:

- Historical real-SDK guard: `FM_PI_BRANCH_LIVE_E2E=1 bin/fm-test-run.sh tests/fm-pi-branch-live-e2e.test.sh` against the globally installed `@earendil-works/pi-coding-agent` 0.81.1 printed `ok - real Pi SDK 0.81.1 accepts the branch session construction and preserves an unpromptable wake`.
  The guard read no credentials and made no provider call: an isolated empty `PI_CODING_AGENT_DIR` left model resolution empty, so the branch's first prompt failed fast and exercised the former direct-branch fallback.
  That fallback probe predates watcher-owned settlement and is not current evidence for the replacement-safe delivery boundary.
  The same run confirms that a real `ModelRegistry` over that empty agent dir still exposes the picker-facing availability surface, then pins `openai/no-such-live-model` and proves that the branch's own `ModelRuntime` refuses the unresolvable pin instead of silently running supervision on main's model.
- Model-pin precedence: the same guard run printed `ok - real Pi SDK 0.81.1 applies an explicit branch model on create and over a reopened session's recorded model`.
  It declares a local `fm-live-fake` provider in an isolated `models.json`, never contacts it, and proves through `session.model` that an explicit model is applied on create, still wins over the model a reopened session recorded, and is absent-pin-restorable - the SDK behavior needed when a model or effort change reopens the current main session's branch conversation.
- Effort-pin vendor contract: the same guard run printed `ok - real Pi SDK 0.81.1 reports its own supported effort levels and applies an explicit branch effort over a reopened session's recorded level`.
  Over its own local never-contacted provider it confirms that `getSupportedThinkingLevels` still returns `["off","minimal","low","medium","high","xhigh","max"]` for a model mapping every extended level, narrows to `["off","minimal","low","medium","high"]` for a reasoning model mapping none, returns `["off"]` for a non-reasoning model, and that `clampThinkingLevel` lowers `max` to `high` on the narrow model while collapsing an unrecognized token to `off` - which is why the extension rejects an unrecognized pin before that clamp can see it.
  It then proves through `session.thinkingLevel` that an explicit effort is applied on create, that a reopened session with no override restores its own recorded level, that an explicit effort beats that recorded level, and that an over-ceiling effort is clamped rather than refused.
  The recorded-level cases need a session file Pi will actually restore from, and Pi flushes one only once an assistant message exists, so the guard appends the level change and that message through the real `SessionManager` rather than hand-writing the format.
- Picker primitives: on 2026-08-26, after the final portable-shell and sentinel fixes, `bin/fm-test-run.sh tests/fm-pi-branch-extension.test.sh` again printed `ok - the installed Pi still bounds the picker's list and ranks its search` against the same installed 0.81.1 package.
  That case imports the real `SelectList`, `Input`, `fuzzyFilter`, and `DynamicBorder`, renders a 42-row catalog through the real `SelectList` at the visible bound the extension asks for, and fails naming the installed version if Pi stops exporting a primitive or stops bounding what it renders; it skips when no npm package is installed, and the portable stubbed cases in the same file hold the ordering, search, and branch-only-pin behavior everywhere.
- Strict typecheck: `tests/fm-pi-primary-types.test.sh` printed `ok - tracked Pi extensions pass strict no-emit typecheck against Pi 0.81.1` with the branch extension and its imported libraries included.
  [The extension's effort-vocabulary assertion](../../.pi/extensions/fm-branch-supervision.ts) owns that invariant; the [typecheck](../../tests/fm-pi-primary-types.test.sh) owns the checked SDK matrix.
- Historical custom-message provider conversion: on 2026-08-26, `FM_PI_BRANCH_LIVE_E2E=1 bin/fm-test-run.sh tests/fm-pi-branch-live-e2e.test.sh` against installed `@earendil-works/pi-coding-agent` 0.84.1 printed `ok - real Pi SDK 0.84.1 delivers a custom message to the provider as user text carrying only content, so the captain outcome's typed envelope is what reaches the model`.
  The guard passes a typed captain outcome and a plain rendered routine note through Pi's exported `convertToLlm`, proves that `customType` and `display` are not model-visible identity, and classifies the resulting provider text with `bin/fm-operational-input.sh`.
  This evidence explains the superseded model-relay path but is no longer the captain-delivery contract.

### 2026-08-28 Pi 0.84.4 SDK compatibility refresh

The credential-free live guard and strict typecheck were rerun against the installed `@earendil-works/pi-coding-agent` 0.84.4 package after the Pi primary compatibility repair.
The live guard used an isolated empty `PI_CODING_AGENT_DIR`, inspected no credentials, and made no provider call.

```sh
npm exec --yes --package=typescript@5.9.3 -- bash tests/fm-pi-primary-types.test.sh
FM_PI_BRANCH_LIVE_E2E=1 bin/fm-test-run.sh tests/fm-pi-branch-live-e2e.test.sh
```

```text
ok - tracked Pi extensions pass strict no-emit typecheck against Pi 0.84.4
ok - real Pi SDK 0.84.4 accepts the branch session construction and preserves an unpromptable wake
ok - real Pi SDK 0.84.4 applies an explicit branch model on create and over a reopened session's recorded model
ok - real Pi SDK 0.84.4 reports its own supported effort levels and applies an explicit branch effort over a reopened session's recorded level
ok - real Pi SDK 0.84.4 delivers a custom message to the provider as user text carrying only content, so the captain outcome's typed envelope is what reaches the model
FM_TEST_END 2026-08-29T01:01:01Z tests/fm-pi-branch-live-e2e.test.sh exit=0 duration_ms=2520 gate_skip=false
```

The focused extension suite also exercised the installed Pi 0.84.4 picker and outcome-renderer consumers; [`calm-mode-feasibility.md`](../calm-mode-feasibility.md#2026-08-28-pi-0844-outcome-renderer-compatibility-verification) owns the version-scoped renderer evidence.

### 2026-08-29 deterministic captain-outcome delivery

The credential-free live guard, focused extension suite, store suite, and strict typecheck were run against the locally installed `@earendil-works/pi-coding-agent` 0.84.3 package.
No model was selected or prompted, no provider call was made, and the active Pi session was not changed.

```sh
bin/fm-test-run.sh tests/fm-pi-branch-extension.test.sh
bin/fm-test-run.sh tests/fm-branch-supervision.test.sh
npm exec --yes --package=typescript@5.9.3 -- bash tests/fm-pi-primary-types.test.sh
FM_PI_BRANCH_LIVE_E2E=1 bin/fm-test-run.sh tests/fm-pi-branch-live-e2e.test.sh
```

```text
ok - captain outcomes are exact and exactly once across crash, reload, busy main, compaction, and an unrelated assistant response
ok - startup replay cannot advance the cursor across an unrendered captain outcome
ok - tracked Pi extensions pass strict no-emit typecheck against Pi 0.84.3
ok - real Pi SDK 0.84.3 immediately renders appendEntry in the active transcript, persists it across reopen, and excludes it from model context
```

The live probe loads the extension through Pi's real resource loader and AgentSession, subscribes a stock InteractiveMode, verifies `ExtensionAPI.appendEntry` synchronously inserts the exact registered custom row into its active chat once, reopens the resulting session file to verify exact structured data, and verifies the entry is absent from `buildSessionContext().messages`.
The focused regression recreates the incident topology with stale compaction framing and an immediately preceding unrelated assistant response, then covers idle and busy delivery, cold startup with late fleet-lock acquisition, the crash boundary after entry persistence but before cursor advancement, and repeated reload without duplication.

### 2026-09-01 sequence-keyed captain-outcome processing

The focused extension suite, store suite, strict typecheck, and credential-free live guard were run against a locally installed `@earendil-works/pi-coding-agent` 0.84.4 package selected with `FM_PI_PACKAGE_DIR`, on macOS 26.5.0 arm64, Node v24.13.1.
No model was selected or prompted, no provider call was made, and the active Pi session was not changed.

```sh
FM_PI_PACKAGE_DIR=<pi-0.84.4 package> bin/fm-test-run.sh tests/fm-pi-branch-extension.test.sh
bin/fm-test-run.sh tests/fm-branch-supervision.test.sh
FM_PI_PACKAGE_DIR=<pi-0.84.4 package> npm exec --yes --package=typescript@5.9.3 -- bash tests/fm-pi-primary-types.test.sh
FM_PI_BRANCH_LIVE_E2E=1 FM_PI_PACKAGE_DIR=<pi-0.84.4 package> bin/fm-test-run.sh tests/fm-pi-branch-live-e2e.test.sh
```

```text
ok - a captain outcome reaches main's model as one typed, sequence-keyed processing request while routine notes stay plain
ok - a captain outcome opens one sequence-keyed processing turn, survives empty and unrelated answers, is re-presented at run end and session start, and closes only on its acknowledgement
ok - the processed marker is sequence-bound, never ahead of the read cursor, never backwards, and migrates delivered history once
ok - tracked Pi extensions pass strict no-emit typecheck against Pi 0.84.4
ok - real Pi SDK 0.84.4 immediately renders appendEntry in the active transcript, persists it across reopen, and excludes it from model context
```

The focused regression recreated the two 2026-08-31 incident shapes against the real store scripts: a delivered decision outcome whose processing turn returned an empty assistant message, and one whose turn repeated an unrelated prior answer.
In both, the processed marker held, the same sequence was presented again at the run boundary and after a session replacement, the triggered-turn budget gave way to a next-prompt copy without duplicates, and only `fm_branch_processed` with the presented sequence closed the outcome; a routine outcome never entered the path.
The migration result in the historical output above is superseded: the current absent-marker rule is owned by `bin/fm-branch-outcome.sh`, and `tests/fm-branch-supervision.test.sh` covers it.
On this machine the globally installed npm package is 0.81.1, whose stock `ToolExecutionComponent` rendering differs from the 0.84 line and fails the suite's first rendering-consumer case before any delivery case runs, which is why `FM_PI_PACKAGE_DIR` points at the 0.84.4 install above.

### 2026-09-02 historical post-construction provider-error fallback

The focused extension suite, strict typecheck, and real-SDK guard were run against the npm `@earendil-works/pi-coding-agent` 0.84.4 package on macOS 26.5.0 arm64, Node v24.13.1, before fallback ownership moved from the branch extension to the watcher.
The real-SDK case configured an isolated local OpenAI-compatible model, intercepted its only `fetch` in-process with the incident's non-retryable 429 `Monthly usage limit reached` response, read no user credential, and allowed no external provider request.
It proved that Pi persisted an assistant message with `stopReason: "error"` and resolved the constructed branch prompt normally, after which the extension released the claimed-row grant, retained the durable queue row, and returned the exact wake to main as a follow-up.

```sh
FM_PI_PACKAGE_DIR="$HOME/.npm/_npx/1f276a68aabfc75c/node_modules/@earendil-works/pi-coding-agent" bash tests/fm-pi-branch-extension.test.sh
FM_PI_PACKAGE_DIR="$HOME/.npm/_npx/1f276a68aabfc75c/node_modules/@earendil-works/pi-coding-agent" bash tests/fm-pi-primary-types.test.sh
FM_PI_BRANCH_LIVE_E2E=1 FM_PI_PACKAGE_DIR="$HOME/.npm/_npx/1f276a68aabfc75c/node_modules/@earendil-works/pi-coding-agent" bash tests/fm-pi-branch-live-e2e.test.sh
```

```text
ok - a settled branch turn without a durable outcome falls back and releases its grant for main replay
ok - post-construction provider errors fall back immediately and repeated failures defer later wakes directly to main
ok - tracked Pi extensions pass strict no-emit typecheck against Pi 0.84.4
ok - real Pi SDK 0.84.4 returns a post-construction 429 wake to main without losing its durable row
```

The current portable regression proves that only consecutive provider errors count toward the two-error broken-branch latch: a durable report between errors resets the streak, the error that reaches the threshold rejects to watcher-owned fallback, and the next wake remains on main without another branch prompt.
`tests/fm-pi-watch-extension.test.sh` owns the provider-free integration evidence that watcher fallback remains pending until Pi accepts the main follow-up or the branch settles successfully, and that a follow-up accepted while main is streaming neither stalls the successor chain nor escapes replacement replay until Pi consumes it.
[`pi-supervision-branch.md`](../pi-supervision-branch.md) owns the current cooldown, recovery, and re-latch contract and points to the regression that now covers it.

Scope of the earlier evidence: the installed signed `pi` CLI (0.82.0 at verification time) is a compiled binary whose bundled SDK is not importable from Node, so the importable npm package is the only surface the guard and the typecheck can pin.
The extension executes inside the signed CLI's own runtime, so a CLI upgrade can drift ahead of the npm surface; refresh the SDK construction, picker, and renderer evidence after every Pi upgrade by rerunning the applicable live guard probes and picker regression with `FM_PI_PACKAGE_DIR` pointing at a matching npm install when one exists.
The [strict production-consumer typecheck](../../tests/fm-pi-primary-types.test.sh) owns its dependency contract; historical typecheck commands and outputs here do not describe its current SDK selection.
The [live-guard contract](../pi-supervision-branch.md#live-guards) owns the current fallback observations and fixture limits; rerun it against the matching importable Pi package to refresh SDK fallback evidence.

### 2026-09-02 streaming-time watcher delivery

The focused watcher suite, strict typecheck, and credential-free live guard were run against the npm `@earendil-works/pi-coding-agent` 0.84.4 package selected with `FM_PI_PACKAGE_DIR`, on macOS 26.6.2 arm64, Node v24.14.1, after the watcher extension stopped waiting for `before_agent_start` before settling a main delivery.
No credential was read, no request left the machine, and the active Pi session was not changed.

```sh
bin/fm-test-run.sh tests/fm-pi-watch-extension.test.sh
FM_PI_PACKAGE_DIR=<pi-0.84.4 package> npm exec --yes --package=typescript@5.9.3 -- bash tests/fm-pi-primary-types.test.sh
FM_PI_BRANCH_LIVE_E2E=1 FM_PI_PACKAGE_DIR=<pi-0.84.4 package> bin/fm-test-run.sh tests/fm-pi-branch-live-e2e.test.sh
```

```text
ok - Pi hung successor falls back to one typed actionable wake
ok - Pi streaming-time wake delivery keeps the successor chain and replays only unconsumed wakes
ok - Pi retries a verified successor that failed during wake delivery once that delivery settles
ok - tracked Pi extensions pass strict no-emit typecheck against Pi 0.84.4
ok - real Pi SDK 0.84.4 queues a streaming-time watcher wake without before_agent_start, keeps the successor chain, and surfaces consumption of both follow-ups
```

The live probe loads the tracked watcher extension through Pi's real resource loader into a real AgentSession whose only provider is a local fake with its fetch intercepted in-process and held open mid-stream.
It proved that a follow-up the extension sends while main is streaming raises no `before_agent_start` at queue time or when the run reaches it, joins the run as a user `message_start` carrying the exact wake text in its own model turn, and is followed by a verified successor and delivery of the next close; a follow-up sent to the idle main raises `before_agent_start` with the exact text before its user `message_start`.
The portable regression drives the same shape with a fake main that never raises `before_agent_start` while streaming, then proves a replacement replays only the follow-up Pi had not consumed and that an exhausted restoration delivers its typed failure without launching a further arm.
A second regression holds a branch settlement open while the verified successor exits with a failure, and proves that failure takes the ordinary bounded retry once the delivery settles rather than leaving the generation with no watcher and no retry.

### 2026-09-04 off-thread supervision outcome delivery

The real-TUI responsiveness guard, focused extension suite, store suite, and strict typecheck were run on macOS 26.5.0 arm64, Node v24.13.1, tmux 3.6a, against the signed Pi launcher 0.82.0 for the TUI arms and the npm `@earendil-works/pi-coding-agent` 0.81.1 package for the typecheck.
The lab used a scratch `FM_HOME`, a scratch project holding a copy of the tracked extension, a private tmux socket, a scratch session directory, and `--offline`; only `/new` was ever sent, so no model turn ran and no request left the machine, and the captain's own Pi session was not touched.

```sh
FM_PI_BRANCH_RESPONSIVENESS_E2E=1 bash tests/fm-pi-branch-responsiveness-live-e2e.test.sh
bin/fm-test-run.sh tests/fm-pi-branch-extension.test.sh
bin/fm-test-run.sh tests/fm-branch-supervision.test.sh
npm exec --yes --package=typescript@5.9.3 -- bash tests/fm-pi-primary-types.test.sh
```

```text
pi 0.82.0 keystroke echo, worst observed: floor 22.6 ms, extension idle 35.6 ms, extension delivering 36.8 ms
ok - supervision outcome delivery keeps the real Pi 0.82.0 TUI echoing keystrokes at its unloaded floor
ok - outcome delivery keeps the event loop running and interleaved reports stay ordered and exactly once
ok - a session replaced mid-delivery cancels cleanly and the stored outcome still arrives exactly once
ok - a failing store script surfaces to the branch and its outcome is neither lost nor delivered twice
ok - a failed cursor write re-delivers a routine note exactly once more while a captain outcome stays deduplicated
skip: installed Pi 0.81.1 predates the stock renderer contract 0.84.4 this case compares against
ok - tracked Pi extensions pass strict no-emit typecheck against Pi 0.81.1
```

That skip is the renderer case declining to render a verdict on a Pi older than the contract it compares against: since 0.84.4 the stock renderer no longer supplies an implicit reset at multiline boundaries and the extension emits that reset itself, so an older installed Pi differs legitimately.
It names the installed version and the floor rather than degrading quietly, and a package whose version cannot be read at all is still a failure.

The same guard against the pre-change extension in the same lab measured a 676.9 ms worst keystroke echo while delivering two outcomes and a 295.3 ms worst echo with nothing to deliver, against a 49.2 ms extension-free floor, and failed as designed.
Measured through the same real `fm_branch_report` tool and real `bin/` scripts with a 1 ms interval timer, the largest single block of the JavaScript thread fell from 273 ms to 2.0 ms for a routine outcome, from 286 ms to 2.0 ms for a captain outcome, and from 134 ms to 1.9 ms for main's acknowledgement, against a 1.3-2.2 ms idle-loop floor.
Those absolute figures are specific to this host and Pi version; the guards assert the relationship (delivery must stay in the class of the same machine's own floor) rather than a remembered millisecond number.

### 2026-09-18 away posture parks main

The watcher and branch extension suites, the fleet-record, decision-answer, return, and merge suites, the credential-free live guard, and the strict typecheck were run on macOS 26.5 arm64 (Darwin 25.5.0), Node v24.13.1, against the globally installed npm `@earendil-works/pi-coding-agent` 0.81.1 package for the live guard and the npx-cached 0.85.1 package for the typecheck.
No model was selected or prompted, no provider call was made, and the captain's own Pi session was not changed.

```sh
bin/fm-test-run.sh tests/fm-pi-watch-extension.test.sh tests/fm-pi-branch-extension.test.sh
bin/fm-test-run.sh tests/fm-branch-supervision.test.sh tests/fm-send-resolve-key.test.sh tests/fm-afk-return.test.sh tests/fm-pr-merge.test.sh
FM_PI_BRANCH_LIVE_E2E=1 bin/fm-test-run.sh tests/fm-pi-branch-live-e2e.test.sh
FM_PI_PACKAGE_DIR=<pi-0.85.1 package> npm exec --yes --package=typescript@5.9.3 -- bash tests/fm-pi-primary-types.test.sh
```

```text
ok - under the away-posture record every actionable row is offered to the branch while broken-queue wakes and watcher-failure alarms still reach main
ok - under the away-posture record the wake carries the verbatim read-back tail, claims every row, opens no processing turn, cancels a pending request, and presents the accumulated rows after archive
ok - an accepted away-only wake rejects after archive, while a drained task-local wake stays a quiet no-op
ok - a claimed heartbeat row on a non-heartbeat away wake lifts task scoping for the fleet report
ok - the away-posture record relocates the PR merge and a spawn under the spend cap to the branch, never local landing, and only while confirmed and valid
ok - relocated branch spawn admits only already-queued dispatchable work, including on a manual-backend home
ok - the away spend cap is rechecked under the task-set lock so concurrent spawns cannot both publish
ok - fm-send --resolve-key: a decision answer refuses the attended branch before sending, a blocked: key stays steering, and the away-posture record relocates the answer
ok - under the away-posture record the branch merges a granted green task, is held without a grant, cannot waive a red check, and is refused at the partition while attended
ok - real Pi SDK 0.81.1 accepts the branch session construction and preserves an unpromptable wake
ok - tracked Pi extensions pass strict no-emit typecheck against Pi 0.85.1
```

Every record read in those regressions ultimately goes through the real `bin/fm-afk-contract.sh`, with fixture wrappers used only to archive at deterministic call boundaries; an absent record, an archived record, and an invalid record are proven to restore attended guarded-action behavior rather than being assumed to.
At that verification, checking against the installed 0.81.1 package reported a pre-existing `ModelsRefreshOptions.providers` mismatch in the branch's provider-registration path that the away-posture change did not touch; the option exists from the 0.84 line on, which is why that typecheck evidence used the newer package as the earlier entries did.
The real Pi/Herdr return guard (`FM_AFK_PI_HERDR_E2E=1 tests/fm-afk-pi-herdr-return-e2e.test.sh`) remains the owner of the live return-brief proof; it loads no supervision extension into its synthetic primary and does not yet exercise the parked-main scenario, which is a follow-up for a Herdr-lab-guarded task.

### 2026-09-20 the away words execute

The away-record owner, launch, return, merge, branch-supervision, contributions, merge-poll security, and Pi branch extension suites were run on macOS 26.6.2 arm64 (Darwin 25.6.0), Node v24.14.1, after the away record became the captain's words alone (version 2, with version 1 still readable) and the per-task merge-grant list retired.
No model was selected or prompted, no provider call was made, and the captain's own Pi session was not changed.
The 2026-09-18 entry above records the retired grant model's merge matrix; the lines below supersede it for the merge gate.

```sh
bin/fm-test-run.sh tests/fm-afk-contract.test.sh tests/fm-afk-launch.test.sh tests/fm-afk-return.test.sh tests/fm-pr-merge.test.sh tests/fm-branch-supervision.test.sh tests/fm-contributions.test.sh tests/fm-pr-check-security.test.sh tests/fm-pi-branch-extension.test.sh
```

```text
ok - the read-back renders the words verbatim beside the expected return, spend cap, and reach line
ok - one enter call writes a version 2 record, announces hold-for-return only, reads it back without asking for a go, and every read subcommand reflects it
ok - the retired propose, confirm, and --proposal inputs are refused by name and write nothing
ok - retired clause fields, --grant, and the clause and grant subcommands are refused by name
ok - a version 1 record validates, reads its words and scalars with the clause and grant sections ignored, refreshes untouched, and archives
ok - new words over a live version 1 record archive it and write version 2 with the same session start
ok - enter: the retired --grant flag is refused by name and leaves the standing record alone
ok - the return brief renders health, the words with the session account, waiting, could-not-fix, handled, and cost from durable records, and the gate shrinks to what the away session could not fix
ok - while the away-posture record exists any green merge lands under away authority, yolo or not, and attended merges stay untagged
ok - under the away-posture record the branch merges a green task, is refused on a red check with or without --allow-red, and is refused at the partition while attended
ok - the away record does not bypass red checks, and a recorded pr= must match the URL
ok - no away-record archive or replacement lands between the authority read and the merge
ok - a record made unreadable before the merge's own authority read refuses the merge
ok - queued merges retain their away authority after captain return
ok - branch prompt is byte-stable across homes, cwd, timezone, and time, above the cache floor
ok - under the away-posture record the wake carries the verbatim read-back tail, claims every row, opens no processing turn, cancels a pending request, and presents the accumulated rows after archive
```

The merge suite and the security suite dominate the wall time.

## Native Codex through Pi

Verified on 2026-09-08 with Pi 0.85.1 and the installed `pi-codex-native` 0.2.1 adapter.
Run this token-free guard after updating Pi, Codex, or the adapter:

```sh
FM_PI_CODEX_NATIVE_LIVE=1 bash tests/fm-pi-codex-native.test.sh
```

Observed result: `"result": "PASS"`.
The guard runs the real Pi runtime, native adapter, three FirstMate primary extensions, native MCP transport, and FirstMate's durable outcome scripts in an isolated home.
It verifies native `ultra` on initial and operational turns and after restart, startup operational input, watcher arming, a notification while main is idle, outcome read and one acknowledgement, refusal of a duplicate acknowledgement, and no reprocessing after restart.
Its native App Server peer and watcher-close process are deterministic fixtures; it does not claim a real backend or a live model was tested by that command.
`tests/fm-busy-state.test.sh`, `tests/fm-busy-adapter-wiring.test.sh`, and `tests/fm-watch-triage.test.sh` cover separate progress notification, unchanged semantic busy state, rejection of a superseded worker's events, and progress refreshing the busy-age bound without fabricating a completed turn.

## Oh My Pi (omp)

omp runs crewmate, scout, secondmate, and primary work; [`supervision.md`](supervision.md#omp-oh-my-pi-native-delivery-2026-09-05) owns the primary evidence.
The evidence below was produced on 2026-09-05 against omp 18.1.11 (`~/.local/bin/omp`, a Bun-compiled single binary) on macOS 26 arm64 through the Herdr backend with the `openai-codex/gpt-6-astra` model, building on the 2026-09-02 adapter investigation against 18.1.2.

### Process identity and markers

`ps -o comm=` reports the bare name `omp` for the agent process, from both its `!` bash path and the model's bash tool, so identity is the anchored name; `ompd` and `comp` never match.
omp publishes no harness marker: `PI_CODING_AGENT` is absent from the binary, and the default profile sets neither `PI_CODING_AGENT_DIR` nor `OMP_PROFILE` in the process environment.
`FM_OMP_HARNESS=omp` is Firstmate's own launch marker and wins over an inherited `CLAUDECODE` only under a real omp ancestor; `tests/fm-omp-harness.test.sh` pins both directions with real processes.

### Bun-script lifecycle on tmux

Verified on 2026-11-11 with omp 18.14.0 on macOS arm64 using real secondmates in disposable homes on a private tmux socket.
This installation reports `bun` through both the foreground process name and tmux's current-command field; its command line names `omp` as Bun's script argument.
`bin/fm-agent-process-lib.sh` owns the canonical identity predicate used by tmux: the script must resolve to the same file as a trusted installed `omp` (`fm_omp_bin_candidates`: the PATH-selected launch tool, then Bun's global install under `$BUN_INSTALL/bin` or `~/.bun/bin`), either the package entry or a compiled executable.
Re-verified on 2026-11-13 with omp 18.14.0: a supervisor tool shell without Bun's directory on `PATH` read the same idle seat `ambiguous` before that fallback (the refusal behind issue #5935) and relaunched it after; the guard now runs `fm-control.sh` from such a shell.
A bare script basename or an unrelated copy of the package directory spelling is insufficient.
The generic process classifier used by Herdr, HC, Rex, and Tern is unchanged; this tmux-specific fix does not add Bun-script attribution to those adapters.
No rendered prompt or busy-extension record is needed to prove liveness.
The existing compiled-binary identity above remains supported.
Verified on 2026-11-26 with omp 19.1.1 on macOS arm64: a Bun-compiled executable at `~/.bun/bin/omp` also runs as `bun <path>/omp`, and tmux reads it alive with `~/.bun/bin` absent from `PATH`:

```sh
file -b ~/.bun/bin/omp
ps -o comm= -p <omp pid>
ps -o args= -p <omp pid> | awk '{print $1, $2}' | sed "s|$HOME|~|"
FM_BACKEND_LIB_DIR=bin bash -c 'PATH=$(printf %s "$PATH" | tr : "\n" | grep -v "/\.bun/bin$" | paste -sd: -)
  command -v omp || echo "omp not on PATH"
  . bin/backends/tmux.sh && fm_backend_tmux_agent_state <session>:<window>'
```

```text
Mach-O 64-bit executable arm64
bun
bun ~/.bun/bin/omp
omp not on PATH
alive
```

`tests/fm-tmux-agent-liveness.test.sh` proves the compiled form with real processes through the `~/.bun/bin` fallback and keeps an executable merely named `omp` ambiguous.
Refresh the credentialed proof with:

```sh
FM_OMP_CONTROL_LIVE=1 FM_OMP_CONTROL_LIVE_PROFILE=slowgp \
  bin/fm-test-run.sh tests/fm-control-omp-live-e2e.test.sh
```

Observed output on 2026-11-14 with omp 18.14.0 and `FM_OMP_CONTROL_LIVE_PROFILE=sub2` (the guard also prints the evidence directory and old/new agent process IDs):

```text
ok - omp omp/18.14.0: without-extension secondmate relaunched
ok - omp omp/18.14.0: with-extension secondmate relaunched
ok - omp omp/18.14.0: ambiguous relaunch refused with exit 1
ok - omp omp/18.14.0: package-collision relaunch refused with exit 1
```

The first secondmate starts before its extension file exists; the second starts with its extension present.
Both settle to a completed reply, no busy indicator, a bare prompt, and the adjacent profile/model/folder status row before the guarded relaunch; the attributed omp process ID must change afterward.
`tests/fm-tmux-agent-liveness.test.sh` proves the Bun-script identity with real portable processes while both process-name signals are blind, and rejects unrelated interpreters that merely mention omp, including an unrelated script actually named `omp` and a separate package-shaped path.
`tests/fm-control-relaunch.test.sh` pins nonzero refusal and byte-preserved instructions on an ambiguous endpoint.

### Composer

Under the captain's `unicode` symbol preset the idle screen through Herdr was a bare `❯` (U+276F) row followed directly by the status row:

```text
❯
 π  · ◔ GPT-6-Astra · 🌳 …-workspace · ⑂ detached · ◫ 15.4%/272K ⟲ · (sub)
```

Before the status-row rule the shared classifier folded that row into the bare composer's wrap region and read the idle pane `pending`, so `bin/fm-send.sh` skipped its doorbell on the first live omp worker.
After the rule, the same live Herdr capture read `empty`, a steer's doorbell landed, and the worker opened a turn on it.
`tests/fm-composer-lib.test.sh` pins the unicode idle row, the nerd-preset idle row, the busy spinner row, and typed text over the same fixture in both locales.

### Busy state and lifecycle

| Fact | Observed |
| --- | --- |
| Semantic source | `omp-ext`: `busy source=omp-ext event=agent-start` on the brief, `idle source=omp-ext event=agent-end` at its natural end, `busy` again on a steer, `idle` after a control-plane interrupt |
| Rendered busy row | `⎋ Working…` (U+2026) above the composer and a braille spinner plus elapsed cell (`⠧ 36s`) in the status row; the omp busy regex accepts only those two TUI signals, not the `Working...` that headless `-p` writes to stderr, since no supervised omp pane runs headless |
| Interrupt | `bin/fm-control.sh <id> interrupt` delivered a single Escape (`verified=agent-alive cancel=unconfirmed`), the composer read `empty`, and omp raised `agent_end` |
| Exit | `bin/fm-control.sh <id> exit` typed `/quit`; Herdr then reported the pane `dead` |
| Extension loading | a file named both by `-e` and by `<cwd>/.omp/extensions` loads twice; discovery is top-level and cwd-only |
| Extension tools | the openai-codex model invokes a registered tool by writing `xd://<tool>` through omp's virtual-file bridge |

### End-to-end

A throwaway scout was spawned through `bin/fm-spawn.sh --scout --harness omp --model openai-codex/gpt-6-astra --effort low` on Herdr and driven to completion:

1. the launch delivered its brief positionally under the tracked posture overlay and the agent executed it with no approval prompt;
2. the busy record moved seed, busy, idle exactly as the extension contract states;
3. the report landed and the `done:` status line was appended;
4. `bin/fm-send.sh` rang the doorbell once the composer read `empty`, and the worker opened a turn on the inbox record;
5. `bin/fm-control.sh <id> interrupt` cancelled the running turn;
6. `bin/fm-control.sh <id> exit` stopped the agent and `bin/fm-teardown.sh` returned the worktree and closed the item.

`FM_OMP_LIVE_E2E=1 tests/fm-omp-primary-live-e2e.test.sh` refreshes the primary evidence; the worker path above is refreshed by repeating the scout dispatch after any omp upgrade.

### omp primary generation isolation

Verified on 2026-12-11 with omp 19.3.0 on Ubuntu 24.04 x86_64 using `anthropic/claude-opus-5-5` over the real RPC protocol.
A real in-process task agent, including a pathless parent session, and a real context compaction preserved the primary watcher and its repair tool.
With only that watcher's process frozen and omp still alive, a separate parent watcher produced a durable missing-beat check independently of child queued work.
The laboratory shortens only the beacon grace and poll interval; [Watcher continuity](../watcher-continuity.md#secondmate-watcher-health) owns the production bound and exclusions.

Refresh with the installed harness and an authorized provider login:

```sh
FM_OMP_LIVE_E2E=1 FM_OMP_LIVE_MODEL=anthropic/claude-opus-5-5 bash tests/fm-omp-primary-live-e2e.test.sh
```

The generation and parent-observation assertions report:

```text
ok - omp omp/19.3.0: real task-agent bind and context compaction preserve the primary watcher and its repair tool
ok - omp omp/19.3.0: parent detects a frozen watcher on a live seat independently of queued work
```

The portable `tests/fm-omp-harness.test.sh` also isolates child bind, pathless and nested session start, child shutdown, terminal primary shutdown, and legitimate primary replacement.
The guard still checks auto-discovery, native session-start delivery, successor ordering, and the compelled turn-end continuation.
The generation change is omp-only; Pi, OpenCode, Cursor, Claude, Codex, and Grok retain their existing continuity integrations.
The parent observation reads the shared local-home beacon without consulting a harness or runtime endpoint adapter; it adds no backend lifecycle operation and leaves remote routes unobserved.

### Profile flag

Verified on 2026-10-24 against omp 18.4.3 (`~/.bun/bin/omp`, a Bun package install) on macOS 15 arm64, for the per-mate pin of the [omp profile choice](../configuration.md#omp-profile-choice).
omp extracts `--profile` from anywhere in its arguments, so the flag Firstmate places right after the executable and before `--config` is honored, and it applies to subcommands such as the catalog check's `models --json`:

```text
$ OMP_SKIP_SETUP=1 omp --profile speak4 --config .omp/fm-worker-overlay.yml --version
18.4.3
$ OMP_SKIP_SETUP=1 omp --profile speak4 models --json | jq -r '[.models[].provider]|unique|join(" ")'
amazon-bedrock anthropic bedrock-mantle ollama openai-codex
$ OMP_SKIP_SETUP=1 omp --profile BAD models --json
Error: Invalid OMP profile "BAD". Profile names must match ^[a-z0-9][a-z0-9._-]{0,63}$, cannot be "." or "..", cannot end with ".", and cannot be a Windows reserved device name (CON, PRN, AUX, NUL, COM0-9, LPT0-9, or any of those with an extension).
```

`bin/fm-omp-profile-lib.sh` enforces the same name rule before launch, and `tests/fm-omp-harness.test.sh` pins the flag position, the profile-scoped catalog check, and the unpinned launch through a fake omp.
Repeat these commands after an omp upgrade to refresh this record.

### Antigravity route closure

The Oh My Pi route to Antigravity is closed; `fm-spawn.sh` refuses an omp ship, scout or secondmate using an `antigravity-cli/` model before launch.
The replacement system prompt has been removed.
`tests/fm-omp-harness.test.sh` exercises the refusal and verifies that other providers still launch through a fake omp without signing in to Antigravity.

### Exhausted-login signals

Verified on 2026-11-14 against omp 18.14.0 (`~/.bun/bin/omp`) on macOS arm64, for the [exhausted-login switch](../configuration.md#exhausted-login-switch).
When a provider answers 429 with a `retry-after-ms` beyond `retry.maxDelayMs` (300000 by default), omp stops with `Retry failed after 1 attempts: Provider requested 371640000ms wait, exceeds retry.maxDelayMs (300000ms)` and writes the failure to its session file as an assistant message with `stopReason` `error`, `errorStatus` 429, an `errorMessage` ending in `retry-after-ms=<ms>`, and `completedAt` in milliseconds.
The busy extension's `ctx.sessionManager.getSessionFile()` names that file, which omp keeps under `<profile>/agent/sessions/<working directory relative to HOME, / as ->/`.
In a disposable lab on the same date, `bin/fm-exhaust-switch.sh` driven by a real `bin/fm-watch.sh` cycle moved a seat failing that way through `bin/fm-control.sh <id> resume` from a stubbed profile to a profile with a real login; the session id and session file were unchanged afterward and the seat answered on the new login.
`--profile` wins over an inherited `OMP_PROFILE`:

```text
$ OMP_PROFILE=BAD OMP_SKIP_SETUP=1 omp --profile sub2 --version
omp/18.14.0
$ OMP_PROFILE=sub2 OMP_SKIP_SETUP=1 omp --profile BAD --version
Error: Invalid OMP profile "BAD". Profile names must match ^...
```

The token-free guard runs a real seat against a local stub that answers every call with that 429, and stands in for the control plane so no login is touched:

```text
$ bin/fm-test-run.sh tests/fm-exhaust-switch-omp-live-e2e.test.sh
ok - omp omp/18.14.0: the switch reads a real seat's long 429, session file and idle state, records the login, and resumes it
ok - omp omp/18.14.0: 5 real profile database(s) carry the auth_credentials columns the login mapping reads
```

Claude Code 2.1.325 tags both its usage stops and a transient server throttle as an assistant API error message with `error` `rate_limit`; only the text tells them apart.
Counting those messages' text across this machine's `~/.claude/projects` transcripts, digits folded to `N`:

```text
$ grep -rh --include='*.jsonl' '"error":"rate_limit"' ~/.claude/projects \
    | jq -r 'select(.isApiErrorMessage==true) | ([.message.content[]?|select(.type=="text")|.text]|join(""))' \
    | cut -c1-70 | sed -E 's/[0-9]+/N/g' | sort | uniq -c | sort -rn | head -7
 310 API Error: Server is temporarily limiting requests (not your usage lim
  79 You've hit your session limit · resets N:Npm (Europe/London)
  66 You've reached your Fable limit. Run /usage-credits to continue or swi
  33 You've hit your individual spend limit · run /usage-credits to ask you
  29 You've hit your N-hour limit · resets N:Nam (Europe/London)
  24 You're out of usage credits. Run /usage-credits to keep using Fable N.
  23 You've hit your weekly limit · resets Nam (Europe/London)
```

`bin/fm-exhaust-switch.sh` counts a usage stop only when the text starts with "You've hit your", "You've reached your", or "You're out of usage", and `tests/fm-exhaust-switch.test.sh` pins the throttle as not a stop.
A new usage-stop wording that matches neither form leaves the seat where it is rather than moving it, and a stop whose "resets ..." text no longer parses falls back to the fixed hold, so after a Claude Code upgrade run the token-free guard.
It replays the last week's real records through the switch, measured from each stop's own time, and fails naming the version on any unrecognised wording or on a stop naming a reset that the login is not held until.
On 2026-12-13 on Linux x86_64 (hetzner-ax102):

```text
$ bin/fm-test-run.sh tests/fm-exhaust-switch-claude-live-e2e.test.sh
ok - Claude Code 2.1.346 (Claude Code): 8 distinct rate_limit wordings from real transcripts read correctly as usage stop or throttle, 8 held until the reset they name
```

### Remote second mate on Linux

Verified on 2026-10-28 against omp 18.13.3 (a Bun-compiled binary installed through mise) on Linux x86_64 with Herdr 0.9.1, driven from a macOS primary through a scratch home on both sides.
The agent process reads `comm=omp` with its executable inside the mise install tree, so the anchored name identifies it on Linux as on macOS and no launcher-specific identity rule is needed:

```text
$ bin/fm-spawn.sh <id> --secondmate          # config/secondmate-harness: omp anthropic/claude-opus-5-5 high
spawned <id> harness=omp kind=secondmate mode=secondmate yolo=off window=remote:<id> worktree=<remote-home> remote=<host> backend=herdr
$ bin/fm-on.sh <id> fm-remote-secondmate-control.sh state <id>
alive
$ bin/fm-remote-secondmate-relaunch.sh <id> omp anthropic/claude-opus-5-5 high
relaunched <id> harness=omp from=omp model=anthropic/claude-opus-5-5 effort=high backend=herdr endpoint=fm-remote:w1:p2 worktree=<remote-home>
# on the host, the relaunched agent process
comm=omp FM_OMP_HARNESS=omp HERDR_SESSION=fm-remote
$ bin/fm-teardown.sh <id>
teardown <id> complete (remote <host>:<remote-home>)
```

Two `bin/fm-send.sh fm-<id>` steers, one before and one after the relaunch, were moved to `handled/` by the agent and answered with correlated lines in the remote `state/parent-replies.status`; the second answer reported `bin/fm-harness.sh` resolving `omp` from the agent's own tool shell and the session lock held by the omp process.
Retirement removes the remote home, and with it the route state that holds the busy records omp arms, so the host-local teardown skips retiring those records once that state directory is gone.
`tests/fm-remote-secondmate-omp.test.sh` is the portable regression for the remote gates and retirement; repeat the commands above after an omp or Herdr upgrade to refresh this record.

## Busy inbox escalation

Verified at `2026-10-03T19:20:07Z` on commit `23b0232908a5adc7fbf7339ef48c34a091a7a799` with Claude Code `2.1.288 (Claude Code)` on Herdr `0.9.1`, protocol `22`, in a named isolated lab session through `bin/fm-herdr-lab.sh`.
`bin/fm-task-inbox-lib.sh` owns the durable busy-deferral budget.

A real Claude worker opened an `AskUserQuestion` panel, and Firstmate's `UserPromptSubmit` hook reported busy.
Four due inbox checks using the original `origin/main` watcher at `1f3e769616fdf9f31f85f4c3e6a9f71606634238` against that live pane each read `busy=yes` and added zero wakes.
With `FM_TASK_INBOX_GRACE_SECS=0 FM_TASK_INBOX_BUSY_MAX=2`, two distinct processes sourcing the fixed watcher and calling `inbox_steer_check` against the same pane produced one wake containing `stuck-busy after 2 consecutive busy-deferred due doorbells`.
A third check left exactly one wake total; the question panel remained open and the instruction remained unhandled.
Lab teardown completed with exit `0`, including the default-session tripwire.
The zero grace accelerates only the experiment; the normal grace remains unchanged.
Without Firstmate's hooks, Herdr reported the question panel as `blocked`, which did not classify as busy; that is a different path and does not establish this regression.

This live proof covers the watcher and queue boundary; it does not establish live daemon-consumer delivery.
`bin/fm-test-run.sh tests/fm-daemon.test.sh` exercises that consumer routing separately with portable regressions for busy escalation and busy-bookkeeping failures in away and quiet mode.
Repeat the hooked-worker check above before publication if watcher or task-inbox busy code changes; `bin/fm-test-run.sh tests/fm-task-inbox.test.sh` refreshes the portable ladder regressions.

Re-verified on 2026-12-18 against real Orca `1.4.305`, Claude Code `2.1.352 (Claude Code)`, and `codex-cli 0.177.4` using the repeatable opt-in live guard `tests/fm-task-inbox-busy-live-e2e.test.sh` inside a disposable scratch workspace and isolated tmux server, with `bin/fm-busy-event.sh` hooks (`UserPromptSubmit`, `Stop`, `StopFailure`, `SessionEnd`) and `FM_TASK_INBOX_GRACE_SECS=2 FM_TASK_INBOX_BUSY_MAX=2`:

```
$ FM_TASK_INBOX_BUSY_LIVE=1 FM_TASK_INBOX_BUSY_LIVE_ORCA_WORKTREE="path:<worktree>" bash bin/fm-test-run.sh tests/fm-task-inbox-busy-live-e2e.test.sh
# live harness: claude 2.1.352 (Claude Code)
ok - claude 2.1.352 (Claude Code) (tmux): post-write read without doorbell stays busy across 2 due polls with 0 wakes, then handles record
ok - claude 2.1.352 (Claude Code) (tmux): mid-turn read during already-running turn stays busy across 2 due polls with 0 wakes, then handles record
ok - claude 2.1.352 (Claude Code) (tmux): unrelated post-write busy turn leaving 001.msg unread raises stuck-busy after 2 due polls
# live backend: Orca 1.4.305 (workspace=/tmp/fm-task-inbox-busy-live.jwO5Gc/workspace)
ok - claude 2.1.352 (Claude Code) (orca): post-write read without doorbell stays busy across 2 due polls with 0 wakes, then handles record
ok - claude 2.1.352 (Claude Code) (orca): mid-turn read during already-running turn stays busy across 2 due polls with 0 wakes, then handles record
ok - claude 2.1.352 (Claude Code) (orca): unrelated post-write busy turn leaving 001.msg unread raises stuck-busy after 2 due polls
# live harness: codex codex-cli 0.177.4
ok - codex codex-cli 0.177.4: real Codex read advances kernel atime and satisfies fm_task_inbox_record_was_read
ok - codex codex-cli 0.177.4: real Codex unrelated turn leaves unread record failing closed
# verified 3 live harness/backend matrix runs (scope: claude, codex; uncovered: pi, omp, opencode, agy, kiro, grok)
```

This live guard is scoped explicitly to Claude and Codex, the two harnesses with a live prompt driver here; `pi` (no configured LLM provider on this host), `omp`, `opencode`, `agy`, and `grok` (no configured live non-interactive driver in this guard), and `kiro` (not installed on this host) are uncovered live and covered through the harness-independent portable regressions in `tests/fm-task-inbox.test.sh`.
`FM_TASK_INBOX_BUSY_LIVE=1 bash bin/fm-test-run.sh tests/fm-task-inbox-busy-live-e2e.test.sh` refreshes the isolated tmux Claude and Codex guard (add `FM_TASK_INBOX_BUSY_LIVE_ORCA_WORKTREE="path:<wt>"` for the Orca terminal pass); `bin/fm-test-run.sh tests/fm-task-inbox.test.sh` refreshes the portable `.delivery-index`, kernel-read, and fail-closed guardrail regressions.

## OpenCode 2 launch and brief delivery

Verified on 2026-10-15 on Linux x86_64 against OpenCode 2.0.11 and 2.0.22, each installed into a scratch npm prefix with scratch `HOME`, XDG directories, and `OPENCODE_DB`, while the host's global OpenCode 1.18 stayed in place.

The token-free native plugin fixture passed on both releases:

```
$ FM_OPENCODE_LIVE_BINS="<2.0.11>/bin/opencode <2.0.22>/bin/opencode" tests/fm-opencode-primary-live-e2e.test.sh
ok - OpenCode 2.0.11 loaded all five V2 Firstmate plugins
ok - native shell execute.before rejects persistent-cd before execution
ok - native terminal event admits a turn-end guard follow-up
ok - native interrupted turn retains watcher supervision
ok - native failed turn retains supervision and startup remains exactly once
ok - OpenCode 2.0.22 loaded all five V2 Firstmate plugins
(every other fixture case also passed on both releases)
```

The native fixture was re-run on 2026-10-15 after the seatbelt was narrowed to the shell tool's `{tool, input.command}` `execute.before` payload, and it passed on both 2.0.11 and 2.0.22.
Its loopback provider issues a real `shell` tool call, and the persistent-cd and watcher-redirection cases assert the tool fails with the plugin's own reason and writes no escape file, which proves that payload shape live.

A standalone TUI on both 2.0.11 and 2.0.22 showed the composer exit behavior `bin/fm-control.sh` relies on.
With leftover composer text, the first Ctrl-C only clears the text and a second Ctrl-C exits.
Ctrl-U clears the composer, and one Ctrl-C then exits.

A tmux pane launching `opencode --standalone --prompt '<brief>'` against a loopback provider showed the brief-delivery difference the post-launch gate handles:

```
2.0.11 after 20s: provider_requests=0 composer=pending
2.0.11 after one Enter: provider_requests=2
2.0.22 after 20s: provider_requests=2 composer=pending
```

On 2.0.11 the brief stays unsent and the shared composer classifier reads it as pending, so the gate's single Enter is sent and starts the turn.
On 2.0.22 the brief is submitted on its own, yet the composer still reads pending, which is why the gate treats the worker's busy-state plugin record as proof of delivery and the composer only as a veto on the Enter.
`opencode debug config` on 2.0.11 normalized the launch's legacy `{"permission":{"*":"allow"}}` into an allow-all `permissions` rule; the same command printed no configuration on 2.0.22, so on 2.0.22 the legacy shape rests on the earlier 2.0.21 verification recorded in the OpenCode harness reference.
`tests/fm-spawn-dispatch-profile.test.sh` pins the gate's outcomes portably: an auto-submitted brief gets no extra Enter, a prefilled brief gets exactly one, a composer that reads unknown before it draws gets its one Enter only once it reads pending, a composer that only reads unknown gets its one Enter at the submit deadline, and a turn that never starts fails the spawn.

## Pi repeated-read containment

Verified on 2026-10-27 UTC on Linux x86_64 with Node 24.22.1 and npm 11.19.1.
The operator contract, opt-in default and migration procedure are owned by [configuration](../configuration.md#pi-repeated-read-containment).
The supported SDK matrix is Pi 1.1.0 and 1.2.0, with each release's sibling packages pinned to the same version rather than resolving newer 1.x packages through public dependency ranges.
TypeScript 5.9.3 checked all tracked Pi consumers with strict no-emit settings for both versions.
The real SDK fixture uses synthetic provider responses, intercepted fetches and fake Bash operations; it never sends a request to an inference endpoint.

```sh
bash tests/fm-pi-primary-types.test.sh
ok - tracked Pi extensions pass strict no-emit typecheck against Pi 1.1.0
ok - read guard real SDK events/abort against Pi 1.1.0
ok - tracked Pi extensions pass strict no-emit typecheck against Pi 1.2.0
ok - read guard real SDK events/abort against Pi 1.2.0
```

Each SDK passed alternating synthetic 85/65-pair histories, SSH-shaped reads, `cut`, outer groups, multiline `nl`/`wc`/`head`/`tail`/`od` pipelines, escaped-newline continuations, duplicate batches and truncated results with compaction.
Changing output, failed results, foreign ownership, absent opt-in, unknown grouped stages and grouped mutators remained allowed; unrecognized commands are outside the detector rather than denied execution.
The resumed SDK session retained the stop across marked operational input, extension input and a journal reopen, then accepted deliberate RPC user input.
No provider fetch occurred after a stop notice, including the small-context compaction case.

Installed Pi 1.4.0 separately passed the token-free RPC guard below, using a synthetic in-process provider, a fake Bash tool and private home/session directories.
It executed the known multiline grouped read three times, aborted before a fourth execution, refused an operational reset, accepted a fresh RPC user reset and persisted one stop notice plus a proven-owner activation receipt.
The guard verifies that its Pi process group exits during cleanup.

```sh
bash bin/fm-test-run.sh tests/fm-read-repetition-live.test.sh
ok - Pi 1.4.0 installed RPC read guard: veto, abort, durable latch, operational denial and user reset
```

`tests/fm-read-repetition.test.sh` independently exercises ownership denials and regain, configuration bounds, default-off registration, reset provenance, bounded history, group-recognition controls and preservation of the ignored legacy guard/helper/configuration through a real pre-feature Git fast-forward.
No macOS or Windows ancestry, native-adapter interception, separate native-tool execution, terminal screenshot/display, worker or fleet-wide protection is claimed.
The runtime fixture does not reproduce spontaneous model-loop onset or establish a model/serving root cause.

## Pi stop-step composer read on Orca

Verified on 2026-12-07 UTC on Linux x86_64 with Pi 1.6.1 and Orca 1.4.290.
Orca's terminal read supplies no Pi identity and elides the blank composer row, so an idle Pi composer arrives as two adjacent full-width `─` rules over Pi's model row (`<model> · thinking: <level> · context: <n>/<max> · <path>`) and extension row.
Steering keeps reading that pair `unknown`; `bin/fm-control.sh`'s stop step reads it by structure (`fm_composer_stop_scope` in `bin/fm-composer-lib.sh`) wherever the backend supplies no Pi identity.
A scratch idle Pi seat in an Orca terminal (`pi --no-session --offline`, no prompt), recorded as `harness=pi backend=orca`, refused `fm-control exit` while its composer held typed text and stopped once it was cleared:

```sh
FM_HOME=<scratch> bin/fm-control.sh pilive exit   # composer holding typed `fix the docs`
error: task pilive's composer visibly holds pending text; refusing to type the /quit exit command because it would concatenate onto that text. Clear or submit the pending text, then retry 'exit'
FM_HOME=<scratch> bin/fm-control.sh pilive exit   # after Ctrl+U
stopped pilive harness=pi backend=orca endpoint=<terminal> worktree=<scratch>
```

The token-free live guard refreshes the read against the installed Pi through the same identity-less, blank-elided capture:

```sh
FM_COMPOSER_MATRIX_LIVE=1 bash tests/fm-composer-matrix-live-e2e.test.sh
ok - pi (1.6.1): the stop step reads its composer without identity as empty, pending when typed, empty after Ctrl+U
```

`test_pi_pair_reads_by_structure_only_in_the_stop_step` in `tests/fm-composer-lib.test.sh` pins both footer shapes for pi and pi-signed, and the `test_orca_pi_exit_*` cases in `tests/fm-control-relaunch.test.sh` pin the exit path.

## OpenCode 1 compatibility of the dual-export plugins

Verified on 2026-10-15 on Linux x86_64 against OpenCode 1.15.7, 1.18.20, and 1.18.31, each installed into a scratch npm prefix and run against a scratch `FM_HOME`.
1.15.7 and 1.18.20 predate the V1 object entrypoint (`{ id, server }`) that OpenCode accepts from 1.18.29, so they exercise the named-export path of the five primary plugins; 1.18.31 exercises the object path.

A copy of this checkout whose five `fm-primary-*.js` factories each append one line to a log when invoked ran one `opencode run` turn per release, and every plugin factory ran exactly once on all three:

```
opencode 1.15.7 plugin factory invocations:
      1 fm-primary-cd-check
      1 fm-primary-pretool-check
      1 fm-primary-sessionstart-nudge
      1 fm-primary-turnend-guard
      1 fm-primary-watch-arm
(1.18.20 and 1.18.31 printed the same five counts of 1)
```

A persistent TUI per release, with the watch-arm plugin removed from that copy so no watcher could arm and one task in flight in its home, answered one prompt; the turn-end guard queued exactly one follow-up and did not fire again after the model answered it:

```
user|Respond exactly OK. ...
assistant|OK
user|⁣FIRSTMATE_OP: v1 turn-end-guard: TURN WOULD END BLIND - supervision is off. ...
assistant|NOTED
(identical on 1.15.7, 1.18.20, and 1.18.31)
```

The credentialed watcher-continuity half of the live e2e passed on 1.18.20 and 1.18.31: the plugin started the first watcher after idle, started and ledger-linked a successor after the actionable close, the model drained and settled, no turn-end guard fired, and the model never ran the arm itself.

```
$ PATH=<release>/bin:$PATH FM_OPENCODE_LIVE_E2E=1 tests/fm-opencode-primary-live-e2e.test.sh   # Ahoy sections skipped
ok - OpenCode 1.18.20 live E2E covered native Ahoy first/later messages, near misses, and watcher continuity
ok - OpenCode 1.18.31 live E2E covered native Ahoy first/later messages, near misses, and watcher continuity
```

The run is pinned to the named release because the test now launches its TUI panes through the resolved `opencode` path; it previously ran whatever `opencode` the panes' login shell found.
The full run's native Ahoy cases depend on the model's own choices and failed with the `opencode-go/deepseek-v4.1-flash` model used here (1.18.20 took Bearings on a later `/ahoy`; 1.18.31 never ran session start in the later-message setup); the unchanged test on the default branch failed at the same 1.18.31 step with that model, so those failures are not from this change.

A real `bin/fm-spawn.sh --scout --harness opencode --model opencode-go/deepseek-v4.1-flash` in a private tmux server recorded `opencode_version=1.18.20` (and `1.18.31` on the second release), launched the worker as `opencode --model opencode-go/deepseek-v4.1-flash --prompt <brief>` with no `--standalone`, and the worker answered its brief.
`bin/fm-control.sh <task> exit` then resolved the typed `/exit` from that recorded major and returned both panes to the shell.

## hc

Measured on 2026-10-29 with `hc 0.1.13` on macOS (Darwin 27.0.0, `/bin/bash` 3.2.57), against private cores only: a unique `HC_SESSION`, `XDG_STATE_HOME` and `XDG_RUNTIME_DIR` under a short `/tmp/fmhc.*` directory, and `HC_TERMINAL_ID`, `HC_TERMINAL_SOCKET`, and `HC_SCOPE` unset.
The default socket path under the scratchpad temp directory exceeded the 103-byte unix socket limit, which `hc` reports as a usage error, so the private root must be short.

### CLI facts the adapter depends on

| Probe | Result |
| --- | --- |
| `HC_SESSION=<private>` with an inherited `HC_TERMINAL_SOCKET` naming another core | `hc ls` listed only the private core's terminals. |
| `HC_SOCKET=<core a socket> HC_SESSION=<core b> hc ls` (hc 0.1.14, 2026-10-30) | Listed core a's terminals: an exported `HC_SOCKET` wins over `HC_SESSION`. With `env -u HC_SOCKET` it listed core b's, so `fm_backend_hc_cli` drops `HC_SOCKET`. |
| `hc run --bg --json --no-parent --outlive-parent --no-notify --cwd /tmp --label firstmate.task=x` with no argv | Started the user's login shell; printed `{"address":"t2","agent":"zsh",...}`. |
| `hc get <missing>` | Exit 3, `{"error":{"kind":"not_found",...}}` on stderr. |
| `hc kill <t>` on a live shell | Exit 0; `hc get` then reports `state: finished`, `reason: killed`. |
| `hc rm <t>` after kill | Exit 0; `hc get` then exits 3. |
| `hc send <t> 'cd /usr'` | Pasted and submitted; `foreground.cwd` became `/usr`. |
| `hc get` of a terminal running the user's `claude` wrapper | `foreground` was `{"name":"hats","argv":["/Users/fran/.cargo/bin/hats","run","--"]}`; the Claude process was another member of that process group. |

### Adapter lifecycle

`tests/fm-backend-hc-smoke.test.sh` passed against its own private core, which it stopped on exit:

```text
ok - hc smoke: create_task started fmt55488:t1
ok - hc smoke: current_path follows the shell's cwd
ok - hc smoke: send_text_line ran the command and capture shows its output
ok - hc smoke: agent_state reads dead for a shell and alive for an agent-named foreground
ok - hc smoke: kill closes and removes the terminal
FM_TEST_COMPLETE
```

A real Claude Code launch through the user's `claude` wrapper, typed into a task terminal with `fm_backend_hc_send_text_line` and never given a prompt, read `alive` from `fm_backend_agent_state` within three polls, and `fm_backend_kill` returned 0 with no surviving member of its process group.
Before reading the process group, the same launch read `ambiguous`.

### Spawn, steer, peek, and teardown

A scout ran end to end in a scratch home with `HOME` and `TREEHOUSE_ROOT` in the scratch root, a private core (`HC_SESSION=fme1`), a local bare-origin project, and a compiled stand-in agent at `<root>/agents/claude/claude` that logs its argv, its `HC_*` and `FM_*` environment, and every input line:

```sh
FM_SPAWN_NO_GUARD=1 bin/fm-spawn.sh e2e1 "$R/home/projects/demo" --scout --backend hc --harness "$R/agents/claude/claude --fake"
bin/fm-peek.sh e2e1
bin/fm-send.sh e2e1 'Please also report the second line.'
bin/fm-captain-hold.sh complete e2e1 --none
bin/fm-teardown.sh e2e1
```

| Step | Result |
| --- | --- |
| Spawn | `spawned e2e1 harness=claude kind=scout window=fme1:t1 worktree=<root>/pool/.treehouse/demo-74e2e1/1/demo`; meta carried `backend=hc`, `hc_session=fme1`, `hc_terminal=t1`. |
| Terminal screen | `treehouse get`, `cd -- '<worktree>'`, the exports, and `. '/tmp/fm-e2e1+<hash>/launch.<gen>.sh'` ran in order, then the stand-in printed its prompt. |
| Agent environment | `HC_SESSION=fme1`, `HC_TERMINAL_ID=t1`, `HC_TERMINAL_SOCKET=<root>/herdr-core/fme1.sock`, `HC_SCOPE`, `FM_TASK_ID=e2e1`, `FM_TASK_INBOX`. |
| `fm_backend_agent_state hc fme1:t1` | `alive`. |
| `bin/fm-peek.sh e2e1` | Showed the terminal's screen. |
| `bin/fm-send.sh e2e1 ...` twice | Exit 0; `001.msg` and `002.msg` in the inbox; the stand-in received the doorbell line each time. |
| `bin/fm-crew-state.sh e2e1` | `state: working · source: pane · harness busy (fm-spawn)`. |
| `bin/fm-teardown.sh e2e1` | `teardown e2e1 complete (window fme1:t1, ...)`; `hc ls --all` was empty and the worktree returned to the pool. |

Before the launch-line fix the same spawn could not type `+`, which every launch line carries.

### Live guard

`tests/fm-backend-hc-liveness-live-e2e.test.sh` on this host:

```text
# claude 2.1.312 (Claude Code): foreground={"argv":["/Users/fran/.local/bin/claude"],"cwd":"/private/tmp/fmhl.gzWz93/wt","name":"2.1.312","pid":64496}
ok - hc liveness: claude 2.1.312 (Claude Code) classifies alive in hc 0.1.13
# codex codex-cli 0.163.0: foreground={"argv":["/Users/fran/.local/bin/codex"],"cwd":"/private/tmp/fmhl.gzWz93/wt","name":"codex","pid":65031}
ok - hc liveness: codex codex-cli 0.163.0 classifies alive in hc 0.1.13
# unverified on this machine (not installed): opencode pi grok kimi
```

### Not verified

- A ship spawn, and a spawn with a real harness rather than the stand-in.
- Submit confirmation against a real harness composer, since no prompt was submitted.
- Native `status.state` reported by a real harness launched through `bin/fm-spawn.sh`.
- How the `herdr.space` and `herdr.tab` labels display in Herdr.app.

## Session-lock live-main guard (2026-12-18)

`bin/fm-lock.sh` inspects the kernel process table (`other_live_main_exists`, classifying kernel-read `comm`/`argv`/`exe` via `fm_harness_process_matches` in `bin/fm-session-lock-lib.sh`, with positive-only same-session ancestor attribution, non-interactive/sandbox helper exclusion via `is_helper_subprocess`, and an empty-argv ambiguous-basename fail-closed guard) before re-adopting an absent `state/.lock-receipt` or admitting a same-name receipt-less acquire.
Refresh the per-harness evidence below by running the default-on, token-free live guard `bash tests/fm-lock-live-main-e2e.test.sh` (`live-harness-optin` family, gated by `FM_LOCK_LIVE_MAIN_E2E`).
Each harness launches bare in a detached PTY inside a scratch `FM_HOME` with isolated per-launch `HOME`, `XDG_*`, and vendor profile directories, no prompt, and zero model tokens, verifies that competing receipt-carrying (`exit 74`) and receipt-less (`exit 1`) acquires are refused while it runs, and verifies receipt re-adoption (`exit 0`) once it exits.
Each installed harness also launches its non-interactive or sandbox helper mode orphaned under an isolated scratch profile (carrying the scratch home's `FM_HOME` and `FM_LOCK_HOLDER`, with stdin held open or a localhost-only tarpit so zero tokens or external requests occur) and verifies both plain acquire (`exit 0`) and absent-receipt re-adoption (`exit 0`) succeed while the helper remains alive.
The macOS `KERN_PROCARGS2` and `proc_pidpath` reader path in `other_live_main_exists` is not live-verified on this Linux host and relies on the macOS CI lane.

Measured on 2026-12-18 on Linux (`hetzner-ax102`):

| Harness | Version | Competing receipt (`exit 74`) | Competing receipt-less (`exit 1`) | Re-adopt after exit (`exit 0`) | Notes |
| --- | --- | --- | --- | --- | --- |
| `claude` | `2.1.352 (Claude Code)` | Refused (`another live main pid`) | Refused (`live main pid`) | Restored `.lock-receipt` | Native binary; live orphaned `claude -p` helper allowed acquire and receipt re-adoption |
| `codex` | `codex-cli 0.177.4` | Refused (`another live main pid`) | Refused (`live main pid`) | Restored `.lock-receipt` | mise-exec binary; live orphaned `codex exec`, `codex review`, and `codex sandbox` + `codex-linux-sandbox` (`saw_linux_sandbox=1`) helpers allowed acquire and receipt re-adoption |
| `opencode` | `opencode v2.4.3` | Refused (`another live main pid`) | Refused (`live main pid`) | Restored `.lock-receipt` | `opencode.exe`; detached `opencode serve --service` background daemon and live orphaned `opencode run` (`serve --stdio`) helper allowed acquire and receipt re-adoption |
| `pi` | `1.6.1` | Refused (`another live main pid`) | Refused (`live main pid`) | Restored `.lock-receipt` | mise-exec binary; live orphaned `pi -p --mode json --no-extensions` helper allowed acquire and receipt re-adoption |
| `omp` | `omp/19.2.1` | Refused (`another live main pid`) | Refused (`live main pid`) | Restored `.lock-receipt` | `__omp_worker_daemon` child and live orphaned `omp -p` helper allowed acquire and receipt re-adoption |
| `agy` | `1.6.0` | Refused (`another live main pid`) | Refused (`live main pid`) | Restored `.lock-receipt` | `agy.vendor` (`argv[0]=agy`); live orphaned `agy.vendor -p "" --input-format stream-json --output-format stream-json` helper allowed acquire and receipt re-adoption; non-interactive subcommands (`login`, `usage`, `models`, etc.) and `--bg-updater` excluded |
| `cursor` | `2026.12.15-99da7c2` | Refused (`another live main pid`) | Refused (`live main pid`) | Restored `.lock-receipt` | Sets Linux `PR_SET_DUMPABLE=0` (`/proc/<pid>/environ` root-owned `EACCES`); positive-only same-session ancestor env attribution; live orphaned `cursor-agent -p` helper allowed acquire and receipt re-adoption |
| `grok` | `grok 1.0.112 (87734434fd21) [stable]` | Refused (`another live main pid`) | Refused (`live main pid`) | Restored `.lock-receipt` | Bare CLI launch; live orphaned `grok -p` and `grok agent stdio` helpers allowed acquire and receipt re-adoption |
| `kimi` | Not installed on host | Unverified | Unverified | Unverified | Explicitly reported as unverified by the guard |

## Bounded remote endpoint state read (2026-12-17)

`fm_backend_remote_endpoint_state` in `bin/fm-backend.sh` bounds `fm-on.sh <id> fm-remote-secondmate-control.sh state <id>` with `fm_run_timed` (`FM_BACKEND_REMOTE_STATE_TIMEOUT`, default 15 s) and discards non-zero output so `bin/fm-crew-state.sh` reports `unknown-remote` (never `dead` or `alive`) and reaps the SSH process group on timeout.
`bin/fm-session-start.sh` delegates remote endpoint timing to `fm_backend_remote_endpoint_state` (clamped to `FM_SESSION_START_ENDPOINT_TIMEOUT`, default 10 s) inside a `bound+3s` crash-isolation backstop so timed-out remote reads leave no stray SSH process behind.

Refresh the portable regression coverage with:

```sh
PATH="/usr/local/bin:$PATH" bash bin/fm-test-run.sh \
  tests/fm-crew-state.test.sh \
  tests/fm-backend.test.sh \
  tests/fm-session-start.test.sh
```

Measured on 2026-12-17 on Linux (`hetzner-ax102`, `OpenSSH_10.2p1 Ubuntu-2ubuntu3.8`) against remote host `dell`:

1. Read-only live healthy remote seat (`ahrdell` on `dell`, plain `/usr/bin/ssh`, scratch local `FM_HOME`):

```sh
tmp=$(mktemp -d /tmp/fm-live-healthy.XXXXXX)
mkdir -p "$tmp/state" "$tmp/data"
printf -- '- ahrdell - read-only check (host: dell; root: /Users/johnp/Code/firstmate-remote; home: /Users/johnp/firstmate-homes/ahrdell; scope: check; projects: ahr; added 2026-12-17)\n' > "$tmp/data/secondmates.md"
printf 'window=remote:ahrdell\nendpoint_task_id=ahrdell\nworktree=/remote/home/never-local\nharness=claude\nkind=secondmate\nmode=secondmate\nremote_host=dell\n' > "$tmp/state/ahrdell.meta"
FM_HOME="$tmp" FM_STATE_OVERRIDE="$tmp/state" bash bin/fm-crew-state.sh ahrdell
rm -rf -- "$tmp"
# exit 0:
# state: unknown · source: remote-endpoint · alive on dell (an idle secondmate is healthy)
```

2. Seeded scratch remote home through `dell`'s live code root (`/Users/johnp/Code/firstmate-remote`, plain `/usr/bin/ssh`, no `state/parent-route/real-missing.meta`):

```sh
tmp=$(mktemp -d /tmp/fm-live-missing.XXXXXX)
remote_tmp=$(ssh -n -o BatchMode=yes -o ConnectTimeout=10 dell 'mktemp -d /tmp/fm-verify-missing.XXXXXX')
ssh -n -o BatchMode=yes -o ConnectTimeout=10 dell "mkdir -p '$remote_tmp/real-home/state/parent-route' '$remote_tmp/real-home/data' && cp -a /Users/johnp/Code/firstmate-remote/AGENTS.md /Users/johnp/Code/firstmate-remote/bin '$remote_tmp/real-home/' && printf 'real-missing\n' > '$remote_tmp/real-home/.fm-secondmate-home'"
mkdir -p "$tmp/state" "$tmp/data"
printf -- '- real-missing - scratch check (host: dell; root: /Users/johnp/Code/firstmate-remote; home: %s/real-home; scope: check; projects: firstmate; added 2026-12-17)\n' "$remote_tmp" > "$tmp/data/secondmates.md"
printf 'window=remote:real-missing\nendpoint_task_id=real-missing\nworktree=/remote/home/never-local\nharness=claude\nkind=secondmate\nmode=secondmate\nremote_host=dell\n' > "$tmp/state/real-missing.meta"
FM_HOME="$tmp" FM_STATE_OVERRIDE="$tmp/state" bash bin/fm-crew-state.sh real-missing
ssh -n -o BatchMode=yes -o ConnectTimeout=10 dell "rm -rf -- '$remote_tmp'"
rm -rf -- "$tmp"
# exit 0:
# state: unknown · source: remote-endpoint · remote endpoint missing on dell
```

3. Stalled remote state call under the unmodified 15 s default bound (isolated scratch root + `FM_REMOTE_JOB_STATE_ROOT` on `dell` so `dell`'s live job worker stays untouched):

```sh
tmp=$(mktemp -d /tmp/fm-live-stall.XXXXXX)
remote_tmp=$(ssh -n -o BatchMode=yes -o ConnectTimeout=10 dell 'mktemp -d /tmp/fm-verify-stall.XXXXXX')
tar -cf - AGENTS.md bin | ssh -o BatchMode=yes -o ConnectTimeout=10 dell "mkdir -p '$remote_tmp/stall-root' '$remote_tmp/job-state' '$remote_tmp/slow-home' && tar -xf - -C '$remote_tmp/stall-root'"
ssh -o BatchMode=yes -o ConnectTimeout=10 dell "cat > '$remote_tmp/stall-root/bin/fm-remote-secondmate-control.sh'" <<'EOF'
#!/usr/bin/env bash
set -u
[ "${1:-}" = state ] && [ "${2:-}" = slow-fixed ] && sleep 45
printf 'alive\n'
EOF
ssh -n -o BatchMode=yes -o ConnectTimeout=10 dell "chmod +x '$remote_tmp/stall-root/bin/fm-remote-secondmate-control.sh' && git -C '$remote_tmp/stall-root' init -q && git -C '$remote_tmp/stall-root' config user.name test && git -C '$remote_tmp/stall-root' config user.email test@example.invalid && git -C '$remote_tmp/stall-root' add -A && git -C '$remote_tmp/stall-root' commit -q -m stall"
cat > "$tmp/real-ssh-isolated-dell" <<EOF
#!/usr/bin/env bash
args=()
while [ "\$#" -gt 0 ]; do
  if [ "\$1" = "fm-remote-entrypoint.sh" ]; then
    args+=(env "FM_REMOTE_JOB_STATE_ROOT=$remote_tmp/job-state" "$remote_tmp/stall-root/bin/fm-remote-entrypoint.sh")
    shift; args+=("\$@"); break
  fi
  args+=("\$1"); shift
done
exec /usr/bin/ssh "\${args[@]}"
EOF
chmod +x "$tmp/real-ssh-isolated-dell"
mkdir -p "$tmp/state" "$tmp/data"
printf -- '- slow-fixed - scratch stall (host: dell; root: %s/stall-root; home: %s/slow-home; scope: check; projects: firstmate; added 2026-12-17)\n' "$remote_tmp" "$remote_tmp" > "$tmp/data/secondmates.md"
printf 'window=remote:slow-fixed\nendpoint_task_id=slow-fixed\nworktree=/remote/home/never-local\nharness=claude\nkind=secondmate\nmode=secondmate\nremote_host=dell\nremote_backend=orca\n' > "$tmp/state/slow-fixed.meta"
timeout -k 1 25 env FM_HOME="$tmp" FM_STATE_OVERRIDE="$tmp/state" FM_SSH_BIN="$tmp/real-ssh-isolated-dell" bash bin/fm-crew-state.sh slow-fixed
marker_b64=$(printf '%s' "$remote_tmp" | base64 | tr -d '\n' | cut -c1-20)
pgrep -af "/usr/bin/ssh.*$marker_b64" | wc -l
ssh -n -o BatchMode=yes -o ConnectTimeout=10 dell "pkill -f '${remote_tmp}/[s]tall-root' 2>/dev/null || true; sleep 0.2; pkill -9 -f '${remote_tmp}/[s]tall-root' 2>/dev/null || true; rm -rf -- '$remote_tmp'"
rm -rf -- "$tmp"
# exit 0 (~15 s), stray_ssh=0:
# state: unknown · source: remote-endpoint · unknown-remote: dell unreachable or endpoint unreadable (not proof of death)
```
