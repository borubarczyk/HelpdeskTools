# Użytkownicy Microsoft 365 (Entra ID) przez Microsoft Graph REST (Invoke-HTGraphRequest)
# Wymaga modułu Microsoft.Graph.Authentication i połączenia (Connect-Module -Name Microsoft.Graph)

$script:UserListSelect = "id,displayName,userPrincipalName,mail,accountEnabled,jobTitle,department,userType,assignedLicenses,createdDateTime,usageLocation"
$script:SkuCache = $null

# Lista użytkowników
# Konta systemowe w Entra ID (konto synchronizacji Entra Connect «Sync_…», skrzynka eDiscovery) - domyślnie ukrywane
# na liście kont i w raportach; pokazanie: Ustawienia > Microsoft 365 i Exchange > «Pokazuj konta i skrzynki systemowe»
function Test-HTSystemAccount {
    param ($User)
    if (-not $User) { return $false }
    $upn = "$($User.userPrincipalName)"
    return ("$($User.displayName)" -in 'On-Premises Directory Synchronization Service Account', 'Discovery Search Mailbox' -or
        $upn -match '^(Sync_[^@]+_[0-9a-f]+@|ADToAADSyncServiceAccount@|DiscoverySearchMailbox)')
}

function Test-HTHideSystemAccounts { return (-not $Global:ShowSystemMailboxes) }

function Get-HTM365Users {
    param ([switch]$IncludeSystem)
    $users = @(Invoke-HTGraphRequest -Uri "users?`$select=$script:UserListSelect&`$top=999" -All)
    if (-not $IncludeSystem -and (Test-HTHideSystemAccounts)) {
        $hidden = @($users | Where-Object { Test-HTSystemAccount $_ })
        if ($hidden.Count) {
            Write-Log -Message "Ukryto konta systemowe: $($hidden.Count) ($(@($hidden | ForEach-Object { "$($_.userPrincipalName)" }) -join ', ')) - pokazanie: Ustawienia > Microsoft 365 i Exchange." -Type 'Info'
            $users = @($users | Where-Object { -not (Test-HTSystemAccount $_) })
        }
    }
    $skuNames = Get-HTSkuNameMap
    return @($users | ForEach-Object {
            [PSCustomObject]@{
                Id                = $_.id
                DisplayName       = $_.displayName
                UserPrincipalName = $_.userPrincipalName
                Mail              = $_.mail
                AccountEnabled    = [bool]$_.accountEnabled
                JobTitle          = $_.jobTitle
                Department        = $_.department
                UserType          = $_.userType
                UsageLocation     = $_.usageLocation
                Licenses          = (@($_.assignedLicenses | ForEach-Object { $skuNames["$($_.skuId)"] ?? "$($_.skuId)" }) -join ", ")
                Created           = $_.createdDateTime
            }
        })
}

# Mapa skuId -> nazwa (SkuPartNumber)
function Get-HTSkuNameMap {
    $map = @{}
    try {
        foreach ($sku in (Get-HTSubscribedSkus)) { $map["$($sku.SkuId)"] = $sku.SkuPartNumber }
    }
    catch {
        Write-Log -Message "Nie udało się pobrać listy licencji: $($_.Exception.Message)" -Type "Warn"
    }
    return $map
}

# Subskrypcje (licencje) w tenancie
function Get-HTSubscribedSkus {
    param ([switch]$Force)
    if ($script:SkuCache -and -not $Force) { return $script:SkuCache }
    $skus = Invoke-HTGraphRequest -Uri "subscribedSkus"
    $script:SkuCache = @($skus | ForEach-Object {
            $enabled = [int]$_.prepaidUnits.enabled
            [PSCustomObject]@{
                SkuId         = $_.skuId
                SkuPartNumber = $_.skuPartNumber
                Enabled       = $enabled
                Consumed      = [int]$_.consumedUnits
                Available     = $enabled - [int]$_.consumedUnits
                Status        = $_.capabilityStatus
                ServicePlans  = @($_.servicePlans | Where-Object { $_ -and "$($_.provisioningStatus)" -ne 'Disabled' } | ForEach-Object { [string]$_.servicePlanName })
            }
        })
    return $script:SkuCache
}

# Czyści pamięć podręczną licencji (np. po zmianie tenantu)
function Clear-HTM365Cache {
    $script:SkuCache = $null
}

# Szczegóły użytkownika
# Stan konta przed blokadą, odblokowaniem i unieważnieniem sesji (moduł «Blokada i sesje»)
function Get-HTM365AccountState {
    param ([Parameter(Mandatory)][string]$Id)
    $select = 'id,displayName,userPrincipalName,accountEnabled,signInSessionsValidFromDateTime,lastPasswordChangeDateTime,onPremisesSyncEnabled,userType'
    $u = $null
    # Ostatnie logowanie wymaga AuditLog.Read.All i licencji Entra ID P1 - bez nich stan bez tej kolumny
    try { $u = Invoke-HTGraphRequest -Uri "users/$($Id)?`$select=$select,signInActivity" }
    catch { $u = Invoke-HTGraphRequest -Uri "users/$($Id)?`$select=$select" }
    $lastSignIn = if ($u.PSObject.Properties['signInActivity'] -and $u.signInActivity) { $u.signInActivity.lastSignInDateTime } else { $null }
    return [PSCustomObject]@{
        Konto                  = $u.displayName
        UPN                    = $u.userPrincipalName
        Logowanie              = $(if ($u.accountEnabled) { 'Dozwolone' } else { 'Zablokowane' })
        'Ostatnie logowanie'   = $lastSignIn
        'Sesje ważne od'       = $u.signInSessionsValidFromDateTime
        'Hasło zmienione'      = $u.lastPasswordChangeDateTime
        'Synchronizowane z AD' = [bool]$u.onPremisesSyncEnabled
        Typ                    = $(if ("$($u.userType)" -eq 'Guest') { 'Gość' } else { 'Członek' })
        __flag                 = $(if (-not $u.accountEnabled) { 'warn' } else { '' })
    }
}

function Get-HTM365UserDetail {
    param ([Parameter(Mandatory)][string]$Id)

    $select = "id,displayName,givenName,surname,userPrincipalName,mail,otherMails,proxyAddresses,accountEnabled,jobTitle,department,companyName,officeLocation,mobilePhone,businessPhones,streetAddress,city,postalCode,country,usageLocation,employeeId,userType,createdDateTime,lastPasswordChangeDateTime,onPremisesSyncEnabled,onPremisesSamAccountName,assignedLicenses"
    $user = Invoke-HTGraphRequest -Uri "users/$Id`?`$select=$select"

    $manager = $null
    try { $manager = Invoke-HTGraphRequest -Uri "users/$Id/manager?`$select=displayName,userPrincipalName" } catch { }

    $groups = @()
    try {
        $groups = @(Invoke-HTGraphRequest -Uri "users/$Id/memberOf/microsoft.graph.group?`$select=displayName&`$top=999" -All | ForEach-Object { $_.displayName } | Sort-Object)
    }
    catch { $groups = @("(brak uprawnień do odczytu)") }

    $licenses = @()
    try {
        $licenses = @(Invoke-HTGraphRequest -Uri "users/$Id/licenseDetails" | ForEach-Object { $_.skuPartNumber } | Sort-Object)
    }
    catch { }

    $methods = @()
    try {
        $methods = @(Get-HTM365AuthMethods -Id $Id | ForEach-Object { "$($_.Type): $($_.Detail)" })
    }
    catch { $methods = @("(brak uprawnień do odczytu metod)") }

    $signIn = $null
    try {
        $activity = Invoke-HTGraphRequest -Uri "users/$Id`?`$select=signInActivity"
        $signIn = $activity.signInActivity.lastSignInDateTime
    }
    catch { }

    return [ordered]@{
        "Nazwa wyświetlana" = $user.displayName
        "UPN"               = $user.userPrincipalName
        "E-mail"            = $user.mail
        "Konto włączone"    = [bool]$user.accountEnabled
        "Typ"               = $user.userType
        "Stanowisko"        = $user.jobTitle
        "Dział"             = $user.department
        "Przełożony"        = if ($manager) { "$($manager.displayName) <$($manager.userPrincipalName)>" } else { "" }
        "Kontakt"           = [ordered]@{
            "Imię"           = $user.givenName
            "Nazwisko"       = $user.surname
            "Firma"          = $user.companyName
            "Biuro"          = $user.officeLocation
            "Telefon komórkowy" = $user.mobilePhone
            "Telefon służbowy"  = @($user.businessPhones)
            "Adres"          = (@($user.streetAddress, $user.postalCode, $user.city, $user.country) | Where-Object { $_ }) -join ", "
            "Lokalizacja użycia" = $user.usageLocation
            "ID pracownika"  = $user.employeeId
        }
        "Konto"             = [ordered]@{
            "Utworzono"             = $user.createdDateTime
            "Ostatnia zmiana hasła" = $user.lastPasswordChangeDateTime
            "Ostatnie logowanie"    = $signIn
            "Synchronizacja z AD"   = [bool]$user.onPremisesSyncEnabled
            "Login AD"              = $user.onPremisesSamAccountName
            "Aliasy"                = @($user.proxyAddresses)
            "ID obiektu"            = $user.id
        }
        "Licencje ($($licenses.Count))"    = [ordered]@{ "Licencje" = $licenses }
        "Metody MFA ($($methods.Count))"   = [ordered]@{ "Metody" = $methods }
        "Grupy ($($groups.Count))"         = [ordered]@{ "Członkostwo" = $groups }
    }
}

<#
    Zestawienie kont (konto = wiersz) ze szczegółów Get-HTM365UserDetail - porównanie wielu kont zamiast «wiersz = pole»
    (130 kont × kilkadziesiąt pól). __detail - pełne szczegóły do okna po dwukliku.
#>
function ConvertTo-HTM365UserSummaryRow {
    param ([Parameter(Mandatory)][System.Collections.IDictionary]$Detail)
    $section = {
        param([string]$Prefix)
        $key = @($Detail.Keys | Where-Object { "$_" -like "$Prefix*" })[0]
        if ($key -and $Detail[$key] -is [System.Collections.IDictionary]) { return $Detail[$key] }
        return @{}
    }
    $contact = & $section 'Kontakt'
    $account = & $section 'Konto'
    $licenses = @((& $section 'Licencje').Values | ForEach-Object { $_ } | Where-Object { $_ })
    $methods = @((& $section 'Metody MFA').Values | ForEach-Object { $_ } | Where-Object { $_ -and "$_" -notmatch '^\(brak' })
    $groups = @((& $section 'Grupy').Values | ForEach-Object { $_ } | Where-Object { $_ -and "$_" -notmatch '^\(brak' })
    $mfa = @($methods | Where-Object { "$_" -notmatch '^(Hasło|Password)\b' })
    $friendly = Get-Command -Name Get-HTSkuFriendlyName -ErrorAction Ignore
    $enabled = [bool]$Detail['Konto włączone']
    return [PSCustomObject]@{
        Konto                   = $Detail['Nazwa wyświetlana']
        UPN                     = $Detail['UPN']
        'E-mail'                = $Detail['E-mail']
        Włączone                = $enabled
        Typ                     = $Detail['Typ']
        Stanowisko              = $Detail['Stanowisko']
        Dział                   = $Detail['Dział']
        Firma                   = $contact['Firma']
        Przełożony              = $Detail['Przełożony']
        'Telefon komórkowy'     = $contact['Telefon komórkowy']
        'Lokalizacja użycia'    = $contact['Lokalizacja użycia']
        Utworzono               = $account['Utworzono']
        'Ostatnie logowanie'    = $account['Ostatnie logowanie']
        'Ostatnia zmiana hasła' = $account['Ostatnia zmiana hasła']
        'Synchronizacja z AD'   = $account['Synchronizacja z AD']
        Licencje                = (@($licenses | ForEach-Object { if ($friendly) { Get-HTSkuFriendlyName "$_" } else { "$_" } }) -join ', ')
        'Metody MFA'            = (@($mfa | ForEach-Object { ("$_" -split ':')[0].Trim() } | Select-Object -Unique) -join ', ')
        Grupy                   = $groups.Count
        __detail                = $Detail
        __flag                  = $(if (-not $enabled) { 'muted' } elseif ($mfa.Count -eq 0 -and $Detail['Typ'] -ne 'Guest') { 'warn' } else { '' })
    }
}

# Wyszukanie użytkownika po UPN / ID
function Resolve-HTM365User {
    param ([Parameter(Mandatory)][string]$Identity)
    $escaped = [uri]::EscapeDataString($Identity)
    return Invoke-HTGraphRequest -Uri "users/$escaped`?`$select=id,displayName,userPrincipalName,mail"
}

# Reset hasła
function Reset-HTM365UserPassword {
    param (
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Password,
        [bool]$ForceChange = $true
    )
    $body = @{
        passwordProfile = @{
            password                      = $Password
            forceChangePasswordNextSignIn = $ForceChange
        }
    }
    Invoke-HTGraphRequest -Uri "users/$Id" -Method PATCH -Body $body | Out-Null
}

# Blokada / odblokowanie logowania
function Set-HTM365UserEnabled {
    param (
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][bool]$Enabled,
        [bool]$RevokeSessions = $false
    )
    Invoke-HTGraphRequest -Uri "users/$Id" -Method PATCH -Body @{ accountEnabled = $Enabled } | Out-Null
    if ($RevokeSessions) { Revoke-HTM365UserSessions -Id $Id }
}

# Unieważnienie sesji (tokenów odświeżania)
function Revoke-HTM365UserSessions {
    param ([Parameter(Mandatory)][string]$Id)
    Invoke-HTGraphRequest -Uri "users/$Id/revokeSignInSessions" -Method POST -Body @{} | Out-Null
}

# Licencje przypisane bezpośrednio do użytkownika
function Get-HTM365UserLicenses {
    param ([Parameter(Mandatory)][string]$Id)
    return @(Invoke-HTGraphRequest -Uri "users/$Id/licenseDetails" | ForEach-Object {
            [PSCustomObject]@{
                SkuId         = $_.skuId
                SkuPartNumber = $_.skuPartNumber
            }
        })
}

# Przypisanie / usunięcie licencji
function Set-HTM365UserLicense {
    param (
        [Parameter(Mandatory)][string]$Id,
        [string[]]$AddSkuIds = @(),
        [string[]]$RemoveSkuIds = @(),
        [string]$UsageLocation
    )

    if ($AddSkuIds.Count -gt 0) {
        $user = Invoke-HTGraphRequest -Uri "users/$Id`?`$select=usageLocation"
        if (-not $user.usageLocation) {
            $location = if ($UsageLocation) { $UsageLocation } elseif ($Global:DefaultUsageLocation) { $Global:DefaultUsageLocation } else { "PL" }
            Invoke-HTGraphRequest -Uri "users/$Id" -Method PATCH -Body @{ usageLocation = $location } | Out-Null
            Write-Log -Message "Ustawiono lokalizację użycia '$location' (wymagana do przypisania licencji)." -Type "Info"
        }
    }

    $body = @{
        addLicenses    = @($AddSkuIds | ForEach-Object { @{ skuId = $_; disabledPlans = @() } })
        removeLicenses = @($RemoveSkuIds)
    }
    Invoke-HTGraphRequest -Uri "users/$Id/assignLicense" -Method POST -Body $body | Out-Null
}

function Remove-HTM365DirectLicenses {
    <#
        Usuwa licencje bezpośrednie konta po jednej - błąd jednej licencji (np. «User does not have a corresponding
        license» dla licencji z grupy lub samodzielnej rejestracji) nie blokuje pozostałych.
        Zwraca @{ Removed = @(skuId); Failed = @(@{ SkuId; Name; Error }) }. -Names: skuId -> nazwa do komunikatów.
    #>
    param ([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string[]]$SkuIds, [hashtable]$Names = @{})
    $removed = New-Object System.Collections.Generic.List[string]
    $failed = New-Object System.Collections.Generic.List[object]
    foreach ($sku in @($SkuIds | Where-Object { $_ } | Select-Object -Unique)) {
        try {
            Set-HTM365UserLicense -Id $Id -RemoveSkuIds @($sku)
            $removed.Add($sku)
        }
        catch {
            $message = [string]$_.Exception.Message
            if ($message -match 'does not have a corresponding license') { $message = 'licencja nie jest przypisana bezpośrednio (np. z grupy) - usuń konto z grupy' }
            $failed.Add([PSCustomObject]@{ SkuId = $sku; Name = $(if ($Names.ContainsKey($sku)) { $Names[$sku] } else { $sku }); Error = $message })
        }
    }
    return [PSCustomObject]@{ Removed = $removed.ToArray(); Failed = $failed.ToArray() }
}

function Get-HTM365AccountBackup {
    <#
        Kopia ustawień konta przed offboardingiem (AccountBackup.psm1 zapisuje ją do pliku): dane konta, logowanie,
        przełożony, licencje (bezpośrednie / z grup), grupy i metody MFA (informacyjnie). Skrzynkę dopisuje Exchange.
    #>
    param ([Parameter(Mandatory)][string]$Id)
    $select = 'id,displayName,userPrincipalName,mail,accountEnabled,jobTitle,department,companyName,officeLocation,usageLocation,assignedLicenses,licenseAssignmentStates'
    $u = Invoke-HTGraphRequest -Uri "users/$($Id)?`$select=$select"
    $skuNames = Get-HTSkuNameMap
    $states = @($u.licenseAssignmentStates | Where-Object { $_ })
    $licenses = foreach ($l in @($u.assignedLicenses | Where-Object { $_ })) {
        $sku = "$($l.skuId)"
        $direct = (-not $states.Count) -or (@($states | Where-Object { "$($_.skuId)" -eq $sku -and -not $_.assignedByGroup }).Count -gt 0)
        [ordered]@{ SkuId = $sku; SkuPartNumber = [string]$skuNames[$sku]; Name = (Get-HTSkuFriendlyName ($skuNames[$sku] ?? $sku)); Direct = $direct }
    }
    $manager = Get-HTM365UserManager -Id $Id
    $groups = foreach ($g in @(Get-HTM365UserGroups -Id $Id)) { [ordered]@{ Id = $g.Id; DisplayName = $g.DisplayName; Type = $g.Type; Mail = $g.Mail; Dynamic = [bool]$g.Dynamic; Synced = [bool]$g.Synced } }
    $methods = @()
    try { $methods = @(foreach ($mt in @(Get-HTM365AuthMethods -Id $Id)) { [ordered]@{ Type = [string]$mt.Type; Detail = [string]$mt.Detail } }) }
    catch { Write-Log -Message "Kopia konta $($u.userPrincipalName): metody MFA nieodczytane - $($_.Exception.Message)" -Type 'Warn' }
    return [ordered]@{
        Version     = 1
        Created     = (Get-Date).ToUniversalTime().ToString('o')
        CreatedBy   = [string]$env:USERNAME
        User        = [ordered]@{
            Id = $u.id; UserPrincipalName = $u.userPrincipalName; DisplayName = $u.displayName; Mail = $u.mail; AccountEnabled = [bool]$u.accountEnabled
            JobTitle = $u.jobTitle; Department = $u.department; CompanyName = $u.companyName; OfficeLocation = $u.officeLocation; UsageLocation = $u.usageLocation
        }
        Manager     = $(if ($manager) { [ordered]@{ Id = $manager.id; UserPrincipalName = $manager.userPrincipalName; DisplayName = $manager.displayName } } else { $null })
        Licenses    = @($licenses)
        Groups      = @($groups)
        AuthMethods = @($methods)
        Mailbox     = $null
    }
}

# Ujednolicony obiekt grupy
function ConvertTo-HTM365GroupObject {
    param ([Parameter(Mandatory)][object]$Group)
    $types = @($Group.groupTypes)
    $kind = if ($types -contains "Unified") { "Microsoft 365" }
    elseif ($Group.securityEnabled -and $Group.mailEnabled) { "Zabezpieczeń (mail)" }
    elseif ($Group.securityEnabled) { "Zabezpieczeń" }
    else { "Dystrybucyjna" }
    return [PSCustomObject]@{
        Id          = $Group.id
        DisplayName = $Group.displayName
        Type        = $kind
        Mail        = $Group.mail
        Dynamic     = ($types -contains "DynamicMembership")
        Synced      = [bool]$Group.onPremisesSyncEnabled
        Description = $Group.description
        MailNickname = [string]$Group.mailNickname
        Visibility  = [string]$Group.visibility
        Created     = $Group.createdDateTime
        MembershipRule = [string]$Group.membershipRule
        IsTeam      = (@($Group.resourceProvisioningOptions) -contains 'Team')
        SecurityEnabled = [bool]$Group.securityEnabled
    }
}

$script:GroupSelect = "id,displayName,description,groupTypes,securityEnabled,mailEnabled,mail,onPremisesSyncEnabled,mailNickname,visibility,createdDateTime,membershipRule,resourceProvisioningOptions"

# Grupy w tenancie
function Get-HTM365Groups {
    $groups = Invoke-HTGraphRequest -Uri "groups?`$select=$script:GroupSelect&`$top=999" -All
    return @($groups | ForEach-Object { ConvertTo-HTM365GroupObject -Group $_ } | Sort-Object DisplayName)
}

# Grupy, do których należy użytkownik (bezpośrednio)
function Get-HTM365UserGroups {
    param ([Parameter(Mandatory)][string]$Id)
    $groups = Invoke-HTGraphRequest -Uri "users/$Id/memberOf/microsoft.graph.group?`$select=$script:GroupSelect&`$top=999" -All
    return @($groups | ForEach-Object { ConvertTo-HTM365GroupObject -Group $_ } | Sort-Object DisplayName)
}

# Czy członkostwem grupy można zarządzać z tej aplikacji
function Test-HTM365GroupManageable {
    param ([Parameter(Mandatory)][object]$Group)
    return (-not $Group.Dynamic -and -not $Group.Synced)
}

# Dodanie użytkownika do grupy - grupy pocztowe (dystrybucyjne, zabezpieczeń z pocztą) przez Exchange Online
function Add-HTM365UserToGroup {
    param (
        [Parameter(Mandatory)][object]$Group,
        [Parameter(Mandatory)][object]$User
    )
    if ($Group.Type -in "Dystrybucyjna", "Zabezpieczeń (mail)") {
        if (-not $Global:ConnectedToExchange) { throw "Grupa '$($Group.DisplayName)' jest grupą pocztową - wymaga połączenia z Exchange Online." }
        Add-DistributionGroupMember -Identity $Group.Mail -Member $User.UserPrincipalName -BypassSecurityGroupManagerCheck -Confirm:$false -ErrorAction Stop
    }
    else {
        Add-HTM365GroupMember -GroupId $Group.Id -MemberId $User.Id
    }
}

# Usunięcie użytkownika z grupy
function Remove-HTM365UserFromGroup {
    param (
        [Parameter(Mandatory)][object]$Group,
        [Parameter(Mandatory)][object]$User
    )
    if ($Group.Type -in "Dystrybucyjna", "Zabezpieczeń (mail)") {
        if (-not $Global:ConnectedToExchange) { throw "Grupa '$($Group.DisplayName)' jest grupą pocztową - wymaga połączenia z Exchange Online." }
        Remove-DistributionGroupMember -Identity $Group.Mail -Member $User.UserPrincipalName -BypassSecurityGroupManagerCheck -Confirm:$false -ErrorAction Stop
    }
    else {
        Remove-HTM365GroupMember -GroupId $Group.Id -MemberId $User.Id
    }
}

# Wyszukanie grupy po nazwie lub ID
function Resolve-HTM365Group {
    param ([Parameter(Mandatory)][string]$Identity)
    if ($Identity -match '^[0-9a-fA-F-]{36}$') {
        return Invoke-HTGraphRequest -Uri "groups/$Identity`?`$select=id,displayName"
    }
    $name = $Identity.Replace("'", "''")
    $found = @(Invoke-HTGraphRequest -Uri "groups?`$filter=displayName eq '$([uri]::EscapeDataString($name))'&`$select=id,displayName")
    if ($found.Count -eq 0) { throw "Nie znaleziono grupy: $Identity" }
    if ($found.Count -gt 1) { throw "Znaleziono więcej niż jedną grupę o nazwie: $Identity" }
    return $found[0]
}

function Add-HTM365GroupMember {
    param (
        [Parameter(Mandatory)][string]$GroupId,
        [Parameter(Mandatory)][string]$MemberId
    )
    $body = @{ "@odata.id" = "https://graph.microsoft.com/v1.0/directoryObjects/$MemberId" }
    Invoke-HTGraphRequest -Uri "groups/$GroupId/members/`$ref" -Method POST -Body $body | Out-Null
}

#region Grupy jako obiekty (przestrzeń «Grupy i zespoły»)
function ConvertTo-HTM365DirectoryObjectRow {
    # Członek / właściciel grupy: użytkownik, grupa, urządzenie, kontakt albo aplikacja
    param([Parameter(Mandatory)]$Object)
    $kind = switch -Wildcard ([string]$Object.'@odata.type') {
        '*user' { if ($Object.userType -eq 'Guest') { 'Gość' } else { 'Użytkownik' } }
        '*group' { 'Grupa' }
        '*device' { 'Urządzenie' }
        '*orgContact' { 'Kontakt' }
        '*servicePrincipal' { 'Aplikacja' }
        default { 'Inny' }
    }
    return [PSCustomObject]@{
        Nazwa    = $Object.displayName
        Adres    = $(if ($Object.userPrincipalName) { $Object.userPrincipalName } elseif ($Object.mail) { $Object.mail } else { '' })
        Rodzaj   = $kind
        Włączone = $(if ($null -ne $Object.accountEnabled) { [bool]$Object.accountEnabled } else { $null })
        Id       = $Object.id
        __flag   = $(if ($Object.accountEnabled -eq $false) { 'muted' } elseif ($kind -eq 'Gość') { 'warn' } else { '' })
    }
}

function Get-HTM365GroupMembers {
    # Członkowie grupy (bezpośredni): użytkownicy, goście, grupy zagnieżdżone, urządzenia, kontakty
    param([Parameter(Mandatory)][string]$Id)
    $items = Invoke-HTGraphRequest -Uri "groups/$Id/members?`$select=id,displayName,userPrincipalName,mail,userType,accountEnabled&`$top=999" -All
    return @($items | ForEach-Object { ConvertTo-HTM365DirectoryObjectRow -Object $_ } | Sort-Object Nazwa)
}

function Get-HTM365GroupOwners {
    param([Parameter(Mandatory)][string]$Id)
    $items = Invoke-HTGraphRequest -Uri "groups/$Id/owners?`$select=id,displayName,userPrincipalName,mail,userType,accountEnabled&`$top=999" -All
    return @($items | ForEach-Object { ConvertTo-HTM365DirectoryObjectRow -Object $_ } | Sort-Object Nazwa)
}

function Test-HTM365GroupOwnersEditable {
    # Właścicieli grup pocztowych (dystrybucyjne, zabezpieczeń z pocztą) i synchronizowanych z AD zmienia się poza Graph
    param([Parameter(Mandatory)][object]$Group)
    return (-not $Group.Synced -and $Group.Type -notin 'Dystrybucyjna', 'Zabezpieczeń (mail)')
}

function Add-HTM365GroupOwner {
    param([Parameter(Mandatory)][string]$GroupId, [Parameter(Mandatory)][string]$UserId)
    Invoke-HTGraphRequest -Uri "groups/$GroupId/owners/`$ref" -Method POST -Body @{ '@odata.id' = "https://graph.microsoft.com/v1.0/users/$UserId" } | Out-Null
}

function Remove-HTM365GroupOwner {
    param([Parameter(Mandatory)][string]$GroupId, [Parameter(Mandatory)][string]$OwnerId)
    Invoke-HTGraphRequest -Uri "groups/$GroupId/owners/$OwnerId/`$ref" -Method DELETE | Out-Null
}

function Get-HTM365GroupChanges {
    # Zmiany grupy (PATCH): tylko pola, które się różnią; widoczność tylko dla grup Microsoft 365
    param([Parameter(Mandatory)][object]$Group, [string]$DisplayName, [AllowEmptyString()][string]$Description, [string]$Visibility = '')
    $body = [ordered]@{}
    if ($DisplayName -and $DisplayName.Trim() -ne [string]$Group.DisplayName) { $body.displayName = $DisplayName.Trim() }
    if ($PSBoundParameters.ContainsKey('Description') -and $Description.Trim() -ne ([string]$Group.Description).Trim()) { $body.description = $(if ($Description.Trim()) { $Description.Trim() } else { $null }) }
    if ($Visibility -and $Group.Type -eq 'Microsoft 365' -and $Visibility -ne [string]$Group.Visibility) { $body.visibility = $Visibility }
    return $body
}

function Set-HTM365Group {
    param([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][System.Collections.IDictionary]$Changes)
    if ($Changes.Count) { Invoke-HTGraphRequest -Uri "groups/$Id" -Method PATCH -Body $Changes | Out-Null }
}

function Remove-HTM365Group {
    # Usunięcie grupy (grupy Microsoft 365 - do przywrócenia przez 30 dni)
    param([Parameter(Mandatory)][string]$Id)
    Invoke-HTGraphRequest -Uri "groups/$Id" -Method DELETE | Out-Null
}

function Get-HTM365DeletedGroups {
    # Usunięte grupy (kosz katalogu - przywrócenie do 30 dni od usunięcia)
    $items = Invoke-HTGraphRequest -Uri "directory/deletedItems/microsoft.graph.group?`$select=id,displayName,mail,description,groupTypes,securityEnabled,mailEnabled,deletedDateTime&`$top=999" -All
    return @($items | ForEach-Object {
            $g = ConvertTo-HTM365GroupObject -Group $_
            $deleted = if ($_.deletedDateTime) { [datetime]$_.deletedDateTime } else { $null }
            [PSCustomObject]@{
                Grupa             = $g.DisplayName
                Typ               = $g.Type
                'E-mail'          = $g.Mail
                Usunięto          = $deleted
                'Usunięcie trwałe' = $(if ($deleted) { $deleted.AddDays(30) } else { $null })
                Opis              = $g.Description
                Id                = $g.Id
                __flag            = $(if ($deleted -and $deleted.AddDays(30) -lt (Get-Date).AddDays(3)) { 'warn' } else { '' })
            }
        } | Sort-Object Usunięto -Descending)
}

function Restore-HTM365DeletedGroup {
    param([Parameter(Mandatory)][string]$Id)
    Invoke-HTGraphRequest -Uri "directory/deletedItems/$Id/restore" -Method POST | Out-Null
}

function Remove-HTM365DeletedGroup {
    # Trwałe usunięcie z kosza katalogu (bez możliwości przywrócenia)
    param([Parameter(Mandatory)][string]$Id)
    Invoke-HTGraphRequest -Uri "directory/deletedItems/$Id" -Method DELETE | Out-Null
}

function Get-HTM365GroupHygiene {
    <#
        Grupy do uporządkowania: bez właściciela (poza grupami pocztowymi i synchronizowanymi z AD - te mają właścicieli
        poza Entra ID) i bez członków. Właściciele i członkowie z $expand (do 20 - wystarczy do oceny).
    #>
    $select = 'id,displayName,groupTypes,securityEnabled,mailEnabled,mail,onPremisesSyncEnabled,resourceProvisioningOptions,membershipRule'
    $owners = @{}
    foreach ($g in @(Invoke-HTGraphRequest -Uri "groups?`$select=$select&`$expand=owners(`$select=id)&`$top=100" -All)) { $owners[[string]$g.id] = @($g.owners).Count }
    $rows = foreach ($g in @(Invoke-HTGraphRequest -Uri "groups?`$select=$select&`$expand=members(`$select=id)&`$top=100" -All)) {
        $o = ConvertTo-HTM365GroupObject -Group $g
        $memberCount = @($g.members).Count
        $ownerCount = [int]$owners[[string]$g.id]
        $problems = @()
        if ($ownerCount -eq 0 -and (Test-HTM365GroupOwnersEditable -Group $o)) { $problems += 'bez właściciela' }
        if ($memberCount -eq 0 -and -not $o.Dynamic) { $problems += 'bez członków' }
        if (-not $problems.Count) { continue }
        [PSCustomObject]@{
            Grupa        = $o.DisplayName
            Typ          = $o.Type
            Problem      = ($problems -join ', ')
            Właściciele  = $ownerCount
            Członkowie   = $(if ($memberCount -ge 20) { '20+' } else { [string]$memberCount })
            'Zespół Teams' = $o.IsTeam
            'E-mail'     = $o.Mail
            Id           = $o.Id
            __flag       = $(if ($problems.Count -gt 1) { 'crit' } else { 'warn' })
        }
    }
    return @($rows | Sort-Object Grupa)
}
#endregion

function ConvertTo-HTMailNickname {
    # Alias poczty grupy (mailNickname) z nazwy: bez polskich znaków i spacji; litery, cyfry, myślnik, podkreślenie, kropka
    param([Parameter(Mandatory)][string]$Name)
    $n = ((ConvertTo-HTAsciiName $Name) -replace '[^A-Za-z0-9\-_\.]', '').Trim('.')
    if ($n.Length -gt 64) { $n = $n.Substring(0, 64).Trim('.') }
    return $n
}

function Get-HTM365GroupCreateBody {
    <#
        Treść żądania nowej grupy: -Type Security (zabezpieczeń - np. uprawnienia SharePoint, aplikacje, licencje grupowe)
        albo Microsoft365 (poczta, kalendarz, Teams, witryna; -Visibility Private/Public). Właściciele i członkowie:
        pierwsze 20 w żądaniu (limit Graph), pozostali - osobno po utworzeniu.
    #>
    param(
        [Parameter(Mandatory)][string]$DisplayName,
        [ValidateSet('Security', 'Microsoft365')][string]$Type = 'Security',
        [string]$MailNickname = '',
        [string]$Description = '',
        [ValidateSet('Private', 'Public')][string]$Visibility = 'Private',
        [string[]]$OwnerIds = @(),
        [string[]]$MemberIds = @()
    )
    $nick = if ($MailNickname) { $MailNickname } else { ConvertTo-HTMailNickname $DisplayName }
    if (-not $nick) { throw "Nie da się utworzyć aliasu z nazwy «$DisplayName» - podaj alias (litery, cyfry, myślnik)." }
    $body = [ordered]@{ displayName = $DisplayName.Trim(); mailNickname = $nick }
    if ($Description) { $body.description = $Description.Trim() }
    if ($Type -eq 'Microsoft365') { $body.groupTypes = @('Unified'); $body.mailEnabled = $true; $body.securityEnabled = $false; $body.visibility = $Visibility }
    else { $body.groupTypes = @(); $body.mailEnabled = $false; $body.securityEnabled = $true }
    $owners = @($OwnerIds | Where-Object { $_ } | Select-Object -Unique)
    $members = @($MemberIds | Where-Object { $_ } | Select-Object -Unique)
    if ($owners.Count) { $body['owners@odata.bind'] = @($owners | Select-Object -First 20 | ForEach-Object { "https://graph.microsoft.com/v1.0/users/$_" }) }
    if ($members.Count) { $body['members@odata.bind'] = @($members | Select-Object -First 20 | ForEach-Object { "https://graph.microsoft.com/v1.0/directoryObjects/$_" }) }
    return [PSCustomObject]@{ Body = $body; ExtraOwners = @($owners | Select-Object -Skip 20); ExtraMembers = @($members | Select-Object -Skip 20) }
}

function New-HTM365Group {
    # Nowa grupa Entra ID (Get-HTM365GroupCreateBody); zwraca obiekt grupy jak Get-HTM365Groups
    param(
        [Parameter(Mandatory)][string]$DisplayName,
        [ValidateSet('Security', 'Microsoft365')][string]$Type = 'Security',
        [string]$MailNickname = '',
        [string]$Description = '',
        [ValidateSet('Private', 'Public')][string]$Visibility = 'Private',
        [string[]]$OwnerIds = @(),
        [string[]]$MemberIds = @()
    )
    $request = Get-HTM365GroupCreateBody @PSBoundParameters
    $g = Invoke-HTGraphRequest -Uri 'groups' -Method POST -Body $request.Body
    foreach ($id in @($request.ExtraMembers)) { Add-HTM365GroupMember -GroupId $g.id -MemberId $id }
    foreach ($id in @($request.ExtraOwners)) { Invoke-HTGraphRequest -Uri "groups/$($g.id)/owners/`$ref" -Method POST -Body @{ '@odata.id' = "https://graph.microsoft.com/v1.0/directoryObjects/$id" } | Out-Null }
    return (ConvertTo-HTM365GroupObject -Group $g)
}

function Get-HTSPGroupClaim {
    <#
        Login grupy Entra ID dla uprawnień SharePoint (EnsureUser): grupa Microsoft 365 - członkowie
        (c:0o.c|federateddirectoryclaimprovider|<id>), grupa zabezpieczeń - c:0t.c|tenant|<id>.
    #>
    param([Parameter(Mandatory)]$Group)
    $id = [string]$Group.Id
    if (-not $id) { throw 'Grupa bez identyfikatora.' }
    if ([string]$Group.Type -eq 'Microsoft 365') { return "c:0o.c|federateddirectoryclaimprovider|$id" }
    return "c:0t.c|tenant|$id"
}

function Remove-HTM365GroupMember {
    param (
        [Parameter(Mandatory)][string]$GroupId,
        [Parameter(Mandatory)][string]$MemberId
    )
    Invoke-HTGraphRequest -Uri "groups/$GroupId/members/$MemberId/`$ref" -Method DELETE | Out-Null
}

# Mapowanie typów metod uwierzytelniania na ścieżki API
$script:AuthMethodMap = @{
    "#microsoft.graph.microsoftAuthenticatorAuthenticationMethod" = @{ Name = "Microsoft Authenticator"; Path = "microsoftAuthenticatorMethods" }
    "#microsoft.graph.phoneAuthenticationMethod"                  = @{ Name = "Telefon (SMS/połączenie)"; Path = "phoneMethods" }
    "#microsoft.graph.fido2AuthenticationMethod"                  = @{ Name = "Klucz FIDO2"; Path = "fido2Methods" }
    "#microsoft.graph.softwareOathAuthenticationMethod"           = @{ Name = "Token OATH (aplikacja)"; Path = "softwareOathMethods" }
    "#microsoft.graph.windowsHelloForBusinessAuthenticationMethod" = @{ Name = "Windows Hello"; Path = "windowsHelloForBusinessMethods" }
    "#microsoft.graph.emailAuthenticationMethod"                  = @{ Name = "E-mail (SSPR)"; Path = "emailMethods" }
    "#microsoft.graph.temporaryAccessPassAuthenticationMethod"    = @{ Name = "Temporary Access Pass"; Path = "temporaryAccessPassMethods" }
    "#microsoft.graph.passwordAuthenticationMethod"               = @{ Name = "Hasło"; Path = $null }
}

# Metody uwierzytelniania użytkownika
function Get-HTM365AuthMethods {
    param ([Parameter(Mandatory)][string]$Id)
    return @(Invoke-HTGraphRequest -Uri "users/$Id/authentication/methods" | ForEach-Object {
            $type = $_.'@odata.type'
            $info = $script:AuthMethodMap[$type]
            $detail = @($_.displayName, $_.phoneNumber, $_.emailAddress, $_.model, $_.deviceTag) | Where-Object { $_ } | Select-Object -First 1
            [PSCustomObject]@{
                Id        = $_.id
                Type      = if ($info) { $info.Name } else { $type -replace '#microsoft.graph.', '' }
                Detail    = $detail
                ApiPath   = if ($info) { $info.Path } else { $null }
                Removable = [bool]($info -and $info.Path)
                Created   = $_.createdDateTime
            }
        })
}

# Usunięcie metody uwierzytelniania
function Remove-HTM365AuthMethod {
    param (
        [Parameter(Mandatory)][string]$UserId,
        [Parameter(Mandatory)][object]$Method
    )
    if (-not $Method.Removable) { throw "Metody '$($Method.Type)' nie można usunąć." }
    Invoke-HTGraphRequest -Uri "users/$UserId/authentication/$($Method.ApiPath)/$($Method.Id)" -Method DELETE | Out-Null
}

# Normalizacja numeru do formatu wymaganego przez API metod uwierzytelniania: "+48 600100200"
# Numer bez prefiksu traktowany jest jako polski. Kod kraju oddzielony spacją jest zachowywany.
function ConvertTo-HTGraphPhoneNumber {
    param ([Parameter(Mandatory)][string]$PhoneNumber)
    $clean = (($PhoneNumber -replace '[^\d\+\s]', '').Trim() -replace '\s+', ' ')
    if ($clean -notmatch '^\+') { return "+48 " + ($clean -replace '\s', '') }
    if ($clean -match '^\+(\d{1,3})\s+(.+)$') { return "+$($matches[1]) " + ($matches[2] -replace '\s', '') }
    $digits = $clean.Substring(1)
    # Kody jednocyfrowe: 1 (NANP), 7 (RU/KZ); pozostałe przyjmujemy jako dwucyfrowe (np. 48, 49, 44)
    $codeLength = if ($digits -match '^[17]') { 1 } else { 2 }
    return "+$($digits.Substring(0, $codeLength)) $($digits.Substring($codeLength))"
}

# Dodanie numeru telefonu jako metody MFA
function Add-HTM365PhoneMethod {
    param (
        [Parameter(Mandatory)][string]$UserId,
        [Parameter(Mandatory)][string]$PhoneNumber,
        [ValidateSet("mobile", "alternateMobile", "office")][string]$PhoneType = "mobile"
    )
    $number = ConvertTo-HTGraphPhoneNumber -PhoneNumber $PhoneNumber
    Invoke-HTGraphRequest -Uri "users/$UserId/authentication/phoneMethods" -Method POST -Body @{ phoneNumber = $number; phoneType = $PhoneType } | Out-Null
    return $number
}

# Wygenerowanie Temporary Access Pass
function New-HTM365TemporaryAccessPass {
    param (
        [Parameter(Mandatory)][string]$UserId,
        [ValidateRange(10, 43200)][int]$LifetimeInMinutes = 60,
        [bool]$IsUsableOnce = $true
    )
    $tap = Invoke-HTGraphRequest -Uri "users/$UserId/authentication/temporaryAccessPassMethods" -Method POST -Body @{
        lifetimeInMinutes = $LifetimeInMinutes
        isUsableOnce      = $IsUsableOnce
    }
    return $tap
}

# Aktualizacja danych kontaktowych (tylko przekazane pola)
function Set-HTM365UserContact {
    param (
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][hashtable]$Properties
    )
    $allowed = "displayName", "givenName", "surname", "jobTitle", "department", "companyName", "officeLocation", "mobilePhone", "businessPhones", "streetAddress", "city", "postalCode", "country", "usageLocation", "employeeId"
    $body = @{}
    foreach ($key in $Properties.Keys) {
        if ($allowed -notcontains $key) { throw "Nieobsługiwana właściwość: $key" }
        $value = $Properties[$key]
        if ($key -eq "businessPhones") {
            $body[$key] = @($value | Where-Object { $_ })
        }
        else {
            $body[$key] = if ([string]::IsNullOrWhiteSpace("$value")) { $null } else { "$value" }
        }
    }
    if ($body.Count -eq 0) { return }
    Invoke-HTGraphRequest -Uri "users/$Id" -Method PATCH -Body $body | Out-Null
}

# Urządzenia użytkownika (Intune + zarejestrowane w Entra ID)
function Get-HTM365UserDevices {
    param ([Parameter(Mandatory)][string]$Id)

    $result = New-Object System.Collections.Generic.List[object]
    try {
        foreach ($d in (Invoke-HTGraphRequest -Uri "users/$Id/managedDevices?`$select=deviceName,operatingSystem,osVersion,complianceState,lastSyncDateTime,serialNumber,model" -All)) {
            $result.Add([PSCustomObject]@{
                    Źródło        = "Intune"
                    Nazwa         = $d.deviceName
                    System        = "$($d.operatingSystem) $($d.osVersion)"
                    Zgodność      = $d.complianceState
                    Model         = $d.model
                    'Numer seryjny'      = $d.serialNumber
                    'Ostatnia aktywność' = $d.lastSyncDateTime
                })
        }
    }
    catch { Write-Log -Message "Nie udało się pobrać urządzeń Intune: $($_.Exception.Message)" -Type "Warn" }

    try {
        foreach ($d in (Invoke-HTGraphRequest -Uri "users/$Id/registeredDevices" -All)) {
            $result.Add([PSCustomObject]@{
                    Źródło        = "Entra ID"
                    Nazwa         = $d.displayName
                    System        = "$($d.operatingSystem) $($d.operatingSystemVersion)"
                    Zgodność      = if ($null -ne $d.isCompliant) { if ($d.isCompliant) { "compliant" } else { "noncompliant" } } else { "" }
                    Model         = $d.model
                    'Numer seryjny'      = ""
                    'Ostatnia aktywność' = $d.approximateLastSignInDateTime
                })
        }
    }
    catch { Write-Log -Message "Nie udało się pobrać urządzeń Entra ID: $($_.Exception.Message)" -Type "Warn" }

    return $result.ToArray()
}

# Nowy użytkownik
function New-HTM365User {
    param (
        [Parameter(Mandatory)][string]$DisplayName,
        [Parameter(Mandatory)][string]$UserPrincipalName,
        [Parameter(Mandatory)][string]$Password,
        [string]$GivenName,
        [string]$Surname,
        [string]$JobTitle,
        [string]$Department,
        [string]$UsageLocation,
        [string]$CompanyName,
        [string]$OfficeLocation,
        [bool]$ForceChange = $true,
        [bool]$AccountEnabled = $true
    )
    $body = @{
        accountEnabled    = $AccountEnabled
        displayName       = $DisplayName
        userPrincipalName = $UserPrincipalName
        mailNickname      = ($UserPrincipalName.Split("@")[0] -replace '[^a-zA-Z0-9\.\-_]', '')
        passwordProfile   = @{ password = $Password; forceChangePasswordNextSignIn = $ForceChange }
    }
    if ($GivenName) { $body.givenName = $GivenName }
    if ($Surname) { $body.surname = $Surname }
    if ($JobTitle) { $body.jobTitle = $JobTitle }
    if ($Department) { $body.department = $Department }
    if ($CompanyName) { $body.companyName = $CompanyName }
    if ($OfficeLocation) { $body.officeLocation = $OfficeLocation }
    $location = if ($UsageLocation) { $UsageLocation } else { $Global:DefaultUsageLocation }
    if ($location) { $body.usageLocation = $location }
    return Invoke-HTGraphRequest -Uri "users" -Method POST -Body $body
}

# Domeny zweryfikowane w tenancie (do tworzenia UPN)
function Get-HTM365Domains {
    return @(Invoke-HTGraphRequest -Uri "domains" | Where-Object { $_.isVerified } | Sort-Object { -not $_.isDefault }, id | ForEach-Object { $_.id })
}

#region Przełożony
function Get-HTM365UserManager {
    param ([Parameter(Mandatory)][string]$Id)
    try { return Invoke-HTGraphRequest -Uri "users/$Id/manager?`$select=id,displayName,userPrincipalName,jobTitle" }
    catch {
        if ("$($_.Exception.Message)" -match 'Request_ResourceNotFound|NotFound|404') { return $null }
        throw
    }
}

function Set-HTM365UserManager {
    param (
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$ManagerId
    )
    if ($Id -eq $ManagerId) { throw "Użytkownik nie może być swoim przełożonym." }
    $body = @{ "@odata.id" = "https://graph.microsoft.com/v1.0/users/$ManagerId" }
    Invoke-HTGraphRequest -Uri "users/$Id/manager/`$ref" -Method PUT -Body $body | Out-Null
}

function Remove-HTM365UserManager {
    param ([Parameter(Mandatory)][string]$Id)
    Invoke-HTGraphRequest -Uri "users/$Id/manager/`$ref" -Method DELETE | Out-Null
}
#endregion

#region Logowania (wymaga AuditLog.Read.All i licencji Entra ID P1)
function ConvertTo-HTSignInRow {
    param ([Parameter(Mandatory)][object]$SignIn)
    $code = [int]$SignIn.status.errorCode
    $location = @($SignIn.location.city, $SignIn.location.countryOrRegion) | Where-Object { $_ }
    return [PSCustomObject]@{
        Czas                = $SignIn.createdDateTime
        Użytkownik          = $SignIn.userPrincipalName
        Aplikacja           = $SignIn.appDisplayName
        "Adres IP"          = $SignIn.ipAddress
        Lokalizacja         = ($location -join ", ")
        Wynik               = if ($code -eq 0) { "Sukces" } else { "Błąd $code" }
        Powód               = $SignIn.status.failureReason
        "Wymagane MFA"      = ("$($SignIn.authenticationRequirement)" -eq "multiFactorAuthentication")
        "Dostęp warunkowy"  = $SignIn.conditionalAccessStatus
        Klient              = $SignIn.clientAppUsed
        System              = $SignIn.deviceDetail.operatingSystem
        Przeglądarka        = $SignIn.deviceDetail.browser
        Urządzenie          = $SignIn.deviceDetail.displayName
        Ryzyko              = $SignIn.riskLevelDuringSignIn
        __flag              = if ($code -ne 0) { "crit" } elseif ("$($SignIn.riskLevelDuringSignIn)" -in "medium", "high") { "warn" } else { "" }
    }
}

# Ostatnie logowania użytkownika
function Get-HTM365SignIns {
    param (
        [Parameter(Mandatory)][string]$UserId,
        [ValidateRange(1, 1000)][int]$Top = 50,
        [switch]$FailedOnly
    )
    $filter = "userId eq '$UserId'"
    if ($FailedOnly) { $filter += " and status/errorCode ne 0" }
    $items = Invoke-HTGraphRequest -Uri "auditLogs/signIns?`$filter=$([uri]::EscapeDataString($filter))&`$top=$Top"
    return @($items | ForEach-Object { ConvertTo-HTSignInRow -SignIn $_ })
}

# Nieudane logowania w organizacji z ostatnich godzin
function Get-HTM365FailedSignIns {
    param ([ValidateRange(1, 720)][int]$Hours = 24, [ValidateRange(1, 5000)][int]$Max = 1000)
    $since = (Get-Date).ToUniversalTime().AddHours(-$Hours).ToString("yyyy-MM-ddTHH:mm:ssZ")
    $filter = "createdDateTime ge $since and status/errorCode ne 0"
    $uri = "auditLogs/signIns?`$filter=$([uri]::EscapeDataString($filter))&`$top=500"
    $result = New-Object System.Collections.Generic.List[object]
    $response = Invoke-MgGraphRequest -Uri (Resolve-HTGraphUri -Uri $uri) -Method GET -OutputType PSObject -ErrorAction Stop
    while ($response) {
        foreach ($item in @($response.value)) { if ($item) { $result.Add((ConvertTo-HTSignInRow -SignIn $item)) } }
        if ($result.Count -ge $Max -or -not $response.'@odata.nextLink') { break }
        $response = Invoke-MgGraphRequest -Uri $response.'@odata.nextLink' -Method GET -OutputType PSObject -ErrorAction Stop
    }
    return $result.ToArray()
}

#region Logi logowań całej organizacji (1 / 7 / 30 dni)
$script:SignInLogKinds = [ordered]@{
    Interactive    = 'Interaktywne (logowania użytkowników)'
    NonInteractive = 'Nieinteraktywne (aplikacje odnawiają dostęp)'
    All            = 'Interaktywne i nieinteraktywne'
}
$script:SignInLogResults = [ordered]@{ All = 'Wszystkie'; Success = 'Udane'; Failure = 'Nieudane' }
$script:SignInLogViews = [ordered]@{
    Entries   = 'Wpisy (wiersz = logowanie)'
    Accounts  = 'Konta (wiersz = konto)'
    Apps      = 'Aplikacje'
    Countries = 'Kraje'
    Errors    = 'Błędy logowania'
}
$script:SignInLogPeriods = [ordered]@{ '1' = 'Ostatni dzień (24 h)'; '7' = 'Ostatnie 7 dni'; '30' = 'Ostatnie 30 dni' }
# Przegląd logowań (Bezpieczeństwo): najpierw «Wymaga uwagi», potem widoki logów
$script:SignInOverviewViews = [ordered]@{
    Findings  = 'Wymaga uwagi'
    Accounts  = 'Konta (wiersz = konto)'
    Entries   = 'Wpisy (wiersz = logowanie)'
    Apps      = 'Aplikacje'
    Countries = 'Kraje'
    Errors    = 'Błędy logowania'
}
# Kody nieudanych logowań z hasłem albo MFA (seria przed udanym logowaniem - możliwe odgadnięte hasło)
$script:SignInCredentialFailures = @(50126, 50053, 50055, 50056, 50034, 500121)
function Get-HTSignInOverviewViews { return $script:SignInOverviewViews }
function Get-HTSignInLogKinds { return $script:SignInLogKinds }
function Get-HTSignInLogResults { return $script:SignInLogResults }
function Get-HTSignInLogViews { return $script:SignInLogViews }
function Get-HTSignInLogPeriods { return $script:SignInLogPeriods }

# Filtr OData dziennika logowań: okres, wynik, konto (pełny UPN albo jego początek), początek nazwy aplikacji, rodzaj
function Get-HTM365SignInLogFilter {
    param(
        [ValidateRange(1, 30)][int]$Days = 1,
        [ValidateSet('All', 'Success', 'Failure')][string]$Result = 'All',
        [string]$User = '',
        [string]$App = '',
        [ValidateSet('Interactive', 'NonInteractive')][string]$Kind = 'Interactive',
        [datetime]$Now = (Get-Date)
    )
    $since = $Now.ToUniversalTime().AddDays(-$Days).ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    $parts = New-Object System.Collections.Generic.List[string]
    $parts.Add("createdDateTime ge $since")
    if ($Result -eq 'Success') { $parts.Add('status/errorCode eq 0') } elseif ($Result -eq 'Failure') { $parts.Add('status/errorCode ne 0') }
    $u = ([string]$User).Trim().Replace("'", "''")
    if ($u) { $parts.Add($(if ($u -match '^[^@\s]+@[^@\s]+\.[^@\s]+$') { "userPrincipalName eq '$u'" } else { "startswith(userPrincipalName,'$u')" })) }
    $a = ([string]$App).Trim().Replace("'", "''")
    if ($a) { $parts.Add("startswith(appDisplayName,'$a')") }
    if ($Kind -eq 'NonInteractive') { $parts.Add("signInEventTypes/any(t: t eq 'nonInteractiveUser')") }
    return ($parts -join ' and ')
}

# Czas logowania jako DateTime (Graph zwraca tekst ISO albo - po konwersji JSON - DateTime)
function Get-HTSignInTime {
    param([AllowNull()][object]$Value)
    if ($Value -is [datetime]) { return $Value }
    $parsed = [datetimeoffset]::MinValue
    if ([datetimeoffset]::TryParse([string]$Value, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) { return $parsed.LocalDateTime }
    return [datetime]::MinValue
}

function Invoke-HTSignInLogPage {
    param([Parameter(Mandatory)][string]$Uri)
    try { return Invoke-HTMgGraphRequest -Params @{ Uri = $Uri; Method = 'GET'; OutputType = 'PSObject'; ErrorAction = 'Stop' } }
    catch {
        if ("$($_.Exception.Message)" -match 'RequestFromNonPremiumTenant|NonPremium') { throw [System.InvalidOperationException]::new('Dziennik logowań przez Microsoft Graph wymaga licencji Entra ID P1 lub P2 w tenancie (bez niej - tylko centrum administracyjne Entra, 7 dni).', $_.Exception) }
        throw
    }
}

<#
    Logowania wszystkich kont z ostatnich -Days dni (1, 7, 30 - dziennik Entra ID przechowuje 30 dni, AuditLog.Read.All,
    Entra ID P1): interaktywne (v1.0), nieinteraktywne (beta, signInEventTypes) albo oba rodzaje. -Max ogranicza liczbę
    wpisów na rodzaj (najnowsze; nieinteraktywnych bywa bardzo dużo). Zwraca obiekty Graph z polem __kind, od najnowszych.
#>
function Get-HTM365SignInLog {
    param(
        [ValidateRange(1, 30)][int]$Days = 1,
        [ValidateSet('Interactive', 'NonInteractive', 'All')][string]$Kind = 'Interactive',
        [ValidateSet('All', 'Success', 'Failure')][string]$Result = 'All',
        [string]$User = '',
        [string]$App = '',
        [ValidateRange(1, 200000)][int]$Max = 5000
    )
    $kinds = if ($Kind -eq 'All') { @('Interactive', 'NonInteractive') } else { @($Kind) }
    $all = New-Object System.Collections.Generic.List[object]
    foreach ($k in $kinds) {
        $filter = Get-HTM365SignInLogFilter -Days $Days -Result $Result -User $User -App $App -Kind $k
        $uri = Resolve-HTGraphUri -Uri "auditLogs/signIns?`$filter=$([uri]::EscapeDataString($filter))&`$top=500" -Beta:($k -eq 'NonInteractive')
        $label = if ($k -eq 'NonInteractive') { 'nieinteraktywne' } else { 'interaktywne' }
        $count = 0
        $response = Invoke-HTSignInLogPage -Uri $uri
        while ($response) {
            foreach ($item in @($response.value)) {
                if (-not $item) { continue }
                $item | Add-Member -NotePropertyName __kind -NotePropertyValue $k -Force
                $all.Add($item)
                $count++
            }
            Write-Progress -Activity 'Logi logowań' -Status "$($label): pobrano $count"
            if ($count -ge $Max -or -not $response.'@odata.nextLink') { break }
            $response = Invoke-HTSignInLogPage -Uri $response.'@odata.nextLink'
        }
        if ($count -ge $Max) { Write-Log "Logi logowań ($label): pobrano limit $Max najnowszych wpisów - starsze pominięto (zawęź okres, konto, aplikację albo zwiększ limit)." "Warn" }
    }
    $sorted = @($all | Sort-Object -Property @{ Expression = { Get-HTSignInTime $_.createdDateTime } } -Descending)
    return $sorted
}

# Opis kodu błędu logowania (Diagnoza logowania), gdy moduł bezpieczeństwa jest wczytany
function Get-HTSignInLogErrorText {
    param([int]$Code, [string]$Reason = '')
    if ($Code -eq 0) { return '' }
    $hint = if (Get-Command -Name Get-HTSignInErrorHint -ErrorAction Ignore) { Get-HTSignInErrorHint -Code $Code } else { '' }
    if ($hint -and $hint -notlike 'Kod błędu*') { return $hint }
    return $Reason
}

<#
    Widoki logów logowań: Entries - wiersz = logowanie; Accounts - wiersz = konto (logowania udane/nieudane, ostatnie, kraje,
    adresy IP, aplikacje, najczęstszy błąd - wyróżnione dużo nieudanych, logowania z kilku krajów); Apps - wiersz = aplikacja;
    Countries - wiersz = kraj; Errors - wiersz = kod błędu z opisem.
#>
function ConvertTo-HTSignInLogView {
    param(
        [AllowEmptyCollection()][object[]]$SignIns = @(),
        [ValidateSet('Entries', 'Accounts', 'Apps', 'Countries', 'Errors', 'Findings')][string]$View = 'Entries'
    )
    $items = @($SignIns | Where-Object { $_ })
    $isFail = { param($s) [int]$s.status.errorCode -ne 0 }
    $latest = { param($list) $t = @($list | ForEach-Object { Get-HTSignInTime $_.createdDateTime } | Sort-Object -Descending); if ($t.Count -and $t[0] -gt [datetime]::MinValue) { $t[0] } else { $null } }
    $top = { param($values, [int]$N = 3) @($values | Where-Object { $_ } | Group-Object | Sort-Object -Property @{ Expression = 'Count'; Descending = $true }, @{ Expression = 'Name'; Descending = $false } | Select-Object -First $N | ForEach-Object { if ($_.Count -gt 1) { "$($_.Name) ($($_.Count))" } else { $_.Name } }) -join ', ' }
    switch ($View) {
        'Entries' {
            foreach ($s in $items) {
                $base = ConvertTo-HTSignInRow -SignIn $s
                $row = [ordered]@{
                    Czas       = $base.Czas
                    Użytkownik = $base.Użytkownik
                    Nazwa      = $s.userDisplayName
                    Aplikacja  = $base.Aplikacja
                    Zasób      = $s.resourceDisplayName
                    Rodzaj     = $(if ($s.__kind -eq 'NonInteractive' -or $s.isInteractive -eq $false) { 'Nieinteraktywne' } else { 'Interaktywne' })
                }
                foreach ($p in $base.PSObject.Properties) { if (-not $row.Contains($p.Name)) { $row[$p.Name] = $p.Value } }
                if ([int]$s.status.errorCode -ne 0) { $row['Opis błędu'] = Get-HTSignInLogErrorText -Code ([int]$s.status.errorCode) -Reason ([string]$s.status.failureReason) }
                [PSCustomObject]$row
            }
        }
        'Accounts' {
            $groups = @($items | Group-Object -Property { ([string]$_.userPrincipalName).ToLowerInvariant() })
            $rows = foreach ($g in $groups) {
                $list = @($g.Group)
                $failed = @($list | Where-Object { & $isFail $_ })
                $ok = @($list | Where-Object { -not (& $isFail $_) })
                $countries = @($list | ForEach-Object { $_.location.countryOrRegion } | Where-Object { $_ } | Select-Object -Unique | Sort-Object)
                $notes = New-Object System.Collections.Generic.List[string]
                if ($failed.Count -ge 10 -and $failed.Count -gt $ok.Count) { $notes.Add('dużo nieudanych logowań') }
                elseif ($failed.Count -and -not $ok.Count) { $notes.Add('tylko nieudane logowania') }
                if ($countries.Count -gt 1) { $notes.Add("logowania z kilku krajów: $($countries -join ', ')") }
                $topError = @($failed | Group-Object -Property { [int]$_.status.errorCode } | Sort-Object Count -Descending | Select-Object -First 1)
                [PSCustomObject]@{
                    Konto                = $list[0].userPrincipalName
                    Nazwa                = $list[0].userDisplayName
                    Logowań              = $list.Count
                    Udane                = $ok.Count
                    Nieudane             = $failed.Count
                    'Ostatnie udane'     = & $latest $ok
                    'Ostatnie nieudane'  = & $latest $failed
                    'Najczęstszy błąd'   = $(if ($topError) { $code = [int]$topError[0].Name; "$code ($($topError[0].Count)×): $(Get-HTSignInLogErrorText -Code $code -Reason ([string]$topError[0].Group[0].status.failureReason))" } else { '' })
                    Kraje                = ($countries -join ', ')
                    'Adresy IP'          = @($list | ForEach-Object { $_.ipAddress } | Where-Object { $_ } | Select-Object -Unique).Count
                    Aplikacje            = & $top @($list | ForEach-Object { $_.appDisplayName })
                    Uwagi                = ($notes -join '; ')
                    __flag               = $(if ($failed.Count -ge 10 -and $failed.Count -gt $ok.Count) { 'crit' } elseif ($notes.Count) { 'warn' } else { '' })
                }
            }
            @($rows | Sort-Object -Property @{ Expression = 'Nieudane'; Descending = $true }, @{ Expression = 'Logowań'; Descending = $true })
        }
        'Apps' {
            $rows = foreach ($g in @($items | Group-Object -Property { [string]$_.appDisplayName })) {
                $list = @($g.Group)
                $failed = @($list | Where-Object { & $isFail $_ })
                [PSCustomObject]@{
                    Aplikacja           = $(if ($g.Name) { $g.Name } else { '(bez nazwy)' })
                    Logowań             = $list.Count
                    Kont                = @($list | ForEach-Object { ([string]$_.userPrincipalName).ToLowerInvariant() } | Select-Object -Unique).Count
                    Nieudane            = $failed.Count
                    'Ostatnie logowanie' = & $latest $list
                    Zasoby              = & $top @($list | ForEach-Object { $_.resourceDisplayName })
                    __flag              = $(if ($list.Count -ge 5 -and $failed.Count * 2 -ge $list.Count) { 'warn' } else { '' })
                }
            }
            @($rows | Sort-Object -Property @{ Expression = 'Logowań'; Descending = $true })
        }
        'Countries' {
            $rows = foreach ($g in @($items | Group-Object -Property { [string]$_.location.countryOrRegion })) {
                $list = @($g.Group)
                $failed = @($list | Where-Object { & $isFail $_ })
                [PSCustomObject]@{
                    Kraj                = $(if ($g.Name) { $g.Name } else { '(nieznany)' })
                    Logowań             = $list.Count
                    Kont                = @($list | ForEach-Object { ([string]$_.userPrincipalName).ToLowerInvariant() } | Select-Object -Unique).Count
                    Udane               = $list.Count - $failed.Count
                    Nieudane            = $failed.Count
                    Miasta              = & $top @($list | ForEach-Object { $_.location.city }) 5
                    'Konta (przykłady)' = & $top @($list | ForEach-Object { $_.userPrincipalName }) 5
                    'Ostatnie logowanie' = & $latest $list
                    __flag              = $(if ($failed.Count -and $failed.Count -eq $list.Count) { 'crit' } else { '' })
                }
            }
            @($rows | Sort-Object -Property @{ Expression = 'Logowań'; Descending = $true })
        }
        'Errors' {
            $rows = foreach ($g in @($items | Where-Object { & $isFail $_ } | Group-Object -Property { [int]$_.status.errorCode })) {
                $list = @($g.Group)
                $code = [int]$g.Name
                [PSCustomObject]@{
                    Kod                 = $code
                    Liczba              = $list.Count
                    Kont                = @($list | ForEach-Object { ([string]$_.userPrincipalName).ToLowerInvariant() } | Select-Object -Unique).Count
                    Powód               = [string]$list[0].status.failureReason
                    Opis                = Get-HTSignInLogErrorText -Code $code -Reason ([string]$list[0].status.failureReason)
                    'Konta (przykłady)' = & $top @($list | ForEach-Object { $_.userPrincipalName }) 5
                    Aplikacje           = & $top @($list | ForEach-Object { $_.appDisplayName })
                    'Ostatnio'          = & $latest $list
                    __flag              = $(if ($code -in 50053, 50126, 53003) { 'warn' } else { '' })
                }
            }
            @($rows | Sort-Object -Property @{ Expression = 'Liczba'; Descending = $true })
        }
        'Findings' { ConvertTo-HTSignInFindings -SignIns $items }
    }
}

# Starszy protokół (IMAP, POP, SMTP AUTH, ActiveSync z hasłem…) - bez nowoczesnego uwierzytelniania, omija MFA
function Test-HTLegacySignIn {
    param([AllowNull()][object]$SignIn)
    $client = [string]$SignIn.clientAppUsed
    return [bool]($client -and $client -notin 'Browser', 'Mobile Apps and Desktop clients')
}

<#
    «Wymaga uwagi» - wnioski z logowań (wiersz = problem konta) z zaleceniem: dużo nieudanych logowań (atak na hasło),
    udane logowanie po serii nieudanych (możliwe odgadnięte hasło), odrzucone powiadomienia MFA, udane logowania z kilku
    krajów, starsze protokoły, ryzykowne logowania, blokada Smart Lockout, logowania bez MFA, blokada przez dostęp
    warunkowy. Kolejność: krytyczne, ostrzeżenia, informacje; w obrębie - liczba malejąco.
#>
function ConvertTo-HTSignInFindings {
    param([AllowEmptyCollection()][object[]]$SignIns = @())
    $rows = New-Object System.Collections.Generic.List[object]
    $isFail = { param($s) [int]$s.status.errorCode -ne 0 }
    $latest = { param($list) $t = @($list | ForEach-Object { Get-HTSignInTime $_.createdDateTime } | Sort-Object -Descending); if ($t.Count -and $t[0] -gt [datetime]::MinValue) { $t[0] } else { $null } }
    $top = { param($values, [int]$N = 3) @($values | Where-Object { $_ } | Group-Object | Sort-Object -Property @{ Expression = 'Count'; Descending = $true }, @{ Expression = 'Name'; Descending = $false } | Select-Object -First $N | ForEach-Object { if ($_.Count -gt 1) { "$($_.Name) ($($_.Count))" } else { $_.Name } }) -join ', ' }
    $add = {
        param([string]$Problem, $List, [int]$Count, [string]$Details, $Last, [string]$Advice, [string]$Flag)
        $rows.Add([PSCustomObject]@{
                Problem   = $Problem
                Konto     = [string]$List[0].userPrincipalName
                Nazwa     = [string]$List[0].userDisplayName
                Liczba    = $Count
                Szczegóły = $Details
                Ostatnio  = $Last
                Zalecenie = $Advice
                __flag    = $Flag
            })
    }
    foreach ($g in @($SignIns | Where-Object { $_ } | Group-Object -Property { ([string]$_.userPrincipalName).ToLowerInvariant() })) {
        $list = @($g.Group)
        $failed = @($list | Where-Object { & $isFail $_ })
        $ok = @($list | Where-Object { -not (& $isFail $_) })
        if ($failed.Count -ge 10 -and $failed.Count -gt $ok.Count) {
            & $add 'Dużo nieudanych logowań' $list $failed.Count "nieudane: $($failed.Count), udane: $($ok.Count); adresy IP: $(& $top @($failed | ForEach-Object { $_.ipAddress })); kraje: $(& $top @($failed | ForEach-Object { $_.location.countryOrRegion }))" (& $latest $failed) 'Możliwy atak na hasło (password spray, brute force). Sprawdź, czy konto ma MFA; zablokuj adresy IP (lokalizacje nazwane w dostępie warunkowym); po udanym logowaniu z nieznanego miejsca - reset hasła i unieważnienie sesji.' 'crit'
        }
        # Udane logowanie zaraz po serii (5+) nieudanych z hasłem albo MFA
        $streak = 0
        $hits = New-Object System.Collections.Generic.List[object]
        foreach ($s in @($list | Sort-Object -Property @{ Expression = { Get-HTSignInTime $_.createdDateTime } })) {
            if (& $isFail $s) { if ([int]$s.status.errorCode -in $script:SignInCredentialFailures) { $streak++ } }
            else {
                if ($streak -ge 5) { $hits.Add([PSCustomObject]@{ SignIn = $s; Streak = $streak }) }
                $streak = 0
            }
        }
        if ($hits.Count) {
            $h = $hits[$hits.Count - 1]
            $where = @($h.SignIn.ipAddress, $h.SignIn.location.city, $h.SignIn.location.countryOrRegion, $h.SignIn.appDisplayName) | Where-Object { $_ }
            & $add 'Udane logowanie po serii nieudanych' $list $hits.Count "po $($h.Streak) nieudanych próbach - udane logowanie: $($where -join ', ')" (Get-HTSignInTime $h.SignIn.createdDateTime) 'Hasło mogło zostać odgadnięte. Potwierdź z użytkownikiem; jeśli to nie on - zablokuj logowanie i unieważnij sesje, zresetuj hasło, sprawdź metody MFA i reguły skrzynki (przekierowania).' 'crit'
        }
        $mfaDenied = @($failed | Where-Object { [int]$_.status.errorCode -eq 500121 })
        if ($mfaDenied.Count -ge 3) {
            & $add 'Odrzucone lub nieukończone MFA' $list $mfaDenied.Count "nieudanych potwierdzeń MFA: $($mfaDenied.Count); adresy IP: $(& $top @($mfaDenied | ForEach-Object { $_.ipAddress }))" (& $latest $mfaDenied) 'Ktoś zna hasło i wywołuje powiadomienia MFA (atak zmęczenia MFA) albo użytkownik ma problem z aplikacją. Zapytaj użytkownika; jeśli nie on - reset hasła i unieważnienie sesji.' 'warn'
        }
        $countries = @($ok | ForEach-Object { $_.location.countryOrRegion } | Where-Object { $_ } | Group-Object | Sort-Object Count -Descending)
        if ($countries.Count -gt 1) {
            & $add 'Udane logowania z kilku krajów' $list $countries.Count (($countries | ForEach-Object { "$($_.Name) ($($_.Count))" }) -join ', ') (& $latest $ok) 'Sprawdź, czy to podróż albo VPN. Jeśli nie - reset hasła, unieważnienie sesji i weryfikacja metod MFA; rozważ zasadę dostępu warunkowego z lokalizacjami.' 'warn'
        }
        $legacy = @($ok | Where-Object { Test-HTLegacySignIn $_ })
        if ($legacy.Count) {
            & $add 'Starszy protokół (bez MFA)' $list $legacy.Count "klienci: $(& $top @($legacy | ForEach-Object { $_.clientAppUsed }))" (& $latest $legacy) 'Starsze protokoły (IMAP, POP, SMTP AUTH, ActiveSync z hasłem) omijają MFA. Zablokuj je zasadą dostępu warunkowego; SMTP AUTH wyłącz w skrzynce, jeśli nie jest potrzebny (np. skaner, aplikacja).' 'warn'
        }
        $risky = @($list | Where-Object { "$($_.riskLevelDuringSignIn)" -in 'medium', 'high' -or "$($_.riskState)" -in 'atRisk', 'confirmedCompromised' })
        if ($risky.Count) {
            $high = @($risky | Where-Object { "$($_.riskLevelDuringSignIn)" -eq 'high' -or "$($_.riskState)" -eq 'confirmedCompromised' }).Count
            & $add 'Ryzykowne logowanie' $list $risky.Count "wysokie: $high, średnie: $($risky.Count - $high); adresy IP: $(& $top @($risky | ForEach-Object { $_.ipAddress }))" (& $latest $risky) 'Bezpieczeństwo > Ryzykowni użytkownicy i Wykrycia ryzyka: sprawdź zdarzenia, potwierdź przejęcie konta albo odrzuć ryzyko.' $(if ($high) { 'crit' } else { 'warn' })
        }
        $locked = @($failed | Where-Object { [int]$_.status.errorCode -eq 50053 })
        if ($locked.Count) {
            & $add 'Blokada Smart Lockout' $list $locked.Count "adresy IP: $(& $top @($locked | ForEach-Object { $_.ipAddress }))" (& $latest $locked) 'Konto blokowane po wielu błędnych hasłach - zwykle atak z zewnątrz albo stare hasło zapisane na urządzeniu (telefon, drukarka, aplikacja pocztowa).' 'warn'
        }
        $noMfa = @($ok | Where-Object { "$($_.authenticationRequirement)" -eq 'singleFactorAuthentication' -and $_.__kind -ne 'NonInteractive' -and $_.isInteractive -ne $false })
        if ($noMfa.Count) {
            & $add 'Logowanie bez MFA' $list $noMfa.Count "udane logowania jednoskładnikowe: $($noMfa.Count); aplikacje: $(& $top @($noMfa | ForEach-Object { $_.appDisplayName }))" (& $latest $noMfa) 'Zarejestruj MFA i wymagaj go zasadą dostępu warunkowego (albo ustawieniami domyślnymi zabezpieczeń / MFA na koncie).' 'info'
        }
        $ca = @($failed | Where-Object { "$($_.conditionalAccessStatus)" -eq 'failure' })
        if ($ca.Count) {
            & $add 'Zablokowane przez dostęp warunkowy' $list $ca.Count "aplikacje: $(& $top @($ca | ForEach-Object { $_.appDisplayName }))" (& $latest $ca) 'Zasady zadziałały. Jeśli użytkownik zgłasza problem z logowaniem - Bezpieczeństwo > Dostęp warunkowy i Microsoft 365 > Diagnoza logowania.' 'info'
        }
    }
    $order = @{ crit = 0; warn = 1; info = 2 }
    return @($rows | Sort-Object -Property @{ Expression = { $order[[string]$_.__flag] } }, @{ Expression = 'Liczba'; Descending = $true }, @{ Expression = 'Konto'; Descending = $false })
}

<#
    Liczby do kafelków przeglądu logowań: logowania, nieudane (i odsetek), konta, kraje udanych logowań, konta bez MFA,
    starsze protokoły, ryzykowne, blokady dostępu warunkowego, konta wymagające uwagi (wnioski krytyczne i ostrzeżenia).
#>
function Get-HTSignInStats {
    param([AllowEmptyCollection()][object[]]$SignIns = @(), [AllowEmptyCollection()][object[]]$Findings = @())
    $items = @($SignIns | Where-Object { $_ })
    $failed = @($items | Where-Object { [int]$_.status.errorCode -ne 0 })
    $ok = @($items | Where-Object { [int]$_.status.errorCode -eq 0 })
    $upns = { param($list) @($list | ForEach-Object { ([string]$_.userPrincipalName).ToLowerInvariant() } | Where-Object { $_ } | Select-Object -Unique).Count }
    $noMfa = @($ok | Where-Object { "$($_.authenticationRequirement)" -eq 'singleFactorAuthentication' -and $_.__kind -ne 'NonInteractive' -and $_.isInteractive -ne $false })
    $legacy = @($items | Where-Object { Test-HTLegacySignIn $_ })
    $risky = @($items | Where-Object { "$($_.riskLevelDuringSignIn)" -in 'medium', 'high' -or "$($_.riskState)" -in 'atRisk', 'confirmedCompromised' })
    $attention = @($Findings | Where-Object { [string]$_.__flag -in 'crit', 'warn' })
    return [ordered]@{
        Total             = $items.Count
        Failed            = $failed.Count
        FailedPercent     = $(if ($items.Count) { [int][Math]::Round(100.0 * $failed.Count / $items.Count) } else { 0 })
        Accounts          = & $upns $items
        Countries         = @($ok | ForEach-Object { $_.location.countryOrRegion } | Where-Object { $_ } | Select-Object -Unique).Count
        NoMfaAccounts     = & $upns $noMfa
        Legacy            = $legacy.Count
        LegacyAccounts    = & $upns $legacy
        Risky             = $risky.Count
        CaBlocked         = @($failed | Where-Object { "$($_.conditionalAccessStatus)" -eq 'failure' }).Count
        AttentionAccounts = @($attention | ForEach-Object { ([string]$_.Konto).ToLowerInvariant() } | Select-Object -Unique).Count
        Critical          = @($Findings | Where-Object { [string]$_.__flag -eq 'crit' }).Count
    }
}
#endregion
#endregion

#region Raporty użytkowników
# Ostatnie logowanie (interaktywne lub nieinteraktywne - nowsze z dwóch)
function Get-HTM365LastSignIn {
    param ([AllowNull()][object]$SignInActivity)
    if (-not $SignInActivity) { return $null }
    $dates = @($SignInActivity.lastSignInDateTime, $SignInActivity.lastNonInteractiveSignInDateTime) | Where-Object { $_ } | ForEach-Object {
        $parsed = [datetimeoffset]::MinValue
        if ([datetimeoffset]::TryParse("$_", [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$parsed)) { $parsed.LocalDateTime }
    }
    return @($dates | Sort-Object -Descending)[0]
}

# Użytkownicy bez logowania od wskazanej liczby dni (wymaga AuditLog.Read.All i Entra ID P1)
function Get-HTM365InactiveUsers {
    param (
        [ValidateRange(1, 3650)][int]$Days = 90,
        [switch]$IncludeDisabled,
        [switch]$IncludeGuests
    )
    $select = "id,displayName,userPrincipalName,accountEnabled,userType,createdDateTime,assignedLicenses,department,signInActivity"
    $users = Invoke-HTGraphRequest -Uri "users?`$select=$select&`$top=999" -All
    $skuNames = Get-HTSkuNameMap
    $hideSystem = Test-HTHideSystemAccounts
    foreach ($u in $users) {
        if ($hideSystem -and (Test-HTSystemAccount $u)) { continue }
        if (-not $IncludeDisabled -and -not $u.accountEnabled) { continue }
        if (-not $IncludeGuests -and $u.userType -eq "Guest") { continue }
        $last = Get-HTM365LastSignIn -SignInActivity $u.signInActivity
        $idle = Get-HTDaysSince $last
        $createdDays = Get-HTDaysSince $u.createdDateTime
        $inactive = if ($null -eq $idle) { $null -eq $createdDays -or $createdDays -ge $Days } else { $idle -ge $Days }
        if (-not $inactive) { continue }
        [PSCustomObject]@{
            Nazwa                 = $u.displayName
            UPN                   = $u.userPrincipalName
            Typ                   = $u.userType
            Włączone              = [bool]$u.accountEnabled
            Dział                 = $u.department
            "Ostatnie logowanie"  = $last
            "Dni bez logowania"   = if ($null -ne $idle) { $idle } else { "nigdy" }
            Licencje              = (@($u.assignedLicenses | ForEach-Object { $skuNames["$($_.skuId)"] ?? "$($_.skuId)" }) -join ", ")
            Utworzono             = $u.createdDateTime
            Id                    = $u.id
            __flag                = if (@($u.assignedLicenses).Count -gt 0) { "warn" } else { "" }
        }
    }
}

# Konta gości
function Get-HTM365GuestUsers {
    $select = "id,displayName,userPrincipalName,mail,accountEnabled,createdDateTime,externalUserState,externalUserStateChangeDateTime,signInActivity"
    $users = Invoke-HTGraphRequest -Uri "users?`$filter=userType eq 'Guest'&`$select=$select&`$top=999" -All
    foreach ($u in $users) {
        $last = Get-HTM365LastSignIn -SignInActivity $u.signInActivity
        $days = Get-HTDaysSince $last
        [PSCustomObject]@{
            Nazwa                = $u.displayName
            "E-mail"             = $u.mail
            Włączone             = [bool]$u.accountEnabled
            "Stan zaproszenia"   = $u.externalUserState
            "Zmiana stanu"       = $u.externalUserStateChangeDateTime
            Utworzono            = $u.createdDateTime
            "Ostatnie logowanie" = $last
            "Dni bez logowania"  = if ($null -ne $days) { $days } else { "nigdy" }
            UPN                  = $u.userPrincipalName
            Id                   = $u.id
            __flag               = if ("$($u.externalUserState)" -eq "PendingAcceptance") { "muted" } elseif ($null -eq $days -or $days -ge 90) { "warn" } else { "" }
        }
    }
}

# Stan rejestracji metod uwierzytelniania (MFA, SSPR, passwordless)
#region Raporty użycia Microsoft 365 (Reports.Read.All; dane Microsoft z opóźnieniem 1-2 dni)
# Raport -> funkcja Graph (CSV) i kolumny: nagłówek CSV -> kolumna programu (w tej kolejności); Activity - daty aktywności
$script:UsageReports = [ordered]@{
    Active   = @{ Title = 'Aktywność kont (wszystkie usługi)'; Function = 'getOffice365ActiveUserDetail'; Activity = @('Exchange Last Activity Date', 'OneDrive Last Activity Date', 'SharePoint Last Activity Date', 'Teams Last Activity Date', 'Yammer Last Activity Date')
        Columns = [ordered]@{ 'Display Name' = 'Nazwa'; 'User Principal Name' = 'UPN'; 'Assigned Products' = 'Licencje'; 'Exchange Last Activity Date' = 'Poczta - ostatnio'; 'OneDrive Last Activity Date' = 'OneDrive - ostatnio'; 'SharePoint Last Activity Date' = 'SharePoint - ostatnio'; 'Teams Last Activity Date' = 'Teams - ostatnio' } }
    Mailbox  = @{ Title = 'Skrzynki: rozmiar i aktywność'; Function = 'getMailboxUsageDetail'; Activity = @('Last Activity Date')
        Columns = [ordered]@{ 'Display Name' = 'Nazwa'; 'User Principal Name' = 'UPN'; 'Recipient Type' = 'Typ skrzynki'; 'Storage Used (Byte)' = 'Zajęte'; 'Prohibit Send Quota (Byte)' = 'Limit wysyłania'; 'Issue Warning Quota (Byte)' = 'Limit ostrzeżenia'; 'Item Count' = 'Elementy'; 'Deleted Item Count' = 'Usunięte elementy'; 'Has Archive' = 'Archiwum'; 'Last Activity Date' = 'Ostatnia aktywność' } }
    OneDrive = @{ Title = 'OneDrive: rozmiar i aktywność'; Function = 'getOneDriveUsageAccountDetail'; Activity = @('Last Activity Date')
        Columns = [ordered]@{ 'Owner Display Name' = 'Nazwa'; 'Owner Principal Name' = 'UPN'; 'Storage Used (Byte)' = 'Zajęte'; 'Storage Allocated (Byte)' = 'Przydział'; 'File Count' = 'Pliki'; 'Active File Count' = 'Pliki aktywne'; 'Last Activity Date' = 'Ostatnia aktywność'; 'Site URL' = 'Adres' } }
    Teams    = @{ Title = 'Teams: aktywność kont'; Function = 'getTeamsUserActivityUserDetail'; Activity = @('Last Activity Date')
        Columns = [ordered]@{ 'Display Name' = 'Nazwa'; 'User Principal Name' = 'UPN'; 'Team Chat Message Count' = 'Wiadomości w zespołach'; 'Private Chat Message Count' = 'Czaty prywatne'; 'Call Count' = 'Połączenia'; 'Meeting Count' = 'Spotkania'; 'Meetings Organized Count' = 'Spotkania zorganizowane'; 'Last Activity Date' = 'Ostatnia aktywność'; 'Assigned Products' = 'Licencje'; 'User Id' = 'Id' } }
    Email    = @{ Title = 'Poczta: wysłane i odebrane'; Function = 'getEmailActivityUserDetail'; Activity = @('Last Activity Date')
        Columns = [ordered]@{ 'Display Name' = 'Nazwa'; 'User Principal Name' = 'UPN'; 'Send Count' = 'Wysłane'; 'Receive Count' = 'Odebrane'; 'Read Count' = 'Przeczytane'; 'Meeting Created Count' = 'Utworzone spotkania'; 'Last Activity Date' = 'Ostatnia aktywność'; 'Assigned Products' = 'Licencje' } }
    Sites    = @{ Title = 'Witryny SharePoint: rozmiar i aktywność'; Function = 'getSharePointSiteUsageDetail'; Activity = @('Last Activity Date')
        Columns = [ordered]@{ 'Site URL' = 'Adres'; 'Owner Display Name' = 'Właściciel'; 'Owner Principal Name' = 'UPN właściciela'; 'Storage Used (Byte)' = 'Zajęte'; 'Storage Allocated (Byte)' = 'Przydział'; 'File Count' = 'Pliki'; 'Active File Count' = 'Pliki aktywne'; 'Page View Count' = 'Wyświetlenia stron'; 'Visited Page Count' = 'Odwiedzone strony'; 'Last Activity Date' = 'Ostatnia aktywność'; 'Root Web Template' = 'Szablon' } }
    Apps     = @{ Title = 'Aplikacje Microsoft 365 (Office)'; Function = 'getM365AppUserDetail'; Activity = @('Last Activity Date')
        Columns = [ordered]@{ 'Display Name' = 'Nazwa'; 'User Principal Name' = 'UPN'; 'Last Activity Date' = 'Ostatnia aktywność'; 'Last Activation Date' = 'Ostatnia aktywacja'; 'Windows' = 'Windows'; 'Mac' = 'Mac'; 'Mobile' = 'Urządzenia mobilne'; 'Web' = 'Przeglądarka'; 'Outlook' = 'Outlook'; 'Word' = 'Word'; 'Excel' = 'Excel'; 'PowerPoint' = 'PowerPoint'; 'OneNote' = 'OneNote'; 'Teams' = 'Teams' } }
}
$script:UsagePeriods = [ordered]@{ D7 = 7; D30 = 30; D90 = 90; D180 = 180 }

function Get-HTM365UsageReports { return $script:UsageReports }
function Get-HTM365UsagePeriods { return $script:UsagePeriods }

function Get-HTM365UsageReportCsv {
    # Raport Microsoft Graph (reports/<funkcja>(period='D30')) - CSV pobierany do pliku tymczasowego
    param ([Parameter(Mandatory)][string]$Function, [ValidateSet('D7', 'D30', 'D90', 'D180')][string]$Period = 'D30')
    $file = Join-Path ([System.IO.Path]::GetTempPath()) ("ht-usage-{0}.csv" -f [guid]::NewGuid().ToString('N'))
    try {
        Invoke-HTMgGraphRequest -Params @{ Uri = (Resolve-HTGraphUri -Uri "reports/$Function(period='$Period')"); Method = 'GET'; OutputFilePath = $file; ErrorAction = 'Stop' } | Out-Null
        if (-not (Test-Path -LiteralPath $file)) { return @() }
        $text = [System.IO.File]::ReadAllText($file, [System.Text.Encoding]::UTF8).TrimStart([char]0xFEFF)
        if (-not $text.Trim()) { return @() }
        return @($text | ConvertFrom-Csv)
    }
    finally { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue }
}

function Test-HTConcealedReportName {
    # Nazwa ukryta w raportach (ustawienie organizacji): skrót szesnastkowy zamiast UPN
    param ([AllowNull()][AllowEmptyString()][string]$Value)
    return ([string]$Value -match '^[0-9A-Fa-f]{32}$')
}

function ConvertTo-HTUsageValue {
    # Wartość z CSV raportu: daty (rrrr-mm-dd), Yes/No i True/False, liczby; pusta - $null
    param ([AllowNull()][AllowEmptyString()][string]$Value)
    $v = ([string]$Value).Trim()
    if (-not $v) { return $null }
    if ($v -match '^(Yes|True)$') { return 'Tak' }
    if ($v -match '^(No|False)$') { return 'Nie' }
    if ($v -match '^\d{4}-\d{2}-\d{2}$') { return [datetime]::ParseExact($v, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture) }
    if ($v -match '^-?\d+$') { $n = 0L; if ([long]::TryParse($v, [ref]$n)) { return $n } }
    return $v
}

function ConvertFrom-HTUsageReportRows {
    <#
        Wiersze CSV raportu użycia jako wiersze programu: kolumny po polsku (rozmiary - tekst i bajty «(B)», daty,
        Tak/Nie), ostatnia aktywność ze wszystkich usług, dni bez aktywności, uwagi (licencja bez użycia w okresie,
        skrzynka prawie pełna, nazwa ukryta) i data danych. Konta usunięte - tylko z -IncludeDeleted.
    #>
    param (
        [Parameter(Mandatory)][string]$Report,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows,
        [int]$PeriodDays = 30,
        [switch]$IncludeDeleted
    )
    $def = $script:UsageReports[$Report]
    if (-not $def) { throw "Nieznany raport użycia: $Report" }
    foreach ($r in @($Rows | Where-Object { $_ })) {
        $props = @($r.PSObject.Properties.Name)
        if (-not $IncludeDeleted -and $props -contains 'Is Deleted' -and [string]$r.'Is Deleted' -eq 'True') { continue }
        $refresh = ConvertTo-HTUsageValue ([string]$r.'Report Refresh Date')
        $row = [ordered]@{}
        foreach ($src in $def.Columns.Keys) {
            if ($props -notcontains $src) { continue }
            $name = $def.Columns[$src]
            $raw = [string]$r.$src
            if ($src -like '*(Byte)') {
                $bytes = ConvertTo-HTUsageValue $raw
                $row[$name] = if ($null -ne $bytes) { Format-HTBytes $bytes } else { $null }
                $row["$name (B)"] = $bytes
            }
            elseif ($src -eq 'Assigned Products') { $row[$name] = (@($raw -split '\+' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) -join ', ') }
            else { $row[$name] = ConvertTo-HTUsageValue $raw }
        }
        $dates = @($def.Activity | Where-Object { $props -contains $_ } | ForEach-Object { ConvertTo-HTUsageValue ([string]$r.$_) } | Where-Object { $_ -is [datetime] } | Sort-Object -Descending)
        $last = if ($dates.Count) { $dates[0] } else { $null }
        if ($Report -eq 'Active') { $row['Ostatnia aktywność'] = $last }
        $reference = if ($refresh -is [datetime]) { $refresh } else { (Get-Date).Date }
        $row['Dni bez aktywności'] = if ($last) { [int]($reference - $last).TotalDays } else { $null }
        $notes = New-Object System.Collections.Generic.List[string]
        $flag = ''
        $licensed = ($props -contains 'Assigned Products' -and [string]$r.'Assigned Products') -or @($props | Where-Object { $_ -like 'Has * License' -and [string]$r.$_ -eq 'True' }).Count -gt 0
        if ($licensed -and (-not $last -or ($reference - $last).TotalDays -gt $PeriodDays)) { $notes.Add("licencja bez użycia w ostatnich $PeriodDays dniach"); $flag = 'warn' }
        if ($Report -eq 'Mailbox') {
            $used = ConvertTo-HTUsageValue ([string]$r.'Storage Used (Byte)')
            $limit = ConvertTo-HTUsageValue ([string]$r.'Prohibit Send Quota (Byte)')
            if ($used -is [long] -and $limit -is [long] -and $limit -gt 0) {
                $percent = [Math]::Round(100 * $used / $limit)
                $row['Zajęte (%)'] = [int]$percent
                if ($percent -ge 90) { $notes.Add("skrzynka prawie pełna ($percent% limitu wysyłania)"); $flag = $(if ($percent -ge 98) { 'crit' } else { 'warn' }) }
            }
        }
        foreach ($col in 'User Principal Name', 'Owner Principal Name', 'Display Name', 'Owner Display Name') {
            if ($props -contains $col -and (Test-HTConcealedReportName ([string]$r.$col))) { $notes.Add('nazwa ukryta (ustawienie organizacji)'); break }
        }
        $row['Uwagi'] = ($notes -join '; ')
        $row['Dane z dnia'] = $refresh
        $row['__flag'] = $flag
        [PSCustomObject]$row
    }
}

function Get-HTM365UsageReport {
    # Raport użycia Microsoft 365 (Reports.Read.All, rola np. Reports Reader albo Global Reader)
    param ([Parameter(Mandatory)][ValidateScript({ $script:UsageReports.Contains($_) })][string]$Report, [ValidateSet('D7', 'D30', 'D90', 'D180')][string]$Period = 'D30', [switch]$IncludeDeleted)
    $def = $script:UsageReports[$Report]
    $csv = @(Get-HTM365UsageReportCsv -Function $def.Function -Period $Period)
    $rows = @(ConvertFrom-HTUsageReportRows -Report $Report -Rows $csv -PeriodDays $script:UsagePeriods[$Period] -IncludeDeleted:$IncludeDeleted)
    if (@($rows | Where-Object { [string]$_.Uwagi -like '*nazwa ukryta*' }).Count) {
        Write-Log -Message "Raport użycia ($($def.Title)): nazwy kont są ukryte ustawieniem organizacji - «Pokaż nazwy kont w raportach» albo centrum administracyjne > Ustawienia organizacji > Raporty." -Type 'Warn'
    }
    return $rows
}

function Get-HTReportConcealedNames {
    # Czy raporty użycia ukrywają nazwy kont, grup i witryn (admin/reportSettings, ReportSettings.Read.All)
    return [bool](Invoke-HTGraphRequest -Uri 'admin/reportSettings').displayConcealedNames
}

function Set-HTReportConcealedNames {
    # Ukrywanie nazw w raportach użycia dla całej organizacji (ReportSettings.ReadWrite.All, rola Global Administrator)
    param ([Parameter(Mandatory)][bool]$Conceal)
    Invoke-HTGraphRequest -Uri 'admin/reportSettings' -Method PATCH -Body @{ displayConcealedNames = $Conceal } | Out-Null
}
#endregion

#region Rejestracja MFA i MFA na koncie (per-user MFA)
<#
    MFA na koncie (per-user MFA) - dla tenantów bez Entra ID P1 i dostępu warunkowego: «enabled» (konto objęte MFA,
    rejestracja metody przy najbliższym logowaniu; po rejestracji Microsoft zmienia stan na «enforced»), «enforced»
    (MFA wymagane przy każdym logowaniu), «disabled». Microsoft Graph beta: users/{id}/authentication/requirements,
    odczyt - Policy.Read.All, zmiana - Policy.ReadWrite.AuthenticationMethod (rola Authentication Policy Administrator).
#>
$script:PerUserMfaStates = [ordered]@{ disabled = 'Wyłączone'; enabled = 'Włączone'; enforced = 'Wymuszone' }

function Get-HTPerUserMfaStateLabel {
    param([AllowEmptyString()][AllowNull()][string]$State)
    if (-not $State) { return '' }
    if ($script:PerUserMfaStates.Contains($State)) { return $script:PerUserMfaStates[$State] }
    return $State
}

function Get-HTM365PerUserMfaStates {
    # Stan MFA na koncie dla wielu kont naraz (zapytania zbiorcze po 20): Id konta -> disabled / enabled / enforced
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Ids)
    $result = @{}
    $ids = @($Ids | Where-Object { $_ } | Select-Object -Unique)
    if (-not $ids.Count) { return $result }
    $batch = Invoke-HTGraphBatch -Beta -Requests @($ids | ForEach-Object { @{ Id = $_; Url = "users/$_/authentication/requirements" } })
    foreach ($id in $ids) {
        $b = $batch[$id]
        if ($b -and $b.Status -lt 300 -and $b.Body) { $result[$id] = [string]$b.Body.perUserMfaState }
    }
    return $result
}

function Set-HTM365PerUserMfaState {
    # Zmiana MFA na koncie (per-user): disabled / enabled / enforced
    param([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][ValidateSet('disabled', 'enabled', 'enforced')][string]$State)
    Invoke-HTGraphRequest -Uri "users/$Id/authentication/requirements" -Method PATCH -Body @{ perUserMfaState = $State } -Beta | Out-Null
}

function Get-HTSecurityDefaultsState {
    # Czy w tenancie włączone są ustawienia domyślne zabezpieczeń (Security Defaults); $null - nie udało się sprawdzić
    try { return [bool](Invoke-HTGraphRequest -Uri 'policies/identitySecurityDefaultsEnforcementPolicy').isEnabled }
    catch { Write-Verbose "Security Defaults: $($_.Exception.Message)"; return $null }
}

function Get-HTM365AuthMethodSummary {
    # Metody uwierzytelniania konta (lista z authentication/methods) - nazwy i czy jest metoda MFA (inna niż hasło)
    param([AllowEmptyCollection()][object[]]$Methods = @())
    $names = @(foreach ($mt in @($Methods | Where-Object { $_ })) {
            $type = [string]$mt.'@odata.type'
            $info = $script:AuthMethodMap[$type]
            if ($info) { $info.Name } else { $type -replace '#microsoft.graph.', '' -replace 'AuthenticationMethod$', '' }
        })
    $mfa = @($Methods | Where-Object { $_ -and [string]$_.'@odata.type' -notin '#microsoft.graph.passwordAuthenticationMethod', '#microsoft.graph.emailAuthenticationMethod' })
    return [PSCustomObject]@{ Names = @($names | Select-Object -Unique); HasMfa = ($mfa.Count -gt 0) }
}

function Get-HTM365MfaRegistration {
    <#
        Rejestracja MFA kont: z raportu Entra ID (userRegistrationDetails - wymaga Entra ID P1), a bez P1 - z metod
        uwierzytelniania każdego konta (zapytania zbiorcze, wolniej). Kolumny: konto, logowanie, data utworzenia,
        administrator, MFA zarejestrowane, metody i - z -PerUserState - stan MFA na koncie (per-user).
    #>
    param([switch]$PerUserState)
    $users = @{}
    foreach ($u in @(Invoke-HTGraphRequest -Uri "users?`$select=id,displayName,userPrincipalName,userType,accountEnabled,createdDateTime&`$top=999" -All)) { $users[[string]$u.id] = $u }
    $details = $null
    try { $details = @(Invoke-HTGraphRequest -Uri "reports/authenticationMethods/userRegistrationDetails?`$top=999" -All) }
    catch { Write-Log -Message "Rejestracja MFA: raport Entra ID niedostępny (zwykle brak Entra ID P1) - odczyt metod każdego konta. $($_.Exception.Message)" -Type 'Info' }
    $rows = New-Object System.Collections.Generic.List[object]
    if ($null -ne $details) {
        foreach ($r in $details) {
            $u = $users[[string]$r.id]
            $rows.Add([ordered]@{
                    Nazwa                = $r.userDisplayName
                    UPN                  = $r.userPrincipalName
                    Logowanie            = $(if ($u) { if ($u.accountEnabled) { 'Dozwolone' } else { 'Zablokowane' } } else { '' })
                    Utworzono            = $(if ($u -and $u.createdDateTime) { [datetime]$u.createdDateTime } else { $null })
                    Administrator        = [bool]$r.isAdmin
                    'MFA zarejestrowane' = [bool]$r.isMfaRegistered
                    'MFA możliwe'        = [bool]$r.isMfaCapable
                    SSPR                 = [bool]$r.isSsprRegistered
                    'Bez hasła'          = [bool]$r.isPasswordlessCapable
                    'Domyślna metoda'    = $r.userPreferredMethodForSecondaryAuthentication
                    Metody               = (@($r.methodsRegistered) -join ', ')
                    Typ                  = $r.userType
                    Id                   = [string]$r.id
                })
        }
    }
    else {
        $admins = @{}
        try { foreach ($a in @(Get-HTM365AdminRoles)) { if ($a.Id) { $admins[[string]$a.Id] = $true } } } catch { Write-Verbose "Role administracyjne: $($_.Exception.Message)" }
        $members = @($users.Values | Where-Object { [string]$_.userType -ne 'Guest' } | Sort-Object displayName)
        $batch = Invoke-HTGraphBatch -Requests @($members | ForEach-Object { @{ Id = [string]$_.id; Url = "users/$($_.id)/authentication/methods" } })
        foreach ($u in $members) {
            $b = $batch[[string]$u.id]
            $summary = if ($b -and $b.Status -lt 300) { Get-HTM365AuthMethodSummary -Methods @($b.Body.value) } else { $null }
            $rows.Add([ordered]@{
                    Nazwa                = $u.displayName
                    UPN                  = $u.userPrincipalName
                    Logowanie            = $(if ($u.accountEnabled) { 'Dozwolone' } else { 'Zablokowane' })
                    Utworzono            = $(if ($u.createdDateTime) { [datetime]$u.createdDateTime } else { $null })
                    Administrator        = [bool]$admins[[string]$u.id]
                    'MFA zarejestrowane' = $(if ($summary) { $summary.HasMfa } else { $null })
                    Metody               = $(if ($summary) { $summary.Names -join ', ' } else { "nie odczytano (HTTP $(if ($b) { $b.Status }))" })
                    Typ                  = $u.userType
                    Id                   = [string]$u.id
                })
        }
    }
    $states = if ($PerUserState) { Get-HTM365PerUserMfaStates -Ids @($rows | ForEach-Object { $_.Id }) } else { @{} }
    foreach ($r in $rows) {
        $o = [ordered]@{}
        foreach ($k in $r.Keys) {
            $o[$k] = $r[$k]
            # «MFA na koncie» zaraz za «MFA zarejestrowane»
            if ($k -eq 'MFA zarejestrowane' -and $PerUserState) { $o['MFA na koncie'] = Get-HTPerUserMfaStateLabel $states[[string]$r.Id] }
        }
        $o['__flag'] = if ($r['MFA zarejestrowane'] -eq $false -and $r.Administrator) { 'crit' } elseif ($r['MFA zarejestrowane'] -eq $false) { 'warn' } else { '' }
        [PSCustomObject]$o
    }
}
#endregion

# Aktywni użytkownicy (członkowie) bez licencji
function Get-HTM365UnlicensedUsers {
    $users = Invoke-HTGraphRequest -Uri "users?`$select=id,displayName,userPrincipalName,accountEnabled,userType,department,createdDateTime,assignedLicenses,onPremisesSyncEnabled&`$top=999" -All
    foreach ($u in $users) {
        if ($u.userType -eq "Guest" -or @($u.assignedLicenses).Count -gt 0) { continue }
        [PSCustomObject]@{
            Nazwa              = $u.displayName
            UPN                = $u.userPrincipalName
            Włączone           = [bool]$u.accountEnabled
            Dział              = $u.department
            "Synchronizacja AD" = [bool]$u.onPremisesSyncEnabled
            Utworzono          = $u.createdDateTime
            Id                 = $u.id
        }
    }
}

# Członkowie aktywnych ról katalogu (administratorzy)
function Get-HTM365AdminRoles {
    $roles = Invoke-HTGraphRequest -Uri "directoryRoles?`$expand=members(`$select=id,displayName,userPrincipalName)"
    foreach ($role in @($roles | Sort-Object displayName)) {
        foreach ($member in @($role.members)) {
            $type = "$($member.'@odata.type')" -replace '#microsoft.graph.', ''
            [PSCustomObject]@{
                Rola       = $role.displayName
                Członek    = $member.displayName
                UPN        = $member.userPrincipalName
                Typ        = $type
                "Opis roli" = $role.description
                Id         = $member.id
                __flag     = if ($role.displayName -eq "Global Administrator") { "warn" } else { "" }
            }
        }
    }
}

# Usunięci użytkownicy (kosz katalogu - 30 dni)
function Get-HTM365DeletedUsers {
    $items = Invoke-HTGraphRequest -Uri "directory/deletedItems/microsoft.graph.user?`$select=id,displayName,userPrincipalName,mail,deletedDateTime,jobTitle,department&`$top=999" -All
    foreach ($u in @($items | Sort-Object deletedDateTime -Descending)) {
        $deleted = Get-HTDaysSince $u.deletedDateTime
        [PSCustomObject]@{
            Nazwa             = $u.displayName
            UPN               = $u.userPrincipalName
            "E-mail"          = $u.mail
            Usunięto          = $u.deletedDateTime
            "Usunięcie trwałe za (dni)" = if ($null -ne $deleted) { [Math]::Max(0, 30 - $deleted) } else { "" }
            Dział             = $u.department
            Id                = $u.id
        }
    }
}

function Restore-HTM365DeletedUser {
    param ([Parameter(Mandatory)][string]$Id)
    return Invoke-HTGraphRequest -Uri "directory/deletedItems/$Id/restore" -Method POST -Body @{}
}

function Remove-HTM365DeletedUser {
    param ([Parameter(Mandatory)][string]$Id)
    Invoke-HTGraphRequest -Uri "directory/deletedItems/$Id" -Method DELETE | Out-Null
}

# Trwałe usunięcie konta użytkownika (trafia do kosza katalogu na 30 dni)
function Remove-HTM365User {
    param ([Parameter(Mandatory)][string]$Id)
    Invoke-HTGraphRequest -Uri "users/$Id" -Method DELETE | Out-Null
}
#endregion

#region Kondycja usług i centrum wiadomości (ServiceHealth.Read.All, ServiceMessage.Read.All)
function Get-HTM365ServiceHealth {
    $overviews = @(Invoke-HTGraphRequest -Uri "admin/serviceAnnouncement/healthOverviews?`$select=service,status")
    $issues = @()
    try { $issues = @(Invoke-HTGraphRequest -Uri "admin/serviceAnnouncement/issues?`$filter=isResolved eq false" -All) }
    catch { Write-Log -Message "Nie udało się pobrać listy incydentów: $($_.Exception.Message)" -Type "Warn" }
    $statusNames = @{
        serviceOperational = "Działa"; investigating = "Badanie problemu"; restoringService = "Przywracanie"; verifyingService = "Weryfikacja"
        serviceRestored = "Przywrócono"; postIncidentReviewPublished = "Raport po incydencie"; serviceDegradation = "Obniżona wydajność"
        serviceInterruption = "Przerwa w działaniu"; extendedRecovery = "Wydłużone przywracanie"; falsePositive = "Fałszywy alarm"
    }
    foreach ($o in @($overviews | Sort-Object service)) {
        $serviceIssues = @($issues | Where-Object { $_.service -eq $o.service })
        $status = "$($o.status)"
        [PSCustomObject]@{
            Usługa      = $o.service
            Stan        = $statusNames[$status] ?? $status
            Incydenty   = $serviceIssues.Count
            Szczegóły   = (@($serviceIssues | ForEach-Object { "[$($_.id)] $($_.title)" }) -join "`n")
            __flag      = if ($status -in "serviceInterruption", "extendedRecovery") { "crit" } elseif ($status -ne "serviceOperational" -or $serviceIssues.Count -gt 0) { "warn" } else { "" }
        }
    }
}

function Get-HTM365MessageCenter {
    param ([ValidateRange(1, 365)][int]$Days = 30)
    $since = (Get-Date).ToUniversalTime().AddDays(-$Days).ToString("yyyy-MM-ddTHH:mm:ssZ")
    $items = Invoke-HTGraphRequest -Uri "admin/serviceAnnouncement/messages?`$filter=lastModifiedDateTime ge $since&`$top=100" -All
    foreach ($m in @($items | Sort-Object lastModifiedDateTime -Descending)) {
        $body = "$($m.body.content)" -replace '(?i)<br\s*/?>', "`n" -replace '(?i)</p>', "`n" -replace '<[^>]+>', ''
        $body = [System.Net.WebUtility]::HtmlDecode($body).Trim()
        [PSCustomObject]@{
            Data                 = $m.lastModifiedDateTime
            Tytuł                = $m.title
            Kategoria            = $m.category
            Usługi               = (@($m.services) -join ", ")
            Ważność              = $m.severity
            "Wymaga działania do" = $m.actionRequiredByDateTime
            Treść                = if ($body.Length -gt 4000) { $body.Substring(0, 4000) + "…" } else { $body }
            Id                   = $m.id
            __flag               = if ($m.actionRequiredByDateTime) { "warn" } elseif ("$($m.severity)" -eq "critical") { "crit" } else { "" }
        }
    }
}
#endregion

#region Nazwy licencji
$script:SkuFriendlyNames = @{
    "ENTERPRISEPACK" = "Office 365 E3"; "ENTERPRISEPREMIUM" = "Office 365 E5"; "STANDARDPACK" = "Office 365 E1"; "DESKLESSPACK" = "Office 365 F3"
    "SPE_E3" = "Microsoft 365 E3"; "SPE_E5" = "Microsoft 365 E5"; "SPE_F1" = "Microsoft 365 F3"; "SPB" = "Microsoft 365 Business Premium"
    "O365_BUSINESS_PREMIUM" = "Microsoft 365 Business Standard"; "O365_BUSINESS_ESSENTIALS" = "Microsoft 365 Business Basic"
    "O365_BUSINESS" = "Microsoft 365 Apps for business"; "OFFICESUBSCRIPTION" = "Microsoft 365 Apps for enterprise"
    "EXCHANGESTANDARD" = "Exchange Online (Plan 1)"; "EXCHANGEENTERPRISE" = "Exchange Online (Plan 2)"; "EXCHANGEDESKLESS" = "Exchange Online Kiosk"
    "EMS" = "Enterprise Mobility + Security E3"; "EMSPREMIUM" = "Enterprise Mobility + Security E5"; "AAD_PREMIUM" = "Microsoft Entra ID P1"
    "AAD_PREMIUM_P2" = "Microsoft Entra ID P2"; "INTUNE_A" = "Microsoft Intune Plan 1"; "POWER_BI_PRO" = "Power BI Pro"; "POWER_BI_STANDARD" = "Power BI (bezpłatna)"
    "FLOW_FREE" = "Power Automate (bezpłatna)"; "TEAMS_EXPLORATORY" = "Teams Exploratory"; "MCOEV" = "Teams Phone Standard"; "MCOMEETADV" = "Audio Conferencing"
    "VISIOCLIENT" = "Visio Plan 2"; "PROJECTPROFESSIONAL" = "Project Plan 3"; "WINDOWS_STORE" = "Windows Store for Business"; "ATP_ENTERPRISE" = "Defender for Office 365 (Plan 1)"
    "Microsoft_Teams_Rooms_Pro" = "Teams Rooms Pro"; "Microsoft_365_Copilot" = "Microsoft 365 Copilot"; "Microsoft_Teams_Premium" = "Teams Premium"
    "DEVELOPERPACK_E5" = "Microsoft 365 E5 Developer (bez Windows i Audio Conferencing)"; "DEVELOPERPACK" = "Office 365 E3 Developer"
    "POWERAPPS_DEV" = "Power Apps dla deweloperów (bezpłatna)"; "POWERAPPS_VIRAL" = "Power Apps Plan 2 (wersja próbna)"; "POWERAPPS_PER_USER" = "Power Apps Premium"
    "Power_Pages_vTrial_for_Makers" = "Power Pages (wersja próbna dla twórców)"; "POWERAUTOMATE_ATTENDED_RPA" = "Power Automate Premium"; "FLOW_PER_USER" = "Power Automate (na użytkownika)"
    "POWER_BI_PREMIUM_PER_USER" = "Power BI Premium (na użytkownika)"; "PBI_PREMIUM_PER_USER" = "Power BI Premium (na użytkownika)"; "STREAM" = "Microsoft Stream"
    "SPE_E3_USGOV_DOD" = "Microsoft 365 E3 (DoD)"; "M365_F1" = "Microsoft 365 F1"; "SPE_F5_SEC" = "Microsoft 365 F5 Security"; "M365_E5_SUITE_COMPONENTS" = "Microsoft 365 E5 Suite"
    "IDENTITY_THREAT_PROTECTION" = "Microsoft 365 E5 Security"; "INFORMATION_PROTECTION_COMPLIANCE" = "Microsoft 365 E5 Compliance"; "MDATP_XPLAT" = "Defender for Endpoint P2"
    "DEFENDER_ENDPOINT_P1" = "Defender for Endpoint P1"; "THREAT_INTELLIGENCE" = "Defender for Office 365 (Plan 2)"; "Microsoft_Intune_Suite" = "Microsoft Intune Suite"
    "PROJECTPREMIUM" = "Project Plan 5"; "PROJECT_P1" = "Project Plan 1"; "VISIO_PLAN1_DEPT" = "Visio Plan 1"; "EXCHANGEARCHIVE_ADDON" = "Exchange Online Archiving"
    "MCOPSTN1" = "Plan połączeń krajowych Teams"; "PHONESYSTEM_VIRTUALUSER" = "Teams Phone - konto zasobu"; "Microsoft_Teams_Exploratory_Dept" = "Teams Exploratory"
    "RIGHTSMANAGEMENT" = "Azure Information Protection P1"; "CCIBOTS_PRIVPREV_VIRAL" = "Copilot Studio (wersja próbna)"; "Microsoft_Copilot_Studio_Viral_Trial" = "Copilot Studio (wersja próbna)"
}

# Funkcje w planach usług licencji - krótki opis «co zawiera» (kolejność = kolejność w opisie)
$script:ServicePlanFeatures = [ordered]@{
    '^EXCHANGE_S_(STANDARD|ENTERPRISE|DESKLESS|FOUNDATION)'                    = 'poczta Exchange'
    '^EXCHANGE_S_ARCHIVE'                                                       = 'archiwum poczty'
    '^(SHAREPOINT(STANDARD|ENTERPRISE|DESKLESS|_S_DEVELOPER)|ONEDRIVE)'       = 'SharePoint i OneDrive'
    '^(TEAMS1|TEAMS_FREE|TEAMS_AR)'                                             = 'Teams'
    '^OFFICESUBSCRIPTION|^O365_BUSINESS$|^OFFICE_BUSINESS'                      = 'aplikacje Office na komputer'
    '^SHAREPOINTWAC'                                                            = 'Office w przeglądarce'
    '^MCOEV'                                                                    = 'Teams Phone'
    '^MCOMEETADV'                                                               = 'Audio Conferencing'
    '^INTUNE_'                                                                  = 'Intune'
    '^AAD_PREMIUM$'                                                             = 'Entra ID P1'
    '^AAD_PREMIUM_P2'                                                           = 'Entra ID P2'
    '^(ATP_ENTERPRISE|THREAT_INTELLIGENCE)'                                     = 'Defender for Office 365'
    '^(MDE_|WINDEFATP|MDATP)'                                                   = 'Defender for Endpoint'
    '^(INFORMATION_PROTECTION|RMS_S_|MIP_S_)'                                   = 'ochrona informacji (Purview)'
    '^(LOCKBOX|EQUIVIO|INSIDER_RISK|COMMUNICATIONS_COMPLIANCE|M365_ADVANCED_AUDITING|PAM_ENTERPRISE)' = 'zgodność (Purview)'
    '^(WIN10_|WIN_ENT|WINDOWS_STORE|WINE5)'                                     = 'Windows Enterprise'
    '^POWERAPPS_'                                                               = 'Power Apps'
    '^FLOW_'                                                                    = 'Power Automate'
    '^(POWER_PAGES|POWERAPPS_PORTALS|DYN365_CDS_VIRAL_PAGES)'                  = 'Power Pages'
    '^(BI_AZURE_P|PBI_PREMIUM)'                                                 = 'Power BI'
    '^(PROJECT_|PROJECTWORKMANAGEMENT|PROJECT_CLIENT)'                          = 'Project / Planner'
    '^VISIO'                                                                    = 'Visio'
    '^(STREAM|MICROSOFTSTREAM)'                                                 = 'Stream'
    '^YAMMER'                                                                   = 'Viva Engage'
    '^(M365_COPILOT|Microsoft_Copilot|COPILOT_STUDIO|CCIBOTS)'                  = 'Copilot'
    '^(DYN365|D365_)'                                                           = 'Dynamics 365'
}

<#
    Oficjalna lista nazw licencji Microsoft («Product names and service plan identifiers for licensing», CSV) - pobierana
    na żądanie i zapisywana w %LOCALAPPDATA%\HelpdeskTools\LicenseNames.json (odświeżana co 30 dni).
#>
$script:LicenseCatalogUrl = 'https://download.microsoft.com/download/e/3/e/e3e9faf2-f28b-490a-9ada-c6089a1fc5b0/Product%20names%20and%20service%20plan%20identifiers%20for%20licensing.csv'
$script:LicenseCatalog = $null
$script:LicenseCatalogLoaded = $false
# Nieudane pobranie (np. blokada sieci) - kolejna próba dopiero na żądanie (-Refresh), bez czekania przy każdym odświeżeniu
$script:LicenseCatalogDownloadFailed = $false

function Get-HTLicenseCatalogPath {
    $base = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { [System.IO.Path]::GetTempPath() }
    return (Join-Path $base 'HelpdeskTools\LicenseNames.json')
}

function ConvertFrom-HTLicenseCatalogCsv {
    # Wiersze CSV Microsoft: Product_Display_Name, String_Id, GUID, Service_Plan_Name, Service_Plan_Id, Service_Plans_Included_Friendly_Names
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows)
    $products = @{}
    $plans = @{}
    foreach ($r in $Rows) {
        $sku = ([string]$r.String_Id).Trim()
        if (-not $sku) { continue }
        $name = ([string]$r.Product_Display_Name).Trim()
        if ($name -and -not $products.ContainsKey($sku)) { $products[$sku] = $name }
        $plan = ([string]$r.Service_Plan_Name).Trim()
        $friendly = ([string]$r.Service_Plans_Included_Friendly_Names).Trim()
        if ($plan -and $friendly -and -not $plans.ContainsKey($plan)) { $plans[$plan] = $friendly }
    }
    return @{ Products = $products; Plans = $plans; Updated = (Get-Date).ToUniversalTime().ToString('o') }
}

function Get-HTLicenseCatalog {
    <#
        Lista nazw licencji (Products: SKU -> nazwa, Plans: plan usługi -> nazwa). Z pliku w pamięci podręcznej; pobiera
        nową, gdy jej brak lub jest starsza niż 30 dni (-NoDownload: tylko plik, -Refresh: pobranie teraz). $null - brak listy.
    #>
    param([switch]$Refresh, [switch]$NoDownload)
    if ($script:LicenseCatalogLoaded -and -not $Refresh -and ($script:LicenseCatalog -or $NoDownload)) { return $script:LicenseCatalog }
    $path = Get-HTLicenseCatalogPath
    $catalog = $null
    if (Test-Path -LiteralPath $path) {
        try { $catalog = Get-Content -LiteralPath $path -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable -ErrorAction Stop }
        catch { Write-Log -Message "Lista nazw licencji: nie odczytano pliku $path - $($_.Exception.Message)" -Type 'Warn' }
    }
    $updated = [datetime]::MinValue
    $stale = -not $catalog -or -not [datetime]::TryParse([string]$catalog.Updated, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$updated) -or ((Get-Date).ToUniversalTime() - $updated.ToUniversalTime()).TotalDays -gt 30
    if (($Refresh -or ($stale -and -not $script:LicenseCatalogDownloadFailed)) -and -not $NoDownload) {
        $temp = Join-Path ([System.IO.Path]::GetTempPath()) ("HT_licencje_" + [guid]::NewGuid().ToString('N') + '.csv')
        try {
            Invoke-WebRequest -Uri $script:LicenseCatalogUrl -OutFile $temp -TimeoutSec 20 -UseBasicParsing -ErrorAction Stop
            $fresh = ConvertFrom-HTLicenseCatalogCsv -Rows @(Import-Csv -LiteralPath $temp -Encoding utf8)
            if ($fresh.Products.Count -lt 50) { throw "nieoczekiwany format pliku ($($fresh.Products.Count) licencji)" }
            $dir = Split-Path -Parent $path
            if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
            $fresh | ConvertTo-Json -Depth 4 -Compress | Set-Content -LiteralPath $path -Encoding utf8
            $catalog = $fresh
            $script:LicenseCatalogDownloadFailed = $false
            Write-Log -Message "Pobrano listę nazw licencji Microsoft ($($fresh.Products.Count) licencji)." -Type 'Info'
        }
        catch {
            $script:LicenseCatalogDownloadFailed = $true
            Write-Log -Message "Nie pobrano listy nazw licencji Microsoft: $($_.Exception.Message). Używane są nazwy wbudowane$(if ($catalog) { ' i zapisana lista' })." -Type 'Warn'
        }
        finally { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
    $script:LicenseCatalog = $catalog
    $script:LicenseCatalogLoaded = $true
    return $catalog
}

function Get-HTSkuFriendlyName {
    # Nazwa licencji: polska nazwa wbudowana, nazwa z oficjalnej listy Microsoft albo kod SKU
    param ([AllowEmptyString()][string]$SkuPartNumber)
    if (-not $SkuPartNumber) { return "" }
    $name = $script:SkuFriendlyNames[$SkuPartNumber]
    if ($name) { return $name }
    $catalog = Get-HTLicenseCatalog -NoDownload
    if ($catalog -and $catalog.Products -and $catalog.Products[$SkuPartNumber]) { return [string]$catalog.Products[$SkuPartNumber] }
    return $SkuPartNumber
}

function Get-HTSkuDescription {
    # Krótki opis «co zawiera» z planów usług licencji (np. «poczta Exchange, Teams, SharePoint i OneDrive»)
    param ([AllowEmptyCollection()][string[]]$ServicePlans = @())
    $features = New-Object System.Collections.Generic.List[string]
    foreach ($pattern in $script:ServicePlanFeatures.Keys) {
        if (@($ServicePlans | Where-Object { $_ -match $pattern }).Count -and -not $features.Contains($script:ServicePlanFeatures[$pattern])) { $features.Add($script:ServicePlanFeatures[$pattern]) }
    }
    return ($features -join ', ')
}

function Get-HTServicePlanNames {
    # Nazwy planów usług z oficjalnej listy (bez listy - kody planów)
    param ([AllowEmptyCollection()][string[]]$ServicePlans = @())
    $catalog = Get-HTLicenseCatalog -NoDownload
    return @($ServicePlans | Where-Object { $_ } | ForEach-Object { if ($catalog -and $catalog.Plans -and $catalog.Plans[$_]) { [string]$catalog.Plans[$_] } else { $_ } } | Sort-Object -Unique)
}

# Użytkownicy z przypisaną licencją
function Get-HTSkuUsers {
    param ([Parameter(Mandatory)][string]$SkuId)
    $filter = [uri]::EscapeDataString("assignedLicenses/any(x:x/skuId eq $SkuId)")
    $users = Invoke-HTGraphRequest -Uri "users?`$filter=$filter&`$count=true&`$select=id,displayName,userPrincipalName,accountEnabled,department&`$top=999" -All -ConsistencyLevelEventual
    return @($users | ForEach-Object {
            [PSCustomObject]@{ Nazwa = $_.displayName; UPN = $_.userPrincipalName; Włączone = [bool]$_.accountEnabled; Dział = $_.department }
        } | Sort-Object Nazwa)
}
#endregion

#region Licencje grupowe i licencje do odzyskania
$script:LicenseErrorNames = @{
    CountViolation                       = 'Brak wolnych licencji'
    MutuallyExclusiveViolation           = 'Konflikt z inną licencją (wykluczające się plany)'
    DependencyViolation                  = 'Brak wymaganej licencji lub planu'
    ProhibitedInUsageLocationViolation   = 'Licencja niedostępna w lokalizacji użycia'
    UniquenessViolation                  = 'Konflikt unikalności (np. adres proxy już używany)'
    Other                                = 'Inny błąd (np. konflikt adresu e-mail)'
}

function Get-HTM365GroupLicenseErrors {
    # Członkowie grupy z błędem licencji przypisanej przez tę grupę (licencjonowanie grupowe)
    param([Parameter(Mandatory)][string]$Id, [string]$GroupName = '', [hashtable]$SkuNames = $null)
    if ($null -eq $SkuNames) { $SkuNames = Get-HTSkuNameMap }
    $members = @(Invoke-HTGraphRequest -Uri "groups/$Id/membersWithLicenseErrors?`$select=id,displayName,userPrincipalName,usageLocation,licenseAssignmentStates&`$top=999" -All)
    foreach ($u in $members) {
        foreach ($st in @($u.licenseAssignmentStates | Where-Object { $_.assignedByGroup -eq $Id -and $_.error -and $_.error -ne 'None' })) {
            [PSCustomObject]@{
                Grupa              = $GroupName
                Użytkownik         = $u.displayName
                UPN                = $u.userPrincipalName
                Licencja           = Get-HTSkuFriendlyName ($SkuNames["$($st.skuId)"] ?? "$($st.skuId)")
                Błąd               = $st.error
                Opis               = $(if ($script:LicenseErrorNames.ContainsKey([string]$st.error)) { $script:LicenseErrorNames[[string]$st.error] } else { [string]$st.error })
                'Lokalizacja użycia' = $u.usageLocation
                Stan               = $st.state
                Id                 = $u.id
                GroupId            = $Id
                __flag             = 'crit'
            }
        }
    }
}

function Get-HTGroupLicenseErrors {
    # Grupy z błędami przypisania licencji i użytkownicy z błędem (licencjonowanie grupowe)
    $skuNames = Get-HTSkuNameMap
    $groups = @(Invoke-HTGraphRequest -Uri 'groups?$filter=hasMembersWithLicenseErrors eq true&$select=id,displayName,assignedLicenses&$top=999' -All)
    foreach ($g in $groups) { Get-HTM365GroupLicenseErrors -Id $g.id -GroupName $g.displayName -SkuNames $skuNames }
}

function Invoke-HTLicenseReprocess {
    # Ponowne przetworzenie licencji grupowych użytkownika (po usunięciu przyczyny błędu)
    param ([Parameter(Mandatory)][string]$UserId)
    Invoke-HTGraphRequest -Uri "users/$UserId/reprocessLicenseAssignment" -Method POST -Body @{} | Out-Null
}

function Get-HTReclaimableLicenses {
    <#
        Licencje do odzyskania: konta zablokowane albo bez logowania od -Days dni z przypisanymi licencjami.
        Kolumna «Przypisanie» rozróżnia licencje bezpośrednie (do usunięcia) i z grup (usuń z grupy).
    #>
    param ([int]$Days = 90, [switch]$IncludeGuests)
    $skuNames = Get-HTSkuNameMap
    $select = 'id,displayName,userPrincipalName,accountEnabled,userType,department,assignedLicenses,licenseAssignmentStates,signInActivity,createdDateTime'
    foreach ($u in @(Invoke-HTGraphRequest -Uri "users?`$filter=assignedLicenses/`$count ne 0&`$count=true&`$select=$select&`$top=999" -All -ConsistencyLevelEventual)) {
        if (-not $IncludeGuests -and $u.userType -eq 'Guest') { continue }
        $last = Get-HTM365LastSignIn -SignInActivity $u.signInActivity
        $idle = Get-HTDaysSince $last
        $created = Get-HTDaysSince $u.createdDateTime
        $inactive = if ($null -eq $idle) { $null -eq $created -or $created -ge $Days } else { $idle -ge $Days }
        if ($u.accountEnabled -and -not $inactive) { continue }
        $states = @($u.licenseAssignmentStates | Where-Object { $_ })
        # Bezpośrednie = przypisane do konta (assignedLicenses) i mające stan bez grupy
        $assigned = @($u.assignedLicenses | ForEach-Object { "$($_.skuId)" })
        $direct = @($states | Where-Object { -not $_.assignedByGroup -and $assigned -contains "$($_.skuId)" } | ForEach-Object { "$($_.skuId)" } | Select-Object -Unique)
        $byGroup = @($states | Where-Object { $_.assignedByGroup } | ForEach-Object { "$($_.skuId)" } | Select-Object -Unique)
        [PSCustomObject]@{
            Nazwa                = $u.displayName
            UPN                  = $u.userPrincipalName
            Włączone             = [bool]$u.accountEnabled
            Powód                = $(if (-not $u.accountEnabled) { 'konto zablokowane' } else { "brak logowania od $(if ($null -ne $idle) { "$idle dni" } else { 'utworzenia' })" })
            'Ostatnie logowanie' = $last
            Licencje             = (@($u.assignedLicenses | ForEach-Object { Get-HTSkuFriendlyName ($skuNames["$($_.skuId)"] ?? "$($_.skuId)") }) -join ', ')
            Przypisanie          = $(if ($byGroup.Count -and $direct.Count) { 'bezpośrednie i z grup' } elseif ($byGroup.Count) { 'z grup' } else { 'bezpośrednie' })
            # Licencje, które usunie «Usuń licencje bezpośrednie» (z grup zostają - usuwa się je przez członkostwo)
            'Do usunięcia'       = (@($direct | ForEach-Object { Get-HTSkuFriendlyName ($skuNames[$_] ?? $_) }) -join ', ')
            Dział                = $u.department
            Id                   = $u.id
            __direct             = $direct
            __directNames        = @($direct | ForEach-Object { Get-HTSkuFriendlyName ($skuNames[$_] ?? $_) })
            __flag               = if (-not $u.accountEnabled) { 'crit' } else { 'warn' }
        }
    }
}
#endregion

#region Masowe tworzenie kont (CSV)
$script:BulkUserColumns = @('Imie', 'Nazwisko', 'NazwaWyswietlana', 'Login', 'Domena', 'Stanowisko', 'Dzial', 'Firma', 'TelefonKomorkowy', 'Biuro', 'LokalizacjaUzycia', 'Licencje', 'Grupy', 'Przelozony', 'Haslo')

function Get-HTBulkUserTemplate {
    # Nagłówek i przykładowy wiersz szablonu CSV (separator ;)
    $example = [ordered]@{ Imie = 'Jan'; Nazwisko = 'Kowalski'; NazwaWyswietlana = ''; Login = ''; Domena = ''; Stanowisko = 'Specjalista'; Dzial = 'Sprzedaż'; Firma = ''; TelefonKomorkowy = '+48 600 000 000'; Biuro = ''
        LokalizacjaUzycia = 'PL'; Licencje = 'O365_BUSINESS_PREMIUM'; Grupy = 'Sprzedaż, Wszyscy'; Przelozony = 'anna.nowak@firma.pl'; Haslo = '' }
    # Wiele wartości w polu (licencje, grupy) - po przecinku; pola w cudzysłowach
    return ((@([PSCustomObject]$example | ConvertTo-Csv -Delimiter ';' -NoTypeInformation)) -join "`r`n")
}

function Import-HTBulkUserCsv {
    # Wiersze pliku CSV (separator ; albo , wykrywany z nagłówka, kodowanie UTF-8)
    param ([Parameter(Mandatory)][string]$Path)
    $first = Get-Content -LiteralPath $Path -TotalCount 1 -Encoding utf8
    $delimiter = if ($first -match ';') { ';' } else { ',' }
    return @(Import-Csv -LiteralPath $Path -Delimiter $delimiter -Encoding utf8 | Where-Object { @($_.PSObject.Properties | Where-Object { "$($_.Value)".Trim() }).Count -gt 0 })
}

function Test-HTBulkUserRow {
    <#
        Sprawdzenie wiersza CSV przed utworzeniem konta: wymagane pola, domena, unikalność UPN (w tenancie i pliku),
        nazwy licencji. Zwraca @{ Valid; Errors; Upn; DisplayName; Login; Domain }.
    #>
    param (
        [Parameter(Mandatory)][object]$Row,
        [AllowEmptyCollection()][string[]]$Domains = @(),
        [AllowEmptyCollection()][string[]]$ExistingUpns = @(),
        [AllowEmptyCollection()][string[]]$SeenUpns = @(),
        [AllowEmptyCollection()][string[]]$KnownSkus = @()
    )
    $get = { param($n) ([string]$Row.$n).Trim() }
    $errors = New-Object System.Collections.Generic.List[string]
    $given = & $get 'Imie'
    $surname = & $get 'Nazwisko'
    if (-not $given -and -not (& $get 'NazwaWyswietlana')) { $errors.Add('brak imienia') }
    if (-not $surname -and -not (& $get 'NazwaWyswietlana')) { $errors.Add('brak nazwiska') }
    $display = & $get 'NazwaWyswietlana'
    if (-not $display) { $display = ("$given $surname").Trim() }
    $login = & $get 'Login'
    if (-not $login -and $given -and $surname) { $login = (ConvertTo-HTAsciiName "$given.$surname").ToLowerInvariant() -replace '[^a-z0-9\.\-_]', '' }
    $domain = & $get 'Domena'
    if (-not $domain -and @($Domains).Count) { $domain = @($Domains)[0] }
    if ($login -match '@') { $parts = $login -split '@', 2; $login = $parts[0]; if (-not (& $get 'Domena')) { $domain = $parts[1] } }
    if (-not $login) { $errors.Add('brak loginu') }
    if (-not $domain) { $errors.Add('brak domeny') }
    elseif (@($Domains).Count -and @($Domains | Where-Object { $_ -ieq $domain }).Count -eq 0) { $errors.Add("domena $domain nie jest zweryfikowana w tenancie") }
    $upn = if ($login -and $domain) { "$login@$domain".ToLowerInvariant() } else { '' }
    if ($upn -and @($ExistingUpns | Where-Object { $_ -ieq $upn }).Count) { $errors.Add('konto o tym UPN już istnieje') }
    if ($upn -and @($SeenUpns | Where-Object { $_ -ieq $upn }).Count) { $errors.Add('UPN powtarza się w pliku') }
    $location = & $get 'LokalizacjaUzycia'
    if ($location -and $location -notmatch '^[A-Za-z]{2}$') { $errors.Add('lokalizacja użycia musi mieć 2 litery (np. PL)') }
    $licenses = @(Split-HTInputList (& $get 'Licencje'))
    if (@($KnownSkus).Count) { foreach ($l in $licenses) { if (@($KnownSkus | Where-Object { $_ -ieq $l }).Count -eq 0) { $errors.Add("nieznana licencja $l") } } }
    $manager = & $get 'Przelozony'
    if ($manager -and $manager -notmatch '^[^@\s]+@[^@\s]+$') { $errors.Add('przełożony musi być podany jako UPN') }
    return @{ Valid = ($errors.Count -eq 0); Errors = $errors.ToArray(); Upn = $upn; DisplayName = $display; Login = $login; Domain = $domain; Licenses = $licenses; Groups = @(Split-HTInputList (& $get 'Grupy')); Manager = $manager }
}
#endregion

#region Zaproszenia gości (B2B)
function Test-HTEmailAddress {
    param([AllowNull()][AllowEmptyString()][string]$Address)
    return ([string]$Address).Trim() -match '^[^@\s<>;,"]+@[^@\s<>;,"]+\.[A-Za-z]{2,}$'
}

function ConvertFrom-HTGuestInviteList {
    <#
        Lista zapraszanych gości z pola tekstowego, jeden w linii: «adres», «adres; Nazwa», «adres, Nazwa» albo
        «Nazwa <adres>». Zwraca Email, DisplayName i Problem (niepoprawny adres, powtórzenie) dla każdej linii.
    #>
    param([AllowNull()][AllowEmptyString()][string]$Text)
    $seen = @{}
    foreach ($line in @(([string]$Text) -split '\r?\n')) {
        $l = $line.Trim()
        if (-not $l) { continue }
        $email = ''; $name = ''
        if ($l -match '^(?<name>.*?)\s*<(?<mail>[^>]+)>\s*$') { $email = $matches.mail.Trim(); $name = $matches.name.Trim().Trim('"').Trim() }
        else {
            $parts = @($l -split '\s*[;,\t]\s*', 2)
            $email = $parts[0].Trim()
            if ($parts.Count -gt 1) { $name = $parts[1].Trim() }
        }
        $problem = ''
        if (-not (Test-HTEmailAddress $email)) { $problem = 'Niepoprawny adres e-mail' }
        elseif ($seen.ContainsKey($email.ToLowerInvariant())) { $problem = 'Adres powtórzony na liście' }
        else { $seen[$email.ToLowerInvariant()] = $true }
        [PSCustomObject]@{ Email = $email; DisplayName = $name; Problem = $problem; Line = $l }
    }
}

function Get-HTGuestInvitationBody {
    <#
        Treść zaproszenia gościa (POST invitations). Bez wysyłki e-maila (-SendInvitation $false) konto gościa powstaje od
        razu, a link do przyjęcia zaproszenia (inviteRedeemUrl) przekazuje się samemu. Kopia zaproszenia: jeden adres (limit Graph).
    #>
    param(
        [Parameter(Mandatory)][string]$Email,
        [string]$DisplayName = '',
        [string]$RedirectUrl = 'https://myapps.microsoft.com',
        [bool]$SendInvitation = $true,
        [string]$Message = '',
        [string[]]$CcRecipients = @(),
        [string]$Language = 'pl-PL'
    )
    $redirect = if (([string]$RedirectUrl).Trim()) { $RedirectUrl.Trim() } else { 'https://myapps.microsoft.com' }
    $body = [ordered]@{ invitedUserEmailAddress = $Email.Trim(); inviteRedirectUrl = $redirect; sendInvitationMessage = $SendInvitation }
    if ($DisplayName.Trim()) { $body.invitedUserDisplayName = $DisplayName.Trim() }
    if ($SendInvitation) {
        $info = [ordered]@{ messageLanguage = $Language }
        if ($Message.Trim()) { $info.customizedMessageBody = $Message.Trim() }
        $cc = @($CcRecipients | Where-Object { $_ -and $_.Trim() } | Select-Object -First 1 | ForEach-Object { @{ emailAddress = @{ address = $_.Trim() } } })
        if ($cc.Count) { $info.ccRecipients = @($cc) }
        $body.invitedUserMessageInfo = $info
    }
    return $body
}

function New-HTM365GuestInvitation {
    # Zaproszenie gościa (B2B); zwraca konto gościa i link do przyjęcia zaproszenia. Ponowne zaproszenie tego samego adresu wysyła je jeszcze raz.
    param(
        [Parameter(Mandatory)][string]$Email,
        [string]$DisplayName = '',
        [string]$RedirectUrl = 'https://myapps.microsoft.com',
        [bool]$SendInvitation = $true,
        [string]$Message = '',
        [string[]]$CcRecipients = @(),
        [string]$Language = 'pl-PL'
    )
    try { $r = Invoke-HTGraphRequest -Uri 'invitations' -Method POST -Body (Get-HTGuestInvitationBody @PSBoundParameters) }
    catch {
        $text = "$($_.Exception.Message)"
        if ($text -match '(?i)invitations? not allowed|not allowed for your company') { throw "Zaproszenia gości są wyłączone w tym tenancie - administrator włącza je w Entra ID > Identities zewnętrzne > Ustawienia współpracy zewnętrznej > «Ustawienia zaproszeń gości». (Microsoft: $text)" }
        if ($text -match '(?i)domain.*(not allowed|blocked|denied)|block.*domain') { throw "Domena $(($Email -split '@')[-1]) jest zablokowana dla gości w ustawieniach współpracy zewnętrznej (lista dozwolonych / zablokowanych domen). (Microsoft: $text)" }
        throw
    }
    return [PSCustomObject]@{
        Email       = [string]$r.invitedUserEmailAddress
        DisplayName = [string]$r.invitedUserDisplayName
        Status      = [string]$r.status
        RedeemUrl   = [string]$r.inviteRedeemUrl
        UserId      = [string]$r.invitedUser.id
    }
}
#endregion

#region Licencje przypisane do grupy (licencjonowanie grupowe)
function Test-HTM365GroupLicensable {
    # Licencje grupowe: grupy zabezpieczeń (także z pocztą, dynamiczne i z AD) i grupy Microsoft 365 z włączonymi zabezpieczeniami
    param([Parameter(Mandatory)][object]$Group)
    if ($Group.Type -eq 'Dystrybucyjna') { return $false }
    if ($Group.Type -eq 'Microsoft 365') { return [bool]$Group.SecurityEnabled }
    return $true
}

function Get-HTM365GroupLicenses {
    # Licencje przypisane do grupy: nazwa, kod SKU, wyłączone plany, wolne licencje w tenancie, członkowie z błędem przypisania
    param([Parameter(Mandatory)][string]$Id)
    $g = Invoke-HTGraphRequest -Uri "groups/$Id`?`$select=id,displayName,assignedLicenses"
    $skus = @{}
    foreach ($s in @(Get-HTSubscribedSkus)) { $skus[([string]$s.SkuId).ToLowerInvariant()] = $s }
    $errorCount = 0
    try { $errorCount = @(Invoke-HTGraphRequest -Uri "groups/$Id/membersWithLicenseErrors?`$select=id&`$top=999" -All).Count }
    catch { Write-Log -Message "Członkowie z błędami licencji grupy $($g.displayName): $($_.Exception.Message)" -Type 'Warn' }
    foreach ($l in @($g.assignedLicenses | Where-Object { $_ })) {
        $sku = $skus[([string]$l.skuId).ToLowerInvariant()]
        $part = if ($sku) { [string]$sku.SkuPartNumber } else { [string]$l.skuId }
        $disabled = @($l.disabledPlans | Where-Object { $_ })
        [PSCustomObject]@{
            Licencja              = Get-HTSkuFriendlyName $part
            SKU                   = $part
            'Wyłączone plany'     = $disabled.Count
            'Wolne w tenancie'    = $(if ($sku) { $sku.Available } else { $null })
            'Członkowie z błędem' = $errorCount
            SkuId                 = [string]$l.skuId
            __flag                = $(if ($errorCount) { 'crit' } elseif ($sku -and $sku.Available -le 0) { 'warn' } else { '' })
        }
    }
}

function Get-HTGroupLicenseBody {
    param([string[]]$AddSkuIds = @(), [string[]]$RemoveSkuIds = @())
    return [ordered]@{
        addLicenses    = @($AddSkuIds | Where-Object { $_ } | Select-Object -Unique | ForEach-Object { @{ skuId = $_; disabledPlans = @() } })
        removeLicenses = @($RemoveSkuIds | Where-Object { $_ } | Select-Object -Unique)
    }
}

function Set-HTM365GroupLicense {
    # Przypisanie / usunięcie licencji grupy - członkowie dostają (tracą) licencję automatycznie, zwykle w ciągu kilku minut
    param([Parameter(Mandatory)][string]$Id, [string[]]$AddSkuIds = @(), [string[]]$RemoveSkuIds = @())
    $body = Get-HTGroupLicenseBody -AddSkuIds $AddSkuIds -RemoveSkuIds $RemoveSkuIds
    if (-not (@($body.addLicenses).Count + @($body.removeLicenses).Count)) { return }
    Invoke-HTGraphRequest -Uri "groups/$Id/assignLicense" -Method POST -Body $body | Out-Null
}
#endregion

#region Domeny tenanta
$script:DomainServiceNames = [ordered]@{
    Email = 'poczta'; OfficeCommunicationsOnline = 'Teams (Skype)'; Intune = 'Intune'; Sharepoint = 'SharePoint'
    SharePointDefaultDomain = 'SharePoint (domyślna)'; SharePointPublic = 'SharePoint publiczna'; EmailInternalRelayOnly = 'poczta (tylko przekazywanie)'
    OrgIdAuthentication = 'logowanie'; Yammer = 'Viva Engage'; FullRedelegation = 'pełne delegowanie'; Exo = 'Exchange Online'
}

function Get-HTDomainServiceName {
    param([AllowEmptyString()][string]$Service)
    if ($Service -and $script:DomainServiceNames.Contains($Service)) { return $script:DomainServiceNames[$Service] }
    return $Service
}

function ConvertTo-HTDomainRow {
    param([Parameter(Mandatory)][object]$Domain)
    $services = @($Domain.supportedServices | Where-Object { $_ } | ForEach-Object { Get-HTDomainServiceName ([string]$_) })
    $notes = @()
    if (-not $Domain.isVerified) { $notes += 'niezweryfikowana - dodaj rekord TXT i kliknij «Zweryfikuj»' }
    if ($Domain.isVerified -and -not $services.Count -and -not $Domain.isInitial) { $notes += 'bez usług (np. poczty) - rekordy DNS w «Rekordy DNS»' }
    if ("$($Domain.authenticationType)" -eq 'Federated') { $notes += 'logowanie przez zewnętrzny serwer (federacja)' }
    return [PSCustomObject]@{
        Domena                = [string]$Domain.id
        Zweryfikowana         = [bool]$Domain.isVerified
        Domyślna              = [bool]$Domain.isDefault
        'Początkowa (onmicrosoft)' = [bool]$Domain.isInitial
        Uwierzytelnianie      = $(switch ("$($Domain.authenticationType)") { 'Managed' { 'w chmurze' } 'Federated' { 'federacja' } default { "$($Domain.authenticationType)" } })
        Usługi                = ($services -join ', ')
        'Ważność hasła (dni)' = $Domain.passwordValidityPeriodInDays
        Uwagi                 = ($notes -join '; ')
        Id                    = [string]$Domain.id
        __flag                = $(if (-not $Domain.isVerified) { 'crit' } elseif ("$($Domain.authenticationType)" -eq 'Federated') { 'warn' } else { '' })
    }
}

function Get-HTM365DomainDetails {
    # Wszystkie domeny tenanta (także niezweryfikowane): domyślna, usługi, uwierzytelnianie
    return @(Invoke-HTGraphRequest -Uri 'domains' | ForEach-Object { ConvertTo-HTDomainRow -Domain $_ } | Sort-Object @{ Expression = { -not $_.Domyślna } }, @{ Expression = { $_.'Początkowa (onmicrosoft)' } }, Domena)
}

function ConvertTo-HTDomainDnsRow {
    # Rekord DNS z Graph (domainDnsRecord): wartość zależnie od typu (TXT, MX, CNAME, SRV)
    param([Parameter(Mandatory)][object]$Record, [string]$Domain = '', [string]$Purpose = '')
    $type = [string]$Record.recordType
    $value = switch ($type) {
        'Txt' { [string]$Record.text }
        'Mx' { [string]$Record.mailExchange }
        'CName' { [string]$Record.canonicalName }
        'Srv' { "$($Record.priority) $($Record.weight) $($Record.port) $($Record.nameTarget)" }
        default { [string]$Record.description }
    }
    $name = if ($type -eq 'Srv') { "$($Record.service).$($Record.protocol).$($Record.label)" } else { [string]$Record.label }
    return [PSCustomObject]@{
        Domena     = $Domain
        Cel        = $Purpose
        Typ        = $type.ToUpperInvariant()
        Nazwa      = $name
        Wartość    = $value
        Priorytet  = $(if ($type -eq 'Mx') { $Record.preference } elseif ($type -eq 'Srv') { $Record.priority } else { $null })
        TTL        = $Record.ttl
        Usługa     = Get-HTDomainServiceName ([string]$Record.supportedService)
        Opcjonalny = [bool]$Record.isOptional
        __flag     = $(if ($Record.isOptional) { 'muted' } else { '' })
    }
}

function Get-HTM365DomainDnsRecords {
    # Rekordy DNS domeny: -Verification - rekord weryfikacji (TXT/MX), inaczej rekordy usług (poczta, Teams, Intune)
    param([Parameter(Mandatory)][string]$Domain, [switch]$Verification)
    $path = if ($Verification) { 'verificationDnsRecords' } else { 'serviceConfigurationRecords' }
    $purpose = if ($Verification) { 'weryfikacja domeny' } else { 'usługi' }
    return @(Invoke-HTGraphRequest -Uri "domains/$([uri]::EscapeDataString($Domain))/$path" -All | ForEach-Object { ConvertTo-HTDomainDnsRow -Record $_ -Domain $Domain -Purpose $purpose })
}

function Compare-HTDnsRecordValue {
    # Czy wśród wartości z DNS jest oczekiwana (bez wielkości liter, kropki na końcu i cudzysłowów TXT)
    param([AllowEmptyString()][string]$Expected, [AllowEmptyCollection()][string[]]$Actual = @())
    $norm = { param($v) ([string]$v).Trim().Trim('"').TrimEnd('.').ToLowerInvariant() }
    $e = & $norm $Expected
    if (-not $e) { return $false }
    return [bool](@($Actual | Where-Object { (& $norm $_) -eq $e }).Count)
}

function Test-HTDomainDnsRecord {
    # Sprawdzenie rekordu w publicznym DNS (Resolve-DnsName - Windows): Jest / Brak / Inna wartość / Nie sprawdzono
    param([Parameter(Mandatory)][object]$Row)
    if (-not (Get-Command Resolve-DnsName -ErrorAction SilentlyContinue)) { return [PSCustomObject]@{ Stan = 'Nie sprawdzono'; 'W DNS' = 'Resolve-DnsName niedostępne (tylko Windows)' } }
    $type = [string]$Row.Typ
    $name = [string]$Row.Nazwa
    if ($type -eq 'SRV') { $expected = ([string]$Row.Wartość -split '\s+')[-1] } else { $expected = [string]$Row.Wartość }
    try {
        $answers = @(Resolve-DnsName -Name $name -Type $type -DnsOnly -QuickTimeout -ErrorAction Stop | Where-Object { "$($_.Type)" -eq $type -or ("$($_.QueryType)" -eq $type) })
        $values = @(foreach ($a in $answers) {
                switch ($type) {
                    'TXT' { ($a.Strings -join '') }
                    'MX' { $a.NameExchange }
                    'CNAME' { $a.NameHost }
                    'SRV' { $a.NameTarget }
                    default { [string]$a }
                }
            })
        if (-not $values.Count) { return [PSCustomObject]@{ Stan = 'Brak'; 'W DNS' = '' } }
        $ok = Compare-HTDnsRecordValue -Expected $expected -Actual $values
        return [PSCustomObject]@{ Stan = $(if ($ok) { 'Jest' } else { 'Inna wartość' }); 'W DNS' = (@($values | Select-Object -First 5) -join ' | ') }
    }
    catch { return [PSCustomObject]@{ Stan = 'Brak'; 'W DNS' = "$($_.Exception.Message)" } }
}

function Invoke-HTM365DomainVerify {
    # Weryfikacja domeny po dodaniu rekordu TXT (Domain.ReadWrite.All); DNS może potrzebować do kilku godzin
    param([Parameter(Mandatory)][string]$Domain)
    return (ConvertTo-HTDomainRow -Domain (Invoke-HTGraphRequest -Uri "domains/$([uri]::EscapeDataString($Domain))/verify" -Method POST -Body @{}))
}
#endregion
