param([Parameter(Mandatory=$true)][string]$Bundle)
# Exercise the actual packaged host with a new profile, no keyring and no network sessions.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$root = Split-Path -Parent $PSScriptRoot
$temp = Join-Path (Join-Path $root '.test') ('wv2-startup-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($temp)
$start = New-Object Diagnostics.ProcessStartInfo
$start.FileName = Join-Path $Bundle 'bitssh.exe'
$start.WorkingDirectory = $Bundle
$start.UseShellExecute = $false
$start.EnvironmentVariables['BITSSH_CONFIG_DIR'] = $temp
$start.EnvironmentVariables['PYTHON_KEYRING_BACKEND'] = 'keyring.backends.null.Keyring'
$start.EnvironmentVariables['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] = '--force-renderer-accessibility'
$proc = $null
$backend = $null
$subtree = [System.Windows.Automation.TreeScope]::Descendants
$UI = [System.Windows.Automation.AutomationElement]
$button = New-Object System.Windows.Automation.PropertyCondition $UI::ControlTypeProperty, ([System.Windows.Automation.ControlType]::Button)
$documents = New-Object System.Windows.Automation.PropertyCondition $UI::ControlTypeProperty, ([System.Windows.Automation.ControlType]::Document)
$knownHosts = -join [char[]]@(0x5df2,0x77e5,0x4e3b,0x673a)
$deadline = [Diagnostics.Stopwatch]::StartNew()
try {
    $proc = [Diagnostics.Process]::Start($start)
    $ok = $false
    while (!$proc.HasExited -and $deadline.Elapsed.TotalSeconds -lt 40) {
        $proc.Refresh()
        if ($proc.MainWindowHandle -ne 0) {
            $window = $UI::FromHandle($proc.MainWindowHandle)
            $doc = $window.FindFirst($subtree,$documents)
            if ($doc) {
                $buttons = $doc.FindAll($subtree,$button)
                $names = @($buttons | ForEach-Object { $_.Current.Name })
                if (($names -contains 'SFTP') -and (($names -contains 'Known hosts') -or ($names -contains $knownHosts))) { $ok=$true; break }
            }
        }
        Start-Sleep -Milliseconds 200
    }
    if (!$ok) { throw 'WebView2 did not expose the React session toolbar within 40 seconds' }
    $child = Get-CimInstance Win32_Process -Filter "ParentProcessId=$($proc.Id) AND Name='bitssh-server.exe'"
    if (!$child) { throw 'No backend under this host' }
    $backend = [Diagnostics.Process]::GetProcessById($child.ProcessId)
    $edge = Get-CimInstance Win32_Process -Filter "ParentProcessId=$($proc.Id) AND Name='msedgewebview2.exe'"
    if (!$edge) { throw 'No system WebView2 renderer process under this host' }
    Write-Output 'PASS: actual packaged host, system WebView2, React toolbar, independent backend'
    if (!$proc.CloseMainWindow() -or !$proc.WaitForExit(12000) -or $proc.ExitCode -ne 0) { throw 'The window did not close cleanly' }
    if (!$backend.WaitForExit(5000)) { throw 'The backend remained after closing the window' }
    Write-Output 'PASS: normal window close exited host and backend'
} finally {
    if ($proc -and !$proc.HasExited) { $proc.Kill(); [void]$proc.WaitForExit(5000) }
    if ($backend -and !$backend.HasExited) { [void]$backend.WaitForExit(5000) }
    # The system browser releases its per-test profile asynchronously on exit.
    for ($i=0; $i -lt 15 -and (Test-Path -LiteralPath $temp); $i++) {
        try { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction Stop } catch { Start-Sleep -Milliseconds 200 }
    }
    if (Test-Path -LiteralPath $temp) { Write-Warning "Browser profile still locked: $temp" }
}
