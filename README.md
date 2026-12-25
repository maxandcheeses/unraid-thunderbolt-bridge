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
| DHCP | optional. **Server**: dnsmasq answers on this bridge only and gives the other end an address from the pool, without DNS or a default route. **Client**: this server gets its bridge address from the other end, and nothing else (no default route, DNS, hostname or MTU); leave Bridge address empty. One link per bridge can use DHCP | off |
| DHCP pool | the addresses a DHCP server hands out; both empty = the bridge's whole network except its own address (10.255.0.1/24: 10.255.0.2 to 10.255.0.254) | the whole network |
| Unraid services | adds the bridge to **Settings, Network Settings, Interface Extra**, so the web GUI, SMB, NFS and SSH answer on the bridge address. The plugin takes out only what it added, when no link asks for it any more or when the plugin is removed; entries you added there yourself are never touched | listen |

Each time a link is applied, the interface joins the bridge and comes up. Saving a link applies it straight away.

Each link's card also shows:

- the machine at the other end, the trained speed and lanes receiving and sending, the Thunderbolt security level,
  and whether the driver's end-to-end flow control is on;
- whether Unraid's services listen on the bridge;
- with DHCP, whether the server or client runs, and the machines the server gave an address;
- traffic now (worked out between the page's refreshes, every 10 seconds) and since the link came up;
- receive errors since the link came up, split into corrupt frames (flagged by the Thunderbolt controller) and missed
  ones (the rest of a packet after a lost frame). They are highlighted while they are rising. TCP resends what is
  lost; errors that rise under load usually mean this server isn't keeping up with what it receives.

## Settings

Under the folded **Settings** heading on the same page, each with its own Apply and Reset:

| Section | What it sets | Default |
|---|---|---|
| New links | what Add link fills in: bridge, create the bridge, bridge address, the interface's own addresses, TSO, MTU. Links already set up keep their own settings. When another link on a different bridge already has the default address, Add link offers the same address one range up (`10.255.1.1/24`, ...) | as in the table above |
| Notifications | Unraid notifications when a link can't be put back, on every change, or never | when a link can't be put back |
| Dashboard | how often the Dashboard tile updates, 1 to 60 seconds | 3 seconds |

Deleting a link only removes its settings. The interface and the bridge are left as they are.

## Dashboard

Unraid's own Interface tile lists only `eth`, `bond` and `wlan` interfaces, so the plugin adds a **Thunderbolt** tile
to the Dashboard. It shows the traffic of all links together in its header, and for each link: its state
(connected, not connected, paused, needs attention), the traffic each way, the Thunderbolt interface and its bridge,
the bridge address and MTU, the machine at the other end with the trained speed, receive errors when they rise, and
what needs attention, and the data and errors counted since the link came up. It updates every 3 seconds (Settings,
Dashboard) while the browser tab is showing. Move it or hide it with the Dashboard's own controls; the cog opens
Network Settings.

**Reset counters** (the ↺ on the tile for every link, or a card's ⋮ menu for one) starts the data and error counts
again from 0. The kernel's own counters can't be zeroed, so the plugin keeps a baseline in RAM and shows the
difference: it lasts until the link reconnects (the driver then starts a new interface from 0 anyway) or the server
restarts. Diagnostics always show the kernel's counters.

## Diagnostics

**Diagnostics**, next to Add link, shows a plain-text report to paste in a forum post or a GitHub issue, with Copy
and Download. It covers the driver (loaded, flow control now and from the next boot, IOMMU mode), the Thunderbolt
controllers and devices (security level, speed and lanes, what the other end offers), each link's settings and live
state (bridge, MTU, TSO, RPS, error counters, Interface Extra, DHCP, the last apply), the Thunderbolt interrupts and
the last 100 lines of the log. It leaves out this server's name, the other end's name, link descriptions, MAC
addresses and serial numbers. For the whole server, also attach Tools, Diagnostics.

## Devices waiting for approval

With the Thunderbolt security level at `user` or `secure` (shown on each card), a Thunderbolt device such as a dock,
drive enclosure or eGPU gets its PCIe connection only after it is approved. When one is plugged in and waiting, the
page says so and shows how to approve it. The plugin doesn't approve devices itself: an approved device gets direct
memory access, so that stays a deliberate step. Network links between two computers need no approval and are never
listed.

## Flow control

**Settings, Thunderbolt driver, Flow control** sets the driver's end-to-end flow control: the receiving end tells
the sender when its receive ring is full. The link uses it only when both ends have it on. The driver reads the
setting only when it loads, so a change takes effect at the next reboot; the page shows it until then. The plugin
never reloads the driver: unloading `thunderbolt_net` also unloads the Thunderbolt core, which can hang the server.
"Leave the driver's settings alone" (the default) doesn't touch the driver's options. Removing the plugin leaves them
as they are.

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
thunderbolt-bridge sync                bring Interface Extra and the DHCP servers and clients in line with the links
thunderbolt-bridge flow-sync           write the Flow control setting into the driver's boot-time options
```

## Files on the server

| Path | What |
|---|---|
| `/boot/config/plugins/thunderbolt-bridge/links/<interface>.cfg` | a link's settings |
| `/boot/config/plugins/thunderbolt-bridge/thunderbolt-bridge.cfg` | the plugin's settings (Settings on the page) |
| `/boot/config/plugins/thunderbolt-bridge/listen.added` | the bridges the plugin added to Interface Extra (`/boot/config/network-extra.cfg`) |
| `/etc/udev/rules.d/90-thunderbolt-bridge.rules` | the udev rule, written at every boot |
| `/boot/config/modprobe.d/thunderbolt_net.conf` | the driver's options at boot; the plugin writes its `e2e` (flow control) when Flow control isn't "leave", and keeps the rest |
| `/var/log/thunderbolt-bridge.log` | what the plugin did since the server started; also in syslog. In RAM: kept until the server restarts, and past 1 MB the oldest lines are dropped |
| `/var/run/thunderbolt-bridge/` | the last result per link, a lock, and the DHCP servers' and clients' state and leases |

Removing the plugin removes the udev rule, takes the bridges it added out of Interface Extra, stops its DHCP
servers and clients, and leaves the links as they are. Their settings are kept for a reinstall.

## Development

```bash
tests/run.sh     # engine, PHP/shell parity and backend tests, in a throwaway container (needs Docker)
./build.sh       # the package, and checks the .plg is valid XML
```

The page follows the Unraid plugin style guide; its CSS and JS helpers are copied from that guide's kit.
