#!/usr/bin/env ucode

const SRS_MAIN_URL = getenv("SRS_MAIN_URL") || "https://github.com/itdoginfo/allow-domains/releases/latest/download";
const SRS_TACHYON_URL = getenv("SRS_TACHYON_URL") || "https://github.com/Dushnilin/tachyon-lists/releases/latest/download";
const SRS_ADS_HAGEZI_PRO_URL = getenv("SRS_ADS_HAGEZI_PRO_URL") || "https://github.com/zxc-rv/ad-filter/releases/latest/download/adlist.srs";
const SRS_SUPERCELL_URL = getenv("SRS_SUPERCELL_URL") || "https://raw.githubusercontent.com/ushan0v/sing-box-supercell-ruleset/main/supercell.srs";
const SRS_GITHUB_URL = getenv("SRS_GITHUB_URL") || "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/sing/geo/geosite/github.srs";

const LEGACY_COMMUNITY_SERVICES = {
    russia_inside: true,
    russia_outside: true,
    ukraine_inside: true,
    geoblock: true,
    block: true,
    porn: true,
    news: true,
    anime: true,
    youtube: true,
    hdrezka: true,
    tiktok: true,
    google_ai: true,
    google_play: true,
    hodca: true,
    discord: true,
    meta: true,
    twitter: true,
    cloudflare: true,
    cloudfront: true,
    digitalocean: true,
    hetzner: true,
    ovh: true,
    telegram: true,
    roblox: true,
    ads_hagezi_pro: true,
    supercell: true,
    github: true
};

const TACHYON_COMMUNITY_SERVICES = {
    ai_all: true,
    openai: true,
    anthropic: true,
    cursor: true,
    copilot: true,
    perplexity: true,
    deepseek: true,
    xai: true,
    midjourney: true,
    openrouter: true,
    huggingface: true,
    jetbrains: true,
    docker: true,
    gitlab_notion: true,
    figma_adobe: true,
    crypto: true,
    captcha_auth: true,
    paypal_fintech: true,
    aws: true,
    gcp: true,
    akamai: true,
    fastly: true,
    vps_clouds: true,
    google_services: true,
    apple: true,
    microsoft: true,
    cloud_storage: true,
    twitch: true,
    netflix: true,
    spotify: true,
    soundcloud_music: true,
    streaming_west: true,
    rutracker_lampa: true,
    reddit: true,
    pinterest: true,
    linkedin: true,
    patreon_creators: true,
    whatsapp: true,
    discord_voice: true,
    zoom_teams: true,
    google_meet: true,
    games_all: true,
    steam: true,
    steam_cdn: true,
    epicgames: true,
    riot: true,
    blizzard: true,
    origin: true,
    ubisoft: true,
    rockstar: true,
    minecraft: true,
    hoyoverse: true,
    faceit: true,
    cs2_dota2: true,
    playstation: true,
    xbox: true,
    nintendo: true,
    ru_banks_gov: true,
    ru_domains: true,
    ru_whitelist: true,
    antifilter: true,
    belarus_inside: true,
    kz_inside: true,
    speedtest: true,
    torrent: true,
    win_spy: true
};

// Pure CIDR rule-sets in tachyon-lists (no domain matchers) should only bind
// to route.rules and nftables sets, not FakeIP DNS rules.
const SUBNET_ONLY_COMMUNITY_SERVICES = {
    aws: true,
    gcp: true,
    akamai: true,
    vps_clouds: true
};

function as_string(value) {
    return value == null ? "" : "" + value;
}

function is_community(name) {
    name = as_string(name);
    return LEGACY_COMMUNITY_SERVICES[name] === true || TACHYON_COMMUNITY_SERVICES[name] === true;
}

function community_source(name) {
    name = as_string(name);
    if (TACHYON_COMMUNITY_SERVICES[name] === true)
        return "tachyon";
    if (LEGACY_COMMUNITY_SERVICES[name] === true)
        return "legacy";
    return "";
}

function community_kind(name) {
    return SUBNET_ONLY_COMMUNITY_SERVICES[as_string(name)] === true ? "subnets" : "domains";
}

function community_url(name) {
    name = as_string(name);
    if (name == "ads_hagezi_pro")
        return SRS_ADS_HAGEZI_PRO_URL;
    if (name == "supercell")
        return SRS_SUPERCELL_URL;
    if (name == "github")
        return SRS_GITHUB_URL;
    if (TACHYON_COMMUNITY_SERVICES[name] === true)
        return SRS_TACHYON_URL + "/" + name + ".srs";
    return SRS_MAIN_URL + "/" + name + ".srs";
}

function community_fallback_url(name) {
    name = as_string(name);
    if (LEGACY_COMMUNITY_SERVICES[name] !== true)
        return "";
    if (getenv("SRS_MAIN_URL") != null && getenv("SRS_TACHYON_URL") == null)
        return "";
    return SRS_TACHYON_URL + "/" + name + ".srs";
}

function hash12(value) {
    value = as_string(value);
    let first = 2166136261;
    let second = 16777619;

    for (let i = 0; i < length(value); i++) {
        let code = ord(substr(value, i, 1));
        first = (first * 33 + code) % 4294967296;
        second = (second * 131 + code) % 4294967296;
    }

    return sprintf("%06x%06x", first % 16777216, second % 16777216);
}

function file_extension(value) {
    let basename = as_string(value);
    let slash = rindex(basename, "/");
    if (slash >= 0)
        basename = substr(basename, slash + 1);

    let query = index(basename, "?");
    if (query >= 0)
        basename = substr(basename, 0, query);

    let fragment = index(basename, "#");
    if (fragment >= 0)
        basename = substr(basename, 0, fragment);

    let dot = rindex(basename, ".");
    return dot >= 0 ? lc(substr(basename, dot + 1)) : "";
}

function kind_from_reference_hint(reference) {
    reference = lc(as_string(reference));
    if (index(reference, "geosite") >= 0 || index(reference, "domain") >= 0 ||
        index(reference, "domains") >= 0 || index(reference, "adguard") >= 0 ||
        index(reference, "filter") >= 0)
        return "domains";
    if (index(reference, "geoip") >= 0 || index(reference, "subnet") >= 0 ||
        index(reference, "subnets") >= 0 || index(reference, "cidr") >= 0)
        return "subnets";
    return "unknown";
}

function remote_format(reference) {
    return file_extension(reference) == "json" ? "source" : "binary";
}

function is_plain_list(reference) {
    let extension = file_extension(reference);
    return extension == "txt" || extension == "lst" || extension == "list";
}

function module_exports() {
    return {
        is_community,
        community_source,
        community_kind,
        community_url,
        community_fallback_url,
        hash12,
        file_extension,
        is_plain_list,
        kind_from_reference_hint,
        remote_format
    };
}

if ((sourcepath(1) != null && sourcepath(1) != "") || ARGV[0] == null)
    return module_exports();

let mode = ARGV[0] || "";

if (mode == "file-extension")
    print(file_extension(ARGV[1]), "\n");
else if (mode == "is-community")
    exit(is_community(ARGV[1]) ? 0 : 1);
else if (mode == "community-url")
    print(community_url(ARGV[1]), "\n");
else if (mode == "community-fallback-url")
    print(community_fallback_url(ARGV[1]), "\n");
else if (mode == "community-kind")
    print(community_kind(ARGV[1]), "\n");
else if (mode == "community-source")
    print(community_source(ARGV[1]), "\n");
else if (mode == "kind-from-reference-hint")
    print(kind_from_reference_hint(ARGV[1]), "\n");
else if (mode == "remote-format")
    print(remote_format(ARGV[1]), "\n");
else {
    warn("Usage: singbox/rulesets.uc <file-extension|is-community|community-url|community-fallback-url|community-kind|community-source|kind-from-reference-hint|remote-format> ...\n");
    exit(1);
}
