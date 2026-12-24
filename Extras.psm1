# WindowsHelperPro extras: startup views, Store apps, leftovers, cookies, restore points,
# options, background monitor. Relies on Engine.psm1 being imported first. Pure ASCII.

Set-StrictMode -Off
$script:MonitorMutex = 'Local\WindowsHelperProMonitor'
$script:MonitorStop = 'Local\WindowsHelperProMonitorStop'
$script:RunKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$script:RunName = 'WindowsHelperPro Monitor'
$script:Chromium = @(
    @{ Name = 'Chrome'; Root = "$env:LOCALAPPDATA\Google\Chrome\User Data"; Policy = 'HKCU:\Software\Policies\Google\Chrome\ExtensionInstallBlocklist' },
    @{ Name = 'Edge'; Root = "$env:LOCALAPPDATA\Microsoft\Edge\User Data"; Policy = 'HKCU:\Software\Policies\Microsoft\Edge\ExtensionInstallBlocklist' },
    @{ Name = 'Brave'; Root = "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data"; Policy = 'HKCU:\Software\Policies\BraveSoftware\Brave\ExtensionInstallBlocklist' }
)
$script:GuidRx = '^\{[0-9A-Fa-f]{8}-([0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}\}$'

# ---------------------------------------------------------------- startup: scheduled tasks

function Get-WhpTasks {
    foreach ($t in (Get-ScheduledTask -ErrorAction SilentlyContinue)) {
        if ($t.TaskPath -like '\Microsoft\*') { continue }
        $cmd = ($t.Actions | ForEach-Object { ("{0} {1}" -f $_.Execute, $_.Arguments).Trim() }) -join '; '
        $trig = ($t.Triggers | ForEach-Object { $_.CimClass.CimClassName -replace '^MSFT_Task', '' -replace 'Trigger$', '' } | Select-Object -Unique) -join ', '
        if (-not $trig) { $trig = 'on demand' }
        [pscustomobject]@{
            Name = [string]$t.TaskName; Status = $(if ($t.State -eq 'Disabled') { 'Disabled' } else { 'Enabled' })
            Location = "Scheduled task ($trig)"; Command = $cmd; Kind = 'Task'; ApprovedKey = [string]$t.TaskPath; ValueName = [string]$t.TaskName; Selected = $false
        }
    }
}

# ---------------------------------------------------------------- startup: browser extensions

function Get-WhpBlocked([string]$PolicyKey) {
    $k = Get-Item -LiteralPath $PolicyKey -ErrorAction SilentlyContinue
    if ($k) { foreach ($n in $k.GetValueNames()) { [string]$k.GetValue($n) } }
}

function Resolve-WhpExtName($Manifest, [string]$Dir) {
    $n = [string]$Manifest.name
    if ($n -match '^__MSG_(.+)__$') {
        $key = $Matches[1]
        foreach ($loc in (@([string]$Manifest.default_locale, 'en', 'en_US') | Where-Object { $_ })) {
            $f = Join-Path $Dir "_locales\$loc\messages.json"
            if (-not (Test-Path -LiteralPath $f)) { continue }
            try {
                $msgs = Get-Content -LiteralPath $f -Raw -Encoding UTF8 | ConvertFrom-Json
                foreach ($p in $msgs.PSObject.Properties) { if ($p.Name -ieq $key -and $p.Value.message) { return [string]$p.Value.message } }
            } catch { }
        }
    }
    $n
}

function Get-WhpExtensions {
    foreach ($b in $script:Chromium) {
        if (-not (Test-Path -LiteralPath $b.Root)) { continue }
        $blocked = @(Get-WhpBlocked $b.Policy)
        foreach ($ext in (Get-ChildItem -Path "$($b.Root)\*\Extensions\*" -Directory -ErrorAction SilentlyContinue)) {
            $id = $ext.Name
            if ($id -notmatch '^[a-p]{32}$') { continue }
            $ver = Get-ChildItem -LiteralPath $ext.FullName -Directory -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
            $name = $id; $version = ''
            if ($ver) {
                try {
                    $m = Get-Content -LiteralPath (Join-Path $ver.FullName 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
                    $version = [string]$m.version
                    $resolved = Resolve-WhpExtName $m $ver.FullName
                    if ($resolved -and $resolved -notmatch '^__MSG_') { $name = $resolved }
                } catch { }
            }
            [pscustomobject]@{
                Name = $name; Status = $(if ($blocked -contains $id) { 'Disabled' } else { 'Enabled' })
                Location = "$($b.Name) extension ($($ext.Parent.Parent.Name))"; Command = "$id  v$version"
                Kind = 'Extension'; ApprovedKey = $b.Policy; ValueName = $id; Selected = $false
            }
        }
    }
    foreach ($f in (Resolve-WhpPath "$env:APPDATA\Mozilla\Firefox\Profiles\*\extensions.json")) {
        try { $j = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch { continue }
        foreach ($a in $j.addons) {
            if ($a.type -ne 'extension' -or $a.location -ne 'app-profile') { continue }
            [pscustomobject]@{
                Name = [string]$a.defaultLocale.name; Status = $(if ($a.active) { 'Enabled' } else { 'Disabled' })
                Location = "Firefox extension ($($f.Directory.Name))"; Command = "$($a.id)  v$($a.version)"
                Kind = 'Extension'; ApprovedKey = 'firefox'; ValueName = [string]$a.id; Selected = $false
            }
        }
    }
}

# Chromium browsers protect their own settings, so extensions are switched off with the browser's
# per-user policy blocklist. It is reversible; the browser shows "managed by your organization" meanwhile.
function Set-WhpExtension($Item, [bool]$Enable) {
    $key = [string]$Item.ApprovedKey; $id = [string]$Item.ValueName
    if ($key -eq 'firefox') { throw 'Firefox extensions are switched on and off inside Firefox (Add-ons and themes).' }
    if ($Enable) {
        $k = Get-Item -LiteralPath $key -ErrorAction SilentlyContinue
        if (-not $k) { return }
        foreach ($n in $k.GetValueNames()) {
            if ([string]$k.GetValue($n) -eq $id) { Remove-ItemProperty -LiteralPath $key -Name $n -ErrorAction Stop }
        }
        if ((Get-Item -LiteralPath $key).ValueCount -eq 0) { Remove-Item -LiteralPath $key -ErrorAction SilentlyContinue }
    } else {
        if (-not (Test-Path -LiteralPath $key)) { New-Item -Path $key -Force -ErrorAction Stop | Out-Null }
        if (@(Get-WhpBlocked $key) -contains $id) { return }
        $names = @((Get-Item -LiteralPath $key).GetValueNames())
        $n = 1
        while ($names -contains "$n") { $n++ }
        New-ItemProperty -LiteralPath $key -Name "$n" -Value $id -PropertyType String -ErrorAction Stop | Out-Null
    }
}

# ---------------------------------------------------------------- startup: context menu

$script:ShellBlocked = 'Software\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked'

function Get-WhpContextMenu {
    $scopes = [ordered]@{ '*' = 'files'; 'AllFilesystemObjects' = 'files and folders'; 'Directory' = 'folders'
        'Directory\Background' = 'folder background'; 'Folder' = 'folders'; 'Drive' = 'drives' }
    $blocked = @{}
    foreach ($bk in "HKCU:\$($script:ShellBlocked)", "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked") {
        $k = Get-Item -LiteralPath $bk -ErrorAction SilentlyContinue
        if ($k) { foreach ($n in $k.GetValueNames()) { $blocked[$n.ToUpper()] = 1 } }
    }
    $seen = @{}
    foreach ($scope in $scopes.Keys) {
        $label = "Right-click menu ($($scopes[$scope]))"
        $hk = Get-Item -LiteralPath "Registry::HKEY_CLASSES_ROOT\$scope\shellex\ContextMenuHandlers" -ErrorAction SilentlyContinue
        if ($hk) {
            foreach ($n in $hk.GetSubKeyNames()) {
                $val = ''
                try { $sk = $hk.OpenSubKey($n); $val = [string]$sk.GetValue(''); $sk.Close() } catch { }
                $clsid = $null
                if ($val -match $script:GuidRx) { $clsid = $val } elseif ($n -match $script:GuidRx) { $clsid = $n }
                if (-not $clsid -or $seen.ContainsKey("$scope|$clsid")) { continue }
                $ck = Get-Item -LiteralPath "Registry::HKEY_CLASSES_ROOT\CLSID\$clsid\InprocServer32" -ErrorAction SilentlyContinue
                $dll = $null
                if ($ck) { $dll = Get-WhpExePath ([string]$ck.GetValue('')) }
                if (-not $dll -or $dll -like "$env:WINDIR\*") { continue }
                $seen["$scope|$clsid"] = 1
                $name = $n
                if ($n -match $script:GuidRx) {
                    $nk = Get-Item -LiteralPath "Registry::HKEY_CLASSES_ROOT\CLSID\$clsid" -ErrorAction SilentlyContinue
                    if ($nk -and $nk.GetValue('')) { $name = [string]$nk.GetValue('') }
                }
                [pscustomobject]@{
                    Name = $name.Trim(); Status = $(if ($blocked.ContainsKey($clsid.ToUpper())) { 'Disabled' } else { 'Enabled' })
                    Location = $label; Command = $dll; Kind = 'Context'; ApprovedKey = 'handler'; ValueName = $clsid; Selected = $false
                }
            }
        }
        $sh = Get-Item -LiteralPath "Registry::HKEY_CLASSES_ROOT\$scope\shell" -ErrorAction SilentlyContinue
        if ($sh) {
            foreach ($verb in $sh.GetSubKeyNames()) {
                try {
                    $vk = $sh.OpenSubKey($verb)
                    $ck = $vk.OpenSubKey('command')
                    if (-not $ck) { $vk.Close(); continue }
                    $cmd = [string]$ck.GetValue(''); $ck.Close()
                    $exe = Get-WhpExePath $cmd
                    $title = [string]$vk.GetValue('')
                    if (-not $title -or $title.StartsWith('@')) { $title = [string]$vk.GetValue('MUIVerb') }
                    if (-not $title -or $title.StartsWith('@')) { $title = $verb }
                    $off = ($vk.GetValueNames() -contains 'LegacyDisable')
                    $vk.Close()
                } catch { continue }
                if (-not $exe -or $exe -like "$env:WINDIR\*") { continue }
                [pscustomobject]@{
                    Name = $title.Replace('&', ''); Status = $(if ($off) { 'Disabled' } else { 'Enabled' })
                    Location = $label; Command = $cmd; Kind = 'Context'; ApprovedKey = "HKEY_CLASSES_ROOT\$scope\shell\$verb"; ValueName = ''; Selected = $false
                }
            }
        }
    }
}

function Set-WhpContextItem($Item, [bool]$Enable) {
    if ($Item.ApprovedKey -eq 'handler') {
        # Shell extension: the per-user "Blocked" list. Takes effect after Explorer restarts or you sign in again.
        $clsid = [string]$Item.ValueName
        $hkcu = "HKCU:\$($script:ShellBlocked)"
        if ($Enable) {
            Remove-ItemProperty -LiteralPath $hkcu -Name $clsid -ErrorAction SilentlyContinue
            $hklm = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked'
            $k = Get-Item -LiteralPath $hklm -ErrorAction SilentlyContinue
            if ($k -and ($k.GetValueNames() -contains $clsid)) { Remove-ItemProperty -LiteralPath $hklm -Name $clsid -ErrorAction Stop }
        } else {
            if (-not (Test-Path -LiteralPath $hkcu)) { New-Item -Path $hkcu -Force -ErrorAction Stop | Out-Null }
            New-ItemProperty -LiteralPath $hkcu -Name $clsid -Value '' -PropertyType String -Force -ErrorAction Stop | Out-Null
        }
    } else {
        $key = "Registry::$($Item.ApprovedKey)"
        if ($Enable) { Remove-ItemProperty -LiteralPath $key -Name 'LegacyDisable' -ErrorAction Stop }
        else { New-ItemProperty -LiteralPath $key -Name 'LegacyDisable' -Value '' -PropertyType String -Force -ErrorAction Stop | Out-Null }
    }
}

function Get-WhpStartupView {
    param([string]$View)
    switch ($View) {
        'Scheduled tasks' { Set-WhpStatus 'Reading scheduled tasks'; Get-WhpTasks }
        'Browser extensions' { Set-WhpStatus 'Reading browser extensions'; Get-WhpExtensions }
        'Context menu' { Set-WhpStatus 'Reading right-click menu entries'; Get-WhpContextMenu }
        default { Get-WhpStartup }
    }
}

function Set-WhpStartupItems {
    param($Items, [bool]$Enable)
    foreach ($i in $Items) {
        try {
            switch ([string]$i.Kind) {
                'Task' {
                    if ($Enable) { Enable-ScheduledTask -TaskPath $i.ApprovedKey -TaskName $i.ValueName -ErrorAction Stop | Out-Null }
                    else { Disable-ScheduledTask -TaskPath $i.ApprovedKey -TaskName $i.ValueName -ErrorAction Stop | Out-Null }
                }
                'Extension' { Set-WhpExtension $i $Enable }
                'Context' { Set-WhpContextItem $i $Enable }
                default { Set-WhpStartup -Items @($i) -Enable $Enable }
            }
        } catch { Write-Error ("{0}: {1}" -f $i.Name, $_.Exception.Message) }
    }
}

# ---------------------------------------------------------------- uninstaller: Store apps and leftovers

function Get-WhpStoreApps {
    $pkgs = @()
    try { $pkgs = @(Get-AppxPackage -ErrorAction Stop) } catch { return }
    $rows = foreach ($p in $pkgs) {
        if ($p.IsFramework -or $p.NonRemovable -or $p.IsResourcePackage -or "$($p.SignatureKind)" -eq 'System') { continue }
        $pub = [string]$p.Publisher
        if ($pub -match 'O=([^,]+)') { $pub = $Matches[1] } elseif ($pub -match 'CN=([^,]+)') { $pub = $Matches[1] }
        [pscustomobject]@{
            Type = 'Store app'; Name = [string]$p.Name; Version = [string]$p.Version; Publisher = $pub.Trim('"')
            SizeBytes = 0.0; Size = ''; Installed = ''; Uninstall = [string]$p.PackageFullName; InstallLocation = ''; KeyPath = ''; Selected = $false
        }
    }
    $rows | Sort-Object Name
}

function Remove-WhpStoreApp {
    param([string]$FullName)
    Set-WhpStatus "Removing $FullName"
    try { Remove-AppxPackage -Package $FullName -ErrorAction Stop }
    catch { Write-Error ('Could not remove the app: ' + $_.Exception.Message) }
}

# What an uninstaller left behind: folders and registry keys with the program's name. Matches on the name
# without its version ("Java 8 Update 401" -> "Java") may be shared, so they are listed but not ticked.
# Folders that another installed program lives in are never listed.
function Get-WhpLeftovers {
    param($App)
    $name = [string]$App.Name
    if ($App.KeyPath -and (Test-Path -LiteralPath "Registry::$($App.KeyPath)")) {
        Write-Error "$name is still installed. Finish its uninstaller first, then scan again."
        return
    }
    $generic = 'microsoft', 'windows', 'google', 'intel', 'adobe', 'common files', 'programs', 'temp', 'packages', 'system', 'update', 'installer'
    $names = @($name, ($name -replace '\s+(v?\d[\d\.]*\b.*|\(.*\))$', '').Trim()) |
        Where-Object { $_ -and $_.Length -ge 4 -and $generic -notcontains $_.ToLower() -and $_ -notmatch '[\\/:\*\?"<>\|]' } | Select-Object -Unique
    $pub = ([string]$App.Publisher -replace ',?\s*(Inc|LLC|Ltd|Corp|Corporation|GmbH|Co)\.?$', '').Trim()
    if ($pub.Length -lt 3 -or $generic -contains $pub.ToLower() -or $pub -match '[\\/:\*\?"<>\|]') { $pub = $null }
    $roots = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData, $env:LOCALAPPDATA, $env:APPDATA, "$env:LOCALAPPDATA\Programs",
        "$env:APPDATA\Microsoft\Windows\Start Menu\Programs", "$env:ProgramData\Microsoft\Windows\Start Menu\Programs") | Where-Object { $_ }
    $found = @{}
    $loc = [string]$App.InstallLocation
    if ($loc -and (Test-Path -LiteralPath $loc -PathType Container) -and (Test-WhpSafeSweepDir $loc) -and ($roots -notcontains $loc.TrimEnd('\'))) { $found[$loc.TrimEnd('\')] = 'Leftover folder' }
    foreach ($r in $roots) {
        foreach ($n in $names) {
            $cands = @((Join-Path $r $n))
            if ($pub) { $cands += (Join-Path (Join-Path $r $pub) $n) }
            foreach ($c in $cands) { if (Test-Path -LiteralPath $c -PathType Container) { $found[$c] = 'Leftover folder' } }
        }
    }
    foreach ($hive in 'HKEY_CURRENT_USER\Software', 'HKEY_LOCAL_MACHINE\SOFTWARE', 'HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node') {
        foreach ($n in $names) {
            $cands = @("$hive\$n")
            if ($pub) { $cands += "$hive\$pub\$n" }
            foreach ($c in $cands) { if (Test-Path -LiteralPath "Registry::$c") { $found[$c] = 'Leftover registry key' } }
        }
    }
    $inUse = @(Get-WhpApps | ForEach-Object { ([string]$_.InstallLocation).TrimEnd('\') } | Where-Object { $_ })
    foreach ($path in ($found.Keys | Sort-Object)) {
        if (@($inUse | Where-Object { $_ -ieq $path -or $_.StartsWith("$path\", [StringComparison]::OrdinalIgnoreCase) }).Count) { continue }
        $sure = ((Split-Path $path -Leaf) -ieq $name) -or ($loc -and $path -ieq $loc.TrimEnd('\'))
        $bytes = 0.0
        if ($found[$path] -eq 'Leftover folder') { $bytes = [double]([Whp.Fs]::Measure($path, 0)[1]) }
        [pscustomobject]@{
            Type = $found[$path]; Name = $path; Version = ''; Publisher = $(if ($sure) { "Left by $name" } else { 'Check first: may be shared' })
            SizeBytes = $bytes; Size = $(if ($bytes -gt 0) { Format-WhpSize $bytes } else { '' })
            Installed = ''; Uninstall = ''; InstallLocation = ''; KeyPath = ''; Selected = [bool]$sure
        }
    }
}

# Folders go to the Recycle Bin; registry keys are exported to a .reg backup first.
function Remove-WhpLeftovers {
    param($Items)
    Add-Type -AssemblyName Microsoft.VisualBasic
    $dir = Join-Path (Get-WhpDataDir) ('RegBackups\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $n = 0
    foreach ($i in $Items) {
        $path = [string]$i.Name
        $result = 'Removed'
        try {
            if ($i.Type -eq 'Leftover folder') {
                if (-not (Test-WhpSafeSweepDir $path)) { throw 'This folder is protected.' }
                [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($path, 'OnlyErrorDialogs', 'SendToRecycleBin')
                $result = 'Moved to the Recycle Bin'
            } elseif ($i.Type -eq 'Leftover registry key') {
                if (@($path -split '\\').Count -lt 3) { throw 'This key is protected.' }
                $n++
                if (-not (Backup-WhpRegKey $path $dir $n)) { throw 'Could not back up the key.' }
                Remove-Item -LiteralPath "Registry::$path" -Recurse -Force -ErrorAction Stop
                $result = 'Removed (backup saved)'
            } else { continue }
        } catch { $result = 'Failed: ' + $_.Exception.Message }
        [pscustomobject]@{ Type = [string]$i.Type; Name = $path; Version = ''; Publisher = $result; SizeBytes = 0.0; Size = ''; Installed = ''; Uninstall = ''; InstallLocation = ''; KeyPath = ''; Selected = $false }
    }
}

# ---------------------------------------------------------------- cookies with a keep list

function Get-WhpCookieDbs {
    $L = $env:LOCALAPPDATA; $A = $env:APPDATA
    $sets = [ordered]@{
        'Chrome' = "$L\Google\Chrome\User Data\*\Network\Cookies"; 'Edge' = "$L\Microsoft\Edge\User Data\*\Network\Cookies"
        'Brave' = "$L\BraveSoftware\Brave-Browser\User Data\*\Network\Cookies"; 'Vivaldi' = "$L\Vivaldi\User Data\*\Network\Cookies"
        'Chromium' = "$L\Chromium\User Data\*\Network\Cookies"
        'Opera' = "$A\Opera Software\Opera*\Network\Cookies", "$A\Opera Software\Opera*\*\Network\Cookies"; 'Firefox' = "$A\Mozilla\Firefox\Profiles\*\cookies.sqlite"
    }
    foreach ($b in $sets.Keys) {
        foreach ($f in (Resolve-WhpPath $sets[$b])) { if (-not $f.PSIsContainer) { @{ Browser = $b; Path = $f.FullName } } }
    }
}

function Get-WhpCookieTable([string]$Db) {
    if ((Split-Path $Db -Leaf) -ieq 'cookies.sqlite') { @{ Table = 'moz_cookies'; Col = 'host' } } else { @{ Table = 'cookies'; Col = 'host_key' } }
}

function Test-WhpKept([string]$Site, $Keep) {
    foreach ($k in $Keep) { if ($Site -eq $k -or $Site.EndsWith(".$k")) { return $true } }
    $false
}

# Deletes every cookie whose site is not on the keep list. Returns the number removed.
function Remove-WhpCookiesExcept {
    param([string]$Db, [string[]]$Keep)
    $q = Get-WhpCookieTable $Db
    $c = $q.Col
    $conds = foreach ($k in $Keep) {
        $d = ([string]$k).ToLower().Trim().TrimStart('.')
        if ($d -notmatch '^[a-z0-9\.\-]+$') { continue }
        "$c='$d' OR $c='.$d' OR $c LIKE '%.$d'"
    }
    $sql = "DELETE FROM $($q.Table)"
    if ($conds) { $sql += ' WHERE NOT (' + (@($conds) -join ' OR ') + ')' }
    $r = [Whp.Sql]::Run($Db, $sql)
    [int]$r[0][0]
}

function Get-WhpCookies {
    $keep = @((Get-WhpSettings).KeepCookies)
    $dbs = @(Get-WhpCookieDbs)
    foreach ($browser in ($dbs | ForEach-Object { $_.Browser } | Select-Object -Unique)) {
        Set-WhpStatus "Reading $browser cookies"
        $counts = @{}; $err = $null
        foreach ($db in ($dbs | Where-Object { $_.Browser -eq $browser })) {
            $q = Get-WhpCookieTable $db.Path
            try {
                foreach ($r in [Whp.Sql]::Run($db.Path, "SELECT $($q.Col), COUNT(*) FROM $($q.Table) GROUP BY $($q.Col)")) {
                    $site = ([string]$r[0]).ToLower().TrimStart('.') -replace '^www\.', ''
                    if ($site) { $counts[$site] = [int]$counts[$site] + [int]$r[1] }
                }
            } catch { $err = $_.Exception.Message }
        }
        if ($err -and $counts.Count -eq 0) {
            [pscustomobject]@{ Browser = $browser; Site = "Close $browser completely, then press List cookies again."; Cookies = 0.0; Status = 'Cookie file is locked by the browser'; Selected = $false }
            continue
        }
        foreach ($site in ($counts.Keys | Sort-Object)) {
            $kept = Test-WhpKept $site $keep
            [pscustomobject]@{ Browser = $browser; Site = $site; Cookies = [double]$counts[$site]; Status = $(if ($kept) { 'On keep list' } else { '' }); Selected = $kept }
        }
    }
}

# Ticked sites are kept. Keep-list entries for sites that are not currently listed are left as they are.
function Save-WhpKeepList {
    param([string[]]$Ticked, [string[]]$Listed)
    $s = Get-WhpSettings
    $keep = @($s.KeepCookies | Where-Object { $Listed -notcontains $_ }) + @($Ticked)
    $s.KeepCookies = @($keep | Where-Object { $_ -match '^[a-z0-9\.\-]+$' } | Sort-Object -Unique)
    Save-WhpSettings $s
    $s.KeepCookies.Count
}

function Clear-WhpCookies {
    $keep = @((Get-WhpSettings).KeepCookies)
    foreach ($db in (Get-WhpCookieDbs)) {
        Set-WhpStatus "Cleaning $($db.Browser) cookies"
        $n = 0.0; $status = 'Deleted'
        try { $n = [double](Remove-WhpCookiesExcept -Db $db.Path -Keep $keep) }
        catch { $status = "Skipped: close $($db.Browser) completely first" }
        [pscustomobject]@{ Browser = $db.Browser; Site = $db.Path; Cookies = $n; Status = $status; Selected = $false }
    }
}

# ---------------------------------------------------------------- restore points / driver backup

function Get-WhpRestorePoints {
    $msg = { param($t) [pscustomobject]@{ Sequence = ''; Created = ''; Description = $t; Type = ''; Selected = $false } }
    if (-not (Test-WhpAdmin)) { return (& $msg 'Restore points can only be read as administrator. Use "Restart as administrator".') }
    try { $points = @(Get-ComputerRestorePoint -ErrorAction Stop) }
    catch { return (& $msg ('Could not read restore points: ' + $_.Exception.Message)) }
    if ($points.Count -eq 0) { return (& $msg 'There are no restore points. System Protection may be turned off for this drive.') }
    $types = @{ 0 = 'Application install'; 1 = 'Application uninstall'; 10 = 'Driver install'; 12 = 'Settings change'; 13 = 'Cancelled operation'; 7 = 'System checkpoint'; 18 = 'Windows Update' }
    foreach ($p in ($points | Sort-Object SequenceNumber -Descending)) {
        $when = ''
        try { $when = $p.ConvertToDateTime($p.CreationTime).ToString('yyyy-MM-dd HH:mm') } catch { }
        $type = [string]$types[[int]$p.RestorePointType]
        if (-not $type) { $type = "Type $($p.RestorePointType)" }
        [pscustomobject]@{ Sequence = [string]$p.SequenceNumber; Created = $when; Description = [string]$p.Description; Type = $type; Selected = $false }
    }
}

function Remove-WhpRestorePoints {
    param([string[]]$Ids)
    foreach ($id in $Ids) {
        if ($id -notmatch '^\d+$') { continue }
        $rc = [Whp.Native]::SRRemoveRestorePoint([int]$id)
        if ($rc -ne 0) { Write-Error "Restore point $id could not be deleted (code $rc)." }
    }
}

function Backup-WhpDrivers {
    $row = { param($n, $s) [pscustomobject]@{ Name = $n; Provider = ''; Version = ''; Date = ''; Status = $s; Id = ''; Selected = $false } }
    if (-not (Test-WhpAdmin)) { return (& $row 'Backing up drivers needs administrator rights. Use "Restart as administrator".' 'Not done') }
    $dir = Join-Path (Get-WhpDataDir) ('DriverBackups\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    Set-WhpStatus 'Exporting third-party drivers (this can take a few minutes)'
    & pnputil.exe /export-driver * $dir 2>$null | Out-Null
    $count = @(Get-ChildItem -LiteralPath $dir -Directory -ErrorAction SilentlyContinue).Count
    if ($count -eq 0) { return (& $row 'No drivers were exported.' 'Failed') }
    & $row "$count driver package(s) saved to $dir" 'Backed up'
    & $row 'To restore one: Device Manager > device > Update driver > Browse my computer > choose that folder.' ''
}

# ---------------------------------------------------------------- options, monitor control, app update

function Test-WhpMonitorRunning {
    try { $m = [System.Threading.Mutex]::OpenExisting($script:MonitorMutex); $m.Dispose(); $true } catch { $false }
}

function Stop-WhpMonitor {
    try { $e = [System.Threading.EventWaitHandle]::OpenExisting($script:MonitorStop); [void]$e.Set(); $e.Dispose(); $true } catch { $false }
}

function Get-WhpOptions {
    $s = Get-WhpSettings
    $row = { param($k, $o, $n) [pscustomobject]@{ Setting = $k; Option = $o; Note = $n; Selected = [bool]$s[$k] } }
    & $row 'MonitorAtLogin' 'Start the background monitor when I sign in' 'Adds a tray icon that watches junk, browsers and sleeping apps.'
    & $row 'AutoClean' 'Clean automatically when junk passes the threshold' 'When off, the monitor only shows a notification.'
    & $row 'BrowserClose' 'Clean a browser''s cache when it closes' 'Needs the monitor running.'
    & $row 'BrowserCloseCookies' 'Also delete that browser''s cookies when it closes' 'Sites on the Cookies keep list stay signed in.'
    & $row 'SecureDelete' 'Overwrite files before deleting them' 'Slower. On SSDs, overwriting cannot guarantee the data is gone.'
    & $row 'AllUsers' 'Clean every user account on this PC' 'Needs administrator. Other accounts'' Recycle Bins are not emptied.'
    $state = 'Stopped'
    if (Test-WhpMonitorRunning) { $state = 'Running (tray icon)' }
    [pscustomobject]@{ Setting = ''; Option = "Background monitor: $state"; Note = "Junk threshold: $($s.ThresholdMB) MB. Keep list: $(@($s.KeepCookies).Count) site(s)."; Selected = $false }
}

function Save-WhpOptions {
    param([string[]]$On, [int]$ThresholdMB, [string]$MonitorCommand)
    $s = Get-WhpSettings
    foreach ($k in 'SecureDelete', 'AllUsers', 'MonitorAtLogin', 'AutoClean', 'BrowserClose', 'BrowserCloseCookies') { $s[$k] = ($On -contains $k) }
    if ($ThresholdMB -gt 0) { $s.ThresholdMB = $ThresholdMB }
    Save-WhpSettings $s
    if ($s.MonitorAtLogin -and $MonitorCommand) { Set-ItemProperty -LiteralPath $script:RunKey -Name $script:RunName -Value $MonitorCommand }
    else { Remove-ItemProperty -LiteralPath $script:RunKey -Name $script:RunName -ErrorAction SilentlyContinue }
}

# Reads a small JSON manifest { "version": "1.2.0", "url": "https://..." } from the address in settings.json (UpdateUrl).
function Test-WhpAppUpdate {
    param([string]$Current)
    $url = [string](Get-WhpSettings).UpdateUrl
    if ($url -notmatch '^https://') {
        return [pscustomobject]@{ Message = 'No update address is set yet. Put the https address of your version manifest in UpdateUrl inside settings.json.'; Url = '' }
    }
    try {
        $m = Invoke-RestMethod -Uri $url -TimeoutSec 15 -UseBasicParsing
        if ([version]([string]$m.version) -gt [version]$Current) {
            $dl = [string]$m.url
            if ($dl -notmatch '^https://') { $dl = '' }
            return [pscustomobject]@{ Message = "Version $($m.version) is available (you have $Current)."; Url = $dl }
        }
        [pscustomobject]@{ Message = "You have the latest version ($Current)."; Url = '' }
    } catch {
        [pscustomobject]@{ Message = 'Update check failed: ' + $_.Exception.Message; Url = '' }
    }
}

# ---------------------------------------------------------------- background monitor (tray icon)

function Start-WhpMonitor {
    param([string]$AppExe, [string]$ScriptPath)
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $created = $false
    $mutex = New-Object System.Threading.Mutex($true, $script:MonitorMutex, [ref]$created)
    if (-not $created) { return }
    $stop = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::ManualReset, $script:MonitorStop)
    [void]$stop.Reset()
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $icon = [System.Drawing.SystemIcons]::Application
    $ico = Join-Path (Split-Path -Parent $ScriptPath) 'WindowsHelperPro.ico'
    if (Test-Path -LiteralPath $ico) { try { $icon = New-Object System.Drawing.Icon($ico, [System.Windows.Forms.SystemInformation]::SmallIconSize) } catch { } }
    elseif ($AppExe -and (Test-Path -LiteralPath $AppExe)) { try { $icon = [System.Drawing.Icon]::ExtractAssociatedIcon($AppExe) } catch { } }
    $ni = New-Object System.Windows.Forms.NotifyIcon
    $ni.Icon = $icon; $ni.Text = 'WindowsHelperPro monitor'; $ni.Visible = $true

    $script:Mon = @{ Ni = $ni; Stop = $stop; AppExe = $AppExe; ScriptPath = $ScriptPath; Browsers = @{}; LastNotify = [datetime]::MinValue
        Map = @{ chrome = 'chrome'; msedge = 'edge'; brave = 'brave'; firefox = 'firefox'; vivaldi = 'vivaldi'; opera = 'opera' } }
    $script:MonOpen = {
        if ($script:Mon.AppExe -and (Test-Path -LiteralPath $script:Mon.AppExe)) { Start-Process $script:Mon.AppExe }
        else { Start-Process powershell.exe -WindowStyle Hidden -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $script:Mon.ScriptPath) }
    }
    $script:MonTip = { param($t) $script:Mon.Ni.ShowBalloonTip(8000, 'WindowsHelperPro', $t, [System.Windows.Forms.ToolTipIcon]::Info) }

    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $menu.Items.Add('Open WindowsHelperPro').add_Click({ & $script:MonOpen })
    $menu.Items.Add('Clean now').add_Click({ try { & $script:MonTip (Invoke-WhpAutoClean).Substring(18) } catch { } })
    $menu.Items.Add('Wake sleeping apps').add_Click({ Resume-WhpApps })
    [void]$menu.Items.Add('-')
    $menu.Items.Add('Exit monitor').add_Click({ [System.Windows.Forms.Application]::Exit() })
    $ni.ContextMenuStrip = $menu
    $ni.add_DoubleClick({ & $script:MonOpen })
    $ni.add_BalloonTipClicked({ & $script:MonOpen })

    # Fast loop: stop signal, wake a sleeping app the user switches to, notice browsers closing.
    $fast = New-Object System.Windows.Forms.Timer
    $fast.Interval = 3000
    $fast.add_Tick({
        try {
            if ($script:Mon.Stop.WaitOne(0)) { [System.Windows.Forms.Application]::Exit(); return }
            Resume-WhpApps -ProcId ([Whp.Native]::ForegroundPid())
            $running = @{}
            foreach ($p in (Get-Process -Name @($script:Mon.Map.Keys) -ErrorAction SilentlyContinue)) { $running[$p.Name.ToLower()] = 1 }
            foreach ($n in @($script:Mon.Map.Keys)) {
                $was = [bool]$script:Mon.Browsers[$n]
                $now = $running.ContainsKey($n)
                $script:Mon.Browsers[$n] = $now
                if (-not $was -or $now) { continue }
                $set = Get-WhpSettings
                if (-not $set.BrowserClose) { continue }
                $ids = @("$($script:Mon.Map[$n])-cache")
                if ($set.BrowserCloseCookies) { $ids += "$($script:Mon.Map[$n])-cookies" }
                $res = @(Clear-WhpJunk -Ids $ids)
                $bytes = ($res | Measure-Object SizeBytes -Sum).Sum
                $line = '{0}  {1} closed: freed {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm'), $n, (Format-WhpSize $bytes)
                Add-Content -LiteralPath (Join-Path (Get-WhpDataDir) 'clean.log') -Value $line -Encoding UTF8
            }
        } catch { }
    })

    # Slow loop: junk threshold. First check a minute after start, then every 15 minutes.
    $slow = New-Object System.Windows.Forms.Timer
    $slow.Interval = 60000
    $slow.add_Tick({
        try {
            $this.Interval = 900000
            $set = Get-WhpSettings
            $junk = Measure-WhpDefaultJunk
            if ($junk -lt ([double]$set.ThresholdMB * 1MB)) { return }
            if ($set.AutoClean) { & $script:MonTip (Invoke-WhpAutoClean).Substring(18) }
            elseif (((Get-Date) - $script:Mon.LastNotify).TotalHours -ge 6) {
                $script:Mon.LastNotify = Get-Date
                & $script:MonTip ("{0} of junk can be cleaned. Click to open WindowsHelperPro." -f (Format-WhpSize $junk))
            }
        } catch { }
    })
    $fast.Start(); $slow.Start()
    try { [System.Windows.Forms.Application]::Run() }
    finally {
        $fast.Stop(); $slow.Stop()
        Resume-WhpApps
        $ni.Visible = $false; $ni.Dispose()
        $stop.Dispose()
        $mutex.ReleaseMutex(); $mutex.Dispose()
    }
}
