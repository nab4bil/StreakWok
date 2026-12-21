# StreakWok (Streak Workout)

Aplikasi mobile pelacak kebiasaan latihan kalistenik berbasis Flutter yang menggabungkan program latihan 30 hari, validasi pose dan penghitungan repetisi secara real-time di perangkat (Google ML Kit Pose Detection), gamifikasi streak grup berbasis Cloud Firestore, serta simulasi upgrade akun Pro melalui Midtrans Sandbox.

---

## Fitur Utama

- **Autentikasi & Profil Pengguna**: Login dengan Google Sign-In + Firebase Auth, validasi nama tampilan (2–25 karakter, filter nama sistem terlarang), unggah foto profil terkompresi (validasi magic bytes JPG/PNG/WebP) dengan fallback foto Google, serta isolasi data progres per akun.
- **Program Latihan 30 Hari**: Kalender 30 hari terstruktur (termasuk 7 hari istirahat pada hari ke-4, 8, 12, 16, 20, 24, dan 28) dengan 3 tingkat kesulitan (`Beginner`, `Intermediate`, `Advanced`) dan riwayat latihan pribadi.
- **Sesi Workout & AI Pose Detection (On-Device)**:
  - Mendukung 6 gerakan: **Push-up**, **Squat**, **Sit-up**, **Plank**, **Lunges**, dan **Leg Raises**.
  - Adaptive landmark smoothing, anti-glitch filter, dan subject tracking lock.
  - Status kamera real-time (`Loading camera...`, `No one in frame`, `Low light / body cut off`, `Body detected`), panduan framing otomatis, switch kamera depan/belakang, tombol Pause manual, auto-pause lifecycle, rest timer, dan musik latar looping (BGM) dengan tombol mute/unmute.
  - Penanganan izin kamera ditolak sementara vs permanen (tombol **Open App Settings**).
  - Build rilis menegakkan validasi form gerakan nyata tanpa tombol bypass manual/skip.
- **Manajemen Grup & Streak Bersama**:
  - Buat grup baru (kode undangan otomatis 7 karakter format `WOK-123`) dan gabung grup dengan validasi terpadu.
  - Kapasitas & kuota restore otomatis mengikuti tier grup secara dinamis (**Free**: maks 4 anggota, 3 saves/bulan; **Pro**: maks 10 anggota, 5 saves/bulan) dan tersinkron ke seluruh anggota grup.
  - Status streak eksplisit (`Active`, `Waiting on teammates`, `Needs Restore`, `Broken`) disertai hitung mundur tenggat waktu **1:00 PM (13:00)**, badge status anggota (`Done` / `Not yet`), serta bottom sheet daftar anggota penuh di Dashboard.
  - Otorisasi khusus Leader untuk mengubah difficulty & mengeluarkan anggota (`kick`), plus jeda 7 hari setelah keluar/dikeluarkan dari grup.
- **Upgrade StreakWok Pro (Midtrans Sandbox)**: Pemilihan paket Monthly (Rp 29.000) / Yearly (Rp 199.000) melalui Midtrans Snap Sandbox WebView dan verifikasi status transaksi.
- **Bantuan & Informasi Aplikasi**: Halaman **Help & FAQ** (panduan kamera per gerakan, aturan streak, tenggat 1:00 PM, jatah bulanan, dan jeda 7 hari) yang dapat diakses dari Profil maupun ikon `?`, serta halaman **About StreakWok**.

---

## Unduh APK

APK rilis terbaru dapat diunduh melalui halaman **GitHub Releases**:
https://github.com/nab4bil/StreakWok/releases

---

## Getting Started

### Prerequisites
- Android Smartphone (Android 6.0 / `minSdk 23` atau lebih baru) atau Android Emulator
- Flutter SDK (`>= 3.0.0 < 4.0.0`) & Dart SDK
- Java 11 & Android SDK (`compileSdk 36`, NDK `27.0.12077973`)
- Konfigurasi Firebase Android (`android/app/google-services.json`)

### Installation & Run
1. Clone repositori dan pindah ke branch `flutter`:
   ```bash
   git clone https://github.com/nab4bil/StreakWok.git
   cd StreakWok
   git checkout flutter
   ```
2. Install dependensi:
   ```bash
   flutter pub get
   ```
3. Jalankan aplikasi ke perangkat / emulator:
   ```bash
   flutter run
   ```
4. *(Opsional)* Build APK rilis:
   ```bash
   flutter build apk --release
   ```
   Untuk pengujian Midtrans Sandbox tanpa dialog input Server Key di dalam aplikasi, tambahkan `--dart-define=MIDTRANS_SERVER_KEY=SB-Mid-server-...`.

### Testing & Static Analysis
```bash
flutter analyze --no-fatal-infos
flutter test
```
Seluruh **14 berkas uji** (`109` unit & widget test) berada di direktori `test/`.

---

## Struktur Proyek

```text
lib/
├── core/                  # Constants, navigation transition, services (Firebase, Midtrans, Progress, Permissions), utils, widgets
├── features/
│   ├── auth/              # Login Google Sign-In & onboarding profil/difficulty
│   ├── dashboard/         # Program 30 hari & kartu status grup
│   ├── group/             # Detail grup, join/create, manage members, group history
│   ├── help/              # Halaman Help & FAQ
│   ├── history/           # Riwayat latihan & statistik pribadi
│   ├── navigation/        # MainNavigationScreen (4 tab + cloud sync orchestration)
│   ├── pose_detection/    # ML Kit pose detector, converter, smoother, subject tracker, analyzer, skeleton painter
│   ├── profile/           # Profil, foto profil, upgrade Pro, Midtrans checkout, About StreakWok
│   ├── streak/            # Engine aturan streak grup
│   └── workout_session/   # Layar sesi latihan aktif, kamera, rest timer, pause, summary
└── main.dart
```

---

## Tech Stack

- **Mobile Framework**: Flutter (Dart)
- **Backend & Auth**: Firebase Auth, Cloud Firestore, Google Sign-In (`firestore.rules` tersedia di root repositori)
- **Computer Vision**: Google ML Kit Pose Detection (`google_mlkit_pose_detection`) & `camera`
- **Payment (Sandbox)**: Midtrans Snap Sandbox API (`http` & `webview_flutter`)
- **Local Storage & Utilities**: `shared_preferences`, `intl`, `google_fonts`, `image_picker`
- **Audio & Visual**: `lottie` & `audioplayers`

---

## Dokumentasi Terkait

- Software Design Document: [`docs/SDD_StreakWok.md`](docs/SDD_StreakWok.md)
- Aturan Keamanan Cloud Firestore: [`firestore.rules`](firestore.rules)

---

## Catatan Keamanan

Integrasi Midtrans pada repositori ini ditujukan untuk **pengujian Sandbox / demo akademik**. Sebelum rilis produksi ke publik, pemanggilan Snap API dan verifikasi webhook (`signature_key`) perlu dipindahkan ke backend server atau Cloud Functions agar Server Key tidak pernah disimpan di sisi client.

---

## Video Demo

Video demo aplikasi dapat diakses melalui tautan berikut:
https://youtu.be/Uq-pS1367vs

---

## Authors

- Tim Pengembang StreakWok
