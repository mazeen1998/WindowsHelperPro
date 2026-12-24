# WindowsHelperPro - a free, open Windows cleanup and tune-up tool.
# Run via WindowsHelperPro.exe (or WindowsHelperPro.cmd). Keep this file pure ASCII.
param(
    [switch]$AutoClean,          # headless: run the scheduled clean and exit
    [switch]$Monitor,            # headless: run the tray monitor until told to stop
    [string]$Snapshot,           # testing: render the window to this PNG and exit
    [string]$Page = 'Health'     # testing: page to open for -Snapshot
)

$ErrorActionPreference = 'Continue'
$AppVersion = '1.1.2'
$EnginePath = Join-Path $PSScriptRoot 'Engine.psm1'
$ExtrasPath = Join-Path $PSScriptRoot 'Extras.psm1'
$LauncherExe = Join-Path $PSScriptRoot 'WindowsHelperPro.exe'
Import-Module $EnginePath -Force -DisableNameChecking
Import-Module $ExtrasPath -Force -DisableNameChecking

if ($AutoClean) { Invoke-WhpAutoClean | Out-Null; exit 0 }
if ($Monitor) { Start-WhpMonitor -AppExe $LauncherExe -ScriptPath $PSCommandPath; exit 0 }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Windows.Forms, System.Data

$IsAdmin = Test-WhpAdmin
$Sync = [hashtable]::Synchronized(@{ Status = 'Ready' })
$Iss = [initialsessionstate]::CreateDefault()
$Iss.ImportPSModule(@($EnginePath, $ExtrasPath))
try { $Iss.ExecutionPolicy = 'Bypass' } catch { }
$Job = $null
$Current = $null
$Ticks = 0
$LastUninstall = $null
if (Test-Path -LiteralPath $LauncherExe) { $MonitorCommand = '"{0}" -Monitor' -f $LauncherExe }
else { $MonitorCommand = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Monitor' -f $PSCommandPath }

# ---------------------------------------------------------------- page definitions
# Buttons: 'Label|action'. Columns: 'Header|Field|Width|SortField|bar'. Inputs: controls placed before the buttons.
$Specs = [ordered]@{
    Health = @{ Title = 'Health Check'; Auto = $true
        Desc = 'A quick overall look at this PC. "Fix safe issues" cleans the default junk items and removes registry leftovers (each backed up first).'
        Buttons = @('Run health check|health.scan', 'Fix safe issues|health.fix')
        Columns = @('Area|Area|130', 'Status|Status|90', 'Finding|Finding|*', 'What to do|Advice|*') }
    Cleaner = @{ Title = 'Cleaner'; Auto = $true; Check = $true
        Desc = 'Temporary files, caches and traces from Windows, browsers and installed apps. Privacy items, developer caches and the Recycle Bin are never ticked for you. Add a winapp2.ini to the data folder for hundreds more app rules.'
        Buttons = @('Analyze|clean.scan', 'Clean selected|clean.run', 'Open data folder|clean.folder')
        Columns = @('Category|Category|100', 'Item|Item|*', 'Files|Files|80', 'Size|Size|100|SizeBytes', 'Note|Note|*') }
    Registry = @{ Title = 'Registry'; Check = $true
        Desc = 'Finds registry entries that point to programs and files that no longer exist (10 kinds of leftovers). Every fix is backed up to a .reg file first, so it can be undone.'
        Buttons = @('Scan for issues|reg.scan', 'Fix selected|reg.fix', 'Open backups folder|reg.backups')
        Columns = @('Issue|Type|230', 'Registry key|Key|*', 'Details|Detail|*') }
    Startup = @{ Title = 'Startup'; Auto = $true; Check = $true; Inputs = @('view')
        Desc = 'Startup programs, scheduled tasks, browser extensions and right-click menu entries. Everything here is switched off, not deleted, so it can be switched back on. A disabled Chrome, Edge or Brave extension makes that browser show "managed by your organization".'
        Buttons = @('Refresh|start.scan', 'Disable selected|start.disable', 'Enable selected|start.enable')
        Columns = @('Name|Name|240', 'Status|Status|90', 'Where|Location|230', 'Command|Command|*') }
    Apps = @{ Title = 'Uninstaller'; Auto = $true; Check = $true
        Desc = 'Desktop programs and Store apps. After a desktop program''s uninstaller finishes, "Find leftovers" looks for folders and registry keys it left behind.'
        Buttons = @('Refresh|apps.scan', 'Uninstall selected|apps.uninstall', 'Find leftovers|apps.leftovers', 'Remove selected leftovers|apps.clean')
        Columns = @('Type|Type|130', 'Name|Name|*', 'Version|Version|120', 'Publisher / result|Publisher|210', 'Size|Size|90|SizeBytes', 'Installed|Installed|100') }
    Updates = @{ Title = 'Software Updater'; Check = $true
        Desc = 'Checks installed programs for newer versions using winget, the Windows package manager, and installs the ones you pick.'
        Buttons = @('Check for updates|upd.scan', 'Update selected|upd.install')
        Columns = @('Name|Name|*', 'Id|Id|240', 'Installed|Version|130', 'Available|Available|130', 'Status|Status|150') }
    Drivers = @{ Title = 'Driver Updater'; Auto = $true; Check = $true
        Desc = 'Lists third-party drivers, backs them up, and installs newer signed versions from Windows Update.'
        Buttons = @('List drivers|drv.list', 'Check for driver updates|drv.check', 'Install selected updates|drv.install', 'Back up drivers|drv.backup')
        Columns = @('Device / update|Name|*', 'Provider|Provider|170', 'Version|Version|150', 'Date|Date|100', 'Status|Status|140') }
    Disk = @{ Title = 'Disk Analyzer'; Inputs = @('path')
        Desc = 'What is taking up space in a folder: its largest subfolders, a breakdown by file type, then the biggest individual files.'
        Buttons = @('Analyze|disk.scan', 'Show selected in Explorer|disk.open')
        Columns = @('Type|Kind|90', 'Name|Name|250', 'Size|Size|100|SizeBytes', 'Share|Share|70|SharePct', 'Chart|SharePct|150|SharePct|bar', 'Files|Files|80', 'Path|Path|*') }
    Duplicates = @{ Title = 'Duplicate Finder'; Inputs = @('path', 'dupmode'); Check = $true
        Desc = 'Finds duplicate files (256 KB and larger) by content, by name and size, or by name alone. Removed copies go to the Recycle Bin, and one copy in each group is always kept.'
        Buttons = @('Find duplicates|dup.scan', 'Tick all but newest|dup.auto', 'Recycle selected|dup.recycle', 'Show selected in Explorer|disk.open')
        Columns = @('Group|Group|70', 'Name|Name|240', 'Size|Size|100|SizeBytes', 'Modified|Modified|140', 'Path|Path|*') }
    Performance = @{ Title = 'Performance'; Auto = $true; Check = $true
        Desc = 'Sleeping an app freezes it in place: nothing is closed, it uses no processor time, and it wakes by itself when you switch back to it. Sleeping a service stops it and sets it to start only when needed.'
        Buttons = @('Analyze|perf.scan', 'Put selected to sleep|perf.sleep', 'Wake everything|perf.wake')
        Columns = @('Type|Kind|90', 'Name|Name|*', 'Details|Detail|280', 'Memory|Memory|100|MemoryMB', 'State|Status|130') }
    Cookies = @{ Title = 'Cookies'; Check = $true
        Desc = 'Tick the sites you want to stay signed in to and save the keep list. "Delete all except kept" then removes every other cookie. Browsers must be closed, because they lock their cookie files while running.'
        Buttons = @('List cookies|cook.scan', 'Save keep list|cook.save', 'Delete all except kept|cook.clear')
        Columns = @('Browser|Browser|110', 'Site|Site|*', 'Cookies|Cookies|90', 'Status|Status|260') }
    Wiper = @{ Title = 'Drive Wiper'; Auto = $true; Inputs = @('drive', 'wipemode')
        Desc = '"Free space only" overwrites empty space so deleted files cannot be recovered; your files are not touched. "Entire drive" erases everything on a non-Windows drive. Both can take hours.'
        Buttons = @('Refresh drives|wipe.scan', 'Wipe|wipe.run')
        Columns = @('Drive|Drive|80', 'Label|Label|180', 'File system|FileSystem|110', 'Size|Size|110', 'Free|Free|110', 'Free %|FreePct|90', 'Note|Role|*') }
    RestorePoints = @{ Title = 'Restore Points'; Auto = $true; Check = $true
        Desc = 'System restore points on this PC. Create one before big changes; delete old ones to free space. Needs administrator.'
        Buttons = @('List|rp.scan', 'Create restore point|rp.create', 'Delete selected|rp.delete')
        Columns = @('#|Sequence|70', 'Created|Created|150', 'Description|Description|*', 'Type|Type|190') }
    Schedule = @{ Title = 'Scheduled Cleaning'; Auto = $true; Inputs = @('freq')
        Desc = 'Cleans the safe default items automatically in the background, using a Windows scheduled task.'
        Buttons = @('Refresh|sched.scan', 'Turn on|sched.on', 'Turn off|sched.off')
        Columns = @('Setting|Setting|200', 'Value|Value|*') }
    Options = @{ Title = 'Monitor && Options'; Auto = $true; Check = $true; Inputs = @('threshold')
        Desc = 'Tick the options you want, pick the junk threshold, then Save. The background monitor is a tray icon that cleans or notifies when junk builds up, cleans browsers as they close, and wakes sleeping apps.'
        Buttons = @('Reload|opt.scan', 'Save options|opt.save', 'Start monitor|mon.start', 'Stop monitor|mon.stop', 'Check for app update|opt.update')
        Columns = @('Option|Option|400', 'Note|Note|*') }
}
$ComboItems = @{
    freq = @('Daily', 'Weekly', 'At sign-in'); view = @('Startup programs', 'Scheduled tasks', 'Browser extensions', 'Context menu')
    dupmode = @('Same content', 'Same name and size', 'Same name'); wipemode = @('Free space only', 'Entire drive')
    threshold = @('500 MB', '1 GB', '2 GB', '5 GB')
}
$ComboWidth = @{ drive = 90; freq = 130; view = 190; dupmode = 180; wipemode = 160; threshold = 110 }

# ---------------------------------------------------------------- window

[xml]$Xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WindowsHelperPro" Width="1220" Height="780" MinWidth="980" MinHeight="600"
        WindowStartupLocation="CenterScreen" Background="#F3F5F8" FontFamily="Segoe UI" FontSize="13">
  <Window.Resources>
    <Style TargetType="Button">
      <Setter Property="Background" Value="#0E8F7E"/>
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="Padding" Value="14,7"/>
      <Setter Property="Margin" Value="0,0,8,6"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="HorizontalContentAlignment" Value="Center"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" CornerRadius="5" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center" RecognizesAccessKey="False"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.82"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.4"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Secondary" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="#DFE5EC"/>
      <Setter Property="Foreground" Value="#1B2534"/>
    </Style>
    <Style x:Key="Nav" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="#C5D0E4"/>
      <Setter Property="HorizontalContentAlignment" Value="Left"/>
      <Setter Property="Padding" Value="16,8"/>
      <Setter Property="Margin" Value="8,1,8,1"/>
      <Setter Property="FontSize" Value="13.5"/>
    </Style>
    <Style TargetType="DataGrid">
      <Setter Property="AutoGenerateColumns" Value="False"/>
      <Setter Property="CanUserAddRows" Value="False"/>
      <Setter Property="CanUserDeleteRows" Value="False"/>
      <Setter Property="HeadersVisibility" Value="Column"/>
      <Setter Property="GridLinesVisibility" Value="Horizontal"/>
      <Setter Property="HorizontalGridLinesBrush" Value="#E7EBF0"/>
      <Setter Property="BorderBrush" Value="#D5DCE5"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Background" Value="White"/>
      <Setter Property="RowBackground" Value="White"/>
      <Setter Property="AlternatingRowBackground" Value="#F9FAFC"/>
      <Setter Property="RowHeight" Value="28"/>
      <Setter Property="SelectionMode" Value="Extended"/>
    </Style>
    <Style TargetType="DataGridColumnHeader">
      <Setter Property="Background" Value="#EAEEF3"/>
      <Setter Property="Foreground" Value="#3A4658"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Padding" Value="8,7"/>
      <Setter Property="BorderBrush" Value="#D5DCE5"/>
      <Setter Property="BorderThickness" Value="0,0,1,1"/>
    </Style>
    <Style TargetType="DataGridCell">
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="8,0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="DataGridCell">
            <Border Background="{TemplateBinding Background}" Padding="{TemplateBinding Padding}">
              <ContentPresenter VerticalAlignment="Center"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
      <Style.Triggers>
        <Trigger Property="IsSelected" Value="True">
          <Setter Property="Background" Value="#D6F0EC"/>
          <Setter Property="Foreground" Value="#10202B"/>
        </Trigger>
      </Style.Triggers>
    </Style>
  </Window.Resources>
  <Grid>
    <Grid.ColumnDefinitions><ColumnDefinition Width="214"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
    <Border Background="#152238">
      <DockPanel>
        <StackPanel DockPanel.Dock="Top" Margin="22,20,12,12">
          <TextBlock Text="WindowsHelperPro" Foreground="White" FontSize="19" FontWeight="SemiBold"/>
          <TextBlock x:Name="Tagline" Text="Free PC cleanup and tune-up" Foreground="#8FA0BC" FontSize="11.5" Margin="0,3,0,0"/>
        </StackPanel>
        <StackPanel DockPanel.Dock="Bottom" Margin="14,8,6,12">
          <TextBlock x:Name="AdminText" Foreground="#8FA0BC" FontSize="11.5" TextWrapping="Wrap" Margin="8,0,8,8"/>
          <Button x:Name="ElevateBtn" Content="Restart as administrator" Tag="elevate" FontSize="12" Padding="10,6"/>
        </StackPanel>
        <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel x:Name="Nav"/></ScrollViewer>
      </DockPanel>
    </Border>
    <Grid Grid.Column="1">
      <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <Grid x:Name="Host"/>
      <Border Grid.Row="1" Background="White" BorderBrush="#D5DCE5" BorderThickness="0,1,0,0" Padding="24,8">
        <DockPanel>
          <ProgressBar x:Name="Progress" DockPanel.Dock="Right" Width="150" Height="6" IsIndeterminate="True" Visibility="Collapsed" Foreground="#0E8F7E" BorderThickness="0" Background="#E7EBF0"/>
          <TextBlock x:Name="StatusText" Text="Ready" Foreground="#4A5568" TextTrimming="CharacterEllipsis" Margin="0,0,16,0"/>
        </DockPanel>
      </Border>
    </Grid>
  </Grid>
</Window>
'@

# The window runs inside powershell.exe, so without these two steps Windows would show PowerShell's icon.
try { [Whp.Native]::SetAppId('WindowsHelperPro.App') } catch { }
$Window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $Xaml))
$IconPath = Join-Path $PSScriptRoot 'WindowsHelperPro.ico'
if (Test-Path -LiteralPath $IconPath) {
    # Loaded from memory: loading by path keeps the file locked, which would block an update while the app is open.
    try {
        $IconData = New-Object System.IO.MemoryStream(, [IO.File]::ReadAllBytes($IconPath))
        $Window.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create($IconData, 'None', 'OnLoad')
    } catch { }
}
$Nav = $Window.FindName('Nav'); $HostGrid = $Window.FindName('Host')
$StatusText = $Window.FindName('StatusText'); $Progress = $Window.FindName('Progress')
$AdminText = $Window.FindName('AdminText'); $ElevateBtn = $Window.FindName('ElevateBtn')
$Window.FindName('Tagline').Text = "Free PC tune-up  -  v$AppVersion"

if ($IsAdmin) { $AdminText.Text = 'Running as administrator'; $ElevateBtn.Visibility = 'Collapsed' }
else { $AdminText.Text = 'Standard rights: system-wide items need administrator.' }

function Set-Status([string]$Text) { $Sync.Status = $Text; $StatusText.Text = $Text }

function Confirm-Action([string]$Text) {
    [System.Windows.MessageBox]::Show($Window, $Text, 'WindowsHelperPro', 'YesNo', 'Warning') -eq 'Yes'
}

function Show-Note([string]$Text) {
    [void][System.Windows.MessageBox]::Show($Window, $Text, 'WindowsHelperPro', 'OK', 'Information')
}

# ---------------------------------------------------------------- build pages

$ClickHandler = { param($s, $e) Invoke-Action ([string]$s.Tag) }
$ElevateBtn.Add_Click($ClickHandler)
$Pages = [ordered]@{}

function New-PageXaml($Spec) {
    $esc = { param($t) [System.Security.SecurityElement]::Escape([string]$t) }
    $cols = ''
    if ($Spec.Check) {
        $cols += '<DataGridTemplateColumn Width="38" CanUserResize="False"><DataGridTemplateColumn.CellTemplate><DataTemplate><CheckBox IsChecked="{Binding Selected, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}" HorizontalAlignment="Center" VerticalAlignment="Center"/></DataTemplate></DataGridTemplateColumn.CellTemplate></DataGridTemplateColumn>'
    }
    foreach ($c in $Spec.Columns) {
        $p = $c -split '\|'
        $sort = ''
        if ($p.Count -gt 3 -and $p[3]) { $sort = ' SortMemberPath="' + $p[3] + '"' }
        if ($p.Count -gt 4 -and $p[4] -eq 'bar') {
            $cols += '<DataGridTemplateColumn Header="' + (& $esc $p[0]) + '" Width="' + $p[2] + '"' + $sort + '><DataGridTemplateColumn.CellTemplate><DataTemplate>' +
                '<ProgressBar Minimum="0" Maximum="100" Value="{Binding ' + $p[1] + ', Mode=OneWay}" Height="11" Foreground="#0E8F7E" Background="#EDF1F5" BorderThickness="0"/>' +
                '</DataTemplate></DataGridTemplateColumn.CellTemplate></DataGridTemplateColumn>'
        } else {
            $cols += '<DataGridTextColumn Header="' + (& $esc $p[0]) + '" Binding="{Binding ' + $p[1] + '}" Width="' + $p[2] + '" IsReadOnly="True"' + $sort + '/>'
        }
    }
    $bar = ''
    $n = 0
    foreach ($type in @($Spec.Inputs | Where-Object { $_ })) {
        $n++
        $name = 'Input'
        if ($n -gt 1) { $name = "Input$n" }
        if ($type -eq 'path') { $bar += '<TextBox x:Name="' + $name + '" Width="360" Margin="0,0,8,6" Padding="6,5" VerticalContentAlignment="Center"/><Button Content="Browse" Tag="browse"/>' }
        else { $bar += '<ComboBox x:Name="' + $name + '" Width="' + $ComboWidth[$type] + '" Margin="0,0,8,6" Padding="8,5" VerticalContentAlignment="Center"/>' }
    }
    foreach ($b in $Spec.Buttons) {
        $p = $b -split '\|'
        $bar += '<Button Content="' + (& $esc $p[0]) + '" Tag="' + $p[1] + '"/>'
    }
    if ($Spec.Check) { $bar += '<Button Content="Tick all" Tag="sel.all"/><Button Content="Untick all" Tag="sel.none"/>' }
    @"
<Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Margin="24,20,24,14" Visibility="Collapsed">
  <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
  <TextBlock Text="$(& $esc ($Spec.Title -replace '&&', '&'))" FontSize="22" FontWeight="SemiBold" Foreground="#152238"/>
  <TextBlock Grid.Row="1" Text="$(& $esc $Spec.Desc)" Foreground="#566275" TextWrapping="Wrap" Margin="0,4,0,14"/>
  <WrapPanel Grid.Row="2" x:Name="Bar" Margin="0,0,0,6">$bar</WrapPanel>
  <DataGrid Grid.Row="3" x:Name="Grid"><DataGrid.Columns>$cols</DataGrid.Columns></DataGrid>
</Grid>
"@
}

foreach ($name in $Specs.Keys) {
    $spec = $Specs[$name]
    $root = [Windows.Markup.XamlReader]::Parse((New-PageXaml $spec))
    [void]$HostGrid.Children.Add($root)
    $first = $true
    foreach ($child in $root.FindName('Bar').Children) {
        if ($child -is [System.Windows.Controls.Button]) {
            $child.Add_Click($ClickHandler)
            if (-not $first -or $child.Tag -eq 'browse') { $child.Style = $Window.FindResource('Secondary') }
            if ($child.Tag -ne 'browse') { $first = $false }
        }
    }
    $inputs = @()
    $n = 0
    foreach ($type in @($spec.Inputs | Where-Object { $_ })) {
        $n++
        $ctl = $root.FindName($(if ($n -gt 1) { "Input$n" } else { 'Input' }))
        if ($ComboItems.ContainsKey($type)) {
            foreach ($item in $ComboItems[$type]) { [void]$ctl.Items.Add($item) }
            $ctl.SelectedIndex = 0
        }
        $inputs += $ctl
    }
    $navBtn = New-Object System.Windows.Controls.Button
    $navBtn.Content = ($spec.Title -replace '&&', '&'); $navBtn.Tag = "nav:$name"; $navBtn.Style = $Window.FindResource('Nav')
    $navBtn.Add_Click($ClickHandler)
    [void]$Nav.Children.Add($navBtn)
    $Pages[$name] = @{ Root = $root; Grid = $root.FindName('Grid'); Inputs = $inputs; Nav = $navBtn; Spec = $spec; Table = $null; Loaded = $false }
}

$Pages.Disk.Inputs[0].Text = $env:USERPROFILE
$dl = Join-Path $env:USERPROFILE 'Downloads'
$Pages.Duplicates.Inputs[0].Text = $(if (Test-Path -LiteralPath $dl) { $dl } else { $env:USERPROFILE })
foreach ($d in [IO.DriveInfo]::GetDrives()) {
    if ($d.DriveType -eq 'Fixed' -and $d.IsReady) { [void]$Pages.Wiper.Inputs[0].Items.Add($d.Name.Substring(0, 2)) }
}
$Pages.Wiper.Inputs[0].SelectedIndex = 0
$Pages.Schedule.Inputs[0].SelectedIndex = 1
$mb = [int](Get-WhpSettings).ThresholdMB
$Pages.Options.Inputs[0].SelectedIndex = $(if ($mb -le 500) { 0 } elseif ($mb -le 1024) { 1 } elseif ($mb -le 2048) { 2 } else { 3 })
$Pages.Startup.Inputs[0].Add_SelectionChanged({ if ($Current -eq 'Startup') { Invoke-Action 'start.scan' } })

function Get-InputValue([string]$Name, [int]$Index) {
    $ctl = $Pages[$Name].Inputs[$Index]
    if ($ctl -is [System.Windows.Controls.ComboBox]) { return [string]$ctl.SelectedItem }
    [string]$ctl.Text
}

# ---------------------------------------------------------------- data helpers

function ConvertTo-Table($Rows, $Spec) {
    $t = New-Object System.Data.DataTable
    [void]$t.Columns.Add('Selected', [bool])
    $list = @($Rows | Where-Object { $null -ne $_ })
    if ($list.Count -eq 0) {
        foreach ($c in $Spec.Columns) {
            foreach ($f in (($c -split '\|')[1, 3] | Where-Object { $_ })) {
                if (-not $t.Columns.Contains($f)) { [void]$t.Columns.Add($f, [string]) }
            }
        }
        return , $t
    }
    foreach ($p in $list[0].PSObject.Properties) {
        if ($p.Name -eq 'Selected') { continue }
        $type = [string]
        if ($p.Value -is [double] -or $p.Value -is [long] -or $p.Value -is [int]) { $type = [double] }
        [void]$t.Columns.Add($p.Name, $type)
    }
    foreach ($r in $list) {
        $row = $t.NewRow()
        foreach ($c in $t.Columns) {
            $v = $r.($c.ColumnName)
            if ($c.DataType -eq [bool]) { $row[$c.ColumnName] = [bool]$v }
            elseif ($c.DataType -eq [double]) { $d = 0.0; try { $d = [double]$v } catch { }; $row[$c.ColumnName] = $d }
            else { $row[$c.ColumnName] = [string]$v }
        }
        [void]$t.Rows.Add($row)
    }
    return , $t
}

function Set-PageData([string]$Name, $Rows) {
    $pg = $Pages[$Name]
    $pg.Table = ConvertTo-Table $Rows $pg.Spec
    $pg.Grid.ItemsSource = $pg.Table.DefaultView
    $pg.Loaded = $true
}

# Emits one hashtable per ticked row. Always call it as @(Get-Ticked ...): with a single row the result
# would otherwise be a bare hashtable, whose Count is its number of fields.
function Get-Ticked([string]$Name) {
    $t = $Pages[$Name].Table
    if (-not $t) { return }
    foreach ($r in $t.Rows) {
        if (-not $r['Selected']) { continue }
        $h = @{}
        foreach ($c in $t.Columns) { $h[$c.ColumnName] = $r[$c.ColumnName] }
        $h
    }
}

function Get-HighlightedPath {
    $item = $Pages[$Current].Grid.SelectedItem
    if ($item -and $item.Row.Table.Columns.Contains('Path')) { return [string]$item['Path'] }
    $null
}

# ---------------------------------------------------------------- background work

function Start-Work {
    param([string]$Label, [string]$Script, $Arg, [scriptblock]$Done, $Context)
    if ($script:Job) { Set-Status 'Still working - please wait for the current task to finish.'; return }
    $rs = [runspacefactory]::CreateRunspace($Iss)
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('Sync', $Sync)
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript($Script).AddArgument($Arg)
    Set-Status $Label
    $Progress.Visibility = 'Visible'
    $script:Job = @{ PS = $ps; RS = $rs; Handle = $ps.BeginInvoke(); Done = $Done; Context = $Context; Label = $Label }
}

# Default completion: fill the page's grid and summarise.
$FillDone = {
    param($Rows, $Ctx)
    Set-PageData $Ctx.Page $Rows
    $n = @($Rows).Count
    $msg = '{0}: {1} row(s)' -f ($Pages[$Ctx.Page].Spec.Title -replace '&&', '&'), $n
    if ($Ctx.Sum) {
        $total = 0.0
        foreach ($r in $Rows) { if ($Ctx.Sum -eq 'all' -or $r.Selected) { $total += [double]$r.SizeBytes } }
        $msg = $Ctx.Text -f (Format-WhpSize $total)
    } elseif ($Ctx.Text) { $msg = $Ctx.Text -f $n }
    Set-Status $msg
}

function Start-Fill([string]$PageName, [string]$Label, [string]$Script, $Arg, [string]$Text, [string]$Sum) {
    Start-Work -Label $Label -Script $Script -Arg $Arg -Done $FillDone -Context @{ Page = $PageName; Text = $Text; Sum = $Sum }
}

$Timer = New-Object System.Windows.Threading.DispatcherTimer
$Timer.Interval = [TimeSpan]::FromMilliseconds(150)
$Timer.Add_Tick({
    # About every 1.5 seconds: wake a sleeping app when the user switches to it.
    $script:Ticks++
    if ($script:Ticks % 10 -eq 0) { try { Resume-WhpApps -ProcId ([Whp.Native]::ForegroundPid()) } catch { } }

    $j = $script:Job
    if (-not $j) { return }
    if (-not $j.Handle.IsCompleted) { $StatusText.Text = [string]$Sync.Status; return }
    $script:Job = $null
    $result = @(); $errs = @()
    try { $result = @($j.PS.EndInvoke($j.Handle)) } catch { $errs += $_.Exception.Message }
    foreach ($e in $j.PS.Streams.Error) { $errs += [string]$e }
    $j.PS.Dispose(); $j.RS.Dispose()
    $Progress.Visibility = 'Collapsed'
    try { & $j.Done $result $j.Context } catch { $errs += $_.Exception.Message }
    if ($errs.Count -gt 0) { Set-Status ('Finished with {0} problem(s): {1}' -f $errs.Count, $errs[0]) }
    if ($Snapshot) { $SnapTimer.Start() }
})

# ---------------------------------------------------------------- navigation and actions

function Show-Page([string]$Name, [switch]$Force) {
    foreach ($k in $Pages.Keys) {
        $on = ($k -eq $Name)
        $Pages[$k].Root.Visibility = $(if ($on) { 'Visible' } else { 'Collapsed' })
        $Pages[$k].Nav.Background = $(if ($on) { '#243B63' } else { 'Transparent' })
        $Pages[$k].Nav.Foreground = $(if ($on) { 'White' } else { '#C5D0E4' })
    }
    $script:Current = $Name
    $pg = $Pages[$Name]
    if (-not $pg.Loaded -and -not $script:Job -and ($pg.Spec.Auto -or $Force)) {
        Invoke-Action (($pg.Spec.Buttons[0] -split '\|')[1])
    }
}

function Invoke-Action([string]$Action) {
    if ($Action.StartsWith('nav:')) { Show-Page $Action.Substring(4); return }
    $page = $Current
    switch ($Action) {
        'elevate' {
            try {
                Start-Process powershell.exe -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $PSCommandPath)
                $Window.Close()
            } catch { Set-Status 'Administrator restart was cancelled.' }
        }
        'browse' {
            $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
            $dlg.SelectedPath = $Pages[$page].Inputs[0].Text
            if ($dlg.ShowDialog() -eq 'OK') { $Pages[$page].Inputs[0].Text = $dlg.SelectedPath }
        }
        'sel.all' { if ($Pages[$page].Table) { foreach ($r in $Pages[$page].Table.Rows) { $r['Selected'] = $true } } }
        'sel.none' { if ($Pages[$page].Table) { foreach ($r in $Pages[$page].Table.Rows) { $r['Selected'] = $false } } }

        # ---- health
        'health.scan' { Start-Fill 'Health' 'Running health check' 'Get-WhpHealth' $null 'Health check complete.' }
        'health.fix' {
            if (-not (Confirm-Action "Fix the safe issues now?`n`n  - Clean the default junk items (temp files, caches, error reports)`n  - Remove registry leftovers, each backed up to a .reg file first`n`nStartup programs, software updates and privacy items are left for you to decide.")) { return }
            Start-Fill 'Health' 'Fixing safe issues' 'Invoke-WhpHealthFix' $null 'Safe issues fixed. Health check refreshed.'
        }

        # ---- cleaner
        'clean.scan' { Start-Fill 'Cleaner' 'Analyzing' 'Get-WhpJunk' $null 'Analysis complete: {0} can be cleaned with the ticked items.' 'ticked' }
        'clean.run' {
            $sel = @(Get-Ticked 'Cleaner')
            if ($sel.Count -eq 0) { Set-Status 'Tick at least one item to clean.'; return }
            $names = ($sel | Select-Object -First 18 | ForEach-Object { '  - ' + $_.Item }) -join "`n"
            if ($sel.Count -gt 18) { $names += "`n  ... and $($sel.Count - 18) more" }
            if (-not (Confirm-Action "Permanently delete the files in these $($sel.Count) item(s)?`n`n$names")) { return }
            Start-Fill 'Cleaner' 'Cleaning' 'param($a) Clear-WhpJunk -Ids $a' @($sel | ForEach-Object { [string]$_.Id }) 'Cleaning complete: {0} freed.' 'all'
        }
        'clean.folder' { Start-Process explorer.exe (Get-WhpDataDir) }

        # ---- registry
        'reg.scan' { Start-Fill 'Registry' 'Scanning the registry' 'Get-WhpRegistryIssues' $null 'Registry scan complete: {0} issue(s) found.' }
        'reg.fix' {
            $sel = @(Get-Ticked 'Registry' | Where-Object { $_.Kind })
            if ($sel.Count -eq 0) { Set-Status 'Scan first, then tick the issues to fix.'; return }
            if (-not (Confirm-Action "Remove $($sel.Count) leftover registry entr$(if ($sel.Count -eq 1) { 'y' } else { 'ies' })?`n`nEach affected key is exported to a .reg backup first. Double-click a backup file to undo.")) { return }
            Start-Fill 'Registry' 'Backing up and fixing registry entries' 'param($a) Repair-WhpRegistry -Issues $a' $sel 'Registry fix finished: {0} entr(ies) processed. See the Details column.'
        }
        'reg.backups' {
            $dir = Join-Path (Get-WhpDataDir) 'RegBackups'
            if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
            Start-Process explorer.exe $dir
        }

        # ---- startup (four views)
        'start.scan' { Start-Fill 'Startup' 'Reading' 'param($a) Get-WhpStartupView -View $a' (Get-InputValue 'Startup' 0) '{0} item(s).' }
        { $_ -in 'start.disable', 'start.enable' } {
            $sel = @(Get-Ticked 'Startup')
            if ($sel.Count -eq 0) { Set-Status 'Tick at least one item.'; return }
            $arg = @{ Items = $sel; Enable = ($Action -eq 'start.enable'); View = (Get-InputValue 'Startup' 0) }
            Start-Fill 'Startup' 'Updating' 'param($a) Set-WhpStartupItems -Items $a.Items -Enable $a.Enable; Get-WhpStartupView -View $a.View' $arg 'Updated. {0} item(s) listed.'
        }

        # ---- uninstaller
        'apps.scan' { Start-Fill 'Apps' 'Reading installed programs' 'Get-WhpApps; Get-WhpStoreApps' $null '{0} installed program(s) and apps.' }
        'apps.uninstall' {
            $sel = @(Get-Ticked 'Apps' | Where-Object { $_.Uninstall })
            if ($sel.Count -ne 1) { Set-Status 'Tick exactly one program to uninstall.'; return }
            $app = $sel[0]
            if ($app.Type -eq 'Store app') {
                if (-not (Confirm-Action "Remove the Store app $($app.Name) for your account?")) { return }
                Start-Fill 'Apps' 'Removing Store app' 'param($a) Remove-WhpStoreApp -FullName $a; Get-WhpApps; Get-WhpStoreApps' ([string]$app.Uninstall) 'Done. {0} installed program(s) and apps.'
                return
            }
            if (-not (Confirm-Action "Uninstall $($app.Name)?`n`nIts own uninstaller will open. When it has finished, press 'Find leftovers'.")) { return }
            try {
                Start-Process cmd.exe -ArgumentList '/c', ('"' + [string]$app.Uninstall + '"') -WindowStyle Hidden
                $script:LastUninstall = $app
                Set-Status "Uninstaller started for $($app.Name). When it finishes, press 'Find leftovers'."
            } catch { Set-Status ('Could not start the uninstaller: ' + $_.Exception.Message) }
        }
        'apps.leftovers' {
            if (-not $script:LastUninstall) { Set-Status 'Uninstall a desktop program from this page first; then this looks for what it left behind.'; return }
            Start-Fill 'Apps' "Looking for leftovers of $($script:LastUninstall.Name)" 'param($a) Get-WhpLeftovers -App $a' $script:LastUninstall 'Leftover scan complete: {0} item(s). Press Refresh to return to the program list.'
        }
        'apps.clean' {
            $sel = @(Get-Ticked 'Apps' | Where-Object { ([string]$_.Type).StartsWith('Leftover') })
            if ($sel.Count -eq 0) { Set-Status 'Use "Find leftovers" first, then tick the ones to remove.'; return }
            $names = ($sel | ForEach-Object { '  - ' + $_.Name }) -join "`n"
            if (-not (Confirm-Action "Remove these leftovers?`n`n$names`n`nFolders go to the Recycle Bin. Registry keys are backed up to a .reg file first.")) { return }
            Start-Fill 'Apps' 'Removing leftovers' 'param($a) Remove-WhpLeftovers -Items $a' $sel 'Leftovers processed. See the result column, then press Refresh.'
        }

        # ---- software / drivers
        'upd.scan' { Start-Fill 'Updates' 'Checking for software updates' 'Get-WhpUpdates' $null 'Update check complete.' }
        'upd.install' {
            $sel = @(Get-Ticked 'Updates' | Where-Object { $_.Id })
            if ($sel.Count -eq 0) { Set-Status 'Check for updates, then tick the programs to update.'; return }
            if (-not (Confirm-Action "Update $($sel.Count) program(s) now?`n`nThey are downloaded and installed silently by winget. Continuing accepts each package's license terms.")) { return }
            Start-Fill 'Updates' 'Updating software' 'param($a) Install-WhpUpdates -Items $a' $sel 'Updates finished. See the Status column.'
        }
        'drv.list' { Start-Fill 'Drivers' 'Listing drivers' 'Get-WhpDrivers' $null '{0} third-party driver(s) installed.' }
        'drv.check' { Start-Fill 'Drivers' 'Searching Windows Update for drivers' 'Get-WhpDriverUpdates' $null 'Driver update check complete.' }
        'drv.install' {
            $sel = @(Get-Ticked 'Drivers' | Where-Object { $_.Id })
            if ($sel.Count -eq 0) { Set-Status 'Use "Check for driver updates" first, then tick the updates to install.'; return }
            if (-not (Confirm-Action "Install $($sel.Count) driver update(s) from Windows Update?`n`n'Back up drivers' first is a good idea. Continuing accepts each update's license terms.")) { return }
            Start-Fill 'Drivers' 'Installing drivers' 'param($a) Install-WhpDriverUpdates -Ids $a' @($sel | ForEach-Object { [string]$_.Id }) 'Driver installation finished. See the Status column.'
        }
        'drv.backup' { Start-Fill 'Drivers' 'Backing up drivers' 'Backup-WhpDrivers' $null 'Driver backup finished.' }

        # ---- disk / duplicates
        'disk.scan' { Start-Fill 'Disk' 'Measuring folder sizes' 'param($a) Get-WhpDiskUsage -Path $a' (Get-InputValue 'Disk' 0) 'Analysis complete.' }
        'disk.open' {
            $p = Get-HighlightedPath
            if (-not $p) { Set-Status 'Click a file or folder row first.'; return }
            Start-Process explorer.exe ('/select,"{0}"' -f $p)
        }
        'dup.scan' {
            Start-Fill 'Duplicates' 'Looking for duplicate files' 'param($a) Get-WhpDuplicates -Path $a.Path -Mode $a.Mode' @{ Path = (Get-InputValue 'Duplicates' 0); Mode = (Get-InputValue 'Duplicates' 1) } '{0} duplicate file(s) found.'
        }
        'dup.auto' {
            $t = $Pages.Duplicates.Table
            if (-not $t) { return }
            $seen = @{}
            foreach ($r in $t.Rows) {
                $g = [string]$r['Group']
                $r['Selected'] = $seen.ContainsKey($g)
                $seen[$g] = 1
            }
            Set-Status 'Ticked every copy except the newest in each group.'
        }
        'dup.recycle' {
            $t = $Pages.Duplicates.Table
            $sel = @(Get-Ticked 'Duplicates')
            if (-not $t -or $sel.Count -eq 0) { Set-Status 'Tick the copies to remove.'; return }
            $all = @{}; $picked = @{}
            foreach ($r in $t.Rows) {
                $g = [string]$r['Group']
                $all[$g] = 1 + [int]$all[$g]
                if ($r['Selected']) { $picked[$g] = 1 + [int]$picked[$g] }
            }
            $bad = @($picked.Keys | Where-Object { $picked[$_] -ge $all[$_] })
            if ($bad.Count -gt 0) {
                Show-Note "Every copy is ticked in group(s) $(($bad | Sort-Object) -join ', ').`n`nUntick at least one copy in each group so the file is not lost."
                return
            }
            if (-not (Confirm-Action "Send $($sel.Count) duplicate file(s) to the Recycle Bin?")) { return }
            Start-Work -Label 'Recycling duplicates' -Script 'param($a) Remove-WhpToRecycle -Paths $a' -Arg @($sel | ForEach-Object { [string]$_.Path }) -Done {
                param($removed, $c)
                $gone = @{}
                foreach ($p in $removed) { $gone[[string]$p] = 1 }
                $t = $Pages.Duplicates.Table
                foreach ($r in @($t.Rows)) { if ($gone.ContainsKey([string]$r['Path'])) { $t.Rows.Remove($r) } }
                Set-Status ('{0} file(s) sent to the Recycle Bin.' -f $gone.Count)
            }
        }

        # ---- performance
        'perf.scan' { Start-Fill 'Performance' 'Analyzing background activity' 'Get-WhpPerformance' $null 'Analysis complete.' }
        'perf.sleep' {
            $sel = @(Get-Ticked 'Performance')
            if ($sel.Count -eq 0) { Set-Status 'Tick the services or apps to put to sleep.'; return }
            $names = ($sel | ForEach-Object { '  - ' + $_.Name }) -join "`n"
            if (-not (Confirm-Action "Put these to sleep?`n`n$names`n`nApps are frozen, not closed, and wake when you switch back to them. Services are stopped and set to start on demand. 'Wake everything' undoes both.")) { return }
            Start-Fill 'Performance' 'Putting items to sleep' 'param($a) Invoke-WhpSleep -Items $a; Get-WhpPerformance' $sel 'Done. Sleeping apps wake when you switch to them.'
        }
        'perf.wake' { Start-Fill 'Performance' 'Waking everything' 'Resume-WhpApps; Resume-WhpServices; Get-WhpPerformance' $null 'Everything is awake again.' }

        # ---- cookies
        'cook.scan' { Start-Fill 'Cookies' 'Reading cookies' 'Get-WhpCookies' $null '{0} site(s) with cookies. Ticked sites are on the keep list.' }
        'cook.save' {
            $t = $Pages.Cookies.Table
            if (-not $t -or -not $Pages.Cookies.Loaded) { Set-Status 'List the cookies first.'; return }
            $listed = @(); $ticked = @()
            foreach ($r in $t.Rows) {
                $site = [string]$r['Site']
                if ($site -notmatch '^[a-z0-9\.\-]+$') { continue }
                $listed += $site
                if ($r['Selected']) { $ticked += $site }
            }
            $n = Save-WhpKeepList -Ticked $ticked -Listed $listed
            Set-Status "Keep list saved: $n site(s). Cleaner and the monitor will leave their cookies alone."
        }
        'cook.clear' {
            $keep = @((Get-WhpSettings).KeepCookies).Count
            if (-not (Confirm-Action "Delete every cookie in every browser except the $keep site(s) on the keep list?`n`nYou will be signed out of all other websites. Close your browsers first.")) { return }
            Start-Fill 'Cookies' 'Deleting cookies' 'Clear-WhpCookies' $null 'Cookie cleaning finished. See the Status column.'
        }

        # ---- drive wiper
        'wipe.scan' { Start-Fill 'Wiper' 'Reading drives' 'Get-WhpDrives' $null '{0} drive(s).' }
        'wipe.run' {
            $drive = Get-InputValue 'Wiper' 0
            if ($drive -notmatch '^[A-Za-z]:$') { Set-Status 'Choose a drive first.'; return }
            if ((Get-InputValue 'Wiper' 1) -eq 'Entire drive') {
                if ($drive -ieq $env:SystemDrive) { Show-Note "$drive is the Windows drive and cannot be erased from inside Windows."; return }
                if ($PSScriptRoot -like "$drive\*") { Show-Note "WindowsHelperPro itself is running from $drive, so that drive cannot be erased."; return }
                if (-not $IsAdmin) { Show-Note 'Erasing a whole drive needs administrator rights. Use "Restart as administrator" first.'; return }
                $info = ''
                try { $di = New-Object IO.DriveInfo $drive; $info = "'{0}', {1}" -f $di.VolumeLabel, (Format-WhpSize $di.TotalSize) } catch { }
                if (-not (Confirm-Action "ERASE EVERYTHING on drive $drive ($info)?`n`nEvery file and folder on $drive will be destroyed and cannot be recovered.")) { return }
                if (-not (Confirm-Action "Last check: really erase ALL data on $drive?`n`nA window will open and ask you to type the drive's current label before it starts. Closing that window cancels.")) { return }
                Start-Process cmd.exe -ArgumentList '/k', "title WindowsHelperPro - erasing drive $drive & format $drive /FS:NTFS /P:1"
                Set-Status "Erase of $drive is waiting for your confirmation in its own window."
                return
            }
            if (-not (Confirm-Action "Overwrite all FREE space on $drive?`n`nExisting files are kept, but anything already deleted becomes unrecoverable. This can take hours, and runs in its own window that you can close to stop it.")) { return }
            Start-Process cmd.exe -ArgumentList '/k', "title WindowsHelperPro - wiping free space on $drive & cipher /w:$drive\"
            Set-Status "Free-space wipe started for $drive in a separate window."
        }

        # ---- restore points
        'rp.scan' { Start-Fill 'RestorePoints' 'Reading restore points' 'Get-WhpRestorePoints' $null 'Restore points listed.' }
        'rp.create' {
            Start-Work -Label 'Creating a restore point' -Script 'New-WhpRestorePoint; Get-WhpRestorePoints' -Done {
                param($r, $c)
                Set-PageData 'RestorePoints' @($r | Select-Object -Skip 1)
                Set-Status ([string]$r[0])
            }
        }
        'rp.delete' {
            $sel = @(Get-Ticked 'RestorePoints' | Where-Object { $_.Sequence })
            if ($sel.Count -eq 0) { Set-Status 'Tick the restore points to delete.'; return }
            if (-not (Confirm-Action "Permanently delete $($sel.Count) restore point(s)?`n`nYou will not be able to roll Windows back to them.")) { return }
            Start-Fill 'RestorePoints' 'Deleting restore points' 'param($a) Remove-WhpRestorePoints -Ids $a; Get-WhpRestorePoints' @($sel | ForEach-Object { [string]$_.Sequence }) 'Restore points updated.'
        }

        # ---- schedule
        'sched.scan' { Start-Fill 'Schedule' 'Reading schedule' 'Get-WhpSchedule' $null 'Schedule loaded.' }
        'sched.on' {
            Start-Fill 'Schedule' 'Turning on scheduled cleaning' 'param($a) Set-WhpSchedule -Frequency $a.Frequency -ScriptPath $a.Script; Get-WhpSchedule' @{ Frequency = (Get-InputValue 'Schedule' 0); Script = $PSCommandPath } 'Scheduled cleaning is on.'
        }
        'sched.off' { Start-Fill 'Schedule' 'Turning off scheduled cleaning' 'Remove-WhpSchedule; Get-WhpSchedule' $null 'Scheduled cleaning is off.' }

        # ---- monitor and options
        'opt.scan' { Start-Fill 'Options' 'Reading options' 'Get-WhpOptions' $null 'Options loaded.' }
        'opt.save' {
            if (-not $Pages.Options.Loaded) { Set-Status 'Press Reload first.'; return }
            $on = @(Get-Ticked 'Options' | ForEach-Object { [string]$_.Setting } | Where-Object { $_ })
            $mb = 1024
            switch (Get-InputValue 'Options' 0) { '500 MB' { $mb = 500 } '2 GB' { $mb = 2048 } '5 GB' { $mb = 5120 } }
            Save-WhpOptions -On $on -ThresholdMB $mb -MonitorCommand $MonitorCommand
            Start-Fill 'Options' 'Saving options' 'Get-WhpOptions' $null 'Options saved.'
        }
        'mon.start' {
            if (Test-WhpMonitorRunning) { Set-Status 'The monitor is already running - look for its tray icon.'; return }
            if (Test-Path -LiteralPath $LauncherExe) { Start-Process $LauncherExe -ArgumentList '-Monitor' }
            else { Start-Process powershell.exe -WindowStyle Hidden -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Monitor' -f $PSCommandPath) }
            Start-Sleep -Milliseconds 2500
            Start-Fill 'Options' 'Starting monitor' 'Get-WhpOptions' $null 'Monitor started - look for its icon in the tray.'
        }
        'mon.stop' {
            if (-not (Stop-WhpMonitor)) { Set-Status 'The monitor is not running.'; return }
            Start-Sleep -Milliseconds 2500
            Start-Fill 'Options' 'Stopping monitor' 'Get-WhpOptions' $null 'Monitor stopped.'
        }
        'opt.update' {
            Start-Work -Label 'Checking for a newer version' -Script 'param($a) Test-WhpAppUpdate -Current $a' -Arg $AppVersion -Done {
                param($r, $c)
                $u = $r[0]
                Set-Status ([string]$u.Message)
                if ($u.Url -and (Confirm-Action "$($u.Message)`n`nOpen the download page in your browser?")) { Start-Process ([string]$u.Url) }
            }
        }
    }
}

# ---------------------------------------------------------------- snapshot (testing aid)

$SnapTimer = New-Object System.Windows.Threading.DispatcherTimer
$SnapTimer.Interval = [TimeSpan]::FromMilliseconds(900)
$SnapTimer.Add_Tick({
    $SnapTimer.Stop()
    try {
        $v = $Window.Content
        $bmp = New-Object System.Windows.Media.Imaging.RenderTargetBitmap([int]$v.ActualWidth, [int]$v.ActualHeight, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
        $bmp.Render($v)
        $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
        $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
        $fs = [IO.File]::Create($Snapshot)
        $enc.Save($fs); $fs.Close()
    } catch { [Console]::Error.WriteLine($_.Exception.Message) }
    $Window.Close()
})

$Window.Add_ContentRendered({
    $Timer.Start()
    if ($Snapshot) { Show-Page $Page -Force } else { Show-Page 'Health' }
})
$Window.Add_Closed({
    $Timer.Stop()
    # Sleeping apps need something watching them. If the tray monitor is not running, wake them now.
    try { if (-not (Test-WhpMonitorRunning)) { Resume-WhpApps } } catch { }
})

[void]$Window.ShowDialog()
