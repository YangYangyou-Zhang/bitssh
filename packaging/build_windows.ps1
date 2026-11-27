param([switch]$NoShortcut)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$py = Join-Path $root '.venv\Scripts\python.exe'
$src = Join-Path $root 'desktop\windows'
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$build = Join-Path $root 'build'
$distRoot = $env:BITSSH_DIST_ROOT
if (!$distRoot) { $distRoot = Join-Path (Split-Path -Parent $root) 'bitssh-dist' }
$dist = Join-Path $distRoot 'win'
$version = '1.0.3537.50'
$sdk = Join-Path $build "webview2-sdk-$version"
$pkg = Join-Path $sdk 'sdk.nupkg'
$expected = '5ea526bbd728adda0da4d31219267e96460494a427e4894c4e09d9f320f4b9aa'
foreach ($path in @($py, $csc)) { if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing build tool: $path" } }
foreach ($dir in @($sdk, $dist)) { [void][IO.Directory]::CreateDirectory($dir) }

# The SDK supplies two managed assemblies and the x64 loader, NOT a browser.
if (!(Test-Path -LiteralPath $pkg)) {
    $temp = "$pkg.$([Guid]::NewGuid().ToString('N')).tmp"
    try {
        Invoke-WebRequest -UseBasicParsing -Uri "https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/$version/microsoft.web.webview2.$version.nupkg" -OutFile $temp
        if ((Get-FileHash -LiteralPath $temp).Hash -ne $expected) { throw 'WebView2 SDK checksum mismatch' }
        Move-Item -LiteralPath $temp -Destination $pkg
    } finally { if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp } }
}
if ((Get-FileHash -LiteralPath $pkg).Hash -ne $expected) { throw "Unexpected SDK checksum: $pkg" }

Push-Location (Join-Path $root 'frontend')
try {
    & node 'node_modules\typescript\bin\tsc' --noEmit -p tsconfig.json
    if ($LASTEXITCODE) { throw 'TypeScript build failed' }
    & node 'node_modules\vite\bin\vite.js' build
    if ($LASTEXITCODE) { throw 'Vite build failed' }
} finally { Pop-Location }
$serverOut = Join-Path $build 'webview2-backend-out'
Push-Location $root
try {
    & $py -m PyInstaller --noconfirm --distpath $serverOut --workpath (Join-Path $build 'webview2-work') (Join-Path $PSScriptRoot 'bitssh.spec')
    if ($LASTEXITCODE) { throw 'Backend build failed' }
} finally { Pop-Location }

# Stage beside the destination. Never terminate a user's sessions or wipe the output root.
$stage = Join-Path $dist ('.stage-' + [Guid]::NewGuid().ToString('N'))
$app = Join-Path $stage 'bitssh'
[void][IO.Directory]::CreateDirectory($app)
try {
    Copy-Item -LiteralPath (Join-Path $serverOut 'server') -Destination $app -Recurse
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($pkg)
    try {
        $entries = @{
            'lib/net462/Microsoft.Web.WebView2.Core.dll' = 'Microsoft.Web.WebView2.Core.dll'
            'lib/net462/Microsoft.Web.WebView2.WinForms.dll' = 'Microsoft.Web.WebView2.WinForms.dll'
            'runtimes/win-x64/native/WebView2Loader.dll' = 'WebView2Loader.dll'
            'LICENSE.txt' = 'WebView2-LICENSE.txt'
            'NOTICE.txt' = 'WebView2-NOTICE.txt'
        }
        foreach ($key in $entries.Keys) {
            [IO.Compression.ZipFileExtensions]::ExtractToFile($archive.GetEntry($key), (Join-Path $app $entries[$key]))
        }
    } finally { $archive.Dispose() }
    $refs = @('System.dll','System.Core.dll','System.Drawing.dll','System.Windows.Forms.dll','System.Web.dll','System.Web.Extensions.dll','System.Net.Http.dll', (Join-Path $app 'Microsoft.Web.WebView2.Core.dll'), (Join-Path $app 'Microsoft.Web.WebView2.WinForms.dll')) | ForEach-Object { '/reference:' + $_ }
    $sources = @('Program.cs','Backend.cs','ShellWindow.cs','Transfers.cs') | ForEach-Object { Join-Path $src $_ }
    & $csc /nologo /codepage:65001 /optimize+ /platform:x64 /target:winexe "/out:$app\bitssh.exe" "/win32manifest:$src\bitssh.manifest" "/resource:$src\bridge.js,bitssh.bridge.js" @refs @sources
    if ($LASTEXITCODE) { throw 'Windows WebView2 host build failed' }
    Copy-Item -LiteralPath (Join-Path $src 'bitssh.exe.config') -Destination $app
    & tar.exe -a -c -f (Join-Path $stage 'bitssh-win-x64.zip') -C $stage bitssh
    if ($LASTEXITCODE) { throw 'Distribution ZIP failed' }
    $hash = (Get-FileHash -LiteralPath (Join-Path $stage 'bitssh-win-x64.zip')).Hash.ToLowerInvariant()
    [IO.File]::WriteAllText((Join-Path $stage 'sha256sums.txt'), "$hash  bitssh-win-x64.zip`n", [Text.Encoding]::ASCII)

    $target = Join-Path $dist 'bitssh'
    if (Test-Path -LiteralPath $target) {
        if (!(Test-Path -LiteralPath (Join-Path $target 'bitssh.exe'))) { throw "Not a bitssh build: $target" }
        $known = @('bitssh.exe','bitssh.exe.config','_internal','server','Microsoft.Web.WebView2.Core.dll','Microsoft.Web.WebView2.WinForms.dll','WebView2Loader.dll','WebView2-LICENSE.txt','WebView2-NOTICE.txt')
        foreach ($item in (Get-ChildItem -LiteralPath $target -Force)) { if ($known -notcontains $item.Name) { throw "Unexpected file in build: $($item.FullName)" } }
    }
    $old = Join-Path $stage 'previous'
    [void][IO.Directory]::CreateDirectory($old)
    $names = @('bitssh','bitssh-win-x64.zip','sha256sums.txt')
    $installed = @()
    $keepBackup = $false
    try {
        foreach ($name in $names) {
            $dest = Join-Path $dist $name
            if (Test-Path -LiteralPath $dest) { Move-Item -LiteralPath $dest -Destination $old }
        }
        foreach ($name in $names) { Move-Item -LiteralPath (Join-Path $stage $name) -Destination $dist; $installed += $name }
    } catch {
        $keepBackup = $true
        foreach ($name in $installed) { Move-Item -LiteralPath (Join-Path $dist $name) -Destination $stage }
        foreach ($item in (Get-ChildItem -LiteralPath $old)) { Move-Item -LiteralPath $item.FullName -Destination $dist }
        $keepBackup = $false
        throw
    }
} finally { if (!$keepBackup -and (Test-Path -LiteralPath $stage)) { Remove-Item -LiteralPath $stage -Recurse -Force } }
$exe = Join-Path $dist 'bitssh\bitssh.exe'
if (!$NoShortcut -and !$env:BITSSH_DIST_ROOT) {
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path ([Environment]::GetFolderPath('Desktop')) 'bitssh.lnk'))
    $link.TargetPath = $exe; $link.WorkingDirectory = Split-Path -Parent $exe; $link.IconLocation = "$exe,0"; $link.Save()
}
Write-Host "Windows x64 (system WebView2): $exe"
Write-Host "$hash  bitssh-win-x64.zip"
