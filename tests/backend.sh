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
expect "counters" "$(jq_ links.0.live.stats.rx_errors <<< "$r")" "0"
expect "services listen on the bridge" "$(jq_ links.0.live.listen.included <<< "$r")" "true"
expect "added by the plugin" "$(jq_ links.0.live.listen.ours <<< "$r")" "true"
expect "in Interface Extra" "$(grep include_interfaces /boot/config/network-extra.cfg)" 'include_interfaces="br-tb0"'
expect "a time for the traffic rates" "$(jq_ now_ms <<< "$r" | grep -cE '^[0-9]{13}$')" "1"

echo "dash: what the Dashboard tile shows"
r=$(req GET dash)
expect "the link" "$(jq_ links.0.id <<< "$r")" "thunderbolt0"
expect "connected" "$(jq_ links.0.present <<< "$r")" "true"
expect "its bridge" "$(jq_ links.0.bridge <<< "$r")" "br-tb0"
expect "the bridge address" "$(jq_ links.0.bridge_addrs <<< "$r")" '["10.255.0.1\/24"]'
expect "counters" "$(jq_ links.0.stats.rx_errors <<< "$r")" "0"
expect "nothing needs attention" "$(jq_ links.0.trouble <<< "$r")" ""
expect "default refresh" "$(jq_ refresh <<< "$r")" "3"
expect "no log in it" "$(jq_ log <<< "$r")" ""
r=$(req POST save-settings DASH_REFRESH=10); expect "refresh saved" "$(jq_ ok <<< "$r")" "true"
r=$(req GET dash); expect "new refresh" "$(jq_ refresh <<< "$r")" "10"
r=$(req POST save-settings DASH_REFRESH=0); expect "0 s refused" "$(jq_ error <<< "$r")" "Invalid dashboard refresh '0': use 1 to 60 seconds"
r=$(req POST save-settings DASH_REFRESH=3); expect "refresh back" "$(jq_ ok <<< "$r")" "true"

echo "reset-counters: the page and the Dashboard count from 0 again; the kernel's counters stay"
for _ in 1 2 3; do echo x 2>/dev/null > /dev/udp/10.255.0.99/9 || true; done; sleep 1   # ARP floods reach thunderbolt0
raw=$(cat /sys/class/net/thunderbolt0/statistics/tx_bytes)
expect "some traffic first" "$([ "$raw" -gt 0 ] && echo yes)" "yes"
r=$(req GET reset-counters ID=thunderbolt0); expect "GET refused" "$(jq_ error <<< "$r")" "POST required"
r=$(req POST reset-counters ID=thunderbolt0); expect "ok" "$(jq_ ok <<< "$r")" "true"; expect "which" "$(jq_ reset <<< "$r")" '["thunderbolt0"]'
r=$(req GET status)
since=$(jq_ links.0.live.stats.tx_bytes <<< "$r")   # 0, or the little traffic since (IPv6 chatter)
expect "from 0" "$([ "$since" -lt "$raw" ] && echo yes)" "yes"
expect "when" "$(jq_ links.0.live.stats_reset <<< "$r" | grep -cE '^[0-9]{10}$')" "1"
expect "kernel counters untouched" "$([ "$(cat /sys/class/net/thunderbolt0/statistics/tx_bytes)" -ge "$raw" ] && echo yes)" "yes"
r=$(req GET dash); expect "dash from 0 too" "$([ "$(jq_ links.0.stats.tx_bytes <<< "$r")" -lt "$raw" ] && echo yes)" "yes"
r=$(req GET diagnostics); expect "diagnostics keep the kernel's counters" "$(jq_ text <<< "$r" | grep -c "tx_bytes=[0-9]* .*reset on the page")" "1"
r=$(req POST reset-counters ALL=1); expect "all" "$(jq_ reset <<< "$r")" '["thunderbolt0"]'
r=$(req POST reset-counters ID=nope); expect "unknown link" "$(jq_ error <<< "$r")" "No such link"
ip link del thunderbolt0; ip link add thunderbolt0 type dummy   # a reconnect: a new interface, new counters
r=$(req GET status); expect "a reconnect drops the reset" "$(jq_ links.0.live.stats_reset <<< "$r")" "0"
r=$(req POST apply ID=thunderbolt0); expect "back in the bridge" "$(jq_ ok <<< "$r")" "true"

echo "diagnostics: a report with each link, without its description or MAC addresses"
r=$(req GET diagnostics); d=$(jq_ text <<< "$r");
expect "starts with its title" "$(head -1 <<< "$d")" "=== Thunderbolt Bridge diagnostics ==="
expect "lists the link" "$(grep -c '^\[thunderbolt0\] ENABLED=yes BRIDGE=br-tb0' <<< "$d")" "1"
expect "no link description" "$(grep -c 'NAME=' <<< "$d")" "0"
expect "no MAC address" "$(grep -cE '([0-9a-f]{2}:){5}[0-9a-f]{2}' <<< "$d")" "0"
expect "ends" "$(tail -1 <<< "$d")" "=== end ==="

echo "a Thunderbolt device waiting for approval is reported; the other computer of a link never is"
T=/tmp/tbdev; mkdir -p $T/domain0 $T/0-1 $T/0-3 $T/0-0
echo user > $T/domain0/security
printf 'DEVTYPE=thunderbolt_xdomain\n' > $T/0-1/uevent; echo peer > $T/0-1/device_name
printf 'DEVTYPE=thunderbolt_device\n' > $T/0-0/uevent; echo 1 > $T/0-0/authorized
printf 'DEVTYPE=thunderbolt_device\n' > $T/0-3/uevent; echo 0 > $T/0-3/authorized; echo "Dock" > $T/0-3/device_name; echo "Acme" > $T/0-3/vendor_name
r=$(TBB_TB_DEVICES=$T req GET status)
expect "one waiting" "$(jq_ tb_waiting <<< "$r")" '[{"id":"0-3","name":"Dock","vendor":"Acme","security":"user"}]'
echo 1 > $T/0-3/authorized; r=$(TBB_TB_DEVICES=$T req GET status); expect "approved: no longer listed" "$(jq_ tb_waiting <<< "$r")" "[]"

echo "DHCP server: the card shows it runs, its pool and its leases"
r=$(req POST save-link ID=thunderbolt0 DHCP=server); expect "ok" "$(jq_ ok <<< "$r")" "true"
r=$(req GET status)
expect "running" "$(jq_ links.0.live.dhcp.running <<< "$r")" "true"
expect "pool" "$(jq_ links.0.live.dhcp.pool <<< "$r")" '["10.255.0.2","10.255.0.254"]'
expect "no leases yet" "$(jq_ links.0.live.dhcp.leases <<< "$r")" "[]"
expect "nothing needs attention" "$(jq_ links.0.trouble <<< "$r")" ""
echo "$(($(date +%s) + 3600)) 02:00:00:00:00:01 10.255.0.23 peer-host 01:02:00:00:00:00:01" > /var/run/thunderbolt-bridge/dhcp-br-tb0.leases
r=$(req GET status)
expect "a lease" "$(jq_ links.0.live.dhcp.leases.0.ip <<< "$r")" "10.255.0.23"
expect "the machine's name" "$(jq_ links.0.live.dhcp.leases.0.name <<< "$r")" "peer-host"
r=$(req POST save-link NEW=1 IFACE=thunderbolt1 NAME=two BRIDGE=br-tb0 ADDRESS=10.255.0.1/24 DHCP=server)
expect "a second DHCP link on the bridge refused" "$(jq_ error <<< "$r")" "Only one link on a bridge can use DHCP, and thunderbolt0 already does on br-tb0"
r=$(req POST save-link ID=thunderbolt0 DHCP=client); expect "client with an address refused" "$(jq_ error <<< "$r")" "With the DHCP client, leave the bridge address empty: the address comes from the other end"
pkill -x dnsmasq; sleep 0.5
r=$(req GET status); expect "stopped: trouble" "$(jq_ links.0.trouble <<< "$r")" "The DHCP server on br-tb0 stopped. Apply now starts it again; the log may say why"
r=$(req POST apply ID=thunderbolt0); expect "apply" "$(jq_ ok <<< "$r")" "true"
r=$(req GET status); expect "running again" "$(jq_ links.0.live.dhcp.running <<< "$r")" "true"
r=$(req POST save-link ID=thunderbolt0 DHCP=off); expect "DHCP off" "$(jq_ ok <<< "$r")" "true"
r=$(req GET status); expect "stopped" "$(jq_ links.0.live.dhcp.mode <<< "$r")" ""
expect "no server left" "$(pgrep -cx dnsmasq)" "0"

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
r=$(req POST save-settings DEF_BRIDGE=br-tb1 DEF_ADDRESS=10.66.0.1/24 NOTIFY=all); expect "ok" "$(jq_ ok <<< "$r")" "true"
r=$(req GET status)
expect "new default bridge" "$(jq_ defaults.BRIDGE <<< "$r")" "br-tb1"
expect "new default address" "$(jq_ defaults.ADDRESS <<< "$r")" "10.66.0.1/24"
expect "saved notifications" "$(jq_ settings.NOTIFY <<< "$r")" "all"
expect "the existing link keeps its bridge" "$(jq_ links.0.cfg.BRIDGE <<< "$r")" "br-tb0"
r=$(req POST save-settings DEF_ADDRESS=10.66.0.1); expect "bad default address refused" "$(jq_ error <<< "$r")" "Invalid default bridge address '10.66.0.1': use an IPv4 address with its prefix, e.g. 10.255.0.1/24"
r=$(req POST save-settings FLOW_CONTROL=off); expect "flow control off" "$(jq_ ok <<< "$r")" "true"
expect "written for the next boot" "$(grep -v '^#' /boot/config/modprobe.d/thunderbolt_net.conf)" "options thunderbolt_net e2e=0"
r=$(req GET status); expect "status: off from the next boot" "$(jq_ flow_control_boot <<< "$r")" "off"
r=$(req POST save-settings FLOW_CONTROL=on); r=$(req GET status); expect "on again" "$(jq_ flow_control_boot <<< "$r")" "on"
r=$(req POST save-settings FLOW_CONTROL=sometimes); expect "bad value refused" "$(jq_ error <<< "$r")" "Invalid flow control value"
r=$(req GET save-settings NOTIFY=no); expect "GET refused" "$(jq_ error <<< "$r")" "POST required"

echo "delete leaves the link as it is"
r=$(req POST delete-link ID=thunderbolt0); expect "ok" "$(jq_ ok <<< "$r")" "true"
expect "settings gone" "$(ls /boot/config/plugins/thunderbolt-bridge/links)" ""
expect "still in the bridge" "$(basename "$(readlink /sys/class/net/thunderbolt0/master)")" "br-tb0"
expect "taken out of Interface Extra" "$(grep include_interfaces /boot/config/network-extra.cfg)" 'include_interfaces=""'

echo "backend: $pass passed, $failed failed"
[ "$failed" -eq 0 ]
