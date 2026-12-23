#!/usr/bin/env bash
#
# setup.sh - Install, remove or locate backup_notify.
#
#   sudo bash setup.sh install          install everything and run a first backup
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
WEBHOOK_URL=""

# Content of the example site. "uninstall -all" uses it to recognise the page.
EXAMPLE_PAGE="<h1>Example site created by backup-notify</h1>"

usage() {
    cat <<'TEXT'
Usage: sudo bash setup.sh COMMAND

  install          Install everything: missing tools, default settings,
                   example site, daily schedule, and run a first backup.
                   Only the webhook URL is asked, and it can be skipped.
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

# install_package ARCH_NAME DEBIAN_NAME - Install a package.
install_package() {
    # </dev/null: the package manager must not read the user's answers.
    if command -v pacman >/dev/null; then
        pacman -S --needed --noconfirm "$1" </dev/null
    elif command -v apt-get >/dev/null; then
        apt-get update </dev/null &&
            DEBIAN_FRONTEND=noninteractive apt-get install -y "$2" </dev/null
    else
        return 1
    fi
}

# install_tools - Install the programs that the backup needs.
install_tools() {
    local entry tool package

    # Format: program:package
    for entry in tar:tar find:findutils curl:curl flock:util-linux \
        awk:gawk du:coreutils df:coreutils; do
        tool="${entry%%:*}"
        package="${entry#*:}"
        if command -v "$tool" >/dev/null; then
            continue
        fi
        # The tests must never change the real system.
        if [[ -n "$ROOT" ]]; then
            die "missing program: $tool"
        fi
        echo "Installing $package..."
        install_package "$package" "$package" ||
            die "could not install $package. Install it yourself, then try again"
    done
}

# create_config - Create the settings file, only if there is none yet.
create_config() {
    local project_config="$PROJECT_DIR/backup-notify.conf"

    if [[ -e "$CONFIG_PATH" ]]; then
        echo "Settings kept: $CONFIG_PATH"
        # Editing the project copy has no effect, so point out a difference.
        if [[ -f "$project_config" ]] && ! cmp -s "$project_config" "$CONFIG_PATH"; then
            echo "Note: $project_config is different and is NOT used."
            echo "      To use it: sudo install -m 600 '$project_config' $CONFIG_PATH"
        fi
    elif [[ -f "$project_config" ]]; then
        install -D -m 600 "$project_config" "$CONFIG_PATH"
        echo "Settings copied from $project_config"
    else
        install -D -m 600 "$PROJECT_DIR/backup-notify.conf.example" "$CONFIG_PATH"
        echo "Default settings created: $CONFIG_PATH"
    fi
}

# ask_webhook - Ask for the webhook URL and save it. Enter alone skips it.
ask_webhook() {
    local url="" type="discord" settings

    while true; do
        echo "Paste your Discord or Slack webhook URL, then press Enter."
        echo "(Optional: press Enter alone to skip.)"
        read -r url || true
        if [[ -z "$url" ]]; then
            echo "Webhook skipped. To add it later, run the install again."
            return 0
        fi
        # The settings file is executed by Bash: accept only safe characters.
        if [[ "$url" =~ ^https://[A-Za-z0-9./_-]+$ ]]; then
            break
        fi
        echo "This is not a valid webhook URL."
    done

    if [[ "$url" == https://hooks.slack.com/* ]]; then
        type="slack"
    fi
    # Keep every other setting and replace the two webhook lines.
    settings="$(grep -v '^WEBHOOK_' "$CONFIG_PATH")"
    printf '%s\nWEBHOOK_TYPE="%s"\nWEBHOOK_URL="%s"\n' "$settings" "$type" "$url" |
        install -m 600 /dev/stdin "$CONFIG_PATH"
    echo "Webhook saved."
}

# create_example - Create a small site if there is nothing to back up yet.
create_example() {
    if [[ ! -d "$SOURCE_DIR" || -z "$(ls -A "$SOURCE_DIR")" ]]; then
        mkdir -p "$SOURCE_DIR"
        printf '%s\n' "$EXAMPLE_PAGE" >"$SOURCE_DIR/index.html"
        echo "Example site created: $SOURCE_DIR"
    fi
}

# remove_example - Delete the example site, only if nobody changed it.
remove_example() {
    if [[ -d "$SOURCE_DIR" && "$(ls -A "$SOURCE_DIR")" == "index.html" ]] &&
        [[ "$(cat "$SOURCE_DIR/index.html")" == "$EXAMPLE_PAGE" ]]; then
        rm -f -- "$SOURCE_DIR/index.html"
        rmdir -- "$SOURCE_DIR" 2>/dev/null || true
        echo "Example site removed: $SOURCE_DIR"
    fi
}

# setup_cron - Install cron if it is missing, then make sure it is running.
# A problem here is only a warning: the backup can still be started by hand.
setup_cron() {
    local service

    if ! command -v cron >/dev/null && ! command -v crond >/dev/null; then
        echo "Installing cron..."
        install_package cronie cron || true
    fi

    # The service is named cronie on Arch, cron on Debian and Ubuntu.
    for service in cronie cron crond; do
        if systemctl cat "$service.service" >/dev/null 2>&1; then
            if systemctl enable --now "$service.service"; then
                echo "Daily backup active. Schedule: $CRON_PATH"
                return 0
            fi
        fi
    done
    echo "Warning: cron could not be started, so nothing will run at night."
}

do_install() {
    local code=0
    need_root

    install_tools
    create_config
    read_config
    if [[ -z "$WEBHOOK_URL" || "$WEBHOOK_URL" == *CHANGE_ME* ]]; then
        ask_webhook
    fi

    install -D -m 755 "$PROJECT_DIR/backup_notify.sh" "$SCRIPT_PATH"
    install -D -m 644 "$PROJECT_DIR/cron.d/backup-notify" "$CRON_PATH"

    create_example
    # Create the backup folder, readable by root only.
    if [[ ! -d "$DEST_DIR" ]]; then
        mkdir -p -m 700 "$DEST_DIR"
    fi

    # The tests must never change the real system.
    if [[ -z "$ROOT" ]]; then
        setup_cron
    fi

    echo "Running a first backup..."
    BACKUP_NOTIFY_CONF="$CONFIG_PATH" "$SCRIPT_PATH" || code=$?
    if (( code != 0 )); then
        die "installed, but the first backup failed (code $code). See $LOG_FILE"
    fi
    echo "Everything is ready. Your files:"
    do_where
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
        echo "Your site is kept: $SOURCE_DIR (only the example page is removed)"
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
        remove_example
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
