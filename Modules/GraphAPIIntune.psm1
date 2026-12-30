# Urządzenia Intune przez Microsoft Graph REST
# Część operacji (zmiana nazwy, Primary User, informacje sprzętowe) dostępna jest wyłącznie w API beta.

# Nagłówki wymagane przez API BitLocker i LAPS (audyt)
$script:AuditHeaders = @{
    "ocp-client-name"    = "HelpdeskTools"
    "ocp-client-version" = "1.0"
}

# Lista zarządzanych urządzeń
function Get-HTIntuneDevices {
    $select = "id,deviceName,userPrincipalName,userDisplayName,operatingSystem,osVersion,complianceState,lastSyncDateTime,enrolledDateTime,serialNumber,model,manufacturer,azureADDeviceId,managedDeviceOwnerType,isEncrypted,totalStorageSpaceInBytes,freeStorageSpaceInBytes"
    $devices = Invoke-HTGraphRequest -Uri "deviceManagement/managedDevices?`$select=$select" -All
    return @($devices | ForEach-Object {
            [PSCustomObject]@{
                Id               = $_.id
                DeviceName       = $_.deviceName
                UserPrincipalName = $_.userPrincipalName
                UserDisplayName  = $_.userDisplayName
                OperatingSystem  = $_.operatingSystem
                OsVersion        = $_.osVersion
                ComplianceState  = $_.complianceState
                LastSync         = $_.lastSyncDateTime
                Enrolled         = $_.enrolledDateTime
                SerialNumber     = $_.serialNumber
                Model            = $_.model
                Manufacturer     = $_.manufacturer
                AzureADDeviceId  = $_.azureADDeviceId
                Ownership        = $_.managedDeviceOwnerType
                Encrypted        = [bool]$_.isEncrypted
                StorageTotalGB   = if ($_.totalStorageSpaceInBytes) { [Math]::Round($_.totalStorageSpaceInBytes / 1GB, 1) } else { $null }
                StorageFreeGB    = if ($_.freeStorageSpaceInBytes) { [Math]::Round($_.freeStorageSpaceInBytes / 1GB, 1) } else { $null }
            }
        } | Sort-Object DeviceName)
}

# Szczegóły urządzenia
function Get-HTIntuneDeviceDetail {
    param ([Parameter(Mandatory)][string]$Id)

    $d = Invoke-HTGraphRequest -Uri "deviceManagement/managedDevices/$Id"
    $primaryUsers = @()
    try {
        $primaryUsers = @(Get-HTIntunePrimaryUsers -Id $Id | ForEach-Object { "$($_.displayName) <$($_.userPrincipalName)>" })
    }
    catch { }

    return [ordered]@{
        "Nazwa"              = $d.deviceName
        "Użytkownik"         = "$($d.userDisplayName) <$($d.userPrincipalName)>"
        "Primary User"       = $primaryUsers
        "System"             = "$($d.operatingSystem) $($d.osVersion)"
        "Zgodność"           = $d.complianceState
        "Własność"           = $d.managedDeviceOwnerType
        "Ostatnia synchronizacja" = $d.lastSyncDateTime
        "Zarejestrowano"     = $d.enrolledDateTime
        "Sprzęt"             = [ordered]@{
            "Producent"       = $d.manufacturer
            "Model"           = $d.model
            "Numer seryjny"   = $d.serialNumber
            "Pamięć (całk.)"  = Format-HTBytes $d.totalStorageSpaceInBytes
            "Pamięć (wolna)"  = Format-HTBytes $d.freeStorageSpaceInBytes
            "Szyfrowanie"     = [bool]$d.isEncrypted
            "Adres MAC Wi-Fi" = $d.wiFiMacAddress
            "IMEI"            = $d.imei
        }
        "Zarządzanie"        = [ordered]@{
            "Agent"               = $d.managementAgent
            "Stan rejestracji"    = $d.deviceEnrollmentType
            "Azure AD Device ID"  = $d.azureADDeviceId
            "Zarejestrowane w AAD" = [bool]$d.azureADRegistered
            "Intune Device ID"    = $d.id
            "Kategoria"           = $d.deviceCategoryDisplayName
        }
    }
}

# Zmiana nazwy urządzenia (Windows / macOS - akcja setDeviceName, API beta)
function Rename-HTIntuneDevice {
    param (
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][ValidateLength(1, 15)][string]$NewName
    )
    if ($NewName -notmatch '^[A-Za-z0-9\-]+$') { throw "Nazwa może zawierać wyłącznie litery, cyfry i myślnik (max 15 znaków)." }
    Invoke-HTGraphRequest -Uri "deviceManagement/managedDevices/$Id/setDeviceName" -Method POST -Beta -Body @{ deviceName = $NewName } | Out-Null
}

# Primary User urządzenia
function Get-HTIntunePrimaryUsers {
    param ([Parameter(Mandatory)][string]$Id)
    return @(Invoke-HTGraphRequest -Uri "deviceManagement/managedDevices/$Id/users" -Beta)
}

function Set-HTIntunePrimaryUser {
    param (
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$UserId
    )
    $body = @{ "@odata.id" = "https://graph.microsoft.com/beta/users/$UserId" }
    Invoke-HTGraphRequest -Uri "deviceManagement/managedDevices/$Id/users/`$ref" -Method POST -Beta -Body $body | Out-Null
}

# Informacje sprzętowe (API beta - hardwareInformation)
function Get-HTIntuneHardwareInfo {
    param ([Parameter(Mandatory)][string]$Id)
    $d = Invoke-HTGraphRequest -Uri "deviceManagement/managedDevices/$Id`?`$select=id,deviceName,hardwareInformation,physicalMemoryInBytes,processorArchitecture,skuFamily,ethernetMacAddress" -Beta
    $hw = $d.hardwareInformation
    return [ordered]@{
        "Urządzenie"            = $d.deviceName
        "Procesor (architektura)" = $d.processorArchitecture
        "Pamięć RAM"            = Format-HTBytes $d.physicalMemoryInBytes
        "Edycja systemu"        = $d.skuFamily
        "MAC Ethernet"          = $d.ethernetMacAddress
        "Szczegóły sprzętu"     = [ordered]@{
            "Producent"             = $hw.manufacturer
            "Model"                 = $hw.model
            "Numer seryjny"         = $hw.serialNumber
            "Wersja BIOS/firmware"  = $hw.systemManagementBIOSVersion
            "TPM - wersja"          = $hw.tpmVersion
            "TPM - producent"       = $hw.tpmManufacturer
            "Pojemność dysku"       = Format-HTBytes $hw.totalStorageSpace
            "Wolne miejsce"         = Format-HTBytes $hw.freeStorageSpace
            "Adresy IP"             = @($hw.ipAddressV4)
            "Podsieć"               = $hw.subnetAddress
            "FQDN"                  = $hw.deviceFullQualifiedDomainName
            "Bateria (stan)"        = $hw.batteryHealthPercentage
            "Język systemu"         = $hw.operatingSystemLanguage
            "Edycja systemu"        = $hw.operatingSystemEdition
            "Wersja produktu"       = $hw.osBuildNumber
        }
    }
}

# Wykryte (zainstalowane) aplikacje
function Get-HTIntuneDetectedApps {
    param ([Parameter(Mandatory)][string]$Id)
    return @(Invoke-HTGraphRequest -Uri "deviceManagement/managedDevices/$Id/detectedApps" -All | ForEach-Object {
            [PSCustomObject]@{
                Name      = $_.displayName
                Version   = $_.version
                Publisher = $_.publisher
                Platform  = $_.platform
                SizeInMB  = if ($_.sizeInByte) { [Math]::Round($_.sizeInByte / 1MB, 1) } else { $null }
            }
        } | Sort-Object Name)
}

# Obiekt urządzenia w Entra ID na podstawie azureADDeviceId
function Get-HTEntraDevice {
    param ([Parameter(Mandatory)][string]$AzureADDeviceId)
    $found = @(Invoke-HTGraphRequest -Uri "devices?`$filter=deviceId eq '$AzureADDeviceId'&`$select=id,deviceId,displayName")
    if ($found.Count -eq 0) { throw "Nie znaleziono urządzenia w Entra ID (deviceId: $AzureADDeviceId)." }
    return $found[0]
}

# Grupy, do których należy urządzenie
function Get-HTIntuneDeviceGroups {
    param ([Parameter(Mandatory)][string]$AzureADDeviceId)
    $device = Get-HTEntraDevice -AzureADDeviceId $AzureADDeviceId
    return @(Invoke-HTGraphRequest -Uri "devices/$($device.id)/memberOf?`$select=id,displayName,groupTypes,membershipRule" -All | ForEach-Object {
            [PSCustomObject]@{
                Name    = $_.displayName
                Dynamic = (@($_.groupTypes) -contains "DynamicMembership")
                Rule    = $_.membershipRule
                Id      = $_.id
            }
        } | Sort-Object Name)
}

# Klucze odzyskiwania BitLocker (wymaga BitlockerKey.Read.All)
function Get-HTBitLockerRecoveryKeys {
    param ([Parameter(Mandatory)][string]$AzureADDeviceId)
    $keys = @(Invoke-HTGraphRequest -Uri "informationProtection/bitlocker/recoveryKeys?`$filter=deviceId eq '$AzureADDeviceId'" -Headers $script:AuditHeaders)
    return @($keys | ForEach-Object {
            $full = Invoke-HTGraphRequest -Uri "informationProtection/bitlocker/recoveryKeys/$($_.id)?`$select=key" -Headers $script:AuditHeaders
            [PSCustomObject]@{
                KeyId      = $_.id
                Created    = $_.createdDateTime
                VolumeType = $_.volumeType
                Key        = $full.key
            }
        } | Sort-Object Created -Descending)
}

# Hasło LAPS (Windows LAPS w Entra ID; wymaga DeviceLocalCredential.Read.All)
function Get-HTIntuneLapsPassword {
    param ([Parameter(Mandatory)][string]$AzureADDeviceId)
    $result = Invoke-HTGraphRequest -Uri "directory/deviceLocalCredentials/$AzureADDeviceId`?`$select=credentials,deviceName,lastBackupDateTime,refreshDateTime" -Headers $script:AuditHeaders
    $latest = @($result.credentials) | Sort-Object backupDateTime -Descending | Select-Object -First 1
    if (-not $latest) { return $null }
    $password = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($latest.passwordBase64))
    return [PSCustomObject]@{
        Account     = $latest.accountName
        Password    = $password
        BackupTime  = $latest.backupDateTime
        RefreshTime = $result.refreshDateTime
    }
}

# Wymuszenie synchronizacji
function Sync-HTIntuneDevice {
    param ([Parameter(Mandatory)][string]$Id)
    Invoke-HTGraphRequest -Uri "deviceManagement/managedDevices/$Id/syncDevice" -Method POST | Out-Null
}

# Zdalny restart
function Restart-HTIntuneDevice {
    param ([Parameter(Mandatory)][string]$Id)
    Invoke-HTGraphRequest -Uri "deviceManagement/managedDevices/$Id/rebootNow" -Method POST | Out-Null
}

# Podsumowanie urządzeń (Dashboard)
function Get-HTIntuneSummary {
    $devices = @(Invoke-HTGraphRequest -Uri "deviceManagement/managedDevices?`$select=id,complianceState" -All)
    return [PSCustomObject]@{
        Total        = $devices.Count
        NonCompliant = @($devices | Where-Object { $_.complianceState -eq "noncompliant" }).Count
    }
}

#region Akcje zdalne
# Definicje akcji: ścieżka API, treść żądania, wersja API
$script:DeviceActions = @{
    QuickScan        = @{ Path = "windowsDefenderScan"; Body = @{ quickScan = $true }; Text = "Szybkie skanowanie Defender" }
    FullScan         = @{ Path = "windowsDefenderScan"; Body = @{ quickScan = $false }; Text = "Pełne skanowanie Defender" }
    UpdateSignatures = @{ Path = "windowsDefenderUpdateSignatures"; Text = "Aktualizacja sygnatur Defender" }
    RemoteLock       = @{ Path = "remoteLock"; Text = "Zdalna blokada" }
    RotateBitLocker  = @{ Path = "rotateBitLockerKeys"; Beta = $true; Text = "Rotacja kluczy BitLocker" }
    RotateLaps       = @{ Path = "rotateLocalAdminPassword"; Beta = $true; Text = "Rotacja hasła LAPS" }
    Locate           = @{ Path = "locateDevice"; Text = "Lokalizacja urządzenia" }
    Retire           = @{ Path = "retire"; Text = "Wycofanie (usunięcie danych firmowych)" }
    Shutdown         = @{ Path = "shutDown"; Text = "Wyłączenie" }
}

function Invoke-HTIntuneDeviceAction {
    param (
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][ValidateSet("QuickScan", "FullScan", "UpdateSignatures", "RemoteLock", "RotateBitLocker", "RotateLaps", "Locate", "Retire", "Shutdown")][string]$Action
    )
    $definition = $script:DeviceActions[$Action]
    $body = if ($definition.Body) { $definition.Body } else { $null }
    Invoke-HTGraphRequest -Uri "deviceManagement/managedDevices/$Id/$($definition.Path)" -Method POST -Body $body -Beta:([bool]$definition.Beta) | Out-Null
    return $definition.Text
}

# Przywrócenie ustawień fabrycznych (wipe). KeepEnrollmentData / KeepUserData - zgodnie z opcjami Intune.
function Invoke-HTIntuneWipe {
    param (
        [Parameter(Mandatory)][string]$Id,
        [bool]$KeepEnrollmentData = $false,
        [bool]$KeepUserData = $false
    )
    $body = @{ keepEnrollmentData = $KeepEnrollmentData; keepUserData = $KeepUserData }
    Invoke-HTGraphRequest -Uri "deviceManagement/managedDevices/$Id/wipe" -Method POST -Body $body | Out-Null
}

# Usunięcie urządzenia z Intune (rekord zarządzania)
function Remove-HTIntuneDevice {
    param ([Parameter(Mandatory)][string]$Id)
    Invoke-HTGraphRequest -Uri "deviceManagement/managedDevices/$Id" -Method DELETE | Out-Null
}
#endregion

#region Zasady zgodności i konfiguracji urządzenia
function Get-HTIntunePolicyStates {
    param ([Parameter(Mandatory)][string]$Id)
    $stateNames = @{ compliant = "Zgodne"; noncompliant = "Niezgodne"; error = "Błąd"; conflict = "Konflikt"; notApplicable = "Nie dotyczy"; unknown = "Nieznany"; remediated = "Naprawione"; notAssigned = "Nieprzypisane" }
    $sources = @(
        @{ Kind = "Zgodność"; Uri = "deviceManagement/managedDevices/$Id/deviceCompliancePolicyStates" }
        @{ Kind = "Konfiguracja"; Uri = "deviceManagement/managedDevices/$Id/deviceConfigurationStates" }
    )
    foreach ($source in $sources) {
        $states = @()
        try { $states = @(Invoke-HTGraphRequest -Uri $source.Uri) }
        catch {
            [PSCustomObject]@{ Rodzaj = $source.Kind; Zasada = "(brak dostępu)"; Stan = "Błąd"; Ustawienie = ""; Szczegóły = $_.Exception.Message; __flag = "muted" }
            continue
        }
        foreach ($policy in $states) {
            $state = "$($policy.state)"
            $bad = @($policy.settingStates | Where-Object { "$($_.state)" -in "noncompliant", "nonCompliant", "error", "conflict" })
            [PSCustomObject]@{
                Rodzaj     = $source.Kind
                Zasada     = $policy.displayName
                Stan       = $stateNames[$state] ?? $state
                Ustawienie = ""
                Szczegóły  = "Platforma: $($policy.platformType); ustawień: $($policy.settingCount)"
                __flag     = if ($state -in "noncompliant", "nonCompliant", "error", "conflict") { "crit" } elseif ($state -in "notApplicable", "unknown") { "muted" } else { "" }
            }
            foreach ($setting in $bad) {
                $settingState = "$($setting.state)"
                [PSCustomObject]@{
                    Rodzaj     = $source.Kind
                    Zasada     = $policy.displayName
                    Stan       = $stateNames[$settingState] ?? $settingState
                    Ustawienie = if ($setting.settingName) { $setting.settingName } else { $setting.setting }
                    Szczegóły  = (@($setting.errorDescription, $setting.currentValue) | Where-Object { $_ }) -join "; "
                    __flag     = "warn"
                }
            }
        }
    }
}
#endregion

#region Autopilot
function Get-HTAutopilotDevices {
    # Urządzenia zarejestrowane w Windows Autopilot (DeviceManagementServiceConfig.Read.All)
    foreach ($d in @(Invoke-HTGraphRequest -Uri 'deviceManagement/windowsAutopilotDeviceIdentities?$top=1000' -All | Sort-Object serialNumber)) {
        [PSCustomObject]@{
            'Numer seryjny'      = $d.serialNumber
            Producent            = $d.manufacturer
            Model                = $d.model
            'Group tag'          = $d.groupTag
            'Stan profilu'       = $d.deploymentProfileAssignmentStatus
            'Stan rejestracji'   = $d.enrollmentState
            Użytkownik           = $d.userPrincipalName
            'Ostatni kontakt'    = $d.lastContactedDateTime
            'Urządzenie Intune'  = $d.managedDeviceId
            Id                   = $d.id
            __flag               = if ("$($d.deploymentProfileAssignmentStatus)" -match 'notAssigned|failed') { 'warn' } else { '' }
        }
    }
}

function Get-HTAutopilotProfiles {
    foreach ($p in @(Invoke-HTGraphRequest -Uri 'deviceManagement/windowsAutopilotDeploymentProfiles?$expand=assignments' -Beta -All)) {
        [PSCustomObject]@{
            Profil              = $p.displayName
            Opis                = $p.description
            Typ                 = ("$($p.'@odata.type')" -replace '#microsoft.graph.', '' -replace 'WindowsAutopilotDeploymentProfile', '')
            'Nazwa urządzenia'  = $p.deviceNameTemplate
            Język               = $p.language
            'Tryb użytkownika'  = $p.outOfBoxExperienceSettings.userType
            Przypisania         = @($p.assignments | Where-Object { $_ }).Count
            Zmieniono           = $p.lastModifiedDateTime
            Id                  = $p.id
        }
    }
}

function Set-HTAutopilotGroupTag {
    param ([Parameter(Mandatory)][string]$Id, [AllowEmptyString()][string]$GroupTag)
    Invoke-HTGraphRequest -Uri "deviceManagement/windowsAutopilotDeviceIdentities/$Id/updateDeviceProperties" -Method POST -Body @{ groupTag = $GroupTag } | Out-Null
}

function Remove-HTAutopilotDevice {
    param ([Parameter(Mandatory)][string]$Id)
    Invoke-HTGraphRequest -Uri "deviceManagement/windowsAutopilotDeviceIdentities/$Id" -Method DELETE | Out-Null
}

function Import-HTAutopilotCsv {
    <#
        Plik skrótu sprzętowego (Get-WindowsAutopilotInfo -OutputFile): kolumny «Device Serial Number», «Windows Product ID»,
        «Hardware Hash», opcjonalnie «Group Tag» i «Assigned User». Zwraca obiekty do importu.
    #>
    param ([Parameter(Mandatory)][string]$Path, [string]$GroupTag = '')
    $first = Get-Content -LiteralPath $Path -TotalCount 1 -Encoding utf8
    $delimiter = if ($first -match ';' -and $first -notmatch ',') { ';' } else { ',' }
    foreach ($r in @(Import-Csv -LiteralPath $Path -Delimiter $delimiter -Encoding utf8)) {
        $serial = ([string]$r.'Device Serial Number').Trim()
        $hash = ([string]$r.'Hardware Hash').Trim()
        if (-not $serial -or -not $hash) { continue }
        [PSCustomObject]@{
            SerialNumber = $serial
            ProductKey   = ([string]$r.'Windows Product ID').Trim()
            HardwareHash = $hash
            GroupTag     = $(if ($GroupTag) { $GroupTag } else { ([string]$r.'Group Tag').Trim() })
            AssignedUser = ([string]$r.'Assigned User').Trim()
        }
    }
}

function Add-HTAutopilotDevice {
    # Import urządzenia do Autopilot (stan importu: Get-HTAutopilotImportStatus)
    param ([Parameter(Mandatory)][object]$Device)
    $body = @{
        '@odata.type'      = '#microsoft.graph.importedWindowsAutopilotDeviceIdentity'
        serialNumber       = $Device.SerialNumber
        productKey         = [string]$Device.ProductKey
        hardwareIdentifier = $Device.HardwareHash
        groupTag           = [string]$Device.GroupTag
        state              = @{ '@odata.type' = 'microsoft.graph.importedWindowsAutopilotDeviceIdentityState'; deviceImportStatus = 'pending'; deviceRegistrationId = ''; deviceErrorCode = 0; deviceErrorName = '' }
    }
    if ($Device.AssignedUser) { $body.assignedUserPrincipalName = $Device.AssignedUser }
    return Invoke-HTGraphRequest -Uri 'deviceManagement/importedWindowsAutopilotDeviceIdentities' -Method POST -Body $body
}

function Get-HTAutopilotImportStatus {
    param ([Parameter(Mandatory)][string]$Id)
    $i = Invoke-HTGraphRequest -Uri "deviceManagement/importedWindowsAutopilotDeviceIdentities/$Id"
    return [PSCustomObject]@{ Stan = $i.state.deviceImportStatus; Błąd = $i.state.deviceErrorName; Kod = $i.state.deviceErrorCode }
}

function Sync-HTAutopilot {
    Invoke-HTGraphRequest -Uri 'deviceManagement/windowsAutopilotSettings/sync' -Method POST -Body @{} | Out-Null
}
#endregion

#region Raporty Intune (API raportów: Schema + Values)
function ConvertFrom-HTIntuneReport {
    # Odpowiedź raportu Intune ({ Schema = [{ Column }], Values = [[...]] }) jako obiekty
    param ([Parameter(Mandatory)][object]$Report)
    $columns = @($Report.Schema | ForEach-Object { [string]$_.Column })
    foreach ($values in @($Report.Values)) {
        $o = [ordered]@{}
        for ($i = 0; $i -lt $columns.Count; $i++) { $o[$columns[$i]] = @($values)[$i] }
        [PSCustomObject]$o
    }
}

function Invoke-HTIntuneReport {
    # Raport Intune (beta deviceManagement/reports/<Name>) - odpowiedź jest strumieniem JSON, zapis do pliku tymczasowego
    param ([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][hashtable]$Body)
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("HelpdeskTools_intune_" + [guid]::NewGuid().ToString('N') + '.json')
    try {
        Invoke-MgGraphRequest -Uri (Resolve-HTGraphUri -Uri "deviceManagement/reports/$Name" -Beta) -Method POST -Body ($Body | ConvertTo-Json -Depth 6 -Compress) -ContentType 'application/json' -OutputFilePath $tmp -ErrorAction Stop
        $report = Get-Content -LiteralPath $tmp -Raw -Encoding utf8 | ConvertFrom-Json
        return @(ConvertFrom-HTIntuneReport -Report $report)
    }
    finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
}

function Get-HTAppInstallSummary {
    # Aplikacje Intune z liczbą instalacji udanych, nieudanych i oczekujących; -OnlyFailed - tylko z błędami
    param ([switch]$OnlyFailed)
    $rows = @(Invoke-HTIntuneReport -Name 'getAppsInstallSummaryReport' -Body @{ top = 2000; skip = 0; select = @('DisplayName', 'Publisher', 'Platform', 'AppVersion', 'FailedDeviceCount', 'PendingInstallDeviceCount', 'InstalledDeviceCount', 'NotInstalledDeviceCount', 'NotApplicableDeviceCount', 'FailedUserCount', 'ApplicationId'); orderBy = @('FailedDeviceCount desc') })
    foreach ($r in $rows) {
        $failed = [int]$r.FailedDeviceCount
        if ($OnlyFailed -and $failed -eq 0) { continue }
        [PSCustomObject]@{
            Aplikacja        = $r.DisplayName
            Wydawca          = $r.Publisher
            Platforma        = $r.Platform
            Wersja           = $r.AppVersion
            'Błędy (urządzenia)' = $failed
            Oczekujące       = [int]$r.PendingInstallDeviceCount
            Zainstalowane    = [int]$r.InstalledDeviceCount
            'Nie zainstalowane' = [int]$r.NotInstalledDeviceCount
            'Błędy (użytkownicy)' = [int]$r.FailedUserCount
            Id               = $r.ApplicationId
            __flag           = if ($failed -gt 0) { 'crit' } elseif ([int]$r.PendingInstallDeviceCount -gt 0) { 'warn' } else { '' }
        }
    }
}

function Get-HTAppInstallFailures {
    # Urządzenia z nieudaną (albo każdą, -All) instalacją aplikacji: kod błędu i opis
    param ([Parameter(Mandatory)][string]$AppId, [string]$AppName = '', [switch]$All)
    $filter = "(ApplicationId eq '$AppId')"
    if (-not $All) { $filter += " and (InstallState eq '5')" }
    $rows = @(Invoke-HTIntuneReport -Name 'getDeviceInstallStatusReport' -Body @{ top = 2000; skip = 0; filter = $filter; select = @('DeviceName', 'UserPrincipalName', 'Platform', 'AppVersion', 'InstallState', 'InstallStateDetail', 'ErrorCode', 'HexErrorCode', 'LastModifiedDateTime', 'DeviceId') })
    foreach ($r in $rows) {
        [PSCustomObject]@{
            Aplikacja       = $AppName
            Urządzenie      = $r.DeviceName
            Użytkownik      = $r.UserPrincipalName
            Wersja          = $r.AppVersion
            Stan            = $r.InstallState_loc ?? $r.InstallState
            Szczegóły       = $r.InstallStateDetail_loc ?? $r.InstallStateDetail
            'Kod błędu'     = $(if ($r.HexErrorCode) { $r.HexErrorCode } else { $r.ErrorCode })
            Zmieniono       = $r.LastModifiedDateTime
            Id              = $r.DeviceId
            __flag          = if ("$($r.InstallState)" -in '5', 'failed') { 'crit' } else { '' }
        }
    }
}
#endregion

#region Aktualizacje Windows
# Koniec wsparcia wydań (Home/Pro oraz Enterprise/Education) - aktualizuj przy nowych wydaniach Windows
$script:WindowsBuilds = @{
    19044 = @{ Name = 'Windows 10 21H2'; EndPro = '2023-06-13'; EndEnt = '2024-06-11' }
    19045 = @{ Name = 'Windows 10 22H2'; EndPro = '2025-10-14'; EndEnt = '2025-10-14' }
    22000 = @{ Name = 'Windows 11 21H2'; EndPro = '2023-10-10'; EndEnt = '2024-10-08' }
    22621 = @{ Name = 'Windows 11 22H2'; EndPro = '2024-10-08'; EndEnt = '2025-10-14' }
    22631 = @{ Name = 'Windows 11 23H2'; EndPro = '2025-11-11'; EndEnt = '2026-11-10' }
    26100 = @{ Name = 'Windows 11 24H2'; EndPro = '2026-10-13'; EndEnt = '2027-10-12' }
    26200 = @{ Name = 'Windows 11 25H2'; EndPro = '2027-10-12'; EndEnt = '2028-10-10' }
}

function Get-HTWindowsVersionInfo {
    <#
        Wersja z numeru systemu (np. 10.0.22631.4317): kompilacja, UBR (poziom poprawek), nazwa wydania i wsparcie:
        Level 2 - pełne, 1 - tylko Enterprise/Education, 0 - brak (Windows 10 - tylko płatne ESU).
    #>
    param ([AllowEmptyString()][AllowNull()][string]$OsVersion, [datetime]$Now = (Get-Date))
    $parts = @("$OsVersion".Split('.'))
    $build = 0; $ubr = 0
    if ($parts.Count -ge 3) { [void][int]::TryParse($parts[2], [ref]$build) }
    if ($parts.Count -ge 4) { [void][int]::TryParse($parts[3], [ref]$ubr) }
    $known = $script:WindowsBuilds[$build]
    if (-not $known) {
        $name = if ($build -ge 22000) { "Windows 11 (kompilacja $build)" } elseif ($build -gt 0) { "Windows 10 (kompilacja $build)" } else { '' }
        $level = if ($build -gt 26200) { 2 } else { 0 }
        return @{ Build = $build; Ubr = $ubr; Name = $name; Level = $level; Support = $(if ($level -eq 2) { 'pełne' } else { 'brak' }) }
    }
    $endPro = [datetime]$known.EndPro
    $endEnt = [datetime]$known.EndEnt
    $level = if ($Now -lt $endPro) { 2 } elseif ($Now -lt $endEnt) { 1 } else { 0 }
    $support = switch ($level) { 2 { "pełne (Pro do $($known.EndPro))" } 1 { "tylko Enterprise/Education (do $($known.EndEnt))" } default { "brak (od $($known.EndEnt))" } }
    return @{ Build = $build; Ubr = $ubr; Name = $known.Name; Level = $level; Support = $support }
}

function Get-HTWindowsUpdateStatus {
    <#
        Komputery Windows: wydanie systemu i poziom poprawek (UBR) na tle najnowszego poziomu w firmie dla tej samej
        kompilacji. Czerwone - wydanie bez wsparcia, żółte - wsparcie tylko Enterprise albo poprawki starsze niż na
        najnowszym komputerze w firmie.
    #>
    param ([object[]]$Devices)
    if (-not $Devices) { $Devices = @(Get-HTIntuneDevices) }
    $windows = @($Devices | Where-Object { $_.OperatingSystem -eq 'Windows' })
    $info = @{}
    $maxUbr = @{}
    foreach ($d in $windows) {
        $v = Get-HTWindowsVersionInfo $d.OsVersion
        $info[$d.Id] = $v
        if (-not $maxUbr.ContainsKey($v.Build) -or $v.Ubr -gt $maxUbr[$v.Build]) { $maxUbr[$v.Build] = $v.Ubr }
    }
    foreach ($d in $windows) {
        $v = $info[$d.Id]
        $behind = $maxUbr[$v.Build] - $v.Ubr
        [PSCustomObject]@{
            Urządzenie                = $d.DeviceName
            Użytkownik                = $d.UserPrincipalName
            Wydanie                   = $v.Name
            Wersja                    = $d.OsVersion
            'Poziom poprawek (UBR)'   = $v.Ubr
            'Najnowszy w firmie'      = $maxUbr[$v.Build]
            Wsparcie                  = $v.Support
            'Ostatnia synchronizacja' = $d.LastSync
            Zgodność                  = $d.ComplianceState
            Id                        = $d.Id
            __flag                    = if ($v.Level -eq 0) { 'crit' } elseif ($v.Level -eq 1 -or $behind -gt 0) { 'warn' } else { '' }
        }
    }
}

function Get-HTWindowsUpdateRings {
    # Pierścienie aktualizacji Windows Update for Business
    $configs = @(Invoke-HTGraphRequest -Uri "deviceManagement/deviceConfigurations?`$filter=isof('microsoft.graph.windowsUpdateForBusinessConfiguration')" -All)
    foreach ($c in $configs) {
        [PSCustomObject]@{
            Pierścień                       = $c.displayName
            'Odroczenie poprawek (dni)'     = $c.qualityUpdatesDeferralPeriodInDays
            'Odroczenie wydań (dni)'        = $c.featureUpdatesDeferralPeriodInDays
            'Poprawki wstrzymane'           = [bool]$c.qualityUpdatesPaused
            'Wydania wstrzymane'            = [bool]$c.featureUpdatesPaused
            'Termin poprawek (dni)'         = $c.deadlineForQualityUpdatesInDays
            'Termin wydań (dni)'            = $c.deadlineForFeatureUpdatesInDays
            'Okres karencji (dni)'          = $c.deadlineGracePeriodInDays
            Zmieniono                       = $c.lastModifiedDateTime
            Id                              = $c.id
            __flag                          = if ($c.qualityUpdatesPaused -or $c.featureUpdatesPaused) { 'warn' } else { '' }
        }
    }
}
#endregion

#region Skrypty naprawcze (Remediations)
function Get-HTRemediationScripts {
    foreach ($s in @(Invoke-HTGraphRequest -Uri 'deviceManagement/deviceHealthScripts?$select=id,displayName,description,publisher,isGlobalScript,runAsAccount,lastModifiedDateTime' -Beta -All | Sort-Object displayName)) {
        [PSCustomObject]@{ Skrypt = $s.displayName; Opis = $s.description; Wydawca = $s.publisher; 'Skrypt Microsoft' = [bool]$s.isGlobalScript; Konto = $s.runAsAccount; Zmieniono = $s.lastModifiedDateTime; Id = $s.id }
    }
}

function Get-HTRemediationRunStates {
    param ([Parameter(Mandatory)][string]$ScriptId, [string]$ScriptName = '')
    foreach ($r in @(Invoke-HTGraphRequest -Uri "deviceManagement/deviceHealthScripts/$ScriptId/deviceRunStates?`$expand=managedDevice(`$select=deviceName,userPrincipalName)" -Beta -All)) {
        [PSCustomObject]@{
            Skrypt            = $ScriptName
            Urządzenie        = $r.managedDevice.deviceName
            Użytkownik        = $r.managedDevice.userPrincipalName
            Wykrycie          = $r.detectionState
            Naprawa           = $r.remediationState
            'Ostatni wynik'   = $r.lastStateUpdateDateTime
            'Wynik wykrycia'  = $r.preRemediationDetectionScriptOutput
            'Błąd'            = $(if ($r.remediationScriptError) { $r.remediationScriptError } else { $r.preRemediationDetectionScriptError })
            __flag            = if ("$($r.detectionState)" -eq 'fail' -or "$($r.remediationState)" -match 'Failed') { 'crit' } elseif ("$($r.detectionState)" -eq 'scriptError') { 'warn' } else { '' }
        }
    }
}

function Start-HTRemediationOnDemand {
    # Uruchomienie skryptu naprawczego na urządzeniu teraz (DeviceManagementManagedDevices.PrivilegedOperations.All)
    param ([Parameter(Mandatory)][string]$DeviceId, [Parameter(Mandatory)][string]$ScriptId)
    Invoke-HTGraphRequest -Uri "deviceManagement/managedDevices/$DeviceId/initiateOnDemandProactiveRemediation" -Method POST -Body @{ scriptPolicyId = $ScriptId } -Beta | Out-Null
}
#endregion

#region Duplikaty i nieaktywne obiekty urządzeń
function Find-HTDuplicateDevices {
    # Urządzenia Intune z tym samym numerem seryjnym - starsze wpisy (ostatnia synchronizacja) są kandydatami do usunięcia
    param ([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Devices)
    $groups = @($Devices | Where-Object { $_.SerialNumber -and $_.SerialNumber -notmatch '^(0+|Default string|System Serial Number|To be filled by O\.E\.M\.)$' } | Group-Object SerialNumber | Where-Object { $_.Count -gt 1 })
    foreach ($g in $groups) {
        $sorted = @($g.Group | Sort-Object { if ($_.LastSync) { [datetime]$_.LastSync } else { [datetime]::MinValue } } -Descending)
        for ($i = 0; $i -lt $sorted.Count; $i++) {
            $d = $sorted[$i]
            [PSCustomObject]@{
                'Numer seryjny'           = $g.Name
                Urządzenie                = $d.DeviceName
                Użytkownik                = $d.UserPrincipalName
                'Ostatnia synchronizacja' = $d.LastSync
                Zarejestrowano            = $d.Enrolled
                Wpis                      = $(if ($i -eq 0) { 'najnowszy - zostaw' } else { 'starszy - do usunięcia' })
                Id                        = $d.Id
                __stale                   = ($i -gt 0)
                __flag                    = if ($i -gt 0) { 'warn' } else { '' }
            }
        }
    }
}

function Get-HTStaleEntraDevices {
    # Urządzenia Entra ID bez logowania od -Days dni (Device.Read.All) - do wyłączenia, a później usunięcia
    param ([int]$Days = 90, [switch]$IncludeDisabled)
    $select = 'id,deviceId,displayName,operatingSystem,operatingSystemVersion,approximateLastSignInDateTime,accountEnabled,trustType,registrationDateTime,isManaged,isCompliant'
    foreach ($d in @(Invoke-HTGraphRequest -Uri "devices?`$select=$select&`$top=999" -All)) {
        if (-not $IncludeDisabled -and -not $d.accountEnabled) { continue }
        $idle = Get-HTDaysSince $d.approximateLastSignInDateTime
        if ($null -ne $idle -and $idle -lt $Days) { continue }
        $join = switch ("$($d.trustType)") { 'AzureAd' { 'Entra ID (dołączone)' } 'ServerAd' { 'hybrydowe (AD)' } 'Workplace' { 'zarejestrowane (BYOD)' } default { "$($d.trustType)" } }
        [PSCustomObject]@{
            Urządzenie           = $d.displayName
            System               = "$($d.operatingSystem) $($d.operatingSystemVersion)"
            Dołączenie           = $join
            'Ostatnie logowanie' = $d.approximateLastSignInDateTime
            'Dni bez logowania'  = $(if ($null -ne $idle) { $idle } else { 'nigdy' })
            Włączone             = [bool]$d.accountEnabled
            Zarządzane           = [bool]$d.isManaged
            Zarejestrowano       = $d.registrationDateTime
            DeviceId             = $d.deviceId
            Id                   = $d.id
            __flag               = if (-not $d.accountEnabled) { 'muted' } elseif ("$($d.trustType)" -eq 'ServerAd') { '' } else { 'warn' }
        }
    }
}

function Set-HTEntraDeviceEnabled {
    param ([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][bool]$Enabled)
    Invoke-HTGraphRequest -Uri "devices/$Id" -Method PATCH -Body @{ accountEnabled = $Enabled } | Out-Null
}

function Remove-HTEntraDevice {
    param ([Parameter(Mandatory)][string]$Id)
    Invoke-HTGraphRequest -Uri "devices/$Id" -Method DELETE | Out-Null
}
#endregion

#region Analiza zasad grupy (Group Policy analytics) - raporty GPO zaimportowane do Intune
<#
    Raporty «Analiza zasad grupy» (beta: deviceManagement/groupPolicyMigrationReports) - obiekty GPO z Active Directory
    przeanalizowane pod kątem przeniesienia do Intune. Lista GPO (plik Excel albo CSV: Nazwa, Aktywna, Id) wskazuje raporty
    nieaktywnych GPO do usunięcia. Usuwane są wyłącznie raporty w Intune - GPO w Active Directory i inne obiekty Intune
    zostają bez zmian (DeviceManagementConfiguration.ReadWrite.All, rola Intune Administrator).
#>
function Get-HTGpoAnalyticsReports {
    # Wszystkie raporty (stronicowanie @odata.nextLink)
    return @(Invoke-HTGraphRequest -Uri 'deviceManagement/groupPolicyMigrationReports' -Beta -All)
}

# Identyfikator GPO do porównania: bez nawiasów {} i spacji, małe litery
function ConvertTo-HTGpoId {
    param([AllowNull()][AllowEmptyString()][string]$Value)
    return ([string]$Value).Trim().Trim('{', '}').Trim().ToLowerInvariant()
}

# Kolumna «Aktywna» listy GPO: Tak / True / 1 / AllSettingsEnabled -> $true, Nie / False / 0 / AllSettingsDisabled -> $false, inne -> $null
function ConvertTo-HTGpoActive {
    param([AllowNull()][AllowEmptyString()][string]$Value)
    $v = ([string]$Value).Trim().ToLowerInvariant()
    if ($v -in 'tak', 'true', '1', 'yes', 'y', 'prawda', 'aktywna', 'włączona', 'wlaczona', 'enabled', 'active', 'allsettingsenabled', 'usersettingsdisabled', 'computersettingsdisabled') { return $true }
    if ($v -in 'nie', 'false', '0', 'no', 'n', 'fałsz', 'falsz', 'nieaktywna', 'wyłączona', 'wylaczona', 'disabled', 'inactive', 'allsettingsdisabled') { return $false }
    return $null
}

function Import-HTGpoList {
    <#
        Lista GPO z pliku Excel (.xlsx) albo CSV (separator ; albo ,): kolumny Nazwa (Name, DisplayName), Aktywna (Active,
        Enabled, GpoStatus z Get-GPO), Id (GUID, GpoId). Zwraca Map (Id bez {} małymi literami -> Name, Active, ActiveText),
        Count, Inactive, Invalid (wiersze bez poprawnego Id) i File.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $rows = @(Import-HTCsvFile -Path $Path)
    if ($rows.Count -eq 0) { throw 'Lista GPO jest pusta.' }
    $props = @($rows[0].PSObject.Properties.Name)
    $pick = { param([string[]]$Names) foreach ($n in $Names) { $hit = @($props | Where-Object { $_ -ieq $n })[0]; if ($hit) { return $hit } }; return $null }
    $idColumn = & $pick @('Id', 'GUID', 'GpoId', 'GPO Id', 'Identyfikator', 'GroupPolicyObjectId')
    $nameColumn = & $pick @('Nazwa', 'Name', 'DisplayName', 'Nazwa GPO', 'GPO')
    $activeColumn = & $pick @('Aktywna', 'Active', 'Enabled', 'Włączona', 'GpoStatus', 'Status')
    if (-not $idColumn) { throw "W pliku nie ma kolumny z identyfikatorem GPO (Id). Kolumny pliku: $($props -join ', ')" }
    if (-not $activeColumn) { throw "W pliku nie ma kolumny «Aktywna» (Tak / Nie, True / False). Kolumny pliku: $($props -join ', ')" }
    $map = @{}
    $invalid = New-Object System.Collections.Generic.List[string]
    $line = 1
    foreach ($r in $rows) {
        $line++
        $id = ConvertTo-HTGpoId $r.$idColumn
        if ($id -notmatch '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') { $invalid.Add("wiersz $($line): Id «$($r.$idColumn)»"); continue }
        $map[$id] = [PSCustomObject]@{ Name = $(if ($nameColumn) { [string]$r.$nameColumn } else { '' }); Active = (ConvertTo-HTGpoActive $r.$activeColumn); ActiveText = [string]$r.$activeColumn }
    }
    return [PSCustomObject]@{ Map = $map; Count = $map.Count; Inactive = @($map.Values | Where-Object { $_.Active -eq $false }).Count; Invalid = $invalid.ToArray(); File = (Split-Path -Path $Path -Leaf) }
}

<#
    Wiersze raportów z dopasowaniem do listy GPO (groupPolicyObjectId = Id z listy, bez {} i wielkości liter):
    «GPO nieaktywna - do usunięcia» (wyróżnione), «Brak na liście GPO» (wyszarzone - nie są usuwane), «GPO aktywna».
#>
function ConvertTo-HTGpoAnalyticsRows {
    param([AllowEmptyCollection()][object[]]$Reports = @(), $GpoList = $null)
    foreach ($r in @($Reports | Where-Object { $_ })) {
        $id = ConvertTo-HTGpoId $r.groupPolicyObjectId
        $gpo = if ($GpoList -and $id -and $GpoList.Map.ContainsKey($id)) { $GpoList.Map[$id] } else { $null }
        $state = if (-not $GpoList) { '' } elseif (-not $gpo) { 'Brak na liście GPO' } elseif ($gpo.Active -eq $false) { 'GPO nieaktywna - do usunięcia' } elseif ($gpo.Active -eq $true) { 'GPO aktywna' } else { "Nieznany stan «$($gpo.ActiveText)»" }
        [PSCustomObject]@{
            Raport                     = [string]$r.displayName
            'Id GPO'                   = $id
            'Jednostka (OU)'           = [string]$r.ouDistinguishedName
            'Połączona w AD'           = $r.targetedInActiveDirectory
            'Ustawień'                 = $r.totalSettingsCount
            'Obsługiwane w Intune (%)' = $r.supportedSettingsPercent
            'Gotowość migracji'        = [string]$r.migrationReadiness
            Utworzono                  = $r.createdDateTime
            Zmieniono                  = $r.lastModifiedDateTime
            'GPO na liście'            = $(if ($gpo) { $gpo.Name } else { '' })
            'Stan wg listy'            = $state
            __reportId                 = [string]$r.id
            __inactive                 = [bool]($gpo -and $gpo.Active -eq $false)
            __flag                     = $(if ($gpo -and $gpo.Active -eq $false) { 'warn' } elseif ($GpoList -and -not $gpo) { 'muted' } else { '' })
        }
    }
}

function Remove-HTGpoAnalyticsReport {
    <#
        Usunięcie raportu «Analiza zasad grupy» z Intune (GPO w Active Directory bez zmian). Ograniczenie liczby zapytań (429) -
        ponowienie z przerwą; brak uprawnień (403) - zrozumiały komunikat; raport już usunięty (404) - bez błędu.
    #>
    param([Parameter(Mandatory)][string]$Id, [int]$MaxAttempts = 4, [int]$WaitSeconds = 10)
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        try {
            Invoke-HTGraphRequest -Uri "deviceManagement/groupPolicyMigrationReports/$([uri]::EscapeDataString($Id))" -Method DELETE -Beta | Out-Null
            return 'Usunięto'
        }
        catch {
            $message = "$($_.Exception.Message)"
            if ($message -match '\b429\b|TooManyRequests|throttl' -and $attempt -lt $MaxAttempts) { Start-Sleep -Seconds ([Math]::Min(60, $WaitSeconds * $attempt)); continue }
            if ($message -match '\b403\b|Forbidden|Authorization_RequestDenied|AccessDenied') { throw [System.UnauthorizedAccessException]::new("Brak uprawnień do usunięcia raportu - wymagana rola Intune Administrator i uprawnienie DeviceManagementConfiguration.ReadWrite.All ($message)") }
            if ($message -match '\b404\b|NotFound|ResourceNotFound') { return 'Już usunięty' }
            throw
        }
    }
}
#endregion

#region Migracja z hybrydy do Entra ID - stan urządzeń
<#
    Jeden wiersz na komputer z danych Entra ID (rodzaj dołączenia, ostatnie logowanie), Intune (zarządzanie, zgodność,
    synchronizacja, współzarządzanie ConfigMgr) i Windows Autopilot (skrót sprzętowy, group tag, profil). Etap migracji:
    hybryda bez Intune -> hybryda w Intune -> hybryda w Autopilot (gotowa do ponownej instalacji) -> Entra ID w Intune.
#>
function Get-HTMigrationSourceData {
    # Dane źródłowe: urządzenia Entra ID, zarządzane urządzenia Intune (beta: rodzaj dołączenia, agent) i Autopilot
    param([switch]$WindowsOnly)
    $entraSelect = 'id,deviceId,displayName,operatingSystem,operatingSystemVersion,trustType,isManaged,isCompliant,accountEnabled,approximateLastSignInDateTime,registrationDateTime'
    $entra = @(Invoke-HTGraphRequest -Uri "devices?`$select=$entraSelect&`$top=999" -All)
    $intuneSelect = 'id,deviceName,azureADDeviceId,userPrincipalName,operatingSystem,osVersion,complianceState,lastSyncDateTime,serialNumber,model,manufacturer,managementAgent,joinType,autopilotEnrolled,deviceEnrollmentType'
    $intune = @(Invoke-HTGraphRequest -Uri "deviceManagement/managedDevices?`$select=$intuneSelect" -Beta -All)
    $autopilot = @(Invoke-HTGraphRequest -Uri 'deviceManagement/windowsAutopilotDeviceIdentities?$top=1000' -All)
    if ($WindowsOnly) {
        $entra = @($entra | Where-Object { "$($_.operatingSystem)" -match '^Windows' })
        $intune = @($intune | Where-Object { "$($_.operatingSystem)" -match '^Windows' })
    }
    return [PSCustomObject]@{ Entra = $entra; Intune = $intune; Autopilot = $autopilot }
}

function ConvertTo-HTMigrationRows {
    <#
        Wiersze stanu migracji (funkcja czysta - dane z Get-HTMigrationSourceData). Powiązania: Entra deviceId = Intune
        azureADDeviceId = Autopilot azureActiveDirectoryDeviceId, a Autopilot z Intune także po numerze seryjnym.
        -StaleDays: brak logowania / synchronizacji dłużej - komputer nieaktywny (szary).
    #>
    param([AllowEmptyCollection()][object[]]$Entra = @(), [AllowEmptyCollection()][object[]]$Intune = @(), [AllowEmptyCollection()][object[]]$Autopilot = @(), [int]$StaleDays = 90)
    $intuneByEntra = @{}
    $intuneBySerial = @{}
    foreach ($d in $Intune) {
        if ($d.azureADDeviceId -and "$($d.azureADDeviceId)" -ne '00000000-0000-0000-0000-000000000000') { $intuneByEntra[([string]$d.azureADDeviceId).ToLowerInvariant()] = $d }
        if ($d.serialNumber) { $intuneBySerial[([string]$d.serialNumber).ToUpperInvariant()] = $d }
    }
    $apByEntra = @{}
    $apBySerial = @{}
    foreach ($a in $Autopilot) {
        if ($a.azureActiveDirectoryDeviceId) { $apByEntra[([string]$a.azureActiveDirectoryDeviceId).ToLowerInvariant()] = $a }
        if ($a.serialNumber) { $apBySerial[([string]$a.serialNumber).ToUpperInvariant()] = $a }
    }
    $usedIntune = New-Object 'System.Collections.Generic.HashSet[string]'
    $usedAutopilot = New-Object 'System.Collections.Generic.HashSet[string]'
    $build = {
        param($e, $m, $a)
        if ($m) { [void]$usedIntune.Add([string]$m.id) }
        if ($a) { [void]$usedAutopilot.Add([string]$a.id) }
        $trust = if ($e) { [string]$e.trustType } elseif ($m) { switch ([string]$m.joinType) { 'hybridAzureADJoined' { 'ServerAd' } 'azureADJoined' { 'AzureAd' } 'azureADRegistered' { 'Workplace' } default { '' } } } else { '' }
        $join = switch ($trust) { 'ServerAd' { 'Hybryda (AD + Entra)' } 'AzureAd' { 'Entra ID' } 'Workplace' { 'Zarejestrowane (BYOD)' } default { $(if ($a) { '-' } else { 'nieznane' }) } }
        $coManaged = $m -and "$($m.managementAgent)" -match '^configurationManager'
        $idleEntra = if ($e) { Get-HTDaysSince $e.approximateLastSignInDateTime } else { $null }
        $idleIntune = if ($m) { Get-HTDaysSince $m.lastSyncDateTime } else { $null }
        $active = @($idleEntra, $idleIntune | Where-Object { $null -ne $_ })
        $stale = $active.Count -gt 0 -and ($active | Measure-Object -Minimum).Minimum -gt $StaleDays
        $stage = if (-not $e -and -not $m -and $a) { 'Tylko w Autopilot (czeka na instalację)' }
        elseif ($trust -eq 'ServerAd' -and -not $m) { '1. Hybryda bez Intune' }
        elseif ($trust -eq 'ServerAd' -and -not $a) { '2. Hybryda w Intune - brak w Autopilot' }
        elseif ($trust -eq 'ServerAd') { '3. Hybryda w Autopilot - gotowa do migracji' }
        elseif ($trust -eq 'AzureAd' -and $m) { '4. Entra ID w Intune - zmigrowany' }
        elseif ($trust -eq 'AzureAd') { 'Entra ID bez Intune' }
        elseif ($trust -eq 'Workplace') { 'Zarejestrowane (BYOD)' }
        else { 'Do sprawdzenia' }
        $notes = New-Object System.Collections.Generic.List[string]
        if ($stale) { $notes.Add("nieaktywny ponad $StaleDays dni") }
        if ($e -and -not $e.accountEnabled) { $notes.Add('wyłączony w Entra ID') }
        if ($coManaged) { $notes.Add('współzarządzanie z ConfigMgr') }
        if ($m -and "$($m.complianceState)" -eq 'noncompliant') { $notes.Add('niezgodny') }
        if ($a -and "$($a.deploymentProfileAssignmentStatus)" -match 'notAssigned|failed') { $notes.Add('Autopilot bez profilu') }
        $flag = if ($stale -or ($e -and -not $e.accountEnabled)) { 'muted' } elseif ($stage -like '1.*' -or $stage -eq 'Entra ID bez Intune') { 'warn' } elseif ($stage -like '4.*') { 'ok' } else { '' }
        [PSCustomObject]@{
            Komputer                    = $(if ($e) { [string]$e.displayName } elseif ($m) { [string]$m.deviceName } else { [string]$a.displayName })
            'Etap migracji'             = $stage
            Dołączenie                  = $join
            Intune                      = [bool]$m
            Zarządzanie                 = $(if (-not $m) { '' } elseif ($coManaged) { 'Intune + ConfigMgr' } else { 'Intune' })
            Zgodność                    = $(if ($m) { [string]$m.complianceState } else { '' })
            'Synchronizacja Intune'     = $(if ($m) { $m.lastSyncDateTime } else { $null })
            'Logowanie (Entra)'         = $(if ($e) { $e.approximateLastSignInDateTime } else { $null })
            Autopilot                   = [bool]$a
            'Group tag'                 = $(if ($a) { [string]$a.groupTag } else { '' })
            'Profil Autopilot'          = $(if ($a) { [string]$a.deploymentProfileAssignmentStatus } else { '' })
            Użytkownik                  = $(if ($m) { [string]$m.userPrincipalName } elseif ($a) { [string]$a.userPrincipalName } else { '' })
            'Numer seryjny'             = $(if ($m) { [string]$m.serialNumber } elseif ($a) { [string]$a.serialNumber } else { '' })
            Model                       = $(if ($m) { [string]$m.model } elseif ($a) { [string]$a.model } else { '' })
            System                      = $(if ($e) { "$($e.operatingSystem) $($e.operatingSystemVersion)".Trim() } elseif ($m) { "$($m.operatingSystem) $($m.osVersion)".Trim() } else { '' })
            Uwagi                       = ($notes -join '; ')
            __entraId                   = $(if ($e) { [string]$e.id } else { '' })
            __deviceId                  = $(if ($e) { [string]$e.deviceId } elseif ($m) { [string]$m.azureADDeviceId } else { '' })
            __intuneId                  = $(if ($m) { [string]$m.id } else { '' })
            __autopilotId               = $(if ($a) { [string]$a.id } else { '' })
            __stale                     = [bool]$stale
            __flag                      = $flag
        }
    }
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($e in $Entra) {
        $key = ([string]$e.deviceId).ToLowerInvariant()
        $m = $intuneByEntra[$key]
        $a = $apByEntra[$key]
        if (-not $a -and $m -and $m.serialNumber) { $a = $apBySerial[([string]$m.serialNumber).ToUpperInvariant()] }
        $rows.Add((& $build $e $m $a))
    }
    foreach ($m in $Intune) {
        if ($usedIntune.Contains([string]$m.id)) { continue }
        $a = if ($m.serialNumber) { $apBySerial[([string]$m.serialNumber).ToUpperInvariant()] } else { $null }
        $rows.Add((& $build $null $m $a))
    }
    foreach ($a in $Autopilot) {
        if ($usedAutopilot.Contains([string]$a.id)) { continue }
        $rows.Add((& $build $null $null $a))
    }
    return @($rows | Sort-Object -Property 'Etap migracji', Komputer)
}

# Liczby do kafelków stanu migracji
function Get-HTMigrationStats {
    param([AllowEmptyCollection()][object[]]$Rows = @())
    $active = @($Rows | Where-Object { -not $_.__stale })
    $computers = @($active | Where-Object { $_.Dołączenie -in 'Hybryda (AD + Entra)', 'Entra ID' })
    $pct = { param([int]$Part, [int]$Total) if ($Total) { [int][Math]::Round(100.0 * $Part / $Total) } else { 0 } }
    return [ordered]@{
        Computers      = $computers.Count
        Hybrid         = @($computers | Where-Object { $_.Dołączenie -eq 'Hybryda (AD + Entra)' }).Count
        Entra          = @($computers | Where-Object { $_.Dołączenie -eq 'Entra ID' }).Count
        InIntune       = @($computers | Where-Object { $_.Intune }).Count
        InIntunePct    = & $pct @($computers | Where-Object { $_.Intune }).Count $computers.Count
        InAutopilot    = @($computers | Where-Object { $_.Autopilot }).Count
        InAutopilotPct = & $pct @($computers | Where-Object { $_.Autopilot }).Count $computers.Count
        Ready          = @($active | Where-Object { $_.'Etap migracji' -like '3.*' }).Count
        Migrated       = @($active | Where-Object { $_.'Etap migracji' -like '4.*' }).Count
        MigratedPct    = & $pct @($active | Where-Object { $_.'Etap migracji' -like '4.*' }).Count $computers.Count
        NoIntune       = @($active | Where-Object { $_.'Etap migracji' -like '1.*' -or $_.'Etap migracji' -eq 'Entra ID bez Intune' }).Count
        Stale          = @($Rows | Where-Object { $_.__stale }).Count
        AutopilotOnly  = @($Rows | Where-Object { $_.'Etap migracji' -like 'Tylko w Autopilot*' }).Count
    }
}
#endregion

#region Migracja: ustawienia z GPO (co przenieść do Intune)
$script:GpoMdmSupport = @{ supported = 'Obsługiwane'; unsupported = 'Nieobsługiwane'; deprecated = 'Przestarzałe'; unknown = 'Nieznane' }

# Ustawienia raportu analizy zasad grupy (każde ustawienie GPO z oceną obsługi w Intune / CSP)
function Get-HTGpoSettingMappings {
    param([Parameter(Mandatory)][string]$ReportId)
    return @(Invoke-HTGraphRequest -Uri "deviceManagement/groupPolicyMigrationReports/$([uri]::EscapeDataString($ReportId))/groupPolicySettingMappings" -Beta -All)
}

# Rozszerzenia GPO, których Intune nie obsługuje (np. mapowanie dysków, drukarki, skrypty z preferencji)
function Get-HTGpoUnsupportedExtensions {
    param([Parameter(Mandatory)][string]$ReportId)
    return @(Invoke-HTGraphRequest -Uri "deviceManagement/groupPolicyMigrationReports/$([uri]::EscapeDataString($ReportId))/unsupportedGroupPolicyExtensions" -Beta -All)
}

function ConvertTo-HTGpoSettingRows {
    <#
        Wiersze ustawień jednego raportu GPO: kategoria, ustawienie, wartość, zakres (komputer / użytkownik), obsługa w Intune
        (obsługiwane, nieobsługiwane - żółte, przestarzałe - szare), CSP i minimalna wersja Windows; rozszerzenia nieobsługiwane.
    #>
    param([Parameter(Mandatory)]$Report, [AllowEmptyCollection()][object[]]$Settings = @(), [AllowEmptyCollection()][object[]]$Extensions = @())
    $scope = { param($v) switch ([string]$v) { 'device' { 'Komputer' } 'user' { 'Użytkownik' } default { '' } } }
    $gpoId = ConvertTo-HTGpoId $Report.groupPolicyObjectId
    foreach ($s in @($Settings | Where-Object { $_ })) {
        $state = ([string]$s.mdmSupportedState).ToLowerInvariant()
        [PSCustomObject]@{
            GPO                   = [string]$Report.displayName
            Kategoria             = [string]$s.settingCategory
            Ustawienie            = [string]$s.settingName
            Wartość               = $(if ($s.settingValueDisplay) { [string]$s.settingValueDisplay } elseif ($s.settingValueDisplayUnits) { "$($s.settingValue) $($s.settingValueDisplayUnits)" } else { [string]$s.settingValue })
            Zakres                = & $scope $s.settingScope
            'Obsługa w Intune'    = $(if ($script:GpoMdmSupport.ContainsKey($state)) { $script:GpoMdmSupport[$state] } else { [string]$s.mdmSupportedState })
            'CSP (Intune)'        = [string]$s.mdmCspName
            'Min. wersja Windows' = $(if ($s.mdmMinimumOSVersion) { [string]$s.mdmMinimumOSVersion } else { '' })
            Typ                   = [string]$s.settingType
            'Id GPO'              = $gpoId
            __flag                = $(switch ($state) { 'unsupported' { 'warn' } 'deprecated' { 'muted' } default { '' } })
        }
    }
    foreach ($x in @($Extensions | Where-Object { $_ })) {
        [PSCustomObject]@{
            GPO                   = [string]$Report.displayName
            Kategoria             = 'Rozszerzenie GPO (preferencje)'
            Ustawienie            = $(if ($x.nodeName) { "$($x.extensionType): $($x.nodeName)" } else { [string]$x.extensionType })
            Wartość               = [string]$x.namespaceUrl
            Zakres                = & $scope $x.settingScope
            'Obsługa w Intune'    = 'Nieobsługiwane (rozszerzenie)'
            'CSP (Intune)'        = ''
            'Min. wersja Windows' = ''
            Typ                   = 'extension'
            'Id GPO'              = $gpoId
            __flag                = 'warn'
        }
    }
}

# Liczby do kafelków: GPO, ustawienia, obsługiwane (%), nieobsługiwane, przestarzałe
function Get-HTGpoSettingStats {
    param([AllowEmptyCollection()][object[]]$Rows = @())
    $count = { param([string]$State) @($Rows | Where-Object { $_.'Obsługa w Intune' -like "$State*" }).Count }
    $supported = & $count 'Obsługiwane'
    return [ordered]@{
        Gpo          = @($Rows | ForEach-Object { $_.'Id GPO' } | Select-Object -Unique).Count
        Settings     = $Rows.Count
        Supported    = $supported
        SupportedPct = $(if ($Rows.Count) { [int][Math]::Round(100.0 * $supported / $Rows.Count) } else { 0 })
        Unsupported  = & $count 'Nieobsługiwane'
        Deprecated   = & $count 'Przestarzałe'
    }
}
#endregion

#region Migracja: profile i zasady Intune (przypisania i wyniki)
# Źródła zasad: rodzaj, adres (z przypisaniami), API beta, przegląd stanu urządzeń (gdy Intune go udostępnia), pole nazwy
$script:IntunePolicySources = @(
    @{ Kind = 'Profil konfiguracji'; Uri = 'deviceManagement/deviceConfigurations?$expand=assignments'; Base = 'deviceManagement/deviceConfigurations'; Beta = $false; Status = $true; Name = 'displayName' }
    @{ Kind = 'Katalog ustawień'; Uri = 'deviceManagement/configurationPolicies?$expand=assignments&$top=100'; Base = 'deviceManagement/configurationPolicies'; Beta = $true; Status = $false; Name = 'name' }
    @{ Kind = 'Szablon administracyjny (ADMX)'; Uri = 'deviceManagement/groupPolicyConfigurations?$expand=assignments'; Base = 'deviceManagement/groupPolicyConfigurations'; Beta = $true; Status = $false; Name = 'displayName' }
    @{ Kind = 'Zasady zgodności'; Uri = 'deviceManagement/deviceCompliancePolicies?$expand=assignments'; Base = 'deviceManagement/deviceCompliancePolicies'; Beta = $false; Status = $true; Name = 'displayName' }
    @{ Kind = 'Skrypt PowerShell'; Uri = 'deviceManagement/deviceManagementScripts?$expand=assignments'; Base = 'deviceManagement/deviceManagementScripts'; Beta = $true; Status = $false; Name = 'displayName' }
)

# Platforma zasady z typu (@odata.type) albo pola platforms (katalog ustawień)
function Get-HTIntunePolicyPlatform {
    param($Policy)
    $text = "$($Policy.platforms) $($Policy.'@odata.type')".ToLowerInvariant()
    if ($text -match 'windows|win10|win32|grouppolicy') { return 'Windows' }
    if ($text -match 'macos|osx') { return 'macOS' }
    if ($text -match 'ios') { return 'iOS/iPadOS' }
    if ($text -match 'android') { return 'Android' }
    if ($Policy.PSObject.Properties['scriptContent'] -or "$($Policy.'@odata.type')" -match 'deviceManagementScript') { return 'Windows' }
    return ''
}

function ConvertTo-HTIntunePolicyRow {
    <#
        Wiersz zasady: rodzaj, nazwa, platforma, przypisane i wykluczone grupy (nazwy z -GroupNames), wyniki urządzeń
        (sukces, błąd, konflikt, oczekuje, nie dotyczy - gdy dostępne). Wyróżnione: konflikty (czerwone), błędy (żółte),
        brak przypisań (szare).
    #>
    param([Parameter(Mandatory)]$Policy, [Parameter(Mandatory)][string]$Kind, [string]$NameProperty = 'displayName', [hashtable]$GroupNames = @{}, $Status = $null, [string]$Base = '', [bool]$Beta = $false)
    $included = New-Object System.Collections.Generic.List[string]
    $excluded = New-Object System.Collections.Generic.List[string]
    foreach ($a in @($Policy.assignments)) {
        $t = $a.target
        $type = [string]$t.'@odata.type'
        $name = if ($t.groupId) { if ($GroupNames.ContainsKey([string]$t.groupId)) { $GroupNames[[string]$t.groupId] } else { [string]$t.groupId } } else { '' }
        switch -Wildcard ($type) {
            '*exclusionGroupAssignmentTarget' { $excluded.Add($name) }
            '*allDevicesAssignmentTarget' { $included.Add('Wszystkie urządzenia') }
            '*allLicensedUsersAssignmentTarget' { $included.Add('Wszyscy użytkownicy') }
            default { if ($name) { $included.Add($name) } }
        }
    }
    $count = { param($n) if ($Status -and $null -ne $Status.$n) { [int]$Status.$n } else { $null } }
    $errors = (& $count 'errorCount') + (& $count 'failedCount')
    $conflicts = & $count 'conflictCount'
    [PSCustomObject]@{
        Rodzaj         = $Kind
        Nazwa          = [string]$Policy.$NameProperty
        Platforma      = Get-HTIntunePolicyPlatform $Policy
        Przypisano     = ($included -join ', ')
        Wykluczono     = ($excluded -join ', ')
        Sukces         = & $count 'successCount'
        Błąd           = $(if ($Status) { $errors } else { $null })
        Konflikt       = $conflicts
        Oczekuje       = & $count 'pendingCount'
        'Nie dotyczy'  = & $count 'notApplicableCount'
        Zmieniono      = $Policy.lastModifiedDateTime
        __policyId     = [string]$Policy.id
        __base         = $Base
        __beta         = $Beta
        __flag         = $(if ($conflicts) { 'crit' } elseif ($errors) { 'warn' } elseif ($included.Count -eq 0) { 'muted' } else { '' })
    }
}

function Get-HTIntunePolicyOverview {
    <#
        Wszystkie profile i zasady Intune z przypisaniami (nazwy grup) i wynikami urządzeń dla profili konfiguracji i zasad
        zgodności (deviceStatusOverview w zapytaniach zbiorczych). -Platform: tylko zasady tej platformy (np. Windows).
    #>
    param([string]$Platform = '')
    $items = New-Object System.Collections.Generic.List[object]
    foreach ($src in $script:IntunePolicySources) {
        Write-Progress -Activity 'Profile i zasady' -Status $src.Kind
        $policies = @()
        try { $policies = @(Invoke-HTGraphRequest -Uri $src.Uri -Beta:$src.Beta -All) }
        catch { Write-Log -Message "Profile i zasady - $($src.Kind): $($_.Exception.Message)" -Type 'Warn'; continue }
        foreach ($p in $policies) { $items.Add(@{ Source = $src; Policy = $p }) }
    }
    if ($Platform) { $items = @($items | Where-Object { (Get-HTIntunePolicyPlatform $_.Policy) -eq $Platform }) }
    $groupIds = @($items | ForEach-Object { foreach ($a in @($_.Policy.assignments)) { [string]$a.target.groupId } } | Where-Object { $_ } | Select-Object -Unique)
    $names = if ($groupIds.Count -and (Get-Command -Name Resolve-HTDirectoryObjectNames -ErrorAction Ignore)) { Resolve-HTDirectoryObjectNames -Ids $groupIds } else { @{} }
    $requests = @(for ($i = 0; $i -lt $items.Count; $i++) { if ($items[$i].Source.Status) { @{ Id = [string]$i; Url = "$($items[$i].Source.Base)/$($items[$i].Policy.id)/deviceStatusOverview" } } })
    $statuses = if ($requests.Count) { Write-Progress -Activity 'Profile i zasady' -Status 'wyniki urządzeń'; Invoke-HTGraphBatch -Requests $requests } else { @{} }
    for ($i = 0; $i -lt $items.Count; $i++) {
        $it = $items[$i]
        $status = if ($statuses.ContainsKey([string]$i) -and $statuses[[string]$i].Status -lt 300) { $statuses[[string]$i].Body } else { $null }
        ConvertTo-HTIntunePolicyRow -Policy $it.Policy -Kind $it.Source.Kind -NameProperty $it.Source.Name -GroupNames $names -Status $status -Base $it.Source.Base -Beta $it.Source.Beta
    }
}

# Urządzenia z wynikiem zasady (profil konfiguracji, zasady zgodności): -State problems / error / conflict / pending / success / all
function Get-HTIntunePolicyDeviceStatuses {
    param([Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PolicyId, [string]$State = 'all')
    $statuses = @(Invoke-HTGraphRequest -Uri "$Base/$PolicyId/deviceStatuses" -All)
    foreach ($s in $statuses) {
        # -State problems: błąd, niepowodzenie, konflikt, niezgodność
        if ($State -eq 'problems') { if ("$($s.status)" -notin 'error', 'failed', 'conflict', 'nonCompliant', 'noncompliant') { continue } }
        elseif ($State -ne 'all' -and "$($s.status)" -ne $State) { continue }
        [PSCustomObject]@{
            Urządzenie   = $s.deviceDisplayName
            Użytkownik   = $s.userPrincipalName
            Stan         = $s.status
            'Raport z'   = $s.lastReportedDateTime
            Model        = $s.deviceModel
            __flag       = $(if ("$($s.status)" -eq 'conflict') { 'crit' } elseif ("$($s.status)" -in 'error', 'failed', 'nonCompliant') { 'warn' } else { '' })
        }
    }
}
#endregion

#region Migracja: grupy urządzeń na fale (reguły dynamiczne) i podwójne obiekty
<#
    Reguła grupy dynamicznej urządzeń (Entra ID P1) z warunków łączonych «and»: -Join ServerAd (hybryda) / AzureAd (Entra ID),
    -WindowsOnly, -GroupTag (Autopilot, [OrderID]), -AutopilotOnly ([ZTDId]), -NamePrefix, -IntuneManaged (aplikacja MDM Intune).
#>
function New-HTDeviceGroupRule {
    param([ValidateSet('', 'ServerAd', 'AzureAd')][string]$Join = '', [switch]$WindowsOnly, [string]$GroupTag = '', [switch]$AutopilotOnly, [string]$NamePrefix = '', [switch]$IntuneManaged)
    $clean = { param([string]$v) ($v -replace '["\\]', '').Trim() }
    $parts = New-Object System.Collections.Generic.List[string]
    if ($WindowsOnly) { $parts.Add('(device.deviceOSType -eq "Windows")') }
    if ($Join -eq 'ServerAd') { $parts.Add('(device.deviceTrustType -eq "ServerAD")') }
    elseif ($Join -eq 'AzureAd') { $parts.Add('(device.deviceTrustType -eq "AzureAD")') }
    $tag = & $clean $GroupTag
    if ($tag) { $parts.Add("(device.devicePhysicalIds -any (_ -eq ""[OrderID]:$tag""))") }
    if ($AutopilotOnly -and -not $tag) { $parts.Add('(device.devicePhysicalIds -any (_ -startsWith "[ZTDId]"))') }
    $prefix = & $clean $NamePrefix
    if ($prefix) { $parts.Add("(device.displayName -startsWith ""$prefix"")") }
    if ($IntuneManaged) { $parts.Add('(device.deviceManagementAppId -eq "0000000a-0000-0000-c000-000000000000")') }
    if ($parts.Count -eq 0) { throw 'Wybierz co najmniej jeden warunek reguły.' }
    return ($parts -join ' and ')
}

# Podgląd członków reguły po stronie programu (te same warunki na danych urządzeń Entra ID - bez czekania na przetworzenie grupy)
function Test-HTDeviceGroupRuleMatch {
    param([Parameter(Mandatory)]$Device, [string]$Join = '', [switch]$WindowsOnly, [string]$GroupTag = '', [switch]$AutopilotOnly, [string]$NamePrefix = '', [switch]$IntuneManaged)
    $ids = @($Device.physicalIds | ForEach-Object { [string]$_ })
    if ($WindowsOnly -and "$($Device.operatingSystem)" -notmatch '^Windows') { return $false }
    if ($Join -and "$($Device.trustType)" -ne $Join) { return $false }
    $tag = ($GroupTag -replace '["\\]', '').Trim()
    if ($tag -and -not @($ids | Where-Object { $_ -ieq "[OrderID]:$tag" }).Count) { return $false }
    if ($AutopilotOnly -and -not $tag -and -not @($ids | Where-Object { $_ -like '`[ZTDId`]*' }).Count) { return $false }
    $prefix = ($NamePrefix -replace '["\\]', '').Trim()
    if ($prefix -and -not ([string]$Device.displayName).StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
    if ($IntuneManaged -and -not $Device.isManaged) { return $false }
    return $true
}

# Urządzenia Entra ID z danymi do reguł (identyfikatory fizyczne: group tag, Autopilot)
function Get-HTEntraDevicesForRules {
    return @(Invoke-HTGraphRequest -Uri 'devices?$select=id,deviceId,displayName,operatingSystem,operatingSystemVersion,trustType,isManaged,physicalIds,approximateLastSignInDateTime,accountEnabled,registrationDateTime&$top=999' -All)
}

# Podgląd członków reguły: wiersze urządzeń spełniających warunki (-Options: Join, WindowsOnly, GroupTag, AutopilotOnly, NamePrefix, IntuneManaged)
function Get-HTDeviceGroupRulePreview {
    param([AllowEmptyCollection()][object[]]$Devices = @(), [hashtable]$Options = @{})
    foreach ($d in $Devices) {
        if (-not (Test-HTDeviceGroupRuleMatch -Device $d @Options)) { continue }
        $ids = @($d.physicalIds | ForEach-Object { [string]$_ })
        $tag = @($ids | Where-Object { $_ -like '`[OrderID`]:*' } | ForEach-Object { $_.Substring(10) }) -join ', '
        [PSCustomObject]@{
            Komputer             = [string]$d.displayName
            Dołączenie           = $(switch ([string]$d.trustType) { 'ServerAd' { 'Hybryda (AD + Entra)' } 'AzureAd' { 'Entra ID' } 'Workplace' { 'Zarejestrowane (BYOD)' } default { [string]$d.trustType } })
            System               = "$($d.operatingSystem) $($d.operatingSystemVersion)".Trim()
            'Group tag'          = $tag
            Autopilot            = [bool]@($ids | Where-Object { $_ -like '`[ZTDId`]*' }).Count
            'Zarządzane (MDM)'   = [bool]$d.isManaged
            'Ostatnie logowanie' = $d.approximateLastSignInDateTime
            Włączone             = [bool]$d.accountEnabled
            Id                   = [string]$d.id
            __flag               = $(if (-not $d.accountEnabled) { 'muted' } else { '' })
        }
    }
}

# Istniejące dynamiczne grupy urządzeń (reguła z «device.»)
function Get-HTDynamicDeviceGroups {
    $groups = @(Invoke-HTGraphRequest -Uri "groups?`$filter=groupTypes/any(c:c eq 'DynamicMembership')&`$select=id,displayName,description,membershipRule,membershipRuleProcessingState,createdDateTime&`$top=999" -All)
    foreach ($g in @($groups | Where-Object { "$($_.membershipRule)" -match '\bdevice\.' })) {
        [PSCustomObject]@{
            Grupa          = [string]$g.displayName
            Reguła         = [string]$g.membershipRule
            Przetwarzanie  = $(if ("$($g.membershipRuleProcessingState)" -eq 'On') { 'włączone' } else { 'wstrzymane' })
            Opis           = [string]$g.description
            Utworzono      = $g.createdDateTime
            Id             = [string]$g.id
            __flag         = $(if ("$($g.membershipRuleProcessingState)" -ne 'On') { 'muted' } else { '' })
        }
    }
}

function New-HTDynamicDeviceGroup {
    # Nowa grupa zabezpieczeń z dynamicznym członkostwem urządzeń (Group.ReadWrite.All, Entra ID P1) - do przypisań Intune
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Rule, [string]$Description = '')
    $nick = (($Name -replace '[^A-Za-z0-9]', '').ToLowerInvariant())
    if (-not $nick) { $nick = 'grupa' }
    if ($nick.Length -gt 40) { $nick = $nick.Substring(0, 40) }
    $body = @{ displayName = $Name; description = $Description; mailEnabled = $false; mailNickname = "$nick$(Get-Random -Minimum 1000 -Maximum 9999)"; securityEnabled = $true; groupTypes = @('DynamicMembership'); membershipRule = $Rule; membershipRuleProcessingState = 'On' }
    return Invoke-HTGraphRequest -Uri 'groups' -Method POST -Body $body
}

<#
    Podwójne obiekty komputera po migracji: ta sama nazwa w Entra ID jako hybryda (stary obiekt z AD) i jako Entra ID
    (nowy po ponownej instalacji) albo kilka obiektów Entra ID. Zalecenie dla każdego obiektu - nowszy zostaje.
#>
function Find-HTDuplicateDeviceObjects {
    param([AllowEmptyCollection()][object[]]$Entra = @(), [AllowEmptyCollection()][object[]]$Intune = @())
    $managed = @{}
    foreach ($d in $Intune) { if ($d.azureADDeviceId) { $managed[([string]$d.azureADDeviceId).ToLowerInvariant()] = $d } }
    $groups = @($Entra | Where-Object { $_.displayName -and "$($_.trustType)" -in 'ServerAd', 'AzureAd' } | Group-Object -Property { ([string]$_.displayName).ToUpperInvariant() } | Where-Object { $_.Count -gt 1 })
    foreach ($g in $groups) {
        $sorted = @($g.Group | Sort-Object -Property @{ Expression = { $t = Get-HTDaysSince $_.approximateLastSignInDateTime; if ($null -eq $t) { [int]::MaxValue } else { $t } } })
        $newest = $sorted[0]
        foreach ($d in $sorted) {
            $isNewest = [object]::ReferenceEquals($d, $newest)
            $hybrid = "$($d.trustType)" -eq 'ServerAd'
            $m = $managed[([string]$d.deviceId).ToLowerInvariant()]
            $advice = if ($isNewest) { 'najnowszy - zostaw' } elseif ($hybrid) { 'stary obiekt hybrydowy - wyłącz albo usuń komputer w AD (synchronizacja usunie go z Entra ID)' } else { 'starszy obiekt Entra ID - wyłącz, po okresie obserwacji usuń' }
            [PSCustomObject]@{
                Komputer             = [string]$d.displayName
                Obiekt               = $(if ($hybrid) { 'Hybryda (AD + Entra)' } else { 'Entra ID' })
                'Ostatnie logowanie' = $d.approximateLastSignInDateTime
                Włączony             = [bool]$d.accountEnabled
                Intune               = [bool]$m
                'Synchronizacja Intune' = $(if ($m) { $m.lastSyncDateTime } else { $null })
                Zarejestrowano       = $d.registrationDateTime
                Zalecenie            = $advice
                Id                   = [string]$d.id
                __hybrid             = $hybrid
                __stale              = -not $isNewest
                __flag               = $(if ($isNewest) { '' } elseif (-not $d.accountEnabled) { 'muted' } else { 'warn' })
            }
        }
    }
}
#endregion
