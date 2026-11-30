@echo off
rem Builds a release zip for CurseForge/Wago into releases\<version>\.
rem Usage: release.bat
rem Steps: 1) bump "## Version:" in WhatTheDamage\WhatTheDamage.toc
rem        2) add a "## <version>" section to CHANGELOG.md
rem        3) run release.bat, then upload releases\<version>\WhatTheDamage-<version>.zip
setlocal EnableDelayedExpansion
cd /d "%~dp0"

for /f "tokens=3" %%v in ('findstr /b /c:"## Version:" "WhatTheDamage\WhatTheDamage.toc"') do set "VERSION=%%v"
if "%VERSION%"=="" ( echo Could not read version from the .toc & exit /b 1 )
set "OUT=releases\%VERSION%"
if exist "%OUT%" (
    echo %OUT% already exists. Bump "## Version:" in the .toc - released versions are never overwritten.
    exit /b 1
)
findstr /b /c:"## %VERSION%" CHANGELOG.md >nul || ( echo CHANGELOG.md has no "## %VERSION%" section. & exit /b 1 )

call "%~dp0test.bat" || ( echo Tests failed - not releasing. & exit /b 1 )

for /f %%i in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMdd-HHmmss"') do set "BUILD=%%i"
for /f %%i in ('git rev-parse --short HEAD 2^>nul') do set "COMMIT=%%i"
set "STAGE=%TEMP%\WhatTheDamage-release-%BUILD%"
mkdir "%STAGE%\WhatTheDamage" || exit /b 1
robocopy WhatTheDamage "%STAGE%\WhatTheDamage" /MIR /NFL /NDL /NJH /NJS /NP
if !errorlevel! geq 8 ( echo Copy failed & exit /b 1 )
copy /Y LICENSE "%STAGE%\WhatTheDamage\LICENSE" >nul || exit /b 1
> "%STAGE%\WhatTheDamage\Build.lua" echo local _, ns = ...; ns.build = "%BUILD%"

mkdir "%OUT%"
rem Windows' own bsdtar: a GNU tar earlier on PATH (Git Bash) ignores -a and writes a tar named .zip
"%SystemRoot%\System32\tar.exe" -a -c -f "%OUT%\WhatTheDamage-%VERSION%.zip" -C "%STAGE%" WhatTheDamage || exit /b 1

rem changelog section for this version only
powershell -NoProfile -Command "$s=Get-Content CHANGELOG.md; $o=@(); $in=$false; foreach($l in $s){ if($l -match '^## '){ $in=($l -eq '## %VERSION%') }; if($in){$o+=$l} }; $o | Set-Content -Encoding utf8 '%OUT%\CHANGELOG.md'"

> "%OUT%\manifest.txt" (
    echo version: %VERSION%
    echo build:   %BUILD%
    echo commit:  %COMMIT%
    echo.
    rem paths relative to the stage dir: absolute ones would leak the local user name
    pushd "%STAGE%" && forfiles /s /c "cmd /c echo @relpath" & popd
)
rmdir /s /q "%STAGE%"
echo.
echo Released v%VERSION% build %BUILD% -^> %OUT%\WhatTheDamage-%VERSION%.zip
echo Commit the releases\%VERSION% folder and tag it:  git tag v%VERSION%
exit /b 0
