# Przestrzeń robocza: Intune - urządzenia zarządzane (Microsoft Graph)

Register-HTWorkspace -Key 'Intune' -Title 'Intune' -Icon 'E7F8' -Panel 'devices' -Service 'Graph' `
    -Description 'Urządzenia Intune: szczegóły, zgodność, akcje zdalne (Defender, blokada, wipe), BitLocker i LAPS, raporty' `
    -Categories @('Migracja', 'Urządzenie', 'Akcje zdalne', 'Bezpieczeństwo', 'Autopilot', 'Aplikacje i aktualizacje', 'Porządki', 'Raporty')

$panel = New-HTTargetPanel -Key 'devices' -Title 'Urządzenia Intune' -Placeholder 'Szukaj (nazwa, użytkownik, numer seryjny, model)…' -EmptyIcon 'E7F8' `
    -EmptyText 'Połącz z Microsoft 365 i kliknij «Wczytaj».' -Describe {
    param($d)
    $sync = Get-HTDaysSince $d.LastSync
    @{ Key = $d.Id; Title = $d.DeviceName; Sub = "$(if ($d.UserPrincipalName) { $d.UserPrincipalName } else { 'bez użytkownika' }) • $($d.OperatingSystem) $($d.OsVersion)"
        Dot = $(switch ($d.ComplianceState) { 'compliant' { if ($null -ne $sync -and $sync -gt 30) { 'warn' } else { 'ok' } } 'noncompliant' { 'crit' } default { 'warn' } })
        Search = "$($d.SerialNumber) $($d.Model) $($d.Manufacturer) $($d.UserDisplayName) $($d.ComplianceState) $($d.Ownership)" }
}
Add-HTPanelLoader -Panel $panel -Service 'Graph' -Loader { param($p) Get-HTIntuneDevices } | Out-Null
Add-HTPanelHint -Panel $panel -Text 'Kropka: zielona - zgodne, czerwona - niezgodne, żółta - stan nieznany lub brak synchronizacji ponad 30 dni.' | Out-Null

function Get-HTDeviceLabel { param($d) [string]$d.DeviceName }

#region Migracja z hybrydy do Entra ID
function Select-HTIntunePanelDevices {
    # Zaznacza na liście urządzeń Intune (po lewej) urządzenia z wierszy wyników (kolumna __intuneId) - do akcji na fali urządzeń
    param([AllowEmptyCollection()][object[]]$Rows = @())
    $ids = @($Rows | ForEach-Object { if ($_.PSObject.Properties['__intuneId']) { [string]$_.__intuneId } } | Where-Object { $_ })
    $p = Get-HTPanel 'devices'
    if (-not $p -or $p.Table.Rows.Count -eq 0) { Show-HTWarning 'Najpierw wczytaj listę urządzeń Intune (przycisk «Wczytaj» po lewej).'; return }
    $found = 0
    foreach ($r in $p.Table.Rows) { $hit = $ids -contains [string]$r['Key']; $r['Sel'] = $hit; if ($hit) { $found++ } }
    Update-HTTargetCount $p
    Show-HTToast "Zaznaczono na liście urządzeń: $found z $($ids.Count) (pozostałe nie są w Intune)." $(if ($found) { 'ok' } else { 'warn' })
}

function Add-HTMigrationRowActions {
    param([Parameter(Mandatory)][hashtable]$Module)
    Add-HTRowAction -Module $Module -Text 'Zaznacz na liście urządzeń Intune' -Icon 'E8B3' -Action { param($m, $rows) Select-HTIntunePanelDevices -Rows $rows }
    Add-HTRowAction -Module $Module -Text 'Przekaż do «Akcje na fali urządzeń»' -Icon 'E895' -Action { param($m, $rows) Send-HTRowsToWave -Rows $rows -Source "z modułu «$($m.Title)»" }
    Add-HTRowAction -Module $Module -Text 'Kopiuj numery seryjne' -Icon 'E8C8' -Action {
        param($m, $rows)
        $serials = @($rows | ForEach-Object { [string]$_.'Numer seryjny' } | Where-Object { $_ } | Select-Object -Unique)
        Set-HTClipboard ($serials -join "`r`n")
        Show-HTToast "Skopiowano numerów seryjnych: $($serials.Count)." 'ok'
    }
    Add-HTRowAction -Module $Module -Text 'Otwórz w portalu Intune' -Icon 'E8A7' -Action {
        param($m, $rows)
        foreach ($r in @($rows | Where-Object { $_.__intuneId } | Select-Object -First 5)) { Start-Process "https://intune.microsoft.com/#view/Microsoft_Intune_Devices/DeviceSettingsMenuBlade/~/overview/mdmDeviceId/$($r.__intuneId)" }
    }
}

Register-HTModule -Workspace 'Intune' -Category 'Migracja' -Key 'int.mig.devices' -Title 'Stan migracji urządzeń' -Icon 'E7F8' -Service 'Graph' `
    -Description 'Pulpit migracji z hybrydy do Entra ID: każdy komputer w jednym wierszu - rodzaj dołączenia (hybryda, Entra ID, BYOD), zarządzanie w Intune (także współzarządzanie ConfigMgr), zgodność, ostatnia synchronizacja i logowanie, Windows Autopilot (skrót sprzętowy, group tag, profil) i etap migracji: 1. hybryda bez Intune, 2. hybryda w Intune bez Autopilot, 3. gotowa do migracji, 4. zmigrowana.' -Build {
    param($m)
    foreach ($t in @(@('computers', 'Komputery (aktywne)', 'E7F8'), @('hybrid', 'Hybryda / Entra ID', 'E968'), @('intune', 'W Intune', 'E770'), @('autopilot', 'W Autopilot', 'E895'), @('ready', 'Gotowe do migracji', 'E73E'), @('migrated', 'Zmigrowane', 'E930'))) {
        Add-HTStatTile -Module $m -Key $t[0] -Label $t[1] -Icon $t[2] | Out-Null
    }
    $row = Add-HTToolbarRow -Module $m
    $m.C.Windows = Add-HTCheckBox -Parent $row -Text 'Tylko Windows' -Checked $true
    Add-HTLabel -Parent $row -Text 'Nieaktywne po (dni):' | Out-Null
    $m.C.Days = Add-HTNumeric -Parent $row -Value 90 -Minimum 14 -Maximum 3650
    Add-HTButton -Parent $row -Module $m -Text 'Sprawdź stan' -Icon 'E9D9' -Primary -OnClick {
        param($m)
        if (-not (Assert-HTGraphScopes -Scopes @('DeviceManagementServiceConfig.ReadWrite.All') -Feature 'Stan migracji (Windows Autopilot)')) { return }
        $cache = [hashtable]::Synchronized(@{ Stats = $null })
        Invoke-HTQuery -Module $m -Name 'Stan migracji urządzeń' -Background -Arguments @{ Windows = (Test-HTChecked $m.C.Windows); Days = [int](Get-HTNum $m.C.Days); Cache = $cache } -ScriptBlock {
            param($a)
            $src = Get-HTMigrationSourceData -WindowsOnly:$a.Windows
            $rows = @(ConvertTo-HTMigrationRows -Entra $src.Entra -Intune $src.Intune -Autopilot $src.Autopilot -StaleDays $a.Days)
            $a.Cache.Stats = Get-HTMigrationStats -Rows $rows
            $rows
        } | Out-Null
        $s = $cache.Stats
        if (-not $s) { return }
        Set-HTStatTile -Module $m -Key 'computers' -Value ([string]$s.Computers) -Label "Komputery (aktywne; nieaktywnych: $($s.Stale))"
        Set-HTStatTile -Module $m -Key 'hybrid' -Value "$($s.Hybrid) / $($s.Entra)"
        Set-HTStatTile -Module $m -Key 'intune' -Value "$($s.InIntunePct)%" -Tone $(if ($s.InIntunePct -ge 95) { 'ok' } elseif ($s.InIntunePct -ge 70) { 'warn' } else { 'crit' }) -Label "W Intune ($($s.InIntune); bez Intune: $($s.NoIntune))"
        Set-HTStatTile -Module $m -Key 'autopilot' -Value "$($s.InAutopilotPct)%" -Tone $(if ($s.InAutopilotPct -ge 95) { 'ok' } elseif ($s.InAutopilotPct -ge 50) { 'warn' } else { 'crit' }) -Label "W Autopilot ($($s.InAutopilot); tylko w Autopilot: $($s.AutopilotOnly))"
        Set-HTStatTile -Module $m -Key 'ready' -Value ([string]$s.Ready) -Tone $(if ($s.Ready) { 'info' } else { '' })
        Set-HTStatTile -Module $m -Key 'migrated' -Value "$($s.MigratedPct)%" -Tone $(if ($s.MigratedPct -ge 95) { 'ok' } elseif ($s.MigratedPct -gt 0) { 'info' } else { '' }) -Label "Zmigrowane ($($s.Migrated))"
    } | Out-Null
    Add-HTLabel -Parent $row -Hint -Text 'Filtr kolumny «Etap migracji» - np. tylko komputery gotowe do migracji; prawy przycisk - zaznaczenie na liście urządzeń (akcje na fali), numery seryjne.' | Out-Null
    Add-HTMigrationRowActions -Module $m
}

Register-HTModule -Workspace 'Intune' -Category 'Migracja' -Key 'int.mig.gposettings' -Title 'Ustawienia z GPO do przeniesienia' -Icon 'E8A5' -Service 'Graph' `
    -Description 'Co jeszcze siedzi w GPO: każde ustawienie z raportów «Analiza zasad grupy» z oceną Microsoftu - obsługiwane w Intune (z nazwą CSP i minimalną wersją Windows), nieobsługiwane albo przestarzałe - oraz rozszerzenia GPO, których Intune nie przeniesie (np. mapowanie dysków, drukarki, zadania). Eksport do Excela to gotowy plan przeniesienia ustawień.' -Build {
    param($m)
    foreach ($t in @(@('gpo', 'GPO', 'E8A5'), @('settings', 'Ustawienia', 'E713'), @('supported', 'Obsługiwane w Intune', 'E73E'), @('unsupported', 'Nieobsługiwane', 'E7BA'), @('deprecated', 'Przestarzałe', 'E711'))) {
        Add-HTStatTile -Module $m -Key $t[0] -Label $t[1] -Icon $t[2] | Out-Null
    }
    $row = Add-HTToolbarRow -Module $m
    $m.C.Active = Add-HTCheckBox -Parent $row -Text 'Tylko aktywne GPO wg listy (z «Analiza zasad grupy (GPO)»)'
    Add-HTLabel -Parent $row -Text 'Pokaż:' | Out-Null
    $m.C.Show = Add-HTComboBox -Parent $row -Items @('Wszystkie ustawienia', 'Nieobsługiwane i przestarzałe', 'Obsługiwane w Intune') -Width 220
    Add-HTButton -Parent $row -Module $m -Text 'Pobierz ustawienia' -Icon 'E896' -Primary -OnClick {
        param($m)
        $list = $null
        if (Test-HTChecked $m.C.Active) {
            $gpoModule = Get-HTModuleInstance -Key 'int.gpanalytics'
            $list = if ($gpoModule) { $gpoModule.Data.GpoList } else { $null }
            if (-not $list) { Show-HTWarning 'Wczytaj listę GPO w module «Analiza zasad grupy (GPO)» (Intune > Porządki) albo odznacz «Tylko aktywne GPO».'; return }
        }
        $cache = [hashtable]::Synchronized(@{ Stats = $null })
        Invoke-HTQuery -Module $m -Name 'Ustawienia z GPO' -Background -Arguments @{ List = $list; Show = [int]$m.C.Show.SelectedIndex; Cache = $cache } -ScriptBlock {
            param($a)
            $reports = @(Get-HTGpoAnalyticsReports)
            if ($a.List) { $reports = @($reports | Where-Object { $g = $a.List.Map[(ConvertTo-HTGpoId $_.groupPolicyObjectId)]; $g -and $g.Active -ne $false }) }
            $all = New-Object System.Collections.Generic.List[object]
            $i = 0
            foreach ($r in $reports) {
                $i++
                Write-Progress -Activity 'Ustawienia z GPO' -Status "$($r.displayName) ($i/$($reports.Count))" -PercentComplete ([int](100 * $i / [Math]::Max(1, $reports.Count)))
                foreach ($row in @(ConvertTo-HTGpoSettingRows -Report $r -Settings @(Get-HTGpoSettingMappings -ReportId $r.id) -Extensions @(Get-HTGpoUnsupportedExtensions -ReportId $r.id))) { $all.Add($row) }
            }
            $a.Cache.Stats = Get-HTGpoSettingStats -Rows $all.ToArray()
            switch ($a.Show) {
                1 { $all | Where-Object { $_.'Obsługa w Intune' -notlike 'Obsługiwane*' } }
                2 { $all | Where-Object { $_.'Obsługa w Intune' -like 'Obsługiwane*' } }
                default { $all }
            }
        } | Out-Null
        $s = $cache.Stats
        if (-not $s) { return }
        Set-HTStatTile -Module $m -Key 'gpo' -Value ([string]$s.Gpo)
        Set-HTStatTile -Module $m -Key 'settings' -Value ([string]$s.Settings)
        Set-HTStatTile -Module $m -Key 'supported' -Value "$($s.SupportedPct)%" -Tone $(if ($s.SupportedPct -ge 90) { 'ok' } elseif ($s.SupportedPct -ge 60) { 'warn' } else { 'crit' }) -Label "Obsługiwane w Intune ($($s.Supported))"
        Set-HTStatTile -Module $m -Key 'unsupported' -Value ([string]$s.Unsupported) -Tone $(if ($s.Unsupported) { 'warn' } else { 'ok' })
        Set-HTStatTile -Module $m -Key 'deprecated' -Value ([string]$s.Deprecated) -Tone $(if ($s.Deprecated) { 'off' } else { 'ok' })
    } | Out-Null
    Add-HTLabel -Parent $row -Hint -Text 'Żółte - nieobsługiwane (szukaj zamiennika: skrypt, aplikacja, zasada w katalogu ustawień), szare - przestarzałe. Eksport do Excela - plan migracji.' | Out-Null
}

Register-HTModule -Workspace 'Intune' -Category 'Migracja' -Key 'int.mig.policies' -Title 'Profile i zasady Intune' -Icon 'E713' -Service 'Graph' `
    -Description 'Wszystkie profile konfiguracji, katalog ustawień, szablony administracyjne (ADMX), zasady zgodności i skrypty PowerShell: platforma, przypisane i wykluczone grupy, wyniki urządzeń (sukces, błąd, konflikt, oczekuje). Czerwone - konflikty, żółte - błędy, szare - bez przypisań. Co dostaje konkretny komputer: Urządzenie > «Zgodność i zasady».' -Build {
    param($m)
    foreach ($t in @(@('total', 'Zasady', 'E713'), @('unassigned', 'Bez przypisań', 'E711'), @('errors', 'Z błędami', 'E7BA'), @('conflicts', 'Z konfliktami', 'EA39'))) {
        Add-HTStatTile -Module $m -Key $t[0] -Label $t[1] -Icon $t[2] | Out-Null
    }
    $row = Add-HTToolbarRow -Module $m
    Add-HTLabel -Parent $row -Text 'Platforma:' | Out-Null
    $m.C.Platform = Add-HTComboBox -Parent $row -Items @('Windows', 'Wszystkie', 'macOS', 'iOS/iPadOS', 'Android') -Width 140
    Add-HTButton -Parent $row -Module $m -Text 'Pobierz zasady' -Icon 'E72C' -Primary -OnClick {
        param($m)
        $platform = [string]$m.C.Platform.SelectedItem
        if ($platform -eq 'Wszystkie') { $platform = '' }
        Invoke-HTQuery -Module $m -Name 'Profile i zasady Intune' -Background -Arguments @{ Platform = $platform } -ScriptBlock { param($a) Get-HTIntunePolicyOverview -Platform $a.Platform | Sort-Object Rodzaj, Nazwa } | Out-Null
        $rows = @(Get-HTResultSelection -Module $m -AllVisible)
        Set-HTStatTile -Module $m -Key 'total' -Value ([string]$rows.Count)
        $unassigned = @($rows | Where-Object { -not $_.Przypisano }).Count
        $errors = @($rows | Where-Object { $_.Błąd }).Count
        $conflicts = @($rows | Where-Object { $_.Konflikt }).Count
        Set-HTStatTile -Module $m -Key 'unassigned' -Value ([string]$unassigned) -Tone $(if ($unassigned) { 'off' } else { 'ok' })
        Set-HTStatTile -Module $m -Key 'errors' -Value ([string]$errors) -Tone $(if ($errors) { 'warn' } else { 'ok' })
        Set-HTStatTile -Module $m -Key 'conflicts' -Value ([string]$conflicts) -Tone $(if ($conflicts) { 'crit' } else { 'ok' })
    } | Out-Null
    Add-HTLabel -Parent $row -Hint -Text 'Wyniki urządzeń - dla profili konfiguracji i zasad zgodności; prawy przycisk - urządzenia z błędem lub konfliktem.' | Out-Null
    $showDevices = {
        param($m, $rows, [string]$State)
        $rows = @($rows | Where-Object { $_.__base -in 'deviceManagement/deviceConfigurations', 'deviceManagement/deviceCompliancePolicies' })
        if (-not $rows.Count) { Show-HTWarning 'Wyniki urządzeń są dostępne dla profili konfiguracji i zasad zgodności (rodzaj w pierwszej kolumnie).'; return }
        $data = @(foreach ($r in @($rows | Select-Object -First 5)) { Get-HTIntunePolicyDeviceStatuses -Base $r.__base -PolicyId $r.__policyId -State $State | ForEach-Object { $_ | Add-Member -NotePropertyName Zasada -NotePropertyValue $r.Nazwa -PassThru } })
        Show-HTDataViewer -Title $(if ($State -eq 'all') { 'Urządzenia zasady' } else { 'Urządzenia z błędem lub konfliktem' }) -Data $data -ExportName 'urzadzenia_zasady' -Icon 'E7F8'
    }
    $m.Data.ShowDevices = $showDevices
    Add-HTRowAction -Module $m -Text 'Urządzenia z błędem lub konfliktem' -Icon 'E7BA' -Action { param($m, $rows) & $m.Data.ShowDevices $m $rows 'problems' }
    Add-HTRowAction -Module $m -Text 'Wszystkie urządzenia zasady' -Icon 'E7F8' -Action { param($m, $rows) & $m.Data.ShowDevices $m $rows 'all' }
}

function Get-HTWaveRuleOptions {
    # Warunki reguły z paska modułu «Grupy urządzeń na fale migracji»
    param([Parameter(Mandatory)][hashtable]$Module)
    $c = $Module.C
    return @{
        Join          = @('', 'ServerAd', 'AzureAd')[[Math]::Max(0, [int]$c.Join.SelectedIndex)]
        WindowsOnly   = [bool](Test-HTChecked $c.Windows)
        GroupTag      = ([string]$c.Tag.Text).Trim()
        AutopilotOnly = [bool](Test-HTChecked $c.Autopilot)
        NamePrefix    = ([string]$c.Prefix.Text).Trim()
        IntuneManaged = [bool](Test-HTChecked $c.Managed)
    }
}

function Update-HTWaveRuleText {
    param([Parameter(Mandatory)][hashtable]$Module)
    $o = Get-HTWaveRuleOptions $Module
    $Module.C.Rule.Text = try { New-HTDeviceGroupRule @o } catch { $_.Exception.Message }
}

Register-HTModule -Workspace 'Intune' -Category 'Migracja' -Key 'int.mig.waves' -Title 'Grupy urządzeń na fale migracji' -Icon 'E902' -Service 'Graph' `
    -Description 'Dynamiczne grupy urządzeń do przypisań Intune i fal migracji: warunki z listy (hybryda albo Entra ID, Windows, group tag Autopilot, tylko urządzenia z Autopilot, początek nazwy, zarządzane w Intune), gotowa reguła członkostwa, podgląd członków przed utworzeniem grupy i lista istniejących dynamicznych grup urządzeń. Wymaga Entra ID P1.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m -Title 'Warunki'
    Add-HTLabel -Parent $row -Text 'Dołączenie:' | Out-Null
    $m.C.Join = Add-HTComboBox -Parent $row -Items @('Dowolne', 'Hybryda (AD + Entra)', 'Entra ID') -Width 170
    $m.C.Windows = Add-HTCheckBox -Parent $row -Text 'Windows' -Checked $true
    Add-HTLabel -Parent $row -Text 'Group tag:' | Out-Null
    $m.C.Tag = Add-HTTextBox -Parent $row -Width 130 -Placeholder 'np. Fala1'
    $m.C.Autopilot = Add-HTCheckBox -Parent $row -Text 'Tylko z Autopilot'
    Add-HTLabel -Parent $row -Text 'Nazwa zaczyna się od:' | Out-Null
    $m.C.Prefix = Add-HTTextBox -Parent $row -Width 110 -Placeholder 'np. PC-'
    $m.C.Managed = Add-HTCheckBox -Parent $row -Text 'Zarządzane w Intune'
    $row2 = Add-HTToolbarRow -Module $m -Title 'Reguła'
    $m.C.Rule = Add-HTTextBox -Parent $row2 -Width 620
    $m.C.Rule.IsReadOnly = $true
    foreach ($c in @($m.C.Windows, $m.C.Autopilot, $m.C.Managed)) { Register-HTControlHandler -Control $c -EventName 'Click' -Module $m -Action { param($m) Update-HTWaveRuleText $m } }
    foreach ($c in @($m.C.Tag, $m.C.Prefix)) { Register-HTControlHandler -Control $c -EventName 'TextChanged' -Module $m -Action { param($m) Update-HTWaveRuleText $m } }
    Register-HTControlHandler -Control $m.C.Join -EventName 'SelectionChanged' -Module $m -Action { param($m) Update-HTWaveRuleText $m }
    Update-HTWaveRuleText $m
    Add-HTButton -Parent $row2 -Module $m -Text 'Kopiuj regułę' -Icon 'E8C8' -NoRowMenu -OnClick { param($m) Set-HTClipboard ([string]$m.C.Rule.Text); Show-HTToast 'Skopiowano regułę członkostwa.' 'ok' } | Out-Null
    $row3 = Add-HTToolbarRow -Module $m
    Add-HTButton -Parent $row3 -Module $m -Text 'Podgląd członków' -Icon 'E7B3' -Primary -OnClick {
        param($m)
        $o = Get-HTWaveRuleOptions $m
        try { New-HTDeviceGroupRule @o | Out-Null } catch { Show-HTWarning $_.Exception.Message; return }
        Invoke-HTQuery -Module $m -Name 'Podgląd członków grupy urządzeń' -Background -Arguments @{ Options = $o } -ScriptBlock { param($a) Get-HTDeviceGroupRulePreview -Devices @(Get-HTEntraDevicesForRules) -Options $a.Options | Sort-Object Komputer } | Out-Null
    } | Out-Null
    Add-HTButton -Parent $row3 -Module $m -Text 'Utwórz grupę dynamiczną…' -Icon 'E710' -Create -OnClick {
        param($m)
        $o = Get-HTWaveRuleOptions $m
        try { $rule = New-HTDeviceGroupRule @o } catch { Show-HTWarning $_.Exception.Message; return }
        $suggest = if ($o.GroupTag) { "Urządzenia - $($o.GroupTag)" } elseif ($o.Join -eq 'ServerAd') { 'Urządzenia - hybryda' } elseif ($o.Join -eq 'AzureAd') { 'Urządzenia - Entra ID' } else { 'Urządzenia - fala' }
        $form = Show-HTFormDialog -Title 'Nowa dynamiczna grupa urządzeń' -Icon 'E902' -OkText 'Utwórz' -Description "Reguła: $rule" -Fields @(
            @{ Name = 'Name'; Label = 'Nazwa grupy'; Type = 'Text'; Default = $suggest; Required = $true }
            @{ Name = 'Description'; Label = 'Opis'; Type = 'Text'; Default = 'Fala migracji - grupa dynamiczna urządzeń (Helpdesk Tools)' }
        )
        if (-not $form) { return }
        if (-not (Assert-HTGraphScopes -Scopes @('Group.ReadWrite.All') -Feature 'Grupy dynamiczne urządzeń')) { return }
        Invoke-HTAction -Name 'Utworzenie dynamicznej grupy urządzeń' -ScriptBlock {
            $g = New-HTDynamicDeviceGroup -Name $form.Name -Rule $rule -Description $form.Description
            Show-HTToast "Utworzono grupę «$($form.Name)». Członkowie pojawią się po przetworzeniu reguły (zwykle kilka minut)." 'ok'
            Write-Log -Message "Utworzono dynamiczną grupę urządzeń $($form.Name) ($($g.id)): $rule" -Type 'Info'
        }
    } | Out-Null
    Add-HTButton -Parent $row3 -Module $m -Text 'Istniejące grupy urządzeń' -Icon 'E8FD' -OnClick {
        param($m)
        Invoke-HTQuery -Module $m -Name 'Dynamiczne grupy urządzeń' -Background -ScriptBlock { Get-HTDynamicDeviceGroups | Sort-Object Grupa } | Out-Null
    } | Out-Null
    Add-HTLabel -Parent $row3 -Hint -Text 'Podgląd liczy członków po stronie programu z danych Entra ID - grupa w Entra ID wypełnia się po przetworzeniu reguły.' | Out-Null
}

Register-HTModule -Workspace 'Intune' -Category 'Migracja' -Key 'int.mig.duplicates' -Title 'Podwójne obiekty komputerów' -Icon 'E8C8' -Service 'Graph' `
    -Description 'Po ponownej instalacji komputer ma w Entra ID dwa obiekty: stary hybrydowy (z AD) i nowy Entra ID - albo kilka obiektów Entra ID. Lista komputerów z tą samą nazwą: nowszy obiekt (ostatnie logowanie) zostaje, starsze są do wyłączenia. Obiekty hybrydowe wyłącza się w lokalnym AD (synchronizacja), obiekty Entra ID - tutaj, z możliwością cofnięcia.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTButton -Parent $row -Module $m -Text 'Szukaj podwójnych obiektów' -Icon 'E721' -Primary -OnClick {
        param($m)
        Invoke-HTQuery -Module $m -Name 'Podwójne obiekty komputerów' -Background -ScriptBlock {
            $entra = @(Get-HTEntraDevicesForRules)
            $intune = @(Invoke-HTGraphRequest -Uri 'deviceManagement/managedDevices?$select=id,azureADDeviceId,lastSyncDateTime' -All)
            Find-HTDuplicateDeviceObjects -Entra $entra -Intune $intune
        } | Out-Null
    } | Out-Null
    Add-HTButton -Parent $row -Module $m -Text 'Zaznacz starsze obiekty' -Icon 'E8B3' -NoRowMenu -OnClick { param($m) $n = Select-HTResultRows -Module $m -Where { param($r) $r.__stale -and $r.Włączony }; Show-HTToast "Zaznaczono starszych, włączonych obiektów: $n." 'info' } | Out-Null
    Add-HTLabel -Parent $row -Hint -Text 'Wyłączenie obiektu Entra ID można cofnąć (Automatyzacja > Cofnij). Usuń dopiero po okresie obserwacji (Porządki > Nieaktywne urządzenia Entra ID).' | Out-Null
    Add-HTRowAction -Module $m -Text 'Wyłącz starszy obiekt' -Icon 'E711' -Danger -Action {
        param($m, $rows)
        $keep = @($rows | Where-Object { -not $_.__stale })
        $hybrid = @($rows | Where-Object { $_.__stale -and $_.__hybrid })
        $targets = @($rows | Where-Object { $_.__stale -and -not $_.__hybrid -and $_.Włączony })
        if ($keep.Count) { Write-Log -Message "Podwójne obiekty: pominięto najnowsze obiekty ($($keep.Count)): $(@($keep | ForEach-Object { $_.Komputer }) -join ', ')" -Type 'Info' }
        if ($hybrid.Count) { Show-HTToast "Obiekty hybrydowe ($($hybrid.Count)) wyłącz w lokalnym AD - prawy przycisk «Wyłącz komputer w AD»." 'warn' }
        if (-not $targets.Count) { Show-HTWarning 'Wśród zaznaczonych nie ma starszych, włączonych obiektów Entra ID do wyłączenia (najnowsze obiekty są pomijane).'; return }
        Invoke-HTRowAction -Module $m -Name 'Wyłączenie starszego obiektu komputera' -Rows $targets -Danger -Confirm 'Wyłączyć starsze obiekty Entra ID zaznaczonych komputerów? Najnowsze obiekty zostają bez zmian; wyłączenie można cofnąć.' -Label { param($r) "$($r.Komputer) ($($r.Obiekt), logowanie: $($r.'Ostatnie logowanie'))" } -Action {
            param($r)
            Set-HTEntraDeviceEnabled -Id $r.Id -Enabled $false
            Register-HTUndo -Operation 'Wyłączenie urządzenia Entra ID' -Object $r.Komputer -Kind 'EntraDevice' -Data @{ Id = $r.Id }
            'Wyłączono'
        } -Refresh { param($m) Invoke-HTModulePrimary $m }
    }
    Add-HTRowAction -Module $m -Text 'Wyłącz komputer w AD' -Icon 'E7E8' -Danger -Action {
        param($m, $rows)
        $targets = @($rows | Where-Object { $_.__stale -and $_.__hybrid })
        if (-not $targets.Count) { Show-HTWarning 'Zaznacz starsze obiekty hybrydowe (kolumna «Obiekt»: Hybryda).'; return }
        if (-not (Test-HTADAvailable)) { Show-HTWarning 'Brak modułu ActiveDirectory (RSAT) albo połączenia z domeną - wyłącz komputery w «Użytkownicy i komputery usługi Active Directory».'; return }
        Invoke-HTRowAction -Module $m -Name 'Wyłączenie komputera w AD' -Rows $targets -Danger -Confirm 'Wyłączyć konta komputerów w lokalnym AD? Nowy obiekt Entra ID zostaje; po synchronizacji Entra Connect stary obiekt hybrydowy zostanie wyłączony.' -Label { param($r) $r.Komputer } -Action {
            param($r)
            Set-HTADAccountState -Identity "$($r.Komputer)`$" -State Disable
            'Wyłączono w AD'
        }
    }
}

Register-HTModule -Workspace 'Intune' -Category 'Migracja' -Key 'int.mig.encryption' -Title 'Gotowość szyfrowania i LAPS' -Icon 'E72E' -Service 'Graph' `
    -Description 'Przed ponowną instalacją komputera: czy dysk jest zaszyfrowany (Intune), czy klucz odzyskiwania BitLocker jest w Entra ID (u komputerów hybrydowych bywa tylko w AD) i czy hasło administratora lokalnego ma kopię w Windows LAPS w Entra ID. Lista pokazuje tylko liczbę kluczy i daty kopii - bez wartości kluczy i haseł.' -Build {
    param($m)
    foreach ($t in @(@('computers', 'Komputery Windows', 'E7F8'), @('encrypted', 'Zaszyfrowane', 'E72E'), @('keys', 'Klucz BitLocker w Entra ID', 'E8D7'), @('laps', 'Kopia LAPS', 'E192'), @('ready', 'Gotowe', 'E73E'))) {
        Add-HTStatTile -Module $m -Key $t[0] -Label $t[1] -Icon $t[2] | Out-Null
    }
    $row = Add-HTToolbarRow -Module $m
    Add-HTLabel -Parent $row -Text 'Kopia LAPS nie starsza niż (dni):' | Out-Null
    $m.C.Days = Add-HTNumeric -Parent $row -Value 30 -Minimum 1 -Maximum 365
    $m.C.Active = Add-HTCheckBox -Parent $row -Text 'Tylko aktywne (90 dni)' -Checked $true
    Add-HTButton -Parent $row -Module $m -Text 'Sprawdź gotowość' -Icon 'E9D9' -Primary -OnClick {
        param($m)
        $cache = [hashtable]::Synchronized(@{ Rows = $null; Errors = $null })
        Invoke-HTQuery -Module $m -Name 'Gotowość szyfrowania i LAPS' -Background -Arguments @{ Days = [int](Get-HTNum $m.C.Days); Active = (Test-HTChecked $m.C.Active); Cache = $cache } -ScriptBlock {
            param($a)
            $d = Get-HTEncryptionReadinessData
            $entra = @($d.Entra)
            if ($a.Active) { $entra = @($entra | Where-Object { $idle = Get-HTDaysSince $_.approximateLastSignInDateTime; $null -ne $idle -and $idle -le 90 }) }
            $rows = @(ConvertTo-HTEncryptionReadinessRows -Intune $d.Intune -Entra $entra -Keys $d.Keys -Laps $d.Laps -KeysError $d.KeysError -LapsError $d.LapsError -LapsMaxDays $a.Days | Sort-Object Gotowość, Komputer)
            $a.Cache.Rows = $rows
            $a.Cache.Errors = @($d.KeysError, $d.LapsError)
            $rows
        } | Out-Null
        if ($null -eq $cache.Rows) { return }
        $rows = @($cache.Rows)
        $pct = { param($n) if ($rows.Count) { [int][Math]::Round(100.0 * $n / $rows.Count) } else { 0 } }
        $tone = { param($p) if ($p -ge 95) { 'ok' } elseif ($p -ge 70) { 'warn' } else { 'crit' } }
        $enc = @($rows | Where-Object { $_.'Zaszyfrowany (Intune)' -eq $true }).Count
        $keys = @($rows | Where-Object { $_.'Klucze BitLocker (Entra)' -match '^[1-9]' }).Count
        $laps = @($rows | Where-Object { $_.'Kopia LAPS' -and $_.'Kopia LAPS' -ne 'brak dostępu' }).Count
        $ready = @($rows | Where-Object { $_.__ready }).Count
        Set-HTStatTile -Module $m -Key 'computers' -Value ([string]$rows.Count)
        Set-HTStatTile -Module $m -Key 'encrypted' -Value "$(& $pct $enc)%" -Tone (& $tone (& $pct $enc)) -Label "Zaszyfrowane ($enc)"
        if ($cache.Errors[0]) { Set-HTStatTile -Module $m -Key 'keys' -Value '?' -Tone 'off' -Label 'Klucz BitLocker - brak dostępu' }
        else { Set-HTStatTile -Module $m -Key 'keys' -Value "$(& $pct $keys)%" -Tone (& $tone (& $pct $keys)) -Label "Klucz BitLocker w Entra ID ($keys)" }
        if ($cache.Errors[1]) { Set-HTStatTile -Module $m -Key 'laps' -Value '?' -Tone 'off' -Label 'Kopia LAPS - brak dostępu' }
        else { Set-HTStatTile -Module $m -Key 'laps' -Value "$(& $pct $laps)%" -Tone (& $tone (& $pct $laps)) -Label "Kopia LAPS ($laps)" }
        Set-HTStatTile -Module $m -Key 'ready' -Value "$ready / $($rows.Count)" -Tone (& $tone (& $pct $ready))
        if ($cache.Errors[0] -or $cache.Errors[1]) { Show-HTToast 'Część danych bez dostępu (klucze BitLocker albo LAPS) - szczegóły w dzienniku. Potrzebne role: np. Cloud Device Administrator / Helpdesk Administrator.' 'warn' 8 }
    } | Out-Null
    Add-HTLabel -Parent $row -Hint -Text 'Czerwone - brak klucza w Entra ID albo dysk niezaszyfrowany. Klucz z AD do Entra ID: akcja «Rotacja kluczy BitLocker» (prawy przycisk) albo BackupToAAD-BitLockerKeyProtector na komputerze.' | Out-Null
    Add-HTRowAction -Module $m -Text 'Rotacja kluczy BitLocker (zapis w Entra ID)' -Icon 'E8D7' -Danger -Action {
        param($m, $rows)
        $targets = @($rows | Where-Object { $_.__intuneId })
        if (-not $targets.Count) { Show-HTWarning 'Rotacja wymaga urządzeń zarządzanych w Intune (kolumna «Intune»).'; return }
        Invoke-HTRowAction -Module $m -Name 'Rotacja kluczy BitLocker' -Rows $targets -Confirm 'Wygenerować nowe hasła odzyskiwania BitLocker na zaznaczonych komputerach? Nowy klucz zostanie zapisany w Entra ID przy następnej synchronizacji.' -Label { param($r) $r.Komputer } -Action { param($r) Invoke-HTIntuneDeviceAction -Id $r.__intuneId -Action RotateBitLocker }
    }
    Add-HTRowAction -Module $m -Text 'Rotacja hasła LAPS' -Icon 'E192' -Danger -Action {
        param($m, $rows)
        $targets = @($rows | Where-Object { $_.__intuneId })
        if (-not $targets.Count) { Show-HTWarning 'Rotacja wymaga urządzeń zarządzanych w Intune (kolumna «Intune»).'; return }
        Invoke-HTRowAction -Module $m -Name 'Rotacja hasła LAPS' -Rows $targets -Confirm 'Wymusić nowe hasło administratora lokalnego (Windows LAPS) na zaznaczonych komputerach?' -Label { param($r) $r.Komputer } -Action { param($r) Invoke-HTIntuneDeviceAction -Id $r.__intuneId -Action RotateLaps }
    }
    Add-HTRowAction -Module $m -Text 'Zaznacz na liście urządzeń Intune' -Icon 'E8B3' -Action { param($m, $rows) Select-HTIntunePanelDevices -Rows $rows }
}

Register-HTModule -Workspace 'Intune' -Category 'Migracja' -Key 'int.mig.enrollment' -Title 'Rejestracja i ESP' -Icon 'E8F1' -Service 'Graph' `
    -Description 'Konfiguracje rejestracji urządzeń w Intune: ograniczenia platform (czy wolno rejestrować Windows, urządzenia prywatne, minimalna wersja), limit urządzeń na użytkownika, Strona stanu rejestracji (ESP) z aplikacjami blokującymi i limitem czasu, Windows Hello for Business i współzarządzanie ConfigMgr - z priorytetem i przypisanymi grupami. Profile wdrażania: Autopilot > «Profile Autopilot».' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTButton -Parent $row -Module $m -Text 'Pobierz konfiguracje' -Icon 'E896' -Primary -OnClick {
        param($m)
        if (-not (Assert-HTGraphScopes -Scopes @('DeviceManagementServiceConfig.ReadWrite.All') -Feature 'Rejestracja urządzeń i ESP')) { return }
        Invoke-HTQuery -Module $m -Name 'Rejestracja i ESP' -Background -ScriptBlock { Get-HTEnrollmentConfigurations | Sort-Object Rodzaj, @{ Expression = { if ($_.Priorytet -eq 'domyślna') { [int]::MaxValue } else { [int]$_.Priorytet } } } } | Out-Null
    } | Out-Null
    Add-HTLabel -Parent $row -Hint -Text 'Żółte - ESP z limitem czasu poniżej 60 minut (instalacja aplikacji przy ponownej instalacji często trwa dłużej), szare - bez przypisań. Niższy priorytet wygrywa; «domyślna» obowiązuje wszystkich bez innej konfiguracji.' | Out-Null
}

function Complete-HTWaveLoad {
    # Fala = urządzenia w tabeli wyników modułu «Akcje na fali urządzeń» (po wczytaniu z grupy, listy albo pliku)
    param([Parameter(Mandatory)][hashtable]$Module, [string]$Source = '')
    $Module.Data.Ids = @(Get-HTResultSelection -Module $Module -AllVisible | ForEach-Object { [string]$_.__intuneId } | Where-Object { $_ } | Select-Object -Unique)
    $Module.Data.Source = $Source
    $Module.C.Info.Text = "Fala: $($Module.Data.Ids.Count) urządzeń$(if ($Source) { " - $Source" })"
}

function Show-HTWaveRows {
    # Wiersze urządzeń fali w module «Akcje na fali urządzeń» (-Devices: obiekty Get-HTIntuneDevices)
    param([Parameter(Mandatory)][hashtable]$Module, [AllowEmptyCollection()][object[]]$Devices = @(), [string]$Source = '')
    Reset-HTResults -Module $Module
    Add-HTResultRows -Module $Module -Objects @($Devices | ForEach-Object { ConvertTo-HTWaveDeviceRow -Device $_ } | Sort-Object Komputer)
    Complete-HTWaveLoad -Module $Module -Source $Source
}

function Send-HTRowsToWave {
    # Przekazuje urządzenia z wierszy innego modułu (kolumna __intuneId) do «Akcje na fali urządzeń» (pobranie w tle)
    param([AllowEmptyCollection()][object[]]$Rows = @(), [string]$Source = '')
    $ids = @($Rows | ForEach-Object { if ($_.PSObject.Properties['__intuneId']) { [string]$_.__intuneId } } | Where-Object { $_ } | Select-Object -Unique)
    if (-not $ids.Count) { Show-HTWarning 'Wśród zaznaczonych wierszy nie ma urządzeń zarządzanych w Intune.'; return }
    $wave = Get-HTModuleInstance -Key 'int.mig.wave'
    Show-HTModule -Key 'int.mig.wave'
    Invoke-HTQuery -Module $wave -Name 'Urządzenia fali' -Background -Arguments @{ Ids = $ids } -ScriptBlock { param($a) Get-HTIntuneDevices | Where-Object { $a.Ids -contains [string]$_.Id } | ForEach-Object { ConvertTo-HTWaveDeviceRow -Device $_ } | Sort-Object Komputer } | Out-Null
    Complete-HTWaveLoad -Module $wave -Source $Source
}

Register-HTModule -Workspace 'Intune' -Category 'Migracja' -Key 'int.mig.wave' -Title 'Akcje na fali urządzeń' -Icon 'E895' -Service 'Graph' `
    -Description 'Fala migracji = lista urządzeń Intune z grupy, z zaznaczonych na liście urządzeń, z pliku (nazwy albo numery seryjne) albo przekazana z «Stan migracji urządzeń». Na zaznaczonych wierszach: synchronizacja, ponowne uruchomienie, Autopilot Reset, Fresh Start albo pełne czyszczenie - z potwierdzeniem, wpisaniem słowa przy akcjach usuwających dane i raportem wyniku dla każdego urządzenia.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m -Title 'Urządzenia fali'
    $m.C.UserDevices = Add-HTCheckBox -Parent $row -Text 'Z grupy także urządzenia jej użytkowników'
    Add-HTButton -Parent $row -Module $m -Text 'Z grupy…' -Icon 'E902' -NoRowMenu -OnClick {
        param($m)
        $groups = @(Invoke-HTAction -Name 'Grupy' -ScriptBlock { Invoke-HTGraphRequest -Uri 'groups?$select=id,displayName,description,membershipRule&$filter=securityEnabled eq true&$top=999' -All | Sort-Object displayName | ForEach-Object { [PSCustomObject]@{ Grupa = $_.displayName; Rodzaj = $(if ($_.membershipRule) { 'dynamiczna' } else { 'przypisana' }); Opis = $_.description; Id = $_.id } } })
        $pick = Show-HTSelectionDialog -Title 'Grupa fali' -Prompt 'Urządzenia Intune członków grupy (grupy zagnieżdżone też).' -Items $groups -Icon 'E902'
        if (-not $pick) { return }
        $g = @($pick)[0]
        Invoke-HTQuery -Module $m -Name 'Urządzenia grupy' -Background -Arguments @{ Id = $g.Id; Users = (Test-HTChecked $m.C.UserDevices) } -ScriptBlock { param($a) Get-HTGroupIntuneDevices -GroupId $a.Id -IncludeUserDevices:$a.Users | ForEach-Object { ConvertTo-HTWaveDeviceRow -Device $_ } | Sort-Object Komputer } | Out-Null
        Complete-HTWaveLoad -Module $m -Source "grupa $($g.Grupa)"
    } | Out-Null
    Add-HTButton -Parent $row -Module $m -Text 'Z zaznaczonych na liście' -Icon 'E8B3' -NoRowMenu -OnClick {
        param($m)
        $targets = @(Get-HTTargets -Module $m)
        if ($targets.Count) { Show-HTWaveRows -Module $m -Devices $targets -Source 'lista urządzeń' }
    } | Out-Null
    Add-HTButton -Parent $row -Module $m -Text 'Z listy nazw / numerów seryjnych…' -Icon 'E8FD' -NoRowMenu -OnClick {
        param($m)
        $text = Show-InputBox -Title 'Urządzenia fali' -Prompt 'Nazwy komputerów albo numery seryjne - jeden w linii, albo zostaw puste i wczytaj plik Excel, CSV albo TXT.' -Multiline -AllowEmpty -Icon 'E8FD'
        if ($null -eq $text) { return }
        $ids = @(Split-HTInputList -Text $text)
        if (-not $ids.Count) {
            $dialog = New-Object Microsoft.Win32.OpenFileDialog
            $dialog.Filter = 'Excel, CSV lub TXT (*.xlsx;*.csv;*.txt)|*.xlsx;*.csv;*.txt|Wszystkie pliki (*.*)|*.*'
            if ($dialog.ShowDialog() -ne $true) { return }
            $ids = @(Import-HTIdentityFile -Path $dialog.FileName)
        }
        if (-not $ids.Count) { return }
        $wanted = @($ids | ForEach-Object { $_.Trim().ToUpperInvariant() })
        Invoke-HTQuery -Module $m -Name 'Urządzenia fali z listy' -Background -Arguments @{ Wanted = $wanted } -ScriptBlock {
            param($a)
            Get-HTIntuneDevices | Where-Object { $a.Wanted -contains ([string]$_.DeviceName).ToUpperInvariant() -or $a.Wanted -contains ([string]$_.SerialNumber).ToUpperInvariant() } | ForEach-Object { ConvertTo-HTWaveDeviceRow -Device $_ } | Sort-Object Komputer
        } | Out-Null
        Complete-HTWaveLoad -Module $m -Source 'lista z pliku'
        $found = @(Get-HTResultSelection -Module $m -AllVisible | ForEach-Object { ([string]$_.Komputer).ToUpperInvariant(); ([string]$_.'Numer seryjny').ToUpperInvariant() })
        $missing = @($wanted | Where-Object { $found -notcontains $_ })
        if ($missing.Count) { Show-HTWarning -Title 'Urządzenia fali' -Text ("Nie znaleziono w Intune ($($missing.Count)):`n" + (($missing | Select-Object -First 40) -join "`n")) }
    } | Out-Null
    $m.C.Info = Add-HTLabel -Parent $row -Text 'Fala: brak urządzeń'
    $row2 = Add-HTToolbarRow -Module $m -Title 'Akcja'
    $actions = Get-HTWaveActions
    $m.Data.ActionKeys = @($actions.Keys)
    $m.C.Action = Add-HTComboBox -Parent $row2 -Items @($actions.Values | ForEach-Object { $_.Text }) -Width 280
    Add-HTButton -Parent $row2 -Module $m -Text 'Odśwież stan' -Icon 'E72C' -Primary -OnClick {
        param($m)
        $ids = @($m.Data.Ids)
        if (-not $ids.Count) { Show-HTWarning 'Najpierw wybierz urządzenia fali (z grupy, z listy albo z pliku).'; return }
        Invoke-HTQuery -Module $m -Name 'Stan urządzeń fali' -Background -Arguments @{ Ids = $ids } -ScriptBlock { param($a) Get-HTIntuneDevices | Where-Object { $a.Ids -contains [string]$_.Id } | ForEach-Object { ConvertTo-HTWaveDeviceRow -Device $_ } | Sort-Object Komputer } | Out-Null
    } | Out-Null
    Add-HTButton -Parent $row2 -Module $m -Text 'Wykonaj na zaznaczonych…' -Icon 'E768' -Danger -OnClick {
        param($m)
        $rows = @(Get-HTResultSelection -Module $m)
        if (-not $rows.Count) { Show-HTWarning 'Zaznacz urządzenia w tabeli (Ctrl+A - wszystkie).'; return }
        $key = $m.Data.ActionKeys[[Math]::Max(0, [int]$m.C.Action.SelectedIndex)]
        $def = (Get-HTWaveActions)[$key]
        if ($key -in 'AutopilotReset', 'FreshStart', 'FreshStartKeep') {
            $other = @($rows | Where-Object { -not $_.__windows })
            if ($other.Count) { Write-Log -Message "Akcje na fali: pominięto urządzenia inne niż Windows ($($other.Count)): $(@($other | ForEach-Object { $_.Komputer }) -join ', ')" -Type 'Info' }
            $rows = @($rows | Where-Object { $_.__windows })
            if (-not $rows.Count) { Show-HTWarning "$($def.Text) dotyczy tylko komputerów Windows."; return }
        }
        $what = switch ($key) {
            'AutopilotReset' { 'Autopilot Reset usuwa aplikacje, dane i ustawienia użytkowników, zostawia rejestrację w Entra ID i Intune; komputer wraca do ekranu logowania gotowy dla nowego użytkownika.' }
            'FreshStart' { 'Fresh Start instaluje Windows od nowa (bez aplikacji producenta), usuwa dane użytkowników; urządzenie trzeba ponownie zarejestrować.' }
            'FreshStartKeep' { 'Fresh Start instaluje Windows od nowa (bez aplikacji producenta) z zachowaniem danych użytkowników; urządzenie trzeba ponownie zarejestrować.' }
            'Wipe' { 'Pełne czyszczenie przywraca ustawienia fabryczne i usuwa wszystkie dane; komputer z Autopilot przejdzie ponownie wdrożenie.' }
            default { "$($def.Text) wybranych urządzeń." }
        }
        $params = @{ Module = $m; Name = "Fala: $($def.Text)"; Rows = $rows; Confirm = "$what`n`nWykonać na $($rows.Count) urządzeniach?"; Label = { param($r) "$($r.Komputer) ($($r.Użytkownik))" }; Summary = @("Akcja: $($def.Text)", "Urządzeń: $($rows.Count)", "Źródło fali: $($m.Data.Source)") }
        if ($def.Danger) { $params.Danger = $true; $params.TypeToConfirm = $def.Confirm }
        Invoke-HTRowAction @params -Action { param($r) Invoke-HTWaveDeviceAction -Id $r.__intuneId -Action $key }
    } | Out-Null
    Add-HTLabel -Parent $row2 -Hint -Text 'Akcje usuwające dane wymagają wpisania słowa; wynik dla każdego urządzenia trafia do raportu operacji i dziennika.' | Out-Null
}
#endregion

#region Urządzenie
Register-HTModule -Workspace 'Intune' -Category 'Urządzenie' -Key 'int.details' -Title 'Szczegóły' -Icon 'E8A1' `
    -Description 'Użytkownik, system, zgodność, sprzęt, szyfrowanie i identyfikatory. «Sprzęt» - TPM, BIOS, bateria, adresy IP (API beta).' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTButton -Parent $row -Module $m -Text 'Pokaż szczegóły' -Icon 'E8A1' -Primary -OnClick {
        param($m)
        Invoke-HTTargetQuery -Module $m -Name 'Szczegóły urządzenia' -Label { param($t) Get-HTDeviceLabel $t } -Action { param($t) ConvertTo-HTDetailRows -Data (Get-HTIntuneDeviceDetail -Id $t.Id) }
    } | Out-Null
    Add-HTButton -Parent $row -Module $m -Text 'Sprzęt' -Icon 'E950' -OnClick {
        param($m)
        Invoke-HTTargetQuery -Module $m -Name 'Informacje sprzętowe' -Label { param($t) Get-HTDeviceLabel $t } -Action { param($t) ConvertTo-HTDetailRows -Data (Get-HTIntuneHardwareInfo -Id $t.Id) }
    } | Out-Null
    Add-HTButton -Parent $row -Module $m -Text 'Otwórz w Intune' -Icon 'E8A7' -OnClick {
        param($m)
        foreach ($t in @(Get-HTTargets -Module $m | Select-Object -First 5)) { Start-Process "https://intune.microsoft.com/#view/Microsoft_Intune_Devices/DeviceSettingsMenuBlade/~/overview/mdmDeviceId/$($t.Id)" }
    } | Out-Null
}

Register-HTModule -Workspace 'Intune' -Category 'Urządzenie' -Key 'int.apps' -Title 'Aplikacje' -Icon 'ECAA' `
    -Description 'Wykryte (zainstalowane) aplikacje - np. sprawdzenie wersji programu na wielu komputerach (filtr wyników).' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTButton -Parent $row -Module $m -Text 'Pokaż aplikacje' -Icon 'ECAA' -Primary -OnClick {
        param($m)
        Invoke-HTTargetQuery -Module $m -Name 'Wykryte aplikacje' -Label { param($t) Get-HTDeviceLabel $t } -Action { param($t) Get-HTIntuneDetectedApps -Id $t.Id }
    } | Out-Null
}

Register-HTModule -Workspace 'Intune' -Category 'Urządzenie' -Key 'int.groups' -Title 'Grupy urządzenia' -Icon 'E902' `
    -Description 'Grupy Entra ID, do których należy urządzenie (przypisania zasad i aplikacji), z regułami grup dynamicznych.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTButton -Parent $row -Module $m -Text 'Pokaż grupy' -Icon 'E902' -Primary -OnClick {
        param($m)
        Invoke-HTTargetQuery -Module $m -Name 'Grupy urządzeń' -AlwaysShowObject -Label { param($t) Get-HTDeviceLabel $t } -Action {
            param($t)
            if (-not $t.AzureADDeviceId) { throw 'Urządzenie nie ma identyfikatora Entra ID.' }
            Get-HTIntuneDeviceGroups -AzureADDeviceId $t.AzureADDeviceId
        }
    } | Out-Null
}

Register-HTModule -Workspace 'Intune' -Category 'Urządzenie' -Key 'int.primary' -Title 'Użytkownik podstawowy' -Icon 'E77B' `
    -Description 'Primary User urządzenia (Portal firmy, przypisania, raporty). Zmiana np. po przekazaniu komputera innej osobie.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTButton -Parent $row -Module $m -Text 'Pokaż' -Icon 'E8A1' -Primary -OnClick {
        param($m)
        Invoke-HTTargetQuery -Module $m -Name 'Użytkownik podstawowy' -AlwaysShowObject -Label { param($t) Get-HTDeviceLabel $t } -Action {
            param($t)
            $users = @(Get-HTIntunePrimaryUsers -Id $t.Id)
            if ($users.Count -eq 0) { return [PSCustomObject]@{ Użytkownik = '(brak)'; UPN = ''; __flag = 'muted' } }
            foreach ($u in $users) { [PSCustomObject]@{ Użytkownik = $u.displayName; UPN = $u.userPrincipalName } }
        }
    } | Out-Null
    Add-HTButton -Parent $row -Module $m -Text 'Zmień…' -Icon 'E8FA' -Danger -OnClick {
        param($m)
        $targets = @(Get-HTChangeTargets -Module $m)
        if ($targets.Count -eq 0) { return }
        $user = Select-HTM365User -Title 'Użytkownik podstawowy' -Prompt "Dla urządzeń: $($targets.Count)"
        if (-not $user) { return }
        Invoke-HTTargetAction -Module $m -Name 'Zmiana użytkownika podstawowego' -Summary "Nowy użytkownik podstawowy: $($user.UserPrincipalName)" -Targets $targets -Label { param($t) Get-HTDeviceLabel $t } -Action { param($t) Set-HTIntunePrimaryUser -Id $t.Id -UserId $user.Id; "Użytkownik: $($user.UserPrincipalName)" }
    } | Out-Null
}

Register-HTModule -Workspace 'Intune' -Category 'Urządzenie' -Key 'int.rename' -Title 'Zmiana nazwy' -Icon 'E8AC' `
    -Description 'Zmiana nazwy urządzenia Windows / macOS (wymaga restartu urządzenia; maks. 15 znaków: litery, cyfry, myślnik).' -Build {
    param($m)
    Add-HTStateCheck -Module $m -Label { param($t) Get-HTDeviceLabel $t } -Action {
        param($t)
        Select-HTDetailFields -Detail (Get-HTIntuneDeviceDetail -Id $t.Id) -Fields 'Nazwa', 'Użytkownik', 'Model', 'Numer seryjny', 'System'
    } | Out-Null
    $row = Add-HTToolbarRow -Module $m -Title 'Nowa nazwa'
    $m.C.Name = Add-HTTextBox -Parent $row -Width 200 -Placeholder 'np. PL-LAP-0123'
    Add-HTButton -Parent $row -Module $m -Text 'Zmień nazwę' -Icon 'E8AC' -Primary -Danger -OnClick {
        param($m)
        $name = $m.C.Name.Text.Trim()
        $t = @(Get-HTChangeTargets -Module $m -Single)[0]
        if (-not $t -or -not $name) { return }
        Invoke-HTTargetAction -Module $m -Name 'Zmiana nazwy' -Targets @($t) -Confirm "Zmienić nazwę $($t.DeviceName) na $($name)?" -Label { param($t) Get-HTDeviceLabel $t } -Action { param($t) Rename-HTIntuneDevice -Id $t.Id -NewName $name; "Nowa nazwa: $name (po restarcie)" }
    } | Out-Null
}
#endregion

#region Akcje zdalne
Register-HTModule -Workspace 'Intune' -Category 'Akcje zdalne' -Key 'int.actions' -Title 'Akcje zdalne' -Icon 'E7E8' `
    -Description 'Synchronizacja, restart, skanowanie i aktualizacja Microsoft Defender, zdalna blokada, rotacja kluczy BitLocker i hasła LAPS.' -Build {
    param($m)
    Add-HTStateCheck -Module $m -Label { param($t) Get-HTDeviceLabel $t } -Action {
        param($t)
        Select-HTDetailFields -Detail (Get-HTIntuneDeviceDetail -Id $t.Id) -Fields 'Użytkownik', 'System', 'Zgodność', 'Ostatnia synchronizacja', 'Szyfrowanie', 'Własność'
    } | Out-Null
    $row = Add-HTToolbarRow -Module $m -Title 'Zarządzanie'
    Add-HTButton -Parent $row -Module $m -Text 'Synchronizuj' -Icon 'E895' -Primary -Danger -OnClick {
        param($m)
        Invoke-HTTargetAction -Module $m -Name 'Synchronizacja' -Label { param($t) Get-HTDeviceLabel $t } -Action { param($t) Sync-HTIntuneDevice -Id $t.Id; 'Wysłano żądanie synchronizacji' }
    } | Out-Null
    Add-HTButton -Parent $row -Module $m -Text 'Uruchom ponownie' -Icon 'E777' -Danger -OnClick {
        param($m)
        Invoke-HTTargetAction -Module $m -Name 'Restart' -Confirm 'Uruchomić ponownie wybrane urządzenia? Użytkownik może utracić niezapisane dane.' -Label { param($t) Get-HTDeviceLabel $t } -Action { param($t) Restart-HTIntuneDevice -Id $t.Id; 'Wysłano żądanie restartu' }
    } | Out-Null
    $row2 = Add-HTToolbarRow -Module $m -Title 'Microsoft Defender'
    foreach ($a in @(@('QuickScan', 'Szybkie skanowanie', 'E721'), @('FullScan', 'Pełne skanowanie', 'E9F5'), @('UpdateSignatures', 'Aktualizuj sygnatury', 'E896'))) {
        $b = Add-HTButton -Parent $row2 -Module $m -Text $a[1] -Icon $a[2] -Danger -OnClick {
            param($m, $s)
            $action = [string]$s.Tag
            Invoke-HTTargetAction -Module $m -Name $(switch ($action) { 'QuickScan' { 'Szybkie skanowanie' } 'FullScan' { 'Pełne skanowanie' } default { 'Aktualizacja sygnatur' } }) -Label { param($t) Get-HTDeviceLabel $t } -Action { param($t) Invoke-HTIntuneDeviceAction -Id $t.Id -Action $action }
        }
        $b.Tag = $a[0]
    }
    $row3 = Add-HTToolbarRow -Module $m -Title 'Bezpieczeństwo'
    Add-HTButton -Parent $row3 -Module $m -Text 'Zablokuj zdalnie' -Icon 'E72E' -Danger -OnClick {
        param($m)
        Invoke-HTTargetAction -Module $m -Name 'Zdalna blokada' -Confirm 'Zablokować ekran wybranych urządzeń (telefony / tablety)?' -Label { param($t) Get-HTDeviceLabel $t } -Action { param($t) Invoke-HTIntuneDeviceAction -Id $t.Id -Action RemoteLock }
    } | Out-Null
    Add-HTButton -Parent $row3 -Module $m -Text 'Rotuj klucze BitLocker' -Icon 'E8D7' -Danger -OnClick {
        param($m)
        Invoke-HTTargetAction -Module $m -Name 'Rotacja kluczy BitLocker' -Confirm 'Wygenerować nowe klucze odzyskiwania BitLocker (np. po podaniu klucza użytkownikowi)?' -Label { param($t) Get-HTDeviceLabel $t } -Action { param($t) Invoke-HTIntuneDeviceAction -Id $t.Id -Action RotateBitLocker }
    } | Out-Null
    Add-HTButton -Parent $row3 -Module $m -Text 'Rotuj hasło LAPS' -Icon 'E8D7' -Danger -OnClick {
        param($m)
        Invoke-HTTargetAction -Module $m -Name 'Rotacja hasła LAPS' -Confirm 'Wymusić zmianę hasła lokalnego administratora (Windows LAPS)?' -Label { param($t) Get-HTDeviceLabel $t } -Action { param($t) Invoke-HTIntuneDeviceAction -Id $t.Id -Action RotateLaps }
    } | Out-Null
    Add-HTButton -Parent $row3 -Module $m -Text 'Zlokalizuj' -Icon 'E81D' -Danger -OnClick {
        param($m)
        Invoke-HTTargetAction -Module $m -Name 'Lokalizacja urządzenia' -Label { param($t) Get-HTDeviceLabel $t } -Action { param($t) Invoke-HTIntuneDeviceAction -Id $t.Id -Action Locate }
    } | Out-Null
}

Register-HTModule -Workspace 'Intune' -Category 'Akcje zdalne' -Key 'int.wipe' -Title 'Wycofanie i czyszczenie' -Icon 'E74D' `
    -Description 'Akcje nieodwracalne: wycofanie (usunięcie danych firmowych), przywrócenie ustawień fabrycznych i usunięcie rekordu z Intune.' -Build {
    param($m)
    Add-HTStateCheck -Module $m -Label { param($t) Get-HTDeviceLabel $t } -Action {
        param($t)
        Select-HTDetailFields -Detail (Get-HTIntuneDeviceDetail -Id $t.Id) -Fields 'Użytkownik', 'Własność', 'System', 'Zgodność', 'Ostatnia synchronizacja', 'Zarejestrowano'
    } | Out-Null
    $row = Add-HTToolbarRow -Module $m -Title 'Wycofanie'
    Add-HTButton -Parent $row -Module $m -Text 'Wycofaj (retire)' -Icon 'E8F8' -Danger -OnClick {
        param($m)
        Invoke-HTTargetAction -Module $m -Name 'Wycofanie urządzenia' -Danger -TypeToConfirm 'WYCOFAJ' -Confirm 'Usunąć dane, aplikacje i profile firmowe z wybranych urządzeń? Dane prywatne pozostaną.' -Label { param($t) Get-HTDeviceLabel $t } -Action { param($t) Invoke-HTIntuneDeviceAction -Id $t.Id -Action Retire }
    } | Out-Null
    $row2 = Add-HTToolbarRow -Module $m -Title 'Ustawienia fabryczne'
    $m.C.KeepEnrollment = Add-HTCheckBox -Parent $row2 -Text 'Zachowaj rejestrację (Autopilot)'
    $m.C.KeepUser = Add-HTCheckBox -Parent $row2 -Text 'Zachowaj dane użytkownika'
    Add-HTButton -Parent $row2 -Module $m -Text 'Wyczyść (wipe)' -Icon 'E74D' -Danger -OnClick {
        param($m)
        $keepEnrollment = Test-HTChecked $m.C.KeepEnrollment
        $keepUser = Test-HTChecked $m.C.KeepUser
        Invoke-HTTargetAction -Module $m -Name 'Przywrócenie ustawień fabrycznych' -Danger -TypeToConfirm 'WYCZYŚĆ' -Confirm 'Przywrócić ustawienia fabryczne wybranych urządzeń? Wszystkie dane zostaną usunięte.' -Label { param($t) Get-HTDeviceLabel $t } -Action {
            param($t)
            Invoke-HTIntuneWipe -Id $t.Id -KeepEnrollmentData $keepEnrollment -KeepUserData $keepUser
            'Wysłano żądanie wipe'
        }
    } | Out-Null
    $row3 = Add-HTToolbarRow -Module $m -Title 'Rekord Intune'
    Add-HTButton -Parent $row3 -Module $m -Text 'Usuń z Intune' -Icon 'E74D' -Danger -OnClick {
        param($m)
        Invoke-HTTargetAction -Module $m -Name 'Usunięcie z Intune' -Danger -TypeToConfirm 'USUŃ' -Confirm 'Usunąć rekordy urządzeń z Intune (np. sprzęt wycofany z użycia)? Urządzenie przestanie być zarządzane.' -Label { param($t) Get-HTDeviceLabel $t } -Action {
            param($t)
            Remove-HTIntuneDevice -Id $t.Id
            Remove-HTTargetItem -Panel (Get-HTPanel 'devices') -Item $t
            'Usunięto'
        }
    } | Out-Null
}
#endregion

#region Bezpieczeństwo
Register-HTModule -Workspace 'Intune' -Category 'Bezpieczeństwo' -Key 'int.compliance' -Title 'Zgodność i zasady' -Icon 'E73E' `
    -Description 'Stan zasad zgodności i profili konfiguracji na urządzeniu z listą niespełnionych ustawień - dlaczego urządzenie jest niezgodne?' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTButton -Parent $row -Module $m -Text 'Sprawdź zasady' -Icon 'E73E' -Primary -OnClick {
        param($m)
        Invoke-HTTargetQuery -Module $m -Name 'Zasady urządzenia' -Label { param($t) Get-HTDeviceLabel $t } -Action { param($t) Get-HTIntunePolicyStates -Id $t.Id }
    } | Out-Null
}

Register-HTModule -Workspace 'Intune' -Category 'Bezpieczeństwo' -Key 'int.secrets' -Title 'BitLocker i LAPS' -Icon 'E8D7' `
    -Description 'Klucze odzyskiwania BitLocker i hasło lokalnego administratora (Windows LAPS) zapisane w Entra ID. Odczyt jest audytowany.' -Build {
    param($m)
    $m.SecretColumns = @('Klucz', 'Hasło')
    $row = Add-HTToolbarRow -Module $m
    Add-HTButton -Parent $row -Module $m -Text 'Klucze BitLocker' -Icon 'E8D7' -Primary -OnClick {
        param($m)
        Invoke-HTTargetQuery -Module $m -Name 'Klucze BitLocker' -AlwaysShowObject -Label { param($t) Get-HTDeviceLabel $t } -Action {
            param($t)
            if (-not $t.AzureADDeviceId) { throw 'Urządzenie nie ma identyfikatora Entra ID.' }
            $keys = @(Get-HTBitLockerRecoveryKeys -AzureADDeviceId $t.AzureADDeviceId)
            if ($keys.Count -eq 0) { return [PSCustomObject]@{ 'ID klucza' = '(brak kluczy w Entra ID)'; __flag = 'muted' } }
            foreach ($k in $keys) { [PSCustomObject]@{ 'ID klucza' = $k.KeyId; Wolumin = $k.VolumeType; Utworzono = $k.Created; Klucz = $k.Key } }
        }
    } | Out-Null
    Add-HTButton -Parent $row -Module $m -Text 'Hasło LAPS' -Icon 'E7EF' -OnClick {
        param($m)
        Invoke-HTTargetQuery -Module $m -Name 'Hasła LAPS' -AlwaysShowObject -Label { param($t) Get-HTDeviceLabel $t } -Action {
            param($t)
            if (-not $t.AzureADDeviceId) { throw 'Urządzenie nie ma identyfikatora Entra ID.' }
            $laps = Get-HTIntuneLapsPassword -AzureADDeviceId $t.AzureADDeviceId
            if (-not $laps) { return [PSCustomObject]@{ Konto = '(brak hasła LAPS)'; __flag = 'muted' } }
            [PSCustomObject]@{ Konto = $laps.Account; Hasło = $laps.Password; 'Kopia zapasowa' = $laps.BackupTime; 'Następna zmiana' = $laps.RefreshTime }
        }
    } | Out-Null
    Add-HTLabel -Parent $row -Hint -Text 'Wartości są ukryte - zaznacz «Pokaż poufne» lub skopiuj wiersz (schowek czyszczony po 60 s).' | Out-Null
}
#endregion

#region Raporty
function Register-HTIntuneReport {
    param([string]$Key, [string]$Title, [string]$Icon, [string]$Description, [scriptblock]$Filter, [switch]$Days)
    $script:IntuneReportDefs[$Key] = @{ Filter = $Filter; Days = [bool]$Days }
    Register-HTModule -Workspace 'Intune' -Category 'Raporty' -Key $Key -Title $Title -Icon $Icon -Description $Description -Build {
        param($m)
        $def = $script:IntuneReportDefs[$m.Key]
        $m.Data.Filter = $def.Filter
        $row = Add-HTToolbarRow -Module $m
        if ($def.Days) {
            Add-HTLabel -Parent $row -Text 'Brak synchronizacji od (dni):' | Out-Null
            $m.C.Days = Add-HTNumeric -Parent $row -Value 30 -Minimum 1 -Maximum 3650
        }
        Add-HTButton -Parent $row -Module $m -Text 'Generuj raport' -Icon 'E9D2' -Primary -OnClick {
            param($m)
            $days = if ($m.C.Days) { Get-HTNum $m.C.Days } else { 0 }
            $filter = $m.Data.Filter
            Invoke-HTQuery -Module $m -Name $m.Title -ScriptBlock {
                $devices = @(Get-HTIntuneDevices)
                $p = Get-HTPanel 'devices'
                if ($p) { Set-HTTargetItems -Panel $p -Items $devices }
                & $filter $devices $days
            }
        } | Out-Null
        Add-HTRowAction -Module $m -Text 'Zaznacz na liście urządzeń' -Icon 'E8B3' -Action {
            param($m, $rows)
            $p = Get-HTPanel 'devices'
            $ids = @($rows | ForEach-Object { [string]$_.Id })
            foreach ($r in $p.Table.Rows) { if ($ids -contains [string]$r['Key']) { $r['Sel'] = $true } }
            Update-HTTargetCount $p
            Show-HTToast 'Zaznaczono urządzenia na liście - wybierz akcję w module.' 'ok'
        }
    }
}
$script:IntuneReportDefs = @{}

# Akcje na urządzeniach z dowolnych wyników przestrzeni Intune (prawy przycisk > «Urządzenie Intune»)
Register-HTObjectKind -Kind 'IntuneDevice' -Title 'Urządzenie Intune' -Icon 'E7F8' -Service 'Graph' -Workspaces @('Intune') -Resolve {
    param($o)
    $guid = '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$'
    $p = $o.PSObject.Properties['ManagedDeviceId']
    if ($p -and "$($p.Value)" -match $guid) { return "$($p.Value)" }
    if ($o.PSObject.Properties['Urządzenie'] -or $o.PSObject.Properties['DeviceName']) {
        $p = $o.PSObject.Properties['Id']
        if ($p -and "$($p.Value)" -match $guid) { return "$($p.Value)" }
    }
    return $null
}
Register-HTObjectAction -Kind 'IntuneDevice' -Text 'Synchronizuj' -Icon 'E895' -Name 'Synchronizacja' -Action { param($Id, $Row) Sync-HTIntuneDevice -Id $Id; 'Wysłano żądanie synchronizacji' }
Register-HTObjectAction -Kind 'IntuneDevice' -Text 'Uruchom ponownie' -Icon 'E777' -Danger -Name 'Restart' -Confirm 'Uruchomić ponownie zaznaczone urządzenia? Użytkownik może utracić niezapisane dane.' -Action { param($Id, $Row) Restart-HTIntuneDevice -Id $Id; 'Wysłano polecenie restartu' }

function ConvertTo-HTDeviceReportRow {
    param($d, [string]$Flag = '')
    [PSCustomObject]@{
        Urządzenie            = $d.DeviceName
        Użytkownik            = $d.UserPrincipalName
        System                = "$($d.OperatingSystem) $($d.OsVersion)"
        Zgodność              = $d.ComplianceState
        'Ostatnia synchronizacja' = $d.LastSync
        'Dni bez synchronizacji' = Get-HTDaysSince $d.LastSync
        Szyfrowanie           = $d.Encrypted
        'Wolne (GB)'          = $d.StorageFreeGB
        Model                 = $d.Model
        'Numer seryjny'       = $d.SerialNumber
        Własność              = $d.Ownership
        Id                    = $d.Id
        __flag                = $Flag
    }
}

Register-HTIntuneReport -Key 'int.rep.noncompliant' -Title 'Niezgodne urządzenia' -Icon 'E7BA' -Description 'Urządzenia niezgodne z zasadami lub w okresie karencji.' -Filter {
    param($devices, $days)
    $devices | Where-Object { $_.ComplianceState -in 'noncompliant', 'inGracePeriod', 'error', 'conflict' } | ForEach-Object { ConvertTo-HTDeviceReportRow $_ $(if ($_.ComplianceState -eq 'noncompliant') { 'crit' } else { 'warn' }) }
}
Register-HTIntuneReport -Key 'int.rep.stale' -Title 'Nieaktywne urządzenia' -Icon 'E916' -Days -Description 'Urządzenia bez synchronizacji od wskazanej liczby dni (zgubione, wycofane, nieużywane).' -Filter {
    param($devices, $days)
    $devices | Where-Object { $idle = Get-HTDaysSince $_.LastSync; $null -eq $idle -or $idle -ge $days } | ForEach-Object { ConvertTo-HTDeviceReportRow $_ 'warn' }
}
Register-HTIntuneReport -Key 'int.rep.encryption' -Title 'Bez szyfrowania' -Icon 'E785' -Description 'Komputery Windows / macOS bez włączonego szyfrowania dysku.' -Filter {
    param($devices, $days)
    $devices | Where-Object { -not $_.Encrypted -and $_.OperatingSystem -match 'Windows|macOS' } | ForEach-Object { ConvertTo-HTDeviceReportRow $_ 'crit' }
}
Register-HTIntuneReport -Key 'int.rep.storage' -Title 'Mało miejsca na dysku' -Icon 'EDA2' -Description 'Urządzenia z mniej niż 10% lub 10 GB wolnego miejsca.' -Filter {
    param($devices, $days)
    $devices | Where-Object { $_.StorageTotalGB -gt 0 -and ($_.StorageFreeGB -lt 10 -or ($_.StorageFreeGB / $_.StorageTotalGB) -lt 0.1) } | Sort-Object StorageFreeGB | ForEach-Object { ConvertTo-HTDeviceReportRow $_ 'warn' }
}
Register-HTIntuneReport -Key 'int.rep.os' -Title 'Wersje systemów' -Icon 'E7F8' -Description 'Liczba urządzeń według systemu i wersji - planowanie aktualizacji.' -Filter {
    param($devices, $days)
    $devices | Group-Object { "$($_.OperatingSystem) $($_.OsVersion)" } | Sort-Object Count -Descending | ForEach-Object {
        [PSCustomObject]@{ System = $_.Name; Urządzenia = $_.Count; Niezgodne = @($_.Group | Where-Object { $_.ComplianceState -eq 'noncompliant' }).Count }
    }
}
#endregion

#region Autopilot
Register-HTModule -Workspace 'Intune' -Category 'Autopilot' -Key 'int.autopilot' -Title 'Urządzenia Autopilot' -Icon 'E770' -Service 'Graph' `
    -Description 'Komputery zarejestrowane w Windows Autopilot: group tag, przypisanie profilu, stan rejestracji. Import skrótów sprzętowych z pliku CSV (Get-WindowsAutopilotInfo). Prawy przycisk - group tag, usunięcie.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    $m.Data.Refresh = { param($m) Invoke-HTQuery -Module $m -Name 'Urządzenia Autopilot' -Background -ScriptBlock { param($a) Get-HTAutopilotDevices } }
    Add-HTButton -Parent $row -Module $m -Text 'Pobierz urządzenia' -Icon 'E72C' -Primary -OnClick {
        param($m)
        if (-not (Assert-HTGraphScopes -Scopes @('DeviceManagementServiceConfig.ReadWrite.All') -Feature 'Windows Autopilot')) { return }
        & $m.Data.Refresh $m
    } | Out-Null
    Add-HTButton -Parent $row -Module $m -Text 'Importuj skróty (CSV)…' -Create -NoRowMenu -Icon 'E8B5' -OnClick {
        param($m)
        if (-not (Assert-HTGraphScopes -Scopes @('DeviceManagementServiceConfig.ReadWrite.All') -Feature 'Windows Autopilot')) { return }
        $path = Select-HTOpenFile -Title 'Plik skrótów sprzętowych Autopilot' -Filter 'CSV (*.csv)|*.csv'
        if (-not $path) { return }
        $tag = Show-InputBox -Title 'Group tag' -Prompt 'Group tag dla importowanych urządzeń (opcjonalnie - puste: z pliku):' -AllowEmpty -Icon 'E8EC'
        if ($null -eq $tag) { return }
        $devices = @(Import-HTAutopilotCsv -Path $path -GroupTag $tag)
        if (-not $devices.Count) { Show-HTWarning 'Plik nie zawiera urządzeń (kolumny «Device Serial Number» i «Hardware Hash»).'; return }
        Invoke-HTTargetAction -Module $m -Name 'Import do Autopilot' -Targets $devices -Confirm "Zaimportować urządzeń: $($devices.Count)? Import trwa kilka-kilkanaście minut." -Label { param($d) $d.SerialNumber } -Action {
            param($d)
            $created = Add-HTAutopilotDevice -Device $d
            @{ Szczegóły = "Zlecono import$(if ($d.GroupTag) { " (group tag: $($d.GroupTag))" })"; __importId = $created.id }
        }
        Show-HTToast 'Import zlecony - stan sprawdzisz prawym przyciskiem («Stan importu») albo po kilku minutach w «Pobierz urządzenia».' 'info' 8
    } | Out-Null
    Add-HTButton -Parent $row -Module $m -Text 'Synchronizuj Autopilot' -Icon 'E895' -OnClick {
        param($m)
        try { Sync-HTAutopilot; Show-HTToast 'Zlecono synchronizację Autopilot.' 'ok' } catch { Show-HTError 'Nie zlecono synchronizacji.' $_ }
    } | Out-Null
    Add-HTRowAction -Module $m -Text 'Stan importu' -Icon 'E916' -Action {
        param($m, $rows)
        $items = @($rows | Where-Object { $_.__importId })
        if (-not $items.Count) { Show-HTWarning 'Zaznacz wiersze zaimportowanych urządzeń.'; return }
        $data = @(foreach ($r in $items) { $st = Get-HTAutopilotImportStatus -Id $r.__importId; [PSCustomObject]@{ 'Numer seryjny' = $r.Obiekt; Stan = $st.Stan; Błąd = $st.Błąd; Kod = $st.Kod } })
        Show-HTDataViewer -Title 'Stan importu Autopilot' -Data $data -ExportName 'import_autopilot' -Icon 'E916'
    }
    Add-HTRowAction -Module $m -Text 'Ustaw group tag…' -Icon 'E8EC' -Danger -Action {
        param($m, $rows)
        $items = @($rows | Where-Object { $_.Id -and $_.'Numer seryjny' })
        if (-not $items.Count) { return }
        $tag = Show-InputBox -Title 'Group tag' -Prompt "Group tag dla urządzeń: $($items.Count) (puste - usunięcie tagu):" -AllowEmpty -DefaultText ([string]$items[0].'Group tag') -Icon 'E8EC'
        if ($null -eq $tag) { return }
        Invoke-HTRowAction -Module $m -Name 'Group tag Autopilot' -Summary "Group tag: $(if ($tag) { $tag } else { '(usunięcie tagu)' })" -Rows $items -Label { param($r) $r.'Numer seryjny' } -Action { param($r) Set-HTAutopilotGroupTag -Id $r.Id -GroupTag $tag; "Group tag: $(if ($tag) { $tag } else { '(brak)' })" } -Refresh $m.Data.Refresh
    }
    Add-HTRowAction -Module $m -Text 'Usuń z Autopilot' -Icon 'E74D' -Danger -Action {
        param($m, $rows)
        $items = @($rows | Where-Object { $_.Id -and $_.'Numer seryjny' })
        Invoke-HTRowAction -Module $m -Name 'Usunięcie z Autopilot' -Rows $items -Danger -TypeToConfirm 'USUŃ' -Confirm 'Usunąć urządzenia z Windows Autopilot (np. sprzedane lub zwrócone)? Urządzenie zarządzane w Intune usuń najpierw z Intune.' -Label { param($r) $r.'Numer seryjny' } -Action { param($r) Remove-HTAutopilotDevice -Id $r.Id; 'Usunięto' } -Refresh $m.Data.Refresh
    }
}

Register-HTModule -Workspace 'Intune' -Category 'Autopilot' -Key 'int.apprfiles' -Title 'Profile Autopilot' -Icon 'E770' -Service 'Graph' `
    -Description 'Profile wdrażania Windows Autopilot: tryb, szablon nazwy urządzenia, język, liczba przypisań.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTButton -Parent $row -Module $m -Text 'Pobierz profile' -Icon 'E72C' -Primary -OnClick {
        param($m)
        if (-not (Assert-HTGraphScopes -Scopes @('DeviceManagementServiceConfig.ReadWrite.All') -Feature 'Windows Autopilot')) { return }
        Invoke-HTQuery -Module $m -Name 'Profile Autopilot' -Background -ScriptBlock { param($a) Get-HTAutopilotProfiles }
    } | Out-Null
}
#endregion

#region Aplikacje i aktualizacje
Register-HTModule -Workspace 'Intune' -Category 'Aplikacje i aktualizacje' -Key 'int.appfail' -Title 'Błędy instalacji aplikacji' -Icon 'ECAA' -Service 'Graph' `
    -Description 'Aplikacje Intune z nieudanymi i oczekującymi instalacjami. Prawy przycisk - urządzenia z błędem, kod błędu i opis.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    $m.C.Failed = Add-HTCheckBox -Parent $row -Text 'Tylko aplikacje z błędami' -Checked $true
    Add-HTButton -Parent $row -Module $m -Text 'Pobierz' -Icon 'E72C' -Primary -OnClick {
        param($m)
        if (-not (Assert-HTGraphScopes -Scopes @('DeviceManagementApps.Read.All') -Feature 'Raport instalacji aplikacji')) { return }
        Invoke-HTQuery -Module $m -Name 'Instalacje aplikacji' -Background -Arguments @{ Failed = (Test-HTChecked $m.C.Failed) } -ScriptBlock { param($a) Get-HTAppInstallSummary -OnlyFailed:$a.Failed }
    } | Out-Null
    Add-HTRowAction -Module $m -Text 'Urządzenia z błędem instalacji' -Icon 'E7BA' -Action {
        param($m, $rows)
        $data = @(foreach ($r in @($rows | Select-Object -First 10)) { Get-HTAppInstallFailures -AppId $r.Id -AppName $r.Aplikacja })
        Show-HTDataViewer -Title 'Błędy instalacji aplikacji' -Data $data -Description 'Kod błędu (hex) wyjaśnia przyczynę - np. 0x87D1041C: aplikacja nie wykryta po instalacji (reguła wykrywania).' -ExportName 'bledy_instalacji' -Icon 'E7BA'
    }
    Add-HTRowAction -Module $m -Text 'Wszystkie stany instalacji' -Icon 'E8FD' -Action {
        param($m, $rows)
        $data = @(foreach ($r in @($rows | Select-Object -First 5)) { Get-HTAppInstallFailures -AppId $r.Id -AppName $r.Aplikacja -All })
        Show-HTDataViewer -Title 'Stany instalacji aplikacji' -Data $data -ExportName 'stany_instalacji' -Icon 'E8FD'
    }
}

Register-HTModule -Workspace 'Intune' -Category 'Aplikacje i aktualizacje' -Key 'int.updates' -Title 'Aktualizacje Windows' -Icon 'E895' -Service 'Graph' `
    -Description 'Wydanie Windows i poziom poprawek (UBR) każdego komputera na tle najnowszego poziomu w firmie oraz wsparcie wydania. Pierścienie aktualizacji (odroczenia, wstrzymania, terminy).' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTButton -Parent $row -Module $m -Text 'Stan aktualizacji' -Icon 'E895' -Primary -OnClick {
        param($m)
        Invoke-HTQuery -Module $m -Name 'Stan aktualizacji Windows' -Background -ScriptBlock { param($a) Get-HTWindowsUpdateStatus | Sort-Object @{ Expression = { switch ($_.__flag) { 'crit' { 0 } 'warn' { 1 } default { 2 } } } }, Urządzenie }
    } | Out-Null
    Add-HTButton -Parent $row -Module $m -Text 'Pierścienie aktualizacji' -Icon 'E9F5' -OnClick {
        param($m)
        Invoke-HTQuery -Module $m -Name 'Pierścienie aktualizacji' -Background -ScriptBlock { param($a) Get-HTWindowsUpdateRings }
    } | Out-Null
    Add-HTRowAction -Module $m -Text 'Synchronizuj urządzenie' -Icon 'E895' -Danger -Action {
        param($m, $rows)
        $items = @($rows | Where-Object { $_.Urządzenie -and $_.Id })
        Invoke-HTRowAction -Module $m -Name 'Synchronizacja urządzenia' -Rows $items -Label { param($r) $r.Urządzenie } -Action { param($r) Sync-HTIntuneDevice -Id $r.Id; 'Zlecono synchronizację' }
    }
}

Register-HTModule -Workspace 'Intune' -Category 'Aplikacje i aktualizacje' -Key 'int.remediation' -Title 'Skrypty naprawcze' -Icon 'E90F' -Service 'Graph' `
    -Description 'Skrypty naprawcze Intune (Remediations): uruchomienie na żądanie na urządzeniach zaznaczonych na liście po lewej i wyniki wykrycia i naprawy. Wymaga licencji Windows Enterprise E3/E5.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTButton -Parent $row -Module $m -Text 'Pobierz skrypty' -Icon 'E72C' -Primary -OnClick {
        param($m)
        if (-not (Assert-HTGraphScopes -Scopes @('DeviceManagementConfiguration.ReadWrite.All') -Feature 'Skrypty naprawcze')) { return }
        Invoke-HTQuery -Module $m -Name 'Skrypty naprawcze' -Background -ScriptBlock { param($a) Get-HTRemediationScripts }
    } | Out-Null
    Add-HTLabel -Parent $row -Hint -Text 'Zaznacz urządzenia na liście po lewej, potem prawy przycisk na skrypcie - «Uruchom teraz».' | Out-Null
    Add-HTRowAction -Module $m -Text 'Uruchom teraz na zaznaczonych urządzeniach' -Icon 'E768' -Danger -Action {
        param($m, $rows)
        $script = @($rows)[0]
        $devices = @(Get-HTTargets -Module $m)
        if (-not $devices.Count) { return }
        Invoke-HTTargetAction -Module $m -Name "Skrypt naprawczy: $($script.Skrypt)" -Targets $devices -KeepResults -Confirm "Uruchomić skrypt «$($script.Skrypt)» na urządzeniach (przy najbliższej synchronizacji)?" -Label { param($t) Get-HTDeviceLabel $t } -Action {
            param($t)
            Start-HTRemediationOnDemand -DeviceId $t.Id -ScriptId $script.Id
            'Zlecono uruchomienie'
        }
    }
    Add-HTRowAction -Module $m -Text 'Pokaż wyniki na urządzeniach' -Icon 'E9D2' -Action {
        param($m, $rows)
        $data = @(foreach ($r in @($rows | Where-Object { $_.Skrypt -and $_.Id } | Select-Object -First 5)) { Get-HTRemediationRunStates -ScriptId $r.Id -ScriptName $r.Skrypt })
        Show-HTDataViewer -Title 'Wyniki skryptów naprawczych' -Data $data -ExportName 'skrypty_naprawcze' -Icon 'E9D2'
    }
}
#endregion

#region Porządki: duplikaty i nieaktywne obiekty
Register-HTModule -Workspace 'Intune' -Category 'Porządki' -Key 'int.duplicates' -Title 'Duplikaty urządzeń' -Icon 'E8C8' -Service 'Graph' `
    -Description 'Urządzenia Intune z tym samym numerem seryjnym (np. po ponownej instalacji Windows). Starsze wpisy są wyróżnione - prawy przycisk usuwa je z Intune.' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTButton -Parent $row -Module $m -Text 'Szukaj duplikatów' -Icon 'E721' -Primary -OnClick {
        param($m)
        Invoke-HTQuery -Module $m -Name 'Duplikaty urządzeń' -Background -ScriptBlock { param($a) Find-HTDuplicateDevices -Devices @(Get-HTIntuneDevices) }
    } | Out-Null
    Add-HTRowAction -Module $m -Text 'Usuń starsze wpisy z Intune' -Icon 'E74D' -Danger -Action {
        param($m, $rows)
        $stale = @($rows | Where-Object { $_.__stale })
        if (-not $stale.Count) { Show-HTWarning 'Zaznacz wiersze oznaczone jako «starszy - do usunięcia».'; return }
        Invoke-HTRowAction -Module $m -Name 'Usunięcie duplikatu z Intune' -Rows $stale -Danger -TypeToConfirm 'USUŃ' -Confirm 'Usunąć starsze wpisy urządzeń z Intune? Najnowszy wpis każdego komputera zostaje.' -Label { param($r) "$($r.Urządzenie) ($($r.'Numer seryjny'))" } -Action { param($r) Remove-HTIntuneDevice -Id $r.Id; 'Usunięto' } -Refresh { param($m) Invoke-HTModulePrimary $m }
    }
}

Register-HTModule -Workspace 'Intune' -Category 'Porządki' -Key 'int.gpanalytics' -Title 'Analiza zasad grupy (GPO)' -Icon 'E8A5' -Service 'Graph' `
    -Description 'Raporty «Analiza zasad grupy» (Group Policy analytics) - GPO z Active Directory zaimportowane do Intune. Lista GPO z pliku Excel albo CSV (kolumny Nazwa, Aktywna, Id) wskazuje raporty nieaktywnych GPO do usunięcia; raporty bez dopasowania na liście nie są usuwane. Usuwane są tylko raporty w Intune - GPO w Active Directory i inne obiekty Intune zostają bez zmian (rola Intune Administrator).' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTButton -Parent $row -Module $m -Text 'Pobierz raporty' -Icon 'E72C' -Primary -OnClick {
        param($m)
        Invoke-HTQuery -Module $m -Name 'Analiza zasad grupy' -Background -Arguments @{ List = $m.Data.GpoList } -ScriptBlock { param($a) ConvertTo-HTGpoAnalyticsRows -Reports @(Get-HTGpoAnalyticsReports) -GpoList $a.List } | Out-Null
        $rows = @($m.Table.Rows | ForEach-Object { $_['__obj'] } | Where-Object { $_ -isnot [System.DBNull] })
        if ($m.Data.GpoList -and $rows.Count) { Set-HTStatus -Text "Raportów: $($rows.Count) - nieaktywnych GPO (do usunięcia): $(@($rows | Where-Object { $_.__inactive }).Count), bez dopasowania na liście: $(@($rows | Where-Object { $_.'Stan wg listy' -eq 'Brak na liście GPO' }).Count)" }
    } | Out-Null
    Add-HTLabel -Parent $row -Hint -Text 'Podgląd: niczego nie zmienia. Żółte - raport nieaktywnej GPO, szare - GPO spoza listy (nie usuwane).' | Out-Null
    $row2 = Add-HTToolbarRow -Module $m -Title 'Lista GPO'
    Add-HTButton -Parent $row2 -Module $m -Text 'Wczytaj listę GPO…' -Icon 'E8E5' -ToolTip 'Excel (.xlsx) albo CSV: Nazwa, Aktywna (Tak/Nie), Id (GUID, z {} albo bez)' -OnClick {
        param($m)
        $path = Select-HTOpenFile -Title 'Lista GPO (Nazwa, Aktywna, Id)' -Filter 'Excel lub CSV (*.xlsx;*.csv)|*.xlsx;*.csv|Excel (*.xlsx)|*.xlsx|CSV (*.csv)|*.csv'
        if (-not $path) { return }
        try { $list = Import-HTGpoList -Path $path } catch { Show-HTError 'Nie wczytano listy GPO.' $_; return }
        $m.Data.GpoList = $list
        $m.C.ListInfo.Text = "Lista: $($list.File) - GPO: $($list.Count), nieaktywnych: $($list.Inactive)$(if ($list.Invalid.Count) { ", pominięte wiersze bez poprawnego Id: $($list.Invalid.Count)" })"
        if ($list.Invalid.Count) { Write-Log -Message "Lista GPO $($list.File): pominięte wiersze - $(@($list.Invalid | Select-Object -First 20) -join '; ')" -Type 'Warn' }
        Invoke-HTModulePrimary $m
    } | Out-Null
    Add-HTButton -Parent $row2 -Module $m -Text 'Bez listy' -Icon 'E894' -ToolTip 'Raporty bez dopasowania do listy GPO' -OnClick {
        param($m)
        $m.Data.GpoList = $null
        $m.C.ListInfo.Text = 'Lista GPO: nie wczytano'
        Invoke-HTModulePrimary $m
    } | Out-Null
    $m.C.ListInfo = Add-HTLabel -Parent $row2 -Hint -Text 'Lista GPO: nie wczytano'
    $row3 = Add-HTToolbarRow -Module $m -Title 'Usuwanie raportów'
    Add-HTButton -Parent $row3 -Module $m -Text 'Zaznacz raporty nieaktywnych GPO' -Icon 'E8B3' -OnClick {
        param($m)
        if (-not $m.Data.GpoList) { Show-HTWarning 'Najpierw wczytaj listę GPO (kolumny Nazwa, Aktywna, Id).'; return }
        $count = Select-HTResultRows -Module $m -Where { param($o) [bool]$o.__inactive }
        Show-HTToast $(if ($count) { "Zaznaczono raporty nieaktywnych GPO: $count - «Usuń zaznaczone raporty…»." } else { 'Brak raportów nieaktywnych GPO.' }) $(if ($count) { 'ok' } else { 'info' })
    } | Out-Null
    Add-HTButton -Parent $row3 -Module $m -Text 'Usuń zaznaczone raporty…' -Icon 'E74D' -Danger -OnClick { param($m) Remove-HTGpoAnalyticsInteractive -Module $m -Rows @(Get-HTResultSelection -Module $m) } | Out-Null
    Add-HTLabel -Parent $row3 -Hint -Text 'Wszystkie raporty: Ctrl+A w wynikach, potem «Usuń zaznaczone raporty…».' | Out-Null
    $m.ResultHint = 'Prawy przycisk - usunięcie raportu, kopiowanie Id GPO; GPO w Active Directory zostają bez zmian'
    Add-HTRowAction -Module $m -Text 'Usuń raport' -Icon 'E74D' -Danger -Action { param($m, $rows) Remove-HTGpoAnalyticsInteractive -Module $m -Rows $rows }
    Add-HTRowAction -Module $m -Text 'Kopiuj Id GPO' -Icon 'E8C8' -Action { param($m, $rows) Set-HTClipboard (@($rows | ForEach-Object { $_.'Id GPO' }) -join "`r`n"); Show-HTToast "Skopiowano: $(@($rows).Count)." 'ok' }
    Add-HTRowAction -Module $m -Text 'Pokaż ustawienia GPO' -Icon 'E713' -Action {
        param($m, $rows)
        $data = @(foreach ($r in @($rows | Where-Object { $_.__reportId } | Select-Object -First 5)) {
                $report = [PSCustomObject]@{ id = $r.__reportId; displayName = $r.Raport; groupPolicyObjectId = $r.'Id GPO' }
                ConvertTo-HTGpoSettingRows -Report $report -Settings @(Get-HTGpoSettingMappings -ReportId $r.__reportId) -Extensions @(Get-HTGpoUnsupportedExtensions -ReportId $r.__reportId)
            })
        Show-HTDataViewer -Title 'Ustawienia GPO' -Description 'Obsługa w Intune według analizy Microsoftu; pełna lista wszystkich GPO: Intune > Migracja > «Ustawienia z GPO do przeniesienia».' -Data $data -ExportName 'ustawienia_gpo' -Icon 'E713'
    }
}

function Remove-HTGpoAnalyticsInteractive {
    # Usunięcie zaznaczonych raportów z potwierdzeniem (wpisanie USUŃ); przy wczytanej liście GPO - pominięcie raportów spoza listy i aktywnych GPO
    param([Parameter(Mandatory)][hashtable]$Module, [AllowEmptyCollection()][object[]]$Rows = @())
    $rows = @($Rows | Where-Object { $_ -and $_.PSObject.Properties['__reportId'] -and $_.__reportId })
    if ($rows.Count -eq 0) { Show-HTWarning 'Zaznacz raporty w wynikach (albo «Zaznacz raporty nieaktywnych GPO»).'; return }
    $summary = New-Object System.Collections.Generic.List[string]
    if ($Module.Data.GpoList) {
        $skippedMissing = @($rows | Where-Object { $_.'Stan wg listy' -eq 'Brak na liście GPO' })
        $skippedActive = @($rows | Where-Object { -not $_.__inactive -and $_.'Stan wg listy' -ne 'Brak na liście GPO' })
        $rows = @($rows | Where-Object { $_.__inactive })
        if ($skippedMissing.Count) {
            $summary.Add("Pominięte - brak na liście GPO ($($skippedMissing.Count)): $(@($skippedMissing | Select-Object -First 10 | ForEach-Object { $_.Raport }) -join ', ')$(if ($skippedMissing.Count -gt 10) { ' …' })")
            Write-Log -Message "Analiza zasad grupy - pominięte raporty bez dopasowania na liście GPO: $(@($skippedMissing | ForEach-Object { "$($_.Raport) ($($_.'Id GPO'))" }) -join '; ')" -Type 'Info'
        }
        if ($skippedActive.Count) { $summary.Add("Pominięte - GPO aktywne albo o nieznanym stanie: $($skippedActive.Count)") }
        if ($rows.Count -eq 0) { Show-HTWarning ("Wśród zaznaczonych nie ma raportów nieaktywnych GPO - nic do usunięcia.`n`n" + ($summary -join "`n")); return }
    }
    $summary.Add('Usuwane są tylko raporty w Intune - GPO w Active Directory zostają bez zmian. Raport można później zaimportować ponownie (kopia GPO).')
    Invoke-HTRowAction -Module $Module -Name 'Usunięcie raportu analizy zasad grupy' -Rows $rows -Danger -TypeToConfirm 'USUŃ' -Summary $summary.ToArray() -Confirm "Usunąć raporty analizy zasad grupy z Intune ($($rows.Count))?" -Label { param($r) "$($r.Raport) ($($r.'Id GPO'))" } -Action { param($r) Remove-HTGpoAnalyticsReport -Id $r.__reportId } -Refresh { param($m) Invoke-HTModulePrimary $m }
}

Register-HTModule -Workspace 'Intune' -Category 'Porządki' -Key 'int.staleentra' -Title 'Nieaktywne urządzenia Entra ID' -Icon 'E916' -Service 'Graph' `
    -Description 'Obiekty urządzeń w Entra ID bez logowania od N dni. Zalecane: najpierw wyłącz, po okresie obserwacji usuń. Urządzenia hybrydowe usuwaj w lokalnym AD (synchronizacja).' -Build {
    param($m)
    $row = Add-HTToolbarRow -Module $m
    Add-HTLabel -Parent $row -Text 'Bez logowania od (dni):' | Out-Null
    $m.C.Days = Add-HTNumeric -Parent $row -Value 90 -Minimum 30 -Maximum 3650
    $m.C.Disabled = Add-HTCheckBox -Parent $row -Text 'Także wyłączone'
    Add-HTButton -Parent $row -Module $m -Text 'Szukaj' -Icon 'E721' -Primary -OnClick {
        param($m)
        Invoke-HTQuery -Module $m -Name 'Nieaktywne urządzenia Entra ID' -Background -Arguments @{ Days = (Get-HTNum $m.C.Days); Disabled = (Test-HTChecked $m.C.Disabled) } -ScriptBlock { param($a) Get-HTStaleEntraDevices -Days $a.Days -IncludeDisabled:$a.Disabled }
    } | Out-Null
    Add-HTRowAction -Module $m -Text 'Wyłącz urządzenie' -Icon 'E711' -Danger -Action {
        param($m, $rows)
        Invoke-HTRowAction -Module $m -Name 'Wyłączenie urządzenia Entra ID' -Rows $rows -Confirm 'Wyłączyć zaznaczone urządzenia? Logowanie z nich do usług Microsoft 365 przestanie działać (można je włączyć ponownie).' -Label { param($r) $r.Urządzenie } -Action {
            param($r)
            Set-HTEntraDeviceEnabled -Id $r.Id -Enabled $false
            Register-HTUndo -Operation 'Wyłączenie urządzenia Entra ID' -Object $r.Urządzenie -Kind 'EntraDevice' -Data @{ Id = $r.Id }
            'Wyłączono'
        }
    }
    Add-HTRowAction -Module $m -Text 'Włącz urządzenie' -Icon 'E73E' -Danger -Action {
        param($m, $rows)
        Invoke-HTRowAction -Module $m -Name 'Włączenie urządzenia Entra ID' -Rows $rows -Label { param($r) $r.Urządzenie } -Action { param($r) Set-HTEntraDeviceEnabled -Id $r.Id -Enabled $true; 'Włączono' }
    }
    Add-HTRowAction -Module $m -Text 'Usuń urządzenie z Entra ID' -Icon 'E74D' -Danger -Action {
        param($m, $rows)
        Invoke-HTRowAction -Module $m -Name 'Usunięcie urządzenia Entra ID' -Rows $rows -Danger -TypeToConfirm 'USUŃ' -Confirm 'Trwale usunąć obiekty urządzeń z Entra ID? Usunięcie kasuje też klucze BitLocker zapisane przy urządzeniu.' -Label { param($r) $r.Urządzenie } -Action { param($r) Remove-HTEntraDevice -Id $r.Id; 'Usunięto' } -Refresh { param($m) Invoke-HTModulePrimary $m }
    }
}
#endregion
