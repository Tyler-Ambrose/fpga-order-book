<#
Hardware test for arty_top on an Arty A7-100T.

  1. Programs the FPGA (fresh, empty order book).
  2. Waits for the Ethernet link and a link-local (169.254.x.x) address.
  3. Checks heartbeat lines: the MAC must see Windows' own background frames
     with good FCS.
  4. Sends order packets as UDP broadcasts to port 12346 and checks the
     status line the board prints for each one (USB-UART, 921600 8N1).

Usage:  powershell -ExecutionPolicy Bypass -File hw_test.ps1 [-Bit <path>] [-ComPort COM4] [-Adapter Ethernet] [-NoProgram]
#>
param(
    [string]$Bit       = "$PSScriptRoot\arty_top.bit",
    [string]$ComPort   = "COM4",
    [string]$Adapter   = "Ethernet",
    [int]   $Port      = 12346,
    [string]$Vivado    = "D:\AMD\2025.2.1\Vivado\bin\vivado.bat",
    [switch]$NoProgram
)
$ErrorActionPreference = "Stop"
$script:pass = 0; $script:fail = 0

function Write-Check([string]$name, [bool]$ok, [string]$detail = "") {
    if ($ok) { $script:pass++; Write-Host "PASS: $name" }
    else     { $script:fail++; Write-Host "FAIL: $name $detail" }
}

# ---------------- serial port (opened before programming so the boot line is caught) ----------------
$sp = New-Object System.IO.Ports.SerialPort $ComPort, 921600, ([System.IO.Ports.Parity]::None), 8, ([System.IO.Ports.StopBits]::One)
$sp.NewLine = "`r`n"
$sp.ReadTimeout = 200
$sp.Open()
$sp.DiscardInBuffer()
$script:lines = New-Object System.Collections.Generic.List[string]

function Read-Lines {
    while ($true) {
        try { $l = $sp.ReadLine() } catch [System.TimeoutException] { return }
        # Keep only well-formed status lines; anything else (e.g. output of the
        # design that was on the board before programming) is noise.
        if ($l -match '([BOH] [0-9A-F]{4} [0-3] [0-9A-F]{8} [0-9A-F]{8} [0-9A-F]{8} [01] [0-9A-F]{4} [0-9A-F]{4} [0-9A-F]{4} [0-9A-F]{4})\s*$') {
            $script:lines.Add($Matches[1]); Write-Host "  uart> $($Matches[1])"
        } elseif ($l.Trim().Length -gt 0) {
            Write-Host "  uart (noise, $($l.Length) chars ignored)"
        }
    }
}

function Wait-Line([string]$prefix, [int]$after, [double]$timeoutSec = 3) {
    # Return the first line starting with $prefix at index >= $after.
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        Read-Lines
        for ($i = $after; $i -lt $script:lines.Count; $i++) {
            if ($script:lines[$i].StartsWith($prefix)) { return @{ Index = $i; Line = $script:lines[$i] } }
        }
    }
    return $null
}

function ConvertFrom-StatusLine([string]$l) {
    $f = $l -split ' '
    [pscustomobject]@{
        Type = $f[0]; Orders = [Convert]::ToInt32($f[1],16); Status = [Convert]::ToInt32($f[2],16)
        Bid = [Convert]::ToUInt32($f[3],16); Ask = [Convert]::ToUInt32($f[4],16); Mid = [Convert]::ToUInt32($f[5],16)
        Quote = [int]$f[6]; DvBursts = [Convert]::ToInt32($f[7],16); Frames = [Convert]::ToInt32($f[8],16)
        CrcOk = [Convert]::ToInt32($f[9],16); FrameErrors = [Convert]::ToInt32($f[10],16)
    }
}

try {
    # ---------------- program ----------------
    if (-not $NoProgram) {
        Write-Host "== Programming $Bit"
        $tcl = Join-Path $PSScriptRoot "program_arty.tcl"
        Push-Location $env:TEMP
        $out = & $Vivado -mode batch -nojournal -nolog -source $tcl -tclargs $Bit
        Pop-Location
        $prog = $out | Where-Object { $_ -like 'PROGRAMMED*' }
        Write-Check "FPGA programmed ($prog)" ([bool]$prog)
        if (-not $prog) { $out | Select-String 'ERROR' | ForEach-Object { Write-Host $_.Line }; throw "programming failed" }
    }
    $boot = Wait-Line "B " 0 5
    Write-Check "boot line received over UART" ($null -ne $boot)

    # ---------------- link ----------------
    Write-Host "== Waiting for Ethernet link on '$Adapter'"
    $deadline = (Get-Date).AddSeconds(60); $ip = $null
    while ((Get-Date) -lt $deadline) {
        Read-Lines
        $na = Get-NetAdapter -Name $Adapter
        if ($na.Status -eq 'Up') {
            $ip = (Get-NetIPAddress -InterfaceAlias $Adapter -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                   Where-Object { $_.AddressState -eq 'Preferred' } | Select-Object -First 1).IPAddress
            if ($ip) { break }
        }
        Start-Sleep -Milliseconds 500
    }
    Write-Check "Ethernet link up ($($na.LinkSpeed), $ip)" ([bool]$ip)
    if (-not $ip) { throw "no link / no IPv4 address on $Adapter" }
    $bcast = if ($ip -like '169.254.*') { '169.254.255.255' } else { ($ip -replace '\.\d+$', '.255') }

    # ---------------- heartbeat: MAC sees real traffic ----------------
    Write-Host "== Heartbeat check (Windows background traffic)"
    $udp = New-Object System.Net.Sockets.UdpClient (New-Object System.Net.IPEndPoint ([System.Net.IPAddress]::Parse($ip)), 0)
    $udp.EnableBroadcast = $true
    # a few wrong-port datagrams: must be counted as good frames but never become orders
    for ($i = 0; $i -lt 5; $i++) { [void]$udp.Send([byte[]](1..10), 10, $bcast, $Port + 1) }
    Start-Sleep -Milliseconds 1500
    $hb = Wait-Line "H " $script:lines.Count 4
    if ($hb) {
        $h = ConvertFrom-StatusLine $hb.Line
        Write-Check "heartbeat: MAC framed packets (F=$($h.Frames), D=$($h.DvBursts))" ($h.Frames -ge 5)
        Write-Check "heartbeat: all framed packets had good FCS (C=$($h.CrcOk))" ($h.CrcOk -eq $h.Frames)
        Write-Check "heartbeat: wrong-port datagrams produced no orders" ($h.Orders -eq 0)
    } else { Write-Check "heartbeat line received" $false }

    # ---------------- orders ----------------
    function Send-Order([int]$side, [int]$type, [uint32]$price, [uint32]$qty) {
        $b = New-Object byte[] 10
        $b[0] = $side; $b[1] = $type
        for ($i = 0; $i -lt 4; $i++) { $b[2+$i] = ($price -shr (24 - 8*$i)) -band 0xFF; $b[6+$i] = ($qty -shr (24 - 8*$i)) -band 0xFF }
        [void]$udp.Send($b, 10, $bcast, $Port)
    }

    $NONE_ASK = [uint32]4294967295
    # side: 0 = BID, 1 = ASK   type: 0 = NEW, 1 = CANCEL   status: 0 rest, 1 partial, 2 filled, 3 cancel
    $cases = @(
        @{ n="BID 220.00 x100 rests";           s=0; t=0; p=22000; q=100; st=0; bid=22000; ask=$NONE_ASK; mid=0;     qv=0 }
        @{ n="ASK 221.00 x50 -> two-sided";     s=1; t=0; p=22100; q=50;  st=0; bid=22000; ask=22100;     mid=22050; qv=1 }
        @{ n="BID 221.00 x50 crosses, fills";   s=0; t=0; p=22100; q=50;  st=2; bid=22000; ask=$NONE_ASK; mid=0;     qv=0 }
        @{ n="CANCEL BID 220.00 x100";          s=0; t=1; p=22000; q=100; st=3; bid=0;     ask=$NONE_ASK; mid=0;     qv=0 }
        @{ n="ASK 225.00 x10 rests";            s=1; t=0; p=22500; q=10;  st=0; bid=0;     ask=22500;     mid=0;     qv=0 }
        @{ n="BID 224.00 x10 -> two-sided";     s=0; t=0; p=22400; q=10;  st=0; bid=22400; ask=22500;     mid=22450; qv=1 }
        @{ n="ASK 224.00 x4 hits bid, filled";  s=1; t=0; p=22400; q=4;   st=2; bid=22400; ask=22500;     mid=22450; qv=1 }
        @{ n="ASK 224.00 x10 partial fill";     s=1; t=0; p=22400; q=10;  st=1; bid=0;     ask=22400;     mid=0;     qv=0 }
    )

    $script:orderNo = 0
    function Invoke-Cases($list) {
        foreach ($c in $list) {
            $mark = $script:lines.Count
            Send-Order $c.s $c.t $c.p $c.q
            $script:orderNo++
            $r = Wait-Line "O " $mark 2
            if (-not $r) { Write-Check $c.n $false "(no status line)"; continue }
            $o = ConvertFrom-StatusLine $r.Line
            $ok = ($o.Orders -eq $script:orderNo) -and ($o.Status -eq $c.st) -and ($o.Bid -eq $c.bid) -and
                  ($o.Ask -eq $c.ask) -and ($o.Mid -eq $c.mid) -and ($o.Quote -eq $c.qv)
            Write-Check $c.n $ok ("(got N=$($o.Orders) S=$($o.Status) bid=$($o.Bid) ask=$($o.Ask) mid=$($o.Mid) q=$($o.Quote))")
        }
    }

    Write-Host "== Order sequence"
    Invoke-Cases $cases
    $orderNo = $script:orderNo

    # ---------------- burst ----------------
    Write-Host "== Burst: 12 orders back-to-back"
    $mark = $script:lines.Count
    for ($i = 0; $i -lt 12; $i++) { Send-Order 0 0 (22000 + $i) 1 }   # resting bids below nothing; no crosses (best ask 22400)
    $deadline = (Get-Date).AddSeconds(4)
    while ((Get-Date) -lt $deadline) { Read-Lines; if (@($script:lines | Select-Object -Skip $mark | Where-Object { $_ -like 'O *' }).Count -ge 12) { break } }
    $burst = @($script:lines | Select-Object -Skip $mark | Where-Object { $_ -like 'O *' } | ForEach-Object { ConvertFrom-StatusLine $_ })
    Write-Check "burst: 12 status lines" ($burst.Count -eq 12) "(got $($burst.Count))"
    if ($burst.Count -gt 0) {
        $nums = $burst | ForEach-Object Orders
        $expected = ($orderNo + 1)..($orderNo + 12)
        Write-Check "burst: order numbers consecutive, none lost" ((Compare-Object $nums $expected).Count -eq 0) "(got $($nums -join ','))"
        Write-Check "burst: best bid = 220.11 after burst" ($burst[-1].Bid -eq 22011) "(got $($burst[-1].Bid))"
    }
    $orderNo += 12
    $script:orderNo = $orderNo

    # ---------------- level scan, sweeps, range check ----------------
    # Book now: bids 220.00..220.11 x1 each, asks 224.00 x4 and 225.00 x10
    Write-Host "== Multi-level sweep, next-level scan, range check"
    Invoke-Cases @(
        @{ n="ASK 220.05 x10 sweeps 7 bid levels, 3 rest"; s=1; t=0; p=22005; q=10; st=1; bid=22004; ask=22005; mid=22004; qv=1 }
        @{ n="CANCEL best ASK 220.05 -> next ask 224.00";  s=1; t=1; p=22005; q=3;  st=3; bid=22004; ask=22400; mid=22202; qv=1 }
        @{ n="BID 300.00 out of range: rejected";          s=0; t=0; p=30000; q=1;  st=3; bid=22004; ask=22400; mid=22202; qv=1 }
        @{ n="BID 224.00 x4 fills -> next ask 225.00";     s=0; t=0; p=22400; q=4;  st=2; bid=22004; ask=22500; mid=22252; qv=1 }
    )
    $orderNo = $script:orderNo

    # ---------------- final heartbeat ----------------
    $hb = Wait-Line "H " $script:lines.Count 3
    if ($hb) {
        $h = ConvertFrom-StatusLine $hb.Line
        Write-Check "final: order counter = $orderNo" ($h.Orders -eq $orderNo) "(got $($h.Orders))"
        Write-Check "final: no FCS errors on the link (F=$($h.Frames) C=$($h.CrcOk))" ($h.CrcOk -eq $h.Frames)
        Write-Check "final: at most one frame_error per frame (E=$($h.FrameErrors) F=$($h.Frames))" ($h.FrameErrors -le $h.Frames)
    }
}
finally {
    if ($udp) { $udp.Close() }
    $sp.Close()
    Write-Host ""
    Write-Host ("RESULT: {0} passed, {1} failed" -f $script:pass, $script:fail)
}
