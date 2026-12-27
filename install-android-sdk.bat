@echo off
setlocal enabledelayedexpansion

echo.
echo ========================================
echo Android SDK Installer for Day Trader
echo ========================================
echo.

set SDK_ROOT=%LOCALAPPDATA%\Android\Sdk
set CMDLINE_TOOLS_URL=https://dl.google.com/android/repository/commandlinetools-win-11076708_latest.zip
set CMDLINE_TOOLS_ZIP=%TEMP%\cmdline-tools.zip
set CMDLINE_TOOLS_DIR=%SDK_ROOT%\cmdline-tools\latest

echo Target SDK location: %SDK_ROOT%
echo.

if exist "%SDK_ROOT%\platforms\android-34" (
    echo Android SDK already installed at %SDK_ROOT%
    echo Skipping download.
    goto :configure
)

echo Creating SDK directories...
mkdir "%SDK_ROOT%\cmdline-tools" 2>nul

echo.
echo Downloading Android command-line tools...
echo URL: %CMDLINE_TOOLS_URL%
powershell -Command "& {[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; Invoke-WebRequest -Uri '%CMDLINE_TOOLS_URL%' -OutFile '%CMDLINE_TOOLS_ZIP%'}"

if not exist "%CMDLINE_TOOLS_ZIP%" (
    echo ERROR: Download failed
    pause
    exit /b 1
)

echo Extracting command-line tools...
powershell -Command "Expand-Archive -Path '%CMDLINE_TOOLS_ZIP%' -DestinationPath '%SDK_ROOT%\cmdline-tools' -Force"
move "%SDK_ROOT%\cmdline-tools\cmdline-tools" "%CMDLINE_TOOLS_DIR%" 2>nul

del "%CMDLINE_TOOLS_ZIP%"

echo.
echo Installing Android SDK Platform 34 and build-tools...
echo This will accept all licenses automatically.
echo.

set JAVA_HOME=C:\Program Files\Microsoft\jdk-17.0.21.103-hotspot
set PATH=%JAVA_HOME%\bin;%PATH%

(echo y) | "%CMDLINE_TOOLS_DIR%\bin\sdkmanager.bat" --sdk_root="%SDK_ROOT%" "platform-tools" "platforms;android-34" "build-tools;34.0.0"

if %errorlevel% neq 0 (
    echo.
    echo ERROR: SDK installation failed
    pause
    exit /b 1
)

:configure
echo.
echo Configuring Flutter project...
set PROJECT_LOCAL_PROPS=C:\Users\SNW1N\day-trader-android\android\local.properties

(
    echo sdk.dir=%SDK_ROOT:\=\\%
    echo flutter.sdk=C:\\src\\flutter
    echo flutter.buildMode=release
    echo flutter.versionName=0.1.0
    echo flutter.versionCode=1
) > "%PROJECT_LOCAL_PROPS%"

echo.
echo ========================================
echo Android SDK Ready!
echo ========================================
echo.
echo Location: %SDK_ROOT%
echo.
echo Next step: Run build-apk.bat to build the APK
echo.
pause
