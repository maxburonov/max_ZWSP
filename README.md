# Max ZWSP

Har bir belgidan keyin ko'rinmas **U+200B** (zero-width space) belgisini qo'yadigan kichik ilova. Qora, macOS uslubidagi dizayn.

## Imkoniyatlar

- Matn yozilishi bilan natija avtomatik chiqadi
- Emoji, bayroq va urg'uli harflar bo'linmaydi (grapheme bo'yicha ishlaydi)
- Qayta ishlansa U+200B ikki barobar ko'paymaydi
- `.txt` faylni ochish yoki oynaga tashlab qo'yish (5 MB gacha)
- Oxirgi 10 ta nusxa olingan natija tarixi (brauzerda saqlanadi)
- Nusxa olish: tugma yoki ⌘⇧C
- **Suno'dan yuklab olish** (faqat macOS ilovada): bitta yoki bir nechta `suno.com/s/…` / `suno.com/song/…` havolasini qo'ying — navbat bilan yuklanadi. MP3 ichiga nom, ijrochi, muqova va matn yoziladi; WAV tanlansa va Suno'da WAV bo'lmasa, audio WAV 16-bit ga aylantiriladi. Har bir fayl tekshiriladi: shifrlangan, jim yoki qisqa preview saqlanmaydi. Yopiq (Private) qo'shiqni Suno faqat shifrlangan beradi — uni Public qiling yoki Suno'ning o'zidan yuklang. Matn darhol muharrirga tushadi. Saqlash joyi: T9 ulangan bo'lsa `/Volumes/T9/Suno`, aks holda `~/Downloads/Suno`.

## Ishga tushirish

Bitta fayl, hech narsa o'rnatish shart emas: `index.html` ni brauzerda oching.

## macOS ilova

`main`ga har push'dan keyin GitHub Actions **Max ZWSP.app** ni yig'adi va [Releases → latest](https://github.com/maxburonov/max_zwsp/releases/tag/latest) ga `Max-ZWSP-macOS.zip` qilib qo'yadi (Apple Silicon + Intel, macOS 12+).

O'zingiz yig'moqchi bo'lsangiz (Mac'da, Xcode CLT bilan): `./macos/build.sh` → `build/Max ZWSP.app`.
