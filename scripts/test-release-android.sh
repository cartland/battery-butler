#!/usr/bin/env bash
# Tests release-android.sh, the runner half of --dispatch, and the hook that guards both.
# Runs offline against a throwaway git remote and a fake `gh`; it cannot release anything.
#
# USAGE: ./scripts/test-release-android.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)" || exit 1
trap 'rm -rf "${WORK:?}"' EXIT
FAILED=0
CASES=0
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export RELEASE_POLL_SECONDS=0 RELEASE_FIND_ATTEMPTS=2 RELEASE_WATCH_ATTEMPTS=3 RETRY_SECONDS=0
unset GITHUB_ACTIONS GITHUB_RUN_ATTEMPT

# --- Fake gh. State lives in $FAKE. A dispatch on main runs the real cut script in a
# --- second clone, exactly as the workflow's `cut` job does.
mkdir -p "$WORK/bin"
cat > "$WORK/bin/gh" <<'GH'
#!/usr/bin/env bash
add_run() { # id title branch conclusion
    jq --argjson id "$1" --arg t "$2" --arg b "$3" --arg c "$4" \
        '.workflow_runs += [{id:$id,display_title:$t,head_branch:$b,event:"workflow_dispatch",status:"completed",conclusion:$c}]' \
        "$FAKE/runs.json" > "$FAKE/runs.tmp" && mv "$FAKE/runs.tmp" "$FAKE/runs.json"
}
case "$*" in
    "repo view"*) echo "example/app" ;;
    *"/check-runs"*) jq -c '.[]' "$FAKE/checks.json" ;;
    *"release-android.yml/runs"*) [ -f "$FAKE/runs-down" ] && exit 1; cat "$FAKE/runs.json" ;;
    *"actions/runs/"*) path="${!#}"; id="${path##*/}"; jq --argjson id "$id" '.workflow_runs[] | select(.id == $id)' "$FAKE/runs.json" ;;
    "workflow run release-android.yml"*)
        echo "$*" >> "$FAKE/dispatches"
        ref="" tag="" sha="" back=""
        while [ $# -gt 0 ]; do
            case "$1" in
                --ref) ref="$2"; shift ;;
                confirm_tag=*) tag="${1#*=}" ;;
                confirm_sha=*) sha="${1#*=}" ;;
                confirm_rollback_from=*) back="${1#*=}" ;;
            esac
            shift
        done
        if [ "$ref" != main ]; then
            add_run 201 "Release $ref" "$ref" "$(cat "$FAKE/release-result")"
            exit 0
        fi
        [ -f "$FAKE/lost" ] && exit 0
        result=failure
        if (cd "$RUNNER" && git fetch -q origin &&
            GITHUB_ACTIONS=true GITHUB_REPOSITORY=example/app CONFIRM_TAG="$tag" CONFIRM_SHA="$sha" \
                CONFIRM_ROLLBACK_FROM="$back" ./scripts/lib/cut-android-release.sh) > "$FAKE/cut.log" 2>&1; then
            result=success
        fi
        add_run 200 "Cut $tag" main "$result"
        ;;
    *) echo "fake gh: unexpected: $*" >&2; exit 1 ;;
esac
GH
chmod +x "$WORK/bin/gh"
export PATH="$WORK/bin:$PATH"

check_run() { printf '{"name":"%s","status":"completed","conclusion":"%s","completed_at":"%s"}' "$1" "$2" "$3"; }
SENTINELS="validation_ios_ui validation_instrumented build_android build_ios_compose build_ios_native build_server"
# set_checks [extra run...]: everything green at 10:00, plus the given runs
set_checks() {
    { for j in ci $SENTINELS; do check_run "$j" success 2026-01-01T10:00:00Z; done
      for extra in "$@"; do printf '%s' "$extra"; done; } | jq -s . > "$FAKE/checks.json"
}

# Fresh remote with android/1 (old) and android/2 (latest), then one unreleased commit.
# The dev clone sits on a feature branch with local edits, like a cloud session.
setup() {
    CASES=$((CASES + 1))
    BASE="$WORK/case-$CASES"
    export FAKE="$BASE/fake" RUNNER="$BASE/runner"
    mkdir -p "$FAKE"
    echo '{"workflow_runs":[{"id":100,"display_title":"Release android/2","head_branch":"android/2","event":"push","status":"completed","conclusion":"success"}]}' > "$FAKE/runs.json"
    echo success > "$FAKE/release-result"; : > "$FAKE/dispatches"
    set_checks
    git init -q --bare -b main "$BASE/remote.git"
    git init -q -b main "$BASE/dev"
    cd "$BASE/dev" || exit 1
    git remote add origin "$BASE/remote.git"
    mkdir -p scripts/lib .github/workflows
    cp "$ROOT/scripts/release-android.sh" scripts/
    cp "$ROOT"/scripts/lib/*android-release.sh scripts/lib/
    cp "$ROOT/.github/workflows/release-android.yml" .github/workflows/
    git add -A; git commit -qm one; git tag android/1; SHA1=$(git rev-parse HEAD)
    git commit -q --allow-empty -m between; MID=$(git rev-parse HEAD)
    git commit -q --allow-empty -m two; git tag android/2; SHA2=$(git rev-parse HEAD)
    git commit -q --allow-empty -m three; SHA3=$(git rev-parse HEAD)
    git push -q origin main --tags
    git clone -q "$BASE/remote.git" "$RUNNER"
    git checkout -q -b feature; git commit -q --allow-empty -m wip; WIP=$(git rev-parse HEAD)
    echo "# local edit" >> scripts/lib/cut-android-release.sh
}
clean_main() { git checkout -q -- . ; git checkout -q main; }
rel() { OUT=$(./scripts/release-android.sh "$@" 2>&1); CODE=$?; }
remote_tag() { git --git-dir="$BASE/remote.git" rev-parse --verify --quiet "refs/tags/$1" || echo none; }
expect() { # name condition...
    local name="$1"; shift
    if "$@"; then echo "  ok   $name"; else
        echo "  FAIL $name"; echo "$OUT" | sed 's/^/       | /'
        [ -f "$FAKE/cut.log" ] && sed 's/^/       cut| /' "$FAKE/cut.log"
        FAILED=1
    fi
}
says() { grep -qF -- "$1" <<< "$OUT"; }
released() { [ "$CODE" -eq 0 ] && [ "$(remote_tag android/3)" = "$1" ]; }
refused() { [ "$CODE" -ne 0 ] && [ "$(remote_tag android/3)" = none ] && says "$1"; }
refused_before_dispatch() { refused "$1" && [ ! -s "$FAKE/dispatches" ]; }

echo "=== Dispatch from a dirty feature branch ==="
setup; rel --check --dispatch
expect "check targets main and prints the full command" says "--confirm-hash $SHA3"
expect "check creates nothing" [ "$(remote_tag android/3)" = none ]
rel --confirm-tag android/3 --confirm-hash "$SHA3" --dispatch
expect "releases the commit on main" released "$SHA3"
expect "starts exactly one release run, on the tag" [ "$(grep -c -- '--ref android/3' "$FAKE/dispatches")" = 1 ]
setup; rel --confirm-tag android/3 --confirm-hash "$SHA3" --dispatch --dry-run
expect "dry run dispatches nothing" [ "$CODE$(cat "$FAKE/dispatches")" = 0 ]

echo "=== Dispatch refuses ==="
setup; rel --confirm-tag android/3 --dispatch
expect "a missing commit" refused_before_dispatch "needs --confirm-hash"
rel --confirm-tag android/9 --confirm-hash "$SHA3" --dispatch
expect "a wrong tag" refused_before_dispatch "does not match computed next tag"
rel --confirm-tag android/3 --confirm-hash "$WIP" --dispatch
expect "a commit that is not on main" refused_before_dispatch "not on origin/main"
rel --confirm-tag android/3 --confirm-hash "$SHA2" --dispatch
expect "the commit already released" refused_before_dispatch "Nothing to release"
rel --confirm-tag android/3 --confirm-hash "$MID" --dispatch
expect "an untagged commit older than the latest release" refused_before_dispatch "looks like a rollback"
rel --confirm-tag android/3 --confirm-hash "$SHA3" --confirm-skipped-jobs "$SHA3" --dispatch
expect "a gate override" refused_before_dispatch "does not carry"
set_checks "$(check_run build_android failure 2026-01-01T11:00:00Z)"
rel --confirm-tag android/3 --confirm-hash "$SHA3" --dispatch
expect "a sentinel that failed after passing" refused_before_dispatch "did not succeed"

echo "=== The runner repeats the gates ==="
cut_direct() {
    OUT=$(cd "$RUNNER" && GITHUB_ACTIONS=true GITHUB_REPOSITORY=example/app \
        CONFIRM_TAG="$1" CONFIRM_SHA="$2" ./scripts/lib/cut-android-release.sh 2>&1)
    CODE=$?
}
setup
cut_direct android/9 "$SHA3"; expect "a stale tag number" refused "does not match computed next tag"
git push -q origin feature; (cd "$RUNNER" && git fetch -q origin)
cut_direct android/3 "$WIP"; expect "a commit off main" refused "not on main"
set_checks "$(check_run build_server failure 2026-01-01T11:00:00Z)"
cut_direct android/3 "$SHA3"; expect "a red sentinel" refused "did not succeed"
set_checks
(cd "$RUNNER" && git push -q origin "$SHA3:refs/tags/android/3" && git fetch -q --tags)
export GITHUB_RUN_ATTEMPT=2
cut_direct android/3 "$SHA3"; expect "a re-run after the tag was cut resumes the release" [ "$CODE" = 0 ]
unset GITHUB_RUN_ATTEMPT

echo "=== Rollback by dispatch ==="
setup; rel --check --dispatch --confirm-hash android/1
expect "check prints the rollback command" says "--confirm-rollback-from $SHA2"
rel --confirm-tag android/3 --confirm-hash "$SHA1" --dispatch
expect "refused without the rollback confirmation" refused_before_dispatch "looks like a rollback"
rel --confirm-tag android/3 --confirm-hash "$SHA1" --confirm-rollback-from "$SHA2" --dispatch
expect "releases the older commit" released "$SHA1"

echo "=== A dispatch that did not ship is never reported as a release ==="
setup; echo failure > "$FAKE/release-result"
rel --confirm-tag android/3 --confirm-hash "$SHA3" --dispatch
expect "failed upload exits non-zero" [ "$CODE" -ne 0 ]
expect "and says so" says "release ended as 'failure'"
setup; touch "$FAKE/lost"; rel --confirm-tag android/3 --confirm-hash "$SHA3" --dispatch
expect "a run that never appears" refused "Do not assume it shipped"
setup; touch "$FAKE/runs-down"; rel --confirm-tag android/3 --confirm-hash "$SHA3" --dispatch
expect "unreadable runs stop it before dispatching" refused_before_dispatch "Nothing was dispatched"

echo "=== Tag push from a terminal ==="
setup; clean_main
set_checks "$(check_run build_android skipped 2026-01-01T11:00:00Z)"
rel --confirm-tag android/3
expect "a later skipped run does not hide a passing one" released "$SHA3"
setup; clean_main
check_run build_android skipped 2026-01-01T11:00:00Z | jq -s . > "$FAKE/checks.json"
rel --confirm-tag android/3
expect "a sentinel that only ever skipped is refused" refused "did not succeed"

echo "=== Agent hook ==="
git checkout -q feature # the hook refuses every push from main
hook() { OUT=$(jq -n --arg c "$1" '{tool_input:{command:$c}}' | "$ROOT/.claude/hooks/git-guardrails.sh" 2>/dev/null); }
denied() { hook "$1"; says '"deny"'; }
allowed() { ! denied "$1"; }
for c in 'git push origin android/83' 'git push origin HEAD:refs/tags/android/83' 'git push --tags' \
    'gh workflow run release-android.yml --ref main -f confirm_tag=android/83' 'gh release create android/83' \
    'gh api -X POST "repos/o/r/actions/workflows/release-android.yml/dispatches" -f ref=main' \
    "gh api repos/o/r/git/refs -f 'ref=refs/tags/android/83' -f sha=abc"; do
    expect "blocks: $c" denied "$c"
done
for c in './scripts/release-android.sh --confirm-tag android/83 --confirm-hash abc --dispatch' \
    'git push -u origin agent/fix-android' 'gh workflow run "Battery Butler CI" --ref main -f ci_mode=release' \
    'gh api repos/o/r/actions/workflows/release-android.yml/runs'; do
    expect "allows: $c" allowed "$c"
done

echo ""
if [ "$FAILED" -ne 0 ]; then echo "=== Release script tests FAILED ==="; exit 1; fi
echo "=== Release script tests passed ==="
