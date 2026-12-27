# Day Trader Android

Flutter starter app for day-trading workflow:

- live delayed quotes from Yahoo Finance
- watchlist scanner
- entry / stop / target plan
- position sizing from max loss
- risk gate
- Alpaca ticket review with explicit confirmation UI

## Current limits

- Flutter SDK is not installed on this machine, so build/test was not run here.
- Yahoo Finance data is unofficial and delayed. Do not treat it as execution-grade data.
- Alpaca order submission is intentionally not connected. The app shows and confirms a ticket, but sends no live order.
- Never place Alpaca keys in Flutter source, APK assets, chat, or client-side storage.

## Run

Install Flutter, then from this directory:

```bash
flutter pub get
flutter run
```

For Android internet access, add this line inside `android/app/src/main/AndroidManifest.xml` if it is missing:

```xml
<uses-permission android:name="android.permission.INTERNET" />
```

## Safe Alpaca architecture

Use a backend between this app and Alpaca:

```text
Flutter app -> authenticated backend -> Alpaca API
```

Backend requirements:

1. Store `APCA_API_KEY_ID` and `APCA_API_SECRET_KEY` in a secret manager.
2. Keep paper and live base URLs separate.
3. Require user authentication and server-side authorization.
4. Re-run risk checks on the server using fresh prices.
5. Accept only a structured order schema; ignore client-provided account identity.
6. Require an explicit confirmation nonce for the exact symbol, quantity, entry, stop, and target.
7. Default to paper trading. Add live mode only behind a separate server-side feature flag.
8. Log order IDs and verdicts, never API secrets.

The mobile app must not call Alpaca directly. APKs can be reverse engineered.
