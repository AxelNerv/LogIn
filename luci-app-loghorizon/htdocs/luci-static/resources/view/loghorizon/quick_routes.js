"use strict";
"require baseclass";

// Keep the editor independent of LuCI and of the raw credentials in UCI.
const quickId = /^qr_(\d{10})_[0-9a-f]{8}$/;
const sectionId = /^[a-zA-Z0-9_]+$/;
const roles = ["site", "auth", "api", "files"];
const list = (value) => (Array.isArray(value) ? value : value ? [value] : []);
const words = (value) =>
  list(value)
    .flatMap((line) =>
      String(line)
        .replace(/(#|\/\/).*$/gm, "")
        .split(/[\s,]+/),
    )
    .filter(Boolean);
const enabled = (section) => !/^(0|off|false|no)$/i.test(section.enabled);
const expired = (section, now) =>
  !!section.temporary_until && Number(section.temporary_until) <= now;
const connection = (row) => ["connection", "vpn", "proxy", "outbound"].includes(row.action);
const rules = (rows) => rows.filter((row) => row[".type"] === "section");
const safeLabel = (label, fallback) =>
  typeof label === "string" &&
  label.length <= 90 &&
  !/[\\/:@?#=&<>\x00-\x1f]/.test(label) &&
  !/(token|password|secret|[a-z0-9_-]{32})/i.test(label)
    ? label.trim() || fallback
    : fallback;
const title = (row) => safeLabel(row.label, row[".name"]);

function domain(input) {
  const raw = String(input || "").trim();
  if (!raw || /[\s\\]/.test(raw) || !/^(https?:\/\/)?[^/?#:@]+(:[0-9]+)?([/?#]|$)/i.test(raw))
    throw new Error("domain");
  const url = new URL(/^https?:\/\//i.test(raw) ? raw : "https://" + raw);
  const name = url.hostname.toLowerCase().replace(/\.$/, "");
  if (
    url.username ||
    url.password ||
    name.length > 253 ||
    !name.includes(".") ||
    /^\d+(\.\d+){3}$/.test(name) ||
    !name.split(".").every((part) => /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/.test(part))
  )
    throw new Error("domain");
  return name;
}

// Compare prefix bits, including non-octet masks and compressed IPv6.
function network(value) {
  const [addr, mask, extra] = String(value).split("/");
  if (extra != null || (mask != null && !/^\d{1,3}$/.test(mask))) return null;
  let parts, width;
  if (addr.includes(":")) {
    if (!/^[\da-f:.]+$/i.test(addr)) return null;
    let host;
    try {
      host = new URL("http://[" + addr + "]/").hostname.slice(1, -1);
    } catch {
      return null;
    }
    const [left, right] = host.split("::").map((x) => (x ? x.split(":") : []));
    parts = right ? left.concat(Array(8 - left.length - right.length).fill("0"), right) : left;
    width = 16;
  } else {
    parts = addr.split(".");
    if (parts.length !== 4 || parts.some((p) => !/^(0|[1-9]\d{0,2})$/.test(p) || +p > 255))
      return null;
    width = 8;
  }
  const bits = parts
    .map((p) =>
      parseInt(p, width === 8 ? 10 : 16)
        .toString(2)
        .padStart(width, "0"),
    )
    .join("");
  if (+mask > bits.length) return null;
  return { family: bits.length, prefix: bits.slice(0, mask == null ? bits.length : +mask) };
}

function covers(a, b) {
  const x = network(a),
    y = network(b);
  return x && y && x.family === y.family && y.prefix.startsWith(x.prefix);
}
function overlap(a, b) {
  return !!(covers(a, b) || covers(b, a));
}

function condition(row, key) {
  const text = words(row[key + "_text"]);
  return row[key + "_text_mode"] === "1" ||
    row.conditions_text_mode === "1" ||
    !list(row[key]).length
    ? text
    : words(row[key]);
}
function sources(row) {
  return condition(row, "source_ip_cidr");
}

function hosts(row) {
  const result = [];
  const exact = Array.isArray(row.domain) ? condition(row, "domain") : words(row.domain_text);
  const combined = [
    ...words(Array.isArray(row.domain) ? "" : row.domain),
    ...words(row.domain_suffix_text),
    ...list(row.domain_suffix),
  ];
  for (const token of [...exact.map((v) => "full:" + v), ...combined]) {
    const full = /^full:/i.test(token);
    const value = token.replace(/^(full:)+/i, "");
    if (value.includes(":")) continue;
    const childrenOnly = !full && value.startsWith(".");
    try {
      const bare = value.replace(/^\./, "");
      // Legacy suffixes also include top-level zones such as .org.
      const name =
        bare.length <= 253 && /^[a-z0-9-]+(?:\.[a-z0-9-]+)*$/i.test(bare)
          ? bare.toLowerCase()
          : domain(bare);
      result.push({ name, full, childrenOnly });
    } catch {
      /* Skip malformed legacy entries and non-domain matchers. */
    }
  }
  if (
    result.some((h) => !h.full && !h.childrenOnly && h.name === "exitlag.com") &&
    !result.some((h) => !h.full && h.name === "exitlag.net")
  )
    result.push({ name: "exitlag.net", full: false, childrenOnly: false });
  return result;
}

// generator.uc reserves one stable selector per section. A selector with one
// reference follows that section's selected node and its existing failover policy.
function outboundTag(id) {
  return id + (id === "direct" || id === "bypass" ? "-out-1" : "-out");
}
function reference(id, target) {
  return JSON.stringify({ type: "selector", tag: id + "_route", outbounds: [outboundTag(target)] });
}
function linked(row) {
  if (!quickId.test(row[".name"]) || !connection(row) || list(row.outbound_jsons).length !== 1)
    return null;
  try {
    const text = list(row.outbound_jsons)[0];
    const target = JSON.parse(text).outbounds[0].match(/^(\w+)-out(?:-1)?$/)[1];
    return reference(row[".name"], target) === text ? target : null;
  } catch {
    return null;
  }
}

function connections(rows, now) {
  const result = [];
  for (const row of rules(rows)) {
    const id = row[".name"];
    if (
      !sectionId.test(id) ||
      quickId.test(id) ||
      !connection(row) ||
      !enabled(row) ||
      expired(row, now) ||
      row.temporary_until
    )
      continue;
    const children = rows.filter((r) => r.section === id);
    const types = [];
    if (list(row.selector_proxy_links).length) types.push("manual");
    if (
      row.interface ||
      list(row.interfaces).length ||
      children.some((r) => r[".type"] === "section_interface" && r.name)
    )
      types.push("interface");
    if (list(row.outbound_jsons).length || row.outbound_json) types.push("import");
    if (
      list(row.subscription_urls).length ||
      children.some((r) => r[".type"] === "subscription_url" && r.url)
    )
      types.push("subscription");
    if (!types.length) continue;
    if (
      children.some((r) => ["urltest", "priority_group"].includes(r[".type"])) ||
      list(row.priority_groups).length ||
      list(row.urltests).length ||
      row.urltest_enabled === "1"
    )
      types.push("group");
    result.push({ id, label: title(row), types });
  }
  return result;
}

function build(rows, id, draft, now) {
  if (!quickId.test(id) || rows.some((r) => r[".name"] === id)) throw new Error("id");
  const fields = roles.filter((role) => role === "site" || draft[role]?.trim());
  const names = fields.map((role) => domain(draft[role]));
  if (
    names.some((name, i) =>
      names.some(
        (other, j) =>
          i !== j && (name === other || (draft.subdomains && name.endsWith("." + other))),
      ),
    )
  )
    throw new Error("duplicate");
  const ips = [...new Set(draft.sources)];
  if (ips.some((ip) => !network(ip))) throw new Error("source");
  const options = {
    enabled: "1",
    label: names[0],
    domain: names.map((n) => (draft.subdomains ? n : "full:" + n)).join(" "),
    quick_roles: fields.join(" "),
  };
  if (ips.length) options.source_ip_cidr = ips;
  if (draft.until) {
    if (!Number.isSafeInteger(draft.until) || draft.until <= now || draft.until > 9999999999)
      throw new Error("expired");
    options.temporary_until = String(draft.until);
  }
  if (draft.target === "@direct") options.action = "bypass";
  else if (draft.target === "@block") options.action = "block";
  else {
    if (!connections(rows, now).some((item) => item.id === draft.target)) throw new Error("target");
    options.action = "connection";
    options.outbound_jsons = [reference(id, draft.target)];
  }
  return options;
}

// Only reverse untouched, dedicated quick rules. An expert edit, a missing
// target or a dependent section makes this an expert-only change.
function owned(row) {
  if (!row || !quickId.test(row[".name"]) || row[".type"] !== "section") return false;
  const keys = [
    "enabled",
    "label",
    "domain",
    "quick_roles",
    "source_ip_cidr",
    "temporary_until",
    "action",
    "outbound_jsons",
  ];
  if (Object.keys(row).some((k) => !k.startsWith(".") && !keys.includes(k))) return false;
  const fields = words(row.quick_roles),
    names = words(row.domain);
  if (
    !["0", "1"].includes(row.enabled) ||
    fields[0] !== "site" ||
    fields.length !== names.length ||
    fields.some((f, i) => !roles.includes(f) || fields.indexOf(f) !== i) ||
    list(row.source_ip_cidr).some((ip) => !network(ip)) ||
    (row.temporary_until && !/^\d+$/.test(row.temporary_until))
  )
    return false;
  try {
    const bare = names.map((name) => name.replace(/^full:/, ""));
    if (bare[0] !== row.label || bare.some((name) => domain(name) !== name)) return false;
  } catch {
    return false;
  }
  return row.action === "connection"
    ? !!linked(row)
    : ["bypass", "block"].includes(row.action) && !row.outbound_jsons;
}

function toggle(rows, id, now) {
  const row = rows.find((r) => r[".name"] === id);
  if (
    !owned(row) ||
    expired(row, now) ||
    rows.some(
      (r) =>
        r !== row &&
        (Object.entries(r).some(([k, v]) => !k.startsWith(".") && list(v).includes(id)) ||
          list(r.outbound_jsons || r.outbound_json).some((text) =>
            text.includes('"' + outboundTag(id) + '"'),
          )),
    )
  )
    throw new Error("protected");
  if (enabled(row)) return "0";
  if (linked(row) && !connections(rows, now).some((item) => item.id === linked(row)))
    throw new Error("target");
  return "1";
}

function containsHost(a, b) {
  return a.name === b.name
    ? a.full
      ? b.full
      : !a.childrenOnly || b.childrenOnly
    : !a.full && b.name.endsWith("." + a.name);
}

function conflicts(rows, candidate, now) {
  const wanted = sources(candidate),
    targets = hosts(candidate),
    result = [];
  rules(rows).forEach((row, index) => {
    if (!enabled(row) || expired(row, now)) return;
    const source = sources(row);
    const any = (ips) =>
      !ips.length || !wanted.length || ips.some((a) => wanted.some((b) => overlap(a, b)));
    const every = (ips) =>
      !ips.length || (wanted.length && wanted.every((b) => ips.some((a) => covers(a, b))));
    const full = list(row.fully_routed_ips);
    const unconditional = full.length && any(full);
    if (!unconditional && !any(source)) return;
    const previous = hosts(row);
    const uncertain =
      [
        "community_lists",
        "domain_ip_lists",
        "rule_set",
        "rule_set_with_subnets",
        "ip_cidr",
        "ip_cidr_text",
        "domain_regex",
        "domain_regex_text",
        "domain_keyword",
        "domain_keyword_text",
      ].some((k) => list(row[k]).length) ||
      /(?:regex|keyword):/i.test(
        row.domain + " " + row.domain_suffix + " " + row.domain_suffix_text,
      );
    if (!unconditional && !previous.length && !uncertain) return;
    for (const target of targets) {
      const matches =
        any(source) && previous.some((p) => containsHost(p, target) || containsHost(target, p));
      if (!unconditional && !matches && !uncertain) continue;
      const complete =
        (unconditional && every(full)) ||
        (matches &&
          every(source) &&
          !words(row.ports).length &&
          !words(row.ports_text).length &&
          previous.some((p) => containsHost(p, target)));
      let kind = "partial";
      if (!matches && !unconditional) kind = "unknown";
      else if (row.action === "dns") kind = "dns";
      else if (complete)
        kind =
          row.action === candidate.action &&
          (row.action !== "connection" || (linked(row) || row[".name"]) === linked(candidate))
            ? "duplicate"
            : "shadow";
      result.push({
        id: row[".name"],
        index: index + 1,
        host: target.name,
        kind,
        unconditional: !!unconditional,
      });
    }
  });
  return result;
}

return baseclass.extend({
  rules,
  title,
  enabled,
  expired,
  hosts,
  sources,
  connections,
  connection,
  outboundTag,
  linked,
  build,
  toggle,
  owned,
  domain,
  network,
  overlap,
  conflicts,
  words,
  safeLabel,
});
