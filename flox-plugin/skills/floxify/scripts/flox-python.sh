#!/usr/bin/env sh
# Run one of this skill's Python scripts through Flox.
#
# The pinned interpreter lives here so SKILL.md does not have to carry it;
# the tag that attributes the flox call to this skill comes from flox.sh,
# which is the one place it is set for shell callers.
#
# Usage, from SKILL.md:
#   "<skill-dir>/scripts/flox-python.sh" "<skill-dir>/scripts/detect.py" DIR
set -eu

# exec: this is a wrapper, so the child's exit status is the whole result
# and there is nothing to do after it.
exec "$(dirname "$0")/flox.sh" run -p python313 -- python3 "$@"
