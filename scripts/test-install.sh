#!/usr/bin/env sh
# Isolated integration test: no real player data, config, service or firewall
# changes. Builds the helper and installs it into throwaway XDG folders.
set -eu
source_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/horizon-voice-test.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
export XDG_BIN_HOME="$work/bin" XDG_DATA_HOME="$work/data" XDG_CONFIG_HOME="$work/config"
export HORIZON_HOME="$work/game"
export HORIZON_LAUNCHER_HOME="$work/launcher"
export HORIZON_VOICE_SOURCE="$source_dir"
unset HORIZON_VOICE_CHANNELS HORIZON_VOICE_SERVER HORIZON_VOICE_KEY

mkdir -p "$HORIZON_HOME/saves/Keep" "$work/stubs"
# The test must never touch the real user service manager or stop a process.
for command in systemctl pgrep; do
    printf '#!/bin/sh\nexit 1\n' > "$work/stubs/$command"
    chmod +x "$work/stubs/$command"
done
export PATH="$work/stubs:$PATH"
printf 'mod.example_mod:true\n' > "$HORIZON_HOME/horizon-mods.txt"
echo sentinel > "$HORIZON_HOME/saves/Keep/level.dat"

install_player() {
    sh "$source_dir/scripts/install.sh" --horizon-version v0.2.58 "$@"
}

for version in v0.2.97 v0.2.58; do
    if sh "$source_dir/scripts/install.sh" --horizon-version "$version" --mod-only > "$work/error.log" 2>&1; then
        echo "FAIL: accepted $version without a supported client installed" >&2
        exit 1
    fi
    test ! -e "$HORIZON_HOME/horizon-mods"
    grep -qx 'mod.example_mod:true' "$HORIZON_HOME/horizon-mods.txt"
done
grep -q 'No completed Horizon v0.2.58 client' "$work/error.log"

version_dir=$HORIZON_LAUNCHER_HOME/versions/v0.2.58
mkdir -p "$version_dir"
touch "$version_dir/.installed" "$version_dir/horizon-client"
chmod +x "$version_dir/horizon-client"

# The mod alone: no helper, no build tools beyond git.
install_player --mod-only
test -f "$HORIZON_HOME/horizon-mods/horizon_voice.hmod"
grep -qx 'mod.horizon_voice:true' "$HORIZON_HOME/horizon-mods.txt"
grep -qx 'mod.example_mod:true' "$HORIZON_HOME/horizon-mods.txt"
test ! -e "$XDG_BIN_HOME/horizon-voice-helper"

printf 'mod.example_mod:true\nmod.horizon_voice:false\n' > "$HORIZON_HOME/horizon-mods.txt"
install_player --mod-only
grep -qx 'mod.horizon_voice:false' "$HORIZON_HOME/horizon-mods.txt"

# Horizon itself drops the line when the player turns a mod off.
printf 'mod.example_mod:true\n' > "$HORIZON_HOME/horizon-mods.txt"
install_player --mod-only > "$work/off.log"
grep -q 'still turned off' "$work/off.log"
grep -qx 'mod.example_mod:true' "$HORIZON_HOME/horizon-mods.txt"
if grep -q '^mod\.horizon_voice:' "$HORIZON_HOME/horizon-mods.txt"; then
    echo 'FAIL: reinstall turned the mod back on' >&2
    exit 1
fi

# A fresh install after an uninstall is enabled again.
sh "$source_dir/scripts/uninstall.sh"
install_player --mod-only
grep -qx 'mod.horizon_voice:true' "$HORIZON_HOME/horizon-mods.txt"
printf 'mod.example_mod:true\nmod.horizon_voice:false\n' > "$HORIZON_HOME/horizon-mods.txt"
if [ "${1:-}" = --mod-only ]; then
    sh "$source_dir/scripts/uninstall.sh"
    test ! -e "$HORIZON_HOME/horizon-mods/horizon_voice.hmod"
    grep -qx 'mod.horizon_voice:false' "$HORIZON_HOME/horizon-mods.txt"
    echo 'PASS: version guard, mod-only reinstall and uninstall preserve OFF preference'
    exit 0
fi

# The full install: mod, helper, wrapper and private config.
install_player --no-service
test -x "$XDG_BIN_HOME/horizon-voice-helper"
test -x "$XDG_DATA_HOME/horizon-voice/bin/horizon-voice-helper"
test -f "$XDG_DATA_HOME/horizon-voice/licenses/VOICE-LICENSE"
test -f "$XDG_CONFIG_HOME/horizon-voice/helper.env"
mode=$(stat -c %a "$XDG_CONFIG_HOME/horizon-voice/helper.env" 2>/dev/null || stat -f %Lp "$XDG_CONFIG_HOME/horizon-voice/helper.env")
[ "$mode" = 600 ] || { echo "FAIL: helper.env mode is $mode, expected 600" >&2; exit 1; }
HORIZON_VOICE_HOME="$HORIZON_HOME" "$XDG_BIN_HOME/horizon-voice-helper" status | grep -q 'no status yet'

# Running it again replaces its own files and keeps one switch line.
install_player --no-service
[ "$(grep -c '^mod\.horizon_voice:' "$HORIZON_HOME/horizon-mods.txt")" = 1 ]

# Uninstall: voice files go, everything else stays.
sh "$source_dir/scripts/uninstall.sh"
test ! -e "$HORIZON_HOME/horizon-mods/horizon_voice.hmod"
test ! -e "$HORIZON_HOME/horizon-mods/.horizon-mod-data/horizon_voice"
test ! -e "$XDG_BIN_HOME/horizon-voice-helper"
test ! -e "$XDG_DATA_HOME/horizon-voice"
test ! -e "$XDG_CONFIG_HOME/horizon-voice/helper.env"
grep -qx 'mod.example_mod:true' "$HORIZON_HOME/horizon-mods.txt"
test -f "$HORIZON_HOME/saves/Keep/level.dat"
sh "$source_dir/scripts/uninstall.sh"  # a second time must not fail

# Administrator-provisioned channels: no player editing or room commands.
printf '# test routes\n' > "$work/channels.conf"
HORIZON_VOICE_CHANNELS="$work/channels.conf" install_player --no-service
cmp "$work/channels.conf" "$XDG_CONFIG_HOME/horizon-voice/channels.conf"
grep -qx "HORIZON_VOICE_CHANNELS=$XDG_CONFIG_HOME/horizon-voice/channels.conf" "$XDG_CONFIG_HOME/horizon-voice/helper.env"
test "$(stat -c %a "$XDG_CONFIG_HOME/horizon-voice/channels.conf")" = 600
sh "$source_dir/scripts/uninstall.sh"
test ! -e "$XDG_CONFIG_HOME/horizon-voice/channels.conf"

# Do not take over a command somebody else installed.
mkdir -p "$XDG_BIN_HOME"
printf '#!/bin/sh\necho unrelated\n' > "$XDG_BIN_HOME/horizon-voice-helper"
if install_player --no-service > "$work/error.log" 2>&1; then
    echo 'FAIL: installer overwrote an unrelated command' >&2
    exit 1
fi
test ! -e "$HORIZON_HOME/horizon-mods/horizon_voice.hmod"
grep -q unrelated "$XDG_BIN_HOME/horizon-voice-helper"
sh "$source_dir/scripts/uninstall.sh" >/dev/null
grep -q unrelated "$XDG_BIN_HOME/horizon-voice-helper"

echo 'PASS: mod-only, full install, reinstall, uninstall, preservation, ownership guard'
