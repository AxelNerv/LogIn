#!/bin/sh
# Exercise cold boot with a private init and CLI. Never invoke a real service.
set -eu
if [ "$#" -gt 0 ]; then
    source_file=$1
else
    source_file="$(dirname "$0")/../tools/openwrt/loghorizon-dpi-auto"
fi

work=$(mktemp -d)
trap 'rm -f "$work/init" "$work/cli" "$work/hook" "$work/calls" "$work/enabled"; rmdir "$work"' EXIT
export work
cat > "$work/init" <<'SH'
#!/bin/sh
[ "$*" = "enabled" ] && [ -f "$work/enabled" ]
SH
cat > "$work/cli" <<'SH'
#!/bin/sh
echo "$*" >> "$work/calls"
case "$*" in
    dpi_auto_status) echo "$STATE" ;;
    'dpi_auto_start rtc auto') echo "$RESULT" ;;
    *) exit 2 ;;
esac
SH
chmod 700 "$work/init" "$work/cli"
sed -e "s|/etc/init.d/loghorizon|$work/init|g" -e "s|/usr/bin/loghorizon|$work/cli|g" "$source_file" > "$work/hook"
if grep -qE '/(etc/init.d|usr/bin)/loghorizon' "$work/hook"; then exit 1; fi
logger() { :; }
# shellcheck disable=SC1091
. "$work/hook"
export STATE='{"running":false,"phase":"idle"}'
export RESULT='{"running":true,"target":"rtc","automatic":true}'
boot
test ! -f "$work/calls"
touch "$work/enabled"
boot
test "$(cat "$work/calls")" = "$(printf 'dpi_auto_status\ndpi_auto_start rtc auto')"
STATE='{"running":true,"target":"rtc","automatic":true}'
boot
STATE='{"running":true,"target":"gateway","automatic":false}'
boot
test "$(grep -c '^dpi_auto_start' "$work/calls")" = 1
STATE='{"running":false}'
RESULT='{"error":"busy"}'
boot
RESULT='{"error":"missing_runtime"}'
if boot; then exit 1; fi
echo "DPI boot hook checks passed"
