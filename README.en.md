# PowerShell scripts for measuring network speed on Windows

[日本語](README.md) | English

A small set of PowerShell scripts for measuring fast links (10GbE and the like) on a Windows PC. They use only what ships with Windows. Nothing is installed.

| Script | What it does |
| --- | --- |
| `iperf3_native.ps1` | Measures upload and download speed against an iperf3 server (a minimal iperf3-compatible client) |
| `usb_lane_check.ps1` | Shows the actual USB link speed of a USB NIC or similar device: USB 3.2 Gen 2x2 (20 Gbps) or Gen 2 (10 Gbps) |
| `cpu_sample.ps1` | Records the CPU usage of every logical processor while a measurement is running |

`iperf3_native.ps1` is not an official iperf3 implementation (iperf3 is developed by ESnet). It is a separate program that speaks the same protocol.

If download (receive) on a 10GbE link tops out at about 7 Gbps, read [If download is slow, look here first](#if-download-is-slow-look-here-first) before anything else. You may find the cause without using the scripts at all.

## Requirements

- Windows PowerShell 5.1 on Windows 10 or 11 (the one that ships with Windows). Tested on Windows 11 only. Not tested on PowerShell 7.
- No administrator rights are needed.
- `iperf3_native.ps1` needs an ordinary iperf3 server (`iperf3 -s`) on the other machine. Tested against iperf3 3.16 on Linux.
- On PCs where PowerShell runs in Constrained Language mode (AppLocker or WDAC, common on company PCs), none of the three scripts work, because they compile embedded C# on the fly or call .NET directly. On PCs where the execution policy is set by Group Policy, the `-ExecutionPolicy Bypass` used below may have no effect.

## Download and how to run

1. Click the green "Code" button on this page, choose "Download ZIP" and extract it (or clone the repository if you use git). To get a single script, open the file and use the "Download raw file" button in the top right.
2. Open a PowerShell window in the folder that contains the scripts. In File Explorer, open that folder, type `powershell` in the address bar and press Enter.
3. Paste the commands from the examples below, one line at a time.

Every example has the form `powershell -NoProfile -ExecutionPolicy Bypass -File <script>`. In this form the scripts run without changing the Windows execution policy, from both PowerShell and Command Prompt. Typing `.\iperf3_native.ps1` directly does not work with the default policy ("running scripts is disabled").

The usage is also built into the scripts:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -Command "Get-Help .\iperf3_native.ps1 -Detailed"
```

## iperf3_native.ps1: measure speed

ESnet does not distribute iperf3 binaries for Windows (third-party builds exist). You can run iperf3 inside WSL2, but then the traffic goes through a virtual switch, and the clock inside WSL2 can drift, so the numbers should not be taken at face value. On my PC, download measured 25% low in one test, and up to 9% high in another because the WSL2 clock was running slow. When neither was happening, the numbers were about the same. This script lets you measure directly on Windows without installing an exe of unknown origin.

### 1. Prepare the other machine

Install iperf3 on the other machine (Linux, for example) and run it as a server.

```sh
sudo apt install iperf3     # Debian / Ubuntu
iperf3 -s
```

- If a firewall is in use, open 5201/tcp (with ufw: `sudo ufw allow 5201/tcp`).
- `iperf3 -s` keeps running until you press Ctrl+C. It serves one test at a time.

### 2. Measure

Replace `192.0.2.10` with the IP address of the server (or a host name that resolves to an IPv4 address).

Upload (this PC to the server):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File iperf3_native.ps1 -Server 192.0.2.10
```

Download (the server to this PC):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File iperf3_native.ps1 -Server 192.0.2.10 -Reverse
```

4 parallel streams for 20 seconds:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File iperf3_native.ps1 -Server 192.0.2.10 -Reverse -Parallel 4 -Seconds 20
```

When the server is not on the default port (5201):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File iperf3_native.ps1 -Server 192.0.2.10 -Port 5202
```

By default a run takes 11 seconds (the first second is discarded, then 10 seconds are measured). The rate of each second is printed while the test runs.

### Reading the output

Real output of a download (`-Reverse`):

```
[  1s] 9.46 Gbit/s  (omitted)
[  2s] 9.47 Gbit/s
 (lines in between left out)
[ 11s] 9.47 Gbit/s
DOWNLOAD (192.0.2.10:5201 -> this PC)  streams=1  measured=10.01s (first 1s omitted)
  per-second Gbit/s counted on this PC: (9.46) 9.47 9.46 9.46 9.39 9.45 9.45 9.42 9.42 9.43 9.47
  received on this PC: 9.44 Gbit/s   <-- receiver-side result
  server retransmits : 2019
  CPU used by this program: 9% of one core
RESULT dir=down streams=1 gbps=9.44 retrans=2019 window=auto len=131072 appbuf=262144 affinity=any prio=normal appcpu=9%
```

Real output of an upload (the per-second lines are left out):

```
UPLOAD (this PC -> 192.0.2.10:5201)  streams=1  measured=10.00s (first 1s omitted)
  per-second Gbit/s counted on this PC: (9.03) 9.16 9.19 9.19 9.19 9.14 9.09 9.12 9.14 9.11 9.14
  sent by this PC    : 9.15 Gbit/s (may include data still in send buffers)
  received by server : 9.15 Gbit/s   <-- receiver-side result
  CPU used by this program: 16% of one core
RESULT dir=up streams=1 gbps=9.15 retrans=n/a window=auto len=131072 appbuf=262144 affinity=any prio=normal appcpu=16%
```

- **The number to read is the line marked "receiver-side result".** For download it is what this PC received. For upload it is what the server received (`sent by this PC` is what was handed to the network, which can include data that has not arrived yet).
- `(omitted)` and the values in parentheses belong to the first `-Omit` seconds. That is the ramp-up of the connection, so it is left out of the result.
- `server retransmits` is how many times the server had to resend (download only).
- The last line, `RESULT ...`, is a one-line summary that is easy to parse from another script. Add `-Quiet` when you do that (the per-second lines go to the error stream).
- When something goes wrong, a single `ERROR: ...` line is printed and the exit code is 1.

### Options

For a normal measurement, `-Server`, `-Reverse`, `-Parallel` and `-Seconds` are all you need. The rest are there for narrowing down a problem.

| Option | Meaning | Default |
| --- | --- | --- |
| `-Server` | IPv4 address or host name of the server (required) | — |
| `-Port` | Server port | 5201 |
| `-Seconds` | How long to measure (not counting `-Omit`) | 10 |
| `-Omit` | Seconds at the start to leave out of the result | 1 |
| `-Parallel` | Number of parallel streams (1 to 128) | 1 |
| `-Reverse` | Measure download (without it, upload) | — |
| `-Quiet` | Do not print the per-second lines while the test runs | — |
| `-Window` | Socket buffer size on this PC, in bytes. 0 leaves it to Windows auto-tuning | 0 |
| `-ServerWindow` | Socket buffer size requested from the server (like iperf3 `-w`). 0 requests nothing | 0 |
| `-Len` | Block size the sender writes per call (like iperf3 `-l`) | 131072 |
| `-AppBuffer` | Size of the buffer this PC reads into per call (download only) | 262144 |
| `-Affinity` | Numbers of the logical processors the worker threads may run on (for example `16,17,18,19`). 0 to 63 only | any |
| `-HighPriority` | Run the worker threads at the highest thread priority | — |

### What it cannot do

This implements only a small part of the real iperf3.

- TCP only (no UDP).
- IPv4 only.
- Client only (it cannot act as a server).
- No simultaneous bidirectional test (`--bidir`), JSON output, authentication or bandwidth limit.

### Troubleshooting

| What you see | Cause and what to do |
| --- | --- |
| `connection refused by ...` | `iperf3 -s` is not running on the server, or the port is wrong |
| `could not connect to ... within 5 s` | The address is wrong, or a firewall on the way (including the server's own) is blocking the connection |
| `no reply from ... (is it an iperf3 server?)` | The connection was accepted but nothing answered. The port may belong to something other than iperf3 |
| `the server is busy running another test`, `connection reset by the server while starting` | The server is in the middle of another test. Try again when it has finished |
| `the server reported an error ... (iperf error 141, ...)` | Seen when `-ServerWindow` is given. A Linux server fails the whole test when its kernel does not grant the requested buffer size. Drop `-ServerWindow` |
| `the server was stopped while running the test`, `a data connection was lost ...` | The server's iperf3 stopped, or a connection broke, in the middle of the test |
| A PowerShell error about validating the argument of a parameter | An option value is out of range (for example `-Parallel 0`) |
| Garbled error text | This happens if non-ASCII characters are added to the script file. Windows PowerShell 5.1 misreads UTF-8 without a BOM. Keep the scripts ASCII |

## usb_lane_check.ps1: how fast is the USB link

A USB 10GbE adapter plugged into what you believe is a USB 3.2 Gen 2x2 (20 Gbps) port may in fact be linked at Gen 2 (10 Gbps). The standard Windows screens do not show this: the adapter's "link speed" is the speed of the LAN side. This script queries the USB hub for the per-lane speed and the lane count. It is read-only and changes nothing.

By default it looks for a device whose name contains "Realtek USB 10GbE".

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File usb_lane_check.ps1
```

For another device, pass its name as shown in Device Manager. Put `*` around a part of the name to match on that part only.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File usb_lane_check.ps1 -Name "*USB 10GbE*"
```

Real output for a 20 Gbps link (the middle of the `Hub` line is left out):

```
Device  : Realtek USB 10GbE Family Controller
Hub     : USB\ROOT_HUB30\...  port 17
Receive : 10 Gb/s x 2 lane(s), SuperSpeedPlus
Transmit: 10 Gb/s x 2 lane(s), SuperSpeedPlus
USB link: 20 Gb/s
```

- The number to read is the last line, `USB link`. 10 Gb/s x 2 lanes is 20 Gbps (Gen 2x2). 10 Gb/s x 1 lane is 10 Gbps (Gen 2).
- Exactly one device must match the name. When none matches, the names of the connected USB devices are listed. When several devices have the same name, their ids are listed; pass one of them with `-InstanceId "<id>"`.
- For a device linked below 10 Gbps it prints `USB link: no SuperSpeedPlus information (the device is probably linked below 10 Gbps)` (confirmed with USB 2.0 devices). It cannot tell 5 Gbps from anything slower.
- With `-Verbose` it also prints the raw bytes the hub returned.
- Reading the speed has been confirmed only with the device plugged directly into the PC's USB controller (at 10 and at 20 Gbps). Behind a USB hub it has been tried only with USB 2.0 devices.
- **Do not change the IOCTL number in the script by guesswork.** Nearby numbers reset the hub or re-enumerate a port.

## cpu_sample.ps1: CPU usage during a measurement

Samples the usage of every logical processor about once per second and lists the busiest ones. It is for checking whether some processor is saturated when the speed hits a ceiling. It is read-only.

Run it in a second window while a measurement is going (make the measurement a little longer than the recording).

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File cpu_sample.ps1 -Seconds 8 -Label "download"
```

Real output during a download (with `-Top 5`):

```
##### download: 8 samples over 8.0 s, 32 logical processors
--- Windows view: busiest logical processors  [group,number: avg% (max%)  DPC%  interrupt%  kernel%]
  0,8    avg  62% (max  79%)  DPC  12%  Intr   2%  Kernel  54%
  0,10   avg  39% (max  62%)  DPC   1%  Intr   3%  Kernel  32%
  0,12   avg  23% (max  31%)  DPC   0%  Intr   1%  Kernel  18%
  0,14   avg   9% (max  19%)  DPC   0%  Intr   0%  Kernel   7%
  0,24   avg   8% (max  26%)  DPC   0%  Intr   0%  Kernel   4%
  average of all processors: 5.1%   processors with avg >= 50%: 1
--- Hypervisor view (includes virtual machines): busiest logical processors  [avg% (max%)  guest%]
  Hv LP 8    avg  73% (max  80%)  guest  63%
  Hv LP 10   avg  49% (max  62%)  guest  42%
  (rest left out)
```

| Option | Meaning | Default |
| --- | --- | --- |
| `-Seconds` | How long to record | 10 |
| `-Label` | A name printed in the heading (only to tell runs apart) | `cpu` |
| `-Top` | How many of the busiest processors to list in each view | 8 |

- `0,8` means logical processor 8 of group 0. The 8 is what you pass to `-Affinity` of `iperf3_native.ps1`.
- `avg` is the average over the recording. `max` is the highest of the one-second values. `DPC` and `Intr` are the share spent in driver interrupt handling. `Kernel` is the share spent inside Windows itself.
- The "Hypervisor view" is printed only on PCs where a hypervisor is running (Hyper-V, WSL2, memory integrity and the like). It includes what runs inside virtual machines and is the more accurate of the two. On such PCs the "Windows view" can be off.
- **No processor at 100% does not rule out the CPU as the bottleneck.** One busy thread can move between processors: when I ran a loop that uses one whole processor, it showed up as 68% on one and 43% on another. Short stalls are also invisible in one-second averages.

## If download is slow, look here first

This is not about the scripts, but it cost me the most time. Windows has a feature called RSC (Receive Segment Coalescing) that combines received TCP segments into larger ones before the network stack processes them. On my PC it was not running, and download on 10GbE topped out at 7.4 Gbps.

This shows whether it is running (read-only, no administrator rights needed):

```powershell
Get-NetAdapterRsc | Format-List Name, IPv4*
```

If `IPv4OperationalState` is `False` and `IPv4FailureReason` is `NDISCompatibility`, one of the filter drivers bound to that NIC (drivers that sit between the NIC and Windows) is keeping RSC off. This lists what is bound:

```powershell
Get-NetAdapterBinding -Name "<the Name shown above>" -AllBindings | Format-Table DisplayName, ComponentID, Enabled -AutoSize
```

On my PC it was the VirtualBox bridged networking driver (`oracle_VBoxNetLwf`, displayed as "VirtualBox NDIS6 Bridged Networking Driver"). After unbinding it from the NIC and restarting the NIC, download went from 7.4 to 9.45 Gbps.

```powershell
# In an administrator PowerShell. Unbinding alone changed nothing; the NIC had to be restarted
# (the connection drops for a few seconds).
Disable-NetAdapterBinding -Name "<the Name shown above>" -ComponentID oracle_VBoxNetLwf
Restart-NetAdapter -Name "<the Name shown above>"
```

- If it worked, the first command now shows `IPv4OperationalState` as `True` and `IPv4FailureReason` as `NoFailure`.
- To undo it, run the same two lines with `Enable-NetAdapterBinding` in place of `Disable-NetAdapterBinding` (or tick the box again in the adapter's properties).
- After unbinding, VirtualBox bridged networking no longer works on that NIC (NAT and host-only still do). Whether a VirtualBox update binds it again has not been checked.
- If you do not use bridged networking, set "VirtualBox Bridged Networking" to "Don't install" on the "Custom Setup" page of the VirtualBox installer. Then the driver is not installed at all.
- This was confirmed only with VirtualBox 7.1.6 and one NIC (a USB 10GbE adapter without RSS).

## About these scripts

- The code was written by an AI (Claude Code). I have run the scripts on my own PC and checked that the results match those of the real iperf3.
- This is not an official iperf3 implementation. iperf3 is developed by ESnet (<https://github.com/esnet/iperf>). This repository contains no iperf3 code: it is a separate implementation of the protocol.
- Tested with: Windows 11 Pro, Windows PowerShell 5.1, a Realtek RTL8159 USB 10GbE adapter plugged directly into the chipset's USB 3.2 controller, and iperf3 3.16 on Ubuntu 24.04 as the server.
- No warranty.

## License

MIT License. See [LICENSE](LICENSE).
