#!/usr/bin/env bash
# Validate the sweep's results and print the Slack message text to stdout.
#
# The judge's findings are model output shaped by untrusted PR text, so they
# are treated as data: checked with jq against a fixed shape, cross-checked
# against the PRs gather.sh actually fetched and the skill files that exist,
# then escaped. Nothing from them reaches a shell command, and PR links are
# built here from the validated repo and number, never taken from the model.
#
# Env (every input is optional, a missing one is reported in the message):
#   SWEEP_DIR  directory holding index.json and findings.json
#   DRIFT_DIR  directory holding check.txt, exit-code and flox-version
#   RUN_URL    link to this workflow run
#   JUDGE_OUTCOME  outcome of the judge job (success, failure, skipped, ...)
#
# Run from the repo root: skill line counts are read from flox-plugin/skills.
set -euo pipefail

sweep=${SWEEP_DIR:-sweep}
drift=${DRIFT_DIR:-drift}
run_url=${RUN_URL:-}
judge_outcome=$(printf %s "${JUDGE_OUTCOME:-unknown}" | tr -cd a-z_)

# Allowed skill files and their line counts. A finding must name one of these
# and a line inside it.
lines_json=$(
  for f in flox-plugin/skills/{flox,flox-debug,floxify}/SKILL.md \
    flox-plugin/skills/{flox,flox-debug,floxify}/references/*.md; do
    [[ -f $f ]] && printf '%s\t%s\n' "$f" "$(wc -l <"$f" | tr -d ' ')"
  done | jq -R -s 'split("\n") | map(select(length > 0) | split("\t")
    | {key: .[0], value: (.[1] | tonumber)}) | from_entries'
)

# --- PRs checked ------------------------------------------------------------
index="$sweep/index.json"
if [[ -f $index ]] && jq -e '.prs | type == "array"' "$index" >/dev/null 2>&1; then
  index_ok=true
  total_prs=$(jq '.prs | length' "$index")
  days=$(jq -r '.days' "$index")
  per_repo=$(jq -r '[.prs | group_by(.repo)[] | "\(.[0].repo) \(length)"]
    | if length == 0 then "none" else join(", ") end' "$index")
else
  index_ok=false
  total_prs=0
  days="?"
  per_repo="unknown"
fi

# --- Judge findings ---------------------------------------------------------
findings="$sweep/findings.json"
judge_state=ok
flagged_lines=""
flagged_count=0

# shellcheck disable=SC2016 # jq program, not shell
validate='
  def int: type == "number" and . == floor;
  def known_pr($r; $n): any($index.prs[]; .repo == $r and .number == $n);
  type == "object"
  and (keys - ["flagged", "prs_reviewed"] | length == 0)
  and (.prs_reviewed | int)
  and (.flagged | type == "array" and length <= 25)
  and all(.flagged[];
    type == "object"
    and (keys - ["repo", "pr", "skill_file", "line", "why"] | length == 0)
    and (.repo | type == "string")
    and (.pr | int)
    and known_pr(.repo; .pr)
    and (.skill_file | type == "string")
    and ($lines[.skill_file] != null)
    and (.line | int) and .line >= 1 and .line <= $lines[.skill_file]
    and (.why | type == "string" and length > 0 and length <= 400))
'

# Slack mrkdwn: escape &, <, > so nothing can form a link or a mention, drop
# URLs and anything shaped like a credential, and keep it to one short line.
# shellcheck disable=SC2016 # jq program, not shell
render='
  def clean:
    gsub("[[:cntrl:]`*_~]"; " ")
    | gsub("(sk-ant-|ghp_|ghs_|gho_|ghu_|github_pat_|xox[abprs]-)[A-Za-z0-9_-]*"; "[redacted]")
    | gsub("(?i)(https?://|www\\.)[^ ]*"; "[link removed]")
    | gsub("&"; "&amp;") | gsub("<"; "&lt;") | gsub(">"; "&gt;")
    | gsub(" +"; " ") | ltrimstr(" ") | .[0:200];
  .flagged | sort_by(.repo, .pr, .skill_file, .line)[]
  | "• <https://github.com/\(.repo)/pull/\(.pr)|\(.repo)#\(.pr)> → `\(.skill_file | ltrimstr("flox-plugin/skills/")):\(.line)` → \(.why | clean)"
'

if [[ $index_ok != true ]]; then
  judge_state=no_data
elif ((total_prs == 0)); then
  judge_state=ok
elif [[ ! -f $findings ]]; then
  judge_state=failed
elif ! jq -e --slurpfile idx "$index" --argjson lines "$lines_json" \
  "\$idx[0] as \$index | $validate" "$findings" >/dev/null 2>&1; then
  judge_state=invalid
else
  flagged_lines=$(jq -r "$render" "$findings")
  flagged_count=$(jq '.flagged | length' "$findings")
fi

# --- Drift check ------------------------------------------------------------
flox_version=$(head -c 64 2>/dev/null "$drift/flox-version" | tr -cd 'A-Za-z0-9.+-' || true)
flox_version=${flox_version:-unknown}
drift_exit=$(tr -cd '0-9' 2>/dev/null <"$drift/exit-code" || true)
drift_summary=""
drift_ids=""
case ${drift_exit:-missing} in
  0 | 1)
    # check.py ends with "N/M claims hold."
    hold=$(grep -Eo '^[0-9]+/[0-9]+ claims hold\.' "$drift/check.txt" | tail -1 || true)
    if [[ $drift_exit == 0 ]]; then
      drift_summary="Drift check on flox $flox_version: ${hold:-all claims hold.}"
    else
      drift_summary="Drift check on flox $flox_version: ${hold:-some claims drifted.} Drifted:"
      # shellcheck disable=SC2016 # backticks are Slack code spans
      drift_ids=$(sed -nE 's/^  DRIFT ([a-z0-9-]+).*/• `\1`/p' "$drift/check.txt" | head -20)
    fi
    ;;
  *)
    drift_summary="Drift check could not run (setup error). See the run."
    ;;
esac

# --- Message ----------------------------------------------------------------
quiet=false
if [[ $judge_state == ok && $flagged_count == 0 && ${drift_exit:-} == 0 ]]; then
  quiet=true
fi

{
  if [[ $quiet == true ]]; then
    echo "*Weekly skills sweep: nothing to update*"
  else
    echo "*Weekly skills sweep*"
  fi
  if [[ $index_ok == true ]]; then
    echo "Checked $total_prs PRs merged in the last $days days ($per_repo)."
  fi
  echo
  case $judge_state in
    ok)
      if ((flagged_count == 0)); then
        echo "No merged PR looks like it makes a skill wrong."
      else
        echo "$flagged_count to check (PR → skill line → why):"
        echo "$flagged_lines"
      fi
      ;;
    no_data) echo "Could not list merged PRs this week. See the run." ;;
    failed) echo "The PR judge did not finish (outcome: $judge_outcome). See the run." ;;
    invalid) echo "The PR judge's output failed validation and was dropped. See the run." ;;
  esac
  echo
  echo "$drift_summary"
  [[ -n $drift_ids ]] && echo "$drift_ids"
  if [[ -n $run_url ]]; then
    echo
    echo "<$run_url|Run log>"
  fi
}
