Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName PresentationFramework

# Global overlay window list
$global:overlayWindows = @()
$global:selectedMonitors = @()

# Function to display available monitors and get user selection
function Get-MonitorSelection {
    $screens = [System.Windows.Forms.Screen]::AllScreens
    
    Write-Host "`n=== Privacy Overlay - Monitor Selection ===" -ForegroundColor Cyan
    Write-Host "`nAvailable Monitors:" -ForegroundColor Yellow
    
    for ($i = 0; $i -lt $screens.Count; $i++) {
        $screen = $screens[$i]
        $isPrimary = if ($screen.Primary) { " (Primary)" } else { "" }
        $monitorNum = $i + 1
        Write-Host "  [$monitorNum]$isPrimary - $($screen.Bounds.Width)x$($screen.Bounds.Height) at ($($screen.Bounds.X), $($screen.Bounds.Y))"
    }
    
    Write-Host "`nOptions:" -ForegroundColor Yellow
    Write-Host "  - Press ENTER to overlay ALL monitors"
    Write-Host "  - Enter monitor number(s) separated by commas (e.g., '1' or '1,3')"
    Write-Host ""
    
    $input = Read-Host "Your selection"
    
    # If blank, return all monitors
    if ([string]::IsNullOrWhiteSpace($input)) {
        Write-Host "`nSelected: ALL monitors" -ForegroundColor Green
        return @(0..($screens.Count - 1))
    }
    
    # Parse the input
    $selectedIndices = @()
    $inputParts = $input -split ',' | ForEach-Object { $_.Trim() }
    
    foreach ($part in $inputParts) {
        if ($part -match '^\d+$') {
            $monitorNum = [int]$part
            if ($monitorNum -ge 1 -and $monitorNum -le $screens.Count) {
                $selectedIndices += ($monitorNum - 1)
            } else {
                Write-Host "Warning: Monitor $monitorNum is out of range. Skipping..." -ForegroundColor Red
            }
        } else {
            Write-Host "Warning: Invalid input '$part'. Skipping..." -ForegroundColor Red
        }
    }
    
    if ($selectedIndices.Count -eq 0) {
        Write-Host "`nNo valid monitors selected. Defaulting to ALL monitors." -ForegroundColor Yellow
        return @(0..($screens.Count - 1))
    }
    
    $monitorList = ($selectedIndices | ForEach-Object { $_ + 1 }) -join ', '
    Write-Host "`nSelected: Monitor(s) $monitorList" -ForegroundColor Green
    
    return $selectedIndices
}

# Create black overlays on selected screens
function Show-BlackOverlay {
    Write-Host "[DEBUG] Show-BlackOverlay called. Selected monitors: $($global:selectedMonitors -join ',')" -ForegroundColor Magenta
    
    Add-Type -AssemblyName PresentationFramework
    Add-Type -AssemblyName System.Windows.Forms

    $screens = [System.Windows.Forms.Screen]::AllScreens
    Write-Host "[DEBUG] Total screens found: $($screens.Count)" -ForegroundColor Magenta

    for ($i = 0; $i -lt $screens.Count; $i++) {
        # Check if this monitor should be overlaid
        $shouldOverlay = $false
        foreach ($idx in $global:selectedMonitors) {
            if ($i -eq $idx) {
                $shouldOverlay = $true
                break
            }
        }
        
        if (-not $shouldOverlay) {
            Write-Host "[DEBUG] Skipping monitor $i" -ForegroundColor DarkGray
            continue
        }
        
        Write-Host "[DEBUG] Creating overlay for monitor $i" -ForegroundColor Magenta
        $screen = $screens[$i]
        
        [xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        WindowStyle="None" ResizeMode="NoResize" Topmost="True" ShowInTaskbar="False"
        Background="Black" AllowsTransparency="False"
        WindowStartupLocation="Manual">
</Window>
"@

        $reader = New-Object System.Xml.XmlNodeReader $xaml
        $window = [Windows.Markup.XamlReader]::Load($reader)

        # Size & position on this monitor
        $window.Left   = $screen.Bounds.X
        $window.Top    = $screen.Bounds.Y
        $window.Width  = $screen.Bounds.Width
        $window.Height = $screen.Bounds.Height

        Write-Host "[DEBUG] Window created at ($($window.Left), $($window.Top)) size $($window.Width)x$($window.Height)" -ForegroundColor Magenta

        # Show it non-blocking
        $window.Show()
        $global:overlayWindows += $window
        Write-Host "[DEBUG] Window shown, total windows: $($global:overlayWindows.Count)" -ForegroundColor Magenta
    }
}

# Close all overlay windows
function Close-BlackOverlay {
    Write-Host "[DEBUG] Close-BlackOverlay called. Windows to close: $($global:overlayWindows.Count)" -ForegroundColor Magenta
    foreach ($window in $global:overlayWindows) {
        try {
            $window.Close()
        } catch {
            Write-Host "[DEBUG] Error closing window: $_" -ForegroundColor Red
        }
    }
    $global:overlayWindows = @()
}

# Get user's monitor selection
$global:selectedMonitors = Get-MonitorSelection

# Define control file path
$ctrlFile = "$env:TEMP\overlay_toggle.txt"

Write-Host "`nPress 'Alt+A' key to toggle the overlay on/off." -ForegroundColor Cyan
Write-Host "Script is now running. Press Ctrl+C to exit.`n" -ForegroundColor Cyan

# Get the current PowerShell process ID to pass to the job
$consolePid = $PID

# Background Scroll Lock monitor logic
$job = Start-Job -ArgumentList $consolePid {
    param($parentPid)
    # Write to a debug log file
    $debugLog = "$env:TEMP\overlay_debug.log"
    "Job started at $(Get-Date)" | Out-File $debugLog
    
    Add-Type -AssemblyName System.Windows.Forms
    
    # Define the keyboard type differently for the job context
    $code = @"
using System;
using System.Runtime.InteropServices;

namespace KeyMonitor {
    public class Keyboard {
        [DllImport("user32.dll")]
        public static extern short GetAsyncKeyState(int vKey);
        
        [DllImport("user32.dll")]
        public static extern IntPtr GetForegroundWindow();
        
        [DllImport("user32.dll")]
        public static extern int GetWindowThreadProcessId(IntPtr hWnd, out int lpdwProcessId);
    }
}
"@
    
    try {
        Add-Type -TypeDefinition $code -Language CSharp
        "Add-Type successful" | Out-File $debugLog -Append
    } catch {
        "Add-Type failed: $_" | Out-File $debugLog -Append
    }

    $aKey = 0x41  # 'A' key
    $altKey = 0x12  # Alt key (VK_MENU)
    $ctrlFile = "$env:TEMP\overlay_toggle.txt"
    $overlayActive = $false

    "Starting key monitoring loop with Parent PID: $parentPid" | Out-File $debugLog -Append

    while ($true) {
        Start-Sleep -Milliseconds 50  # Reduced from 100ms for faster response
        try {
            # Check if both Alt and A are pressed
            $altState = [KeyMonitor.Keyboard]::GetAsyncKeyState($altKey)
            $keyState = [KeyMonitor.Keyboard]::GetAsyncKeyState($aKey)
            
            if (($altState -band 0x8000) -and ($keyState -band 0x8000)) {
                "Alt+A pressed! Current state: $overlayActive" | Out-File $debugLog -Append
                
                # Check if we need to verify window focus
                $shouldToggle = $true
                if (-not $overlayActive) {
                    # Only check focus when turning overlay ON
                    $foregroundWindow = [KeyMonitor.Keyboard]::GetForegroundWindow()
                    $foregroundPid = 0
                    [KeyMonitor.Keyboard]::GetWindowThreadProcessId($foregroundWindow, [ref]$foregroundPid) | Out-Null
                    
                    "Foreground PID: $foregroundPid, Parent PID: $parentPid" | Out-File $debugLog -Append
                    
                    if ($foregroundPid -ne $parentPid) {
                        "Not focused on console, ignoring key press" | Out-File $debugLog -Append
                        $shouldToggle = $false
                    }
                }
                
                if ($shouldToggle) {
                    Start-Sleep -Milliseconds 150  # Reduced from 300ms
                    if ($overlayActive) {
                        Set-Content -Path $ctrlFile -Value "close"
                        "Wrote 'close' to file" | Out-File $debugLog -Append
                        $overlayActive = $false
                    } else {
                        Set-Content -Path $ctrlFile -Value "show"
                        "Wrote 'show' to file" | Out-File $debugLog -Append
                        $overlayActive = $true
                    }
                }
                
                # Wait for key release
                while ([KeyMonitor.Keyboard]::GetAsyncKeyState($aKey) -band 0x8000) {
                    Start-Sleep -Milliseconds 20  # Reduced from 50ms
                }
                "Key released" | Out-File $debugLog -Append
            }
        } catch {
            "Error in loop: $_" | Out-File $debugLog -Append
        }
    }
}

# Check if job started
Start-Sleep -Seconds 1
Write-Host "[DEBUG] Background job status: $($job.State)" -ForegroundColor Magenta
if ($job.State -eq 'Failed') {
    Write-Host "[DEBUG] Job failed! Errors:" -ForegroundColor Red
    Receive-Job -Job $job 2>&1 | ForEach-Object { Write-Host $_ -ForegroundColor Red }
}

Write-Host "[DEBUG] Testing overlay manually - creating test file..." -ForegroundColor Yellow
Set-Content -Path $ctrlFile -Value "show"
Start-Sleep -Milliseconds 500

# Main loop: Watch toggle file
Write-Host "[DEBUG] Watching for toggle file: $ctrlFile" -ForegroundColor Magenta

$overlayCurrentlyShown = $false

while ($true) {
    Start-Sleep -Milliseconds 50  # Reduced from 200ms for faster response
    if (Test-Path $ctrlFile) {
        $cmd = Get-Content $ctrlFile -ErrorAction SilentlyContinue
        Write-Host "[DEBUG] Toggle file found with command: $cmd" -ForegroundColor Magenta
        Remove-Item $ctrlFile -Force -ErrorAction SilentlyContinue

        switch ($cmd) {
            'show'  { 
                if (-not $overlayCurrentlyShown) {
                    Show-BlackOverlay
                    $overlayCurrentlyShown = $true
                }
            }
            'close' { 
                if ($overlayCurrentlyShown) {
                    Close-BlackOverlay
                    $overlayCurrentlyShown = $false
                }
            }
        }
    }
}