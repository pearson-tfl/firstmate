#!/usr/bin/env bash
# Public receipt, backlog-render and decision-render regression, offline.
set -eu
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$ROOT/tests/lib.sh"
command -v tasks-axi >/dev/null || { echo 'SKIP: tasks-axi required'; exit 0; }
TMP=$(fm_test_tmproot fm-hold-posted)
export FM_HOME="$TMP/home"
mkdir -p "$FM_HOME"/{data,state,config} "$TMP/bin" "$TMP/receipts"
export FM_HOLD_POSTED_DIR="$TMP/receipts"
export PATH="$TMP/bin:$PATH"
card=https://app.notion.com/p/11111111111111111111111111111111
printf 'notion-cards=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n' > "$FM_HOME/config/captain-board"
cat > "$TMP/bin/ntn" <<'FAKE'
#!/usr/bin/env bash
[ ! -e "$FM_HOME/board-down" ] || exit 1
case "$2" in
  v1/data_sources/*) printf '{"object":"data_source"}\n' ;;
  v1/pages/22222222222222222222222222222222) exit 1 ;;
  *) printf '{"object":"page","parent":{"data_source_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},"properties":{"State":{"select":{"name":"Waiting"}}}}\n' ;;
esac
FAKE
chmod +x "$TMP/bin/ntn"
for id in posted board-only slack-only unposted; do
  bash "$ROOT/bin/fm-tasks-axi.sh" add "$id" "$id decision" >/dev/null
  printf 'Captain hold set: 2026-12-01T00:00:00Z\n' > "$TMP/body"
  bash "$ROOT/bin/fm-tasks-axi.sh" update "$id" --body-file "$TMP/body" >/dev/null
  url=$card
  [ "$id" != slack-only ] || url=https://app.notion.com/p/22222222222222222222222222222222
  bash "$ROOT/bin/fm-tasks-axi.sh" hold "$id" --kind captain --reason "Choose: $url" >/dev/null
  printf 'needs-decision [key=choice]: choose %s\n' "$id" > "$FM_HOME/state/$id.status"
done
receipt() { python3 "$ROOT/bin/fm-hold-posted.py" "$@"; }
# Only exact card links can be recorded, and pre-hold Slack messages cannot
# attest a later hold instance.
if receipt record posted https://example.com CTEST 1796083200.000001; then exit 1; fi
if receipt record posted "$card" CTEST 1700000000.000001; then exit 1; fi
printf 'needs-decision [key=captain-hold-posted-1]: captain hold posted: choose\nblocked [key=unrelated]: keep this\n' > "$FM_HOME/state/parent.status"
receipt record posted "$card" CTEST 1796083200.000001
receipt record slack-only https://app.notion.com/p/22222222222222222222222222222222 CTEST 1796083200.000001
[ "$(receipt proven)" = posted ]
# Startup counting is now syntactic and independent of receipts; the receipt
# API above retains live board proof for its other callers.
out=$(FM_SESSION_START_TIMEOUT=30 bash "$ROOT/bin/fm-session-start.sh" --render-backlog)
printf '%s\n' "$out" | grep -F 'held: 0' >/dev/null
if printf '%s\n' "$out" | grep -F '  posted,'; then exit 1; fi
printf '%s\n' "$out" | grep -F '4 held on Notion cards (not listed)' >/dev/null
printf 'manual\n' > "$FM_HOME/config/backlog-backend"
out=$(bash "$ROOT/bin/fm-session-start.sh" --render-backlog)
printf '%s\n' "$out" | grep -F '4 held on Notion cards (not listed)' >/dev/null
if printf '%s\n' "$out" | grep '^- \[ \] posted '; then exit 1; fi
rm "$FM_HOME/config/backlog-backend"
out=$(bash "$ROOT/bin/fm-wake-drain.sh" --render-open-decisions)
if printf '%s\n' "$out" | grep '^posted \[key=choice\]'; then exit 1; fi
printf '%s\n' "$out" | grep -F '4 held on Notion cards (not listed)' >/dev/null
printf '%s\n' "$out" | grep -F 'parent [key=unrelated]'  >/dev/null
if printf '%s\n' "$out" | grep -F 'captain-hold-posted-1'; then exit 1; fi
# Ordinary drains use the same presentation policy without deleting the fold.
out=$(bash "$ROOT/bin/fm-wake-drain.sh")
if printf '%s\n' "$out" | grep '^posted \[key=choice\]'; then exit 1; fi
printf '%s\n' "$out" | grep -F '4 held on Notion cards (not listed)' >/dev/null
# Counting never resolves the underlying fold, including newly raised keys.
printf 'blocked [key=new]: new problem\n' >> "$FM_HOME/state/posted.status"
out=$(bash "$ROOT/bin/fm-wake-drain.sh" --render-open-decisions)
if printf '%s\n' "$out" | grep -F 'posted [key=new]'; then exit 1; fi
printf '%s\n' "$out" | grep -F '4 held on Notion cards (not listed)' >/dev/null
bash -c '. "$1/bin/fm-classify-lib.sh"; status_open_decisions "$2/state/posted.status"' _ "$ROOT" "$FM_HOME" | grep -F 'choice' >/dev/null
touch "$FM_HOME/board-down"
[ -z "$(receipt proven)" ]
rm "$FM_HOME/board-down"
# Editing the held question without changing its stamp invalidates the receipt.
bash "$ROOT/bin/fm-tasks-axi.sh" hold posted --kind captain --reason "Different: $card" >/dev/null
[ -z "$(receipt proven)" ]
receipt record posted "$card" CTEST 1796083200.000002
printf 'Captain hold set: 2026-12-02T00:00:00Z\n' > "$TMP/body"
bash "$ROOT/bin/fm-tasks-axi.sh" update posted --body-file "$TMP/body" >/dev/null
[ -z "$(receipt proven)" ]
# Corrupt receipts retain the hold, rather than hiding it or breaking rendering.
printf '{bad' > "$FM_HOLD_POSTED_DIR/posted.json"
[ -z "$(receipt proven)" ]
# Record-message is the real Slack route hook: exact links only, and one page
# may intentionally carry more than one local hold.
printf 'Question: <%s|Open card>\n' "$card" > "$TMP/message"
receipt record-message "$TMP/message" CTEST 1796169600.000001 >/dev/null
[ "$(receipt proven | wc -l | tr -d ' ')" -eq 3 ]
bash "$ROOT/bin/fm-captain-hold.sh" open posted --identity >/dev/null
printf 'Go ahead.\n' > "$TMP/answer"
bash "$ROOT/bin/fm-captain-hold.sh" answer posted --decision-file "$TMP/answer" >/dev/null
if bash "$ROOT/bin/fm-captain-hold.sh" open posted; then exit 1; fi
[ "$(receipt proven | wc -l | tr -d ' ')" -eq 2 ]
# Posts without a matching held card must not fold the home's status history.
# Trap the external read boundaries rather than asserting implementation bytes
# or relying on a flaky wall-clock limit.
mkdir -p "$TMP/probe/bin"
cp "$ROOT/bin/fm-hold-posted.py" "$TMP/probe/bin/"
export RECEIPT_PROBE="$TMP/probe" RECEIPT_REAL_TASKS="$ROOT/bin/fm-tasks-axi.sh"
cat > "$TMP/probe/bin/fm-tasks-axi.sh" <<'PROBE'
[ "${RECEIPT_INVENTORY_ALLOWED:-}" = 1 ] || { touch "$RECEIPT_PROBE/inventory-called"; exit 91; }
exec bash "$RECEIPT_REAL_TASKS" "$@"
PROBE
cat > "$TMP/probe/bin/fm-classify-lib.sh" <<'PROBE'
touch "$RECEIPT_PROBE/status-scan-called"
exit 92
PROBE
for text in 'TEST plain message' 'TEST https://example.com/readme'; do
  printf '%s\n' "$text" > "$TMP/message"
  python3 "$TMP/probe/bin/fm-hold-posted.py" record-message "$TMP/message" CTEST 1796169600.000002
  [ ! -e "$TMP/probe/inventory-called" ]
  [ ! -e "$TMP/probe/status-scan-called" ]
done
printf 'TEST https://app.notion.com/p/33333333333333333333333333333333\n' > "$TMP/message"
RECEIPT_INVENTORY_ALLOWED=1 python3 "$TMP/probe/bin/fm-hold-posted.py" record-message "$TMP/message" CTEST 1796169600.000002
[ ! -e "$TMP/probe/status-scan-called" ]
echo 'PASS: dual posting, current instance, exact decision, board outage, corrupt receipt, and unmatched-message fast paths'
