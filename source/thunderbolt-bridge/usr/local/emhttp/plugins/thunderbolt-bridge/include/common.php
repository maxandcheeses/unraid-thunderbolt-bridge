<?php
/* Shared by the plugin's PHP: paths, defaults, the config reader and writer, validators and live link facts.
 * Sends no output. The validators must match scripts/thunderbolt-bridge exactly (tests/parity.sh). */

const PLUGIN   = 'thunderbolt-bridge';
const CFG_DIR  = '/boot/config/plugins/' . PLUGIN;          // the flash drive: survives reboots, keep writes rare
const LINK_DIR = CFG_DIR . '/links';                        // one file per link: <interface>.cfg
const CFG_FILE = CFG_DIR . '/' . PLUGIN . '.cfg';            // the plugin's own settings
const SCRIPT   = '/usr/local/emhttp/plugins/' . PLUGIN . '/scripts/' . PLUGIN;
const RUN_DIR  = '/var/run/' . PLUGIN;                       // RAM: what the last apply did, per link
const LOG      = '/var/log/' . PLUGIN . '.log';              // RAM too: cleared on reboot
const SYSNET   = '/sys/class/net';
const EXTRA_FILE  = '/boot/config/network-extra.cfg';        // Interface Extra: what Unraid's services listen on
const LISTEN_FILE = CFG_DIR . '/listen.added';               // the bridges this plugin added there
const MODPROBE_FILE = '/boot/config/modprobe.d/thunderbolt_net.conf';   // the driver's options at boot

/* The plugin's own settings: what new links start from, the log, notifications. The defaults here and in the
 * engine must match (tests/parity.sh). */
const DEFAULTS = [
    'DEF_BRIDGE'  => 'br-tb0',
    'DEF_CREATE'  => 'yes',
    'DEF_ADDRESS' => '10.255.0.1/24',
    'DEF_FLUSH'   => 'yes',
    'DEF_TSO'     => 'off',
    'DEF_MTU'     => '',
    'DEF_LISTEN'  => 'yes',
    'DEF_DHCP'    => 'off',
    'DEF_RPS'     => '',
    'NOTIFY'      => 'errors',   // no | errors | all: Unraid notifications
    'FLOW_CONTROL' => 'leave',   // on | off | leave: the driver's e2e option, from the next boot
    'DASH_REFRESH' => '3',       // seconds between updates of the Dashboard tile, 1 to 60
];

/* One file per link. The ID is the Thunderbolt interface's name (thunderbolt0) and never changes. Keys a link file
 * leaves out come from the DEF_* settings (link_defaults()). */
const LINK_DEFAULTS = [
    'NAME'    => '',         // what people call the link, usually the machine at the other end
    'ENABLED' => 'yes',
    'BRIDGE'  => '',         // the bridge it joins
    'CREATE'  => '',         // yes: create the bridge when it is missing
    'ADDRESS' => '',         // this server's IPv4 address on the bridge, with prefix; '' = leave its addresses alone
    'FLUSH'   => '',         // yes: remove the Thunderbolt interface's own IPv4 addresses
    'TSO'     => '',         // off | on | leave
    'MTU'     => '',         // '' = leave as the driver sets it
    'LISTEN'  => '',         // yes: Unraid's services listen on the bridge (Interface Extra, include_interfaces)
    'DHCP'    => '',         // off | server (addresses for the other end) | client (this server's address from it)
    'DHCP_START' => '',      // the server's pool; both empty = the bridge's whole network but its own address
    'DHCP_END'   => '',
    'RPS'     => '',         // '' = leave off | auto | a CPU list (2,3): the CPUs that do the receive work
];
const STATE_KEYS = ['TIME' => '', 'RESULT' => '', 'MESSAGE' => '', 'ADDRESS' => '', 'BRIDGE' => ''];

/* KEY="value" lines, parsed as data: never include, source or eval a config file. Unknown keys are ignored. */
function read_conf($file, $defaults) {
    $c = $defaults;
    foreach (@file($file, FILE_IGNORE_NEW_LINES) ?: [] as $line) {
        if (!preg_match('/^\s*([A-Z_]+)="(.*)"\s*$/', $line, $m) || !array_key_exists($m[1], $defaults)) continue;
        $c[$m[1]] = $m[2];
    }
    return $c;
}

/* Written whole, to a temporary file then renamed. Values may not hold a quote or a line break. */
function write_conf($file, $c, $defaults) {
    @mkdir(dirname($file), 0755, true);
    $out = '';
    foreach ($defaults as $k => $_) {
        $v = (string)($c[$k] ?? $defaults[$k]);
        if (preg_match('/["\n\r]/', $v)) fail("Invalid character in $k");
        $out .= $k . '="' . $v . "\"\n";
    }
    $tmp = $file . '.tmp';
    if (file_put_contents($tmp, $out) === false || !rename($tmp, $file)) fail('Could not write ' . $file, 500);
}

function fail($msg, $code = 400) {
    http_response_code($code);
    header('Content-Type: application/json');
    echo json_encode(['error' => $msg]);
    exit;
}

function script($args) {
    exec(escapeshellarg(SCRIPT) . ' ' . implode(' ', array_map('escapeshellarg', $args)) . ' 2>&1', $out, $rc);
    return ['ok' => $rc === 0, 'output' => implode("\n", $out)];
}

/* ---------------------------------------------------------------- validators (same as the engine) */
const RE_IF    = '/^[A-Za-z0-9_][A-Za-z0-9_.-]{0,14}$/D';
const RE_OCTET = '(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])';
const RE_IP    = '/^(' . RE_OCTET . '\.){3}' . RE_OCTET . '$/D';
const RE_ADDR  = '/^(' . RE_OCTET . '\.){3}' . RE_OCTET . '\/([0-9]|[12][0-9]|3[0-2])$/D';
const MTU_MIN  = 576;
const MTU_MAX  = 65522;   // thunderbolt-net's largest MTU

function valid_if($s) { return is_string($s) && preg_match(RE_IF, $s) === 1; }
function valid_addr($s) { return $s === '' || (is_string($s) && preg_match(RE_ADDR, $s) === 1); }
function valid_ip($s) { return $s === '' || (is_string($s) && preg_match(RE_IP, $s) === 1); }   // without a prefix, or empty
function valid_flow($s) { return in_array($s, ['on', 'off', 'leave'], true); }
/* RPS: empty, auto, or a CPU list such as 2,3 or 0,2-5, each range low to high. */
function valid_rps($s) {
    if ($s === '' || $s === 'auto') return true;
    if (!preg_match('/^\d{1,4}(-\d{1,4})?(,\d{1,4}(-\d{1,4})?)*$/D', $s)) return false;
    foreach (explode(',', $s) as $p) { $r = explode('-', $p); if ((int)$r[0] > (int)end($r)) return false; }
    return true;
}
/* The CPUs an rps_cpus mask names ("0000000c" or "00000000,0000000c") as a list: "2,3"; '' for none. */
function mask_cpus($mask) {
    $out = []; $groups = array_reverse(explode(',', trim($mask)));
    foreach ($groups as $g => $hex) {
        $v = hexdec($hex);
        for ($i = 0; $i < 32; $i++) if ($v & (1 << $i)) $out[] = $g * 32 + $i;
    }
    return implode(',', $out);
}
function valid_refresh($s) { return is_string($s) && preg_match('/^[0-9]{1,2}$/D', $s) && (int)$s >= 1 && (int)$s <= 60; }
function valid_dhcp($s) { return in_array($s, ['off', 'server', 'client'], true); }
function valid_name($s) {
    return is_string($s) && strlen($s) <= 80 && $s === trim($s, " \t") && !preg_match('/[\x00-\x1f\x7f"\\\\`$]/', $s);
}
function valid_mtu($s) {
    return $s === '' || (is_string($s) && preg_match('/^[0-9]{1,5}$/D', $s) && (int)$s >= MTU_MIN && (int)$s <= MTU_MAX);
}

/* What is wrong with a link's settings, as a sentence ('' = nothing). Same wording as problem() in the engine. */

/* What is wrong with the plugin's settings ('' = nothing). Same wording as gproblem() in the engine. */
function settings_problem($g) {
    if (!valid_if($g['DEF_BRIDGE'])) return "Invalid default bridge '{$g['DEF_BRIDGE']}'";
    if (!in_array($g['DEF_CREATE'], ['yes', 'no'], true)) return 'Invalid default create bridge value';
    if (!valid_addr($g['DEF_ADDRESS'])) return "Invalid default bridge address '{$g['DEF_ADDRESS']}': use an IPv4 address with its prefix, e.g. 10.255.0.1/24";
    if (!in_array($g['DEF_FLUSH'], ['yes', 'no'], true)) return 'Invalid default remove addresses value';
    if (!in_array($g['DEF_TSO'], ['off', 'on', 'leave'], true)) return 'Invalid default TSO value';
    if (!valid_mtu($g['DEF_MTU'])) return "Invalid default MTU '{$g['DEF_MTU']}': leave it empty, or use " . MTU_MIN . ' to ' . MTU_MAX;
    if (!in_array($g['DEF_LISTEN'], ['yes', 'no'], true)) return 'Invalid default Unraid services value';
    if (!valid_dhcp($g['DEF_DHCP'])) return 'Invalid default DHCP value';
    if (!valid_rps($g['DEF_RPS'])) return "Invalid default RPS value '{$g['DEF_RPS']}': leave it empty, use auto, or a CPU list such as 2,3 or 2-5";
    if (!in_array($g['NOTIFY'], ['no', 'errors', 'all'], true)) return 'Invalid notifications value';
    if (!valid_flow($g['FLOW_CONTROL'])) return 'Invalid flow control value';
    if (!valid_refresh($g['DASH_REFRESH'])) return "Invalid dashboard refresh '{$g['DASH_REFRESH']}': use 1 to 60 seconds";
    return '';
}

/* The plugin's settings; a bad saved file gives the defaults, as in the engine. */
function read_settings() {
    $g = read_conf(CFG_FILE, DEFAULTS);
    return settings_problem($g) === '' ? $g : DEFAULTS;
}

/* What a link starts from: LINK_DEFAULTS with the DEF_* settings filled in. */
function link_defaults($g = null) {
    $g = $g ?? read_settings();
    $d = LINK_DEFAULTS;
    foreach (['BRIDGE', 'CREATE', 'ADDRESS', 'FLUSH', 'TSO', 'MTU', 'LISTEN', 'DHCP', 'RPS'] as $k) $d[$k] = $g["DEF_$k"];
    return $d;
}
function read_link($id) { return read_conf(LINK_DIR . "/$id.cfg", link_defaults()); }

function link_problem($if, $c) {
    if (!valid_if($if)) return "Invalid interface name '$if'";
    if (!valid_name($c['NAME'])) return 'Invalid description: up to 80 characters, without quotes, \\, ` or $';
    if (!in_array($c['ENABLED'], ['yes', 'no'], true)) return 'Invalid enabled value';
    if (!valid_if($c['BRIDGE'])) return "Invalid bridge name '{$c['BRIDGE']}'";
    if ($c['BRIDGE'] === $if) return 'The bridge must be a different interface from the Thunderbolt one';
    if (!in_array($c['CREATE'], ['yes', 'no'], true)) return 'Invalid create bridge value';
    if (!valid_addr($c['ADDRESS'])) return "Invalid bridge address '{$c['ADDRESS']}': use an IPv4 address with its prefix, e.g. 10.255.0.1/24";
    if (!in_array($c['FLUSH'], ['yes', 'no'], true)) return 'Invalid remove addresses value';
    if (!in_array($c['TSO'], ['off', 'on', 'leave'], true)) return 'Invalid TSO value';
    if (!valid_mtu($c['MTU'])) return "Invalid MTU '{$c['MTU']}': leave it empty, or use " . MTU_MIN . ' to ' . MTU_MAX;
    if (!in_array($c['LISTEN'], ['yes', 'no'], true)) return 'Invalid Unraid services value';
    if (!valid_rps($c['RPS'])) return "Invalid RPS value '{$c['RPS']}': leave it empty, use auto, or a CPU list such as 2,3 or 2-5";
    if (!valid_dhcp($c['DHCP'])) return 'Invalid DHCP value';
    if (!valid_ip($c['DHCP_START'])) return "Invalid DHCP pool start '{$c['DHCP_START']}': use an IPv4 address without a prefix, e.g. 10.255.0.2";
    if (!valid_ip($c['DHCP_END'])) return "Invalid DHCP pool end '{$c['DHCP_END']}': use an IPv4 address without a prefix, e.g. 10.255.0.254";
    return dhcp_problem($c);
}

/* IPv4 sums for the DHCP pool: the address as a number, its mask, and the first and last addresses a machine can
 * have on its network. Same as net_of in the engine. */
function net_of($addr) {
    [$ip, $p] = explode('/', $addr);
    $host = ip2long($ip);
    $mask = $p == 0 ? 0 : (0xFFFFFFFF << (32 - (int)$p)) & 0xFFFFFFFF;
    $net = $host & $mask;
    return ['host' => $host, 'mask' => $mask, 'first' => $net + 1, 'last' => ($net | (~$mask & 0xFFFFFFFF)) - 1, 'prefix' => (int)$p];
}
/* What is wrong with a link's DHCP settings ('' = nothing). Same wording as dhcp_problem in the engine. */
function dhcp_problem($c) {
    if ($c['DHCP'] === 'client')
        return $c['ADDRESS'] === '' ? '' : 'With the DHCP client, leave the bridge address empty: the address comes from the other end';
    if ($c['DHCP'] !== 'server') return '';
    if ($c['ADDRESS'] === '') return 'A DHCP server needs a bridge address: it answers from that address';
    $n = net_of($c['ADDRESS']);
    if ($n['prefix'] > 30) return 'A DHCP server needs room to hand out addresses: use a bridge address with a prefix of /30 or shorter';
    if ($c['DHCP_START'] === '' && $c['DHCP_END'] === '') return '';
    if ($c['DHCP_START'] === '' || $c['DHCP_END'] === '') return 'Set both ends of the DHCP pool, or leave both empty for the whole network';
    $s = ip2long($c['DHCP_START']); $e = ip2long($c['DHCP_END']);
    $net = long2ip($n['first'] - 1) . '/' . $n['prefix'];
    if ($s < $n['first'] || $s > $n['last']) return "The DHCP pool start {$c['DHCP_START']} is not in the bridge's network $net";
    if ($e < $n['first'] || $e > $n['last']) return "The DHCP pool end {$c['DHCP_END']} is not in the bridge's network $net";
    if ($s > $e) return 'The DHCP pool start must not come after its end';
    if ($n['host'] >= $s && $n['host'] <= $e) return 'The DHCP pool must not include the bridge address ' . explode('/', $c['ADDRESS'])[0];
    return '';
}
/* A DHCP server's pool [start, end]: the saved one, else the bridge's network on the larger side of its own address.
 * Same as pool_of in the engine. */
function dhcp_pool($c) {
    $n = net_of($c['ADDRESS']);
    if ($c['DHCP_START'] !== '') return [$c['DHCP_START'], $c['DHCP_END']];
    return $n['host'] - $n['first'] > $n['last'] - $n['host']
        ? [long2ip($n['first']), long2ip($n['host'] - 1)] : [long2ip($n['host'] + 1), long2ip($n['last'])];
}

/* The DHCP running on a bridge, from what the engine started: mode, whether it still runs, and for a server its
 * pool and leases (the machines it gave an address, from dnsmasq's lease file). */
function dhcp_live($br, $c) {
    $st = read_conf(RUN_DIR . "/dhcp-$br.state", ['MODE' => '', 'SPEC' => '', 'PIDFILE' => '']);
    $pid = trim((string)@file_get_contents($st['PIDFILE'] !== '' ? $st['PIDFILE'] : '/nonexistent'));
    $running = $st['MODE'] !== '' && ctype_digit($pid)
        && sys_read("/proc/$pid/comm") === ($st['MODE'] === 'server' ? 'dnsmasq' : 'dhcpcd');
    $out = ['mode' => $st['MODE'], 'running' => $running];
    if ($c['DHCP'] === 'server' && dhcp_problem($c) === '' && $c['ADDRESS'] !== '') $out['pool'] = dhcp_pool($c);
    if ($st['MODE'] === 'server') {
        $out['leases'] = [];
        foreach (@file(RUN_DIR . "/dhcp-$br.leases", FILE_IGNORE_NEW_LINES) ?: [] as $line) {
            $f = preg_split('/\s+/', trim($line));
            if (count($f) >= 4 && valid_ip($f[2]) && $f[2] !== '')
                $out['leases'][] = ['until' => (int)$f[0], 'mac' => $f[1], 'ip' => $f[2], 'name' => $f[3] === '*' ? '' : $f[3]];
        }
    }
    return $out;
}
function valid_yesno($s) { return $s === 'yes' || $s === 'no'; }

/* ---------------------------------------------------------------- live facts, read from sysfs */
function sys_read($path) { $v = @file_get_contents($path); return $v === false ? '' : trim($v); }
function if_exists($if) { return valid_if($if) && file_exists(SYSNET . "/$if"); }
function if_is_bridge($if) { return valid_if($if) && is_dir(SYSNET . "/$if/bridge"); }
function if_master($if) { $m = @readlink(SYSNET . "/$if/master"); return $m === false ? '' : basename($m); }
function if_is_thunderbolt($if) { $d = @readlink(SYSNET . "/$if/device/driver"); return $d !== false && basename($d) === 'thunderbolt-net'; }

function tb_interfaces() {
    $out = [];
    foreach (glob(SYSNET . '/*') ?: [] as $d) { $n = basename($d); if (valid_if($n) && if_is_thunderbolt($n)) $out[] = $n; }
    sort($out);
    return $out;
}

/* Bridges to offer, leaving out Docker's (docker0, br-<id>), libvirt's NAT bridge and per-VM ones. */
function bridges() {
    $out = [];
    foreach (glob(SYSNET . '/*/bridge', GLOB_ONLYDIR) ?: [] as $d) {
        $n = basename(dirname($d));
        if (!valid_if($n) || $n === 'docker0' || preg_match('/^(br-[0-9a-f]{12}|virbr\d+)$/D', $n)) continue;
        $out[] = $n;
    }
    sort($out);
    return $out;
}

function ipv4_addrs($if) {
    if (!if_exists($if)) return [];
    exec('ip -4 -o addr show dev ' . escapeshellarg($if) . ' 2>/dev/null', $lines);
    $out = [];
    foreach ($lines as $l) if (preg_match('/\sinet\s+(\S+)/', $l, $m)) $out[] = $m[1];
    return $out;
}

/* The machine at the other end, from the Thunderbolt XDomain device the network interface hangs off: the trained
 * speed and lanes each way, and the security level of the Thunderbolt domain it is on. */
function tb_peer($if) {
    $svc = @realpath(SYSNET . "/$if/device");
    if ($svc === false) return null;
    $xd = dirname($svc);
    $name = sys_read("$xd/device_name");
    if ($name === '') return null;
    $domain = preg_match('#/(domain\d+)/#', $xd, $m) ? $m[1] : '';
    return [
        'name'     => $name,
        'vendor'   => sys_read("$xd/vendor_name"),
        'speed'    => sys_read("$xd/rx_speed"),
        'lanes'    => sys_read("$xd/rx_lanes"),
        'tx_speed' => sys_read("$xd/tx_speed"),
        'tx_lanes' => sys_read("$xd/tx_lanes"),
        'security' => $domain !== '' ? sys_read("/sys/bus/thunderbolt/devices/$domain/security") : '',
    ];
}

/* The thunderbolt_net driver's end-to-end flow control (one setting for every link): 'on', 'off' or '' when the
 * driver isn't loaded. */
function tb_flow_control() {
    $v = sys_read('/sys/module/thunderbolt_net/parameters/e2e');
    return $v === '' ? '' : (in_array($v, ['Y', '1'], true) ? 'on' : 'off');
}

/* Thunderbolt devices plugged in and waiting for approval: with the controller's security level at user or secure,
 * a device's PCIe connection (a dock, drive enclosure, eGPU...) waits until someone approves it. The plugin only
 * reports them: approving gives the device direct memory access, so that stays a deliberate step. The machine at the
 * other end of a network link is an XDomain, not a device: it needs no approval and is never listed. */
function tb_waiting_devices() {
    $base = getenv('TBB_TB_DEVICES') ?: '/sys/bus/thunderbolt/devices';
    $out = [];
    foreach (glob("$base/*", GLOB_ONLYDIR) ?: [] as $d) {
        if (!preg_match('/^DEVTYPE=thunderbolt_device$/m', (string)@file_get_contents("$d/uevent"))) continue;
        if (sys_read("$d/authorized") !== '0') continue;
        $id = basename($d);
        $domain = preg_match('/^(\d+)-/', $id, $m) ? "domain{$m[1]}" : '';
        $out[] = ['id' => $id, 'name' => sys_read("$d/device_name"), 'vendor' => sys_read("$d/vendor_name"),
                  'security' => $domain !== '' ? sys_read("$base/$domain/security") : ''];
    }
    return $out;
}

/* Flow control from the next boot, from the driver's options: 'on', 'off', or 'default' (no e2e option: the
 * driver's default, on). The last e2e given wins, as with modprobe. */
function tb_flow_control_boot() {
    $v = 'default';
    foreach (@file(MODPROBE_FILE, FILE_IGNORE_NEW_LINES) ?: [] as $line)
        if (preg_match('/^\s*options\s+thunderbolt_net\s/', $line) && preg_match_all('/(?:^|\s)e2e=(\S*)/', $line, $m))
            $v = in_array(strtolower(end($m[1])), ['1', 'y', 'yes', 'on', 'true'], true) ? 'on' : 'off';
    return $v;
}

/* The interface's counters since it last appeared (the driver creates a new interface, with new counters, every
 * time the link comes up). Receive errors are split as the driver counts them: crc = frames the controller flagged
 * as corrupt, missed = frames of a packet that never arrived (after a corrupt one, or when the receive ring ran
 * out). */
const STAT_KEYS = ['rx_bytes', 'tx_bytes', 'rx_packets', 'tx_packets', 'rx_errors', 'rx_crc_errors', 'rx_missed_errors',
                   'rx_length_errors', 'rx_over_errors', 'rx_dropped', 'tx_errors', 'tx_dropped'];
function if_stats($if) {
    $out = [];
    foreach (STAT_KEYS as $k) $out[$k] = (int)sys_read(SYSNET . "/$if/statistics/$k");
    return $out;
}

/* Reset counters. The kernel's can't be zeroed, so a reset saves them as a baseline (RUN_DIR/<if>.counters, in RAM)
 * and the page and the Dashboard show the difference. The baseline belongs to one interface: the driver makes a new
 * one (new ifindex, counters from 0) every time the link comes up, and then the baseline no longer applies. */
function counters_file($if) { return RUN_DIR . "/$if.counters"; }
function counters_baseline($if) {
    $keys = array_fill_keys(array_merge(['IFINDEX', 'TIME'], STAT_KEYS), '');
    $b = read_conf(counters_file($if), array_change_key_case($keys, CASE_UPPER));
    if ($b['IFINDEX'] === '' || $b['IFINDEX'] !== sys_read(SYSNET . "/$if/ifindex")) return null;
    return $b;
}
/* The counters since the last reset, or since the link came up: [stats, the reset's Unix time or 0]. */
function if_stats_since($if) {
    $s = if_stats($if);
    $b = counters_baseline($if);
    if ($b === null) return [$s, 0];
    foreach (STAT_KEYS as $k) if ($s[$k] < (int)$b[strtoupper($k)]) return [$s, 0];   // a counter went back: not this baseline
    foreach (STAT_KEYS as $k) $s[$k] -= (int)$b[strtoupper($k)];
    return [$s, (int)$b['TIME']];
}
function reset_counters($if) {
    if (!if_exists($if)) return false;
    $c = ['IFINDEX' => sys_read(SYSNET . "/$if/ifindex"), 'TIME' => (string)time()];
    foreach (if_stats($if) as $k => $v) $c[strtoupper($k)] = (string)$v;
    @mkdir(RUN_DIR, 0755, true);
    write_conf(counters_file($if), $c, array_fill_keys(array_keys($c), ''));
    return true;
}

/* Whether Unraid's services listen on a bridge: in Interface Extra's include list, its exclude list, and whether
 * this plugin added it there. */
function extra_words($key) {
    foreach (@file(EXTRA_FILE, FILE_IGNORE_NEW_LINES) ?: [] as $line)
        if (preg_match('/^' . $key . '="(.*)"\s*$/', $line, $m)) $words = preg_split('/\s+/', trim($m[1]), -1, PREG_SPLIT_NO_EMPTY);
    return $words ?? [];
}
function listen_state($br) {
    return [
        'included' => in_array($br, extra_words('include_interfaces'), true),
        'excluded' => in_array($br, extra_words('exclude_interfaces'), true),
        'ours'     => in_array($br, @file(LISTEN_FILE, FILE_IGNORE_NEW_LINES) ?: [], true),
    ];
}

function link_live($if, $c) {
    $present = if_exists($if);
    $br = $c['BRIDGE'];
    $since = $present ? if_stats_since($if) : [null, 0];
    return [
        'present'     => $present,
        'operstate'   => $present ? sys_read(SYSNET . "/$if/operstate") : '',
        'mac'         => $present ? sys_read(SYSNET . "/$if/address") : '',
        'mtu'         => $present ? sys_read(SYSNET . "/$if/mtu") : '',
        'rps'         => $present ? mask_cpus(sys_read(SYSNET . "/$if/queues/rx-0/rps_cpus")) : '',
        'master'      => $present ? if_master($if) : '',
        'stray_addrs' => $present ? ipv4_addrs($if) : [],
        'peer'        => $present ? tb_peer($if) : null,
        'bridge_exists' => if_exists($br) && if_is_bridge($br),
        'bridge_addrs'  => if_exists($br) ? ipv4_addrs($br) : [],
        'stats'       => $since[0],   // since the last reset, or since the link came up
        'stats_reset' => $since[1],   // the reset's Unix time; 0 = no reset since it came up
        'listen'      => listen_state($br),
        'dhcp'        => valid_if($br) ? dhcp_live($br, $c) : ['mode' => '', 'running' => false],
        'last'        => read_conf(RUN_DIR . "/$if.state", STATE_KEYS),
    ];
}

/* What needs attention right now, as a sentence for the card ('' = nothing). */
function link_trouble($if, $c, $live) {
    if ($c['ENABLED'] !== 'yes') return '';
    if (($live['last']['RESULT'] ?? '') === 'error') return $live['last']['MESSAGE'];
    if (!$live['bridge_exists']) return $c['CREATE'] === 'yes'
        ? "Bridge {$c['BRIDGE']} is missing. Apply now creates it"
        : "Bridge {$c['BRIDGE']} is missing. Create it in Settings, Network Settings, or set Create the bridge to Yes";
    if ($live['present'] && $live['master'] !== $c['BRIDGE']) return "$if is connected but not in {$c['BRIDGE']}. Apply now puts it back";
    if ($live['present'] && $live['stray_addrs'] && $c['FLUSH'] === 'yes') return "$if has its own address (" . implode(', ', $live['stray_addrs']) . "), so replies can leave the wrong way. Apply now removes it";
    if ($c['ADDRESS'] !== '' && !in_array($c['ADDRESS'], $live['bridge_addrs'], true)) return "{$c['BRIDGE']} does not have {$c['ADDRESS']}. Apply now sets it";
    if ($c['DHCP'] === 'server' || $c['DHCP'] === 'client') {
        $what = $c['DHCP'] === 'server' ? 'DHCP server' : 'DHCP client';
        if (!$live['dhcp']['running'] && $live['dhcp']['mode'] === '') return "The $what on {$c['BRIDGE']} is not running. Apply now starts it";
        if (!$live['dhcp']['running']) return "The $what on {$c['BRIDGE']} stopped. Apply now starts it again; the log may say why";
    }
    if ($c['LISTEN'] === 'yes' && $live['listen']['excluded']) return "Unraid services are told not to listen on {$c['BRIDGE']}: it is in the exclude list in Settings, Network Settings, Interface Extra. Remove it there, or set Unraid services to leave it alone";
    if ($c['LISTEN'] === 'yes' && !$live['listen']['included']) return "Unraid services don't listen on {$c['BRIDGE']} yet. Apply now adds it in Interface Extra";
    return '';
}

function link_ids() {
    $ids = array_map(function ($f) { return basename($f, '.cfg'); }, glob(LINK_DIR . '/*.cfg') ?: []);
    $ids = array_values(array_filter($ids, 'valid_if'));
    sort($ids);
    return $ids;
}

/* Another plugin that also manages Thunderbolt links: the two would undo each other's work. */
function conflicts() {
    $out = [];
    if (is_file('/var/log/plugins/thunderboltnet.plg') || is_dir('/usr/local/emhttp/plugins/ThunderboltNet')) $out[] = 'Thunderbolt Net';
    return $out;
}
