@echo off
rem Copies the addon into the WoW Forever AddOns folder and stamps a build id. Then /reload in game.
rem Usage: deploy.bat            (copy)
rem        deploy.bat link       (one-time: junction, so edits are live without copying; build stays "dev")
rem Override the game path with:  set WOW_ADDONS=X:\path\to\_forever_\Interface\AddOns

setlocal
set "SRC=%~dp0WhatTheDamage"
if "%WOW_ADDONS%"=="" set "WOW_ADDONS=E:\World of Warcraft\_forever_\Interface\AddOns"
set "DST=%WOW_ADDONS%\WhatTheDamage"

if not exist "%WOW_ADDONS%" (
    echo AddOns folder not found: "%WOW_ADDONS%"
    echo Set WOW_ADDONS to your _forever_\Interface\AddOns folder.
    exit /b 1
)

if /i "%~1"=="link" (
    if exist "%DST%" rmdir /s /q "%DST%"
    mklink /J "%DST%" "%SRC%"
    exit /b %errorlevel%
)

rem Back up the learned data (SavedVariables) into the project before every deploy.
rem WoW only writes it on /reload, logout or a clean exit; a crash loses the session since then.
set "WTF=%WOW_ADDONS%\..\..\WTF\Account"
if not exist "%~dp0data\backups" mkdir "%~dp0data\backups"
for /f %%i in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMdd-HHmmss"') do set "STAMP=%%i"
for /d %%a in ("%WTF%\*") do (
    if exist "%%a\SavedVariables\WhatTheDamage.lua" (
        copy /y "%%a\SavedVariables\WhatTheDamage.lua" "%~dp0data\backups\WhatTheDamage-%STAMP%.lua" >nul
        copy /y "%%a\SavedVariables\WhatTheDamage.lua" "%~dp0data\WhatTheDamage-latest.lua" >nul
    )
)

robocopy "%SRC%" "%DST%" /MIR /NFL /NDL /NJH /NJS /NP
if %errorlevel% geq 8 (
    echo Copy FAILED with code %errorlevel%
    exit /b 1
)

rem build id = yyyyMMdd-HHmmss (locale independent)
for /f %%i in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMdd-HHmmss"') do set "BUILD=%%i"
for /f "tokens=3" %%v in ('findstr /b /c:"## Version:" "%SRC%\WhatTheDamage.toc"') do set "VERSION=%%v"
> "%DST%\Build.lua" echo local _, ns = ...; ns.build = "%BUILD%"; ns.devInstall = true
if not exist "%~dp0logs" mkdir "%~dp0logs"
> "%~dp0logs\CURRENT_BUILD.txt" echo v%VERSION% build %BUILD%
echo Deployed v%VERSION% build %BUILD% to "%DST%" - type /reload in game.
rem a ready-to-upload zip of exactly this code + the changelog's "## Unreleased" section in releases\next\
call "%~dp0release.bat" snapshot >nul || echo Release snapshot FAILED (deploy itself is fine)
exit /b 0
