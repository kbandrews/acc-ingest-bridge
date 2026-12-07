@echo off
rem accb for Windows. Starts Windows PowerShell 5.1 for accb.ps1 with this process only allowed to run
rem it (no machine or user policy is changed). If Group Policy enforces an execution policy that
rem blocks it, stop and ask your IT team; don't work around it.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0accb.ps1" %*
exit /b %ERRORLEVEL%
