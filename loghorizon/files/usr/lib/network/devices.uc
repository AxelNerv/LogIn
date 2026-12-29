#!/usr/bin/env ucode
// Connected LAN/Wi-Fi device discovery and zero-downtime Wi-Fi MAC block/unblock.

let fs = require("fs");
let uci_core = require("core.uci");
let common = require("core.common");

let as_string = common.as_string;
let array_or_empty = common.array_or_empty;
let object_or_empty = common.object_or_empty;

function trim_string(value) {
    return trim(as_string(value));
}

const DHCP_LEASES_FILE = getenv("LOGHORIZON_DHCP_LEASES_FILE") || "/tmp/dhcp.leases";
const ARP_FILE = getenv("LOGHORIZON_ARP_FILE") || "/proc/net/arp";
const IP_NEIGH_FILE = getenv("LOGHORIZON_IP_NEIGH_FILE") || "";
const HOSTAPD_MOCK_JSON = getenv("LOGHORIZON_HOSTAPD_MOCK_JSON") || "";
const HOSTAPD_RUN_DIR = getenv("LOGHORIZON_HOSTAPD_RUN_DIR") || "/var/run";
const MAX_BAN_TIME_MS = 2147483647;

function shell_quote(value) {
    return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function run_capture(cmd) {
    let p = fs.popen(cmd, "r");
    if (!p)
        return { code: 1, stdout: "" };
    let out = p.read("all") || "";
    let rc = p.close();
    if (rc == null)
        rc = 0;
    else if (rc > 255)
        rc = int(rc / 256);
    return { code: int(rc), stdout: out };
}

function normalize_mac(raw) {
    let mac = lc(trim_string(raw));
    if (!match(mac, /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/))
        return null;
    if (mac == "00:00:00:00:00:00" || mac == "ff:ff:ff:ff:ff:ff")
        return null;
    // Reject multicast MACs (LSB of first octet set).
    let first_byte = hex(substr(mac, 0, 2));
    if ((first_byte & 1) != 0)
        return null;
    return mac;
}

function is_valid_hostapd_object(name) {
    return match(as_string(name), /^hostapd\.[A-Za-z0-9_.-]+$/);
}

function band_from_freq(freq) {
    let f = int(freq || 0);
    if (f >= 5925)
        return "6 ГГц";
    if (f >= 4900)
        return "5 ГГц";
    if (f >= 2400)
        return "2.4 ГГц";
    return "";
}

function read_dhcp_leases() {
    let content = fs.readfile(DHCP_LEASES_FILE);
    let out = {};
    if (!content)
        return out;
    for (let line in split(content, "\n")) {
        line = trim_string(line);
        if (line == "")
            continue;
        let parts = split(line, /\s+/);
        if (length(parts) < 4)
            continue;
        let mac = normalize_mac(parts[1]);
        let ip = trim_string(parts[2]);
        let name = trim_string(parts[3]);
        if (!mac)
            continue;
        if (name == "*" || name == "-")
            name = "";
        out[mac] = {
            mac,
            ip,
            name,
            expires: int(parts[0] || 0)
        };
    }
    return out;
}

function read_arp_neighbors() {
    let by_mac = {};
    let arp_text = fs.readfile(ARP_FILE);
    if (arp_text) {
        let lines = split(arp_text, "\n");
        for (let i = 1; i < length(lines); i++) {
            let line = trim_string(lines[i]);
            if (line == "")
                continue;
            let parts = split(line, /\s+/);
            if (length(parts) < 6)
                continue;
            let ip = trim_string(parts[0]);
            let flags = trim_string(parts[2]);
            let mac = normalize_mac(parts[3]);
            let dev = trim_string(parts[5]);
            if (!mac || dev == "" || !match(dev, /^(br-|lan|phy|wlan|ath|ra)/))
                continue;
            let complete = (flags == "0x2" || flags == "0x6");
            by_mac[mac] = {
                mac,
                ip,
                dev,
                reachable: complete,
                state: complete ? "REACHABLE" : "INCOMPLETE"
            };
        }
    }

    let neigh_text = "";
    if (IP_NEIGH_FILE != "") {
        neigh_text = fs.readfile(IP_NEIGH_FILE) || "";
    } else if (HOSTAPD_MOCK_JSON == "") {
        let res = run_capture("ip -4 neigh show 2>/dev/null");
        if (res.code == 0)
            neigh_text = res.stdout;
    }

    if (neigh_text != "") {
        for (let line in split(neigh_text, "\n")) {
            line = trim_string(line);
            if (line == "")
                continue;
            let m = match(line, /^([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)\s+dev\s+(\S+)\s+lladdr\s+([0-9a-fA-F:]+)\s+.*?\b([A-Z]+)$/);
            if (!m)
                continue;
            let ip = m[1];
            let dev = m[2];
            let mac = normalize_mac(m[3]);
            let state = m[4];
            if (!mac || !match(dev, /^(br-|lan|phy|wlan|ath|ra)/))
                continue;
            let online = (state == "REACHABLE" || state == "DELAY" || state == "PROBE" || state == "PERMANENT");
            let prev = by_mac[mac];
            by_mac[mac] = {
                mac,
                ip,
                dev,
                reachable: online || (prev && prev.reachable && state == "STALE"),
                state
            };
        }
    }
    return by_mac;
}

function read_wireless_state() {
    let blocked = {};
    let ifaces = [];
    let wireless_available = false;

    if (!uci_core.available())
        return { wireless_available: false, ifaces: [], blocked: {} };

    let list = uci_core.section_objects("wireless", "wifi-iface");
    for (let sec in array_or_empty(list)) {
        if (type(sec) != "object")
            continue;
        let sec_name = as_string(sec[".name"] || "");
        if (sec_name == "")
            continue;
        let mode = lc(trim_string(sec.mode || "ap"));
        if (mode != "ap" && mode != "")
            continue;
        wireless_available = true;
        let macfilter = lc(trim_string(sec.macfilter || ""));
        let raw_list = sec.maclist;
        let maclist = [];
        if (type(raw_list) == "array") {
            for (let item in raw_list) {
                let nm = normalize_mac(item);
                if (nm)
                    push(maclist, nm);
            }
        } else if (type(raw_list) == "string" && trim_string(raw_list) != "") {
            for (let item in split(raw_list, /\s+/)) {
                let nm = normalize_mac(item);
                if (nm)
                    push(maclist, nm);
            }
        }
        if (macfilter == "deny") {
            for (let nm in maclist)
                blocked[nm] = true;
        }
        push(ifaces, {
            section: sec_name,
            device: as_string(sec.device || ""),
            ssid: as_string(sec.ssid || ""),
            disabled: sec.disabled == "1",
            macfilter,
            maclist
        });
    }

    return { wireless_available, ifaces, blocked };
}

function list_hostapd_objects() {
    if (HOSTAPD_MOCK_JSON != "") {
        let mock = common.read_json_file(HOSTAPD_MOCK_JSON);
        if (type(mock) == "object" && type(mock.aps) == "object")
            return keys(mock.aps);
        return [];
    }
    let res = run_capture("ubus list 'hostapd.*' 2>/dev/null");
    if (res.code != 0 || trim_string(res.stdout) == "")
        return [];
    let out = [];
    for (let line in split(res.stdout, "\n")) {
        line = trim_string(line);
        if (is_valid_hostapd_object(line))
            push(out, line);
    }
    return out;
}

function read_hostapd_snapshot() {
    if (HOSTAPD_MOCK_JSON != "") {
        let mock = common.read_json_file(HOSTAPD_MOCK_JSON);
        if (type(mock) == "object" && type(mock.aps) == "object")
            return mock.aps;
        return {};
    }

    let aps = {};
    for (let obj in list_hostapd_objects()) {
        let st_res = run_capture("ubus call " + shell_quote(obj) + " get_status 2>/dev/null");
        let cl_res = run_capture("ubus call " + shell_quote(obj) + " get_clients 2>/dev/null");
        let bn_res = run_capture("ubus call " + shell_quote(obj) + " list_bans 2>/dev/null");
        let status = {};
        let clients = {};
        let bans = [];
        try {
            if (st_res.code == 0 && trim_string(st_res.stdout) != "")
                status = object_or_empty(json(st_res.stdout));
        } catch (e) {}
        try {
            if (cl_res.code == 0 && trim_string(cl_res.stdout) != "") {
                let parsed = object_or_empty(json(cl_res.stdout));
                clients = object_or_empty(parsed.clients);
            }
        } catch (e) {}
        try {
            if (bn_res.code == 0 && trim_string(bn_res.stdout) != "") {
                let parsed = object_or_empty(json(bn_res.stdout));
                bans = array_or_empty(parsed.clients);
            }
        } catch (e) {}
        aps[obj] = {
            ifname: substr(obj, 8),
            ssid: as_string(status.ssid || ""),
            freq: int(status.freq || 0),
            clients,
            bans
        };
    }
    return aps;
}

function device_sort_rank(dev) {
    if (dev.online && dev.medium == "wifi")
        return 0;
    if (dev.online && dev.medium == "lan")
        return 1;
    if (dev.wifi_blocked)
        return 2;
    return 3;
}

function cmd_list() {
    let leases = read_dhcp_leases();
    let neighbors = read_arp_neighbors();
    let wireless = read_wireless_state();
    let aps = read_hostapd_snapshot();
    let by_mac = {};

    function ensure_entry(mac) {
        if (!by_mac[mac]) {
            by_mac[mac] = {
                mac,
                ip: "",
                name: "",
                online: false,
                medium: "offline",
                ssid: "",
                band: "",
                signal: null,
                rx_bytes: 0,
                tx_bytes: 0,
                wifi_blocked: !!wireless.blocked[mac]
            };
        }
        return by_mac[mac];
    }

    for (let mac, lease in leases) {
        let entry = ensure_entry(mac);
        entry.ip = lease.ip || entry.ip;
        entry.name = lease.name || entry.name;
    }

    for (let mac, nb in neighbors) {
        let entry = ensure_entry(mac);
        if (nb.ip && entry.ip == "")
            entry.ip = nb.ip;
        if (nb.reachable) {
            entry.online = true;
            if (entry.medium == "offline")
                entry.medium = "lan";
        }
    }

    let ap_count = 0;
    for (let obj, ap in aps) {
        ap_count++;
        let ap_ssid = as_string(ap.ssid || "");
        let ap_band = band_from_freq(ap.freq);
        for (let raw_mac, info in object_or_empty(ap.clients)) {
            let mac = normalize_mac(raw_mac);
            if (!mac)
                continue;
            info = object_or_empty(info);
            let entry = ensure_entry(mac);
            entry.online = true;
            entry.medium = "wifi";
            entry.ssid = ap_ssid;
            entry.band = ap_band;
            if (info.signal != null)
                entry.signal = int(info.signal);
            let bytes = object_or_empty(info.bytes);
            entry.rx_bytes = int(bytes.rx || 0);
            entry.tx_bytes = int(bytes.tx || 0);
        }
        for (let raw_ban in array_or_empty(ap.bans)) {
            let mac = normalize_mac(raw_ban);
            if (!mac)
                continue;
            let entry = ensure_entry(mac);
            entry.wifi_blocked = true;
        }
    }

    for (let mac, _ in wireless.blocked) {
        let entry = ensure_entry(mac);
        entry.wifi_blocked = true;
    }

    let devices = [];
    for (let mac, entry in by_mac)
        push(devices, entry);

    devices = sort(devices, function(a, b) {
        let ra = device_sort_rank(a);
        let rb = device_sort_rank(b);
        if (ra != rb)
            return ra - rb;
        let na = lc(a.name || a.ip || a.mac);
        let nb = lc(b.name || b.ip || b.mac);
        if (na < nb)
            return -1;
        if (na > nb)
            return 1;
        return a.mac < b.mac ? -1 : (a.mac > b.mac ? 1 : 0);
    });

    common.write_json({
        ok: true,
        wireless_available: wireless.wireless_available || ap_count > 0,
        ap_count,
        devices
    });
    return 0;
}

function sync_hostapd_macfile(ifname, maclist) {
    let path = HOSTAPD_RUN_DIR + "/hostapd-" + ifname + ".maclist";
    if (!fs.stat(path))
        return false;
    let lines = [];
    for (let m in maclist)
        push(lines, m);
    let data = length(lines) > 0 ? join("\n", lines) + "\n" : "";
    let f = fs.open(path, "w", 0644);
    if (!f)
        return false;
    f.write(data);
    f.close();
    return true;
}

function apply_hostapd_ban(mac, block, combined_maclist) {
    if (HOSTAPD_MOCK_JSON != "")
        return 0;
    let applied = 0;
    for (let obj in list_hostapd_objects()) {
        let ifname = substr(obj, 8);
        if (sync_hostapd_macfile(ifname, combined_maclist))
            run_capture("ubus call " + shell_quote(obj) + " reload 2>/dev/null");
        let payload = block
            ? sprintf('{"addr":"%s","reason":5,"deauth":true,"ban_time":%d}', mac, MAX_BAN_TIME_MS)
            : sprintf('{"addr":"%s","reason":1,"deauth":false,"ban_time":0}', mac);
        let res = run_capture("ubus call " + shell_quote(obj) + " del_client " + shell_quote(payload) + " 2>/dev/null");
        if (res.code == 0)
            applied++;
    }
    return applied;
}

function write_uci_maclist(sec_name, list_items) {
    let path = "wireless." + sec_name + ".maclist";
    uci_core.delete(path);
    for (let item in list_items)
        uci_core.add_list(path, item);
}

function update_wireless_macfilter(mac, block) {
    if (!uci_core.available())
        return { ok: false, error: "uci_unavailable" };

    let sections = uci_core.section_objects("wireless", "wifi-iface");
    let updated = 0;
    let all_denied = {};

    for (let sec in array_or_empty(sections)) {
        if (type(sec) != "object")
            continue;
        let sec_name = as_string(sec[".name"] || "");
        if (sec_name == "")
            continue;
        let mode = lc(trim_string(sec.mode || "ap"));
        if (mode != "ap" && mode != "")
            continue;

        let macfilter = lc(trim_string(sec.macfilter || ""));
        let current = [];
        let seen = {};
        let raw_list = sec.maclist;
        let src = type(raw_list) == "array"
            ? raw_list
            : (type(raw_list) == "string" && trim_string(raw_list) != "" ? split(raw_list, /\s+/) : []);
        for (let item in src) {
            let nm = normalize_mac(item);
            if (nm && !seen[nm]) {
                seen[nm] = true;
                push(current, nm);
            }
        }

        if (block) {
            if (macfilter == "allow") {
                let next = filter(current, (x) => x != mac);
                write_uci_maclist(sec_name, next);
            } else {
                if (!seen[mac])
                    push(current, mac);
                uci_core.set("wireless." + sec_name + ".macfilter", "deny");
                write_uci_maclist(sec_name, current);
                for (let nm in current)
                    all_denied[nm] = true;
            }
            updated++;
        } else {
            if (macfilter == "allow") {
                if (!seen[mac])
                    push(current, mac);
                write_uci_maclist(sec_name, current);
                updated++;
            } else {
                let next = filter(current, (x) => x != mac);
                if (length(next) > 0) {
                    write_uci_maclist(sec_name, next);
                    for (let nm in next)
                        all_denied[nm] = true;
                } else {
                    uci_core.delete("wireless." + sec_name + ".maclist");
                    if (macfilter == "deny")
                        uci_core.delete("wireless." + sec_name + ".macfilter");
                }
                updated++;
            }
        }
    }

    if (updated == 0)
        return { ok: false, error: "no_wifi_ap" };

    if (!uci_core.commit("wireless"))
        return { ok: false, error: "uci_commit_failed" };

    let denied_list = keys(all_denied);
    let hostapd_count = apply_hostapd_ban(mac, block, denied_list);

    return {
        ok: true,
        mac,
        wifi_blocked: !!block,
        updated_ifaces: updated,
        hostapd_aps: hostapd_count
    };
}

function cmd_wifi_block(raw_mac, block) {
    let mac = normalize_mac(raw_mac);
    if (!mac) {
        common.write_json({ ok: false, error: "invalid_mac" });
        return 1;
    }
    let result = update_wireless_macfilter(mac, block);
    common.write_json(result);
    return result.ok ? 0 : 1;
}

function main() {
    let action = ARGV[0] || "list";
    if (action == "list")
        return cmd_list();
    if (action == "wifi-block")
        return cmd_wifi_block(ARGV[1] || "", true);
    if (action == "wifi-unblock")
        return cmd_wifi_block(ARGV[1] || "", false);
    common.write_json({ ok: false, error: "invalid_command" });
    return 1;
}

exit(main());
