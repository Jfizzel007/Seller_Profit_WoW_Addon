@echo off
rem Uebertraegt neue AH-Scans aus dem Spiel in die Datenbank data\sellerprofit.db
cd /d "%~dp0"
python tools\sp_import.py %*
echo.
pause
