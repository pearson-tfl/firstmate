# Orca runtime backend

The opt-in [receipt-managed Claude primary transfer](helm-transfer.md) is separate from this worker/secondmate terminal backend.
It does not decide native worker startup fidelity or claim all-lanes Chat parity.
Its [native verification stage](verification/runtime-backends.md#receipt-managed-primary-transfer) remains pending deployment and is not established by portable protocol tests.

Orca is an experimental backend in which an Orca runtime - the macOS app, or a headless Orca server on Linux - owns both the task worktree and terminal endpoint.
The crewmate harness remains the agent process launched inside that endpoint.
Firstmate agents load [`firstmate-orca`](../.agents/skills/firstmate-orca/SKILL.md) before operating or recovering this backend.

## How each claim is proved

Each behavioral claim below ends with one of these marks.

- **(real Orca)** - exercised against a real Orca runtime; [`verification/runtime-backends.md`](verification/runtime-backends.md#orca) records the date, version, commands, and output.
- **(fake Orca)** - pinned only by the stand-in `orca` in the regression entry points below; not yet exercised on real Orca.
- **(Orca help)** - read from the real `orca` CLI's own help text; not exercised.
- **(code)** - read from Firstmate's own scripts, which own the exact behavior; not exercised on real Orca.
- **(reported)** - recorded by an earlier Orca evaluation and not re-checked.

Real agents have run whole Firstmate tasks on Orca in daily use, from `fm-spawn.sh` through `fm-send.sh` steering to landing and `fm-teardown.sh` cleanup, on a Linux paired Orca server (real Orca).
The [whole-task proof](verification/runtime-backends.md#orca-whole-task-proof) section records it.

## Setup

Pick Orca when you already use Orca and want Orca-managed worktrees and terminals instead of Treehouse plus a session multiplexer.
Orca is explicit-only (code); a second mate runs in a terminal opened in its home ([Second-mate seats](#second-mate-seats)).
Firstmate's Orca backend has run whole tasks with real agents on a Linux paired Orca server, and its adapter building blocks on macOS (real Orca).

Prerequisites:

- An Orca runtime on the same machine as the Firstmate home, running and ready: `/Applications/Orca.app` on macOS, or a paired Orca server on Linux.
- The Orca CLI: `orca` on PATH (macOS), `orca-ide` on PATH (Linux, where GNOME's screen reader owns `orca`), or the `~/.orca/cli/bin/orca-ide` that a paired Orca server's install leaves off PATH.
  Firstmate tries `orca-ide` on PATH, then `~/.orca/cli/bin/orca-ide`, then a bare `orca` on PATH last, so GNOME's screen reader never masks an Orca install.
  `bin/backends/orca.sh` (`fm_backend_orca_bin`) owns that lookup order.
  Orca 1.4.271 ships the macOS CLI inside the app at `/Applications/Orca.app/Contents/Resources/bin/orca`, and the install checked reached it through a link at `/usr/local/bin/orca` (real Orca).
- The universal harness and toolchain requirements in [`configuration.md`](configuration.md#toolchain).

Select Orca with local `config/backend` containing `orca`, `FM_BACKEND=orca` for one launch, or an explicit request to Firstmate.
It is never auto-detected.

Before any spawn mutates repository state, Firstmate requires `orca status --json` to report `reachable=true` and `state="ready"` (real Orca).
Firstmate does not check Orca's version (code), although Orca reports one through `orca --version` and `result.runtime.appVersion` (real Orca).
Orca updates often, so rerun the [real-Orca checks](verification/runtime-backends.md#orca) after an update rather than assuming earlier evidence still holds.
The first task for a project registers that repository with `orca repo add --path` when needed (real Orca).
No manual repository registration is required.

Open the Orca app to watch a task's terminal.
Routine supervision uses the recorded endpoint through `bin/fm-peek.sh <id>` and `FM_HOME=<home> bin/fm-send.sh <id> '<text>'`.
The adapter sends text and Enter in one send and sends Ctrl-C (real Orca).
Its separate Enter key, which the submit retries use, sends a raw carriage return without an appended Enter (real Orca).
Orca itself writes raw control bytes such as Escape, Ctrl-U, and Ctrl-G when text is sent without Enter (real Orca).
The adapter sends those keys through that path; Ctrl-G reaches Claude's external editor without submitting the composer (real Orca for Ctrl-G; code for Escape and Ctrl-U).
The adapter's typed steer writes its text without Enter, so control bytes inside a steer's text pass through (code).

An Orca terminal opens your normal login shell in your real home folder with your personal shell startup files, and a variable set in the environment Orca starts from reaches every new terminal (real Orca).
`config/launch-env-allowlist` alone therefore cannot scope worker credentials on Orca, because allowlisted values resolve from the Orca terminal's own environment.
Orca also sets `CLAUDE_CONFIG_DIR` in its terminals to its own managed Claude folder, so a Claude launched there without a Firstmate account pin uses that folder's sign-in rather than the home's (real Orca).
A cswap lane pin or an explicit Claude config root is applied on the first launch wrap and recorded for that seat working directory so an Orca quit-and-reopen can export the same root before Orca types `claude --resume` (code).
An ordinary pin (`~/.claude`) is still refused, because Orca's wrapper treats that path as the user default and replaces it with the selected managed profile on resume (code).
To scope worker credentials, configure an [Orca environment source](configuration.md#orca-environment-source-configlaunch-env-vault-configlaunch-env-tmux-session): a vault, with no tmux, or a tmux session.

## Shell ownership

That login shell runs your startup files before Firstmate types anything, so a startup rule such as `exec tmux attach` can turn a new terminal into a client of another session whose pane would receive the launch keys (real Orca).
Before its first key, spawn checks terminal placement, listed agents, and screen shape; it accepts a candidate shell only when all of these checks pass, and otherwise refuses, typing nothing (fake Orca):

- `orca terminal show` places the terminal in the task worktree or secondmate home entry selected by spawn.
- `orca agent list` names no agent on the terminal's pane.
- The drawn screen reads the same twice in a row, has one or two nonblank lines once each row Orca marks wrapped is joined to the row above, and shows no tmux status or session-picker row, no box-drawn chrome, and no agent composer the shared classifier recognizes.

These screen and placement checks alone cannot prove the foreground process is a shell: a tmux client with its status row off whose attached pane shows only a bare prompt would pass (code).
A prompt the shared classifier reads as an agent composer (a lone `❯`, as some themes draw) or one drawn over more than two nonblank lines refuses (code).

A refused spawn follows the [read-only cleanup policy](#shell-ownership), rather than treating terminal creation as proof of emptiness (code).
`bin/backends/orca.sh` (`fm_backend_orca_fresh_shell`) owns those checks and the screen-read wait.
Both explicit terminal creation and a worktree-create response carrying its implicit terminal must save the returned local PID and kernel birth before the seat launches; unavailable identity refuses launch and preserves allocation recovery records (real kernel process, synthetic Orca).
Those fields bind process identity, not the shell's unfinished input state.
Orca 1.4.271's `orca terminal create` has no option to set or clear a terminal's environment, so spawn cannot open a terminal without inherited `SSH_*` or `TMUX` (Orca help): `--command` is typed into the login shell after its startup files ran, and `--shell` applies only on Windows hosts.
Keep those variables out of the environment the Orca runtime starts from, since every terminal inherits it.

Restored-shell adoption and leftover cleanup never type a probe or infer empty input from an agent-free process tree and a bare prompt (real PTY shell, synthetic Orca).
A real shell can retain an unfinished multiline command while its continuation prompt and cleared screen look identical to an empty primary prompt.
Supported read-only evidence currently provides no positive primary/empty-input witness, so these operations retain the terminal and raise one named durable alert per episode instead of adopting, closing or replacing it (real PTY shell, synthetic Orca).
This deliberately reduces automatic cleanup availability; a PID/birth, empty native draft, complete topology, output history or close receipt cannot bypass that admission limit.
One exception keeps a seat in its own sidebar slot: when the recorded terminal reads stale or exited and Orca restored the seat's tab under a new handle with no agent in it, owner relaunch and resume adopt that pane in place, under the live proof `fm_backend_orca_vacant_restore` in `bin/backends/orca.sh` owns; any unproven fact keeps the refusal above (fake Orca, synthetic process table; real Orca lab).
Before its first launch input, spawn interrupts that proven-childless shell, discarding any unfinished continuation input, then proves the pane again (real Orca lab).
The checker header in `bin/fm-orca-agent-check.py` owns its read-only identity and diagnostic interfaces; [read-only cleanup verification](verification/runtime-backends.md#orca-read-only-empty-shell-cleanup) records the evidence.

`bin/fm-orca-close-empty.sh` remains the compatibility entry point for outside callers, but currently retains and alerts rather than removing a tab.
Its header and `--help` own arguments, routing requirements and refusal status.
Launch-abort cleanup uses the same admission limit and removes a newly created task workspace only after complete local inventory and authoritative saved workspace state prove the namespace empty (real kernel process, synthetic Orca).
The renderer can omit dormant saved tabs, so a complete terminal listing alone is not sufficient (real Orca).
Read-only active-profile SQLite checks refuse retained tab/resume references, unsupported storage, missing or ambiguous parts, unreadable state and an active-profile change (code).
SQLite support is required only for durable-state diagnostics and workspace emptiness, not for existing process and live-agent checks (real kernel process, synthetic runtime capability).

## Task shape and metadata

Each task has one Orca-managed git worktree and one Orca terminal.
Orca creates the worktree as a linked git worktree on a new branch, listed by `git worktree list` (real Orca).
`fm-spawn.sh` does not call Treehouse for Orca tasks.
The normal isolation and unlanded-work refusal rules still apply.

```text
backend=orca
window=fm-<id>
terminal=<orca terminal handle>
orca_worktree_id=<orca repo id>::<absolute worktree path>
worktree=<absolute Orca worktree path>
```

`window=` remains the caller-facing Firstmate alias.
`terminal=` and `orca_worktree_id=` are the backend authority used by operation and cleanup paths.
Orca returns `orca_worktree_id=` as that composite of the Orca repo id and the worktree path (real Orca), and cleanup validation requires both halves rather than treating the value as a simple name (fake Orca).
Local create process identity is retained in the seat record for both returned implicit terminals and explicit allocations; the checker header owns its fields and validation.

## Current lifecycle and safety

Spawn registers the repository, creates an independent worktree with `--setup skip`, reuses its first terminal or creates a terminal explicitly, and passes the [shell-ownership check](#shell-ownership).
Worktree creation can also allocate an implicit terminal; a returned structured handle follows the same required process-identity capture as an explicit allocation (code).
When creation omits the terminal handle, spawn reads only the new worktree's terminal inventory and reuses its sole terminal once the sole process root naming that exact `ORCA_TERMINAL_HANDLE` in the worktree (or, when a pre-create kernel snapshot is present and no process exposes the handle because the OS hides login-shell environments such as macOS Apple shells, the sole newly born env-hidden PTY login-shell session working in that worktree with no other user process there) is saved as its process identity (fake Orca).
An empty inventory or an unbindable terminal falls back to explicit creation, while an unreadable, truncated, ambiguous, or misplaced inventory stops the launch (fake Orca).
A handle-less creation response followed by kernel-bound reuse of the first terminal was [exercised](verification/runtime-backends.md#orca-first-terminal-reuse) on Orca 1.4.305 (real Orca).
Any terminal left beside the worker afterwards stays under the [read-only cleanup admission limit](#shell-ownership); retained tabs are never silently discarded or reordered (fake Orca).
It then installs harness hooks, records metadata, and launches the selected harness.
The [whole-task proof](verification/runtime-backends.md#orca-whole-task-proof) records full spawn with real agents (real Orca).
Exact command flags and response parsing are owned by `bin/backends/orca.sh` and script help.

Every capture reads the drawn screen with `orca terminal read --screen`, never the accumulated output stream (fake Orca).
That stream is a bounded tail of everything printed, not the drawn screen: it returned lines a `clear` had already removed and dropped spaces a shell prompt drew by moving the cursor (real Orca).
Orca's own help calls that stream read unsuitable for verifying rendered output (Orca help).
A read Orca reports as anything other than the drawn screen, including `screen-unavailable`, is refused rather than used, while the terminal-exists probe uses a plain read so an unrenderable screen does not mark a live terminal gone (fake Orca).
The drawn screen has no scrollback, and Orca omits its blank rows (real Orca).
On Linux a standard adapter launch runs the agent under a recorder that keeps its raw output beside the terminal, and a capture longer than the recorded screen replays that output through a private tmux server and puts the rendered rows that scrolled off above the drawn screen, as tmux's capture returns history (real Orca).
`bin/fm-orca-scrollback.py` owns the recording, its size bound, and the replay; [rendered history](verification/runtime-backends.md#orca-rendered-history) records the proof.
A program on the alternate screen, such as Claude Code's fullscreen interface, keeps no history there or in tmux, so its capture is the screen alone (real Orca).
Raw launch commands and other hosts have no recording, so their captures return only the screen, and a raw launch drops an earlier agent's recording from its terminal (code).
Rows the shell printed between recorded agents are not recorded, so after a relaunch they are missing between the history and the screen; history is rendered at the terminal's current width (code).
A proven close drops the terminal's recording; a terminal lost any other way, such as an Orca restart, leaves its bounded recording behind (code).
The composer read declares those omitted blank rows to the shared classifier (`blanks=elided` in `bin/fm-composer-lib.sh`), so a known agent footer such as `? for shortcuts` that sat one blank row below an empty composer does not make it read stale, while a shell prompt or transcript below a stale composer still does; the steering inbox reads a held composer's text with the same declaration (fake Orca).
Without a row limit that read is the viewport, so Orca serves the viewport-only read the Kimi trust gate requires (fake Orca); the interrupt screen checks do not rely on it, because it has never been verified with a real Devin or Command Code on it (code).
An ordinary metadata-routed `fm-send.sh` steer becomes a durable instruction; [doorbell delivery](#second-mate-seats) owns its Orca wake path (fake Orca).
On the typed plane, `fm-send.sh` verifies composer clearance through the fleet-wide classifier in `bin/fm-composer-lib.sh`, retrying Enter without retyping when a slash popup first fills an argument placeholder (fake Orca).
The composer read is the bottom rows of the drawn screen, so a stale startup banner cannot compete with the bottom-anchored composer (fake Orca).
Orca's native draft field can veto an empty drawn composer when held text is absent from those rows (real Orca); malformed draft metadata reads `unknown` and cannot permit an exit (fake Orca).
The [whole-task proof](verification/runtime-backends.md#orca-whole-task-proof) records real steering-inbox delivery, without a separate composer-classification observation.
A bare shell row is `unknown`, not an empty agent composer, and plain-text captures degrade a glyph row carrying trailing text to `unknown` rather than a false `pending` (fake Orca).
Grok alone retains its isolated rendered-tail fallback (code).

Cleanup keeps all shared Firstmate safety checks.
A scout still requires its report and completed decision inventory.
A ship still refuses dirty or unlanded work.
Before release, cleanup resolves the recorded Orca worktree id and verifies its path matches the recorded worktree path (fake Orca).
A missing, unreadable, or mismatched identity preserves metadata and stops rather than deleting anything (fake Orca).
After those checks, Firstmate closes the exact terminal and releases the exact worktree with Orca's worktree command.
Closing an Orca terminal ends the process running in it, and a re-read then reports the terminal `exited` (real Orca).
Firstmate re-reads the terminal after its close and accepts `exited`; for `terminal_handle_stale`, it queries the unfiltered terminal inventory and accepts only when a successful listing, complete for the local host, omits that exact handle (real Orca for the read-only stale-handle decision; fake Orca for teardown).
Paired servers the listing omits beside a listed local host do not count against it, because this home only drives its local runtime (real Orca).
A stale handle alone proves nothing: a listed terminal, failed query, malformed response, truncated inventory, count mismatch, or an omitted or unlisted local host stops cleanup with the metadata intact (fake Orca).
The release keeps the task branch unless asked to delete it (real Orca).
Firstmate asks only when the landed-work test passed, so a scout, a `--force` discard, or a missing worktree keeps the branch (real Orca for a landed and a forced ship).
Orca preserves a branch it cannot prove merged (real Orca); [checked close and branch choice](verification/runtime-backends.md#orca-checked-close-and-branch-choice) records the deletion cases exercised.
Firstmate names a branch Orca kept that way (fake Orca).
It never raw-deletes an Orca worktree.
A close the CLI never attempted, because no Orca CLI was found, stops cleanup with the metadata intact even under `--force`: removing those records would leave nothing on disk naming a terminal that may still be live.
Reinstall the CLI and rerun; [`verification/runtime-backends.md`](verification/runtime-backends.md) "Endpoint close" owns what this arm can and cannot prove about its own close.

The Orca desktop app kept its terminals when the app itself restarted (real Orca).
After a headless Orca runtime restarted, it refused the old terminal handles as stale (real Orca), and after a reboot every agent is gone (reported).
Recover through the owning home's `fm-control.sh <task> resume` for a recorded Claude conversation, or `relaunch` to restart from instructions; see "Exit and relaunch" below.

## Second-mate seats

A second mate on Orca runs in one Orca terminal opened in its home rather than in a task worktree (fake Orca).
Spawn registers the home as an Orca folder project, git or not, when Orca does not know it yet, opens the terminal in that project's root entry, and records the entry's id, `<repo id>::<home>`, as `orca_worktree_id=` (fake Orca).
That registration, the root entry, a terminal opening in the home with `ORCA_TERMINAL_HANDLE` and `ORCA_WORKTREE_ID` set, and Orca refusing to delete a project root were [exercised on a disposable runtime](verification/runtime-backends.md#orca-second-mate-home-terminal) (real Orca).
Spawn refuses when Orca resolves the home to an entry at another path, and the new terminal passes the same [shell-ownership check](#shell-ownership) as a task terminal before any key (fake Orca).
A refused seat spawn follows the [read-only empty-shell policy](#shell-ownership) and never removes the home (code).
Retiring the second mate closes its terminal and never asks Orca to remove the home's entry (fake Orca).
`fm-control.sh <seat> resume --backend orca` moves a seat onto Orca on its recorded session through this same seat-terminal path ([`agent-control.md`](agent-control.md) `resume`); a [real-Orca move](verification/runtime-backends.md#orca-second-mate-backend-move) from tmux kept the conversation (real Orca).
Steering doorbells are the Orca arm of `fm_task_inbox_ring` (the [`fm-task-inbox-lib.sh` header](../bin/fm-task-inbox-lib.sh)), which also accepts an unlisted local connected writable terminal once `fm_backend_orca_doorbell_agent_live` in `bin/backends/orca.sh` proves a live interactive harness process in that exact terminal; [unlisted local-agent doorbell verification](verification/runtime-backends.md#orca-unlisted-local-agent-doorbell) records the live evidence (real Orca).
The recovery sweep relaunches a seat that reads missing only when Orca reports its terminal exited, or still lists the home's entry with no live terminal in it, because the desktop app re-attaches terminals under new handles after a restart (code).
A pane whose agents all name another valid session id is another seat's: it neither blocks that proof nor a restore, which opens a fresh terminal when no other candidate is left (real kernel process, synthetic Orca).
When the recorded session already runs in another terminal of the home, that relaunch hands it to owner `resume` under the sweep's own control lock, which rebinds the record and starts nothing (real kernel process, synthetic Orca).
A stopped agent's remaining shell and home/endpoint records are retained under the [read-only cleanup admission limit](#shell-ownership) (real PTY shell, synthetic Orca).

The verified CLI exposes pin state but no tab-reordering or pinned-group mutation (Orca help).
An exact live session can be rebound in its existing workspace, and a live local `fm-control.sh <seat> relaunch` replaces the seat in that same workspace before retiring and closing the superseded terminal, while an already-idle remaining shell without primary-input proof still refuses replacement rather than being closed (real PTY shell, synthetic Orca).
Firstmate cannot guarantee first-tab placement among retained tabs and never changes their order.
A true-to-false pin transition sends one durable supervising-home alert and one native status message to `bot:firstmate`, naming the workspace and asking John to restore its original pinned group (fake Orca).
The CLI does not expose that group's name, and Firstmate never edits Orca state files or John's pin order (code).

Away mode accepts a seat running in an Orca terminal; [supervisor backend configuration](configuration.md#away-mode-supervisor-backend-fm_supervisor_backend--fm_supervisor_target) owns endpoint discovery and its nested-multiplexer precedence (fake Orca).
The away daemon then injects through Orca's agent listing for busy and the shared composer classifier, as for any Orca endpoint (code).
For a primary admitted by the existing [harness and supervision-host gates](../bin/fm-afk-launch.sh), away/quiet mode's `start` on a ready local headless Orca server creates a separate background terminal; the [manual lifecycle proof](verification/runtime-backends.md#orca-hidden-awayquiet-terminal) covers both modes in scratch homes on an existing runtime (real Orca).
Before daemon input, it records the exact handle and requires a background surface plus the adapter's fresh-shell check (fake Orca).
Refresh reuses the running daemon; stop closes only its recorded terminal and retains the handle if closure cannot be confirmed (real Orca for refresh and stop; fake Orca for failed closure).
Desktop Orca still refuses `start` before creating a terminal: ordinary terminal creation can add a visible tab, and no hidden-create primitive is verified there (code).
A harness's own tracked background tool can use `start-native` under the same gates (code).
The host hand-back retry in `bin/fm-supervision-handoff.sh` types into the seat's Orca terminal only when Orca lists an idle agent on it, the session holds its terminal's foreground, and the composer reads empty; like its tmux path, it stays inert until #5138 restores session ownership (code).

## Agent state

Agent state and busy come from Orca itself, not from the screen: `orca agent list` names each terminal agent on its pane with a state that Orca's status hooks report - working, waiting, blocked, or done - from the agent's first report until it ends (real Orca).
The adapter matches the recorded terminal's pane through `orca terminal show` and reads the newest terminal entry there (fake Orca).
Working reads busy, done reads idle, and waiting or blocked reads as an agent held on a question such as a permission or trust prompt (real Orca).
`fm-crew-state.sh` reports that wait as `parked` with `waiting for input`, ahead of Firstmate's own turn record, which still reads busy while Claude waits on a permission prompt (real Orca).
With no Firstmate turn record, Orca's busy is trusted as busy and its idle is not, as for the other native backends (code).
Orca drops an agent from that listing when it ends, but `orca terminal show` keeps naming Pi and Oh My Pi after they exit, so only the listing counts as presence (real Orca).
An unlisted agent is not proof of an idle shell; the [exit and relaunch policy](#exit-and-relaunch) governs when that endpoint can read `dead` rather than `unverified` (code).

Firstmate preserves a Linux terminal's shell after a standard adapter launch returns (real Orca); raw launch commands and other hosts retain the terminal-ending route (code).
The scrollback recorder that launch places between the shell and the agent leaves Orca's listing intact: a recorded Claude worker listed on its pane and read idle and alive (real Orca).
An ended terminal reads `exited`, and a handle Orca no longer knows answers `terminal_handle_stale`; the agent-state classifier maps both to a gone endpoint (real Orca).
That classification does not prove a safe close for cleanup; the cleanup rules above govern release.
`orca terminal wait --for exit` reports the same end but not a trustworthy exit code (real Orca), so nothing here reads that code.
The [agent-state verification](verification/runtime-backends.md#orca-agent-state) records the real Claude, Pi, and Oh My Pi checks.
Waiting for input is unsupported for Pi on Orca; its busy, idle, and gone states are verified (real Orca).

## Exit and relaunch

`fm-control.sh exit` types the harness's exit command only after its existing agent, busy, and composer checks pass, then waits for a proven stop (code).
A running local terminal reads `dead` when Orca lists no agent and the process tree for that handle is a login shell with no non-shell child, or when the kernel validates its saved create identity or the shell identity recorded before its first standard adapter launch (real PTY shell, synthetic Orca).
The handle-named tree finds processes that carry `ORCA_TERMINAL_HANDLE`; when none do, the Orca-host process tree in the terminal's folder is the fallback, so a Mac login shell that hides its environment can still prove idle (code).
That folder fallback still requires a login argv (a leading `-`) and refuses any non-shell sibling (code).
The launch-record proof binds the exact handle and workspace to the recorded shell PID, boot, start time, and tty, requires the idle shell to hold the foreground, and refuses every other live tty/session peer or descendant (code).
It uses kernel process facts rather than environment access, so an unrelated process with an unreadable environment does not block the proof; unreadable process stats still refuse (real PTY shell, synthetic Orca).
A missing or changed shell record does not block the live tree proof; remote terminals and terminals with live jobs stay unproven (real PTY shell, synthetic Orca for live jobs; code for remote terminals).
An already-stopped `exit` sends nothing and preserves the idle shell (real Orca).
A live local Orca secondmate `relaunch` (including `fm-secondmate-restart.sh`) launches and proves the replacement in the same Orca workspace first, using a cooperative home session-lock receipt (`fm-lock.sh reserve --absent-only`, `handoff-legacy`, or `handoff-receipt`) so the replacement acquires the seat's lock while the old incarnation is still running, and checks liveness on that exact terminal handle without folder-wide fallback (`FM_BACKEND_ORCA_EXACT_HANDLE_ONLY=1`) (real PTY shell, synthetic Orca; live disposable `orcad` 1.4.305 with stand-in Claude).
Only after the replacement is proven alive does `fm-control.sh` exit the superseded agent on its old handle and close only that superseded terminal via `fm_backend_orca_close_replaced_terminal`, using `--tab` only when complete visual-layout inventory proves the old handle is the sole pane in its tab and failing closed to pane-only close when visual layouts are absent or show a split or mixed tab so companion tabs and non-terminal siblings stay untouched (fake Orca; real `orcad` 1.4.305 for pane-only close).
If the replacement fails before confirmation, `fm-control.sh` rolls back `state/<id>.meta`, sidecars, harness wiring, and the seat's session lock so the prior live seat continues uninterrupted, propagating any restore error and retaining the rollback snapshot rather than concealing a partial restore (fake Orca; real `orcad` 1.4.305).
If retiring or closing the superseded terminal fails after the replacement is confirmed, `fm-control.sh` keeps the live replacement's record, never closes an unexited terminal, and fails naming both handles (fake Orca).
After launch preflight, an already-stopped remaining shell still refuses adoption or replacement under the [read-only cleanup admission limit](#shell-ownership), preserving the complete seat record without typing into it (real PTY shell, synthetic Orca).
An absent agent listing alone never licenses closing the terminal or launching a replacement (code).
A terminal already exited reads as `endpoint-gone`, and the worktree with every uncommitted change stays untouched (code).
For local Claude/Codex seats with a stale handle, owner control first reconciles Orca's restored pane; Claude `resume` also reconciles an already-recorded restored handle (code).
It selects the connected local terminal in the recorded workspace that carries the exact live native harness and session identity, even while the recorded handle is still listed, and otherwise the terminal with the recorded handle; being the only terminal is not proof of seat ownership.
A disconnected listing (`connected` false) is never a live-agent candidate and does not make that proof ambiguous (code).
Disconnected leftovers still reach the separate cleanup proof; when their emptiness is unprovable they remain with a deduplicated alert rather than being closed (fake Orca).
A pane that omits `connected` still refuses (code).
Any connected terminal there with an unverified agent process refuses, since it could hold the session (real kernel process, synthetic Orca).
A foreign pane can coexist with the identified seat, but an unrecognized shell under a new handle refuses by name without rebinding the record or receiving input (fake Orca).
An identified Orca-orphaned pane whose PTY is still connected is remounted with `orca terminal switch`, then adopted only once the listing shows it mounted; incomplete or ambiguous identity refuses without input (fake Orca).
A live Claude process on that exact handle and recorded session is already resumed: the owner rebinds its record without starting another copy (real kernel process, synthetic Orca).
An apparently idle restored login shell, including one with history, is retained without resuming an agent under the [read-only cleanup admission limit](#shell-ownership), except for the seat-slot reuse that section names (real PTY shell, synthetic Orca).
The restore postcondition is the callable `bin/fm-orca-agent-check.py`, whose arguments, verdicts and `lsof` cwd dependency are owned by its header.
When the recorded terminal is proven gone and there is no restored pane, `relaunch` opens a fresh terminal in the recorded worktree, with the same placement, agent-listing and screen checks as a first spawn (fake Orca).
`exit` still refuses a stale handle unless absence is proven (code).
A refused relaunch attempts proof-gated cleanup of its fresh terminal and never removes the existing worktree; unprovable terminals remain recorded for recovery (code).

Claude [subscription account moves](agent-control.md#claude-subscription-account-moves) preserve the exact session and draft on Orca without submitting a prompt; the [live account-move evidence](verification/runtime-backends.md#orca-claude-account-moves) covers an idle worker, not a secondmate-specific run (real Orca).

## Active limits

- The backend is explicit-only.
- The Orca runtime must share the Firstmate home's filesystem, because spawn and cleanup check the worktree on local disk (code).
  To run lanes on a paired Orca server, run the Firstmate home on that server's machine; it drives that runtime through its local CLI, which is the same runtime the paired client reaches (real Orca).
  Pointing this home's own Orca adapter at another machine with `--environment` or `ORCA_ENVIRONMENT` is unsupported.
  A remote secondmate recorded with `remote_backend=orca` is a different path: the remote home and its Orca terminal live on that host, whose own Firstmate launches and rings it ([remote second mates](remote-secondmates.md#where-the-remote-agent-runs)).
- The Orca runtime must be running and report ready.
- A real agent has run as a second mate on Orca only after a [backend move](verification/runtime-backends.md#orca-second-mate-backend-move).
  The [away/quiet launch proof](verification/runtime-backends.md#orca-hidden-awayquiet-terminal) covers local headless Orca only; desktop Orca retains its launch refusal.
- A Claude worker account pin (an ordinary pin, a cswap lane pin, an account-rules cswap choice, or an explicit config root) is launched with the same wrap as tmux, and a pin record for the seat working directory is written so the login-shell snippet (`bin/fm-orca-claude-pin.sh`) restores it on Orca reopen, where Orca types plain `claude --resume` over its managed-profile `CLAUDE_CONFIG_DIR` (code).
  The record holds the config root, which the snippet exports, or `default` when the pin is the ordinary `~/.claude` login, which the snippet keeps by unsetting `CLAUDE_CONFIG_DIR`; setting it to `$HOME/.claude` would make Claude read a differently keyed Keychain item.
  Orca has no per-seat account flag (`orca account select` is host-wide).
  The snippet (`bin/fm-orca-claude-pin.sh`) restores the launch-time login over Orca's managed profile, including when the login shell's cwd is not yet the seat.
  Spawn drops Orca's profile pointer and injected config dir on the first-launch wrap.
  New records also bind a seat-only restore preflight, which re-evaluates account rules, tries another allowed account with room after a sign-in refusal, registers workspace trust on the selected profile, and installs the same private external-editor bridge as spawn before Claude executes (fake Orca).
  Legacy root-only records retain their old behavior until the owner resumes the seat.
  Writing a pin record installs the snippet next to the records.
- An interrupt is reported delivered with its cancellation unconfirmed unless the harness keeps its own confirmation record (muse confirms from its session log), and an interrupt for a harness that must read its screen between or after presses (Devin and Command Code) is refused because Orca's screen read has never been verified with a real Devin or Command Code on it (code); [`agent-control.md`](agent-control.md) owns the per-backend control matrix.
- Agent-unlisted terminal reuse is limited to the proven paths in [Exit and relaunch](#exit-and-relaunch) (code).
- Orca Codex launches retain hooks, including after a relaunch; they never pass `--disable hooks` (fake Orca).
  Codex still has no owner-control exact-session `resume` form; Orca's own native tab resume is separate.
- `exit` and `resume --backend` have run against a real Claude second mate on real Orca; local `relaunch` (`fm-secondmate-restart.sh`) has run against disposable headless `orcad` 1.4.305 with a stand-in interactive Claude process and has not yet run against a real Claude Code binary on desktop Orca.
- Cortex and Command Code are refused because Orca supplies no pane identity for their composers (code).
- Firstmate checks readiness, not Orca's version (code).
- The [shell-ownership check](#shell-ownership) has screen-based acceptance and prompt-compatibility limits (code).
- Only the verified terminal-handle and worktree result fields are accepted; speculative response shapes are rejected (fake Orca).
- Orca's linked worktree has the shape the spawn-time Claude workspace-trust check in `bin/fm-claude-trust.sh` requires, and every Claude worker launched on Orca has passed that check (real Orca).

## Regression entry points

```sh
tests/fm-afk-launch.test.sh
tests/fm-backend-orca.test.sh
tests/fm-backend-orca-live-safety.test.sh
tests/fm-spawn-orca-worktree.test.sh
tests/fm-backend.test.sh
tests/fm-bootstrap.test.sh
tests/fm-teardown-endpoint-safety.test.sh
tests/fm-daemon.test.sh
tests/fm-secondmate-liveness.test.sh
tests/fm-secondmate-restart.test.sh
tests/fm-lock-holder.test.sh
```

These run against the stand-in `orca`; [`verification/runtime-backends.md`](verification/runtime-backends.md#orca) records the real-Orca evidence.
After an Orca update, `FM_ORCA_LIVE_E2E=1 bin/fm-test-run.sh tests/fm-backend-orca-live-e2e.test.sh` re-proves the adapter against a disposable Orca runtime; [`verification/runtime-backends.md`](verification/runtime-backends.md#real-orca-lane) records its state.
