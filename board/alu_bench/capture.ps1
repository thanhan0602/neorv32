param([string]$Port = 'COM10', [int]$Seconds = 12)
$ErrorActionPreference = 'Stop'
$p = [IO.Ports.SerialPort]::new($Port, 115200, 'None', 8, 'One')
$p.ReadTimeout = 1000
$frames = 0
try {
    $p.Open()
    $p.DiscardInBuffer()
    $end = [DateTime]::UtcNow.AddSeconds($Seconds)
    while ([DateTime]::UtcNow -lt $end -and $frames -lt 3) {
        try { $line = $p.ReadLine().Trim() } catch [TimeoutException] { continue }
        if ($line -eq 'ALU_BEGIN') { $inFrame = $true }
        if ($inFrame) { Write-Output $line }
        if ($line -eq 'ALU_FAIL') { throw 'Benchmark checksum failed' }
        if ($inFrame -and $line -eq 'ALU_PASS') { $frames++; $inFrame = $false }
    }
    if ($frames -lt 3) { throw "Received $frames complete frames from $Port" }
} finally { $p.Dispose() }
