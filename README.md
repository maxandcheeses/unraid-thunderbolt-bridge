# Thunderbolt Bridge for Unraid

An Unraid plugin that keeps a Thunderbolt network link in a bridge, so VMs on that bridge reach the machine at
the other end of the cable, and keep reaching it after the cable is reconnected or that machine restarts.

## Why

Linux deletes a Thunderbolt network interface (`thunderbolt0`, ...) when the link drops, which also takes it out
of its bridge. When the link returns, the new interface is down and in no bridge, so the VMs on the bridge lose
the link until someone puts it back by hand.

This plugin installs a udev rule that runs every time a Thunderbolt network interface appears, and puts it back
in its bridge with the settings saved for it. It also creates the bridge at boot, before VMs start, so they can
start even while the cable is unplugged.

## What a link does

For each link, set in the **Thunderbolt Bridge** tab of **Settings, Network Settings**:

| Setting | What happens | Default |
|---|---|---|
| Thunderbolt interface | the interface to manage, e.g. `thunderbolt0` | the first one connected |
| Description | shown on the card, usually the machine at the other end | that machine's name |
| Enabled | No pauses the link: it is left as it is | Yes |
| Bridge | the bridge the interface joins | `br-tb0` |
| Create the bridge | creates it when it is missing, at boot and when the link appears | Yes |
| Bridge address | this server's IPv4 address on the link, with its prefix, set on the bridge. Empty leaves the bridge's addresses alone | `10.255.0.1/24` |
| The interface's own addresses | removes IPv4 addresses on the Thunderbolt interface itself: in a bridge they make replies leave the wrong way | Remove them |
| TCP segmentation offload | Off, On, or left as the driver sets it. With it on, bridged TCP over Thunderbolt can slow to about 1 MB/s | Off |
| MTU | the MTU of the interface and of its bridge (VMs on the bridge keep their own); both ends must match | left as they are |

Each time a link is applied, the interface joins the bridge and comes up. Saving a link applies it straight away.

## Settings

Under the folded **Settings** heading on the same page, each with its own Apply and Reset:

| Section | What it sets | Default |
|---|---|---|
| New links | what Add link fills in: bridge, create the bridge, bridge address, the interface's own addresses, TSO, MTU. Links already set up keep their own settings. When another link on a different bridge already has the default address, Add link offers the same address one range up (`10.255.1.1/24`, ...) | as in the table above |
| Notifications | Unraid notifications when a link can't be put back, on every change, or never | when a link can't be put back |
| Log | how many lines of the log are kept (100 to 100000) | 1000 |

Deleting a link only removes its settings. The interface and the bridge are left as they are.

## The other end

This plugin only looks after this server's end. The machine at the other end must put its own end back too. On
Proxmox VE, `ifupdown2` does that only at boot or on a network reload, so a hotplug rule is needed there as well.

## Other plugins

Don't use it together with another plugin that manages Thunderbolt links, such as Thunderbolt Net: the two undo
each other's changes. The page warns when one is installed.

## Install

Install `thunderbolt-bridge.plg` from the Plugins tab (Install Plugin), using its raw URL from this repository's
`main` branch.

To install a local build instead:

```bash
./build.sh
scp thunderbolt-bridge-<version>-noarch.txz thunderbolt-bridge.plg root@<server>:/boot/config/plugins/thunderbolt-bridge/
ssh root@<server> plugin install /boot/config/plugins/thunderbolt-bridge/thunderbolt-bridge.plg forced
```

The `pkgMD5` in the .plg must match the package: put the local build's MD5 there to test, and don't commit it.

## Command line

```
thunderbolt-bridge apply [interface]   apply one link now, or every enabled link
thunderbolt-bridge check interface     check a link's saved settings
```

## Files on the server

| Path | What |
|---|---|
| `/boot/config/plugins/thunderbolt-bridge/links/<interface>.cfg` | a link's settings |
| `/boot/config/plugins/thunderbolt-bridge/thunderbolt-bridge.cfg` | the plugin's settings (Settings on the page) |
| `/etc/udev/rules.d/90-thunderbolt-bridge.rules` | the udev rule, written at every boot |
| `/var/log/thunderbolt-bridge.log` | what the plugin did since the server started; also in syslog |
| `/var/run/thunderbolt-bridge/` | the last result per link, and a lock |

Removing the plugin removes the udev rule and leaves the links as they are. Their settings are kept for a
reinstall.

## Development

```bash
tests/run.sh     # engine, PHP/shell parity and backend tests, in a throwaway container (needs Docker)
./build.sh       # the package, and checks the .plg is valid XML
```

The page follows the Unraid plugin style guide; its CSS and JS helpers are copied from that guide's kit.
