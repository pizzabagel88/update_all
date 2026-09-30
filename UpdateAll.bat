@echo off
setlocal
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0UpdateAll.ps1" %*
set "EXIT_CODE=%ERRORLEVEL%"

if "%EXIT_CODE%"=="0" (
    echo Update script completed successfully.
) else (
    echo Update script exited with code %EXIT_CODE%.
)

exit /b %EXIT_CODE%
