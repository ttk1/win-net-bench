<#
.SYNOPSIS
Shows how fast a USB device is actually linked: speed per lane and number of lanes.

.DESCRIPTION
A USB 10GbE adapter plugged into what you believe is a USB 3.2 Gen 2x2 (20 Gbps) port may in
fact be linked at Gen 2 (10 Gbps). Windows does not show this (the adapter's "link speed" is the
speed of the LAN side). This script asks the USB hub the device hangs off and prints the speed
per lane, the number of lanes and the total, for example "USB link: 20 Gb/s".

It only reads. It sends one query to the hub:
IOCTL_USB_GET_NODE_CONNECTION_SUPERSPEEDPLUS_INFORMATION.

Tested with the device plugged directly into a port of the PC's own USB controller, linked at
10 and at 20 Gbps. For USB 2.0 devices the hub refuses the query (Win32 error 87), which is
reported as "no SuperSpeedPlus information". What it answers for a 5 Gbps link is not known.

.PARAMETER Name
The device's name as shown in Device Manager. Wildcards (*) are allowed. Exactly one connected
device must match. Default: "*Realtek USB 10GbE*".

.PARAMETER InstanceId
The device instance id, instead of -Name. Use it when several connected devices have the same
name: the error message for an ambiguous -Name lists the ids.

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File usb_lane_check.ps1

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File usb_lane_check.ps1 -Name "*USB 10GbE*"

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File usb_lane_check.ps1 -Verbose

Also prints the raw bytes the hub returned.

.NOTES
Works on Windows PowerShell 5.1 without administrator rights. Exit code is 0 on success and
1 on failure. Keep this file ASCII: Windows PowerShell 5.1 misreads UTF-8 without a BOM.
#>
[CmdletBinding()]
param(
  [Parameter(Position = 0)][string]$Name = '*Realtek USB 10GbE*',
  [string]$InstanceId = ''
)
$ErrorActionPreference = 'Stop'
# Load the module with verbose output off, so that -Verbose does not list every function it exports.
$verboseWanted = $VerbosePreference; $VerbosePreference = 'SilentlyContinue'
Import-Module PnpDevice
$VerbosePreference = $verboseWanted

Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public static class UsbHubQuery {
  const uint GENERIC_WRITE = 0x40000000, FILE_SHARE_WRITE = 0x2, OPEN_EXISTING = 3;

  // CTL_CODE(FILE_DEVICE_USB = 0x22, function 289, METHOD_BUFFERED, FILE_ANY_ACCESS), from usbioctl.h.
  // Do NOT change this number by guesswork: nearby function numbers reset the hub or cycle a port.
  // Checked against Microsoft's documentation of the IOCTL and of the structure below.
  const uint IOCTL_USB_GET_NODE_CONNECTION_SUPERSPEEDPLUS_INFORMATION = 0x00220484;

  // USB_NODE_CONNECTION_SUPERSPEEDPLUS_INFORMATION, six 32-bit fields:
  //   ConnectionIndex (port, 1-based), Length, RxSuperSpeedPlus, RxLaneCount, TxSuperSpeedPlus, TxLaneCount
  // The lane counts are zero-based (0 means one lane).
  public const int InfoSize = 24;

  [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
  static extern SafeFileHandle CreateFile(string fileName, uint desiredAccess, uint shareMode, IntPtr security,
    uint creationDisposition, uint flags, IntPtr template);
  [DllImport("kernel32.dll", SetLastError = true)]
  static extern bool DeviceIoControl(SafeFileHandle device, uint code, byte[] input, int inputSize,
    byte[] output, int outputSize, out int returned, IntPtr overlapped);

  static string Win32Text(int error) { return error + ": " + new Win32Exception(error).Message; }

  // Returns the 24 bytes of the structure, or null when the hub has no SuperSpeedPlus information
  // for the port.
  public static byte[] SuperSpeedPlusInfo(string hubPath, uint port) {
    // Opened the same way USBView opens a hub. No administrator rights are needed.
    using (SafeFileHandle hub = CreateFile(hubPath, GENERIC_WRITE, FILE_SHARE_WRITE, IntPtr.Zero, OPEN_EXISTING, 0, IntPtr.Zero)) {
      if (hub.IsInvalid) throw new Exception("could not open the USB hub (Win32 error " + Win32Text(Marshal.GetLastWin32Error()) + ")");
      byte[] info = new byte[InfoSize];
      BitConverter.GetBytes(port).CopyTo(info, 0);
      BitConverter.GetBytes((uint)InfoSize).CopyTo(info, 4);
      int returned;
      if (!DeviceIoControl(hub, IOCTL_USB_GET_NODE_CONNECTION_SUPERSPEEDPLUS_INFORMATION, info, InfoSize, info, InfoSize,
                           out returned, IntPtr.Zero)) {
        int error = Marshal.GetLastWin32Error();
        // ERROR_INVALID_PARAMETER is what the hub answered for ports without a SuperSpeedPlus link
        // (seen with USB 2.0 devices). That is a result, not a failure.
        if (error == 87) return null;
        throw new Exception("the hub did not answer the query (Win32 error " + Win32Text(error) + ")");
      }
      if (returned != InfoSize) throw new Exception("the hub returned " + returned + " bytes instead of " + InfoSize);
      return info;
    }
  }
}
'@

function Stop-WithError([string]$message) { [Console]::Error.WriteLine('ERROR: ' + $message); exit 1 }

# One lane's speed attribute (USB 3.2 "sublink speed attribute"): bits 4-5 = unit, 14-15 = protocol, 16-31 = value.
function Read-Lane([uint32]$attr) {
  $bitsPerSecond = [double](($attr -shr 16) -band 0xFFFF) * [Math]::Pow(1000, ($attr -shr 4) -band 3)
  [pscustomobject]@{
    Gbps     = $bitsPerSecond / 1e9
    Protocol = @('SuperSpeed', 'SuperSpeedPlus', 'reserved', 'reserved')[($attr -shr 14) -band 3]
  }
}
function Format-Gbps([double]$v) { ('{0:0.##} Gb/s' -f $v) }

try {
  if ($InstanceId) {
    $found = @(Get-PnpDevice -PresentOnly -InstanceId $InstanceId -ErrorAction SilentlyContinue)
    if ($found.Count -ne 1) { Stop-WithError "no connected device has the instance id '$InstanceId'" }
  } else {
    $found = @(Get-PnpDevice -PresentOnly -FriendlyName $Name -ErrorAction SilentlyContinue)
    if ($found.Count -eq 0) {
      $hint = @(Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -like 'USB\VID_*' -and $_.FriendlyName } |
        Sort-Object FriendlyName -Unique | Select-Object -First 30 | ForEach-Object { '  ' + $_.FriendlyName })
      Stop-WithError ("no connected device matches '$Name'.`n" +
        "Connected USB devices (pass one of these names, or a part of it between *, with -Name):`n" + ($hint -join "`n"))
    }
    if ($found.Count -gt 1) {
      $list = @($found | Select-Object -First 30 | ForEach-Object { '  ' + $_.FriendlyName + '   [' + $_.InstanceId + ']' })
      Stop-WithError ("$($found.Count) connected devices match '$Name'.`n" +
        "Make -Name more specific, or pass the id in brackets with -InstanceId:`n" + ($list -join "`n"))
    }
  }
  $device = $found[0]
  # A function of a composite device ("...&MI_00\...") hangs off the composite device, not off the hub.
  # Step up to the device that owns the hub port.
  $portDeviceId = $device.InstanceId
  while ($portDeviceId -match '^USB\\[^\\]*&MI_[0-9A-Fa-f]{2}\\') {
    $portDeviceId = (Get-PnpDeviceProperty -InstanceId $portDeviceId -KeyName DEVPKEY_Device_Parent).Data
  }
  $hubId = (Get-PnpDeviceProperty -InstanceId $portDeviceId -KeyName DEVPKEY_Device_Parent).Data
  if ($hubId -notlike 'USB\*') {
    Stop-WithError "'$($device.FriendlyName)' is not attached directly to a USB hub port (its parent is $hubId)"
  }

  # The port number on the hub. Windows reports it twice; if the two disagree, do not guess.
  $port = $null
  $address = (Get-PnpDeviceProperty -InstanceId $portDeviceId -KeyName DEVPKEY_Device_Address -ErrorAction SilentlyContinue).Data
  if ($address -is [uint32] -or $address -is [int]) { $port = [uint32]$address }
  $location = (Get-PnpDeviceProperty -InstanceId $portDeviceId -KeyName DEVPKEY_Device_LocationInfo -ErrorAction SilentlyContinue).Data
  if ($location -match 'Port_#(\d+)') {
    $fromLocation = [uint32]$Matches[1]
    if ($port -eq $null) { $port = $fromLocation }
    elseif ($port -ne $fromLocation) { Stop-WithError "Windows reports two different port numbers for the device ($port and $fromLocation)" }
  }
  if ($port -eq $null -or $port -lt 1) { Stop-WithError "could not find the hub port number of '$($device.FriendlyName)'" }

  # Device interface path of the hub: the instance id with '#' for '\', plus GUID_DEVINTERFACE_USB_HUB.
  $hubPath = '\\?\' + ($hubId -replace '\\', '#') + '#{f18a0e88-c30c-11d0-8815-00a0c906bed8}'
  $info = [UsbHubQuery]::SuperSpeedPlusInfo($hubPath, $port)
} catch {
  $e = $_.Exception
  while ($e.InnerException) { $e = $e.InnerException }
  Stop-WithError $e.Message
}

"Device  : $($device.FriendlyName)"
"Hub     : $hubId  port $port"
$rxAttr = 0; $txAttr = 0
if ($info) {
  Write-Verbose ('raw bytes: ' + (($info | ForEach-Object { $_.ToString('X2') }) -join ' '))
  $rxAttr = [BitConverter]::ToUInt32($info, 8);  $rxLanes = [BitConverter]::ToUInt32($info, 12) + 1
  $txAttr = [BitConverter]::ToUInt32($info, 16); $txLanes = [BitConverter]::ToUInt32($info, 20) + 1
}
if ($rxAttr -eq 0 -and $txAttr -eq 0) {
  # Seen with USB 2.0 devices. A hub driver that does not know the query might answer the same way.
  "USB link: no SuperSpeedPlus information (the device is probably linked below 10 Gbps)"
  exit 0
}
$rx = Read-Lane $rxAttr; $tx = Read-Lane $txAttr
"Receive : $(Format-Gbps $rx.Gbps) x $rxLanes lane(s), $($rx.Protocol)"
"Transmit: $(Format-Gbps $tx.Gbps) x $txLanes lane(s), $($tx.Protocol)"
$rxTotal = $rx.Gbps * $rxLanes; $txTotal = $tx.Gbps * $txLanes
if ($rxTotal -eq $txTotal) { "USB link: $(Format-Gbps $rxTotal)" }
else { "USB link: receive $(Format-Gbps $rxTotal), transmit $(Format-Gbps $txTotal)" }
