BeforeAll {
    . (Join-Path $PSScriptRoot "TestHelpers.ps1")
    Import-HTTestModule -Name "Localization"
    $script:LangDir = Join-Path $TestDrive 'Lang'
    New-Item -ItemType Directory -Force -Path $script:LangDir | Out-Null
    $dictionary = [ordered]@{
        language = 'en'; name = 'English'
        texts    = [ordered]@{
            'Zgłoś problem'              = 'Report a problem'
            'Raport:'                    = 'Report:'
            'Skrzynki'                   = 'Mailboxes'
            'Zaznaczono: {0}.'           = 'Selected: {0}.'
            '{0} - wyników: {1}'         = '{0} - results: {1}'
            'Użycie - {0}'               = 'Usage - {0}'
            'Kopiuj {1} do {0}'          = 'Copy {1} to {0}'
            'Pusty wpis'                 = ''
        }
    }
    [System.IO.File]::WriteAllText((Join-Path $script:LangDir 'en.json'), ($dictionary | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
}

AfterAll { Initialize-HTLocalization -Language 'pl' | Out-Null }

Describe "Język interfejsu: tłumaczenie tekstów" {
    BeforeEach { Initialize-HTLocalization -Language 'en' -Directory $script:LangDir | Out-Null }

    It "po polsku teksty bez zmian, nieznany język - polski" {
        Initialize-HTLocalization -Language 'pl' -Directory $script:LangDir | Should -Be 'pl'
        ConvertTo-HTLocalText 'Zgłoś problem' | Should -Be 'Zgłoś problem'
        Initialize-HTLocalization -Language 'de' -Directory $script:LangDir -WarningAction SilentlyContinue | Should -Be 'pl'
        Get-HTLanguage | Should -Be 'pl'
    }

    It "tłumaczy dokładnie, z zachowaniem spacji, a bez tłumaczenia zostawia tekst i zapisuje go jako brakujący" {
        Get-HTLanguage | Should -Be 'en'
        ConvertTo-HTLocalText 'Zgłoś problem' | Should -Be 'Report a problem'
        ConvertTo-HTLocalText '  Raport:  ' | Should -Be '  Report:  '
        ConvertTo-HTLocalText 'Pusty wpis' | Should -Be 'Pusty wpis'
        ConvertTo-HTLocalText 'Coś nowego' | Should -Be 'Coś nowego'
        Get-HTMissingTranslations | Should -Contain 'Coś nowego'
        ConvertTo-HTLocalText '' | Should -Be ''
    }

    It "wzorce z {0}: wartości wstawione, tłumaczone dokładnie albo kolejnym wzorcem, kolejność numerów z tłumaczenia" {
        ConvertTo-HTLocalText 'Zaznaczono: 5.' | Should -Be 'Selected: 5.'
        ConvertTo-HTLocalText 'Skrzynki - wyników: 42' | Should -Be 'Mailboxes - results: 42'
        ConvertTo-HTLocalText 'Użycie - Skrzynki - wyników: 3' | Should -Be 'Usage - Mailboxes - results: 3'
        ConvertTo-HTLocalText 'Kopiuj plik.txt do Archiwum' | Should -Be 'Copy plik.txt to Archiwum'
    }

    It "tekst wielowierszowy tłumaczy linia po linii" {
        ConvertTo-HTLocalText "Zgłoś problem`nZaznaczono: 2." | Should -Be "Report a problem`nSelected: 2."
    }

    It "etykieta z dwukropkiem tłumaczona jak tekst bez niego" {
        ConvertTo-HTLocalText 'Skrzynki:' | Should -Be 'Mailboxes:'
        ConvertTo-HTLocalText 'Raport:' | Should -Be 'Report:'
        ConvertTo-HTLocalText 'Nieznane:' | Should -Be 'Nieznane:'
    }

    It "lista języków: polski i słowniki z folderu" {
        $langs = @(Get-HTLanguages)
        $langs[0].Code | Should -Be 'pl'
        @($langs | ForEach-Object { $_.Code }) | Should -Contain 'en'
        ($langs | Where-Object { $_.Code -eq 'en' }).Name | Should -Be 'English'
    }
}

Describe "Słownik Lang/en.json" {
    BeforeAll {
        $script:Path = Join-Path (Split-Path -Parent $PSScriptRoot) 'Lang/en.json'
        $script:Texts = (Get-Content -LiteralPath $script:Path -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable).texts
    }

    It "jest poprawnym plikiem JSON z językiem i nazwą" {
        $data = Get-Content -LiteralPath $script:Path -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
        $data.language | Should -Be 'en'
        $data.name | Should -Be 'English'
        $script:Texts.Count | Should -BeGreaterThan 3000
    }

    It "tłumaczenia mają te same znaczniki {0}, {1}… co tekst polski" {
        $bad = foreach ($k in $script:Texts.Keys) {
            $v = [string]$script:Texts[$k]
            if (-not $v) { continue }
            $a = @([regex]::Matches($k, '\{\d\}') | ForEach-Object { $_.Value } | Sort-Object)
            $b = @([regex]::Matches($v, '\{\d\}') | ForEach-Object { $_.Value } | Sort-Object)
            if (($a -join ',') -ne ($b -join ',')) { "$k => $v" }
        }
        @($bad) | Should -BeNullOrEmpty
    }

    It "przetłumaczone są co najmniej 95% tekstów" {
        $translated = @($script:Texts.Values | Where-Object { $_ }).Count
        ($translated / $script:Texts.Count) | Should -BeGreaterThan 0.95
    }

    It "nawigacja jest przetłumaczona: przestrzenie i tytuły wszystkich modułów" {
        $root = Split-Path -Parent $PSScriptRoot
        $missing = foreach ($f in @(Get-ChildItem -Path (Join-Path $root 'GUI/Workspaces') -Filter *.ps1)) {
            foreach ($m in [regex]::Matches((Get-Content -LiteralPath $f.FullName -Raw), "Register-HT(?:Module|Workspace|M365Report)\b[^\r\n]*?-Title '([^']+)'")) {
                $t = $m.Groups[1].Value
                if (-not $script:Texts[$t]) { "$($f.Name): $t" }
            }
        }
        @($missing) | Should -BeNullOrEmpty
    }
}
