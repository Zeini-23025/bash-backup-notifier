#!/usr/bin/env bash
#
# Tests for backup_notify.sh. Run as a normal user: bash tests/run_tests.sh
# Everything happens in a temporary directory. A small local web server
# (python3) plays the role of the webhook. Nothing is sent to the Internet.
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/backup_notify.sh"
WORK="$(mktemp -d)"
FAILURES=0
SERVER_PID=""

# As root, the "unreadable file" test cannot work: root can read everything.
if (( EUID == 0 )); then
    echo "Run the tests as a normal user, not as root." >&2
    exit 1
fi

finish() {
    if [[ -n "$SERVER_PID" ]]; then kill "$SERVER_PID" 2>/dev/null; fi
    chmod -R u+rwX "$WORK"
    rm -rf "$WORK"
}
trap finish EXIT

# Fake webhook: saves each received body, one per line, in received.txt
cat >"$WORK/server.py" <<'PY'
import http.server
import sys

work = sys.argv[1]

class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        with open(work + "/received.txt", "ab") as out:
            out.write(body + b"\n")
        self.send_response(404 if self.path == "/deleted" else 204)
        self.end_headers()

    def log_message(self, *args):
        pass

server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
with open(work + "/port", "w") as out:
    out.write(str(server.server_port) + "\n")
server.serve_forever()
PY
python3 "$WORK/server.py" "$WORK" &
SERVER_PID=$!
for _ in {1..50}; do
    [[ -s "$WORK/port" ]] && break
    sleep 0.1
done
URL="http://127.0.0.1:$(cat "$WORK/port")/hook"

# setup - Start each test with clean directories and a valid configuration.
setup() {
    chmod -R u+rwX "$WORK/www" 2>/dev/null
    rm -rf "$WORK/www" "$WORK/dest" "$WORK/test.log"
    mkdir -p "$WORK/www" "$WORK/dest"
    echo "hello" >"$WORK/www/index.html"
    : >"$WORK/received.txt"
    cat >"$WORK/test.conf" <<CONF
SOURCE_DIR="$WORK/www"
DEST_DIR="$WORK/dest"
LOG_FILE="$WORK/test.log"
LOCK_FILE="$WORK/test.lock"
MIN_FREE_KB=1
WEBHOOK_URL="$URL"
CONF
    chmod 600 "$WORK/test.conf"
}

run_script() {
    BACKUP_NOTIFY_CONF="$WORK/test.conf" bash "$SCRIPT" >/dev/null 2>&1
    CODE=$?
}

# check DESCRIPTION COMMAND... - The test passes if COMMAND succeeds.
check() {
    local description="$1"
    shift
    if "$@"; then
        echo "PASS  $description"
    else
        echo "FAIL  $description (exit code of the script: $CODE)"
        FAILURES=$((FAILURES + 1))
    fi
}

code_is() { [[ "$CODE" -eq "$1" ]]; }
no_archive() { [[ -z "$(ls -A "$WORK/dest")" ]]; }
archive_ok() { tar -xzOf "$WORK"/dest/www_*.tar.gz ./index.html | grep -qx hello; }
name_ok() {
    ls "$WORK/dest" |
        grep -Eqx 'www_[0-9]{4}(-[0-9]{2}){2}_[0-9]{2}(-[0-9]{2}){2}\.tar\.gz'
}
received() { grep -qF "$1" "$WORK/received.txt"; }
logged() { grep -qF "$1" "$WORK/test.log"; }

setup
run_script
check "normal case: exit code 0" code_is 0
check "normal case: archive name" name_ok
check "normal case: archive content" archive_ok
check "normal case: success notification" received '{"content": "[SUCCESS]'

setup
echo 'WEBHOOK_TYPE="slack"' >>"$WORK/test.conf"
run_script
check "slack: message format" received '{"text": "[SUCCESS]'

setup
echo "SOURCE_DIR=\"$WORK/missing\"" >>"$WORK/test.conf"
run_script
check "missing source: exit code 2" code_is 2
check "missing source: failure notification" received "[FAILED]"
check "missing source: ERROR in log" logged "[ERROR]"

setup
echo 'MIN_FREE_KB=999999999999999' >>"$WORK/test.conf"
run_script
check "disk space: exit code 3" code_is 3
check "disk space: no archive" no_archive

setup
echo "DEST_DIR=\"$WORK/nowhere\"" >>"$WORK/test.conf"
run_script
check "missing destination: exit code 1" code_is 1

setup
mkdir "$WORK/www/backups"
echo "DEST_DIR=\"$WORK/www/backups\"" >>"$WORK/test.conf"
run_script
check "destination inside source: exit code 1" code_is 1

setup
chmod 000 "$WORK/www/index.html"
run_script
check "tar error: exit code 1" code_is 1
check "tar error: no incomplete archive left" no_archive
check "tar error: failure notification" received "tar failed"

setup
touch -d '31 days ago' "$WORK/dest/www_old.tar.gz" "$WORK/dest/other.tar.gz"
touch -d '29 days ago' "$WORK/dest/www_recent.tar.gz"
run_script
check "rotation: old archive deleted" test ! -e "$WORK/dest/www_old.tar.gz"
check "rotation: recent archive kept" test -e "$WORK/dest/www_recent.tar.gz"
check "rotation: unrelated file kept" test -e "$WORK/dest/other.tar.gz"

setup
exec 8>"$WORK/test.lock"
flock -n 8
run_script
exec 8>&-
check "lock: second run refused" code_is 1
check "lock: no archive" no_archive

setup
echo 'WEBHOOK_URL="http://127.0.0.1:1/"' >>"$WORK/test.conf"
run_script
check "webhook down: backup still succeeds" code_is 0
check "webhook down: archive exists" archive_ok
check "webhook down: WARN in log" logged "[WARN] Webhook unavailable"

setup
echo "WEBHOOK_URL=\"${URL%/hook}/deleted\"" >>"$WORK/test.conf"
run_script
check "webhook deleted: backup still succeeds" code_is 0
check "webhook deleted: HTTP code in log" logged "(HTTP 404)"

setup
echo 'WEBHOOK_URL="https://discord.com/api/webhooks/CHANGE_ME"' >>"$WORK/test.conf"
run_script
check "example URL: backup still succeeds" code_is 0
check "example URL: log names the file" logged "not set in $WORK/test.conf"

rm "$WORK/test.conf"
run_script
check "missing configuration: exit code 1" code_is 1

echo
echo "Failed tests: $FAILURES"
(( FAILURES == 0 ))
