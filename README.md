# LedgerLens 🔍 (Flutter Edition)

> **A private, local-first personal finance Android app built with Flutter for Indian banking formats.**

Runs entirely on your Android smartphone with a local SQLite database (`sqflite`), strict integer-paise accounting, zero cloud storage by default, and an elegant warm off-black ink dark mode.

---

## 📥 Download & Install APK (Android)

Anyone can install **LedgerLens v1.0.0** directly on an Android phone (Android 6.0+ / API 23+) from this repository:

- **Repo file:** [`releases/LedgerLens-v1.0.0.apk`](releases/LedgerLens-v1.0.0.apk)
- **Direct download link:** [Download LedgerLens-v1.0.0.apk](https://github.com/umang-shukla-07/Money-Tracker/raw/main/releases/LedgerLens-v1.0.0.apk)

### Install steps on phone
1. Open the direct download link above on your Android phone and download `LedgerLens-v1.0.0.apk`.
2. Tap the downloaded file and allow **Install unknown apps** for your browser/file manager if prompted.
3. Open **LedgerLens** and start importing CSV, TXT, Excel (`.xlsx`/`.xls`), or PDF bank statements (including password-protected files), scanning bank SMS alerts, tracking shared expenses in **People**, or adding cash entries with **`+`**.

*(Note: This release APK is currently built with default debug signing so anyone can sideload immediately. When you generate a personal release `.jks` keystore below, export a `.llbak` backup first if upgrading from this build.)*

---

## ⚡ Quickstart

### Prerequisites
- [Flutter SDK](https://flutter.dev/docs/get-started/install) (3.24+)
- Android Studio or VS Code with Flutter extension
- An Android smartphone or emulator

### Run on your Android phone

```bash
# 1. Install Flutter dependencies
flutter pub get

# 2. Run on connected Android device
flutter run

# 3. Build release APK
flutter build apk --release
```
The output APK is generated at:
`build/app/outputs/flutter-apk/app-release.apk`

---

## ☁️ Optional Cloud Sync (Supabase Setup)

LedgerLens includes an optional, **local-first, multi-user sync engine** designed for siblings where each sibling has their own account on their own phone. All data remains stored locally in on-device SQLite, and delta changes sync seamlessly to Supabase with Row Level Security (RLS).

### 1. Database & Table Setup
1. Open your [Supabase Dashboard](https://supabase.com/dashboard).
2. Navigate to the **SQL Editor** tab.
3. Open [`supabase/schema.sql`](supabase/schema.sql) in this repo, paste the contents into the SQL Editor, and click **Run** (or apply incremental files in `supabase/migrations/` in order if upgrading an existing database).
   - Creates `categories`, `merchant_rules`, and `transactions` tables (with `source`, `fingerprint`, `bank_reference`, and unified `review_status` checks).
   - Sets up covering FK indexes and sync indexes on `(user_id, updated_at DESC)`.
   - Enables optimized Row Level Security (RLS) guaranteeing strict data isolation between sibling user accounts.

### 2. Sibling User Creation
1. In the Supabase Dashboard, go to **Authentication -> Users**.
2. Click **Add user -> Create user**.
3. Create an account for each sibling (e.g. `sibling1@example.com`, `sibling2@example.com`) with a password.
   - *Note*: There is no in-app sign-up screen; accounts are provisioned securely by the project administrator in the dashboard.

### 3. Connect the Flutter App
1. Open **Settings** in LedgerLens on each sibling's phone.
2. Under **Cloud Sync (Supabase)**, tap **Setup URL**:
   - **Project URL**: `https://<your-project-id>.supabase.co`
   - **Public Anon Key**: Paste your `anon` / `publishable` public key from **Project Settings -> API**.
   - *(Never enter the `service_role` secret key into the app!)*
3. Enter the sibling's email and password, then tap **Sign In to Sync**.
4. Local-profile offline transactions stay isolated until you explicitly opt in to import them into your account.

### Sync Features:
- **Last-Write-Wins (LWW)**: Automatic conflict resolution based on UTC timestamp.
- **Offline Resilient**: Changes made while offline accumulate in a local queue and push upon reconnection.
- **Data Isolation**: Database queries and Supabase RLS strictly filter on `user_id = auth.uid()`. One sibling cannot read or mutate another sibling's data.
- **Cloud Deletion Safety**: Deleting cloud data retains local rows marked `local-only` (`sync_enabled = 0`) so deleted cloud records never silently re-upload.

---

## 🔐 Encrypted Local Backups (Phase 3)

- **Export:** Go to **Settings → Storage & System → Export Encrypted Backup**. LedgerLens checkpoints the SQLite WAL, encrypts `ledgerlens.db` client-side with **PBKDF2-HMAC-SHA256 (100,000 iterations) + AES-256-GCM**, and opens the Android system share sheet with a `.llbak` file.
- **Restore:** Go to **Settings → Storage & System → Restore Encrypted Backup**, select your `.llbak` file, and enter the passphrase. LedgerLens verifies the AEAD authentication tag and validates the SQLite schema in a staging file before replacing the live database (automatically running `sqflite` `onUpgrade` migrations if restoring an older schema version).

---

## 📲 Daily Input: Quick-Add & Android SMS Alerts (Phase 4)

- **Quick-Add (`+`):** Tap the floating **`+`** button on the **Dash** or **Txns** tab to log manual/cash expenses or income with live category auto-suggestions.
- **On-Device Bank SMS Ingestion (Android):** Tap **Settings → Bank SMS Alerts → Scan SMS**. LedgerLens requests runtime `READ_SMS`, parses HDFC, SBI, ICICI, and Axis debit/credit alerts locally on-device (ignoring OTPs/promos/declined alerts), tags them **`From SMS`**, deduplicates against imported bank statements on `(amount, date, merchant)`, and routes low-confidence entries to the **Review Queue**.

---

## 🚀 Release Signing & GitHub Actions CI (Phase 5)

Never commit `.jks`, `.keystore`, or `android/key.properties` files to Git (`.gitignore` excludes them automatically).

### 1. Generate a Release Keystore (Once Locally)
Run outside the repository directory (for example in `~/.android/`):

```bash
keytool -genkey -v \
  -keystore ~/.android/ledgerlens-release.jks \
  -alias ledgerlens \
  -keyalg RSA \
  -keysize 2048 \
  -validity 10000
```

### 2. Encode the Keystore to Base64
On Linux/macOS:

```bash
base64 -w 0 ~/.android/ledgerlens-release.jks
```
*(On macOS use `base64 -i ~/.android/ledgerlens-release.jks | tr -d '\n'`.)*

### 3. Add GitHub Repository Secrets
In your GitHub repository, open **Settings → Secrets and variables → Actions → New repository secret** and add:

| Secret Name | Value |
|---|---|
| `KEYSTORE_BASE64` | Base64 string output from step 2 |
| `ALIAS` | Key alias used in step 1 (e.g. `ledgerlens`) |
| `STORE_PASSWORD` | Keystore store password |
| `KEY_PASSWORD` | Key password (optional if identical to `STORE_PASSWORD`) |

### 4. Automated Signed Release Build
On every push to `main` (or manual `workflow_dispatch`), [`.github/workflows/build-apk.yml`](.github/workflows/build-apk.yml):
1. Installs `libsqlite3-dev`, runs `flutter analyze`, and runs all `flutter test` suites.
2. Decodes `KEYSTORE_BASE64` into an ephemeral runner keystore + `android/key.properties`.
3. Builds `flutter build apk --release`, deletes the ephemeral keystore files (`if: always()`), and uploads **`LedgerLens-Flutter-Release-APK`**.

### Optional Local Signed Build
Create `android/key.properties` locally (git-ignored):

```properties
storePassword=your-store-password
keyPassword=your-key-password
keyAlias=ledgerlens
storeFile=/home/youruser/.android/ledgerlens-release.jks
```
Then run `flutter build apk --release`.

---

## 📱 App Features & Screens

1. **Dashboard (`lib/screens/dashboard_screen.dart`)**: Net cashflow, Income, Expenses, Savings Rate, Quick Actions (**Upload**, **People**, **Review**, **Ask AI**), category breakdown, and recent transactions.
2. **Transactions (`lib/screens/transactions_screen.dart`)**: Real-time search, amount/income filters, category editing, deletion, and **`From SMS` / `Manual`** badges.
3. **People & Shared (`lib/screens/people_screen.dart`)**: Track money lent/borrowed per person, create expense groups, split bills equally or by custom shares, record settlements, and view history.
4. **Review Queue (`lib/screens/review_screen.dart`)**: Quarantined low-confidence & potential duplicate transactions with 1-tap Confirm or Recategorize.
5. **Insights (`lib/screens/insights_screen.dart`)**: Weekly Outflow trend bar chart and financial insights.
6. **Ask Your Money (`lib/screens/ask_screen.dart`)**: Gemini AI natural-language queries with local rules-only fallback.
7. **Import Statement (`lib/screens/upload_screen.dart`)**: On-device CSV/TXT import for **HDFC, SBI, ICICI, Axis, Kotak, Generic** plus explicit **Demo Mode**.
8. **Settings (`lib/screens/settings_screen.dart`)**: Supabase sync, Encrypted Backup Export/Restore, On-Device Bank SMS Scanner, Biometric Lock, `FLAG_SECURE`, Gemini key management, and Data Wipe controls.
