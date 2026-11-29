#!/data/data/com.termux/files/usr/bin/bash
# Sync the Amazon fork with the main Atrament repo WITHOUT touching the
# Amazon-specific files.
#
# What it does
#   1. Refuses to start on a dirty tree or in the middle of a merge.
#   2. Fetches `upstream` (adds the remote if missing) and saves a backup
#      branch `pre-sync-backup` pointing at the current commit.
#   3. Runs `git merge upstream/main --no-commit --no-ff`.
#   4. ALWAYS puts the protected files back to the Amazon version, whether
#      the merge was clean, conflicted, or auto-merged them with upstream
#      edits mixed in. Files that must stay deleted are removed again.
#   5. If any NON-protected file still conflicts, it aborts the whole merge
#      (nothing is changed) and lists the files, instead of silently taking
#      main's version.
#   6. Verifies every protected file is byte-identical to Amazon's, and that
#      the Amazon-only translation keys are still in every language file.
#   7. Prints a report, including every protected file that main changed
#      since the last sync, so a held-back main change is never invisible.
#   It never commits and never pushes: review, then commit yourself.
#
# Environment (optional)
#   UPSTREAM_URL     default: https://github.com/bpprojectsz/Atrament-Aesthetic-Notepad.git
#   UPSTREAM_BRANCH  default: main
set -euo pipefail

cd "$(dirname "$0")"

UPSTREAM_URL="${UPSTREAM_URL:-https://github.com/bpprojectsz/Atrament-Aesthetic-Notepad.git}"
UPSTREAM_BRANCH="${UPSTREAM_BRANCH:-main}"

die() { echo "ERROR: $*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Files that keep the AMAZON version. Edit this list when an Amazon-specific
# change is made to a file that also exists in the main repo.
# ---------------------------------------------------------------------------
PROTECTED=(
  # --- A. Amazon-only files (do not exist in the main repo) ---
  "app/android/app/src/main/assets/AppstoreAuthenticationKey.pem"
  "app/android/app/src/main/kotlin/com/zdmgold/atrament/AmazonIapHandler.kt"
  "app/lib/platform/amazon_iap_service.dart"
  "app/test/interstitial_review_hold_test.dart"
  "sync-from-main.sh"

  # --- B. Exist in both repos but must differ here ---
  # Build, signing, manifest, native code, dependencies (Fire OS, no Google
  # services; Amazon version code; bundled fonts; no Play/iOS-only plugins).
  ".github/workflows/build_and_deploy.yml"
  "app/android/app/build.gradle"
  "app/android/app/proguard-rules.pro"
  "app/android/app/src/main/AndroidManifest.xml"
  "app/android/app/src/main/kotlin/com/zdmgold/atrament/MainActivity.kt"
  "app/pubspec.yaml"
  "app/pubspec.lock"
  # Purchases: Amazon Appstore IAP bridge (purchases currently disabled).
  "app/lib/core/services/iap_service.dart"
  "app/lib/core/providers/subscription_provider.dart"
  "app/lib/screens/premium_screen.dart"
  # Ads and consent: production AdMob units, Amazon consent handling.
  "app/lib/platform/admob_service.dart"
  "app/lib/platform/consent_service.dart"
  "app/lib/main.dart"
  # Review prompt opens the Amazon Appstore listing (5 days, 30-day repeat).
  "app/lib/core/services/engagement_service.dart"

  # --- C. Shared files adapted for Amazon ---
  # Settings: Amazon rate link, plain restore, Amazon privacy-options handling.
  "app/lib/screens/settings_screen.dart"
  # Ad service: a pending ad waits 7 minutes after any recorded review prompt.
  "app/lib/platform/interstitial_service.dart"
  # Tests adapted for Amazon (no store fakes; no per-app-language manifest).
  "app/test/language_rendering_test.dart"
  "app/test/platform_metadata_test.dart"
)

# Files that exist in the main repo but are deliberately NOT in the Amazon
# repo (they need the Play/Apple purchase plugin or main-only behaviour).
# They stay deleted.
ABSENT=(
  "app/test/ads_rules_test.dart"
  "app/test/consent_service_test.dart"
  "app/test/helpers/fake_store.dart"
  "app/test/iap_service_test.dart"
  "app/test/premium_screen_test.dart"
  "app/test/review_prompt_test.dart"
  "app/test/settings_screen_test.dart"
  "app/test/user_issues_test.dart"
  "tools/check_pbxproj.sh"
)

# Translation keys that exist only in the Amazon repo. Every language file
# (the ones that have strings) must still contain them after a sync.
AMAZON_ONLY_L10N_KEYS=(
  "premiumNotYetAvailable"
)

in_head() { git cat-file -e "HEAD:$1" 2>/dev/null; }
tracked() { git ls-files --error-unmatch "$1" >/dev/null 2>&1; }

echo "=== STARTING AMAZON FORK SYNC ==="

# --- 1. Safety checks ------------------------------------------------------
git rev-parse --git-dir >/dev/null 2>&1 || die "not inside a git repository"
[ ! -e "$(git rev-parse --git-dir)/MERGE_HEAD" ] \
  || die "a merge is already in progress. Finish it (commit) or run: git merge --abort"
if ! git diff --quiet || ! git diff --cached --quiet; then
  die "you have uncommitted changes. Commit or stash them first."
fi

# --- 2. Upstream + backup --------------------------------------------------
if ! git remote get-url upstream >/dev/null 2>&1; then
  echo "Adding remote 'upstream' -> $UPSTREAM_URL"
  git remote add upstream "$UPSTREAM_URL"
fi
git fetch upstream
UP="upstream/$UPSTREAM_BRANCH"
git rev-parse --verify -q "$UP" >/dev/null || die "cannot find $UP after fetch"

BASE="$(git merge-base HEAD "$UP" 2>/dev/null || true)"
[ -n "$BASE" ] || die "no common history with $UP (unrelated histories). Not merging."

git branch -f pre-sync-backup HEAD
echo "Backup branch pre-sync-backup -> $(git rev-parse --short HEAD)"

# Protected / absent files that main changed since the last common point.
HELD_BACK=()
for p in "${PROTECTED[@]}" "${ABSENT[@]}"; do
  if [ -n "$(git diff --name-only "$BASE" "$UP" -- "$p")" ]; then
    HELD_BACK+=("$p")
  fi
done

# --- 3. Merge (no commit). Conflicts are expected and handled below. -------
set +e
MERGE_OUT="$(git merge "$UP" --no-commit --no-ff 2>&1)"
MERGE_RC=$?
set -e
echo "$MERGE_OUT" | tail -n 5

if [ ! -e "$(git rev-parse --git-dir)/MERGE_HEAD" ]; then
  if [ "$MERGE_RC" -eq 0 ]; then
    echo "Nothing to sync: already up to date with $UP."
    exit 0
  fi
  die "git merge failed before starting (see output above). Nothing was changed."
fi

# --- 4. ALWAYS enforce the protected and absent files ----------------------
for p in "${PROTECTED[@]}"; do
  if in_head "$p"; then
    git checkout HEAD -- "$p"            # Amazon version, index and tree
  elif [ -e "$p" ] || tracked "$p"; then
    # Amazon does not have it (e.g. the PEM before it is added): do not let
    # upstream introduce it.
    git rm -q -f --cached "$p" 2>/dev/null || true
    rm -f "$p"
  fi
done
for p in "${ABSENT[@]}"; do
  if [ -e "$p" ] || tracked "$p"; then
    echo "  -> keep deleted (not used in the Amazon repo): $p"
    git rm -q -f --cached "$p" 2>/dev/null || true
    rm -f "$p"
  fi
done

# --- 5. Any conflict left is a NON-protected file: abort, do not guess -----
LEFT="$(git diff --name-only --diff-filter=U || true)"
if [ -n "$LEFT" ]; then
  echo
  echo "These NON-protected files conflict between Amazon and main:"
  echo "$LEFT" | sed 's/^/   /'
  git merge --abort
  echo
  echo "The merge was aborted. NOTHING was changed (backup: pre-sync-backup)."
  echo "Either resolve them by hand (git merge $UP), or, if Amazon must keep"
  echo "its own version of a file, add it to PROTECTED in this script."
  exit 1
fi

# --- 6. Verify ---------------------------------------------------------------
FAIL=0
for p in "${PROTECTED[@]}"; do
  if in_head "$p"; then
    if ! git diff --quiet HEAD -- "$p" || ! git diff --cached --quiet HEAD -- "$p"; then
      echo "VERIFY FAILED: protected file differs from Amazon's: $p"; FAIL=1
    fi
  fi
done
for p in "${ABSENT[@]}"; do
  if tracked "$p"; then
    echo "VERIFY FAILED: file that must stay deleted is present: $p"; FAIL=1
  fi
done
for key in "${AMAZON_ONLY_L10N_KEYS[@]}"; do
  for f in app/lib/l10n/app_*.arb; do
    # Skip stub variant files that have no strings (only @@locale).
    grep -qE '^[[:space:]]*"[^@]' "$f" || continue
    if ! grep -q "\"$key\"" "$f"; then
      echo "VERIFY FAILED: Amazon-only string '$key' is missing from $f"; FAIL=1
    fi
  done
done
if [ "$FAIL" -ne 0 ]; then
  git merge --abort
  echo
  echo "The merge was aborted. NOTHING was changed (backup: pre-sync-backup)."
  exit 1
fi

# --- 7. Report ---------------------------------------------------------------
echo
echo "=== SYNC STAGED (not committed) ==="
git diff --cached --stat HEAD | tail -n 1
DELETED="$(git diff --cached --name-status HEAD | awk '$1=="D"{print $2}')"
if [ -n "$DELETED" ]; then
  echo
  echo "Files the sync would DELETE from the Amazon repo (check these):"
  echo "$DELETED" | sed 's/^/   /'
fi
if [ "${#HELD_BACK[@]}" -gt 0 ]; then
  echo
  echo "HELD BACK: main changed these protected/absent files since the last sync."
  echo "They were NOT applied. Review each and port by hand only if Amazon needs it:"
  for p in "${HELD_BACK[@]}"; do
    echo "   $p"
  done
  echo "   (see what changed: git diff $BASE $UP -- <file>)"
fi
if git diff --cached --name-only HEAD | grep -q '^app/lib/l10n/app_.*\.arb$'; then
  echo
  echo "Translation files changed: run the CI 'regen' task so the generated"
  echo "localization files match, before building."
fi
echo
echo "Remember: bump the versionCode in app/pubspec.yaml for a new store upload."
echo
echo "Review with: git status --short"
echo "Then:        git commit -m 'chore: sync from main' && git push origin main"
echo "Undo with:   git merge --abort   (or: git reset --hard pre-sync-backup)"
