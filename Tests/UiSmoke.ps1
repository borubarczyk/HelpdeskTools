<#
    Test interfejsu (Windows, pwsh -STA): ładuje moduły i pliki GUI jak HelpdeskTools.ps1, buduje okno główne, wszystkie
    przestrzenie robocze i moduły (bez połączeń z usługami) oraz paletę poleceń. Błędem jest wyjątek, wpis «Error»
    w dzienniku albo okno dialogowe otwarte w czasie budowy modułu (np. komunikat o błędzie).
    Uruchomienie: pwsh -STA -NoProfile -File Tests/UiSmoke.ps1
#>
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { Write-Host 'Test interfejsu wymaga Windows - pominięto.'; return }
if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) { throw 'Uruchom w trybie STA: pwsh -STA -File Tests/UiSmoke.ps1' }
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml

$root = Split-Path -Parent $PSScriptRoot
$temp = Join-Path ([System.IO.Path]::GetTempPath()) ('HelpdeskToolsSmoke_' + [guid]::NewGuid().ToString('N'))
$Global:ConfigDir = Join-Path $temp 'config'
$Global:LogDir = Join-Path $temp 'logs'
$Global:ConfigPath = Join-Path $Global:ConfigDir 'config.json'
$Global:AppVersion = '0.0.0'
$Global:HTScriptPath = Join-Path $root 'HelpdeskTools.ps1'
$Global:IconsPath = Join-Path $root 'Resources/Icons'
$Global:AppIconPath = Join-Path $Global:IconsPath 'Tools.ico'
$Global:ShowNotifications = $false
$Global:ShowOnPremises = $true
$Global:ConnectedToExchange = $false
$Global:ConnectedToGraphAPI = $false
$Global:ConnectedToSharepointPnP = $false
New-Item -ItemType Directory -Path $Global:ConfigDir, $Global:LogDir -Force | Out-Null

# Listy modułów i plików GUI z HelpdeskTools.ps1 (jedno źródło prawdy)
$main = [System.IO.File]::ReadAllText($Global:HTScriptPath)
$moduleBlock = [regex]::Match($main, '(?s)\$moduleNames = @\((.*?)\)').Groups[1].Value
$guiBlock = [regex]::Match($main, '(?s)\$guiFiles = @\((.*?)\)').Groups[1].Value
$moduleNames = @([regex]::Matches($moduleBlock, '"([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
$guiFiles = @([regex]::Matches($guiBlock, '"([^"]+)"') | ForEach-Object { $_.Groups[1].Value }) + @('GUI/Workspaces/ActiveDirectory.ps1')
if ($moduleNames.Count -lt 10 -or $guiFiles.Count -lt 5) { throw 'Nie odczytano list modułów z HelpdeskTools.ps1.' }

foreach ($name in $moduleNames) { Import-Module (Join-Path $root "Modules/$name.psm1") -Force -Global -DisableNameChecking }
$Global:HTConfig = (Merge-HTConfig -Config $null).Config
Apply-HTConfig -Config $Global:HTConfig

$Global:SmokeErrors = New-Object System.Collections.Generic.List[string]
$Global:SmokeDialogs = New-Object System.Collections.Generic.List[string]
Register-HTLogSink -ScriptBlock { param($entry) if ($entry.Type -eq 'Error') { $Global:SmokeErrors.Add([string]$entry.Message) } }

# Okna dialogowe w czasie testu są zamykane od razu (i zgłaszane jako błąd)
$closer = [System.Windows.RoutedEventHandler] {
    param($s, $e)
    if ($HT_UI -and [object]::ReferenceEquals($s, $HT_UI.Window)) { return }
    $sections = $s.FindName('fmNav')
    $Global:SmokeDialogs.Add("$($s.Title): $((@($s.FindName('dlgSubtitle'), $s.FindName('msgText')) | Where-Object { $_ } | ForEach-Object { $_.Text }) -join ' ')$(if ($sections) { " [sekcje: $($sections.Children.Count)]" })")
    $window = $s
    [void]$window.Dispatcher.BeginInvoke([action] { try { $window.DialogResult = $false } catch { $window.Close() } }.GetNewClosure())
}
[System.Windows.EventManager]::RegisterClassHandler([System.Windows.Window], [System.Windows.FrameworkElement]::LoadedEvent, $closer)

foreach ($file in $guiFiles) { . (Join-Path $root $file) }

$failures = New-Object System.Collections.Generic.List[string]
$window = New-HTMainWindow
foreach ($p in $HT_UI.Panels.Values) { [void]$HT_UI.Controls.targetHost.Children.Add($p.Root) }
Initialize-HTNavigation

$built = 0
foreach ($ws in @($HT_UI.Workspaces.Keys)) {
    try { Show-HTWorkspace -Key $ws } catch { $failures.Add("Przestrzeń ${ws}: $($_.Exception.Message)") }
    foreach ($d in @($HT_UI.ModuleDefs | Where-Object { $_.Workspace -eq $ws })) {
        $errorsBefore = $Global:SmokeErrors.Count
        $dialogsBefore = $Global:SmokeDialogs.Count
        try {
            Show-HTModule -Key $d.Key
            $built++
        }
        catch { $failures.Add("Moduł $($d.Key): $($_.Exception.Message)") }
        # Zdarzenia okna (zamknięcie dialogów) przed sprawdzeniem
        $frame = New-Object System.Windows.Threading.DispatcherFrame
        [void][System.Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Background, [System.Windows.Threading.DispatcherOperationCallback] { param($f) $f.Continue = $false; $null }, $frame)
        [System.Windows.Threading.Dispatcher]::PushFrame($frame)
        for ($i = $errorsBefore; $i -lt $Global:SmokeErrors.Count; $i++) { $failures.Add("Moduł $($d.Key) - dziennik: $($Global:SmokeErrors[$i])") }
        for ($i = $dialogsBefore; $i -lt $Global:SmokeDialogs.Count; $i++) { $failures.Add("Moduł $($d.Key) - okno: $($Global:SmokeDialogs[$i])") }
    }
}

# Okna otwierane na żądanie: Ustawienia (formularz z sekcjami) i paleta poleceń - mają się zbudować bez błędów
foreach ($dialog in @(
        @{ Name = 'Ustawienia'; Open = { [void](Show-HTSettingsDialog) }; Expect = '[sekcje: 9]' }
        @{ Name = 'Paleta poleceń'; Open = { Show-HTCommandPalette }; Expect = '' }
        # Okna z listą (DataTable z New-HTDataTable) - wcześniej błąd «new» przy niepustych danych
        @{ Name = 'Podgląd danych'; Open = { Show-HTDataViewer -Title 'Podgląd danych' -Data @([PSCustomObject]@{ Pole = 'A'; Wartość = 1 }, [PSCustomObject]@{ Pole = 'B'; Wartość = 2 }) }; Expect = '' }
        @{ Name = 'Wybór z listy'; Open = { [void](Show-HTSelectionDialog -Title 'Wybór z listy' -Items @([PSCustomObject]@{ DisplayName = 'Grupa A' }) -Columns @(@{ Text = 'Nazwa'; Property = 'DisplayName' })) }; Expect = '' }
        @{ Name = 'Szczegóły wiersza'; Open = {
                $m = $HT_UI.ActiveModule
                Reset-HTResults -Module $m
                Add-HTResultRows -Module $m -Objects @([PSCustomObject]@{ Obiekt = 'a@firma.pl'; Status = 'OK'; Szczegóły = "Pierwsza linia`nDruga linia" })
                Show-HTRowDetails -Module $m -Row $m.View[0]
            }; Expect = ''
        }
        @{ Name = 'Wybór opcji'; Open = { [void](Show-HTChoiceDialog -Title 'Wybór opcji' -Choices @(@{ Key = 'a'; Text = 'Konto organizacji'; Description = 'Logowanie interaktywne'; Icon = 'E77B' }, @{ Key = 'b'; Text = 'Import z pliku…'; Icon = 'E8B5' })) }; Expect = '' }
        @{ Name = 'Podsumowanie do zgłoszenia'; Open = { Add-HTOperationRecord -Kind Check -Operation 'Uprawnienia witryny' -Object 'https://firma.sharepoint.com/sites/A' -Details 'wyników: 3'; Add-HTOperationRecord -Operation 'Nadanie uprawnień' -Object 'jan@firma.pl'; Show-HTOperationSummaryDialog }; Expect = '' }
        @{ Name = 'Dane do zgłoszenia problemu'; Open = { Show-HTSupportDialog }; Expect = '' }
        @{ Name = 'Kreator reguł (warunki)'; Open = { [void](Show-HTDynamicFilterBuilder -Title 'Kreator reguł (warunki)' -Filter "(RecipientTypeDetails -eq 'UserMailbox') -and ((Department -eq 'IT') -or (City -like 'Warsz*'))") }; Expect = '' }
        @{ Name = 'Kreator reguł (ręcznie)'; Open = { [void](Show-HTDynamicFilterBuilder -Title 'Kreator reguł (ręcznie)' -Filter "((Department -eq 'IT') -and ((City -eq 'A') -or (City -eq 'B')))") }; Expect = '' }
        @{ Name = 'Potwierdzenie zmiany'; Open = { [void](Confirm-HTChange -Name 'Potwierdzenie zmiany' -Labels @('a@firma.pl', 'b@firma.pl') -Summary @('Tryb: Enabled')) }; Expect = '' }
    )) {
    $errorsBefore = $Global:SmokeErrors.Count
    $dialogsBefore = $Global:SmokeDialogs.Count
    try { & $dialog.Open } catch { $failures.Add("$($dialog.Name): $($_.Exception.Message)") }
    if ($Global:SmokeDialogs.Count -ne $dialogsBefore + 1) { $failures.Add("$($dialog.Name): okno nie zostało otwarte") }
    elseif ($dialog.Expect -and $Global:SmokeDialogs[$dialogsBefore] -notlike "*$($dialog.Expect)*") { $failures.Add("$($dialog.Name): oczekiwano $($dialog.Expect), jest: $($Global:SmokeDialogs[$dialogsBefore])") }
    for ($i = $errorsBefore; $i -lt $Global:SmokeErrors.Count; $i++) { $failures.Add("$($dialog.Name) - dziennik: $($Global:SmokeErrors[$i])") }
}

# Przełączniki nad tabelą wyników: podświetlenie, gdy włączone (panel szczegółów, ukryte kolumny, zapisany widok)
try {
    $m = $HT_UI.ActiveModule
    $v = $m.View_
    $detailBefore = $HT_UI.DetailVisible
    $HT_UI.DetailVisible = $true; Update-HTDetailPane -Module $m
    if ($v.btnDetail.Tag -ne 'on') { $failures.Add('Panel szczegółów: przycisk nie jest podświetlony po włączeniu.') }
    $HT_UI.DetailVisible = $false; Update-HTDetailPane -Module $m
    if ($v.btnDetail.Tag) { $failures.Add('Panel szczegółów: przycisk podświetlony po wyłączeniu.') }
    $HT_UI.DetailVisible = $detailBefore; Update-HTDetailPane -Module $m
    Set-HTFilterPresetView -Module $m -Preset @{ Name = 'Test'; Text = 'a@'; Filters = @(); Hidden = @('Status') }
    if ($v.btnColumns.Tag -ne 'on') { $failures.Add('Kolumny: przycisk nie jest podświetlony przy ukrytej kolumnie.') }
    if ($v.btnViews.Tag -ne 'on') { $failures.Add('Zapisane widoki: przycisk nie jest podświetlony po wybraniu widoku.') }
    $m.FilterBox.Text = 'inny'; Update-HTResultFilter -Module $m
    if ($v.btnViews.Tag) { $failures.Add('Zapisane widoki: przycisk podświetlony po ręcznej zmianie filtra.') }
    Set-HTFilterPresetView -Module $m -Preset @{ Name = 'domyślny'; Text = ''; Filters = @(); Hidden = @() }
    if ($v.btnColumns.Tag -or $v.btnViews.Tag) { $failures.Add('Kolumny / widoki: przyciski podświetlone po wyczyszczeniu widoku.') }
}
catch { $failures.Add("Przełączniki nad tabelą: $($_.Exception.Message)") }

# Lista edytowalna (wybór z listy albo własny tekst): wybrana wartość widoczna w polu tekstowym
try {
    $probe = New-HTUiElement -Xaml '<Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"><ComboBox x:Name="cb" IsEditable="True" Width="200"/></Grid>'
    $cb = $probe.FindName('cb')
    foreach ($i in 'firma.pl', 'firma.onmicrosoft.com') { [void]$cb.Items.Add($i) }
    [void]$cb.ApplyTemplate()
    $cb.SelectedIndex = 1
    $box = $cb.Template.FindName('PART_EditableTextBox', $cb)
    if (-not $box) { $failures.Add('Lista edytowalna: brak pola tekstowego w szablonie.') }
    elseif ($box.Text -ne 'firma.onmicrosoft.com' -or "$($box.Visibility)" -ne 'Visible') { $failures.Add("Lista edytowalna: pole pokazuje «$($box.Text)» ($($box.Visibility)) zamiast wybranej wartości.") }
}
catch { $failures.Add("Lista edytowalna: $($_.Exception.Message)") }

# Nowe przestrzenie: Organizacja (bez listy po lewej) i Grupy i zespoły (lista grup) z modułami przeniesionymi z Exchange i M365
foreach ($expected in @(@{ Ws = 'Organization'; Keys = @('org.newgroup', 'm365.new', 'exo.newmailbox', 'exo.transport', 'm365.reclaim', 'org.guest', 'org.newsite', 'org.domains', 'org.selftest') }, @{ Ws = 'Groups'; Keys = @('grp.members', 'grp.owners', 'grp.manage', 'm365.teams', 'exo.dyn', 'grp.licenses', 'grp.team') }, @{ Ws = 'SharePoint'; Keys = @('sp.newsite') })) {
    if (-not $HT_UI.Workspaces.Contains($expected.Ws)) { $failures.Add("Brak przestrzeni $($expected.Ws)."); continue }
    foreach ($k in $expected.Keys) { if ((Get-HTModuleDefinition $k).Workspace -ne $expected.Ws) { $failures.Add("Moduł $k nie jest w przestrzeni $($expected.Ws).") } }
}

# Autotest: wszystkie testy z rejestru i - bez połączeń - przebieg tylko testów lokalnych (reszta «Pominięto»)
try {
    $selfRows = @(Invoke-HTSelfTest -Tests @(Get-HTSelfTests -IncludeWrite -IncludeSlow) -Connected @{} -Context (New-HTSelfTestContext -Sleep { param($s) }))
    if ($selfRows.Count -lt 20) { $failures.Add("Autotest: za mało testów ($($selfRows.Count)).") }
    $badSkip = @($selfRows | Where-Object { $_.Usługa -ne 'Ten komputer' -and $_.Status -ne 'Pominięto' })
    if ($badSkip.Count) { $failures.Add("Autotest: testy usług bez połączenia nie zostały pominięte: $(@($badSkip | ForEach-Object Klucz) -join ', ').") }
    $localFail = @($selfRows | Where-Object { $_.Usługa -eq 'Ten komputer' -and $_.Status -eq 'Błąd' })
    if ($localFail.Count) { $failures.Add("Autotest: błędy testów lokalnych: $(@($localFail | ForEach-Object { "$($_.Klucz): $($_.Szczegóły)" }) -join '; ').") }
}
catch { $failures.Add("Autotest: $($_.Exception.Message)") }

# Kopiowanie tabeli (Ctrl+C) z nagłówkami: nazwa kolumny zamiast elementu nagłówka
try {
    $col = New-Object System.Windows.Controls.DataGridTextColumn
    $col.SortMemberPath = 'Status'
    $col.Header = New-HTColumnHeader -Module @{} -Name 'Status'
    $copyArgs = New-Object System.Windows.Controls.DataGridRowClipboardEventArgs($null, 0, 0, $true)
    $copyArgs.ClipboardRowContent.Add((New-Object System.Windows.Controls.DataGridClipboardCellContent($null, $col, $col.Header)))
    & (Get-Module UIComponents) { param($a) & $script:GridCopyEvents.CopyRow $null $a } $copyArgs
    if ([string]$copyArgs.ClipboardRowContent[0].Content -ne 'Status') { $failures.Add("Kopiowanie nagłówków: «$($copyArgs.ClipboardRowContent[0].Content)» zamiast «Status».") }
}
catch { $failures.Add("Kopiowanie nagłówków: $($_.Exception.Message)") }

# Pokrycie testami: każdy moduł opisany, moduły wskazane w testach zapisu istnieją
try {
    $coverageInfo = @(Get-HTModuleCoverageInfo)
    $coverage = @(Get-HTSelfTestCoverage -Modules $coverageInfo)
    # Licznik przycisków zmian: moduł tylko do odczytu - 0, przycisk zmiany bez menu wierszy (-NoRowMenu) też się liczy
    $changeOf = { param($key) [int]@($coverageInfo | Where-Object { $_.Key -eq $key })[0].ChangeCount }
    if ((& $changeOf 'dash.overview') -ne 0) { $failures.Add("Pokrycie testami: moduł tylko do odczytu (dash.overview) ma przycisków zmian: $(& $changeOf 'dash.overview').") }
    if ((& $changeOf 'adu.sync') -lt 1) { $failures.Add('Pokrycie testami: przycisk zmiany bez menu wierszy (adu.sync «Synchronizuj») nie jest liczony.') }
    if ($coverage.Count -ne @(Get-HTModuleDefinitions).Count) { $failures.Add("Pokrycie testami: $($coverage.Count) wierszy, modułów: $(@(Get-HTModuleDefinitions).Count).") }
    $keys = @(Get-HTModuleDefinitions | ForEach-Object { $_.Key })
    $unknown = @(Get-HTSelfTests -IncludeWrite -IncludeSlow | ForEach-Object { $t = $_; @($t.Modules) | Where-Object { $keys -notcontains $_ } | ForEach-Object { "$($t.Key): $_" } })
    if ($unknown.Count) { $failures.Add("Testy zapisu wskazują nieistniejące moduły: $($unknown -join ', ').") }
    $exemptUnknown = @((Get-HTSelfTestExemptions).Keys | Where-Object { $keys -notcontains $_ })
    if ($exemptUnknown.Count) { $failures.Add("Wyjątki bez testu zapisu wskazują nieistniejące moduły: $($exemptUnknown -join ', ').") }
    $count = { param($state) @($coverage | Where-Object { $_.Pokrycie -eq $state }).Count }
    Write-Host "Pokrycie testami: pełne $(& $count 'pełne'), tylko odczyt $(& $count 'tylko odczyt'), zmiany bez testu (z powodem) $(& $count 'zmiany bez testu'), brak $(& $count 'brak')."
    Write-Host "Moduły ze zmianami bez testu zapisu: $(@($coverage | Where-Object { $_.Pokrycie -eq 'tylko odczyt' } | ForEach-Object { $_.Klucz }) -join ', ')"
}
catch { $failures.Add("Pokrycie testami: $($_.Exception.Message)") }

# Dodatkowe kolumny: źródło testowe, wyniki modułu - kolumna dopisana po dopasowaniu UPN, potem usunięta
try {
    Register-HTExtraColumnSource -Key 'zzSmoke' -Title 'Test interfejsu' -KeyProperties @('UPN') -Attributes ([ordered]@{ title = 'Stanowisko (test)' }) -Fetch { param($a) @{ Keys = @('jan@contoso.pl'); Values = @{ title = 'Księgowy' } } }
    $xm = Get-HTModuleInstance -Key 'dash.log'
    $savedExtra = @(Get-HTModuleExtraColumns 'dash.log')
    Reset-HTResults -Module $xm
    Add-HTResultRows -Module $xm -Objects @([PSCustomObject]@{ Nazwa = 'Jan'; UPN = 'jan@contoso.pl' }, [PSCustomObject]@{ Nazwa = 'Anna'; UPN = 'anna@contoso.pl' })
    Set-HTModuleExtraColumns -Key 'dash.log' -Columns @('zzSmoke|title')
    Update-HTExtraColumns -Module $xm -Quiet
    $col = 'Stanowisko (test)'
    if (-not $xm.Table.Columns.Contains($col)) { $failures.Add('Dodatkowe kolumny: kolumna nie została dodana do tabeli.') }
    elseif ([string]$xm.Table.Rows[0][$col] -ne 'Księgowy' -or -not ($xm.Table.Rows[1][$col] -is [System.DBNull])) { $failures.Add("Dodatkowe kolumny: złe wartości («$($xm.Table.Rows[0][$col])», «$($xm.Table.Rows[1][$col])»).") }
    elseif (-not @($xm.Grid.Columns | Where-Object { [string]$_.SortMemberPath -eq $col }).Count) { $failures.Add('Dodatkowe kolumny: brak kolumny w tabeli na ekranie.') }
    elseif ([string]$xm.Table.Rows[0]['__search'] -notmatch 'księgowy') { $failures.Add('Dodatkowe kolumny: wartość nie trafia do filtrowania wyników.') }
    Set-HTModuleExtraColumns -Key 'dash.log' -Columns $savedExtra
    Update-HTExtraColumns -Module $xm -Quiet
    if ($xm.Table.Columns.Contains($col)) { $failures.Add('Dodatkowe kolumny: kolumna nie została usunięta po wyłączeniu.') }
    $menu = New-Object System.Windows.Controls.ContextMenu
    Update-HTHeaderMenu -Module $xm -Menu $menu -Column 'Nazwa'
    if (-not @($menu.Items | Where-Object { $_ -is [System.Windows.Controls.MenuItem] -and ([string]$_.Header -match 'Dodaj kolumny z danymi' -or ($_.Header -is [System.Windows.FrameworkElement] -and @($_.Header.Children | Where-Object { [string]$_.Text -match 'Dodaj kolumny z danymi' }).Count)) }).Count) { $failures.Add('Dodatkowe kolumny: brak pozycji w menu nagłówka.') }
    Write-Host 'Dodatkowe kolumny: dopisanie, wartości, filtr i usunięcie - OK.'
}
catch { $failures.Add("Dodatkowe kolumny: $($_.Exception.Message)") }

# Drzewo OneDrive: okno z wierszy struktury - węzeł OneDrive, poziomy tworzone przy rozwinięciu, doczytywanie, tekst ├── └──
try {
    $odRows = @(
        [PSCustomObject]@{ Ścieżka = '/'; Nazwa = 'OneDrive (test)'; Typ = 'Folder'; Rozmiar = '3,0 KB'; Podfoldery = 2; Pliki = 0; Elementy = 2; __driveId = 'd'; __itemId = 'root' }
        [PSCustomObject]@{ Ścieżka = '/A'; Nazwa = 'A'; Typ = 'Folder'; Rozmiar = '2,0 KB'; Podfoldery = 1; Pliki = 0; Elementy = 1; __driveId = 'd'; __itemId = 'a' }
        [PSCustomObject]@{ Ścieżka = '/A/B'; Nazwa = 'B'; Typ = 'Folder'; Rozmiar = '2,0 KB'; Podfoldery = $null; Pliki = $null; Elementy = 4; __driveId = 'd'; __itemId = 'b' }
        [PSCustomObject]@{ Ścieżka = '/C'; Nazwa = 'C'; Typ = 'Folder'; Rozmiar = '1,0 KB'; Podfoldery = 0; Pliki = 0; Elementy = 0; __driveId = 'd'; __itemId = 'c' }
    )
    $tw = New-HTOneDriveTreeWindow -Rows $odRows
    $treeCtl = $tw.FindName('odtTree')
    $odRoot = $treeCtl.Items[0]
    if ($treeCtl.Items.Count -ne 1 -or $odRoot.Items.Count -ne 2) { $failures.Add("Drzewo OneDrive: węzłów głównych $($treeCtl.Items.Count), pod OneDrive $($odRoot.Items.Count) zamiast 1 i 2.") }
    else {
        $odA = $odRoot.Items[0]
        if ($odA.Items.Count -ne 1 -or [string]$odA.Items[0].Tag -ne '__layout__') { $failures.Add('Drzewo OneDrive: folder z podfolderami nie czeka na rozwinięcie.') }
        Expand-HTOneDriveTreeNode -Node $odA -Window $tw
        $odB = $odA.Items[0]
        if ([string]$odB.Tag.Ścieżka -ne '/A/B' -or [string]$odB.Items[0].Tag -ne '__placeholder__') { $failures.Add('Drzewo OneDrive: folder spoza odczytanych poziomów nie ma doczytywania.') }
        if ($odRoot.Items[1].Items.Count) { $failures.Add('Drzewo OneDrive: pusty folder ma elementy podrzędne.') }
        $odText = Get-HTOneDriveTreeWindowText -Window $tw
        if ($odText -notmatch '(?m)^├── A/' -or $odText -notmatch '(?m)^│   └── B/' -or $odText -notmatch '(?m)^└── C/') { $failures.Add("Drzewo OneDrive: zły tekst drzewa: $odText") }
        Set-HTOneDriveTreeExpanded -Window $tw -Expanded $true
        Set-HTOneDriveTreeExpanded -Window $tw -Expanded $false
        if (-not $odRoot.IsExpanded -or $odA.IsExpanded) { $failures.Add('Drzewo OneDrive: «Zwiń» powinno zostawić rozwinięty tylko węzeł OneDrive.') }
    }
    $tw.Close()
    Write-Host 'Drzewo OneDrive: węzły, rozwijanie, doczytywanie i tekst - OK.'
}
catch { $failures.Add("Drzewo OneDrive: $($_.Exception.Message)") }

# Zaproponuj funkcję: okno buduje się (przechwycone - bez pokazywania), sposoby wysłania, przycisk na pasku dziennika
try {
    Start-HTDialogCapture
    try { Show-HTFeedbackDialog -Kind 'Feature'; Show-HTFeedbackDialog -Kind 'Bug' }
    finally { $captured = @(Stop-HTDialogCapture) }
    if (-not @($captured | Where-Object { [string]$_.Title -eq 'Zaproponuj funkcję albo zgłoś błąd' }).Count) { $failures.Add("Zaproponuj funkcję: okno się nie zbudowało (przechwycono: $(@($captured | ForEach-Object { $_.Title }) -join ', ')).") }
    $fm = Get-HTFeedbackMethods
    if (@($fm.Keys) -join ',' -ne 'GitHub,Mail,Copy') { $failures.Add("Zaproponuj funkcję: sposoby wysłania $(@($fm.Keys) -join ',').") }
    $fbButton = $HT_UI.Controls['btnLogFeedback']
    if (-not $fbButton) { $failures.Add('Zaproponuj funkcję: brak przycisku na pasku dziennika.') }
    Write-Host 'Zaproponuj funkcję: okno, sposoby wysłania i przycisk - OK.'
}
catch { $failures.Add("Zaproponuj funkcję: $($_.Exception.Message)") }

# Przegląd wszystkich sekcji bez połączeń: moduły usług - pominięte, moduły bez usług - przycisk odczytu naprawdę
try {
    $sweep = @(Invoke-HTModuleSweep -ExcludeKeys @('sites.connect', 'org.selftest'))
    if ($sweep.Count -lt 100) { $failures.Add("Przegląd sekcji: tylko $($sweep.Count) modułów.") }
    foreach ($r in @($sweep | Where-Object { $_.Status -eq 'Błąd' })) { $failures.Add("Przegląd sekcji - $($r.Klucz): $($r.Szczegóły)") }
    if (Test-HTDialogCapture) { $failures.Add('Przegląd sekcji: tryb przechwytywania okien nie został wyłączony.') }
    Write-Host "Przegląd sekcji: $(Get-HTSelfTestSummary -Rows $sweep)"
    foreach ($r in @($sweep | Where-Object { $_.Status -in 'OK', 'Uwaga' })) { Write-Host "  $($r.Status): $($r.Klucz) - $($r.Szczegóły)" }
}
catch { $failures.Add("Przegląd sekcji: $($_.Exception.Message)") }

$palette = @(Get-HTPaletteItems -Query 'licencje')
if ($palette.Count -eq 0) { $failures.Add('Paleta poleceń: brak wyników dla «licencje».') }
if (@(Get-HTPaletteItems -Query '').Count -eq 0) { $failures.Add('Paleta poleceń: brak poleceń bez zapytania.') }

# Okienko «Trwa logowanie» (osobny wątek przy logowaniu): XAML z kontrolkami trybów przeglądarka / okno Windows / kod
try {
    $watchdogCode = & (Get-Module UIComponents) { $script:LoginWatchdogScript.ToString() }
    $watchdogXaml = [regex]::Match($watchdogCode, '(?s)\$xaml = @"\r?\n(.*?)\r?\n"@').Groups[1].Value
    $watchdogWindow = [System.Windows.Markup.XamlReader]::Parse($watchdogXaml)
    foreach ($n in 'title', 'sub', 'info', 'codeBox', 'code', 'open', 'copy', 'kill', 'cancel', 'bar', 'time') { if (-not $watchdogWindow.FindName($n)) { $failures.Add("Okienko logowania: brak kontrolki «$n».") } }
    $watchdogWindow.Close()
}
catch { $failures.Add("Okienko logowania (XAML): $($_.Exception.Message)") }

# Okno logowania w programie: składnik WebView2 (pobranie z nuget.org i suma SHA256), okno z pustym profilem i jego zamknięcie
try {
    $wvInstalled = $true
    if (-not (& (Get-Module UIComponents) { Test-HTWebView2Sdk })) {
        try { & (Get-Module UIComponents) { Install-HTWebView2Sdk } } catch { $wvInstalled = $false; Write-Host "Okno logowania: nie pobrano składnika WebView2 na maszynie testowej ($($_.Exception.Message))" }
    }
    if ($wvInstalled -and (Initialize-HTWebView2 -NoPrompt)) {
        $wvState = [hashtable]::Synchronized(@{ App = $true; Title = 'Test'; Cancelled = $false; Reason = ''; Done = $false; DeviceCode = 'ABCD12345'; AccountHint = 'test@firma.pl'; Window = $null; WebView = $null })
        [void](Show-HTLoginWebView -State $wvState)
        Set-HTLoginWebViewSource -State $wvState -Url 'about:blank'
        $limit = [datetime]::Now.AddSeconds(30)
        while ($null -eq $wvState.WebView.CoreWebView2 -and -not $wvState['WebViewError'] -and [datetime]::Now -lt $limit) { Update-HTUi; Start-Sleep -Milliseconds 100 }
        # Uruchomienie silnika zależy od sesji Windows (maszyna CI bez pulpitu użytkownika) - informacja, nie błąd;
        # błędem jest wyjątek w kodzie programu (wczytanie bibliotek, okno, kontrolka, zamknięcie)
        if ($wvState.WebView.CoreWebView2) { Write-Host "Okno logowania: WebView2 $($wvState.WebView.CoreWebView2.Environment.BrowserVersionString) z pustym profilem - OK" }
        elseif ($wvState['WebViewError']) { Write-Host "Okno logowania: WebView2 nie uruchomił się na maszynie testowej: $($wvState.WebViewError)" }
        else { Write-Host 'Okno logowania: WebView2 nie uruchomił się w 30 s na maszynie testowej (bez zdarzenia inicjalizacji)' }
        Close-HTLoginWebView -State $wvState
        if ($wvState.Window) { $failures.Add('Okno logowania: nie zamknięto okna.') }
    }
    elseif ($wvInstalled) { Write-Host 'Okno logowania: brak środowiska WebView2 Runtime na maszynie testowej - pominięto' }
}
catch { $failures.Add("Okno logowania (WebView2): $($_.Exception.Message)") }

# Lista witryn: menu prawego przycisku (Połącz z SharePoint, przeglądarka, adres)
try {
    $sitesMenu = (Get-HTPanel 'graphSites').pList.ContextMenu
    if (-not $sitesMenu -or $sitesMenu.Items.Count -lt 3) { $failures.Add('Lista witryn: brak menu prawego przycisku («Połącz z SharePoint»).') }
}
catch { $failures.Add("Lista witryn: $($_.Exception.Message)") }

# Lista użytkowników Microsoft 365: przełączniki nad listą (rodzaj konta i stan) działają razem
try {
    $usersPanel = Get-HTPanel 'm365users'
    $sample = @(
        [PSCustomObject]@{ Id = 'u1'; DisplayName = 'Anna'; UserPrincipalName = 'anna@firma.pl'; AccountEnabled = $true; UserType = 'Member'; Licenses = 'E3'; Department = ''; Mail = ''; JobTitle = '' }
        [PSCustomObject]@{ Id = 'u2'; DisplayName = 'Bartek'; UserPrincipalName = 'bartek@firma.pl'; AccountEnabled = $false; UserType = 'Member'; Licenses = ''; Department = ''; Mail = ''; JobTitle = '' }
        [PSCustomObject]@{ Id = 'u3'; DisplayName = 'Gość'; UserPrincipalName = 'gosc_x#EXT#@firma.pl'; AccountEnabled = $true; UserType = 'Guest'; Licenses = ''; Department = ''; Mail = ''; JobTitle = '' }
    )
    Set-HTTargetItems -Panel $usersPanel -Items $sample
    $usersPanel.Filters['Kind'] = 'Member'; $usersPanel.Filters['State'] = ''; Update-HTTargetFilter $usersPanel
    if ($usersPanel.View.Count -ne 2) { $failures.Add("Filtr «Konta organizacji»: widocznych $($usersPanel.View.Count) zamiast 2.") }
    $usersPanel.Filters['State'] = 'Disabled'; Update-HTTargetFilter $usersPanel
    if ($usersPanel.View.Count -ne 1) { $failures.Add("Filtr «Konta organizacji» + «Zablokowane»: widocznych $($usersPanel.View.Count) zamiast 1.") }
    $usersPanel.Filters['Kind'] = 'Guest'; $usersPanel.Filters['State'] = ''; Update-HTTargetFilter $usersPanel
    if ($usersPanel.View.Count -ne 1) { $failures.Add("Filtr «Goście»: widocznych $($usersPanel.View.Count) zamiast 1.") }
    $usersPanel.Filters['Kind'] = ''; Update-HTTargetFilter $usersPanel
    Set-HTTargetItems -Panel $usersPanel -Items @()
    # Kod logowania w przeglądarce: kod i strona z komunikatu modułu Graph (bez otwierania przeglądarki)
    $loginState = [hashtable]::Synchronized(@{ DeviceCode = ''; DeviceUrl = '' })
    # Atrapa Start-Process (funkcja globalna przesłania polecenie także w modułach) - bez otwierania przeglądarki w teście
    function global:Start-Process { param([Parameter(ValueFromRemainingArguments)]$Rest) }
    try { [void](Set-HTLoginDeviceCode -State $loginState -Message 'To sign in, use a web browser to open the page https://microsoft.com/devicelogin and enter the code ABCD12345 to authenticate.') }
    finally { Remove-Item -LiteralPath Function:\global:Start-Process -ErrorAction SilentlyContinue; Remove-HTLoginProfiles -OlderThanMinutes 0 }
    if ($loginState.DeviceCode -ne 'ABCD12345' -or $loginState.DeviceUrl -ne 'https://microsoft.com/devicelogin') { $failures.Add("Kod logowania: «$($loginState.DeviceCode)» / «$($loginState.DeviceUrl)».") }
}
catch { $failures.Add("Filtry listy / kod logowania: $($_.Exception.Message)") }

# Interfejs po angielsku: wszystkie moduły, nawigacja i okno główne z tłumaczeniem (Lang/en.json), bez błędów
try {
    if ((Initialize-HTLocalization -Language 'en') -ne 'en') { $failures.Add('Język angielski: nie wczytano słownika Lang/en.json.') }
    $enBuilt = 0
    foreach ($d in @(Get-HTModuleDefinitions)) {
        try { [void](Initialize-HTModule -Definition $d); $enBuilt++ }
        catch { $failures.Add("Język angielski - moduł $($d.Key): $($_.Exception.Message)") }
    }
    Initialize-HTNavigation
    Convert-HTElementTexts $window
    $supportText = @($HT_UI.Controls['btnLogSupport'].Content.Children | Where-Object { $_ -is [System.Windows.Controls.TextBlock] -and $_.Text -notmatch '^[\uE000-\uF8FF]$' } | ForEach-Object { $_.Text })
    if ($supportText -notcontains 'Report a problem') { $failures.Add("Język angielski: przycisk «Zgłoś problem» - «$($supportText -join ' ')».") }
    $odTree = Get-HTModuleInstance -Key 'm365.odtree'
    if ([string]$odTree.Root.FindName('hdrTitle').Text -ne 'OneDrive structure') { $failures.Add("Język angielski: nagłówek modułu «$($odTree.Root.FindName('hdrTitle').Text)».") }
    if ((ConvertTo-HTLocalText 'Struktura OneDrive - wyników: 7') -ne 'OneDrive structure - results: 7') { $failures.Add('Język angielski: wzorzec «{0} - wyników: {1}».') }
    if (-not @(Get-HTPaletteItems -Query 'licenses').Count) { $failures.Add('Język angielski: paleta nie znajduje modułów po angielsku («licenses»).') }
    $enMissing = @(Get-HTMissingTranslations)
    Write-Host "Język angielski: zbudowano modułów: $enBuilt; wyświetlonych tekstów bez tłumaczenia: $($enMissing.Count)"
    foreach ($t in @($enMissing | Select-Object -First 400)) { Write-Host "  bez tłumaczenia: $t" }
}
catch { $failures.Add("Język angielski: $($_.Exception.Message)") }
finally { Initialize-HTLocalization -Language 'pl' | Out-Null }

try { $window.Close() } catch { Write-Verbose $_ }
Close-HTBackground
Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue

Write-Host "Zbudowano modułów: $built w przestrzeniach: $($HT_UI.Workspaces.Count); paleta: $($palette.Count) wyników."
if ($failures.Count) {
    foreach ($f in $failures) { Write-Host "BŁĄD: $f" }
    exit 1
}
Write-Host 'Test interfejsu: OK'
