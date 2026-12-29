$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$source = Join-Path $root 'utils\BomZAP-targets.ps1'
$tokens=$null; $errors=$null
[void][Management.Automation.Language.Parser]::ParseFile($source,[ref]$tokens,[ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
. $source
$discord = @(Convert-BomZapSelection '1')
if ($discord.Count -ne 1 -or $discord[0].Name -ne 'Discord') { throw 'Single choice failed.' }
$multi = @(Convert-BomZapSelection '1,3,4,1')
if ($multi.Count -ne 3 -or $multi[1].Name -ne 'Valorant / Riot website' -or $multi[2].Name -ne 'Telegram website') { throw 'Multiple choice or deduplication failed.' }
foreach ($bad in @('', '5', '1,5', '1,2;foo', '0')) {
    $rejected=$false
    try { [void]@(Convert-BomZapSelection $bad) } catch { $rejected=$true }
    if (-not $rejected) { throw "Invalid selection accepted: $bad" }
}
$script:probed = @()
function Test-Target($url) {
    $script:probed += $url
    if ($url -like '*youtube*') { return $null }
    return 0.3
}
$one = Test-BomZapSelectedSites @(Convert-BomZapSelection '1')
if (-not $one.AllPassed -or $script:probed.Count -ne 1 -or $script:probed[0] -notlike '*discord*') { throw 'Single selection checked the wrong sites.' }
$script:probed = @()
$two = Test-BomZapSelectedSites @(Convert-BomZapSelection '1,2')
if ($two.AllPassed -or $script:probed.Count -ne 2) { throw 'Failure of a selected site was ignored.' }
Write-Host 'Target selection and selected-site scoring passed.'
