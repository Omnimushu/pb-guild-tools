@echo off
rem Starts the PB Guild Tools Discord bot on this PC (for testing; the live bot runs on a host).
cd /d "%~dp0"
if not exist .env (
    echo Missing bot\.env - copy .env.example to .env and paste your bot token into it.
    pause
    exit /b 1
)
.venv\Scripts\python.exe -m app
pause
