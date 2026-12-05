#!/usr/bin/env bash
#
# Loads the built web artifact in headless Chrome and fails unless the app
# actually mounted.
#
# The Pages deployment once sat on the startup screen forever: an awaited
# SentryFlutter.init with an empty DSN never completed, so runApp was never
# called and no route was ever built. Nothing reported it — the build succeeded,
# the artifact verified, and debug builds mount happily, which is exactly why
# `flutter run` and the test suite both stayed green. A file listing proves a
# build shipped; only loading it proves the app starts.
#
# Serves the artifact the way GitHub Pages does (under its base path, unknown
# paths answered with the 404.html shim) so what is tested is what gets
# deployed, then greps the browser console for the markers the app prints when
# it comes up.
#
# Usage:
#   scripts/web_boot_smoke_test.sh [path/to/build/web]
#
# Environment:
#   CHROME_EXECUTABLE   Chrome binary; otherwise the usual candidates are tried
#   BOOT_TIMEOUT_SECS   how long to wait for the markers (default 60)
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WEB_DIR="${1:-$REPO_ROOT/build/web}"

# Has to match the --base-href the artifact was built with.
BASE_HREF="/substitution/"
TIMEOUT_SECS="${BOOT_TIMEOUT_SECS:-60}"

# Printed by the app itself. A missing marker is a real failure, not a flake:
# the first means the widget tree never drew, the second means encryption is off.
markers=(
    '[BOOT] widget tree mounted'
    '[E2EE] vodozemac loaded, encryption enabled'
)

# shellcheck source=scripts/lib/platform_web.sh
source "$REPO_ROOT/scripts/lib/platform_web.sh"

die() { echo "web boot smoke test: $*" >&2; exit 1; }

[[ -f "$WEB_DIR/index.html" ]] || die "$WEB_DIR/index.html not found — run 'flutter build web' first"
chrome="$(find_chrome)" || die "no Chrome/Chromium found (set CHROME_EXECUTABLE)"

workdir="$(mktemp -d)"
server_pid=""
chrome_pid=""

# Reaps the helper processes and the scratch directory, then leaves with the
# status the run earned. Taking it as an argument is the point: the trap's own
# commands would otherwise become the exit status, and a failed smoke test
# would report success.
cleanup() {
    status="$1"
    [[ -n "$chrome_pid" ]] && kill "$chrome_pid" 2>/dev/null
    [[ -n "$server_pid" ]] && kill "$server_pid" 2>/dev/null
    wait 2>/dev/null
    rm -rf "$workdir" 2>/dev/null
    exit "$status"
}
trap 'cleanup "$?"' EXIT
log="$workdir/chrome.log"

# ---------------------------------------------------------------------------
# Serve the artifact, Pages-style
# ---------------------------------------------------------------------------
cat > "$workdir/server.py" <<'PY'
import http.server, json, mimetypes, pathlib, sys

root, base, port_file = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
types = {'.js': 'text/javascript', '.wasm': 'application/wasm', '.html': 'text/html'}


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split('?', 1)[0]
        rel = path[len(base):] if path.startswith(base) else path.lstrip('/')
        target = root / rel.lstrip('/') if rel else root / 'index.html'
        if target.is_dir():
            target = target / 'index.html'
        if not target.is_file():
            # Pages answers an unknown path with 404.html, whose script rewrites
            # the URL to index.html so the SPA can restore the route.
            self._send(404, (root / '404.html').read_bytes() if (root / '404.html').is_file() else b'not found')
            return
        self._send(200, target.read_bytes(), types.get(target.suffix) or mimetypes.guess_type(str(target))[0] or 'application/octet-stream')

    def _send(self, status, body, ctype='text/html'):
        self.send_response(status)
        self.send_header('Content-Type', ctype)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
pathlib.Path(port_file).write_text(str(server.server_address[1]))
server.serve_forever()
PY

python3 "$workdir/server.py" "$WEB_DIR" "$BASE_HREF" "$workdir/port" &
server_pid=$!

for _ in $(seq 1 50); do
    [[ -s "$workdir/port" ]] && break
    sleep 0.1
done
[[ -s "$workdir/port" ]] || die "the local web server never came up"
port="$(cat "$workdir/port")"
url="http://127.0.0.1:${port}${BASE_HREF}"
echo "Serving $WEB_DIR at $url"

# ---------------------------------------------------------------------------
# Load it, and read the console
# ---------------------------------------------------------------------------
"$chrome" \
    --headless=new \
    --no-sandbox \
    --disable-gpu \
    --disable-dev-shm-usage \
    --no-first-run \
    --no-default-browser-check \
    --user-data-dir="$workdir/profile" \
    --enable-logging=stderr \
    --v=0 \
    "$url" >"$log" 2>&1 &
chrome_pid=$!

# Chrome exits once the page has loaded; the markers arrive on the console
# before that, so poll for them and stop as soon as the set is complete.
deadline=$(( $(date +%s) + TIMEOUT_SECS ))
while (( $(date +%s) < deadline )); do
    complete=1
    for marker in "${markers[@]}"; do
        grep -qF -- "$marker" "$log" 2>/dev/null || { complete=0; break; }
    done
    (( complete )) && break
    if ! kill -0 "$chrome_pid" 2>/dev/null; then
        sleep 2   # let the log flush before calling it a failure
        break
    fi
    sleep 1
done

kill "$chrome_pid" 2>/dev/null || true
wait "$chrome_pid" 2>/dev/null || true
chrome_pid=""

missing=()
for marker in "${markers[@]}"; do
    grep -qF -- "$marker" "$log" 2>/dev/null || missing+=("$marker")
done

if [[ ${#missing[@]} -gt 0 ]]; then
    echo "::error::the web build never reported a healthy boot" >&2
    for marker in "${missing[@]}"; do echo "  missing console marker: $marker" >&2; done
    # Chrome's own chatter is not the diagnosis; the page's console is.
    echo "--- console messages of the page (last 40) ---" >&2
    console_lines="$(grep -o 'CONSOLE[^(]*\"[^\"]*\"' "$log" 2>/dev/null | tail -n 40)"
    if [[ -n "$console_lines" ]]; then
        echo "$console_lines" >&2
    else
        echo "(the page logged nothing; the tail of the chrome log:)" >&2
        tail -n 20 "$log" >&2
    fi
    exit 1
fi

echo "Boot markers found: ${#markers[@]}/${#markers[@]}"
