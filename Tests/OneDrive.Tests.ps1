BeforeAll {
    . (Join-Path $PSScriptRoot "TestHelpers.ps1")
    New-HTTestStub -Name "Invoke-MgGraphRequest" -Parameters "Uri", "Method", "Body", "Headers", "OutputType", "ContentType"
    New-HTTestStub -Name "Get-MgContext"
    New-HTTestStub -Name "Get-PnPUserProfileProperty" -Parameters "Account", "Connection"
    New-HTTestStub -Name "Get-PnPTenantSite" -Parameters "Filter", "Connection" -Switches "IncludeOneDriveSites"
    New-HTTestStub -Name "Set-PnPTenantSite" -Parameters "Url", "Owners", "Connection"
    Import-HTTestModule -Name "Utils", "ModulesConnection", "SharePointAudit"
    Initialize-HTTestEnvironment -Root $TestDrive

    # OneDrive testowy: /Dokumenty (Umowy, Faktury/2026, plik.docx), /Zdjęcia (pusty), plik w katalogu głównym
    function script:New-HTTestDriveItem {
        param([string]$Id, [string]$Name, [long]$Size = 0, [int]$Children = -1, [switch]$Shared)
        $item = [ordered]@{ id = $Id; name = $Name; size = $Size; webUrl = "https://firma-my.sharepoint.com/personal/jan/$Name"; lastModifiedDateTime = '2026-11-02T10:00:00Z'; lastModifiedBy = [PSCustomObject]@{ user = [PSCustomObject]@{ displayName = 'Jan Kowalski' } } }
        if ($Children -ge 0) { $item.folder = [PSCustomObject]@{ childCount = $Children } } else { $item.file = [PSCustomObject]@{ mimeType = 'application/octet-stream' } }
        if ($Shared) { $item.shared = [PSCustomObject]@{ scope = 'users' } }
        return [PSCustomObject]$item
    }
    $script:TestChildren = @{
        root    = @((New-HTTestDriveItem -Id 'dok' -Name 'Dokumenty' -Size 3000 -Children 3), (New-HTTestDriveItem -Id 'zdj' -Name 'Zdjęcia' -Children 0), (New-HTTestDriveItem -Id 'f0' -Name 'notatka.txt' -Size 10))
        dok     = @((New-HTTestDriveItem -Id 'umowy' -Name 'Umowy' -Size 1000 -Children 1 -Shared), (New-HTTestDriveItem -Id 'fakt' -Name 'Faktury' -Size 1500 -Children 1), (New-HTTestDriveItem -Id 'f1' -Name 'plik.docx' -Size 500))
        umowy   = @((New-HTTestDriveItem -Id 'f2' -Name 'umowa.pdf' -Size 1000))
        fakt    = @((New-HTTestDriveItem -Id 'r2026' -Name '2026' -Size 1500 -Children 0))
    }
}

Describe "Struktura OneDrive (Get-HTOneDriveStructure)" {
    BeforeEach {
        $script:BatchCalls = New-Object System.Collections.Generic.List[object]
        Mock -ModuleName SharePointAudit Invoke-HTGraphRequest {
            if ($Uri -like 'users/*/drive*') { return [PSCustomObject]@{ id = 'd1'; webUrl = 'https://firma-my.sharepoint.com/personal/jan/Documents'; quota = [PSCustomObject]@{ used = 3010; total = 1099511627776 } } }
            if ($Uri -like 'drives/d1/root*') { return New-HTTestDriveItem -Id 'root' -Name 'root' -Size 3010 -Children 3 }
            throw "Nieoczekiwane zapytanie: $Uri"
        }
        Mock -ModuleName SharePointAudit Invoke-HTGraphBatch {
            $script:BatchCalls.Add(@($Requests))
            $result = @{}
            foreach ($r in $Requests) {
                if ($r.Url -notmatch '^drives/d1/items/([^/]+)/children\?\$select=') { throw "Zły adres: $($r.Url)" }
                $result[$r.Id] = @{ Status = 200; Body = [PSCustomObject]@{ value = @($script:TestChildren[$Matches[1]]) } }
            }
            return $result
        }
    }

    It "zwraca foldery w kolejności drzewa z liczbą podfolderów, plików i rozmiarem" {
        $rows = @(Get-HTOneDriveStructure -UserId 'u1' -Depth 0)
        @($rows | ForEach-Object { $_.Ścieżka }) | Should -Be @('/', '/Dokumenty', '/Dokumenty/Faktury', '/Dokumenty/Faktury/2026', '/Dokumenty/Umowy', '/Zdjęcia')
        $rows[0].Poziom | Should -Be 0
        $rows[0].Nazwa | Should -BeLike 'OneDrive (zajęte *'
        $dok = $rows | Where-Object { $_.Ścieżka -eq '/Dokumenty' }
        $dok.Poziom | Should -Be 1
        $dok.Podfoldery | Should -Be 2
        $dok.Pliki | Should -Be 1
        $dok.Elementy | Should -Be 3
        $dok.'Rozmiar (B)' | Should -Be 3000
        $dok.Zmodyfikował | Should -Be 'Jan Kowalski'
        ($rows | Where-Object { $_.Ścieżka -eq '/Dokumenty/Umowy' }).Udostępniony | Should -Be 'Tak'
        ($rows | Where-Object { $_.Ścieżka -eq '/Zdjęcia' }).Podfoldery | Should -Be 0
        @($rows | Where-Object { $_.Typ -eq 'Plik' }).Count | Should -Be 0
        @($rows | Where-Object { $_.PSObject.Properties.Name -contains 'Konto' }).Count | Should -Be 0
    }

    It "pobiera zawartość folderów jednego poziomu zbiorczo i pomija puste foldery" {
        $null = Get-HTOneDriveStructure -UserId 'u1' -Depth 0
        $script:BatchCalls.Count | Should -Be 3
        @($script:BatchCalls[1] | ForEach-Object { $_.Id }) | Should -Be @('dok')
        @($script:BatchCalls[2] | ForEach-Object { $_.Id } | Sort-Object) | Should -Be @('fakt', 'umowy')
    }

    It "ogranicza liczbę poziomów, a z -IncludeFiles pokazuje też pliki" {
        $rows = @(Get-HTOneDriveStructure -UserId 'u1' -Depth 1 -IncludeFiles -Label 'jan@firma.pl')
        @($rows | ForEach-Object { $_.Ścieżka }) | Should -Be @('/', '/Dokumenty', '/notatka.txt', '/Zdjęcia')
        ($rows | Where-Object { $_.Ścieżka -eq '/notatka.txt' }).Typ | Should -Be 'Plik'
        ($rows | Where-Object { $_.Ścieżka -eq '/notatka.txt' }).__flag | Should -Be 'muted'
        # Folder na granicy poziomów: liczba elementów jest znana, podfoldery i pliki - nie
        $dok = $rows | Where-Object { $_.Ścieżka -eq '/Dokumenty' }
        $dok.Elementy | Should -Be 3
        $dok.Podfoldery | Should -BeNullOrEmpty
        $rows[0].Konto | Should -Be 'jan@firma.pl'
        $script:BatchCalls.Count | Should -Be 1
    }

    It "po przekroczeniu limitu elementów kończy ostrzeżeniem" {
        Mock -ModuleName SharePointAudit Write-Log { }
        $rows = @(Get-HTOneDriveStructure -UserId 'u1' -Depth 0 -MaxItems 4)
        $rows[-1].Typ | Should -Be 'Uwaga'
        $rows[-1].Nazwa | Should -BeLike 'Przerwano po 4 *'
        $rows[-1].__flag | Should -Be 'warn'
    }

    It "błąd odczytu folderu jest w kolumnie «Uwagi», pozostałe foldery są czytane dalej" {
        Mock -ModuleName SharePointAudit Invoke-HTGraphBatch {
            $result = @{}
            foreach ($r in $Requests) {
                if ($r.Id -eq 'fakt') { $result[$r.Id] = @{ Status = 403; Body = [PSCustomObject]@{ error = [PSCustomObject]@{ code = 'accessDenied'; message = 'Access denied' } } }; continue }
                $null = $r.Url -match 'items/([^/]+)/children'
                $result[$r.Id] = @{ Status = 200; Body = [PSCustomObject]@{ value = @($script:TestChildren[$Matches[1]]) } }
            }
            return $result
        }
        $rows = @(Get-HTOneDriveStructure -UserId 'u1' -Depth 0)
        $fakt = $rows | Where-Object { $_.Ścieżka -eq '/Dokumenty/Faktury' }
        $fakt.Uwagi | Should -BeLike 'Zawartość folderu: Brak dostępu*'
        $fakt.__flag | Should -Be 'warn'
        @($rows | Where-Object { $_.Ścieżka -eq '/Dokumenty/Umowy' }).Count | Should -Be 1
    }

    It "brak dostępu i brak OneDrive dają czytelny komunikat" {
        Mock -ModuleName SharePointAudit Invoke-HTGraphRequest { throw [System.InvalidOperationException]::new('Response status code does not indicate success: Forbidden (Forbidden). accessDenied: Access denied') }
        { Get-HTOneDriveStructure -UserId 'u1' } | Should -Throw -ExpectedMessage '*Nadaj mi dostęp*'
        Mock -ModuleName SharePointAudit Invoke-HTGraphRequest { throw [System.InvalidOperationException]::new('Response status code does not indicate success: NotFound (Not Found). ResourceNotFound: User''s mysite not found.') }
        { Get-HTOneDriveStructure -UserId 'u1' } | Should -Throw -ExpectedMessage '*nie ma jeszcze OneDrive*'
    }
}

Describe "Kolejność drzewa i kopiowanie jako struktura folderów" {
    It "zawartość folderu jest zaraz po nim, bez względu na wielkość liter i znaki po nazwie" {
        $paths = @('/b', '/A B', '/a/c', '/A', '/a/B')
        @(Get-HTTreeOrder -Items $paths -Path { param($p) $p }) | Should -Be @('/A', '/a/B', '/a/c', '/A B', '/b')
    }

    It "tworzy wcięcia składni struktury folderów, pomija OneDrive i pliki, wiersze w dowolnej kolejności" {
        $rows = @(
            [PSCustomObject]@{ Ścieżka = '/Dokumenty/Umowy'; Typ = 'Folder' }
            [PSCustomObject]@{ Ścieżka = '/'; Typ = 'Folder' }
            [PSCustomObject]@{ Ścieżka = '/Dokumenty'; Typ = 'Folder' }
            [PSCustomObject]@{ Ścieżka = '/Dokumenty/plik.docx'; Typ = 'Plik' }
            [PSCustomObject]@{ Ścieżka = '/Dokumenty/Faktury/2026'; Typ = 'Folder' }
            [PSCustomObject]@{ Ścieżka = '/Dokumenty/Faktury'; Typ = 'Folder' }
            [PSCustomObject]@{ Ścieżka = '/Zdjęcia'; Typ = 'Folder' }
        )
        ConvertTo-HTFolderStructureText -Rows $rows | Should -Be ("Dokumenty`r`n    Faktury`r`n        2026`r`n    Umowy`r`nZdjęcia")
    }

    It "folder bez zaznaczonego folderu nadrzędnego jest na poziomie najbliższego zaznaczonego przodka" {
        $rows = @(
            [PSCustomObject]@{ Ścieżka = '/Dokumenty'; Typ = 'Folder' }
            [PSCustomObject]@{ Ścieżka = '/Dokumenty/Faktury/2026'; Typ = 'Folder' }
            [PSCustomObject]@{ Ścieżka = '/Projekty/Klient/Umowy'; Typ = 'Folder' }
        )
        ConvertTo-HTFolderStructureText -Rows $rows | Should -Be ("Dokumenty`r`n    2026`r`nUmowy")
    }
}

Describe "Adres OneDrive i nadanie dostępu bez dostępu do treści" {
    BeforeEach {
        # Microsoft Graph odmawia odczytu cudzego dysku (403), konto i witryna główna są dostępne
        Mock -ModuleName SharePointAudit Invoke-HTGraphRequest {
            if ($Uri -like 'users/*/drive*') { throw [System.InvalidOperationException]::new('Response status code does not indicate success: Forbidden (Forbidden). accessDenied: Access denied') }
            if ($Uri -like 'users/*') { return [PSCustomObject]@{ userPrincipalName = 'Jan.Nowak@firma.onmicrosoft.com' } }
            if ($Uri -like 'sites/root*') { return [PSCustomObject]@{ webUrl = 'https://firma.sharepoint.com' } }
            throw "Nieoczekiwane zapytanie: $Uri"
        }
        # PnP 3.x: jeden obiekt SortedDictionary z właściwościami profilu
        Mock -ModuleName SharePointAudit Get-PnPUserProfileProperty {
            $d = New-Object 'System.Collections.Generic.SortedDictionary[string, object]'
            $d['AccountName'] = 'i:0#.f|membership|jan.nowak@firma.onmicrosoft.com'
            $d['PersonalUrl'] = 'https://firma-my.sharepoint.com/personal/jan_nowak_firma_onmicrosoft_com/'
            , $d
        }
        Mock -ModuleName SharePointAudit Get-PnPTenantSite { }
        Mock -ModuleName SharePointAudit Set-PnPTenantSite { }
    }

    It "bez dostępu przez Graph bierze adres z profilu użytkownika (centrum administracyjne)" {
        Get-HTOneDriveSiteUrl -UserId 'u1' -UserPrincipalName 'jan.nowak@firma.onmicrosoft.com' -AdminConnection 'admin' | Should -Be 'https://firma-my.sharepoint.com/personal/jan_nowak_firma_onmicrosoft_com'
        Should -Invoke -ModuleName SharePointAudit Get-PnPUserProfileProperty -Times 1 -ParameterFilter { $Account -eq 'jan.nowak@firma.onmicrosoft.com' -and $Connection -eq 'admin' }
    }

    It "profil bez OneDrive - szuka witryny OneDrive z tym właścicielem; UPN z Graph, gdy nie podano" {
        Mock -ModuleName SharePointAudit Get-PnPUserProfileProperty { @{ PersonalUrl = 'https://firma-my.sharepoint.com/person.aspx?user=jan' } }
        Mock -ModuleName SharePointAudit Get-PnPTenantSite { [PSCustomObject]@{ Url = 'https://firma-my.sharepoint.com/personal/jan_nowak_firma_onmicrosoft_com/' } }
        Get-HTOneDriveSiteUrl -UserId 'u1' -AdminConnection 'admin' | Should -Be 'https://firma-my.sharepoint.com/personal/jan_nowak_firma_onmicrosoft_com'
        Should -Invoke -ModuleName SharePointAudit Get-PnPTenantSite -Times 1 -ParameterFilter { $IncludeOneDriveSites -and $Filter -eq "Owner -eq 'Jan.Nowak@firma.onmicrosoft.com'" }
    }

    It "bez połączenia administratora: typowy adres z UPN tylko z -AllowGuess, inaczej czytelny błąd" {
        Get-HTOneDriveSiteUrl -UserId 'u1' -UserPrincipalName 'Jan.Nowak@firma.onmicrosoft.com' -AllowGuess | Should -Be 'https://firma-my.sharepoint.com/personal/jan_nowak_firma_onmicrosoft_com'
        { Get-HTOneDriveSiteUrl -UserId 'u1' -UserPrincipalName 'jan.nowak@firma.onmicrosoft.com' } | Should -Throw -ExpectedMessage '*Nie ustalono adresu OneDrive*accessDenied*'
        Should -Invoke -ModuleName SharePointAudit Get-PnPUserProfileProperty -Times 0
    }

    It "nadanie dostępu nie wymaga dostępu przez Graph - rola administratora na adresie z profilu" {
        Grant-HTOneDriveAccess -UserId 'u1' -UserPrincipalName 'jan.nowak@firma.onmicrosoft.com' -GrantTo @('admin@firma.onmicrosoft.com') -AdminConnection 'admin' | Should -Be 'https://firma-my.sharepoint.com/personal/jan_nowak_firma_onmicrosoft_com'
        Should -Invoke -ModuleName SharePointAudit Set-PnPTenantSite -Times 1 -ParameterFilter { $Url -eq 'https://firma-my.sharepoint.com/personal/jan_nowak_firma_onmicrosoft_com' -and @($Owners) -contains 'admin@firma.onmicrosoft.com' -and $Connection -eq 'admin' }
    }

    It "wartość profilu z różnych wersji PnP: słownik, obiekt, pary klucz-wartość" {
        Get-HTProfileValue -Data @{ PersonalUrl = 'a' } -Name 'PersonalUrl' | Should -Be 'a'
        Get-HTProfileValue -Data ([PSCustomObject]@{ PersonalUrl = 'b' }) -Name 'PersonalUrl' | Should -Be 'b'
        Get-HTProfileValue -Data @([PSCustomObject]@{ Key = 'Email'; Value = 'x' }, [PSCustomObject]@{ Key = 'PersonalUrl'; Value = 'c' }) -Name 'PersonalUrl' | Should -Be 'c'
        Get-HTProfileValue -Data $null -Name 'PersonalUrl' | Should -Be ''
    }
}
