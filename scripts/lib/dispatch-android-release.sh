# shellcheck shell=bash
# Sourced by release-android.sh for --dispatch. Triggers release-android.yml on main and
# follows both runs it leads to: "Cut android/N" (gates + tag), then the release run on
# the tag. Uses REPO, NEW_TAG, TARGET_COMMIT, CONFIRM_ROLLBACK_FROM and NO_WAIT.
#
# Success is only reported when the release run itself succeeded, because the dispatch
# API accepting a request says nothing about whether anything shipped.

RELEASE_POLL_SECONDS="${RELEASE_POLL_SECONDS:-15}"
RELEASE_FIND_ATTEMPTS="${RELEASE_FIND_ATTEMPTS:-12}"
RELEASE_WATCH_ATTEMPTS="${RELEASE_WATCH_ATTEMPTS:-240}"

release_runs() {
    gh api "repos/${REPO}/actions/workflows/release-android.yml/runs?per_page=30"
}

# find_run <jq filter over one run>: newest matching run created after the dispatch. Run ids
# only increase, so comparing ids avoids depending on this machine's clock.
find_run() {
    local filter="$1" attempt id
    for ((attempt = 0; attempt < RELEASE_FIND_ATTEMPTS; attempt++)); do
        id=$(release_runs 2>/dev/null | jq -r --argjson after "$RUN_WATERMARK" --arg tag "$NEW_TAG" \
            "[.workflow_runs[] | select(.id > \$after) | select($filter) | .id] | max // empty" 2>/dev/null || true)
        if [ -n "$id" ]; then
            echo "$id"
            return 0
        fi
        sleep "$RELEASE_POLL_SECONDS"
    done
    return 1
}

# watch_run <id>: prints the conclusion, or "unknown" if it never completed in time. A failed
# read is retried, never treated as a verdict.
watch_run() {
    local attempt state
    for ((attempt = 0; attempt < RELEASE_WATCH_ATTEMPTS; attempt++)); do
        state=$(gh api "repos/${REPO}/actions/runs/$1" 2>/dev/null |
            jq -r 'select(.status == "completed") | .conclusion // empty' 2>/dev/null || true)
        if [ -n "$state" ]; then
            echo "$state"
            return 0
        fi
        sleep "$RELEASE_POLL_SECONDS"
    done
    echo "unknown"
}

dispatch_android_release() {
    local runs_url="https://github.com/${REPO}/actions/runs"
    local run conclusion
    RUN_WATERMARK=$(release_runs | jq -r '[.workflow_runs[].id] | max // 0') || RUN_WATERMARK=""
    if [ -z "$RUN_WATERMARK" ]; then
        echo -e "${RED}Error: could not read the release workflow's runs. Nothing was dispatched.${RESET}"
        return 1
    fi

    echo ""
    echo "Dispatching the release of $NEW_TAG at $TARGET_COMMIT..."
    local args=(-f "confirm_tag=$NEW_TAG" -f "confirm_sha=$TARGET_COMMIT")
    if [ -n "$CONFIRM_ROLLBACK_FROM" ]; then
        args+=(-f "confirm_rollback_from=$CONFIRM_ROLLBACK_FROM")
    fi
    if ! gh workflow run release-android.yml --repo "$REPO" --ref main "${args[@]}"; then
        echo -e "${RED}Error: the dispatch was refused. Nothing was released.${RESET}"
        return 1
    fi

    if [ "$NO_WAIT" = true ]; then
        echo "Dispatched, not confirmed. Check: https://github.com/${REPO}/actions/workflows/release-android.yml"
        return 0
    fi

    if ! run=$(find_run '.event == "workflow_dispatch" and .display_title == "Cut \($tag)"'); then
        echo -e "${RED}Error: dispatched, but no run appeared. Do not assume it shipped.${RESET}"
        return 1
    fi
    echo "Cutting the tag: $runs_url/$run"
    conclusion=$(watch_run "$run")
    if [ "$conclusion" != "success" ]; then
        echo -e "${RED}Error: cutting $NEW_TAG ended as '$conclusion'. See the run above for the reason.${RESET}"
        return 1
    fi

    if ! run=$(find_run '.head_branch == $tag'); then
        echo -e "${RED}Error: $NEW_TAG was cut, but no release run appeared for it.${RESET}"
        return 1
    fi
    echo "Building and uploading: $runs_url/$run"
    conclusion=$(watch_run "$run")
    if [ "$conclusion" != "success" ]; then
        echo -e "${RED}Error: $NEW_TAG was cut, but its release ended as '$conclusion'.${RESET}"
        echo "The tag is used up. For a temporary failure, re-run that run's failed jobs;"
        echo "otherwise fix the cause on main and release the next number."
        return 1
    fi
    echo -e "${GREEN}=== $NEW_TAG is on the Play Store internal track ===${RESET}"
}
