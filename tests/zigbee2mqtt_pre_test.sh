#!/bin/bash
# Offline tests of zigbee2mqtt_pre. Needs bash only.

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCRIPT=$ROOT/zigbee2mqtt/zigbee2mqtt_pre
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

failures=0

fail()
{
    echo "FAIL: $*"
    failures=$((failures + 1))
}

run_pre()
{
    Z2M_DATA_DIR=$1 "$SCRIPT" >"$TMP/out" 2>&1 || fail "zigbee2mqtt_pre failed: $(cat "$TMP/out")"
}

# New install
d=$TMP/new
run_pre "$d"
cfg=$d/configuration.yaml
[ -f "$cfg" ] || fail "no config created"
grep -q 'permit_join' "$cfg" && fail "new config has permit_join"
grep -q '^ *adapter:' "$cfg" && fail "new config forces an adapter"
grep -q '^  port: /dev/ttyACM0$' "$cfg" || fail "new config lost the serial port"
grep -q '^version: 5$' "$cfg" || fail "new config is not in the 2.x format"
grep -q '^  enabled: true$' "$cfg" || fail "new config lost the frontend"
grep -c '^advanced:$' "$cfg" | grep -qx 1 || fail "new config: advanced section missing or duplicated"
[ "$(grep -A3 '^advanced:$' "$cfg" | tail -n +2)" = "$(printf '  network_key: GENERATE\n  pan_id: GENERATE\n  ext_pan_id: GENERATE')" ] \
    || fail "new config: the three GENERATE keys are not under advanced"
ls "$d"/*.bak >/dev/null 2>&1 && fail "backup made on a new install"
[ "$(grep -A1 '^device_options:$' "$cfg" | tail -n +2)" = "  retain: true" ] \
    || fail "new config: device_options.retain: true missing"
grep -c '^device_options:$' "$cfg" | grep -qx 1 || fail "new config: device_options duplicated"

# Idempotent
cp "$cfg" "$TMP/new.cfg"
run_pre "$d"
cmp -s "$cfg" "$TMP/new.cfg" || fail "second start changed the new config"

# Existing 1.x config
d=$TMP/old
mkdir -p "$d"
cat > "$d/configuration.yaml" <<'YAML'
homeassistant: false
permit_join: true
mqtt:
  base_topic: zigbee2mqtt
  server: 'mqtt://127.0.0.1'
serial:
  port: /dev/ttyUSB1
  adapter: ezsp
devices:
  '0x00124b0018ed3ddf':
    friendly_name: kitchen
YAML
cp "$d/configuration.yaml" "$TMP/old.orig"
bak=$d/configuration.yaml.calaos-1x.bak
run_pre "$d"
cmp -s "$bak" "$TMP/old.orig" || fail "backup missing or different from the 1.x config"
cmp -s "$d/configuration.yaml" "$TMP/old.orig" || fail "existing config modified"
grep -q GENERATE "$d/configuration.yaml" && fail "GENERATE added to an existing 1.x config"
grep -q 'device_options\|retain' "$d/configuration.yaml" && fail "retain added to an existing 1.x config"

# Config lost but database.db kept: the network exists, no GENERATE
l=$TMP/lostcfg
mkdir -p "$l"
echo db > "$l/database.db"
run_pre "$l"
grep -q '^  port: /dev/ttyACM0$' "$l/configuration.yaml" || fail "recreated config lost the serial port"
grep -q 'GENERATE\|^advanced:' "$l/configuration.yaml" && fail "GENERATE written next to an existing database.db"
[ "$(grep -A1 '^device_options:$' "$l/configuration.yaml" | tail -n +2)" = "  retain: true" ] \
    || fail "recreated config lost device_options.retain: true"

# Backup taken once, never overwritten, even after zigbee2mqtt 2 migrated the file
printf 'version: 5\nhomeassistant: false\n' > "$d/configuration.yaml"
run_pre "$d"
cmp -s "$bak" "$TMP/old.orig" || fail "backup overwritten after migration"
[ "$(ls "$d" | wc -l)" -eq 2 ] || fail "unexpected files: $(ls "$d")"

# Edited 1.x config, backup already there: kept as is
d=$TMP/twice
mkdir -p "$d"
echo 'permit_join: true' > "$d/configuration.yaml"
echo original > "$d/configuration.yaml.calaos-1x.bak"
run_pre "$d"
[ "$(cat "$d/configuration.yaml.calaos-1x.bak")" = original ] || fail "existing backup overwritten"

# Existing 2.x configs, with and without advanced: never touched
d=$TMP/v2plain
mkdir -p "$d"
printf 'version: 5\nhomeassistant:\n  enabled: false\n' > "$d/configuration.yaml"
cp "$d/configuration.yaml" "$TMP/v2plain.orig"
d2=$TMP/v2adv
mkdir -p "$d2"
printf 'version: 5\nadvanced:\n  network_key: [1, 2, 3]\n  pan_id: 6754\n' > "$d2/configuration.yaml"
cp "$d2/configuration.yaml" "$TMP/v2adv.orig"
for n in 1 2
do
    run_pre "$d"
    run_pre "$d2"
    cmp -s "$d/configuration.yaml" "$TMP/v2plain.orig" || fail "2.x config without advanced modified (run $n)"
    cmp -s "$d2/configuration.yaml" "$TMP/v2adv.orig" || fail "2.x config with advanced modified (run $n)"
done
ls "$d"/*.bak "$d2"/*.bak >/dev/null 2>&1 && fail "backup made for a 2.x config"

# start_z2mqtt: arguments given to podman (udev mount is needed for adapter auto-detection)
mkdir -p "$TMP/bin"
cat > "$TMP/bin/podman" <<'SH'
#!/bin/bash
printf '%s\n' "$@" > "$PODMAN_ARGS"
SH
chmod +x "$TMP/bin/podman"
d=$TMP/new
PODMAN_ARGS=$TMP/podman.args PATH="$TMP/bin:$PATH" Z2M_DATA_DIR=$d IMAGE_SRC=img:1 \
    "$ROOT/zigbee2mqtt/start_z2mqtt" "$TMP/cid" >"$TMP/out" 2>&1 || fail "start_z2mqtt failed: $(cat "$TMP/out")"
grep -qx -- '--device' "$TMP/podman.args" && grep -qx '/dev/ttyACM0' "$TMP/podman.args" || fail "podman: no --device for the serial port"
grep -qx -- '/run/udev:/run/udev:ro' "$TMP/podman.args" || fail "podman: /run/udev not mounted read-only"
grep -qx -- "$d:/app/data" "$TMP/podman.args" || fail "podman: data dir not mounted"

[ "$failures" -eq 0 ] && echo "zigbee2mqtt_pre tests passed"
exit "$failures"
