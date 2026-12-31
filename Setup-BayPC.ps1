<#
  Golf bay PC setup. Run on a freshly reset PC, signed in to the bay's own
  administrator account. Accounts and PINs are set up by hand before this.

  Preview (default):  shows what would change. Changes nothing.
  Real run:           -Apply
  After TPS sign-in:  -Finish -Apply   (iO port, Virtual Golf graphics; no installs, no restart)

  Runs on the Windows PowerShell 5.1 that ships with Windows. Keep this file ASCII only.
  No passwords or PINs belong in this file.
#>
[CmdletBinding()]
param(
    [switch]$Apply,
    [switch]$Finish,
    [string]$BayName,
    [int]$ScreenOffMinutes = 20,
    # Windows will not restart itself for updates between these hours (max 18 hour window).
    [ValidateRange(0, 23)][int]$OpenHour = 8,
    [ValidateRange(0, 23)][int]$CloseHour = 2,
    # Skip the check that stops this running on a PC already in use.
    [switch]$AllowOldPC,
    # Used only by the scheduled task that finishes Windows updates after a restart.
    [switch]$UpdatePhase
)

$ErrorActionPreference = 'Stop'
$Root         = Join-Path $env:ProgramFiles 'Bay-PC-Setup'   # admin-only folder: a SYSTEM task runs from here
$StateFile    = Join-Path $Root 'state.json'
$ReportFile   = Join-Path $Root 'report.txt'
$TaskName     = 'Bay PC Setup - Windows Updates'
$PublicDesk   = Join-Path $env:PUBLIC 'Desktop'
$BusyNote     = Join-Path $PublicDesk 'BAY SETUP - NOT FINISHED, DO NOT USE.txt'
$DoneNote     = Join-Path $PublicDesk 'BAY SETUP - FINISHED, READ ME.txt'
$TpsDir       = Join-Path $env:ProgramFiles 'TrackMan Performance Studio'
if (-not (Test-Path -LiteralPath $TpsDir) -and (Test-Path -LiteralPath "${env:ProgramFiles(x86)}\TrackMan Performance Studio")) {
    $TpsDir   = "${env:ProgramFiles(x86)}\TrackMan Performance Studio"
}
$TpsExe       = Join-Path $TpsDir 'TrackMan Performance Studio.exe'
$TpsShellExe  = Join-Path $TpsDir 'Modules\TrackMan.Gui.Shell.exe'
$MaxRounds    = 5
$MaxHours     = 8

$script:Problems = 0

# ---------------------------------------------------------------- helpers

function Write-Result([string]$Status, [string]$Text) {
    $line = '{0,-9} {1}' -f $Status, $Text
    $colour = switch ($Status) { 'DONE' { 'Green' } 'WOULD' { 'Cyan' } 'FAILED' { 'Red' } 'CHECK' { 'Yellow' } default { 'Gray' } }
    Write-Host $line -ForegroundColor $colour
    if ($Status -eq 'FAILED') { $script:Problems++ }
    if ($Apply -or $UpdatePhase) { Add-Content -Path $ReportFile -Value $line }
}

# Every change goes through here, so preview mode cannot change anything
# and one failed step never stops the rest.
# $StepAlready returns true when there is nothing to do, so running twice is harmless.
# The odd variable names matter: the blocks can see this function's variables, so
# a plain $Name here would hide a $name used by the calling code.
function Invoke-Step([string]$StepText, [scriptblock]$StepChange, [scriptblock]$StepAlready) {
    if ($StepAlready) {
        $stepDone = $false
        try { $stepDone = [bool](& $StepAlready) } catch { $stepDone = $false }
        if ($stepDone) { Write-Result 'SKIP' "$StepText (already done)"; return }
    }
    if (-not $Apply) { Write-Result 'WOULD' $StepText; return }
    try { & $StepChange | Out-Null; Write-Result 'DONE' $StepText }
    catch { Write-Result 'FAILED' "$StepText -- $($_.Exception.Message)" }
}

function Invoke-Native([string]$Exe, [string[]]$Arguments, [int[]]$OkCodes = @(0)) {
    & $Exe @Arguments 2>&1 | Out-Null
    if ($OkCodes -notcontains $LASTEXITCODE) { throw "$Exe returned code $LASTEXITCODE" }
}

function Set-RegValue([string]$Path, [string]$Name, $Value, [string]$Type) {
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force | Out-Null }
    New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
}

function Get-RegValue([string]$Path, [string]$Name) {
    $key = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
    if ($key) { $key.GetValue($Name) }
}

# Plugged-in value of a power setting. Reads the hex numbers, so it works in any language.
function Get-PowerValue([string]$Group, [string]$Setting) {
    $hex = [regex]::Matches(((& powercfg.exe /q SCHEME_CURRENT $Group $Setting) -join "`n"), '0x[0-9a-fA-F]{8}')
    if ($hex.Count -ge 2) { [Convert]::ToInt64($hex[$hex.Count - 2].Value, 16) }
}

# Looks in Windows' own list of installed programs, wherever they were installed.
function Get-InstalledApp([string]$Pattern) {
    foreach ($root in 'HKLM:\SOFTWARE', 'HKLM:\SOFTWARE\WOW6432Node', 'HKCU:\SOFTWARE') {
        foreach ($key in @(Get-ChildItem "$root\Microsoft\Windows\CurrentVersion\Uninstall" -ErrorAction SilentlyContinue)) {
            $name = $key.GetValue('DisplayName')
            if ($name -match $Pattern) { return [pscustomobject]@{ Name = $name; Version = $key.GetValue('DisplayVersion') } }
        }
    }
}

# True if something already opens TPS at sign-in, so it never opens twice.
function Test-TpsAutoStart {
    $run = 'Software\Microsoft\Windows\CurrentVersion\Run'
    foreach ($path in "HKCU:\$run", "HKLM:\$run", 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run') {
        $key = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
        if ($key) { foreach ($n in $key.GetValueNames()) { if ("$($key.GetValue($n))" -match 'TrackMan Performance Studio\.exe') { return $true } } }
    }
    $wsh = New-Object -ComObject WScript.Shell
    foreach ($dir in [Environment]::GetFolderPath('Startup'), [Environment]::GetFolderPath('CommonStartup')) {
        foreach ($lnk in @(Get-ChildItem -LiteralPath $dir -Filter '*.lnk' -ErrorAction SilentlyContinue)) {
            if ($wsh.CreateShortcut($lnk.FullName).TargetPath -match 'TrackMan Performance Studio\.exe$') { return $true }
        }
    }
    return $false
}

function Test-BayName([string]$Name) {
    return ($Name -match '^[A-Za-z0-9]([A-Za-z0-9-]{0,13}[A-Za-z0-9])?$') -and ($Name -notmatch '^\d+$')
}

function Test-Admin {
    $me = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    return $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Newest installer in Downloads, or next to this script in "installers".
function Find-Installer([string]$Pattern) {
    $places = @((Join-Path $PSScriptRoot 'installers'), (Join-Path $env:USERPROFILE 'Downloads')) | Where-Object { Test-Path $_ }
    if (-not $places) { return $null }
    Get-ChildItem -Path $places -File |
        Where-Object { $_.Extension -in '.exe', '.msi' -and $_.Name -match $Pattern } |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
}

# Refuse to run an installer unless Windows says the maker's signature is valid.
function Test-Signer([string]$Path, [string]$Maker) {
    $sig = Get-AuthenticodeSignature -LiteralPath $Path
    return ($sig.Status -eq 'Valid') -and ($sig.SignerCertificate.Subject -match $Maker)
}

# ---------------------------------------------------------------- TrackMan guide settings (used by setup and by finish)

# The three tick boxes on a network adapter's Power Management tab in Device Manager.
function Get-DevicePower([string]$Class, [string]$DeviceId) {
    if (-not (Test-Admin)) { throw 'needs administrator rights to read' }
    @(Get-CimInstance -Namespace root/wmi -ClassName $Class -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceName.StartsWith($DeviceId, [StringComparison]::OrdinalIgnoreCase) })
}

function Set-NetworkPower {
    $boxes = @(
        @{ Class = 'MSNdis_DeviceWakeOnMagicPacketOnly'; Prop = 'EnableWakeOnMagicPacketOnly'; Text = 'untick "Only allow a magic packet to wake the computer"' },
        @{ Class = 'MSPower_DeviceWakeEnable';           Prop = 'Enable';                      Text = 'untick "Allow this device to wake the computer"' },
        @{ Class = 'MSPower_DeviceEnable';               Prop = 'Enable';                      Text = 'untick "Allow the computer to turn off this device"' }
    )
    foreach ($nic in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object Status -ne 'Not Present')) {
        foreach ($box in $boxes) {
            Invoke-Step "$($nic.Name): $($box.Text)" {
                foreach ($row in Get-DevicePower $box.Class $nic.PnPDeviceID) { Set-CimInstance -InputObject $row -Property @{ $box.Prop = $false } }
                if (Get-DevicePower $box.Class $nic.PnPDeviceID | Where-Object $box.Prop) { throw 'Windows did not keep the change' }
            } { -not (Get-DevicePower $box.Class $nic.PnPDeviceID | Where-Object $box.Prop) }
        }
        if ($nic.MediaType -ne '802.3') { continue }
        if ($nic.InterfaceDescription -match 'USB') { Write-Result 'CHECK' "$($nic.Name) is a USB network adapter. Do not use it for the iO." }
        $props = @(Get-NetAdapterAdvancedProperty -Name $nic.Name -ErrorAction SilentlyContinue |
            Where-Object { $_.RegistryKeyword -in '*EEE', 'AdvancedEEE', 'EnableGreenEthernet', 'PowerSavingMode' })
        foreach ($prop in $props) {
            Invoke-Step "$($nic.Name): $($prop.DisplayName) off" {
                Set-NetAdapterAdvancedProperty -Name $nic.Name -RegistryKeyword $prop.RegistryKeyword -RegistryValue 0 -NoRestart
            } { "$($prop.RegistryValue)" -eq '0' }
        }
    }
}

# File & Network Sharing, as in the TrackMan Ethernet guide, but on the main connection only.
# Windows' own password requirement is left on, and no folders are shared.
function Get-MainNetwork {
    $wired = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue).Name
    Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object { $_.IPv4Connectivity -eq 'Internet' -and $_.InterfaceAlias -in $wired }
}
function Get-SharingRules {
    # Network Discovery, File and Printer Sharing (these codes work in any language)
    Get-NetFirewallRule -Group '@FirewallAPI.dll,-32752', '@FirewallAPI.dll,-28502' | Where-Object { "$($_.Profile)" -match 'Private' }
}
function Set-Sharing {
    $main = @(Get-MainNetwork)
    if (-not $main) { Write-Result 'CHECK' 'File & Network Sharing skipped: no internet connection found.'; return }
    Invoke-Step "File & Network Sharing on for $($main.InterfaceAlias -join ', ') (set as a private network)" {
        $main | Where-Object NetworkCategory -eq 'Public' | Set-NetConnectionProfile -NetworkCategory Private
        Get-SharingRules | Set-NetFirewallRule -Enabled True -Profile Private   # never on public networks
        if (Get-SharingRules | Where-Object { "$($_.Enabled)" -ne 'True' }) { throw 'Windows did not keep the change' }
    } {
        -not ($main | Where-Object NetworkCategory -eq 'Public') -and
        -not (Get-SharingRules | Where-Object { "$($_.Enabled)" -ne 'True' -or "$($_.Profile)" -match 'Public' })
    }
}

# Nvidia's own settings interface (the one Nvidia Control Panel uses). Values:
#   power management: Normal, and low latency mode: Ultra (three linked values).
$NvWanted = [ordered]@{ '1057EB71' = 0; '007BA09E' = 1; '0005F543' = 2; '10835000' = 1 }
$NvSource = @'
using System;
using System.Runtime.InteropServices;
public static class BayNv {
    const int Size = 12320, IdAt = 4100, ValueAt = 8220;
    [DllImport("nvapi64.dll", EntryPoint = "nvapi_QueryInterface", CallingConvention = CallingConvention.Cdecl)] static extern IntPtr Query(uint id);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Fn0();
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int FnOut(out IntPtr a);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Fn1(IntPtr a);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int FnProfile(IntPtr s, out IntPtr p);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int FnGet(IntPtr s, IntPtr p, uint id, IntPtr v, ref uint x);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int FnSet(IntPtr s, IntPtr p, IntPtr v, uint x, uint y);
    static T Fn<T>(uint id) {
        IntPtr p = Query(id);
        if (p == IntPtr.Zero) throw new Exception("this Nvidia driver does not offer that setting");
        return (T)(object)Marshal.GetDelegateForFunctionPointer(p, typeof(T));
    }
    static void Ok(int code, string what) { if (code != 0) throw new Exception("Nvidia " + what + " returned " + code); }
    static void Clear(IntPtr b) { Marshal.Copy(new byte[Size], 0, b, Size); Marshal.WriteInt32(b, 0, 0x10000 | Size); }
    // values == null: read only. save == false: change in memory only, then forget.
    public static int[] Run(uint[] ids, int[] values, bool save) {
        IntPtr s, p, b = Marshal.AllocHGlobal(Size);
        int[] now = new int[ids.Length];
        try {
            Ok(Fn<Fn0>(0x0150E828)(), "start");
            Ok(Fn<FnOut>(0x0694D52E)(out s), "session");
            try {
                Ok(Fn<Fn1>(0x375DBD6B)(s), "load");
                Ok(Fn<FnProfile>(0x617BFF9F)(s, out p), "profile");
                if (values != null) {
                    for (int i = 0; i < ids.Length; i++) {
                        Clear(b);
                        Marshal.WriteInt32(b, IdAt, unchecked((int)ids[i]));
                        Marshal.WriteInt32(b, ValueAt, values[i]);
                        Ok(Fn<FnSet>(0x8A2CF5F5)(s, p, b, 0, 0), "set " + ids[i].ToString("X8"));
                    }
                    if (save) Ok(Fn<Fn1>(0xFCBC7E14)(s), "save");
                }
                for (int i = 0; i < ids.Length; i++) {
                    uint x = 0;
                    Clear(b);
                    int code = Fn<FnGet>(0xEA99498D)(s, p, ids[i], b, ref x);
                    now[i] = code == 0 ? Marshal.ReadInt32(b, ValueAt) : -1;   // -1 = never set
                }
            }
            finally { Fn<Fn1>(0xDAD9CFF8)(s); }
        }
        finally { Marshal.FreeHGlobal(b); }
        return now;
    }
}
'@
function Invoke-Nvidia([switch]$Write, [switch]$Save) {
    if (-not ('BayNv' -as [type])) { Add-Type -TypeDefinition $NvSource }
    $ids = [uint32[]]@($NvWanted.Keys | ForEach-Object { [Convert]::ToUInt32($_, 16) })
    $values = if ($Write) { [int[]]@($NvWanted.Values) } else { $null }
    return ([BayNv]::Run($ids, $values, [bool]$Save) -join ',')
}

function Set-NvidiaPanel {
    if (-not (Test-Path "$env:SystemRoot\System32\nvapi64.dll")) { Write-Result 'CHECK' 'Nvidia settings skipped: no Nvidia driver yet.'; return }
    $target = $NvWanted.Values -join ','
    Invoke-Step 'Nvidia: Low Latency = Ultra, Power Management = Normal' {
        $null = Invoke-Nvidia -Write -Save
        if ((Invoke-Nvidia) -ne $target) { throw 'Nvidia did not keep the change' }
    } { (Invoke-Nvidia) -eq $target }
}

# TPS plus every Virtual Golf program. The golf ones only exist after TPS has downloaded them.
function Get-TpsPrograms {
    @($TpsExe, $TpsShellExe) | Where-Object { Test-Path -LiteralPath $_ }
    Get-ChildItem -Path (Join-Path $env:ProgramData 'TrackMan\Virtual Golf*\staging') -Filter '_trackman*.exe' -File -Recurse -Depth 3 -Force -ErrorAction SilentlyContinue |
        ForEach-Object FullName
}
function Set-TpsGraphics {
    foreach ($exe in @(Get-TpsPrograms)) {
        $gpuKey = 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences'
        Invoke-Step "High Performance graphics: $(Split-Path $exe -Leaf)" { Set-RegValue $gpuKey $exe 'GpuPreference=2;' 'String' } {
            (Get-RegValue $gpuKey $exe) -match 'GpuPreference=2;'
        }
    }
}

# The iO's port is wired, connected, and is not the one leading to the internet.
function Find-IoPort {
    @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object {
        $_.MediaType -eq '802.3' -and $_.Status -eq 'Up' -and
        -not (Get-NetRoute -InterfaceIndex $_.ifIndex -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue)
    })
}
function Set-IoPort {
    $ports = @(Find-IoPort)
    if ($ports.Count -ne 1) {
        Write-Result 'CHECK' "iO port settings skipped: found $($ports.Count) wired ports without internet, need exactly 1. Is the iO on and plugged straight into this PC?"
        return
    }
    $io = $ports[0]
    if ($Apply -and (Read-Host "Is the iO plugged into '$($io.Name)' ($($io.InterfaceDescription))? (y/n)") -notmatch '^\s*y') {
        Write-Result 'CHECK' 'iO port settings skipped: you said that is not the iO.'
        return
    }
    $speed = Get-NetAdapterAdvancedProperty -Name $io.Name -RegistryKeyword '*SpeedDuplex' -ErrorAction SilentlyContinue
    $portReady = "$($speed.RegistryValue)" -eq '6' -and $io.LinkSpeed -eq '1 Gbps' -and
        -not (Get-NetAdapterBinding -Name $io.Name -ComponentID 'ms_tcpip6').Enabled
    if ($speed -and $speed.ValidRegistryValues -contains '6') {   # 6 = 1 Gbps full duplex in every Windows driver
        Invoke-Step "$($io.Name) (iO): Speed & Duplex = 1 Gbps full duplex" {
            Set-NetAdapterAdvancedProperty -Name $io.Name -RegistryKeyword '*SpeedDuplex' -RegistryValue 6 -NoRestart
        } { "$($speed.RegistryValue)" -eq '6' }
    }
    else { Write-Result 'CHECK' "$($io.Name) (iO): no 1 Gbps full duplex choice, left on its current setting." }
    Invoke-Step "$($io.Name) (iO): IPv6 off" { Disable-NetAdapterBinding -Name $io.Name -ComponentID 'ms_tcpip6' } {
        -not (Get-NetAdapterBinding -Name $io.Name -ComponentID 'ms_tcpip6').Enabled
    }
    Invoke-Step "$($io.Name) (iO): restart the port and check it runs at 1 Gbps" {
        Restart-NetAdapter -Name $io.Name
        $link = $null
        foreach ($try in 1..15) {
            Start-Sleep -Seconds 2
            $link = Get-NetAdapter -Name $io.Name
            if ($link.Status -eq 'Up') { break }
        }
        if ($link.Status -ne 'Up') { throw 'the port did not reconnect. Unplug the iO cable and plug it back in.' }
        if ($link.LinkSpeed -ne '1 Gbps') { throw "connected at $($link.LinkSpeed), not 1 Gbps. Try another cable." }
    } { $portReady }
}

# ---------------------------------------------------------------- phase 2: updates

function Complete-Setup([string]$Message) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Write-Result 'INFO' $Message
    $todo = @(
        '', 'STILL TO DO BY HAND', '-------------------',
        '[ ] Look above for any line starting FAILED or CHECK',
        '[ ] Open TeamViewer, sign in, turn on unattended (easy) access',
        '[ ] Open TPS, sign in, choose the facility',
        '[ ] Unpin unwanted taskbar items',
        '[ ] In TPS, set graphics quality to Medium unless the card is an RTX 4080, 5080 or better',
        '[ ] Plug the iO straight into this PC and open one Virtual Golf course',
        '[ ] Double-click "3 - FINISH" in the setup folder (in Downloads)',
        '[ ] Restart once: TPS should open by itself',
        '[ ] Hit shots for longer than the screen-off time without touching the mouse:',
        '    the screen must NOT go dark'
    )
    Add-Content -Path $ReportFile -Value $todo
    Copy-Item -LiteralPath $ReportFile -Destination $DoneNote -Force
    Remove-Item -LiteralPath $BusyNote -Force -ErrorAction SilentlyContinue
}

function Invoke-UpdatePhase {
    try {
        $state = Get-Content -LiteralPath $StateFile -Raw | ConvertFrom-Json
        $state.Round++
        $state | ConvertTo-Json | Set-Content -LiteralPath $StateFile

        # Never surprise a customer: give up quietly instead of restarting much later.
        $age = (Get-Date) - [datetime]::Parse($state.Started, [Globalization.CultureInfo]::InvariantCulture)
        if ($age.TotalHours -gt $MaxHours) { Complete-Setup 'Update step ran out of time. Finish in Settings > Windows Update.'; return }
        if ($state.Round -gt $MaxRounds)   { Complete-Setup 'Reached the restart limit. Check Settings > Windows Update.'; return }

        $session = New-Object -ComObject Microsoft.Update.Session
        # Software only: Windows must not swap the Nvidia driver or flash the BIOS here.
        $found = $null
        foreach ($try in 1..5) {
            try { $found = $session.CreateUpdateSearcher().Search("IsInstalled=0 and IsHidden=0 and Type='Software' and BrowseOnly=0"); break }
            catch { if ($try -eq 5) { throw }; Start-Sleep -Seconds 60 }
        }
        $wanted = New-Object -ComObject Microsoft.Update.UpdateColl
        foreach ($u in $found.Updates) {
            if (-not $u.EulaAccepted) { Write-Result 'CHECK' "Update needs its terms accepted by you: $($u.Title)"; continue }
            if ($u.InstallationBehavior.CanRequestUserInput) { Write-Result 'CHECK' "Update needs a person: $($u.Title)"; continue }
            [void]$wanted.Add($u)
        }
        if ($wanted.Count -eq 0) { Complete-Setup 'Windows updates: nothing left to install.'; return }

        $dl = $session.CreateUpdateDownloader(); $dl.Updates = $wanted; [void]$dl.Download()
        $ready = New-Object -ComObject Microsoft.Update.UpdateColl
        foreach ($u in $wanted) { if ($u.IsDownloaded) { [void]$ready.Add($u) } }
        if ($ready.Count -eq 0) { throw 'updates were found but none downloaded' }

        $installer = $session.CreateUpdateInstaller(); $installer.Updates = $ready
        $result = $installer.Install()
        $good = 0
        for ($i = 0; $i -lt $ready.Count; $i++) {
            if ($result.GetUpdateResult($i).ResultCode -in 2, 3) { $good++; Write-Result 'DONE' "Update: $($ready.Item($i).Title)" }
            else { Write-Result 'FAILED' "Update: $($ready.Item($i).Title)" }
        }
        if ($good -eq 0) { Complete-Setup 'Windows updates did not install. Try Settings > Windows Update.'; return }
        # Restart even if not required, so the next round can look for follow-on updates.
        Invoke-Native 'shutdown.exe' @('/r', '/t', '60', '/c', 'Bay setup: restarting to continue Windows updates.')
    }
    catch {
        Write-Result 'FAILED' "Windows updates -- $($_.Exception.Message)"
        Complete-Setup 'Finish updates in Settings > Windows Update.'
    }
}

if ($UpdatePhase) { Invoke-UpdatePhase; return }

# ---------------------------------------------------------------- phase 1: checks and questions

Write-Host ''
Write-Host $(if ($Apply) { 'BAY PC SETUP - REAL RUN' } else { 'BAY PC SETUP - PREVIEW ONLY, NOTHING WILL CHANGE' }) -ForegroundColor White
Write-Host ''

if ((($CloseHour - $OpenHour + 24) % 24) -notin 1..18) { throw 'Opening hours must be between 1 and 18 hours long.' }

if ($Apply) {
    if (-not (Test-Admin)) { throw 'Start this with "2 - RUN SETUP.cmd" so it has administrator rights.' }

    $script:Lock = New-Object Threading.Mutex($false, 'Global\BayPCSetup')
    $mine = $false
    try { $mine = $script:Lock.WaitOne(0) } catch [Threading.AbandonedMutexException] { $mine = $true }
    if (-not $mine) { throw 'Setup is already running in another window. Nothing was changed.' }
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        throw 'Setup already ran and is still finishing Windows updates. Restart the PC and wait for the FINISHED note. Nothing was changed.'
    }

    if (-not $Finish) {
        $days = [int]((Get-Date) - (Get-CimInstance Win32_OperatingSystem).InstallDate).TotalDays
        if ($days -gt 14 -and -not $AllowOldPC) { throw "Windows was installed here $days days ago, so this is not a freshly reset PC. Stopped. Nothing was changed." }
    }

    # If Windows asked for a different admin login, per-user settings would land on the wrong account.
    $shell = Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" | Select-Object -First 1
    $owner = if ($shell) { (Invoke-CimMethod -InputObject $shell -MethodName GetOwner).User }
    if ($owner -and $owner -ne $env:USERNAME) { throw "Signed in as '$owner' but running as '$env:USERNAME'. Make '$owner' an administrator first." }

    New-Item -ItemType Directory -Path $Root -Force | Out-Null
}

if ($Finish) {
    if ($Apply) {
        Write-Host 'Do this only when nobody is playing: the iO will disconnect for a few seconds.' -ForegroundColor Yellow
        if ((Read-Host 'Type YES to start') -cne 'YES') { Write-Host 'Stopped. Nothing was changed.'; return }
        Add-Content -Path $ReportFile -Value '', "FINISH STEP, $(Get-Date -Format 'yyyy-MM-dd HH:mm')"
    }
    Set-NetworkPower
    Set-Sharing
    Set-NvidiaPanel
    Set-TpsGraphics
    if (-not (@(Get-TpsPrograms) -match '_trackman')) { Write-Result 'CHECK' 'No Virtual Golf programs found yet. Open a course in TPS once, then run this again.' }
    Set-IoPort
    Write-Host ''
    if ($Apply) {
        if (Test-Path -LiteralPath $DoneNote) { Copy-Item -LiteralPath $ReportFile -Destination $DoneNote -Force }
        Write-Host "Finished with $script:Problems problem(s). Restart the PC when convenient, then check TPS still sees the iO." -ForegroundColor Green
    }
    else { Write-Host 'Preview finished. Nothing was changed.' }
    return
}

if ($Apply) {
    Write-Host "Setting up the account you are signed in to: $env:USERNAME"
    while (-not (Test-BayName $BayName)) {
        $BayName = (Read-Host "New name for this PC, like GOLF-BAY1 (press Enter to keep '$env:COMPUTERNAME')").Trim()
        if (-not $BayName) { $BayName = $env:COMPUTERNAME; break }
    }
    Write-Host ''
    Write-Host "This will set up '$BayName', install programs, accept their license terms, and restart several times." -ForegroundColor Yellow
    if ((Read-Host 'Type YES to start') -cne 'YES') { Write-Host 'Stopped. Nothing was changed.'; return }

    Set-Content -Path $ReportFile -Value "Bay PC setup: $BayName, $(Get-Date -Format 'yyyy-MM-dd HH:mm')"
    Set-Content -Path $BusyNote -Value 'Setup is still running and this PC will restart by itself. Do not use it for customers yet.'
    Remove-Item -LiteralPath $DoneNote -Force -ErrorAction SilentlyContinue
}
elseif (-not $BayName) { $BayName = '(the name you type, or unchanged)' }

# Hardware facts that matter for TPS. Information only.
$cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()
$ram = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)
$gpu = (Get-CimInstance Win32_VideoController).Name -join ', '
Write-Result 'INFO' "Processor: $cpu"
Write-Result 'INFO' "Memory: $ram GB"
Write-Result 'INFO' "Graphics: $gpu"
if ($cpu -match 'AMD') { Write-Result 'CHECK' 'TrackMan says TPS does not support AMD processors.' }
if ($cpu -match 'i[579]-1[34]\d{3}') { Write-Result 'CHECK' '13th/14th gen Intel: make sure the BIOS is up to date (known crash problem).' }
if ($ram -lt 30) { Write-Result 'CHECK' 'TrackMan asks for 32 GB of memory.' }
if ($gpu -notmatch 'NVIDIA') { Write-Result 'CHECK' 'No Nvidia card seen by Windows. It may appear after the driver is installed.' }

# ---------------------------------------------------------------- programs (TPS first, in case it needs clicks)

$tpsApp = Get-InstalledApp '^TrackMan Performance Studio'
if ($tpsApp -or (Test-Path -LiteralPath $TpsExe)) {
    Write-Result 'SKIP' "TPS is already installed $($tpsApp.Version)"
    if (-not (Test-Path -LiteralPath $TpsExe)) { Write-Result 'CHECK' 'Windows lists TPS as installed, but it is not in the usual folder.' }
}
else {
    $tps = Find-Installer 'trackman|\bTPS'
    if (-not $tps) { Write-Result 'CHECK' 'No TPS installer found in Downloads. Install TPS by hand, then run this again.' }
    elseif (-not (Test-Signer $tps.FullName 'trackman')) { Write-Result 'CHECK' "Not running $($tps.Name): it is not validly signed by TrackMan." }
    else {
        Invoke-Step "Install TPS from $($tps.Name)" {
            if ($tps.Extension -eq '.msi') {
                $p = Start-Process msiexec.exe -ArgumentList '/i', "`"$($tps.FullName)`"", '/qn', '/norestart' -PassThru
            }
            else {
                Write-Host '>>> Click through the TPS installer now. After that you can walk away. <<<' -ForegroundColor Yellow
                $p = Start-Process -FilePath $tps.FullName -PassThru
            }
            $null = $p.Handle   # keeps ExitCode readable
            $p.WaitForExit()
            if ($p.ExitCode -notin 0, 1641, 3010) { throw "installer returned code $($p.ExitCode)" }
            if (-not (Test-Path -LiteralPath $TpsExe)) { throw "installer finished, but TPS is not in $TpsDir" }
        }
    }
}

$nvApp = Get-InstalledApp '^NVIDIA Graphics Driver'
$nv = Find-Installer '^\d{3}\.\d{2}-.*(desktop|notebook).*\.exe$'
if ($nvApp -and (-not $nv -or [version]$nvApp.Version -ge [version]($nv.Name -replace '^(\d+\.\d+).*$', '$1'))) {
    Write-Result 'SKIP' "Nvidia driver $($nvApp.Version) is already installed"
}
elseif (-not $nv) { Write-Result 'CHECK' 'No Nvidia driver found in Downloads. Install the Studio driver by hand.' }
elseif (-not (Test-Signer $nv.FullName 'nvidia')) { Write-Result 'CHECK' "Not running $($nv.Name): it is not validly signed by Nvidia." }
else {
    if ($nv.Name -notmatch 'nsd') { Write-Result 'CHECK' "$($nv.Name) looks like the Game Ready driver. TrackMan recommends Studio." }
    Invoke-Step "Install Nvidia driver from $($nv.Name) (screen may flicker)" {
        $p = Start-Process -FilePath $nv.FullName -ArgumentList '-s', '-noreboot' -PassThru
        $null = $p.Handle
        $p.WaitForExit()
        if ($p.ExitCode -notin 0, 1) { throw "installer returned code $($p.ExitCode)" }   # 1 = installed, restart needed
    }
}

if (Get-InstalledApp '^TeamViewer') { Write-Result 'SKIP' 'TeamViewer is already installed' }
elseif (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
    Write-Result 'CHECK' 'Windows installer tool (winget) is not ready. Install TeamViewer by hand.'
}
else {
    Invoke-Step 'Install TeamViewer (full version)' {
        Invoke-Native 'winget.exe' @('install', '--id', 'TeamViewer.TeamViewer', '--exact', '--source', 'winget', '--silent',
            '--disable-interactivity', '--accept-package-agreements', '--accept-source-agreements')
    }
}

# ---------------------------------------------------------------- power

Invoke-Step 'PC never sleeps or hibernates while plugged in' {
    Invoke-Native 'powercfg.exe' @('/change', 'standby-timeout-ac', '0')
    Invoke-Native 'powercfg.exe' @('/change', 'hibernate-timeout-ac', '0')
} {
    $sleep = '238c9fa8-0aad-41ed-83f4-97be242c8f20'
    # Hibernate reads as empty when hibernation is switched off entirely.
    (Get-PowerValue $sleep '29f6c1db-86da-48c5-9fdb-f2b67b1f44da') -eq 0 -and -not (Get-PowerValue $sleep '9d7815a6-7ee4-497e-8888-515a05f02364')
}
Invoke-Step "Screen turns off after $ScreenOffMinutes minutes" { Invoke-Native 'powercfg.exe' @('/change', 'monitor-timeout-ac', "$ScreenOffMinutes") } {
    (Get-PowerValue '7516b95f-f776-4464-8c53-06167f40cc99' '3c0bc021-c8a8-4e07-a973-6b14cbcb2b7e') -eq ($ScreenOffMinutes * 60)
}
Invoke-Step 'USB power saving off' {
    Invoke-Native 'powercfg.exe' @('/setacvalueindex', 'SCHEME_CURRENT', '2a737441-1930-4402-8d77-b2bebba308a3', '48e6b7a6-50f5-4782-a5d4-53bb8f07e226', '0')
    Invoke-Native 'powercfg.exe' @('/setactive', 'SCHEME_CURRENT')
} {
    (Get-PowerValue '2a737441-1930-4402-8d77-b2bebba308a3' '48e6b7a6-50f5-4782-a5d4-53bb8f07e226') -eq 0
}
Invoke-Step 'PCI Express power saving off' {
    Invoke-Native 'powercfg.exe' @('/setacvalueindex', 'SCHEME_CURRENT', '501a4d13-42af-4429-9fd1-a8218c268e20', 'ee12f906-d277-404b-b6da-e5fa1a576df5', '0')
    Invoke-Native 'powercfg.exe' @('/setactive', 'SCHEME_CURRENT')
} {
    (Get-PowerValue '501a4d13-42af-4429-9fd1-a8218c268e20' 'ee12f906-d277-404b-b6da-e5fa1a576df5') -eq 0
}
Invoke-Step 'Windows power mode: Best Performance' { Invoke-Native 'powercfg.exe' @('/overlaysetactive', 'ded574b5-45a0-4f42-8737-46345c09c238') } {
    (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes' 'ActiveOverlayAcPowerScheme') -eq 'ded574b5-45a0-4f42-8737-46345c09c238'
}

# ---------------------------------------------------------------- TrackMan guide: network and Nvidia

Set-NetworkPower
Set-Sharing
Set-NvidiaPanel

# ---------------------------------------------------------------- Windows settings

Invoke-Step 'Clock sets itself automatically' {
    Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\Parameters' 'Type' 'NTP' 'String'
    Set-Service -Name W32Time -StartupType Automatic
    Restart-Service -Name W32Time
} {
    $svc = Get-Service W32Time
    $svc.StartType -eq 'Automatic' -and $svc.Status -eq 'Running' -and
    (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\Parameters' 'Type') -eq 'NTP'
}
Write-Result 'INFO' "Time zone is $((Get-TimeZone).DisplayName). Change it in Settings if that is wrong."

$ux = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
Invoke-Step "Windows will not restart for updates between ${OpenHour}:00 and ${CloseHour}:00" {
    Set-RegValue $ux 'SmartActiveHoursState' 0 'DWord'
    Set-RegValue $ux 'ActiveHoursStart' $OpenHour 'DWord'
    Set-RegValue $ux 'ActiveHoursEnd' $CloseHour 'DWord'
} {
    (Get-RegValue $ux 'SmartActiveHoursState') -eq 0 -and (Get-RegValue $ux 'ActiveHoursStart') -eq $OpenHour -and (Get-RegValue $ux 'ActiveHoursEnd') -eq $CloseHour
}

if ($env:COMPUTERNAME -eq $BayName) { Write-Result 'SKIP' "PC is already named $BayName" }
else { Invoke-Step "Name this PC $BayName" { Rename-Computer -NewName $BayName -Force -WarningAction SilentlyContinue } }

# ---------------------------------------------------------------- TPS settings

if ((Test-Path -LiteralPath $TpsExe) -or -not $Apply) {
    if ($Apply) { Set-TpsGraphics } else { Write-Result 'WOULD' 'Set TPS to High Performance graphics' }
    Invoke-Step 'TPS opens when this account signs in' {
        $link = (New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path ([Environment]::GetFolderPath('Startup')) 'TrackMan Performance Studio.lnk'))
        $link.TargetPath = $TpsExe
        $link.WorkingDirectory = $TpsDir
        $link.Save()
    } { Test-TpsAutoStart }
}
else { Write-Result 'CHECK' 'TPS is not installed, so its auto-start and graphics settings were skipped. Install it and run this again.' }

# ---------------------------------------------------------------- startup apps: same switch as Task Manager, so easy to undo

$keep = 'trackman|securityhealth'
$approved = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
$offValue = [byte[]](3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
$sources = @(
    @{ Run = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run';             Ok = "HKCU:\$approved\Run" },
    @{ Run = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run';             Ok = "HKLM:\$approved\Run" },
    @{ Run = 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Ok = "HKLM:\$approved\Run32" }
)
foreach ($s in $sources) {
    $key = Get-Item -LiteralPath $s.Run -ErrorAction SilentlyContinue
    if (-not $key) { continue }
    foreach ($name in $key.GetValueNames()) {
        if (-not $name -or "$name $($key.GetValue($name))" -match $keep) { continue }
        Invoke-Step "Startup app off: $name" { Set-RegValue $s.Ok $name $offValue 'Binary' } { (Get-RegValue $s.Ok $name)[0] -band 1 }
    }
}
$folders = @(
    @{ Dir = [Environment]::GetFolderPath('Startup');       Ok = "HKCU:\$approved\StartupFolder" },
    @{ Dir = [Environment]::GetFolderPath('CommonStartup'); Ok = "HKLM:\$approved\StartupFolder" }
)
foreach ($f in $folders) {
    foreach ($item in @(Get-ChildItem -LiteralPath $f.Dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' -and $_.Name -notmatch $keep })) {
        Invoke-Step "Startup app off: $($item.Name)" { Set-RegValue $f.Ok $item.Name $offValue 'Binary' } { (Get-RegValue $f.Ok $item.Name)[0] -band 1 }
    }
}

# ---------------------------------------------------------------- desktop and taskbar

$desk = [Environment]::GetFolderPath('Desktop')
$icons = @(Get-ChildItem -LiteralPath $desk, $PublicDesk -File -ErrorAction SilentlyContinue | Where-Object Extension -in '.lnk', '.url')
if ($icons) {
    Invoke-Step "Move $($icons.Count) desktop shortcuts into a 'Desktop Items' folder" {
        $box = Join-Path $desk 'Desktop Items'
        New-Item -ItemType Directory -Path $box -Force | Out-Null
        $icons | Move-Item -Destination $box -Force
    }
}
Invoke-Step 'Taskbar hides itself, desktop icons large' {
    Set-RegValue 'HKCU:\Software\Microsoft\Windows\Shell\Bags\1\Desktop' 'IconSize' 96 'DWord'
    $path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StuckRects3'
    $bytes = (Get-ItemProperty -LiteralPath $path).Settings
    $bytes[8] = $bytes[8] -bor 1
    Set-ItemProperty -LiteralPath $path -Name Settings -Value $bytes
    # Force-stopped so it cannot save the old values over these. Windows starts it again.
    Get-Process explorer -ErrorAction SilentlyContinue | Stop-Process -Force
} {
    (Get-RegValue 'HKCU:\Software\Microsoft\Windows\Shell\Bags\1\Desktop' 'IconSize') -eq 96 -and
    ((Get-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StuckRects3' 'Settings')[8] -band 1)
}

# ---------------------------------------------------------------- hand over to the update phase

if (-not $Apply) {
    Write-Result 'WOULD' "Restart, then install Windows updates (up to $MaxRounds restarts), then leave a checklist on the desktop"
    Write-Host ''
    Write-Host 'Preview finished. Nothing was changed.' -ForegroundColor White
    return
}

try {
    $copy = Join-Path $Root 'Setup-BayPC.ps1'
    if ($PSCommandPath -ne $copy) { Copy-Item -LiteralPath $PSCommandPath -Destination $copy -Force }
    @{ Round = 0; Started = (Get-Date).ToString('s') } | ConvertTo-Json | Set-Content -LiteralPath $StateFile
    $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" `
        -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$copy`" -UpdatePhase"
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $trigger.Delay = 'PT1M'
    $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Hours 4) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    $null = Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -User 'SYSTEM' -RunLevel Highest -Force
    Write-Host ''
    Write-Host "First part finished with $script:Problems problem(s). Restarting in 60 seconds to install updates." -ForegroundColor Green
    Write-Host 'You can walk away. It is finished when the desktop note says FINISHED.'
    Invoke-Native 'shutdown.exe' @('/r', '/t', '60', '/c', 'Bay setup: restarting to install Windows updates.')
}
catch {
    Write-Result 'FAILED' "Could not schedule updates -- $($_.Exception.Message)"
    Complete-Setup 'Restart the PC and run Windows Update by hand.'
}
