@echo off
rem Builds release zips. Two modes:
rem   release.bat snapshot            run by deploy.bat on every deploy: overwrites releases\next\ with a zip of
rem                                   the current code (current .toc version + build id) and the changelog's
rem                                   "## Unreleased" section. Not committed (gitignored), never uploaded as is.
rem   release.bat bump [patch^|minor^|major]
rem                                   ONLY when uploading to CurseForge: bumps "## Version:" in the .toc (default
rem                                   minor), renames "## Unreleased" in CHANGELOG.md to "## <version>", runs
rem                                   test.bat, and writes releases\<version>\ (zip, changelog, manifest). Released
rem                                   folders are never overwritten. Then commit, git tag v<version>, upload the zip.
setlocal EnableDelayedExpansion
cd /d "%~dp0"

set "MODE=%~1"
if "%MODE%"=="" set "MODE=snapshot"
if /i not "%MODE%"=="snapshot" if /i not "%MODE%"=="bump" (
    echo Usage: release.bat snapshot ^| release.bat bump [patch^|minor^|major]
    exit /b 1
)

if /i "%MODE%"=="bump" (
    findstr /b /c:"## Unreleased" CHANGELOG.md >nul || ( echo CHANGELOG.md has no "## Unreleased" section to release. & exit /b 1 )
    set "PART=%~2"
    if "!PART!"=="" set "PART=minor"
    powershell -NoProfile -Command ^
      "$t='WhatTheDamage\WhatTheDamage.toc'; $s=Get-Content $t; $line=@($s | Where-Object { $_ -match '^## Version:' })[0];" ^
      "$v=[version]($line -replace '^## Version:\s*',''); switch('!PART!'){ 'major'{$n=[version]::new($v.Major+1,0,0)} 'patch'{$n=[version]::new($v.Major,$v.Minor,$v.Build+1)} default{$n=[version]::new($v.Major,$v.Minor+1,0)} };" ^
      "if(Test-Path ('releases\'+$n)){ Write-Host ('releases\'+$n+' already exists'); exit 1 };" ^
      "$s=$s -replace '^## Version:.*',('## Version: '+$n); [IO.File]::WriteAllLines((Resolve-Path $t), $s);" ^
      "$c=Get-Content CHANGELOG.md; $done=$false; $c=$c | ForEach-Object { if(-not $done -and $_ -eq '## Unreleased'){ $done=$true; '## '+$n } else { $_ } };" ^
      "[IO.File]::WriteAllLines((Resolve-Path 'CHANGELOG.md'), $c); Write-Host ('Version '+$v+' -> '+$n)" || exit /b 1
)

for /f "tokens=3" %%v in ('findstr /b /c:"## Version:" "WhatTheDamage\WhatTheDamage.toc"') do set "VERSION=%%v"
if "%VERSION%"=="" ( echo Could not read version from the .toc & exit /b 1 )
for /f %%i in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMdd-HHmmss"') do set "BUILD=%%i"
for /f %%i in ('git rev-parse --short HEAD 2^>nul') do set "COMMIT=%%i"

if /i "%MODE%"=="bump" (
    set "OUT=releases\%VERSION%"
    set "SECTION=## %VERSION%"
    set "ZIP=WhatTheDamage-%VERSION%.zip"
    if exist "!OUT!" ( echo !OUT! already exists - released versions are never overwritten. & exit /b 1 )
    call "%~dp0test.bat" || ( echo Tests failed - not releasing. & exit /b 1 )
) else (
    set "OUT=releases\next"
    set "SECTION=## Unreleased"
    set "ZIP=WhatTheDamage-%VERSION%-dev-%BUILD%.zip"
    if exist "!OUT!" rmdir /s /q "!OUT!"
)

set "STAGE=%TEMP%\WhatTheDamage-release-%BUILD%"
mkdir "%STAGE%\WhatTheDamage" || exit /b 1
robocopy WhatTheDamage "%STAGE%\WhatTheDamage" /MIR /NFL /NDL /NJH /NJS /NP
if !errorlevel! geq 8 ( echo Copy failed & exit /b 1 )
copy /Y LICENSE "%STAGE%\WhatTheDamage\LICENSE" >nul || exit /b 1
> "%STAGE%\WhatTheDamage\Build.lua" echo local _, ns = ...; ns.build = "%BUILD%"

mkdir "%OUT%"
rem Windows' own bsdtar: a GNU tar earlier on PATH (Git Bash) ignores -a and writes a tar named .zip
"%SystemRoot%\System32\tar.exe" -a -c -f "%OUT%\%ZIP%" -C "%STAGE%" WhatTheDamage || exit /b 1

rem changelog section for this release only
powershell -NoProfile -Command "$s=Get-Content CHANGELOG.md; $o=@(); $in=$false; foreach($l in $s){ if($l -match '^## '){ $in=($l -eq '%SECTION%') }; if($in){$o+=$l} }; $o | Set-Content -Encoding utf8 '%OUT%\CHANGELOG.md'"

> "%OUT%\manifest.txt" (
    echo version: %VERSION%
    echo build:   %BUILD%
    echo commit:  %COMMIT%
    echo mode:    %MODE%
    echo.
    rem paths relative to the stage dir: absolute ones would leak the local user name
    pushd "%STAGE%" && forfiles /s /c "cmd /c echo @relpath" & popd
)
rmdir /s /q "%STAGE%"
echo.
if /i "%MODE%"=="bump" (
    echo Released v%VERSION% build %BUILD% -^> %OUT%\%ZIP%
    echo Commit the releases\%VERSION% folder and tag it:  git tag v%VERSION%
) else (
    echo Snapshot v%VERSION% build %BUILD% -^> %OUT%\%ZIP%
)
exit /b 0
