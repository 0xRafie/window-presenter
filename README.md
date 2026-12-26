# Window Presenter

Tampilkan **satu window saja** ke proyektor atau layar HDMI di Linux, seperti share window di Teams atau Zoom.
Window lain, catatan, dan notifikasi tetap hanya terlihat di laptop.

Terinspirasi dari [Presenter Mode](https://github.com/benjones/presenterMode) untuk macOS karya Ben Jones.
Kodenya ditulis dari nol untuk Linux.

## Pasang (Fedora)

```bash
sudo dnf install ./window-presenter-1.0.0-1.fc44.noarch.rpm
```

Lalu buka **Window Presenter** dari menu aplikasi.

## Cara pakai

1. Sambungkan HDMI, lalu di Settings → Displays pilih **Join** (GNOME) atau **Extend** (KDE), bukan Mirror.
2. Klik **Choose Windows…** dan pilih window yang mungkin mau ditampilkan. Di GNOME bisa pilih beberapa sekaligus.
3. Window pertama langsung tampil di proyektor. Klik gambar window lain untuk ganti.

| Tombol | Keyboard | Fungsi |
|---|---|---|
| Gambar window | `1`–`9` | Tampilkan window itu |
| Present | | Buka atau tutup tampilan proyektor |
| Black | `B` | Layar hitam sementara |
| Freeze | `F` | Tahan gambar terakhir |
| Flip | | Balik kiri-kanan |
| Rekam | | Simpan yang dilihat penonton, plus mikrofon, ke folder Videos (`.webm`) |

Kamera USB muncul di daftar sebelah kiri dan bisa ditampilkan juga.

## Batasan

- Di Wayland, aplikasi tidak boleh melihat daftar window. Karena itu pemilihan window selalu lewat dialog
  bawaan desktop, dan namanya muncul sebagai "Window 1" (klik dua kali untuk mengganti nama).
- Jangan minimize window yang sedang ditampilkan, karena gambarnya bisa berhenti.

## Pengembangan

```bash
docker build -t window-presenter-test -f dev/Containerfile dev
docker run --rm -v "$PWD":/src -w /src window-presenter-test python3 -m pytest -q tests
```
