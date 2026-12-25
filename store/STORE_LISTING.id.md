# Wren: listing Play Store (id-ID)

Aplikasi ini bernama Jeansh sampai Desember 2026. Hanya yang ada di Wren 2.0
yang disebut, dan pemilik menyetujui teksnya sebelum diterbitkan.
Deskripsi lengkap dibuka dengan pola And–But–Therefore, lalu daftar fitur.
`.github/workflows/store-listing.yml` mengirim ketiga teks di bawah ke
Google Play.

## Nama aplikasi (maks. 30 karakter)

Wren: Agen AI & Terminal SSH

## Deskripsi singkat (maks. 80 karakter)

Agen AI di server Anda, pakai langganan sendiri, dijawab dari ponsel

## Deskripsi lengkap (maks. 4000 karakter)

Anda sudah membayar langganan AI, dan kode Anda sudah ada di mesin sendiri. Laptop, dev box, atau VPS Anda yang bekerja, sementara agen AI membaca, mengubah, dan menguji kode.

Tapi agen langsung berhenti begitu butuh Anda. Permintaan izinnya menunggu di layar yang Anda tinggalkan, keyboard ponsel tidak punya Esc atau Ctrl, dan sinyal yang putus ikut memutus sesinya.

Karena itu Wren menaruh agen AI dan terminal Anda di saku, dengan langganan yang sudah Anda punya. Pantau agen dari ponsel atau tablet, jawab pertanyaannya dengan sekali ketuk, dan saat perlu memeriksa sendiri, buka terminal SSH sungguhan, file, dan port server di aplikasi yang sama.

Pakai langganan Anda sendiri
• Tanpa paket Wren untuk agen, tanpa API key, tanpa tagihan tambahan: agen berjalan dengan paket AI yang sudah Anda bayar (saat ini: Claude Pro atau Max)
• Agen berjalan di server Anda, di samping kode Anda: ponsel menjangkaunya lewat SSH, tanpa server Wren di tengah

Agen AI
• Ngobrol dengan agen AI yang berjalan di server mana pun yang bisa Anda SSH
• Jawab permintaan izinnya dari ponsel: izinkan atau tolak
• Lihat sekilas agen mana yang sedang bekerja, menunggu Anda, atau sudah selesai
• Pesan chat yang belum sampai disimpan di ponsel dan dicoba ulang, tidak pernah terkirim dua kali

Terminal
• Tab untuk setiap sesi, beberapa per host; tekan lama sebuah tab untuk menggandakan sesi
• Panel split tmux asli, dinyalakan per host. Wren juga menemukan tmux di luar PATH bawaan, seperti yang dipasang Homebrew di Mac
• Bilah tombol berisi Ctrl, Alt, Esc, Tab, dan panah: atur urutannya, hapus tombol, atau tambahkan tombol sendiri di Pengaturan
• Magic key: tombol Enter melayang yang membuka dua cincin tombol di bawah jempol Anda (panah, Esc, Tab, Ctrl+C, dan lainnya), dan bersembunyi di tepi layar saat dilempar ke sana
• Ctrl+ketuk sebuah path untuk membukanya, atau sebuah tautan untuk membukanya di tab web di samping shell
• Mode terang, gelap, atau ikuti sistem, dengan tema Dracula, Nord, Gruvbox, Solarized, Catppuccin, Tokyo Night, dan One Dark untuk aplikasi dan terminal
• Font terminal: Cascadia Mono, Cascadia Code, CaskaydiaCove Nerd Font, JetBrains Mono, dan Fira Code, dengan ukuran sesuai selera

File
• Pohon file untuk setiap server, mulai dari folder pilihan Anda
• Buka folder di terminal, atau biarkan terminal mengikuti folder yang Anda ketuk
• Editor kode dengan nomor baris, warna sintaks, cari dan ganti, lompat ke baris, draf yang tetap ada setelah aplikasi dibuka ulang, serta buka dan simpan dengan sudo
• Unggah file dari ponsel ke folder mana pun di server, dan unduh file ke ponsel dari pohon file atau dari file yang terbuka di tab

Notifikasi
• Server Anda bisa mengirim notifikasi ke ponsel, misalnya saat build yang lama selesai, dengan skrip shell pendek yang memakai curl dan openssl
• Selama sesi terbuka, notifikasi datang langsung lewat koneksi SSH-nya dan tidak melewati server lain
• Saat tidak ada sesi terbuka, notifikasi lewat relay Wren dan Firebase Cloud Messaging, ditandatangani dengan kunci milik setiap host

Koneksi
• Masuk dengan kata sandi atau private key (OpenSSH atau PEM, dibaca dari file), dengan passphrase
• Jump host, seperti ssh -J
• Port forwarding di layarnya sendiri: tablet ke server (ssh -L) atau server ke tablet (ssh -R), dengan port siap pakai untuk PostgreSQL, MySQL, Redis, dan lainnya
• Tailscale SSH: halaman masuknya terbuka di samping sesi Anda

Keamanan
• Host key baru hanya dipercaya setelah Anda melihat fingerprint-nya, dan host key yang berubah ditampilkan lama di samping yang baru
• Known hosts menampilkan setiap fingerprint yang Anda percayai, dan bisa melupakan salah satunya
• Kata sandi, private key, dan passphrase dienkripsi dengan Android Keystore, dan tidak ada data aplikasi yang ikut ke cadangan Google atau transfer perangkat
• Tanpa akun dan iklan. Laporan crash tersaring dan hitungan instalasi harian dimatikan dengan satu sakelar di Pengaturan

Wren adalah klien: servernya milik Anda sendiri.
