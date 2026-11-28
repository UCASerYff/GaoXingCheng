param(
    [string] $Python = 'python',
    [string] $OutputDirectory = (Join-Path $PSScriptRoot 'dist'),
    [string] $DependencyDirectory,
    [string] $WixArchive,
    [string] $CandidateExecutable,
    [switch] $ExecutableOnly
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$build = Join-Path $PSScriptRoot 'build'
$versionFile = Join-Path $root 'VERSION'
$buildFile = Join-Path $root 'BUILD'
$version = (Get-Content -LiteralPath $versionFile -Raw).Trim()
$revision = (Get-Content -LiteralPath $buildFile -Raw).Trim()
if ($version -notmatch '^([0-9]{1,3})\.([0-9]{2})$' -or $revision -notmatch '^[1-9][0-9]{0,4}$') {
    throw 'Invalid VERSION or BUILD.'
}
$major, $minor = $version.Split('.') | ForEach-Object { [int]$_ }
if ($major -gt 255 -or [int]$revision -gt 65535) { throw 'VERSION or BUILD exceeds MSI limits.' }
$productVersion = "$major.$minor.$revision"
$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
$staged = Join-Path $build 'staged'
$app = Join-Path $root 'app'
$assets = Join-Path $PSScriptRoot 'assets'
$icon = Join-Path $root 'assets\app.ico'
$resource = Join-Path $build 'product-version.txt'
$payload = Join-Path $build 'payload'
$binary = Join-Path $payload 'GaoXingCheng.exe'

function Invoke-Checked([string] $Program, [string[]] $Arguments) {
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Program failed with exit code $LASTEXITCODE" }
}

function Confirm-EdgeArchive([string] $Executable) {
    $pythonPathBefore = $env:PYTHONPATH
    try {
        if ($DependencyDirectory) {
            $env:PYTHONPATH = (Resolve-Path -LiteralPath $DependencyDirectory).Path
        }
        Invoke-Checked $Python @('-B', (Join-Path $PSScriptRoot 'verify_frozen.py'), $Executable)
    } finally {
        $env:PYTHONPATH = $pythonPathBefore
    }
}

function Build-Executable {
    New-Item -ItemType Directory -Force -Path $staged, $payload | Out-Null
    $appIcon = Join-Path $staged 'icon.png'
    Copy-Item -LiteralPath (Join-Path $root 'assets\AppIcon.png') -Destination $appIcon -Force
    @"
# UTF-8
VSVersionInfo(
  ffi=FixedFileInfo(filevers=($major, $minor, $revision, 0), prodvers=($major, $minor, $revision, 0),
                    mask=0x3f, flags=0, OS=0x40004, fileType=1, subtype=0, date=(0, 0)),
  kids=[StringFileInfo([StringTable('080404b0', [
    StringStruct('CompanyName', '搞系列'), StringStruct('FileDescription', '搞行程'),
    StringStruct('FileVersion', '$productVersion.0'), StringStruct('InternalName', 'GaoXingCheng'),
    StringStruct('OriginalFilename', 'GaoXingCheng.exe'), StringStruct('ProductName', '搞行程'),
    StringStruct('ProductVersion', '$version+$revision')])]), VarFileInfo([VarStruct('Translation', [2052, 1200])])]
)
"@ | Set-Content -LiteralPath $resource -Encoding utf8

    $pythonPathBefore = $env:PYTHONPATH
    $cacheBefore = $env:PYINSTALLER_CONFIG_DIR
    try {
        if ($DependencyDirectory) {
            $env:PYTHONPATH = (Resolve-Path -LiteralPath $DependencyDirectory).Path
        }
        $env:PYINSTALLER_CONFIG_DIR = Join-Path $build 'pyinstaller-cache'
        Invoke-Checked $Python @('-c', 'import platform, sys; sys.exit(platform.machine().upper() != "AMD64" or sys.maxsize <= 2**32)')
        Invoke-Checked $Python @('-m', 'PyInstaller', '--noconfirm', '--clean', '--onefile', '--windowed',
            '--name', 'GaoXingCheng', '--icon', $icon, '--version-file', $resource,
            '--manifest', (Join-Path $PSScriptRoot 'GaoXingCheng.exe.manifest'),
            '--additional-hooks-dir', (Join-Path $PSScriptRoot 'hooks'),
            '--exclude-module', 'webview.platforms.android', '--exclude-module', 'webview.platforms.cef',
            '--exclude-module', 'webview.platforms.cocoa', '--exclude-module', 'webview.platforms.gtk',
            '--exclude-module', 'webview.platforms.mshtml', '--exclude-module', 'webview.platforms.qt',
            '--copy-metadata', 'tzdata',
            '--add-data', "$app;app", '--add-data', "$appIcon;app",
            '--add-data', "$assets;assets", '--add-data', "$icon;.", '--add-data', "$versionFile;.",
            '--add-data', "$buildFile;.", '--distpath', $payload, '--workpath', (Join-Path $build 'freeze'),
            '--specpath', $build, (Join-Path $PSScriptRoot 'launch.py'))
    } finally {
        $env:PYTHONPATH = $pythonPathBefore
        $env:PYINSTALLER_CONFIG_DIR = $cacheBefore
    }
}

if ($CandidateExecutable) {
    if ($ExecutableOnly) { throw 'CandidateExecutable packages an existing executable.' }
    $candidate = Get-Item -LiteralPath $CandidateExecutable
    if ($candidate.Name -ne 'GaoXingCheng.exe' -or $candidate.VersionInfo.ProductVersion -ne "$version+$revision") {
        throw 'The candidate executable does not match this application and version.'
    }
    $binary = $candidate.FullName
    New-Item -ItemType Directory -Force -Path $build | Out-Null
} else {
    Build-Executable
}
Confirm-EdgeArchive $binary

if ($ExecutableOnly) {
    Write-Output $binary
    return
}

$wix = Join-Path $build 'wix3141'
$expectedHash = '6AC824E1642D6F7277D0ED7EA09411A508F6116BA6FAE0AA5F2C7DAA2FF43D31'
if (!$WixArchive) {
    $WixArchive = Join-Path $build 'wix314-binaries.zip'
    if (!(Test-Path -LiteralPath $WixArchive -PathType Leaf)) {
        $download = "$WixArchive.download"
        Invoke-WebRequest -Uri 'https://github.com/wixtoolset/wix3/releases/download/wix3141rtm/wix314-binaries.zip' -OutFile $download
        if ((Get-FileHash -LiteralPath $download -Algorithm SHA256).Hash -ne $expectedHash) {
            throw 'The WiX 3.14.1 public binary archive failed its SHA-256 check.'
        }
        Move-Item -LiteralPath $download -Destination $WixArchive
    }
}
if ((Get-FileHash -LiteralPath $WixArchive -Algorithm SHA256).Hash -ne $expectedHash) {
    throw 'The WiX 3.14.1 public binary archive failed its SHA-256 check.'
}
Expand-Archive -LiteralPath $WixArchive -DestinationPath $wix -Force
$object = Join-Path $build 'GaoXingCheng.wixobj'
$fileName = "GaoXingCheng-Windows-$version-build$revision-x64.msi"
$setup = Join-Path $output $fileName
$identity = [Text.Encoding]::ASCII.GetBytes("com.gaoseries.GaoXingCheng/windows-x64/$productVersion")
$productId = [Guid]::new([byte[]][Security.Cryptography.SHA256]::HashData($identity)[0..15])
New-Item -ItemType Directory -Force -Path $output | Out-Null
Invoke-Checked (Join-Path $wix 'candle.exe') @('-nologo', '-arch', 'x64', '-out', $object,
    "-dBinary=$binary", "-dIcon=$icon", "-dProductVersion=$productVersion", "-dDisplayVersion=$version+$revision",
    "-dProductCode=$productId", (Join-Path $PSScriptRoot 'GaoXingCheng.wxs'))
Invoke-Checked (Join-Path $wix 'light.exe') @('-nologo', '-cultures:zh-cn', '-ext',
    (Join-Path $wix 'WixUIExtension.dll'), '-spdb', '-out', $setup, $object)
$sha = (Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash.ToLowerInvariant()
"$sha  $fileName" | Set-Content -LiteralPath "$setup.sha256" -Encoding ascii
Write-Output $setup
Write-Output "$setup.sha256"
