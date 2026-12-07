@echo off
rem Build dist\Innlight-VERSION.zip. Pass -Deploy to also mirror into the WoW install.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0publish.ps1" %*
exit /b %ERRORLEVEL%
