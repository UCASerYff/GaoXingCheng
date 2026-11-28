param([string] $Executable = 'D:\GaoSeries\GaoXingCheng\GaoXingCheng.exe')

$ErrorActionPreference = 'Stop'
$exe = (Resolve-Path -LiteralPath $Executable).Path
$expectedHash = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $PSScriptRoot '..\assets\app.ico')).Hash
$locations = [ordered]@{
    StartMenu = [Environment]::GetFolderPath([Environment+SpecialFolder]::Programs)
    Desktop = [Environment]::GetFolderPath([Environment+SpecialFolder]::DesktopDirectory)
}
$wsh = New-Object -ComObject WScript.Shell
$shell = New-Object -ComObject Shell.Application
$results = foreach ($entry in $locations.GetEnumerator()) {
    $link = Get-Item -LiteralPath (Join-Path $entry.Value '搞行程.lnk')
    $properties = $wsh.CreateShortcut($link.FullName)
    $item = $shell.Namespace($entry.Value).ParseName($link.Name)
    $appId = $item.ExtendedProperty('System.AppUserModel.ID')
    $source, $index = $properties.IconLocation -split ',(?=[^,]*$)', 2
    $source = [Environment]::ExpandEnvironmentVariables($source).Trim('"')
    if ($properties.TargetPath -ne $exe -or $appId -ne 'com.gaoseries.GaoXingCheng') {
        throw "Incorrect shortcut target or application identity at $($link.FullName)"
    }
    if (!$index -or [int]$index -ne 0 -or (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne $expectedHash) {
        throw "Incorrect icon at $($link.FullName)"
    }
    [pscustomobject]@{
        Entrance = $entry.Key; LinkPath = $link.FullName; Target = $properties.TargetPath
        AppUserModelID = $appId; IconPath = $source; IconIndex = [int]$index
        IconSHA256 = $expectedHash.ToLowerInvariant()
    }
}
$protocol = Get-Item -LiteralPath 'HKCU:\Software\Classes\gaoxingcheng'
$command = (Get-Item -LiteralPath 'HKCU:\Software\Classes\gaoxingcheng\shell\open\command').GetValue('')
if ($protocol.GetValueNames() -notcontains 'URL Protocol' -or $command -ne ('"{0}" "%1"' -f $exe)) {
    throw 'The installed gaoxingcheng protocol is inconsistent with the installed executable.'
}
[pscustomobject]@{ Shortcuts = @($results); ProtocolCommand = $command } | ConvertTo-Json -Depth 5
