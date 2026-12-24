#!/bin/bash
# Engine tests, run inside the test container (tests/run.sh) as root with NET_ADMIN: real bridges and dummy
# interfaces named like Thunderbolt ones, in the container's own network namespace.
# shellcheck disable=SC2016  # single-quoted $... are meant literally (PHP code, hostile test values)
set -uo pipefail
E=/plugin/usr/local/emhttp/plugins/thunderbolt-bridge/scripts/thunderbolt-bridge
export TBB_CFG_DIR=/tmp/tbb/cfg TBB_RUN_DIR=/tmp/tbb/run TBB_LOG=/tmp/tbb/log TBB_RULE=/tmp/tbb/90-thunderbolt-bridge.rules
export TBB_NOTIFY=/tmp/notify   # stands in for Unraid's notify: records what it was asked to send
cat > /tmp/notify <<'N'
#!/bin/bash
printf '%s\n' "$*" >> /tmp/notified
N
chmod 755 /tmp/notify
L=$TBB_CFG_DIR/links
pass=0 failed=0

ok() { echo "  ok: $1"; pass=$((pass + 1)); }
bad() { echo "  FAIL: $1"; failed=$((failed + 1)); }
check() { local what=$1; shift; if "$@"; then ok "$what"; else bad "$what"; fi; }
master() { basename "$(readlink /sys/class/net/"$1"/master 2>/dev/null)" 2>/dev/null; }
addrs() { ip -4 -o addr show dev "$1" 2>/dev/null | awk '{print $4}' | sort | tr '\n' ' ' | sed 's/ $//'; }
state() { sed -n "s/^$2=\"\(.*\)\"$/\1/p" "$TBB_RUN_DIR/$1.state" 2>/dev/null; }
link_cfg() {   # link_cfg IFACE KEY=VALUE...
  mkdir -p "$L"; : > "$L/$1.cfg"; local ifc=$1; shift
  for kv in "$@"; do printf '%s="%s"\n' "${kv%%=*}" "${kv#*=}" >> "$L/$ifc.cfg"; done
}
reset() { rm -rf /tmp/tbb /tmp/notified; for i in thunderbolt0 thunderbolt1 br-tb0 br-tb1 br-x eth9 vm0; do ip link del "$i" 2>/dev/null; done; }
tb() { ip link add "$1" type dummy; }   # what thunderbolt-net does when a link comes up: a new, down interface

echo "1. a link with an address on the Thunderbolt interface (what the other plugin left behind)"
reset; tb thunderbolt0; ip addr add 10.255.0.1/24 dev thunderbolt0
link_cfg thunderbolt0 NAME=peer ENABLED=yes BRIDGE=br-tb0 CREATE=yes ADDRESS=10.255.0.1/24 TSO=off MTU=
check "apply succeeds" "$E" apply thunderbolt0
check "bridge created" test -d /sys/class/net/br-tb0/bridge
check "interface in the bridge" test "$(master thunderbolt0)" = br-tb0
check "address moved to the bridge" test "$(addrs br-tb0)" = 10.255.0.1/24
check "no address left on the interface" test -z "$(addrs thunderbolt0)"
check "interface up" ip link show thunderbolt0 up | grep -q UP
check "state says ok" test "$(state thunderbolt0 RESULT)" = ok

echo "2. the cable is unplugged and plugged back in"
ip link del thunderbolt0; tb thunderbolt0
check "new interface starts outside the bridge" test -z "$(master thunderbolt0)"
check "hotplug succeeds" "$E" hotplug thunderbolt0
check "back in the bridge" test "$(master thunderbolt0)" = br-tb0
check "logged as hotplug" grep -q "thunderbolt0 appeared and joined br-tb0" "$TBB_LOG"

echo "3. the address is changed"
link_cfg thunderbolt0 NAME=peer ENABLED=yes BRIDGE=br-tb0 CREATE=yes ADDRESS=10.255.1.1/24 TSO=off MTU=
check "apply succeeds" "$E" apply thunderbolt0
check "old address removed, new one set" test "$(addrs br-tb0)" = 10.255.1.1/24

echo "4. a paused link is left alone"
link_cfg thunderbolt0 NAME=peer ENABLED=no BRIDGE=br-tb0 CREATE=yes ADDRESS=10.255.1.1/24 TSO=off MTU=
ip link del thunderbolt0; tb thunderbolt0
check "hotplug succeeds" "$E" hotplug thunderbolt0
check "not added to the bridge" test -z "$(master thunderbolt0)"
check "state says paused" test "$(state thunderbolt0 RESULT)" = paused

echo "5. an interface with no link set up is left alone"
tb thunderbolt1
check "hotplug succeeds" "$E" hotplug thunderbolt1
check "not added to any bridge" test -z "$(master thunderbolt1)"
check "no state written" test ! -e "$TBB_RUN_DIR/thunderbolt1.state"

echo "6. at boot with the cable unplugged: the bridge is still created, for VMs"
reset
link_cfg thunderbolt0 NAME=peer ENABLED=yes BRIDGE=br-tb0 CREATE=yes ADDRESS=10.255.0.1/24 TSO=off MTU=
check "boot succeeds" "$E" boot
check "udev rule written" grep -q 'DRIVERS=="thunderbolt-net".*hotplug \$name' "$TBB_RULE"
check "bridge created" test -d /sys/class/net/br-tb0/bridge
check "bridge has the address" test "$(addrs br-tb0)" = 10.255.0.1/24
check "state says waiting" test "$(state thunderbolt0 RESULT)" = waiting
tb thunderbolt0
check "then the link comes up and joins" sh -c "'$E' hotplug thunderbolt0 && [ \"\$(basename \$(readlink /sys/class/net/thunderbolt0/master))\" = br-tb0 ]"

echo "7. a missing bridge that may not be created"
reset; tb thunderbolt0
link_cfg thunderbolt0 NAME=peer ENABLED=yes BRIDGE=br-tb1 CREATE=no ADDRESS= TSO=leave MTU=
check "apply fails" bash -c "! '$E' apply thunderbolt0"
check "state says why" grep -q 'Bridge br-tb1 does not exist' "$TBB_RUN_DIR/thunderbolt0.state"
check "bridge not created" test ! -e /sys/class/net/br-tb1

echo "8. the bridge named is not a bridge"
ip link add eth9 type dummy
link_cfg thunderbolt0 NAME=peer ENABLED=yes BRIDGE=eth9 CREATE=yes ADDRESS= TSO=leave MTU=
check "apply fails" bash -c "! '$E' apply thunderbolt0"
check "state says why" grep -q 'eth9 is not a bridge' "$TBB_RUN_DIR/thunderbolt0.state"

echo "9. bad settings are refused, not applied"
link_cfg thunderbolt0 NAME='x$(touch /tmp/pwned)' ENABLED=yes BRIDGE=br-tb0 CREATE=yes ADDRESS= TSO=off MTU=
check "apply fails" bash -c "! '$E' apply thunderbolt0"
check "nothing ran from the file" test ! -e /tmp/pwned
link_cfg thunderbolt0 NAME=peer ENABLED=yes BRIDGE=br-tb0 CREATE=yes ADDRESS=10.255.0.300/24 TSO=off MTU=
check "bad address refused" bash -c "! '$E' apply thunderbolt0"
check "check names the problem" bash -c "'$E' check thunderbolt0 | grep -q 'Invalid bridge address'"

echo "10. MTU"
link_cfg thunderbolt0 NAME=peer ENABLED=yes BRIDGE=br-tb0 CREATE=yes ADDRESS= TSO=leave MTU=9000
check "apply succeeds" "$E" apply thunderbolt0
check "MTU set" test "$(cat /sys/class/net/thunderbolt0/mtu)" = 9000
check "the bridge gets it too" test "$(cat /sys/class/net/br-tb0/mtu)" = 9000
ip link add vm0 type dummy; ip link set dev vm0 master br-tb0   # a VM's port at 1500 joins later
check "the bridge keeps it when a smaller port joins" test "$(cat /sys/class/net/br-tb0/mtu)" = 9000
check "the VM's port keeps its own" test "$(cat /sys/class/net/vm0/mtu)" = 1500
ip link del vm0

echo "11. two runs at once wait for each other"
"$E" apply thunderbolt0 & "$E" apply thunderbolt0 & wait
check "still in the bridge" test "$(master thunderbolt0)" = br-tb0

echo "12. settings without an address get the default one"
reset; tb thunderbolt0
mkdir -p "$L"; printf 'NAME="peer"\n' > "$L/thunderbolt0.cfg"
check "apply succeeds" "$E" apply thunderbolt0
check "default bridge" test "$(master thunderbolt0)" = br-tb0
check "default address" test "$(addrs br-tb0)" = 10.255.0.1/24
link_cfg thunderbolt0 NAME=peer ADDRESS=
check "an empty address leaves the bridge's addresses alone" sh -c "'$E' apply thunderbolt0 && ip -4 -o addr show dev br-tb0 | grep -q 10.255.0.1/24"

echo "13. Settings, New links: the defaults a link file leaves out"
reset; tb thunderbolt0; ip addr add 192.168.77.5/24 dev thunderbolt0
mkdir -p "$L"
printf 'DEF_BRIDGE="br-x"\nDEF_ADDRESS="10.99.0.1/16"\nDEF_FLUSH="no"\nDEF_TSO="leave"\nDEF_MTU="9000"\n' > "$TBB_CFG_DIR/thunderbolt-bridge.cfg"
printf 'NAME="peer"\n' > "$L/thunderbolt0.cfg"
check "apply succeeds" "$E" apply thunderbolt0
check "the default bridge" test "$(master thunderbolt0)" = br-x
check "the default address" test "$(addrs br-x)" = 10.99.0.1/16
check "the interface's own address kept (remove addresses: no)" test "$(addrs thunderbolt0)" = 192.168.77.5/24
check "the default MTU" test "$(cat /sys/class/net/thunderbolt0/mtu)" = 9000
check "engine defaults show them" sh -c "'$E' defaults | grep -qx 'BRIDGE=\"br-x\"'"
echo 'FLUSH="yes"' >> "$L/thunderbolt0.cfg"
check "a link's own value wins" sh -c "'$E' apply thunderbolt0 && [ -z \"\$(ip -4 -o addr show dev thunderbolt0)\" ]"

echo "14. bad plugin settings fall back to the defaults and are reported"
printf 'DEF_BRIDGE="bad bridge"\n' > "$TBB_CFG_DIR/thunderbolt-bridge.cfg"
printf 'NAME="peer"\n' > "$L/thunderbolt0.cfg"
check "apply still succeeds" "$E" apply thunderbolt0
check "with the built-in bridge" test "$(master thunderbolt0)" = br-tb0
check "logged" grep -q "Invalid default bridge 'bad bridge'; using the default settings" "$TBB_LOG"
check "check-settings names it" sh -c "! '$E' check-settings && '$E' check-settings | grep -q 'Invalid default bridge'"

echo "15. notifications"
rm -f /tmp/notified "$TBB_CFG_DIR/thunderbolt-bridge.cfg"
link_cfg thunderbolt0 NAME=peer BRIDGE=br-none CREATE=no
"$E" apply thunderbolt0
check "an error is notified by default" grep -q 'Bridge br-none does not exist' /tmp/notified
rm -f /tmp/notified; link_cfg thunderbolt0 NAME=peer
"$E" apply thunderbolt0
check "a success is not, by default" test ! -e /tmp/notified
printf 'NOTIFY="all"\n' > "$TBB_CFG_DIR/thunderbolt-bridge.cfg"; "$E" apply thunderbolt0
check "with every change, it is" grep -q 'thunderbolt0 applied' /tmp/notified
printf 'NOTIFY="no"\n' > "$TBB_CFG_DIR/thunderbolt-bridge.cfg"; rm -f /tmp/notified
link_cfg thunderbolt0 NAME=peer BRIDGE=br-none CREATE=no; "$E" apply thunderbolt0
check "never: not even errors" test ! -e /tmp/notified

echo "16. remove-udev"
check "rule removed" sh -c "'$E' remove-udev; [ ! -e '$TBB_RULE' ]"

reset
echo "engine: $pass passed, $failed failed"
[ "$failed" -eq 0 ]
