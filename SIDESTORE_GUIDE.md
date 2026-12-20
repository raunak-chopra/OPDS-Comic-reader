# Installing Koma on Your iPad Air 4 (Windows + SideStore)

You don't need a Mac or a \$99 Apple Developer account. GitHub Actions compiles `Koma.ipa` on a free macOS runner, and **SideStore** signs & installs it directly on your iPad over Wi-Fi.

---

## Step 1: Build `Koma.ipa` on GitHub (2 minutes)

1. Create a new GitHub repository (public or private) — e.g. `Koma`.
2. From `C:\Users\rauna\Desktop\Projects\Koma`, push this folder to GitHub:
   ```powershell
   git remote add origin https://github.com/<YOUR_USERNAME>/Koma.git
   git push -u origin main
   ```
3. Open your repo on GitHub → click the **Actions** tab → open the **Build Koma IPA (SideStore)** workflow run.
4. Once it finishes (~3–4 minutes), download the **`Koma-iPad-IPA`** artifact and unzip it to get **`Koma.ipa`**.

---

## Step 2: Install SideStore on Your iPad Air 4 (One-Time Setup)

If you don't already have SideStore on your iPad:
1. On your Windows PC, install **AltServer** (from `altstore.io`) and **iTunes + iCloud** (non-Microsoft Store versions) — or use **SideServer** from `sidestore.io`.
2. Connect your iPad Air 4 via USB-C and install **SideStore** + generate your device pairing file following `https://docs.sidestore.io`.
3. Install **WireGuard** (or **StosVPN**) on your iPad as instructed by SideStore so you can refresh apps **over Wi-Fi without ever plugging into your PC again**.

---

## Step 3: Sideload `Koma.ipa` onto Your iPad

1. Send `Koma.ipa` to your iPad (iCloud Drive, Files app, AirDrop, Telegram Saved Messages, or local web transfer).
2. Enable your SideStore VPN on the iPad.
3. Open **SideStore** → **My Apps** → tap **`+`** in the top-left → select **`Koma.ipa`**.
4. SideStore signs and installs **Koma** onto your Home Screen!
5. *(Every 7 days)*: Open SideStore while on Wi-Fi + VPN and tap **Refresh All** (or set up a 1-tap iOS Shortcut automation to auto-refresh).

---

## Step 4: Connect Komga Inside Koma

1. Open **Koma** → tap the **OPDS** tab → tap **`+`**.
2. Enter your Komga details:
   - **Server Name:** `Komga`
   - **Server URL:** e.g. `http://192.168.1.50:25600` (or your Tailscale / reverse-proxy HTTPS URL)
   - **OPDS Path:** `/opds/v1.2/catalog` (pre-filled)
   - **Authentication:** Choose **Username & Password** or **Komga API Key** (`X-API-Key`).
3. Tap **Test Connection** → **Save**.
4. Browse your libraries and tap any issue to **Read Now (Stream)** instantly or **Download for Offline**!
