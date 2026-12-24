#!/bin/bash
# Engine tests, run inside the test container (tests/run.sh) as root with NET_ADMIN: real bridges and dummy
# interfaces named like Thunderbolt ones, in the container's own network namespace.
# shellcheck disable=SC2016  # single-quoted $... are meant literally (PHP code, hostile test values)
set -uo pipefail
E=/plugin/usr/local/emhttp/plugins/thunderbolt-bridge/scripts/thunderbolt-bridge
export TBB_CFG_DIR=/tmp/tbb/cfg TBB_RUN_DIR=/tmp/tbb/run TBB_LOG=/tmp/tbb/log TBB_RULE=/tmp/tbb/90-thunderbolt-bridge.rules
export TBB_NOTIFY=/tmp/notify   # stands in for Unraid's notify: records what it was asked to send
export TBB_MODPROBE=/tmp/tbb/modprobe.d/thunderbolt_net.conf
export TBB_EXTRA=/tmp/tbb/network-extra.cfg TBB_UPDATE_SERVICES=/tmp/update_services
printf '#!/bin/bash\necho called >> /tmp/tbb/updated\n' > /tmp/update_services; chmod 755 /tmp/update_services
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
reset() {
  pkill -x dnsmasq; pkill -x dhcpcd; sleep 0.3
  rm -rf /tmp/tbb /tmp/notified; for i in thunderbolt0 thunderbolt1 br-tb0 br-tb1 br-x eth9 vm0 vpeer; do ip link del "$i" 2>/dev/null; done
}
peer() {   # peer: the machine at the other end, as a veth pair: vbr in br-tb0, vpeer outside it
  ip link add vpeer type veth peer name vbr; ip link set vbr master br-tb0; ip link set vbr up; ip link set vpeer up
}
dst() { sed -n "s/^$2=\"\(.*\)\"$/\1/p" "$TBB_RUN_DIR/dhcp-$1.state" 2>/dev/null; }   # dst BRIDGE KEY: DHCP state
wait_for() { local n; for n in $(seq "$1"); do "${@:2}" && return 0; sleep 1; done; return 1; }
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

echo "16. Unraid services listen on the bridge (Interface Extra)"
reset; tb thunderbolt0
X=$TBB_EXTRA
inc() { sed -n 's/^include_interfaces="\(.*\)"$/\1/p' "$X"; }
calls() { wc -l < /tmp/tbb/updated 2>/dev/null || echo 0; }
mkdir -p /tmp/tbb; printf 'include_interfaces="tailscale1"\nexclude_interfaces="eth1"\n' > "$X"
link_cfg thunderbolt0 NAME=peer
check "apply succeeds" "$E" apply thunderbolt0
check "the bridge is added (listen is the default)" test "$(inc)" = "tailscale1 br-tb0"
check "the exclude list is untouched" grep -qx 'exclude_interfaces="eth1"' "$X"
check "recorded as added by the plugin" test "$(cat "$TBB_CFG_DIR/listen.added")" = br-tb0
check "Unraid asked to reload its services" test "$(calls)" -eq 1
check "logged" grep -q "Unraid services now also listen on br-tb0" "$TBB_LOG"
"$E" apply thunderbolt0
check "no change, no reload" test "$(calls)" -eq 1
link_cfg thunderbolt0 NAME=peer LISTEN=no
"$E" apply thunderbolt0
check "listen off: taken out again" test "$(inc)" = tailscale1
check "no longer recorded" test ! -e "$TBB_CFG_DIR/listen.added"
check "reloaded again" test "$(calls)" -eq 2
printf 'include_interfaces="br-tb0 tailscale1"\nexclude_interfaces=""\n' > "$X"
link_cfg thunderbolt0 NAME=peer LISTEN=yes; "$E" apply thunderbolt0
check "added by hand: left as it is" test "$(inc)" = "br-tb0 tailscale1"
check "and not recorded as the plugin's" test ! -e "$TBB_CFG_DIR/listen.added"
link_cfg thunderbolt0 NAME=peer LISTEN=no; "$E" apply thunderbolt0
check "added by hand: never taken out" test "$(inc)" = "br-tb0 tailscale1"
rm -f "$X"; link_cfg thunderbolt0 NAME=peer LISTEN=yes; "$E" apply thunderbolt0
check "no file yet: created" test "$(inc)" = br-tb0
check "with an empty exclude list" grep -qx 'exclude_interfaces=""' "$X"
check "cleanup takes back what the plugin added" sh -c "'$E' cleanup && [ -z \"\$(sed -n 's/^include_interfaces=\"\\(.*\\)\"\$/\\1/p' '$X')\" ]"
"$E" sync
check "sync adds it back" test "$(inc)" = br-tb0
rm -f "$L/thunderbolt0.cfg"; "$E" sync
check "the link deleted: sync takes it out" test "$(inc)" = ""
link_cfg thunderbolt0 NAME=peer MTU=70000; "$E" sync
check "a link with bad settings is not added" test "$(inc)" = ""

echo "17. DHCP server: the other end gets an address, and nothing else"
reset; tb thunderbolt0
link_cfg thunderbolt0 NAME=peer ADDRESS=10.255.0.1/24 DHCP=server LISTEN=no
check "apply succeeds" "$E" apply thunderbolt0
check "dnsmasq runs" pgrep -x dnsmasq
check "the whole network but the bridge's own address" test "$(dst br-tb0 SPEC)" = "10.255.0.2 10.255.0.254 255.255.255.0"
check "logged" grep -q "DHCP server on br-tb0: hands out 10.255.0.2 to 10.255.0.254" "$TBB_LOG"
check "no DNS server" sh -c '! ss -lnu | grep -q ":53 "'
peer
out=$(timeout 40 dhcpcd -4 -T -f /dev/null vpeer 2>/dev/null)
check "the other end is offered an address from the pool" grep -q "new_ip_address='10.255.0." <<< "$out"
check "with the bridge's mask" grep -q "new_subnet_mask='255.255.255.0'" <<< "$out"
check "no default route offered" bash -c '! grep -q new_routers <<< "$1"' _ "$out"
check "no DNS server offered" bash -c '! grep -q new_domain_name_servers <<< "$1"' _ "$out"
pid=$(pgrep -x dnsmasq)
"$E" apply thunderbolt0
check "applied again: the same server keeps running" test "$(pgrep -x dnsmasq)" = "$pid"
link_cfg thunderbolt0 NAME=peer ADDRESS=10.255.0.1/24 DHCP=server LISTEN=no DHCP_START=10.255.0.50 DHCP_END=10.255.0.60
"$E" apply thunderbolt0
check "a new pool: started again with it" test "$(dst br-tb0 SPEC)" = "10.255.0.50 10.255.0.60 255.255.255.0"
check "a new process" sh -c '[ -n "$(pgrep -x dnsmasq)" ] && [ "$(pgrep -x dnsmasq)" != "$1" ]' _ "$pid"
check "only one" test "$(pgrep -cx dnsmasq)" -eq 1
pkill -x dnsmasq; sleep 0.5; "$E" apply thunderbolt0
check "it had stopped: started again" pgrep -x dnsmasq
check "and that is logged" grep -q "the DHCP server on br-tb0 had stopped; starting it again" "$TBB_LOG"
tb thunderbolt1; link_cfg thunderbolt1 NAME=two ADDRESS=10.255.0.1/24 DHCP=server LISTEN=no
"$E" apply
check "a second link on the same bridge can't use DHCP too" grep -q "thunderbolt1: only one link on a bridge can use DHCP, and thunderbolt0 already does on br-tb0" "$TBB_LOG"
check "still one server" test "$(pgrep -cx dnsmasq)" -eq 1
rm -f "$L/thunderbolt1.cfg"
link_cfg thunderbolt0 NAME=peer ENABLED=no ADDRESS=10.255.0.1/24 DHCP=server LISTEN=no; "$E" apply thunderbolt0
check "the link paused: the server stops" sh -c '! pgrep -x dnsmasq'
check "its state goes" test ! -e "$TBB_RUN_DIR/dhcp-br-tb0.state"
link_cfg thunderbolt0 NAME=peer ADDRESS=10.255.0.1/24 DHCP=server LISTEN=no; "$E" apply thunderbolt0
check "enabled again: it starts" pgrep -x dnsmasq
link_cfg thunderbolt0 NAME=peer ADDRESS=10.255.0.1/24 DHCP=server LISTEN=no DHCP_START=10.255.0.1 DHCP_END=10.255.0.9
check "a pool with the bridge's own address is refused" sh -c '! "$1" apply thunderbolt0' _ "$E"
check "and the server stops: no link asks for it" sh -c '! pgrep -x dnsmasq'
link_cfg thunderbolt0 NAME=peer ADDRESS=10.255.0.1/24 DHCP=server LISTEN=no; "$E" apply thunderbolt0
"$E" cleanup
check "cleanup stops it" sh -c '! pgrep -x dnsmasq'

echo "18. DHCP client: this server gets its address from the other end, and nothing else"
reset; tb thunderbolt0
link_cfg thunderbolt0 NAME=peer ADDRESS=10.255.0.1/24 DHCP=off
"$E" apply thunderbolt0
peer; ip addr add 10.77.0.1/24 dev vpeer
# The other end's server offers a default route and DNS too: the client must not take them.
dnsmasq --conf-file=/dev/null --port=0 --interface=vpeer --bind-dynamic --dhcp-range=10.77.0.50,10.77.0.60,12h \
  --dhcp-option=3,10.77.0.1 --dhcp-option=6,1.1.1.1 --dhcp-leasefile=/tmp/peer.leases --pid-file=/tmp/peer.pid
cp /etc/resolv.conf /tmp/resolv.before; routes=$(ip route | grep -c default)
link_cfg thunderbolt0 NAME=peer ADDRESS= DHCP=client
check "apply succeeds" "$E" apply thunderbolt0
check "the address set by hand before is gone" sh -c '! ip -4 -o addr show dev br-tb0 | grep -q 10.255.0.1/'
check "dhcpcd runs" pgrep -x dhcpcd
check "the bridge gets an address from the other end" wait_for 30 sh -c 'ip -4 -o addr show dev br-tb0 | grep -q "10.77.0.5[0-9]/24"'
check "no default route taken" test "$(ip route | grep -c default)" = "$routes"
check "resolv.conf untouched" cmp -s /etc/resolv.conf /tmp/resolv.before
check "logged" wait_for 5 grep -q "br-tb0 got 10.77.0.5[0-9]/24 from the other end (DHCP)" "$TBB_LOG"
check "Unraid's services reloaded: they listen on the bridge" test "$(calls)" -ge 2
n=$(calls); "$E" apply thunderbolt0
check "applied again: the same client" test "$(pgrep -cx dhcpcd)" -ge 1
check "no reload without a new address" test "$(calls)" -eq "$n"
link_cfg thunderbolt0 NAME=peer ADDRESS= DHCP=off; "$E" apply thunderbolt0
check "DHCP off: the client stops" wait_for 5 sh -c '! pgrep -x dhcpcd'
check "and gives the address back" sh -c '! ip -4 -o addr show dev br-tb0 | grep -q 10.77.0.'
kill "$(cat /tmp/peer.pid)" 2>/dev/null

echo "19. flow control: the driver's boot-time option"
reset; M=$TBB_MODPROBE; G=$TBB_CFG_DIR/thunderbolt-bridge.cfg; mkdir -p "$TBB_CFG_DIR"
"$E" flow-sync
check "leave (the default): no file written" test ! -e "$M"
echo 'FLOW_CONTROL="off"' > "$G"; "$E" flow-sync
check "off: e2e=0" test "$(grep -v '^#' "$M")" = "options thunderbolt_net e2e=0"
check "logged" grep -q "flow control will be off from the next boot" "$TBB_LOG"
n=$(grep -c "flow control will be" "$TBB_LOG"); "$E" flow-sync
check "no change: not written again" test "$(grep -c "flow control will be" "$TBB_LOG")" -eq "$n"
printf '# mine\noptions thunderbolt_net e2e=1 foo=2\noptions thunderbolt_net e2e=1\noptions other x=1\n' > "$M"
echo 'FLOW_CONTROL="on"' > "$G"; "$E" flow-sync
check "other options and lines kept, e2e only once" test "$(grep -v '^# thunderbolt-bridge' "$M")" = "$(printf '# mine\noptions thunderbolt_net foo=2\noptions other x=1\noptions thunderbolt_net e2e=1')"
echo 'FLOW_CONTROL="leave"' > "$G"; cp "$M" /tmp/tbb/m.before; "$E" flow-sync
check "leave: the file is left as it is" cmp -s "$M" /tmp/tbb/m.before
echo 'FLOW_CONTROL="sometimes"' > "$G"; "$E" flow-sync
check "a bad value: the default (leave) is used" cmp -s "$M" /tmp/tbb/m.before

echo "20. RPS: receive work spread over other CPUs, set again on every hotplug"
reset; tb thunderbolt0; q=/sys/class/net/thunderbolt0/queues/rx-0/rps_cpus
link_cfg thunderbolt0 NAME=peer BRIDGE=br-tb0 CREATE=yes ADDRESS=10.255.0.1/24 RPS=
"$E" apply thunderbolt0
check "empty: left off" test "$(tr -d '0,' < $q)" = ""
link_cfg thunderbolt0 NAME=peer BRIDGE=br-tb0 CREATE=yes ADDRESS=10.255.0.1/24 RPS=0
"$E" apply thunderbolt0
check "a CPU list: its mask" test "$(tr -d '0,' < $q)" = 1
check "logged" grep -q "receive work on CPUs 0" "$TBB_LOG"
ip link del thunderbolt0; tb thunderbolt0; "$E" hotplug thunderbolt0
check "a new interface gets it again" test "$(tr -d '0,' < $q)" = 1
check "masks for several groups" test "$("$E" mask 2,3,33)" = "00000002,0000000c"
# auto on a fake 4+4 hybrid CPU: P-cores 0-3 (2 threads each... here 0/1 and 2/3), E-cores 4-7; the Thunderbolt interrupt on CPU 0
C=/tmp/tbb/cpu; mkdir -p /tmp/tbb/irq/40 /tmp/tbb/irq/41
for n in 0 1 2 3 4 5 6 7; do mkdir -p $C/cpu$n/cpufreq $C/cpu$n/topology; echo 1 > $C/cpu$n/online
  if [ $n -lt 4 ]; then echo 4400000; else echo 3300000; fi > $C/cpu$n/cpufreq/cpuinfo_max_freq
  if [ $n -lt 4 ]; then echo "$((n / 2 * 2)),$((n / 2 * 2 + 1))"; else echo $n; fi > $C/cpu$n/topology/thread_siblings_list; done
printf '           CPU0  CPU1\n 40:  500000  0  IR-PCI-MSIX  thunderbolt\n 41:  0  0  IR-PCI-MSIX  thunderbolt\n 50:  9 9 x  eth0\n' > /tmp/tbb/interrupts
echo 0 > /tmp/tbb/irq/40/effective_affinity_list; echo 5 > /tmp/tbb/irq/41/effective_affinity_list
a() { TBB_SYSCPU=$C TBB_INTERRUPTS=/tmp/tbb/interrupts TBB_PROCIRQ=/tmp/tbb/irq "$E" auto-cpus; }
check "auto: the P-cores without the interrupt's core (and its sibling); an idle interrupt doesn't count" test "$(a)" = 2,3
echo 2 > /tmp/tbb/irq/40/effective_affinity_list; echo 0-3 > $C/cpu0/topology/thread_siblings_list; for n in 1 2 3; do echo 0-3 > $C/cpu$n/topology/thread_siblings_list; done
check "auto: the busy interrupt's core is every P-core: the other CPUs" test "$(a)" = 4,5,6,7
printf '           CPU0  CPU1\n 40:  500000  0  IR-PCI-MSIX  thunderbolt\n 41:  400000  0  IR-PCI-MSIX  thunderbolt\n 42:  10000  0  x  thunderbolt\n' > /tmp/tbb/interrupts
for n in 0 1 2 3; do echo "$((n / 2 * 2)),$((n / 2 * 2 + 1))" > $C/cpu$n/topology/thread_siblings_list; done
echo 0 > /tmp/tbb/irq/40/effective_affinity_list; echo 1 > /tmp/tbb/irq/41/effective_affinity_list; mkdir -p /tmp/tbb/irq/42; echo 2 > /tmp/tbb/irq/42/effective_affinity_list
check "auto: a nearly idle Thunderbolt interrupt doesn't count" test "$(a)" = 2,3
echo 2 > /tmp/tbb/irq/41/effective_affinity_list
check "auto: both busy interrupts' P-cores taken: the P-cores but the busiest's" test "$(a)" = 2,3
printf '           CPU0  CPU1\n 40:  2000  0  x  thunderbolt\n 41:  900  0  x  thunderbolt\n 42:  900  0  x  thunderbolt\n' > /tmp/tbb/interrupts
echo 0 > /tmp/tbb/irq/40/effective_affinity_list; echo 2 > /tmp/tbb/irq/41/effective_affinity_list
check "auto: no traffic yet (just booted): only the busiest interrupt's core is left out" test "$(a)" = 2,3
for n in 0 1 2 3; do echo 0-3 > $C/cpu$n/topology/thread_siblings_list; done
check "auto: no fast core free at all: the slower CPUs" test "$(a)" = 4,5,6,7
for n in 4 5 6 7; do echo 0 > $C/cpu$n/online; done
check "auto: nothing free: every CPU" test "$(a)" = 0,1,2,3
link_cfg thunderbolt0 NAME=peer BRIDGE=br-tb0 CREATE=yes ADDRESS=10.255.0.1/24 RPS=auto
check "auto applies" "$E" apply thunderbolt0
check "auto: something set" test -n "$(tr -d '0,' < $q)"
link_cfg thunderbolt0 NAME=peer BRIDGE=br-tb0 CREATE=yes ADDRESS=10.255.0.1/24 RPS=3-2
"$E" apply thunderbolt0
check "a bad list is refused" test "$(state thunderbolt0 RESULT)" = error

echo "21. the log: past its cap the oldest lines go, whole lines only"
reset; mkdir -p /tmp/tbb "$TBB_CFG_DIR"; for n in $(seq 100); do printf '2026-01-01 00:00:00 info  old line %03d padding padding\n' "$n"; done > "$TBB_LOG"
echo 'FLOW_CONTROL="off"' > "$TBB_CFG_DIR/thunderbolt-bridge.cfg"; TBB_LOG_MAX=2000 "$E" flow-sync
check "trimmed under the cap" test "$(stat -c %s "$TBB_LOG")" -le 2000
check "the newest line kept" grep -q "flow control will be off" "$TBB_LOG"
check "the oldest lines gone" sh -c "! grep -q 'old line 001' '$TBB_LOG'"
check "starts at a whole line" sh -c "head -1 '$TBB_LOG' | grep -q '^2026-01-01 00:00:00 info  old line'"

echo "22. remove-udev"
check "rule removed" sh -c "'$E' remove-udev; [ ! -e '$TBB_RULE' ]"

reset
echo "engine: $pass passed, $failed failed"
[ "$failed" -eq 0 ]
