#!/bin/bash
# The page's backend (include/exec.php) against the real engine, run inside the test container (tests/run.sh).
# The package is copied to its real paths there (/usr/local/emhttp/..., /boot/config/...): the container is
# thrown away afterwards.
# shellcheck disable=SC2016  # single-quoted $... are PHP code
set -uo pipefail
cp -r /plugin/usr / && mkdir -p /boot/config/plugins/thunderbolt-bridge/links
X=/usr/local/emhttp/plugins/thunderbolt-bridge/include/exec.php
pass=0 failed=0
ok() { echo "  ok: $1"; pass=$((pass + 1)); }
bad() { echo "  FAIL: $1"; failed=$((failed + 1)); }
# req METHOD ACTION [KEY=VALUE...]: prints the JSON reply
req() {
  local m=$1 a=$2; shift 2
  php -r '
    $_SERVER["REQUEST_METHOD"] = $argv[1];
    $d = ["action" => $argv[2]];
    foreach (array_slice($argv, 4) as $kv) { [$k, $v] = explode("=", $kv, 2); $d[$k] = $v; }
    $_REQUEST = $d; if ($argv[1] === "POST") $_POST = $d; else $_GET = $d;
    include $argv[3];' "$m" "$a" "$X" "$@" 2>&1
}
jq_() { php -r '$j = json_decode(stream_get_contents(STDIN), true); $v = $j; foreach (explode(".", $argv[1]) as $k) $v = $v[$k] ?? null; echo is_bool($v) ? ($v ? "true" : "false") : (is_array($v) ? json_encode($v) : $v);' "$1"; }
expect() { local what=$1 got=$2 want=$3; if [ "$got" = "$want" ]; then ok "$what"; else bad "$what (got '$got', wanted '$want')"; fi; }

# Links are set up while the "cable" is unplugged, then a dummy interface stands in for it: the backend refuses
# to set up a link for an interface that exists and is not a real Thunderbolt one.
ip link add eth9 type dummy

echo "status with nothing set up"
r=$(req GET status); expect "no links" "$(jq_ links <<< "$r")" "[]"
expect "default bridge" "$(jq_ defaults.BRIDGE <<< "$r")" "br-tb0"
expect "default address" "$(jq_ defaults.ADDRESS <<< "$r")" "10.255.0.1/24"
expect "conflicts listed" "$(jq_ conflicts <<< "$r")" "[]"

echo "save-link must be a POST"
r=$(req GET save-link NEW=1 IFACE=thunderbolt0); expect "GET refused" "$(jq_ error <<< "$r")" "POST required"

echo "bad values are refused with a sentence that names the field"
r=$(req POST save-link NEW=1 IFACE=thunderbolt0 BRIDGE=br-tb0 ADDRESS=10.255.0.1); expect "bad address" "$(jq_ error <<< "$r")" "Invalid bridge address '10.255.0.1': use an IPv4 address with its prefix, e.g. 10.255.0.1/24"
r=$(req POST save-link NEW=1 IFACE=eth9); expect "not a Thunderbolt interface" "$(jq_ error <<< "$r")" "Interface eth9 is not a Thunderbolt network interface"
r=$(req POST save-link NEW=1 IFACE='a b'); expect "bad interface" "$(jq_ error <<< "$r")" "Invalid interface name 'a b'"
r=$(req POST save-link NEW=1 IFACE=thunderbolt0 BRIDGE=br-none CREATE=no); expect "missing bridge, no create" "$(jq_ error <<< "$r")" "Bridge br-none does not exist. Set Create the bridge to Yes, or choose another bridge"
expect "nothing saved" "$(ls /boot/config/plugins/thunderbolt-bridge/links)" ""

echo "save-link saves and applies, with the cable unplugged"
r=$(req POST save-link NEW=1 IFACE=thunderbolt0 NAME=peer ENABLED=yes BRIDGE=br-tb0 CREATE=yes ADDRESS=10.255.0.1/24 TSO=off MTU=)
expect "ok" "$(jq_ ok <<< "$r")" "true"; expect "applied" "$(jq_ applied <<< "$r")" "true"
r=$(req GET status); expect "not connected yet" "$(jq_ links.0.live.present <<< "$r")" "false"
expect "waiting" "$(jq_ links.0.live.last.RESULT <<< "$r")" "waiting"
expect "bridge created anyway" "$(jq_ links.0.live.bridge_exists <<< "$r")" "true"

echo "the cable is plugged in, with an address on the interface; Apply now"
ip link add thunderbolt0 type dummy; ip addr add 10.255.0.1/24 dev thunderbolt0
r=$(req GET status); expect "trouble while outside the bridge" "$(jq_ links.0.trouble <<< "$r")" "thunderbolt0 is connected but not in br-tb0. Apply now puts it back"
r=$(req POST apply ID=thunderbolt0); expect "apply" "$(jq_ ok <<< "$r")" "true"
expect "in the bridge" "$(basename "$(readlink /sys/class/net/thunderbolt0/master)")" "br-tb0"
r=$(req POST save-link NEW=1 IFACE=thunderbolt0 NAME=again); expect "a second link for the same interface" "$(jq_ error <<< "$r")" "Interface thunderbolt0 already has a link. Edit that one instead"

echo "status shows it"
r=$(req GET status)
expect "one link" "$(jq_ links.0.id <<< "$r")" "thunderbolt0"
expect "present" "$(jq_ links.0.live.present <<< "$r")" "true"
expect "bridge address" "$(jq_ links.0.live.bridge_addrs <<< "$r")" '["10.255.0.1\/24"]'
expect "nothing needs attention" "$(jq_ links.0.trouble <<< "$r")" ""
expect "last result" "$(jq_ links.0.live.last.RESULT <<< "$r")" "ok"
expect "bridge offered" "$(jq_ bridges <<< "$r")" '["br-tb0"]'

echo "trouble is reported when the link falls out of the bridge"
ip link set thunderbolt0 nomaster
ip addr add 10.255.0.9/24 dev thunderbolt0
r=$(req GET status); expect "trouble" "$(jq_ links.0.trouble <<< "$r")" "thunderbolt0 is connected but not in br-tb0. Apply now puts it back"
r=$(req POST apply ID=thunderbolt0); expect "apply" "$(jq_ ok <<< "$r")" "true"
r=$(req GET status); expect "fixed" "$(jq_ links.0.trouble <<< "$r")" ""
expect "its own address removed" "$(jq_ links.0.live.stray_addrs <<< "$r")" "[]"

echo "edit keeps the interface, changes the rest"
r=$(req POST save-link ID=thunderbolt0 NAME=peer ENABLED=no BRIDGE=br-tb0 CREATE=yes ADDRESS=10.255.0.1/24 TSO=off MTU=); expect "ok" "$(jq_ ok <<< "$r")" "true"
expect "saved paused" "$(grep ENABLED /boot/config/plugins/thunderbolt-bridge/links/thunderbolt0.cfg)" 'ENABLED="no"'
r=$(req POST save-link ID=nope NAME=x); expect "unknown link" "$(jq_ error <<< "$r")" "No such link"

echo "Settings: save-settings changes what new links start from, not existing links"
r=$(req POST save-settings DEF_BRIDGE=br-tb1 DEF_ADDRESS=10.66.0.1/24 NOTIFY=all LOG_LINES=500); expect "ok" "$(jq_ ok <<< "$r")" "true"
r=$(req GET status)
expect "new default bridge" "$(jq_ defaults.BRIDGE <<< "$r")" "br-tb1"
expect "new default address" "$(jq_ defaults.ADDRESS <<< "$r")" "10.66.0.1/24"
expect "saved notifications" "$(jq_ settings.NOTIFY <<< "$r")" "all"
expect "the existing link keeps its bridge" "$(jq_ links.0.cfg.BRIDGE <<< "$r")" "br-tb0"
r=$(req POST save-settings LOG_LINES=5); expect "bad log length refused" "$(jq_ error <<< "$r")" "Invalid log length '5': use 100 to 100000 lines"
r=$(req POST save-settings DEF_ADDRESS=10.66.0.1); expect "bad default address refused" "$(jq_ error <<< "$r")" "Invalid default bridge address '10.66.0.1': use an IPv4 address with its prefix, e.g. 10.255.0.1/24"
r=$(req GET save-settings NOTIFY=no); expect "GET refused" "$(jq_ error <<< "$r")" "POST required"

echo "delete leaves the link as it is"
r=$(req POST delete-link ID=thunderbolt0); expect "ok" "$(jq_ ok <<< "$r")" "true"
expect "settings gone" "$(ls /boot/config/plugins/thunderbolt-bridge/links)" ""
expect "still in the bridge" "$(basename "$(readlink /sys/class/net/thunderbolt0/master)")" "br-tb0"

echo "backend: $pass passed, $failed failed"
[ "$failed" -eq 0 ]
