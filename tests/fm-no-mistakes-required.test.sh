#!/usr/bin/env bash
# Regression test: this fork runs no "PR must be raised via no-mistakes" gate,
# which a direct-PR task's pull request can never pass. Every workflow (.yml
# or .yaml) is parsed as YAML, and no job may use the shared gate action or
# carry its name.
set -u

# shellcheck source=tests/lib.sh disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

command -v ruby >/dev/null 2>&1 || fail "ruby is required to parse the workflows as YAML"
found=$(ruby -ryaml -e '
  Dir.glob(File.join(ARGV[0], "*.{yml,yaml}")).each do |path|
    (YAML.safe_load(File.read(path), aliases: true)["jobs"] || {}).each do |id, job|
      uses = (job["steps"] || []).map { |s| s["uses"].to_s } << job["uses"].to_s
      gate = uses.any? { |u| u.include?("/.github/actions/require-no-mistakes") }
      puts "#{path}: job #{id}" if gate || job["name"] == "PR must be raised via no-mistakes"
    end
  end' "$ROOT/.github/workflows" 2>&1) || fail "workflow YAML unreadable: $found"
[ -z "$found" ] || fail "a workflow still runs the no-mistakes gate: $found"
pass "no workflow runs the no-mistakes gate"
