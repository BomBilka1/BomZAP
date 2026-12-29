# Automatic web connectivity selection. Requires Windows PowerShell 5.1 and elevation.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$bin = Join-Path $root 'bin2\winws2.exe'
$serviceName = 'zapret'
. (Join-Path $PSScriptRoot 'BomZAP-targets.ps1')
$targets = @()
$oldService = $null
$oldRunning = $false
$serviceTouched = $false
$createdService = $false
$serviceReconfigured = $false
$oldServicePath = $null
$installed = $false
$testProcess = $null

function Require-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Run service-auto-select-winws2.bat as administrator.'
    }
}
function Get-ServiceInfo {
    Get-CimInstance Win32_Service -Filter "Name='zapret'" -ErrorAction Stop
}
function Get-ServiceImagePath {
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey("SYSTEM\CurrentControlSet\Services\$serviceName", $false)
    if (-not $key) { throw 'Service registry key not found.' }
    try {
        $path = $key.GetValue('ImagePath', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        if (-not $path -or $path -isnot [string]) { throw 'Service executable path is missing or invalid.' }
        return $path
    } finally { $key.Dispose() }
}
function Set-ServiceBinaryPath($path, $mode) {
    if (-not ('BomZap.ServiceConfig' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
namespace BomZap {
    public static class ServiceConfig {
        [DllImport("advapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern IntPtr OpenSCManager(string machine, string database, uint access);
        [DllImport("advapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern IntPtr OpenService(IntPtr manager, string service, uint access);
        [DllImport("advapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        static extern bool ChangeServiceConfig(IntPtr service, uint type, uint start, uint error,
            string path, string group, IntPtr tag, string dependencies, string account, string password, string display);
        [DllImport("advapi32.dll", SetLastError=true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        static extern bool CloseServiceHandle(IntPtr handle);
        public static void Set(string name, string path, uint start) {
            IntPtr manager = OpenSCManager(null, null, 1);
            if (manager == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
            try {
                IntPtr service = OpenService(manager, name, 2);
                if (service == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
                try {
                    if (!ChangeServiceConfig(service, 0xffffffff, start, 0xffffffff, path, null,
                        IntPtr.Zero, null, null, null, null)) throw new Win32Exception(Marshal.GetLastWin32Error());
                } finally { CloseServiceHandle(service); }
            } finally { CloseServiceHandle(manager); }
        }
    }
}
'@
    }
    $start = switch ($mode) { 'Auto' {2} 'Automatic' {2} 'Manual' {3} 'Disabled' {4} default { throw "Unsupported service start mode: $mode" } }
    [BomZap.ServiceConfig]::Set($serviceName, $path, [uint32]$start)
}
function Restore-OldService($oldPath, $oldStartMode, $wasRunning, $configChanged) {
    $current = Get-ServiceInfo
    if (-not $current) { throw 'Previous service is missing.' }
    if ($configChanged) {
        if ($current.State -eq 'Running') { Stop-Service -Name $serviceName -Force; Wait-ServiceState $serviceName 'Stopped' }
        Set-ServiceBinaryPath $oldPath $oldStartMode
        $current = Get-ServiceInfo
    }
    if ($wasRunning -and $current.State -ne 'Running') { Start-Service -Name $serviceName; Wait-ServiceState $serviceName 'Running' }
}
function Wait-ServiceState($name, $state) {
    $s = Get-Service -Name $name -ErrorAction Stop
    $s.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::$state, [TimeSpan]::FromSeconds(20))
}
function Stop-TestProcess {
    if ($null -ne $script:testProcess) {
        if (-not $script:testProcess.HasExited) { Stop-Process -Id $script:testProcess.Id -Force -ErrorAction SilentlyContinue }
        $script:testProcess = $null
        Start-Sleep -Milliseconds 500
    }
}
function Get-Winws2Strategies {
    $lua = Join-Path $root 'bin2\lua'
    $filters = Join-Path $root 'bin2\windivert.filter'
    $lists = Join-Path $root 'lists'
    $blob = Join-Path $root 'bin\quic_initial_www_google_com.bin'
    $headers = @(
        '--wf-tcp-out=80,443,2053,2083,2087,2096,8443',
        ('--lua-init=@"' + (Join-Path $lua 'zapret-lib.lua') + '"'),
        ('--lua-init=@"' + (Join-Path $lua 'zapret-antidpi.lua') + '"'),
        ('--blob=quic_google:@"' + $blob + '"'),
        ('--wf-raw-part=@"' + (Join-Path $filters 'windivert_part.discord_media.txt') + '"'),
        ('--wf-raw-part=@"' + (Join-Path $filters 'windivert_part.stun.txt') + '"'),
        ('--wf-raw-part=@"' + (Join-Path $filters 'windivert_part.quic_initial_ietf.txt') + '"')
    ) -join ' '
    $hostFiles = @('list-bomzap-personal.txt','list-general.txt','list-general-user.txt','list-google.txt')
    if (@($targets | Where-Object { $_.Name -eq 'Telegram website' }).Count -gt 0) { $hostFiles += 'list-bomzap-telegram.txt' }
    $hosts = $hostFiles | ForEach-Object { '--hostlist="' + (Join-Path $lists $_) + '"' }
    $excluded = @('list-exclude.txt','list-exclude-user.txt') | ForEach-Object { '--hostlist-exclude="' + (Join-Path $lists $_) + '"' }
    $hostArgs = ($hosts + $excluded) -join ' '
    $udp = '--new --filter-udp=443 --filter-l7=quic ' + $hostArgs + ' --payload=quic_initial --lua-desync=fake:blob=quic_google:repeats=6'
    $voice = '--new --filter-l7=stun,discord --payload=stun,discord_ip_discovery --lua-desync=fake:blob=0x00000000000000000000000000000000:repeats=2'
    $variants = @(
        @{Name='winws2 fake + multisplit'; Tcp='--lua-desync=fake:blob=fake_default_tls:tcp_md5:repeats=6 --lua-desync=multisplit:pos=1,midsld'},
        @{Name='winws2 fake + multidisorder'; Tcp='--lua-desync=fake:blob=fake_default_tls:tcp_md5:repeats=6 --lua-desync=multidisorder:pos=1,midsld'},
        @{Name='winws2 fakedsplit'; Tcp='--lua-desync=fakedsplit:pos=1:tcp_md5'}
    )
    foreach ($v in $variants) {
        $tcp = '--filter-tcp=443,2053,2083,2087,2096,8443 --filter-l7=tls ' + $hostArgs + ' --out-range=-d10 --payload=tls_client_hello ' + $v.Tcp
        $http = '--new --filter-tcp=80 --filter-l7=http ' + $hostArgs + ' --out-range=-d10 --payload=http_req --lua-desync=fake:blob=fake_default_http:tcp_md5 --lua-desync=multisplit:pos=1'
        [PSCustomObject]@{ Name=$v.Name; Args=($headers + ' ' + $tcp + ' ' + $http + ' ' + $udp + ' ' + $voice) }
    }
}
function Test-Target($url) {
    try {
        $ErrorActionPreference = 'Continue'
        $output = & curl.exe --silent --location --max-time 10 --output NUL --write-out '%{http_code} %{time_total}' $url 2>$null
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = 'Stop' }
    if ($code -ne 0 -or $output -notmatch '^(\d{3})\s+([0-9.]+)$') { return $null }
    $status = [int]$matches[1]
    if ($status -lt 200 -or $status -ge 400) { return $null }
    return [double]::Parse($matches[2], [Globalization.CultureInfo]::InvariantCulture)
}
try {
    Require-Admin
    $targets = @(Select-BomZapTargets)
    if ($targets.Count -eq 0) { throw 'No services selected.' }
    if (-not (Test-Path -LiteralPath $bin)) { throw 'winws2.exe not found. Extract the complete archive first.' }
    if (-not (Get-Command curl.exe -ErrorAction SilentlyContinue)) { throw 'curl.exe not found.' }
    $gameFlag = Join-Path $root 'utils\game_filter.enabled'
    if (Test-Path $gameFlag) {
        $gameLines = @(Get-Content -LiteralPath $gameFlag)
        if (-not ($gameLines -match '^\s*mode\s*=\s*disabled\s*$')) {
            throw 'Disable Game Filter in service.bat before testing; no settings were changed.'
        }
    }
    $ipsetFile = Join-Path $root 'lists\ipset-all.txt'
    if (-not (Test-Path $ipsetFile) -or ([IO.File]::ReadAllText($ipsetFile) -notmatch '203\.0\.113\.113/32')) {
        throw 'Set IPSet Filter to None in service.bat before testing; no settings were changed.'
    }
    foreach ($name in @('ipset-exclude-user.txt','list-general-user.txt','list-exclude-user.txt')) {
        $p = Join-Path (Join-Path $root 'lists') $name
        if (-not (Test-Path $p)) {
            $content = if ($name -eq 'ipset-exclude-user.txt') { '203.0.113.113/32' } else { 'domain.example.abc' }
            [IO.File]::WriteAllText($p, $content + "`r`n")
        }
    }
    $strategies = @(Get-Winws2Strategies)
    if ($strategies.Count -eq 0) { throw 'No winws2 strategies found.' }
    Write-Host ('Testing selected sites: ' + (($targets | ForEach-Object Name) -join ', '))
    Write-Host 'Game login and ping, Discord voice and the Telegram application require manual checks.'
    Write-Host 'Existing zapret service will be temporarily stopped and restored on failure.'
    $oldService = Get-ServiceInfo
    if ($oldService) {
        $oldServicePath = Get-ServiceImagePath
        $oldRunning = $oldService.State -eq 'Running'
        if ($oldService.State -notin @('Running','Stopped')) { throw 'Existing zapret service is changing state. Try again later.' }
        if ($oldRunning) {
            $serviceTouched = $true
            Stop-Service -Name $serviceName -ErrorAction Stop
            Wait-ServiceState $serviceName 'Stopped'
        }
    }
    if (Get-Process -Name winws,winws2 -ErrorAction SilentlyContinue) { throw 'Another winws or winws2 process is running. Stop it and retry.' }
    $env:NO_UPDATE_CHECK = '1'
    $results = @()
    foreach ($strategy in $strategies) {
        Write-Host "Testing $($strategy.Name)..."
        try {
            $args = $strategy.Args
            $testProcess = Start-Process -FilePath $bin -ArgumentList $args -WorkingDirectory (Split-Path $bin) -WindowStyle Minimized -PassThru
            Start-Sleep -Seconds 2
            if ($testProcess.HasExited) { Write-Host '  winws2 exited'; continue }
            $times = @()
            foreach ($target in $targets) {
                $time = Test-Target $target.Url
                if ($null -eq $time) { Write-Host "  $($target.Name): unavailable"; continue }
                Write-Host ("  {0}: {1:N2} s" -f $target.Name, $time)
                $times += $time
            }
            if ($times.Count -eq $targets.Count -and -not $testProcess.HasExited) {
                $results += [PSCustomObject]@{ Name=$strategy.Name; Args=$args; WebSeconds=($times | Measure-Object -Sum).Sum }
            }
        } catch { Write-Host "  Failed: $($_.Exception.Message)" -ForegroundColor Yellow }
        finally { Stop-TestProcess }
    }
    if ($results.Count -eq 0) { throw 'No strategy passed all selected website checks. Previous service will be restored.' }
    $best = $results | Sort-Object WebSeconds, Name | Select-Object -First 1
    Write-Host ("Selected {0}: web response total {1:N2} seconds" -f $best.Name, $best.WebSeconds)
    $binaryPath = '"' + $bin + '" ' + $best.Args
    $serviceTouched = $true
    if ($oldService) {
        Set-ServiceBinaryPath $binaryPath 'Automatic'
        $serviceReconfigured = $true
    } else {
        New-Service -Name $serviceName -BinaryPathName $binaryPath -DisplayName 'zapret' -StartupType Automatic | Out-Null
        $createdService = $true
    }
    Start-Service -Name $serviceName -ErrorAction Stop
    Wait-ServiceState $serviceName 'Running'
    $serviceLabel = 'WINWS2 AUTO: ' + $best.Name
    New-ItemProperty -LiteralPath 'HKLM:\System\CurrentControlSet\Services\zapret' -Name 'zapret-discord-youtube' -Value $serviceLabel -PropertyType String -Force | Out-Null
    $installed = $true
    Write-Host "Installed and started: $($best.Name)" -ForegroundColor Green
    Write-Host 'Check Valorant login and in-game ping, and Discord voice manually.' -ForegroundColor Yellow
} catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
} finally {
    Stop-TestProcess
    if (-not $installed -and $serviceTouched) {
        try {
            $current = Get-ServiceInfo
            if ($oldService) {
                Restore-OldService $oldServicePath $oldService.StartMode $oldRunning $serviceReconfigured
            } elseif ($createdService -and $current) {
                if ($current.State -eq 'Running') { Stop-Service -Name $serviceName -Force; Wait-ServiceState $serviceName 'Stopped' }
                $result = Invoke-CimMethod -InputObject (Get-ServiceInfo) -MethodName Delete
                if ($result.ReturnValue -ne 0) { throw "Remove new service failed: $($result.ReturnValue)" }
            }
            Write-Host 'Previous service state restored.'
        } catch { Write-Host "RESTORE FAILED: $($_.Exception.Message). Check service.bat manually." -ForegroundColor Red }
    }
    Remove-Item Env:NO_UPDATE_CHECK -ErrorAction SilentlyContinue
}
