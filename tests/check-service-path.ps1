$ErrorActionPreference = 'Stop'
$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$tokens=$null; $errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $repositoryRoot 'utils\BomZAP-update.ps1'),[ref]$tokens,[ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
$f=$ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-OwnService'},$false)
Invoke-Expression $f[0].Extent.Text
$root=Join-Path $env:TEMP ('bomzap-path-' + [guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Force -Path (Join-Path $root 'bin'),(Join-Path $root 'bin2') | Out-Null
    $exe=Join-Path $root 'bin2\winws2.exe'
    [IO.File]::WriteAllText($exe,'stub')
    function Get-CimInstance { param($ClassName,$Filter,$ErrorAction) [PSCustomObject]@{ State='Running'; PathName=$null } }
    function Get-OwnServiceImagePath { return [Environment]::ExpandEnvironmentVariables($script:testImage) }
    $script:testImage='"' + $exe + '" --arg ' + ('x' * 6000)
    if (-not (Get-OwnService)) { throw 'Quoted path with missing WMI PathName rejected.' }
    if ($exe -notmatch '\s') {
        $script:testImage=$exe + ' --arg'
        if (-not (Get-OwnService)) { throw 'Unquoted path rejected.' }
    }
    $env:BOMZAP_TEST_ROOT=$root
    $script:testImage='"%BOMZAP_TEST_ROOT%\bin2\winws2.exe" --arg'
    if (-not (Get-OwnService)) { throw 'Environment variable path rejected.' }
    $script:testImage='"' + (Join-Path $env:TEMP 'different\winws2.exe') + '" --arg'
    $rejected=$false
    try { [void](Get-OwnService) } catch { $rejected=$true }
    if (-not $rejected) { throw 'Foreign executable accepted.' }
    $script:testImage='"unterminated'
    $rejected=$false
    try { [void](Get-OwnService) } catch { $rejected=$true }
    if (-not $rejected) { throw 'Malformed path accepted.' }
    Write-Host 'Service image path verification passed.'
} finally {
    Remove-Item Env:BOMZAP_TEST_ROOT -ErrorAction SilentlyContinue
    Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
}
