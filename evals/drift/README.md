# Drift evals

Are the skills' claims about the flox CLI still true of the flox that is
installed?

`evals/flox/skill_toml_lint.py` checks that TOML snippets in the skills parse.
Nothing checked the prose. That is where the skills actually go stale: a flag
renamed upstream leaves a skill confidently telling an agent to run something
that no longer exists, and the skill keeps passing every gate.

## Run

```bash
flox activate
cd evals/drift
python3 check.py                     # verify the shipped registry
python3 check.py --suggest           # print the current surface beside drift
python3 -m unittest discover -s tests -t .
```

Deterministic, offline, free. Exit 0 when every claim holds, 1 on drift, 2 on
a setup error.

## Catch it at edit time

```bash
git config core.hooksPath .githooks
```

One command, once per clone. `.githooks/pre-commit` then runs the checker
whenever a commit touches `flox-plugin/skills/`, and prints the current flox
surface beside anything stale. The fix is one line, and the person who can
make it correctly is the one who just edited the sentence.

The hook never blocks for its own reasons. A missing `flox` or `python3` skips
with a note rather than failing the commit: a gate that blocks because a tool
is absent teaches people to reach for `--no-verify` by reflex, and then it is
not a gate. Only a real finding stops a commit, and `git commit --no-verify`
is there when the finding is the registry's fault rather than the skill's.

Setting `core.hooksPath` replaces any other hooks directory for this clone.
The repo has no other hooks today, so nothing is displaced.

## How it works

`tasks/claims.jsonl` holds one load-bearing claim per line, each linked in
both directions:

```json
{"id": "activate-mode-flag", "kind": "flag_exists", "command": ["activate"], "flag": "--mode", "skill_ref": {"file": "skills/flox/SKILL.md", "quote": "flox activate -m dev|run"}}
```

`check.py` verifies two things per entry. The claim holds against
`flox <cmd> --help`, and the `quote` still exists in the skill file it names.
The second is what stops the registry rotting: an entry whose quote has left
the skill guards nothing, and its id will never lead anyone to a real line, so
it is reported rather than passed.

Drift in either direction is a finding, not a verdict. The claim may be right
and the registry stale, so the output says to check both ends before editing.

## What it does not check

Two kinds only, `command_exists` and `flag_exists`, because those are the two
that provably work offline. Read the coverage narrowly:

- **Manifest semantics are out.** Flox 1.15 dropped `x86_64-darwin` from the
  default enabled set, which broke a claim in `flox/SKILL.md`. That surfaced
  through a failing build eval, and this checker would not have caught it:
  it is neither a command nor a flag. That class is the deferred `enum_values`
  kind.
- **`schema_version_current` has no working probe.** A fresh `flox init`
  writes a commented template with no readable version line, so the
  schema-version table in `flox/SKILL.md` stays unchecked.

## Suggestions are not rewrites

`--suggest` prints the current surface next to the stale line. It does not
propose a substitution. "This is gone" and "this exists now" are confident;
"this was renamed to that" is a guess, and a wrong auto-suggestion in a
pre-commit hook costs more than no suggestion at all.

## Adding a claim

Pick something load-bearing and quote it from the skill exactly. The registry
is meant to stay around ten entries and grow slowly: ten claims that stay true
are worth more than forty that rot, and every entry is maintenance in both
directions.

`tests/test_check.py` asserts that every shipped quote still resolves, so a
claim that drifts from its skill fails the offline suite with no flox needed.

## Weekly sweep

The checker and the hook only run when someone edits a skill. Flox changes
without touching the skills, so a weekly job looks for that side too
(`.github/workflows/skills-sweep.yml`, AI-1436). Every Monday at 08:00 UTC
it:

1. lists the PRs merged in the last 7 days in the repos in
   `.github/skills-sweep/repos.txt`: flox/flox, flox/docs,
   flox/install-flox-action and agent-stacks/agent-pkgs
2. asks Claude which of them make a skill line wrong
   (prompt: `.github/skills-sweep/prompt.md`)
3. runs `check.py` against the latest stable flox
4. posts one message to the Slack channel behind the
   `SKILLS_DRIFT_SLACK_WEBHOOK` secret. A quiet week says "nothing to update"
   with the counts checked.

PR text is untrusted, since flox/flox takes outside PRs. Claude gets Read,
Grep and Glob only, scoped to the workspace, and answers in a fixed JSON
shape. `.github/skills-sweep/validate.sh` checks that answer and filters each
reason to plain words before it leaves the judge job, and again before
posting. The reason goes to Slack as plain text. The workflow's header
comment lists the rules.

**Run it by hand.** Actions > skills-sweep > Run workflow. `days` sets the
look-back (1 to 31). Turn `post_to_slack` off to print the message in the
log without posting it.

**Add a repo.** Add `owner/repo` to `.github/skills-sweep/repos.txt`. A public
repo needs nothing else. A private one (floxhub, agent-stacks-cli) needs a
token that can read it: add it as a secret and pass it as `GH_TOKEN` in the
gather step in place of `github.token`. The judge never sees that token.
