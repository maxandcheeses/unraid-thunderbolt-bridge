<?php
/* thunderbolt-bridge webGUI backend: one JSON endpoint the page calls with ui.api(action, data, get).
 *   GET  action=status        links (settings, live state, last apply, what needs attention), defaults for a
 *                             new link, Thunderbolt
 *                             interfaces not set up yet, bridges to offer, conflicting plugins, log tail
 *   POST action=save-link     NEW=1 + IFACE for a new link, or ID for an existing one; LINK_DEFAULTS keys.
 *                             Saves, then applies the link straight away; replies {ok, applied, output}
 *   POST action=delete-link   ID. Removes the link's settings; the link itself is left as it is. A bridge only
 *                             this link had Unraid's services listen on comes out of Interface Extra; its DHCP stops
 *   POST action=apply         ID: apply one link now
 *   POST action=save-settings any subset of DEFAULTS' keys (the plugin's own settings); each validated
 *   POST action=clear-log
 *   GET  action=diagnostics   {text}: the plain-text report for a support post (include/diagnostics.php)
 * Replies: {...} on success, {"error": "a sentence for people"} with a 4xx/5xx status on failure.
 * POSTs need csrf_token: Unraid's local_prepend.php checks it before this file runs. */
header('Content-Type: application/json');
require_once __DIR__ . '/common.php';

const LOG_TAIL = 200;

$action = $_REQUEST['action'] ?? '';
$post = $_SERVER['REQUEST_METHOD'] === 'POST';
if (in_array($action, ['save-link', 'delete-link', 'apply', 'save-settings', 'clear-log'], true) && !$post) fail('POST required', 405);

function existing_id() {
    $id = (string)($_POST['ID'] ?? '');
    if (!valid_if($id) || !is_file(LINK_DIR . "/$id.cfg")) fail('No such link', 404);
    return $id;
}

switch ($action) {
case 'status':
    $ids = link_ids();
    $links = array_map(function ($id) {
        $c = read_link($id);
        $live = link_live($id, $c);
        $problem = link_problem($id, $c);
        return ['id' => $id, 'cfg' => $c, 'live' => $live, 'problem' => $problem,
                'trouble' => $problem === '' ? link_trouble($id, $c, $live) : ''];
    }, $ids);
    $unset = array_map(function ($if) { return ['iface' => $if, 'peer' => tb_peer($if)]; }, array_values(array_diff(tb_interfaces(), $ids)));
    $log = @file(LOG, FILE_IGNORE_NEW_LINES) ?: [];
    echo json_encode([
        'now' => time(),
        'links' => $links,
        'settings' => read_conf(CFG_FILE, DEFAULTS),
        'defaults' => link_defaults(),
        'unset' => $unset,
        'bridges' => bridges(),
        'conflicts' => conflicts(),
        'tb_waiting' => tb_waiting_devices(),
        'flow_control' => tb_flow_control(),
        'flow_control_boot' => tb_flow_control_boot(),
        'now_ms' => (int)round(microtime(true) * 1000),   // for the traffic rates the page works out between refreshes
        'log' => implode("\n", array_slice($log, -LOG_TAIL)),
    ]);
    break;

case 'save-link':
    $new = ($_POST['NEW'] ?? '') === '1';
    if ($new) {
        $id = (string)($_POST['IFACE'] ?? '');
        if (!valid_if($id)) fail("Invalid interface name '$id'");
        if (is_file(LINK_DIR . "/$id.cfg")) fail("Interface $id already has a link. Edit that one instead");
        if (if_exists($id) && !if_is_thunderbolt($id)) fail("Interface $id is not a Thunderbolt network interface");
        $c = link_defaults();
    } else {
        $id = existing_id();
        $c = read_link($id);
    }
    foreach (LINK_DEFAULTS as $k => $_) if (isset($_POST[$k])) $c[$k] = trim((string)$_POST[$k]);
    if (($p = link_problem($id, $c)) !== '') fail($p);
    if (if_exists($c['BRIDGE']) && !if_is_bridge($c['BRIDGE'])) fail("Bridge {$c['BRIDGE']} is a network interface, not a bridge");
    if (!if_exists($c['BRIDGE']) && $c['CREATE'] !== 'yes') fail("Bridge {$c['BRIDGE']} does not exist. Set Create the bridge to Yes, or choose another bridge");
    foreach (link_ids() as $other) {
        if ($other === $id) continue;
        $o = read_link($other);
        if ($c['ADDRESS'] !== '' && $o['ADDRESS'] === $c['ADDRESS'] && $o['BRIDGE'] !== $c['BRIDGE'])
            fail("Bridge address {$c['ADDRESS']} is already used by $other on {$o['BRIDGE']}");
        if ($c['DHCP'] !== 'off' && $o['DHCP'] !== 'off' && $o['BRIDGE'] === $c['BRIDGE'])
            fail("Only one link on a bridge can use DHCP, and $other already does on {$c['BRIDGE']}");
    }
    write_conf(LINK_DIR . "/$id.cfg", $c, LINK_DEFAULTS);   // every key written: a later change of defaults doesn't change this link
    $r = script(['apply', $id]);
    echo json_encode(['ok' => true, 'id' => $id, 'applied' => $r['ok'], 'output' => $r['output']]);
    break;

case 'delete-link':
    $id = existing_id();
    @unlink(LINK_DIR . "/$id.cfg");
    @unlink(RUN_DIR . "/$id.state");
    script(['sync']);   // a bridge only this link had in Interface Extra comes out of it; its DHCP stops
    echo json_encode(['ok' => true]);
    break;

case 'apply':
    $id = existing_id();
    $r = script(['apply', $id]);
    if (!$r['ok']) {
        $last = read_conf(RUN_DIR . "/$id.state", STATE_KEYS);
        fail($last['MESSAGE'] !== '' ? $last['MESSAGE'] : ($r['output'] ?: "Could not apply $id"), 500);
    }
    echo json_encode(['ok' => true]);
    break;

case 'save-settings':
    $g = read_conf(CFG_FILE, DEFAULTS);
    foreach (DEFAULTS as $k => $_) if (isset($_POST[$k])) $g[$k] = trim((string)$_POST[$k]);
    if (($p = settings_problem($g)) !== '') fail($p);   // every key, posted or not: a bad value on disk is refused too
    write_conf(CFG_FILE, $g, DEFAULTS);
    if (isset($_POST['FLOW_CONTROL']) && !($r = script(['flow-sync']))['ok']) fail($r['output'] ?: 'Could not write ' . MODPROBE_FILE, 500);
    echo json_encode(['ok' => true]);
    break;

case 'diagnostics':
    require_once __DIR__ . '/diagnostics.php';
    echo json_encode(['text' => diagnostics_text()]);
    break;

case 'clear-log':
    @file_put_contents(LOG, '');
    echo json_encode(['ok' => true]);
    break;

default:
    fail('Unknown action');
}
