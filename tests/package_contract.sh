#!/usr/bin/env bash
set -eo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOGHORIZON_MAKEFILE="$ROOT_DIR/loghorizon/Makefile"
LOGHORIZON_CONFIG="$ROOT_DIR/loghorizon/files/etc/config/loghorizon"
BUILD_SCRIPT="$ROOT_DIR/build.sh"
BUILD_WORKFLOW="$ROOT_DIR/.github/workflows/build.yml"
LOGHORIZON_LIB="$ROOT_DIR/loghorizon/files/usr/lib"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

require_file() {
  local file="$1"

  [ -r "$file" ] || fail "required file is missing: $file"
}

require_make_dep() {
  local package="$1"

  grep -Eq "DEPENDS:=.*(^|[[:space:]])\\+$package([[:space:]]|$)" "$LOGHORIZON_MAKEFILE" ||
    fail "loghorizon/Makefile DEPENDS is missing +$package"
}

require_build_dep() {
  local variable="$1"
  local package="$2"

  grep -Eq "^${variable}=.*(^|[[:space:],])${package}([[:space:],\"]|$)" "$BUILD_SCRIPT" ||
    fail "build.sh ${variable} is missing $package"
}

require_package_dependency() {
  local package="$1"

  require_make_dep "$package"
  require_build_dep "BACKEND_DEPENDS_IPK" "$package"
  require_build_dep "BACKEND_DEPENDS_APK" "$package"
}

require_file "$LOGHORIZON_MAKEFILE"
require_file "$LOGHORIZON_CONFIG"
require_file "$BUILD_SCRIPT"
require_file "$BUILD_WORKFLOW"
require_file "$LOGHORIZON_LIB"

bash "$BUILD_SCRIPT" --help >/dev/null ||
  fail "build.sh must provide command-line usage"
if bash "$BUILD_SCRIPT" 1.2 >/dev/null 2>&1; then
  fail "build.sh must reject invalid release versions before building"
fi
if grep -Eq 'WSL_|WINDOWS_ARTIFACTS_DIR|SOURCE_ROOT_DIR|\.wsl-build|apt-get|sudo' "$BUILD_SCRIPT"; then
  fail "build.sh must remain a portable unprivileged Linux build entrypoint"
fi
grep -Fq 'SDK_DIR="${SDK_DIR:-$SDK_CACHE_DIR/extracted}"' "$BUILD_SCRIPT" ||
  fail "build.sh must reuse the prepared SDK cache independently of BUILD_DIR"
grep -Fq 'flock -n 9' "$BUILD_SCRIPT" ||
  fail "build.sh must reject concurrent package builds"
grep -Fq '[[ ! -f "$luci_src_dir/po2lmo.c" ]]' "$BUILD_SCRIPT" ||
  fail "build.sh must recover from an interrupted LuCI feed checkout"
[ "$(grep -Fc 'fakeroot sh -c' "$BUILD_SCRIPT")" -eq 1 ] ||
  fail "build.sh must use fakeroot for IPK ownership"
[ "$(grep -Fc 'unshare -r sh -c' "$BUILD_SCRIPT")" -eq 1 ] ||
  fail "build.sh must use a user namespace for APK ownership"
grep -Fq 'sudo apt-get install -y' "$BUILD_WORKFLOW" ||
  fail "build workflow must own host dependency installation"
grep -Fq 'sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0' "$BUILD_WORKFLOW" ||
  fail "Ubuntu 24.04 build workflow must allow unprivileged user namespaces"
grep -Fq './build.sh "$VERSION"' "$BUILD_WORKFLOW" ||
  fail "build workflow must invoke the public build entrypoint"

for conflict in https-dns-proxy nextdns luci-app-passwall luci-app-passwall2; do
  grep -E 'CONFLICTS:=' "$LOGHORIZON_MAKEFILE" | grep -Fq "$conflict" ||
    fail "loghorizon/Makefile conflicts are missing $conflict"
  grep -E '^BACKEND_CONFLICTS_IPK=' "$BUILD_SCRIPT" | grep -Fq "$conflict" ||
    fail "manual IPK conflicts are missing $conflict"
  grep -E '^BACKEND_DEPENDS_APK=' "$BUILD_SCRIPT" | grep -Fq "!$conflict" ||
    fail "manual APK conflicts are missing $conflict"
done

if grep -Fq 'coreutils-sort' "$LOGHORIZON_MAKEFILE" "$BUILD_SCRIPT"; then
  fail "unused coreutils-sort runtime dependency must not be packaged"
fi

grep -Fq "must use x.y.z format" "$LOGHORIZON_MAKEFILE" ||
  fail "loghorizon/Makefile must enforce the three-part release version contract"
grep -Fq 'APK_INTERNAL_VERSION="$RELEASE_VERSION"' "$BUILD_SCRIPT" ||
  fail "build.sh must use the exact three-part release version for APK metadata"
grep -Fq "option component_update_check_enabled '1'" "$LOGHORIZON_CONFIG" ||
  fail "new installations must enable component update checks by default"
grep -Fq "option config_version '1.0.5'" "$LOGHORIZON_CONFIG" ||
  fail "new installations must start at the current configuration schema version"
grep -Fq "list applied_migrations 'interface_sections'" "$LOGHORIZON_CONFIG" ||
  fail "new installations must mark the interface section migration as applied"
grep -Fq "list applied_migrations 'enable_component_checks'" "$LOGHORIZON_CONFIG" ||
  fail "new installations must mark the component check migration as applied"
grep -Fq "list applied_migrations 'http_connection_urls'" "$LOGHORIZON_CONFIG" ||
  fail "new installations must mark the HTTP connection URL migration as applied"
grep -Fq '/usr/lib/loghorizon/config/migration.uc migrate' "$LOGHORIZON_MAKEFILE" ||
  fail "OpenWrt package postinst must run configuration migrations"
[ "$(grep -Fc '/usr/lib/loghorizon/config/migration.uc migrate' "$BUILD_SCRIPT")" -ge 3 ] ||
  fail "manual IPK/APK package scripts must run configuration migrations after install and upgrade"

if grep -Rqs 'require("uci")' "$LOGHORIZON_LIB"; then
  require_package_dependency "ucode-mod-uci"
fi

if grep -Rqs 'require("fs")' "$LOGHORIZON_LIB"; then
  require_package_dependency "ucode-mod-fs"
fi

for dep in kmod-nft-queue lua luci-lib-nixio luci-lib-jsonc; do
  require_package_dependency "$dep"
done
grep -Fq './files/etc/init.d/loghorizon-dpi-auto' "$LOGHORIZON_MAKEFILE" ||
  fail "loghorizon/Makefile must package loghorizon-dpi-auto"
grep -Fq 'loghorizon/files/etc/init.d/loghorizon-dpi-auto' "$BUILD_SCRIPT" ||
  fail "build.sh must package loghorizon-dpi-auto"

if grep -Rqs 'loghorizon_dnsmasq_failsafe_restore_raw' \
  "$ROOT_DIR/loghorizon/files/usr/bin" \
  "$ROOT_DIR/loghorizon/files/usr/lib" \
  "$ROOT_DIR/loghorizon/files/etc/init.d"; then
  fail "duplicated raw dnsmasq failsafe restore shell owner is present"
fi

# Exercise the SDK recipe with a minimal staging root, no toolchain or SDK download.
(
  stage="$(mktemp -d)"
  trap 'rm -rf "$stage"' EXIT
  cd "$ROOT_DIR/loghorizon"
  touch "$stage/rules.mk" "$stage/package.mk"
  make -s -f Makefile -f - TOPDIR="$stage" INCLUDE_DIR="$stage" \
      INSTALL_DIR="mkdir -p" INSTALL_BIN="install -m 755" INSTALL_CONF="install -m 600" CP="cp -R" \
      LOGHORIZON_PACKAGE_VERSION=1.2.3 LOGHORIZON_BUILD_COMMIT=0123456789abcdef0123456789abcdef01234567 <<'MAKE'
stage:
	$(call Package/loghorizon/install,$(TOPDIR)/root)
MAKE
  staged="$stage/root/usr/lib/loghorizon/core/constants.uc"
  [ "$(ucode "$staged" get LOGHORIZON_BUILD_COMMIT)" = 0123456789abcdef0123456789abcdef01234567 ] ||
    fail "missing packaged commit"
  [ "$(ucode "$staged" get LOGHORIZON_VERSION)" = 1.2.3 ] || fail "missing packaged version"
  [ -x "$stage/root/usr/bin/loghorizon-safe" ] || fail "rollback wrapper missing or not executable"

  # Exercise the post-build verification without installing any package.
  tar -czf "$stage/data.tar.gz" -C "$stage/root" .
  printf '%s\n' 'URL: https://github.com/AxelNerv/LogIn' >"$stage/control"
  echo /etc/config/loghorizon >"$stage/conffiles"
  tar -czf "$stage/control.tar.gz" -C "$stage" control conffiles
  tar -czf "$stage/example.ipk" -C "$stage" control.tar.gz data.tar.gz
  verifier="$ROOT_DIR/tests/helpers/verify_candidate.sh"
  bash "$verifier" "$stage/example.ipk" 1.2.3 0123456789abcdef0123456789abcdef01234567 AxelNerv/LogIn
  if bash "$verifier" "$stage/example.ipk" 1.2.3 ffffffffffffffffffffffffffffffffffffffff AxelNerv/LogIn; then
    fail "a candidate with the wrong SHA must be rejected"
  fi
  printf '%s\n' 'URL: https://github.com/other/LogIn' >"$stage/control"
  tar -czf "$stage/control.tar.gz" -C "$stage" control conffiles
  tar -czf "$stage/example.ipk" -C "$stage" control.tar.gz data.tar.gz
  if bash "$verifier" "$stage/example.ipk" 1.2.3 0123456789abcdef0123456789abcdef01234567 AxelNerv/LogIn; then
    fail "a candidate packaged with another project URL must be rejected"
  fi
)

printf 'package contract checks passed\n'
