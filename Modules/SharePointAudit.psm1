# SharePoint i OneDrive: audyt udostępnień (linki anonimowe, organizacyjne, goście) z usuwaniem, dostęp przełożonego
# do OneDrive odchodzącego pracownika, porządkowanie starych wersji plików (PnP) oraz nieaktywne witryny i witryny
# bez właściciela (raport użycia). Moduł nie zależy od interfejsu.

#region Audyt udostępnień (Microsoft Graph)
function ConvertTo-HTSharingRow {
    # Wiersz uprawnienia elementu (link albo bezpośrednie nadanie) - tylko udostępnienia (bez dziedziczonych z witryny)
    param (
        [Parameter(Mandatory)][object]$Item,
        [Parameter(Mandatory)][object]$Permission,
        [string]$DriveId = '',
        [string]$Location = '',
        [AllowEmptyCollection()][string[]]$InternalDomains = @(),
        [datetime]$Now = (Get-Date)
    )
    $p = $Permission
    # Osoba spoza organizacji: konto gościa (#EXT#, urn:spo:guest) albo adres z domeny spoza listy domen tenantu
    $isExternal = {
        param([string]$Email, [string]$Login)
        if ("$Email $Login" -match '#ext#|urn(:|%3a)spo(:|%3a)guest') { return $true }
        if ($Email -and @($InternalDomains).Count) { $domain = ($Email -split '@')[-1]; return (@($InternalDomains | Where-Object { $_ -ieq $domain }).Count -eq 0) }
        return $false
    }
    $roles = @($p.roles) -join ', '
    $kind = ''
    $who = ''
    $external = $false
    if ($p.link) {
        $kind = switch ([string]$p.link.scope) { 'anonymous' { 'Link anonimowy (każdy)' } 'organization' { 'Link w organizacji' } 'users' { 'Link dla wskazanych osób' } default { "Link: $($p.link.scope)" } }
        $identities = @(@($p.grantedToIdentitiesV2) + @($p.grantedToIdentities) | Where-Object { $_ })
        $people = @($identities | ForEach-Object { if ($_.user.email) { $_.user.email } elseif ($_.user.displayName) { $_.user.displayName } elseif ($_.siteUser.loginName) { $_.siteUser.loginName } } | Where-Object { $_ } | Select-Object -Unique)
        $who = $people -join ', '
        $external = ([string]$p.link.scope -eq 'anonymous') -or @($identities | Where-Object { & $isExternal ([string]$_.user.email) ([string]$_.siteUser.loginName) }).Count -gt 0
        if ($p.link.type) { $roles = [string]$p.link.type }
    }
    elseif ($p.inheritedFrom -and $p.inheritedFrom.id) { return $null }
    else {
        $g = if ($p.grantedToV2) { $p.grantedToV2 } else { $p.grantedTo }
        $name = if ($g.user.email) { $g.user.email } elseif ($g.user.displayName) { $g.user.displayName } elseif ($g.siteUser.loginName) { $g.siteUser.loginName } elseif ($g.group.displayName) { $g.group.displayName } elseif ($g.siteGroup.displayName) { $g.siteGroup.displayName } else { '' }
        if ($roles -eq 'owner' -or $g.siteGroup) { return $null }
        $kind = 'Bezpośrednie uprawnienie'
        $who = $name
        $external = & $isExternal ([string]$g.user.email) ([string]$g.siteUser.loginName)
    }
    $expires = $p.expirationDateTime
    $daysLeft = if ($expires) { [int][Math]::Floor(([datetime]$expires - $Now).TotalDays) } else { $null }
    $anonymous = $kind -like 'Link anonimowy*'
    $write = $roles -match 'write|edit'
    return [PSCustomObject]@{
        Element         = $Item.name
        Lokalizacja     = $Location
        Typ             = $(if ($Item.folder) { 'Folder' } else { 'Plik' })
        Udostępnienie   = $kind
        Uprawnienia     = $roles
        Dla             = $who
        Zewnętrzne      = [bool]$external
        Wygasa          = $(if ($expires) { $expires } else { 'nigdy' })
        Hasło           = [bool]$p.hasPassword
        Zmieniono       = $Item.lastModifiedDateTime
        Adres           = $Item.webUrl
        __driveId       = $DriveId
        __itemId        = $Item.id
        __permId        = $p.id
        __flag          = if ($anonymous -and ($write -or -not $expires)) { 'crit' } elseif ($anonymous -or $external) { 'warn' } elseif ($null -ne $daysLeft -and $daysLeft -lt 0) { 'muted' } else { '' }
    }
}

function Get-HTDriveSharing {
    <#
        Udostępnione elementy biblioteki / OneDrive: zmiany drzewa (delta) z nagłówkiem hierarchicalsharing wskazują
        elementy z własnymi uprawnieniami, a ich uprawnienia są pobierane zbiorczo ($batch). -OnlyExternal: tylko linki
        anonimowe i udostępnienia gościom. Uprawnienia Files.Read.All / Sites.Read.All.
    #>
    param ([Parameter(Mandatory)][string]$DriveId, [string]$Location = '', [switch]$OnlyExternal, [int]$MaxItems = 50000, [string[]]$InternalDomains)
    if ($null -eq $InternalDomains) { try { $InternalDomains = @(Get-HTM365Domains) } catch { $InternalDomains = @() } }
    $candidates = New-Object System.Collections.Generic.List[object]
    $uri = "drives/$DriveId/root/delta?`$select=id,name,webUrl,shared,folder,file,parentReference,lastModifiedDateTime,deleted&`$top=1000"
    $response = Invoke-MgGraphRequest -Uri (Resolve-HTGraphUri -Uri $uri) -Method GET -Headers @{ Prefer = 'hierarchicalsharing' } -OutputType PSObject -ErrorAction Stop
    $seen = 0
    while ($response) {
        foreach ($i in @($response.value)) {
            if (-not $i -or $i.deleted) { continue }
            $seen++
            if ($i.shared -or $i.'@microsoft.graph.sharedChanged') { $candidates.Add($i) }
        }
        if ($seen % 5000 -lt 1000) { Write-Progress -Activity 'Udostępnienia' -Status "przejrzano elementów: $seen" -PercentComplete -1 }
        if ($seen -ge $MaxItems -or -not $response.'@odata.nextLink') { break }
        $response = Invoke-MgGraphRequest -Uri $response.'@odata.nextLink' -Method GET -Headers @{ Prefer = 'hierarchicalsharing' } -OutputType PSObject -ErrorAction Stop
    }
    if ($seen -ge $MaxItems) { Write-Log -Message "Udostępnienia ($Location): przejrzano pierwsze $MaxItems elementów (limit)." -Type 'Warn' }
    $batch = Invoke-HTGraphBatch -Requests @($candidates | ForEach-Object { @{ Id = [string]$_.id; Url = "drives/$DriveId/items/$($_.id)/permissions" } }) -All
    foreach ($i in $candidates) {
        $b = $batch[[string]$i.id]
        if (-not $b -or $b.Status -ge 300) { continue }
        $parent = ([string]$i.parentReference.path) -replace '^/drives/[^/]+/root:?', ''
        foreach ($p in @($b.Body.value)) {
            $row = ConvertTo-HTSharingRow -Item $i -Permission $p -DriveId $DriveId -Location ("$Location$parent").TrimEnd('/') -InternalDomains $InternalDomains
            if (-not $row) { continue }
            if ($OnlyExternal -and -not $row.Zewnętrzne) { continue }
            $row
        }
    }
}

function Get-HTSiteSharing {
    # Udostępnienia we wszystkich bibliotekach witryny (Graph)
    param ([Parameter(Mandatory)][string]$SiteId, [string]$SiteName = '', [switch]$OnlyExternal)
    $domains = @()
    try { $domains = @(Get-HTM365Domains) } catch { $domains = @() }
    foreach ($d in @(Invoke-HTGraphRequest -Uri "sites/$SiteId/drives?`$select=id,name" -All)) {
        try { Get-HTDriveSharing -DriveId $d.id -Location "$SiteName/$($d.name)" -OnlyExternal:$OnlyExternal -InternalDomains $domains }
        catch { Write-Log -Message "Udostępnienia biblioteki $($d.name): $($_.Exception.Message)" -Type 'Warn' }
    }
}

function Get-HTOneDriveSharing {
    param ([Parameter(Mandatory)][string]$UserId, [string]$Label = '', [switch]$OnlyExternal)
    $drive = Invoke-HTGraphRequest -Uri "users/$UserId/drive?`$select=id,webUrl"
    Get-HTDriveSharing -DriveId $drive.id -Location "OneDrive $Label" -OnlyExternal:$OnlyExternal
}

function Remove-HTDriveItemPermission {
    # Usunięcie linku udostępniania albo uprawnienia elementu (Files.ReadWrite.All / Sites.ReadWrite.All)
    param ([Parameter(Mandatory)][string]$DriveId, [Parameter(Mandatory)][string]$ItemId, [Parameter(Mandatory)][string]$PermissionId)
    Invoke-HTGraphRequest -Uri "drives/$DriveId/items/$ItemId/permissions/$PermissionId" -Method DELETE | Out-Null
}
#endregion

#region OneDrive odchodzącego pracownika: dostęp przełożonego
function Get-HTSharePointAdminUrl {
    # Adres centrum administracyjnego SharePoint (https://<tenant>-admin.sharepoint.com) z witryny głównej tenantu
    $root = Invoke-HTGraphRequest -Uri 'sites/root?$select=webUrl'
    if ("$($root.webUrl)" -match '^https://([^./]+)\.sharepoint\.(com|us|de|cn)') { return "https://$($Matches[1])-admin.sharepoint.$($Matches[2])" }
    throw "Nie ustalono adresu centrum administracyjnego SharePoint z $($root.webUrl)."
}

function Get-HTOneDriveHostUrl {
    # Adres witryn OneDrive tenantu (https://<tenant>-my.sharepoint.com) z witryny głównej
    $root = Invoke-HTGraphRequest -Uri 'sites/root?$select=webUrl'
    if ("$($root.webUrl)" -match '^https://([^./]+)\.sharepoint\.(com|us|de|cn)') { return "https://$($Matches[1])-my.sharepoint.$($Matches[2])" }
    throw "Nie ustalono adresu OneDrive tenantu z $($root.webUrl)."
}

function ConvertTo-HTOneDrivePersonalPath {
    # Część adresu OneDrive z UPN, jak tworzy ją SharePoint: małe litery, kropka, @ i inne znaki - «_» (jan.nowak@firma.pl -> jan_nowak_firma_pl)
    param ([Parameter(Mandatory)][string]$UserPrincipalName)
    return ($UserPrincipalName.Trim().ToLowerInvariant() -replace '[^a-z0-9\-]', '_')
}

function Get-HTProfileValue {
    # Wartość z wyniku Get-PnPUserProfileProperty (słownik, obiekt albo pary klucz-wartość - zależnie od wersji PnP)
    param ([AllowNull()][object]$Data, [Parameter(Mandatory)][string]$Name)
    foreach ($p in @($Data)) {
        if ($null -eq $p) { continue }
        if ($p -is [System.Collections.IDictionary]) { foreach ($k in @($p.Keys)) { if ([string]$k -eq $Name) { return [string]$p[$k] } }; continue }
        if ($p.PSObject.Properties.Name -contains 'Key' -and [string]$p.Key -eq $Name) { return [string]$p.Value }
        if ($p.PSObject.Properties.Name -contains $Name) { return [string]$p.$Name }
    }
    return ''
}

function Get-HTOneDriveSiteUrl {
    <#
        Adres witryny OneDrive konta (https://<tenant>-my.sharepoint.com/personal/<login>). Kolejno: Microsoft Graph
        (dysk konta - odpowiada tylko z dostępem do tego OneDrive), z -AdminConnection (centrum administracyjne
        SharePoint - bez dostępu do treści): profil użytkownika (PersonalUrl) i witryny OneDrive tenantu z tym
        właścicielem; -AllowGuess - typowy adres z UPN (np. otwarcie w przeglądarce bez połączenia administratora).
    #>
    param ([Parameter(Mandatory)][string]$UserId, [string]$UserPrincipalName = '', $AdminConnection = $null, [switch]$AllowGuess)
    $problems = New-Object System.Collections.Generic.List[string]
    try {
        $drive = Invoke-HTGraphRequest -Uri "users/$UserId/drive?`$select=webUrl"
        if ([string]$drive.webUrl -match '^(https://[^/]+/personal/[^/]+)') { return $Matches[1] }
        $problems.Add("Microsoft Graph: adres $($drive.webUrl)")
    }
    catch { $problems.Add("Microsoft Graph: $($_.Exception.Message)") }
    if (-not $UserPrincipalName) {
        try { $UserPrincipalName = [string](Invoke-HTGraphRequest -Uri "users/$UserId`?`$select=userPrincipalName").userPrincipalName }
        catch { $problems.Add("konto: $($_.Exception.Message)") }
    }
    if ($AdminConnection -and $UserPrincipalName) {
        try {
            $url = Get-HTProfileValue -Data (Get-PnPUserProfileProperty -Account $UserPrincipalName -Connection $AdminConnection -ErrorAction Stop) -Name 'PersonalUrl'
            if ($url -match '^(https://[^/]+/personal/[^/]+)') { return $Matches[1] }
            $problems.Add("profil użytkownika: brak adresu OneDrive$(if ($url) { " ($url)" })")
        }
        catch { $problems.Add("profil użytkownika: $($_.Exception.Message)") }
        try {
            $owner = $UserPrincipalName.Replace("'", "''")
            $site = @(Get-PnPTenantSite -IncludeOneDriveSites -Filter "Owner -eq '$owner'" -Connection $AdminConnection -ErrorAction Stop | Where-Object { [string]$_.Url -match '/personal/' })[0]
            if ($site) { return ([string]$site.Url).TrimEnd('/') }
            $problems.Add('witryny OneDrive: brak witryny z tym właścicielem')
        }
        catch { $problems.Add("witryny OneDrive: $($_.Exception.Message)") }
    }
    if ($AllowGuess -and $UserPrincipalName) {
        try { return "$(Get-HTOneDriveHostUrl)/personal/$(ConvertTo-HTOneDrivePersonalPath -UserPrincipalName $UserPrincipalName)" }
        catch { $problems.Add("adres typowy: $($_.Exception.Message)") }
    }
    throw "Nie ustalono adresu OneDrive $UserPrincipalName - konto nie ma OneDrive (powstaje przy pierwszym otwarciu, z licencją obejmującą OneDrive) albo brak roli SharePoint Administrator. Szczegóły: $($problems -join '; ')"
}

function Connect-HTPnPReturn {
    # Dodatkowe połączenie PnP (np. centrum administracyjne) bez zmiany bieżącego połączenia programu
    param ([Parameter(Mandatory)][string]$Url, [string]$ClientId = "$($Global:LastUsedClientID)")
    if (-not $ClientId) { throw 'Brak Client ID aplikacji PnP (SharePoint > Aplikacja PnP).' }
    $connection = $null
    # Wczytany moduł PnP: logowanie i polecenia w wątku SharePoint (połączenie wraca jako obiekt do -Connection)
    if ((Get-Module -Name PnP.PowerShell) -and (Get-Command -Name Initialize-HTSharePointSession -ErrorAction Ignore)) { Initialize-HTSharePointSession }
    $login = { Connect-PnPOnline -Url $Url -ClientId $ClientId -Interactive -ReturnConnection -ErrorAction Stop }.GetNewClosure()
    $connection = @(Invoke-HTLogin -Title "SharePoint ($Url)" -ScriptBlock $login)[-1]
    if (-not $connection) { throw "Nie połączono z $Url." }
    return $connection
}

function Grant-HTOneDriveAccess {
    <#
        Nadanie dostępu do OneDrive użytkownika (administrator kolekcji witryn) - np. przełożonemu przed usunięciem konta.
        Wymaga roli SharePoint Administrator i aplikacji PnP. Zwraca adres OneDrive.
    #>
    param ([Parameter(Mandatory)][string]$UserId, [string]$UserPrincipalName = '', [Parameter(Mandatory)][string[]]$GrantTo, $AdminConnection = $null)
    # Adres OneDrive przez centrum administracyjne - Microsoft Graph odmawia (403), dopóki nie ma dostępu do tego OneDrive
    if (-not $AdminConnection) { $AdminConnection = Connect-HTPnPReturn -Url (Get-HTSharePointAdminUrl) }
    $site = Get-HTOneDriveSiteUrl -UserId $UserId -UserPrincipalName $UserPrincipalName -AdminConnection $AdminConnection
    Set-PnPTenantSite -Url $site -Owners @($GrantTo) -Connection $AdminConnection -ErrorAction Stop
    return $site
}

function Revoke-HTOneDriveAccess {
    # Odebranie roli administratora OneDrive (np. po okresie przejęcia plików - zadania zaplanowane)
    param ([Parameter(Mandatory)][string]$SiteUrl, [Parameter(Mandatory)][string[]]$Users, $SiteConnection = $null)
    if (-not $SiteConnection) { $SiteConnection = Connect-HTPnPReturn -Url $SiteUrl }
    Remove-PnPSiteCollectionAdmin -Owners @($Users) -Connection $SiteConnection -ErrorAction Stop
}
#endregion

#region Struktura OneDrive użytkownika (Microsoft Graph)
function ConvertTo-HTOneDriveErrorText {
    # Czytelny opis błędu odczytu OneDrive innego konta (brak OneDrive, brak dostępu administratora)
    param ([AllowNull()][AllowEmptyString()][string]$Message)
    $text = [string]$Message
    if ($text -match '(?i)mysite not found|user''?s mysite|ResourceNotFound') {
        return "Konto nie ma jeszcze OneDrive (nie otworzyło go ani razu albo nie ma licencji z OneDrive). ($text)"
    }
    if ($text -match '(?i)accessDenied|access denied|forbidden|\b403\b|itemNotFound|\b404\b') {
        return "Brak dostępu do OneDrive tego konta - administrator nie widzi cudzego OneDrive bez roli administratora tej witryny. «Nadaj mi dostęp» w tym module nadaje ją tymczasowo (rola SharePoint Administrator); po kilku minutach pobierz strukturę ponownie. ($text)"
    }
    return $text
}

function Get-HTTreeOrder {
    <#
        Elementy w kolejności drzewa ścieżek «/A/B»: zawartość folderu zaraz po nim. Porównanie porządkowe bez
        rozróżniania wielkości liter, separator ścieżki przed wszystkimi znakami (porównanie zależne od kultury
        pomija znaki sterujące). -Path { param($i) } zwraca ścieżkę elementu.
    #>
    param ([AllowEmptyCollection()][object[]]$Items = @(), [Parameter(Mandatory)][scriptblock]$Path)
    $keyed = New-Object System.Collections.Generic.List[object]
    foreach ($i in @($Items)) { $keyed.Add([PSCustomObject]@{ Key = ([string](& $Path $i)).Replace('/', [string][char]1).ToUpperInvariant(); Item = $i }) }
    $keyed.Sort([System.Comparison[object]] { param($x, $y) [string]::CompareOrdinal($x.Key, $y.Key) })
    return @($keyed | ForEach-Object { $_.Item })
}

function ConvertTo-HTDriveItemRow {
    # Wiersz struktury OneDrive dla elementu dysku (Graph driveItem); -Folders / -Files - gdy zawartość folderu odczytano
    param (
        [Parameter(Mandatory)][object]$Item,
        [string]$DriveId = '',
        [Parameter(Mandatory)][string]$Path,
        [int]$Level = 0,
        [string]$Label = '',
        [string]$Name = '',
        [AllowNull()][object]$Folders = $null,
        [AllowNull()][object]$Files = $null,
        [string]$ErrorText = ''
    )
    $isFolder = [bool]$Item.folder
    $row = [ordered]@{}
    if ($Label) { $row.Konto = $Label }
    $row.Ścieżka = $Path
    $row.Nazwa = if ($Name) { $Name } else { [string]$Item.name }
    $row.Poziom = $Level
    $row.Typ = if ($isFolder) { 'Folder' } else { 'Plik' }
    $row.Podfoldery = if ($isFolder) { $Folders } else { $null }
    $row.Pliki = if ($isFolder) { $Files } else { $null }
    $row.Elementy = if ($isFolder) { [int]$Item.folder.childCount } else { $null }
    $row.Rozmiar = Format-HTBytes ([long]$Item.size)
    $row.'Rozmiar (B)' = [long]$Item.size
    $row.Zmodyfikowano = $Item.lastModifiedDateTime
    $row.Zmodyfikował = [string]$Item.lastModifiedBy.user.displayName
    $row.Udostępniony = if ($Item.shared) { 'Tak' } else { '' }
    $row.Uwagi = $ErrorText
    $row.Adres = [string]$Item.webUrl
    $row.__driveId = $DriveId
    $row.__itemId = [string]$Item.id
    $row.__flag = if ($ErrorText) { 'warn' } elseif (-not $isFolder) { 'muted' } else { '' }
    return [PSCustomObject]$row
}

function Get-HTDriveFolderRows {
    <#
        Zawartość jednego folderu dysku jako wiersze struktury (doczytanie głębszego poziomu w drzewie): podfoldery,
        z -IncludeFiles także pliki, w kolejności drzewa. Podfoldery bez odczytanej zawartości (Podfoldery i Pliki puste).
    #>
    param (
        [Parameter(Mandatory)][string]$DriveId,
        [Parameter(Mandatory)][string]$ItemId,
        [Parameter(Mandatory)][string]$Path,
        [int]$Level = 1,
        [string]$Label = '',
        [switch]$IncludeFiles
    )
    $select = 'id,name,size,folder,file,lastModifiedDateTime,lastModifiedBy,webUrl,shared'
    try { $children = @(Invoke-HTGraphRequest -Uri "drives/$DriveId/items/$ItemId/children?`$select=$select" -All | Where-Object { $_ }) }
    catch { throw (ConvertTo-HTOneDriveErrorText -Message $_.Exception.Message) }
    $rows = foreach ($c in $children) {
        if (-not $c.folder -and -not $IncludeFiles) { continue }
        ConvertTo-HTDriveItemRow -Item $c -DriveId $DriveId -Path "$($Path.TrimEnd('/'))/$($c.name)" -Level $Level -Label $Label
    }
    return @(Get-HTTreeOrder -Items @($rows) -Path { param($r) $r.Ścieżka })
}

function Get-HTOneDriveStructure {
    <#
        Struktura OneDrive konta (Files.Read.All, dostęp do tego OneDrive): wiersz = folder (z -IncludeFiles także plik)
        ze ścieżką, poziomem, liczbą podfolderów i plików bezpośrednio w nim, liczbą elementów, rozmiarem całej
        zawartości, ostatnią zmianą i udostępnieniem. Pierwszy wiersz (poziom 0) - cały OneDrive z zajętym miejscem.
        -Depth: liczba poziomów folderów (0 - wszystkie); foldery jednego poziomu pobierane zbiorczo ($batch po 20).
        -MaxItems: limit przejrzanych elementów (duże OneDrive) - po przekroczeniu ostatni wiersz to ostrzeżenie.
        Wiersze w kolejności drzewa. -Label: kolumna «Konto» (kilka kont naraz).
    #>
    param (
        [Parameter(Mandatory)][string]$UserId,
        [string]$Label = '',
        [ValidateRange(0, 50)][int]$Depth = 3,
        [switch]$IncludeFiles,
        [ValidateRange(1, 5000000)][int]$MaxItems = 50000
    )
    $select = 'id,name,size,folder,file,lastModifiedDateTime,lastModifiedBy,webUrl,shared'
    try {
        $drive = Invoke-HTGraphRequest -Uri "users/$UserId/drive?`$select=id,webUrl,quota"
        $root = Invoke-HTGraphRequest -Uri "drives/$($drive.id)/root?`$select=$select"
    }
    catch { throw (ConvertTo-HTOneDriveErrorText -Message $_.Exception.Message) }
    $rootEntry = @{ Item = $root; Path = '/'; Level = 0; Folders = $null; Files = $null; Error = '' }
    $entries = New-Object System.Collections.Generic.List[object]
    $entries.Add($rootEntry)
    $current = @($rootEntry)
    $limit = if ($Depth -le 0) { [int]::MaxValue } else { $Depth }
    $seen = 0
    $truncated = $false
    for ($level = 0; $current.Count -and $level -lt $limit -and -not $truncated; $level++) {
        $next = New-Object System.Collections.Generic.List[object]
        $toFetch = New-Object System.Collections.Generic.List[object]
        foreach ($e in $current) {
            if ([int]$e.Item.folder.childCount -gt 0) { $toFetch.Add($e) } else { $e.Folders = 0; $e.Files = 0 }
        }
        $requests = @($toFetch | ForEach-Object { @{ Id = [string]$_.Item.id; Url = "drives/$($drive.id)/items/$($_.Item.id)/children?`$select=$select" } })
        $batch = if ($requests.Count) { Invoke-HTGraphBatch -Requests $requests -All } else { @{} }
        foreach ($e in $toFetch) {
            $r = $batch[[string]$e.Item.id]
            if (-not $r -or [int]$r.Status -ge 300) {
                $detail = if ($r -and $r.Body.error) { "$($r.Body.error.code): $($r.Body.error.message)" } else { "HTTP $(if ($r) { $r.Status } else { '?' })" }
                $e.Error = "Zawartość folderu: $(ConvertTo-HTOneDriveErrorText -Message $detail)"
                continue
            }
            $children = @($r.Body.value | Where-Object { $_ })
            $e.Folders = @($children | Where-Object { $_.folder }).Count
            $e.Files = $children.Count - $e.Folders
            foreach ($c in $children) {
                $seen++
                if ($seen -gt $MaxItems) { $truncated = $true; break }
                $child = @{ Item = $c; Path = "$($e.Path.TrimEnd('/'))/$($c.name)"; Level = $level + 1; Folders = $null; Files = $null; Error = '' }
                if ($c.folder) { $entries.Add($child); $next.Add($child) }
                elseif ($IncludeFiles) { $entries.Add($child) }
            }
            if ($truncated) { break }
        }
        Write-Progress -Activity 'Struktura OneDrive' -Status "poziom $($level + 1), folderów: $(@($entries | Where-Object { $_.Item.folder }).Count)" -PercentComplete -1
        $current = $next.ToArray()
    }
    Write-Progress -Activity 'Struktura OneDrive' -Completed
    $sorted = @(Get-HTTreeOrder -Items $entries.ToArray() -Path { param($e) $e.Path })
    $rows = @(foreach ($e in $sorted) {
            $name = if ($e.Level -eq 0) { "OneDrive (zajęte $(Format-HTBytes ([long]$drive.quota.used)) z $(Format-HTBytes ([long]$drive.quota.total)))" } else { '' }
            ConvertTo-HTDriveItemRow -Item $e.Item -DriveId ([string]$drive.id) -Path $e.Path -Level $e.Level -Label $Label -Name $name -Folders $e.Folders -Files $e.Files -ErrorText $e.Error
        })
    if ($truncated) {
        Write-Log -Message "Struktura OneDrive $($Label): przejrzano $MaxItems elementów (limit) - wynik niepełny." -Type 'Warn'
        $warn = [ordered]@{}
        if ($Label) { $warn.Konto = $Label }
        $warn.Ścieżka = ''
        $warn.Nazwa = "Przerwano po $MaxItems elementach - zwiększ limit albo zmniejsz liczbę poziomów"
        $warn.Typ = 'Uwaga'
        $warn.__flag = 'warn'
        $rows += [PSCustomObject]$warn
    }
    return $rows
}

function ConvertTo-HTFolderStructureText {
    <#
        Foldery z wierszy struktury (Ścieżka, Typ) jako tekst składni «Struktura folderów (masowo)» - 4 spacje wcięcia
        na poziom, poziom = liczba wybranych folderów nadrzędnych. Bez wiersza całego OneDrive i bez plików.
    #>
    param ([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows)
    $paths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($r in @($Rows)) {
        if ($r -and [string]$r.Typ -eq 'Folder' -and ([string]$r.Ścieżka).Trim('/')) { [void]$paths.Add('/' + ([string]$r.Ścieżka).Trim('/')) }
    }
    $lines = foreach ($path in @(Get-HTTreeOrder -Items @($paths) -Path { param($p) $p })) {
        $parts = @($path.Trim('/') -split '/')
        $level = 0
        for ($n = 1; $n -lt $parts.Count; $n++) { if ($paths.Contains('/' + (($parts[0..($n - 1)]) -join '/'))) { $level++ } }
        (' ' * (4 * $level)) + $parts[-1]
    }
    return (@($lines) -join "`r`n")
}

function Get-HTFolderTreeLayout {
    <#
        Układ drzewa z wierszy struktury OneDrive (np. widocznych po filtrach): dla każdego konta (kolumna «Konto»)
        wiersz całego OneDrive (Root), elementy podrzędne każdej ścieżki (Children: ścieżka nadrzędna -> wiersze
        w kolejności drzewa) i pozostałe wiersze (błędy, ostrzeżenia). Element bez wybranego folderu nadrzędnego trafia
        pod najbliższego wybranego przodka (albo pod «/»).
    #>
    param ([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows)
    $groups = New-Object System.Collections.Generic.List[object]
    $byAccount = [ordered]@{}
    foreach ($r in @($Rows | Where-Object { $_ })) {
        $account = if ($r.PSObject.Properties.Name -contains 'Konto') { [string]$r.Konto } else { '' }
        if (-not $byAccount.Contains($account)) { $byAccount[$account] = New-Object System.Collections.Generic.List[object] }
        $byAccount[$account].Add($r)
    }
    foreach ($account in $byAccount.Keys) {
        $all = $byAccount[$account]
        $root = @($all | Where-Object { [string]$_.Ścieżka -eq '/' })[0]
        $items = New-Object System.Collections.Generic.List[object]
        $others = New-Object System.Collections.Generic.List[object]
        $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($r in $all) {
            $path = '/' + ([string]$r.Ścieżka).Trim('/')
            if ([string]$r.Typ -notin 'Folder', 'Plik') { $others.Add($r); continue }
            if ($path -eq '/' -or -not $seen.Add($path)) { continue }
            $items.Add($r)
        }
        $folders = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($r in $items) { if ([string]$r.Typ -eq 'Folder') { [void]$folders.Add('/' + ([string]$r.Ścieżka).Trim('/')) } }
        $children = @{}
        foreach ($r in @(Get-HTTreeOrder -Items $items.ToArray() -Path { param($x) $x.Ścieżka })) {
            $parts = @(([string]$r.Ścieżka).Trim('/') -split '/')
            $parent = '/'
            for ($n = $parts.Count - 1; $n -ge 1; $n--) {
                $candidate = '/' + (($parts[0..($n - 1)]) -join '/')
                if ($folders.Contains($candidate)) { $parent = $candidate; break }
            }
            $key = $parent.ToUpperInvariant()
            if (-not $children.ContainsKey($key)) { $children[$key] = New-Object System.Collections.Generic.List[object] }
            $children[$key].Add($r)
        }
        # Tablice zamiast list - @() na liście List[object] z PSCustomObject kończy się błędem «Argument types do not match»
        $final = @{}
        foreach ($k in @($children.Keys)) { $final[$k] = $children[$k].ToArray() }
        $groups.Add([PSCustomObject]@{ Account = $account; Root = $root; Children = $final; Others = $others.ToArray(); Count = $items.Count })
    }
    return $groups.ToArray()
}

function Get-HTFolderTreeChildren {
    # Elementy podrzędne ścieżki z układu drzewa (Get-HTFolderTreeLayout)
    param ([Parameter(Mandatory)][object]$Group, [Parameter(Mandatory)][string]$Path)
    $key = ('/' + $Path.Trim('/')).ToUpperInvariant()
    if ($Group.Children.ContainsKey($key)) { return @($Group.Children[$key]) }
    return @()
}

function Get-HTFolderTreeDetail {
    # Opis elementu w drzewie: rozmiar, a dla folderu liczba podfolderów i plików (albo elementów, gdy zawartości nie czytano)
    param ([Parameter(Mandatory)][object]$Row)
    $parts = New-Object System.Collections.Generic.List[string]
    if ([string]$Row.Rozmiar) { $parts.Add([string]$Row.Rozmiar) }
    if ([string]$Row.Typ -eq 'Folder') {
        if ($null -ne $Row.Podfoldery -and "$($Row.Podfoldery)" -ne '') { $parts.Add("podfoldery: $($Row.Podfoldery), pliki: $($Row.Pliki)") }
        elseif ($null -ne $Row.Elementy -and "$($Row.Elementy)" -ne '') { $parts.Add("elementów: $($Row.Elementy)") }
    }
    if ([string]$Row.Udostępniony -eq 'Tak') { $parts.Add('udostępniony') }
    if ([string]$Row.Uwagi) { $parts.Add("uwaga: $($Row.Uwagi)") }
    return ($parts -join '; ')
}

function ConvertTo-HTFolderTreeText {
    <#
        Drzewo tekstowe (├──, └──, │) z wierszy struktury OneDrive - foldery i pliki z wierszy (np. widocznych po
        filtrach), kilka kont - osobne drzewa. -Details: rozmiar i liczby podfolderów i plików przy każdym elemencie.
    #>
    param ([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows, [switch]$Details)
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($g in @(Get-HTFolderTreeLayout -Rows $Rows)) {
        if ($out.Count) { $out.Add('') }
        $title = if ($g.Root) { [string]$g.Root.Nazwa } else { 'OneDrive' }
        if ($g.Account) { $title = "$($g.Account) - $title" }
        if ($Details -and $g.Root) { $d = Get-HTFolderTreeDetail -Row $g.Root; if ($d) { $title += "  [$d]" } }
        $out.Add($title)
        $walk = $null
        $walk = {
            param([string]$Path, [string]$Prefix)
            $kids = @(Get-HTFolderTreeChildren -Group $g -Path $Path)
            for ($i = 0; $i -lt $kids.Count; $i++) {
                $k = $kids[$i]
                $last = $i -eq $kids.Count - 1
                $name = ([string]$k.Ścieżka).TrimEnd('/').Split('/')[-1]
                $line = $Prefix + $(if ($last) { '└── ' } else { '├── ' }) + $name + $(if ([string]$k.Typ -eq 'Folder') { '/' } else { '' })
                if ($Details) { $d = Get-HTFolderTreeDetail -Row $k; if ($d) { $line += "  [$d]" } }
                $out.Add($line)
                if ([string]$k.Typ -eq 'Folder') { & $walk ([string]$k.Ścieżka) ($Prefix + $(if ($last) { '    ' } else { '│   ' })) }
            }
        }
        & $walk '/' ''
        foreach ($o in $g.Others) { $out.Add("($($o.Typ): $(@($o.Nazwa, $o.Uwagi | Where-Object { $_ }) -join ' - '))") }
    }
    return ($out -join "`r`n")
}
#endregion

#region Wersje plików (PnP)
function Get-HTFileVersionUsage {
    <#
        Pliki biblioteki z liczbą wersji większą niż -Keep (połączona witryna PnP): numer wersji, rozmiar bieżący i łączny.
        -FolderServerRelativeUrl ogranicza do folderu.
    #>
    param ([Parameter(Mandatory)][string]$ListTitle, [string]$FolderServerRelativeUrl = '', [int]$Keep = 50, [int]$MaxFiles = 20000)
    $fields = @('FileLeafRef', 'FileRef', 'FSObjType', '_UIVersionString', 'File_x0020_Size', 'SMTotalFileStreamSize', 'SMTotalSize', 'Modified')
    $params = @{ List = $ListTitle; PageSize = 2000; Fields = $fields; ErrorAction = 'Stop' }
    if ($FolderServerRelativeUrl) { $params.FolderServerRelativeUrl = $FolderServerRelativeUrl }
    $count = 0
    foreach ($item in @(Get-PnPListItem @params)) {
        $v = $item.FieldValues
        if ([string]$v.FSObjType -ne '0') { continue }
        $count++
        if ($count -gt $MaxFiles) { break }
        $major = 0
        [void][int]::TryParse(([string]$v._UIVersionString).Split('.')[0], [ref]$major)
        if ($major -le $Keep) { continue }
        $size = [double]$v.File_x0020_Size
        $total = [double]$v.SMTotalSize
        [PSCustomObject]@{
            Plik                 = $v.FileLeafRef
            Ścieżka              = $v.FileRef
            Wersja               = $v._UIVersionString
            'Rozmiar (MB)'       = [Math]::Round($size / 1MB, 2)
            'Z wersjami (MB)'    = $(if ($total -gt 0) { [Math]::Round($total / 1MB, 2) } else { $null })
            'Do odzyskania (MB)' = $(if ($total -gt $size) { [Math]::Round(($total - $size) / 1MB, 2) } else { $null })
            Zmieniono            = $v.Modified
            __flag               = if ($major -gt 4 * $Keep) { 'warn' } else { '' }
        }
    }
}

function Remove-HTOldFileVersions {
    # Usunięcie najstarszych wersji pliku - zostaje -Keep najnowszych; zwraca liczbę usuniętych i zwolnione MB
    param ([Parameter(Mandatory)][string]$FileServerRelativeUrl, [int]$Keep = 50)
    $versions = @(Get-PnPFileVersion -Url $FileServerRelativeUrl -ErrorAction Stop | Sort-Object Created -Descending)
    $remove = @($versions | Select-Object -Skip ([Math]::Max(0, $Keep)))
    $freed = 0
    foreach ($v in $remove) {
        Remove-PnPFileVersion -Url $FileServerRelativeUrl -Identity $v.Id -Force -ErrorAction Stop
        $freed += [double]$v.Size
    }
    return "Usunięto wersji: $($remove.Count), zwolniono: $([Math]::Round($freed / 1MB, 1)) MB"
}

function Test-HTVersionTrimJobAvailable {
    return [bool](Get-Command -Name New-PnPSiteFileVersionBatchDeleteJob -ErrorAction SilentlyContinue)
}

function Start-HTVersionTrimJob {
    # Zadanie SharePoint przycinające wersje w całej witrynie (PnP.PowerShell 2.12+): zostaje -Keep wersji głównych
    param ([int]$Keep = 50)
    New-PnPSiteFileVersionBatchDeleteJob -MajorVersionLimit $Keep -MajorWithMinorVersionsLimit 0 -Force -ErrorAction Stop | Out-Null
}
#endregion

#region Nieaktywne witryny i witryny bez właściciela (raport użycia)
function Get-HTInactiveSites {
    <#
        Witryny SharePoint bez aktywności od -Days dni albo bez właściciela (raport użycia z 180 dni, Reports.Read.All).
        Przy ukrywaniu danych w raportach (centrum administracyjne > Ustawienia > Raporty) adresy są zastąpione skrótami.
    #>
    param ([int]$Days = 180, [switch]$IncludeActive)
    foreach ($r in @(Get-HTGraphReportCsv -Report "getSharePointSiteUsageDetail(period='D180')")) {
        if ("$($r.'Is Deleted')" -eq 'True') { continue }
        $last = if ($r.'Last Activity Date') { [datetime]$r.'Last Activity Date' } else { $null }
        $idle = if ($last) { [int][Math]::Floor(((Get-Date) - $last).TotalDays) } else { $null }
        $noOwner = -not "$($r.'Owner Principal Name')".Trim() -and -not "$($r.'Owner Display Name')".Trim()
        $inactive = ($null -eq $idle) -or $idle -ge $Days
        if (-not $IncludeActive -and -not $inactive -and -not $noOwner) { continue }
        $bytes = 0.0
        [void][double]::TryParse("$($r.'Storage Used (Byte)')", [ref]$bytes)
        [PSCustomObject]@{
            Witryna               = $r.'Site URL'
            Właściciel            = $(if ($r.'Owner Principal Name') { $r.'Owner Principal Name' } else { $r.'Owner Display Name' })
            'Ostatnia aktywność'  = $last
            'Dni bez aktywności'  = $(if ($null -ne $idle) { $idle } else { 'brak w 180 dniach' })
            Pliki                 = $r.'File Count'
            'Aktywne pliki'       = $r.'Active File Count'
            Wyświetlenia          = $r.'Page View Count'
            'Rozmiar (GB)'        = [Math]::Round($bytes / 1GB, 2)
            Szablon               = $r.'Root Web Template'
            Uwagi                 = (@($(if ($inactive) { 'nieaktywna' }), $(if ($noOwner) { 'brak właściciela' })) | Where-Object { $_ }) -join ', '
            Id                    = $r.'Site Id'
            __flag                = if ($noOwner) { 'crit' } elseif ($inactive) { 'warn' } else { '' }
        }
    }
}
#endregion
