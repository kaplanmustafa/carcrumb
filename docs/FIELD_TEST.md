# Saha testi rehberi

Amaç: iOS'un uygulamayı arka planda gerçekten uyandırıp uyandırmadığını ve algılamanın gerçek sürüşte doğru çalışıp çalışmadığını ölçmek (DECISIONS: "Riskler ve açık konular").

## 1. Bir kerelik kurulum (Apple Developer onayından sonra)
```powershell
npx eas-cli@latest login
```
```powershell
npx eas-cli@latest init
```
```powershell
npx eas-cli@latest device:create
```
`device:create` bir bağlantı verir; iPhone'da açınca telefon derleme listesine eklenir.

## 2. Development build
```powershell
npx eas-cli@latest build -p ios --profile development
```
Bitince gelen QR kodu iPhone kamerasıyla okut ve yükle. İlk açılışta Ayarlar → Gizlilik ve Güvenlik → Geliştirici Modu'nu aç. Arayüz değişikliklerini canlı görmek için bilgisayarda `npx expo start --dev-client`.

Sensör kaydı her derlemede vardır ama varsayılan kapalıdır: Teşhis → "Sensör kaydı" anahtarını aç (7 gün sonra kendiliğinden kapanır). Kayıt ham konum ve Bluetooth cihaz adı/kimliği içerir (anonimleştirme betiği bunları siler). Yalnızca kendi telefonunda kullan; başka birine dağıtma.

## 3. İzinler
Uygulama sırayla konum, hareket ve "Her Zaman" ister. Saha testi için üçünü de ver; "Her Zaman" olmadan arka planda algılama çalışmaz. Ayarlar (sağ üst) → Teşhis'te "Konum → Yetki: Her Zaman" görünmeli.

## 4. Senaryolar (her biri en az bir kez)
| Senaryo | Beklenen |
|---|---|
| Normal sürüş, uygulama kapalı, telefon cepte | Yolculuk kendiliğinden başlar ve biter, park yazılır |
| Trafik ışığı, 2 dk sıkışık trafik | Yolculuk bölünmez, yolda park yok |
| Park edip yürüme | Park noktası aracın yanında, yürüdüğün yerde değil |
| Kapalı otopark | Düşük güvenli park, giriş civarında |
| Katlı ya da yer altı otoparkı (3–4 farklı park) | "Son kararlar"da park kaydının yanında "Girişe göre yükseklik ölçüldü" ve işaretli fark (aşağı inince eksi, kat başına ~3 m); gerçekte kaç kat indiğini not et. Kat indiğin hâlde 0'a yakınsa ya da satır hiç yoksa onu da not et (içeride GPS bulunmuş ya da okuma gecikmiş olabilir). Açık alanda fark 0'a yakın |
| Park notu: "Not ekle", sonra "Park yerini düzelt", sonra yeni bir park | Not kaydedilir, düzeltmede kalır, yeni parkta boş başlar |
| "Park ediliyor" görünürken arabanın yanında not yazma; bir kez de yazıp yola devam etme | Park kaydedilince not onda görünür (yazarken kaydedilse de metin kaybolmaz); yola devam edince not silinir, önceki parkın notu değişmez |
| Notu yazıp bagaja ya da koltuğa dönme, sonra yürüyüp gitme | Not kalır ve parka geçer |
| Kapalı otoparkta notu yazıp başka kata geçme | Bilinen sınır: GPS yoksa eski not kalabilir; not elle düzeltilir |
| Otobüs / taksi | "Belirsiz" yolculuk; inip 30–50 m yürüyünce "Olası park" (düşük güven); geofence hemen bu parka taşınır (yalnızca uyandırıcı) |
| "Olası park"lı yolculukta "Bu benim aracımdı" / "Benim aracım değildi" | Onayda park normal parka döner, geofence yerinde kalır; "Benim aracım değildi" olası parkı siler, geofence önceki parka döner ya da kalkar |
| Yeni kurulum, hiç park yokken kalkış (uygulamayı bir kez aç, en az 10 dk bekle, sonra sür) | Kalkıştan önce Teşhis'te "Bekleme çemberi: Evet"; ~150–300 m sonra uyanır, yolculuk kaydedilir ve çember kalkar |
| Kablosuz CarPlay adaptörü / araç Bluetooth'u ile 2 sürüş | Teşhis'te sürüş sırasında "Ses çıkışı" (CarPlay/Bluetooth/Hoparlör) not edilir; Bluetooth ise 2. sürüşten sonra "Bu senin araban mı?" çıkar |
| "Evet, aracım" sonrası sürüş (ve sürüş sırasında "Evet") | Yolculuk onaylı, park yüksek/normal güvenle yazılır |
| Benzin istasyonu, inip binme | Tek yolculuk |
| Telefonu araçta unutma | 15 dk sonra düşük güvenli park, GPS (mavi gösterge) söner |
| Uygulamayı zorla kapatıp sürme | Geofence'ten çıkınca uyanma — **en önemli test** |
| Kaçan yolculuk: uygulama uyanmadan yapılmış ≥ 5 dk'lık sürüş; bitişinden en az 30 dk sonra uygulamayı aç | Yolculuk geçmişte "Kurtarılan" olarak çıkar (rota, park, mesafe ve bildirim yok); "Bu benim aracımdı" ile onaylanır; silinince ya da "Geçmişi sil" sonrası geri gelmez |
| Çok kısa sürüş: kayıtlı parktan 1–2 dk, en az ~300 m öteye; inip yürü | En geç ~5–6 dk içinde yolculuk (bağlantısızsa "Belirsiz") ve yeni yerde düşük güvenli park; rota yok. Kırmızı ışıkta bekleyip devam edince yolculuk bölünmez |
| Ana ekrandaki haritaya dokunma; yolculukta "Tam ekran harita" | Harita tüm ekranı kaplar, gezilir ve yakınlaşır, Geri kapatır; küçük haritanın üzerinden kaydırınca sayfa kayar ve harita açılmaz |
| Ayarlar → Yol tarifi → Google Haritalar, sonra "Aracıma git" (uygulama yüklüyken ve değilken) | Yürüyüş rotası Google Haritalar'da, yüklü değilse tarayıcıda açılır; seçim uygulama kapatılıp açılınca kalır |
| Konum izni kapalıyken park pini ve "Yolculuk ekle" | İzin penceresi çıkmaz, pin ve yolculuk kaydedilir |
| Telefonu yeniden başlatıp kilidi açmadan sürme | Yolculuk rotasız kaydedilir, çökme yok |

Her testten sonra Teşhis ekranında uyarı (turuncu ikon) var mı bak; varsa ekran görüntüsü al. Bir yolculuk ya da park kaçtıysa Teşhis → "Son kararlar" sayfasının görüntüsünü al: nedenini ölçülen değerle birlikte gösterir, konum içermez. Park işareti arabadan uzaksa arabanın yanındayken "Park yerini düzelt" ile doğru yere taşı: aynı sayfa GPS hata payını ve kaç metre taşıdığını yazar (yalnızca ilk düzeltmede ve en çok 500 m; o yüzden işareti tek seferde doğru koy).

## 5. Sensör kayıtlarını aktarma
Kayıtlar **gerçek konum ve rota** içerir (ev, iş, park yerlerin). Repoya ekleme, kimseyle paylaşma.

**Telefondan Windows bilgisayara (bilinçli tek istisna: iCloud, hemen silinerek):**
1. Ayarlar (sağ üst) → Teşhis → "Kayıt dosyaları" → ilgili günün dosyası (`trace-YYYY-MM-DD.jsonl`) → paylaş menüsü → **Dosyalar'a Kaydet → iCloud Drive** içinde `carcrumb-trace` adlı bir klasör.
2. Bilgisayarda iCloud for Windows ya da icloud.com üzerinden dosyayı indir; proje klasörünün **dışına** koy (örn. `Belgeler\carcrumb-ham`).
3. Hemen iCloud'dan sil, ardından **Son Silinenler**'den de sil (iPhone: Dosyalar → Göz At → Son Silinenler).

**Analiz için bana (yapay zekâ asistanına) vermeden önce mutlaka anonimleştir.** Ham dosyayı sohbete vermek, gerçek konumları harici bir servise göndermek demektir. Betik yerelde çalışır, internete çıkmaz:
```powershell
node scripts/anonymize-trace.js "$HOME\Documents\carcrumb-ham\trace-2026-12-01.jsonl" "$HOME\Documents\carcrumb-ham\anon-2026-12-01.jsonl"
```
Betik koordinatları rastgele bir açıyla döndürüp sentetik noktaya (41.0 / −40.0, Atlantik ortası) taşır, tarihleri rastgele gün sayısı kadar kaydırır; mesafeler ve hızlar korunduğu için algılama aynı şekilde yeniden oynatılır. Bana yalnızca `anon-…` dosyasını ver. Mümkünse yalnızca sorunun yaşandığı kısa bölümü ver: rotanın şekli dönse de korunur.

- Ham dosyayla işin bitince bilgisayarından da sil.
- `fixtures/traces/` altına yalnızca `synthetic_*` dosyaları girebilir; CI hem adı hem koordinat kutusunu kontrol eder. Anonim kaydı fixture'a ben çevirip ekleyeceğim.
- Test bitince uygulamada "Geçmişi sil" telefonun içindeki sensör kayıtlarını da siler ve kayıt anahtarını kapatır; anahtarı kapatmak da kayıtları siler. Sensör kayıtları ayrıca 14 gün sonra kendiliğinden silinir. Uygulamada tek tek silinen yolculuklar sensör kayıtlarında 14 güne kadar kalır; tam temizlik için "Geçmişi sil" kullan.

## 6. Kayıt tekrar (replay)
Saha kaydını bilgisayarda algılama durum makinesinden yeniden geçirir: kalkış ve park ne zaman algılandı, ne kadar geç kaldı, park noktası yürüme başlangıcındaki ve son konuma kaç metre, başlangıç noktası eklendi mi. Bir kod düzeltmesinden sonra aynı kayıt tekrar oynatılıp çıktılar karşılaştırılır. Araç `carcrumb-replay` (Swift, `modules/carcrumb-detection`); Mac gerekmez, Windows'ta Docker ile çalışır (Docker Desktop açık olmalı).

1. Kaydı telefondan al (bölüm 5): Teşhis → "Kayıt dosyaları" → dosya → paylaş → iCloud Drive; bilgisayarda proje klasörünün **dışına** koy, iCloud'dan sil.
2. Anonimleştir (ham dosya hiçbir araca verilmez):
```powershell
node scripts/anonymize-trace.js "$HOME\Documents\carcrumb-ham\trace-2026-12-01.jsonl" "$HOME\Documents\carcrumb-ham\anon-2026-12-01.jsonl"
```
3. Proje kök klasöründe çalıştır (`Test-Path package.json` `True` vermeli; komut `${PWD}`'yi bağladığı için başka klasörde çalışmaz). Kayıt klasörü kapsayıcıya salt okunur bağlanır (kayıt repoya hiç girmez); derleme önbelleği ve indirilen paketler `carcrumb-swift-build` adlı Docker biriminde kalır. **İlk çalıştırma** paketleri (GRDB) GitHub'dan indirmek için ağ ister ve birkaç dakika sürer:
```powershell
docker run --rm -v "${PWD}:/w" -v "$HOME\Documents\carcrumb-ham:/traces:ro" -v carcrumb-swift-build:/build -w /w/modules/carcrumb-detection swift:6.1 swift run --scratch-path /build carcrumb-replay /traces/anon-2026-12-01.jsonl
```
   **Sonraki çalıştırmalarda** paketler birimde hazır olduğu için kapsayıcıyı ağsız çalıştır (`--network none`): anonim kayıt bile dışarı çıkamaz. Ağsız çalıştırma paket bulamadığını söylerse (birim silindiyse ya da Package.swift değiştiyse) bir kez ağla çalıştır:
```powershell
docker run --rm --network none -v "${PWD}:/w" -v "$HOME\Documents\carcrumb-ham:/traces:ro" -v carcrumb-swift-build:/build -w /w/modules/carcrumb-detection swift:6.1 swift run --scratch-path /build carcrumb-replay /traces/anon-2026-12-01.jsonl
```
   Makine okunur özet için dosya adından önce `--json` ekle. Swift 6.1 ya da daha yeni bir imaj gerekir (GRDB paketinin bildirimi 6.1 istiyor; araç GRDB'yi derlemez ama SwiftPM paketi çözer).
4. Düzeltmeden önce ve sonra çıktıyı kayıt klasörüne yaz ve karşılaştır:
```powershell
docker run --rm --network none ... /traces/anon-2026-12-01.jsonl | Out-File -Encoding utf8 "$HOME\Documents\carcrumb-ham\replay-once.txt"
git diff --no-index "$HOME\Documents\carcrumb-ham\replay-once.txt" "$HOME\Documents\carcrumb-ham\replay-sonra.txt"
```

Çıktı: başlıkta satır sayısı ve süre; zaman çizelgesinde ilk kayda göre dk:sn ile durum geçişleri (tetikleyen olay, konum olayında hız ve doğruluk), GPS açma/kapama, yolculuk başlangıç/bitişi (onaylı/belirsiz), park (yüksek/düşük güven, metre), uyandırma geofence'i, başlangıç noktası (eklendi / bekliyor / düştü), kısa durak bölmesi, araç bağlantısı ve ses yolu değişiklikleri (yalnızca port türü); sonunda her yolculuk için özet (ilk automotive → DRIVING gecikmesi, park güveni ve mesafeleri, başlangıç noktası). Koordinat, tarih, cihaz adı ve kimliği yazılmaz. Hata durumunda yalnızca satır numarası yazılır, içerik yazılmaz.

Sınırlar: yalnızca durum makinesini oynatır. Motorun yaptıkları (Core Motion geçmişinden başlangıç zamanını geri alma, rota örnekleme, depo kuralları, bildirim) çıktıda yoktur. Oynatma IDLE'dan başlar ve kayıt, açılışta geri yüklenen parkın koordinatını içermez: kayıttaki ilk yolculuğun başlangıç noktası değerlendirilemez ("önceki park bilinmiyor"), sonraki yolculuklarınki değerlendirilir.

- Anonim kayıt da, çıktı dosyaları da repoya girmez (`fixtures/traces/` yalnızca `synthetic_*`). Klasörü kapsayıcıya bağlarken proje klasörünü değil, kayıt klasörünü kullan.
- Paket kökünde `Package.resolved` oluşursa commit etme.
