# CI Configuration

CI modes, path filtering, auto-generated content, and workflow details.

> **Parent doc:** See `AGENTS.md` for workflow rules and `project.md` for architecture.

## CI Mode (Development vs Release)

CI operates in one of two modes, controlled by `.github/ci-mode.txt`:

- **`development`** (default): Only fast checks (spotless, lint, detekt, unit tests, architecture, theme layer, import boundary, test coverage, naming convention) are required on PRs. Slow jobs (instrumented tests, iOS builds, desktop builds, Android build, server build) are skipped on PRs but always run post-merge on `main`. This speeds up the PR cycle during active development.
- **`release`**: All jobs are required on PRs. Use this before cutting a release to ensure full coverage.

**Switching modes:**
```bash
# Switch to release mode
echo "release" > .github/ci-mode.txt
git add .github/ci-mode.txt
git commit -m "chore: Switch CI to release mode"

# Switch back to development mode
echo "development" > .github/ci-mode.txt
git add .github/ci-mode.txt
git commit -m "chore: Switch CI to development mode"
```

**How it works:**
- The `changes` job reads `.github/ci-mode.txt` and outputs `ci_mode`
- Slow jobs have an additional condition: `github.event_name == 'push' || ci_mode != 'development'`
- The `ci` gate job is mode-aware: in dev mode on PRs, it only checks fast job results
- On push to `main`, ALL jobs run regardless of mode (post-merge safety net)
- Issues caught post-merge in dev mode get fixed in follow-up PRs

**Hook behavior by mode:**
- Shell control flow (`for`/`while`/`if`): Always warning (never blocks)
- `--admin` bypass: Warning in development mode, blocked in release mode
- Validation-before-push: Always warning

## Risky-Change Escalation

Development mode's bargain — fast PRs, slow jobs post-merge — has one bad case: **dependency and build-wiring changes**. Those are exactly what break the skipped jobs, and the break only surfaces after merge, where it files a blocking issue and freezes the queue. Every dependency regression on `main` (lifecycle `iosX64` in #1225, exposed in #1425, jib in #1426, KSP in #1428) traced back to one of a small set of files.

So the `changes` job emits a `risky` output, and the six sentinel jobs plus `build_desktop` run when it is true **regardless of CI mode**:

```yaml
if: needs.changes.outputs.code == 'true' &&
    (github.event_name == 'push'
     || needs.changes.outputs.ci_mode != 'development'
     || needs.changes.outputs.risky == 'true')
```

`risky` matches `gradle/libs.versions.toml`, `gradle/**`, `gradlew*`, `**/build.gradle.kts`, `settings.gradle.kts`, `buildSrc/**`, `.github/workflows/**`, `.github/actions/**`, plus `domain/**` and `presentation-model/**`.

**Why the last two are in there.** Kotlin/Native exports those types to Swift as a single designated initializer taking every parameter, and Kotlin default arguments do **not** cross the boundary — so adding a defaulted parameter to a state class or domain model is source-compatible for Kotlin and a compile error for every Swift call site. Swift constructs them directly (`TestData.swift` builds `Device`/`DeviceType`/`BatteryEvent`; the `*ScreenTests` build the screen states). Verified against the generated framework: the ObjC header declares exactly one initializer and SKIE's `DefaultArgumentInterop`, although enabled, generates no defaulted overload for these constructors. This broke twice in one day (2026-07-31) before the filter was widened.

A bespoke buildSrc parser that compared Kotlin constructor parameters against Swift call sites was written and then deleted the same day. It duplicated a check the Swift compiler already performs definitively, and it scanned only `presentation-model` — so a parameter added to `Device` would have sailed past it. **When a compiler already checks something, make it run at the right time rather than reimplementing it.**

Ordinary source-only PRs are unaffected and stay fast. A dependabot PR now gets the full matrix on the PR instead of on `main`.

## What Actually Runs Your Tests

Three separate invocations in `validation_test`, because one does not cover the others:

| Command | Covers |
| --- | --- |
| `./gradlew test` | JVM/Android-plugin projects: `server:*`, `cli`, `compose-app`, `compose-resources`, `e2e-tests`, `detekt-rules`, `android-screenshot-tests` |
| `./gradlew desktopTest jvmTest` | KMP modules — `usecase`, `viewmodel`, `domain`, `data`, `data-network`, `data-local`, `presentation-*`, `ai`, `experimental/*` |
| `./gradlew -p buildSrc test` | `buildSrc` (a separate build) |

**`./gradlew test` schedules no KMP test task at all.** `test` only exists in projects with the JVM/Android plugin; KMP modules expose `desktopTest` or `jvmTest` (they disagree on which). Confirmed with `./gradlew test --dry-run`, which lists neither. Before this was fixed, ~796 tests across 13 modules had never run in CI.

Kotlin/Native test *compilation* is separate again — see below.

## Kotlin/Native Test Compilation

K/N is stricter than the JVM about declaration names: it rejects `,` and `()` inside backticked identifiers. `commonTest` code that compiles for desktop and Android can therefore fail **only** for the iOS targets.

Nothing used to catch this. `validation_compile_tests` runs `compileTestKotlin`, which matches only the exactly-named task and never the target-suffixed KMP variants (`compileTestKotlinIosSimulatorArm64`, …), and the iOS build jobs compile *main* sources. 14 such breakages accumulated undetected before PR #1438.

`build_ios_compose` now runs `./gradlew compileTestKotlinIosSimulatorArm64`. It lives there rather than in a new job because Apple targets need a macOS runner and that one is already warm with the Gradle/KMP cache.

When it fails, use `--continue`: the build is fail-fast, so the first run only reports errors from the first few modules.

## Path Filtering

CI uses `dorny/paths-filter` to skip expensive builds for non-code changes:
- **Docs-only changes** (`*.md`, `.agent/**`): Skip all builds (includes `TODO.md`)
- **Non-code server files** (`server/*.json`, `server/*.md`): Skip all builds
- **Code changes**: Run full build matrix (Android, iOS, Desktop, Server)

## Auto-Generated Content (Diagrams, Screenshots)

**Workflows NEVER push commits to PR branches.** Generated content is updated post-merge on `main` via follow-up PRs.

**How it works:**
1. Code merges to `main` -> `auto-generate.yml` runs
2. Closes stale/conflicting `auto/*` PRs and deletes orphaned `auto/*` branches (Job 1, `scripts/cleanup-stale-auto-prs.sh`)
3. Generates diagrams + analysis (Job 2), screenshots sequentially (Job 3), and iOS snapshots (Job 4)
3. `generateMermaidGraph` embeds `full_system_structure.mmd` into README.md (module dependency graph); `analyzeCode` embeds `code_distribution.mmd` into both README.md and CODE_ANALYSIS.md (sankey chart)
4. Screenshots use `scripts/generate-android-screenshots.sh` to avoid OOM on CI runners
5. Change detection includes `*.mmd`, `*.svg`, `docs/CODE_ANALYSIS.md`, and `README.md` — any of these trigger a follow-up PR
6. Creates follow-up PRs on `auto/update-generated-content`, `auto/update-android-screenshots`, and `auto/update-ios-screenshots`
5. Uses `GITHUB_TOKEN` (not `BOT_PAT`) for PR creation -- loop-proof by design
6. **Inline CI trigger** (PR #928): Each job closes/reopens its PR with `BOT_PAT` immediately after creation, triggering CI within seconds
7. `ci-trigger-auto-prs.yml` remains as a fallback (fires on workflow completion)

**Why inline trigger was needed:** `cancel-in-progress: true` could cancel an auto-generate run after it created a PR but before the workflow completed. Since `ci-trigger-auto-prs.yml` only fires on completion, the PR would sit with no CI checks for ~16 minutes until the next run completed.

## No Scheduled (Cron) Workflows

**Every workflow runs pre-submit (`pull_request`) or post-submit (`push` to `main` / `workflow_run` / tag). None run on a schedule.** `scripts/validate-workflows.sh` fails CI on any workflow that declares `schedule:` or `- cron:`, so this cannot regress silently.

**Why.** Generated content is a pure function of the commit, so the push that changed the code is the only event that can change the output -- a nightly re-derivation of an unchanged commit finds nothing by construction. What a cron did add was a second writer racing the post-merge run for the same `auto/*` branches, and failures at an hour when nobody was watching. Note that the post-merge auto-issue safety net does not cover the automation pipeline (see below), so a cron-only failure was invisible until someone ran `/repo-check` by hand.

**What was removed:**

| Was | Now |
| --- | --- |
| `auto-generate.yml` weekly `0 6 * * 1` "catch any drift" | Nothing. The `push` to `main` trigger already covers it. |
| `cleanup-stale-auto-prs.yml`, daily `0 0 * * *` | Job 1 of `auto-generate.yml`, running the same logic from `scripts/cleanup-stale-auto-prs.sh`. |

Cleanup runs *before* the generation jobs so a PR about to be closed never gets CI triggered on it by `ci-trigger-auto-prs.yml`, which fires on this workflow's completion. The generation jobs declare `if: always()` so janitorial failure cannot block regenerating content.

`.github/dependabot.yml` still has a `schedule:` — that is Dependabot's own config, not an Actions workflow, and the validator only reads `.github/workflows/`.

## Validating Workflows Themselves (`validation_workflows`)

`auto-generate.yml` triggers only on push to `main`; `release-android.yml` only on a tag. **Neither is exercised by any PR**, so a mistake in one used to surface only after merge. `validation_workflows` runs `scripts/validate-workflows.sh` on PRs touching `.github/workflows/**`, `.github/actions/**` or `scripts/**`, checking:

1. No `schedule:` / `- cron:` trigger (see above).
2. Every `./scripts/*.sh` a workflow invokes exists and is executable — catches a script renamed or `chmod -x`'d in the same PR.
3. Every workflow parses as YAML (ruby, falling back to python-yaml, skipped if neither is present).

Dependency-free on purpose: it is plain `grep` plus file tests, so it cannot be the thing that breaks.

## CI Concurrency on Main (PR #856)

Push-to-main CI runs use SHA-based concurrency groups so rapid merges don't cancel each other. PR runs still cancel stale runs on the same branch. This ensures every main commit gets a complete CI result.

## Release Build Verification (PR #857)

`release-build-on-green.yml` builds a signed release AAB after every green CI on main. This proves the release pipeline (signing, bundling, Gradle config) works without deploying. Uses `VERSION_CODE=1` (must be >= 1 for Android Gradle Plugin). Artifacts uploaded for 30 days. Skips docs-only changes.

## Pre-Release CI Gate (PRs #854, #1197, #1200)

`release-android.yml`'s `verify-ci` job AND the local `scripts/release-android.sh` both check that CI passed on the target commit before allowing a release. They use the **sentinel-set** pattern — observed-job-outcomes is the only correct ground truth, because the `ci` aggregator alone can be a false-green.

**Why the aggregator was insufficient (the false-green path)**: A successful `ci` aggregator means nothing when:
- The commit was docs-only / config-only and dorny/paths-filter skipped every real `validation_*` and `build_*` job (`ci` aggregates skipped+skipped+... = success).
- The commit's CI ran in `development` mode on a `workflow_dispatch` / `pull_request` event — slow jobs skip via `ci.yml`'s `github.event_name == 'push' || ci_mode != 'development'` condition.

Both let a tag pass the old gate even though the commit was never validated.

**The fix (sentinel-set check)**: Both gates now require every job in this set to have a completed `success` conclusion on the target commit:

```
validation_ios_ui
validation_instrumented
build_android
build_ios_compose
build_ios_native
build_server
```

If any sentinel is not `success`, the gate refuses. This catches path-filter skip AND dev-mode skip AND any future skip condition without modeling them explicitly. Both gates use the same set — if you want to add or remove a job, update **both files together** to keep them in sync.

**Bonus jq fix**: The original `[.check_runs[] | select(.name == "ci")] | last | .conclusion` was buggy for re-runs. GitHub's `check_runs` API returns runs in DESCENDING `started_at`, so `| last` picked the OLDEST run (often a path-filtered skipped run, on commits that had both a skipped push + a real workflow_dispatch rerun). New pattern is in both files:

```jq
[.[] | select(.name == $job) | select(.status == "completed")]
    | sort_by(.completed_at)
    | (map(select(.conclusion == "skipped" | not)) | last) // last
    | .conclusion // "no_completed_run"
```

**Local `--check` mode is the canonical entry point** (PR #1200). It prints the per-sentinel-job conclusion plus a copy-paste-ready next command:

```bash
./scripts/release-android.sh --check
```

**Cloud sessions cannot push tags**, so they release with `--dispatch`: `release-android.yml` run on `main` has a `cut` job that repeats the script's gates, pushes the tag, and dispatches the workflow again on that tag. Start with `./scripts/release-android.sh --check --dispatch`. `scripts/test-release-android.sh` covers both halves offline and runs in `validation_workflows`.

**Path-filter / dev-mode recovery**. If sentinels are skipped on the commit you want to release, ensure `.github/ci-mode.txt = release` on main, then dispatch CI manually. **You must pass `-f ci_mode=release`**: the `ci_mode` workflow_dispatch input defaults to `development` and *overrides* the committed `ci-mode.txt`, so a bare dispatch silently skips every build/instrumented/iOS sentinel (they show `skipped`, the run still concludes `success`).

```bash
gh workflow run "Battery Butler CI" --ref main -f ci_mode=release
# Watch progress; full release-mode suite takes ~25 min for validation_ios_ui alone
gh run list --workflow "Battery Butler CI" --event workflow_dispatch --limit 1 \
  --json conclusion,status,databaseId,headSha
```

The dispatched run's check_runs appear on the commit. Once all sentinels are `success`, re-run `--check` and the gate will pass. Verified end-to-end on android/30 (`f50cc0d`, dispatched run `25773057059`) and android/31 (`c7419d5`, dispatched run `25859603708`).

**SHA-typed emergency overrides** (PR #1200) — both require a value from `--check` output, so accidental usage is hard:

- `--confirm-skipped-jobs <target-sha>` — release with sentinels not `success` (use only when build is independently validated)
- `--confirm-rollback-from <latest-tag-sha>` — required when target commit is on an older tag
- `--confirm-hash <target-sha>` — release a non-HEAD commit

**After release, flip CI back to development** in a second small PR. Leaving CI in release mode makes every PR run validation_ios_ui (~25 min) which slows the dev loop.

## GitHub CLI Workflow Scope

Merging PRs that modify `.github/workflows/` files requires the `workflow` OAuth scope. If `gh pr merge` fails with "base branch policy prohibits the merge" and the PR touches workflow files, run `gh auth refresh -s workflow` to add the scope (requires browser-based device code flow).

## Concurrency Group Gotcha

CI uses concurrency groups to prevent parallel runs on the same branch. If a `workflow_dispatch` run starts while a `pull_request` run is in-flight, the `pull_request` run gets cancelled. The `ci` gate treats `cancelled` as failure. **PR status checks only track `pull_request`-event runs**, so a successful `workflow_dispatch` run won't clear the red status. Fix: push a new commit to the PR branch to trigger a fresh `pull_request` CI run, or use `gh run rerun <run-id>` on the original `pull_request`-triggered run (not `gh workflow run`).

## iOS Simulator Selection (Never Hardcode a Model)

`scripts/test-ios.sh` and `scripts/record-ios-snapshots.sh` both pinned `DEVICE_NAME="iPhone 16"`. GitHub's macos runner image moved to iOS 26.x, which ships iPhone 17 / 17 Pro / Air / 16e and **no plain iPhone 16** -- so the `ios-snapshots` job in `auto-generate.yml` failed on *every* run from roughly 2026-08 with:

```
ERROR: No 'iPhone 16' simulator found in any available iOS runtime.
```

It went unnoticed for weeks because the automation pipeline filed no issues until PR #1485. Note this never broke a merge gate: `validation_ios_ui` builds with `-destination 'generic/platform=iOS Simulator'` and never runs the snapshot comparisons, so only regeneration was affected.

Both scripts now source `scripts/lib/resolve-ios-simulator.sh` and call `resolve_ios_simulator`, which sets `IOS_DEVICE_NAME` and `IOS_RUNTIME_VERSION`.

- **Ordered preference, not "newest available"**: `iPhone 17`, then `16`, then `15`, so the chosen device only moves when someone edits the list. The older entries keep local machines on older Xcode working.
- **Exact name match**: `iPhone 17` must not select `iPhone 17 Pro`.
- **Newest runtime for the chosen device**: `simctl` lists runtimes ascending, so the last match wins.
- **Override**: `IOS_SIMULATOR_DEVICE="iPhone Air" ./scripts/test-ios.sh`.

**The simulator model does not set snapshot image size.** Every `assertSnapshot` in `iosAppSwiftUITests` passes `layout: .device(config: .iPhone13Pro)`, so the rendered dimensions come from the test and are independent of the device running it. PR #1486 predicted the first green run would regenerate every reference at "iPhone 17 dimensions"; it did not, and could not. The first green `ios-snapshots` run (2026-09-27, after ~7 weeks of failures) produced **no** `auto/update-ios-screenshots` PR, because nothing changed.

What the runtime *can* still affect is rendering -- fonts and system chrome differ across iOS versions -- which is why the device is chosen from an ordered list rather than drifting onto whatever is newest.

## iOS CI — Xcode Version Pinning

iOS CI jobs (`validation_ios_ui`, `build_ios_compose`, `build_ios_native`, `ios-snapshots` in auto-generate) use `maxim-lobanov/setup-xcode@v1` to select an Xcode version.

**Key constraint:** The pinned Xcode version's SDK must have a matching simulator runtime installed on the runner. As of March 2026, `macos-latest` (macos-15-arm64) has:
- **Installed Xcodes:** 16.0–16.4, 26.0.1–26.3
- **Simulator runtimes:** iOS 18.5, 18.6, 26.0, 26.1, 26.2 (no 18.0–18.4)
- **Default:** Xcode 16.4; `latest-stable` resolves to Xcode 26.3

**Xcode 16.2 fails** because it bundles iOS 18.2 SDK but no 18.2 simulator runtime is installed. The fix (PR #965) was to pin to `26.3` which matches the `latest-stable` resolution.

**When updating the pin:** Check the [runner-images readme](https://github.com/actions/runner-images/blob/main/images/macos/macos-15-Readme.md) for available Xcode versions and simulator runtimes. All 4 pin sites must be updated together (3 in `ci.yml`, 1 in `auto-generate.yml`).

## Dependabot PRs

Dependabot is configured (`.github/dependabot.yml`) for weekly updates.

**Merge criteria:**
- Simple updates (patch/minor versions with passing CI) -> merge
- Needs rebase -> use `@dependabot rebase` comment, then merge if CI passes
- Breaking changes -> close PR (large version jumps, CI compilation errors, critical infrastructure changes)
- PRs that modify `.github/workflows/` files cannot be merged via CLI (GitHub security restriction) -> manual merge via web UI

**Ignored dependencies** (`.github/dependabot.yml` → `ignore:`):
- `com.google.cloud.tools:jib-gradle-plugin` — pinned to 3.4.1. Jib 3.5.x bytecode calls a `putArchiveEntry(TarArchiveEntry)` overload that commons-compress no longer provides. PR #1133 bumped past this and broke `build_server` on main; reverted in PR #1146 and added to the ignore list. See `build.gradle.kts` for the resolution-strategy forces and the upstream issue [jib#4235](https://github.com/GoogleContainerTools/jib/issues/4235). **Do not try to unpin this on the "commons-compress is new enough now" theory — it was tested on 2026-07-31 and is wrong.** jib 3.5.4 *calls* `putArchiveEntry(TarArchiveEntry)`, an overload commons-compress dropped, so `:server:app:jibBuildTar` dies with `NoSuchMethodError` on that exact signature against commons-compress **1.25.0, 1.27.1 and 1.28.0** alike — with all four sites (the `classpath()`, both `force()` blocks, and `libs.versions.toml`) changed together each time. The direction of the constraint recorded earlier was backwards: jib 3.5.x does not *require* newer commons-compress, it requires an overload newer versions removed. **jib 3.4.1 + commons-compress 1.28.0 is the combination that works.** Separately, a version-catalog-only bump is silently overridden by those forces, which is why PR #1426 could never have worked either.
- `org.jetbrains.androidx.lifecycle:*` — pinned to `2.10.0-beta01` (`androidx-lifecycle-alpha` in `libs.versions.toml`). **2.11.0-beta01 dropped the `iosX64` target**, so every lifecycle artifact failed K/N resolution (`Couldn't resolve dependency … Unresolved platforms: [iosX64]`), breaking `build_ios_compose` / `build_ios_native` / `validation_ios_ui`. PR #1225 bumped it and broke `main` (commit `a9924c4`); reverted in PR #1239. **It passed PR CI because dev-mode skips iOS jobs on PRs — the break only surfaced post-merge.** Lesson: KMP/Compose dependency bumps with iOS/native targets must be validated in release-mode CI (or locally via `xcodebuild`/an iOS build) before merge; dev-mode PR CI cannot see iOS breaks.
- `org.jetbrains.kotlin:*` — ignored for versions `>= 2.3.10` (kotlin compiler/plugin artifacts only; the `kotlinx-*` group is left free to update). SKIE 0.10.9 does not support Kotlin 2.4.0 — `validation_compile_tests` fails with `Error: SKIE 0.10.9 does not support Kotlin 2.4.0. Supported versions are: [..., 2.3.0].` Dependabot PR #1222 (kotlin group → 2.4.0) closed; ignore added in PR #1243. Remove when a SKIE release supports the target Kotlin — see TODO `bb-k4sk`.
- `io.grpc:*` (>= 1.79.0) — generated gRPC stubs call codegen APIs removed in gRPC 1.79 (`BlockingClientCall`, `blockingV2*Call`), producing 5 compile errors in `server/app`. Dependabot PR #1223 (grpc group → grpcJava 1.81 / wire 6.4) closed; ignore added in PR #1243. Remove after regenerating protos with a matching codegen plugin — see TODO `bb-gr79`. **Wire is no longer pinned with it:** Wire was only ever collateral from #1223 bumping both at once. Wire generates its own client (`wire-grpc-client`, used by `data-network` + `e2e-tests`) and never touches those stubs, so it was unpinned on its own in PR #1414 and its ignore removed in PR #1423.
- `org.jetbrains.exposed:*` (>= 1.0.0) — Exposed 1.x relocated its packages, so `org.jetbrains.exposed.sql.javatime.timestamp` stops resolving and every downstream `.toKotlinInstant()` fails on receiver type. Dependabot PR #1425 (0.50.1 → 1.3.1) closed; ignore added in PR #1430. The 0.x line is deliberately left free — 0.61.0 merged cleanly in PR #1434. Remove after migrating the server repository layer — see TODO `bb-exposed-1x`.
- `com.google.devtools.ksp` (>= 2.3.0, both artifact and plugin-marker form) — KSP is versioned `<kotlin-version>-<ksp-version>` and must track Kotlin, which the SKIE pin caps at 2.3.0. Dependabot PR #1428 (2.2.20-2.0.4 → 2.3.10) failed at **configuration time** with "Could not find the Android Gradle Plugin (AGP) extension"; closed, ignore added in PR #1430. Compound-version bumps within the pin are fine — 2.2.21-2.0.5 merged in PR #1432. Remove together with the Kotlin/SKIE upgrade — see TODO `bb-ksp-kotlin-lockstep`.

- `io.nlopez.compose.rules:detekt` (>= 0.6.0) — 0.6.x bundles a config schema declaring every Compose rule with only `active:` and no per-rule properties, so `config.validation: true` rejects our `CompositionLocalAllowlist.allowedCompositionLocals` list and detekt fails in 28 modules (including ones with no Compose code). The rule still *reads* the property; only validation objects. `config.excludes` does not suppress it. Dependabot PR #1442 closed. 0.5.x is untested and deliberately left free — see TODO `bb-compose-rules-schema`.

**Caveat: the ignore list is not reliable on its own.** Both jib and Wire were proposed by Dependabot on 2026-07-30 *despite* already being ignored in both artifact and plugin-marker form. Treat these entries as a speed bump, not a guarantee — and a bump appearing for something "ignored" is **not** evidence the pin was lifted.

### Verifying a dependabot bump locally

A green PR check on a dependabot PR proves very little. In development mode, PR CI **skips 7 jobs**: `validation_ios_ui`, `validation_instrumented`, `build_android`, `build_ios_compose`, `build_ios_native`, `build_desktop`, `build_server`. Every dependency break found on 2026-07-30/31 (#1425 exposed, #1426 jib, #1428 ksp) was invisible to PR CI and showed up only in a skipped job.

Run the gate that actually covers the bump:

```bash
./gradlew :server:app:build :server:app:jibBuildTar   # build_server
./gradlew :compose-app:assembleDebug :experimental:compose-app:assembleDebug   # build_android
./gradlew :compose-app:packageDistributionForCurrentOS                          # build_desktop
./gradlew :ios-swift-di:compileKotlinIosSimulatorArm64 \
          :compose-app:compileKotlinIosSimulatorArm64                           # iOS KSP + compile
./gradlew -p buildSrc test                                                      # buildSrc (separate build)
```

**A "BUILD SUCCESSFUL" is not proof the bump was exercised.** Two traps, both hit on 2026-07-31:

1. **UP-TO-DATE masking.** After one build has run, a second invocation reports `kspDebugKotlinAndroid UP-TO-DATE` and passes in seconds without compiling anything. Use `--rerun-tasks` and confirm the summary reads `N actionable tasks: N executed` with no `up-to-date` count.
2. **Truncated logs.** Piping Gradle through `| tail -N` truncates the *saved log*, so a full build can look like it only ran a handful of tasks. Redirect the full output to a file and grep that.

Confirm the new version was actually **resolved**, not silently ignored, by checking the Gradle cache:

```bash
ls ~/.gradle/caches/modules-2/files-2.1/<group>/<artifact>
```

Finally, when a bump *does* fail, prove the failure is **caused by the bump** rather than pre-existing: revert only that one version on the same checkout and re-run the identical command. This is how #1428 was confirmed as a real break, and how the Kotlin/Native test-name failures (`bb-knt-testnames`) and the buildSrc JUnit launcher failure (PR #1436) were each cleared as pre-existing.

**A pin on a version-catalog key that also backs a PLUGIN needs a bare-id entry.** Dependabot names a Gradle plugin by its bare id — `com.squareup.wire`, `io.ktor.plugin`, `com.google.devtools.ksp` — with **no colon**. A colon-anchored glob like `com.squareup.wire:*` matches the library artifacts and silently misses the plugin. Because the catalog's single version key backs both, the unignored plugin drags the key up anyway and the pin does nothing.

Observed 2026-09-29: PR #1502 proposed wire 6.4.7 → 7.0.4 with `com.squareup.wire:* >= 7.0.0` already in place. Its three updates were `com.squareup.wire:wire-runtime`, `com.squareup.wire:wire-grpc-client` and the bare `com.squareup.wire`; the first two were ignored, the third was not. Fixed in PR #1509 (wire) and PR #1515 (ktor, same hole, caught before it bit).

Two traps worth naming, because both produced a confidently wrong conclusion in that session:

- **A bump *below* the floor proves nothing.** #1496 delivering wire 6.4.5 → 6.4.7 was cited as evidence the `>= 7.0.0` pin worked. It was not: 6.4.7 is under the floor and would have landed with or without the pin. Only a bump that *should* be blocked tests a pin.
- **Check the whole `[plugins]` block, not a line range.** "ktor is library-only" was asserted from a `sed` window that started below `ktor = { id = "io.ktor.plugin" }`. Use `sed -n '/^\[plugins\]/,$p' gradle/libs.versions.toml | grep -oE 'id = "[^"]+"'` and cross-reference every pin.

**General rule for pinned dependencies**: if `build.gradle.kts` or `libs.versions.toml` has a `// Pinned to X` / `// Do not bump` comment, also add that dep to the dependabot ignore list — otherwise dependabot will propose the bump weekly and a slip-through is only a matter of time (especially in dev-mode CI where slow jobs are skipped on PRs).

## Release Preflight: A Green Aggregator Can Be Empty

Hit while cutting `android/71` (2026-09-29).

**A config-only commit produces a trivially green aggregator.** If a commit touches nothing in the `code` path filter (e.g. only `.github/dependabot.yml` or `TODO.md`), every real job is skipped and the `ci` aggregator still concludes `success` — over an empty set. `gh run view <id> --json conclusion` says `success` and means nothing was built or tested. Only the per-sentinel breakdown from `--check` shows it.

A skipped run finishing *after* a full run used to mask its green sentinels too (`android/72`). Both gates now ignore a skipped run when one that executed exists; a later failure still counts.

**The remedy is not an override flag**: dispatch a release-mode run so real results exist and are newest, then re-check.

```bash
gh workflow run "Battery Butler CI" --ref main -f ci_mode=release
# wait for it, verify its conclusion directly, then:
./scripts/release-android.sh --check
```

`workflow_dispatch` forces `code=true` in the `changes` job (see the `code:` output), so every sentinel runs regardless of the diff. **Do not reach for `--confirm-skipped-jobs`** — `AGENTS.md` requires the user to confirm that flag by name, and having personally verified the timestamps is exactly the reasoning that rule exists to distrust.

Budget for it: these runs queue behind every open dependabot PR's CI, and the macOS jobs serialize. An hour of queue is normal when several bot PRs land at once.

## CI Debugging

- `ci-trigger-auto-prs.yml` fires on ANY `auto-generate.yml` completion (not just success) — individual jobs may succeed independently.
- CI gate checks both `failure` AND `cancelled` statuses — timed-out jobs properly fail CI.
- Path filter negation patterns (`!pattern`) don't work as exclusions in `dorny/paths-filter` — they match everything that ISN'T the pattern. Use explicit subdirectory patterns instead (e.g., `server/app/**` not `server/**` with `!server/*.md`).
- **`./scripts/validate.sh` can hang for an hour+ with zero output on `:server:app:jibBuildTar`** (observed 2026-07-06) — likely a stuck container-registry network call, unrelated to whether your change actually touches the server. If you piped its output through `tail -N` in the background, `tail` (without `-f`) buffers everything and shows nothing until the whole script exits, which can make a genuinely hung process look like it's merely slow with no visibility. Check for real progress with `ps aux | grep -i gradle` (a `jibBuildTar` gradlew invocation sitting for a long time with no CPU movement is the tell) before assuming it's just slow. For a change scoped to specific modules, prefer running the individual checks (`spotlessCheck`, `detekt`, `checkArchitecture`, `checkImportBoundary`, `checkNamingConventions`, `checkTestCoverage`, `checkThemeLayer`, `checkHardcodedStrings`, `checkDataStoreSingleton`, `checkPreviewTime`, plus targeted `:module:jvmTest`/`desktopTest`) directly rather than the full `validate.sh`, which also builds every app target (Android, Desktop, Server, Jib container, iOS) regardless of what your diff touches.

## CI Warning Audit

`.github/annotation-ignores.txt` is an allowlist for the `/review-annotations` skill. One `grep -F` substring per line, `#` for comments. Each ignore entry should have a comment explaining the reason and (when applicable) a tracking link. Pre-populated with:

- `expect/actual classes ... are in Beta` — KT-61573 will resolve
- `org.jetbrains.kotlin.multiplatform plugin deprecated compatibility with Android Gradle plugin` — KMP-AGP separation work
- `Deprecated Gradle features were used in this build` — Gradle 9 umbrella warning
- `LocalClipboardManager` — intentionally suppressed at the call site in PR #1105

Run `/review-annotations` periodically (per release branch is typical) to audit new warnings against this list.

## Draining a Backlog of PRs

When >5 PRs queue up on auto-merge and `validation_ios_ui` (16.5 min) is the bottleneck, the supported recipe is to **temporarily flip `.github/ci-mode.txt` from `release` to `development`** in its own one-line PR. The aggregator at `ci.yml:530` skips slow jobs on PRs in development mode (push-to-main still runs the full suite, so this is *not* a relaxation of what hits main — only of what gates a PR before merge). Open a follow-up PR to flip back to `release` once the queue is drained.

For PRs that share files (e.g. `strings.xml`, list-screen content): disable auto-merge on the cluster duplicates via the GraphQL `disablePullRequestAutoMerge` mutation (the local `gh pr merge --disable-auto` is blocked by `.claude/hooks/git-guardrails.sh`), let the leader merge, then rebase the duplicates and re-enable. This prevents cascading rebases. Recipe details: see `workflow_pr_drain_strategy.md` in agent memory.

## Post-Merge Auto-Issue Safety Net

`ci-post-merge-issue.yml` listens for every `Battery Butler CI` run that completes on a push to `main`:

- **On failure**: lists failing jobs via the Actions API and, for each, either opens an issue titled `CI failure on main: <job-name>` (labels: `ci-failure`, `blocking`) or comments on the existing open issue with that exact title. One issue per failing job, deduped by title.
- **On success**: closes every open `ci-failure` issue with a "resolved on green" comment.

This is what makes development-mode CI safe as the steady state: PRs only run fast checks, slow checks run post-merge on `main`, and any post-merge regression surfaces as a tracked issue instead of silent red.

**Two modes, two labels.** `ci-post-merge-issue.yml` watches `Battery Butler CI`, `Auto-Generate Content` and `CI for Auto PRs`, and handles them differently:

| | Battery Butler CI | Automation pipeline |
| --- | --- | --- |
| Job | `file-or-resolve` | `automation-pipeline` |
| Label | `ci-failure` + `blocking` | `automation-failure`, **never** `blocking` |
| Title | `CI failure on main: <job>` | `Automation failure on main: <job>` |
| Warns on PRs | Yes, via `report_blocking_issues` (never blocks) | No |
| Sentinel check before closing | Yes | Skipped (those are Battery Butler CI job names) |

Both share `scripts/file-ci-failure-issue.sh`; the automation job passes `ISSUE_LABEL`, `BLOCKING=false`, `TITLE_PREFIX` and `CHECK_SENTINELS=false`. The defaults reproduce the original blocking behaviour exactly, so the primary safety net is unchanged.

**The two modes must never share a label.** The success path closes *every* open issue carrying `$ISSUE_LABEL`, so if the automation pipeline filed under `ci-failure`, one green auto-generate run would close real CI failures and silently disarm the net.

**Why automation failures are not blocking**: these workflows produce generated content and housekeeping PRs -- nothing they do ships. Freezing every merge in the repo over a screenshot job or a branch deletion would be worse than the silence it replaces. They get an issue for visibility and nothing more.

*Previously*: the trigger gated on `workflow_run.name == "Battery Butler CI"` only, so automation-pipeline failures filed nothing no matter how often they happened and surfaced only via a manual `/repo-check`. (Observed 2026-06-08: recurring `CI for Auto PRs` → `trigger-ci` "Bad credentials" failures from the expired BOT_PAT, bb-16u1, were invisible to this net.)

**Verified working (2026-06-08)**: open / comment-dedup / close-on-green have all fired correctly in production history. Concrete examples — open: #1216–1218; comment-dedup: #1180 (3× "Job failed again." on the same `ci` issue instead of duplicates); auto-close-on-green: #1199/#1198/#1192/#1184/#1168/#1164/#1140/#1139. Note the most *recent* closures (the 05-16 batch) were closed *manually* by the developer who fixed `main`, ahead of the auto-close — that's expected, not a regression.

**Companion report**: `report_blocking_issues` in `ci.yml` runs on every PR and, if any open `ci-failure` issue carries the `blocking` label, adds a "main is red" warning to the check and lists the issues in the run summary. It always passes — see "Why the report never gates" below.

### Why the report never gates

Until 2026-11-07 this job *failed* every PR while a blocking issue was open, so new work could not pile onto a broken `main`. That trapped itself: auto-close needs a green push-to-main run, a push needs a merge, and the gate stopped every merge — the fix included. Issue #1429 (2026-07-30) had to be closed by hand. A `ci-fix` label was added as an escape hatch (#1440), but it was never created in the repo, and the next time it was needed (#1529/#1530, 2026-11-07) an agent was refused permission to create or apply it — labelling a PR so that it skips a check looks exactly like bypassing CI, to a permission system and to a reviewer.

So the job now reports instead of gating. The information is unchanged — a warning on every PR's checks, the issue list in the run summary, the issues themselves — and the decision moves to a person reading the PR. The rule is unchanged too: **fixing `main` is priority zero**, and nothing unrelated merges onto a red `main` without saying so in its PR. The report just can't stop the repair.

A red `main` still resolves the same two ways:

1. **Fix forward.** A normal PR off `origin/main`; the next green push-to-main run auto-closes the issues.
2. **Dispatch a release-mode run on `main`** when the failure was transient. `ci-post-merge-issue.yml` accepts `workflow_run.event == 'workflow_dispatch'` as a resolution path:
   ```bash
   gh workflow run "Battery Butler CI" --ref main -f ci_mode=release
   ```

**`-f ci_mode=release` is required**, and `file-ci-failure-issue.sh` enforces it: auto-close now requires **every sentinel job to be `success`**, not merely "some non-gate job passed". A bare dispatch defaults to development mode, skips all six sentinels, and still concludes `success` — without the sentinel check that would silently close a real regression. On ordinary push runs the sentinels always run, so this is a no-op for the normal path.

**Companion ritual**: run `/check-ci-issues` at session start, before picking up new feature work. The skill at `.claude/skills/check-ci-issues/SKILL.md` documents the triage flow. The fix is a normal PR off `origin/main`; the next green push-to-main auto-closes the issue.

**Implementation**: `scripts/file-ci-failure-issue.sh` (called by the workflow). Labels are created on demand the first time a failure occurs.

**Former limitation — docs-only success false-close (NOW FIXED, bb-2r4g)**: if a code-level failure files an issue and the next push to `main` is a docs/auto-generate-only commit, that commit's CI returns `ci: success` because the path filter skips every real job — so the success path would close the issue even though the code break still lives in `main`. Originally observed between PR #1133 (jib bump break, filed #1144/#1145) and PR #1143 (docs-only epic close, success). **This is now guarded**: `scripts/file-ci-failure-issue.sh` computes `real_success_count` (jobs that succeeded excluding the control-flow gates `changes`, `ci`, `validation_no_blocking_issues`) and `exit 0`s without closing anything when it's `0` — i.e. a path-filtered run where every real job was SKIPPED no longer auto-closes a real-failure issue. Verified in the script source 2026-06-08.
