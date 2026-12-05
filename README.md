# NetSpeed ⚡

App menu bar macOS yang ringan untuk memantau koneksi internet. Dibuat native dengan Swift, tanpa Xcode, dan dipasang cukup dengan **1 perintah**.

```
↑18K ↓3K
```

## Fitur

- **↑↓ Kecepatan live** upload dan download di menu bar (K = KB/s, M = MB/s)
- **🏓 Ping monitor** ke Cloudflare (1.1.1.1), otomatis pindah ke Google (8.8.8.8), plus packet loss dari 20 ping terakhir
- **🔔 Notifikasi** saat internet putus dan saat kembali online (lengkap dengan lama putusnya)
- **📶 Info Wi-Fi lengkap:** nama jaringan, standar (Wi-Fi 4/5/6/7: n/ac/ax/be), band 2.4/5/6 GHz, channel, lebar channel, sinyal (dBm), SNR, link rate
- **🖥 IP lokal & publik**, klik untuk langsung copy
- **⚡ Speed test dengan speedometer animasi**, memakai `networkQuality` bawaan macOS
- **📲 Pop-up kecepatan AirDrop** dengan grafik live setiap kirim atau terima file
- Auto-start saat Mac menyala, tanpa ikon di Dock

## Syarat

- macOS 14 (Sonoma) atau lebih baru
- Command Line Tools (berisi Swift compiler). Kalau belum ada:
  ```bash
  xcode-select --install
  ```

## Cara pasang

1. Download [`netspeed-install.sh`](netspeed-install.sh)
2. Buka Terminal, lalu jalankan:
   ```bash
   bash ~/Downloads/netspeed-install.sh
   ```
3. Izinkan **Notifikasi** dan **Lokasi** saat diminta.
   Izin Lokasi diwajibkan macOS hanya untuk membaca nama Wi-Fi. Lokasi kamu tidak disimpan atau dikirim ke mana pun.

Untuk update, cukup jalankan perintah yang sama dengan versi script terbaru.

## Cara pakai

- Klik angka di menu bar untuk melihat detail internet, Wi-Fi, dan IP
- **⚡ Run Speed Test** (⌘S) untuk membuka speedometer
- **📲 Pop-up kecepatan AirDrop** bisa dinyalakan atau dimatikan dari menu

## Uninstall

```bash
bash ~/Downloads/netspeed-install.sh uninstall
```

## Catatan

- Standar Wi-Fi yang terbaca dibatasi oleh hardware Mac. Contohnya MacBook Air M1 maksimal Wi-Fi 6 (ax), meskipun router-nya Wi-Fi 7.
- Pop-up AirDrop memantau interface `awdl0`, yang juga dipakai Sidecar, Universal Control, dan AirPlay. Pop-up bisa muncul saat fitur itu dipakai dengan trafik di atas 200 KB/s.
- Script ini mengompilasi app di Mac kamu sendiri ke `~/Applications/NetSpeed.app`. Baca isinya dulu sebelum menjalankan, seperti script apa pun dari internet.

---
Made with Claude as a Decision Support
