BeforeAll {
    . (Join-Path $PSScriptRoot "TestHelpers.ps1")
    Import-HTTestModule -Name "Utils", "Excel"
    Initialize-HTTestEnvironment -Root $TestDrive
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    function Read-HTTestZipEntry([string]$Path, [string]$Entry) {
        $zip = [System.IO.Compression.ZipFile]::OpenRead($Path)
        try {
            $e = $zip.GetEntry($Entry)
            if (-not $e) { return $null }
            $reader = New-Object System.IO.StreamReader($e.Open())
            try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
        }
        finally { $zip.Dispose() }
    }
}

Describe "Get-HTXlsxColumnName" {
    It "zamienia numer kolumny <N> na <Expected>" -TestCases @(
        @{ N = 1; Expected = "A" }
        @{ N = 26; Expected = "Z" }
        @{ N = 28; Expected = "AB" }
        @{ N = 703; Expected = "AAA" }
    ) {
        param($N, $Expected)
        Get-HTXlsxColumnName $N | Should -Be $Expected
    }
}

Describe "Export-HTXlsx" {
    It "zapisuje skoroszyt z nagłówkiem, wartościami, filtrem i arkuszem informacji" {
        $path = Join-Path $TestDrive "test.xlsx"
        $rows = @(
            [ordered]@{ Nazwa = "Jan <Kowalski> & syn"; Liczba = 42; Aktywne = $true; __flag = "crit" }
            [ordered]@{ Nazwa = "Anna"; Liczba = 3.5; Aktywne = $false; __flag = "" }
        )
        Export-HTXlsx -Path $path -Columns @("Nazwa", "Liczba", "Aktywne") -Rows $rows -SheetName "Raport: test/1" -Meta ([ordered]@{ Moduł = "Test" }) | Out-Null
        Test-Path $path | Should -BeTrue
        $sheet = Read-HTTestZipEntry $path "xl/worksheets/sheet1.xml"
        $sheet | Should -Match "Jan &lt;Kowalski&gt; &amp; syn"
        $sheet | Should -Match "<v>42</v>"
        $sheet | Should -Match 'autoFilter ref="A1:C3"'
        $sheet | Should -Match "Tak"
        $workbook = Read-HTTestZipEntry $path "xl/workbook.xml"
        $workbook | Should -Not -Match "Raport: test/1"
        $workbook | Should -Match "Informacje"
        Read-HTTestZipEntry $path "xl/worksheets/sheet2.xml" | Should -Match "Moduł"
    }
    It "zapisuje pusty raport z samym nagłówkiem" {
        $path = Join-Path $TestDrive "empty.xlsx"
        Export-HTXlsx -Path $path -Columns @("A") -Rows @() | Out-Null
        Read-HTTestZipEntry $path "xl/worksheets/sheet1.xml" | Should -Match "<sheetData>"
    }
}

Describe "Odczyt plików Excel (.xlsx)" {
    It "zapis i odczyt: nagłówki, polskie znaki, liczby bez wykładnika, puste komórki" {
        $path = Join-Path $TestDrive 'dane.xlsx'
        $rows = @(
            [ordered]@{ 'Imię' = 'Łukasz'; 'Nazwisko' = 'Żółć'; 'Telefon' = 48600123456; 'Limit' = 1.5; 'Uwagi' = '' }
            [ordered]@{ 'Imię' = 'Anna'; 'Nazwisko' = 'Nowak'; 'Telefon' = '+48 600 100 200'; 'Limit' = 10; 'Uwagi' = 'a;b "c"' }
        )
        [void](Export-HTXlsx -Path $path -Columns 'Imię', 'Nazwisko', 'Telefon', 'Limit', 'Uwagi' -Rows $rows -Meta @{ Moduł = 'Test' })
        $read = @(Import-HTXlsxFile -Path $path)
        $read.Count | Should -Be 2
        @($read[0].PSObject.Properties.Name) -join ',' | Should -Be 'Imię,Nazwisko,Telefon,Limit,Uwagi'
        $read[0].'Imię' | Should -Be 'Łukasz'
        $read[0].Nazwisko | Should -Be 'Żółć'
        $read[0].Telefon | Should -Be '48600123456'
        $read[0].Limit | Should -Be '1.5'
        $read[0].Uwagi | Should -Be ''
        $read[1].Telefon | Should -Be '+48 600 100 200'
        $read[1].Uwagi | Should -Be 'a;b "c"'
    }

    It "plik zapisany przez Excel: teksty wspólne, tekst w komórce, prawda/fałsz, data, puste kolumny i wiersze, kolumna bez nagłówka" {
        $path = Join-Path $TestDrive 'excel.xlsx'
        $parts = [ordered]@{
            '[Content_Types].xml'        = '<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="xml" ContentType="application/xml"/></Types>'
            'xl/workbook.xml'            = '<?xml version="1.0" encoding="UTF-8"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="Konta" sheetId="1" r:id="rId7"/></sheets></workbook>'
            'xl/_rels/workbook.xml.rels' = '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId7" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/arkusz.xml"/></Relationships>'
            'xl/sharedStrings.xml'       = '<?xml version="1.0" encoding="UTF-8"?><sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><si><t>Login</t></si><si><t>Data</t></si><si><r><t>Jan </t></r><r><t>Kowalski</t></r></si><si><t>Aktywne</t></si></sst>'
            'xl/styles.xml'              = '<?xml version="1.0" encoding="UTF-8"?><styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><numFmts><numFmt numFmtId="164" formatCode="dd\.mm\.yyyy"/></numFmts><cellXfs><xf numFmtId="0"/><xf numFmtId="164"/><xf numFmtId="14"/></cellXfs></styleSheet>'
            'xl/worksheets/arkusz.xml'   = '<?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="2"><c r="B2" t="s"><v>0</v></c><c r="C2" t="s"><v>1</v></c><c r="E2" t="s"><v>3</v></c></row><row r="3"><c r="B3" t="s"><v>2</v></c><c r="C3" s="1"><v>46385</v></c><c r="D3" t="inlineStr"><is><t>bez nagłówka</t></is></c><c r="E3" t="b"><v>1</v></c></row><row r="4"/><row r="5"><c r="B5" t="inlineStr"><is><t>anna</t></is></c><c r="C5" s="2"><v>46385.5</v></c><c r="E5" t="b"><v>0</v></c></row></sheetData></worksheet>'
        }
        $zip = [System.IO.Compression.ZipFile]::Open($path, 'Create')
        try {
            foreach ($k in $parts.Keys) {
                $w = New-Object System.IO.StreamWriter(($zip.CreateEntry($k)).Open(), (New-Object System.Text.UTF8Encoding($false)))
                $w.Write($parts[$k]); $w.Dispose()
            }
        }
        finally { $zip.Dispose() }
        $read = @(Import-HTXlsxFile -Path $path)
        $read.Count | Should -Be 2
        @($read[0].PSObject.Properties.Name) -join ',' | Should -Be 'Login,Data,Aktywne'
        $read[0].Login | Should -Be 'Jan Kowalski'
        $read[0].Data | Should -Be '2026-12-29'
        $read[0].Aktywne | Should -Be 'Tak'
        $read[1].Login | Should -Be 'anna'
        $read[1].Data | Should -Be '2026-12-29 12:00'
        $read[1].Aktywne | Should -Be 'Nie'
    }

    It "import CSV albo Excel jedną funkcją; stary format .xls - zrozumiały błąd" {
        $xlsx = Join-Path $TestDrive 'lista.xlsx'
        Save-HTTableFile -Path $xlsx -CsvText "UPN;Dział`r`njan@firma.pl;IT`r`nanna@firma.pl;Kadry" -SheetName 'Lista'
        $rows = @(Import-HTCsvFile -Path $xlsx)
        $rows.Count | Should -Be 2
        $rows[1].'Dział' | Should -Be 'Kadry'
        @(Import-HTIdentityFile -Path $xlsx) -join ',' | Should -Be 'jan@firma.pl,anna@firma.pl'
        $csv = Join-Path $TestDrive 'lista.csv'
        Save-HTTableFile -Path $csv -CsvText "UPN;Dział`r`njan@firma.pl;IT"
        @(Import-HTCsvFile -Path $csv)[0].UPN | Should -Be 'jan@firma.pl'
        [System.IO.File]::ReadAllBytes($csv)[0] | Should -Be 0xEF
        { Import-HTCsvFile -Path (Join-Path $TestDrive 'stary.xls') } | Should -Throw '*.xls*'
    }

    It "szablon bez przykładowych wierszy: arkusz z samymi nagłówkami" {
        $xlsx = Join-Path $TestDrive 'szablon.xlsx'
        Save-HTTableFile -Path $xlsx -CsvText 'Skrzynka;Office;Language' -SheetName 'Ustawienia'
        $sheet = Read-HTTestZipEntry $xlsx 'xl/worksheets/sheet1.xml'
        foreach ($h in 'Skrzynka', 'Office', 'Language') { $sheet | Should -Match $h }
        @(Import-HTXlsxFile -Path $xlsx).Count | Should -Be 0
    }
}
