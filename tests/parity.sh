#!/bin/bash
# The engine and the PHP backend must accept exactly the same values and describe a bad link the same way
# (docs: the Unraid plugin style guide, backend validation). Run inside the test container (tests/run.sh).
# shellcheck disable=SC2016  # single-quoted $... are meant literally (PHP code, hostile test values)
set -uo pipefail
D=/plugin/usr/local/emhttp/plugins/thunderbolt-bridge
E=$D/scripts/thunderbolt-bridge
pass=0 failed=0

php_valid() {   # php_valid KIND VALUE
  php -r 'require $argv[1]; $f = "valid_" . $argv[2]; exit($f($argv[3]) ? 0 : 1);' "$D/include/common.php" "$1" "$2" 2>/dev/null
}
same() {   # same KIND VALUE
  local e p
  "$E" validate "$1" "$2"; e=$?
  php_valid "$1" "$2"; p=$?
  if [ "$e" = "$p" ]; then pass=$((pass + 1)); else echo "  FAIL: $1 '$2': engine $e, PHP $p"; failed=$((failed + 1)); fi
}

for v in thunderbolt0 thunderbolt12 br-tb0 br.tb_0 a 0 abcdefghijklmno '' abcdefghijklmnop -br .br 'br tb' 'br/tb' 'br$' 'tb0
x' ; do same if "$v"; done
for v in '' 10.255.0.1/24 0.0.0.0/0 255.255.255.255/32 1.2.3.4/33 1.2.3/24 1.2.3.4 256.1.1.1/8 01.2.3.4/8 1.2.3.4/024 \
         ' 1.2.3.4/24' '1.2.3.4/24 ' 'a.b.c.d/1' '1.2.3.4/24
x'; do same addr "$v"; done
for v in '' peer 'peer-host' "the other end's box" 'x"y' 'a\b' 'a`b' 'a$b' ' lead' 'trail ' "$(printf 'tab\there')" \
         "$(printf '%081d' 0)" "$(printf '%080d' 0)" 'ünïcode'; do same name "$v"; done
for v in '' 576 575 1500 9000 65522 65523 0 01500 abc '1500 ' 100000; do same mtu "$v"; done
for v in yes no '' Yes YES 1 'yes ' maybe; do same yesno "$v"; done
for v in '' 10.255.0.2 0.0.0.0 255.255.255.255 10.255.0.2/24 1.2.3 256.1.1.1 01.2.3.4 ' 1.2.3.4' '1.2.3.4 ' a.b.c.d; do same ip "$v"; done
for v in off server client '' Server on dhcp 'off '; do same dhcp "$v"; done
for v in on off leave '' On 1 'on '; do same flow "$v"; done
for v in '' auto Auto 2 2,3 0,2-5 2-5,8 3-2 '2,' ',2' 2-3-4 a 2.3 ' 2' '2 ' 12345 'auto ' '2
x'; do same rps "$v"; done

# Both start a link from the same defaults.
export TBB_CFG_DIR=/tmp/parity
e=$("$E" defaults)
p=$(php -r 'require $argv[1]; foreach (link_defaults(DEFAULTS) as $k => $v) echo "$k=\"$v\"\n";' "$D/include/common.php")
if [ "$e" = "${p%$'\n'}" ]; then pass=$((pass + 1)); else echo "  FAIL: defaults differ: engine '$e', PHP '$p'"; failed=$((failed + 1)); fi

# The same bad plugin settings give the same message from both.
settings_case() {   # settings_case KEY=VALUE
  local f=$TBB_CFG_DIR/thunderbolt-bridge.cfg e p
  printf '%s="%s"\n' "${1%%=*}" "${1#*=}" > "$f"
  e=$("$E" check-settings)
  p=$(php -r 'require $argv[1]; echo settings_problem(read_conf($argv[2], DEFAULTS));' "$D/include/common.php" "$f")
  if [ "$e" = "$p" ]; then pass=$((pass + 1)); else echo "  FAIL: settings message for $1: engine '$e', PHP '$p'"; failed=$((failed + 1)); fi
}
mkdir -p "$TBB_CFG_DIR/links"
for kv in DEF_BRIDGE=br-tb0 'DEF_BRIDGE=a b' DEF_CREATE=maybe DEF_ADDRESS=1.2.3.4 DEF_FLUSH=1 DEF_TSO=auto DEF_MTU=10 DEF_LISTEN=maybe DEF_DHCP=on FLOW_CONTROL=maybe NOTIFY=some DASH_REFRESH=0 DASH_REFRESH=61 DASH_REFRESH=5 DASH_REFRESH=05 DASH_REFRESH=abc DASH_REFRESH= 'DASH_REFRESH=3 '; do
  settings_case "$kv"
done
rm -f "$TBB_CFG_DIR/thunderbolt-bridge.cfg"

# The same bad link gives the same message from both.
export TBB_CFG_DIR=/tmp/parity
mkdir -p $TBB_CFG_DIR/links
msg_case() {   # msg_case KEY=VALUE...: a link file for thunderbolt0 with defaults, then these
  local f=$TBB_CFG_DIR/links/thunderbolt0.cfg e p
  printf 'NAME="x"\nENABLED="yes"\nBRIDGE="br-tb0"\nCREATE="yes"\nADDRESS=""\nFLUSH="yes"\nTSO="off"\nMTU=""\nLISTEN="yes"\nDHCP="off"\nDHCP_START=""\nDHCP_END=""\n' > "$f"
  for kv in "$@"; do sed -i "s|^${kv%%=*}=.*|${kv%%=*}=\"${kv#*=}\"|" "$f"; done
  e=$("$E" check thunderbolt0)
  p=$(php -r 'require $argv[1]; $c = read_conf($argv[2], link_defaults(DEFAULTS)); echo link_problem("thunderbolt0", $c);' "$D/include/common.php" "$f")
  if [ "$e" = "$p" ]; then pass=$((pass + 1)); else echo "  FAIL: message for $*: engine '$e', PHP '$p'"; failed=$((failed + 1)); fi
}
msg_case
msg_case ENABLED=maybe
msg_case BRIDGE=thunderbolt0
msg_case 'BRIDGE=br tb'
msg_case CREATE=1
msg_case ADDRESS=10.0.0.1
msg_case TSO=auto
msg_case FLUSH=sometimes
msg_case MTU=70000
msg_case LISTEN=maybe
msg_case DHCP=on
msg_case DHCP=client
msg_case DHCP=client ADDRESS=10.255.0.1/24
msg_case DHCP=server
msg_case DHCP=server ADDRESS=10.255.0.1/24
msg_case DHCP=server ADDRESS=10.255.0.1/31
msg_case DHCP=server ADDRESS=10.255.0.1/30
msg_case DHCP=server ADDRESS=10.255.0.1/24 DHCP_START=10.255.0.300
msg_case DHCP=server ADDRESS=10.255.0.1/24 DHCP_END=10.255.0
msg_case DHCP=server ADDRESS=10.255.0.1/24 DHCP_START=10.255.0.10
msg_case DHCP=server ADDRESS=10.255.0.1/24 DHCP_START=10.255.0.10 DHCP_END=10.255.0.20
msg_case DHCP=server ADDRESS=10.255.0.1/24 DHCP_START=10.255.1.10 DHCP_END=10.255.0.20
msg_case DHCP=server ADDRESS=10.255.0.1/24 DHCP_START=10.255.0.10 DHCP_END=10.255.0.255
msg_case DHCP=server ADDRESS=10.255.0.1/24 DHCP_START=10.255.0.0 DHCP_END=10.255.0.20
msg_case DHCP=server ADDRESS=10.255.0.1/24 DHCP_START=10.255.0.30 DHCP_END=10.255.0.20
msg_case DHCP=server ADDRESS=10.255.0.50/24 DHCP_START=10.255.0.30 DHCP_END=10.255.0.60
msg_case DHCP=server ADDRESS=172.16.200.9/12 DHCP_START=172.31.255.254 DHCP_END=172.31.255.254
msg_case DHCP=server ADDRESS=192.168.7.200/16 DHCP_START=192.168.0.1 DHCP_END=192.169.0.1
msg_case DHCP=off DHCP_START=nonsense
# The pool a server gets when it is left empty is the same in both.
pool_case() {   # pool_case ADDRESS EXPECTED
  local e p
  e=$("$E" pool "$1")
  p=$(php -r 'require $argv[1]; $c = ["ADDRESS" => $argv[2], "DHCP_START" => "", "DHCP_END" => ""]; [$a, $b] = dhcp_pool($c); echo "$a $b";' "$D/include/common.php" "$1")
  if [ "${e% *}" = "$p" ] && [ "${e% *}" = "$2" ]; then pass=$((pass + 1)); else echo "  FAIL: pool for $1: engine '${e% *}', PHP '$p', expected '$2'"; failed=$((failed + 1)); fi
}
pool_case 10.255.0.1/24 '10.255.0.2 10.255.0.254'
pool_case 10.255.0.254/24 '10.255.0.1 10.255.0.253'
pool_case 10.255.0.100/24 '10.255.0.101 10.255.0.254'
pool_case 10.255.0.200/24 '10.255.0.1 10.255.0.199'
pool_case 10.255.0.1/30 '10.255.0.2 10.255.0.2'
pool_case 192.168.0.1/16 '192.168.0.2 192.168.255.254'
pool_case 10.0.0.1/8 '10.0.0.2 10.255.255.254'
msg_case 'NAME=a`b'

if php -l "$D/include/common.php" >/dev/null && php -l "$D/include/exec.php" >/dev/null; then pass=$((pass + 1)); else echo "  FAIL: php -l"; failed=$((failed + 1)); fi
echo "parity: $pass passed, $failed failed"
[ "$failed" -eq 0 ]
