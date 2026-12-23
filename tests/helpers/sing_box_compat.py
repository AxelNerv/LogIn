"""Offline compatibility test. Only the download, logging and nft commands are doubles."""
import json
import os
from pathlib import Path
import select
import socket
import subprocess
import sys
import tempfile
import time
from contextlib import ExitStack

LIB = Path(__file__).resolve().parents[2] / "loghorizon/files/usr/lib"
SB = Path(sys.argv[1]).resolve()
VERSION = sys.argv[2]
LOOPBACK = "127.0.0.1"
MARKER = "FAKE_PRIVATE_KEY"
TAG = "proxy-lists-ruleset"
LIST = Path("out.json.rulesets") / (TAG + ".json")
PROXY = {".name": "proxy", ".type": "section", "action": "outbound",
         "outbound_json": '{"type":"direct"}',
         "domain_ip_lists": [f"https://lists.example/{MARKER}/list.txt?token={MARKER}"]}
FALLBACK = {".name": "second", ".type": "section", "action": "outbound",
            "domain_suffix": ["example.net"], "outbound_json": '{"type":"direct"}'}


def run(*args, success=True):
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, timeout=15)
    assert MARKER not in result.stdout, "private URL in command output"
    assert (result.returncode == 0) == success, result.stdout
    return result.stdout


def uc(script, *args, **kwargs):
    return run("ucode", "-L", LIB, LIB / script, *args, **kwargs)


def generate(sections):
    fixture = {"settings": {"dns_server": "192.0.2.1"}, "section": sections}
    Path("fixture.json").write_text(json.dumps(fixture))
    uc("singbox/generator.uc", "generate-config-fixture", "fixture.json",
       str(Path("out.json").resolve()), LOOPBACK, "0", "1", "", VERSION)
    return json.loads(Path("out.json").read_text())


def update(data):
    payload = Path("payload")
    if data:
        payload.write_text(data)
    else:
        payload.unlink()
    uc("components/updates.uc", "rebuild-domain-ip-lists-fixture", "fixture.json",
       "proxy", success=bool(data))
    assert MARKER not in Path("events").read_text(), "private URL in system log"


def matches(value, expected):
    # A non-match has exit code zero too.
    output = run(SB, "rule-set", "match", LIST, value)
    assert ("match rules." in output) == expected, (value, output)


def bind(stack, kind=socket.SOCK_STREAM):
    sock = stack.enter_context(socket.socket(socket.AF_INET, kind))
    sock.bind((LOOPBACK, 0))
    return sock


def probe(config, domain, winner):
    # Retain generated rule order and DNS actions. Replace privileged listeners
    # and all egress with loopback sockets. No system DNS, TPROXY or real proxy.
    with ExitStack() as stack:
        listeners = {tag: bind(stack) for tag in ("proxy-out", "second-out", "direct-out")}
        for sock in listeners.values():
            sock.listen()
        tcp = bind(stack)
        udp = bind(stack, socket.SOCK_DGRAM)
        route = config["route"]
        dns = config["dns"]
        for server in dns["servers"]:
            if server["type"] != "fakeip":
                assert server["type"] == "udp"
                server.update(server=LOOPBACK, server_port=1)
        test = {
            "inbounds": [
                dict(type="mixed", tag="tproxy-in", listen=LOOPBACK, listen_port=tcp.getsockname()[1]),
                dict(type="direct", tag="dns-in", listen=LOOPBACK, listen_port=udp.getsockname()[1], network="udp"),
            ],
            "outbounds": [dict(type="http", tag=tag, server=LOOPBACK, server_port=s.getsockname()[1])
                          for tag, s in listeners.items()],
            "route": {k: route[k] for k in ("rules", "rule_set", "final", "default_domain_resolver")},
            "dns": dns,
        }
        Path("test.json").write_text(json.dumps(test))
        addr, dns_addr = tcp.getsockname(), udp.getsockname()
        tcp.close()
        udp.close()
        with open("sing-box.log", "w") as log:
            proc = subprocess.Popen([SB, "run", "-c", "test.json"], stdout=log, stderr=log)
            try:
                for _ in range(100):
                    assert proc.poll() is None, Path("sing-box.log").read_text()
                    try:
                        client = stack.enter_context(socket.create_connection(addr, timeout=1))
                        break
                    except ConnectionRefusedError:
                        time.sleep(.025)
                else:
                    raise RuntimeError("sing-box startup timed out")
                client.sendall(f"CONNECT {domain}:443 HTTP/1.1\r\nHost: {domain}:443\r\n\r\n".encode())
                ready, _, _ = select.select(list(listeners.values()), [], [], 3)
                assert ready == [listeners[winner]], f"wrong outbound for {domain}"
                if winner == "proxy-out":
                    # Ask the generated hijack-dns rule for an A record.
                    query = bytes.fromhex("133701000001000000000000")
                    for label in domain.split("."):
                        query += bytes([len(label)]) + label.encode()
                    sock = bind(stack, socket.SOCK_DGRAM)
                    sock.settimeout(3)
                    sock.sendto(query + bytes.fromhex("0000010001"), dns_addr)
                    answer = sock.recv(2048)
                    assert answer[:2] == b"\x13\x37" and answer[6:8] == b"\0\1"
                    assert answer[-4:-2] in (b"\xc6\x12", b"\xc6\x13"), "expected FakeIP"
            finally:
                proc.terminate()
                proc.wait(timeout=5)
        assert MARKER not in Path("sing-box.log").read_text()


def probe_device_dns(config):
    """Use actual UDP queries and exercise separate answers for different clients."""
    import ipaddress
    import struct

    with ExitStack() as stack:
        upstreams = {}
        for server in config["dns"]["servers"]:
            if server["type"] == "fakeip":
                continue
            listener = bind(stack, socket.SOCK_DGRAM)
            upstreams[listener] = server["tag"]
            server.update(server=LOOPBACK, server_port=listener.getsockname()[1])
        receiver = bind(stack, socket.SOCK_DGRAM)
        dest = receiver.getsockname()
        receiver.close()
        config["inbounds"] = [dict(type="direct", tag="source-dns-in", listen=LOOPBACK,
                                   listen_port=dest[1], network="udp")]
        config["route"].pop("default_mark", None)
        config["route"].pop("auto_detect_interface", None)
        config.pop("experimental", None)
        Path("device.json").write_text(json.dumps(config))
        log = stack.enter_context(open("device.log", "w"))
        proc = subprocess.Popen([SB, "run", "-c", "device.json"], stdout=log, stderr=log)
        stack.callback(proc.wait, timeout=5)
        stack.callback(proc.terminate)

        def ask(source, name, qtype, nested, expected, path):
            client = stack.enter_context(socket.socket(socket.AF_INET, socket.SOCK_DGRAM))
            client.bind((source, 0))
            question = b"".join(bytes([len(part)]) + part.encode() for part in name.split("."))
            question += b"\0" + struct.pack("!HH", qtype, 1)
            packet = bytes.fromhex("133701000001000000000000") + question
            client.sendto(packet, dest)
            until = time.monotonic() + 3
            seen = []
            while time.monotonic() < until:
                assert proc.poll() is None, Path("device.log").read_text()
                ready = select.select([client, *upstreams], [], [], .08)[0]
                if not ready and not seen:
                    client.sendto(packet, dest)  # allow for startup
                for sock in ready:
                    message, addr = sock.recvfrom(4096)
                    if sock is client:
                        assert message[3] & 15 == 0 and message[6:8] == b"\0\1", (seen, message)
                        length = 4 if qtype == 1 else 16
                        value = ipaddress.ip_address(message[-length:])
                        assert value in ipaddress.ip_network(expected), (name, source, value, seen, Path("device.log").read_text()[-600:])
                        assert seen == path, (name, seen, path)
                        return
                    tag = upstreams[sock]
                    seen.append(tag)
                    assert tag in ("dnsmasq-server", "dns-server"), tag
                    answer = ipaddress.ip_address(nested if tag == "dnsmasq-server" else expected).packed
                    response = message[:2] + bytes.fromhex("81800001000100000000") + question
                    response += struct.pack("!HHHIH", 0xc00c, qtype, 1, 120, len(answer)) + answer
                    sock.sendto(response, addr)
            raise AssertionError((name, seen, Path("device.log").read_text()[-500:]))

        local = ["dnsmasq-server"]
        retry = local + ["dns-server"]
        ask(LOOPBACK, "real.example.net", 1, "192.0.2.9", "192.0.2.9", local)
        ask(LOOPBACK, "fake.example.net", 1, "198.18.1.1", "192.0.2.20", retry)
        ask(LOOPBACK, "v6.example.net", 28, "fc00::1", "2001:db8::9", retry)
        ask(LOOPBACK, "real6.example.net", 28, "2001:db8::8", "2001:db8::8", local)
        ask("127.0.0.2", "real.example.net", 1, "192.0.2.9", "198.18.0.0/15", [])
        ask("127.0.0.3", "all.example.org", 1, "198.19.1.2", "192.0.2.42", retry)
        ask(LOOPBACK, "other.example.org", 1, "192.0.2.84", "192.0.2.84", local)
        print(VERSION, "device DNS, IPv4/IPv6, FakeIP fallback and client isolation OK")



def migration_gate():
    cap = uc("core/constants.uc", "get", "LOGHORIZON_SING_BOX_MAX_SUPPORTED_MINOR").strip()
    assert cap == "1.13"
    response_dns = VERSION.startswith("1.14.")
    uc("components/updater.uc", "sing-box-tag-within-minor", VERSION, cap, success=not response_dns)
    config = generate([{".name": "phone", ".type": "section", "action": "bypass",
                        "source_ip_cidr": ["127.0.0.1/32"], "domain_suffix": ["example.net"]},
                       {".name": "all", ".type": "section", "action": "bypass",
                        "fully_routed_ips": ["127.0.0.3/32"]}, FALLBACK])
    output = run(SB, "check", "-c", "out.json")
    assert "independent_cache" not in output
    assert ("independent_cache" not in config["dns"]) == response_dns
    probe_device_dns(config)


def check():
    assert run(SB, "version").splitlines()[0] == "sing-box version " + VERSION
    for cmd, body in {"nft": "exit 0", "logger": 'echo "$*" >>events', "curl": "exit 1",
                      "wget": 'test "$3" = -O && cp payload "$4"', "sleep": "exit 0"}.items():
        Path(cmd).write_text("#!/bin/sh\n" + body + "\n")
        Path(cmd).chmod(0o700)
    Path("sing-box").symlink_to(SB)
    Path("events").touch()
    Path("uci").write_text("loghorizon.proxy=section\nloghorizon.proxy.action=outbound\n")
    LIST.parent.mkdir()
    Path("out.json.section-cache").mkdir()
    os.environ.update(PATH=str(Path.cwd()) + ":" + os.environ["PATH"], LOGHORIZON_LIB=str(LIB),
                      LOGHORIZON_UCI_STATE_FILE=str(Path("uci").resolve()),
                      TMP_RULESET_FOLDER=str(LIST.parent.resolve()),
                      LOGHORIZON_RUNTIME_STATE_DIR=str(Path("state").resolve()))
    migration_gate()
    config = generate([PROXY, FALLBACK])
    output = run(SB, "check", "-c", "out.json")
    assert "independent_cache" not in output, output
    for section in ("dns", "route"):
        assert any(r.get("rule_set") == TAG for r in config[section]["rules"]), section
    probe(config, "old.example.net", "second-out")
    update("old.example.net\n203.0.113.1\n")
    probe(config, "old.example.net", "proxy-out")
    matches("203.0.113.1", True)
    update("new.example.net\n203.0.113.2\n")
    matches("203.0.113.1", False)
    matches("203.0.113.2", True)
    matches("old.example.net", False)
    probe(config, "old.example.net", "second-out")
    update(None)
    assert "lists.example" in Path("events").read_text(), "download failure not logged"
    probe(config, "new.example.net", "proxy-out")
    update("recovered.example.net\n")
    matches("new.example.net", False)
    probe(config, "recovered.example.net", "proxy-out")
    run(SB, "check", "-c", "out.json")
    print(VERSION, "cold start, priorities, FakeIP, replacement, outage, recovery and redaction passed")


with tempfile.TemporaryDirectory() as work:
    os.chdir(work)
    check()
