#!/usr/bin/env bash
#
# setup.sh - Install, remove or locate backup_notify.
#
#   sudo bash setup.sh install          install or update
#   sudo bash setup.sh uninstall        remove the program, keep your data
#   sudo bash setup.sh uninstall -all   also delete settings, log and backups
#   sudo bash setup.sh where            show where every file is

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# The tests set SETUP_ROOT to install in a temporary directory.
ROOT="${SETUP_ROOT:-}"
SCRIPT_PATH="$ROOT/usr/local/bin/backup_notify.sh"
CONFIG_PATH="$ROOT/etc/backup-notify.conf"
CRON_PATH="$ROOT/etc/cron.d/backup-notify"

# Same default values as backup_notify.sh. The configuration replaces them.
SOURCE_DIR="/var/www"
DEST_DIR="/var/backups/www"
LOG_FILE="/var/log/backup_notify.log"
LOCK_FILE="/run/backup_notify.lock"

usage() {
    cat <<'TEXT'
Usage: sudo bash setup.sh COMMAND

  install          Install or update the program (your settings are kept)
  uninstall        Remove the program, keep settings, log and backups
  uninstall -all   Remove everything, including settings, log and backups
  where            Show where every file and folder is
  help             Show this help
TEXT
}

die() {
    echo "Error: $1" >&2
    exit 1
}

need_root() {
    if [[ -z "$ROOT" && "$EUID" -ne 0 ]]; then
        die "run this command with sudo"
    fi
}

# read_config - Load the installed settings, to know the real paths.
read_config() {
    if [[ -r "$CONFIG_PATH" ]]; then
        # shellcheck source=/dev/null
        source "$CONFIG_PATH"
    fi
}

# create_config - Create the settings file, only if there is none yet.
create_config() {
    local project_config="$PROJECT_DIR/backup-notify.conf"
    local url="" type="discord"

    if [[ -e "$CONFIG_PATH" ]]; then
        echo "Settings kept: $CONFIG_PATH"
        # Editing the project copy has no effect, so point out a difference.
        if [[ -f "$project_config" ]] && ! cmp -s "$project_config" "$CONFIG_PATH"; then
            echo "Note: $project_config is different and is NOT used."
            echo "      To use it: sudo install -m 600 '$project_config' $CONFIG_PATH"
        fi
        return 0
    fi

    if [[ -f "$project_config" ]]; then
        install -D -m 600 "$project_config" "$CONFIG_PATH"
        echo "Settings copied from $project_config"
        return 0
    fi

    echo "Paste your Discord or Slack webhook URL, then press Enter."
    echo "(Press Enter alone to do it later.)"
    read -r url || true
    if [[ -z "$url" ]]; then
        install -D -m 600 "$PROJECT_DIR/backup-notify.conf.example" "$CONFIG_PATH"
        echo "No URL given. Add it later: sudo nano $CONFIG_PATH"
        return 0
    fi

    # The settings file is executed by Bash, so accept only safe characters.
    if [[ ! "$url" =~ ^https://[A-Za-z0-9./_-]+$ ]]; then
        die "this is not a valid webhook URL"
    fi
    if [[ "$url" == https://hooks.slack.com/* ]]; then
        type="slack"
    fi
    # Copy the example, but replace its two webhook lines.
    {
        grep -v '^WEBHOOK_' "$PROJECT_DIR/backup-notify.conf.example"
        printf 'WEBHOOK_TYPE="%s"\nWEBHOOK_URL="%s"\n' "$type" "$url"
    } | install -D -m 600 /dev/stdin "$CONFIG_PATH"
    echo "Settings created: $CONFIG_PATH"
}

# setup_cron - Install cron if it is missing, then make sure it is running.
# A problem here is only a warning: the backup can still be started by hand.
setup_cron() {
    local answer="" service

    if ! command -v cron >/dev/null && ! command -v crond >/dev/null; then
        echo "cron is not installed. It is needed for the daily backup."
        echo "Type yes to install it now:"
        read -r answer || true
        if [[ "$answer" != "yes" ]]; then
            echo "Warning: without cron, nothing will run at night."
            return 0
        fi
        if command -v pacman >/dev/null; then
            pacman -S --needed --noconfirm cronie || true
        elif command -v apt-get >/dev/null; then
            apt-get install -y cron || true
        fi
    fi

    # The service is named cronie on Arch, cron on Debian and Ubuntu.
    for service in cronie cron crond; do
        if systemctl cat "$service.service" >/dev/null 2>&1; then
            if systemctl enable --now "$service.service"; then
                echo "Daily backup active: every day at 01:30."
                return 0
            fi
        fi
    done
    echo "Warning: cron could not be started, so nothing will run at night."
}

do_install() {
    local tool
    need_root

    for tool in tar find curl flock awk du df; do
        command -v "$tool" >/dev/null || die "missing program: $tool"
    done

    create_config
    read_config

    install -D -m 755 "$PROJECT_DIR/backup_notify.sh" "$SCRIPT_PATH"
    install -D -m 644 "$PROJECT_DIR/cron.d/backup-notify" "$CRON_PATH"

    # Create the backup folder, readable by root only.
    if [[ ! -d "$DEST_DIR" ]]; then
        mkdir -p -m 700 "$DEST_DIR"
    fi

    echo "Installed."
    if [[ ! -d "$SOURCE_DIR" ]]; then
        echo "Warning: the folder to back up does not exist: $SOURCE_DIR"
    fi
    # The tests must never change the real system.
    if [[ -z "$ROOT" ]]; then
        setup_cron
    fi
    echo "Test it now: sudo $SCRIPT_PATH"
}

# list_archives - Print the archives made by the script, and only those.
list_archives() {
    if [[ -d "$DEST_DIR" ]]; then
        find "$DEST_DIR" -maxdepth 1 -type f \
            -name "$(basename "$SOURCE_DIR")_????-??-??_??-??-??.tar.gz" "$@"
    fi
}

do_uninstall() {
    local delete_all="$1"
    local answer="" count
    need_root
    read_config

    if [[ "$delete_all" == "yes" ]]; then
        count="$(list_archives | wc -l)"
        echo "This will permanently delete:"
        echo "  Program   $SCRIPT_PATH"
        echo "  Schedule  $CRON_PATH"
        echo "  Settings  $CONFIG_PATH"
        echo "  Log       $LOG_FILE"
        echo "  Backups   $count archive(s) in $DEST_DIR"
        echo "Your site is not touched: $SOURCE_DIR"
        echo "Type yes to continue:"
        read -r answer || true
        if [[ "$answer" != "yes" ]]; then
            die "cancelled, nothing was deleted"
        fi
    fi

    # Remove the schedule first, so that cron cannot start a new backup.
    rm -f -- "$CRON_PATH" "$SCRIPT_PATH" "$LOCK_FILE"

    if [[ "$delete_all" == "yes" ]]; then
        list_archives -delete
        rm -f -- "$LOG_FILE" "$CONFIG_PATH"
        # rmdir removes only an empty folder, so other files are safe.
        if [[ -d "$DEST_DIR" ]] && ! rmdir -- "$DEST_DIR" 2>/dev/null; then
            echo "Folder kept, it contains other files: $DEST_DIR"
        fi
        echo "Everything was removed."
    else
        echo "Program removed. These were kept:"
        echo "  Settings  $CONFIG_PATH"
        echo "  Log       $LOG_FILE"
        echo "  Backups   $DEST_DIR"
        echo "To delete them too: sudo bash setup.sh uninstall -all"
    fi
}

# show LABEL PATH - Print one line, and say if the path exists.
show() {
    local state="missing"
    if [[ -e "$2" ]]; then
        state="ok"
    fi
    printf '  %-10s %-8s %s\n' "$1" "$state" "$2"
}

do_where() {
    if [[ -e "$CONFIG_PATH" && ! -r "$CONFIG_PATH" ]]; then
        echo "Note: without sudo the settings cannot be read. Default paths are shown."
    fi
    read_config

    show "Program" "$SCRIPT_PATH"
    show "Settings" "$CONFIG_PATH"
    show "Schedule" "$CRON_PATH"
    show "Log" "$LOG_FILE"
    show "Source" "$SOURCE_DIR"
    show "Backups" "$DEST_DIR"
    show "Project" "$PROJECT_DIR"
    if [[ -r "$DEST_DIR" ]]; then
        echo "  Number of backups: $(list_archives | wc -l)"
    fi
}

case "${1:-help}" in
    install) do_install ;;
    uninstall)
        case "${2:-}" in
            "") do_uninstall no ;;
            -all | --all) do_uninstall yes ;;
            *) die "unknown option: $2" ;;
        esac
        ;;
    where) do_where ;;
    help | -h | --help) usage ;;
    *)
        usage >&2
        exit 1
        ;;
esac
