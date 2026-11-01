# Runs inside Windows Sandbox: smoke test that the game starts and renders.
$env:SteamAppId = "427520"; $env:SteamGameId = "427520"
$out = "C:\out"
$f = "C:\factorio\bin\x64\factorio.exe"
function Log($m) { "$(Get-Date -Format HH:mm:ss) $m" | Out-File "$out\smoke.log" -Append -Encoding ascii }
function Shot($name) {
  Add-Type -AssemblyName System.Windows.Forms, System.Drawing
  $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
  [System.Drawing.Graphics]::FromImage($bmp).CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
  $bmp.Save("$out\$name.png")
}
"" | Out-File "$out\smoke.log" -Encoding ascii
Log "start"
# A game left over from an earlier run would hold the data folder's lock.
Get-Process factorio -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep 2
# The Game Bar link dialog that Windows raises for full-screen games is not wanted.
New-Item -Path "HKCU:\Software\Microsoft\GameBar" -Force | Out-Null
Set-ItemProperty "HKCU:\Software\Microsoft\GameBar" -Name UseNexusForGameBarEnabled -Value 0 -Type DWord
Set-ItemProperty "HKCU:\Software\Microsoft\GameBar" -Name ShowStartupPanel -Value 0 -Type DWord
New-Item -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR" -Force | Out-Null
Set-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR" -Name AppCaptureEnabled -Value 0 -Type DWord
Log ((Get-CimInstance Win32_VideoController | Select-Object -ExpandProperty Name) -join "; ")
$data = "C:\fdata"; New-Item -ItemType Directory -Force "$data\mods" | Out-Null
$cfg = "$data\config.ini"
"[path]`nread-data=C:\factorio\data`nwrite-data=$data`n[other]`ncheck-updates=false" | Out-File $cfg -Encoding ascii
Start-Process $f -Wait -ArgumentList "--config `"$cfg`" --create `"$data\smoke.zip`" --mod-directory `"$data\mods`""
Log "created"
Start-Process $f -ArgumentList "--config `"$cfg`" --load-game `"$data\smoke.zip`" --mod-directory `"$data\mods`" --window-size 1280x720"
foreach ($i in 1..6) {
  Start-Sleep 15
  Shot "smoke-$i"
  Log ((Get-Process factorio -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Id):'$($_.MainWindowTitle)'" }) -join " ")
}
Log "done"
