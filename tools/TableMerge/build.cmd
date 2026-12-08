@echo off
rem Builds table_merge.dll into the given folder (NewCurrency: core\ue4ss\NewCurrencyCore\TableMerge); the compiler's
rem other files go to %TEMP%\NewCurrencyTableMerge.
setlocal
if "%~1"=="" exit /b 2
set "DEST=%~f1"
if not exist "%DEST%\." exit /b 2
set "WORK=%TEMP%\NewCurrencyTableMerge"
if not exist "%WORK%\." mkdir "%WORK%"
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul
if errorlevel 1 exit /b 1
cl /nologo /std:c11 /O2 /W4 /WX /MT /LD /Fo"%WORK%\table_merge.obj" /Fe"%DEST%\table_merge.dll" "%~dp0table_merge.c" /link /NOLOGO /IMPLIB:"%WORK%\table_merge.lib" kernel32.lib
exit /b %errorlevel%
