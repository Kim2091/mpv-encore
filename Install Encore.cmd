@echo off
rem Double-click to install, update or remove Encore.
if not exist "%~dp0setup\windows.ps1" goto missing
start "" powershell -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0setup\windows.ps1"
exit /b
:missing
echo.
echo   Encore cannot be installed from inside the zip file.
echo.
echo   Right-click the zip, choose "Extract All...", then open the
echo   extracted folder and double-click "Install Encore" there.
echo.
pause
