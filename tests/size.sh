#!/usr/bin/env bash
# Size ratchet for the workflow files. A file may not grow past its budget, and when it
# shrinks the budget must come down with it in the same change, so the limit only tightens.
# Usage: bash tests/size.sh
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)

# Line budgets, relative to the repository root.
declare -A budget=(
  [.github/workflows/version.yml]=595
)

failed=0
for f in "${!budget[@]}"; do
  n=$(wc -l < "$ROOT/$f")
  max=${budget[$f]}
  if [ "$n" -gt "$max" ]; then
    echo "  FAIL $f has $n lines, over its budget of $max. Shrink it: cut comments that repeat the README, or move logic out. Do not raise the budget."
    failed=1
  elif [ "$n" -lt "$max" ]; then
    echo "  FAIL $f has $n lines, under its budget of $max. Lower the budget in tests/size.sh to $n."
    failed=1
  else
    echo "  ok   $f: $n lines"
  fi
done
exit "$failed"
