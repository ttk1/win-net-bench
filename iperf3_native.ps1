<#
.SYNOPSIS
A minimal iperf3-compatible TCP client that runs natively on Windows.

.DESCRIPTION
Measures upload or download speed against an ordinary "iperf3 -s" server, using only the .NET
sockets that ship with Windows. Nothing is installed or downloaded. It connects to the given
server and port only.

Why: ESnet does not distribute Windows binaries of iperf3, and running iperf3 inside WSL2 puts
the Hyper-V virtual switch (and the WSL2 clock) between the test and the NIC, which can skew
the result.

Read the receiver-side rate. For download it is counted on this PC. For upload it is what the
server reports. The last line ("RESULT ...") is a one-line summary that is easy to parse.
While the test runs, the rate of each second is written to the error stream (use -Quiet to
turn that off).

Only a small part of iperf3 is implemented: TCP, IPv4, client side. No UDP, --bidir, JSON
output, authentication or bandwidth limit.

This is not an official iperf3 implementation. iperf3 is developed by ESnet.

.PARAMETER Server
Address of the iperf3 server: an IPv4 address, or a host name that resolves to one.

.PARAMETER Port
TCP port of the server. Default 5201.

.PARAMETER Seconds
How long to measure, not counting -Omit. Default 10.

.PARAMETER Omit
Seconds at the start that are left out of the result (TCP slow start). Default 1.
The test therefore runs for -Omit plus -Seconds.

.PARAMETER Parallel
Number of parallel streams (1 to 128). Default 1.

.PARAMETER Reverse
Measure download (the server sends, this PC receives). Without it, upload.

.PARAMETER Window
Socket buffer size (SO_RCVBUF and SO_SNDBUF) on this PC, in bytes. 0 (default) leaves it to
Windows auto-tuning.

.PARAMETER ServerWindow
Socket buffer size requested from the server, in bytes (like "iperf3 -w"). 0 (default) asks
for nothing. A Linux server fails the whole test when its kernel does not grant the size.

.PARAMETER Len
Block size the sender writes per call, in bytes (like "iperf3 -l"). Default 131072.

.PARAMETER AppBuffer
Size of the buffer this PC reads into per call, in bytes. Download only. Default 262144.

.PARAMETER Affinity
Logical processors the worker threads may run on, for example "16,17,18,19". Default: any.
Only processors 0 to 63 of the first processor group can be named.

.PARAMETER HighPriority
Run the worker threads at the highest thread priority.

.PARAMETER Quiet
Do not print the per-second progress lines while the test runs.

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File iperf3_native.ps1 -Server 192.0.2.10

Upload (this PC to the server) for 10 seconds.

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File iperf3_native.ps1 -Server 192.0.2.10 -Reverse -Parallel 4 -Seconds 20

Download with 4 parallel streams for 20 seconds.

.NOTES
Works on Windows PowerShell 5.1 without administrator rights. Exit code is 0 on success and
1 on failure. Keep this file ASCII: Windows PowerShell 5.1 misreads UTF-8 without a BOM.
The embedded C# has to stay within what Add-Type compiles on 5.1 (roughly C# 5).
#>
[CmdletBinding(PositionalBinding = $false)]
param(
  [Parameter(Mandatory = $true, Position = 0)][string]$Server,
  [ValidateRange(1, 65535)][int]$Port = 5201,
  [ValidateRange(1, 86400)][int]$Seconds = 10,
  [ValidateRange(0, 600)][int]$Omit = 1,
  [ValidateRange(1, 128)][int]$Parallel = 1,
  [switch]$Reverse,
  [ValidateRange(0, 536870912)][int]$Window = 0,
  [ValidateRange(0, 536870912)][int]$ServerWindow = 0,
  [ValidateRange(1, 1048576)][int]$Len = 131072,
  [ValidateRange(1, 16777216)][int]$AppBuffer = 262144,
  [ValidatePattern('^\s*(\d+\s*(,\s*\d+\s*)*)?$')][string]$Affinity = '',
  [switch]$HighPriority,
  [switch]$Quiet
)
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

public sealed class Iperf3Native {
  // Control-channel states, from iperf_api.h. The server sends one byte per state change.
  const int TEST_START = 1, TEST_RUNNING = 2, TEST_END = 4, PARAM_EXCHANGE = 9, CREATE_STREAMS = 10,
            SERVER_TERMINATE = 11, EXCHANGE_RESULTS = 13, DISPLAY_RESULTS = 14, IPERF_DONE = 16,
            ACCESS_DENIED = -1, SERVER_ERROR = -2;
  const int COOKIE_SIZE = 37;              // 36 characters + NUL, as in iperf3
  const int CONNECT_TIMEOUT_MS = 5000;     // do not sit silent for the ~21 s Windows default
  const int CONTROL_TIMEOUT_MS = 15000;    // longest wait for the server's next control byte
  const int MAX_JSON_BYTES = 4 * 1024 * 1024;   // refuse absurd lengths from a broken server
  const int JOIN_TIMEOUT_MS = 2000;

  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentThread();
  [DllImport("kernel32.dll", SetLastError = true)]
  static extern UIntPtr SetThreadAffinityMask(IntPtr thread, UIntPtr mask);

  // Settings (filled in by the PowerShell part, which also validates the ranges).
  public string Host;
  public int Port, Seconds, Omit, Parallel, Window, ServerWindow, Len, AppBuffer;
  public bool Reverse, HighPriority, Quiet;
  public ulong AffinityMask;
  public string ServerJson = "";           // the server's raw result, for -Verbose

  IPEndPoint endpoint;                     // resolved once, so every connection goes to the same host
  long[] counts;                           // bytes moved per stream: written by workers, read by the timer
  long[] countsAtOmit;
  volatile bool stopSending;
  volatile bool finishing;                 // set when the test is over: worker exits after this are normal
  int lostWorkers;                         // workers that ended while the test was still running
  string firstWorkerError;
  int affinityError;                       // Win32 error of SetThreadAffinityMask, 0 = none

  // What the timer measured.
  readonly List<double> perSecond = new List<double>();
  double measuredSeconds, appCpu;
  long measuredBytes;

  static string F(double v, string fmt) { return v.ToString(fmt, CultureInfo.InvariantCulture); }
  string Target() { return endpoint.Address + ":" + endpoint.Port; }

  // ---- errors a user can act on ----
  Exception Friendly(SocketException e, string doing) {
    switch (e.SocketErrorCode) {
      case SocketError.ConnectionRefused:
        return new Exception("connection refused by " + Target() + ": is 'iperf3 -s' running there, on this port?");
      case SocketError.TimedOut:
        return new Exception("no reply from " + Target() + " while " + doing + " (is it an iperf3 server?)");
      case SocketError.ConnectionReset:
      case SocketError.ConnectionAborted:
        return new Exception("connection reset by the server while " + doing
          + " (it may be busy with another test, or it is not an iperf3 server)");
      case SocketError.NetworkUnreachable:
      case SocketError.HostUnreachable:
        return new Exception(Target() + " is unreachable (check the address and the network)");
      default:
        return new Exception("network error while " + doing + ": " + e.Message + " (" + e.SocketErrorCode + ")");
    }
  }

  void Resolve() {
    IPAddress ip;
    if (IPAddress.TryParse(Host, out ip)) {
      if (ip.AddressFamily != AddressFamily.InterNetwork)
        throw new Exception("'" + Host + "' is not an IPv4 address (this client is IPv4 only)");
    } else {
      IPAddress[] all;
      try { all = Dns.GetHostAddresses(Host); }
      catch (SocketException) { throw new Exception("cannot resolve host name '" + Host + "'"); }
      ip = null;
      foreach (IPAddress a in all) if (a.AddressFamily == AddressFamily.InterNetwork) { ip = a; break; }
      if (ip == null) throw new Exception("no IPv4 address found for '" + Host + "' (this client is IPv4 only)");
    }
    endpoint = new IPEndPoint(ip, Port);
  }

  Socket Connect(bool data) {
    Socket s = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);
    try {
      // Buffer sizes have to be set before connecting: they decide the TCP window scale.
      if (data && Window > 0) { s.ReceiveBufferSize = Window; s.SendBufferSize = Window; }
      if (!data) { s.NoDelay = true; s.ReceiveTimeout = CONTROL_TIMEOUT_MS; }
      IAsyncResult ar = s.BeginConnect(endpoint, null, null);
      if (!ar.AsyncWaitHandle.WaitOne(CONNECT_TIMEOUT_MS))
        throw new Exception("could not connect to " + Target() + " within " + (CONNECT_TIMEOUT_MS / 1000)
          + " s (wrong address, or a firewall is dropping the packets?)");
      try { s.EndConnect(ar); } catch (SocketException e) { throw Friendly(e, "connecting"); }
      return s;
    } catch (Exception) { s.Close(); throw; }
  }

  // ---- control channel ----
  void ReadFull(Socket s, byte[] b, int n, string doing) {
    int off = 0;
    while (off < n) {
      int r;
      try { r = s.Receive(b, off, n - off, SocketFlags.None); }
      catch (SocketException e) { throw Friendly(e, doing); }
      if (r <= 0) throw new Exception("the server closed the control connection while " + doing);
      off += r;
    }
  }
  int ReadState(Socket s, string doing) { byte[] b = new byte[1]; ReadFull(s, b, 1, doing); return (sbyte)b[0]; }
  void SendAll(Socket s, byte[] b, string doing) {
    try { s.Send(b); } catch (SocketException e) { throw Friendly(e, doing); }
  }
  void SendState(Socket s, int state, string doing) { SendAll(s, new byte[] { (byte)state }, doing); }
  void SendJson(Socket s, string json, string doing) {     // 4-byte big-endian length, then the JSON text
    byte[] d = Encoding.ASCII.GetBytes(json);
    SendAll(s, new byte[] { (byte)(d.Length >> 24), (byte)(d.Length >> 16), (byte)(d.Length >> 8), (byte)d.Length }, doing);
    SendAll(s, d, doing);
  }
  string RecvJson(Socket s, string doing) {
    byte[] l = new byte[4]; ReadFull(s, l, 4, doing);
    int n = (l[0] << 24) | (l[1] << 16) | (l[2] << 8) | l[3];
    if (n <= 0 || n > MAX_JSON_BYTES) throw new Exception("unexpected reply from the server (bad length " + n + ")");
    byte[] d = new byte[n]; ReadFull(s, d, n, doing);
    return Encoding.ASCII.GetString(d);
  }

  // After SERVER_ERROR the server sends its error number and errno, 4 bytes each, big-endian.
  static string ReadServerErrorCodes(Socket s) {
    try {
      s.ReceiveTimeout = 1000;
      byte[] b = new byte[8]; int got = 0;
      while (got < 8) { int r = s.Receive(b, got, 8 - got, SocketFlags.None); if (r <= 0) break; got += r; }
      if (got < 4) return "";
      string text = "iperf error " + ((b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]);
      if (got == 8) text += ", errno " + ((b[4] << 24) | (b[5] << 16) | (b[6] << 8) | b[7]);
      return " (" + text + ")";
    } catch (SocketException) { return ""; }
  }

  // The server walks through the states in a fixed order. Anything else means trouble.
  const int NOTHING = int.MinValue;        // "no state is expected now" (while the test is running)
  void Expect(Socket ctrl, int got, int expected, string doing) {
    if (got == expected) return;
    if (got == ACCESS_DENIED) throw new Exception("the server is busy running another test; try again later");
    if (got == SERVER_TERMINATE) throw new Exception("the server was stopped while " + doing);
    if (got == SERVER_ERROR)
      throw new Exception("the server reported an error while " + doing + ReadServerErrorCodes(ctrl)
        + (ServerWindow > 0 ? "; its kernel may have refused the -ServerWindow size, try without it" : ""));
    throw new Exception("unexpected reply (state " + got + (expected == NOTHING ? "" : ", expected " + expected)
      + ") while " + doing + ": is " + Target() + " an iperf3 server?");
  }

  // ---- data workers: one thread per stream, blocking socket calls ----
  long Total() { long t = 0; for (int i = 0; i < counts.Length; i++) t += Interlocked.Read(ref counts[i]); return t; }

  void PrepareThread() {
    if (AffinityMask != 0) {
      Thread.BeginThreadAffinity();
      if (SetThreadAffinityMask(GetCurrentThread(), (UIntPtr)AffinityMask) == UIntPtr.Zero)
        Interlocked.CompareExchange(ref affinityError, Marshal.GetLastWin32Error(), 0);
    }
    if (HighPriority) Thread.CurrentThread.Priority = ThreadPriority.Highest;
  }
  void WorkerEnded(Exception e) {
    if (finishing) return;                       // the test is over: closing sockets ends the workers
    if (e != null) Interlocked.CompareExchange(ref firstWorkerError, e.Message, null);
    Interlocked.Increment(ref lostWorkers);
  }
  void ReceiveLoop(Socket s, int idx) {
    Exception error = null;
    try {
      PrepareThread();
      byte[] buf = new byte[AppBuffer];
      while (true) {
        int r = s.Receive(buf, 0, buf.Length, SocketFlags.None);
        if (r <= 0) break;
        Interlocked.Add(ref counts[idx], r);
      }
    } catch (Exception e) { error = e; }
    WorkerEnded(error);
  }
  void SendLoop(Socket s, int idx) {
    Exception error = null;
    try {
      PrepareThread();
      byte[] buf = new byte[Len];
      while (!stopSending) {
        int r = s.Send(buf, 0, buf.Length, SocketFlags.None);
        Interlocked.Add(ref counts[idx], r);
      }
    } catch (Exception e) { error = e; }
    WorkerEnded(error);
  }

  // ---- the pieces of one test ----
  static byte[] NewCookie() {
    const string alphabet = "abcdefghijklmnopqrstuvwxyz234567";   // 32 characters, so "& 31" has no bias
    byte[] random = new byte[COOKIE_SIZE - 1];
    using (RNGCryptoServiceProvider rng = new RNGCryptoServiceProvider()) rng.GetBytes(random);
    byte[] cookie = new byte[COOKIE_SIZE];
    for (int i = 0; i < random.Length; i++) cookie[i] = (byte)alphabet[random[i] & 31];
    return cookie;
  }

  string ParamsJson() {
    // "omit" and "time" as in the real client: the server restarts its counters after the omit
    // period, so its result covers the same window as ours. The server only checks that
    // "client_version" is present; 3.16 is the version this client was written and tested against.
    return "{\"tcp\":true,\"omit\":" + Omit + ",\"time\":" + Seconds + ",\"parallel\":" + Parallel
      + (Reverse ? ",\"reverse\":true" : "") + (ServerWindow > 0 ? ",\"window\":" + ServerWindow : "")
      + ",\"len\":" + Len + ",\"pacing_timer\":1000,\"client_version\":\"3.16\"}";
  }

  string ResultsJson() {
    // The server insists on these keys. It only uses them for its own display.
    StringBuilder r = new StringBuilder("{\"cpu_util_total\":0,\"cpu_util_user\":0,\"cpu_util_system\":0");
    r.Append(",\"sender_has_retransmits\":").Append(Reverse ? -1 : 0).Append(",\"streams\":[");
    for (int i = 0; i < Parallel; i++) {
      int id = (i == 0) ? 1 : i + 2;                     // iperf3 numbers its streams 1,3,4,5,...
      long bytes = Interlocked.Read(ref counts[i]) - countsAtOmit[i];
      r.Append(i > 0 ? "," : "").Append("{\"id\":").Append(id).Append(",\"bytes\":").Append(bytes)
       .Append(",\"retransmits\":-1,\"jitter\":0,\"errors\":0,\"packets\":0,\"start_time\":0,\"end_time\":")
       .Append(F(measuredSeconds, "F3")).Append("}");
    }
    return r.Append("]}").ToString();
  }

  // The client owns the clock: run for Omit + Seconds, sampling once per second.
  void Measure(Socket ctrl) {
    int totalSeconds = Omit + Seconds;
    Stopwatch sw = Stopwatch.StartNew();
    Process me = Process.GetCurrentProcess();
    TimeSpan cpuAtOmit = me.TotalProcessorTime;
    long prev = Total(), atOmit = prev; double prevT = 0, tOmit = 0;
    // With -Omit 0 the measured window starts here (the workers may already have moved a little).
    for (int i = 0; i < Parallel; i++) countsAtOmit[i] = Interlocked.Read(ref counts[i]);
    for (int sec = 1; sec <= totalSeconds; sec++) {
      while (sw.Elapsed.TotalSeconds < sec) {
        Thread.Sleep(10);
        // A byte on the control channel now means the server gave up (error, or it was stopped).
        if (ctrl.Poll(0, SelectMode.SelectRead)) Expect(ctrl, ReadState(ctrl, "running the test"), NOTHING, "running the test");
        if (Thread.VolatileRead(ref lostWorkers) > 0)
          throw new Exception("a data connection was lost after " + F(sw.Elapsed.TotalSeconds, "F1") + " s"
            + (firstWorkerError != null ? ": " + firstWorkerError : ""));
      }
      double now = sw.Elapsed.TotalSeconds; long cur = Total();
      double rate = (cur - prev) * 8.0 / (now - prevT) / 1e9;
      perSecond.Add(rate);
      if (!Quiet) Console.Error.WriteLine("[" + sec.ToString().PadLeft(3) + "s] " + F(rate, "F2") + " Gbit/s" + (sec <= Omit ? "  (omitted)" : ""));
      prev = cur; prevT = now;
      if (sec == Omit) {
        atOmit = cur; tOmit = now; me.Refresh(); cpuAtOmit = me.TotalProcessorTime;
        for (int i = 0; i < Parallel; i++) countsAtOmit[i] = Interlocked.Read(ref counts[i]);
      }
    }
    measuredSeconds = prevT - tOmit; measuredBytes = prev - atOmit;
    me.Refresh(); appCpu = (me.TotalProcessorTime - cpuAtOmit).TotalSeconds / measuredSeconds;
  }

  public string Run() {
    if (Parallel < 1 || Seconds < 1 || Omit < 0 || Len < 1 || AppBuffer < 1) throw new ArgumentException("a setting is out of range");
    Resolve();
    byte[] cookie = NewCookie();                         // the same cookie goes out on every connection
    counts = new long[Parallel]; countsAtOmit = new long[Parallel];
    List<Socket> data = new List<Socket>();
    List<Thread> workers = new List<Thread>();
    Socket ctrl = null;
    try {
      ctrl = Connect(false);
      SendAll(ctrl, cookie, "starting");
      Expect(ctrl, ReadState(ctrl, "starting"), PARAM_EXCHANGE, "starting");
      SendJson(ctrl, ParamsJson(), "sending the test settings");
      Expect(ctrl, ReadState(ctrl, "sending the test settings"), CREATE_STREAMS, "sending the test settings");
      for (int i = 0; i < Parallel; i++) {
        Socket d = Connect(true); data.Add(d);
        SendAll(d, cookie, "opening the data connections");
      }
      Expect(ctrl, ReadState(ctrl, "opening the data connections"), TEST_START, "opening the data connections");
      for (int i = 0; i < Parallel; i++) {
        Socket d = data[i]; int idx = i;                 // fresh variables per loop: the delegates capture them
        Thread t = Reverse ? new Thread(delegate() { ReceiveLoop(d, idx); }) : new Thread(delegate() { SendLoop(d, idx); });
        t.IsBackground = true; t.Start(); workers.Add(t);
      }
      Expect(ctrl, ReadState(ctrl, "starting the test"), TEST_RUNNING, "starting the test");
      Measure(ctrl);
      finishing = true; stopSending = true;
      SendState(ctrl, TEST_END, "ending the test");
      Expect(ctrl, ReadState(ctrl, "ending the test"), EXCHANGE_RESULTS, "ending the test");
      SendJson(ctrl, ResultsJson(), "sending the result");
      ServerJson = RecvJson(ctrl, "reading the server's result");
      Expect(ctrl, ReadState(ctrl, "reading the server's result"), DISPLAY_RESULTS, "reading the server's result");
      SendState(ctrl, IPERF_DONE, "finishing");
    } finally {
      finishing = true; stopSending = true;
      foreach (Socket d in data) { try { d.Close(); } catch (Exception) { } }
      if (ctrl != null) { try { ctrl.Close(); } catch (Exception) { } }
      foreach (Thread t in workers) t.Join(JOIN_TIMEOUT_MS);
    }
    return Report();
  }

  // The server's result is JSON, but the .NET Framework has no small built-in JSON parser, so the
  // few numbers needed are picked out by key. That is safe here: iperf3 writes plain integers and
  // decimals, and none of these key names is a suffix of another key.
  static List<double> Numbers(string json, string key) {
    List<double> found = new List<double>();
    foreach (Match m in Regex.Matches(json, "\"" + key + "\":\\s*(-?[0-9][0-9.eE+-]*)")) {
      double v;
      if (!double.TryParse(m.Groups[1].Value, NumberStyles.Float, CultureInfo.InvariantCulture, out v))
        throw new Exception("malformed result from the server");
      found.Add(v);
    }
    return found;
  }

  string Report() {
    double serverBytes = 0; foreach (double v in Numbers(ServerJson, "bytes")) serverBytes += v;
    double retransmits = 0; foreach (double v in Numbers(ServerJson, "retransmits")) if (v > 0) retransmits += v;
    // -1 or 0 here means the server could not count retransmits (it is not the sender, or its OS cannot).
    List<double> canCount = Numbers(ServerJson, "sender_has_retransmits");
    string retrans = (Reverse && canCount.Count > 0 && canCount[0] == 1) ? F(retransmits, "F0") : "n/a";
    // The server's own measuring window (after its omit period), as the real client uses it.
    List<double> starts = Numbers(ServerJson, "start_time"), ends = Numbers(ServerJson, "end_time");
    double serverSeconds = (starts.Count > 0 && ends.Count > 0) ? ends[0] - starts[0] : 0;
    if (serverSeconds <= 0 || serverSeconds > measuredSeconds + Omit + 5) serverSeconds = measuredSeconds;

    double localGbps = measuredBytes * 8.0 / measuredSeconds / 1e9;
    double serverGbps = serverBytes * 8.0 / serverSeconds / 1e9;
    double result = Reverse ? localGbps : serverGbps;
    StringBuilder ps = new StringBuilder();
    for (int i = 0; i < perSecond.Count; i++) ps.Append(i < Omit ? "(" + F(perSecond[i], "F2") + ") " : F(perSecond[i], "F2") + " ");
    string affinity = AffinityMask == 0 ? "any" : (affinityError != 0 ? "FAILED(error " + affinityError + ")" : "0x" + AffinityMask.ToString("X"));

    StringBuilder o = new StringBuilder();
    o.AppendLine((Reverse ? "DOWNLOAD (" + Target() + " -> this PC)" : "UPLOAD (this PC -> " + Target() + ")")
      + "  streams=" + Parallel + "  measured=" + F(measuredSeconds, "F2") + "s (first " + Omit + "s omitted)");
    o.AppendLine("  per-second Gbit/s counted on this PC: " + ps.ToString().TrimEnd());
    if (Reverse) {
      o.AppendLine("  received on this PC: " + F(localGbps, "F2") + " Gbit/s   <-- receiver-side result");
      o.AppendLine("  server retransmits : " + retrans);
    } else {
      o.AppendLine("  sent by this PC    : " + F(localGbps, "F2") + " Gbit/s (may include data still in send buffers)");
      o.AppendLine("  received by server : " + F(serverGbps, "F2") + " Gbit/s   <-- receiver-side result");
    }
    o.AppendLine("  CPU used by this program: " + F(appCpu * 100, "F0") + "% of one core");
    if (affinityError != 0) o.AppendLine("  note: -Affinity could not be applied (Win32 error " + affinityError + "); the threads ran on any processor");
    o.Append("RESULT dir=" + (Reverse ? "down" : "up") + " streams=" + Parallel + " gbps=" + F(result, "F2")
      + " retrans=" + retrans + " window=" + (Window > 0 ? Window.ToString() : "auto") + " len=" + Len
      + " appbuf=" + AppBuffer + " affinity=" + affinity + " prio=" + (HighPriority ? "high" : "normal")
      + " appcpu=" + F(appCpu * 100, "F0") + "%");
    return o.ToString();
  }
}
'@

# -Affinity "16,17" -> bit mask. SetThreadAffinityMask takes one pointer-sized mask, so only
# processors 0..63 (0..31 in 32-bit PowerShell) of the first processor group can be named.
$mask = [uint64]0
if ($Affinity.Trim()) {
  $limit = [Math]::Min([Environment]::ProcessorCount, [IntPtr]::Size * 8)
  foreach ($item in ($Affinity -split ',')) {
    $cpu = 0
    if (-not [int]::TryParse($item.Trim(), [ref]$cpu)) { $cpu = [int]::MaxValue }    # a number too large for int
    if ($cpu -ge $limit) {
      [Console]::Error.WriteLine("ERROR: -Affinity $cpu is out of range (this PC: 0 to $($limit - 1))")
      exit 1
    }
    $mask = $mask -bor ([uint64]1 -shl $cpu)
  }
}

$client = New-Object Iperf3Native
$client.Host = $Server; $client.Port = $Port; $client.Seconds = $Seconds; $client.Omit = $Omit
$client.Parallel = $Parallel; $client.Reverse = [bool]$Reverse; $client.Window = $Window
$client.ServerWindow = $ServerWindow; $client.Len = $Len; $client.AppBuffer = $AppBuffer
$client.AffinityMask = $mask; $client.HighPriority = [bool]$HighPriority; $client.Quiet = [bool]$Quiet
try {
  # One line per output object, so "... | Select-String '^RESULT'" works.
  $client.Run() -split "\r?\n"
  Write-Verbose ("server result: " + $client.ServerJson)
} catch {
  $e = $_.Exception
  while ($e.InnerException) { $e = $e.InnerException }    # unwrap PowerShell's "Exception calling Run"
  [Console]::Error.WriteLine('ERROR: ' + $e.Message)
  exit 1
}
