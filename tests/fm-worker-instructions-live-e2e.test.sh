#!/usr/bin/env bash
# Token-free guard against auto-injecting the Firstmate supervisor contract.
# Runs installed Pi's actual context discovery and captures the assembled prompt
# at its public session_start event, exiting before model/auth preflight.
# This is not a substitute for the real worker/supervisor behavioural proofs.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
fm_live_gate default-on FM_WORKER_INSTRUCTIONS_LIVE node "${FM_PI_BIN:-pi}"

TMP_ROOT=$(fm_test_tmproot fm-worker-instructions)
mkdir -p "$TMP_ROOT/project/.agents" || exit 1
cp "$ROOT/AGENTS.md" "$ROOT/CLAUDE.md" "$TMP_ROOT/project/" || exit 1
if [ -f "$ROOT/.agents/firstmate-supervisor.md" ]; then
  cp "$ROOT/.agents/firstmate-supervisor.md" "$TMP_ROOT/project/.agents/" || exit 1
fi
cat > "$TMP_ROOT/capture.ts" <<'TS'
import { writeFileSync } from "node:fs";
export default function (pi) {
  pi.on("session_start", (_event, ctx) => {
    writeFileSync(process.env.FM_CONTEXT_CAPTURE, ctx.getSystemPrompt());
    process.exit(0);
  });
}
TS
FM_CAPTURE_ROOT="$TMP_ROOT" node --input-type=module <<'JS'
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";
const root = process.env.FM_CAPTURE_ROOT;
const binary = process.env.FM_PI_BIN || "pi";
const version = spawnSync(binary, ["--version"], { encoding: "utf8" });
assert.equal(version.status, 0, version.stderr);
console.log(`Instruction discovery guard: ${binary} ${version.stdout.trim()}`);
const output = path.join(root, "prompt.txt");
const result = spawnSync(binary, [
  "--print", "--offline", "--no-session", "--no-extensions", "--no-skills",
  "-e", path.join(root, "capture.ts"),
  "FIRSTMATE_OP: v1 launch-brief: Follow the current worker role contract in the task brief.",
], {
  cwd: path.join(root, "project"),
  env: {
    ...process.env,
    HOME: path.join(root, "home"),
    PI_CODING_AGENT_DIR: path.join(root, "agent"),
    FM_CONTEXT_CAPTURE: output,
  },
  encoding: "utf8", timeout: 60000,
});
assert.equal(result.status, 0, `${binary} ${version.stdout}: ${result.stderr}`);
assert.ok(fs.existsSync(output), `${binary}: context capture never ran; ${result.stderr}`);
const prompt = fs.readFileSync(output, "utf8");
assert.ok(!prompt.includes("You are the first mate."), "supervisor identity was auto-loaded");
assert.ok(!prompt.includes("## 3. Session start"), "supervisor startup contract was auto-loaded");
assert.ok(prompt.includes(".agents/firstmate-supervisor.md"), "seat router was not loaded");
console.log(`PASS: ${binary} ${version.stdout.trim()} auto-loads the seat router, not the supervisor contract`);
JS
rc=$?
[ "$rc" -eq 0 ] || fail "installed Pi instruction discovery regression"
pass "worker context excludes the full supervisor contract"
