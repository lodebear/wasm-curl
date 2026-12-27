#!/usr/bin/env bash
# Smoke test for the WASI curl component under the wasmtime CLI.
#
# Starts a throwaway web server on 127.0.0.1, runs typical command lines
# against it and compares the output, the exit status and the files.
#
# Needs python3 and openssl on the host. Environment:
#   CURL_WASM  component to test (default: build-wasip2/src/curl)
#   WASMTIME   wasmtime CLI (default: wasmtime on PATH)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CURL_WASM="$(realpath "${CURL_WASM:-$ROOT/build-wasip2/src/curl}")"
WASMTIME="${WASMTIME:-wasmtime}"

for tool in "$WASMTIME" python3 openssl; do
  command -v "$tool" >/dev/null || { echo "Missing $tool"; exit 1; }
done
[[ -f "$CURL_WASM" ]] || { echo "Missing $CURL_WASM; run ./build-curl-wasi.sh"; exit 1; }

T="$(mktemp -d)"
server=
trap '[[ -z "$server" ]] || kill "$server"; rm -rf "$T"' EXIT
mkdir "$T/work"
cd "$T/work"

openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=localhost \
  -addext subjectAltName=DNS:localhost -keyout "$T/key.pem" -out ca.pem 2>/dev/null
python3 "$ROOT/wasi/test-server.py" ca.pem "$T/key.pem" "$T/ports" &
server=$!
for _ in $(seq 100); do [[ -s "$T/ports" ]] && break; sleep 0.1; done
read -r port secure_port <"$T/ports"
U="http://127.0.0.1:$port"
S="https://localhost:$secure_port"

failures=0
pass() { echo "PASS $*"; }
fail() { echo "FAIL $*"; failures=$((failures + 1)); }

# The time limit turns a hang into a failed check. HOME is the work directory,
# as in the sandbox. curl opens /dev/null itself for "-o /dev/null".
network=(-S inherit-network -S allow-ip-name-lookup)
guest_env=()
curl_wasm() {
  timeout 60 "$WASMTIME" run "${network[@]}" --env HOME=. "${guest_env[@]}" \
    --dir . --dir "$PWD" --dir /dev "$CURL_WASM" "$@"
}

# same NAME ACTUAL EXPECTED
same() {
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: got '$2', want '$3'"; fi
}

# check NAME STATUS OUTPUT ARGUMENT... : run curl and compare status and stdout.
# The error output stays in $T/err.
check() {
  local name="$1" want="status $2: $3" status=0 out
  shift 3
  out="$(curl_wasm "$@" 2>"$T/err")" || status=$?
  same "$name" "status $status: $out" "$want"
}

# field NAME VALUE KEY ARGUMENT... : check one value in the reply of /echo.
field() {
  local name="$1" want="$2" key="$3" out
  shift 3
  out="$(curl_wasm -s "$@" | python3 -c 'import functools, json, sys
print(functools.reduce(dict.get, sys.argv[1].split("."), json.load(sys.stdin)))' "$key")" || true
  same "$name" "$out" "$want"
}

printf 'one\ntwo\n' >text.txt
head -c 5000000 /dev/urandom >big.bin

# Requests.
check "GET" 0 hello -s "$U/"
check "follow a redirect" 0 hello -sL "$U/redirect"
check "several URLs" 0 $'hello\nhello' -s "$U/" "$U/redirect" -L
check "status of two requests" 0 $'200\n404' -s -o /dev/null -o /dev/null -w '%{http_code}\n' "$U/" "$U/status/404"
check "parallel transfers" 0 "" -s -Z -o p1 "$U/bytes/5" -o p2 "$U/bytes/6"
same "files of the parallel transfers" "$(cat p1 p2)" 01234012345
check "one connection for two requests" 0 $'1\n0' -s -o /dev/null -o /dev/null -w '%{num_connects}\n' "$U/" "$U/"
check "byte range" 0 0123456789 -s -r 0-9 "$U/bytes/100"
check "gzip response" 0 packed -s --compressed "$U/gzip"
same "headers only" "$(curl_wasm -sI "$U/bytes/7" | tr -d '\r' | grep ^Content)" "Content-Length: 7"
field "form data" POST method -d a=b "$U/echo"
field "JSON data" application/json headers.Content-Type --json '{"a":1}' "$U/echo"
field "query" "q=a+b" query -G --data-urlencode 'q=a b' "$U/echo"
field "own header" 1 headers.X-Test -H 'X-Test: 1' "$U/echo"
field "release number" curl/8.24.0 headers.User-Agent "$U/echo"
field "basic authentication" "Basic dXNlcjpwYXNz" headers.Authorization -u user:pass "$U/echo"
field "cookie" a=b headers.Cookie -b a=b "$U/echo"
curl_wasm -s -c jar.txt "$U/cookie"
field "cookie file" id=42 headers.Cookie -b jar.txt "$U/echo"
field "data from standard input" x=1 body -d @- "$U/echo" <<<x=1
field "multipart form" True ok -F file=@text.txt "$U/echo" -o form.json -w '{"ok": true}'
same "file in the multipart form" "$(grep -c 'filename=\\"text.txt\\".*one\\ntwo' form.json)" 1

# Files and large transfers.
check "output file" 0 "" -s --create-dirs -o new/out.txt "$U/"
check "remote name" 0 "" -s -O "$U/bytes/7"
same "output files" "$(cat new/out.txt 7)" $'hello\n0123456'
check "resume" 0 "" -s -C - -o 7 "$U/bytes/20"
same "resumed file" "$(cat 7)" 0123456789abcdef0123
check "file URL" 0 $'one\ntwo' -s "file://$PWD/text.txt"
check "upload of 5 MB" 0 5000000 -s -T big.bin "$U/size"
check "POST of 5 MB" 0 5000000 -s --data-binary @big.bin "$U/size"
same "5 MB from a pipe" "$(curl_wasm -s -T - "$U/size" <big.bin)" 5000000
same "5 MB to a pipe" "$(curl_wasm -s "$U/bytes/5000000" | wc -c)" 5000000

# TLS and its settings.
check "unknown certificate" 60 "" -s "$S/"
check "certificate from --cacert" 0 hello -s --cacert ca.pem "$S/"
check "no certificate check" 0 hello -sk "$S/"
guest_env=(--env SSL_CERT_FILE=ca.pem)
check "certificate from SSL_CERT_FILE" 0 hello -s "$S/"
guest_env=()

# A .curlrc file in the home directory has no effect without -K.
echo 'user-agent = "from-curlrc"' >.curlrc
field "no automatic .curlrc" curl/8.24.0 headers.User-Agent "$U/echo"
field "-K .curlrc" from-curlrc headers.User-Agent -K .curlrc "$U/echo"
rm .curlrc

# Time limits and errors: the message starts with the program name.
check "retry" 22 "" -s -f --retry 1 --retry-delay 1 "$U/status/503"
check "time limit" 28 "" -s -m 1 "$U/hang"
check "low speed" 28 "" -s -y 1 -Y 1 "$U/hang"
check "HTTP error" 22 "" -sS -f "$U/status/404"
same "HTTP error message" "$(cat "$T/err")" "curl: (22) The requested URL returned error: 404"
check "HTTP error with body" 22 status -s --fail-with-body "$U/status/500"
check "unknown host" 6 "" -sS http://unknown.invalid/
same "unknown host message" "$(cat "$T/err")" "curl: (6) Could not resolve: unknown.invalid:80"
check "server down" 7 "" -s http://127.0.0.1:1/
check "bad option" 2 "" --no-such-option "$U/"
check "bad URL" 3 "" -s 'http://a b/'
network=()
check "denied address" 7 "" -sS http://127.0.0.1:1/
same "denied address message" "$(sed 's/after [0-9]* ms/after N ms/' "$T/err")" \
  "curl: (7) Failed to connect to 127.0.0.1:1 after N ms: Network access denied"

version="$(curl_wasm --version)"
same "version" "${version%% (*}" "curl 8.24.0"
same "protocols" "$(grep ^Protocols <<<"$version")" "Protocols: file ftp ftps http https ws wss"
same "help for one option" "$(curl_wasm --help --retry | head -1)" "    --retry <num>"

if [[ $failures -ne 0 ]]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "All checks passed"
