#!/usr/bin/env sh
# Run flox with this skill's invocation-source tag, so every call a floxify
# run makes (search, show, init, activate, services, the Nix eval, and the
# scripts flox-python.sh runs) is attributed to the skill. This is the only
# place a shell caller sets the tag; verify.py sets it for its own calls.
#
# It exists for attribution, which is the only way to measure the skill's
# use: before it, about 40% of a run's flox calls carried the tag; with it,
# 99% (328 of 331 across the Nix evals).
#
# Usage, from SKILL.md:
#   "<skill-dir>/scripts/flox.sh" <flox args...>
#
# Named flox.sh, not flox, so it can never shadow the real binary on PATH.
set -eu

# APPEND, never overwrite: a nested context (flox-mcp-server, CI) sets its
# own tag and both should survive.
FLOX_INVOCATION_SOURCE="${FLOX_INVOCATION_SOURCE:+$FLOX_INVOCATION_SOURCE,}agentic.skill.floxify.1-1-0"
export FLOX_INVOCATION_SOURCE

exec flox "$@"
