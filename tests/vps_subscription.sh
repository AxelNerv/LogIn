#!/usr/bin/env bash
set -euo pipefail

LIB="$(cd "$(dirname "$0")/../loghorizon/files/usr/lib" && pwd)"
WORK="$(mktemp -d)"
cleanup() {
  if [[ -n ${server:-} ]]; then
    kill "$server" 2>/dev/null || true
    wait "$server" 2>/dev/null || true
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

export WORK HOME="$WORK" CURL_HOME="$WORK" LOGHORIZON_LIB="$LIB" LOGHORIZON_UCI_STATE_FILE="$WORK/uci"
export TMP_SING_BOX_FOLDER="$WORK/tmp" LOGHORIZON_RUNTIME_STATE_DIR="$WORK/run"
export LOGHORIZON_PERSISTENT_SUBSCRIPTION_CACHE_DIR="$WORK/persistent"
export NO_PROXY='*' no_proxy='*'
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY CURL_CA_BUNDLE SSL_CERT_FILE SSL_CERT_DIR
mkdir "$WORK/bin"
cd "$WORK"
for name in server wrong ca; do
  ca=FALSE
  if [[ $name == ca ]]; then ca=TRUE; fi
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout "$name.key" -out "$name.pem" -days 1 -subj '/CN=loopback' \
    -addext "basicConstraints=critical,CA:$ca" -addext 'subjectAltName=IP:127.0.0.1' 2>/dev/null
  openssl x509 -in "$name.pem" -outform DER >"$name.der"
  openssl base64 -A -in "$name.der" | tr '+/' '-_' | tr -d '=' >"$name.pin"
done

cat >check.uc <<'UCODE'
let fs = require("fs");
let parser = require("subscription.parser");
let base = "https://127.0.0.1:1024/abcdefgh_X/0Abcde-123";
let key = "#login-cert=";
let pin = fs.readfile("server.pin");
let url = base + key + pin;
function check(s, valid, label) {
    let result = parser.parse_subscription_source_entry(s);
    if (result.valid !== valid || (valid && result.url !== s) || (!valid && result.url != "")) {
        warn("FAIL: subscription parser ", label, "\n");
        exit(1);
    }
}
check(url, true, "valid");
check(replace(url, ":1024", ":65535"), true, "port upper bound");
let limit = base + substr(sprintf("%016384d", 0), 0, 16384 - length(url)) + key + pin;
check(limit, true, "maximum URL length");
check(replace(limit, "abcdefgh_X", "abcdefgh_Xx"), false, "overlong URL");
check("https://example.org/a?q=1#label", true, "ordinary fragment");
check("http://example.org/plain", true, "ordinary HTTP");
check("https://127.0.0.1:8080/a/b#label", true, "ordinary IP fragment");
let bundle = b64enc(fs.readfile("server.der") + fs.readfile("wrong.der"));
bundle = replace(replace(replace(bundle, /\+/g, "-"), /\//g, "_"), /=+$/, "");
check(base + key + bundle, false, "multiple certificates");
let i = 0;
for (let s in [
    replace(url, "https:", "http:"), replace(url, "https:", "HTTPS:"),
    replace(url, "127.0.0.1", "localhost"), replace(url, "127.0.0.1", "[::1]"),
    replace(url, "127.0.0.1", "127.0.0.256"), replace(url, "127.0.0.1", "127.0.00.1"),
    replace(url, "127.0.0.1", "127.0.0.2"), replace(url, "127.", "user@127."),
    replace(url, ":1024", ""), replace(url, ":1024", ":1023"),
    replace(url, ":1024", ":65536"), replace(url, ":1024", ":01024"),
    replace(url, "abcdefgh_X", "abcdefghi"), replace(url, "0Abcde-123", "abcdefghi"),
    replace(url, "abcdefgh_X", "abcdefgh%2FX"), base + "/x" + key + pin,
    base + "?q=1" + key + pin, base + "?login-cert=" + pin,
    base + "%23login-cert=" + pin, base + "\x00" + key + pin, " " + url,
    base + "#login-cert", base + "#LOGIN-CERT=" + pin, base + "#other=" + pin,
    base + key, url + "=", url + "&x=1", url + key + pin, url + "#x",
    base + "#x&login-cert=" + pin, url + "\n", url + "\x00x", url + "\"",
    base + key + "A", base + key + "eHl6", base + key + substr(pin, 0, -8),
    base + key + fs.readfile("ca.pin"), base + key + sprintf("%020000d", 0)
]) check(s, false, "invalid case " + (++i));
UCODE
ucode -L "$LIB" check.uc

echo "VPS subscription parser checks passed"

# The service reads the URL from UCI. Keep it out of test runner argv too.
REAL_CURL="$(command -v curl)"
export REAL_CURL
cat >bin/logger <<'SH'
#!/bin/sh
echo "$*" >>"$WORK/log"
SH
cat >bin/curl <<'SH'
#!/bin/sh
set -eu
echo called >>"$WORK/calls"
if grep -aEq 'sensitive_|login-cert' /proc/$$/cmdline /proc/"$PPID"/cmdline ||
   printf '%s\n' "$@" | grep -Eq 'sensitive_|login-cert'; then
  touch "$WORK/leak"
  exit 60
fi
for arg in "$@"; do
  case "$arg" in
    --config|--cacert) file=1; continue;;
  esac
  if [ -n "${file:-}" ]; then
    [ "$(stat -Lc %a "$arg")" = 600 ] || exit 98
    if grep -q 'login-cert' "$arg"; then exit 97; fi
    echo "$arg" >>"$WORK/paths"
    file=
  fi
done
exec "$REAL_CURL" "$@"
SH
chmod +x bin/*
export PATH="$WORK/bin:$PATH"

python3 - <<'PY' &
import http.server, pathlib, ssl

class Subscription(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def handle(self):
        try:
            super().handle()
        except (BrokenPipeError, ConnectionResetError):
            pass  # curl can close immediately on an HTTP error

    def do_GET(self):
        with open("requests", "a") as out:
            paths = {"/sensitive_path/sensitive_id": "expected", "/redirected": "redirected"}
            event = paths.get(self.path, "unexpected")
            if "X-From-Curlrc" in self.headers:
                event += "-curlrc"
            print(event, file=out)
        status = int(pathlib.Path("status").read_text())
        if self.path == "/redirected":
            status = 200
        self.send_response(status)
        if status == 302:
            self.send_header("Location", "/redirected")
        body = b"hysteria2://dummy@127.0.0.1:2443#loopback\n"
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

with http.server.HTTPServer(("127.0.0.1", 0), Subscription) as server:
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain("server.pem", "server.key")
    server.socket = context.wrap_socket(server.socket, server_side=True)
    pathlib.Path("port").write_text(str(server.server_port))
    server.serve_forever()
PY
server=$!
for _ in {1..100}; do
  [[ ! -s port ]] || break
  sleep 0.05
done
[[ -s port ]] || fail "server startup"
base="https://127.0.0.1:$(cat port)/sensitive_path/sensitive_id"
url="$base#login-cert=$(cat server.pin)"

validate() {
  printf '{"settings":{".name":"settings",".type":"settings","dns_server":["127.0.0.1"],"bootstrap_dns_server":["127.0.0.1"]},
    "section":[{".name":"test",".type":"section","action":"connection","enabled":"1"}],
    "subscription_url":[{".name":"item",".type":"subscription_url","section":"test","url":"%s"}]}' "$1" >fixture
  ucode -L "$LIB" "$LIB/config/validator.uc" validate-runtime-fixture fixture '{}' >validation 2>&1
}
validate "$url" || fail "valid URL rejected by config validator"
if validate "$url&other=1"; then fail "invalid URL passed config validator"; fi
grep -q 'Invalid subscription URL' validation || fail "unrelated validation failure"

update() {
  local rc=0
  printf '%s\n' loghorizon.test=section loghorizon.test.action=connection \
    loghorizon.item=subscription_url loghorizon.item.section=test \
    "loghorizon.item.url=$1" >uci
  if [[ -f proxy ]]; then cat proxy >>uci; fi
  echo "$2" >status
  : >calls; : >paths; : >requests
  ucode -L "$LIB" "$LIB/subscription/cache.uc" update-section test 1 >output 2>&1 || rc=$?
  [[ ! -e leak ]] || fail "URL leaked to process list"
  if grep -Eq 'sensitive_|login-cert' validation output log; then fail "URL leaked to logs"; fi
  [[ $rc == "$3" ]] || fail "HTTP $2 expected update result $3, got $rc"
  [[ $(wc -l <calls) == "$4" ]] || fail "unexpected curl attempts"
  [[ $(cat requests) == "$5" ]] || fail "unexpected request or redirect"
  if compgen -G 'tmp/subscriptions/*.part.*' >/dev/null; then fail "temporary paths left behind"; fi
  local files=2
  if [[ $1 == "$base" ]]; then files=1; fi
  [[ $(wc -l <paths) == $((files * $4)) ]] || fail "missing private curl files"
  while read -r path; do
    [[ ! -e $path ]] || fail "curl file left behind"
  done <paths
}

echo 'header = "X-From-Curlrc: yes"' >.curlrc
update "$url" 200 0 1 expected
for file in tmp/subscriptions/test-subscription-1.url persistent/test-subscription-1.url; do
  [[ $(cat "$file") == "$url" ]] || fail "pin lost from cache"
  [[ $(stat -c %a "$file") == 600 ]] || fail "exposed URL cache"
done
grep -q 'loopback' tmp/subscriptions/test-subscription-1.json || fail "subscription not imported"
update "$url" 302 1 1 expected
update "$url" 403 1 1 expected
update "$url&extra=bad" 200 1 0 ""
# A configured but unavailable route must not be bypassed.
mkdir service
echo 'exit(1);' >service/state.uc
printf '%s\n' loghorizon.item.download_via_proxy_enabled=1 loghorizon.item.download_via_proxy_section=other >proxy
LOGHORIZON_LIB="$WORK" update "$url" 200 1 0 ""
printf '%s\n' loghorizon.item.download_via_proxy_enabled=1 loghorizon.item.download_via_proxy_section=test >proxy
LOGHORIZON_LIB="$WORK" update "$url" 200 1 0 ""
rm proxy

# Even a server trusted by the local environment must fail with a different pin.
export CURL_CA_BUNDLE="$WORK/server.pem"
update "$base#login-cert=$(cat wrong.pin)" 200 1 1 ""
grep -q 'curl 60' log || fail "wrong certificate did not fail TLS verification"
# An ordinary subscription still uses normal trust and follows a redirect.
update "$base" 302 0 1 $'expected-curlrc\nredirected-curlrc'
echo "VPS subscription HTTPS checks passed"
