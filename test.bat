@echo off
rem Offline checks: syntax (luac), lint (luacheck), scenario simulation (tools\sim).
rem Usage: test.bat          run everything
rem        test.bat deploy   run everything, deploy to the game if all pass
setlocal
cd /d "%~dp0"
set "BIN=%~dp0tools\bin"
set FAIL=0

echo == syntax ==
for /r WhatTheDamage %%f in (*.lua) do (
    "%BIN%\luac5.1.exe" -p "%%f" || set FAIL=1
)

echo == luacheck ==
"%BIN%\luacheck.exe" WhatTheDamage -q || set FAIL=1

echo == simulation ==
"%BIN%\lua5.1.exe" tools\sim\run.lua || set FAIL=1

echo == real data (latest SavedVariables + Forever spell reference) ==
if exist "data\WhatTheDamage-latest.lua" if exist "reference\forever\spells.tsv" (
    "%BIN%\lua5.1.exe" tools\sim\validate.lua data\WhatTheDamage-latest.lua || set FAIL=1
) else echo skipped: no data\WhatTheDamage-latest.lua or reference\forever\spells.tsv

echo == other client languages (Data/SpellText vs the English parser) ==
"%BIN%\lua5.1.exe" tools\locale\check.lua || set FAIL=1
echo == stress (years of data) ==
"%BIN%\lua5.1.exe" tools\sim\stress.lua || set FAIL=1

if %FAIL%==1 (
    echo.
    echo TESTS FAILED
    exit /b 1
)
echo.
echo ALL OK
if /i "%~1"=="deploy" call "%~dp0deploy.bat"
exit /b 0
