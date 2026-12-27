#!/usr/bin/env bash
set -eo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOGHORIZON_LIB="$ROOT_DIR/loghorizon/files/usr/lib"
LOGHORIZON_BIN="$ROOT_DIR/loghorizon/files/usr/bin/loghorizon"
ACTION_UC="$LOGHORIZON_LIB/components/action.uc"
UPDATES_UC="$LOGHORIZON_LIB/components/updates.uc"
WORK_DIR="$(mktemp -d)"

cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

FAKE_LIB="$WORK_DIR/lib"
FAKE_BIN="$WORK_DIR/bin"
CACHE_DIR="$WORK_DIR/version-cache"
RUNTIME_DIR="$WORK_DIR/runtime"
ASSETS_DIR="$WORK_DIR/assets"
mkdir -p "$FAKE_LIB/core" "$FAKE_LIB/components" "$FAKE_LIB/singbox" "$FAKE_BIN" "$CACHE_DIR" "$RUNTIME_DIR" "$ASSETS_DIR"

cp "$LOGHORIZON_LIB/components/updater.uc" "$FAKE_LIB/components/updater.uc"

# Create deterministic fake IPK payloads with real SHA-256 digests
printf 'loghorizon-0.6.5' >"$ASSETS_DIR/loghorizon_0.6.5.ipk"
printf 'luci-app-0.6.5' >"$ASSETS_DIR/luci-app-loghorizon_0.6.5.ipk"
printf 'loghorizon-0.6.4' >"$ASSETS_DIR/loghorizon_0.6.4.ipk"
printf 'luci-app-0.6.4' >"$ASSETS_DIR/luci-app-loghorizon_0.6.4.ipk"

sha_of() {
  sha256sum "$1" | awk '{print $1}'
}

size_of() {
  wc -c <"$1" | tr -d '[:space:]'
}

SHA_LH_65="$(sha_of "$ASSETS_DIR/loghorizon_0.6.5.ipk")"
SZ_LH_65="$(size_of "$ASSETS_DIR/loghorizon_0.6.5.ipk")"
SHA_LUCI_65="$(sha_of "$ASSETS_DIR/luci-app-loghorizon_0.6.5.ipk")"
SZ_LUCI_65="$(size_of "$ASSETS_DIR/luci-app-loghorizon_0.6.5.ipk")"
SHA_LH_64="$(sha_of "$ASSETS_DIR/loghorizon_0.6.4.ipk")"
SZ_LH_64="$(size_of "$ASSETS_DIR/loghorizon_0.6.4.ipk")"
SHA_LUCI_64="$(sha_of "$ASSETS_DIR/luci-app-loghorizon_0.6.4.ipk")"
SZ_LUCI_64="$(size_of "$ASSETS_DIR/luci-app-loghorizon_0.6.4.ipk")"

COMMIT_65="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
COMMIT_64="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

cat >"$FAKE_LIB/core/constants.uc" <<'UCODE'
function module_exports() {
    return {
        LOGHORIZON_BIN: "/usr/bin/loghorizon",
        LOGHORIZON_SERVICE_INIT: "/etc/init.d/loghorizon",
        LOGHORIZON_VERSION: "0.6.5",
        LOGHORIZON_RELEASE_REPO: "AxelNerv/LogIn",
        LOGHORIZON_BUILD_COMMIT: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        LOGHORIZON_SING_BOX_MAX_SUPPORTED_MINOR: "1.13",
        LOGHORIZON_RELEASE_CACHE: getenv("TEST_RELEASE_CACHE") || "/tmp/test-release-cache.json",
        SB_REQUIRED_VERSION: "1.12.0",
        SB_MANAGED_SERVICE_MARKER: "logIn managed sing-box service"
    };
}
if (sourcepath(1) != null && sourcepath(1) != "")
    return module_exports();
UCODE

cat >"$FAKE_LIB/core/uci.uc" <<'UCODE'
function module_exports() {
    return {
        available: function() { return false; }
    };
}
if (sourcepath(1) != null && sourcepath(1) != "")
    return module_exports();
UCODE

cat >"$FAKE_LIB/core/packages.uc" <<'UCODE'
let mode = ARGV[0] || "";
let pkg = ARGV[1] || "";
if (mode == "opkg-installed")
    exit(1);
if (mode == "opkg-version") {
    if (pkg == "loghorizon")
        print(getenv("FAKE_INSTALLED_LH_VERSION") || "0.6.5", "\n");
    exit(0);
}
exit(1);
UCODE

cat >"$FAKE_LIB/core/helpers.uc" <<'UCODE'
let mode = ARGV[0] || "";
if (mode == "version-at-least")
    exit(0);
exit(0);
UCODE

cat >"$FAKE_LIB/singbox/runtime.uc" <<'UCODE'
let mode = ARGV[0] || "";
if (mode == "version") {
    print("1.13.18-extended-2.6.5\n");
    exit(0);
}
if (mode == "variant") {
    print("extended\n");
    exit(0);
}
if (mode == "service-proxy-address")
    exit(0);
exit(0);
UCODE

cat >"$WORK_DIR/releases-lh.json" <<JSON
[
  {
    "tag_name": "0.6.5",
    "draft": false,
    "prerelease": false,
    "target_commitish": "$COMMIT_65",
    "html_url": "https://github.com/AxelNerv/LogIn/releases/tag/0.6.5",
    "published_at": "2026-12-21T10:00:00Z",
    "assets": [
      {
        "name": "loghorizon_0.6.5.ipk",
        "browser_download_url": "https://github.com/AxelNerv/LogIn/releases/download/0.6.5/loghorizon_0.6.5.ipk",
        "size": $SZ_LH_65,
        "digest": "sha256:$SHA_LH_65"
      },
      {
        "name": "luci-app-loghorizon_0.6.5.ipk",
        "browser_download_url": "https://github.com/AxelNerv/LogIn/releases/download/0.6.5/luci-app-loghorizon_0.6.5.ipk",
        "size": $SZ_LUCI_65,
        "digest": "sha256:$SHA_LUCI_65"
      }
    ]
  },
  {
    "tag_name": "0.6.4",
    "draft": false,
    "prerelease": false,
    "target_commitish": "$COMMIT_64",
    "html_url": "https://github.com/AxelNerv/LogIn/releases/tag/0.6.4",
    "published_at": "2026-12-19T10:00:00Z",
    "assets": [
      {
        "name": "loghorizon_0.6.4.ipk",
        "browser_download_url": "https://github.com/AxelNerv/LogIn/releases/download/0.6.4/loghorizon_0.6.4.ipk",
        "size": $SZ_LH_64,
        "digest": "sha256:$SHA_LH_64"
      },
      {
        "name": "luci-app-loghorizon_0.6.4.ipk",
        "browser_download_url": "https://github.com/AxelNerv/LogIn/releases/download/0.6.4/luci-app-loghorizon_0.6.4.ipk",
        "size": $SZ_LUCI_64,
        "digest": "sha256:$SHA_LUCI_64"
      }
    ]
  }
]
JSON

cat >"$WORK_DIR/releases-sb.json" <<'JSON'
[
  {
    "tag_name": "v1.14.3-extended-2.7.3",
    "draft": false,
    "prerelease": false,
    "html_url": "https://github.com/shtorm-7/sing-box-extended/releases/tag/v1.14.3-extended-2.7.3",
    "published_at": "2026-12-22T10:00:00Z",
    "assets": [
      {
        "name": "sing-box-extended_1.14.3_openwrt_aarch64_cortex-a53.ipk",
        "browser_download_url": "https://github.com/shtorm-7/sing-box-extended/releases/download/v1.14.3-extended-2.7.3/sing-box-extended_1.14.3_openwrt_aarch64_cortex-a53.ipk"
      }
    ]
  },
  {
    "tag_name": "v1.13.18-extended-2.6.5",
    "draft": false,
    "prerelease": false,
    "html_url": "https://github.com/shtorm-7/sing-box-extended/releases/tag/v1.13.18-extended-2.6.5",
    "published_at": "2026-12-20T10:00:00Z",
    "assets": [
      {
        "name": "sing-box-extended_1.13.18_openwrt_aarch64_cortex-a53.ipk",
        "browser_download_url": "https://github.com/shtorm-7/sing-box-extended/releases/download/v1.13.18-extended-2.6.5/sing-box-extended_1.13.18_openwrt_aarch64_cortex-a53.ipk"
      }
    ]
  },
  {
    "tag_name": "v1.13.17-extended-2.6.4",
    "draft": false,
    "prerelease": false,
    "html_url": "https://github.com/shtorm-7/sing-box-extended/releases/tag/v1.13.17-extended-2.6.4",
    "published_at": "2026-12-18T10:00:00Z",
    "assets": [
      {
        "name": "sing-box-extended_1.13.17_openwrt_aarch64_cortex-a53.ipk",
        "browser_download_url": "https://github.com/shtorm-7/sing-box-extended/releases/download/v1.13.17-extended-2.6.4/sing-box-extended_1.13.17_openwrt_aarch64_cortex-a53.ipk"
      }
    ]
  }
]
JSON

cat >"$FAKE_BIN/curl" <<'SH'
#!/usr/bin/env sh
set -eu
out=""
url=""
write_code=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -w) write_code=1; shift 2 ;;
    -x|-m|--connect-timeout|--proto|--proto-redir) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done

printf '%s\n' "$url" >>"${FAKE_CURL_LOG:?}"

case "$url" in
  https://api.github.com/repos/AxelNerv/LogIn/releases\?*)
    if [ "${FAKE_RATE_LIMIT:-0}" = "1" ]; then
      printf '{"message":"API rate limit exceeded"}' >"$out"
      if [ "$write_code" = "1" ]; then printf '403'; fi
      exit 0
    fi
    cp "${FAKE_RELEASES_LH:?}" "$out"
    if [ "$write_code" = "1" ]; then printf '200'; fi
    ;;
  https://api.github.com/repos/AxelNerv/LogIn/releases/tags/0.6.4)
    if [ "${FAKE_RATE_LIMIT:-0}" = "1" ]; then
      printf '{"message":"API rate limit exceeded"}' >"$out"
      if [ "$write_code" = "1" ]; then printf '403'; fi
      exit 0
    fi
    node -e '
      const list = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
      process.stdout.write(JSON.stringify(list.find(x => x.tag_name === "0.6.4")));
    ' "${FAKE_RELEASES_LH:?}" >"$out"
    if [ "$write_code" = "1" ]; then printf '200'; fi
    ;;
  https://github.com/AxelNerv/LogIn/releases/download/0.6.4/*)
    base="$(basename "$url")"
    cp "${FAKE_ASSETS_DIR:?}/$base" "$out"
    if [ "$write_code" = "1" ]; then printf '200'; fi
    ;;
  https://api.github.com/repos/shtorm-7/sing-box-extended/releases\?*)
    cp "${FAKE_RELEASES_SB:?}" "$out"
    if [ "$write_code" = "1" ]; then printf '200'; fi
    ;;
  *)
    exit 22
    ;;
esac
SH

cat >"$FAKE_BIN/opkg" <<'SH'
#!/usr/bin/env sh
set -eu
printf 'opkg %s\n' "$*" >>"${FAKE_OPKG_LOG:?}"
case "${1:-}" in
  install)
    exit 0
    ;;
  compare-versions)
    node -e '
      const a = process.argv[1].split(/[^0-9]+/).map(Number);
      const op = process.argv[2];
      const b = process.argv[3].split(/[^0-9]+/).map(Number);
      let cmp = 0;
      for (let i = 0; i < Math.max(a.length, b.length); i++) {
        const x = a[i] || 0, y = b[i] || 0;
        if (x !== y) { cmp = x < y ? -1 : 1; break; }
      }
      const ok = (op === ">" && cmp > 0) || (op === "<" && cmp < 0) || (op === "=" && cmp === 0);
      process.exit(ok ? 0 : 1);
    ' "$2" "$3" "$4"
    ;;
  *)
    exit 0
    ;;
esac
SH

cat >"$FAKE_BIN/logger" <<'SH'
#!/usr/bin/env sh
exit 0
SH

cat >"$FAKE_BIN/killall" <<'SH'
#!/usr/bin/env sh
exit 0
SH

chmod +x "$FAKE_BIN/curl" "$FAKE_BIN/opkg" "$FAKE_BIN/logger" "$FAKE_BIN/killall"

run_action() {
  PATH="$FAKE_BIN:$PATH" \
    LOGHORIZON_LIB="$FAKE_LIB" \
    LOGHORIZON_BIN="$WORK_DIR/missing-bin" \
    LOGHORIZON_SERVICE_INIT="$WORK_DIR/missing-init" \
    LOGHORIZON_RUNTIME_STATE_DIR="$RUNTIME_DIR" \
    LOGHORIZON_COMPONENT_VERSIONS_CACHE_DIR="$CACHE_DIR" \
    TEST_RELEASE_CACHE="$WORK_DIR/release-preview.json" \
    FAKE_CURL_LOG="$WORK_DIR/curl.log" \
    FAKE_OPKG_LOG="$WORK_DIR/opkg.log" \
    FAKE_RELEASES_LH="$WORK_DIR/releases-lh.json" \
    FAKE_RELEASES_SB="$WORK_DIR/releases-sb.json" \
    FAKE_ASSETS_DIR="$ASSETS_DIR" \
    ucode -L "$FAKE_LIB" "$ACTION_UC" "$@"
}

: >"$WORK_DIR/curl.log"
: >"$WORK_DIR/opkg.log"

# 1. Fetch loghorizon versions (populates RAM cache)
v1="$(run_action component-versions loghorizon)" || fail "step 1 component-versions loghorizon exited non-zero: $v1"
node -e '
  const data = JSON.parse(process.argv[1]);
  if (!data.success || data.cached !== false || data.rate_limited !== false) process.exit(1);
  if (data.versions.length !== 2) process.exit(1);
  if (data.versions[0].version !== "0.6.5" || !data.versions[0].is_latest || data.versions[0].relation !== "current") process.exit(1);
  if (data.versions[1].version !== "0.6.4" || data.versions[1].relation !== "older" || !data.versions[1].installable) process.exit(1);
' "$v1" || fail "component-versions loghorizon response invalid: $v1"

# 2. Second call must be served from RAM cache with zero curl calls
calls_before="$(wc -l <"$WORK_DIR/curl.log" | tr -d '[:space:]')"
v2="$(run_action component-versions loghorizon)" || fail "step 2 cached component-versions exited non-zero: $v2"
calls_after="$(wc -l <"$WORK_DIR/curl.log" | tr -d '[:space:]')"
[ "$calls_before" = "$calls_after" ] || fail "cached component-versions should not hit network"
node -e '
  const data = JSON.parse(process.argv[1]);
  if (!data.success || data.cached !== true || data.versions.length !== 2) process.exit(1);
' "$v2" || fail "cached component-versions response invalid: $v2"

# 3. Rate-limited force refresh must fall back to stale RAM cache
v3="$(FAKE_RATE_LIMIT=1 run_action component-versions loghorizon refresh)" || fail "step 3 rate-limited fallback exited non-zero: $v3"
node -e '
  const data = JSON.parse(process.argv[1]);
  if (!data.success || data.cached !== true || data.rate_limited !== true || data.source !== "stale_cache") process.exit(1);
  if (data.versions.length !== 2) process.exit(1);
' "$v3" || fail "rate-limited fallback must serve stale cache: $v3"

# 4. Rollback loghorizon 0.6.5 -> 0.6.4 works even when GitHub API is rate-limited (using cached verified SHA-256 plan!)
rb="$(FAKE_RATE_LIMIT=1 FAKE_INSTALLED_LH_VERSION=0.6.4 run_action component-action loghorizon install 0.6.4)" || fail "step 4 rollback exited non-zero: $rb"
node -e '
  const data = JSON.parse(process.argv[1]);
  if (!data.success || data.current_version !== "0.6.4" || data.status !== "outdated" || data.latest_version !== "0.6.5") process.exit(1);
' "$rb" || fail "rollback loghorizon 0.6.5 -> 0.6.4 failed: $rb"
grep -Fq -- '--force-downgrade' "$WORK_DIR/opkg.log" || fail "rollback must pass --force-downgrade to opkg"
grep -Fq -- '--force-reinstall' "$WORK_DIR/opkg.log" || fail "pinned install must pass --force-reinstall to opkg"

# 5. CLI entrypoint exposes component_versions and component_install_version_async while preserving legacy specs
grep -Fq 'component_versions: [ "components/action.uc", "component-versions", 2 ]' "$LOGHORIZON_BIN" ||
  fail "CLI entrypoint must expose component_versions"
grep -Fq 'component_install_version_async: [ "components/updates.uc", "component-install-version-async", 3 ]' "$LOGHORIZON_BIN" ||
  fail "CLI entrypoint must expose component_install_version_async"
grep -Fq 'component-install-version-async' "$UPDATES_UC" ||
  fail "components/updates.uc must handle component-install-version-async"

# 6. sing-box version listing filters out unsupported 1.14 branch
cat >"$WORK_DIR/openwrt_release" <<'EOF'
DISTRIB_ARCH='aarch64_cortex-a53'
EOF
cat >"$FAKE_LIB/components/updater.uc" <<UCODE
let mode = ARGV[0] || "";
if (mode == "openwrt-release-value" && ARGV[2] == "DISTRIB_ARCH") {
    print("aarch64_cortex-a53\n");
    exit(0);
}
UCODE
sbv="$(run_action component-versions sing_box extended)" || fail "step 6 sing_box versions exited non-zero: $sbv"
node -e '
  const data = JSON.parse(process.argv[1]);
  if (!data.success || data.versions.length !== 2) process.exit(1);
  if (data.versions.some(v => v.version.startsWith("1.14"))) process.exit(1);
  if (data.versions[0].version !== "1.13.18-extended-2.6.5" || data.versions[0].relation !== "current") process.exit(1);
  if (data.versions[1].version !== "1.13.17-extended-2.6.4" || data.versions[1].relation !== "older") process.exit(1);
' "$sbv" || fail "sing-box versions must exclude 1.14 and keep <= 1.13: $sbv"

printf 'Component versions & rollback checks passed\n'
