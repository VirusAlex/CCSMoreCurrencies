@echo off
setlocal
if "%~1"=="" exit /b 2
set "DEST=%~f1"
if not exist "%DEST%\." exit /b 2
if exist "%DEST%\gate.dll" exit /b 2
if exist "%DEST%\worker.dll" exit /b 2
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul
if errorlevel 1 exit /b 1
pushd "%DEST%"
cl /nologo /std:c11 /O2 /W4 /WX /MT /LD /Fogate.obj /Fegate.dll "%~dp0gate.c" /link /NOLOGO kernel32.lib
if errorlevel 1 exit /b 1
cl /nologo /std:c11 /O2 /W4 /WX /MT /LD /Foworker.obj /Feworker.dll "%~dp0worker.c" /link /NOLOGO kernel32.lib
exit /b %errorlevel%
