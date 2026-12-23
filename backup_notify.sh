#!/usr/bin/env bash
#
# backup_notify.sh - Back up a directory and report the result to a webhook.
#
# Exit codes:
#   0 = success
#   1 = archive failure (or any other error: config, destination, lock)
#   2 = source directory not found
#   3 = not enough disk space

# Strict mode:
#   -e           stop when a command fails
#   -u           stop when an undefined variable is used
#   -o pipefail  a pipeline fails if any command in it fails
#   -E           functions also trigger the ERR trap defined below
set -Eeuo pipefail

# cron provides a very small PATH, so we define our own.
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# New files are readable by their owner only: a site backup can hold passwords.
umask 077

readonly EXIT_ARCHIVE=1
readonly EXIT_SOURCE=2
readonly EXIT_SPACE=3

# ---------------------------------------------------------------------------
# Default values. The configuration file can replace them.
# ---------------------------------------------------------------------------
# BACKUP_NOTIFY_CONF lets the tests use another configuration file.
CONFIG_FILE="${BACKUP_NOTIFY_CONF:-/etc/backup-notify.conf}"
SOURCE_DIR="/var/www"
DEST_DIR="/var/backups/www"
LOG_FILE="/var/log/backup_notify.log"
LOCK_FILE="/run/backup_notify.lock"
RETENTION_DAYS=30
MIN_FREE_KB=1048576            # 1 GB, in kilobytes
WEBHOOK_URL=""
WEBHOOK_TYPE="discord"         # discord or slack

# Path of the unfinished archive, removed by cleanup() if the script stops.
PARTIAL_FILE=""

# ---------------------------------------------------------------------------
# Functions
# ---------------------------------------------------------------------------

# log LEVEL MESSAGE - Write a dated line to the log file.
log() {
    local line
    line="$(date '+%Y-%m-%d %H:%M:%S') [$1] $2"

    # If the log file is not writable, use stderr so the message is not lost.
    if ! printf '%s\n' "$line" 2>/dev/null >>"$LOG_FILE"; then
        printf '%s\n' "$line" >&2
    elif [[ -t 1 ]]; then
        # Also show the line when a person runs the script in a terminal.
        printf '%s\n' "$line"
    fi
}

# json_escape TEXT - Make a text safe to put inside a JSON string.
json_escape() {
    local text="$1"
    text="${text//\\/\\\\}"
    text="${text//\"/\\\"}"
    text="${text//$'\n'/ }"
    text="${text//$'\r'/ }"
    text="${text//$'\t'/ }"
    printf '%s' "$text"
}

# notify MESSAGE - Send a message to the webhook.
# It always returns 0: a broken webhook must never make the backup fail.
notify() {
    local field="content"      # Discord expects "content"
    local payload http_code

    # Name the file in the message: editing the wrong copy is an easy mistake.
    if [[ -z "$WEBHOOK_URL" || "$WEBHOOK_URL" == *CHANGE_ME* ]]; then
        log WARN "WEBHOOK_URL is not set in $CONFIG_FILE, notification not sent"
        return 0
    fi

    if [[ "$WEBHOOK_TYPE" == "slack" ]]; then
        field="text"           # Slack expects "text"
    fi
    payload="{\"$field\": \"$(json_escape "$1")\"}"

    # The URL is a secret. We give it to curl through stdin (--config -)
    # because command arguments are visible to every user with "ps".
    # curl prints the HTTP code of the answer (000 = no answer at all).
    if http_code="$(printf 'url = "%s"\n' "$WEBHOOK_URL" | curl --config - \
        --silent --fail --output /dev/null --max-time 10 \
        --write-out '%{http_code}' \
        --header 'Content-Type: application/json' \
        --data "$payload")"; then
        log INFO "Notification sent"
    else
        log WARN "Webhook unavailable (HTTP $http_code), notification not sent"
    fi
    return 0
}

# fail CODE REASON - Log the error, notify the team and stop the script.
fail() {
    trap - ERR
    log ERROR "$2"
    notify "[FAILED] Backup of $SOURCE_DIR on ${HOSTNAME:-server}: $2"
    exit "$1"
}

# cleanup - Runs every time the script ends. Removes an unfinished archive.
cleanup() {
    if [[ -n "$PARTIAL_FILE" ]]; then
        rm -f -- "$PARTIAL_FILE"
    fi
}

# load_config - Read the external configuration file.
load_config() {
    if [[ ! -r "$CONFIG_FILE" ]]; then
        fail "$EXIT_ARCHIVE" "Configuration file missing or unreadable: $CONFIG_FILE"
    fi

    # shellcheck source=/dev/null
    source "$CONFIG_FILE"

    # The file contains a secret, so warn if other users could read it.
    if [[ "$(stat -c '%a' "$CONFIG_FILE")" != "600" ]]; then
        log WARN "$CONFIG_FILE should have mode 600"
    fi

    # A bad number here could delete recent backups, so check it.
    if [[ ! "$RETENTION_DAYS" =~ ^[1-9][0-9]*$ || ! "$MIN_FREE_KB" =~ ^[0-9]+$ ]]; then
        fail "$EXIT_ARCHIVE" "RETENTION_DAYS and MIN_FREE_KB must be whole numbers"
    fi
}

# acquire_lock - Allow only one running copy of the script.
acquire_lock() {
    # File descriptor 9 stays open until the script ends. The system then
    # releases the lock by itself, even after a crash.
    if ! { exec 9>"$LOCK_FILE"; } 2>/dev/null; then
        fail "$EXIT_ARCHIVE" "Cannot open lock file: $LOCK_FILE"
    fi
    # -n = do not wait if the lock is already taken.
    if ! flock -n 9; then
        fail "$EXIT_ARCHIVE" "Another backup is already running"
    fi
}

# check_requirements - Check source, destination and free space.
check_requirements() {
    local source_real dest_real free_kb

    if [[ ! -d "$SOURCE_DIR" ]]; then
        fail "$EXIT_SOURCE" "Source directory not found: $SOURCE_DIR"
    fi

    # We do not create the destination: if it is a disk that is not mounted,
    # creating it would hide the problem.
    if [[ ! -d "$DEST_DIR" || ! -w "$DEST_DIR" ]]; then
        fail "$EXIT_ARCHIVE" "Destination missing or not writable: $DEST_DIR"
    fi

    # If the destination were inside the source, each backup would contain
    # all the previous ones.
    source_real="$(cd "$SOURCE_DIR" && pwd -P)" ||
        fail "$EXIT_ARCHIVE" "Cannot enter source directory: $SOURCE_DIR"
    dest_real="$(cd "$DEST_DIR" && pwd -P)" ||
        fail "$EXIT_ARCHIVE" "Cannot enter destination: $DEST_DIR"
    if [[ "$dest_real/" == "${source_real%/}/"* ]]; then
        fail "$EXIT_ARCHIVE" "Destination must not be inside the source"
    fi

    # Second line, fourth column of df = available space in kilobytes.
    free_kb="$(df -Pk "$DEST_DIR" | awk 'NR == 2 { print $4 }')"
    if (( free_kb < MIN_FREE_KB )); then
        fail "$EXIT_SPACE" "Not enough disk space: $((free_kb / 1024)) MB free, $((MIN_FREE_KB / 1024)) MB needed"
    fi
    log INFO "Checks passed, $((free_kb / 1024)) MB free"
}

# create_archive FILE - Compress the source directory into FILE.
create_archive() {
    local archive="$1"
    local tar_output
    local tar_code=0

    # Work on a ".partial" file, so an incomplete archive never looks valid.
    PARTIAL_FILE="$archive.partial"

    # -C moves into the source first, so the archive has relative paths.
    tar_output="$(tar -czf "$PARTIAL_FILE" -C "$SOURCE_DIR" . 2>&1)" || tar_code=$?

    # tar returns 1 when a file changed during the backup. This is normal on
    # a live site and the archive is usable. 2 or more is a real error.
    if (( tar_code == 1 )); then
        log WARN "Some files changed during the backup: ${tar_output//$'\n'/ }"
    elif (( tar_code > 1 )); then
        fail "$EXIT_ARCHIVE" "tar failed (code $tar_code): ${tar_output:0:500}"
    fi

    mv -- "$PARTIAL_FILE" "$archive" ||
        fail "$EXIT_ARCHIVE" "Cannot rename the archive to $archive"
    PARTIAL_FILE=""
}

# rotate_archives NAME - Delete archives of NAME older than RETENTION_DAYS.
rotate_archives() {
    local deleted

    # -mmin counts minutes. "-mtime +30" would only match after 31 days.
    # The name filter protects any other file stored in the directory.
    if deleted="$(find "$DEST_DIR" -maxdepth 1 -type f -name "$1_*.tar.gz" \
        -mmin "+$((RETENTION_DAYS * 24 * 60))" -print -delete)"; then
        if [[ -n "$deleted" ]]; then
            log INFO "Old archives deleted: ${deleted//$'\n'/ }"
        fi
    else
        # The new backup is fine, so this is only a warning.
        log WARN "Rotation of old archives failed"
    fi
}

# ---------------------------------------------------------------------------
# Main program
# ---------------------------------------------------------------------------
main() {
    local name archive size

    trap cleanup EXIT
    # Safety net: report any error that we did not plan for.
    trap 'fail "$EXIT_ARCHIVE" "Unexpected error at line $LINENO"' ERR

    load_config
    acquire_lock
    log INFO "Backup of $SOURCE_DIR started"
    check_requirements

    name="$(basename "$SOURCE_DIR")"
    archive="$DEST_DIR/${name}_$(date '+%Y-%m-%d_%H-%M-%S').tar.gz"

    create_archive "$archive"
    size="$(du -h "$archive" | awk '{ print $1 }')"
    log INFO "Archive created: $archive ($size)"

    # Rotation runs only after a successful backup, so a series of failures
    # can never delete the last good archives.
    rotate_archives "$name"

    notify "[SUCCESS] Backup on ${HOSTNAME:-server}: $(basename "$archive") ($size)"
    log INFO "Backup finished"
}

main "$@"
