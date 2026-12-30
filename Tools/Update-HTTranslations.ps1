<#
    Teksty interfejsu do słownika tłumaczeń: przegląda kod programu (GUI, Modules, HelpdeskTools.ps1) i dopisuje
    do Lang/<język>.json brakujące teksty z pustym tłumaczeniem (istniejące tłumaczenia zostają). Teksty z
    $zmiennymi stają się wzorcami z {0}, {1}… Na końcu - liczba tekstów, przetłumaczonych i pokrycie.

    Brane są teksty:
      - parametrów -Text, -Title, -Description, -Label, -ToolTip, -Placeholder, -Hint, -Subtitle, -OkText, -CancelText,
        -ConfirmText, -Message, -Prompt, -EmptyText, -DaysLabel, -Category, -Name (Invoke-HTQuery, Invoke-HTTargetAction…),
      - pierwszego argumentu Show-HTToast, Show-HTWarning, Show-HTError, Show-HTMessage, Set-HTStatus,
      - kluczy Label, Hint, Text, Description, Title, ToolTip, Placeholder, Prompt, OkText w hashtablach,
      - przypisań .Text, .ToolTip, .Content, .Header, .Title, .Tag (pole tekstowe),
      - atrybutów XAML Text, Content, ToolTip, Title, Header, Tag,
      - kategorii przestrzeni (-Categories).
    Użycie: pwsh -File Tools/Update-HTTranslations.ps1 [-Language en] [-Report]  (-Report - bez zapisu, lista brakujących)
#>
param([string]$Language = 'en', [switch]$Report, [string]$Root = (Split-Path -Parent $PSScriptRoot))

$ErrorActionPreference = 'Stop'
$paramNames = @('Text', 'Title', 'Description', 'Label', 'ToolTip', 'Placeholder', 'Hint', 'Subtitle', 'OkText', 'CancelText', 'ConfirmText', 'Message', 'Prompt', 'EmptyText', 'DaysLabel', 'Category', 'Confirm', 'Feature', 'Items', 'Options')
$nameCommands = @('Invoke-HTQuery', 'Invoke-HTTargetQuery', 'Invoke-HTTargetAction', 'Invoke-HTRowAction', 'Confirm-HTChange')
$firstArgCommands = @('Show-HTToast', 'Show-HTWarning', 'Show-HTError', 'Show-HTMessage', 'Set-HTStatus', 'Show-HTConfirm', 'ConvertTo-HTLocalText', 'New-HTDialogText')
$hashKeys = @('Label', 'Hint', 'Text', 'Description', 'Title', 'ToolTip', 'Placeholder', 'Prompt', 'OkText', 'Tip')
# Dziennik, historia operacji i autotest - dane (zostają po polsku), nie etykiety interfejsu
$skipCommands = @('Write-Log', 'Write-HTDebug', 'Write-Verbose', 'Write-Warning', 'Write-Host', 'Register-HTSelfTest', 'Invoke-HTSelfTestStep', 'Add-HTSelfTestCleanup', 'Add-HTOperationRecord', 'Register-HTUndo', 'Assert-HTSelfTest', 'Skip-HTSelfTest')
$assignProps = @('Text', 'ToolTip', 'Content', 'Header', 'Title', 'Tag', 'ResultHint', 'EmptyText')
$texts = New-Object 'System.Collections.Generic.SortedSet[string]' ([System.StringComparer]::Ordinal)

function Add-HTCandidate {
    param([string]$Value)
    if (-not $Value) { return }
    $v = $Value.Trim()
    if ($v.Length -lt 2 -or $v -notmatch '\p{L}{2}' -or $v -in 'Keys', 'Values', 'Count') { return }
    if ($v -match '^[\w.-]+$' -and $v -cnotmatch '[ąćęłńóśźżĄĆĘŁŃÓŚŹŻ]' -and $v -notmatch '^[A-ZĄĆĘŁŃÓŚŹŻ][a-ząćęłńóśźż]+$') { return }   # identyfikatory (klucze, nazwy poleceń)
    if ($v -match '^(https?://|[A-Z]:\\|\$|E[0-9A-F]{3}$)') { return }
    [void]$script:texts.Add($v)
}

function Add-HTColumnCandidate {
    # Nazwa kolumny po polsku (nie wewnętrzna __…, nie identyfikator angielski bez polskich znaków i spacji)
    param([string]$Name)
    if (-not $Name -or $Name.StartsWith('__') -or $Name.Length -lt 2) { return }
    $polishWords = 'Nazwa|Typ|Stan|Konto|Licencje|Grupa|Grupy|Opis|Adres|Uwagi|Pliki|Poziom|Data|Wersja|Rola|Role|Kraj|Miasto|Firma|Biuro|Dział|Obiekt|Szczegóły|Członek|Członkowie|Właściciel|Właściciele|Utworzono|Zmieniono|Zmodyfikowano|Logowanie|Skrzynka|Kategoria|Wartość|Ustawienie|Rodzaj|Element|Sekcja|Usługa|Klucz|Plik|Folder|Ścieżka|Rozmiar|Elementy|Podfoldery|Kolumna|Moduł|Przestrzeń|Wynik|Sprawdzenie|Zalecenie|Polecenie|Domena|Rekord|Wymagane|Zaproszenie|Gość|Gości|Godzina|Komunikat|Poziomy|Stanowisko|Urządzenie|System|Właściwość|Aplikacja|Uprawnienia|Uprawnienie|Dostęp|Zasada|Warunki|Kontrola|Wydawca|Ważny|Wygasa|Termin|Notatka|Kroki|Postęp|Odbiorca|Nadawca|Temat|Kierunek|Źródło|Cel|Tryb'
    if ($Name -cnotmatch '[ąćęłńóśźżĄĆĘŁŃÓŚŹŻ ]' -and $Name -notmatch "^($polishWords)$") { return }
    if ($Name -match '[\$@{}]') { return }
    [void]$script:texts.Add($Name)
}

function Get-HTStringTemplate {
    # Tekst stały albo wzorzec z {0}… dla tekstu z $zmiennymi; $null - inne wyrażenie
    param($Ast)
    if ($Ast -is [System.Management.Automation.Language.StringConstantExpressionAst]) { return $Ast.Value }
    if ($Ast -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) {
        $raw = $Ast.Extent.Text
        if ($raw.Length -lt 2) { return $null }
        $body = $raw.Substring(1, $raw.Length - 2)
        $offset = $Ast.Extent.StartOffset + 1
        $sb = New-Object System.Text.StringBuilder
        $pos = 0
        $n = 0
        foreach ($e in @($Ast.NestedExpressions | Sort-Object { $_.Extent.StartOffset })) {
            $start = $e.Extent.StartOffset - $offset
            if ($start -lt $pos) { continue }
            [void]$sb.Append($body.Substring($pos, $start - $pos))
            [void]$sb.Append("{$n}")
            $n++
            $pos = $start + $e.Extent.Text.Length
        }
        [void]$sb.Append($body.Substring($pos))
        if ($n -gt 9) { return $null }
        # Sekwencje `n, `t, `" - jak w tekście wyświetlanym
        return ($sb.ToString() -replace '`n', "`n" -replace '`r', '' -replace '`t', "`t" -replace '`"', '"' -replace '``', '`')
    }
    return $null
}

function Add-HTXamlTexts {
    param([string]$Xaml)
    foreach ($m in [regex]::Matches($Xaml, '\b(Text|Content|ToolTip|Title|Header|Tag)="([^"{][^"]*)"')) { Add-HTCandidate ([System.Net.WebUtility]::HtmlDecode($m.Groups[2].Value)) }
}

$files = @(Get-ChildItem -Path (Join-Path $Root 'GUI'), (Join-Path $Root 'Modules') -Recurse -Include *.ps1, *.psm1 -File) + @(Get-Item (Join-Path $Root 'HelpdeskTools.ps1'))
foreach ($f in $files) {
    if ($f.Name -in 'Localization.psm1', 'TenantSelfTest.psm1') { continue }
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
    foreach ($cmd in $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.CommandAst] }, $true)) {
        $name = $cmd.GetCommandName()
        if ($skipCommands -contains $name) { continue }
        $els = $cmd.CommandElements
        for ($i = 1; $i -lt $els.Count; $i++) {
            $el = $els[$i]
            if ($el -is [System.Management.Automation.Language.CommandParameterAst]) {
                $arg = if ($el.Argument) { $el.Argument } elseif ($i + 1 -lt $els.Count) { $els[$i + 1] } else { $null }
                $take = $paramNames -contains $el.ParameterName -or ($el.ParameterName -eq 'Name' -and $nameCommands -contains $name) -or ($el.ParameterName -in 'Categories', 'Items', 'Options')
                if (-not $take -or -not $arg) { continue }
                if ($arg -is [System.Management.Automation.Language.ArrayExpressionAst] -or $arg -is [System.Management.Automation.Language.ArrayLiteralAst]) {
                    foreach ($s in $arg.FindAll({ param($x) $x -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true)) { Add-HTCandidate $s.Value }
                    continue
                }
                Add-HTCandidate (Get-HTStringTemplate $arg)
            }
            elseif ($i -eq 1 -and $firstArgCommands -contains $name) { Add-HTCandidate (Get-HTStringTemplate $el) }
        }
    }
    foreach ($h in $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.HashtableAst] }, $true)) {
        foreach ($pair in $h.KeyValuePairs) {
            $key = if ($pair.Item1 -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $pair.Item1.Value } else { '' }
            if ($hashKeys -notcontains $key) { continue }
            $value = $pair.Item2
            if ($value -is [System.Management.Automation.Language.PipelineAst] -and $value.PipelineElements.Count -eq 1) {
                $expr = $value.PipelineElements[0]
                if ($expr -is [System.Management.Automation.Language.CommandExpressionAst]) { Add-HTCandidate (Get-HTStringTemplate $expr.Expression) }
            }
        }
    }
    foreach ($a in $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true)) {
        # Opisy modułów w zmiennych ($script:NewSiteDescription = '…')
        if ($a.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and $a.Left.VariablePath.UserPath -match 'Description$' -and $a.Right -is [System.Management.Automation.Language.CommandExpressionAst]) { Add-HTCandidate (Get-HTStringTemplate $a.Right.Expression) }
        if ($a.Left -isnot [System.Management.Automation.Language.MemberExpressionAst]) { continue }
        $member = [string]$a.Left.Member.Extent.Text
        if ($assignProps -notcontains $member) { continue }
        $right = $a.Right
        if ($right -is [System.Management.Automation.Language.CommandExpressionAst]) { Add-HTCandidate (Get-HTStringTemplate $right.Expression) }
    }
    foreach ($s in $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $x.Value -match '<\w' -and $x.Value -match 'xmlns|<StackPanel|<Grid|<DockPanel|<Border|<TextBlock' }, $true)) { Add-HTXamlTexts $s.Value }
    # Nazwy kolumn tabel wyników: klucze wierszy [PSCustomObject] / [ordered] i przypisania $row.Kolumna / $row['Kolumna']
    foreach ($h in $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.HashtableAst] -and $x.Parent -is [System.Management.Automation.Language.ConvertExpressionAst] -and $x.Parent.Type.TypeName.Name -match '^(PSCustomObject|ordered)$' }, $true)) {
        foreach ($pair in $h.KeyValuePairs) { if ($pair.Item1 -is [System.Management.Automation.Language.StringConstantExpressionAst]) { Add-HTColumnCandidate $pair.Item1.Value } }
    }
    foreach ($a in $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true)) {
        $left = $a.Left
        if ($left -is [System.Management.Automation.Language.MemberExpressionAst] -and $left.Expression.Extent.Text -match '^\$(row|r|warn|item|result)$' -and $left.Member -is [System.Management.Automation.Language.StringConstantExpressionAst]) { Add-HTColumnCandidate $left.Member.Value }
        if ($left -is [System.Management.Automation.Language.IndexExpressionAst] -and $left.Target.Extent.Text -match '^\$(row|r|item|result)$' -and $left.Index -is [System.Management.Automation.Language.StringConstantExpressionAst]) { Add-HTColumnCandidate $left.Index.Value }
    }
}

$path = Join-Path $Root "Lang/$Language.json"
$existing = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::Ordinal)
$meta = @{ language = $Language; name = $(if ($Language -eq 'en') { 'English' } else { $Language }) }
if (Test-Path -LiteralPath $path) {
    # Odczyt z rozróżnianiem wielkości liter (teksty różniące się tylko wielkością liter to osobne wpisy)
    Import-Module (Join-Path $Root 'Modules/Localization.psm1') -Force -DisableNameChecking
    $data = Read-HTTranslationFile -Path $path
    if ($data.Language) { $meta.language = $data.Language }
    if ($data.Name) { $meta.name = $data.Name }
    foreach ($pair in $data.Texts.GetEnumerator()) { $existing[$pair.Key] = [string]$pair.Value }
}
$merged = New-Object 'System.Collections.Generic.SortedDictionary[string,string]' ([System.StringComparer]::Ordinal)
# GetEnumerator zamiast .Keys / .Values - klucz «Keys» albo «Values» przesłoniłby właściwość słownika
foreach ($pair in $existing.GetEnumerator()) { $merged[$pair.Key] = $pair.Value }
$added = 0
foreach ($t in $texts) { if (-not $merged.ContainsKey($t)) { $merged[$t] = ''; $added++ } }
$translated = @($merged.GetEnumerator() | Where-Object { $_.Value }).Count
$total = $merged.get_Count()
Write-Host ("Tekstów w kodzie: {0}, w słowniku: {1} (nowych: {2}), przetłumaczonych: {3} ({4:N0}%)" -f $texts.Count, $total, $added, $translated, $(if ($total) { 100 * $translated / $total } else { 0 }))
if ($Report) { $merged.GetEnumerator() | Where-Object { -not $_.Value } | ForEach-Object { $_.Key }; return }
# Zapis przez Utf8JsonWriter (ConvertTo-Json gubi klucze różniące się tylko wielkością liter)
$options = [System.Text.Json.JsonWriterOptions]@{ Indented = $true; Encoder = [System.Text.Encodings.Web.JavaScriptEncoder]::UnsafeRelaxedJsonEscaping }
$stream = [System.IO.MemoryStream]::new()
$writer = [System.Text.Json.Utf8JsonWriter]::new($stream, $options)
$writer.WriteStartObject()
$writer.WriteString('language', [string]$meta.language)
$writer.WriteString('name', [string]$meta.name)
$writer.WriteStartObject('texts')
foreach ($pair in $merged.GetEnumerator()) { $writer.WriteString([string]$pair.Key, [string]$pair.Value) }
$writer.WriteEndObject()
$writer.WriteEndObject()
$writer.Flush()
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
[System.IO.File]::WriteAllText($path, [System.Text.Encoding]::UTF8.GetString($stream.ToArray()) + "`n", (New-Object System.Text.UTF8Encoding($false)))
$writer.Dispose()
Write-Host "Zapisano: $path"
