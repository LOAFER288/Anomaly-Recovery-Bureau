@echo off
setlocal
cd /d "%~dp0"
where python >nul 2>nul
if errorlevel 1 (
  echo [play] Python 3 not found in PATH. Install Python 3.10+ or run tools\launcher\play_launcher.py manually.
  pause
  exit /b 1
)
python "%~dp0tools\launcher\play_launcher.py" --loop %*
if errorlevel 1 pause
endlocal
