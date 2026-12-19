<#
Runs every testbench in xsim and prints a pass/fail summary.
Usage:  powershell -ExecutionPolicy Bypass -File scripts\run_sims.ps1 [-Verbose] [-VivadoBin D:\AMD\2025.2.1\Vivado\bin]
#>
param(
    [string]$VivadoBin = "D:\AMD\2025.2.1\Vivado\bin",
    [switch]$Verbose
)
$root = Split-Path $PSScriptRoot -Parent
$src  = "$root\Finite State Machine.srcs\sources_1\new"
$sim  = "$root\Finite State Machine.srcs\sim_1\new"
$work = Join-Path $env:TEMP "fsm_sims"
$total = 0; $failed = 0

function Invoke-Tb([string]$top, [string[]]$files, [switch]$Unisim) {
    $dir = Join-Path $work $top
    New-Item -ItemType Directory -Force $dir | Out-Null
    Push-Location $dir
    try {
        $o  = & "$VivadoBin\xvlog.bat" -sv @files | Select-String 'ERROR' | ForEach-Object Line
        if ($Unisim) {
            $o += & "$VivadoBin\xvlog.bat" "$VivadoBin\..\data\verilog\src\glbl.v" | Select-String 'ERROR' | ForEach-Object Line
            $o += & "$VivadoBin\xelab.bat" -debug off -L unisims_ver $top glbl -s snap | Select-String 'ERROR' | ForEach-Object Line
        } else {
            $o += & "$VivadoBin\xelab.bat" -debug off $top -s snap | Select-String 'ERROR' | ForEach-Object Line
        }
        $o += & "$VivadoBin\xsim.bat" snap -R | Select-String 'PASS|FAIL|ERROR|expected|got|UART' | ForEach-Object Line
    } finally { Pop-Location }
    $p = @($o | Where-Object { $_ -like 'PASS*' }).Count
    $f = @($o | Where-Object { $_ -match '^(FAIL|ERROR)' })
    $script:total += $p; $script:failed += $f.Count
    "{0,-22} {1,3} pass  {2,3} fail" -f $top, $p, $f.Count
    if ($Verbose -or $f.Count) { $o | Where-Object { $_ -notlike 'PASS*' } | ForEach-Object { "    $_" } }
}

foreach ($m in "eth_mac","ipv4_parser","udp_parser","order_decoder","order_book_fsm","quote_engine","requote_trigger") {
    Invoke-Tb "tb_$m" @("$src\$m.sv", "$sim\tb_$m.sv")
}
$all = (Get-ChildItem "$src\*.sv").FullName
Invoke-Tb "tb_hft_top"  ($all + "$sim\tb_hft_top.sv")
Invoke-Tb "tb_arty_top" ($all + "$sim\tb_arty_top.sv") -Unisim
""
"TOTAL: $total checks passed, $failed failed"
if ($failed) { exit 1 }
