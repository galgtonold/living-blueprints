# Runs inside Windows Sandbox, started by tools/sandbox.py through `wsb exec`.
# Actions: launch | shot <name> | move <x> <y> | click <x> <y> [right] | drag <x1> <y1> <x2> <y2> [shift] | key <SendKeys text> | kill
param([string]$Action, [string]$A = "", [string]$B = "", [string]$C = "", [string]$D = "", [string]$E = "")
$env:SteamAppId = "427520"; $env:SteamGameId = "427520"
$out = "C:\out"; $f = "C:\factorio\bin\x64\factorio.exe"; $data = "C:\fdata"
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @"
using System; using System.Runtime.InteropServices;
public class Win { 
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, IntPtr e);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, IntPtr e);
}
"@
function Focus { $p = Get-Process factorio -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
  if ($p) { [Win]::SetForegroundWindow($p.MainWindowHandle) | Out-Null } }
function Shot($name) {
  $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
  [System.Drawing.Graphics]::FromImage($bmp).CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
  $bmp.Save("$out\$name.png")
}
switch ($Action) {
  "launch" {
    Get-Process factorio -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep 2
    New-Item -ItemType Directory -Force "$data\mods" | Out-Null
    Copy-Item "C:\scripts\mods\*" "$data\mods" -Recurse -Force -ErrorAction SilentlyContinue
    "[path]`nread-data=C:\factorio\data`nwrite-data=$data`n[other]`ncheck-updates=false" | Out-File "$data\config.ini" -Encoding ascii
    $help = if (Test-Path "$data\mods\informatron_0.5.0") { ",{`"name`":`"informatron`",`"enabled`":true}" } else { "" }
    "{`"mods`":[{`"name`":`"base`",`"enabled`":true},{`"name`":`"elevated-rails`",`"enabled`":false},{`"name`":`"quality`",`"enabled`":false},{`"name`":`"space-age`",`"enabled`":false},{`"name`":`"living-blueprints`",`"enabled`":true}$help]}" | Out-File "$data\mods\mod-list.json" -Encoding ascii
    if (Test-Path "C:\scripts\saves\sample.zip") { Copy-Item "C:\scripts\saves\sample.zip" "$data\game.zip" -Force }
    if (-not (Test-Path "$data\game.zip")) {
      Start-Process $f -Wait -ArgumentList "--config `"$data\config.ini`" --create `"$data\game.zip`" --mod-directory `"$data\mods`""
    }
    # The game window fits the screen (it can change size between sessions), leaving room for the taskbar.
    $screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $size = "$($screen.Width)x$([Math]::Max(400, $screen.Height - 60))"
    Start-Process $f -ArgumentList "--config `"$data\config.ini`" --load-game `"$data\game.zip`" --mod-directory `"$data\mods`" --window-size $size --disable-audio"
  }
  "shot" { Shot $A }
  "move" { Focus; [Win]::SetCursorPos([int]$A, [int]$B) | Out-Null }
  "click" { Focus; [Win]::SetCursorPos([int]$A, [int]$B) | Out-Null; Start-Sleep -Milliseconds 150
    if ($C -eq "right") { [Win]::mouse_event(8,0,0,0,[IntPtr]::Zero); Start-Sleep -Milliseconds 60; [Win]::mouse_event(16,0,0,0,[IntPtr]::Zero) }
    else { [Win]::mouse_event(2,0,0,0,[IntPtr]::Zero); Start-Sleep -Milliseconds 60; [Win]::mouse_event(4,0,0,0,[IntPtr]::Zero) } }
  "drag" { Focus
    $x1=[int]$A; $y1=[int]$B; $x2=[int]$C; $y2=[int]$D
    [Win]::SetCursorPos($x1,$y1) | Out-Null; Start-Sleep -Milliseconds 200
    if ($E -eq "shift") { [Win]::keybd_event(0x10,0,0,[IntPtr]::Zero); Start-Sleep -Milliseconds 100 }
    [Win]::mouse_event(2,0,0,0,[IntPtr]::Zero); Start-Sleep -Milliseconds 150
    foreach ($i in 1..12) { [Win]::SetCursorPos([int]($x1+($x2-$x1)*$i/12), [int]($y1+($y2-$y1)*$i/12)) | Out-Null; Start-Sleep -Milliseconds 40 }
    Start-Sleep -Milliseconds 150; [Win]::mouse_event(4,0,0,0,[IntPtr]::Zero)
    if ($E -eq "shift") { Start-Sleep -Milliseconds 100; [Win]::keybd_event(0x10,0,2,[IntPtr]::Zero) } }
  "scroll" { Focus; [Win]::SetCursorPos([int]$A, [int]$B) | Out-Null; Start-Sleep -Milliseconds 150
    $n = [int]$C; $dir = if ($n -ge 0) { 120 } else { -120 }
    foreach ($i in 1..[math]::Abs($n)) { [Win]::mouse_event(0x0800,0,0,[uint32]$dir,[IntPtr]::Zero); Start-Sleep -Milliseconds 120 } }
  "key" { Focus; [System.Windows.Forms.SendKeys]::SendWait($A) }
  "info" {
    $pos = [System.Windows.Forms.Cursor]::Position
    $p = Get-Process factorio -ErrorAction SilentlyContinue | Select-Object -First 1
    "cursor $($pos.X),$($pos.Y) responding $($p.Responding) cpu $($p.CPU) window '$($p.MainWindowTitle)' handle $($p.MainWindowHandle) screen $([System.Windows.Forms.SystemInformation]::VirtualScreen)" | Out-File "$out\info.txt" -Encoding ascii
  }
  "log" { Copy-Item "$data\factorio-current.log" "$out\game.log" -Force }
  "kill" { Get-Process factorio -ErrorAction SilentlyContinue | Stop-Process -Force }
}
