# Max ZWSP

Har bir belgidan keyin ko'rinmas **U+200B** (zero-width space) belgisini qo'yadigan kichik ilova. Qora, macOS uslubidagi dizayn.

## Imkoniyatlar

- Matn yozilishi bilan natija avtomatik chiqadi
- Emoji, bayroq va urg'uli harflar bo'linmaydi (grapheme bo'yicha ishlaydi)
- Qayta ishlansa U+200B ikki barobar ko'paymaydi
- `.txt` faylni ochish yoki oynaga tashlab qo'yish (5 MB gacha)
- Oxirgi 10 ta nusxa olingan natija tarixi (brauzerda saqlanadi)
- Nusxa olish: tugma yoki ⌘⇧C
- **Suno'dan yuklab olish** (faqat macOS ilovada): `suno.com/s/…` yoki `suno.com/song/…` havolasini qo'ying — MP3 yoki WAV saqlanadi (T9 ulangan bo'lsa `/Volumes/T9/Suno`, aks holda `~/Downloads/Suno`), qo'shiq matni esa darhol muharrirga tushadi. WAV faqat Suno'da shu qo'shiq uchun WAV yaratilgan bo'lsa chiqadi, aks holda MP3 olinadi.

## Ishga tushirish

Bitta fayl, hech narsa o'rnatish shart emas: `index.html` ni brauzerda oching.

## macOS ilova

`main`ga har push'dan keyin GitHub Actions **Max ZWSP.app** ni yig'adi va [Releases → latest](https://github.com/maxburonov/max_zwsp/releases/tag/latest) ga `Max-ZWSP-macOS.zip` qilib qo'yadi (Apple Silicon + Intel, macOS 12+).

O'zingiz yig'moqchi bo'lsangiz (Mac'da, Xcode CLT bilan): `./macos/build.sh` → `build/Max ZWSP.app`.
