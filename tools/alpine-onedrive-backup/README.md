# Alpine OneDrive Backup

A small Alpine Linux server that backs up a folder you choose to **OneDrive**, on a schedule, and keeps old versions of anything that changes or is deleted.

It is a self-contained tool and is **not part of the e-Claim app**. It sits in this repo only for convenience, so you can move the folder anywhere.

## What you get

```
your folder  ──(rclone, nightly)──▶  OneDrive
                                       Backups/<name>/<folder>/current/            ← mirror of the folder
                                       Backups/<name>/<folder>/archive/<date>/     ← files that run changed or deleted
```

- **Pick the folder** with one setting (`SOURCE_DIR` in Docker, `onedrive-backup select` on a plain Alpine box).
- **Incremental**: after the first upload only new and changed files are sent.
- **History**: if you edit or delete a file, the previous copy is moved to `archive/<date>/` instead of being lost. Archives older than `RETENTION_DAYS` (default 30) are pruned.
- **Read-only access** to your files (in Docker the folder is mounted `:ro`).
- **Guards**: refuses to mirror an empty or missing folder (a disk that failed to mount would otherwise wipe the OneDrive mirror), runs only one backup at a time, rotates its log.
- **Restore** with one command, either the latest copy or a past version.

Two ways to run it. Both use the same script (`bin/onedrive-backup`).

| | Use when |
|---|---|
| **A. Docker** | You have Docker on any host and want an Alpine container to do the job. |
| **B. Alpine host** | You have a plain Alpine Linux server/VM (no Docker). |

---

## A. Docker

```bash
cd tools/alpine-onedrive-backup
cp .env.example .env
```

Edit `.env` and set **`SOURCE_DIR`** to the folder to back up (and `TZ`, `BACKUP_SCHEDULE` if you like). Then:

```bash
docker compose build
docker compose run --rm onedrive-backup onedrive-backup setup   # one-time OneDrive login (see "Connect OneDrive")
docker compose up -d
docker compose exec onedrive-backup onedrive-backup check       # everything green?
docker compose exec onedrive-backup onedrive-backup run         # first backup now (or wait for the schedule)
docker compose logs -f                                          # watch it
```

Settings live in `.env`. Your OneDrive login and the log are kept in `./data/` next to the compose file, so rebuilding the image loses nothing.

To change the folder: edit `SOURCE_DIR` and run `docker compose up -d`.

## B. Plain Alpine Linux

Copy this folder to the server, then as root:

```bash
cd alpine-onedrive-backup
./install-alpine.sh --folder /srv/files --schedule "15 2 * * *" --remote-path Backups/myserver
onedrive-backup setup      # one-time OneDrive login
onedrive-backup check      # verify
onedrive-backup run        # first backup now
```

The installer enables Alpine's `community` repository if it is commented out, installs `rclone`, installs the script to `/usr/local/bin`, writes `/etc/onedrive-backup/`, installs the cron entry and enables `crond` at boot. Re-running it keeps your settings.

Add or change folders any time:

```bash
onedrive-backup select /srv/photos          # add a folder
onedrive-backup select /srv/db-dumps dumps  # add a folder under a custom OneDrive name
onedrive-backup unselect photos             # stop backing one up (OneDrive copy is kept)
onedrive-backup sources                     # show the selection
```

## Connect OneDrive (one time, no browser needed on the server)

`onedrive-backup setup` opens rclone's interactive login. A server has no browser, so you sign in on another computer:

1. On the server, run `onedrive-backup setup` (Docker: `docker compose run --rm onedrive-backup onedrive-backup setup`).
2. Choose **n** (new remote) and name it `onedrive` (the default the tool expects). Storage type: **onedrive**. Leave client id/secret blank.
3. When asked *"Use web browser to automatically authenticate?"* answer **n**.
4. rclone prints `rclone authorize "onedrive"`. Run exactly that on **any computer with a browser and rclone installed**, sign in to Microsoft, and paste the long token it prints back into the server prompt.
5. Choose your account type (personal, business or SharePoint) and the drive, then confirm.

The token is stored in `rclone.conf` (mode 600) and refreshes itself. Treat that file like a password.

> **Heavy use:** rclone's built-in app registration is shared by every rclone user and can be throttled by Microsoft. For a large first upload, create your own app registration and enter its client id/secret during step 2 (see rclone's OneDrive documentation).

## Everyday commands

| Command | What it does |
|---|---|
| `onedrive-backup check` | Verifies rclone, the login, the folders, write access to OneDrive, the schedule, crond. Run this after setup. |
| `onedrive-backup run [--dry-run]` | Back up now. `--dry-run` shows what would happen and changes nothing. |
| `onedrive-backup status` | Last run result, schedule, recent log lines. Exits 1 if the last run failed. |
| `onedrive-backup list [folder]` | What is on OneDrive; with a folder name, its size and its archived versions. |
| `onedrive-backup restore <folder> <dest>` | Download the latest copy into `<dest>`. |
| `onedrive-backup schedule "30 3 * * 1-5"` | Change when it runs (`--show`, `--remove` also work). |

### Restore

```bash
onedrive-backup restore files /tmp/restore                       # everything, latest
onedrive-backup restore files /tmp/restore --path docs/2026      # only a sub-folder or one file
onedrive-backup list files                                       # shows archive stamps like 20261209T021500Z
onedrive-backup restore files /tmp/old --version 20261209T021500Z
```

`--version` restores what that night's run *replaced or deleted* (the files as they were just before that run). Restore refuses a non-empty destination unless you add `--force`; it never deletes anything.

## Settings

Plain Alpine: `/etc/onedrive-backup/backup.conf` (commented example in `conf/backup.conf.example`).
Docker: the same names as environment variables in `.env`.

| Setting | Default | Meaning |
|---|---|---|
| `REMOTE` | `onedrive` | rclone remote name |
| `REMOTE_PATH` | `Backups/<hostname>` | folder on OneDrive that holds the backups |
| `RETENTION_DAYS` | `30` | days to keep old versions (`0` = forever) |
| `BACKUP_SCHEDULE` / `schedule` | `15 2 * * *` | cron expression (minute hour day month weekday) |
| `TRANSFERS` | `4` | parallel uploads |
| `BWLIMIT` | off | e.g. `2M`, or `"08:00,512k 19:00,off"` |
| `EXTRA_FLAGS` | none | extra rclone flags, e.g. `--copy-links --max-size 2G` |
| `ALLOW_EMPTY_SOURCE` | `0` | `1` allows mirroring an empty folder |
| `HEALTHCHECK_URL` | none | pinged after success, `…/fail` after failure (healthchecks.io style) |

Files you do not want uploaded: edit `exclude.list` (`/etc/onedrive-backup/exclude.list`, or `data/config/exclude.list` in Docker). The default list skips office temp files, OS junk and `lost+found`.

## Things worth knowing

- **It mirrors.** `current/` always equals your folder, so a file you delete locally disappears from `current/` on the next run, but is kept in `archive/` for `RETENTION_DAYS`. If you need a longer safety net, raise `RETENTION_DAYS`.
- **Retention counts from the day of the backup run, not the file's age.** A file last edited years ago that you deleted yesterday is still kept for the full period.
- **Pruned archives and OneDrive's recycle bin.** Pruning deletes into OneDrive's recycle bin (it still counts toward quota until that empties). Mind your OneDrive storage: `current/` plus all archives count against it.
- **Symlinks are skipped** by default; add `EXTRA_FLAGS=--copy-links` to follow them.
- **File names:** OneDrive forbids some characters (`" * : < > ? | \`); rclone transparently rewrites them. Very long paths (over ~400 characters) cannot be stored by OneDrive and are reported as errors in the log.
- **Encryption:** the files are stored in OneDrive as they are. To encrypt them first, create an rclone `crypt` remote on top of your OneDrive remote (`rclone config`) and set `REMOTE` to its name.
- **Exit codes:** `run` returns 0 on success, 1 if any folder failed, 2 if another run was already in progress.
- **Logs:** `/var/log/onedrive-backup.log` (Docker: `data/state/backup.log`, also shown by `docker compose logs`).

## Tests

`tests/run_tests.sh` runs the real script against a real `rclone`, with a local folder standing in for OneDrive through an rclone `alias` remote. It covers mirroring, exclusions, dry runs, version history, retention (including the old-file-deleted-today case), the empty/missing-folder guards, locking and stale locks, restore (latest, sub-path, past version), the schedule editor, the health-check ping, log rotation and config validation.

```bash
sh tests/run_tests.sh                 # needs rclone on PATH, or RCLONE_BIN=/path/to/rclone
SH="busybox sh" sh tests/run_tests.sh # run the script under BusyBox ash, like Alpine does
```

The Microsoft login itself (`setup`) cannot be automated in a test; use `onedrive-backup check` on the real server.
