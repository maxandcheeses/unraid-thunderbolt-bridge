# AGENTS.md

Guidance for AI coding agents working in this repo: **Thunderbolt Bridge** (`thunderbolt-bridge`), an Unraid
plugin that keeps Thunderbolt network interfaces in their bridges across reconnects. See `README.md` for what it
does for users.

## Layout

```
thunderbolt-bridge.plg       manifest: version, pkgURL, pkgMD5, CHANGES, install and remove scripts
build.sh                     packages source/thunderbolt-bridge/ into thunderbolt-bridge-<version>-noarch.txz
source/thunderbolt-bridge/usr/local/emhttp/plugins/thunderbolt-bridge/
  ThunderboltBridge.page     a tab of Settings -> Network Settings (Menu="NetworkSettings", no rank: last tab); that page holds
                             every tab at once, so keep everything scoped and poll only while the tab is showing
  ThunderboltBridgeDashboard.page  the Dashboard tile (Menu="Dashboard:0", $mytiles); polls exec.php?action=dash
                             every DASH_REFRESH seconds while the browser tab shows. A nowdoc: no PHP inside it
  include/common.php         paths, defaults, config reader/writer, validators, live facts from sysfs
  include/exec.php           JSON backend for the page
  scripts/thunderbolt-bridge the engine (bash): apply, hotplug (udev), boot (.plg), remove-udev, check
  css/ js/                   the style guide's kit, renamed to #thunderbolt-bridge / tbb- / TbBridgeUI
tests/                       run.sh starts a container; engine.sh, parity.sh, backend.sh run inside it
```

## How it works

- The .plg's install script runs at every boot (before the array starts) and on install: it installs the
  package and runs `thunderbolt-bridge boot`, which writes the udev rule and applies every enabled link. That
  creates the bridges before VMs start.
- The udev rule matches `DRIVERS=="thunderbolt-net"` on `add` and runs `thunderbolt-bridge hotplug $name`.
  It must stay fast: udev waits for it.
- `apply` for one link: create the bridge if missing and allowed, bring it up, set the bridge address (removing
  the one applied before if the settings changed), flush IPv4 from the Thunderbolt interface, set the MTU, add
  it to the bridge, bring it up, set TSO. Each step's failure is written to `/var/run/thunderbolt-bridge/<if>.state`
  as a sentence the page shows.
- One link per interface. The interface name is the link's ID and file name, and never changes.

## Rules

- Nothing site-specific is hardcoded: no peer names, addresses or bridge names beyond the generic default
  `br-tb0`. Examples use `10.255.0.1/24`.
- Config files are parsed (`read_conf` in both PHP and bash, the same regex), never sourced or included.
- The validators in `include/common.php` and the engine must match exactly, and `link_problem()` / `problem()`
  must give the same message. `tests/parity.sh` checks both: add any new value or rule to it.
- Make things settings rather than constants: the user asked for everything to be configurable. A link setting
  has a plugin-wide default (`DEF_<KEY>` in Settings, New links) that a link file can override.
- Adding a link setting: `LINK_DEFAULTS`, `DEFAULTS` (`DEF_<KEY>`), `link_defaults()`, `link_problem()` and
  `settings_problem()` in common.php; `KEYS`, `GKEYS`, `GDEF`, `read_conf()`, `problem()` and `gproblem()` in the
  engine; its use in `apply_link`; a field in the editor (`openEditor`, `collect`, `check`, `fieldFor`) and in
  Settings, New links (`SECTIONS`); the README tables; the tests.
- Adding a plugin setting: `DEFAULTS` and `settings_problem()`, `GKEYS`, `GDEF` and `gproblem()`, a section field,
  the README Settings table, the tests.
- A bad plugin settings file never stops links being applied: the engine logs it and uses the built-in defaults.
- Every state change is a POST with the CSRF token. Everything inserted with innerHTML goes through `esc()`.
- The .plg must stay valid XML: no literal `<` or `&` in CHANGES; `&&` is `&amp;&amp;` in inline scripts.
  build.sh checks it.
- The .txz is not committed. Releases attach it (see `.github/workflows/release.yml`).

## Testing

`tests/run.sh` (Docker) runs everything in a container with `NET_ADMIN`, using dummy interfaces named like
Thunderbolt ones, so nothing on the host changes. The backend refuses to set up an interface that exists and is
not driven by thunderbolt-net, so backend.sh sets links up while their interface is absent, the same flow as
setting a link up with the cable unplugged.

On a real server (see the style guide's checklist): build, install with `plugin install`, open the page, and
test by unplugging the cable. Don't touch a link that is in use without asking.
