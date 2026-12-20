#!/bin/bash
# OpenAstro on-board verification: Bluetooth, mDNS (.local), hostname
# follow, AlpacaBridge and the hotspot. Run it ON the board, as the astro
# user, after the first boot has finished (give it ~2 minutes):
#
#   bash openastro-verify.sh            # all checks except rename
#   bash openastro-verify.sh --rename   # also test that a hostname change
#                                       # is picked up by mDNS (restores it)
#
# Prints PASS / FAIL / INFO lines and a summary; exits 1 if anything failed.
# Read-only except for --rename, which changes the hostname to
# oa-verify-test for a few seconds and then puts the original back.

set -u
PASS=0; FAIL=0
pass() { printf 'PASS  %s\n' "$*"; PASS=$((PASS+1)); }
fail() { printf 'FAIL  %s\n' "$*"; FAIL=$((FAIL+1)); }
info() { printf 'INFO  %s\n' "$*"; }

sudo -v || { echo "This script needs sudo (password for astro)."; exit 2; }

echo "== System"
model=$( { tr -d '\0' </proc/device-tree/model; } 2>/dev/null || cat /sys/class/dmi/id/product_name 2>/dev/null || echo unknown)
info "model:    $model"
info "kernel:   $(uname -r)"
info "hostname: $(hostname)"
info "IPv4:     $(hostname -I 2>/dev/null)"
info "alpacabridge: $(dpkg-query -W -f='${Version}' alpacabridge 2>/dev/null || echo 'not installed')"

echo "== Services"
for u in bluetooth.service avahi-daemon.service openastro-hostname-sync.path alpacabridge.service; do
    en=$(systemctl is-enabled "$u" 2>&1); ac=$(systemctl is-active "$u" 2>&1)
    if [ "$en" = enabled ] && [ "$ac" = active ]; then pass "$u enabled + active"
    else fail "$u is '$en' / '$ac' (want enabled / active)"; fi
done
failed=$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | tr '\n' ' ')
[ -z "$failed" ] && pass "no failed systemd units" || fail "failed units: $failed"

echo "== Bluetooth"
if ls /sys/class/bluetooth/hci* >/dev/null 2>&1; then
    pass "controller present: $(ls /sys/class/bluetooth | tr '\n' ' ')"
    # Say which adapter each one is (driver + USB id), so a plugged-in
    # dongle can't be mistaken for the board's own controller.
    for h in /sys/class/bluetooth/hci*; do
        dev=$(readlink -f "$h/device"); drv=$(basename "$(readlink -f "$dev/driver")" 2>/dev/null)
        usb=$( [ -f "$dev/../idVendor" ] && echo " usb $(cat "$dev/../idVendor"):$(cat "$dev/../idProduct")" )
        info "$(basename "$h"): ${drv:-unknown driver}${usb}"
    done
else
    fail "no Bluetooth controller (/sys/class/bluetooth is empty)"
    info "dmesg: $(sudo dmesg | grep -iE 'bluetooth|btusb|btintel|hci' | tail -3 | tr '\n' '|')"
fi
for r in /sys/class/rfkill/rfkill*; do
    [ "$(cat "$r/type" 2>/dev/null)" = bluetooth ] || continue
    if [ "$(cat "$r/soft")" = 0 ] && [ "$(cat "$r/hard")" = 0 ]; then pass "rfkill $(cat "$r/name"): not blocked"
    else fail "rfkill $(cat "$r/name"): soft=$(cat "$r/soft") hard=$(cat "$r/hard") (blocked)"; fi
done
# Check every controller, not just the default one (a USB dongle can be hci0).
ctrls=$(timeout 10 bluetoothctl list </dev/null 2>/dev/null | awk '/^Controller/{print $2}')
[ -n "$ctrls" ] || fail "bluetoothctl lists no controllers"
for c in $ctrls; do
    if timeout 10 bluetoothctl show "$c" </dev/null 2>/dev/null | grep -q 'Powered: yes'; then
        pass "controller $c powered"
    else
        fail "controller $c not powered (bluetoothctl show: Powered is not yes)"
    fi
done
for c in $ctrls; do
    # select only lasts for one bluetoothctl session, so drive one session per controller
    n=$( { echo "select $c"; echo "scan on"; sleep 12; echo "scan off"; echo "devices"; sleep 1; echo quit; } \
        | timeout 20 bluetoothctl 2>/dev/null | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g' | grep -oE 'Device ([0-9A-F]{2}:){5}[0-9A-F]{2}' | sort -u | wc -l)
    [ "$n" -gt 0 ] && pass "controller $c: 12 s scan found $n device(s)" \
        || fail "controller $c: 12 s scan found no devices (is anything with Bluetooth nearby?)"
done

echo "== mDNS (.local)"
avahi_name() { sudo journalctl -u avahi-daemon -b --no-pager 2>/dev/null | sed -n 's/.*Host name is \([^ ]*\)\.local\..*/\1/p' | tail -1; }
an=$(avahi_name)
[ "$an" = "$(hostname)" ] && pass "avahi publishes $an.local" || fail "avahi publishes '${an:-nothing}.local', hostname is $(hostname)"
grep -q "^127\.0\.1\.1[[:space:]]$(hostname)\$" /etc/hosts && pass "/etc/hosts 127.0.1.1 -> $(hostname)" || fail "/etc/hosts 127.0.1.1 line does not match $(hostname)"

if [ "${1:-}" = "--rename" ]; then
    echo "== Hostname rename (mDNS must follow)"
    orig=$(hostname)
    trap 'sudo hostnamectl set-hostname "$orig"' EXIT
    sudo hostnamectl set-hostname oa-verify-test; sleep 6
    [ "$(avahi_name)" = oa-verify-test ] && pass "after rename avahi publishes oa-verify-test.local" || fail "after rename avahi still publishes '$(avahi_name).local'"
    grep -q '^127\.0\.1\.1[[:space:]]oa-verify-test$' /etc/hosts && pass "/etc/hosts followed the rename" || fail "/etc/hosts did not follow the rename"
    sudo hostnamectl set-hostname "$orig"; sleep 6; trap - EXIT
    [ "$(avahi_name)" = "$orig" ] && pass "restored: avahi publishes $orig.local again" || fail "after restore avahi publishes '$(avahi_name).local'"
fi

echo "== AlpacaBridge"
code=$(curl -s -m 5 -o /dev/null -w '%{http_code}' http://127.0.0.1:6800/ 2>/dev/null)
[ "$code" = 200 ] && pass "web UI answers on :6800 (HTTP 200)" || fail "web UI on :6800 returned '${code:-no answer}'"

echo "== Hotspot"
ap=$(nmcli -t -f NAME,TYPE,DEVICE con show --active 2>/dev/null | grep -i 'wireless' | grep -i 'openastro' || true)
[ -n "$ap" ] && pass "hotspot active: $ap" || fail "no active OpenAstro hotspot connection (nmcli)"

echo
echo "== Summary: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
