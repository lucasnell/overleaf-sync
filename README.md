# Overleaf sync template

A starting layout for a manuscript that lives in a GitHub repository and is also edited on Overleaf:
- **Text** (`.tex`, `.bib`, `.sty`, …) syncs **both ways**. You can edit it locally or on Overleaf.
- **Figures** go **one way**, local → Overleaf, and are **never committed to GitHub**.

It replaces Overleaf's built-in GitHub sync. That sync imports the whole repository and ignores `.gitignore`, so figure files would end up on GitHub.

```
my-manuscript/
├── overleaf-sync.sh     # the sync script
├── overleaf-sync.conf   # project ID and settings (no secrets)
├── build.sh             # optional local compile into build/
├── .gitignore           # keeps figures, build files, and sync state out of git
├── code/                # analysis and figure code (example R script included)
└── tex/                 # mirrors the Overleaf project root
    ├── main.tex
    ├── references.bib
    └── figures/         # git-ignored; sent to Overleaf only
```

| What | Edit where | On GitHub | On Overleaf |
|---|---|---|---|
| Text files in `tex/` (types in `TEXT_EXTENSIONS`) | Locally or on Overleaf | yes | yes |
| `tex/figures/*` | Locally only (made by `code/`) | **no** | yes |
| Other files created on Overleaf (e.g. `.txt`, images outside `figures/`) | — | no | yes; reported, not synced |
| Paths listed in `SYNC_IGNORE` (config) | Either side, independently | your choice | your choice; never synced, never reported |

## Requirements

- An Overleaf plan that includes **Git integration**. It is a paid feature; many institutions provide it.
- `git` (any recent version) and `bash`. Tested with macOS's bash 3.2.
- A way to supply the Overleaf token:
  - **macOS:** the keychain (recommended);
  - **any OS:** the `OVERLEAF_TOKEN` environment variable.
- Optional: a TeX distribution with `latexmk`, for `./build.sh`.

## Starting a new manuscript

1. **Make your own copy** of this template:
   - **On GitHub:** click **Use this template → Create a new repository**, or run
     ```
     gh repo create my-manuscript --template lucasnell/overleaf-sync --private --clone
     cd my-manuscript
     ```
   - **Without GitHub:** download or clone this repository, delete its `.git/` folder, and run `git init -b main`.

   Then delete this README's template-specific parts, or replace it with your manuscript's own README. `LICENSE` covers the template files; your manuscript text is yours to license as you choose.
2. **Create a blank Overleaf project** (New Project → Blank Project) and leave its `main.tex` untouched. Copy the 24-character ID from the project URL, `https://www.overleaf.com/project/<ID>`, into `OVERLEAF_PROJECT_ID` in `overleaf-sync.conf`. The ID is not a secret, so it is fine to commit.
3. **Create an Overleaf Git token** under Overleaf → Account Settings → Git Integration. One token works for all of your projects.
4. **Store the token**, once per machine:
   - macOS:
     ```
     security add-generic-password -a "$USER" -s overleaf-git-token -w
     ```
     This prompts for the token, so it never enters your shell history. To replace a stored token, add `-U`.
   - Elsewhere: `export OVERLEAF_TOKEN=...` in a file that is not in any repository, e.g. `~/.profile`.
5. **Check, then initialise:**
   ```
   ./overleaf-sync.sh --init --dry-run    # lists what will be uploaded
   ./overleaf-sync.sh --init
   ```
   `--init` refuses to run unless the Overleaf project is blank (empty, or only Overleaf's default `main.tex`). It replaces that default `main.tex` with yours.
6. **Commit and push to GitHub** as usual:
   ```
   git add -A && git commit -m "Start manuscript" && git push
   ```
   If you used the "without GitHub" route, first create a repository and add it as a remote, e.g. `gh repo create my-manuscript --private --source=. --push`.

## Adopting an existing Overleaf project

Steps 1–4 are the same, but put the *existing* project's ID in the config and **delete the example files in `tex/`** (`main.tex`, `references.bib`) so `tex/` holds only `figures/.gitkeep`. Then run the normal sync without `--init`:
```
./overleaf-sync.sh --dry-run
./overleaf-sync.sh
```
Every text file on Overleaf is new to the local side, so it is copied into `tex/`.

Figures already on Overleaf are **not** pulled. The script lists them as "On Overleaf only". Download them from Overleaf, or regenerate them, into `tex/figures/`.

## Day to day

- **Sync before and after each writing session**, wherever you write:
  ```
  ./overleaf-sync.sh --dry-run   # optional preview
  ./overleaf-sync.sh
  ```
- The script **never commits to your repository**. After a sync that brought changes from Overleaf, review them and commit:
  ```
  git diff -- tex
  git add -A && git commit -m "..." && git push
  ```
- **Figures:** have your code write into `tex/figures/` (see `code/make_figure_example.R`), then sync. Refer to them by file name in LaTeX (`\includegraphics{fig1}`), since `\graphicspath{{figures/}}` is set in `main.tex`. Don't upload figures directly on Overleaf: they will be reported and never pulled back, and a local file with the same name overwrites them.
- **Renaming or deleting files** works on either side. On the next sync, a rename shows up as one delete and one new file. When moving files to GitHub, `git add -A` records it as a rename.
- **Local build:** `./build.sh` compiles `tex/main.tex` into `build/main.pdf`. Change `MAIN` in the script if the main file has another name.

## Ignoring files

`SYNC_IGNORE` in `overleaf-sync.conf` takes space-separated glob patterns, relative to `tex/` and to the Overleaf root. Matching files are skipped in both directions and never reported. A typical use is a large bibliography that Overleaf links from elsewhere, such as a Better BibTeX export on Google Drive or Overleaf's own Zotero link. It stays out of the repo, and Overleaf refreshes it on its own:

```
SYNC_IGNORE="zotero.bib"
```

If local builds need the same file, link it into `tex/` under the same name (e.g. `ln -s ~/Google_Drive/references.bib tex/zotero.bib`) and add it to `.gitignore`.

## Conflicts

For each text file the script compares three versions: the local file, the Overleaf file, and the **base**, which is the file as it was at the last successful sync (kept in `.overleaf-sync/base/`).

| Local vs base | Overleaf vs base | Result |
|---|---|---|
| same | same | nothing to do |
| changed | same | local version sent to Overleaf |
| same | changed | Overleaf version copied here |
| changed | changed, different lines | merged (`git merge-file`); result goes to both sides |
| changed | changed, same lines | **conflict** |

On a conflict the script:
- writes the conflicting blocks into the local file:
  ```
  <<<<<<< this repo
  your local text
  =======
  the Overleaf text
  >>>>>>> Overleaf
  ```
- sends nothing for that file;
- finishes everything else and exits with status 1.

To resolve it, edit the file to keep the text you want, delete the three marker lines, and sync again. **A file that still contains conflict markers is never sent to Overleaf.**

Two other cases are reported as conflicts for you to settle by hand:
- a file edited on one side and deleted on the other;
- a file that differs between the two sides when there is no base, e.g. on a new machine.

## Safety and secrets

- Before the script overwrites or deletes any local file, it copies it to `.overleaf-sync/backup/<timestamp>/`. Delete old backups whenever you like.
- `.overleaf/` (a throwaway copy of the Overleaf project, rebuilt on every run) and `.overleaf-sync/` (bases and backups) are git-ignored. **Never commit them.**
- The token is passed to git through `GIT_ASKPASS`, with all git credential helpers disabled for these calls. The token never appears in a URL, a command line, an error message, `.git/config`, or a credential store such as Git Credential Manager. Never put the token in `overleaf-sync.conf` or any other file in the repository.
- Overleaf's GitHub sync must stay **off** for projects synced this way.

## Working on a second machine

1. Clone the GitHub repository and store the token on that machine (step 4 above).
2. Regenerate figures into `tex/figures/` with your code. They are not on GitHub.
3. Run `./overleaf-sync.sh --dry-run`. The base (`.overleaf-sync/`) doesn't exist on the new machine, so any text file that differs between GitHub and Overleaf is reported as a conflict. Bring the two to agreement, e.g. by syncing on the first machine and pushing to GitHub first, then pulling here. After one clean sync, everything works normally.

Keep the base on only one machine at a time if you can. Two machines with different bases can each think the other side's edit is new.

## Troubleshooting

| Message | Cause and fix |
|---|---|
| `No Overleaf token` | Store the token (step 4), or `export OVERLEAF_TOKEN=...` |
| `Authentication failed` / `Cannot reach the Overleaf project` | Wrong or revoked token, a wrong project ID, or a plan without Git integration |
| `Overleaf rate limit hit` | Wait a minute and retry |
| `Push to Overleaf failed` | Someone edited on Overleaf during the sync. Nothing was recorded, so run it again |
| `Not synced (file type not in TEXT_EXTENSIONS)` | A file type the script ignores. To sync it, add its extension to `TEXT_EXTENSIONS` in the config |
| `On Overleaf only (not pulled …)` | A figure uploaded on Overleaf. Put it in `tex/figures/` locally, or delete it on Overleaf |
| `--init is only for the first sync` | Bases already exist. Use the normal sync |
| `Overleaf project is not blank` | `--init` refuses to overwrite. Use a new blank project, or adopt the existing one (see above) |

Run `./overleaf-sync.sh --help` for the summary in the script header.

## Using with Claude Code (optional)

Add to the project's `CLAUDE.md`:

```markdown
- LaTeX lives in `tex/`, which mirrors the Overleaf project; sync with `./overleaf-sync.sh` (see README). Run `./overleaf-sync.sh --dry-run` then `./overleaf-sync.sh` before and after editing anything in `tex/`.
- `tex/figures/` is git-ignored and goes one-way to Overleaf; figure code in `code/` writes there.
- Never print, log, or store the Overleaf token. Never commit `.overleaf/` or `.overleaf-sync/`.
```

## License

MIT (see `LICENSE`). The design is adapted from showyourwork, which is also MIT-licensed; no showyourwork code is included.

## How it works, and where it came from

The design follows the Overleaf bridge in [showyourwork](https://github.com/showyourwork/showyourwork) (`src/showyourwork/overleaf.py`, commit e950ddc, July 2026):
- the GitHub repository and the Overleaf project are separate git repositories with unrelated histories;
- syncing copies files between them;
- the local copy of the Overleaf project is rebuilt on every run;
- the token is never written into `.git/config`.

It differs from showyourwork in three ways:
- Text syncs both ways, using a stored base and a three-way merge. showyourwork only pulls `.tex` from Overleaf and forbids local edits.
- The token goes through `GIT_ASKPASS`, with credential helpers bypassed. This also stops Git Credential Manager from hanging or storing the token.
- Files with conflict markers are blocked from being sent.

Tested on 2026-12-03, against a local stand-in remote and one real Overleaf project:
- first sync into a blank project;
- adopting an existing project;
- edits on one side, and edits on both sides (a clean merge and a conflict);
- the conflict-marker guard;
- figures sent one-way;
- deletions and renames;
- a missing base;
- a missing token and a wrong token.
