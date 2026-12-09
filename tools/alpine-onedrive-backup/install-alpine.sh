#!/bin/sh
# Install the OneDrive backup on a plain Alpine Linux server (no Docker needed).
#
#   ./install-alpine.sh --folder /srv/files [--folder /other] [--schedule "15 2 * * *"] [--remote-path Backups/myserver]
#
# Run as root. Safe to re-run: existing settings are kept.
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
CONF_DIR=${ONEDRIVE_BACKUP_CONF_DIR:-/etc/onedrive-backup}
BIN=/usr/local/bin/onedrive-backup
SCHEDULE="15 2 * * *"
REMOTE_PATH_ARG=""
FOLDERS=""

say() { printf '==> %s\n' "$*"; }
fail() { printf 'install-alpine.sh: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<EOF
Usage: $0 [--folder DIR]... [--schedule "CRON"] [--remote-path PATH]

  --folder DIR         folder to back up (repeatable). Asked for if omitted.
  --schedule "CRON"    when to run, default "15 2 * * *" (02:15 every day)
  --remote-path PATH   OneDrive folder for the backups, default Backups/<hostname>
EOF
}

while [ $# -gt 0 ]; do
    case $1 in
        --folder)      [ $# -ge 2 ] || fail "--folder needs a value";      FOLDERS="$FOLDERS$2
"; shift ;;
        --schedule)    [ $# -ge 2 ] || fail "--schedule needs a value";    SCHEDULE=$2; shift ;;
        --remote-path) [ $# -ge 2 ] || fail "--remote-path needs a value"; REMOTE_PATH_ARG=$2; shift ;;
        -h|--help)     usage; exit 0 ;;
        *)             usage >&2; fail "unknown option: $1" ;;
    esac
    shift
done

[ "$(id -u)" -eq 0 ] || fail "run as root (try: doas sh $0 ...  or  su -c)"
command -v apk >/dev/null 2>&1 || fail "this installer is for Alpine Linux (apk not found)"
[ -f "$HERE/bin/onedrive-backup" ] || fail "run it from the alpine-onedrive-backup folder (bin/onedrive-backup not found)"

# --- ask for a folder if none was given and we have a terminal -------------
if [ -z "$FOLDERS" ] && [ -t 0 ]; then
    printf 'Folder to back up (absolute path): '
    read -r answer
    [ -z "$answer" ] || FOLDERS="$answer
"
fi
[ -n "$FOLDERS" ] || say "no --folder given; add one later with: onedrive-backup select /path/to/folder"

# --- rclone lives in Alpine's 'community' repository ------------------------
if ! grep -qE '^[^#].*/community/?$' /etc/apk/repositories; then
    if grep -qE '^#.*/community/?$' /etc/apk/repositories; then
        say "enabling the 'community' repository in /etc/apk/repositories (rclone is packaged there)"
        sed -i -E 's|^#(.*/community/?)$|\1|' /etc/apk/repositories
    else
        fail "no 'community' repository in /etc/apk/repositories - add it (rclone is packaged there) and re-run"
    fi
fi

say "installing packages: rclone tzdata ca-certificates"
apk update >/dev/null
apk add --no-cache rclone tzdata ca-certificates

say "installing $BIN"
install -D -m 0755 "$HERE/bin/onedrive-backup" "$BIN"

say "preparing $CONF_DIR"
mkdir -p "$CONF_DIR"
chmod 700 "$CONF_DIR"
[ -e "$CONF_DIR/backup.conf" ]  || install -m 0640 "$HERE/conf/backup.conf.example"  "$CONF_DIR/backup.conf"
[ -e "$CONF_DIR/exclude.list" ] || install -m 0640 "$HERE/conf/exclude.list.example" "$CONF_DIR/exclude.list"
if [ -n "$REMOTE_PATH_ARG" ]; then
    sed -i '/^REMOTE_PATH=/d' "$CONF_DIR/backup.conf"
    printf 'REMOTE_PATH=%s\n' "$REMOTE_PATH_ARG" >>"$CONF_DIR/backup.conf"
fi

printf '%s' "$FOLDERS" | while IFS= read -r f; do
    [ -z "$f" ] || "$BIN" select "$f"
done

say "scheduling: $SCHEDULE"
"$BIN" schedule "$SCHEDULE"

if command -v rc-update >/dev/null 2>&1; then
    rc-update add crond default >/dev/null 2>&1 || true
    rc-service crond start >/dev/null 2>&1 || rc-service crond restart >/dev/null 2>&1 || true
    say "crond enabled at boot and started"
else
    say "OpenRC not found - make sure crond is running (busybox: crond -b)"
fi

cat <<EOF

Installed. Remaining steps:

  1. Connect your OneDrive (one time):      onedrive-backup setup
  2. Verify everything:                     onedrive-backup check
  3. Try a first backup now:                onedrive-backup run
  4. See what it did:                       onedrive-backup status

Selected folders:
$("$BIN" sources 2>&1 || true)
EOF
