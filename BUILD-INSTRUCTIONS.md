# Build & Install Day Trader APK

## Metode 1: Gunakan script batch (Windows)

Buka Command Prompt di folder project dan jalankan:

```cmd
cd C:\Users\SNW1N\day-trader-android
build-apk.bat
```

Script akan:
1. Verifikasi Java dan Flutter terpasang
2. Install dependencies
3. Build APK release
4. Tampilkan lokasi APK final

## Metode 2: Manual (PowerShell atau CMD)

```cmd
cd C:\Users\SNW1N\day-trader-android

set JAVA_HOME=C:\Program Files\Microsoft\jdk-17.0.21.103-hotspot
set PATH=%JAVA_HOME%\bin;%PATH%

C:\src\flutter\bin\flutter.bat pub get
C:\src\flutter\bin\flutter.bat build apk --release
```

## Lokasi APK hasil build

```
C:\Users\SNW1N\day-trader-android\build\app\outputs\flutter-apk\app-release.apk
```

## Install ke Android

**Prasyarat**: Koneksi USB ke perangkat atau emulator Android, dengan USB debugging aktif.

```cmd
C:\Users\SNW1N\Downloads\Compressed\platform-tools\adb install build\app\outputs\flutter-apk\app-release.apk
```

Atau di PowerShell:

```powershell
& "C:\Users\SNW1N\Downloads\Compressed\platform-tools\adb" install build\app\outputs\flutter-apk\app-release.apk
```

## Troubleshoot

- **Java not found**: Pastikan `C:\Program Files\Microsoft\jdk-17.0.21.103-hotspot\bin\java.exe` ada. Edit script jika path berbeda.
- **Flutter not found**: Pastikan `C:\src\flutter\bin\flutter.bat` ada.
- **Build timeout**: Tingkatkan timeout di build-apk.bat atau jalankan manual.
- **ADB not found**: Pastikan `C:\Users\SNW1N\Downloads\Compressed\platform-tools\adb.exe` ada atau update PATH.
