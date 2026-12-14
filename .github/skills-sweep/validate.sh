#!/usr/bin/env bash
# Validate and redact the judge's findings.
#
#   validate.sh RAW_FINDINGS INDEX_JSON OUT_FILE
#
# The findings are model output shaped by untrusted PR text, so nothing in
# them is trusted. This checks the fixed shape, checks every finding against
# the PRs gather.sh fetched and the skill files that exist, and rewrites
# `why` through a strict allowlist so it cannot carry a secret, a link or a
# mention. Only the result is written to OUT_FILE. On any failure it writes
# nothing, exits 1, and prints no finding content (the logs are public).
#
# Run from the repo root: skill line counts are read from flox-plugin/skills.
# Idempotent: running it on its own output gives the same output.
set -euo pipefail

raw=${1:?raw findings file}
index=${2:?index.json}
out=${3:?output file}

# Allowed skill files and their line counts.
lines_json=$(
  for f in flox-plugin/skills/{flox,flox-debug,floxify}/SKILL.md \
    flox-plugin/skills/{flox,flox-debug,floxify}/references/*.md; do
    [[ -f $f ]] && printf '%s\t%s\n' "$f" "$(wc -l <"$f" | tr -d ' ')"
  done | jq -R -s 'split("\n") | map(select(length > 0) | split("\t")
    | {key: .[0], value: (.[1] | tonumber)}) | from_entries'
)

# shellcheck disable=SC2016 # jq program, not shell
program='
  def int: type == "number" and . == floor;
  def known_pr($r; $n): any($index.prs[]; .repo == $r and .number == $n);

  # `why` allowlist. Whole tokens are dropped when they could carry a secret
  # or a link: a key prefix, a long base64 or hex run, a dotted name
  # (domain, file, IP), or an @, <, >, / or \ anywhere. What survives keeps
  # only letters, digits, spaces and , ; : ( ) quote and hyphen, plus one
  # period where a token ended in one.
  def drop_token:
    test("(^|[^A-Za-z0-9])(sk-|ghp_|gho_|ghs_|ghu_|ghr_|github_pat_|xox)"; "i")
    or test("[A-Za-z0-9+/=_]{21,}")
    or test("[A-Za-z0-9][.][A-Za-z0-9]")
    or test("[@<>/\\\\]");
  def clean_token:
    (endswith(".")) as $period
    | gsub("[^A-Za-z0-9,;:()\u0027\"-]"; "")
    | if $period and length > 0 then . + "." else . end;
  def clean_why:
    [splits("[[:space:][:cntrl:]]+")
      | select(length > 0)
      | select(drop_token | not)
      | clean_token
      | select(length > 0)]
    | join(" ") | .[0:200] | sub(" +$"; "")
    | if length == 0 then "(reason removed by filter)" else . end;

  if type == "object"
    and (keys - ["flagged", "prs_reviewed"] | length == 0)
    and (.prs_reviewed | int) and .prs_reviewed >= 0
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
      and (.why | type == "string"))
  then {
    prs_reviewed,
    flagged: [.flagged[] | {repo, pr, skill_file, line, why: (.why | clean_why)}]
  }
  else error("findings failed validation")
  end
'

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
if ! jq -e --slurpfile idx "$index" --argjson lines "$lines_json" \
  "\$idx[0] as \$index | $program" "$raw" >"$tmp" 2>/dev/null; then
  echo "findings failed validation; nothing written" >&2
  exit 1
fi
mv "$tmp" "$out"
trap - EXIT
