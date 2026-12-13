@echo off
chcp 65001 >nul
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0refresh-catalog.ps1" -UpdateInstalled %*
set "RC=%ERRORLEVEL%"
echo.
if not "%RC%"=="0" (
    echo [FAILED] exit code %RC% -- see the message above.
) else (
    echo [DONE]
)
pause
exit /b %RC%
