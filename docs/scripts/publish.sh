#!/bin/bash
# =============================================================================
# AGENTGROW BLOG PUBLISH SCRIPT
# Run after creating/editing a post. Rebuilds indexes, commits, pushes.
# Usage: ./docs/scripts/publish.sh "Commit message"
# =============================================================================
#
# STEP 1 rebuilds docs/posts-data.json and docs/sitemap.xml from the HTML
# files in docs/posts/ (the source of truth). Never hand-edit those two
# files — they will be clobbered. Edit docs/posts/<slug>.html + run this.
# =============================================================================

set -euo pipefail
REPO_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$REPO_DIR"

# ─── Held drafts (publish hold, #130) ────────────────────────────────────────
# With the publish hold on, a gate-passed post waits UNTRACKED in this tree for
# owner approval. `git add -A` below would ship it, and regenerate_indexes.py
# would list it in the indexes/sitemap/rss, so every held draft and its images
# are moved aside for this run and restored on exit — whoever calls publish.sh.
# publish-approved-blog.py names the one approved slug in PUBLISH_APPROVED_SLUG.
# No held-approvals dir (any clone but the agent's) = no-op. Paths are from the
# git top-level (this script may be reached through the docs/scripts symlink).
HELD_DIR="$HOME/.openclaw/workspace/blog-held/approvals"
HELD_POSTS="docs/posts"; HELD_IMAGES="docs/images"
if [ -d "$HELD_DIR" ]; then
    GIT_TOP="$(git rev-parse --show-toplevel)"
    ASIDE="$HOME/.openclaw/workspace/blog-held/aside"
    mkdir -p "$ASIDE"
    trap 'for a in "$ASIDE"/*; do [ -e "$a" ] || continue; o="$GIT_TOP/$(basename "$a" | sed "s#__#/#g")"; mkdir -p "$(dirname "$o")"; mv "$a" "$o"; done' EXIT
    HELD_SLUGS="$(cat "$HELD_DIR"/* 2>/dev/null | sort -u)"
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        b="$(basename "$f")"
        for slug in $HELD_SLUGS; do
            [ "$slug" = "${PUBLISH_APPROVED_SLUG:-}" ] && continue
            case "$f" in
                "$HELD_POSTS"/*)  [ "$b" = "$slug.html" ] || continue ;;
                "$HELD_IMAGES"/*) case "$b" in "$slug"-*|"$slug".*) ;; *) continue ;; esac ;;
                *) continue ;;
            esac
            mv "$GIT_TOP/$f" "$ASIDE/$(printf '%s' "$f" | sed 's#/#__#g')"
            echo "⏸  held for owner approval, left out of this publish: $f"
            break
        done
    done < <(cd "$GIT_TOP" && git ls-files --others --exclude-standard -- "$HELD_POSTS" "$HELD_IMAGES")
fi

PYTHON="${PYTHON:-python3}"
BLOG_BASE="https://agentgrow.io/blog"

COMMIT_MSG="${1:-Auto-publish blog update}"
shift 2>/dev/null || true

echo "=========================================="
echo "📝 AGENTGROW BLOG PUBLISH PIPELINE"
echo "=========================================="

echo ""
echo "1️⃣  Regenerating posts-data.json + sitemap.xml from disk..."
$PYTHON docs/scripts/regenerate_indexes.py

# Capture HEAD before commit so we can diff against it to find new posts.
PREV_HEAD="$(git rev-parse HEAD)"

echo ""
echo "2️⃣  Git commit & push..."
# Commit BEFORE pulling: `git pull --rebase` refuses to run with a dirty tree,
# and STEP 1's regen always dirties the tree. Stage+commit first so the rebase
# sees a clean tree, then push. (Pre-2026-07-20 order pulled first and aborted
# with "cannot pull with rebase: You have unstaged changes" whenever main had
# advanced.)
git add -A
git commit -m "$COMMIT_MSG" 2>/dev/null && echo "   ✅ Committed: $COMMIT_MSG" || echo "   ℹ️  Nothing new to commit"
git pull origin main --rebase 2>&1 | tail -2
git push origin main 2>&1 | tail -2

# ─── STEP 2b: Close agent_approvals row (if caller set APPROVAL_ID) ──────────
# Fixes Gotcha #68: rajeshgheware-gmail used to commit+push but leave the
# approval row pending. Caller exports APPROVAL_ID before invoking publish.sh;
# we only close the row if an actual commit landed.
if [ -n "${APPROVAL_ID:-}" ]; then
    NEW_HEAD="$(git rev-parse HEAD)"
    if [ "$PREV_HEAD" != "$NEW_HEAD" ]; then
        CLOSER="${CLOSE_APPROVAL_BIN:-$HOME/.openclaw/workspace/bin/close-approval.sh}"
        if [ -x "$CLOSER" ]; then
            echo ""
            echo "2b  Closing approval $APPROVAL_ID..."
            "$CLOSER" "$APPROVAL_ID" "Published: $NEW_HEAD — $COMMIT_MSG" \
                || echo "   ⚠️  close-approval failed (non-blocking)"
        else
            echo "   ⚠️  close-approval.sh not found at $CLOSER — approval $APPROVAL_ID left pending"
        fi
    else
        echo "   ℹ️  APPROVAL_ID=$APPROVAL_ID set but no new commit — approval unchanged"
    fi
fi

# ─── STEP 3: Collect URLs to submit ──────────────────────────────────────────
# CLI args after the commit message take priority; else diff against PREV_HEAD.
URLS=("$@")
if [ ${#URLS[@]} -eq 0 ]; then
    echo ""
    echo "3️⃣  Auto-detecting new/modified post URLs..."
    while IFS= read -r file; do
        if [[ "$file" == docs/posts/*.html ]]; then
            stem="${file#docs/posts/}"
            URLS+=("${BLOG_BASE}/posts/${stem}")
        fi
    done < <(git diff --name-only "$PREV_HEAD" HEAD -- 'docs/posts/*.html' 2>/dev/null)
fi

if [ ${#URLS[@]} -eq 0 ]; then
    echo "   ℹ️  No new post URLs detected. Skipping indexing."
else
    echo "   Found ${#URLS[@]} URL(s) to submit"
    echo ""
    echo "4️⃣  Submitting to IndexNow + Google Indexing API..."
    $PYTHON docs/scripts/submit_indexing.py "${URLS[@]}" || echo "   ⚠️  Indexing submission had errors (non-blocking)"
fi

echo ""
echo "=========================================="
echo "✅ PUBLISH PIPELINE COMPLETE"
echo "=========================================="
