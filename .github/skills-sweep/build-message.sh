#!/usr/bin/env bash
# Build the Slack payload (Block Kit JSON) for the sweep and print it.
#
# The judge's findings are model output shaped by untrusted PR text. They go
# through validate.sh again here (shape, known PRs, real skill lines, the
# `why` allowlist), even though the judge job already ran it. `why` is sent
# as plain_text, so Slack never turns it into a link or a mention. Every
# link and every mrkdwn string is built here from validated values.
#
# Env (every input is optional, a missing one is reported in the message):
#   SWEEP_DIR      directory holding index.json and findings.json
#   DRIFT_DIR      directory holding check.txt, exit-code and flox-version
#   RUN_URL        link to this workflow run
#   JUDGE_OUTCOME  result of the judge job (success, failure, skipped, ...)
#
# Run from the repo root.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
sweep=${SWEEP_DIR:-sweep}
drift=${DRIFT_DIR:-drift}
run_url=${RUN_URL:-}
judge_outcome=$(printf %s "${JUDGE_OUTCOME:-unknown}" | tr -cd a-z_)

# --- PRs checked ------------------------------------------------------------
index="$sweep/index.json"
if [[ -f $index ]] && jq -e '.prs | type == "array"' "$index" >/dev/null 2>&1; then
  index_ok=true
  total_prs=$(jq '.prs | length' "$index")
  days=$(jq -r '.days | tostring | gsub("[^0-9]"; "")' "$index")
  per_repo=$(jq -r '[.prs | group_by(.repo)[] | "\(.[0].repo) \(length)"]
    | if length == 0 then "none" else join(", ") end
    | gsub("[^A-Za-z0-9/_., -]"; "")' "$index")
else
  index_ok=false
  total_prs=0
fi

# --- Judge findings ---------------------------------------------------------
clean=$(mktemp)
trap 'rm -f "$clean"' EXIT
echo '{"prs_reviewed": 0, "flagged": []}' >"$clean"
if [[ $index_ok != true ]]; then
  judge_state=no_data
elif ((total_prs == 0)); then
  judge_state=ok
elif [[ ! -f $sweep/findings.json ]]; then
  judge_state=failed
elif ! "$here/validate.sh" "$sweep/findings.json" "$index" "$clean" 2>/dev/null; then
  judge_state=invalid
else
  judge_state=ok
fi
flagged_count=$(jq '.flagged | length' "$clean")

# --- Drift check ------------------------------------------------------------
flox_version=$(head -c 64 2>/dev/null "$drift/flox-version" | tr -cd 'A-Za-z0-9.+-' || true)
flox_version=${flox_version:-unknown}
drift_exit=$(tr -cd '0-9' 2>/dev/null <"$drift/exit-code" || true)
case ${drift_exit:-missing} in
  0 | 1)
    # check.py ends with "N/M claims hold."
    hold=$(grep -Eo '^[0-9]+/[0-9]+ claims hold\.' "$drift/check.txt" | tail -1 || true)
    if [[ $drift_exit == 0 ]]; then
      drift_text="Drift check on flox $flox_version: ${hold:-all claims hold.}"
    else
      drift_text="Drift check on flox $flox_version: ${hold:-some claims drifted.} Drifted:"
      # Claim ids are [a-z0-9-] only, so they are safe in mrkdwn.
      # shellcheck disable=SC2016 # backticks are Slack code spans
      ids=$(sed -nE 's/^  DRIFT ([a-z0-9-]+).*/• `\1`/p' "$drift/check.txt" | head -20)
      [[ -n $ids ]] && drift_text+=$'\n'"$ids"
    fi
    ;;
  *)
    drift_text="Drift check could not run (setup error). See the run."
    ;;
esac

# --- Message ----------------------------------------------------------------
if [[ $judge_state == ok && $flagged_count == 0 && ${drift_exit:-} == 0 ]]; then
  heading="Weekly skills sweep: nothing to update"
else
  heading="Weekly skills sweep"
fi
summary="*$heading*"
if [[ $index_ok == true ]]; then
  summary+=$'\n'"Checked $total_prs PRs merged in the last $days days ($per_repo)."
fi

case $judge_state in
  ok)
    if ((flagged_count == 0)); then
      judge_text="No merged PR looks like it makes a skill wrong."
    else
      judge_text="$flagged_count to check (PR, skill line, why):"
    fi
    ;;
  no_data) judge_text="Could not list merged PRs this week. See the run." ;;
  failed) judge_text="The PR judge did not finish or its output failed validation (outcome: $judge_outcome). See the run." ;;
  invalid) judge_text="The PR judge's output failed validation and was dropped. See the run." ;;
esac

# shellcheck disable=SC2016 # jq program, not shell
jq -n --arg heading "$heading" --arg summary "$summary" \
  --arg judge "$judge_text" --arg drift "$drift_text" --arg run_url "$run_url" \
  --slurpfile findings "$clean" '
  def mrkdwn($t): {type: "section", text: {type: "mrkdwn", text: $t}};
  {
    text: $heading,
    blocks: (
      [mrkdwn($summary), mrkdwn($judge)]
      + [$findings[0].flagged | sort_by(.repo, .pr, .skill_file, .line)[] | {
          type: "section",
          text: {type: "mrkdwn", text:
            "<https://github.com/\(.repo)/pull/\(.pr)|\(.repo)#\(.pr)>  `\(.skill_file | ltrimstr("flox-plugin/skills/")):\(.line)`"},
          fields: [{type: "plain_text", text: .why, emoji: false}]
        }]
      + [mrkdwn($drift)]
      + (if $run_url == "" then []
         else [{type: "context", elements: [{type: "mrkdwn", text: "<\($run_url)|Run log>"}]}]
         end)
    )
  }'
