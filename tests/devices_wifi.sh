#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$ROOT_DIR/loghorizon/files/usr/lib"
DEVICES_UC="$LIB/network/devices.uc"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT

cat >"$W/uci.state" <<'UCI'
wireless.radio1=wifi-device
wireless.radio1.type=mac80211
wireless.radio1.band=5g
wireless.wifinet1=wifi-iface
wireless.wifinet1.device=radio1
wireless.wifinet1.mode=ap
wireless.wifinet1.ssid=TestNet
wireless.wifinet1.network=lan
UCI

cat >"$W/dhcp.leases" <<'LEASES'
1798500000 aa:bb:cc:dd:ee:01 192.168.9.10 gaming-pc *
1798500000 aa:bb:cc:dd:ee:02 192.168.9.20 phone *
1798500000 aa:bb:cc:dd:ee:03 192.168.9.30 tv *
LEASES

cat >"$W/arp" <<'ARP'
IP address       HW type     Flags       HW address            Mask     Device
192.168.9.10     0x1         0x2         aa:bb:cc:dd:ee:01     *        br-lan
192.168.9.20     0x1         0x2         aa:bb:cc:dd:ee:02     *        br-lan
192.168.9.30     0x1         0x0         aa:bb:cc:dd:ee:03     *        br-lan
ARP

cat >"$W/hostapd.json" <<'JSON'
{
  "aps": {
    "hostapd.phy1-ap0": {
      "ifname": "phy1-ap0",
      "ssid": "TestNet",
      "freq": 5180,
      "clients": {
        "aa:bb:cc:dd:ee:02": {
          "signal": -62,
          "bytes": { "rx": 1048576, "tx": 2097152 }
        }
      },
      "bans": []
    }
  }
}
JSON

export LOGHORIZON_UCI_STATE_FILE="$W/uci.state"
export LOGHORIZON_DHCP_LEASES_FILE="$W/dhcp.leases"
export LOGHORIZON_ARP_FILE="$W/arp"
export LOGHORIZON_HOSTAPD_MOCK_JSON="$W/hostapd.json"

list_before="$(ucode -L "$LIB" "$DEVICES_UC" list)"
block_ok="$(ucode -L "$LIB" "$DEVICES_UC" wifi-block AA:BB:CC:DD:EE:02)"
list_blocked="$(ucode -L "$LIB" "$DEVICES_UC" list)"
unblock_ok="$(ucode -L "$LIB" "$DEVICES_UC" wifi-unblock aa:bb:cc:dd:ee:02)"
list_after="$(ucode -L "$LIB" "$DEVICES_UC" list)"

set +e
bad_mac="$(ucode -L "$LIB" "$DEVICES_UC" wifi-block not-a-mac)"
bad_rc=$?
multicast_mac="$(ucode -L "$LIB" "$DEVICES_UC" wifi-block 01:00:5e:00:00:01)"
mc_rc=$?
set -e

node - "$list_before" "$block_ok" "$list_blocked" "$unblock_ok" "$list_after" "$bad_mac" "$bad_rc" "$multicast_mac" "$mc_rc" "$W/uci.state" <<'JS'
const assert = require('node:assert/strict');
const fs = require('node:fs');

const before = JSON.parse(process.argv[2]);
const blockRes = JSON.parse(process.argv[3]);
const blocked = JSON.parse(process.argv[4]);
const unblockRes = JSON.parse(process.argv[5]);
const after = JSON.parse(process.argv[6]);
const badMac = JSON.parse(process.argv[7]);
const badRc = Number(process.argv[8]);
const mcMac = JSON.parse(process.argv[9]);
const mcRc = Number(process.argv[10]);
const wirelessText = fs.readFileSync(process.argv[11], 'utf8');

assert.equal(before.ok, true);
assert.equal(before.wireless_available, true);
assert.equal(before.ap_count, 1);
assert.equal(before.devices.length, 3);
// Wi-Fi online sorted first, LAN online second, offline third
assert.equal(before.devices[0].mac, 'aa:bb:cc:dd:ee:02');
assert.equal(before.devices[0].medium, 'wifi');
assert.equal(before.devices[0].band, '5 ГГц');
assert.equal(before.devices[0].signal, -62);
assert.equal(before.devices[0].wifi_blocked, false);
assert.equal(before.devices[1].mac, 'aa:bb:cc:dd:ee:01');
assert.equal(before.devices[1].medium, 'lan');
assert.equal(before.devices[1].online, true);
assert.equal(before.devices[2].mac, 'aa:bb:cc:dd:ee:03');
assert.equal(before.devices[2].online, false);

assert.equal(blockRes.ok, true);
assert.equal(blockRes.wifi_blocked, true);
assert.equal(blockRes.mac, 'aa:bb:cc:dd:ee:02');
assert.equal(blocked.devices.find((d) => d.mac === 'aa:bb:cc:dd:ee:02').wifi_blocked, true);

assert.equal(unblockRes.ok, true);
assert.equal(unblockRes.wifi_blocked, false);
assert.equal(after.devices.find((d) => d.mac === 'aa:bb:cc:dd:ee:02').wifi_blocked, false);
assert.ok(!wirelessText.includes('macfilter'), 'macfilter deny must be cleaned when last MAC is unblocked');

assert.equal(badRc, 1);
assert.equal(badMac.error, 'invalid_mac');
assert.equal(mcRc, 1);
assert.equal(mcMac.error, 'invalid_mac');
JS

printf 'Connected devices and Wi-Fi block/unblock checks passed\n'
