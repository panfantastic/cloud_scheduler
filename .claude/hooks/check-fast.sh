#!/bin/sh
# Stop hook: sends Claude back to work while `mix check.fast` fails.
# Exit code 2 blocks the stop, and stderr tells Claude why.
cd "$CLAUDE_PROJECT_DIR" || exit 1

if ! output=$(mix check.fast 2>&1); then
  echo "mix check.fast failed. Fix the cause without skipping or loosening a test." >&2
  echo "$output" | tail -n 100 >&2
  exit 2
fi
