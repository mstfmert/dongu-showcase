# Döngü: privacy-first period and pregnancy tracker for Android

![Döngü feature graphic](screenshots/feature-graphic.png)

Döngü is an Android-first women's health app for period tracking, trying to conceive and pregnancy. It is built around one rule: **the user's health data belongs to the user.** You don't need an account. The app has no ads and no third-party analytics. Data is encrypted on the phone, and the app works fully offline. Optional sync is end-to-end encrypted, and the server cannot read it.

This repository is a **showcase**. It contains screenshots, the architecture and security design, and selected source files with their tests. The full source code is kept in a private repository and is available to potential clients on request.

---

## Screenshots

| | | | |
|---|---|---|---|
| ![](screenshots/01.png) | ![](screenshots/02.png) | ![](screenshots/03.png) | ![](screenshots/04.png) |
| ![](screenshots/05.png) | ![](screenshots/06.png) | ![](screenshots/07.png) | ![](screenshots/08.png) |

---

## Highlights

| Area | What was built |
|---|---|
| **Encrypted local storage** | SQLCipher (AES-256) database through Drift/SQLite. A random 256-bit key is generated on the first launch and stored in the Android Keystore. The app refuses to store data if encryption is unavailable. |
| **End-to-end encrypted sync** | Zero-knowledge protocol: all keys are derived on the phone from a recovery key (HKDF-SHA256). Data is compressed and sealed with AES-256-GCM before upload. The server sees only a random account ID and encrypted blobs. No email, phone number or name is ever collected. |
| **Encrypted partner sharing** | The user can share a read-only, encrypted snapshot with a partner by sending a share ID and a read token. The server can't read the snapshot, and a wrong token looks the same as a missing share. |
| **Encrypted backups** | Password-protected export/import: AES-256-GCM, with keys derived by PBKDF2-HMAC-SHA256 at OWASP-recommended iterations, in a versioned file format. |
| **App lock and secure vault** | PIN and biometric lock. The PIN is stored as a salted PBKDF2 hash in the Keystore, and failed attempts are throttled. A separate notes vault is encrypted with its own PIN-derived key. |
| **Offline-first** | Every feature works without a network. Local notifications are scheduled on the device and include discreet, user-defined notification text. |
| **Privacy by design** | No ads, no tracking or analytics SDKs, and one-step deletion of all data. "Where is your data?" explains the model in plain language. |
| **Self-hosted backend** | Node.js sync server behind Caddy, run with Docker Compose. It applies rate limiting, never writes IP addresses to disk, uses constant-time secret comparison and serves `no-store` responses. |
| **Quality** | 360+ app tests (unit, widget, integration, fuzz and data-safety tests) plus 40+ server tests. Copy rules are enforced by lint tests. A release build is prepared for Google Play. |

---

## Architecture

```mermaid
flowchart LR
  subgraph Phone["Android phone"]
    UI["UI (features/)"] --> State["Riverpod state"]
    State --> Domain["Domain logic<br/>prediction engine, mode state machine,<br/>notification planner"]
    State --> Data["Data layer<br/>Drift + SQLCipher (AES-256)"]
    Data --> KS["Android Keystore<br/>(DB key, PIN hash)"]
    State --> Sync["Sync service"]
    Sync --> Crypto["HKDF key derivation<br/>AES-256-GCM sealing"]
  end
  Crypto -- "encrypted blobs only" --> Server["Node.js sync server<br/>(zero-knowledge)"]
  Server -- "encrypted share" --> Partner["Partner's phone"]
```

```
lib/
  domain/     Pure business logic (no Flutter dependency, fully unit-tested)
  data/       Encrypted database, undo log, backup codec
  services/   Notifications, lock, sync, export
  app/        State providers, routing, theme
  features/   Screens
  l10n/       Localized strings (Turkish and English); no hard-coded UI text
```

See [docs/sync-protocol.md](docs/sync-protocol.md) for the full end-to-end encrypted sync design.

---

## Code samples in this repository

| File | What it shows |
|---|---|
| [`code-samples/lib/connection.dart`](code-samples/lib/connection.dart) | Opening the SQLCipher database with a Keystore-held key, failing safely if encryption is unavailable |
| [`code-samples/lib/sync_crypto.dart`](code-samples/lib/sync_crypto.dart) | Recovery key, HKDF key derivation, AES-GCM sealed packages for E2E sync |
| [`code-samples/lib/backup_codec.dart`](code-samples/lib/backup_codec.dart) | Versioned, password-encrypted backup format (PBKDF2 + AES-256-GCM) |
| [`code-samples/lib/lock_service.dart`](code-samples/lib/lock_service.dart) | PIN/biometric lock with salted hashing and attempt throttling |
| [`code-samples/lib/notes_vault.dart`](code-samples/lib/notes_vault.dart) | A separately encrypted vault with its own PIN-derived key |
| [`code-samples/lib/prediction_engine.dart`](code-samples/lib/prediction_engine.dart) | Cycle prediction that always reports a range and a confidence level |
| [`code-samples/test/`](code-samples/test/) | Tests for the files above |

---

## Tech stack

**Mobile:** Flutter / Dart, Android (Kotlin, Gradle), Riverpod, go_router, Drift, SQLCipher, `cryptography` (AES-GCM, HKDF, PBKDF2), flutter_secure_storage (Android Keystore), local_auth, flutter_local_notifications, home-screen widgets, PDF reports, in-app purchases

**Backend:** Node.js, Docker, Caddy

**Process:** written architecture decision records, a research-driven product plan, automated tests and a release pipeline for Google Play

---

## About the developer

I build mobile and web apps, with a focus on privacy, security and reliable offline behaviour. I'm available for freelance and contract work and **can take on any kind of app development**: Android and cross-platform mobile apps, backends and APIs, automation and AI integrations.

I prefer written communication (chat, email, issues and specs) and write fluent English.

---

© All rights reserved. This code is published for portfolio review only. Please contact me before reusing any part of it.
