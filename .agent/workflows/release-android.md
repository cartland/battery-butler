---
description: Release the Android app to Play Store internal testing by creating a release tag.
allowed-tools: Bash(*), Read, Glob, Grep
---

# Release Android

Release the Android app to Play Store internal testing by creating a release tag.

> [!CAUTION]
> **Agent Rule:** NEVER create tags or push them without explicit user permission.
> Tags trigger production releases and cannot be easily undone.
> Always confirm the release details and get user approval before proceeding.
>
> **Exception — standing approval:** after mobile-app work is cleanly merged to `main` with
> green sentinels, an internal-track release is pre-approved by the owner (see
> `.agent/AGENTS.md` § Critical Rules 2). Override flags still need explicit confirmation.

## Steps

1. Print the state and the exact command to run next:
   ```bash
   ./scripts/release-android.sh --check              # on main, from a client that can push tags
   ./scripts/release-android.sh --check --dispatch   # from a cloud session, branch or worktree
   ```
2. Run the command it prints, unchanged.
3. Without `--dispatch`, watch the run: `gh run list --workflow=release-android.yml --limit 1`.
   With `--dispatch`, the script waits and exits non-zero unless the upload succeeded.

Override flags, rollback and recovery are covered in `.claude/skills/release-android/SKILL.md`.

## What the Workflow Does

The `release-android.yml` workflow (triggered by `android/*` tags):
1. Checks that the sentinel CI jobs passed on the tagged commit
2. Builds the signed release AAB
3. Uploads it to the Play Store internal testing track

## Notes

- Tags are sequential integers: `android/1`, `android/2`, `android/3`, etc.
- Without `--dispatch`, the script refuses to run with uncommitted changes
- If the commit already has an `android/*` tag, the script warns before creating a duplicate
- Release notes for Play Store are generated separately via `/generate-mobile-release-notes`
