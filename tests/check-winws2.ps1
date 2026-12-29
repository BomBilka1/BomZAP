$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$source = Join-Path $root 'utils\BomZAP2-auto.ps1'
$tokens=$null; $errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile($source,[ref]$tokens,[ref]$errors)
if ($errors.Count) { $errors | ForEach-Object { Write-Error $_ }; exit 1 }
$fn=$ast.FindAll({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-Winws2Strategies'},$false)
if ($fn.Count -ne 1) { throw 'Strategy generator missing.' }
Invoke-Expression $fn[0].Extent.Text
foreach ($name in @('list-general-user.txt','list-exclude-user.txt')) {
    $path=Join-Path $root ('lists\' + $name)
    if (-not (Test-Path $path)) { Set-Content -LiteralPath $path -Value 'domain.example.abc' -Encoding ASCII }
}
$targets = @([PSCustomObject]@{Name='Telegram website'})
$strategies = @(Get-Winws2Strategies)
if ($strategies[0].Args -notmatch 'list-bomzap-telegram\.txt') { throw 'Missing Telegram profile.' }
if ($strategies.Count -lt 3) { throw 'Expected three strategies.' }
$exe = Join-Path $root 'bin2\winws2.exe'
foreach ($s in $strategies) {
    if ($s.Args -notmatch 'list-bomzap-personal\.txt' -or $s.Args -notmatch 'discord_ip_discovery' -or $s.Args -notmatch 'quic_initial') { throw "Missing required profile: $($s.Name)" }
    $out = Join-Path $env:TEMP ('bomzap2-' + [guid]::NewGuid().ToString('N') + '.log')
    try {
        $proc=Start-Process -FilePath $exe -ArgumentList ('--dry-run ' + $s.Args) -WorkingDirectory (Split-Path $exe) -PassThru -Wait -NoNewWindow -RedirectStandardOutput $out
        if ($proc.ExitCode -ne 0) { Get-Content $out; throw "winws2 dry-run failed for $($s.Name), exit $($proc.ExitCode)" }
    } finally { Remove-Item $out -Force -ErrorAction SilentlyContinue }
}
Write-Host 'All winws2 strategy dry runs passed.'
# Exercise the real executable under the Service Control Manager on the isolated Windows runner.
$serviceName = 'BomZapWinws2Test'
if (Get-Service $serviceName -ErrorAction SilentlyContinue) { throw 'Test service unexpectedly exists.' }
$created = $false
try {
    $binaryPath = '"' + $exe + '" ' + $strategies[0].Args
    New-Service -Name $serviceName -BinaryPathName $binaryPath -StartupType Manual | Out-Null
    $created = $true
    Start-Service -Name $serviceName -ErrorAction Stop
    (Get-Service -Name $serviceName).WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds(20))
    if ((Get-Service $serviceName).Status -ne 'Running') { throw 'winws2 service did not remain running.' }
    Write-Host 'Real winws2 service started successfully.'
} finally {
    if ($created) {
        Stop-Service -Name $serviceName -Force -ErrorAction SilentlyContinue
        & sc.exe delete $serviceName | Out-Null
    }
}
