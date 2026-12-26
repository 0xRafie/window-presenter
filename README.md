# Window Presenter

Tampilkan **satu window saja** ke proyektor atau layar HDMI di Linux, seperti share window di Teams atau Zoom.
Window lain, catatan, dan notifikasi tetap hanya terlihat di laptop.

![Tampilan Window Presenter](docs/screenshot.png)

Terinspirasi dari [Presenter Mode](https://github.com/benjones/presenterMode) untuk macOS karya Ben Jones.
Kodenya ditulis dari nol untuk Linux dengan GTK4 dan PipeWire.

## Pasang (Fedora 44)

```bash
sudo dnf install https://github.com/0xRafie/window-presenter/releases/download/v1.0.0/window-presenter-1.0.0-1.fc44.noarch.rpm
```

Lalu buka **Window Presenter** dari menu aplikasi. Untuk menghapusnya: `sudo dnf remove window-presenter`.

## Cara pakai

1. Sambungkan HDMI, lalu di Settings → Displays pilih **Join** (GNOME) atau **Extend** (KDE), bukan Mirror.
2. Klik **Add Window…**, pilih satu window, lalu klik **Share**. Window itu langsung tampil di proyektor.
3. Ulangi untuk window lain yang mungkin mau ditampilkan. Setelah itu, klik gambarnya untuk berpindah.

Window yang ditampilkan boleh tertutup window lain di laptop.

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

- Baru dites di Fedora 44 dengan GNOME, memakai dua layar virtual. KDE belum dites.
- Wayland tidak mengizinkan aplikasi melihat daftar window. Karena itu window dipilih satu per satu lewat dialog
  bawaan desktop, dan namanya muncul sebagai "Window 1" (klik dua kali untuk mengganti nama).
- Jangan minimize window yang sedang ditampilkan, karena gambarnya bisa berhenti.

## Pengembangan

```bash
docker build -t window-presenter-test -f dev/Containerfile dev
docker run --rm -v "$PWD":/src -w /src window-presenter-test python3 -m pytest -q tests
dev/start-gui-test.sh   # GNOME virtual dengan dua layar, lihat dev/desktop.py
```

Tag `v*` membuat rilis baru berisi `.rpm` lewat GitHub Actions.
