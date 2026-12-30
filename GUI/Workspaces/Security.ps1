# Przestrzeń robocza: Bezpieczeństwo - Entra ID (dostęp warunkowy, ryzyko, inspekcja, role PIM), aplikacje
# (sekrety i certyfikaty, zgody) oraz Microsoft Defender (alerty, incydenty, izolacja urządzeń)

Register-HTWorkspace -Key 'Security' -Title 'Bezpieczeństwo' -Icon 'E83D' -Service 'Graph' `
    -Description 'Logowania: przegląd i logi całej organizacji; Entra ID: dostęp warunkowy, ryzykowni użytkownicy, dziennik inspekcji i role PIM; aplikacje: wygasające sekrety i zgody; Microsoft Defender: alerty, incydenty i izolacja urządzeń' `
    -Categories @('Logowania', 'Entra ID', 'Aplikacje', 'Defender', 'Raporty')

function Open-HTSecurityLink {
    param([string]$Url)
    if ($Url -match '^https://') { Start-Process $Url }
}

#region Logowania (dziennik logowań Entra ID: przegląd i logi całej organizacji)
# Pobrane logowania są w pamięci modułu ($m.Data.SignInLog) - zmiana widoku przelicza je w tle, bez ponownego pobierania
function Show-HTSignInCachedView {
    param([Parameter(Mandatory)][hashtable]$Module, [Parameter(Mandatory)][string]$View, [string]$Account = '')
    $cache = $Module.Data.SignInLog
    if (-not $cache -or $null -eq $cache.Raw) { return }
    $title = if ((Get-HTSignInOverviewViews).Contains($View)) { (Get-HTSignInOverviewViews)[$View] } else { $View }
    $Module.Data.Account = $Account
    $Module.ResultHint = if ($Account) { "Logowania konta $Account - «Widok» pokazuje znowu całą organizację" } elseif ($View -eq 'Findings') { 'Czerwone - pilne, żółte - do sprawdzenia, niebieskie - informacja; prawy przycisk - wpisy konta, diagnoza logowania, blokada konta' } else { 'Dwuklik albo prawy przycisk «Pokaż wpisy konta» - logowania wybranego konta (z pamięci)' }
    $name = if ($Account) { "Logowania konta $Account" } else { "$($Module.Title) - $title" }
    Invoke-HTQuery -Module $Module -Name $name -Background -Record None -Arguments @{ Raw = $cache.Raw; View = $View; Account = $Account } -ScriptBlock {
        param($a)
        $raw = $a.Raw
        if ($a.Account) { $raw = @($raw | Where-Object { [string]$_.userPrincipalName -eq $a.Account }) }
        ConvertTo-HTSignInLogView -SignIns $raw -View $a.View
    } | Out-Null
}

function Get-HTSignInViewKey {
    param([Parameter(Mandatory)][hashtable]$Module)
    $views = if ($Module.Data.Views) { $Module.Data.Views } else { Get-HTSignInLogViews }
    return [string]@($views.Keys)[[Math]::Max(0, $Module.C.View.SelectedIndex)]
}

function Invoke-HTSignInFetch {
    <#
        Pobranie logowań w tle (Get-HTM365SignInLog) do pamięci modułu i pokazanie wybranego widoku. -Overview: także liczby
        do kafelków (Get-HTSignInStats). Zwraca pamięć (Raw, Query, Stats) albo $null.
    #>
    param([Parameter(Mandatory)][hashtable]$Module, [Parameter(Mandatory)][hashtable]$Query, [switch]$Overview)
    if (-not (Assert-HTGraphScopes -Scopes @('AuditLog.Read.All') -Feature 'Logowania (dziennik Entra ID)')) { return $null }
    $view = Get-HTSignInViewKey -Module $Module
    $cache = [hashtable]::Synchronized(@{ Raw = $null; Query = $Query; Stats = $null })
    $Module.Data.SignInLog = $null
    $Module.Data.Account = ''
    $period = (Get-HTSignInLogPeriods)[[string]$Query.Days]
    Invoke-HTQuery -Module $Module -Name "$($Module.Title) - $period" -Background -Arguments @{ Query = $Query; View = $view; Cache = $cache; Overview = [bool]$Overview } -ScriptBlock {
        param($a)
        $q = $a.Query
        $raw = @(Get-HTM365SignInLog -Days $q.Days -Kind $q.Kind -Result $q.Result -User $q.User -App $q.App -Max $q.Max)
        $a.Cache.Raw = $raw
        $findings = $null
        if ($a.Overview) {
            Write-Progress -Activity 'Logowania' -Status 'analiza'
            $findings = @(ConvertTo-HTSignInLogView -SignIns $raw -View Findings)
            $a.Cache.Stats = Get-HTSignInStats -SignIns $raw -Findings $findings
        }
        if ($a.View -eq 'Findings' -and $null -ne $findings) { $findings } else { ConvertTo-HTSignInLogView -SignIns $raw -View $a.View }
    } | Out-Null
    if ($null -eq $cache.Raw) { return $null }
    $Module.Data.SignInLog = $cache
    $raw = @($cache.Raw)
    if ($raw.Count -ge $Query.Max) { Show-HTToast "Pobrano limit $($Query.Max) najnowszych logowań - starsze pominięto. Zawęź okres albo zwiększ limit." 'warn' 8 }
    return $cache
}

function Set-HTSignInOverviewTiles {
    param([Parameter(Mandatory)][hashtable]$Module, $Stats)
    if (-not $Stats) { foreach ($k in 'total', 'failed', 'attention', 'nomfa', 'legacy', 'risky') { Set-HTStatTile -Module $Module -Key $k -Value '–' }; return }
    Set-HTStatTile -Module $Module -Key 'total' -Value ('{0:N0}' -f $Stats.Total) -Label "Logowania ($($Stats.Accounts) kont, krajów: $($Stats.Countries))"
    Set-HTStatTile -Module $Module -Key 'failed' -Value ("{0:N0} ({1}%)" -f $Stats.Failed, $Stats.FailedPercent) -Tone $(if ($Stats.FailedPercent -ge 25) { 'crit' } elseif ($Stats.Failed) { 'warn' } else { 'ok' })
    Set-HTStatTile -Module $Module -Key 'attention' -Value ([string]$Stats.AttentionAccounts) -Tone $(if ($Stats.Critical) { 'crit' } elseif ($Stats.AttentionAccounts) { 'warn' } else { 'ok' }) -Label $(if ($Stats.Critical) { "Konta wymagające uwagi (pilne: $($Stats.Critical))" } else { 'Konta wymagające uwagi' })
    Set-HTStatTile -Module $Module -Key 'nomfa' -Value ([string]$Stats.NoMfaAccounts) -Tone $(if ($Stats.NoMfaAccounts) { 'warn' } else { 'ok' })
    Set-HTStatTile -Module $Module -Key 'legacy' -Value ([string]$Stats.Legacy) -Tone $(if ($Stats.Legacy) { 'warn' } else { 'ok' }) -Label "Starsze protokoły ($($Stats.LegacyAccounts) kont)"
    Set-HTStatTile -Module $Module -Key 'risky' -Value ([string]$Stats.Risky) -Tone $(if ($Stats.Risky) { 'crit' } else { 'ok' })
}

function Add-HTSignInRowActions {
    # Akcje na wierszach z kontem (Konto albo Użytkownik): wpisy konta z pamięci, lista użytkowników, diagnoza, blokada
    param([Parameter(Mandatory)][hashtable]$Module)
    $upnOf = { param($rows) @($rows | ForEach-Object { foreach ($n in 'Konto', 'Użytkownik') { if ($_.PSObject.Properties[$n] -and "$($_.$n)" -match '@') { [string]$_.$n } } } | Select-Object -Unique) }
    $Module.Data.UpnOf = $upnOf
    Add-HTRowAction -Module $Module -Text 'Pokaż wpisy konta' -Icon 'E81C' -Action {
        param($m, $rows)
        $upn = @(& $m.Data.UpnOf $rows)[0]
        if (-not $upn) { Show-HTToast 'Zaznacz wiersz z kontem.' 'warn'; return }
        Show-HTSignInCachedView -Module $m -View 'Entries' -Account $upn
    }
    Add-HTRowAction -Module $Module -Text 'Zaznacz na liście użytkowników' -Icon 'E8B3' -Action {
        param($m, $rows)
        $upns = @(& $m.Data.UpnOf $rows | ForEach-Object { $_.ToLowerInvariant() })
        $p = Get-HTPanel 'm365users'
        $found = 0
        foreach ($r in $p.Table.Rows) { if ($upns -contains ([string]$r['Sub']).Split(' ')[0].ToLowerInvariant()) { $r['Sel'] = $true; $found++ } }
        Update-HTTargetCount $p
        Show-HTToast "Zaznaczono na liście użytkowników Microsoft 365: $found (np. reset hasła, diagnoza logowania)." 'ok'
    }
    Add-HTRowAction -Module $Module -Text 'Diagnoza logowania konta' -Icon 'E9D9' -Action {
        param($m, $rows)
        $upn = @(& $m.Data.UpnOf $rows)[0]
        if (-not $upn) { Show-HTToast 'Zaznacz wiersz z kontem.' 'warn'; return }
        $p = Get-HTPanel 'm365users'
        $found = $false
        foreach ($r in $p.Table.Rows) { $hit = ([string]$r['Sub']).Split(' ')[0] -eq $upn; $r['Sel'] = $hit; if ($hit) { $found = $true } }
        Update-HTTargetCount $p
        if (-not $found) { Show-HTToast "Konta $upn nie ma na liście użytkowników Microsoft 365 - wczytaj listę w przestrzeni Microsoft 365." 'warn' 7; return }
        Show-HTModule -Key 'm365.diag'
    }
    Add-HTRowAction -Module $Module -Text 'Zablokuj logowanie i unieważnij sesje' -Icon 'E72E' -Danger -Action {
        param($m, $rows)
        $targets = @(& $m.Data.UpnOf $rows | ForEach-Object { [PSCustomObject]@{ UPN = $_ } })
        if (-not $targets.Count) { Show-HTToast 'Zaznacz wiersze z kontami.' 'warn'; return }
        Invoke-HTRowAction -Module $m -Name 'Blokada logowania' -Rows $targets -Danger -Confirm 'Zablokować logowanie i unieważnić wszystkie sesje zaznaczonych kont (np. po potwierdzonym przejęciu)?' -Label { param($r) $r.UPN } -Action {
            param($r)
            $u = Resolve-HTM365User -Identity $r.UPN
            Set-HTM365UserEnabled -Id $u.id -Enabled $false -RevokeSessions $true
            Register-HTUndo -Operation 'Blokada logowania' -Object $r.UPN -Kind 'UserEnabled' -Data @{ UserId = $u.id; Enabled = $true }
            'Zablokowano, sesje unieważnione'
        }
    }
    $Module.RowDoubleClick = {
        param($m, $row)
        $item = Get-HTObjectValue $row '__obj'
        $upn = if ($item) { @(& $m.Data.UpnOf @($item))[0] } else { '' }
        if ($upn -and -not $m.Data.Account) { Show-HTSignInCachedView -Module $m -View 'Entries' -Account $upn }
        else { Show-HTRowDetails -Module $m -Row $row }
    }
}

Register-HTModule -Workspace 'Security' -Category 'Logowania' -Key 'sec.signins' -Title 'Przegląd logowań' -Icon 'E9D9' -Service 'Graph' `
    -Description 'Ogólny obraz logowań w organizacji z ostatniego dnia, 7 albo 30 dni: liczby (logowania, nieudane, konta wymagające uwagi, bez MFA, starsze protokoły, ryzykowne) i lista «Wymaga uwagi» z zaleceniami - ataki na hasło, udane logowanie po serii nieudanych, odrzucone MFA, logowania z kilku krajów, starsze protokoły, ryzyko, Smart Lockout, logowania bez MFA. Widoki kont, wpisów, aplikacji, krajów i błędów bez ponownego pobierania (AuditLog.Read.All, Entra ID P1).' -Build {
    param($m)
    foreach ($t in @(@('total', 'Logowania', 'E81C'), @('failed', 'Nieudane logowania', 'E7BA'), @('attention', 'Konta wymagające uwagi', 'E730'), @('nomfa', 'Konta logujące się bez MFA', 'E8D7'), @('legacy', 'Starsze protokoły', 'E8AB'), @('risky', 'Ryzykowne logowania', 'E721'))) {
        Add-HTStatTile -Module $m -Key $t[0] -Label $t[1] -Icon $t[2] | Out-Null
    }
    $m.Data.Views = Get-HTSignInOverviewViews
    $row = Add-HTToolbarRow -Module $m
    Add-HTLabel -Parent $row -Text 'Okres:' | Out-Null
    $m.C.Period = Add-HTComboBox -Parent $row -Items @((Get-HTSignInLogPeriods).Values) -Selected 1 -Width 170
    $m.C.NonInteractive = Add-HTCheckBox -Parent $row -Text 'Także nieinteraktywne (dużo wpisów, dłużej)'
    Add-HTLabel -Parent $row -Text 'Maks. wpisów:' | Out-Null
    $m.C.Max = Add-HTNumeric -Parent $row -Value 20000 -Minimum 500 -Maximum 200000
    Add-HTButton -Parent $row -Module $m -Text 'Analizuj logowania' -Icon 'E9D9' -Primary -OnClick {
        param($m)
        $q = @{ Days = [int]@((Get-HTSignInLogPeriods).Keys)[[Math]::Max(0, $m.C.Period.SelectedIndex)]; Kind = $(if (Test-HTChecked $m.C.NonInteractive) { 'All' } else { 'Interactive' }); Result = 'All'; User = ''; App = ''; Max = [int](Get-HTNum $m.C.Max) }
        Set-HTSignInOverviewTiles -Module $m -Stats $null
        $cache = Invoke-HTSignInFetch -Module $m -Query $q -Overview
        if ($cache) {
            Set-HTSignInOverviewTiles -Module $m -Stats $cache.Stats
            Set-HTStatus -Text "Logowań: $($cache.Stats.Total), nieudanych: $($cache.Stats.Failed), kont wymagających uwagi: $($cache.Stats.AttentionAccounts)"
        }
    } | Out-Null
    $row2 = Add-HTToolbarRow -Module $m
    Add-HTLabel -Parent $row2 -Text 'Widok:' | Out-Null
    $m.C.View = Add-HTComboBox -Parent $row2 -Items @((Get-HTSignInOverviewViews).Values) -Width 220
    Add-HTLabel -Parent $row2 -Hint -Text 'Liczby i wnioski z pobranych logowań; zmiana widoku - bez ponownego pobierania. Szczegółowe filtry (konto, aplikacja, wynik): «Logi logowań».' | Out-Null
    Register-HTControlHandler -Control $m.C.View -EventName 'SelectionChanged' -Module $m -Action { param($m, $s) Show-HTSignInCachedView -Module $m -View (Get-HTSignInViewKey -Module $m) }
    Add-HTSignInRowActions -Module $m
}

Register-HTModule -Workspace 'Security' -Category 'Logowania' -Key 'sec.signinlog' -Title 'Logi logowań' -Icon 'E81C' -Service 'Graph' `
    -Description 'Logowania wszystkich kont z ostatniego dnia, 7 albo 30 dni: interaktywne i nieinteraktywne, udane i nieudane, filtr konta i aplikacji. Widoki: wpisy, konta (nieudane, kraje, adresy IP, najczęstszy błąd), aplikacje, kraje i błędy z opisem. Dziennik Entra ID przechowuje 30 dni (AuditLog.Read.All, Entra ID P1).' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTLabel -Parent $row -Text 'Okres:' | Out-Null
    $m.C.Period = Add-HTComboBox -Parent $row -Items @((Get-HTSignInLogPeriods).Values) -Width 170
    Add-HTLabel -Parent $row -Text 'Rodzaj:' | Out-Null
    $m.C.Kind = Add-HTComboBox -Parent $row -Items @((Get-HTSignInLogKinds).Values) -Width 290
    Add-HTLabel -Parent $row -Text 'Wynik:' | Out-Null
    $m.C.Result = Add-HTComboBox -Parent $row -Items @((Get-HTSignInLogResults).Values) -Width 120
    $row2 = Add-HTToolbarRow -Module $m
    Add-HTLabel -Parent $row2 -Text 'Konto:' | Out-Null
    $m.C.User = Add-HTTextBox -Parent $row2 -Placeholder 'UPN albo jego początek (puste - wszystkie)' -Width 260
    Add-HTLabel -Parent $row2 -Text 'Aplikacja:' | Out-Null
    $m.C.App = Add-HTTextBox -Parent $row2 -Placeholder 'początek nazwy, np. Microsoft Teams' -Width 220
    Add-HTLabel -Parent $row2 -Text 'Maks. wpisów:' | Out-Null
    $m.C.Max = Add-HTNumeric -Parent $row2 -Value 5000 -Minimum 100 -Maximum 200000
    $row3 = Add-HTToolbarRow -Module $m
    Add-HTLabel -Parent $row3 -Text 'Widok:' | Out-Null
    $m.C.View = Add-HTComboBox -Parent $row3 -Items @((Get-HTSignInLogViews).Values) -Width 220
    Add-HTButton -Parent $row3 -Module $m -Text 'Pobierz logowania' -Icon 'E81C' -Primary -OnClick {
        param($m)
        $c = $m.C
        $q = @{
            Days = [int]@((Get-HTSignInLogPeriods).Keys)[[Math]::Max(0, $c.Period.SelectedIndex)]; Kind = [string]@((Get-HTSignInLogKinds).Keys)[[Math]::Max(0, $c.Kind.SelectedIndex)]
            Result = [string]@((Get-HTSignInLogResults).Keys)[[Math]::Max(0, $c.Result.SelectedIndex)]; User = ([string]$c.User.Text).Trim(); App = ([string]$c.App.Text).Trim(); Max = [int](Get-HTNum $c.Max)
        }
        $cache = Invoke-HTSignInFetch -Module $m -Query $q
        if ($cache) {
            $raw = @($cache.Raw)
            Set-HTStatus -Text "Logowań: $($raw.Count), nieudanych: $(@($raw | Where-Object { [int]$_.status.errorCode -ne 0 }).Count) - zmiana «Widoku» bez ponownego pobierania"
        }
    } | Out-Null
    Add-HTLabel -Parent $row3 -Hint -Text 'Zmiana widoku pokazuje pobrane logowania inaczej - bez ponownego pobierania. Nieinteraktywnych logowań bywa bardzo dużo: zacznij od 1 dnia albo filtra konta.' | Out-Null
    Register-HTControlHandler -Control $m.C.View -EventName 'SelectionChanged' -Module $m -Action { param($m, $s) Show-HTSignInCachedView -Module $m -View (Get-HTSignInViewKey -Module $m) }
    Add-HTSignInRowActions -Module $m
}
#endregion

#region Entra ID
Register-HTModule -Workspace 'Security' -Category 'Entra ID' -Key 'sec.ca' -Title 'Dostęp warunkowy' -Icon 'E83D' -Service 'Graph' `
    -Description 'Zasady dostępu warunkowego: kogo obejmują i kogo wykluczają (z nazwami grup i ról), aplikacje, warunki, wymagane kontrole i sesja. Szare - wyłączone, żółte - blokujące.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTButton -Parent $row -Module $m -Text 'Pobierz zasady' -Icon 'E72C' -Primary -OnClick {
        param($m)
        if (-not (Assert-HTGraphScopes -Scopes @('Policy.Read.All') -Feature 'Dostęp warunkowy')) { return }
        Invoke-HTQuery -Module $m -Name 'Dostęp warunkowy' -Background -ScriptBlock { param($a) Get-HTConditionalAccessPolicies }
    } | Out-Null
    Add-HTLabel -Parent $row -Hint -Text 'Zasady obejmujące konkretne konto: Microsoft 365 > Bezpieczeństwo > Dostęp warunkowy konta.' | Out-Null
    Add-HTRowAction -Module $m -Text 'Pokaż definicję (JSON)' -Icon 'E943' -Action {
        param($m, $rows)
        foreach ($r in @($rows | Select-Object -First 3)) { Show-HTTextDialog -Title "Zasada: $($r.Zasada)" -Subtitle 'Definicja z Microsoft Graph' -Text (ConvertTo-Json -InputObject $r.__policy -Depth 12) }
    }
    Add-HTRowAction -Module $m -Text 'Otwórz w Entra' -Icon 'E8A7' -Action {
        param($m, $rows)
        foreach ($r in @($rows | Select-Object -First 3)) { Start-Process "https://entra.microsoft.com/#view/Microsoft_AAD_ConditionalAccess/PolicyBlade/policyId/$($r.Id)" }
    }
}

Register-HTModule -Workspace 'Security' -Category 'Entra ID' -Key 'sec.risky' -Title 'Ryzykowni użytkownicy' -Icon 'E7BA' -Service 'Graph' `
    -Description 'Konta oznaczone przez Entra ID Protection (licencja P2): poziom i stan ryzyka. Prawy przycisk - potwierdzenie przejęcia, odrzucenie ryzyka, wykrycia, blokada konta.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    $m.C.All = Add-HTCheckBox -Parent $row -Text 'Także rozwiązane i odrzucone'
    Add-HTButton -Parent $row -Module $m -Text 'Pobierz' -Icon 'E72C' -Primary -OnClick {
        param($m)
        if (-not (Assert-HTGraphScopes -Scopes @('IdentityRiskyUser.ReadWrite.All', 'IdentityRiskEvent.Read.All') -Feature 'Ryzykowni użytkownicy')) { return }
        Invoke-HTQuery -Module $m -Name 'Ryzykowni użytkownicy' -Background -Arguments @{ All = (Test-HTChecked $m.C.All) } -ScriptBlock { param($a) Get-HTRiskyUsers -IncludeRemediated:$a.All }
    } | Out-Null
    $refresh = { param($m) Invoke-HTQuery -Module $m -Name 'Ryzykowni użytkownicy' -Background -Arguments @{ All = (Test-HTChecked $m.C.All) } -ScriptBlock { param($a) Get-HTRiskyUsers -IncludeRemediated:$a.All } }
    $m.Data.Refresh = $refresh
    Add-HTRowAction -Module $m -Text 'Pokaż wykrycia ryzyka (30 dni)' -Icon 'E721' -Action {
        param($m, $rows)
        $data = @(foreach ($r in @($rows | Select-Object -First 10)) { Get-HTRiskDetections -UserId $r.Id -Days 30 })
        Show-HTDataViewer -Title 'Wykrycia ryzyka' -Data $data -Description 'Zdarzenia Entra ID Protection (np. nietypowa lokalizacja, wyciek poświadczeń, anonimowy adres IP).' -ExportName 'wykrycia_ryzyka' -Icon 'E7BA'
    }
    Add-HTRowAction -Module $m -Text 'Odrzuć ryzyko (fałszywy alarm)' -Icon 'E73E' -Danger -Action {
        param($m, $rows)
        Invoke-HTRowAction -Module $m -Name 'Odrzucenie ryzyka' -Rows $rows -Confirm 'Odrzucić ryzyko zaznaczonych kont (zweryfikowane - to był właściciel konta)?' -Label { param($r) $r.UPN } -Action { param($r) Set-HTRiskyUserState -UserIds @($r.Id) -Action Dismiss; 'Odrzucono' } -Refresh $m.Data.Refresh
    }
    Add-HTRowAction -Module $m -Text 'Potwierdź przejęcie konta' -Icon 'E7BA' -Danger -Action {
        param($m, $rows)
        Invoke-HTRowAction -Module $m -Name 'Potwierdzenie przejęcia konta' -Rows $rows -Danger -Confirm 'Oznaczyć konta jako przejęte (ryzyko wysokie - zasady ryzyka wymuszą zmianę hasła lub zablokują logowanie)?' -Label { param($r) $r.UPN } -Action { param($r) Set-HTRiskyUserState -UserIds @($r.Id) -Action ConfirmCompromised; 'Potwierdzono przejęcie' } -Refresh $m.Data.Refresh
    }
    Add-HTRowAction -Module $m -Text 'Zablokuj logowanie i unieważnij sesje' -Icon 'E72E' -Danger -Action {
        param($m, $rows)
        Invoke-HTRowAction -Module $m -Name 'Blokada logowania' -Rows $rows -Danger -Confirm 'Zablokować logowanie i unieważnić wszystkie sesje zaznaczonych kont?' -Label { param($r) $r.UPN } -Action {
            param($r)
            Set-HTM365UserEnabled -Id $r.Id -Enabled $false -RevokeSessions $true
            Register-HTUndo -Operation 'Blokada logowania' -Object $r.UPN -Kind 'UserEnabled' -Data @{ UserId = $r.Id; Enabled = $true }
            'Zablokowano, sesje unieważnione'
        }
    }
}

Register-HTModule -Workspace 'Security' -Category 'Entra ID' -Key 'sec.detections' -Title 'Wykrycia ryzyka' -Icon 'E721' -Service 'Graph' `
    -Description 'Zdarzenia ryzyka logowania i użytkowników (Entra ID Protection) z ostatnich dni: typ, adres IP, lokalizacja, poziom.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTLabel -Parent $row -Text 'Dni:' | Out-Null
    $m.C.Days = Add-HTNumeric -Parent $row -Value 7 -Minimum 1 -Maximum 90
    Add-HTButton -Parent $row -Module $m -Text 'Pobierz' -Icon 'E72C' -Primary -OnClick {
        param($m)
        if (-not (Assert-HTGraphScopes -Scopes @('IdentityRiskEvent.Read.All') -Feature 'Wykrycia ryzyka')) { return }
        Invoke-HTQuery -Module $m -Name 'Wykrycia ryzyka' -Background -Arguments @{ Days = (Get-HTNum $m.C.Days) } -ScriptBlock { param($a) Get-HTRiskDetections -Days $a.Days }
    } | Out-Null
}

Register-HTModule -Workspace 'Security' -Category 'Entra ID' -Key 'sec.audit' -Title 'Dziennik inspekcji Entra' -Icon 'E81C' -Service 'Graph' `
    -Description 'Kto co zmienił w katalogu: konta, grupy, role, aplikacje, zasady - z wartościami przed i po zmianie. Filtr po wykonującym (UPN), celu i kategorii.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTLabel -Parent $row -Text 'Dni:' | Out-Null
    $m.C.Days = Add-HTNumeric -Parent $row -Value 7 -Minimum 1 -Maximum 30
    $m.C.Actor = Add-HTTextBox -Parent $row -Width 220 -Placeholder 'Wykonał (UPN, opcjonalnie)'
    $m.C.Target = Add-HTTextBox -Parent $row -Width 200 -Placeholder 'Cel zawiera (opcjonalnie)'
    $m.C.Category = Add-HTComboBox -Parent $row -Width 200 -Items @('(wszystkie kategorie)', 'UserManagement', 'GroupManagement', 'RoleManagement', 'ApplicationManagement', 'Policy', 'DirectoryManagement', 'Device', 'UserAuthenticationMethod')
    Add-HTButton -Parent $row -Module $m -Text 'Szukaj' -Icon 'E721' -Primary -OnClick {
        param($m)
        $category = Get-HTComboText $m.C.Category
        if ($category -like '(*') { $category = '' }
        Invoke-HTQuery -Module $m -Name 'Dziennik inspekcji Entra' -Background -Arguments @{ Days = (Get-HTNum $m.C.Days); Actor = $m.C.Actor.Text.Trim(); Target = $m.C.Target.Text.Trim(); Category = $category } -ScriptBlock {
            param($a)
            Get-HTDirectoryAudits -Days $a.Days -Actor $a.Actor -Target $a.Target -Category $a.Category
        }
    } | Out-Null
}

Register-HTModule -Workspace 'Security' -Category 'Entra ID' -Key 'sec.pim' -Title 'Role uprzywilejowane (PIM)' -Icon 'E7EF' -Service 'Graph' `
    -Description 'Przypisania ról katalogu: aktywne stałe i czasowe oraz uprawnione w PIM (wymagające aktywacji). Żółte - stałe przypisanie roli Global Administrator lub Privileged Role Administrator.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTButton -Parent $row -Module $m -Text 'Pobierz przypisania' -Icon 'E72C' -Primary -OnClick {
        param($m)
        Invoke-HTQuery -Module $m -Name 'Role uprzywilejowane' -Background -ScriptBlock { param($a) Get-HTPrivilegedRoleAssignments }
    } | Out-Null
    Add-HTButton -Parent $row -Module $m -Text 'Otwórz PIM' -Icon 'E8A7' -OnClick { param($m) Start-Process 'https://entra.microsoft.com/#view/Microsoft_Azure_PIMCommon/CommonMenuBlade/~/quickStart' } | Out-Null
}
#endregion

#region Aplikacje
Register-HTModule -Workspace 'Security' -Category 'Aplikacje' -Key 'sec.creds' -Title 'Sekrety i certyfikaty aplikacji' -Icon 'E8D7' -Service 'Graph' `
    -Description 'Wygasające i wygasłe sekrety klienta oraz certyfikaty rejestracji aplikacji i aplikacji firmowych (np. certyfikaty SAML) - zanim integracja przestanie działać.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTLabel -Parent $row -Text 'Wygasające w ciągu (dni):' | Out-Null
    $m.C.Days = Add-HTNumeric -Parent $row -Value 30 -Minimum 1 -Maximum 3650
    $m.C.All = Add-HTCheckBox -Parent $row -Text 'Pokaż wszystkie (także ważne dłużej)'
    $m.C.NoSp = Add-HTCheckBox -Parent $row -Text 'Bez aplikacji firmowych'
    Add-HTButton -Parent $row -Module $m -Text 'Sprawdź' -Icon 'E72C' -Primary -OnClick {
        param($m)
        if (-not (Assert-HTGraphScopes -Scopes @('Application.Read.All') -Feature 'Sekrety i certyfikaty aplikacji')) { return }
        Invoke-HTQuery -Module $m -Name 'Sekrety i certyfikaty aplikacji' -Background -Arguments @{ Days = (Get-HTNum $m.C.Days); All = (Test-HTChecked $m.C.All); NoSp = (Test-HTChecked $m.C.NoSp) } -ScriptBlock {
            param($a)
            Get-HTAppCredentialExpiry -Days $a.Days -IncludeAll:$a.All -NoServicePrincipals:$a.NoSp | Sort-Object { if ($null -eq $_.'Dni do końca') { 99999 } else { $_.'Dni do końca' } }
        }
    } | Out-Null
    Add-HTRowAction -Module $m -Text 'Otwórz aplikację w Entra' -Icon 'E8A7' -Action {
        param($m, $rows)
        foreach ($r in @($rows | Select-Object -First 3)) {
            if ($r.__kind -eq 'Rejestracja aplikacji') { Start-Process "https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/ApplicationMenuBlade/~/Credentials/appId/$($r.AppId)" }
            else { Start-Process "https://entra.microsoft.com/#view/Microsoft_AAD_IAM/ManagedAppMenuBlade/~/Overview/objectId/$($r.Id)/appId/$($r.AppId)" }
        }
    }
    Add-HTRowAction -Module $m -Text 'Usuń sekret klienta' -Icon 'E74D' -Danger -Action {
        param($m, $rows)
        $secrets = @($rows | Where-Object { $_.__type -eq 'Sekret' })
        if (-not $secrets.Count) { Show-HTWarning 'Zaznacz wiersze z sekretami (certyfikaty usuwa się w portalu Entra).'; return }
        if (-not (Assert-HTGraphScopes -Scopes @('Application.ReadWrite.All') -Feature 'Usuwanie sekretów aplikacji')) { return }
        Invoke-HTRowAction -Module $m -Name 'Usunięcie sekretu aplikacji' -Rows $secrets -Danger -TypeToConfirm 'USUŃ' -Confirm 'Usunąć wybrane sekrety klienta? Aplikacje korzystające z nich przestaną się uwierzytelniać - usuwaj tylko wygasłe lub nieużywane.' -Label { param($r) "$($r.Aplikacja) - $($r.Opis)" } -Action {
            param($r)
            Remove-HTAppPassword -ObjectId $r.Id -KeyId $r.KeyId -ServicePrincipal:($r.__kind -ne 'Rejestracja aplikacji')
            'Usunięto sekret'
        }
    }
}

Register-HTModule -Workspace 'Security' -Category 'Aplikacje' -Key 'sec.consents' -Title 'Zgody aplikacji' -Icon 'E8D7' -Service 'Graph' `
    -Description 'Zgody delegowane w całym tenancie: aplikacja, wydawca, kto udzielił i jakie uprawnienia. Czerwone - szerokie uprawnienia (poczta, pliki, katalog) od niezweryfikowanego wydawcy, udzielone przez użytkownika.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    $m.C.Risky = Add-HTCheckBox -Parent $row -Text 'Tylko szerokie uprawnienia' -Checked $true
    Add-HTButton -Parent $row -Module $m -Text 'Pobierz zgody' -Icon 'E72C' -Primary -OnClick {
        param($m)
        Invoke-HTQuery -Module $m -Name 'Zgody aplikacji' -Background -Arguments @{ Risky = (Test-HTChecked $m.C.Risky) } -ScriptBlock { param($a) Get-HTOAuthGrants -OnlyRisky:$a.Risky }
    } | Out-Null
    Add-HTRowAction -Module $m -Text 'Cofnij zgodę' -Icon 'E74D' -Danger -Action {
        param($m, $rows)
        if (-not (Assert-HTGraphScopes -Scopes @('DelegatedPermissionGrant.ReadWrite.All') -Feature 'Cofanie zgód aplikacji')) { return }
        Invoke-HTRowAction -Module $m -Name 'Cofnięcie zgody aplikacji' -Rows $rows -Danger -Confirm 'Cofnąć wybrane zgody? Zgoda administratora (wszyscy) dotyczy całej organizacji.' -Label { param($r) "$($r.Aplikacja) ($($r.Zgoda))" } -Action { param($r) Remove-HTOAuthGrant -GrantId $r.Id; 'Cofnięto' }
    }
}
#endregion

#region Defender
Register-HTModule -Workspace 'Security' -Category 'Defender' -Key 'sec.alerts' -Title 'Alerty Defender' -Icon 'E7BA' -Service 'Graph' `
    -Description 'Alerty Microsoft Defender XDR (punkty końcowe, Office 365, tożsamości, aplikacje w chmurze). Prawy przycisk - zmiana stanu, portal, izolacja urządzenia z alertu.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTLabel -Parent $row -Text 'Dni:' | Out-Null
    $m.C.Days = Add-HTNumeric -Parent $row -Value 7 -Minimum 1 -Maximum 180
    $m.C.Resolved = Add-HTCheckBox -Parent $row -Text 'Także rozwiązane'
    $m.Data.Refresh = {
        param($m)
        Invoke-HTQuery -Module $m -Name 'Alerty Defender' -Background -Arguments @{ Days = (Get-HTNum $m.C.Days); Resolved = (Test-HTChecked $m.C.Resolved) } -ScriptBlock { param($a) Get-HTDefenderAlerts -Days $a.Days -IncludeResolved:$a.Resolved }
    }
    Add-HTButton -Parent $row -Module $m -Text 'Pobierz alerty' -Icon 'E72C' -Primary -OnClick {
        param($m)
        if (-not (Assert-HTGraphScopes -Scopes @('SecurityAlert.ReadWrite.All') -Feature 'Alerty Microsoft Defender')) { return }
        & $m.Data.Refresh $m
    } | Out-Null
    Add-HTRowAction -Module $m -Text 'Oznacz: w toku' -Icon 'E916' -Danger -Action {
        param($m, $rows)
        Invoke-HTRowAction -Module $m -Name 'Alert w toku' -Rows $rows -Label { param($r) $r.Alert } -Action { param($r) Set-HTDefenderAlertStatus -AlertId $r.Id -Status inProgress; 'W toku' } -Refresh $m.Data.Refresh
    }
    Add-HTRowAction -Module $m -Text 'Rozwiąż alert…' -Icon 'E73E' -Danger -Action {
        param($m, $rows)
        $form = Show-HTFormDialog -Title 'Rozwiązanie alertów' -Description "Alerty: $($rows.Count)" -Icon 'E73E' -OkText 'Rozwiąż' -Fields @(
            @{ Name = 'Classification'; Label = 'Klasyfikacja'; Type = 'Combo'; Options = @('truePositive', 'falsePositive', 'informationalExpectedActivity', 'unknown') }
            @{ Name = 'Comment'; Label = 'Komentarz'; Type = 'Multiline'; Height = 60 }
        )
        if (-not $form) { return }
        Invoke-HTRowAction -Module $m -Name 'Rozwiązanie alertu' -Rows $rows -Label { param($r) $r.Alert } -Action { param($r) Set-HTDefenderAlertStatus -AlertId $r.Id -Status resolved -Classification $form.Classification -Comment $form.Comment; "Rozwiązano ($($form.Classification))" } -Refresh $m.Data.Refresh
    }
    Add-HTRowAction -Module $m -Text 'Otwórz w portalu Defender' -Icon 'E8A7' -Action {
        param($m, $rows)
        foreach ($r in @($rows | Select-Object -First 3)) { Open-HTSecurityLink $r.Link }
    }
    Add-HTRowAction -Module $m -Text 'Izoluj urządzenie z alertu…' -Icon 'E72E' -Danger -Action {
        param($m, $rows)
        $devices = @($rows | ForEach-Object { $_.__devices } | Where-Object { $_ -and $_.MdeId })
        if (-not $devices.Count) { Show-HTWarning 'Zaznaczone alerty nie wskazują urządzenia Defender for Endpoint.'; return }
        Invoke-HTDefenderIsolationInteractive -Machines @($devices | ForEach-Object { [PSCustomObject]@{ Urządzenie = $_.Name; Id = $_.MdeId } }) -Isolate $true -Module $m
    }
}

Register-HTModule -Workspace 'Security' -Category 'Defender' -Key 'sec.incidents' -Title 'Incydenty Defender' -Icon 'E7C1' -Service 'Graph' `
    -Description 'Incydenty Microsoft Defender XDR (powiązane alerty z wielu źródeł): ważność, stan, klasyfikacja, przypisanie.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTLabel -Parent $row -Text 'Dni:' | Out-Null
    $m.C.Days = Add-HTNumeric -Parent $row -Value 30 -Minimum 1 -Maximum 180
    $m.C.Resolved = Add-HTCheckBox -Parent $row -Text 'Także rozwiązane'
    $m.Data.Refresh = {
        param($m)
        Invoke-HTQuery -Module $m -Name 'Incydenty Defender' -Background -Arguments @{ Days = (Get-HTNum $m.C.Days); Resolved = (Test-HTChecked $m.C.Resolved) } -ScriptBlock { param($a) Get-HTDefenderIncidents -Days $a.Days -IncludeResolved:$a.Resolved }
    }
    Add-HTButton -Parent $row -Module $m -Text 'Pobierz incydenty' -Icon 'E72C' -Primary -OnClick {
        param($m)
        if (-not (Assert-HTGraphScopes -Scopes @('SecurityIncident.ReadWrite.All') -Feature 'Incydenty Microsoft Defender')) { return }
        & $m.Data.Refresh $m
    } | Out-Null
    Add-HTRowAction -Module $m -Text 'Oznacz: w toku' -Icon 'E916' -Danger -Action {
        param($m, $rows)
        Invoke-HTRowAction -Module $m -Name 'Incydent w toku' -Rows $rows -Label { param($r) $r.Incydent } -Action { param($r) Set-HTDefenderIncidentStatus -IncidentId $r.Id -Status inProgress; 'W toku' } -Refresh $m.Data.Refresh
    }
    Add-HTRowAction -Module $m -Text 'Rozwiąż incydent…' -Icon 'E73E' -Danger -Action {
        param($m, $rows)
        $form = Show-HTFormDialog -Title 'Rozwiązanie incydentów' -Description "Incydenty: $($rows.Count)" -Icon 'E73E' -OkText 'Rozwiąż' -Fields @(
            @{ Name = 'Classification'; Label = 'Klasyfikacja'; Type = 'Combo'; Options = @('truePositive', 'falsePositive', 'informationalExpectedActivity', 'unknown') }
        )
        if (-not $form) { return }
        Invoke-HTRowAction -Module $m -Name 'Rozwiązanie incydentu' -Rows $rows -Label { param($r) $r.Incydent } -Action { param($r) Set-HTDefenderIncidentStatus -IncidentId $r.Id -Status resolved -Classification $form.Classification; 'Rozwiązano' } -Refresh $m.Data.Refresh
    }
    Add-HTRowAction -Module $m -Text 'Otwórz w portalu Defender' -Icon 'E8A7' -Action {
        param($m, $rows)
        foreach ($r in @($rows | Select-Object -First 3)) { Open-HTSecurityLink $r.Link }
    }
}

function Invoke-HTDefenderIsolationInteractive {
    # Izolacja lub zwolnienie urządzeń Defender for Endpoint z komentarzem (zapis w historii akcji urządzenia)
    param([Parameter(Mandatory)][object[]]$Machines, [bool]$Isolate = $true, [string]$Type = 'Full', [hashtable]$Module)
    if (-not (Assert-HTWriteAllowed -Operation 'Izolacja urządzenia')) { return }
    $names = @($Machines | ForEach-Object { $_.Urządzenie })
    $form = Show-HTFormDialog -Title $(if ($Isolate) { 'Izolacja urządzeń' } else { 'Zwolnienie z izolacji' }) -Icon 'E72E' -Danger:$Isolate -OkText $(if ($Isolate) { 'Izoluj' } else { 'Zwolnij' }) `
        -Description "Urządzenia: $($names -join ', ')" -Fields @(
        if ($Isolate) { @{ Name = 'Type'; Label = 'Rodzaj izolacji'; Type = 'Combo'; Options = @('Full', 'Selective'); Default = $Type; Hint = 'Selective - urządzenie zachowuje dostęp do Outlook, Teams i Skype (Windows 10 1709+).' } }
        @{ Name = 'Comment'; Label = 'Komentarz (widoczny w historii akcji urządzenia)'; Required = $true; Default = "Helpdesk Tools - $env:USERNAME" }
    )
    if (-not $form) { return }
    $mode = if ($Isolate) { [string]$form.Type } else { 'Full' }
    $rows = foreach ($mc in $Machines) {
        try {
            $text = Set-HTDefenderIsolation -MachineId $mc.Id -Isolate $Isolate -Comment $form.Comment -Type $mode
            Add-HTOperationRecord -Operation $(if ($Isolate) { 'Izolacja urządzenia' } else { 'Zwolnienie z izolacji' }) -Object $mc.Urządzenie -Details $text -Module 'Defender'
            if ($Isolate) { Register-HTUndo -Operation 'Izolacja urządzenia' -Object $mc.Urządzenie -Kind 'DefenderIsolation' -Data @{ MachineId = $mc.Id } }
            [PSCustomObject]@{ Obiekt = $mc.Urządzenie; Status = 'OK'; Szczegóły = $text }
        }
        catch {
            Add-HTOperationRecord -Operation $(if ($Isolate) { 'Izolacja urządzenia' } else { 'Zwolnienie z izolacji' }) -Object $mc.Urządzenie -Status 'Błąd' -Details $_.Exception.Message -Module 'Defender'
            [PSCustomObject]@{ Obiekt = $mc.Urządzenie; Status = 'Błąd'; Szczegóły = $_.Exception.Message; __flag = 'crit' }
        }
    }
    Show-HTDataViewer -Title 'Izolacja urządzeń' -Data @($rows) -Description 'Stan akcji: Izolacja urządzeń > «Historia akcji».' -ExportName 'izolacja' -Icon 'E72E'
}

Register-HTModule -Workspace 'Security' -Category 'Defender' -Key 'sec.isolate' -Title 'Izolacja urządzeń' -Icon 'E72E' -Service 'Graph' `
    -Description 'Odcięcie zainfekowanego komputera od sieci (Defender for Endpoint) i zwolnienie z izolacji. Wymaga aplikacji z uprawnieniami Machine.Read i Machine.Isolate (Ustawienia > Defender).' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    $m.C.Name = Add-HTTextBox -Parent $row -Width 260 -Placeholder 'Nazwa komputera (początek nazwy)'
    Add-HTButton -Parent $row -Module $m -Text 'Szukaj' -Icon 'E721' -Primary -OnClick {
        param($m)
        $name = $m.C.Name.Text.Trim()
        if (-not $name) { Show-HTWarning 'Wpisz nazwę komputera.'; return }
        if (-not $Global:HTConfig.DefenderClientId) { Show-HTWarning -Title 'Defender for Endpoint' -Text "Ustaw Client ID aplikacji w Ustawieniach (Automatyzacja i Defender).`n`nAplikacja (rejestracja w Entra ID): uprawnienia delegowane WindowsDefenderATP > Machine.Read, Machine.Isolate (zgoda administratora), platforma «Aplikacje mobilne i klasyczne» z adresem http://localhost."; return }
        Invoke-HTQuery -Module $m -Name 'Urządzenia Defender' -ScriptBlock { Find-HTDefenderMachine -Name $name }
    } | Out-Null
    Add-HTRowAction -Module $m -Text 'Izoluj (pełna izolacja)' -Icon 'E72E' -Danger -Action { param($m, $rows) Invoke-HTDefenderIsolationInteractive -Machines $rows -Isolate $true -Type 'Full' -Module $m }
    Add-HTRowAction -Module $m -Text 'Izoluj selektywnie (Outlook, Teams działają)' -Icon 'E72E' -Danger -Action { param($m, $rows) Invoke-HTDefenderIsolationInteractive -Machines $rows -Isolate $true -Type 'Selective' -Module $m }
    Add-HTRowAction -Module $m -Text 'Zwolnij z izolacji' -Icon 'E785' -Action { param($m, $rows) Invoke-HTDefenderIsolationInteractive -Machines $rows -Isolate $false -Module $m }
    Add-HTRowAction -Module $m -Text 'Historia akcji urządzenia' -Icon 'E81C' -Action {
        param($m, $rows)
        $data = @(foreach ($r in @($rows | Select-Object -First 5)) { Get-HTDefenderMachineActions -MachineId $r.Id | ForEach-Object { $_ | Add-Member -NotePropertyName Urządzenie -NotePropertyValue $r.Urządzenie -PassThru } })
        Show-HTDataViewer -Title 'Historia akcji' -Data $data -ExportName 'akcje_defender' -Icon 'E81C'
    }
}
#endregion

#region Raporty
Register-HTModule -Workspace 'Security' -Category 'Raporty' -Key 'sec.admins' -Title 'Administratorzy: MFA i hasła' -Icon 'E7EF' -Service 'Graph' `
    -Description 'Członkowie ról administracyjnych (także uprawnieni w PIM) bez MFA, ze starym hasłem, synchronizowani z AD albo zablokowani. Czerwone - administrator bez zarejestrowanego MFA.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTLabel -Parent $row -Text 'Hasło starsze niż (dni):' | Out-Null
    $m.C.Days = Add-HTNumeric -Parent $row -Value 365 -Minimum 30 -Maximum 3650
    Add-HTButton -Parent $row -Module $m -Text 'Generuj raport' -Icon 'E9D2' -Primary -OnClick {
        param($m)
        if (-not (Assert-HTGraphScopes -Scopes @('AuditLog.Read.All', 'RoleManagement.Read.Directory') -Feature 'Raport administratorów')) { return }
        Invoke-HTQuery -Module $m -Name 'Administratorzy: MFA i hasła' -Background -Arguments @{ Days = (Get-HTNum $m.C.Days) } -ScriptBlock { param($a) Get-HTAdminSecurityReport -PasswordDays $a.Days | Sort-Object @{ Expression = { switch ($_.__flag) { 'crit' { 0 } 'warn' { 1 } default { 2 } } } }, Nazwa }
    } | Out-Null
}
#endregion
