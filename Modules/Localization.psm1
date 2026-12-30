# Język interfejsu: polski (teksty w kodzie programu) albo tłumaczenie ze słownika Lang/<język>.json.
# Słownik: «tekst polski» -> «tłumaczenie»; teksty z {0}, {1}… to wzorce dla tekstów z liczbami i nazwami
# (np. «Zaznaczono: {0}.»). Brak tłumaczenia - tekst polski (lista brakujących do uzupełnienia słownika).
# Teksty są tłumaczone przy wyświetlaniu (okna, moduły, menu, powiadomienia) - kod i dane programu zostają po polsku.

$script:Language = 'pl'
$script:LanguageDirectory = Join-Path (Split-Path -Parent $PSScriptRoot) 'Lang'
$script:Exact = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::Ordinal)
$script:Patterns = New-Object System.Collections.Generic.List[object]
$script:Cache = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::Ordinal)
$script:Missing = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
# Teksty już przetłumaczone (wartości słownika) - przy ponownym przejściu drzewa kontrolek zostają bez zmian
$script:Translated = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
# Teksty pisane wielkimi literami (nagłówki): WIELKI TEKST POLSKI -> WIELKIE TŁUMACZENIE
$script:Upper = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::Ordinal)

function Get-HTLanguages {
    # Dostępne języki: polski i słowniki z folderu Lang (pole «name» w pliku)
    $list = New-Object System.Collections.Generic.List[object]
    $list.Add([PSCustomObject]@{ Code = 'pl'; Name = 'Polski' })
    if (Test-Path -LiteralPath $script:LanguageDirectory) {
        foreach ($f in @(Get-ChildItem -LiteralPath $script:LanguageDirectory -Filter '*.json' -File | Sort-Object Name)) {
            $code = $f.BaseName.ToLowerInvariant()
            if ($code -notmatch '^[a-z]{2}(-[a-z]{2})?$' -or $code -eq 'pl') { continue }
            $name = $code
            try { $name = (Read-HTTranslationFile -Path $f.FullName).Name } catch { Write-Verbose "Słownik $($f.Name): $_" }
            $list.Add([PSCustomObject]@{ Code = $code; Name = $(if ($name) { $name } else { $code }) })
        }
    }
    return $list.ToArray()
}

function Get-HTLanguage { return $script:Language }

function Read-HTTranslationFile {
    <#
        Plik słownika ({ "language", "name", "texts": { "polski": "tłumaczenie" } }) z rozróżnianiem wielkości liter
        (System.Text.Json - ConvertFrom-Json scala klucze różniące się tylko wielkością liter). Teksty: wszystkie, także puste.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $doc = [System.Text.Json.JsonDocument]::Parse([System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8))
    try {
        $root = $doc.RootElement
        $texts = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::Ordinal)
        $value = [System.Text.Json.JsonElement]::new()
        if ($root.TryGetProperty('texts', [ref]$value)) { foreach ($p in $value.EnumerateObject()) { $texts[$p.Name] = [string]$p.Value.GetString() } }
        $get = { param([string]$n) $v = [System.Text.Json.JsonElement]::new(); if ($root.TryGetProperty($n, [ref]$v)) { [string]$v.GetString() } else { '' } }
        return [PSCustomObject]@{ Language = (& $get 'language'); Name = (& $get 'name'); Texts = $texts }
    }
    finally { $doc.Dispose() }
}

function Import-HTTranslationDictionary {
    # Przetłumaczone teksty słownika (puste tłumaczenia pominięte) - polski tekst -> tłumaczenie, z rozróżnianiem wielkości liter
    param([Parameter(Mandatory)][string]$Path)
    $all = (Read-HTTranslationFile -Path $Path).Texts
    $texts = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::Ordinal)
    # GetEnumerator zamiast .Keys - klucz «Keys» albo «Values» w słowniku przesłoniłby właściwość
    foreach ($pair in $all.GetEnumerator()) { if ($pair.Value) { $texts[$pair.Key] = $pair.Value } }
    return $texts
}

function ConvertTo-HTTranslationPattern {
    # Wzorzec «Zaznaczono: {0} z {1}.» -> wyrażenie regularne z grupami w kolejności numerów
    param([Parameter(Mandatory)][string]$Key)
    $parts = [regex]::Split($Key, '(\{\d\})')
    $regex = New-Object System.Text.StringBuilder
    [void]$regex.Append('^')
    $order = New-Object System.Collections.Generic.List[int]
    foreach ($p in $parts) {
        if ($p -match '^\{(\d)\}$') { [void]$regex.Append('(.+?)'); $order.Add([int]$Matches[1]) }
        elseif ($p) { [void]$regex.Append([regex]::Escape($p)) }
    }
    [void]$regex.Append('$')
    $prefix = $parts[0]
    return [PSCustomObject]@{ Regex = [regex]::new($regex.ToString(), [System.Text.RegularExpressions.RegexOptions]::Singleline -bor [System.Text.RegularExpressions.RegexOptions]::CultureInvariant); Order = $order.ToArray(); Prefix = $prefix; Length = $Key.Length }
}

function Initialize-HTLocalization {
    <#
        Język interfejsu na tę sesję: «pl» (bez tłumaczenia) albo kod słownika z folderu Lang (np. «en»).
        Nieznany język albo błąd słownika - polski z wpisem ostrzeżenia.
    #>
    [CmdletBinding()]
    param([string]$Language = 'pl', [string]$Directory = '')
    if ($Directory) { $script:LanguageDirectory = $Directory }
    $script:Exact.Clear(); $script:Patterns.Clear(); $script:Cache.Clear(); $script:Missing.Clear(); $script:Translated.Clear(); $script:Upper.Clear()
    $code = ([string]$Language).Trim().ToLowerInvariant()
    $script:Language = 'pl'
    if (-not $code -or $code -eq 'pl') { return 'pl' }
    $path = Join-Path $script:LanguageDirectory "$code.json"
    if (-not (Test-Path -LiteralPath $path)) { Write-Warning "Brak słownika języka «$code» ($path) - interfejs po polsku."; return 'pl' }
    try { $texts = Import-HTTranslationDictionary -Path $path }
    catch { Write-Warning "Słownik języka «$code»: $($_.Exception.Message) - interfejs po polsku."; return 'pl' }
    foreach ($pair in $texts.GetEnumerator()) {
        $k = [string]$pair.Key
        $v = [string]$pair.Value
        if ($v -notmatch '\{\d\}') {
            [void]$script:Translated.Add($v.Trim())
            [void]$script:Translated.Add($v.Trim().ToUpperInvariant())
            $script:Upper[$k.ToUpperInvariant()] = $v.ToUpperInvariant()
        }
        if ($k -match '\{\d\}') { $p = ConvertTo-HTTranslationPattern -Key $k; $p | Add-Member -NotePropertyName Template -NotePropertyValue $v; $script:Patterns.Add($p) }
        else { $script:Exact[$k] = $v }
    }
    # Najpierw dłuższe wzorce (bardziej szczegółowe), potem krótsze
    $sorted = @($script:Patterns | Sort-Object -Property Length -Descending)
    $script:Patterns.Clear()
    foreach ($p in $sorted) { $script:Patterns.Add($p) }
    $script:Language = $code
    return $code
}

function Get-HTExactText {
    # Tłumaczenie dokładne (z zachowaniem spacji na początku i końcu, także tekst bez «…» / z «…» i WIELKIMI literami) albo $null
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if (-not $Text) { return $null }
    $value = $null
    if ($script:Exact.TryGetValue($Text, [ref]$value)) { return $value }
    $trim = $Text.Trim()
    if (-not $trim) { return $null }
    if ($trim -ne $Text -and $script:Exact.TryGetValue($trim, [ref]$value)) { return $Text.Replace($trim, $value) }
    # Nazwa przycisku w podpowiedzi bywa bez «…» (Edytuj…  ->  «Edytuj - na wierszach…»)
    if ($trim.EndsWith('…')) { if ($script:Exact.TryGetValue($trim.Substring(0, $trim.Length - 1), [ref]$value)) { return $Text.Replace($trim, $value + '…') } }
    elseif ($script:Exact.TryGetValue($trim + '…', [ref]$value) -and $value.EndsWith('…')) { return $Text.Replace($trim, $value.Substring(0, $value.Length - 1)) }
    # Etykieta pola z dwukropkiem («Konto:») - tłumaczenie tekstu bez dwukropka
    if ($trim.Length -gt 1 -and $trim.EndsWith(':') -and $script:Exact.TryGetValue($trim.Substring(0, $trim.Length - 1).TrimEnd(), [ref]$value)) { return $Text.Replace($trim, $value.TrimEnd(':') + ':') }
    if ($trim -ceq $trim.ToUpperInvariant() -and $script:Upper.TryGetValue($trim, [ref]$value)) { return $Text.Replace($trim, $value) }
    return $null
}

function Test-HTNeutralText {
    # Fragment bez słów do tłumaczenia (liczby, daty, adresy, identyfikatory) - wstawiony bez zmian
    param([AllowNull()][AllowEmptyString()][string]$Text)
    $t = ([string]$Text).Trim()
    return (-not $t -or $t -notmatch '\p{L}{2}' -or $t -match '^[\w.+-]+@[\w.-]+$' -or $t -match '^[\w.-]+\\[\w.$-]+$' -or $t -match '^(https?://|[A-Za-z]:\\|\\\\)')
}

function ConvertTo-HTLocalText {
    <#
        Tekst w języku interfejsu: tłumaczenie dokładne, wzorzec z {0} (wstawione fragmenty też tłumaczone - dokładnie
        albo kolejnym wzorcem; z kilku pasujących wzorców wygrywa ten, który tłumaczy cały tekst), a tekst wielowierszowy
        - linia po linii. Brak tłumaczenia - tekst bez zmian (lista brakujących).
    #>
    param([AllowNull()][AllowEmptyString()][string]$Text, [int]$Depth = 0)
    if ($script:Language -eq 'pl' -or [string]::IsNullOrWhiteSpace($Text)) { return $Text }
    $cached = $null
    if ($Depth -eq 0 -and $script:Cache.TryGetValue($Text, [ref]$cached)) { return $cached }
    # Bez słów (liczby, znaki) albo tekst już przetłumaczony - bez zmian (i bez wpisu na listę brakujących)
    if ($Depth -eq 0 -and ((Test-HTNeutralText $Text) -or ($script:Translated.Contains($Text.Trim()) -and -not $script:Exact.ContainsKey($Text.Trim())))) { return $Text }
    $result = Get-HTExactText $Text
    $complete = $null -ne $result
    if (-not $complete -and $Depth -lt 3) {
        $trim = $Text.Trim()
        $partial = $null
        foreach ($p in $script:Patterns) {
            if ($p.Prefix -and -not $trim.StartsWith($p.Prefix, [System.StringComparison]::Ordinal)) { continue }
            $m = $p.Regex.Match($trim)
            if (-not $m.Success) { continue }
            $out = [string]$p.Template
            $all = $true
            for ($g = 0; $g -lt $p.Order.Count; $g++) {
                $part = $m.Groups[$g + 1].Value
                $translated = $part
                if (-not (Test-HTNeutralText $part)) {
                    $translated = ConvertTo-HTLocalText -Text $part -Depth ($Depth + 1)
                    if ($translated -ceq $part -and -not $script:Translated.Contains($part.Trim())) { $all = $false }
                }
                $out = $out.Replace("{$($p.Order[$g])}", $translated)
            }
            $candidate = $Text.Replace($trim, $out)
            if ($all) { $result = $candidate; $complete = $true; break }
            if ($null -eq $partial) { $partial = $candidate }
        }
        if (-not $complete -and $null -ne $partial) { $result = $partial }
    }
    if ($null -eq $result -and $Text.Contains("`n")) {
        $lines = $Text -split "`r?`n"
        $any = $false
        $converted = foreach ($line in $lines) {
            if ([string]::IsNullOrWhiteSpace($line)) { $line; continue }
            $t = ConvertTo-HTLocalText -Text $line -Depth $Depth
            if ($t -ne $line) { $any = $true }
            $t
        }
        if ($any) { $result = (@($converted) -join "`n") }
    }
    if ($null -eq $result) {
        if ($Depth -eq 0) { [void]$script:Missing.Add($Text.Trim()) }
        $result = $Text
    }
    if ($Depth -eq 0) {
        $script:Cache[$Text] = $result
        # Wynik tłumaczenia - przy kolejnym przejściu drzewa kontrolek bez zmian
        if ($result -cne $Text) { [void]$script:Translated.Add($result.Trim()); $script:Cache[$result] = $result }
    }
    return $result
}

function Get-HTMissingTranslations {
    # Teksty wyświetlone w tej sesji bez tłumaczenia (do uzupełnienia słownika)
    return @($script:Missing | Sort-Object)
}

function Convert-HTElementTexts {
    <#
        Tłumaczenie tekstów drzewa kontrolek (okno, moduł, panel): TextBlock (także fragmenty Run), zawartość
        i nagłówki tekstowe, podpowiedzi, tytuł okna, podpowiedź pola tekstowego (Tag). Bez danych: wnętrza list,
        tabel, drzew i rozwijanych list (wartości) oraz tekstu wpisanego w polach nie są tłumaczone.
    #>
    param([AllowNull()][object]$Element)
    if ($script:Language -eq 'pl' -or $null -eq $Element) { return }
    $skip = @([System.Windows.Controls.DataGrid], [System.Windows.Controls.TreeView], [System.Windows.Controls.ListBox], [System.Windows.Controls.ComboBox],
        [System.Windows.Controls.TextBox], [System.Windows.Controls.PasswordBox], [System.Windows.Controls.RichTextBox])
    $seen = New-Object 'System.Collections.Generic.HashSet[object]' ([System.Collections.Generic.ReferenceEqualityComparer]::Instance)
    $stack = New-Object System.Collections.Stack
    $stack.Push($Element)
    while ($stack.Count) {
        $node = $stack.Pop()
        if ($null -eq $node -or -not $seen.Add($node)) { continue }
        if ($node -is [System.Windows.FrameworkElement] -and $node.ToolTip -is [string]) { $node.ToolTip = ConvertTo-HTLocalText $node.ToolTip }
        elseif ($node -is [System.Windows.FrameworkElement] -and $node.ToolTip -is [System.Windows.DependencyObject]) { $stack.Push($node.ToolTip) }
        if ($node -is [System.Windows.Window] -and $node.Title) { $node.Title = ConvertTo-HTLocalText $node.Title }
        if ($node -is [System.Windows.Controls.TextBox]) { if ($node.Tag -is [string]) { $node.Tag = ConvertTo-HTLocalText $node.Tag }; continue }
        if ($node -is [System.Windows.Controls.TextBlock]) {
            $runs = @($node.Inlines | Where-Object { $_ -is [System.Windows.Documents.Run] })
            if ($node.Inlines.Count -gt 1 -or ($node.Inlines.Count -eq 1 -and -not $runs.Count)) {
                $all = New-Object System.Collections.Stack
                foreach ($i in $node.Inlines) { $all.Push($i) }
                while ($all.Count) {
                    $i = $all.Pop()
                    if ($i -is [System.Windows.Documents.Run]) { $i.Text = ConvertTo-HTLocalText $i.Text }
                    elseif ($i -is [System.Windows.Documents.Span]) { foreach ($c in $i.Inlines) { $all.Push($c) } }
                }
            }
            elseif ($node.Text) { $node.Text = ConvertTo-HTLocalText $node.Text }
            continue
        }
        if ($node -is [System.Windows.Controls.ContentControl] -and $node.Content -is [string]) { $node.Content = ConvertTo-HTLocalText $node.Content }
        if ($node -is [System.Windows.Controls.HeaderedContentControl] -and $node.Header -is [string]) { $node.Header = ConvertTo-HTLocalText $node.Header }
        if ($node -is [System.Windows.Controls.HeaderedItemsControl] -and $node.Header -is [string]) { $node.Header = ConvertTo-HTLocalText $node.Header }
        $isData = $false
        foreach ($t in $skip) { if ($node -is $t) { $isData = $true; break } }
        if ($isData -or $node -isnot [System.Windows.DependencyObject]) { continue }
        foreach ($child in [System.Windows.LogicalTreeHelper]::GetChildren($node)) { if ($child -is [System.Windows.DependencyObject]) { $stack.Push($child) } }
    }
}
