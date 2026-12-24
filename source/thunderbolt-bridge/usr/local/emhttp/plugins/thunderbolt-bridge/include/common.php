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

/* The plugin's own settings: what new links start from, the log, notifications. The defaults here and in the
 * engine must match (tests/parity.sh). */
const DEFAULTS = [
    'DEF_BRIDGE'  => 'br-tb0',
    'DEF_CREATE'  => 'yes',
    'DEF_ADDRESS' => '10.255.0.1/24',
    'DEF_FLUSH'   => 'yes',
    'DEF_TSO'     => 'off',
    'DEF_MTU'     => '',
    'LOG_LINES'   => '1000',     // lines kept in the log
    'NOTIFY'      => 'errors',   // no | errors | all: Unraid notifications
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
const RE_ADDR  = '/^(' . RE_OCTET . '\.){3}' . RE_OCTET . '\/([0-9]|[12][0-9]|3[0-2])$/D';
const MTU_MIN  = 576;
const MTU_MAX  = 65522;   // thunderbolt-net's largest MTU

function valid_if($s) { return is_string($s) && preg_match(RE_IF, $s) === 1; }
function valid_addr($s) { return $s === '' || (is_string($s) && preg_match(RE_ADDR, $s) === 1); }
function valid_name($s) {
    return is_string($s) && strlen($s) <= 80 && $s === trim($s, " \t") && !preg_match('/[\x00-\x1f\x7f"\\\\`$]/', $s);
}
function valid_mtu($s) {
    return $s === '' || (is_string($s) && preg_match('/^[0-9]{1,5}$/D', $s) && (int)$s >= MTU_MIN && (int)$s <= MTU_MAX);
}

/* What is wrong with a link's settings, as a sentence ('' = nothing). Same wording as problem() in the engine. */
function valid_lines($s) { return is_string($s) && preg_match('/^[0-9]{1,6}$/D', $s) && (int)$s >= LOG_MIN && (int)$s <= LOG_MAX; }
const LOG_MIN = 100;
const LOG_MAX = 100000;

/* What is wrong with the plugin's settings ('' = nothing). Same wording as gproblem() in the engine. */
function settings_problem($g) {
    if (!valid_if($g['DEF_BRIDGE'])) return "Invalid default bridge '{$g['DEF_BRIDGE']}'";
    if (!in_array($g['DEF_CREATE'], ['yes', 'no'], true)) return 'Invalid default create bridge value';
    if (!valid_addr($g['DEF_ADDRESS'])) return "Invalid default bridge address '{$g['DEF_ADDRESS']}': use an IPv4 address with its prefix, e.g. 10.255.0.1/24";
    if (!in_array($g['DEF_FLUSH'], ['yes', 'no'], true)) return 'Invalid default remove addresses value';
    if (!in_array($g['DEF_TSO'], ['off', 'on', 'leave'], true)) return 'Invalid default TSO value';
    if (!valid_mtu($g['DEF_MTU'])) return "Invalid default MTU '{$g['DEF_MTU']}': leave it empty, or use " . MTU_MIN . ' to ' . MTU_MAX;
    if (!valid_lines($g['LOG_LINES'])) return "Invalid log length '{$g['LOG_LINES']}': use " . LOG_MIN . ' to ' . LOG_MAX . ' lines';
    if (!in_array($g['NOTIFY'], ['no', 'errors', 'all'], true)) return 'Invalid notifications value';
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
    foreach (['BRIDGE', 'CREATE', 'ADDRESS', 'FLUSH', 'TSO', 'MTU'] as $k) $d[$k] = $g["DEF_$k"];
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
    return '';
}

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

/* The machine at the other end, from the Thunderbolt XDomain device the network interface hangs off. */
function tb_peer($if) {
    $svc = @realpath(SYSNET . "/$if/device");
    if ($svc === false) return null;
    $xd = dirname($svc);
    $name = sys_read("$xd/device_name");
    if ($name === '') return null;
    return [
        'name'   => $name,
        'vendor' => sys_read("$xd/vendor_name"),
        'speed'  => sys_read("$xd/rx_speed"),
        'lanes'  => sys_read("$xd/rx_lanes"),
    ];
}

function link_live($if, $c) {
    $present = if_exists($if);
    $br = $c['BRIDGE'];
    return [
        'present'     => $present,
        'operstate'   => $present ? sys_read(SYSNET . "/$if/operstate") : '',
        'mac'         => $present ? sys_read(SYSNET . "/$if/address") : '',
        'mtu'         => $present ? sys_read(SYSNET . "/$if/mtu") : '',
        'master'      => $present ? if_master($if) : '',
        'stray_addrs' => $present ? ipv4_addrs($if) : [],
        'peer'        => $present ? tb_peer($if) : null,
        'bridge_exists' => if_exists($br) && if_is_bridge($br),
        'bridge_addrs'  => if_exists($br) ? ipv4_addrs($br) : [],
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
