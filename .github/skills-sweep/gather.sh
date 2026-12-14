#!/usr/bin/env bash
# Collect the PRs merged in the watched repos over the last N days.
#
# Writes one JSON file per PR into OUT_DIR, plus index.json listing them.
# Everything in a PR's title, body and diff is untrusted: this script only
# fetches and truncates it, and never evaluates or interpolates it.
#
# Env:
#   GH_TOKEN   token for `gh` (the workflow's read-only GITHUB_TOKEN)
#   DAYS       how far back to look, 1 to 31 (default 7)
#   OUT_DIR    where to write (required)
#   REPOS_FILE newline-separated owner/repo list (default: repos.txt here)
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
days=${DAYS:-7}
out=${OUT_DIR:?OUT_DIR is required}
repos_file=${REPOS_FILE:-$here/repos.txt}

# Caps keep the prompt a sane size. A long diff is cut, and the cut is flagged
# so the judge knows it is not seeing the whole change.
max_body=4000
max_diff=15000
max_prs_per_repo=100

if ! [[ $days =~ ^[0-9]+$ ]] || ((days < 1 || days > 31)); then
  echo "DAYS must be a whole number from 1 to 31, got: $days" >&2
  exit 2
fi

since=$(date -u -d "$days days ago" +%Y-%m-%d 2>/dev/null ||
  date -u -v-"$days"d +%Y-%m-%d)

mkdir -p "$out/prs"
: >"$out/index.jsonl"

while IFS= read -r repo; do
  [[ -z $repo || $repo == \#* ]] && continue
  if ! [[ $repo =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    echo "skipping malformed repo line: $repo" >&2
    continue
  fi
  echo "::group::$repo (merged since $since)"
  gh pr list --repo "$repo" --state merged \
    --search "merged:>=$since" --limit "$max_prs_per_repo" \
    --json number,title,body,url,mergedAt,author,files \
    >"$out/list.json"

  count=$(jq 'length' "$out/list.json")
  echo "$count merged PRs"
  if ((count == max_prs_per_repo)); then
    echo "::warning::$repo hit the $max_prs_per_repo PR cap; older PRs were skipped"
  fi

  for number in $(jq -r '.[].number' "$out/list.json"); do
    key="${repo//\//__}__$number"
    diff_file="$out/diff.txt"
    if ! gh pr diff "$number" --repo "$repo" >"$diff_file" 2>/dev/null; then
      echo "(diff unavailable)" >"$diff_file"
    fi
    diff_bytes=$(wc -c <"$diff_file" | tr -d ' ')

    jq --arg repo "$repo" --argjson number "$number" \
      --rawfile diff <(head -c "$max_diff" "$diff_file") \
      --argjson diff_bytes "$diff_bytes" --argjson max_diff "$max_diff" \
      --argjson max_body "$max_body" '
      .[] | select(.number == $number) | {
        repo: $repo,
        number: .number,
        url: .url,
        merged_at: .mergedAt,
        author: (.author.login // "unknown"),
        title: .title,
        body: ((.body // "")[0:$max_body]),
        files: [.files[]?.path],
        diff: $diff,
        diff_truncated: ($diff_bytes > $max_diff)
      }' "$out/list.json" >"$out/prs/$key.json"

    jq -c --arg file "prs/$key.json" '{
        repo, number, file: $file, files_changed: (.files | length)
      }' "$out/prs/$key.json" >>"$out/index.jsonl"
  done
  echo "::endgroup::"
done <"$repos_file"

rm -f "$out/list.json" "$out/diff.txt"
jq -s --arg since "$since" --argjson days "$days" \
  '{since: $since, days: $days, prs: .}' "$out/index.jsonl" >"$out/index.json"
rm -f "$out/index.jsonl"
echo "total merged PRs: $(jq '.prs | length' "$out/index.json")"
