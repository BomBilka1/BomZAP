# Interactive selection of services to check before modifying the Windows service.
function Convert-BomZapSelection([string]$Selection) {
    $catalog = @{
        '1' = @{ Name='Discord'; Url='https://discord.com/' }
        '2' = @{ Name='YouTube'; Url='https://www.youtube.com/' }
        '3' = @{ Name='Valorant / Riot website'; Url='https://www.riotgames.com/' }
        '4' = @{ Name='Telegram website'; Url='https://telegram.org/' }
    }
    $value = $Selection.Trim()
    if ($value -eq '0') { throw 'Selection cancelled; no service settings changed.' }
    if (-not $value -or $value -notmatch '^\s*[1-4](\s*[,; ]\s*[1-4])*\s*$') { throw 'Invalid selection. Use numbers 1 to 4, for example 1,2,3.' }
    $chosen = @($value -split '[,;\s]+' | Where-Object { $_ } | Select-Object -Unique)
    foreach ($number in $chosen) { [PSCustomObject]$catalog[$number] }
}
function Select-BomZapTargets {
    Write-Host ''
    Write-Host 'Что проверить? Выберите номера через запятую:'
    Write-Host '  1. Discord'
    Write-Host '  2. YouTube'
    Write-Host '  3. Valorant (сайт Riot)'
    Write-Host '  4. Telegram (сайт)'
    Write-Host '  0. Отмена'
    Write-Host 'Проверяются сайты. Голос Discord, вход в игру, пинг и приложение Telegram проверяются вручную.'
    while ($true) {
        $answer = Read-Host 'Например, 1,2,3'
        try { $chosen = @(Convert-BomZapSelection $answer); return $chosen }
        catch {
            if ($answer.Trim() -eq '0') { throw }
            Write-Host 'Неверный ввод. Выберите от 1 до 4, например 1,2,3, или 0 для отмены.' -ForegroundColor Yellow
        }
    }
}

function Test-BomZapSelectedSites($SelectedTargets) {
    $times = @()
    foreach ($target in $SelectedTargets) {
        $time = Test-Target $target.Url
        if ($null -eq $time) { Write-Host "  $($target.Name): unavailable"; continue }
        Write-Host ("  {0}: {1:N2} s" -f $target.Name, $time)
        $times += $time
    }
    return [PSCustomObject]@{ AllPassed=($times.Count -eq $SelectedTargets.Count); WebSeconds=($times | Measure-Object -Sum).Sum }
}
