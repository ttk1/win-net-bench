<#
.SYNOPSIS
Records the usage of every logical processor for a few seconds and prints the busiest ones.

.DESCRIPTION
For checking whether one processor is saturated while a network test is running. It only reads
performance counters. Run it in a second window while the measurement is going.

It takes a snapshot of the raw counters about once per second and computes the usage from the
differences, so the numbers stay correct even when a snapshot is late.

Two views are printed:
  Windows view     what Windows itself sees. On a PC where a hypervisor is running (Hyper-V,
                   WSL2, memory integrity) this does not include virtual machines and can be
                   inaccurate.
  Hypervisor view  printed only when a hypervisor is running. It includes everything, virtual
                   machines too, so prefer it when it is there.

Processors are named "group,number" (for example "0,16"). The number is what
iperf3_native.ps1 -Affinity takes.

No processor at 100% does not rule out the CPU as the bottleneck: these are averages over about
one second, so short stalls do not show up.

.PARAMETER Seconds
How long to record. Default 10.

.PARAMETER Label
A name printed in the heading, to tell runs apart.

.PARAMETER Top
How many of the busiest processors to list in each view. Default 8.

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File cpu_sample.ps1 -Seconds 10 -Label "download"

.NOTES
Works on Windows PowerShell 5.1 without administrator rights. Keep this file ASCII.
The counters are read through WMI classes whose names do not depend on the display language
(the performance counter names themselves are translated on non-English Windows).
#>
[CmdletBinding(PositionalBinding = $false)]
param(
  [ValidateRange(1, 3600)][int]$Seconds = 10,
  [string]$Label = 'cpu',
  [ValidateRange(1, 256)][int]$Top = 8
)
$ErrorActionPreference = 'Stop'

function Get-Snapshot {
  $snap = @{ Root = @{}; Hv = @{} }
  foreach ($c in (Get-CimInstance Win32_PerfRawData_Counters_ProcessorInformation)) {
    if ($c.Name -notmatch '_Total') { $snap.Root[$c.Name] = $c }
  }
  # This class exists only when a hypervisor is running.
  $hv = Get-CimInstance Win32_PerfRawData_HvStats_HyperVHypervisorLogicalProcessor -ErrorAction SilentlyContinue
  foreach ($c in $hv) { if ($c.Name -notmatch '_Total') { $snap.Hv[$c.Name] = $c } }
  $snap
}

function Limit([double]$v) { [Math]::Max(0.0, [Math]::Min(100.0, $v)) }

# Usage between two snapshots, per processor.
function Get-RootUsage($a, $b) {
  $out = @{}
  foreach ($name in $b.Root.Keys) {
    $x = $a.Root[$name]; $y = $b.Root[$name]
    if (-not $x) { continue }
    $dt = [double]($y.Timestamp_Sys100NS - $x.Timestamp_Sys100NS)
    if ($dt -le 0) { continue }
    # PercentProcessorTime is an inverse counter: its raw value is the idle time.
    $out[$name] = @{
      Cpu  = Limit (100 * (1 - ($y.PercentProcessorTime - $x.PercentProcessorTime) / $dt))
      Dpc  = Limit (100 * ($y.PercentDPCTime - $x.PercentDPCTime) / $dt)
      Intr = Limit (100 * ($y.PercentInterruptTime - $x.PercentInterruptTime) / $dt)
      Priv = Limit (100 * ($y.PercentPrivilegedTime - $x.PercentPrivilegedTime) / $dt)
    }
  }
  $out
}
function Get-HvUsage($a, $b) {
  $out = @{}
  foreach ($name in $b.Hv.Keys) {
    $x = $a.Hv[$name]; $y = $b.Hv[$name]
    if (-not $x) { continue }
    # These counters come with their own time base.
    $base = [double]($y.PercentTotalRunTime_Base - $x.PercentTotalRunTime_Base)
    if ($base -le 0) { continue }
    $out[$name] = @{
      Total = Limit (100 * ($y.PercentTotalRunTime - $x.PercentTotalRunTime) / $base)
      Guest = Limit (100 * ($y.PercentGuestRunTime - $x.PercentGuestRunTime) / $base)
    }
  }
  $out
}

# The first snapshot is slow (WMI warms up), so take it before the clock starts. Otherwise the first
# interval would be a fraction of a second, and its "usage" would mostly be this script starting up.
$first = Get-Snapshot
$clock = [Diagnostics.Stopwatch]::StartNew()
$prev = $first; $prevMs = 0
$rootMax = @{}; $hvMax = @{}
for ($i = 1; $i -le $Seconds; $i++) {
  $wait = $i * 1000 - $clock.ElapsedMilliseconds          # aim at whole seconds, whatever a snapshot costs
  if ($wait -gt 0) { Start-Sleep -Milliseconds $wait }
  $now = Get-Snapshot
  $nowMs = $clock.ElapsedMilliseconds
  # A much shorter interval (a late snapshot followed by an on-time one) would exaggerate the maximum.
  if ($nowMs - $prevMs -ge 500) {
    $r = Get-RootUsage $prev $now
    foreach ($name in $r.Keys) { if (-not $rootMax.ContainsKey($name) -or $r[$name].Cpu -gt $rootMax[$name]) { $rootMax[$name] = $r[$name].Cpu } }
    $h = Get-HvUsage $prev $now
    foreach ($name in $h.Keys) { if (-not $hvMax.ContainsKey($name) -or $h[$name].Total -gt $hvMax[$name]) { $hvMax[$name] = $h[$name].Total } }
  }
  $prev = $now; $prevMs = $nowMs
}
$elapsed = $clock.Elapsed.TotalSeconds
# The averages come from the first and the last snapshot, so they cover the whole period exactly.
$rootAvg = Get-RootUsage $first $prev
$hvAvg = Get-HvUsage $first $prev

"##### ${Label}: $Seconds samples over $($elapsed.ToString('F1')) s, $($rootAvg.Count) logical processors"
"--- Windows view: busiest logical processors  [group,number: avg% (max%)  DPC%  interrupt%  kernel%]"
$rootAvg.GetEnumerator() | Sort-Object { $_.Value.Cpu } -Descending | Select-Object -First $Top | ForEach-Object {
  "  {0,-6} avg {1,3:N0}% (max {2,3:N0}%)  DPC {3,3:N0}%  Intr {4,3:N0}%  Kernel {5,3:N0}%" -f `
    $_.Key, $_.Value.Cpu, $rootMax[$_.Key], $_.Value.Dpc, $_.Value.Intr, $_.Value.Priv
}
$all = @($rootAvg.Values | ForEach-Object { $_.Cpu })
"  average of all processors: {0:N1}%   processors with avg >= 50%: {1}" -f `
  ($all | Measure-Object -Average).Average, @($all | Where-Object { $_ -ge 50 }).Count
if ($hvAvg.Count -gt 0) {
  "--- Hypervisor view (includes virtual machines): busiest logical processors  [avg% (max%)  guest%]"
  $hvAvg.GetEnumerator() | Sort-Object { $_.Value.Total } -Descending | Select-Object -First $Top | ForEach-Object {
    "  {0,-10} avg {1,3:N0}% (max {2,3:N0}%)  guest {3,3:N0}%" -f $_.Key, $_.Value.Total, $hvMax[$_.Key], $_.Value.Guest
  }
  $allHv = @($hvAvg.Values | ForEach-Object { $_.Total })
  "  average of all processors: {0:N1}%   processors with avg >= 50%: {1}" -f `
    ($allHv | Measure-Object -Average).Average, @($allHv | Where-Object { $_ -ge 50 }).Count
} else {
  "--- Hypervisor view: not available (no hypervisor is running)"
}
