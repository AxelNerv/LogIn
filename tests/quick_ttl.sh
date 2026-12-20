#!/usr/bin/env bash
set -euo pipefail
base=$(cd "$(dirname "$0")/.." && pwd)
lib="$base/loghorizon/files/usr/lib"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cd "$dir"
id=qr_1234567890_abcd1234
until=$(($(date +%s) + 3600))
export LOGHORIZON_RUNTIME_STATE_DIR="$dir/runtime" LOGHORIZON_LIB="$lib" LOGHORIZON_UCI_STATE_FILE="$dir/settings"
printf 'loghorizon.settings=settings\nloghorizon.settings.config_path=%s/live.json\n' "$dir" > settings
cat > source.json <<JSON
{"settings":{},"section":[
{".name":"nl","enabled":"1","action":"outbound","outbound_json":"{\"type\":\"socks\",\"server\":\"127.0.0.1\",\"server_port\":19001}"},
{".name":"$id","enabled":"1","action":"connection","domain":"full:login.example cdn.example","source_ip_cidr":["192.168.10.2/32"],"temporary_until":"$until","outbound_jsons":["{\"type\":\"selector\",\"tag\":\"${id}_route\",\"outbounds\":[\"nl-out\"]}"]}]}
JSON
gen() { ucode -L "$lib" "$lib/singbox/generator.uc" generate-config-fixture "$1" "$dir/live.json" 127.0.0.1 0; }
gen source.json
jq -e --arg id "$id" 'any(.route.rules[]; .outbound==$id+"-out" and .rule_set!=null and .domain==null and .source_ip_cidr==["192.168.10.2/32"])' live.json >/dev/null
file=$(jq -r '.route.rule_set[0].path' live.json)
jq -e '.rules[0].domain==["login.example"] and .rules[0].domain_suffix==["cdn.example"]' "$file" >/dev/null
ucode "$base/loghorizon/files/usr/bin/loghorizon" timed_rules_tick >/dev/null
jq -e '.rules|length==1' "$file" >/dev/null
jq '.section[1].temporary_until="1"' source.json > expired.json
gen expired.json
jq -e --arg id "$id" 'all(.outbounds[]; (.tag|contains($id))|not)' live.json >/dev/null
ucode -L "$lib" "$lib/singbox/generator.uc" generate-config-fixture source.json "$dir/live.json" 127.0.0.1 0 1 nl
jq -e --arg id "$id" 'all(.outbounds[]; (.tag|contains($id))|not)' live.json >/dev/null
# A running rule expires in place. No rebuild or UCI commit is needed.
gen source.json
sed -i "s/$until/1234567890/g" live.json
past=$(jq -r '.route.rule_set[0].path' live.json)
cp "$file" "$past"
ucode "$base/loghorizon/files/usr/bin/loghorizon" timed_rules_tick >/dev/null
jq -e '.rules==[]' "$past" >/dev/null
echo 'Quick rule exact/suffix, scope and expiration OK'
