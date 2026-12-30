#!/usr/bin/env bash
#
# Publish the site: build it here as a check, save your changes to git, and
# push them to GitHub (frizzande/website, branch main). The site is hosted by
# Fat Fort, which builds what is on GitHub and puts it live once Aayush
# approves; there is no direct upload from this machine any more.
#
#   ./deploy.sh                 build, auto-commit your changes, push
#   ./deploy.sh -m "message"    same, with your own commit message
#   ./deploy.sh --dry-run       build and show what would be saved; nothing
#                               is committed or pushed
#   ./deploy.sh --no-push       build and commit, but don't push yet
#
# Drafts are published by default: most posts under content/ carry
# draft: true while being live and linked, so building without them would
# unpublish about half the site. Set DRAFTS=0 to honour the flag instead.
#
set -euo pipefail

BRANCH="${DEPLOY_BRANCH:-main}"
REMOTE="${DEPLOY_REMOTE:-origin}"
LIVE_URL="${LIVE_URL:-https://frizzande.io}"
# Floor for "the build looks sane": a near-empty build means something broke.
MIN_PAGES="${MIN_PAGES:-30}"
DRAFTS="${DRAFTS:-1}"
DRY_RUN=0
NO_PUSH=0
MESSAGE=""

while (( $# )); do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --no-push) NO_PUSH=1 ;;
    -m|--message) shift; MESSAGE="${1:-}"; [[ -n "$MESSAGE" ]] || { echo "-m needs a message" >&2; exit 2; } ;;
    --yes|-y) ;;  # accepted for old habits; nothing to confirm any more
    *) echo "unknown option: $1 (try --dry-run, --no-push, -m \"message\")" >&2; exit 2 ;;
  esac
  shift
done

cd "$(dirname "$0")"

if [[ -t 1 ]]; then G=$'\e[32m'; R=$'\e[31m'; Y=$'\e[33m'; B=$'\e[1m'; N=$'\e[0m'; else G= R= Y= B= N=; fi
step() { echo "${B}==> $*${N}"; }
warn() { echo "${Y}$*${N}"; }
STEP="starting"
trap 'rc=$?; (( rc == 0 )) || echo "${R}${B}FAILED during: ${STEP}${N} ${R}(nothing was published; fix the error above and run ./deploy.sh again)${N}" >&2' EXIT

# --- 0. sanity -------------------------------------------------------------
STEP="checking git"
cur=$(git rev-parse --abbrev-ref HEAD)
[[ "$cur" == "$BRANCH" ]] || { echo "you're on branch '$cur'; switch with: git checkout $BRANCH" >&2; exit 1; }
if [[ -d .git/rebase-merge || -d .git/rebase-apply || -f .git/MERGE_HEAD ]]; then
  echo "git is in the middle of a merge/rebase; finish or abort it first (git rebase --abort)" >&2; exit 1
fi

# --- 1. build (a check: Fat Fort builds again from GitHub) ------------------
STEP="building the CSS"
step "Building"
# Tailwind purges against the markup, so stale CSS silently unstyles new
# classes. Always regenerate before Hugo runs.
npm run -s build:css
STEP="building the site with Hugo"
rm -rf public
if [[ "$DRAFTS" == "1" ]]; then hugo --buildDrafts --quiet; else hugo --quiet; fi

STEP="checking the build"
[[ -f public/index.html ]] || { echo "public/index.html missing: the build is broken" >&2; exit 1; }
pages=$(find public -name 'index.html' | wc -l | tr -d ' ')
if (( pages < MIN_PAGES )); then
  echo "only $pages pages built (expected >= $MIN_PAGES): refusing to publish" >&2
  echo "override with MIN_PAGES=<n> if this is genuinely intended" >&2
  exit 1
fi
echo "built $pages pages"

# Pages that are live now but missing from this build would disappear when it
# goes live (usually a post newly marked draft: true with DRAFTS=0, or a
# renamed file). Warn, don't block: the publish step lists deletions again.
if live=$(curl -fsS --max-time 10 "$LIVE_URL/sitemap.xml" 2>/dev/null) && [[ -f public/sitemap.xml ]]; then
  gone=$(comm -23 <(grep -o '<loc>[^<]*' <<<"$live" | sed 's/<loc>//' | sort -u) \
                  <(grep -o '<loc>[^<]*' public/sitemap.xml | sed 's/<loc>//' | sort -u) || true)
  if [[ -n "$gone" ]]; then
    warn "Heads up: these live pages are not in this build and would be removed:"
    printf '%s\n' "$gone" | sed 's/^/  - /'
  fi
fi

# --- 2. save changes to git --------------------------------------------------
STEP="saving your changes to git"
step "Saving changes"
git add -A
changed=$(git diff --cached --name-only)
if [[ -n "$changed" ]]; then
  n=$(printf '%s\n' "$changed" | wc -l | tr -d ' ')
  if [[ -z "$MESSAGE" ]]; then
    names=$(printf '%s\n' "$changed" | sed 's|.*/||' | head -5 | paste -sd ',' - | sed 's/,/, /g')
    (( n > 5 )) && names="$names, +$((n - 5)) more"
    MESSAGE="Update $names ($(date '+%Y-%m-%d %H:%M'))"
  fi
  # No attribution trailers, ever (the repo's commit-msg hook also checks).
  if grep -qiE 'co-authored-by|generated with|🤖' <<<"$MESSAGE"; then
    git reset -q; echo "commit message contains an attribution line; remove it" >&2; exit 1
  fi
  if (( DRY_RUN )); then
    git reset -q
    echo "would commit $n file(s): \"$MESSAGE\""
    printf '%s\n' "$changed" | sed 's/^/  /'
  else
    git commit -q -m "$MESSAGE"
    echo "committed $n file(s): $(git log -1 --format='%h %s')"
  fi
else
  echo "no new changes to save"
fi

if (( DRY_RUN )); then
  echo "${G}${B}Dry run OK${N}: the site builds ($pages pages). Nothing was committed or pushed."
  exit 0
fi
if (( NO_PUSH )); then
  echo "${G}${B}Saved${N} (not pushed). Run ./deploy.sh again to publish."
  exit 0
fi

# --- 3. push to GitHub -------------------------------------------------------
STEP="getting the latest from GitHub"
step "Pushing to GitHub"
git pull -q --rebase "$REMOTE" "$BRANCH" || {
  echo "your changes clash with what's on GitHub; run 'git status' to see, or ask Aayush" >&2
  git rebase --abort 2>/dev/null || true
  exit 1
}
STEP="pushing to GitHub"
if [[ -z "$(git log --oneline "$REMOTE/$BRANCH..HEAD")" ]]; then
  echo "${G}${B}Up to date${N}: GitHub already has everything; nothing new to publish."
  exit 0
fi
git push -q "$REMOTE" "HEAD:$BRANCH"
sha=$(git rev-parse --short HEAD)

echo
echo "${G}${B}Pushed $sha to GitHub.${N}"
echo "It goes live at $LIVE_URL once Fat Fort has built it and Aayush has approved."
