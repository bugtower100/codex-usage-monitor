@echo off
setlocal
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0connect-vscode.ps1" %*
set "connectionExit=%errorlevel%"
echo.
if "%connectionExit%"=="0" (
    echo Setup finished. Read the result above, then reload your VS Code window.
) else (
    echo Setup failed. Read the reason above. No administrator access is required.
)
echo.
pause
exit /b %connectionExit%
