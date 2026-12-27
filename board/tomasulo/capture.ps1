param([string]$Port = 'COM10', [ValidateRange(1, 120)][int]$Seconds = 12,
    [ValidateSet('TOMASULO_SMOKE', 'TOMASULO_IRQ_SMOKE')][string]$Marker = 'TOMASULO_SMOKE')
$ErrorActionPreference = 'Stop'
$serial = [IO.Ports.SerialPort]::new($Port, 115200, 'None', 8, 'One')
$serial.ReadTimeout = 500
$passes = 0
try {
    $serial.Open()
    $serial.DiscardInBuffer()
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.Elapsed.TotalSeconds -lt $Seconds -and $passes -lt 2) {
        try { $line = $serial.ReadLine().Trim() } catch [TimeoutException] { continue }
        if ($line -ceq "${Marker}_FAIL") { throw "${Marker}_FAIL received on $Port" }
        if ($line -ceq "${Marker}_PASS") {
            $passes++
            Write-Output $line
        }
    }
    if ($passes -lt 2) { throw "Received $passes of 2 complete PASS markers from $Port" }
    Write-Output "UART_VERIFIED=$Port"
} finally {
    $serial.Dispose()
}
