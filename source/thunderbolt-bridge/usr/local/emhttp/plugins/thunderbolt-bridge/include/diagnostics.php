<?php
/* The Diagnostics report: plain text for a forum post or a GitHub issue, everything that helps tell why a link is
 * down or slow. It leaves out what identifies a machine: this server's name, the other end's name, link
 * descriptions, MAC addresses and serial numbers or unique IDs. Addresses on the link (private ones) and the log stay. */
require_once __DIR__ . '/common.php';

function diag_cmd($cmd) { $o = @shell_exec("{ $cmd; } 2>/dev/null"); return $o === null ? '' : rtrim($o); }

function diagnostics_text() {
    $tb = getenv('TBB_TB_DEVICES') ?: '/sys/bus/thunderbolt/devices';
    $out = [];
    $add = function ($s = '') use (&$out) { foreach (explode("\n", $s) as $l) $out[] = $l; };
    $head = function ($s) use (&$out) { $out[] = ''; $out[] = "--- $s"; };

    $plg = (string)@file_get_contents('/boot/config/plugins/' . PLUGIN . '.plg');
    $ver = preg_match('/ENTITY version\s+"([^"]+)"/', $plg, $m) ? $m[1] : 'unknown';
    $unraid = preg_match('/version="([^"]+)"/', (string)@file_get_contents('/etc/unraid-version'), $m) ? $m[1] : 'unknown';
    $add('=== Thunderbolt Bridge diagnostics ===');
    $add("plugin: $ver   unraid: $unraid   kernel: " . php_uname('r') . '   time: ' . date('c'));
    $add('For a full report of the server, also attach Tools, Diagnostics.');

    $head('driver');
    $mods = (string)@file_get_contents('/proc/modules');
    $add('thunderbolt: ' . (preg_match('/^thunderbolt /m', $mods) ? 'loaded' : 'not loaded')
        . '   thunderbolt_net: ' . (preg_match('/^thunderbolt_net /m', $mods) ? 'loaded' : 'not loaded'));
    $add('flow control now: ' . (tb_flow_control() ?: 'driver not loaded') . '   from the next boot: ' . tb_flow_control_boot());
    $opts = array_values(array_filter(@file(MODPROBE_FILE, FILE_IGNORE_NEW_LINES) ?: [], function ($l) { return $l !== '' && $l[0] !== '#'; }));
    $add(MODPROBE_FILE . ': ' . ($opts ? implode(' | ', $opts) : '(none)'));
    $types = array_count_values(array_map('trim', array_map('file_get_contents', glob('/sys/kernel/iommu_groups/*/type') ?: [])));
    $add('IOMMU default domains: ' . ($types ? implode(', ', array_map(function ($k, $v) { return "$v $k"; }, array_keys($types), $types)) : '(IOMMU off)')
        . '   kernel options: ' . trim(preg_replace('/\b(BOOT_IMAGE|initrd)=\S+/', '', (string)@file_get_contents('/proc/cmdline'))));

    $head('Thunderbolt controllers (lspci)');
    $add(diag_cmd("lspci -nn | grep -iE 'thunderbolt|usb4'") ?: '(none matched)');
    $head("Thunderbolt devices ($tb)");
    $dirs = glob("$tb/*", GLOB_ONLYDIR) ?: [];
    if (!$dirs) $add('(bus not present)');
    foreach ($dirs as $d) {
        $id = basename($d);
        $type = preg_match('/^DEVTYPE=thunderbolt_(\w+)$/m', (string)@file_get_contents("$d/uevent"), $m) ? $m[1] : '?';
        $f = ["$id: $type"];
        if ($type === 'domain') $f[] = 'security=' . sys_read("$d/security") . ' iommu_dma_protection=' . sys_read("$d/iommu_dma_protection");
        if ($type === 'device') $f[] = trim(sys_read("$d/vendor_name") . ' ' . sys_read("$d/device_name")) . ' authorized=' . sys_read("$d/authorized");
        if ($type === 'xdomain') $f[] = 'the other computer (' . (sys_read("$d/vendor_name") ?: 'vendor ?') . ')';
        if ($type === 'service') $f[] = 'key=' . sys_read("$d/key") . ' prtcstns=' . sys_read("$d/prtcstns") . ' (flags the other end offers: 1 flow control, 2 frag ids, 4 64K frames)';
        foreach (['rx_speed', 'rx_lanes', 'tx_speed', 'tx_lanes', 'generation'] as $k) if (($v = sys_read("$d/$k")) !== '') $f[] = "$k=$v";
        $add(implode('  ', $f));
    }

    $head('links');
    $ids = link_ids();
    if (!$ids) $add('(none set up)');
    foreach ($ids as $id) {
        $c = read_link($id);
        $live = link_live($id, $c);
        $problem = link_problem($id, $c);
        $cfg = $c; unset($cfg['NAME']);
        $add("[$id] " . implode(' ', array_map(function ($k, $v) { return "$k=" . ($v === '' ? '-' : $v); }, array_keys($cfg), $cfg)));
        if (!$live['present']) { $add('  not connected'); }
        else {
            $tso = preg_match('/^tcp-segmentation-offload: (\w+)/m', diag_cmd('ethtool -k ' . escapeshellarg($id)), $m) ? $m[1] : '?';
            $p = $live['peer'];
            $add("  state={$live['operstate']} master=" . ($live['master'] ?: '-') . " mtu={$live['mtu']} tso=$tso rps_cpus=" . ($live['rps'] ?: 'off')
                . ' own_addrs=' . ($live['stray_addrs'] ? implode(',', $live['stray_addrs']) : '-')
                . ($p ? "  other end: rx {$p['speed']} x {$p['lanes']} lanes, tx {$p['tx_speed']} x {$p['tx_lanes']} lanes, security={$p['security']}" : '  other end: ?'));
            $raw = if_stats($id);   // the kernel's own counters, whatever was reset on the page
            $add('  counters: ' . implode(' ', array_map(function ($k, $v) { return "$k=$v"; }, array_keys($raw), $raw))
                . ($live['stats_reset'] ? ' (since the link came up; reset on the page at ' . date('c', $live['stats_reset']) . ')' : ''));
        }
        $add("  bridge {$c['BRIDGE']}: " . ($live['bridge_exists'] ? 'exists, addrs=' . ($live['bridge_addrs'] ? implode(',', $live['bridge_addrs']) : '-')
                . ' mtu=' . sys_read(SYSNET . "/{$c['BRIDGE']}/mtu") . ' members=' . implode(',', array_map('basename', glob(SYSNET . "/{$c['BRIDGE']}/brif/*") ?: []))
                : 'missing'));
        $l = $live['listen']; $dh = $live['dhcp'];
        $add('  Interface Extra: ' . ($l['included'] ? 'included' : 'not included') . ($l['excluded'] ? ', excluded' : '') . ($l['ours'] ? ', added by the plugin' : '')
            . '   DHCP: ' . ($dh['mode'] ?: 'off') . ($dh['mode'] ? ($dh['running'] ? ' (running)' : ' (not running)') : ''));
        $last = $live['last'];
        $add('  last apply: ' . ($last['TIME'] !== '' ? date('c', (int)$last['TIME']) . " {$last['RESULT']}: {$last['MESSAGE']}" : '(none since boot)'));
        $t = $problem !== '' ? $problem : link_trouble($id, $c, $live);
        $add('  needs attention: ' . ($t !== '' ? $t : 'no'));
    }
    $other = array_values(array_diff(tb_interfaces(), $ids));
    if ($other) $add('Thunderbolt interfaces not set up: ' . implode(', ', $other));

    $head('Thunderbolt interrupts (count, CPU)');
    foreach (@file('/proc/interrupts', FILE_IGNORE_NEW_LINES) ?: [] as $line) {
        if (strpos($line, 'thunderbolt') === false || !preg_match('/^\s*(\d+):(.*)$/', $line, $m)) continue;
        $n = array_sum(array_filter(preg_split('/\s+/', trim($m[2])), 'ctype_digit'));
        $add("irq {$m[1]}: $n on CPU " . sys_read("/proc/irq/{$m[1]}/effective_affinity_list"));
    }

    $head('settings');
    $g = read_conf(CFG_FILE, DEFAULTS);
    $add(implode(' ', array_map(function ($k, $v) { return "$k=" . ($v === '' ? '-' : $v); }, array_keys($g), $g)));
    $add('Interface Extra: include="' . implode(' ', extra_words('include_interfaces')) . '" exclude="' . implode(' ', extra_words('exclude_interfaces')) . '"');
    $add('other Thunderbolt plugins: ' . (conflicts() ? implode(', ', conflicts()) : 'none'));

    $head('log (last 100 lines)');
    $log = @file(LOG, FILE_IGNORE_NEW_LINES) ?: [];
    $add($log ? implode("\n", array_slice($log, -100)) : '(empty)');
    $add('=== end ===');
    return implode("\n", $out) . "\n";
}
