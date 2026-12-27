@echo off
setlocal enabledelayedexpansion

:: Set Java and Flutter paths
set JAVA_HOME=C:\Program Files\Microsoft\jdk-17.0.21.103-hotspot
set FLUTTER_PATH=C:\src\flutter
set PROJECT_PATH=%cd%

echo.
echo ========================================
echo Day Trader Android APK Builder
echo ========================================
echo.
echo Java:   %JAVA_HOME%
echo Flutter: %FLUTTER_PATH%
echo Project: %PROJECT_PATH%
echo.

:: Verify Java
if not exist "%JAVA_HOME%\bin\java.exe" (
    echo ERROR: Java not found at %JAVA_HOME%
    echo Please edit this script to set correct JAVA_HOME
    pause
    exit /b 1
)

:: Verify Flutter
if not exist "%FLUTTER_PATH%\bin\flutter.bat" (
    echo ERROR: Flutter not found at %FLUTTER_PATH%
    echo Please edit this script to set correct FLUTTER_PATH
    pause
    exit /b 1
)

echo Verifying Flutter setup...
"%FLUTTER_PATH%\bin\flutter.bat" doctor -v

echo.
echo Installing dependencies...
"%FLUTTER_PATH%\bin\flutter.bat" pub get

echo.
echo Building release APK...
set PATH=%JAVA_HOME%\bin;%PATH%
"%FLUTTER_PATH%\bin\flutter.bat" build apk --release

if %errorlevel% equ 0 (
    echo.
    echo ========================================
    echo BUILD SUCCESS!
    echo ========================================
    echo.
    echo APK location:
    echo %PROJECT_PATH%\build\app\outputs\flutter-apk\app-release.apk
    echo.
    echo Install ke perangkat Android:
    echo adb install build\app\outputs\flutter-apk\app-release.apk
    echo.
    pause
) else (
    echo.
    echo ========================================
    echo BUILD FAILED!
    echo ========================================
    echo.
    pause
    exit /b 1
)
