#!/bin/sh
# Test suite for onedrive-backup.
#
# Needs a real `rclone` on PATH (or RCLONE_BIN=/path/to/rclone). A local folder stands in for
# OneDrive through an rclone "alias" remote, so the real `rclone sync --backup-dir` logic is
# exercised end to end - only the Microsoft login is not.
#
#   sh tests/run_tests.sh            # uses `sh`
#   SH=dash sh tests/run_tests.sh    # pick the shell that runs onedrive-backup
#   SH="busybox sh" sh tests/run_tests.sh
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
BIN=$ROOT/bin/onedrive-backup
SH=${SH:-sh}
RCLONE_BIN=${RCLONE_BIN:-$(command -v rclone || true)}

[ -n "$RCLONE_BIN" ] && [ -x "$RCLONE_BIN" ] || { echo "SKIP: rclone not found (set RCLONE_BIN)"; exit 0; }

T=$(mktemp -d "${TMPDIR:-/tmp}/odb-test.XXXXXX")
cleanup() { [ -z "${BGPIDS:-}" ] || kill $BGPIDS 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT
BGPIDS=""

mkdir -p "$T/bin"
ln -s "$RCLONE_BIN" "$T/bin/rclone"
PATH=$T/bin:$PATH
export PATH

export ONEDRIVE_BACKUP_CONF_DIR=$T/conf
export ONEDRIVE_BACKUP_CRONTAB=$T/crontab
export ONEDRIVE_BACKUP_SELF=$BIN
export TMPDIR=$T
unset RCLONE_CONFIG

CLOUD=$T/cloud
STATE=$T/state
SRC=$T/src
BASE=$CLOUD/Backups/test
mkdir -p "$CLOUD" "$ONEDRIVE_BACKUP_CONF_DIR"

cat >"$ONEDRIVE_BACKUP_CONF_DIR/rclone.conf" <<EOF
[fake]
type = alias
remote = $CLOUD
EOF
cp "$ROOT/conf/exclude.list.example" "$ONEDRIVE_BACKUP_CONF_DIR/exclude.list"

# conf_set KEY VALUE  - later assignments win because backup.conf is sourced
conf_set() { printf '%s=%s\n' "$1" "$2" >>"$ONEDRIVE_BACKUP_CONF_DIR/backup.conf"; }
conf_reset() {
    cat >"$ONEDRIVE_BACKUP_CONF_DIR/backup.conf" <<EOF
REMOTE=fake
REMOTE_PATH=Backups/test
STATE_DIR=$STATE
LOG_FILE=$STATE/backup.log
RETENTION_DAYS=30
EOF
}
conf_reset

bk() { $SH "$BIN" "$@"; }

PASS=0; FAILN=0
ok()  { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
nok() { FAILN=$((FAILN + 1)); printf '  FAIL  %s\n' "$1"; [ -z "${2:-}" ] || printf '        %s\n' "$2" | head -n 6; }
check()     { _d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$_d"; else nok "$_d"; fi; }
check_not() { _d=$1; shift; if "$@" >/dev/null 2>&1; then nok "$_d"; else ok "$_d"; fi; }
section() { printf '\n%s\n' "$1"; }

# run onedrive-backup, remember output + exit code
RC=0; OUT=
run() { OUT=$(bk "$@" 2>&1); RC=$?; }
out_has() { printf '%s' "$OUT" | grep -q -- "$1"; }
file_has() { grep -q -- "$2" "$1" 2>/dev/null; }
same_tree() { diff -r -x junk.tmp "$1" "$2" >/dev/null 2>&1; }
latest_archive() { ls "$BASE/$1/archive" 2>/dev/null | sort | tail -n 1; }
count_archives() { ls "$BASE/$1/archive" 2>/dev/null | wc -l | tr -d ' '; }

# ---------------------------------------------------------------- fixtures
mkdir -p "$SRC/docs" "$SRC/emptydir" "$SRC/big"
printf 'original a\n' >"$SRC/a.txt"
printf 'report body\n' >"$SRC/docs/report 2026.txt"
UNI=$(printf 'caf\303\251.txt')   # "café.txt" in UTF-8
printf 'unicode body\n' >"$SRC/docs/$UNI"
printf 'hidden\n' >"$SRC/.hidden"
printf 'temp\n' >"$SRC/junk.tmp"
dd if=/dev/urandom of="$SRC/big/data.bin" bs=1024 count=200 2>/dev/null

section "syntax"
check "onedrive-backup parses"       $SH -n "$BIN"
check "install-alpine.sh parses"     $SH -n "$ROOT/install-alpine.sh"
check "docker/entrypoint.sh parses"  $SH -n "$ROOT/docker/entrypoint.sh"
check "tests parse"                  $SH -n "$HERE/run_tests.sh"

section "usage"
run;            [ $RC -eq 64 ] && ok "no arguments -> usage, exit 64" || nok "no arguments -> exit 64" "rc=$RC"
run bogus;      [ $RC -eq 64 ] && ok "unknown command -> exit 64"     || nok "unknown command -> exit 64" "rc=$RC"
run help;       [ $RC -eq 0 ] && out_has "select <folder>" && ok "help lists commands" || nok "help"
run version;    [ $RC -eq 0 ] && out_has "onedrive-backup" && ok "version" || nok "version"

section "selecting folders"
run sources;    [ $RC -ne 0 ] && out_has "no folders selected" && ok "sources before select -> helpful error" || nok "sources before select" "$OUT"
run run;        [ $RC -ne 0 ] && out_has "no folders selected" && ok "run before select -> refuses" || nok "run before select" "$OUT"
run select "$T/nope";   [ $RC -ne 0 ] && ok "select missing folder fails" || nok "select missing folder fails"
run select /;           [ $RC -ne 0 ] && ok "select / is refused"        || nok "select / is refused"
run select "$SRC";      [ $RC -eq 0 ] && ok "select folder" || nok "select folder" "$OUT"
run select "$SRC";      [ $RC -eq 0 ] && out_has "Already selected" && ok "selecting twice is a no-op" || nok "selecting twice" "$OUT"
[ "$(grep -c . "$ONEDRIVE_BACKUP_CONF_DIR/sources.list")" -eq 1 ] && ok "sources.list has exactly one entry" || nok "sources.list has exactly one entry"
run sources;    out_has "$SRC" && ok "sources shows the folder" || nok "sources shows the folder" "$OUT"

mkdir -p "$T/x/data" "$T/y/data" "$T/my docs"
printf 'x\n' >"$T/x/data/f"; printf 'y\n' >"$T/y/data/f"; printf 'spaced\n' >"$T/my docs/s.txt"
run select "$T/x/data";           [ $RC -eq 0 ] && ok "select x/data" || nok "select x/data" "$OUT"
run select "$T/y/data";           [ $RC -ne 0 ] && out_has "label" && ok "same folder name twice -> label collision refused" || nok "label collision" "$OUT"
[ "$(grep -c . "$ONEDRIVE_BACKUP_CONF_DIR/sources.list")" -eq 2 ] && ok "refused select left sources.list unchanged" || nok "refused select left sources.list unchanged"
run select "$T/y/data" data2;     [ $RC -eq 0 ] && ok "explicit label resolves the collision" || nok "explicit label" "$OUT"
run select "$T/my docs";          [ $RC -eq 0 ] && ok "select folder with a space in its name" || nok "select spaced folder" "$OUT"
run unselect data2;               [ $RC -eq 0 ] && ok "unselect by label" || nok "unselect by label" "$OUT"
run unselect "$T/x/data";         [ $RC -eq 0 ] && ok "unselect by path"  || nok "unselect by path" "$OUT"
run unselect nothing-here;        [ $RC -ne 0 ] && ok "unselect unknown -> error" || nok "unselect unknown"

section "first backup"
run run
[ $RC -eq 0 ] && ok "run succeeds" || nok "run succeeds" "$OUT"
check "src mirrored to OneDrive/current (names with spaces, unicode, hidden files)"  same_tree "$SRC" "$BASE/src/current"
check "empty directory was mirrored"        test -d "$BASE/src/current/emptydir"
check_not "excluded junk.tmp was not uploaded"   test -e "$BASE/src/current/junk.tmp"
check "folder with a space in its name was uploaded" test -f "$BASE/my docs/current/s.txt"
check "last_run says success"               file_has "$STATE/last_run" "^result=success"
check "log recorded the run"                file_has "$STATE/backup.log" "backup finished: 2 folder"
check_not "lock directory removed after run"     test -d "$STATE/run.lock"
check "no archive yet (nothing replaced)"   test "$(count_archives src)" = 0
run status;     [ $RC -eq 0 ] && out_has "result=success" && ok "status reports success" || nok "status" "$OUT"
run unselect "my docs"; [ $RC -eq 0 ] && ok "unselect spaced label" || nok "unselect spaced label" "$OUT"

section "dry run"
printf 'brand new\n' >"$SRC/new.txt"
run run --dry-run
[ $RC -eq 0 ] && ok "dry-run succeeds" || nok "dry-run succeeds" "$OUT"
check_not "dry-run uploaded nothing"        test -e "$BASE/src/current/new.txt"

section "changes, deletions and version history"
sleep 1
printf 'edited a\n' >"$SRC/a.txt"
rm "$SRC/docs/report 2026.txt"
run run
[ $RC -eq 0 ] && ok "second run succeeds" || nok "second run succeeds" "$OUT"
check "current mirrors the new state"       same_tree "$SRC" "$BASE/src/current"
check "new file uploaded"                   test -f "$BASE/src/current/new.txt"
check "deleted file removed from current"   test ! -e "$BASE/src/current/docs/report 2026.txt"
A1=$(latest_archive src)
[ -n "$A1" ] && ok "an archive folder was created ($A1)" || nok "an archive folder was created"
check "archive holds the OLD version of the edited file"  file_has "$BASE/src/archive/$A1/a.txt" "original a"
check "archive holds the DELETED file"      test -f "$BASE/src/archive/$A1/docs/report 2026.txt"

section "retention is by archive date, not file mtime"
printf 'old doc\n' >"$SRC/old-doc.txt"; touch -d '2019-01-01 00:00:00' "$SRC/old-doc.txt"
sleep 1; run run;                [ $RC -eq 0 ] || nok "run with old-mtime file" "$OUT"
rm "$SRC/old-doc.txt"
sleep 1; run run;                [ $RC -eq 0 ] || nok "run after deleting old-mtime file" "$OUT"
A2=$(latest_archive src)
check "file last edited in 2019 but deleted just now is archived" test -f "$BASE/src/archive/$A2/old-doc.txt"
sleep 1; run run
check "...and survives the prune that follows a later run"        test -f "$BASE/src/archive/$A2/old-doc.txt"

mkdir -p "$BASE/src/archive/20200101T000000Z" "$BASE/src/archive/not-a-stamp"
printf 'ancient\n' >"$BASE/src/archive/20200101T000000Z/ancient.txt"
printf 'mine\n' >"$BASE/src/archive/not-a-stamp/keep.txt"
RECENT=$(date -u -d '@'"$(( $(date +%s) - 86400 ))" +%Y%m%dT%H%M%SZ)
mkdir -p "$BASE/src/archive/$RECENT"; printf 'yesterday\n' >"$BASE/src/archive/$RECENT/y.txt"
sleep 1; run run
[ $RC -eq 0 ] || nok "run for prune" "$OUT"
check_not "archive older than RETENTION_DAYS is pruned"     test -e "$BASE/src/archive/20200101T000000Z"
check "archive from yesterday is kept"                      test -f "$BASE/src/archive/$RECENT/y.txt"
check "folders that are not run stamps are never touched"   test -f "$BASE/src/archive/not-a-stamp/keep.txt"
mkdir -p "$BASE/src/archive/20200101T000000Z"; printf 'ancient\n' >"$BASE/src/archive/20200101T000000Z/ancient.txt"
conf_set RETENTION_DAYS 0
sleep 1; run run
check "RETENTION_DAYS=0 keeps everything"                   test -f "$BASE/src/archive/20200101T000000Z/ancient.txt"
conf_reset

section "safety: empty or missing source"
mkdir -p "$T/empty"
run select "$T/empty";  [ $RC -eq 0 ] || nok "select empty folder" "$OUT"
BEFORE=$(find "$BASE/src/current" -type f | wc -l | tr -d ' ')
sleep 1; run run
[ $RC -eq 1 ] && ok "empty folder -> run reports failure (exit 1)" || nok "empty folder -> exit 1" "rc=$RC $OUT"
out_has "is empty" && ok "message explains why" || nok "message explains why" "$OUT"
check_not "nothing was created on OneDrive for the empty folder"  test -e "$BASE/empty"
[ "$(find "$BASE/src/current" -type f | wc -l | tr -d ' ')" = "$BEFORE" ] && ok "the healthy folder was still backed up" || nok "healthy folder unaffected"
check "status records the failure"                  file_has "$STATE/last_run" "^result=failed"
check "status records 1 ok / 1 failed"              file_has "$STATE/last_run" "^folders_failed=1"
run status;  [ $RC -eq 1 ] && ok "status exits 1 after a failed run" || nok "status exit code" "rc=$RC"
conf_set ALLOW_EMPTY_SOURCE 1
sleep 1; run run;  [ $RC -eq 0 ] && ok "ALLOW_EMPTY_SOURCE=1 overrides the guard" || nok "ALLOW_EMPTY_SOURCE=1" "$OUT"
conf_reset
run unselect "$T/empty"

mkdir -p "$T/gone"; printf 'g\n' >"$T/gone/g"
run select "$T/gone"; rm -rf "$T/gone"
sleep 1; run run
[ $RC -eq 1 ] && out_has "missing" && ok "unmounted/missing folder -> failure, clear message" || nok "missing folder" "rc=$RC $OUT"
run unselect gone

section "locking"
if [ -r "/proc/$$/cmdline" ]; then
    mkdir -p "$STATE/run.lock"
    sh -c 'sleep 30; :' onedrive-backup & HOLD=$!; BGPIDS="$HOLD"
    printf '%s\n' "$HOLD" >"$STATE/run.lock/pid"
    run run;  [ $RC -eq 2 ] && out_has "already running" && ok "second run refused while one is running (exit 2)" || nok "lock refusal" "rc=$RC $OUT"
    [ -d "$STATE/run.lock" ] && ok "the running job's lock was left alone" || nok "lock was removed by the refused run"
    kill "$HOLD" 2>/dev/null; wait "$HOLD" 2>/dev/null; BGPIDS=""
    printf '999999\n' >"$STATE/run.lock/pid"
    run run;  [ $RC -eq 0 ] && out_has "stale lock" && ok "stale lock (dead pid) is cleared and the run proceeds" || nok "stale lock" "rc=$RC $OUT"
    mkdir -p "$STATE/run.lock"; sleep 30 & OTHER=$!; BGPIDS="$OTHER"
    printf '%s\n' "$OTHER" >"$STATE/run.lock/pid"
    run run;  [ $RC -eq 0 ] && ok "lock whose pid was reused by another program is treated as stale" || nok "pid-reuse lock" "rc=$RC $OUT"
    kill "$OTHER" 2>/dev/null; wait "$OTHER" 2>/dev/null; BGPIDS=""
else
    echo "  skip  locking tests need /proc"
fi

section "restore"
run restore src "$T/r1"
[ $RC -eq 0 ] && ok "restore latest into a new folder" || nok "restore latest" "$OUT"
check "restored tree equals the source"             same_tree "$SRC" "$T/r1"
run restore src "$T/r1";  [ $RC -ne 0 ] && out_has "not empty" && ok "restore into a non-empty folder is refused" || nok "non-empty restore guard" "$OUT"
run restore src "$T/r1" --force;  [ $RC -eq 0 ] && ok "--force allows it" || nok "--force" "$OUT"
run restore src "$T/r2" --path docs
[ $RC -eq 0 ] && ok "restore a sub-folder" || nok "restore sub-folder" "$OUT"
check "only that sub-folder came back"              test -f "$T/r2/$UNI" -a ! -e "$T/r2/a.txt"
run restore src "$T/r3" --version "$A1"
[ $RC -eq 0 ] && ok "restore a past version" || nok "restore --version" "$OUT"
check "past version contains the old file contents" file_has "$T/r3/a.txt" "original a"
check "past version contains the file deleted in that run" test -f "$T/r3/docs/report 2026.txt"
run restore src "$T/r4" --path a.txt
[ $RC -eq 0 ] && check "restore a single file" test -f "$T/r4/a.txt" || nok "restore single file" "$OUT"
run restore nosuchlabel "$T/r5"
[ $RC -ne 0 ] && ok "restore of an unknown label fails" || nok "unknown label restore"

section "list"
run list;       [ $RC -eq 0 ] && out_has "src" && ok "list shows backed-up folders" || nok "list" "$OUT"
run list src;   [ $RC -eq 0 ] && out_has "$A1" && ok "list <label> shows archived versions" || nok "list label" "$OUT"

section "options: exclude, extra flags, bandwidth"
mkdir -p "$T/flags"; printf 'tiny\n' >"$T/flags/small.txt"; dd if=/dev/zero of="$T/flags/large.bin" bs=1024 count=8 2>/dev/null
run select "$T/flags";  conf_set EXTRA_FLAGS "'--max-size 1k'"
run run
[ $RC -eq 0 ] && ok "run with EXTRA_FLAGS" || nok "run with EXTRA_FLAGS" "$OUT"
check "small file uploaded"                         test -f "$BASE/flags/current/small.txt"
check_not "file over --max-size skipped"            test -e "$BASE/flags/current/large.bin"
conf_reset; conf_set BWLIMIT 10M
sleep 1; run run;   [ $RC -eq 0 ] && ok "run with BWLIMIT" || nok "run with BWLIMIT" "$OUT"
conf_reset
run unselect flags

section "healthcheck ping"
cat >"$T/bin/wget" <<EOF
#!/bin/sh
for a in "\$@"; do last=\$a; done
echo "\$last" >>"$T/pings"
EOF
chmod +x "$T/bin/wget"
conf_set HEALTHCHECK_URL "https://hc.example/uuid"
sleep 1; run run
check "success pings the base URL"                  file_has "$T/pings" "^https://hc.example/uuid\$"
mkdir -p "$T/empty2"; run select "$T/empty2"
sleep 1; run run
check "failure pings URL/fail"                      file_has "$T/pings" "^https://hc.example/uuid/fail\$"
run unselect "$T/empty2"; conf_reset; rm -f "$T/bin/wget"

section "log rotation"
dd if=/dev/zero bs=1024 count=5300 2>/dev/null >>"$STATE/backup.log"
sleep 1; run run
check "oversized log rotated to .1"                 test -f "$STATE/backup.log.1"
check "fresh log still receives output"             file_has "$STATE/backup.log" "backup started"

section "configuration errors"
conf_set RETENTION_DAYS abc
run run;  [ $RC -ne 0 ] && out_has "RETENTION_DAYS" && ok "bad RETENTION_DAYS rejected" || nok "bad RETENTION_DAYS" "$OUT"
conf_reset; conf_set TRANSFERS 0
run run;  [ $RC -ne 0 ] && out_has "TRANSFERS" && ok "bad TRANSFERS rejected" || nok "bad TRANSFERS" "$OUT"
conf_reset

section "check command"
run check
out_has "can reach OneDrive" && ok "check: reaches the remote"        || nok "check: reaches the remote" "$OUT"
out_has "can write to OneDrive folder" && ok "check: can write"       || nok "check: can write" "$OUT"
out_has "folder readable" && ok "check: folders readable"             || nok "check: folders readable" "$OUT"
conf_set REMOTE doesnotexist
run check;  [ $RC -ne 0 ] && out_has "not found" && ok "check: unknown remote -> FAIL with fix hint" || nok "check: unknown remote" "$OUT"
conf_reset

section "schedule"
printf '0 0 * * * echo keep-me\n' >"$ONEDRIVE_BACKUP_CRONTAB"
run schedule "15 2 * * *";   [ $RC -eq 0 ] && ok "install a schedule" || nok "install a schedule" "$OUT"
run schedule "30 3 * * 1-5"; [ $RC -eq 0 ] && ok "change the schedule" || nok "change the schedule" "$OUT"
[ "$(grep -c 'onedrive-backup$' "$ONEDRIVE_BACKUP_CRONTAB")" -eq 1 ] && ok "exactly one backup line after re-scheduling" || nok "exactly one backup line"
check "the schedule is the new one"                 file_has "$ONEDRIVE_BACKUP_CRONTAB" "^30 3 \* \* 1-5 "
check "other cron jobs are preserved"               file_has "$ONEDRIVE_BACKUP_CRONTAB" "keep-me"
check "cron line points at the config dir"          file_has "$ONEDRIVE_BACKUP_CRONTAB" "ONEDRIVE_BACKUP_CONF_DIR='$ONEDRIVE_BACKUP_CONF_DIR'"
check "crontab mode is 600"                         test "$(stat -c %a "$ONEDRIVE_BACKUP_CRONTAB")" = 600
run schedule --show;         out_has "30 3" && ok "schedule --show" || nok "schedule --show" "$OUT"
run schedule "banana";       [ $RC -ne 0 ] && ok "garbage schedule rejected" || nok "garbage schedule"
run schedule "1 2 3 4";      [ $RC -ne 0 ] && ok "4-field schedule rejected" || nok "4-field schedule"
run schedule "* * * * * *";  [ $RC -ne 0 ] && ok "6-field schedule rejected" || nok "6-field schedule"
run schedule --remove;       [ $RC -eq 0 ] && ok "schedule --remove" || nok "schedule --remove" "$OUT"
check "removed our line only"                       file_has "$ONEDRIVE_BACKUP_CRONTAB" "keep-me"
check_not "backup line is gone"                     file_has "$ONEDRIVE_BACKUP_CRONTAB" "onedrive-backup\$"

printf '\n%s passed, %s failed\n' "$PASS" "$FAILN"
[ "$FAILN" -eq 0 ]
