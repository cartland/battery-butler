#!/bin/bash
# Git workflow guardrails for Claude Code agents.
# Blocks dangerous operations and enforces repo conventions.

INPUT=$(cat)
COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // empty')
[ -z "$COMMAND" ] && exit 0

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)"

deny() {
  jq -n --arg reason "$1" '{
    "hookSpecificOutput": {
      "hookEventName": "PreToolUse",
      "permissionDecision": "deny",
      "permissionDecisionReason": $reason
    }
  }'
  exit 0
}

# Strip heredoc bodies first (before quote stripping removes the EOF marker),
# then strip quoted strings to avoid false positives on prose content.
STRIPPED=$(echo "$COMMAND" | sed '/<<.*EOF/,/^EOF/d' | sed -E "s/'[^']*'//g; s/\"[^\"]*\"//g")

# --- 8. Warn on shell control flow (check first, applies to all commands) ---
# Note: && and || are allowed (simple chaining). Only warn on loop/conditional keywords.
if echo "$STRIPPED" | grep -qE '\b(for|while|until|if|do|done|then|fi|elif|else)\b'; then
  echo "WARNING: Shell control flow detected (for/while/if). Prefer separate Bash tool calls." >&2
fi

# --- 7. Block git -C ---
if echo "$STRIPPED" | grep -qE '\bgit\s+-C\b'; then
  deny "BLOCKED: Don't use git -C. Run git from the repository root."
fi

# --- git push checks ---
if echo "$STRIPPED" | grep -qE '\bgit\s+push\b'; then

  # 2. Block push to main
  if echo "$STRIPPED" | grep -qE '\bgit\s+push\b.*\b(main|master)\b'; then
    deny "BLOCKED: Never push directly to main. Create a branch and open a PR."
  fi
  if [ -n "$REPO_ROOT" ]; then
    CURRENT_BRANCH=$(git branch --show-current 2>/dev/null)
    if [ "$CURRENT_BRANCH" = "main" ] || [ "$CURRENT_BRANCH" = "master" ]; then
      deny "BLOCKED: You are on '$CURRENT_BRANCH'. Switch to a feature branch before pushing."
    fi
  fi

  # 3. Block force push to main/master; allow --force-with-lease on feature branches
  if echo "$STRIPPED" | grep -qE '\bgit\s+push\b.*(-f\b|--force\b|--force-with-lease\b)'; then
    if echo "$STRIPPED" | grep -qE '\bgit\s+push\b.*\b(main|master)\b'; then
      deny "BLOCKED: Force push to main/master is never allowed."
    fi
    if echo "$STRIPPED" | grep -qE '\bgit\s+push\b.*--force\b' && ! echo "$STRIPPED" | grep -qF -- '--force-with-lease'; then
      deny "BLOCKED: Use --force-with-lease instead of --force for safety."
    fi
  fi

  # 1. Block push without validation (skip for docs-only changes)
  if [ -n "$REPO_ROOT" ]; then
    MARKER="$REPO_ROOT/.claude/.validation-passed"
    VALIDATED_HASH=$(cat "$MARKER" 2>/dev/null)
    CURRENT_HEAD=$(git rev-parse HEAD 2>/dev/null)
    if [ "$VALIDATED_HASH" != "$CURRENT_HEAD" ]; then
      # Check if all changed files (vs origin/main) are docs-only
      CHANGED_FILES=$(git diff --name-only origin/main...HEAD 2>/dev/null)
      DOCS_ONLY=true
      for f in $CHANGED_FILES; do
        case "$f" in
          .agent/*|CLAUDE.md|GEMINI.md|ANTIGRAVITY.md|AGENTS.md|*.md|.claude/*) ;;
          *) DOCS_ONLY=false; break ;;
        esac
      done
      if [ "$DOCS_ONLY" = "false" ]; then
        if [ ! -f "$MARKER" ]; then
          echo "WARNING: No validation record found. Consider running ./scripts/validate.sh before pushing." >&2
        else
          echo "WARNING: Code changed since last validation. Consider re-running ./scripts/validate.sh." >&2
        fi
      fi
    fi
  fi
fi

# --- 4. Enforce squash merge ---
if echo "$STRIPPED" | grep -qE '\bgh\s+pr\s+merge\b'; then
  if ! echo "$STRIPPED" | grep -qF -- '--squash'; then
    deny "BLOCKED: Always use --squash --delete-branch when merging PRs."
  fi
fi

# --- 5. Block tag creation/modification (only listing allowed) ---
if echo "$STRIPPED" | grep -qE '\bgit\s+tag\b'; then
  if ! echo "$STRIPPED" | grep -qE '\bgit\s+tag\b.*(-l\b|--list\b)'; then
    deny "BLOCKED: Never create or modify tags directly. Use release scripts (/release-android). Use git tag -l to list."
  fi
fi

# --- 5b. Block the other ways to cut a release without release-android.sh's checks ---
RELEASE_HINT="Use ./scripts/release-android.sh --check (add --dispatch from a cloud session)."
if echo "$STRIPPED" | grep -qE '\bgit\s+push\b.*(refs/tags/|--tags\b|--follow-tags\b|--mirror\b|\bandroid/[0-9]+)'; then
  deny "BLOCKED: Never push tags directly. $RELEASE_HINT"
fi
if echo "$STRIPPED" | grep -qE '\bgh\s+(workflow\s+run\b.*release-android|release\s+create\b)'; then
  deny "BLOCKED: Never start a release directly. $RELEASE_HINT"
fi
# API paths are often quoted, so these look at the whole command.
if echo "$COMMAND" | grep -qE '\bgh\s+api\b.*workflows/(release-android\.yml|[0-9]+)/dispatches' ||
  echo "$COMMAND" | grep -qE '\bgh\s+api\b.*git/refs.*refs/tags/'; then
  deny "BLOCKED: Never create tags or start a release through the API. $RELEASE_HINT"
fi

# --- 6. Block destructive git commands ---
if echo "$STRIPPED" | grep -qE '\bgit\s+reset\s+--hard\b'; then
  deny "BLOCKED: git reset --hard discards commits. Use git stash or a backup branch."
fi
if echo "$STRIPPED" | grep -qE '\bgit\s+clean\b.*-[a-zA-Z]*f'; then
  deny "BLOCKED: git clean -f permanently deletes untracked files."
fi
if echo "$STRIPPED" | grep -qE '\bgit\s+(checkout|restore)\s+\.\s*$'; then
  deny "BLOCKED: Discarding all changes is destructive. Use git stash or target specific files."
fi

exit 0
