@echo off
title PPC Share Explorer Starter
echo ============================================
echo Starting PPC Share Explorer Backend...
echo ============================================
echo Checking access to \\10.199.100.4\PPC Share...
powershell -Command "if (Test-Path '\\10.199.100.4\PPC Share') { Write-Host 'Success: Network share is accessible.' -ForegroundColor Green } else { Write-Host 'Error: Cannot reach network share. Please check your VPN/Network connection.' -ForegroundColor Red; pause; exit }"

echo Starting Backend Server...
:: We run in a new visible window so you can see if it's active
start "PPC Backend Server" powershell.exe -ExecutionPolicy Bypass -File "Backend.ps1"

echo.
echo Waiting for server to initialize...
timeout /t 5 /nobreak

echo Opening Dashboard in browser...
start http://localhost:3000

echo.
echo ============================================
echo DONE! Keep the PowerShell window open in the background.
echo ============================================
pause
