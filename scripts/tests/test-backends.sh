#!/bin/sh
set -eu
require() { command -v "$1" >/dev/null 2>&1 || { printf 'SKIP: %s not installed\n' "$1"; exit 0; }; }
require node
require curl
expect_body() {
    label=$1
    expected=$2
    shift 2
    if ! actual=$("$@"); then
        printf 'FAIL: %s request failed\n' "$label" >&2
        return 1
    fi
    if [ "$actual" != "$expected" ]; then
        printf 'FAIL: %s\nexpected: %s\nactual:   %s\n' "$label" "$expected" "$actual" >&2
        return 1
    fi
}
expect_status() {
    label=$1
    expected=$2
    shift 2
    if ! actual=$("$@"); then
        printf 'FAIL: %s request failed\n' "$label" >&2
        return 1
    fi
    if [ "$actual" != "$expected" ]; then
        printf 'FAIL: %s expected HTTP %s, got %s\n' "$label" "$expected" "$actual" >&2
        return 1
    fi
}
tmp_dir=$(mktemp -d)
pid_a=
pid_b=
cleanup() {
    [ -z "$pid_a" ] || kill "$pid_a" 2>/dev/null || true
    [ -z "$pid_b" ] || kill "$pid_b" 2>/dev/null || true
    rm -rf "$tmp_dir"
}
trap cleanup EXIT HUP INT TERM
HOST=127.0.0.1 PORT=13001 node backend-a/server.js >"$tmp_dir/a.log" 2>&1 & pid_a=$!
HOST=127.0.0.1 PORT=13002 node backend-b/server.js >"$tmp_dir/b.log" 2>&1 & pid_b=$!
i=0
ready=0
while [ "$i" -lt 20 ]; do
    if curl -fsS http://127.0.0.1:13001/healthz >/dev/null 2>&1 && curl -fsS http://127.0.0.1:13002/healthz >/dev/null 2>&1; then ready=1; break; fi
    sleep 0.1
    i=$((i + 1))
done
[ "$ready" -eq 1 ] || { printf 'FAIL: backends did not become ready\n' >&2; exit 1; }
expect_body 'Backend A health' '{"backend":"A","status":"ok"}' curl -fsS http://127.0.0.1:13001/healthz
expect_body 'Backend B health' '{"backend":"B","status":"ok"}' curl -fsS http://127.0.0.1:13002/healthz
expect_body 'Backend A malformed Host' '{"backend":"A","status":"ok"}' curl -fsS -H 'Host: localhost:invalid' http://127.0.0.1:13001/healthz
expect_body 'Backend B malformed Host' '{"backend":"B","status":"ok"}' curl -fsS -H 'Host: localhost:invalid' http://127.0.0.1:13002/healthz
# A malformed Host must not terminate either LAN-facing process.
expect_body 'Backend A post-malformed health' '{"backend":"A","status":"ok"}' curl -fsS http://127.0.0.1:13001/healthz
expect_body 'Backend B post-malformed health' '{"backend":"B","status":"ok"}' curl -fsS http://127.0.0.1:13002/healthz
if ! headers=$(curl -fsSI http://127.0.0.1:13001/healthz); then
    printf 'FAIL: Backend A HEAD request failed\n' >&2
    exit 1
fi
if ! printf '%s\n' "$headers" | tr -d '\r' | grep -Fqix 'Cache-Control: no-store'; then
    printf 'FAIL: Backend A HEAD response lacks Cache-Control: no-store\n%s\n' "$headers" >&2
    exit 1
fi
expect_status 'Backend B missing path' 404 curl -sS -o /dev/null -w '%{http_code}' http://127.0.0.1:13002/missing
expect_status 'Backend A unsupported method' 405 curl -sS -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:13001/healthz
printf 'PASS: backend local tests passed\n'
