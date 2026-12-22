#!/usr/bin/env bash
# overleaf-sync.sh -- keep tex/ in this repo and the Overleaf project in step.
#
#   ./overleaf-sync.sh --dry-run   show what would happen; change nothing
#   ./overleaf-sync.sh             sync
#   ./overleaf-sync.sh --init      first sync into a NEW, blank Overleaf project
#
# What moves where (settings in overleaf-sync.conf):
#   * Text files (.tex .bib .sty .cls .bst ...): TWO-WAY. Edit them here or on
#     Overleaf. For each file the script compares three versions: this repo,
#     Overleaf, and the "base" (the content at the last successful sync, kept
#     in .overleaf-sync/base/). If only one side changed, that side wins. If
#     both changed, it tries a three-way merge (git merge-file); if the merge is
#     clean it goes to both sides, otherwise conflict markers are written into
#     the file here, nothing is sent for that file, and the script exits 1.
#     A file that still contains conflict markers is never sent to Overleaf.
#   * Figures (tex/figures/): ONE-WAY, here -> Overleaf. They are git-ignored
#     in this repo, so they never reach GitHub. Anything uploaded directly into
#     figures/ on Overleaf is reported, and never pulled back.
#   * Paths matching SYNC_IGNORE (glob patterns, relative to the project root)
#     are skipped entirely in both directions, e.g. a large bibliography that
#     Overleaf links from elsewhere.
#
# Design follows showyourwork's Overleaf bridge (src/showyourwork/overleaf.py,
# commit e950ddc, 2026-07-28): the two repos have unrelated histories and sync
# by copying files; the Overleaf clone is rebuilt from scratch every run; the
# token is never written to .git/config. Differences: text sync is two-way with
# a stored merge base (showyourwork only pulls .tex), and the token is passed
# through GIT_ASKPASS, so it never appears in a URL, process list, or error.
#
# Credentials: Overleaf Git token, from $OVERLEAF_TOKEN, or else the macOS
# keychain item created with:
#   security add-generic-password -a "$USER" -s overleaf-git-token -w
# (the command prompts for the token; nothing lands in shell history).
#
# Safety: every local file this script overwrites or deletes is first copied
# to .overleaf-sync/backup/<timestamp>/. Local changes pulled from Overleaf are
# left uncommitted, so review them with `git diff` before committing.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=overleaf-sync.conf
. "$ROOT/overleaf-sync.conf"

LOCAL="$ROOT/$LOCAL_DIR"
CACHE="$ROOT/.overleaf"                # throwaway clone of the Overleaf project
STATE="$ROOT/.overleaf-sync"           # merge bases and backups (git-ignored)
BASE="$STATE/base"
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP="$STATE/backup/$STAMP"
URL="${OVERLEAF_URL:-https://git.overleaf.com/$OVERLEAF_PROJECT_ID}"  # override only for testing

DRY=0; INIT=0
for arg in "$@"; do
  case "$arg" in
    --dry-run|-n) DRY=1 ;;
    --init) INIT=1 ;;
    -h|--help) sed -n '2,40p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

say()  { printf '%s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

[ -n "${OVERLEAF_PROJECT_ID:-}" ] || [ -n "${OVERLEAF_URL:-}" ] \
  || die "Set OVERLEAF_PROJECT_ID in overleaf-sync.conf"
[ -d "$LOCAL" ] || die "Local LaTeX folder not found: $LOCAL"

# ---- Credentials (https remotes only) ---------------------------------------
TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT
export GIT_TERMINAL_PROMPT=0 GCM_INTERACTIVE=never
# Give up on a stalled connection instead of hanging.
export GIT_HTTP_LOW_SPEED_LIMIT=1000 GIT_HTTP_LOW_SPEED_TIME=30
# Network git calls bypass any credential helper (osxkeychain, Git Credential
# Manager), so the token comes only from GIT_ASKPASS and is never stored.
NET=(-c credential.helper=)
case "$URL" in
  https://*)
    if [ -z "${OVERLEAF_TOKEN:-}" ]; then
      OVERLEAF_TOKEN="$(security find-generic-password -a "$USER" -s overleaf-git-token -w 2>/dev/null || true)"
    fi
    [ -n "${OVERLEAF_TOKEN:-}" ] || die "No Overleaf token. Set OVERLEAF_TOKEN or add the keychain item (see the header of this script)."
    export OVERLEAF_TOKEN
    cat > "$TMPD/askpass" <<'EOF'
#!/bin/sh
case "$1" in Username*) echo git ;; *) printf '%s\n' "$OVERLEAF_TOKEN" ;; esac
EOF
    chmod 700 "$TMPD/askpass"
    export GIT_ASKPASS="$TMPD/askpass"
    ;;
esac

git_quiet() { # run git; on failure show its stderr (which never contains the token)
  local err; err="$TMPD/git.err"
  if ! git "$@" >/dev/null 2>"$err"; then
    if grep -q "Rate limit" "$err"; then die "Overleaf rate limit hit; wait a minute and retry."; fi
    cat "$err" >&2; return 1
  fi
}

# ---- Fresh copy of the Overleaf project --------------------------------------
BRANCH="$(git "${NET[@]}" ls-remote --symref "$URL" HEAD 2>"$TMPD/ls.err" \
          | sed -n 's#^ref: refs/heads/\([^[:space:]]*\)[[:space:]]*HEAD#\1#p')" \
  || { cat "$TMPD/ls.err" >&2; die "Cannot reach the Overleaf project (check the project ID and token)."; }
[ -n "$BRANCH" ] || BRANCH=master
rm -rf "$CACHE"; mkdir -p "$CACHE"
git_quiet -C "$CACHE" init
git_quiet -C "$CACHE" checkout -b "$BRANCH"
git_quiet "${NET[@]}" -C "$CACHE" pull "$URL" "$BRANCH" || die "Could not fetch the Overleaf project."
mkdir -p "$BASE"

# ---- Helpers ------------------------------------------------------------------
is_ignored() { # paths matching SYNC_IGNORE (overleaf-sync.conf) are never synced
  local f="$1" pat
  for pat in ${SYNC_IGNORE:-}; do case "$f" in $pat) return 0 ;; esac; done
  return 1
}
is_text() {
  local f="$1" ext
  for ext in $TEXT_EXTENSIONS; do case "$f" in *."$ext") return 0 ;; esac; done
  return 1
}
list_files() { # relative paths of files under $1, excluding .git and dotfiles
  (cd "$1" && find . -type f ! -path './.git/*' ! -name '.*' | sed 's#^\./##' | LC_ALL=C sort)
}
h() { if [ -f "$1" ]; then git hash-object "$1"; else echo "-"; fi; }
has_markers() { grep -qE '^(<<<<<<< |>>>>>>> |=======$)' "$1"; }
backup_local() {
  [ -f "$LOCAL/$1" ] || return 0
  mkdir -p "$BACKUP/$(dirname "$1")"; cp -p "$LOCAL/$1" "$BACKUP/$1"
}
put() { # put SRC DEST: copy, creating folders
  mkdir -p "$(dirname "$2")"; cp -p "$1" "$2"
}

N_PULL=0; N_PUSH=0; N_MERGE=0; N_SAME=0; N_FIG=0
CONFLICTS=""; SYNCED=""   # newline-separated paths
note_synced() { SYNCED="$SYNCED$1"$'\n'; }

# ---- First sync into a blank project -----------------------------------------
if [ "$INIT" -eq 1 ]; then
  [ -z "$(list_files "$BASE")" ] || die "--init is only for the first sync (merge bases already exist)."
  remote_files="$(list_files "$CACHE")"
  if [ -n "$remote_files" ] && [ "$remote_files" != "main.tex" ]; then
    die "Overleaf project is not blank (has: $(echo "$remote_files" | tr '\n' ' ')). Refusing to overwrite it."
  fi
  say "Initialising Overleaf project from $LOCAL_DIR/ ..."
  if [ "$DRY" -eq 0 ]; then
    [ -f "$CACHE/main.tex" ] && git -C "$CACHE" rm -q main.tex
  fi
fi

# ---- Text files: three-way comparison ------------------------------------------
ALL_TEXT="$( { list_files "$LOCAL"; list_files "$CACHE"; list_files "$BASE"; } \
             | grep -v "^$FIGURE_DIR/" | LC_ALL=C sort -u || true)"
while IFS= read -r f; do
  [ -n "$f" ] || continue
  is_ignored "$f" && continue
  is_text "$f" || continue
  [ "$INIT" -eq 1 ] && [ "$f" = "main.tex" ] && [ ! -f "$LOCAL/$f" ] && continue
  l="$(h "$LOCAL/$f")"; r="$(h "$CACHE/$f")"; b="$(h "$BASE/$f")"

  if [ "$l" = "$r" ]; then
    N_SAME=$((N_SAME+1)); note_synced "$f"; continue
  fi
  if [ "$INIT" -eq 1 ] || { [ "$r" = "$b" ] && [ "$l" != "$b" ]; }; then
    # Only this repo changed -> send to Overleaf
    if [ "$l" != "-" ] && has_markers "$LOCAL/$f"; then
      CONFLICTS="$CONFLICTS$f (still has conflict markers; not sent)"$'\n'; continue
    fi
    if [ "$l" = "-" ]; then say "  delete on Overleaf: $f"; else say "  send to Overleaf:   $f"; fi
    if [ "$DRY" -eq 0 ]; then
      if [ "$l" = "-" ]; then git -C "$CACHE" rm -q -- "$f"; else put "$LOCAL/$f" "$CACHE/$f"; fi
    fi
    N_PUSH=$((N_PUSH+1)); note_synced "$f"; continue
  fi
  if [ "$l" = "$b" ]; then
    # Only Overleaf changed -> bring here
    if [ "$r" = "-" ]; then say "  delete here:        $f"; else say "  take from Overleaf: $f"; fi
    if [ "$DRY" -eq 0 ]; then
      backup_local "$f"
      if [ "$r" = "-" ]; then rm -f "$LOCAL/$f"; else put "$CACHE/$f" "$LOCAL/$f"; fi
    fi
    N_PULL=$((N_PULL+1)); note_synced "$f"; continue
  fi
  # Both sides changed since the last sync.
  if [ "$b" = "-" ]; then
    CONFLICTS="$CONFLICTS$f (differs here and on Overleaf, and there is no record of the last sync, e.g. on a new machine: make the two copies identical by hand)"$'\n'
    say "  CONFLICT:           $f"; continue
  fi
  if [ "$l" = "-" ] || [ "$r" = "-" ]; then
    CONFLICTS="$CONFLICTS$f (edited on one side, deleted on the other: restore or delete it by hand on both)"$'\n'
    say "  CONFLICT:           $f"; continue
  fi
  cp "$LOCAL/$f" "$TMPD/merged"
  if git merge-file -q -L "this repo" -L "last sync" -L "Overleaf" \
       "$TMPD/merged" "$BASE/$f" "$CACHE/$f"; then
    say "  merged both edits:  $f"
    if [ "$DRY" -eq 0 ]; then
      backup_local "$f"; cp "$TMPD/merged" "$LOCAL/$f"; put "$TMPD/merged" "$CACHE/$f"
    fi
    N_MERGE=$((N_MERGE+1)); note_synced "$f"
  else
    say "  CONFLICT:           $f (markers written here)"
    if [ "$DRY" -eq 0 ]; then
      backup_local "$f"; cp "$TMPD/merged" "$LOCAL/$f"
      # The Overleaf version is now folded into the local file, so it becomes the
      # base: once the markers are resolved, the next sync sends the result.
      put "$CACHE/$f" "$BASE/$f"
    fi
    CONFLICTS="$CONFLICTS$f"$'\n'
  fi
done <<< "$ALL_TEXT"

# ---- Figures: one-way, this repo -> Overleaf ----------------------------------
if [ -d "$LOCAL/$FIGURE_DIR" ]; then
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    is_ignored "$FIGURE_DIR/$f" && continue
    if [ "$(h "$LOCAL/$FIGURE_DIR/$f")" != "$(h "$CACHE/$FIGURE_DIR/$f")" ]; then
      say "  send figure:        $FIGURE_DIR/$f"
      [ "$DRY" -eq 1 ] || put "$LOCAL/$FIGURE_DIR/$f" "$CACHE/$FIGURE_DIR/$f"
      N_FIG=$((N_FIG+1))
    fi
  done <<< "$(list_files "$LOCAL/$FIGURE_DIR")"
fi
if [ -d "$CACHE/$FIGURE_DIR" ]; then
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    is_ignored "$FIGURE_DIR/$f" && continue
    [ -f "$LOCAL/$FIGURE_DIR/$f" ] || warn "On Overleaf only (not pulled; delete it there or add it to $LOCAL_DIR/$FIGURE_DIR/): $FIGURE_DIR/$f"
  done <<< "$(list_files "$CACHE/$FIGURE_DIR")"
fi

# ---- Anything else on Overleaf is reported, not synced ---------------------------
while IFS= read -r f; do
  [ -n "$f" ] || continue
  case "$f" in "$FIGURE_DIR"/*) continue ;; esac
  is_ignored "$f" && continue
  is_text "$f" && continue
  [ "$INIT" -eq 1 ] && [ "$f" = "main.tex" ] && continue
  warn "Not synced (file type not in TEXT_EXTENSIONS): $f"
done <<< "$(list_files "$CACHE")"

say "Summary: $N_SAME unchanged, $N_PUSH sent, $N_PULL taken, $N_MERGE merged, $N_FIG figure(s) sent."
if [ "$DRY" -eq 1 ]; then
  [ -z "$CONFLICTS" ] || { say "Would conflict:"; printf '%s' "$CONFLICTS" | sed 's/^/  /'; }
  say "Dry run: nothing changed."; exit 0
fi

# ---- Push to Overleaf, then record the new merge bases ---------------------------
git -C "$CACHE" add -A
if ! git -C "$CACHE" diff --cached --quiet; then
  src="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo 'no-commit')"
  git_quiet -C "$CACHE" -c user.name="overleaf-sync" -c user.email="overleaf-sync@localhost" \
    commit -m "[overleaf-sync] from repo $src"
  git_quiet "${NET[@]}" -C "$CACHE" push "$URL" "HEAD:$BRANCH" \
    || die "Push to Overleaf failed (the project may have changed during the sync). Nothing was recorded; run the sync again. Local files already updated from Overleaf are backed up in $BACKUP."
  say "Pushed to Overleaf ($BRANCH)."
else
  say "Nothing to send to Overleaf."
fi
while IFS= read -r f; do
  [ -n "$f" ] || continue
  if [ -f "$LOCAL/$f" ]; then put "$LOCAL/$f" "$BASE/$f"; else rm -f "$BASE/$f"; fi
done <<< "$SYNCED"
[ -d "$BACKUP" ] && say "Backups of overwritten local files: ${BACKUP#"$ROOT"/}"

if [ -n "$CONFLICTS" ]; then
  say "CONFLICTS -- edit these files to resolve the <<<<<<< / >>>>>>> blocks, then run the sync again:"
  printf '%s' "$CONFLICTS" | sed 's/^/  /'
  exit 1
fi
[ "$N_PULL" -eq 0 ] && [ "$N_MERGE" -eq 0 ] || say "Files here changed; review with: git diff -- $LOCAL_DIR"
