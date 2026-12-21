# StreakWok Midtrans Proxy (Cloudflare Workers)

Backend serverless gratis (tanpa kartu kredit & tanpa Firebase Blaze) supaya **Midtrans Server Key tidak pernah disimpan di APK atau `SharedPreferences`**.

## Endpoint

| Method | Path | Fungsi |
| :--- | :--- | :--- |
| `GET` | `/health` | Cek status Worker & mode (`sandbox` / `production`) |
| `POST` | `/create-transaction` | Verifikasi Firebase ID Token, tentukan harga di server (`29000` / `199000`), buat transaksi Snap, simpan order di `payment_orders/{orderId}` |
| `POST` | `/midtrans-webhook` | Verifikasi `signature_key` (`SHA-512`), cocokkan nominal, aktifkan `isPro = true` di Firestore (`users` & `groups`) |
| `GET` | `/order-status?order_id=...` | Verifikasi kepemilikan order (anti-IDOR) dan sinkron status ke Midtrans jika webhook belum masuk |

## Langkah Deploy

1. **Login Cloudflare (gratis, tanpa kartu kredit):**
   ```powershell
   cd backend/midtrans-worker
   npx wrangler login
   ```

2. **Ambil Service Account dari Firebase:**
   - Buka Firebase Console -> **Project Settings** -> **Service accounts** -> **Generate new private key**.
   - Simpan file JSON sementara di luar repo (jangan di-commit).
   - Dari JSON tersebut, catat `client_email` dan `private_key`.

3. **Simpan Secret di Cloudflare Workers:**
   ```powershell
   npx wrangler secret put MIDTRANS_SERVER_KEY
   npx wrangler secret put FIREBASE_CLIENT_EMAIL
   npx wrangler secret put FIREBASE_PRIVATE_KEY
   ```
   - `MIDTRANS_SERVER_KEY`: isi `SB-Mid-server-...` dari Midtrans Sandbox (**Settings > Access Keys**).
   - `FIREBASE_CLIENT_EMAIL`: nilai `client_email` dari JSON.
   - `FIREBASE_PRIVATE_KEY`: nilai `private_key` dari JSON (termasuk `-----BEGIN PRIVATE KEY-----` dan `-----END PRIVATE KEY-----`).

4. **Deploy Worker:**
   ```powershell
   npx wrangler deploy
   ```
   Catat URL yang keluar, misalnya:
   `https://streakwok-midtrans-proxy.<subdomain>.workers.dev`

5. **Pasang Webhook di Midtrans Sandbox:**
   - Buka Dashboard Midtrans Sandbox -> **Settings > Configuration**.
   - Isi **Payment Notification URL** dengan:
     `https://streakwok-midtrans-proxy.<subdomain>.workers.dev/midtrans-webhook`

6. **Build / Run Flutter dengan URL Backend (tanpa Server Key):**
   ```powershell
   flutter run --dart-define=MIDTRANS_BACKEND_URL=https://streakwok-midtrans-proxy.<subdomain>.workers.dev
   ```
   Atau untuk APK rilis:
   ```powershell
   flutter build apk --release --dart-define=MIDTRANS_BACKEND_URL=https://streakwok-midtrans-proxy.<subdomain>.workers.dev
   ```

7. **Hardening Firestore Rules (setelah Worker aktif):**
   Setelah backend jalan dan sudah dites end-to-end, kamu bisa memperketat `firestore.rules` agar klien tidak bisa mengubah `isPro` dari `false` ke `true` secara langsung (Worker tetap bisa karena pakai Service Account):
   - Di `match /users/{userId}`: pastikan `!('isPro' in request.resource.data) || request.resource.data.isPro == false || (resource != null && resource.data.isPro == true)`
   - Di `match /groups/{inviteCode}`: pastikan klien tidak bisa menaikkan `members[uid].isPro` dari `false` ke `true`.

## Testing Lokal

```powershell
cd backend/midtrans-worker
npm test
```
