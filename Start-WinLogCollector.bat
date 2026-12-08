@echo off
setlocal
rem Launch WinLogCollector Web Console cleanly without leaving a black PowerShell window open (safe for spaces, Unicode, and quotes)
set "WLC_MAIN=%~dp0Main.ps1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "$q=[string][char]34; $p=$env:WLC_MAIN.Replace($q,''); Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ' + $q + $p + $q) -WindowStyle Hidden"
endlocal
