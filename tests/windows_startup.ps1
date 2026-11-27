param([Parameter(Mandatory=$true)][string]$Bundle)
# Exercise the actual packaged host with a new profile, no keyring and no network sessions.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$root = Split-Path -Parent $PSScriptRoot
$Bundle = (Resolve-Path -LiteralPath $Bundle).ProviderPath
$temp = Join-Path (Join-Path $root '.test') ('wv2-startup-' + [Guid]::NewGuid().ToString('N'))
$start = New-Object Diagnostics.ProcessStartInfo
$start.FileName = Join-Path $Bundle 'bitssh.exe'
$start.WorkingDirectory = $temp
$start.UseShellExecute = $false
$start.EnvironmentVariables['BITSSH_CONFIG_DIR'] = $temp
$start.EnvironmentVariables.Remove('BITSSH_WEB_ROOT') # Exercise the bundled frontend, not a dev override.
$start.EnvironmentVariables['PYTHON_KEYRING_BACKEND'] = 'keyring.backends.null.Keyring'
$start.EnvironmentVariables['TEMP'] = $temp
$start.EnvironmentVariables['TMP'] = $temp
$start.EnvironmentVariables['WEBVIEW2_USER_DATA_FOLDER'] = Join-Path $temp 'webview2'
$start.EnvironmentVariables['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] = '--force-renderer-accessibility'
$proc = $null
$backend = $null
$subtree = [System.Windows.Automation.TreeScope]::Descendants
$UI = [System.Windows.Automation.AutomationElement]
$button = New-Object System.Windows.Automation.PropertyCondition $UI::ControlTypeProperty, ([System.Windows.Automation.ControlType]::Button)
$documents = New-Object System.Windows.Automation.PropertyCondition $UI::ControlTypeProperty, ([System.Windows.Automation.ControlType]::Document)
$knownHosts = -join [char[]]@(0x5df2,0x77e5,0x4e3b,0x673a)

function Get-BilingualControl($type, $english, $chinese) {
    $en = [System.Windows.Automation.PropertyCondition]::new($UI::NameProperty, $english)
    $zh = [System.Windows.Automation.PropertyCondition]::new($UI::NameProperty, $chinese)
    $names = [System.Windows.Automation.OrCondition]::new($en, $zh)
    return [System.Windows.Automation.AndCondition]::new($type, $names)
}
# Keep the script ASCII for Windows PowerShell 5.1, including on non-Chinese Windows.
$sessionsZh = -join [char[]]@(0x4f1a,0x8bdd)
$newZh = -join [char[]]@(0x65b0,0x5efa)
$edit = [System.Windows.Automation.PropertyCondition]::new($UI::ControlTypeProperty, [System.Windows.Automation.ControlType]::Edit)
$toggleCondition = Get-BilingualControl $button 'Sessions' $sessionsZh
$searchCondition = Get-BilingualControl $edit 'Sessions' $sessionsZh
$newCondition = Get-BilingualControl $button '+ New' ("+ " + $newZh)

function Get-VisibleControl($document, $condition) {
    foreach ($element in $document.FindAll($subtree, $condition)) {
        $bounds = $element.Current.BoundingRectangle
        if (!$element.Current.IsOffscreen -and $bounds.Width -gt 0 -and $bounds.Height -gt 0) { return $element }
    }
}

function Wait-Sidebar([bool]$expanded, [string]$expectedFilter) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $last = 'no document'
    do {
        if ($proc.HasExited) { throw "Host exited while waiting for sidebar (expanded=$expanded)" }
        try {
            # Reacquire controls after every React transition; never treat a stale tree as collapsed.
            $document = $window.FindFirst($subtree, $documents)
            if ($document) {
                $toggle = Get-VisibleControl $document $toggleCondition
                $search = Get-VisibleControl $document $searchCondition
                $new = Get-VisibleControl $document $newCondition
                $visible = ($null -ne $search) -or ($null -ne $new)
                $value = $null
                if ($search) { [void]$search.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$value) }
                $matchesFilter = !$expectedFilter -or ($value -and $value.Current.Value -ceq $expectedFilter)
                # aria-expanded may map to a UIA pattern. Never use it as a substitute for visibility.
                $expand = $null
                $state = 'unreported'
                if ($toggle -and $toggle.TryGetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern, [ref]$expand)) {
                    $state = [string]$expand.Current.ExpandCollapseState
                }
                $stateOK = ($state -notin 'Expanded','Collapsed') -or (($state -eq 'Expanded') -eq $expanded)
                $last = "toggle=$([bool]$toggle), state=$state, search=$([bool]$search), new=$([bool]$new), filterOK=$matchesFilter"
                if ($toggle -and $toggle.Current.IsEnabled -and $visible -eq $expanded -and $matchesFilter -and $stateOK) {
                    $id = $toggle.Current.AutomationId
                    if ($id -and $id -ne 'session-sidebar-toggle') { throw "Unexpected Sessions button ID: $id" }
                    return [pscustomobject]@{ Toggle = $toggle; Value = $value; Expand = $expand }
                }
            }
        } catch [System.Windows.Automation.ElementNotAvailableException] { $last = 'stale UIA tree' }
        Start-Sleep -Milliseconds 150
    } while ($clock.Elapsed.TotalSeconds -lt 8)
    throw "Sidebar did not reach expanded=$expanded within 8 seconds ($last)"
}

function Invoke-SidebarToggle($sidebar, [bool]$expand) {
    $invoke = $null
    if ($sidebar.Toggle.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$invoke)) {
        $invoke.Invoke()
    } elseif ($sidebar.Expand) {
        # Some WebView2 providers expose only ExpandCollapse on an aria-expanded button.
        if ($expand) { $sidebar.Expand.Expand() } else { $sidebar.Expand.Collapse() }
    } else { throw 'Sessions button exposes neither Invoke nor ExpandCollapse' }
}

function Assert-SessionSidebar {
    $open = Wait-Sidebar $true
    $filter = ''
    if ($open.Value -and !$open.Value.Current.IsReadOnly) {
        $filter = 'bitssh-smoke-filter'
        $open.Value.SetValue($filter)
        $open = Wait-Sidebar $true $filter
    }
    Invoke-SidebarToggle $open $false
    $closed = Wait-Sidebar $false
    Invoke-SidebarToggle $closed $true
    $null = Wait-Sidebar $true $filter
    if ($filter) { Write-Output 'PASS: sidebar search retained its value' }
    Write-Output 'PASS: Sessions toolbar button, sidebar visible -> hidden -> visible'
}

function Import-WindowProbe {
    if ('BitsshSmoke.WindowProbe' -as [type]) { return }
    # PS 5.1 Add-Type uses CodeDOM temporary files. Keep even these inside this run's .test dir.
    $oldTemp, $oldTmp = $env:TEMP, $env:TMP
    try {
        $env:TEMP = $env:TMP = $temp
        Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

namespace BitsshSmoke {
    public static class WindowProbe {
        [StructLayout(LayoutKind.Sequential)]
        public struct Rect { public int Left, Top, Right, Bottom; }
        [StructLayout(LayoutKind.Sequential)]
        private struct MonitorInfo { public int Size; public Rect Monitor, Work; public uint Flags; }
        public struct Snapshot { public Rect Window, Work; public uint Dpi; }

        [DllImport("user32.dll", SetLastError=true)] private static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
        [DllImport("user32.dll")] private static extern IntPtr GetWindowDpiAwarenessContext(IntPtr hwnd);
        [DllImport("user32.dll")] private static extern bool AreDpiAwarenessContextsEqual(IntPtr first, IntPtr second);
        [DllImport("user32.dll")] private static extern uint GetDpiForWindow(IntPtr hwnd);
        [DllImport("user32.dll", SetLastError=true)] private static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
        [DllImport("user32.dll")] private static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint flags);
        [DllImport("user32.dll", CharSet=CharSet.Unicode, SetLastError=true)] private static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo info);

        public static Snapshot Measure(IntPtr hwnd) {
            // One synchronous thread, physical pixels for both rectangles (including negative origins).
            var pmv2 = new IntPtr(-4); // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2
            var previous = SetThreadDpiAwarenessContext(pmv2);
            if (previous == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error(), "Cannot set probe thread to PerMonitorV2");
            try {
                if (!AreDpiAwarenessContextsEqual(GetWindowDpiAwarenessContext(hwnd), pmv2))
                    throw new InvalidOperationException("The packaged main window is not PerMonitorV2");
                var s = new Snapshot();
                if (!GetWindowRect(hwnd, out s.Window)) throw new Win32Exception(Marshal.GetLastWin32Error(), "GetWindowRect failed");
                var monitor = MonitorFromWindow(hwnd, 2); // MONITOR_DEFAULTTONEAREST
                var info = new MonitorInfo { Size = Marshal.SizeOf(typeof(MonitorInfo)) };
                if (monitor == IntPtr.Zero || !GetMonitorInfo(monitor, ref info))
                    throw new InvalidOperationException("Cannot read the working area of the window's monitor");
                s.Work = info.Work;
                s.Dpi = GetDpiForWindow(hwnd);
                if (s.Dpi == 0) throw new InvalidOperationException("Cannot read the main window DPI");
                return s;
            } finally {
                if (SetThreadDpiAwarenessContext(previous) == IntPtr.Zero)
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "Cannot restore probe thread DPI context");
            }
        }
    }
}
'@
    } finally { $env:TEMP = $oldTemp; $env:TMP = $oldTmp }
}

function Assert-InitialBounds($sample) {
    $r, $a = $sample.Window, $sample.Work
    $w, $h = ($r.Right - $r.Left), ($r.Bottom - $r.Top)
    $aw, $ah = ($a.Right - $a.Left), ($a.Bottom - $a.Top)
    # Outer frame, not client area: ideal 1280 x 800 DIP, uniformly clamped to 90% of work area.
    $scale = [Math]::Min($sample.Dpi / 96.0, 0.9 * [Math]::Min($aw / 1280.0, $ah / 800.0))
    $expectedW, $expectedH = [Math]::Round(1280 * $scale), [Math]::Round(800 * $scale)
    $dx = ($r.Left - $a.Left) + ($w - $aw) / 2.0
    $dy = ($r.Top - $a.Top) + ($h - $ah) / 2.0
    $details = "bounds=($($r.Left),$($r.Top)) ${w}x${h}, work=($($a.Left),$($a.Top)) ${aw}x${ah}, dpi=$($sample.Dpi), expected=${expectedW}x${expectedH}, center offset=($dx,$dy) px"
    if ($w -le 0 -or $h -le 0 -or $r.Left -lt $a.Left -or $r.Top -lt $a.Top -or $r.Right -gt $a.Right -or $r.Bottom -gt $a.Bottom) {
        throw "Initial frame not contained in working area: $details"
    }
    if ([Math]::Abs($dx) -gt 2 -or [Math]::Abs($dy) -gt 2 -or [Math]::Abs($w - $expectedW) -gt 2 -or [Math]::Abs($h - $expectedH) -gt 2) {
        throw "Initial frame not centered or not sized as expected: $details"
    }
    Write-Output "PASS: centered, fitted PerMonitorV2 main window: $details"
}

[void][IO.Directory]::CreateDirectory($temp)
try {
    Import-WindowProbe
    $deadline = [Diagnostics.Stopwatch]::StartNew()
    $proc = [Diagnostics.Process]::Start($start)
    $ok = $false
    $sampledHwnd = [IntPtr]::Zero
    while (!$proc.HasExited -and $deadline.Elapsed.TotalSeconds -lt 40) {
        $proc.Refresh()
        $hwnd = $proc.MainWindowHandle
        if ($hwnd -ne 0) {
            if ($hwnd -ne $sampledHwnd) {
                # Capture the first visible frame; only accept it if THIS HWND hosts the toolbar.
                $initial = [BitsshSmoke.WindowProbe]::Measure($hwnd)
                $sampledHwnd = $hwnd
            }
            try {
                $window = $UI::FromHandle($hwnd)
                $doc = $window.FindFirst($subtree,$documents)
                if ($doc) {
                    $buttons = $doc.FindAll($subtree,$button)
                    $names = @($buttons | ForEach-Object { $_.Current.Name })
                    if (($names -contains 'SFTP') -and (($names -contains 'Known hosts') -or ($names -contains $knownHosts))) { $ok=$true; break }
                }
            } catch [System.Windows.Automation.ElementNotAvailableException] { <# WebView2 tree is being replaced. #> }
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
    Assert-InitialBounds $initial
    Assert-SessionSidebar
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
