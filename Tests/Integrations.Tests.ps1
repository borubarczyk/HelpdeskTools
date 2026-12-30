BeforeAll {
    . (Join-Path $PSScriptRoot "TestHelpers.ps1")
    Import-HTTestModule -Name "Utils", "Security", "Integrations"
    Initialize-HTTestEnvironment -Root $TestDrive
}

Describe "Karta Teams" {
    It "buduje kartę adaptacyjną z tytułem, tekstem i faktami" {
        $Global:AppVersion = "9.9.9"
        $card = New-HTTeamsCard -Title "Offboarding" -Text "Zakończono" -Facts ([ordered]@{ Konto = "jan@firma.pl"; Błędy = "0" }) -Tone "ok"
        $card.type | Should -Be "message"
        $content = $card.attachments[0].content
        $card.attachments[0].contentType | Should -Be "application/vnd.microsoft.card.adaptive"
        $content.type | Should -Be "AdaptiveCard"
        $content.body[0].text | Should -Be "Offboarding"
        $content.body[0].color | Should -Be "Good"
        @($content.body | Where-Object { $_.type -eq "FactSet" })[0].facts[0].value | Should -Be "jan@firma.pl"
        (ConvertTo-Json -InputObject $card -Depth 12) | Should -Match "9.9.9"
    }
    It "bez adresu webhooka nie powiadamia o zdarzeniach" {
        $Global:HTConfig = [PSCustomObject]@{ TeamsWebhookProtected = ""; TeamsNotify = @("Jobs") }
        Test-HTTeamsNotify -Event "Jobs" | Should -BeFalse
        Send-HTTeamsMessage -Title "x" -Event "Jobs" | Should -BeFalse
    }
}

Describe "Wersja programu z repozytorium" {
    It "odczytuje wersję z treści skryptu" {
        Get-HTVersionFromScript '$Global:AppVersion = "3.12.1"' | Should -Be ([version]"3.12.1")
        Get-HTVersionFromScript 'brak wersji' | Should -BeNullOrEmpty
    }
    It "bez repozytorium zwraca błąd zamiast wyjątku" {
        $r = Test-HTUpdateAvailable -Repository "" -Branch "main" -Current "1.0.0"
        $r.Available | Should -BeFalse
        $r.Error | Should -Match "repozytorium"
    }
}

Describe "Send-HTGraphMail - sprawdzenie danych" {
    It "odrzuca nieprawidłowy adres przed wysłaniem" {
        { Send-HTGraphMail -To @("nie-adres") -Subject "t" -HtmlBody "x" } | Should -Throw
    }
    It "odrzuca zbyt duże załączniki" {
        $big = New-HTMailAttachment -Name "a.bin" -Bytes (New-Object byte[] (4MB))
        { Send-HTGraphMail -To @("jan@firma.pl") -Subject "t" -HtmlBody "x" -Attachments @($big) } | Should -Throw
    }
}

Describe "Zaproponuj funkcję: treść, formularz GitHub i e-mail" {
    It "dodaje przedrostek rodzaju do tytułu i składa tekst do schowka" {
        $f = New-HTFeedback -Kind Feature -Title 'Drzewo folderów' -Description "Chcę widzieć drzewo`nfolderów" -Reason 'Raz w tygodniu' -Module 'Microsoft 365 › Struktura OneDrive' -Version '3.21.0'
        $f.Title | Should -Be '[Funkcja] Drzewo folderów'
        $f.Text | Should -Match '(?m)^Moduł: Microsoft 365 › Struktura OneDrive\r?$'
        $f.Text | Should -Match '(?m)^Wersja programu: 3\.21\.0\r?$'
        $f.Text | Should -Match "Co chcesz zrobić\?\r`nChcę widzieć drzewo\r`nfolderów"
        $f.Text | Should -Match 'Po co i jak to robisz teraz\?'
        (New-HTFeedback -Kind Bug -Title '[Błąd] Nie działa' -Version '1').Title | Should -Be '[Błąd] Nie działa'
        (New-HTFeedback -Kind Bug -Title 'Nie działa' -Version '1').Text | Should -Match '\(brak opisu\)'
    }

    It "adres formularza GitHub: szablon rodzaju i zakodowane pola" {
        $f = New-HTFeedback -Kind Bug -Title 'Błąd & znaki' -Description 'a=b?c' -Module 'Exchange › Skrzynki' -Version '3.21.0'
        $link = Get-HTFeedbackIssueUrl -Feedback $f -Repository 'borubarczyk/HelpdeskTools'
        $link.Url | Should -BeLike 'https://github.com/borubarczyk/HelpdeskTools/issues/new?template=bug_report.yml&*'
        $link.Url | Should -Match ([regex]::Escape('title=' + [uri]::EscapeDataString('[Błąd] Błąd & znaki')))
        $link.Url | Should -Match ([regex]::Escape('description=a%3Db%3Fc'))
        $link.Url | Should -Match 'module=Exchange'
        $link.Url | Should -Not -Match '&reason='
        $link.Truncated | Should -BeFalse
    }

    It "długi opis jest skracany, a błędne repozytorium zgłasza błąd" {
        $f = New-HTFeedback -Kind Feature -Title 'Długi' -Description ('x' * 5000) -Version '1'
        $link = Get-HTFeedbackIssueUrl -Feedback $f -Repository 'a/b' -MaxFieldLength 300
        $link.Truncated | Should -BeTrue
        $link.Url.Length | Should -BeLessThan 1000
        { Get-HTFeedbackIssueUrl -Feedback $f -Repository 'https://github.com/a/b' } | Should -Throw '*Nieprawidłowe repozytorium*'
    }

    It "pola adresu odpowiadają polom formularzy w .github/ISSUE_TEMPLATE" {
        $root = Split-Path -Parent $PSScriptRoot
        foreach ($kind in (Get-HTFeedbackKinds).Values) {
            $path = Join-Path $root ".github/ISSUE_TEMPLATE/$($kind.Template)"
            Test-Path -LiteralPath $path | Should -BeTrue -Because $kind.Template
            $ids = @([regex]::Matches((Get-Content -LiteralPath $path -Raw), '(?m)^\s*id:\s*(\S+)') | ForEach-Object { $_.Groups[1].Value })
            foreach ($field in 'module', 'version', 'description', 'reason') { $ids | Should -Contain $field -Because "$($kind.Template): pole $field" }
            (Get-Content -LiteralPath $path -Raw) | Should -Match ([regex]::Escape("title: `"$($kind.Prefix) `""))
        }
    }

    It "e-mail: HTML z zakodowanym tekstem, temat i załącznik z danymi (UTF-8 z BOM)" {
        Mock -ModuleName Integrations Send-HTGraphMail { $script:SentMail = @{ To = $To; Subject = $Subject; Html = $HtmlBody; Attachments = $Attachments } }
        $f = New-HTFeedback -Kind Bug -Title 'Okno <b>' -Description 'Kroki & wynik' -Module 'Pulpit' -Version '3.21.0'
        Send-HTFeedbackMail -Feedback $f -To @('it@firma.pl') -Diagnostics 'Helpdesk Tools 3.21.0 ├──'
        $script:SentMail.Subject | Should -Be 'Helpdesk Tools: [Błąd] Okno <b>'
        $script:SentMail.Html | Should -Match '\[Błąd\] Okno &lt;b&gt;'
        $script:SentMail.Html | Should -Match 'Kroki &amp; wynik'
        $script:SentMail.Html | Should -Match 'W załączniku dane diagnostyczne'
        @($script:SentMail.Attachments).Count | Should -Be 1
        $bytes = $script:SentMail.Attachments[0].Bytes
        $bytes[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
        [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3) | Should -Be 'Helpdesk Tools 3.21.0 ├──'
        Send-HTFeedbackMail -Feedback $f -To @('it@firma.pl')
        @($script:SentMail.Attachments).Count | Should -Be 0
        $script:SentMail.Html | Should -Not -Match 'W załączniku'
    }
}

Describe "Aktualizacja: pliki używane przez działający program" {
    It "plik zablokowany z inną treścią - odłożony jako .htupdate i podmieniony przy następnym uruchomieniu; identyczny - pominięty" {
        $src = Join-Path $TestDrive 'nowa'
        $dst = Join-Path $TestDrive 'program'
        New-Item -ItemType Directory -Force -Path (Join-Path $src 'Resources/Icons'), (Join-Path $dst 'Resources/Icons'), (Join-Path $src 'Modules') | Out-Null
        Set-Content -LiteralPath (Join-Path $src 'Resources/Icons/Tools.ico') -Value 'nowa ikona' -NoNewline
        Set-Content -LiteralPath (Join-Path $src 'Resources/Icons/Inna.ico') -Value 'ta sama' -NoNewline
        Set-Content -LiteralPath (Join-Path $src 'Modules/Nowy.psm1') -Value 'moduł' -NoNewline
        Set-Content -LiteralPath (Join-Path $dst 'Resources/Icons/Tools.ico') -Value 'stara ikona' -NoNewline
        Set-Content -LiteralPath (Join-Path $dst 'Resources/Icons/Inna.ico') -Value 'ta sama' -NoNewline
        # Jak działający program: plik otwarty do odczytu (inni mogą czytać, nikt nie może zapisać)
        $lock1 = [System.IO.File]::Open((Join-Path $dst 'Resources/Icons/Tools.ico'), 'Open', 'Read', 'Read')
        $lock2 = [System.IO.File]::Open((Join-Path $dst 'Resources/Icons/Inna.ico'), 'Open', 'Read', 'Read')
        try {
            $pending = @(Copy-HTUpdateFiles -Source $src -Destination $dst)
            $pending.Count | Should -Be 1
            $pending[0] | Should -Match 'Tools\.ico$'
            Test-Path -LiteralPath (Join-Path $dst 'Resources/Icons/Tools.ico.htupdate') | Should -BeTrue
            Test-Path -LiteralPath (Join-Path $dst 'Resources/Icons/Inna.ico.htupdate') | Should -BeFalse
            Get-Content -LiteralPath (Join-Path $dst 'Modules/Nowy.psm1') -Raw | Should -Be 'moduł'
        }
        finally { $lock1.Dispose(); $lock2.Dispose() }
        $done = @(Complete-HTPendingUpdate -Directory $dst)
        $done.Count | Should -Be 1
        Get-Content -LiteralPath (Join-Path $dst 'Resources/Icons/Tools.ico') -Raw | Should -Be 'nowa ikona'
        Test-Path -LiteralPath (Join-Path $dst 'Resources/Icons/Tools.ico.htupdate') | Should -BeFalse
    }
}
