# App Store hazırlığı

Mağaza metinleri, gizlilik beyanı, ekran görüntüleri ve TestFlight adımları. Kurallar: `docs/DECISIONS.md` "App Store ve izinler".
App Store Connect'te hesap/uygulama oluşturma, ücretli adımlar ve mağazaya ya da TestFlight'a gönderim **kullanıcının onayıyla** yapılır.

Açık kalanlar `{{...}}` ile işaretli.

## Uygulama bilgileri

| Alan | Değer |
| --- | --- |
| Ad (≤30) | CarCrumb: Arabam Nerede |
| Alt başlık (≤30) | Otomatik park ve yolculuk |
| Paket kimliği | `app.carcrumb.ios` |
| SKU | `carcrumb-ios` |
| Birincil dil | Türkçe |
| Birincil kategori | Navigasyon |
| İkincil kategori | Seyahat |
| Fiyat | Ücretsiz (Pro, v2'de uygulama içi satın alma) |
| Yaş sınırı | 4+ (anketin tüm sorularına "Hayır" / "Yok") |
| Telif hakkı | 2026 {{SATICI_ADI}} |
| Gizlilik politikası URL | Türkçe: https://kaplanmustafa.github.io/carcrumb/privacy/ · diğer diller: https://kaplanmustafa.github.io/carcrumb/privacy/#en |
| Destek URL | https://kaplanmustafa.github.io/carcrumb/support/ |
| Pazarlama URL | https://kaplanmustafa.github.io/carcrumb/ (isteğe bağlı) |
| Ülkeler | Tüm ülkeler (kullanıcı kararı, 21 Aralık 2026). Diller (22 Aralık 2026): tr, en, de, fr, es, it, pt-BR, ar, ja, zh-Hans; her dil için ayrı mağaza sayfası, cihaz dili desteklenmiyorsa İngilizce |

Ad her dilde yalnızca "CarCrumb" (kullanıcı kararı, 2 Ocak 2027). Ad ve alt başlıktaki kelimeler aramada zaten sayılır; anahtar kelimelerde tekrarlanmaz.

### Anahtar kelimeler (≤100 karakter, virgülle, boşluksuz)

```
otopark,araç,araba,sürüş,kilometre,km,konum,park yeri,unutma,günlük,kayıt,bluetooth,harita
```

Uygulamada CarPlay arayüzü olmadığı için "CarPlay" anahtar kelimelerde kullanılmaz (2.3.7 yanıltıcı metadata).

### Tanıtım metni (≤170, onaysız güncellenebilir)

```
Arabanı nereye park ettiğini bir daha unutma. CarCrumb yolculuklarını ve park yerini kendiliğinden kaydeder; verilerin yalnızca iPhone'unda kalır.
```

### Açıklama (≤4000)

```
Arabanı nereye park ettiğini unutma. CarCrumb, sürdüğünü ve park ettiğini kendiliğinden anlar; sen telefonu cebinden çıkarmadan yolculuklarını ve park yerini kaydeder. Ek donanım gerekmez.

ARABAM NEREDE?
• Park yerin haritada; tek dokunuşla Apple Haritalar ya da Google Haritalar'da yürüyüş rotası.
• Kapalı otoparkta GPS zayıf olsa da araçtan inip yürüdüğünü anlar.
• Park yanlışsa haritada düzeltebilir ya da elle işaretleyebilirsin.
• Park yerine kat, kolon ya da yer numarası gibi kısa bir not ekleyebilirsin.

YOLCULUK GEÇMİŞİ
• Otomatik kaydedilen yolculukların saati, süresi, mesafesi ve haritada rotası.
• Yolculukları bölebilir, birleştirebilir, silebilir ya da elle ekleyebilirsin.
• Telefon CarPlay'e ya da onayladığın araç Bluetooth'una bağlıyken yapılan yolculuklar aracına ait sayılır; bağlantı yoksa "Belirsiz" işaretlenir, istersen onaylarsın.

GİZLİLİK ÖNCE
• Hesap yok, sunucu yok, reklam yok, izleme yok.
• Yolculuk, rota ve park verilerin yalnızca iPhone'unda saklanır ve yedeğe bile gitmez.
• Rota saklama süresini sen seçersin (3 ay, 12 ay ya da süresiz); tüm geçmişi silebilirsin.
• Yol tarifi açtığında park yerin seçtiğin harita uygulamasına aktarılır.

PARK BİLDİRİMİ
• Park yerin kaydedilince kısa bir bildirim gelir; kilit ekranında adres ya da konum göstermez.

PİLİNE SAYGILI
• GPS yalnızca olası bir sürüş algılandığında açılır; geri kalan zamanda iOS'un düşük enerjili konum bildirimleri kullanılır.

İZİNLER
Otomatik kayıt için konum iznini "Her Zaman" olarak, Hareket ve Fitness iznini de açık vermen gerekir. Park bildirimi için bildirim izni istenir; vermesen de uygulama çalışır. Konum izni vermezsen CarCrumb yine çalışır: park yerini ve yolculukları elle kaydedebilirsin.

Arka planda konum kullanımı pil tüketimini artırabilir.
```

Son cümle Apple'ın arka plan konum uygulamalarında beklediği pil uyarısıdır.

### Bu sürümdeki yenilikler (ilk sürümde gerekmez)

```
İlk sürüm.
```

### Diğer diller

Türkçe dışındaki 9 dilin adı, alt başlığı, anahtar kelimeleri, tanıtım metni ve açıklaması: `docs/store/listings.json` (açıklama satır satır dizidir). Türkçe metin değişirse hepsi birlikte güncellenir. Sınırlar: ad ve alt başlık 30, tanıtım 170, açıklama 4000 karakter; anahtar kelimeler 100 bayt. Gizlilik politikası sayfası şimdilik yalnızca Türkçe ve İngilizce.

## App Privacy (Uygulama Gizliliği) yanıtları

- "Do you or your third-party partners collect data from this app?" → **No, we do not collect data from this app.**
- Sonuç etiketi: **Data Not Collected**.
- Gerekçe: Apple'ın tanımında "toplama", verinin cihazdan geliştiriciye ya da üçüncü tarafa gitmesidir. CarCrumb hiçbir veriyi cihazdan göndermez. MapKit karoları ve Apple Haritalar'a aktarım Apple çerçevesi/uygulamasıdır (DECISIONS "Harita"). Apple'ın tanımında "üçüncü taraf", kodu uygulamaya eklenmiş ortaklardır (gönderimden önce Apple'ın güncel metniyle karşılaştır). Google Haritalar seçilirse park yeri, kullanıcının dokunuşuyla başka bir uygulamaya/tarayıcıya bağlantı olarak geçer; uygulamada Google kodu yoktur ve CarCrumb istek göndermez (DECISIONS "Google Haritalar seçeneği").
- `app.json` → `privacyManifests` ile tutarlı: `NSPrivacyTracking: false`, `NSPrivacyCollectedDataTypes: []`.
- Analitik, çökme raporu ya da reklam SDK'sı eklenirse bu bölüm ve manifest birlikte güncellenmeli.

## İzin metinleri

Sistem penceresinde görünen metinler (`app.json` → `ios.infoPlist`) ve tek butonlu açıklama ekranları (`src/features/permissions/OnboardingScreen.tsx`) aynı şeyi söyler. Apple'ın beklentisi: neden gerektiği, somut bir örnek, verinin nereye gittiği.

| Anahtar | Metin |
| --- | --- |
| `NSLocationWhenInUseUsageDescription` | CarCrumb, aracını nereye park ettiğini hatırlamak ve yolculuklarını kaydetmek için konumunu kullanır. Konum verilerin yalnızca bu iPhone'da saklanır. |
| `NSLocationAlwaysAndWhenInUseUsageDescription` | Uygulamayı açmana gerek kalmadan yolculukların ve park yerin otomatik kaydedilebilmesi için CarCrumb konumunu arka planda da kullanır. GPS yalnızca olası bir sürüş algılandığında açılır. Konum verilerin yalnızca bu iPhone'da saklanır. |
| `NSMotionUsageDescription` | CarCrumb, sürdüğünü ve araçtan inip yürüdüğünü ayırt etmek için hareket ve adım verilerini, kapalı otoparkta kat değiştirdiğini anlamak için de basınç değişimini kullanır. Bu veriler yalnızca bu iPhone'da işlenir. |

Kontrol listesi:
- [x] Her metin amacı ve verinin cihazda kaldığını söylüyor.
- [x] "Always" metni arka plan kullanımının nedenini ve GPS'in yalnızca olası bir sürüş algılandığında açıldığını söylüyor (2.5.4).
- [x] Hareket metni adım sayar ve basınç (CMPedometer, CMAltimeter) kullanımını da kapsıyor.
- [x] Açıklama ekranlarında tek buton ("Devam"), reddetme sistem penceresinde (5.1.1(iv)).
- [x] Konum izni olmadan uygulama çalışıyor (5.1.5, konumsuz mod).
- [x] İzin metinleri 10 dilde (`locales/<dil>.json` → `<dil>.lproj/InfoPlist.strings`; `CFBundleLocalizations` 10 dil, geliştirme bölgesi `en`). Her dilin mağaza sayfası aynı dilde olmalı.

## İnceleme notları (App Review Information)

```
CarCrumb records car trips and parking spots automatically, without extra hardware. No account or login is required.

Why background location (2.5.4): trips and parking are detected while the app is closed and the phone is in a pocket. GPS is turned on only when a possible drive is detected, and off again within a few minutes if the drive is not confirmed; otherwise the app uses significant-location changes, visits and a geofence around the last parking spot. If there is no parking spot yet, or it is far away, one extra geofence is set around the place where the phone is resting. It only wakes the app when the user leaves; the place is not shown or added to the history. The attached video shows a trip and a parking spot recorded with the app closed.

Without location permission the app still works: manual parking pin, manual trips and history (5.1.5).

Motion & Fitness is used to tell driving from walking, and step count / barometric pressure to detect walking away and floor changes in parking garages. While GPS is on, barometric pressure is also used to measure the height difference between the last good GPS fix and the parked car; it appears only in Diagnostics. Motion history of at most the last 7 days is read on the device to add drives the app missed (this search never covers time before the first launch); they are listed as "Recovered", without a route or location. Up to the last 2 hours are also read to find when a detected trip really started and to record very short trips (1-2 min) that end before GPS confirms driving; these have no route, only an estimated parking spot.

The user can add a short free-text note to a parking spot (e.g. level or space number). A note typed while the parking is still being confirmed waits with the current trip and is deleted if the drive goes on, no spot is saved, or the spot is saved somewhere else.

All data stays on the device. There is no server, analytics or tracking. When the user taps the directions button, the parking spot is opened in Apple Maps (default) or, if chosen in Settings, in Google Maps through its public link (in the browser if Google Maps is not installed); the app contains no Google code. Maps inside the app use Apple MapKit, which loads map tiles from Apple.

A Diagnostics screen shows a short on-device list of recent detection decisions (time, fixed event type and up to two measured numbers; no locations, kept for 7 days, no export). It also offers an opt-in, on-device sensor log that only the user can export via the share sheet.

The app follows the device language (10 languages; English if the device language is not supported). Main screens: Home (car location), Trips (history), Settings.
```

- Demo videosu: telefon cepte, uygulama kapalı; kısa bir sürüş, park ve yürüme; ardından uygulamada yolculuk ve park. {{Saha testinden sonra kullanıcı çeker.}}
- İletişim: {{AD, TELEFON, E-POSTA}} (yalnızca Apple görür).

## Ekran görüntüleri

- Zorunlu boyut: 6,9 inç iPhone (1320 × 2868). Apple daha küçük ekranlar için bunu ölçekler. iPad yok (`supportsTablet: false`).
- Üretim: GitHub Actions → **Screenshots** → Run workflow → **store** işaretli, **language** seçili (`all`: 10 dilin hepsi tek çalıştırmada, her dil kendi klasöründe). iPhone Pro Max simülatöründe, tam pil; saat çekim anının saatidir (örnek yolculuklar ona göre). Göndermeden önce her görüntüye bak: iOS'un kendi bildirimi araya girebilir.
- Set: `store-1-home-parked`, `store-2-history`, `store-3-trip`, `store-4-home-dark`, `store-5-home-off` (konumsuz mod), `store-6-always`.
- Ekran Pro Max değilse (1320 piksel genişlik tutmazsa) iş akışı hata verir.
- Veriler uydurmadır (`src/features/preview/DesignPreview.tsx`). Rota ekranı (`store-trip`) kullanıcı kararıyla (21 Aralık 2026) İzmir Kordon boyunca uydurma bir rota, ana ekran (`store-home`) da o rotanın bittiği yerde uydurma bir park gösterir; bu yalnızca mağaza önizlemesidir, gerçek veri değildir ve `fixtures/traces` sentetik kutu kuralını etkilemez.
- Gerekirse sonradan başlık metinli çerçeve eklenir (Apple zorunlu tutmuyor).

## TestFlight

Şu an cihaza kurulum EAS'in dahili dağıtımıyla (`preview` profili, ad hoc) yapılıyor. TestFlight bunun yerine:
cihaz kaydı gerektirmez, 90 gün geçerlidir, otomatik güncellenir.

1. **Kullanıcı (App Store Connect):** Uygulamalar → + → Yeni Uygulama. Platform iOS, ad "CarCrumb: Arabam Nerede", birincil dil Türkçe, paket kimliği `app.carcrumb.ios`, SKU `carcrumb`, tam erişim. Oluşan **Apple ID** (sayı) bana iletilir. (22 Aralık 2026: oluşturuldu, Apple ID 6850788598.)
2. **Ben:** `eas.json` → `submit.production.ios.ascAppId` alanına bu sayı yazılır.
3. **Onayla:** `eas build -p ios --profile production` (EAS ücretsiz planının aylık derleme kotasından düşer; ücret yok).
   Sonraki derlemeler (31 Aralık 2026) kotayı kullanmaz: GitHub → Actions → **TestFlight** → Run workflow (`main`); derler ve gönderir. Bir kereye mahsus `EXPO_TOKEN` gerekir: expo.dev → carcrumb → Access tokens'ta **Developer** rolünde bir robot kullanıcı ve anahtarı oluştur, GitHub → Settings → Environments → **testflight** ortamına `EXPO_TOKEN` adıyla ekle (ortam önceden, dal kuralı yalnızca `main` olarak oluşturulur; genel repo secret'ı yapılmaz, çünkü onu her dal okuyabilir). Anahtar yalnızca buraya yazılır; repoya, sohbete ya da dosyaya konmaz. Şüphede expo.dev'den iptal edilir. GitHub'da Mac bulunamazsa önce yeniden çalıştır; olmazsa 3. ve 4. adım yedektir. Deneme çalıştırması (`submit` kapalı) da bir derleme numarası kullanır.
4. **Onayla (gönderim):** `eas submit -p ios --latest`. İlk seferde EAS bir App Store Connect API anahtarı oluşturmak için Apple girişini ister; giriş kullanıcıda.
5. Yükleme işlenince (10–30 dk) App Store Connect → TestFlight → **Dahili test**: kullanıcı kendini test edici olarak ekler; iPhone'a TestFlight uygulamasından kurulur. Dahili test Apple incelemesi gerektirmez.
6. Harici test (başkaları) için Beta App Review gerekir: yukarıdaki inceleme notları ve gizlilik URL'si hazır olmalı.

Şifreleme: `ITSAppUsesNonExemptEncryption: false` ayarlı; her yüklemede ihracat uyumu sorusu çıkmaz.

## Gönderimden önce

- [x] İletişim adresi yazıldı (kullanıcının seçtiği adres), GitHub Pages açıldı.
- [ ] Saha testi tamam, demo videosu çekildi.
- [ ] `/review` + `security` ajanı App Store öncesi inceleme.
- [ ] Cloudflare Security Audit (CLAUDE.md "Kurulacak araçlar").
- [ ] Marka ve isim kontrolleri (DECISIONS "İş modeli ve marka").
- [ ] Saha testinden sonra açıklamadaki park algılama iddiaları teyit edildi (kat değişimi saha verisiyle doğrulanırsa açıklamaya eklenir; CarPlay adaptörünün görünüp görünmediği).
- [ ] Anahtar kelimeler 97/100 bayt (Türkçe harfler 2 bayt); ekleme yaparken taşmasın.
- [ ] İlk TestFlight yüklemesinden sonra ITMS-91053 (privacy manifest eksik API nedeni) uyarısı yok; GRDB'nin manifesti IPA'da.
- [ ] Ekran görüntüleri yeniden üretildi (ana ekrana park notu satırı eklendi).
- [ ] Sürüm numarası: `app.json` `version` 1.0.0.
