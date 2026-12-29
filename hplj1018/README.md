# HP LaserJet 1018 — firmware supervisor

The HP LaserJet 1018 is a *host-based* (ZJS / "winprinter") printer: its
firmware lives in RAM and is **lost on every power-off**. The printer boots
as a dumb USB device (HP id `03f0:4117`) that cannot print until the
firmware file `sihp1018.dl` is streamed to it over USB. The foo2zjs project
documents this; every power-on needs a fresh download.

This directory turns that into a managed, always-on mechanism:

| File | Purpose |
|---|---|
| `hplj1018-firmware` | Supervisor daemon: detects the printer, downloads firmware, gates the CUPS queue |
| `Dockerfile` | Derived image: adds `sihp1018.dl` + the supervisor on top of the base image |
| `entrypoint.sh` | Starts the supervisor alongside the stock entrypoint |
| `docker-compose.yml` | Ready-to-run stack with USB access |
| `test/` | Mock-backend self-test (no printer hardware needed) |

## How it works

```
 poll every HPLJ1018_POLL seconds
    │
    ├─ printer not on USB ──────────────► cupsdisable <queue>
    │
    ├─ printer present, ID has FWVER ───► cupsenable <queue>      (loaded)
    │
    └─ printer present, ID lacks FWVER ─► cupsdisable <queue>     (boot mode)
             │
             └─ run CUPS usb backend with sihp1018.dl as the job
                (raw stream to the printer's bulk endpoint)
                └─ printer resets & re-enumerates
                   └─ FWVER appears in the next listing ─► cupsenable
```

Detection and download both go through the **CUPS `usb` backend** — the
exact mechanism foo2zjs' own `hplj1018` hotplug script uses on CUPS/libusb
systems (`load_cups()` in the foo2zjs source):

- the backend with no arguments lists every USB printer plus its IEEE-1284
  device id — `FWVER:...` is present **only** when firmware is loaded;
- the backend invoked as a print job streams the file raw to the bulk
  endpoint, which the boot loader accepts as firmware (the `.dl` is
  PJL-wrapped data).

No `usblp` kernel module is needed: the backend speaks libusb and detaches
`usblp` if the host happens to bind it. The download's exit code is ignored
by design — the printer resets mid-write, so success is judged by `FWVER`
appearing afterwards. Up to 3 attempts per power-on, 45 s apart; if they
all fail the queue stays disabled until the printer is power-cycled or
replugged.

The supervisor is a **long-running daemon, not a one-shot startup hook**:
it keeps watching while the container runs, so each power cycle triggers
its own download and the queue is only open while firmware is confirmed
loaded. Current state is written to `/run/hplj1018.state`
(`absent` / `boot` / `loaded` / `busy`).

### It never touches the printer while a job is printing

This is load-bearing. While a job prints, the CUPS usb backend holds the
USB interface; any concurrent enumeration (the backend run with no
arguments) cannot claim the interface, so the printer looks **absent**.
Acting on that false reading would be catastrophic:

1. `cupsdisable` (Pause-Printer) makes cupsd bounce the active job back
   to PENDING (`cupsdStopPrinter` in the CUPS scheduler);
2. the backend releases the interface, the next poll sees FWVER again,
   `cupsenable` (Resume-Printer) restarts the job **from page 1**;
3. repeat forever — one print request turns into dozens of pages
   (observed in production: a 1-page job produced 38 sheets, the
   printer's page counter climbing by 2 every 10 s).

So when `lpstat` reports "now printing", the supervisor does nothing but
wait (`busy` state). Polling also backs off when there is nothing to do:
an idle loaded printer is only re-checked every `HPLJ1018_IDLE_POLL`
seconds, an absent printer every `HPLJ1018_ABSENT_POLL` seconds. The
queue is enabled only after `HPLJ1018_STABLE` consecutive FWVER
sightings, and enabling also clears a manual CUPS-Reject-Jobs (Resume-
Printer alone does not).

## Build & run

Build the base image from the repo root, then start this stack:

```bash
docker build -t cups-avahi-airprint:local .
docker compose -f hplj1018/docker-compose.yml up -d
```

To use the published ghcr.io base image instead, set
`BASE_IMAGE: "ghcr.io/pocho-labs/cups-avahi-airprint:latest"` in
`docker-compose.yml` (the default) and skip the first build.

USB access: the container needs `/dev/bus/usb` and `privileged: true`
(or an equivalent `device_cgroup_rules` entry). Both the firmware download
and CUPS printing require raw USB.

> **WSL2 / Docker Desktop**: the USB device must be attached to the WSL
> distribution first (`usbipd-win bind --busid <id>` then
> `usbipd attach --wsl` on the Windows side).

## Create the printer queue

1. Open the CUPS web UI: `http://<host ip>:631` (login `CUPSADMIN` /
   `CUPSPASSWORD`).
2. Add Printer → the 1018 should appear among the discovered USB devices
   (it shows up even in boot mode).
3. Driver: **HP LaserJet 1018 Foomatic/foo2zjs** (from the foo2zjs build
   already in the image).
4. Tick **Share This Printer** so it is advertised via AirPrint.

If the queue name differs from `LaserJet_1018`, set `HPLJ1018_QUEUE` in the
compose file; otherwise the supervisor auto-detects the queue whose
device-uri mentions `1018`.

## Environment variables

| Variable | Default | Meaning |
|---|---|---|
| `HPLJ1018_FIRMWARE` | `/usr/share/hplj1018/firmware/sihp1018.dl` | Firmware file to download |
| `HPLJ1018_QUEUE` | *(auto-detect)* | CUPS queue name to gate |
| `HPLJ1018_URI` | *(first match)* | Pin one `usb://…` URI (several printers attached) |
| `HPLJ1018_POLL` | `5` | USB poll interval, seconds (when watching closely: boot mode, jobs pending, or printing) |
| `HPLJ1018_IDLE_POLL` | `60` | Poll interval when the printer is loaded and the queue is idle |
| `HPLJ1018_ABSENT_POLL` | `30` | Poll interval when the printer is absent and no jobs are waiting |
| `HPLJ1018_STABLE` | `2` | Consecutive `FWVER` sightings required before the queue is enabled |
| `HPLJ1018_VERIFY_WINDOW` | `45` | Seconds to wait for `FWVER` before a retry |
| `HPLJ1018_USB_BACKEND` | `/usr/lib/cups/backend/usb` | Backend path override (tests) |

## Behavior matrix

| Event | Supervisor action |
|---|---|
| Container start, printer off | Queue disabled, keeps watching (absent poll) |
| Container start, printer on & loaded | Queue enabled after `STABLE` FWVER sightings (no re-download) |
| Container start, printer in boot mode | Firmware downloaded, then queue enabled |
| Printer power-cycled / replugged | Boot mode detected → fresh download → queue enabled |
| Printer unplugged / powered off | Queue disabled until it returns |
| Job printing | USB device left completely alone; queue/gate untouched until the job finishes |
| Download fails (3 attempts) | Queue stays disabled, retried after next power cycle |

## Host prerequisites (important on NAS deployments)

- **Blacklist the `usblp` kernel module on the Docker host.** The container
  talks to the printer over libusb (`/dev/bus/usb`); if the host kernel
  also binds `usblp`, every backend open/close detaches and re-attaches
  it, and the kernel driver's re-probe disturbs the printer — this family
  of printers re-enumerates under that treatment (Debian #663868) and
  reprints the page in its buffer:
  ```bash
  echo "blacklist usblp" > /etc/modprobe.d/blacklist-usblp.conf
  modprobe -r usblp    # until next reboot
  ```
- **Use `ErrorPolicy abort-job` for this queue**, not `retry-job`: when a
  host-based printer resets mid-job, retrying re-sends the whole document
  (with `JobRetryLimit 20` one failure can become 20 copies):
  ```bash
  lpadmin -p LaserJet_1018 -o printer-error-policy=abort-job
  ```

## Firmware licensing

`sihp1018.dl` is proprietary firmware, Copyright Hewlett-Packard,
redistributed by the foo2zjs project (see foo2zjs `COPYING`). The derived
image fetches it at build time from the same mirror the base image uses for
foo2zjs itself. Do not redistribute the image publicly without checking
the firmware's redistribution terms.

## Testing without a printer

`hplj1018/test/run-selftest.sh` drives the supervisor through a complete
power-on / download / power-cycle sequence using a mock USB backend —
verifying startup detection, download-on-detection, FWVER gating, and
re-download after a power cycle:

```bash
hplj1018/test/run-selftest.sh            # expects cups-avahi-airprint:local
hplj1018/test/run-selftest.sh ghcr.io/pocho-labs/cups-avahi-airprint:latest
```

## Publishing to Aliyun ACR & running on a NAS

Build and push the image for a NAS (x86 Debian, e.g. 绿联 UGOS):

```bash
hplj1018/release-acr.sh                  # → .../d2xstudio/cups-avahi-airprint:hplj1018
```

The release script pins the quirks Aliyun personal ACR needs
(`oci-mediatypes=false`, `--provenance=false`, retries) and reuses cached
docker login credentials.

On the NAS (docker installed, printer plugged into a NAS USB port):

```bash
docker login crpi-ru8ikm2h37qovpu5.cn-chengdu.personal.cr.aliyuncs.com
docker compose -f hplj1018/nas-compose.yml up -d
```

Then create the queue at `http://<nas-ip>:631` (see "Create the printer
queue" above). Two NAS-specific notes:

- **mDNS port conflict**: NAS platforms run their own Bonjour/avahi which
  collides with the container's on UDP 5353 in host network mode
  ("bind() failed: Address in use" in logs, printers invisible to
  phones). `nas-compose.yml` avoids this with an **ipvlan** network (own
  LAN IP, e.g. 192.168.1.50); USB device mounts and the supervisor's
  local-socket gating are unaffected. If mDNS multicast doesn't cross the
  ipvlan driver, the identical compose works on a **macvlan** network.
- **USB**: disable any NAS feature that claims USB printers (print-server
  apps). No `usblp` kernel module is needed — the CUPS backend detaches it
  if the NAS kernel happens to bind it.
- **Extra ports**: the image also listens on 9100 (AppSocket) and 515
  (LPD) for Android OEM print dialogs whose manual "add by IP" probes
  those ports instead of IPP/631.
