#!/usr/bin/env bash
set -euo pipefail

LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")/../loghorizon/files/usr/lib" && pwd)"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
cd "$W"
export PATH="$W/bin:$PATH" LOGHORIZON_LIB="$W/lib" TMP_RULESET_FOLDER="$W/out.json.rulesets"
export LOGHORIZON_UCI_STATE_FILE="$W/uci" LOGHORIZON_RUNTIME_STATE_DIR="$W/state"
export LOGHORIZON_LIST_UPDATE_PID_FILE="$W/pid" LOGHORIZON_RELOAD_LOCK_DIR="$W/lock"
export LOGHORIZON_PERSISTENT_RULESET_FOLDER="$W/persistent"
mkdir -p bin lib/{service,singbox} "$TMP_RULESET_FOLDER" out.json.section-cache
for dir in config core routing nft; do ln -s "$LIB/$dir" "lib/$dir"; done
for file in constants rulesets; do ln -s "$LIB/singbox/$file.uc" "lib/singbox/$file.uc"; done
fail() { echo "FAIL: $*" >&2; exit 1; }
stub() { printf '#!/bin/sh\nset -eu\n%s\n' "$2" >"bin/$1"; chmod +x "bin/$1"; }
stub logger 'echo "$*" >>events'
stub sleep ':'
stub dig 'echo 192.0.2.1'
stub curl 'exit 0'
stub wget 'case "$5" in
  */dns-private*) cp dns-payload "$4" ;;
  *private*) cp payload "$4" ;;
  *youtube.srs|*github.srs) cp binary "$4" ;;
  *telegram.srs) cp binary "$4" ;;
  *telegram.lst) cp subnets "$4" ;;
  *) exit 1 ;;
esac'
stub nft 'echo "$*" >>calls
if test "$1" != -f; then exit 0; fi
cat "$2" >attempted
test ! -e reject
cp attempted applied'
stub sing-box 'test "$1 $2" = "rule-set decompile"
grep -q good "$3"
echo "{\"version\":3,\"rules\":[{\"domain_suffix\":[\"builtin.example\"]}]}" >"$5"'
run() { ucode -L "$LIB" "$LIB/$1.uc" "${@:2}"; }
gen() { run singbox/generator generate-config-fixture fixture "$W/out.json" 127.0.0.1 0; }
update() { run components/updates rebuild-domain-ip-lists-fixture fixture demo >/dev/null; }
target="$TMP_RULESET_FOLDER/demo-lists-ruleset.json"
remote='https://user:SECRET@lists.example/private/SECRET.lst?token=SECRET#SECRET'
make_fixture() {
  node - "$remote" "$@" <<'JS'
const fs = require('node:fs');
const [url, ...lists] = process.argv.slice(2);
const section = {'.type':'section','.name':'demo', action:'outbound', outbound_json:'{"type":"direct"}',
  domain_ip_lists:lists.map(x=>x==='remote'?url:process.cwd()+'/'+x)};
fs.writeFileSync('fixture',JSON.stringify({settings:{dns_server:'1.1.1.1'},section:[section]}));
JS
}
make_fixture remote
gen
if [[ -n ${CHECK_SING_BOX:-} ]]; then "$CHECK_SING_BOX" check -c out.json; fi
node - <<'JS'
const c = require('./out.json'), assert = require('node:assert/strict');
const tag = 'demo-lists-ruleset';
for (const part of [c.route,c.dns]) assert(part.rules.some(r=>r.rule_set===tag), 'missing cold route or DNS');
const list = c.route.rule_set.find(x=>x.tag===tag);
assert.deepEqual(require(list.path).rules,[]);
JS
if update >failure 2>&1; then fail 'missing download accepted'; fi
grep -Eq '\[error\].*lists.example.*download failed.*inactive' events
test "$(grep -Ec '\[warn\] Attempt [1-3]/3 .*lists.example' events)" -eq 3
! grep -q SECRET events failure || fail 'secret in download log'
printf 'loaded.example\n203.0.113.1\n' >payload
update
grep -q 'loaded.example' "$target"
grep -q '203.0.113.1' applied
# Initial population must also work if the asynchronous download now fails.
: >calls
run nft/apply nft-populate-runtime-sets-fixture fixture 1 "" LogHorizonTable common ports tuples ifaces local mark common6 tuples6 local6
grep -Fq '203.0.113.1' calls || fail 'missing cached IP during runtime population'
if [[ -n ${CHECK_SING_BOX:-} ]]; then
  "$CHECK_SING_BOX" check -c out.json
  for probe in sub.loaded.example 203.0.113.1; do
    "$CHECK_SING_BOX" rule-set match "$target" "$probe" -f source 2>&1 | grep -q 'match rules'
  done
fi
printf 'old.example\n192.0.2.1\n' >local
make_fixture local remote
gen
printf 'new.example\r\n192.0.2.2 // moved\n' >local
gen
node - "$target" <<'JS'
require('node:assert/strict').deepEqual(require(process.argv[2]).rules,
  [{domain_suffix:['loaded.example','new.example'],ip_cidr:['192.0.2.2','203.0.113.1']}]);
JS
cp "$target" good
printf '# temporarily broken\ninvalid line\n' >local
gen 2>warning
cmp good "$target"
grep -q local warning
grep -q 'rejected=1' warning
grep -Eq 'last_applied=[1-9][0-9]+' warning
printf 'partial.example\ninvalid line\n' >local
if update; then fail 'partially malformed list accepted'; fi
cmp good "$target"
printf 'latest.example\n2001:db8::1\n' >local
printf 'remote.example\n203.0.113.2\n' >payload
touch reject
cp applied previous
if update; then fail 'nft failure ignored'; fi
grep -q 'nftables rejected' events
cmp applied previous
cmp good "$target"
rm reject
gen
grep -q 'loaded.example' "$target" || fail 'rejected source was cached'
update
grep -q 'flush set inet .*demo_subnets' applied
grep -q '203.0.113.2' applied
! grep -q '203.0.113.1' applied || fail 'stale subnet'
grep -q '2001:db8::1' applied
! grep -q SECRET events || fail 'secret in success log'
! find "$TMP_RULESET_FOLDER" -name '*.candidate.*' | grep -q . || fail 'temporary files leaked'
make_fixture local
gen
! grep -q 'remote.example' "$target" || fail 'removed source survived'
printf 'Example.net\nEXAMPLE.net\n.пример.рф\nbad value\n' >bulk
run routing/rulesets import-plain-list bulk bulk.json domain_suffix domains 2 rejected counts
diff -u <(printf '2\n1\n') counts
diff -u <(printf 'bad value\n') rejected
node -e 'require("node:assert/strict").deepEqual(require("./bulk.json").rules,[{domain_suffix:[".xn--e1afmkfd.xn--p1ai","example.net"]}])'
echo 'list refresh checks passed'
# Run the actual update loop. Stub only the service boundary (including
# configuration regeneration) and the external commands.
cat >lib/service/state.uc <<'UC'
let fs = require("fs");
if (ARGV[0] == "sing-box-service-runtime-pid")
    print("42\n");
else if (ARGV[0] == "reload-sing-box-runtime") {
    let file = fs.open("reloads", "a");
    file.write("reload\n");
    file.close();
    if (ARGV[3] == "restored") {
        if (fs.stat("previous-state") && index(fs.readfile(getenv("TMP_RULESET_FOLDER") + "/demo-lists-ruleset.json"), "next.example") < 0)
            fs.writefile("wrong-restore-order", "old list missing");
    }
    else if (fs.stat("fail_reload"))
        exit(1);
}
else if (!match(ARGV[0], /runtime-dir-lock/))
    exit(1);
UC
export REAL_LIB="$LIB"
cat >lib/singbox/runtime.uc <<'UC'
let fs = require("fs"), lib = getenv("REAL_LIB");
if (ARGV[0] != "init-config" || ARGV[1] != "0")
    exit(1);
let file = fs.open("checks", "a");
file.write("check\n");
file.close();
if (fs.stat("fail_check"))
    exit(1);
exit(system(["ucode", "-L", lib, lib + "/singbox/generator.uc", "generate-config-fixture",
    "fixture", fs.getcwd() + "/out.json", "127.0.0.1", "0"]));
UC
all_lists() { run components/updates list-update; }
cp payload dns-payload
printf 'good\n' >binary
printf '192.0.2.77\n' >subnets
cat >custom.json <<'JSON'
{"version":3,"rules":[{"port":[443],"ip_cidr":["198.51.100.40"]},{"ip_cidr":["198.51.100.41"]}]}
JSON
cat >uci <<EOF
loghorizon.settings=settings
loghorizon.settings.config_path=$W/out.json
loghorizon.settings.dns_server=1.1.1.1
loghorizon.demo=section
loghorizon.demo.action=outbound
loghorizon.demo.outbound_json={"type":"direct"}
loghorizon.demo.community_lists=telegram
loghorizon.demo.rule_set_with_subnets=$W/custom.json
loghorizon.demo.ports=443 80
loghorizon.demo.ip_cidr=192.0.2.55
loghorizon.demo.domain_ip_lists=$remote
loghorizon.other=section
loghorizon.other.action=outbound
loghorizon.other.outbound_json={"type":"direct"}
loghorizon.other.ip_cidr=192.0.2.100
loghorizon.other.domain_ip_lists=$remote
loghorizon.onlydns=section
loghorizon.onlydns.action=dns
loghorizon.onlydns.dns_type=dot
loghorizon.onlydns.dns_server=9.9.9.9
loghorizon.onlydns.community_lists=youtube github
loghorizon.onlydns.domain_ip_lists=https://lists.example/dns-private/SECRET
EOF
node - <<'JS'
const fs = require('node:fs'), sections = {};
for (const line of fs.readFileSync('uci','utf8').trim().split('\n')) {
  const idx = line.indexOf('='), [,name,key] = line.slice(0,idx).split('.'), value = line.slice(idx+1);
  if (!key) sections[name]={'.name':name,'.type':value};
  else sections[name][key] = ['domain_ip_lists','ports','rule_set_with_subnets','community_lists','ip_cidr'].includes(key) ? value.split(' ') : value;
}
const {settings,...others}=sections;
fs.writeFileSync('fixture',JSON.stringify({settings,section:Object.values(others)}));
JS
gen
cp out.json before
# Preserve byte-for-byte copies of every watched source, cache and nft
# contents, including absence of a file on first publication.
snapshot_lists() {
  { sha256sum out.json applied
    find "$TMP_RULESET_FOLDER" persistent -type f -exec sha256sum {} \;
    if [[ -f state/list-update.timestamp ]]; then sha256sum state/list-update.timestamp; fi
  } | sort
}
mkdir -p persistent
snapshot_lists >initial
: >calls
touch fail_check
if all_lists; then fail 'check failure ignored'; fi
cmp before out.json
snapshot_lists | diff -u initial -
test ! -s calls
test ! -e reloads
test ! -e state/list-update.timestamp
rm fail_check
touch fail_reload
if all_lists; then fail 'reload failure ignored'; fi
cmp before out.json
snapshot_lists | diff -u initial -
test ! -s calls
rm fail_reload
: >reloads
: >checks
: >calls
all_lists
test "$(wc -l <calls)" -eq 1
grep -q 'flush set inet .*demo_subnets' applied
grep -q 'flush set inet .*other_subnets' applied
grep -q '192.0.2.100' applied
test "$(wc -l <checks)" -eq 1
test "$(wc -l <reloads)" -eq 1
test -s state/list-update.timestamp
for ip in 192.0.2.55 192.0.2.77 198.51.100.41 203.0.113.2; do
  for port in 80 443; do grep -Fq "$ip . $port" applied || fail "missing $ip . $port"; done
done
grep -Fq '198.51.100.40 . 443' applied
! grep -Fq '198.51.100.40 . 80' applied || fail 'inner port restriction lost'
node - <<'JS'
const c = require('./out.json'),assert = require('node:assert/strict');
for (const id of ['onlydns-youtube','onlydns-github','demo-telegram']) {
  const tag = id+'-community-ruleset', entry = c.route.rule_set.find(x=>x.tag===tag);
  assert.equal(entry.format,'binary');
  assert(require('node:fs').existsSync(entry.path));
  assert(c.dns.rules.some(r=>[r.rule_set].flat().includes(tag)));
}
assert.deepEqual(require('./out.json.rulesets/onlydns-lists-ruleset.json').rules,[{domain_suffix:['remote.example']}]);
JS
printf 'next.example\n203.0.113.3\n' >payload
all_lists
test "$(wc -l <checks)" -eq 1
test "$(wc -l <reloads)" -eq 1
grep -q '203.0.113.3' applied
! grep -q '203.0.113.2' applied || fail 'old IP remained'
# The last domain can disappear and return while a section keeps IPs.
printf '203.0.113.4\n' >payload
printf 'good-replacement\n' >binary
printf 'changed.example\n' >dns-payload
snapshot_lists >previous-state
cp reloads saved-reloads
cp calls saved-calls
printf 'malformed final section\n' >dns-payload
if all_lists; then fail 'partially published an update before the last section validated'; fi
snapshot_lists | diff -u previous-state -
cmp saved-calls calls
cmp saved-reloads reloads
printf 'changed.example\n' >dns-payload
for error in fail_check fail_reload reject; do
  touch "$error"
  if all_lists; then fail "accepted $error"; fi
  rm "$error"
  snapshot_lists | diff -u previous-state -
  test ! -e wrong-restore-order
  if [[ "$error" != reject ]]; then cmp saved-calls calls; fi
  if [[ "$error" == fail_check ]]; then
    cmp saved-reloads reloads
  else
    test "$(wc -l <reloads)" -eq 3 || fail 'missing recovery reload'
  fi
  cp saved-reloads reloads
done
all_lists
test "$(wc -l <reloads)" -eq 2
node -e 'if (require("./out.json").dns.rules.some(r=>[r.rule_set].flat().includes("demo-lists-ruleset"))) process.exit(1)'
printf 'back.example\n' >payload
all_lists
test "$(wc -l <reloads)" -eq 3
node -e 'if (!require("./out.json").dns.rules.some(r=>[r.rule_set].flat().includes("demo-lists-ruleset"))) process.exit(1)'
! grep -q '203.0.113.4' applied || fail 'last list IP was not removed'
grep -q '192.0.2.55' applied
printf 'bad\n' >binary
if all_lists; then fail 'malformed built-in replaced working SRS'; fi
grep -Fxq good-replacement persistent/youtube.srs
! grep -q SECRET events || fail 'secret in event log'
echo 'cold built-in, DNS and combined refresh checks passed'
