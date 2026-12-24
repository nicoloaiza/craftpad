#!/usr/bin/env bash
# Puts SolidCraft's source in ./solidcraft at the commit this app was last built against.
# Upstream moves fast; to try a newer one, pass a commit or branch: scripts/fetch-solidcraft.sh main
set -euo pipefail
cd "$(dirname "$0")/.."

REV="${1:-$(cat SOLIDCRAFT_REV)}"
if [ -e solidcraft ] && [ ! -d solidcraft/.git ]; then
  echo "solidcraft/ exists but is not a git clone (a downloaded copy?): move or delete it so it can be cloned, or run \"git -C solidcraft init\" and fetch into it" >&2
  exit 1
fi
if [ ! -d solidcraft/.git ]; then
  git clone --filter=blob:none https://github.com/tangency-labs/solidcraft.git solidcraft
fi
if ! git -C solidcraft rev-parse --git-dir >/dev/null 2>&1; then
  echo "solidcraft/.git is not a valid repository" >&2
  exit 1
fi
git -C solidcraft fetch --quiet origin "$REV" 2>/dev/null || git -C solidcraft fetch --quiet origin
git -C solidcraft checkout --quiet "$REV"
echo "solidcraft at $(git -C solidcraft rev-parse --short HEAD)"
