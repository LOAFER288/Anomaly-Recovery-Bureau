@echo off
rem Anomaly Recovery Bureau - one-click local play (S9-2 / ADR-017, revised by ADR-019):
rem   pick a free UDP port, start the server, then open the main-menu client.
rem Usage: double-click, or  play.bat [--players=2] [--bots=1] [--port=8920] [--seed=7]
rem NOTE: keep this file ASCII-only - cmd.exe parses .bat in the OEM codepage (cp936 on CN Windows),
rem       and UTF-8 Chinese comments can swallow line breaks and corrupt the script.
rem NOTE: "where python" alone is NOT enough - on some machines the first hit is an old Python 2.x
rem       (e.g. AutoDockTools 2.7) or the Microsoft Store alias (opens Store instead of running).
rem       Every candidate below is executed once and must really report Python >= 3.8.
setlocal EnableExtensions
cd /d "%~dp0"

set "PY_CMD="
if defined ARB_PYTHON call :try_exe "%ARB_PYTHON%"
if not defined PY_CMD for /f "delims=" %%P in ('where python 2^>nul') do call :try_exe "%%P"
if not defined PY_CMD for /f "delims=" %%P in ('where python3 2^>nul') do call :try_exe "%%P"
if not defined PY_CMD for %%G in ("%LOCALAPPDATA%\Programs\Python\Python3*\python.exe" "C:\Python3*\python.exe" "%USERPROFILE%\anaconda3\python.exe" "%USERPROFILE%\miniconda3\python.exe" "C:\ProgramData\anaconda3\python.exe" "C:\ProgramData\miniconda3\python.exe") do call :try_exe "%%~G"
if not defined PY_CMD call :try_py
if not defined PY_CMD goto :no_python

echo [play] python: %PY_CMD%
%PY_CMD% "%~dp0tools\launcher\play_launcher.py" --loop %*
set "RC=%errorlevel%"
if not "%RC%"=="0" (
  echo.
  echo [play] play_launcher.py exited with code %RC%.
  echo [play] Press any KEY to close this window ^(mouse click does not work^).
  pause >nul
)
exit /b %RC%

:try_exe
if defined PY_CMD exit /b 0
if "%~1"=="" exit /b 1
if not exist "%~1" exit /b 1
set "CAND=%~1"
rem Skip the Microsoft Store App Execution Alias stub (WindowsApps\python.exe).
if /i not "%CAND:\WindowsApps\=%"=="%CAND%" exit /b 1
rem Use CALL: a .bat/.cmd candidate run without CALL would transfer control and leak ">nul" into the rest.
call "%CAND%" -c "import sys; raise SystemExit(0 if sys.version_info>=(3,8) else 3)" >nul 2>nul
if errorlevel 1 exit /b 1
set "PY_CMD="%CAND%""
exit /b 0

:try_py
if defined PY_CMD exit /b 0
py -3 -c "import sys; raise SystemExit(0 if sys.version_info>=(3,8) else 3)" >nul 2>nul
if errorlevel 1 exit /b 1
set "PY_CMD=py -3"
exit /b 0

:no_python
echo [play] No usable Python 3.8+ found on this machine.
echo [play] Note: "where python" may hit an old Python 2.x or the Microsoft Store alias first.
echo [play] Install Python 3.10+ and re-run play.bat, or set ARB_PYTHON to the full path of python.exe.
echo [play] Press any KEY to close this window ^(mouse click does not work^).
pause >nul
exit /b 1
