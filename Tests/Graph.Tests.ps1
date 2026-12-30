BeforeAll {
    . (Join-Path $PSScriptRoot "TestHelpers.ps1")
    New-HTTestStub -Name "Invoke-MgGraphRequest" -Parameters "Uri", "Method", "Body", "Headers", "OutputType", "ContentType"
    New-HTTestStub -Name "Get-MgContext"
    Import-HTTestModule -Name "Utils", "ModulesConnection", "GraphAPIM365Users", "GraphAPIIntune"
    Initialize-HTTestEnvironment -Root $TestDrive
}

Describe "Resolve-HTGraphUri" {
    It "buduje adres v1.0 i beta" {
        Resolve-HTGraphUri -Uri "users" | Should -Be "https://graph.microsoft.com/v1.0/users"
        Resolve-HTGraphUri -Uri "/users" -Beta | Should -Be "https://graph.microsoft.com/beta/users"
        Resolve-HTGraphUri -Uri "https://graph.microsoft.com/v1.0/me" | Should -Be "https://graph.microsoft.com/v1.0/me"
    }
}

Describe "Invoke-HTGraphRequest" {
    It "pobiera wszystkie strony wyników (-All)" {
        Mock -ModuleName ModulesConnection Invoke-MgGraphRequest {
            if ($Uri -like "*page2*") {
                [PSCustomObject]@{ value = @([PSCustomObject]@{ id = 3 }) }
            }
            else {
                [PSCustomObject]@{ value = @([PSCustomObject]@{ id = 1 }, [PSCustomObject]@{ id = 2 }); '@odata.nextLink' = "https://graph.microsoft.com/v1.0/users?page2" }
            }
        }
        $result = Invoke-HTGraphRequest -Uri "users" -All
        $result.id | Should -Be @(1, 2, 3)
        Should -Invoke -ModuleName ModulesConnection Invoke-MgGraphRequest -Times 2 -Exactly
    }
    It "zwraca kolekcję 'value' dla pojedynczego zapytania" {
        Mock -ModuleName ModulesConnection Invoke-MgGraphRequest { [PSCustomObject]@{ value = @([PSCustomObject]@{ id = "a" }) } }
        (Invoke-HTGraphRequest -Uri "groups").id | Should -Be "a"
    }
    It "wysyła treść jako JSON i nagłówek ConsistencyLevel" {
        Mock -ModuleName ModulesConnection Invoke-MgGraphRequest { }
        Invoke-HTGraphRequest -Uri "users/1" -Method PATCH -Body @{ accountEnabled = $false } -ConsistencyLevelEventual
        Should -Invoke -ModuleName ModulesConnection Invoke-MgGraphRequest -ParameterFilter {
            $Method -eq "PATCH" -and $Body -eq '{"accountEnabled":false}' -and $ContentType -eq "application/json" -and $Headers.ConsistencyLevel -eq "eventual"
        }
    }
}

Describe "ConvertTo-HTM365GroupObject" {
    It "rozpoznaje typ grupy <Expected>" -TestCases @(
        @{ Group = @{ groupTypes = @("Unified"); securityEnabled = $false; mailEnabled = $true }; Expected = "Microsoft 365" }
        @{ Group = @{ groupTypes = @(); securityEnabled = $true; mailEnabled = $false }; Expected = "Zabezpieczeń" }
        @{ Group = @{ groupTypes = @(); securityEnabled = $true; mailEnabled = $true }; Expected = "Zabezpieczeń (mail)" }
        @{ Group = @{ groupTypes = @(); securityEnabled = $false; mailEnabled = $true }; Expected = "Dystrybucyjna" }
    ) {
        param($Group, $Expected)
        (ConvertTo-HTM365GroupObject -Group ([PSCustomObject]$Group)).Type | Should -Be $Expected
    }
    It "oznacza grupy dynamiczne jako niezarządzalne" {
        $group = ConvertTo-HTM365GroupObject -Group ([PSCustomObject]@{ groupTypes = @("DynamicMembership"); securityEnabled = $true })
        Test-HTM365GroupManageable -Group $group | Should -BeFalse
    }
}

Describe "Add-HTM365PhoneMethod" {
    It "normalizuje numer '<Number>' do '<Expected>'" -TestCases @(
        @{ Number = "600 100 200"; Expected = "+48 600100200" }
        @{ Number = "+48600100200"; Expected = "+48 600100200" }
        @{ Number = "+1 4255551234"; Expected = "+1 4255551234" }
        @{ Number = "+14255551234"; Expected = "+1 4255551234" }
        @{ Number = "+420 601 123 456"; Expected = "+420 601123456" }
        @{ Number = "(600) 100-200"; Expected = "+48 600100200" }
    ) {
        param($Number, $Expected)
        Mock -ModuleName GraphAPIM365Users Invoke-HTGraphRequest { }
        Add-HTM365PhoneMethod -UserId "u1" -PhoneNumber $Number | Should -Be $Expected
        Should -Invoke -ModuleName GraphAPIM365Users Invoke-HTGraphRequest -ParameterFilter { $Body.phoneNumber -eq $Expected -and $Method -eq "POST" }
    }
}

Describe "Set-HTM365UserLicense" {
    It "ustawia lokalizację użycia przed przypisaniem licencji" {
        $Global:DefaultUsageLocation = "PL"
        Mock -ModuleName GraphAPIM365Users Invoke-HTGraphRequest { if ($Method -eq "GET" -or -not $Method) { [PSCustomObject]@{ usageLocation = $null } } }
        Set-HTM365UserLicense -Id "u1" -AddSkuIds @("sku-1")
        Should -Invoke -ModuleName GraphAPIM365Users Invoke-HTGraphRequest -ParameterFilter { $Method -eq "PATCH" -and $Body.usageLocation -eq "PL" }
        Should -Invoke -ModuleName GraphAPIM365Users Invoke-HTGraphRequest -ParameterFilter { $Uri -eq "users/u1/assignLicense" -and $Body.addLicenses[0].skuId -eq "sku-1" }
    }
}

Describe "Get-HTIntuneLapsPassword" {
    It "dekoduje najnowsze hasło z Base64" {
        $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("Tajne!123"))
        Mock -ModuleName GraphAPIIntune Invoke-HTGraphRequest {
            [PSCustomObject]@{
                refreshDateTime = "2024-01-01T00:00:00Z"
                credentials     = @(
                    [PSCustomObject]@{ accountName = "admin"; passwordBase64 = "c3RhcmU="; backupDateTime = "2023-01-01T00:00:00Z" }
                    [PSCustomObject]@{ accountName = "admin"; passwordBase64 = $encoded; backupDateTime = "2024-01-01T00:00:00Z" }
                )
            }
        }
        $result = Get-HTIntuneLapsPassword -AzureADDeviceId "d1"
        $result.Password | Should -Be "Tajne!123"
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphRequest -ParameterFilter { $Headers["ocp-client-name"] -eq "HelpdeskTools" }
    }
}

Describe "Rename-HTIntuneDevice" {
    It "odrzuca nieprawidłowe nazwy" {
        Mock -ModuleName GraphAPIIntune Invoke-HTGraphRequest { }
        { Rename-HTIntuneDevice -Id "1" -NewName "zła nazwa" } | Should -Throw
        { Rename-HTIntuneDevice -Id "1" -NewName "NAZWA-DLUZSZA-NIZ-15" } | Should -Throw
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphRequest -Times 0 -Exactly
    }
    It "wysyła akcję setDeviceName do API beta" {
        Mock -ModuleName GraphAPIIntune Invoke-HTGraphRequest { }
        Rename-HTIntuneDevice -Id "1" -NewName "PC-KSIEGOWOSC1"
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphRequest -ParameterFilter { $Beta -and $Uri -like "*/setDeviceName" -and $Body.deviceName -eq "PC-KSIEGOWOSC1" }
    }
}

Describe "Get-HTSkuFriendlyName" {
    BeforeAll {
        $Global:HTTestLicensePath = Join-Path $TestDrive 'brak\LicenseNames.json'
        Mock -ModuleName GraphAPIM365Users Get-HTLicenseCatalogPath { $Global:HTTestLicensePath }
        [void](Get-HTLicenseCatalog -Refresh -NoDownload)
    }
    It "zwraca nazwę handlową znanej licencji i SKU dla nieznanej" {
        Get-HTSkuFriendlyName "SPB" | Should -Be "Microsoft 365 Business Premium"
        Get-HTSkuFriendlyName "NIEZNANA_SKU" | Should -Be "NIEZNANA_SKU"
        Get-HTSkuFriendlyName "" | Should -Be ""
    }
}

Describe "Nazwy licencji z oficjalnej listy Microsoft" {
    BeforeAll {
        $Global:HTTestLicensePath = Join-Path $TestDrive 'licencje\LicenseNames.json'
        Mock -ModuleName GraphAPIM365Users Get-HTLicenseCatalogPath { $Global:HTTestLicensePath }
        $Global:HTTestLicenseRows = @(
            [PSCustomObject]@{ Product_Display_Name = 'Microsoft 365 E5 Developer (without Windows and Audio Conferencing)'; String_Id = 'DEVELOPERPACK_E5'; GUID = 'c42b9cae-ea4f-4ab7-9717-81576235ccac'; Service_Plan_Name = 'EXCHANGE_S_ENTERPRISE'; Service_Plan_Id = 'efb87545-963c-4e0d-99df-69c6916d9eb0'; Service_Plans_Included_Friendly_Names = 'Exchange Online (Plan 2)' }
            [PSCustomObject]@{ Product_Display_Name = 'Microsoft 365 E5 Developer (without Windows and Audio Conferencing)'; String_Id = 'DEVELOPERPACK_E5'; GUID = 'c42b9cae-ea4f-4ab7-9717-81576235ccac'; Service_Plan_Name = 'TEAMS1'; Service_Plan_Id = '57ff2da0-773e-42df-b2af-ffb7a2317929'; Service_Plans_Included_Friendly_Names = 'Microsoft Teams' }
            [PSCustomObject]@{ Product_Display_Name = 'Rights Management Adhoc'; String_Id = 'RIGHTSMANAGEMENT_ADHOC'; GUID = '8c4ce438-32a7-4ac5-91a6-e22ae08d9c8b'; Service_Plan_Name = 'RMS_S_ADHOC'; Service_Plan_Id = '7a39d7dd-e456-4e09-842a-0204ee08187b'; Service_Plans_Included_Friendly_Names = 'Rights Management Adhoc' }
            [PSCustomObject]@{ Product_Display_Name = ''; String_Id = ''; GUID = ''; Service_Plan_Name = ''; Service_Plan_Id = ''; Service_Plans_Included_Friendly_Names = '' }
        )
        # Pobranie listy: atrapa zapisuje CSV z ponad 50 licencjami (mniejszy plik program odrzuca jako błędny)
        $Global:HTTestLicenseCsv = @($Global:HTTestLicenseRows) + @(1..60 | ForEach-Object { [PSCustomObject]@{ Product_Display_Name = "Produkt $_"; String_Id = "SKU_$_"; GUID = [guid]::NewGuid().ToString(); Service_Plan_Name = "PLAN_$_"; Service_Plan_Id = [guid]::NewGuid().ToString(); Service_Plans_Included_Friendly_Names = "Plan $_" } })
        Mock -ModuleName GraphAPIM365Users Invoke-WebRequest { $Global:HTTestLicenseCsv | Export-Csv -LiteralPath $OutFile -NoTypeInformation -Encoding utf8 }
    }
    It "zamienia wiersze CSV na słowniki licencji i planów usług (pierwsza nazwa wygrywa, puste pomijane)" {
        $c = ConvertFrom-HTLicenseCatalogCsv -Rows $Global:HTTestLicenseRows
        $c.Products.Count | Should -Be 2
        $c.Products['DEVELOPERPACK_E5'] | Should -Be 'Microsoft 365 E5 Developer (without Windows and Audio Conferencing)'
        $c.Plans['TEAMS1'] | Should -Be 'Microsoft Teams'
        $c.Plans.Count | Should -Be 3
        $c.Updated | Should -Not -BeNullOrEmpty
    }
    It "pobiera listę, zapisuje plik i używa go do nazw: polska nazwa > lista Microsoft > kod SKU" {
        $catalog = Get-HTLicenseCatalog -Refresh
        $catalog.Products.Count | Should -Be 62
        Test-Path -LiteralPath $Global:HTTestLicensePath | Should -BeTrue
        Should -Invoke -ModuleName GraphAPIM365Users Invoke-WebRequest -Times 1 -Exactly
        Get-HTSkuFriendlyName 'DEVELOPERPACK_E5' | Should -Be 'Microsoft 365 E5 Developer (bez Windows i Audio Conferencing)'
        Get-HTSkuFriendlyName 'RIGHTSMANAGEMENT_ADHOC' | Should -Be 'Rights Management Adhoc'
        Get-HTSkuFriendlyName 'SKU_7' | Should -Be 'Produkt 7'
        Get-HTSkuFriendlyName 'CALKIEM_NOWA' | Should -Be 'CALKIEM_NOWA'
        @(Get-HTServicePlanNames -ServicePlans @('TEAMS1', 'EXCHANGE_S_ENTERPRISE', 'NIEZNANY_PLAN')) | Should -Be @('Exchange Online (Plan 2)', 'Microsoft Teams', 'NIEZNANY_PLAN')
    }
    It "odczytuje zapisaną listę bez pobierania (świeża lista)" {
        $catalog = Get-HTLicenseCatalog -Refresh -NoDownload
        $catalog.Products['SKU_1'] | Should -Be 'Produkt 1'
        Should -Invoke -ModuleName GraphAPIM365Users Invoke-WebRequest -Times 0 -Exactly
    }
    It "opisuje zawartość licencji z planów usług" {
        Get-HTSkuDescription -ServicePlans @('TEAMS1', 'EXCHANGE_S_ENTERPRISE', 'SHAREPOINTENTERPRISE', 'OFFICESUBSCRIPTION', 'INTUNE_A', 'AAD_PREMIUM') | Should -Be 'poczta Exchange, SharePoint i OneDrive, Teams, aplikacje Office na komputer, Intune, Entra ID P1'
        Get-HTSkuDescription -ServicePlans @('POWERAPPS_DEV', 'FLOW_DEV', 'DYN365_CDS_DEV_VIRAL') | Should -Be 'Power Apps, Power Automate, Dynamics 365'
        Get-HTSkuDescription -ServicePlans @() | Should -Be ''
    }
}

Describe "Get-HTM365InactiveUsers" {
    BeforeAll {
        $now = Get-Date
        Mock -ModuleName GraphAPIM365Users Get-HTSkuNameMap { @{} }
        Mock -ModuleName GraphAPIM365Users Invoke-HTGraphRequest {
            @(
                [PSCustomObject]@{ id = "1"; displayName = "Aktywny"; userPrincipalName = "a@x.pl"; accountEnabled = $true; userType = "Member"; createdDateTime = $now.AddDays(-400).ToString("o"); assignedLicenses = @(); signInActivity = [PSCustomObject]@{ lastSignInDateTime = $now.AddDays(-5).ToString("o") } }
                [PSCustomObject]@{ id = "2"; displayName = "Stary"; userPrincipalName = "s@x.pl"; accountEnabled = $true; userType = "Member"; createdDateTime = $now.AddDays(-400).ToString("o"); assignedLicenses = @([PSCustomObject]@{ skuId = "abc" }); signInActivity = [PSCustomObject]@{ lastSignInDateTime = $now.AddDays(-200).ToString("o"); lastNonInteractiveSignInDateTime = $now.AddDays(-150).ToString("o") } }
                [PSCustomObject]@{ id = "3"; displayName = "Nigdy"; userPrincipalName = "n@x.pl"; accountEnabled = $true; userType = "Member"; createdDateTime = $now.AddDays(-100).ToString("o"); assignedLicenses = @(); signInActivity = $null }
                [PSCustomObject]@{ id = "4"; displayName = "Nowy"; userPrincipalName = "w@x.pl"; accountEnabled = $true; userType = "Member"; createdDateTime = $now.AddDays(-2).ToString("o"); assignedLicenses = @(); signInActivity = $null }
                [PSCustomObject]@{ id = "5"; displayName = "Wyłączony"; userPrincipalName = "d@x.pl"; accountEnabled = $false; userType = "Member"; createdDateTime = $now.AddDays(-400).ToString("o"); assignedLicenses = @(); signInActivity = $null }
                [PSCustomObject]@{ id = "6"; displayName = "On-Premises Directory Synchronization Service Account"; userPrincipalName = "Sync_SRV01_38f6b1312bc0@x.onmicrosoft.com"; accountEnabled = $true; userType = "Member"; createdDateTime = $now.AddDays(-400).ToString("o"); assignedLicenses = @(); signInActivity = $null }
            )
        }
    }
    AfterEach { $Global:ShowSystemMailboxes = $null }
    It "zwraca konta bez logowania od N dni (z uwzględnieniem logowań nieinteraktywnych)" {
        $result = @(Get-HTM365InactiveUsers -Days 90)
        $result.UPN | Should -Be @("s@x.pl", "n@x.pl")
        ($result | Where-Object UPN -eq "s@x.pl").'Dni bez logowania' | Should -Be 150
        ($result | Where-Object UPN -eq "s@x.pl").__flag | Should -Be "warn"
        ($result | Where-Object UPN -eq "n@x.pl").'Dni bez logowania' | Should -Be "nigdy"
    }
    It "uwzględnia wyłączone konta na żądanie" {
        @(Get-HTM365InactiveUsers -Days 90 -IncludeDisabled).UPN | Should -Contain "d@x.pl"
    }
    It "pomija konto synchronizacji Entra Connect, chyba że włączono konta systemowe" {
        @(Get-HTM365InactiveUsers -Days 90).UPN | Should -Not -Contain "Sync_SRV01_38f6b1312bc0@x.onmicrosoft.com"
        $Global:ShowSystemMailboxes = $true
        @(Get-HTM365InactiveUsers -Days 90).UPN | Should -Contain "Sync_SRV01_38f6b1312bc0@x.onmicrosoft.com"
    }
    It "ukrywa konta systemowe na liście kont (z wpisem w dzienniku), -IncludeSystem pokazuje wszystkie" {
        @(Get-HTM365Users).UserPrincipalName | Should -Not -Contain "Sync_SRV01_38f6b1312bc0@x.onmicrosoft.com"
        @(Get-HTM365Users).Count | Should -Be 5
        @(Get-HTM365Users -IncludeSystem).Count | Should -Be 6
    }
    It "rozpoznaje konta systemowe" {
        Test-HTSystemAccount ([PSCustomObject]@{ displayName = 'Jan'; userPrincipalName = 'sync_jan@x.pl' }) | Should -BeFalse
        Test-HTSystemAccount ([PSCustomObject]@{ displayName = 'Jan'; userPrincipalName = 'ADToAADSyncServiceAccount@x.onmicrosoft.com' }) | Should -BeTrue
        Test-HTSystemAccount ([PSCustomObject]@{ displayName = 'On-Premises Directory Synchronization Service Account'; userPrincipalName = 'x@x.pl' }) | Should -BeTrue
    }
}

Describe "Akcje zdalne Intune" {
    It "wysyła żądanie skanowania Defender z treścią quickScan" {
        Mock -ModuleName GraphAPIIntune Invoke-HTGraphRequest { }
        Invoke-HTIntuneDeviceAction -Id "dev1" -Action QuickScan | Should -Be "Szybkie skanowanie Defender"
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphRequest -Times 1 -Exactly -ParameterFilter { $Uri -eq "deviceManagement/managedDevices/dev1/windowsDefenderScan" -and $Method -eq "POST" -and $Body.quickScan -eq $true }
    }
    It "rotacja kluczy BitLocker używa API beta" {
        Mock -ModuleName GraphAPIIntune Invoke-HTGraphRequest { }
        Invoke-HTIntuneDeviceAction -Id "dev1" -Action RotateBitLocker | Out-Null
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphRequest -Times 1 -Exactly -ParameterFilter { $Beta -and $Uri -like "*rotateBitLockerKeys" }
    }
}

Describe "Logowanie w przeglądarce" {
    It "Exchange: dodaje -DisableWAM, gdy moduł go obsługuje" {
        New-HTTestStub -Name "Connect-ExchangeOnline" -Parameters "ShowBanner", "ShowProgress", "DisableWAM"
        $params = Get-HTExchangeConnectParams
        $params.DisableWAM | Should -BeTrue
        $params.ShowBanner | Should -BeFalse
    }
    It "Exchange: bez -DisableWAM dla starszego modułu" {
        New-HTTestStub -Name "Connect-ExchangeOnline" -Parameters "ShowBanner"
        (Get-HTExchangeConnectParams).ContainsKey("DisableWAM") | Should -BeFalse
    }
    It "Graph: wyłącza logowanie WAM" {
        New-HTTestStub -Name "Set-MgGraphOption" -Parameters "DisableLoginByWAM"
        Mock -ModuleName ModulesConnection Set-MgGraphOption { }
        Disable-HTGraphWam
        Should -Invoke -ModuleName ModulesConnection Set-MgGraphOption -Times 1 -Exactly -ParameterFilter { $DisableLoginByWAM -eq $true }
    }
    AfterAll { Remove-Item -LiteralPath Function:Connect-ExchangeOnline, Function:Set-MgGraphOption -ErrorAction SilentlyContinue }
}

Describe "Błędy Microsoft Graph" {
    BeforeAll {
        $script:graphError = {
            param([string]$Body)
            $er = [System.Management.Automation.ErrorRecord]::new([System.Exception]::new('Response status code does not indicate success: BadRequest (Bad Request).'), 'InvokeGraphHttpResponseException', 'InvalidOperation', $null)
            $er.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($Body)
            $er
        }
    }

    It "odczytuje kod i komunikat z odpowiedzi HTTP zapisanej w ErrorDetails" {
        $body = "GET https://graph.microsoft.com/v1.0/sites?`$search=*`nHTTP/1.1 400 Bad Request`nContent-Type: application/json`n`n{`"error`":{`"code`":`"invalidRequest`",`"message`":`"Syntax error: character '*' is not valid`"}}"
        Get-HTGraphErrorDetail -ErrorRecord (& $script:graphError $body) | Should -Be "invalidRequest: Syntax error: character '*' is not valid"
    }

    It "rozpakowuje komunikat zagnieżdżony jako JSON" {
        $body = '{"error":{"code":"BadRequest","message":"{\"error\":{\"message\":\"Region is required\"}}"}}'
        Get-HTGraphErrorDetail -ErrorRecord (& $script:graphError $body) | Should -Be "BadRequest: Region is required"
    }

    It "zwraca pusty tekst bez JSON-a błędu" {
        Get-HTGraphErrorDetail -ErrorRecord (& $script:graphError "HTTP/1.1 500") | Should -Be ""
        Get-HTGraphErrorDetail -ErrorRecord $null | Should -Be ""
    }

    It "dopisuje przyczynę do komunikatu wyjątku Invoke-HTGraphRequest" {
        $global:HTTestGraphError = & $script:graphError '{"error":{"code":"Request_ResourceNotFound","message":"Resource does not exist."}}'
        Mock -ModuleName ModulesConnection Invoke-MgGraphRequest { throw $global:HTTestGraphError }
        $message = $null
        try { Invoke-HTGraphRequest -Uri "users/x" } catch { $message = $_.Exception.Message }
        $message | Should -Match "BadRequest \(Bad Request\)\. Request_ResourceNotFound: Resource does not exist\."
        Remove-Variable -Name HTTestGraphError -Scope Global -ErrorAction SilentlyContinue
    }
}

Describe "Wyszukiwanie witryn SharePoint" {
    BeforeAll {
        Import-HTTestModule -Name "GraphAPISharePoint"
    }

    It "buduje zapytanie KQL <Expected> dla <Search>" -TestCases @(
        @{ Search = '*'; Expected = '(contentclass:STS_Site OR contentclass:STS_Web)' }
        @{ Search = ''; Expected = '(contentclass:STS_Site OR contentclass:STS_Web)' }
        @{ Search = 'Dział kadr'; Expected = '(Dział* kadr*) AND (contentclass:STS_Site OR contentclass:STS_Web)' }
        @{ Search = 'a "b" title:c OR and'; Expected = '(a* b* title* c* and*) AND (contentclass:STS_Site OR contentclass:STS_Web)' }
    ) {
        param($Search, $Expected)
        ConvertTo-HTSiteSearchQuery -Search $Search | Should -BeExactly $Expected
    }

    It "pobiera witryny przez Microsoft Search API (POST), stronami, bez OneDrive i duplikatów" {
        Mock -ModuleName GraphAPISharePoint Invoke-HTGraphRequest {
            $hits = if ($Body.requests[0].from -eq 0) {
                @(
                    [PSCustomObject]@{ resource = [PSCustomObject]@{ id = 's1'; displayName = 'Kadry'; webUrl = 'https://firma.sharepoint.com/sites/Kadry' } }
                    [PSCustomObject]@{ resource = [PSCustomObject]@{ id = 'p1'; name = 'Jan'; webUrl = 'https://firma-my.sharepoint.com/personal/jan_firma_pl' } }
                )
            }
            else {
                @(
                    [PSCustomObject]@{ resource = [PSCustomObject]@{ id = 's2'; webUrl = 'https://firma.sharepoint.com/sites/Dzia%C5%82%20IT/'; description = 'Opis IT' } }
                    [PSCustomObject]@{ resource = [PSCustomObject]@{ id = 's1'; displayName = 'Kadry'; webUrl = 'https://firma.sharepoint.com/sites/kadry/' } }
                )
            }
            @([PSCustomObject]@{ hitsContainers = @([PSCustomObject]@{ hits = $hits; moreResultsAvailable = ($Body.requests[0].from -eq 0) }) })
        }
        $sites = @(Find-HTSPSites -Search '*')
        $sites.Count | Should -Be 2
        $sites[0].Nazwa | Should -Be 'Dział IT'
        $sites[0].Opis | Should -Be 'Opis IT'
        $sites[1].Nazwa | Should -Be 'Kadry'
        Should -Invoke -ModuleName GraphAPISharePoint Invoke-HTGraphRequest -Times 2 -Exactly -ParameterFilter {
            $Uri -eq 'search/query' -and $Method -eq 'POST' -and $Body.requests[0].entityTypes -contains 'site' -and $Body.requests[0].query.queryString -like '*contentclass:STS_Site*'
        }
        Should -Invoke -ModuleName GraphAPISharePoint Invoke-HTGraphRequest -Times 0 -Exactly -ParameterFilter { $Uri -like 'sites?*search=*' }
    }

    It "przy logowaniu aplikacji używa sites/getAllSites i filtruje po nazwie" {
        Mock -ModuleName GraphAPISharePoint Get-MgContext { [PSCustomObject]@{ AuthType = 'AppOnly' } }
        Mock -ModuleName GraphAPISharePoint Invoke-HTGraphRequest {
            @(
                [PSCustomObject]@{ id = 'a'; displayName = 'Projekty'; webUrl = 'https://firma.sharepoint.com/sites/Projekty' }
                [PSCustomObject]@{ id = 'b'; displayName = 'Kadry'; webUrl = 'https://firma.sharepoint.com/sites/Kadry' }
                [PSCustomObject]@{ id = 'c'; name = 'Jan'; webUrl = 'https://firma-my.sharepoint.com/personal/jan'; isPersonalSite = $true }
            )
        }
        $sites = @(Find-HTSPSites -Search 'proj')
        $sites.Count | Should -Be 1
        $sites[0].Id | Should -Be 'a'
        Should -Invoke -ModuleName GraphAPISharePoint Invoke-HTGraphRequest -Times 1 -Exactly -ParameterFilter { $Uri -eq 'sites/getAllSites' -and $All }
    }
}

Describe "Usuwanie licencji bezpośrednich po jednej" {
    It "usuwa pozostałe licencje, gdy jedna nie jest przypisana bezpośrednio, i opisuje błąd po polsku" {
        Mock -ModuleName GraphAPIM365Users Set-HTM365UserLicense {
            if ($RemoveSkuIds -contains 'sku-b') { throw 'Response status code does not indicate success: BadRequest (Bad Request). Request_BadRequest: User does not have a corresponding license.' }
        }
        $result = Remove-HTM365DirectLicenses -Id 'u1' -SkuIds @('sku-a', 'sku-b', 'sku-a') -Names @{ 'sku-a' = 'Licencja A'; 'sku-b' = 'Licencja B' }
        @($result.Removed) | Should -Be @('sku-a')
        @($result.Failed).Count | Should -Be 1
        $result.Failed[0].Name | Should -Be 'Licencja B'
        $result.Failed[0].Error | Should -Match 'nie jest przypisana bezpośrednio'
        Should -Invoke -ModuleName GraphAPIM365Users Set-HTM365UserLicense -Times 2 -Exactly
    }
}

Describe "Nowe grupy Microsoft 365 i zabezpieczeń" {
    It "tworzy alias poczty z nazwy bez polskich znaków i spacji" {
        ConvertTo-HTMailNickname 'Dział Księgowości (Kraków)' | Should -Be 'DzialKsiegowosciKrakow'
        ConvertTo-HTMailNickname 'sp_zarzad.uprawnienia' | Should -Be 'sp_zarzad.uprawnienia'
    }
    It "grupa zabezpieczeń: bez poczty, zabezpieczenia włączone, właściciele i członkowie w żądaniu" {
        $r = Get-HTM365GroupCreateBody -DisplayName 'SP Zarząd' -Type Security -Description 'Uprawnienia witryny' -OwnerIds @('o1') -MemberIds @('u1', 'u2', 'u1')
        $r.Body.mailEnabled | Should -BeFalse
        $r.Body.securityEnabled | Should -BeTrue
        @($r.Body.groupTypes).Count | Should -Be 0
        $r.Body.mailNickname | Should -Be 'SPZarzad'
        $r.Body['owners@odata.bind'] | Should -Be @('https://graph.microsoft.com/v1.0/users/o1')
        @($r.Body['members@odata.bind']).Count | Should -Be 2
    }
    It "grupa Microsoft 365: poczta, typ Unified i widoczność; ponad 20 członków - reszta osobno" {
        $members = @(1..25 | ForEach-Object { "u$_" })
        $r = Get-HTM365GroupCreateBody -DisplayName 'Projekt X' -Type Microsoft365 -Visibility Public -MailNickname 'projektx' -MemberIds $members
        $r.Body.groupTypes | Should -Be @('Unified')
        $r.Body.mailEnabled | Should -BeTrue
        $r.Body.visibility | Should -Be 'Public'
        $r.Body.mailNickname | Should -Be 'projektx'
        @($r.Body['members@odata.bind']).Count | Should -Be 20
        $r.ExtraMembers | Should -Be @('u21', 'u22', 'u23', 'u24', 'u25')
    }
    It "login grupy do uprawnień SharePoint zależy od typu grupy" {
        Get-HTSPGroupClaim ([PSCustomObject]@{ Id = 'g-1'; Type = 'Microsoft 365' }) | Should -Be 'c:0o.c|federateddirectoryclaimprovider|g-1'
        Get-HTSPGroupClaim ([PSCustomObject]@{ Id = 'g-2'; Type = 'Zabezpieczeń' }) | Should -Be 'c:0t.c|tenant|g-2'
    }
}

Describe "Grupy jako obiekty" {
    It "rozpoznaje członków: użytkownik, gość, grupa, urządzenie; zablokowane wyszarzone" {
        $u = ConvertTo-HTM365DirectoryObjectRow ([PSCustomObject]@{ '@odata.type' = '#microsoft.graph.user'; id = 'u1'; displayName = 'Jan'; userPrincipalName = 'jan@firma.pl'; userType = 'Member'; accountEnabled = $false })
        $u.Rodzaj | Should -Be 'Użytkownik'
        $u.Adres | Should -Be 'jan@firma.pl'
        $u.__flag | Should -Be 'muted'
        (ConvertTo-HTM365DirectoryObjectRow ([PSCustomObject]@{ '@odata.type' = '#microsoft.graph.user'; id = 'g'; displayName = 'Gość'; mail = 'x@zew.pl'; userType = 'Guest'; accountEnabled = $true })).Rodzaj | Should -Be 'Gość'
        (ConvertTo-HTM365DirectoryObjectRow ([PSCustomObject]@{ '@odata.type' = '#microsoft.graph.group'; id = 'g2'; displayName = 'Zagnieżdżona' })).Rodzaj | Should -Be 'Grupa'
        (ConvertTo-HTM365DirectoryObjectRow ([PSCustomObject]@{ '@odata.type' = '#microsoft.graph.device'; id = 'd'; displayName = 'PC-1' })).Rodzaj | Should -Be 'Urządzenie'
    }
    It "zmiany grupy: tylko różniące się pola, widoczność tylko dla Microsoft 365, opis nieprzekazany - bez zmian" {
        $g = [PSCustomObject]@{ DisplayName = 'Projekt'; Description = 'Opis'; Type = 'Microsoft 365'; Visibility = 'Private' }
        $c = Get-HTM365GroupChanges -Group $g -DisplayName 'Projekt X' -Visibility 'Public'
        $c.displayName | Should -Be 'Projekt X'
        $c.visibility | Should -Be 'Public'
        $c.Contains('description') | Should -BeFalse
        (Get-HTM365GroupChanges -Group $g -DisplayName 'Projekt' -Description '').Contains('description') | Should -BeTrue
        $sec = [PSCustomObject]@{ DisplayName = 'SG'; Description = ''; Type = 'Zabezpieczeń'; Visibility = '' }
        (Get-HTM365GroupChanges -Group $sec -DisplayName 'SG' -Visibility 'Public').Count | Should -Be 0
    }
    It "właścicieli grup pocztowych i z AD nie zmienia się przez Graph" {
        Test-HTM365GroupOwnersEditable ([PSCustomObject]@{ Type = 'Microsoft 365'; Synced = $false }) | Should -BeTrue
        Test-HTM365GroupOwnersEditable ([PSCustomObject]@{ Type = 'Dystrybucyjna'; Synced = $false }) | Should -BeFalse
        Test-HTM365GroupOwnersEditable ([PSCustomObject]@{ Type = 'Zabezpieczeń'; Synced = $true }) | Should -BeFalse
    }
    It "rozpoznaje zespół Teams i dane grupy" {
        $g = ConvertTo-HTM365GroupObject ([PSCustomObject]@{ id = 'g'; displayName = 'Zespół'; groupTypes = @('Unified'); mailEnabled = $true; securityEnabled = $false; resourceProvisioningOptions = @('Team'); visibility = 'Private'; mailNickname = 'zespol' })
        $g.IsTeam | Should -BeTrue
        $g.Type | Should -Be 'Microsoft 365'
        $g.Visibility | Should -Be 'Private'
    }
}

Describe "Zaproszenia gości (B2B)" {
    It "lista gości: adres, «adres; nazwa», «Nazwa <adres>», błędne i powtórzone adresy" {
        $r = @(ConvertFrom-HTGuestInviteList "jan@zew.pl`r`nanna@firma.com; Anna Nowak`r`nPiotr Kowal <piotr@x.org>`r`nzly-adres`r`nJAN@zew.pl`r`n`r`n")
        $r.Count | Should -Be 5
        $r[0].Email | Should -Be 'jan@zew.pl'
        $r[0].Problem | Should -Be ''
        $r[1].DisplayName | Should -Be 'Anna Nowak'
        $r[2].Email | Should -Be 'piotr@x.org'
        $r[2].DisplayName | Should -Be 'Piotr Kowal'
        $r[3].Problem | Should -Be 'Niepoprawny adres e-mail'
        $r[4].Problem | Should -Be 'Adres powtórzony na liście'
    }
    It "zaproszenie z e-mailem: wiadomość, język polski, tylko jedna kopia (limit Graph)" {
        $b = Get-HTGuestInvitationBody -Email ' jan@zew.pl ' -DisplayName 'Jan' -Message 'Witaj' -CcRecipients @('a@firma.pl', 'b@firma.pl')
        $b.invitedUserEmailAddress | Should -Be 'jan@zew.pl'
        $b.invitedUserDisplayName | Should -Be 'Jan'
        $b.sendInvitationMessage | Should -BeTrue
        $b.inviteRedirectUrl | Should -Be 'https://myapps.microsoft.com'
        $b.invitedUserMessageInfo.customizedMessageBody | Should -Be 'Witaj'
        $b.invitedUserMessageInfo.messageLanguage | Should -Be 'pl-PL'
        @($b.invitedUserMessageInfo.ccRecipients).Count | Should -Be 1
        $b.invitedUserMessageInfo.ccRecipients[0].emailAddress.address | Should -Be 'a@firma.pl'
    }
    It "bez e-maila: bez treści wiadomości, własna strona po przyjęciu" {
        $b = Get-HTGuestInvitationBody -Email 'jan@zew.pl' -SendInvitation $false -Message 'x' -RedirectUrl 'https://firma.sharepoint.com/sites/x'
        $b.sendInvitationMessage | Should -BeFalse
        $b.Contains('invitedUserMessageInfo') | Should -BeFalse
        $b.inviteRedirectUrl | Should -Be 'https://firma.sharepoint.com/sites/x'
    }
    It "zaproszenie zwraca konto gościa i link do przyjęcia" {
        Mock -ModuleName GraphAPIM365Users Invoke-HTGraphRequest { [PSCustomObject]@{ invitedUserEmailAddress = 'jan@zew.pl'; status = 'PendingAcceptance'; inviteRedeemUrl = 'https://login/redeem'; invitedUser = [PSCustomObject]@{ id = 'u-1' } } }
        $r = New-HTM365GuestInvitation -Email 'jan@zew.pl' -SendInvitation $false
        $r.UserId | Should -Be 'u-1'
        $r.RedeemUrl | Should -Be 'https://login/redeem'
        $r.Status | Should -Be 'PendingAcceptance'
        Should -Invoke -ModuleName GraphAPIM365Users Invoke-HTGraphRequest -Times 1 -ParameterFilter { $Uri -eq 'invitations' -and $Method -eq 'POST' -and $Body.sendInvitationMessage -eq $false }
    }
}

Describe "Licencje grupowe" {
    It "licencje tylko dla grup zabezpieczeń i grup Microsoft 365 z zabezpieczeniami" {
        Test-HTM365GroupLicensable ([PSCustomObject]@{ Type = 'Zabezpieczeń' }) | Should -BeTrue
        Test-HTM365GroupLicensable ([PSCustomObject]@{ Type = 'Zabezpieczeń (mail)' }) | Should -BeTrue
        Test-HTM365GroupLicensable ([PSCustomObject]@{ Type = 'Dystrybucyjna' }) | Should -BeFalse
        Test-HTM365GroupLicensable ([PSCustomObject]@{ Type = 'Microsoft 365'; SecurityEnabled = $false }) | Should -BeFalse
        Test-HTM365GroupLicensable ([PSCustomObject]@{ Type = 'Microsoft 365'; SecurityEnabled = $true }) | Should -BeTrue
    }
    It "obiekt grupy ma SecurityEnabled" {
        (ConvertTo-HTM365GroupObject ([PSCustomObject]@{ id = 'g'; displayName = 'G'; groupTypes = @('Unified'); securityEnabled = $true; mailEnabled = $true })).SecurityEnabled | Should -BeTrue
    }
    It "treść przypisania: dodawane SKU bez powtórzeń, usuwane osobno" {
        $b = Get-HTGroupLicenseBody -AddSkuIds @('s1', 's1', 's2') -RemoveSkuIds @('s3')
        @($b.addLicenses).Count | Should -Be 2
        $b.addLicenses[0].skuId | Should -Be 's1'
        @($b.addLicenses[0].disabledPlans).Count | Should -Be 0
        $b.removeLicenses | Should -Be @('s3')
    }
    It "bez zmian nie wysyła żądania; zmiana - POST assignLicense grupy" {
        Mock -ModuleName GraphAPIM365Users Invoke-HTGraphRequest { }
        Set-HTM365GroupLicense -Id 'g1'
        Should -Invoke -ModuleName GraphAPIM365Users Invoke-HTGraphRequest -Times 0 -Exactly
        Set-HTM365GroupLicense -Id 'g1' -AddSkuIds @('s1')
        Should -Invoke -ModuleName GraphAPIM365Users Invoke-HTGraphRequest -Times 1 -ParameterFilter { $Uri -eq 'groups/g1/assignLicense' -and $Method -eq 'POST' }
    }
}

Describe "Domeny tenanta" {
    It "wiersz domeny: usługi po polsku, niezweryfikowana na czerwono z podpowiedzią" {
        $r = ConvertTo-HTDomainRow ([PSCustomObject]@{ id = 'firma.pl'; isVerified = $false; isDefault = $false; isInitial = $false; authenticationType = 'Managed'; supportedServices = @() })
        $r.Zweryfikowana | Should -BeFalse
        $r.__flag | Should -Be 'crit'
        $r.Uwagi | Should -Match 'niezweryfikowana'
        $ok = ConvertTo-HTDomainRow ([PSCustomObject]@{ id = 'firma.pl'; isVerified = $true; isDefault = $true; authenticationType = 'Managed'; supportedServices = @('Email', 'OfficeCommunicationsOnline') })
        $ok.Usługi | Should -Be 'poczta, Teams (Skype)'
        $ok.Uwierzytelnianie | Should -Be 'w chmurze'
        $ok.__flag | Should -Be ''
    }
    It "rekordy DNS: wartość zależnie od typu (TXT, MX, CNAME, SRV)" {
        (ConvertTo-HTDomainDnsRow ([PSCustomObject]@{ recordType = 'Txt'; label = 'firma.pl'; text = 'MS=ms123'; ttl = 3600 })).Wartość | Should -Be 'MS=ms123'
        $mx = ConvertTo-HTDomainDnsRow ([PSCustomObject]@{ recordType = 'Mx'; label = 'firma.pl'; mailExchange = 'firma-pl.mail.protection.outlook.com'; preference = 0; supportedService = 'Email' })
        $mx.Typ | Should -Be 'MX'
        $mx.Priorytet | Should -Be 0
        $mx.Usługa | Should -Be 'poczta'
        (ConvertTo-HTDomainDnsRow ([PSCustomObject]@{ recordType = 'CName'; label = 'autodiscover.firma.pl'; canonicalName = 'autodiscover.outlook.com' })).Wartość | Should -Be 'autodiscover.outlook.com'
        $srv = ConvertTo-HTDomainDnsRow ([PSCustomObject]@{ recordType = 'Srv'; label = 'firma.pl'; service = '_sip'; protocol = '_tls'; priority = 100; weight = 1; port = 443; nameTarget = 'sipdir.online.lync.com' })
        $srv.Nazwa | Should -Be '_sip._tls.firma.pl'
        $srv.Wartość | Should -Be '100 1 443 sipdir.online.lync.com'
    }
    It "porównanie z DNS: bez wielkości liter, kropki na końcu i cudzysłowów" {
        Compare-HTDnsRecordValue -Expected 'Autodiscover.Outlook.com' -Actual @('autodiscover.outlook.com.') | Should -BeTrue
        Compare-HTDnsRecordValue -Expected 'MS=ms123' -Actual @('"MS=ms123"', 'v=spf1') | Should -BeTrue
        Compare-HTDnsRecordValue -Expected 'MS=ms123' -Actual @('MS=ms999') | Should -BeFalse
        Compare-HTDnsRecordValue -Expected '' -Actual @('x') | Should -BeFalse
    }
}

Describe "Informacje o witrynie SharePoint (PnP 3.x)" {
    BeforeAll {
        Import-HTTestModule -Name "GraphAPISharePoint"
        # Atrapy z walidacją -Includes jak w PnP.PowerShell 3.x (fragment listy właściwości Site / Web)
        function global:Get-PnPSite { param([ValidateSet('Usage', 'Owner', 'Url', 'ServerRelativeUrl', 'ReadOnly', 'WriteLocked', 'RootWeb', 'Id')][string[]]$Includes, $ErrorAction)
            [PSCustomObject]@{ Url = 'https://firma.sharepoint.com/sites/Kadry'; ReadOnly = $false; WriteLocked = $false; Owner = [PSCustomObject]@{ Title = 'Anna'; Email = 'anna@firma.pl' }; Usage = [PSCustomObject]@{ Storage = 1GB; StoragePercentageUsed = 0.25 } } }
        function global:Get-PnPWeb { param([ValidateSet('Created', 'LastItemModifiedDate', 'Language', 'WebTemplate', 'Description', 'Title', 'RoleAssignments')][string[]]$Includes, $ErrorAction)
            [PSCustomObject]@{ Title = 'Kadry'; Description = ''; WebTemplate = 'GROUP'; Created = (Get-Date '2025-01-01'); LastItemModifiedDate = (Get-Date '2026-10-01') } }
        function global:Get-PnPSiteCollectionAdmin { param($ErrorAction) [PSCustomObject]@{ Title = 'Admin'; Email = 'admin@firma.pl' } }
    }
    AfterAll {
        foreach ($n in 'Get-PnPSite', 'Get-PnPWeb', 'Get-PnPSiteCollectionAdmin', 'Get-PnPTenantSite') { Remove-Item -LiteralPath "Function:$n" -ErrorAction SilentlyContinue }
    }
    It "bez roli administratora SharePoint - opis zamiast limitu i udostępniania, bez błędu" {
        function global:Get-PnPTenantSite { param($Identity, $ErrorAction) throw 'Access denied' }
        $info = Get-HTSPSiteInfo
        $info.'Tytuł' | Should -Be 'Kadry'
        $info.Magazyn.Limit | Should -Match 'administratora'
        $info.Magazyn.'Procent limitu' | Should -Match '25'
        $info.'Udostępnianie zewnętrzne' | Should -Match 'administratora'
    }
    It "z rolą administratora - limit, blokada i udostępnianie z witryny w tenancie" {
        function global:Get-PnPTenantSite { param($Identity, $ErrorAction) [PSCustomObject]@{ StorageQuota = 1024; LockState = 'Unlock'; SharingCapability = 'ExternalUserSharingOnly' } }
        $info = Get-HTSPSiteInfo
        $info.Magazyn.Limit | Should -Be (Format-HTBytes (1024 * 1MB))
        $info.'Stan blokady' | Should -Be 'Unlock'
        $info.'Udostępnianie zewnętrzne' | Should -Be 'ExternalUserSharingOnly'
    }
}

Describe "Zaproszenie gościa - zablokowane w tenancie" {
    It "błąd «Guest invitations not allowed» - opis po polsku, gdzie to włączyć" {
        Mock -ModuleName GraphAPIM365Users Invoke-HTGraphRequest { throw 'Forbidden: Guest invitations not allowed for your company. Contact your company administrator for more details.' }
        { New-HTM365GuestInvitation -Email 'jan@zew.pl' } | Should -Throw '*Ustawienia współpracy zewnętrznej*'
    }
}

Describe "Odwołanie do listy SharePoint (tytuły przetłumaczone)" {
    BeforeAll { Import-HTTestModule -Name "GraphAPISharePoint" }
    It "identyfikator listy, gdy węzeł go zna (obiekt i hashtabela), inaczej tytuł" {
        $id = [guid]::NewGuid().ToString()
        Get-HTSPListRef -Node ([PSCustomObject]@{ ListTitle = 'Biblioteka stylów'; ListId = $id }) | Should -Be $id
        Get-HTSPListRef -Node @{ ListTitle = 'Dokumenty'; ListId = $id } | Should -Be $id
        Get-HTSPListRef -Node ([PSCustomObject]@{ ListTitle = 'Dokumenty' }) | Should -Be 'Dokumenty'
        Get-HTSPListRef -Node @{ ListTitle = 'Dokumenty'; ListId = '' } | Should -Be 'Dokumenty'
        Get-HTSPListId -Node ([PSCustomObject]@{ ListTitle = 'X'; ListId = 'nie-guid' }) | Should -Be ''
    }
}

Describe "Rejestracja MFA i MFA na koncie (per-user)" {
    It "raport Entra ID (P1): data utworzenia, logowanie, Id i stan MFA na koncie" {
        Mock -ModuleName ModulesConnection Invoke-MgGraphRequest {
            if ($Uri -like '*userRegistrationDetails*') { return [PSCustomObject]@{ value = @([PSCustomObject]@{ id = 'u1'; userDisplayName = 'Jan'; userPrincipalName = 'jan@contoso.pl'; isAdmin = $true; isMfaRegistered = $false; methodsRegistered = @() }) } }
            if ($Uri -like '*$batch*') { return [PSCustomObject]@{ responses = @([PSCustomObject]@{ id = 'u1'; status = 200; body = [PSCustomObject]@{ perUserMfaState = 'enforced' } }) } }
            [PSCustomObject]@{ value = @([PSCustomObject]@{ id = 'u1'; displayName = 'Jan'; userPrincipalName = 'jan@contoso.pl'; userType = 'Member'; accountEnabled = $true; createdDateTime = '2024-03-01T10:00:00Z' }) }
        }
        $r = @(Get-HTM365MfaRegistration -PerUserState)[0]
        $r.Id | Should -Be 'u1'
        $r.Utworzono | Should -BeOfType [datetime]
        $r.Logowanie | Should -Be 'Dozwolone'
        $r.'MFA na koncie' | Should -Be 'Wymuszone'
        $r.__flag | Should -Be 'crit'
        Should -Invoke -ModuleName ModulesConnection Invoke-MgGraphRequest -ParameterFilter { $Uri -like 'https://graph.microsoft.com/beta/$batch' -and $Body -like '*authentication/requirements*' }
    }
    It "bez Entra ID P1: metody uwierzytelniania kont (telefon - MFA, samo hasło - brak)" {
        Mock -ModuleName ModulesConnection Invoke-MgGraphRequest {
            if ($Uri -like '*userRegistrationDetails*') { throw 'Tenant does not have a SKU required for this feature' }
            if ($Uri -like '*directoryRoles*') { return [PSCustomObject]@{ value = @() } }
            if ($Uri -like '*$batch*') {
                return [PSCustomObject]@{ responses = @(
                        [PSCustomObject]@{ id = 'u1'; status = 200; body = [PSCustomObject]@{ value = @([PSCustomObject]@{ '@odata.type' = '#microsoft.graph.passwordAuthenticationMethod' }, [PSCustomObject]@{ '@odata.type' = '#microsoft.graph.phoneAuthenticationMethod' }) } }
                        [PSCustomObject]@{ id = 'u2'; status = 200; body = [PSCustomObject]@{ value = @([PSCustomObject]@{ '@odata.type' = '#microsoft.graph.passwordAuthenticationMethod' }) } }
                    ) }
            }
            [PSCustomObject]@{ value = @(
                    [PSCustomObject]@{ id = 'u1'; displayName = 'Anna'; userPrincipalName = 'anna@contoso.pl'; userType = 'Member'; accountEnabled = $true; createdDateTime = '2024-01-01T00:00:00Z' }
                    [PSCustomObject]@{ id = 'u2'; displayName = 'Bartek'; userPrincipalName = 'bartek@contoso.pl'; userType = 'Member'; accountEnabled = $false; createdDateTime = '2025-01-01T00:00:00Z' }
                    [PSCustomObject]@{ id = 'g1'; displayName = 'Gość'; userPrincipalName = 'g#EXT#@contoso.pl'; userType = 'Guest'; accountEnabled = $true; createdDateTime = '2025-01-01T00:00:00Z' }
                ) }
        }
        $rows = @(Get-HTM365MfaRegistration)
        $rows.Count | Should -Be 2
        ($rows | Where-Object UPN -eq 'anna@contoso.pl').'MFA zarejestrowane' | Should -BeTrue
        ($rows | Where-Object UPN -eq 'anna@contoso.pl').Metody | Should -Match 'Telefon'
        ($rows | Where-Object UPN -eq 'bartek@contoso.pl').'MFA zarejestrowane' | Should -BeFalse
        ($rows | Where-Object UPN -eq 'bartek@contoso.pl').Logowanie | Should -Be 'Zablokowane'
    }
    It "zmiana MFA na koncie: PATCH beta authentication/requirements" {
        Mock -ModuleName ModulesConnection Invoke-MgGraphRequest { }
        Set-HTM365PerUserMfaState -Id 'u1' -State enabled
        Should -Invoke -ModuleName ModulesConnection Invoke-MgGraphRequest -Times 1 -ParameterFilter { $Method -eq 'PATCH' -and $Uri -eq 'https://graph.microsoft.com/beta/users/u1/authentication/requirements' -and $Body -match '"perUserMfaState":"enabled"' }
        { Set-HTM365PerUserMfaState -Id 'u1' -State 'on' } | Should -Throw
        Get-HTPerUserMfaStateLabel 'enforced' | Should -Be 'Wymuszone'
        Get-HTPerUserMfaStateLabel '' | Should -Be ''
    }
}

Describe "Raporty użycia Microsoft 365" {
    BeforeAll {
        $script:ActiveCsv = @(
            [PSCustomObject]@{ 'Report Refresh Date' = '2026-12-20'; 'User Principal Name' = 'jan@firma.pl'; 'Display Name' = 'Jan'; 'Is Deleted' = 'False'; 'Has Exchange License' = 'True'; 'Exchange Last Activity Date' = '2026-12-19'; 'OneDrive Last Activity Date' = '2026-11-01'; 'SharePoint Last Activity Date' = ''; 'Teams Last Activity Date' = '2026-12-18'; 'Assigned Products' = 'MICROSOFT 365 BUSINESS STANDARD+MICROSOFT DEFENDER' }
            [PSCustomObject]@{ 'Report Refresh Date' = '2026-12-20'; 'User Principal Name' = 'anna@firma.pl'; 'Display Name' = 'Anna'; 'Is Deleted' = 'False'; 'Has Exchange License' = 'True'; 'Exchange Last Activity Date' = '2026-09-01'; 'OneDrive Last Activity Date' = ''; 'SharePoint Last Activity Date' = ''; 'Teams Last Activity Date' = ''; 'Assigned Products' = 'MICROSOFT 365 BUSINESS BASIC' }
            [PSCustomObject]@{ 'Report Refresh Date' = '2026-12-20'; 'User Principal Name' = 'stary@firma.pl'; 'Display Name' = 'Stary'; 'Is Deleted' = 'True'; 'Has Exchange License' = 'False'; 'Exchange Last Activity Date' = ''; 'OneDrive Last Activity Date' = ''; 'SharePoint Last Activity Date' = ''; 'Teams Last Activity Date' = ''; 'Assigned Products' = '' }
        )
    }

    It "aktywność kont: ostatnia aktywność ze wszystkich usług, dni bez aktywności, licencja bez użycia, bez usuniętych kont" {
        $rows = @(ConvertFrom-HTUsageReportRows -Report 'Active' -Rows $script:ActiveCsv -PeriodDays 30)
        $rows.Count | Should -Be 2
        $jan = $rows | Where-Object { $_.UPN -eq 'jan@firma.pl' }
        $jan.'Ostatnia aktywność' | Should -Be ([datetime]'2026-12-19')
        $jan.'Dni bez aktywności' | Should -Be 1
        $jan.Licencje | Should -Be 'MICROSOFT 365 BUSINESS STANDARD, MICROSOFT DEFENDER'
        $jan.'Poczta - ostatnio' | Should -BeOfType [datetime]
        $jan.Uwagi | Should -Be ''
        $anna = $rows | Where-Object { $_.UPN -eq 'anna@firma.pl' }
        $anna.Uwagi | Should -Match 'licencja bez użycia w ostatnich 30 dniach'
        $anna.__flag | Should -Be 'warn'
        @(ConvertFrom-HTUsageReportRows -Report 'Active' -Rows $script:ActiveCsv -IncludeDeleted).Count | Should -Be 3
    }

    It "skrzynki: rozmiar jako tekst i bajty, procent limitu i skrzynka prawie pełna" {
        $csv = @([PSCustomObject]@{ 'Report Refresh Date' = '2026-12-20'; 'User Principal Name' = 'jan@firma.pl'; 'Display Name' = 'Jan'; 'Is Deleted' = 'False'; 'Storage Used (Byte)' = '52613349376'; 'Prohibit Send Quota (Byte)' = '53687091200'; 'Item Count' = '120000'; 'Has Archive' = 'False'; 'Last Activity Date' = '2026-12-20'; 'Recipient Type' = 'User' })
        $row = @(ConvertFrom-HTUsageReportRows -Report 'Mailbox' -Rows $csv)[0]
        $row.'Zajęte (B)' | Should -Be 52613349376
        $row.Zajęte | Should -Match 'GB'
        $row.'Zajęte (%)' | Should -Be 98
        $row.Uwagi | Should -Match 'skrzynka prawie pełna \(98% limitu wysyłania\)'
        $row.__flag | Should -Be 'crit'
        $row.Archiwum | Should -Be 'Nie'
        $row.Elementy | Should -Be 120000
    }

    It "ukryte nazwy kont są oznaczane" {
        $csv = @([PSCustomObject]@{ 'Report Refresh Date' = '2026-12-20'; 'User Principal Name' = '1A2B3C4D5E6F708192A3B4C5D6E7F801'; 'Display Name' = 'FF00112233445566778899AABBCCDDEE'; 'Is Deleted' = 'False'; 'Last Activity Date' = '2026-12-19'; 'Send Count' = '5' })
        (@(ConvertFrom-HTUsageReportRows -Report 'Email' -Rows $csv)[0]).Uwagi | Should -Match 'nazwa ukryta'
        Test-HTConcealedReportName 'jan@firma.pl' | Should -BeFalse
    }

    It "pobiera CSV raportu przez Graph (plik tymczasowy) z okresem" {
        Mock -ModuleName GraphAPIM365Users Invoke-HTMgGraphRequest {
            $script:UsageUri = $Params.Uri
            [System.IO.File]::WriteAllText($Params.OutputFilePath, ([string][char]0xFEFF) + "Report Refresh Date,User Principal Name,Display Name,Is Deleted,Last Activity Date,Send Count`r`n2026-12-20,jan@firma.pl,Jan,False,2026-12-19,7`r`n", [System.Text.Encoding]::UTF8)
        }
        $rows = @(Get-HTM365UsageReport -Report 'Email' -Period 'D7')
        $script:UsageUri | Should -Match "reports/getEmailActivityUserDetail\(period='D7'\)$"
        $rows.Count | Should -Be 1
        $rows[0].UPN | Should -Be 'jan@firma.pl'
        $rows[0].Wysłane | Should -Be 7
    }
}

Describe "Logi logowań całej organizacji" {
    BeforeAll {
        $script:SignIn = {
            param([string]$Upn, [int]$Code = 0, [string]$Country = 'PL', [string]$App = 'Office 365', [string]$Time = '2026-12-29T10:00:00Z', [string]$Kind = 'Interactive')
            $o = [PSCustomObject]@{
                createdDateTime = $Time; userPrincipalName = $Upn; userDisplayName = ($Upn -split '@')[0]; appDisplayName = $App; resourceDisplayName = 'Microsoft Graph'
                ipAddress = "10.0.0.$Code"; location = [PSCustomObject]@{ city = 'Warszawa'; countryOrRegion = $Country }
                status = [PSCustomObject]@{ errorCode = $Code; failureReason = $(if ($Code) { 'Invalid username or password.' } else { '' }) }
                authenticationRequirement = 'singleFactorAuthentication'; conditionalAccessStatus = 'notApplied'; clientAppUsed = 'Browser'
                deviceDetail = [PSCustomObject]@{ operatingSystem = 'Windows'; browser = 'Edge'; displayName = '' }; riskLevelDuringSignIn = 'none'
            }
            $o | Add-Member -NotePropertyName __kind -NotePropertyValue $Kind
            $o
        }
    }

    It "filtr: okres w UTC, wynik, początek UPN albo pełny UPN, aplikacja, nieinteraktywne; apostrof w nazwie" {
        $now = [datetime]::new(2026, 12, 30, 12, 0, 0, [DateTimeKind]::Utc)
        $f = Get-HTM365SignInLogFilter -Days 7 -Result Failure -User 'jan' -App "O'Brien App" -Kind NonInteractive -Now $now
        $f | Should -Match '^createdDateTime ge 2026-12-23T12:00:00Z'
        $f | Should -Match 'status/errorCode ne 0'
        $f | Should -Match "startswith\(userPrincipalName,'jan'\)"
        $f | Should -Match "startswith\(appDisplayName,'O''Brien App'\)"
        $f | Should -Match "signInEventTypes/any\(t: t eq 'nonInteractiveUser'\)"
        $g = Get-HTM365SignInLogFilter -Days 1 -Result Success -User 'jan@firma.pl' -Now $now
        $g | Should -Match "userPrincipalName eq 'jan@firma.pl'"
        $g | Should -Match 'status/errorCode eq 0'
        $g | Should -Not -Match 'signInEventTypes'
    }

    It "interaktywne (v1.0) i nieinteraktywne (beta) ze stronicowaniem, od najnowszych, z rodzajem" {
        Mock -ModuleName GraphAPIM365Users Invoke-HTMgGraphRequest {
            $uri = [string]$Params.Uri
            if ($uri -eq 'next-page') { return [PSCustomObject]@{ value = @(& $script:SignIn 'b@firma.pl' 0 'PL' 'Teams' '2026-12-29T08:00:00Z') } }
            if ($uri -like 'https://graph.microsoft.com/beta/*') { return [PSCustomObject]@{ value = @(& $script:SignIn 'c@firma.pl' 0 'PL' 'Outlook' '2026-12-29T11:00:00Z') } }
            return [PSCustomObject]@{ value = @((& $script:SignIn 'a@firma.pl' 50126 'PL' 'Office 365' '2026-12-29T09:00:00Z')); '@odata.nextLink' = 'next-page' }
        }
        Mock -ModuleName GraphAPIM365Users Write-Progress { }
        $rows = @(Get-HTM365SignInLog -Days 1 -Kind All)
        $rows.Count | Should -Be 3
        $rows[0].userPrincipalName | Should -Be 'c@firma.pl'
        $rows[0].__kind | Should -Be 'NonInteractive'
        $rows[2].userPrincipalName | Should -Be 'b@firma.pl'
        Should -Invoke -ModuleName GraphAPIM365Users Invoke-HTMgGraphRequest -Times 1 -Exactly -ParameterFilter { $Params.Uri -like 'https://graph.microsoft.com/v1.0/auditLogs/signIns?*' }
        Should -Invoke -ModuleName GraphAPIM365Users Invoke-HTMgGraphRequest -Times 1 -Exactly -ParameterFilter { $Params.Uri -like 'https://graph.microsoft.com/beta/auditLogs/signIns?*nonInteractiveUser*' }
    }

    It "limit wpisów: bez kolejnych stron po osiągnięciu limitu" {
        Mock -ModuleName GraphAPIM365Users Invoke-HTMgGraphRequest { [PSCustomObject]@{ value = @(& $script:SignIn 'a@firma.pl'; & $script:SignIn 'b@firma.pl'); '@odata.nextLink' = 'next-page' } }
        Mock -ModuleName GraphAPIM365Users Write-Progress { }
        Mock -ModuleName GraphAPIM365Users Write-Log { }
        @(Get-HTM365SignInLog -Days 30 -Max 2).Count | Should -Be 2
        Should -Invoke -ModuleName GraphAPIM365Users Invoke-HTMgGraphRequest -Times 1 -Exactly
        Should -Invoke -ModuleName GraphAPIM365Users Write-Log -Times 1 -ParameterFilter { $Message -like '*limit 2*' }
    }

    It "tenant bez Entra ID P1: zrozumiały komunikat" {
        Mock -ModuleName GraphAPIM365Users Invoke-HTMgGraphRequest { throw 'Authentication_RequestFromNonPremiumTenantOrB2CTenant: Neither tenant is B2C or tenant doesn''t have premium license' }
        { Get-HTM365SignInLog -Days 1 } | Should -Throw '*Entra ID P1 lub P2*'
    }

    It "widoki: konta (dużo nieudanych, kilka krajów), wpisy, aplikacje, kraje, błędy" {
        $items = @(
            1..12 | ForEach-Object { & $script:SignIn 'atak@firma.pl' 50126 'RU' 'Office 365' ("2026-12-29T0{0}:00:00Z" -f ($_ % 9)) }
            & $script:SignIn 'atak@firma.pl' 0 'PL'
            & $script:SignIn 'jan@firma.pl' 0 'PL' 'Teams' '2026-12-28T10:00:00Z'
            & $script:SignIn 'jan@firma.pl' 0 'DE' 'Outlook' '2026-12-29T10:00:00Z' 'NonInteractive'
        )
        $accounts = @(ConvertTo-HTSignInLogView -SignIns $items -View Accounts)
        $accounts.Count | Should -Be 2
        $accounts[0].Konto | Should -Be 'atak@firma.pl'
        $accounts[0].Nieudane | Should -Be 12
        $accounts[0].Udane | Should -Be 1
        $accounts[0].__flag | Should -Be 'crit'
        $accounts[0].Uwagi | Should -Match 'dużo nieudanych'
        $accounts[0].'Najczęstszy błąd' | Should -Match '^50126 \(12×\)'
        $jan = $accounts | Where-Object { $_.Konto -eq 'jan@firma.pl' }
        $jan.Kraje | Should -Be 'DE, PL'
        $jan.__flag | Should -Be 'warn'
        $jan.'Ostatnie udane' | Should -BeOfType [datetime]
        $entries = @(ConvertTo-HTSignInLogView -SignIns $items -View Entries)
        $entries.Count | Should -Be 15
        @($entries | Where-Object { $_.Rodzaj -eq 'Nieinteraktywne' }).Count | Should -Be 1
        $entries[0].PSObject.Properties.Name[0..5] -join ',' | Should -Be 'Czas,Użytkownik,Nazwa,Aplikacja,Zasób,Rodzaj'
        @(ConvertTo-HTSignInLogView -SignIns $items -View Errors)[0].Liczba | Should -Be 12
        $countries = @(ConvertTo-HTSignInLogView -SignIns $items -View Countries)
        ($countries | Where-Object { $_.Kraj -eq 'RU' }).__flag | Should -Be 'crit'
        @(ConvertTo-HTSignInLogView -SignIns $items -View Apps)[0].Aplikacja | Should -Be 'Office 365'
        @(ConvertTo-HTSignInLogView -SignIns @() -View Accounts).Count | Should -Be 0
    }
}

Describe "Zestawienie kont (wiersz = konto)" {
    It "jedno konto w wierszu z licencjami, metodami MFA (bez hasła), liczbą grup i pełnymi szczegółami" {
        $detail = [ordered]@{
            'Nazwa wyświetlana' = 'Jan Kowalski'; 'UPN' = 'jan@firma.pl'; 'E-mail' = 'jan@firma.pl'; 'Konto włączone' = $true; 'Typ' = 'Member'; 'Stanowisko' = 'Księgowy'; 'Dział' = 'Finanse'; 'Przełożony' = ''
            'Kontakt'           = [ordered]@{ 'Firma' = 'Firma'; 'Telefon komórkowy' = '+48 600'; 'Lokalizacja użycia' = 'PL' }
            'Konto'             = [ordered]@{ 'Utworzono' = '2024-01-01'; 'Ostatnie logowanie' = '2026-12-29'; 'Ostatnia zmiana hasła' = '2026-10-01'; 'Synchronizacja z AD' = $false }
            'Licencje (1)'      = [ordered]@{ 'Licencje' = @('O365_BUSINESS_PREMIUM') }
            'Metody MFA (2)'    = [ordered]@{ 'Metody' = @('Hasło: ', 'Microsoft Authenticator: iPhone') }
            'Grupy (3)'         = [ordered]@{ 'Członkostwo' = @('A', 'B', 'C') }
        }
        $row = ConvertTo-HTM365UserSummaryRow -Detail $detail
        $row.Konto | Should -Be 'Jan Kowalski'
        $row.'Metody MFA' | Should -Be 'Microsoft Authenticator'
        $row.Grupy | Should -Be 3
        $row.Licencje | Should -Not -BeNullOrEmpty
        $row.__flag | Should -Be ''
        $row.__detail | Should -Be $detail
        $detail['Metody MFA (2)'] = [ordered]@{ 'Metody' = @('Hasło: ') }
        (ConvertTo-HTM365UserSummaryRow -Detail $detail).__flag | Should -Be 'warn'
        $detail['Konto włączone'] = $false
        (ConvertTo-HTM365UserSummaryRow -Detail $detail).__flag | Should -Be 'muted'
    }
}

Describe "Logowanie do Microsoft Graph: sposób logowania i nieudane logowanie" {
    BeforeAll {
        Import-HTTestModule -Name "Config", "GraphAPISharePoint"
        New-HTTestStub -Name "Show-HTConfirm" -Parameters "Title", "ConfirmText", "Message"
        New-HTTestStub -Name "Show-HTWarning" -Parameters "Title", "Text"
    }
    AfterEach {
        Remove-Item -LiteralPath Function:\global:Connect-MgGraph -ErrorAction SilentlyContinue
        $Global:LoginMethod = $null
    }
    AfterAll { Remove-Item -LiteralPath Function:\global:Show-HTConfirm, Function:\global:Show-HTWarning -ErrorAction SilentlyContinue }

    It "sposób logowania: okno Windows, kod (Graph 2.34+ bez własnej aplikacji), przeglądarka z własną aplikacją albo starszym modułem" {
        Get-HTGraphLoginMode -Method 'Wam' -ClientId '' -GraphVersion '2.41.0' -Windows $true | Should -Be 'Wam'
        Get-HTGraphLoginMode -Method 'Browser' -ClientId '' -GraphVersion '2.41.0' -Windows $true | Should -Be 'DeviceCode'
        Get-HTGraphLoginMode -Method 'Browser' -ClientId '11111111-2222-3333-4444-555555555555' -GraphVersion '2.41.0' -Windows $true | Should -Be 'Browser'
        Get-HTGraphLoginMode -Method 'Browser' -ClientId '' -GraphVersion '2.25.0' -Windows $true | Should -Be 'Browser'
        Get-HTGraphLoginMode -Method 'Wam' -ClientId '' -GraphVersion '2.41.0' -Windows $false | Should -Be 'Browser'
    }

    It "parametry: kod w przeglądarce, własna aplikacja, podpowiedź konta tylko gdy moduł ją obsługuje" {
        New-HTTestStub -Name 'Connect-MgGraph' -Parameters 'Scopes', 'TenantId', 'ClientId', 'ContextScope', 'LoginHint' -Switches 'NoWelcome', 'UseDeviceCode'
        $p = Get-HTGraphConnectParams -Scopes 'User.Read.All' -ClientId 'abc' -LoginHint 'admin@firma.pl'
        $p.ClientId | Should -Be 'abc'
        $p.LoginHint | Should -Be 'admin@firma.pl'
        $p.ContainsKey('UseDeviceCode') | Should -BeFalse
        $d = Get-HTGraphConnectParams -Scopes 'User.Read.All' -DeviceCode -LoginHint 'admin@firma.pl'
        $d.UseDeviceCode | Should -BeTrue
        $d.ContainsKey('LoginHint') | Should -BeFalse
        New-HTTestStub -Name 'Connect-MgGraph' -Parameters 'Scopes', 'TenantId', 'ContextScope' -Switches 'NoWelcome'
        (Get-HTGraphConnectParams -Scopes 'User.Read.All' -LoginHint 'admin@firma.pl').ContainsKey('LoginHint') | Should -BeFalse
    }

    It "błąd logowania (anulowane, brak zgody) odróżniony od błędu odpowiedzi Graph" {
        Test-HTGraphAuthFailure ([System.Exception]::new('InteractiveBrowserCredential authentication failed: User canceled authentication.')) | Should -BeTrue
        Test-HTGraphAuthFailure ([System.InvalidOperationException]::new('Błąd', [System.Exception]::new('AADSTS65001: The user or administrator has not consented'))) | Should -BeTrue
        Test-HTGraphAuthFailure ([System.Exception]::new('Response status code does not indicate success: Forbidden (Forbidden).')) | Should -BeFalse
    }

    It "Exchange: okno Windows (WAM) z ustawienia - bez -DisableWAM" {
        New-HTTestStub -Name "Connect-ExchangeOnline" -Parameters "ShowBanner", "ShowProgress", "DisableWAM"
        $Global:LoginMethod = 'Wam'
        (Get-HTExchangeConnectParams).ContainsKey('DisableWAM') | Should -BeFalse
        $Global:LoginMethod = 'Browser'
        (Get-HTExchangeConnectParams).DisableWAM | Should -BeTrue
        Remove-Item -LiteralPath Function:\global:Connect-ExchangeOnline -ErrorAction SilentlyContinue
    }

    It "dodatkowe uprawnienia: nieudane logowanie nie zapisuje ich w ustawieniach (i usuwa zapisane wcześniej), propozycja połączenia bez nich" {
        $Global:GraphScopes = @('User.ReadWrite.All', 'Policy.Read.All')
        $Global:ConnectedToGraphAPI = $true
        Mock -ModuleName ModulesConnection Get-MgContext { [PSCustomObject]@{ AuthType = 'Delegated'; Scopes = @('User.ReadWrite.All'); TenantId = 'tenant-1'; Account = 'admin@firma.pl' } }
        Mock -ModuleName ModulesConnection Show-HTConfirm { $true }
        Mock -ModuleName ModulesConnection Set-HTConfigValue { }
        Mock -ModuleName ModulesConnection Write-Log { }
        Mock -ModuleName ModulesConnection Connect-Module { param($Name, $TenantId, $ExtraScopes) if (@($ExtraScopes).Count) { $Global:ConnectedToGraphAPI = $false; return $false }; return $true }
        Assert-HTGraphScopes -Scopes 'Policy.Read.All' -Feature 'Dostęp warunkowy' | Should -BeFalse
        $Global:GraphScopes | Should -Not -Contain 'Policy.Read.All'
        Should -Invoke -ModuleName ModulesConnection Set-HTConfigValue -Times 1 -Exactly -ParameterFilter { $Name -eq 'GraphScopes' -and @($Value) -notcontains 'Policy.Read.All' }
        Should -Invoke -ModuleName ModulesConnection Connect-Module -Times 1 -Exactly -ParameterFilter { $TenantId -eq 'tenant-1' -and $null -eq $ExtraScopes }
        Should -Invoke -ModuleName ModulesConnection Show-HTConfirm -Times 2 -Exactly
    }

    It "dodatkowe uprawnienia: po udanym logowaniu zapisane w ustawieniach" {
        $Global:GraphScopes = @('User.ReadWrite.All')
        $Global:ConnectedToGraphAPI = $true
        $script:granted = @('User.ReadWrite.All')
        Mock -ModuleName ModulesConnection Get-MgContext { [PSCustomObject]@{ AuthType = 'Delegated'; Scopes = $script:granted; TenantId = 'tenant-1'; Account = 'admin@firma.pl' } }
        Mock -ModuleName GraphAPISharePoint Get-MgContext { [PSCustomObject]@{ AuthType = 'Delegated'; Scopes = $script:granted; TenantId = 'tenant-1'; Account = 'admin@firma.pl' } }
        Mock -ModuleName ModulesConnection Show-HTConfirm { $true }
        Mock -ModuleName ModulesConnection Set-HTConfigValue { }
        Mock -ModuleName ModulesConnection Connect-Module { $script:granted = @('User.ReadWrite.All', 'Policy.Read.All'); $true }
        Assert-HTGraphScopes -Scopes 'Policy.Read.All' -Feature 'Dostęp warunkowy' | Should -BeTrue
        $Global:GraphScopes | Should -Contain 'Policy.Read.All'
        Should -Invoke -ModuleName ModulesConnection Set-HTConfigValue -Times 1 -Exactly -ParameterFilter { $Name -eq 'GraphScopes' -and @($Value) -contains 'Policy.Read.All' }
    }
}

Describe "Przegląd logowań: wnioski «Wymaga uwagi» i liczby" {
    BeforeAll {
        $script:Si = {
            param([string]$Upn, [int]$Code = 0, [string]$Time = '2026-12-29T10:00:00Z', [string]$Country = 'PL', [string]$Client = 'Browser', [string]$Auth = 'multiFactorAuthentication', [string]$Risk = 'none', [string]$Ca = 'success', [string]$Ip = '10.0.0.1')
            [PSCustomObject]@{
                createdDateTime = $Time; userPrincipalName = $Upn; userDisplayName = ($Upn -split '@')[0]; appDisplayName = 'Office 365'; resourceDisplayName = 'Graph'; ipAddress = $Ip
                location = [PSCustomObject]@{ city = 'X'; countryOrRegion = $Country }; status = [PSCustomObject]@{ errorCode = $Code; failureReason = '' }
                authenticationRequirement = $Auth; conditionalAccessStatus = $Ca; clientAppUsed = $Client; riskLevelDuringSignIn = $Risk; riskState = 'none'
                deviceDetail = [PSCustomObject]@{ operatingSystem = 'Windows'; browser = 'Edge'; displayName = '' }; __kind = 'Interactive'
            }
        }
    }

    It "atak na hasło, udane logowanie po serii nieudanych, kraje, starszy protokół, ryzyko, bez MFA, dostęp warunkowy" {
        $items = @(
            # atak: 12 nieudanych (50126) z rosyjskiego IP, potem udane - odgadnięte hasło
            1..12 | ForEach-Object { & $script:Si 'ofiara@firma.pl' 50126 ("2026-12-29T08:{0:00}:00Z" -f $_) 'RU' 'Browser' 'singleFactorAuthentication' 'none' 'notApplied' '203.0.113.5' }
            & $script:Si 'ofiara@firma.pl' 0 '2026-12-29T08:30:00Z' 'RU' 'Browser' 'singleFactorAuthentication' 'none' 'notApplied' '203.0.113.5'
            & $script:Si 'jan@firma.pl' 0 '2026-12-28T10:00:00Z' 'PL'
            & $script:Si 'jan@firma.pl' 0 '2026-12-29T10:00:00Z' 'US'
            & $script:Si 'skaner@firma.pl' 0 '2026-12-29T07:00:00Z' 'PL' 'Authenticated SMTP' 'singleFactorAuthentication'
            & $script:Si 'ryzyko@firma.pl' 0 '2026-12-29T09:00:00Z' 'PL' 'Browser' 'multiFactorAuthentication' 'high'
            & $script:Si 'blok@firma.pl' 53003 '2026-12-29T09:30:00Z' 'PL' 'Browser' 'multiFactorAuthentication' 'none' 'failure'
        )
        $f = @(ConvertTo-HTSignInLogView -SignIns $items -View Findings)
        $kinds = @($f | ForEach-Object { "$($_.Konto)|$($_.Problem)" })
        $kinds | Should -Contain 'ofiara@firma.pl|Dużo nieudanych logowań'
        $kinds | Should -Contain 'ofiara@firma.pl|Udane logowanie po serii nieudanych'
        $kinds | Should -Contain 'jan@firma.pl|Udane logowania z kilku krajów'
        $kinds | Should -Contain 'skaner@firma.pl|Starszy protokół (bez MFA)'
        $kinds | Should -Contain 'ryzyko@firma.pl|Ryzykowne logowanie'
        $kinds | Should -Contain 'blok@firma.pl|Zablokowane przez dostęp warunkowy'
        $kinds | Should -Contain 'ofiara@firma.pl|Logowanie bez MFA'
        $f[0].__flag | Should -Be 'crit'
        $f[-1].__flag | Should -Be 'info'
        ($f | Where-Object { $_.Problem -eq 'Udane logowanie po serii nieudanych' }).Szczegóły | Should -Match 'po 12 nieudanych próbach'
        ($f | Where-Object { $_.Problem -eq 'Ryzykowne logowanie' }).__flag | Should -Be 'crit'
        @($f | Where-Object { $_.Problem -eq 'Udane logowanie po serii nieudanych' -and $_.Konto -ne 'ofiara@firma.pl' }).Count | Should -Be 0

        $s = Get-HTSignInStats -SignIns $items -Findings $f
        $s.Total | Should -Be 18
        $s.Failed | Should -Be 13
        $s.FailedPercent | Should -Be 72
        $s.Accounts | Should -Be 5
        $s.NoMfaAccounts | Should -Be 2
        $s.Legacy | Should -Be 1
        $s.Risky | Should -Be 1
        $s.CaBlocked | Should -Be 1
        $s.AttentionAccounts | Should -Be 4
        $s.Critical | Should -BeGreaterOrEqual 3
    }

    It "bez logowań - puste wnioski i zera" {
        @(ConvertTo-HTSignInLogView -SignIns @() -View Findings).Count | Should -Be 0
        $s = Get-HTSignInStats -SignIns @() -Findings @()
        $s.Total | Should -Be 0
        $s.FailedPercent | Should -Be 0
    }
}

Describe "Intune: analiza zasad grupy (raporty GPO)" {
    BeforeAll {
        $script:Reports = @(
            [PSCustomObject]@{ id = 'r1'; displayName = 'Mapowanie dysków'; groupPolicyObjectId = '{AAAAAAAA-1111-2222-3333-444444444444}'; ouDistinguishedName = 'OU=Komputery,DC=firma,DC=local'; totalSettingsCount = 12; supportedSettingsPercent = 75; migrationReadiness = 'partial'; targetedInActiveDirectory = $true }
            [PSCustomObject]@{ id = 'r2'; displayName = 'Stara zasada'; groupPolicyObjectId = 'bbbbbbbb-1111-2222-3333-444444444444'; totalSettingsCount = 3; supportedSettingsPercent = 100; migrationReadiness = 'complete'; targetedInActiveDirectory = $false }
            [PSCustomObject]@{ id = 'r3'; displayName = 'Spoza listy'; groupPolicyObjectId = 'cccccccc-1111-2222-3333-444444444444' }
        )
    }

    It "lista GPO z pliku: kolumny po polsku albo z Get-GPO, Id z {} i bez, Aktywna Tak/Nie, wiersze bez Id pominięte" {
        $csv = Join-Path $TestDrive 'lista.csv'
        Set-Content -LiteralPath $csv -Encoding utf8 -Value @('Nazwa;Aktywna;Id', 'Mapowanie dysków;Tak;aaaaaaaa-1111-2222-3333-444444444444', 'Stara zasada;False;{BBBBBBBB-1111-2222-3333-444444444444}', 'Zła;Nie;brak-id')
        $list = Import-HTGpoList -Path $csv
        $list.Count | Should -Be 2
        $list.Inactive | Should -Be 1
        $list.Invalid.Count | Should -Be 1
        $list.Map['bbbbbbbb-1111-2222-3333-444444444444'].Active | Should -BeFalse
        $en = Join-Path $TestDrive 'gpo.csv'
        Set-Content -LiteralPath $en -Encoding utf8 -Value @('DisplayName,Id,GpoStatus', 'A,{AAAAAAAA-1111-2222-3333-444444444444},AllSettingsDisabled', 'B,bbbbbbbb-1111-2222-3333-444444444444,UserSettingsDisabled')
        $l2 = Import-HTGpoList -Path $en
        $l2.Map['aaaaaaaa-1111-2222-3333-444444444444'].Active | Should -BeFalse
        $l2.Map['bbbbbbbb-1111-2222-3333-444444444444'].Active | Should -BeTrue
        $bad = Join-Path $TestDrive 'bad.csv'
        Set-Content -LiteralPath $bad -Encoding utf8 -Value @('Nazwa;Id', 'X;aaaaaaaa-1111-2222-3333-444444444444')
        { Import-HTGpoList -Path $bad } | Should -Throw '*Aktywna*'
    }

    It "dopasowanie raportów do listy: nieaktywna - do usunięcia, spoza listy - wyszarzona, bez listy - bez stanu" {
        $csv = Join-Path $TestDrive 'lista2.csv'
        Set-Content -LiteralPath $csv -Encoding utf8 -Value @('Nazwa;Aktywna;Id', 'Mapowanie dysków;Tak;{aaaaaaaa-1111-2222-3333-444444444444}', 'Stara zasada;Nie;BBBBBBBB-1111-2222-3333-444444444444')
        $rows = @(ConvertTo-HTGpoAnalyticsRows -Reports $script:Reports -GpoList (Import-HTGpoList -Path $csv))
        $rows[0].'Id GPO' | Should -Be 'aaaaaaaa-1111-2222-3333-444444444444'
        $rows[0].'Stan wg listy' | Should -Be 'GPO aktywna'
        $rows[0].__inactive | Should -BeFalse
        $rows[1].'Stan wg listy' | Should -Be 'GPO nieaktywna - do usunięcia'
        $rows[1].__inactive | Should -BeTrue
        $rows[1].__flag | Should -Be 'warn'
        $rows[2].'Stan wg listy' | Should -Be 'Brak na liście GPO'
        $rows[2].__flag | Should -Be 'muted'
        $plain = @(ConvertTo-HTGpoAnalyticsRows -Reports $script:Reports)
        $plain[1].'Stan wg listy' | Should -Be ''
        $plain[1].__inactive | Should -BeFalse
    }

    It "pobieranie ze stronicowaniem (beta) i usuwanie: 429 - ponowienie, 404 - już usunięty, 403 - komunikat o uprawnieniach" {
        Mock -ModuleName GraphAPIIntune Invoke-HTGraphRequest { $script:Reports } -ParameterFilter { $Method -ne 'DELETE' }
        @(Get-HTGpoAnalyticsReports).Count | Should -Be 3
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphRequest -Times 1 -Exactly -ParameterFilter { $Uri -eq 'deviceManagement/groupPolicyMigrationReports' -and $Beta -and $All }

        $script:calls = 0
        Mock -ModuleName GraphAPIIntune Start-Sleep { }
        Mock -ModuleName GraphAPIIntune Invoke-HTGraphRequest { $script:calls++; if ($script:calls -lt 3) { throw 'Response status code does not indicate success: 429 (Too Many Requests).' } } -ParameterFilter { $Method -eq 'DELETE' }
        Remove-HTGpoAnalyticsReport -Id 'r2' | Should -Be 'Usunięto'
        $script:calls | Should -Be 3
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphRequest -ParameterFilter { $Method -eq 'DELETE' -and $Beta -and $Uri -eq 'deviceManagement/groupPolicyMigrationReports/r2' }

        Mock -ModuleName GraphAPIIntune Invoke-HTGraphRequest { throw 'Response status code does not indicate success: NotFound (Not Found).' } -ParameterFilter { $Method -eq 'DELETE' }
        Remove-HTGpoAnalyticsReport -Id 'r9' | Should -Be 'Już usunięty'
        Mock -ModuleName GraphAPIIntune Invoke-HTGraphRequest { throw 'Response status code does not indicate success: Forbidden (Forbidden).' } -ParameterFilter { $Method -eq 'DELETE' }
        { Remove-HTGpoAnalyticsReport -Id 'r1' } | Should -Throw '*Intune Administrator*'
    }
}

Describe "Intune: stan migracji z hybrydy do Entra ID" {
    BeforeAll {
        $now = (Get-Date).ToUniversalTime()
        $recent = $now.AddDays(-2).ToString('o')
        $old = $now.AddDays(-200).ToString('o')
        $script:Entra = @(
            [PSCustomObject]@{ id = 'e1'; deviceId = 'D1'; displayName = 'PC-HYB-NOINTUNE'; operatingSystem = 'Windows'; operatingSystemVersion = '10.0.19045'; trustType = 'ServerAd'; accountEnabled = $true; approximateLastSignInDateTime = $recent }
            [PSCustomObject]@{ id = 'e2'; deviceId = 'd2'; displayName = 'PC-HYB-INTUNE'; operatingSystem = 'Windows'; trustType = 'ServerAd'; accountEnabled = $true; approximateLastSignInDateTime = $recent }
            [PSCustomObject]@{ id = 'e3'; deviceId = 'd3'; displayName = 'PC-HYB-READY'; operatingSystem = 'Windows'; trustType = 'ServerAd'; accountEnabled = $true; approximateLastSignInDateTime = $recent }
            [PSCustomObject]@{ id = 'e4'; deviceId = 'd4'; displayName = 'PC-ENTRA'; operatingSystem = 'Windows'; trustType = 'AzureAd'; accountEnabled = $true; approximateLastSignInDateTime = $recent }
            [PSCustomObject]@{ id = 'e5'; deviceId = 'd5'; displayName = 'PC-STARY'; operatingSystem = 'Windows'; trustType = 'ServerAd'; accountEnabled = $true; approximateLastSignInDateTime = $old }
        )
        $script:Intune = @(
            [PSCustomObject]@{ id = 'm2'; deviceName = 'PC-HYB-INTUNE'; azureADDeviceId = 'D2'; complianceState = 'compliant'; lastSyncDateTime = $recent; serialNumber = 'SN2'; managementAgent = 'configurationManagerClientMdm'; operatingSystem = 'Windows' }
            [PSCustomObject]@{ id = 'm3'; deviceName = 'PC-HYB-READY'; azureADDeviceId = 'd3'; complianceState = 'noncompliant'; lastSyncDateTime = $recent; serialNumber = 'SN3'; managementAgent = 'mdm'; operatingSystem = 'Windows' }
            [PSCustomObject]@{ id = 'm4'; deviceName = 'PC-ENTRA'; azureADDeviceId = 'd4'; complianceState = 'compliant'; lastSyncDateTime = $recent; serialNumber = 'SN4'; managementAgent = 'mdm'; operatingSystem = 'Windows' }
        )
        $script:Autopilot = @(
            [PSCustomObject]@{ id = 'a3'; serialNumber = 'sn3'; groupTag = 'Fala1'; deploymentProfileAssignmentStatus = 'assignedUnkownSyncState' }
            [PSCustomObject]@{ id = 'a4'; serialNumber = 'SN4'; azureActiveDirectoryDeviceId = 'd4'; groupTag = 'Fala1'; deploymentProfileAssignmentStatus = 'assigned' }
            [PSCustomObject]@{ id = 'a9'; serialNumber = 'SN9'; displayName = ''; deploymentProfileAssignmentStatus = 'notAssigned' }
        )
    }

    It "etapy: hybryda bez Intune, w Intune bez Autopilot, gotowa (Autopilot po numerze seryjnym), zmigrowana, tylko w Autopilot, nieaktywna" {
        $rows = @(ConvertTo-HTMigrationRows -Entra $script:Entra -Intune $script:Intune -Autopilot $script:Autopilot -StaleDays 90)
        $rows.Count | Should -Be 6
        $by = @{}; foreach ($r in $rows) { $by[$(if ($r.Komputer) { $r.Komputer } else { $r.'Numer seryjny' })] = $r }
        $by['PC-HYB-NOINTUNE'].'Etap migracji' | Should -Be '1. Hybryda bez Intune'
        $by['PC-HYB-NOINTUNE'].__flag | Should -Be 'warn'
        $by['PC-HYB-INTUNE'].'Etap migracji' | Should -Be '2. Hybryda w Intune - brak w Autopilot'
        $by['PC-HYB-INTUNE'].Zarządzanie | Should -Be 'Intune + ConfigMgr'
        $by['PC-HYB-READY'].'Etap migracji' | Should -Be '3. Hybryda w Autopilot - gotowa do migracji'
        $by['PC-HYB-READY'].'Group tag' | Should -Be 'Fala1'
        $by['PC-HYB-READY'].Uwagi | Should -Match 'niezgodny'
        $by['PC-ENTRA'].'Etap migracji' | Should -Be '4. Entra ID w Intune - zmigrowany'
        $by['PC-ENTRA'].__flag | Should -Be 'ok'
        $by['SN9'].'Etap migracji' | Should -Be 'Tylko w Autopilot (czeka na instalację)'
        $by['SN9'].Uwagi | Should -Match 'Autopilot bez profilu'
        $by['PC-STARY'].__stale | Should -BeTrue
        $by['PC-STARY'].__flag | Should -Be 'muted'
        $by['PC-HYB-READY'].__intuneId | Should -Be 'm3'
    }

    It "liczby: komputery aktywne, w Intune i w Autopilot (%), gotowe, zmigrowane, nieaktywne" {
        $s = Get-HTMigrationStats -Rows @(ConvertTo-HTMigrationRows -Entra $script:Entra -Intune $script:Intune -Autopilot $script:Autopilot -StaleDays 90)
        $s.Computers | Should -Be 4
        $s.Hybrid | Should -Be 3
        $s.Entra | Should -Be 1
        $s.InIntunePct | Should -Be 75
        $s.InAutopilotPct | Should -Be 50
        $s.Ready | Should -Be 1
        $s.Migrated | Should -Be 1
        $s.NoIntune | Should -Be 1
        $s.Stale | Should -Be 1
        $s.AutopilotOnly | Should -Be 1
    }

    It "pobieranie: urządzenia Entra (v1.0), Intune (beta - rodzaj dołączenia i agent), Autopilot; filtr Windows" {
        Mock -ModuleName GraphAPIIntune Invoke-HTGraphRequest {
            if ($Uri -like 'devices*') { return @([PSCustomObject]@{ deviceId = 'x'; operatingSystem = 'Windows' }, [PSCustomObject]@{ deviceId = 'y'; operatingSystem = 'iOS' }) }
            if ($Uri -like 'deviceManagement/managedDevices*') { return @([PSCustomObject]@{ id = 'm'; operatingSystem = 'Android' }) }
            return @()
        }
        $src = Get-HTMigrationSourceData -WindowsOnly
        $src.Entra.Count | Should -Be 1
        $src.Intune.Count | Should -Be 0
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphRequest -Times 1 -Exactly -ParameterFilter { $Uri -like 'deviceManagement/managedDevices*joinType*' -and $Beta -and $All }
    }
}

Describe "Intune: ustawienia z GPO do przeniesienia" {
    It "ustawienia z oceną obsługi w Intune, zakres, CSP, rozszerzenia nieobsługiwane; liczby" {
        $report = [PSCustomObject]@{ id = 'r1'; displayName = 'Zabezpieczenia'; groupPolicyObjectId = '{AAAAAAAA-1111-2222-3333-444444444444}' }
        $settings = @(
            [PSCustomObject]@{ settingCategory = 'Windows Components/BitLocker'; settingName = 'Require additional authentication'; settingValue = '1'; settingValueDisplay = 'Enabled'; settingScope = 'device'; mdmSupportedState = 'supported'; mdmCspName = 'BitLocker'; mdmMinimumOSVersion = 17763; settingType = 'policy' }
            [PSCustomObject]@{ settingCategory = 'Internet Explorer'; settingName = 'Stara opcja IE'; settingValue = '0'; settingScope = 'user'; mdmSupportedState = 'deprecated'; settingType = 'policy' }
            [PSCustomObject]@{ settingCategory = 'System'; settingName = 'Nieobsługiwane'; settingValue = '5'; settingValueDisplayUnits = 'min'; settingScope = 'device'; mdmSupportedState = 'unsupported'; settingType = 'policy' }
        )
        $ext = @([PSCustomObject]@{ extensionType = 'Drive Maps'; nodeName = 'Z:'; namespaceUrl = 'http://www.microsoft.com/GroupPolicy/Settings/DriveMaps'; settingScope = 'user' })
        $rows = @(ConvertTo-HTGpoSettingRows -Report $report -Settings $settings -Extensions $ext)
        $rows.Count | Should -Be 4
        $rows[0].'Obsługa w Intune' | Should -Be 'Obsługiwane'
        $rows[0].Wartość | Should -Be 'Enabled'
        $rows[0].Zakres | Should -Be 'Komputer'
        $rows[0].'CSP (Intune)' | Should -Be 'BitLocker'
        $rows[0].'Id GPO' | Should -Be 'aaaaaaaa-1111-2222-3333-444444444444'
        $rows[1].__flag | Should -Be 'muted'
        $rows[2].Wartość | Should -Be '5 min'
        $rows[2].__flag | Should -Be 'warn'
        $rows[3].Ustawienie | Should -Be 'Drive Maps: Z:'
        $rows[3].'Obsługa w Intune' | Should -Be 'Nieobsługiwane (rozszerzenie)'
        $s = Get-HTGpoSettingStats -Rows $rows
        $s.Gpo | Should -Be 1
        $s.Settings | Should -Be 4
        $s.Supported | Should -Be 1
        $s.SupportedPct | Should -Be 25
        $s.Unsupported | Should -Be 2
        $s.Deprecated | Should -Be 1
    }
    It "pobieranie ustawień i rozszerzeń raportu (beta, stronicowanie)" {
        Mock -ModuleName GraphAPIIntune Invoke-HTGraphRequest { @() }
        Get-HTGpoSettingMappings -ReportId 'r 1' | Out-Null
        Get-HTGpoUnsupportedExtensions -ReportId 'r1' | Out-Null
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphRequest -Times 1 -Exactly -ParameterFilter { $Uri -eq 'deviceManagement/groupPolicyMigrationReports/r%201/groupPolicySettingMappings' -and $Beta -and $All }
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphRequest -Times 1 -Exactly -ParameterFilter { $Uri -like '*/r1/unsupportedGroupPolicyExtensions' -and $Beta }
    }
}

Describe "Intune: profile i zasady (przypisania i wyniki)" {
    It "wiersz zasady: przypisane i wykluczone grupy, wszystkie urządzenia, wyniki, wyróżnienia" {
        $policy = [PSCustomObject]@{
            id = 'p1'; displayName = 'Wi-Fi biuro'; '@odata.type' = '#microsoft.graph.windows10WiFiConfiguration'; lastModifiedDateTime = '2026-12-01T10:00:00Z'
            assignments = @(
                [PSCustomObject]@{ target = [PSCustomObject]@{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = 'g1' } }
                [PSCustomObject]@{ target = [PSCustomObject]@{ '@odata.type' = '#microsoft.graph.exclusionGroupAssignmentTarget'; groupId = 'g2' } }
                [PSCustomObject]@{ target = [PSCustomObject]@{ '@odata.type' = '#microsoft.graph.allDevicesAssignmentTarget' } }
            )
        }
        $status = [PSCustomObject]@{ successCount = 40; errorCount = 2; failedCount = 1; conflictCount = 0; pendingCount = 3; notApplicableCount = 5 }
        $row = ConvertTo-HTIntunePolicyRow -Policy $policy -Kind 'Profil konfiguracji' -GroupNames @{ g1 = 'Komputery - fala 1'; g2 = 'Serwery' } -Status $status -Base 'deviceManagement/deviceConfigurations'
        $row.Platforma | Should -Be 'Windows'
        $row.Przypisano | Should -Be 'Komputery - fala 1, Wszystkie urządzenia'
        $row.Wykluczono | Should -Be 'Serwery'
        $row.Sukces | Should -Be 40
        $row.Błąd | Should -Be 3
        $row.__flag | Should -Be 'warn'
        $status.conflictCount = 2
        (ConvertTo-HTIntunePolicyRow -Policy $policy -Kind 'x' -Status $status).__flag | Should -Be 'crit'
        $catalog = [PSCustomObject]@{ id = 'c1'; name = 'BitLocker (katalog)'; platforms = 'windows10'; assignments = @() }
        $c = ConvertTo-HTIntunePolicyRow -Policy $catalog -Kind 'Katalog ustawień' -NameProperty 'name'
        $c.Nazwa | Should -Be 'BitLocker (katalog)'
        $c.Platforma | Should -Be 'Windows'
        $c.Sukces | Should -BeNullOrEmpty
        $c.__flag | Should -Be 'muted'
    }
    It "przegląd: wszystkie źródła zasad, filtr platformy, nazwy grup i wyniki w zapytaniu zbiorczym" {
        function global:Resolve-HTDirectoryObjectNames { param([string[]]$Ids) }
        Mock -ModuleName GraphAPIIntune Write-Progress { }
        Mock -ModuleName GraphAPIIntune Resolve-HTDirectoryObjectNames { @{ g1 = 'Fala 1' } }
        Mock -ModuleName GraphAPIIntune Invoke-HTGraphBatch { @{ '0' = @{ Status = 200; Body = [PSCustomObject]@{ successCount = 5; errorCount = 0; conflictCount = 0 } } } }
        Mock -ModuleName GraphAPIIntune Invoke-HTGraphRequest {
            if ($Uri -like 'deviceManagement/deviceConfigurations*') { return @([PSCustomObject]@{ id = 'p1'; displayName = 'Win'; '@odata.type' = '#microsoft.graph.windows10GeneralConfiguration'; assignments = @([PSCustomObject]@{ target = [PSCustomObject]@{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = 'g1' } }) }, [PSCustomObject]@{ id = 'p2'; displayName = 'iPhone'; '@odata.type' = '#microsoft.graph.iosGeneralDeviceConfiguration'; assignments = @() }) }
            return @()
        }
        try { $rows = @(Get-HTIntunePolicyOverview -Platform 'Windows') } finally { Remove-Item Function:\global:Resolve-HTDirectoryObjectNames -ErrorAction SilentlyContinue }
        $rows.Count | Should -Be 1
        $rows[0].Przypisano | Should -Be 'Fala 1'
        $rows[0].Sukces | Should -Be 5
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphRequest -ParameterFilter { $Uri -like 'deviceManagement/configurationPolicies*' -and $Beta }
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphBatch -Times 1 -Exactly -ParameterFilter { $Requests[0].Url -eq 'deviceManagement/deviceConfigurations/p1/deviceStatusOverview' }
    }
}

Describe "Intune: grupy urządzeń na fale migracji" {
    It "reguła członkostwa z warunków (Windows, hybryda, group tag, prefiks, Intune) bez cudzysłowów z wartości" {
        New-HTDeviceGroupRule -WindowsOnly -Join ServerAd | Should -Be '(device.deviceOSType -eq "Windows") and (device.deviceTrustType -eq "ServerAD")'
        $rule = New-HTDeviceGroupRule -GroupTag 'Fala"1' -NamePrefix 'PC-' -IntuneManaged
        $rule | Should -Be '(device.devicePhysicalIds -any (_ -eq "[OrderID]:Fala1")) and (device.displayName -startsWith "PC-") and (device.deviceManagementAppId -eq "0000000a-0000-0000-c000-000000000000")'
        New-HTDeviceGroupRule -AutopilotOnly -Join AzureAd | Should -Be '(device.deviceTrustType -eq "AzureAD") and (device.devicePhysicalIds -any (_ -startsWith "[ZTDId]"))'
        { New-HTDeviceGroupRule } | Should -Throw
    }
    It "podgląd członków: te same warunki na danych urządzeń Entra ID" {
        $devices = @(
            [PSCustomObject]@{ id = '1'; displayName = 'PC-001'; operatingSystem = 'Windows'; trustType = 'ServerAd'; isManaged = $true; accountEnabled = $true; physicalIds = @('[ZTDId]:abc', '[OrderID]:Fala1') }
            [PSCustomObject]@{ id = '2'; displayName = 'pc-002'; operatingSystem = 'Windows'; trustType = 'ServerAd'; isManaged = $false; accountEnabled = $true; physicalIds = @() }
            [PSCustomObject]@{ id = '3'; displayName = 'PC-003'; operatingSystem = 'Windows'; trustType = 'AzureAd'; isManaged = $true; accountEnabled = $false; physicalIds = @('[OrderID]:fala1') }
            [PSCustomObject]@{ id = '4'; displayName = 'iPhone'; operatingSystem = 'iOS'; trustType = 'Workplace'; isManaged = $true; accountEnabled = $true; physicalIds = @() }
        )
        @(Get-HTDeviceGroupRulePreview -Devices $devices -Options @{ WindowsOnly = $true; Join = 'ServerAd' }).Count | Should -Be 2
        $tag = @(Get-HTDeviceGroupRulePreview -Devices $devices -Options @{ GroupTag = 'Fala1' })
        $tag.Count | Should -Be 2
        $tag[0].'Group tag' | Should -Be 'Fala1'
        $tag[0].Autopilot | Should -BeTrue
        $tag[1].__flag | Should -Be 'muted'
        @(Get-HTDeviceGroupRulePreview -Devices $devices -Options @{ AutopilotOnly = $true }).Count | Should -Be 1
        @(Get-HTDeviceGroupRulePreview -Devices $devices -Options @{ NamePrefix = 'pc-'; IntuneManaged = $true; WindowsOnly = $true }).Count | Should -Be 2
    }
    It "nowa grupa: zabezpieczeń, dynamiczne członkostwo, przetwarzanie włączone" {
        Mock -ModuleName GraphAPIIntune Invoke-HTGraphRequest { [PSCustomObject]@{ id = 'g1' } }
        New-HTDynamicDeviceGroup -Name 'Urządzenia - Fala 1' -Rule '(device.deviceOSType -eq "Windows")' | Out-Null
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphRequest -Times 1 -Exactly -ParameterFilter { $Uri -eq 'groups' -and $Method -eq 'POST' -and $Body.securityEnabled -and -not $Body.mailEnabled -and $Body.groupTypes -contains 'DynamicMembership' -and $Body.membershipRuleProcessingState -eq 'On' -and $Body.mailNickname -match '^urzdzeniafala1\d{4}$' }
    }
}

Describe "Intune: podwójne obiekty komputerów po migracji" {
    It "ta sama nazwa: hybryda (stary) + Entra ID (nowy) - nowszy zostaje, starszy do wyłączenia" {
        $now = (Get-Date).ToUniversalTime()
        $entra = @(
            [PSCustomObject]@{ id = 'old'; deviceId = 'd-old'; displayName = 'PC-01'; trustType = 'ServerAd'; accountEnabled = $true; approximateLastSignInDateTime = $now.AddDays(-40).ToString('o') }
            [PSCustomObject]@{ id = 'new'; deviceId = 'd-new'; displayName = 'pc-01'; trustType = 'AzureAd'; accountEnabled = $true; approximateLastSignInDateTime = $now.AddDays(-1).ToString('o') }
            [PSCustomObject]@{ id = 'solo'; deviceId = 'd-solo'; displayName = 'PC-02'; trustType = 'ServerAd'; accountEnabled = $true; approximateLastSignInDateTime = $now.ToString('o') }
            [PSCustomObject]@{ id = 'byod'; deviceId = 'd-byod'; displayName = 'PC-02'; trustType = 'Workplace'; accountEnabled = $true }
            [PSCustomObject]@{ id = 'e1'; deviceId = 'e1'; displayName = 'PC-03'; trustType = 'AzureAd'; accountEnabled = $false; approximateLastSignInDateTime = $now.AddDays(-90).ToString('o') }
            [PSCustomObject]@{ id = 'e2'; deviceId = 'e2'; displayName = 'PC-03'; trustType = 'AzureAd'; accountEnabled = $true; approximateLastSignInDateTime = $now.AddDays(-2).ToString('o') }
        )
        $intune = @([PSCustomObject]@{ id = 'm'; azureADDeviceId = 'D-NEW'; lastSyncDateTime = $now.ToString('o') })
        $rows = @(Find-HTDuplicateDeviceObjects -Entra $entra -Intune $intune)
        $rows.Count | Should -Be 4
        $old = $rows | Where-Object Id -eq 'old'
        $old.__stale | Should -BeTrue
        $old.__hybrid | Should -BeTrue
        $old.Zalecenie | Should -Match 'AD'
        $new = $rows | Where-Object Id -eq 'new'
        $new.__stale | Should -BeFalse
        $new.Intune | Should -BeTrue
        ($rows | Where-Object Id -eq 'e1').__flag | Should -Be 'muted'
        ($rows | Where-Object Id -eq 'e2').Zalecenie | Should -Be 'najnowszy - zostaw'
    }
}

Describe "Intune: gotowość szyfrowania i LAPS" {
    It "klucz BitLocker i kopia LAPS w Entra ID, szyfrowanie wg Intune; hybryda bez klucza - wskazówka AD" {
        $now = (Get-Date).ToUniversalTime()
        $entra = @(
            [PSCustomObject]@{ id = 'e1'; deviceId = 'D1'; displayName = 'PC-OK'; trustType = 'AzureAd'; accountEnabled = $true }
            [PSCustomObject]@{ id = 'e2'; deviceId = 'd2'; displayName = 'PC-HYB'; trustType = 'ServerAd'; accountEnabled = $true }
            [PSCustomObject]@{ id = 'e3'; deviceId = 'd3'; displayName = 'PC-OLDLAPS'; trustType = 'AzureAd'; accountEnabled = $true }
        )
        $intune = @(
            [PSCustomObject]@{ id = 'm1'; azureADDeviceId = 'd1'; isEncrypted = $true; userPrincipalName = 'a@x.pl' }
            [PSCustomObject]@{ id = 'm2'; azureADDeviceId = 'D2'; isEncrypted = $false }
            [PSCustomObject]@{ id = 'm3'; azureADDeviceId = 'd3'; isEncrypted = $true }
        )
        $keys = @(
            [PSCustomObject]@{ id = 'k1'; deviceId = 'd1'; volumeType = 'operatingSystemVolume'; createdDateTime = '2026-11-01T00:00:00Z' }
            [PSCustomObject]@{ id = 'k3'; deviceId = 'd3'; volumeType = 'operatingSystemVolume'; createdDateTime = '2026-10-01T00:00:00Z' }
        )
        $laps = @(
            [PSCustomObject]@{ id = 'd1'; lastBackupDateTime = $now.AddDays(-2).ToString('o') }
            [PSCustomObject]@{ id = 'D3'; lastBackupDateTime = $now.AddDays(-60).ToString('o') }
        )
        $rows = @(ConvertTo-HTEncryptionReadinessRows -Intune $intune -Entra $entra -Keys $keys -Laps $laps -LapsMaxDays 30)
        $rows[0].Gotowość | Should -Be 'gotowy'
        $rows[0].__flag | Should -Be 'ok'
        $rows[0].'Klucze BitLocker (Entra)' | Should -Be '1'
        $rows[1].Gotowość | Should -Match 'niezaszyfrowany'
        $rows[1].Gotowość | Should -Match 'sprawdź AD'
        $rows[1].Gotowość | Should -Match 'brak kopii LAPS'
        $rows[1].__flag | Should -Be 'crit'
        $rows[2].Gotowość | Should -Be 'kopia LAPS starsza niż 30 dni'
        $rows[2].__flag | Should -Be 'warn'
        $noAccess = @(ConvertTo-HTEncryptionReadinessRows -Intune $intune -Entra $entra[1] -KeysError '403' -LapsError '403')
        $noAccess[0].'Klucze BitLocker (Entra)' | Should -Be 'brak dostępu'
        $noAccess[0].Gotowość | Should -Be 'niezaszyfrowany (Intune)'
    }
    It "pobieranie kluczy i kopii LAPS bez wartości (tylko metadane), z nagłówkami audytu; brak dostępu nie przerywa" {
        Mock -ModuleName GraphAPIIntune Write-Log { }
        Mock -ModuleName GraphAPIIntune Invoke-HTGraphRequest {
            if ($Uri -like 'directory/deviceLocalCredentials*') { throw 'Forbidden' }
            return @()
        }
        $d = Get-HTEncryptionReadinessData
        $d.LapsError | Should -Be 'Forbidden'
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphRequest -Times 1 -Exactly -ParameterFilter { $Uri -like 'informationProtection/bitlocker/recoveryKeys?$select=id,createdDateTime,deviceId,volumeType' -and $Headers['ocp-client-name'] -and $All }
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphRequest -Times 0 -Exactly -ParameterFilter { $Uri -cmatch 'select=key|select=credentials|,credentials' }
    }
}

Describe "Intune: rejestracja i ESP" {
    It "ESP z aplikacjami blokującymi i krótkim limitem czasu; ograniczenia platform; domyślna konfiguracja" {
        $esp = [PSCustomObject]@{ '@odata.type' = '#microsoft.graph.windows10EnrollmentCompletionPageConfiguration'; id = 'e1'; displayName = 'ESP fala 1'; priority = 1; showInstallationProgress = $true; installProgressTimeoutInMinutes = 45; selectedMobileAppIds = @('a1', 'a2'); allowDeviceUseOnInstallFailure = $false; assignments = @([PSCustomObject]@{ target = [PSCustomObject]@{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = 'g1' } }) }
        $row = ConvertTo-HTEnrollmentConfigRow -Config $esp -GroupNames @{ g1 = 'Fala 1' } -AppNames @{ a1 = 'Company Portal'; a2 = 'Office' }
        $row.Rodzaj | Should -Be 'Strona stanu rejestracji (ESP)'
        $row.'Aplikacje blokujące' | Should -Be 'Company Portal, Office'
        $row.Ustawienia | Should -Match 'limit czasu: 45 min'
        $row.Ustawienia | Should -Match 'wybrane aplikacje \(2\)'
        $row.Przypisano | Should -Be 'Fala 1'
        $row.__flag | Should -Be 'warn'
        $restr = [PSCustomObject]@{ '@odata.type' = '#microsoft.graph.deviceEnrollmentPlatformRestrictionsConfiguration'; id = 'x_DefaultPlatformRestrictions'; displayName = 'All users'; priority = 0; windowsRestriction = [PSCustomObject]@{ platformBlocked = $false; personalDeviceEnrollmentBlocked = $true }; assignments = @() }
        $r = ConvertTo-HTEnrollmentConfigRow -Config $restr
        $r.Rodzaj | Should -Be 'Ograniczenia platform'
        $r.Ustawienia | Should -Match 'Windows: dozwolone, prywatne zablokowane'
        $r.Priorytet | Should -Be 'domyślna'
        $r.__flag | Should -Be ''
        (ConvertTo-HTEnrollmentConfigRow -Config ([PSCustomObject]@{ '@odata.type' = '#microsoft.graph.deviceEnrollmentLimitConfiguration'; id = 'l'; priority = 2; limit = 5; assignments = @() })).__flag | Should -Be 'muted'
    }
}

Describe "Intune: akcje na fali urządzeń" {
    It "Autopilot Reset = wipe z zachowaniem rejestracji, Fresh Start = cleanWindowsDevice (beta), synchronizacja" {
        Mock -ModuleName GraphAPIIntune Invoke-HTGraphRequest { }
        Invoke-HTWaveDeviceAction -Id 'm1' -Action AutopilotReset | Should -Be 'Wysłano: Autopilot Reset'
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphRequest -Times 1 -Exactly -ParameterFilter { $Uri -eq 'deviceManagement/managedDevices/m1/wipe' -and $Body.keepEnrollmentData -and -not $Body.keepUserData }
        Invoke-HTWaveDeviceAction -Id 'm1' -Action FreshStartKeep | Out-Null
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphRequest -Times 1 -Exactly -ParameterFilter { $Uri -eq 'deviceManagement/managedDevices/m1/cleanWindowsDevice' -and $Beta -and $Body.keepUserData }
        Invoke-HTWaveDeviceAction -Id 'm1' -Action Wipe | Out-Null
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphRequest -Times 1 -Exactly -ParameterFilter { $Uri -like '*/wipe' -and -not $Body.keepEnrollmentData }
        Invoke-HTWaveDeviceAction -Id 'm1' -Action Sync | Out-Null
        Should -Invoke -ModuleName GraphAPIIntune Invoke-HTGraphRequest -Times 1 -Exactly -ParameterFilter { $Uri -like '*/syncDevice' -and $Method -eq 'POST' }
        @((Get-HTWaveActions).Values | Where-Object { $_.Danger -and -not $_.Confirm }).Count | Should -Be 0
    }
    It "urządzenia grupy: urządzenia członkowie i (opcjonalnie) urządzenia użytkowników grupy" {
        Mock -ModuleName GraphAPIIntune Invoke-HTGraphRequest {
            @([PSCustomObject]@{ '@odata.type' = '#microsoft.graph.device'; deviceId = 'D1' }, [PSCustomObject]@{ '@odata.type' = '#microsoft.graph.user'; userPrincipalName = 'Ala@x.pl' })
        }
        Mock -ModuleName GraphAPIIntune Get-HTIntuneDevices {
            @([PSCustomObject]@{ Id = 'm1'; AzureADDeviceId = 'd1' }, [PSCustomObject]@{ Id = 'm2'; AzureADDeviceId = 'd2'; UserPrincipalName = 'ala@x.pl' }, [PSCustomObject]@{ Id = 'm3'; AzureADDeviceId = 'd3' })
        }
        @(Get-HTGroupIntuneDevices -GroupId 'g').Id | Should -Be @('m1')
        @(Get-HTGroupIntuneDevices -GroupId 'g' -IncludeUserDevices).Id | Should -Be @('m1', 'm2')
        $w = ConvertTo-HTWaveDeviceRow -Device ([PSCustomObject]@{ Id = 'm1'; DeviceName = 'PC'; OperatingSystem = 'Windows'; ComplianceState = 'noncompliant'; LastSync = (Get-Date).ToString('o') })
        $w.__windows | Should -BeTrue
        $w.__flag | Should -Be 'warn'
    }
}
