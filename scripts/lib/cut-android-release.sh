#!/usr/bin/env bash
# Runs only inside release-android.yml's `cut` job, on main. Do not run it by hand:
# use ./scripts/release-android.sh --check --dispatch.
#
# Repeats release-android.sh's gates against the confirmed commit, pushes the tag, and
# starts the release run on it.
set -euo pipefail
cd "$(dirname "$0")/../.."

if [ "${GITHUB_ACTIONS:-}" != "true" ]; then
    echo "Error: this only runs in GitHub Actions. Use ./scripts/release-android.sh --check --dispatch"
    exit 1
fi

if ! git merge-base --is-ancestor "$CONFIRM_SHA" origin/main; then
    echo "::error::$CONFIRM_SHA is not on main; refusing to release it."
    exit 1
fi

# "Re-run jobs" after the tag was pushed but the hand-off failed: the tag exists, so the
# next-tag gate would refuse. Resume at the hand-off if that tag is the confirmed commit.
EXISTING=$(git rev-parse --verify --quiet "refs/tags/$CONFIRM_TAG^{commit}" || true)
if [ "${GITHUB_RUN_ATTEMPT:-1}" -gt 1 ] && [ "$EXISTING" = "$CONFIRM_SHA" ]; then
    echo "$CONFIRM_TAG was already cut at $CONFIRM_SHA by an earlier attempt; starting its release."
else
    ARGS=(--confirm-tag "$CONFIRM_TAG" --confirm-hash "$CONFIRM_SHA")
    if [ -n "${CONFIRM_ROLLBACK_FROM:-}" ]; then
        ARGS+=(--confirm-rollback-from "$CONFIRM_ROLLBACK_FROM")
    fi
    ./scripts/release-android.sh "${ARGS[@]}"
fi

for attempt in 1 2 3; do
    if gh workflow run release-android.yml --repo "$GITHUB_REPOSITORY" --ref "$CONFIRM_TAG"; then
        echo "Release run started on $CONFIRM_TAG."
        exit 0
    fi
    echo "Attempt $attempt to start the release run failed."
    sleep "${RETRY_SECONDS:-5}"
done
echo "::error::$CONFIRM_TAG was cut but its release did not start. Re-run this job to try again."
exit 1
