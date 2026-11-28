$ErrorActionPreference = 'Stop'
$seriesIcon = 'D:\GaoSeries\ShortcutIcons\GaoXingCheng.ico'
$sourceIcon = Join-Path $PSScriptRoot '..\assets\app.ico'
$verify = Join-Path $PSScriptRoot 'verify-shortcuts.ps1'
if ((Get-FileHash -LiteralPath $seriesIcon).Hash -ne (Get-FileHash -LiteralPath $sourceIcon).Hash) {
    throw 'The GaoXingCheng icon in the series directory differs from this release.'
}
$before = (& $verify | ConvertFrom-Json).Shortcuts
$pending = @($before | Where-Object IconPath -NE $seriesIcon)
if (!$pending.Count) { return }

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;

[ComImport, Guid("00021401-0000-0000-C000-000000000046")]
internal class GaoXingChengShellLink { }

[ComImport, Guid("000214F9-0000-0000-C000-000000000046"),
 InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IGaoXingChengShellLink
{
    void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int capacity, IntPtr findData, uint flags);
    void GetIDList(out IntPtr item);
    void SetIDList(IntPtr item);
    void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder name, int capacity);
    void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string name);
    void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int capacity);
    void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string path);
    void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder arguments, int capacity);
    void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string arguments);
    void GetHotkey(out short key);
    void SetHotkey(short key);
    void GetShowCmd(out int mode);
    void SetShowCmd(int mode);
    void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int capacity, out int index);
    void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string path, int index);
}

public static class GaoXingChengShortcutIcon
{
    [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern void SHChangeNotify(uint change, uint flags, string path, IntPtr unused);

    public static void Set(string shortcut, string iconPath, int iconIndex)
    {
        object instance = new GaoXingChengShellLink();
        try
        {
            var file = (IPersistFile)instance;
            var link = (IGaoXingChengShellLink)instance;
            file.Load(shortcut, 0);
            link.SetIconLocation(iconPath, iconIndex);
            file.Save(shortcut, true);
        }
        finally { Marshal.FinalReleaseComObject(instance); }
        SHChangeNotify(0x00002000, 0x0005, shortcut, IntPtr.Zero); // SHCNE_UPDATEITEM, SHCNF_PATHW
    }
}
'@

$attempted = [System.Collections.Generic.List[object]]::new()
try {
    foreach ($entry in $pending) {
        $attempted.Add($entry)
        [GaoXingChengShortcutIcon]::Set($entry.LinkPath, $seriesIcon, 0)
    }
    $after = (& $verify | ConvertFrom-Json).Shortcuts
    if (@($after | Where-Object IconPath -NE $seriesIcon).Count) {
        throw 'The changed Windows shortcuts did not re-open with the series icon location.'
    }
} catch {
    foreach ($entry in $attempted) {
        [GaoXingChengShortcutIcon]::Set($entry.LinkPath, $entry.IconPath, $entry.IconIndex)
    }
    & $verify | Out-Null
    throw
}
