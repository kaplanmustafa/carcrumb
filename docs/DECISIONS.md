# CarCrumb — Karar Kaydı ve Ürün Spesifikasyonu

24 Kasım 2026 · Mustafa Kaplan
Kaynak: https://claude.ai/artifact/5zGEYqdmW9z6et96oRjreg (bu dosya o dokümanın Claude Code kopyasıdır; çelişki olursa ikisini birlikte güncelle)

## Ürün özeti

CarCrumb, iPhone'da araç yolculuklarını ve park konumunu OBD cihazı ya da ek donanım olmadan, kullanıcı hiçbir şeye dokunmadan otomatik kaydeden bir uygulama. Ana vaadi: **aracını nereye bıraktığını asla unutma, tüm sürüş geçmişin tek yerde olsun.**

- **Kimin için:** Aracını farklı yerlere park eden şehir sürücüleri; Bluetooth'u veya CarPlay'i olmayan, ya da telefonunu araca bağlamayan kullanıcılar.
- **Nasıl:** GPS, hız, Core Motion hareket verisi ve (varsa) araç Bluetooth/CarPlay bağlantısı birlikte değerlendirilir.
- **Gizlilik:** Tüm veriler cihazda kalır; hesap yok, sunucu yok.
- **Proje durumu:** Araştırma ve karar aşaması tamamlandı. Kod sıfırdan yazılacak; önceki DriveMate Faz 2 kodu kullanılmayacak.

## Konumlandırma ve rakipler

Asıl rakip iPhone'un kendisi: Apple Haritalar ve Google Haritalar park yerini ücretsiz kaydediyor, ama yalnızca araç Bluetooth'u veya CarPlay bağlantısı koptuğunda. Konumlandırmamız: **"Apple Haritalar'ın yapamadığını yapan uygulama."**

| Rakip | Ne yapıyor | Zayıf noktası |
| --- | --- | --- |
| [Apple Haritalar](https://support.apple.com/en-gw/101587) | Bluetooth/CarPlay kopunca park işareti | Bağlantı yoksa çalışmaz; ev ve iş gibi sık park edilen yerlerde işaret bırakmaz; geçmiş yok |
| [Parking Pin](https://apps.apple.com/us/app/parking-pin/id767796953) | Motion + konumla otomatik park | Son güncelleme Mayıs 2019, puan 3,2; fiilen terk edilmiş |
| MileIQ, Driversnote | Otomatik kilometre kaydı | İş/vergi odaklı, abonelik; kaçırılan ve geç başlayan yolculuklar en yaygın şikayet |
| [Trips](https://apps.apple.com/app/id6759853293) | Otomatik yolculuk, park yeri, CarPlay | Yeni, henüz yeterli puan yok; kısa duruşların yolculuğu bölmesi sorununu yaşamış |
| AutoTrips | Kısayollar otomasyonuyla kayıt | Algılamayı kendisi yapmaz; Bluetooth/CarPlay şart |

**Farklılaşma noktaları:**

- Bluetooth/CarPlay gerektirmeyen park algılama; ev ve işte de çalışır.
- Geç başlayan yolculuğun gerçek başlangıcını Core Motion geçmişinden geriye dönük bulma.
- Yanlış park kaydının doğru olanın üzerine asla yazılmaması.
- Kapalı otoparkta kat tahmini.

## Kapsam ve yol haritası

v1, park özelliğinin asıl değerini taşıyan en dar set. Konum izni verilmese de uygulama işe yaramalı (App Store kuralı 5.1.5).

| Sürüm | Özellikler |
| --- | --- |
| **v1** | Otomatik yolculuk algılama · otomatik park kaydı · "Arabam nerede" ekranı + Apple Haritalar'da yürüyüş rotası · yolculuk geçmişi (rota, süre, mesafe) · manuel düzeltme, yolculuk bölme ve birleştirme · ayarlanabilir durma eşiği · ana ekran widget'ı (iOS 26'da CarPlay ekranında da görünür) · teşhis ekranı · konumsuz mod (manuel park pini, manuel yolculuk, geçmişi görüntüleme) · geçmişi silme |
| **v1.1** | Park fotoğrafı ve notu · CMAltimeter ile kat tahmini · park süresi sayacı · Ev/İş yerlerini öğrenme · Live Activity · Siri/App Intents ("Arabam nerede?", "Park ettiğimde" tetikleyicisi) |
| **v2** | Çoklu araç · iş/kişisel etiketleme ve km raporu (CSV/PDF) · Apple Watch · CarPlay Driving Task (yalnızca widget yetmezse) · iCloud senkronizasyonu · sürüş tarzı analizi (sadece opt-in) |

CarPlay'de ayrı uygulama yerine widget kullanılır (20 Aralık 2026): iOS 26'da iPhone widget'ları CarPlay'de entitlement olmadan görünür; "Arabam nerede" araç içindeyken zayıf kaldığı için Driving Task başvurusunun reddedilme ihtimali yüksek. Driving Task başvurusu yalnızca widget yetmezse değerlendirilecek.

**Widget gizliliği (20 Aralık 2026):** Widget ana ekranda, kilit ekranında, StandBy'da ve CarPlay'de başkalarınca görülebilir. Bu yüzden ham koordinat, adres, sokak adı, harita görseli ya da Ev/İş etiketi göstermez; yalnızca durum ve göreli bilgi gösterir (ör. "Park edildi · 12 dk önce · ~350 m"). Kilitliyken ve CarPlay'de ayrıntılar `privacySensitive()` ile gizlenir. Widget'a App Group üzerinden en az veri verilir (ham rota yok; koordinat yerine uzaklık ya da yuvarlanmış değer); paylaşılan dosya `completeUntilFirstUserAuthentication` korumasıyla tutulur, iCloud yedeğinden hariç tutulur ve "Geçmişi sil" onu da temizler. Widget'a dokununca uygulama açılır, doğrudan harita açılmaz. Widget ağ kullanmaz.

## Algılama mimarisi

GPS yalnızca sürüş sırasında açık; uygulamayı katmanlı tetikleyiciler uyandırır ve park noktası bir sonraki yolculuğun tetikleyicisi olur.

```mermaid
stateDiagram-v2
    [*] --> Beklemede
    Beklemede --> OlasiSurus: uyanma (SLC / CLVisit / geofence)
    OlasiSurus --> Beklemede: doğrulanmadı
    OlasiSurus --> ParkEdildi: doğrulanmadı (parktan geldiyse)
    OlasiSurus --> Surus: doğrulandı (hız + automotive)
    Surus --> OlasiPark: yürüme başladı
    OlasiPark --> Surus: yeniden hareket (trafik)
    OlasiPark --> ParkEdildi: yürüme + 30–50 m uzaklaşma
    ParkEdildi --> OlasiSurus: geofence çıkışı
```

Trafikte duran araç "Olası park"tan "Sürüş"e geri döner; park ancak yürüme ve duruş noktasından uzaklaşma doğrulanınca kesinleşir.

**Kurallar:**

- **Uyandırıcılar:** Önemli konum değişikliği, CLVisit ve son park noktası etrafında ~150 m geofence; park yoksa ya da uzaksa bekleme çemberi (aşağıda). Geofence, zorla kapatmaya en dayanıklı uyanma yolu.
- **Gerçek başlangıç:** Uyanınca `queryActivityStarting` ile en fazla son 2 saatin hareket kaydından (önceki yolculuğun bitişinden geriye gitmeden) sürüşün gerçek başlangıcı geriye dönük bulunur. 7 günlük sorgu yalnızca kurtarma içindir.
- **Sürüş sırasında:** `CLLocationUpdate.liveUpdates(.automotiveNavigation)` + `CLBackgroundActivitySession`. Mavi gösterge yalnızca bu sırada yanar.
- **Trafik ile park ayrımı:** Kırmızı ışıkta `automotive` ve `stationary` birlikte true gelir; karar süreye değil, yürüme başlangıcı + 30–50 m uzaklaşmaya dayanır.
- **Park noktası:** Son GPS noktası değil; son ~60 sn'lik halka tamponda `automotive → walking` geçiş anındaki konum. Geçiş anı, Core Motion'ın bildirdiği yürüme başlangıç zamanıdır (olayın ulaştığı an değil). Tamponda o andan önceki, doğruluğu iyi olan son nokta seçilir; araç o ana kadar durduysa (sonrasında araç hızı yok ve son iyi noktaya ~40 m'den yakın) bunun yerine **araç dururken alınmış son iyi nokta** kullanılır (29 Aralık 2026, kullanıcı kararı, saha testi: park yeri biraz kaymıştı; iPhone yürümeyi birkaç adım geç başlatırsa son nokta yürüyenin noktasıdır). Güveni süre değil olayların sırası belirler: GPS araç durmadan önce bozulduysa ya da kaybolduysa (kapalı otopark) güven düşük; araç durduktan sonra GPS sustuysa (kullanıcı araçta oturuyor) güven yüksektir. "Hareket" kanıtı yalnızca GPS'te yürüme hızının üstündeki araç hızıdır (~2,5 m/s üstü; yavaş akan trafik dahil); yürüme hızı ve tek başına Core Motion `automotive` hareket sayılmaz. Sürüşün onayı ise ayrıca ~5 m/s ister.
- **Park onayı:** Son hareket yürüme olmalı, hız ~2,5 m/s altında olmalı ve uzaklık, konum doğruluk payı düşüldükten sonra 30–50 m eşiğini geçmeli.
- **Zaman aşımları (24 Kasım 2026):** Olası parkta 10 dk boyunca araç hareketi yoksa park düşük güvenle yazılır (araç bağlantısı yoksa yolculuk "belirsiz" kapanır). Sürüşte 15 dk hareketsizlik + araç bağlantısının kopması sürüş sonu sayılır; park duruş noktasına düşük güvenle yazılır (telefonu araçta unutma). Olası parkta 10 dk dolduğunda araç bağlantısı hâlâ açıksa park yazılmaz, sürüşe dönülür. Mutlak sınır: sürüşte 60 dk hareketsizlikte bağlantı açık olsa bile yolculuk biter, park düşük güvenle yazılır. GPS hiçbir durumda süresiz açık kalmaz.
- **Araç sinyali:** İlk 2–3 yolculuktan sonra ortak Bluetooth cihazı önerilir ("Bu senin araban mı?"). `.carAudio` veya kayıtlı araç portu güveni artırır; kopması güçlü bitiş sinyalidir.
- **Araç Bluetooth'u (20 Aralık 2026, saha testi):** Sahada kablosuz CarPlay adaptörüne (Bluetooth ile eşlenen) bağlı sürüşlerin hepsi "belirsiz" kaydedildi; araç bağlantısı yalnızca `.carAudio` ile sayılıyordu. Kural: aynı Bluetooth ses cihazı (A2DP/HFP/LE) en az 2 ayrı sürüşte bağlıysa ana ekranda bir kez "Bu senin araban mı? (<cihaz adı>)" sorulur; "Evet" denen cihaz bundan sonra `.carAudio` ile aynı değerde araç bağlantısı sayılır, "Hayır" denen bir daha sorulmaz. Kabul edilen cihazlar Ayarlar'da listelenir ve kaldırılabilir. Cihaz adı ve kimliği yalnızca cihazda tutulur, loglanmaz. Teşhis ekranı o anki ses çıkış türünü gösterir (CarPlay / Bluetooth / hoparlör); sensör kaydına (her derlemede, Teşhis'teki "Sensör kaydı" anahtarı açıkken; bkz. "Saha sensör kaydı") port türleriyle birlikte Bluetooth cihaz adı ve kimliği de yazılır, anonimleştirme betiği cihaz adı ve kimliğini siler.
- **Bağlantısız park (20 Aralık 2026):** Araç bağlantısı olmayan yolculuk yine "belirsiz" kaydedilir (istatistiğe girmez), ama park onayı (yürüme + duruş noktasından 30–50 m uzaklaşma) gerçekleşirse park **düşük güvenle** yazılır ve "Olası park (araç bağlantısı yok)" olarak gösterilir. Daha önceki park "Önceki parklar"da alternatif olarak kalır. Kullanıcı "Bu benim aracımdı" derse yolculuk onaylı olur; "Benim aracım değildi" ya da silme parkı siler. Uyandırma geofence'i (22 Aralık 2026, kullanıcı kararı; saha testinde bağlantısız park sonrası hiç geofence uyanması olmadı, işten çıkış ~9 dk geç algılandı): bu park da ~150 m geofence alır, yalnızca uyandırıcı olarak (oradan ayrılınca uygulama uyanır; otobüs/taksiyse en fazla kısa bir olası sürüş). Hangi parkın güncel gösterildiğini, yüksek güvenli parkın gösterimini ve "düşük güvenli park yüksek güvenlinin üzerine yazılmaz" kuralını değiştirmez. Tek park geofence'i vardır: en son yazılan park (yüksek ya da düşük) ona sahiptir. (Bekleme çemberi ayrıdır, park sayılmaz; 28 Aralık 2026.)
- **GPS'siz park (21 Aralık 2026, saha testi):** Sahada kapalı otoparkta park ancak 10 dk zaman aşımıyla yazıldı; araç açıktayken kullanıcı market binasındayken (~10 dk) GPS doğruluğu uzaklık şartını sağlamadı, araç yeniden hareket edince durak aynı yolculuğa karıştı. Kural: son ~30 sn içinde doğruluğu iyi (≤ 20 m) ve hızı bilinen bir GPS noktası yoksa ve zayıflığa dair olumlu kanıt varsa (konum alınamıyor / doğruluk sınırlı bildirimi ya da kötü doğruluklu nokta; trafikte iOS'un durağanlık nedeniyle nokta göndermemesi sayılmaz) ("GPS zayıf"; 21 Aralık 2026 kullanıcı kararıyla kayan pencere: araç açıkta, kullanıcı binaya girince de geçerli), uzaklık şartının yerine şu kanıtlardan biri park onayı sayılır: (a) yürüme başlangıcından beri toplam en az ~30 sn yürüme (Core Motion `walking`/`running`), (b) basınç sensörüyle (CMAltimeter; algılama okumalarını yalnızca olası parkta kullanır, bkz. "Kat tahmini") duruş noktasına göre en az ~2,5 m yükseklik farkı (bir kat). Araç bağlantısı açıksa onay sayılmaz. Güven düşüktür; bağlantısız yolculukta "Bağlantısız park" kuralı geçerlidir. GPS zayıfken olası park zaman aşımı 10 dk yerine 5 dk'dır. GPS iyiyse eski kural (yürüme + 30–50 m) değişmez. Adım şartı (21 Aralık 2026, kullanıcı kararı): araç bağlantısı olmayan yolculukta park onayı (uzaklık kuralı, GPS'siz park kanıtı, kısa durak ve zaman aşımı güvenlik ağı) için, adım sayar kullanılabiliyorsa olası park başladıktan sonra adım sayısının artmış olması gerekir (araçta oturan kullanıcının sahte "yürüme" bildirimi park yazdırmasın; trafik, tünel, drive-through, otobüs). Adım sayar yoksa ya da izni yoksa bu şart aranmaz. Bilinçli sonuç: tenteli benzinlikte inip ~30 sn yürümek 3 dk'dan kısa durakta da park yazar ve yolculuğu böler (park onayı kısa duraktan önce gelir). Yürüme kanıtı Core Motion yürüme bildirimleri, yürüme hızındaki GPS noktaları ve adım sayarıdır (CMPedometer, yalnızca olası parkta; istisnalar: "Çok kısa yolculuk" ve "Yürüme bildirimi gelmezse" kararlarında geçmiş adımların bir kez sorgulanması). Güvenlik ağı: bağlantısız yolculukta olası park zaman aşımı dolduğunda yürüme başlangıcından beri toplam en az ~60 sn yürüme görüldüyse park "Olası park" olarak yazılır (düşük güven; ~150 m geofence'i yalnızca uyandırıcı olarak alır, 22 Aralık 2026 "Bağlantısız park" kararı); yürüme görülmediyse eskisi gibi park yazılmaz.
- **Yürüme bildirimi gelmezse (2 Ocak 2027, kullanıcı kararı, saha testi):** Kullanıcı hemen indiği hâlde iOS yürüme bildirmedi; bağlantısız yolculuk 15 dk hareketsizlikten sonra parksız kapandı. Kural: araç bağlantısı olmayan yolculuk Surus durumunda parksız kapanacaksa (15 dk hareketsizlik ya da olası park süresi dolduktan sonra gelen geç yürüme bildirimi) aracın son hareketinden beri atılan adımlar adım geçmişinden bir kez sorgulanır; en az 10 adım varsa aracın durduğu yere "Olası park" yazılır ("Bağlantısız park" kuralları, geofence dahil). Adım azsa, okunamıyorsa ya da ~30 sn içinde yanıt gelmezse eskisi gibi park yazılmaz. Yolculuğun bitişi aracın durduğu andır. Park noktası duruştan hemen sonra (~30 sn) ya da duruştan önceki son konumun yakınında alınmış noktadır; yürünerek gidilen yer park sayılmaz. Duruştan önceki son ~60 sn'de ve hemen sonrasında kullanılabilir nokta yoksa park yazılmaz. Uygulama duruşta kapatılıp 15 dk'dan geç uyanırsa bu kural çalışmaz. Kabul edilen yan etki: park ~15 dk geç yazılır; otobüs ya da taksiden inince de "Olası park" yazılabilir.
- **Kısa durak (21 Aralık 2026):** Olası parktayken araç yeniden araç hızına çıkarsa ve duruş en az ~3 dk sürüp arada toplam en az ~60 sn yürüme görüldüyse bu trafik değil duraktır: yolculuk yürüme başladığı anda biter, park duruş noktasına (yukarıdaki güven kurallarıyla, bağlantısızsa "Olası park") yazılır ve aynı anda yeni bir yolculuk başlar. Daha kısa durak, yürüme görülmeyen duruş ya da araç bağlantısının duruş boyunca hiç kopmadığı duruş eskisi gibi aynı yolculuğa döner. Bölme yalnızca 3 dk ile olası park zaman aşımı arasındaki duruşları kapsar; daha uzun duruş zaman aşımı kurallarıyla biter. Park onayı (uzaklık ya da GPS'siz park kanıtı) her zaman önceliklidir; kısa durak kuralı yalnızca park onaylanmadan araç yeniden hareket ederse uygulanır.
- **Çok kısa yolculuk (28 Aralık 2026, kullanıcı kararı, saha testi):** Marketten eve 1–2 dk'lık sürüş kaydedilmedi: telefon park çemberinden çıkışla uyandı ama GPS sürüş hızını (≥ 5 m/s) göremeden yol bitti, OlasiSurus 5 dk sonra vazgeçti ve son park market kaldı. Kural: OlasiSurus, bilinen bir parktan (ParkEdildi) başladıysa ve sürüş hızı görülmediyse, Core Motion geçmişine bakılır. Yolculuk ancak şu iki kanıt birlikte varsa kaydedilir: (1) son park ve son yolculuk bitişinden sonra, yeni bitmiş, toplam en az ~60 sn orta/yüksek güvenli `automotive`; (2) iyi doğruluklu güncel nokta o parktan belirgin uzakta (~250 m, doğruluk payı düşülerek). Karar, araçtan sonra yürüme görülünce ya da OlasiSurus zaman aşımında verilir; ikisinden önce hız görülürse normal sürüş başlar. Başlangıç ve bitiş zamanı hareket geçmişinden alınır, rota çizilmez. Park, araç bittikten sonraki en yakın iyi noktaya her zaman **düşük güvenle** yazılır; araç bağlantısı yoksa yolculuk "belirsiz", park "Olası park" olur ("Bağlantısız park" ve "Adım şartı" geçerli). Hareket izni yoksa bu kural çalışmaz. Kabul edilen yan etki: kısa bir otobüs/taksi yolculuğu da "Olası park" yazabilir. Sınırlar: sürüş en çok 10 dk önce bitmiş, park noktası bitişten en çok 3 dk sonra alınmış olmalı (yoksa yürünen yer park sanılır); araç bağlantısı hâlâ açıkken kayıt yapılmaz; bağlantısız yolculukta yürüme ya da yeterli adım yoksa hiçbir şey yazılmaz. Dağınık yanlış `automotive` parçaları birleşip yürüyenin ya da bisikletlinin parkını değiştirmesin: iki araç parçası arasında toplam en az ~30 sn güvenli yürüme, koşma ya da bisiklet varsa parçalar ayrı sayılır (kırmızı ışıktaki durağan, bilinmeyen ya da düşük güvenli kayıtlar köprülenir); adım sayar varsa sürüş aralığındaki adım sayısı yürüyüş temposundaysa (saniyede en az ~1 adım) kayıt yapılmaz. Araç bağlantısı görülmüş olsa da yürümeye dayalı anlık kararda adım şartı aranır, zaman aşımındaki kararda aranmaz. Kullanıcının sildiği bir yolculukla çakışan sürüş yazılmaz. Bilinen sınır: varıp araçta 5 dk'dan uzun oturulursa (bağlantı açık ya da yürüme yok) yolculuk kaçar. Eşikler sahada doğrulanacak.
- **Hata dengesi:** Düşük güvenli park kaydı aynı park olayında yüksek güvenlinin üzerine yazılmaz; son 3 park noktası tutulur. "Arabam nerede" en yeni onaylı parkı gösterir, düşük güvenli olsa bile: belirsiz yolculuk park yazmadığı için daha yeni bir park, aracın yer değiştirdiğinin kanıtıdır. Eski yüksek güvenli kayıt alternatif olarak listede kalır (25 Kasım 2026). Araç bağlantısı olmayan yolculuk "belirsiz" kaydedilir ve onaylanana kadar istatistiğe girmez; parkı için aşağıdaki "Bağlantısız park" kuralı geçerlidir (20 Aralık 2026'ya kadar hiç park yazmıyordu).
- **Geofence:** Park geofence'i yalnızca yeni bir park yazılınca değişir ve en son yazılan parka (bağlantısız "Olası park" dahil, 22 Aralık 2026) taşınır; park yazmayan bir yolculuk onu silmez. Depo daha güvenli parkı koruduğunda (park yazılmadığında) geofence yerinde kalır. İstisna: manuel düzeltme güncel parkı değiştirir ya da silerse geofence yeni güncel parka taşınır ya da kalkar. "Geçmişi sil" onu da kaldırır.
- **Bekleme çemberi (28 Aralık 2026, kullanıcı kararı; saha testi):** Park geofence'i yalnızca yazılmış bir parkın çevresindedir; hiç parkı olmayan yeni kurulumda ya da bir park kaçtığında (çember eski yerde kalır) uygulama yalnızca önemli konum değişikliği ve CLVisit ile uyanıyordu. Kural: motor dinlenmedeyken (Beklemede / ParkEdildi) telefonun durduğu yere, yalnızca uyandırıcı olarak, ayrı kimlikli **ikinci** bir çember (en az ~150 m; konum doğruluğuna göre en çok ~300 m) konur. Yalnızca park geofence'i yoksa ya da bekleme yeri parktan ~1 km'den uzaksa konur; park yakınsa park çemberi yeter. Yer kaynakları: CLVisit varışı, park yazmadan biten GPS oturumunun son iyi noktası, uygulama açılırken sistemin elindeki güncel konum; bunun için GPS ayrıca açılmaz. Uygulama açılışı yalnızca ön planda sayılır (arka planda uyandıran çıkış olayı kaybolmasın; aynı nedenle öne gelişten ~5 sn sonra bakılır) ve hareket halindeyken konmaz. GPS oturumundan sonra yalnızca telefon gerçekten duruyorsa ve en sık 15 dk'da bir konur (yürüyüşte art arda GPS açılmasın): iOS son güncellemede "duruyor" (`stationary`) dediyse son iyi nokta yaşına ve hızına bakılmadan kullanılır, demediyse nokta en çok 2 dk'lık ve yürüme hızının altında olmalıdır; yalnızca nokta gelmemesi duruş kanıtı değildir. GPS oturumu sürerken gelen CLVisit varışı bellekte en çok 60 dk bekletilir ve oturum park yazmadan bitince değerlendirilir; daha yeni bir nokta uzaktaysa ya da ayrılış bildirilirse atılır. Çember yeni park yazılınca, yolculuk başlayınca, en yeni yolculuk silinince ya da "Her Zaman" konum izni kalkınca kaldırılır. Park değildir: gösterilmez, veritabanına yazılmaz, başlangıç noktası olmaz, bildirim göndermez; park geofence'inin kurallarını değiştirmez. En fazla bir tanedir (yenisi eskisinin yerini alır); "Geçmişi sil" onu da kaldırır.
- **Durum geri yükleme:** Olası parkta kalmış ve araç bağlantısı olan yolculuk, geri yüklemede süresi ne olursa olsun düşük güvenli park olarak kapanır.
- **Başlangıç noktası (22 Aralık 2026, saha testi):** Sahada ev→iş yolculuklarında rota ve "Başlangıç" pini gerçek çıkış noktasından belirgin şekilde sonra başladı: telefon geofence çıkışıyla (~150 m) ya da önemli konum değişikliğiyle (~500 m ve üstü) uyanıyor, sonra GPS ısınıyor; Core Motion geçmişi yalnızca başlangıç *zamanını* geri alıyordu. Kural: yolculuk ParkEdildi'den (araya giren OlasiSurus dahil) başladıysa ve sürüşü doğrulayan GPS noktası (doğruluk ≤ 100 m) yüksek güvenli (otomatik ya da elle) parka en fazla ~3 km uzaklıktaysa, park noktası yolculuğun ilk rota noktası olarak eklenir (zamanı = yolculuğun başlangıcı); başlangıç pini, rota çizgisi ve mesafe eksik parçayı da kapsar. Düşük güvenli park ("Olası park", zaman aşımı parkları) için sınır ~1 km'dir (22 Aralık 2026; önce ~300 m'ydi, ama ~150 m geofence + gecikmeli çıkış bildirimi + GPS ısınması yüzünden ilk doğrulayan nokta sahada parktan 300–600 m uzakta geliyor). Doğrulayan noktanın doğruluğu 100 m'den kötüyse (ısınma) karar ertelenir: yolculuğun ilk ~2 dk'sı içinde gelen ilk iyi nokta (doğruluk ≤ 100 m) aynı sınırlarla karar verir; 2 dk içinde iyi nokta gelmezse park başlangıç noktası olarak eklenmez. Daha uzaktaki park çıkış noktası sayılmaz (uzak bir parktan düz çizgi çizilmez). Park noktası sonraki yolculuğun rotasına kopyalanır; parkı ya da önceki yolculuğu silmek bu kopyayı silmez, yolculuğun kendisi silinince gider. Park, yolculuk henüz doğrulanmadan (olası sürüş) silinir ya da elle düzeltilirse aday başlangıç da güncellenir: silinen park ne ParkEdildi'ye geri döner ne de başlangıç noktası olur. Kısa durakla bölünen yolculuğun yeni parçası, aynı uzaklık sınırlarıyla, durağın park noktasından başlar (29 Aralık 2026, kullanıcı kararı, saha testi: kısa sürüşün başı eksikti; önce hiç eklenmiyordu); durak noktasının doğruluğu 100 m'den kötüyse eklenmez. Doğrulanmayan olası sürüş (ör. park yerinden yürüyerek geofence dışına çıkmak) parktan geldiyse Beklemede yerine ParkEdildi'ye döner, böylece park bir sonraki yolculuğun aday başlangıcı olarak kalır (Beklemede ile ParkEdildi algılamada aynı davranır). Aynı saha testinden: başlangıç zamanı geri alınırken Core Motion geçmişindeki düşük güvenli `automotive` kayıtları da sürüş sayılır (canlı algılamada düşük güvenli kayıtlar eskisi gibi yok sayılır); arka planda uyanıp GPS başlatılınca ısınma için kısa bir arka plan görevi (~30 sn) açılır.
- **Kurtarma:** Uygulama uzun süre uyanamadıysa, açılışta 7 günlük hareket geçmişinden kaçırılan yolculuklar rotasız, "kurtarılan" etiketiyle çıkarılır. Ayrıntı (28 Aralık 2026): motor dinlenmedeyken, başlangıçta ve uygulama öne gelince çalışır. Toplam en az ~5 dk `automotive` içeren (en az ~3 dk'sı orta/yüksek güvenli), 5 dk'dan uzun kesintiyle bölünen parçalar aday olur; kayıtlı herhangi bir yolculukla (10 dk pay ile) çakışan ve son 30 dk içinde biten parça alınmaz. Parkı, rotası ve mesafesi yoktur; bildirim göndermez; güncel parkı, geofence'i ve algılama durumunu değiştirmez; onaylanana kadar istatistiğe girmez (otobüs/taksi olabilir) ve elle park ona bağlanmaz. 60 dk'dan uzun tek bir `automotive` kaydı (telefon kapalıyken de böyle görünür) sürüş sayılmaz; ona en çok 5 dk kesintiyle bağlı parçalar da alınmaz. Kısmen yakalanmış bir yolculuğun kaydedilmeyen kalanı kurtarılmaz (kayıtla çakışır). Taranan zaman ileri taşınan bir işaretle tutulur: kurulumdan (ilk çalıştırmadan) önceki hareketler hiç okunmaz. Silinen yolculuk işareti kaydırmaz (taranmamış günler kaybolmasın); yalnızca başlangıç ve bitiş zamanı ~7 gün saklanır ve kayıtlı yolculuk gibi çakışma sayılır, böylece geri gelmez. "Geçmişi sil" işareti şimdiye alır, bu listeyi boşaltır. Hareket izni kapalıysa (reddedilmiş ya da kısıtlı) işaret şimdiye alınır, uygulama bu sürede en az bir kez çalıştıysa izin kapalıyken geçen günler sonradan okunmaz; henüz sorulmadıysa işaret yerinde kalır. İşaret ve liste yedeğe girmeyen dosyadadır (`Application Support/CarCrumb/missed-trips.json`); dosya yoksa ilk çalıştırma sayılır, kilit yüzünden okunamıyorsa hiçbir şey yapılmaz.

**Park bildirimi (22 Aralık 2026, kullanıcı isteği):** Motor otomatik bir parkı kaydettiğinde yerel bir bildirim gönderilir (yalnızca `UNUserNotificationCenter`; push yok, ağ yok). Başlık yüksek güvenli parkta "Park yerin kaydedildi", düşük güvenli parkta (bağlantısız "Olası park" dahil) "Olası park kaydedildi"; metin adres, koordinat ya da yer adı içermez (kilit ekranı gizliliği, widget kuralıyla aynı), ör. "Aracına dönerken yerini CarCrumb'da görebilirsin." Elle işaretlenen park bildirim göndermez; depoya yazılmayan park (daha güvenli park korunduysa, yolculuk satırı yoksa) da göndermez. Veritabanı kilitliyken (yeniden başlatma sonrası ilk kilit açılmadan) ertelenen park, bildirimi ancak kilit açılınca gerçekten yazılırsa gönderir; o sırada reddedilirse ya da araç yeniden yola çıktıysa göndermez. Park başına en fazla bir bildirim: tek sabit kimlik kullanılır, yeni park öncekinin yerini alır; kısa durakla bölünen yolculuğun durak parkı bildirim göndermez (araç aynı anda yeniden yola çıkmıştır) ve bir sonraki yolculuk başlayınca bildirim kaldırılır. Bildirime dokununca uygulama ana ekranda açılır, doğrudan harita açılmaz. İzin arka planda asla istenmez; bildirim yalnızca izin verilmişse (`authorized` / `provisional`) gönderilir. İzin, tek butonlu ("Devam") açıklama ekranından doğrudan sistem penceresiyle istenir. Ayarlarda "Park bildirimi" anahtarı vardır (varsayılan açık); kapatınca gönderilmiş bildirim de kaldırılır. "Geçmişi sil" gönderilmiş park bildirimini de kaldırır.

**Geçmişi silme kontrol listesi:** SQLite satırları (rota noktaları `trip_points` dahil) — kabul/ret edilmiş araç cihazları (`car_devices`) hariç: bunlar ayardır, Ayarlar'dan tek tek kaldırılır (20 Aralık 2026) + `VACUUM` + WAL checkpoint, motor durum dosyası (`state.json`) silinip motor IDLE'a alınır, CLMonitor park koşulu ve bekleme çemberi kaldırılır (monitör o an açılamıyorsa koordinatsız bir "silme bekliyor" işareti kalır; monitör açılınca, olaylar işlenmeden ve yeni koşul konmadan önce eski koşullar kaldırılır), kurtarma işareti şimdiye alınır ve silinen yolculuk aralıkları listesi boşaltılır, karar günlüğü (`decision-log.json`) silinir, sensör kaydı anahtarı kapatılır ve kayıt dizini (`traces/`) silinir, gönderilmiş park bildirimi kaldırılır (gönderilmek üzere olan ya da ertelenmiş bir yazımı bekleyen bildirim de iptal edilir).

**Saha sensör kaydı (21 Aralık 2026):** Sensör kaydı yalnızca debug derlemede değil, Teşhis ekranındaki "Sensör kaydı" anahtarıyla her derlemede açılabilir. Varsayılan kapalıdır, 7 gün sonra kendiliğinden kapanır (o zamana kadarki kayıtlar 14 gün sonra silinir); kayıt yalnızca cihazda (`Application Support/traces/`) tutulur, ağa gönderilmez, yalnızca kullanıcı paylaş menüsüyle dışarı alabilir; "Geçmişi sil" anahtarı da kapatır; anahtarı kapatmak ya da Teşhis'teki "Kayıtları sil" kayıtları siler. Kayıt ham koordinat içerdiği için yapay zekâya ya da başkasına yalnızca `scripts/anonymize-trace.js` çıktısı verilir.

**Karar günlüğü (28 Aralık 2026, kullanıcı kararı):** Kaçan bir yolculuğun nedeni ekran görüntüsünden tahmin edilmesin diye Teşhis'te "Son kararlar" sayfası vardır: uyanma nedeni, sürüşün başlaması ya da doğrulanmaması, çok kısa yolculuğun neden kaydedilmediği, yolculuğun neden parksız bittiği (2 Ocak 2027), olası park, yolculuğun ve parkın yazılması, kurtarma. Her kayıt yalnızca zaman, sabit bir olay kodu ve en çok iki sayıdır (ölçülen değer ve eşik; ör. 40 sn / 60 sn). Koordinat, adres, cihaz adı, yolculuk kimliği ya da serbest metin içermez; uzaklık 10 m'ye yuvarlanır. İstisna (31 Aralık 2026, kullanıcı kararı): park işaretindeki birkaç metrelik sapmanın nedeni görülebilsin diye kaydedilen parkın GPS hata payı ve park elle ayarlandığında otomatik yere uzaklığı tam metre yazılır; uzaklık yalnızca aynı parkın düzeltilmesinde ve en çok 500 m için yazılır (daha uzağı başka bir yerdir). Sensör kaydından ayrıdır ve her zaman açıktır. En çok 200 kayıt ve 7 gün tutulur; yedeğe girmeyen korumalı dosyadadır (`Application Support/CarCrumb/decision-log.json`), paylaşma düğmesi yoktur, "Geçmişi sil" temizler; tek bir yolculuğu silmek günlüğü değiştirmez (kayıtlarda yolculuk kimliği yoktur), satırlar en çok 7 gün kalır. Algılamayı hiçbir şekilde etkilemez: yazılamazsa sessizce atlanır.

**CarPlay denemesi (21 Aralık 2026):** Sahada kablosuz CarPlay adaptörü bağlı, navigasyon açık ve ses çalarken Teşhis "Ses çıkışı: Hoparlör" gösterdi. Teşhis ekranına bir "Araç sesini dene" butonu eklenir: o anki ses çıkışını, diğer seslerle karışan (`ambient` + `mixWithOthers`, sesi kesmeyen) kısa bir ses oturumu açıkken okunan çıkışı ve ses girişlerini yalnızca tür olarak (CarPlay / Bluetooth / hoparlör …) gösterir; cihaz adı ve kimliği göstermez, mikrofon izni istemez. Sonuca göre araç bağlantısı kuralı ayrıca güncellenir.

**Rota kaydı (26 Kasım 2026):** Yalnızca sürüş (DRIVING) sırasında, araç hızındaki (> 2,5 m/s) ve doğruluğu ≤ 30 m olan noktalar; son noktadan ≥ 25 m ya da ≥ 15 sn. Yolculuk başına en fazla 5000 nokta (aşılınca eşit seyreltilir). Mesafe, noktalar yazıldıkça biriktirilen haversine toplamıdır (seyreltmeden önce; sürerken de güncel, bitişte kesinleşir). Saat 60 sn'den fazla geri alınırsa kayıt yeni saatle devam eder. Kilitli cihazda (yeniden başlatma sonrası, kilit açılmadan) başlayan yolculuk rotasız kaydedilir. Rota yalnızca cihazda tutulur ve çizilir.

**Rota saklama süresi (26 Kasım 2026):** Ayarlanabilir: 3 ay / 12 ay (varsayılan) / süresiz. Süresi dolan yolculukların rota noktaları silinir (+ WAL kırpma); yolculuğun kendisi (tarih, süre, mesafe, durum) kalır. Gerekçe: süresiz rota geçmişi ev, iş ve tüm eski park yerlerini ortaya çıkarır; "son 3 park" kuralının gizlilik amacını korur. Süre, "şimdi" ile son yolculuğun bitişinden erken olana göre hesaplanır: cihaz saati ileri alınırsa yeni rotalar geri dönüşsüz silinmez; bunun bedeli, en son yolculuğun rotasının bir sonraki yolculuğa kadar kalmasıdır.

**Manuel düzeltmeler (28 Kasım 2026):** Kullanıcı en iyi bilen kişidir; elle yapılan düzeltme otomatik kararların önüne geçer.
- **Belirsiz yolculuğu onaylama / geri alma:** "Bu benim aracımdı" belirsiz yolculuğu onaylı yapar (istatistiğe girer; geriye dönük park yazılmaz). "Benim aracım değildi" onaylı yolculuğu belirsiz yapar; o yolculuğun parkı silinir.
- **Park yerini düzeltme:** Haritada seçilen nokta "elle" kaynaklı, yüksek güvenli park olur ve güncel parkın yerini alır; otomatik düşük güvenli bir kayıt onu ezemez, yalnızca sonraki bir yolculuğun parkı geçer. Ekranda "Elle düzeltildi" yazar; geofence yeni noktaya taşınır. Elle park, en yeni yolculuk kapalı ve onaylıysa ona bağlanır ve o yolculuğun yanlış otomatik parkının yerine geçer; aksi halde yolculuğa bağlanmaz. Sürüş sırasında elle park yapılamaz. Bağlandığı yolculuk belirsiz yapılır, silinir ya da bir birleştirmede önceki yolculuk olursa elle park da silinir.
- **Tek yolculuğu silme:** Yolculuk, rotası ve parkı kalıcı silinir (onaylı); güncel park silinirse bir önceki park güncel olur, geofence ona taşınır ya da kalkar.
- **Bölme:** Yolculuk rota üzerindeki bir noktadan ikiye bölünür; kayıtlı toplam mesafe parçaların rota uzunlukları oranında paylaştırılır (toplam korunur), park sonraki parçada kalır. Yeni parça listede asıl yolculuğun hemen ardından gelir (`trips.listOrder`).
- **Birleştirme:** Ardışık iki yolculuk tek yolculuk olur (aradaki park silinir, sonrakinin parkı kalır); biri belirsizse sonuç belirsizdir (sonuç belirsizse park da silinir).
- **Elle park bağı (29 Kasım 2026):** Elle park yalnızca en yeni yolculuk kapalı, belirsiz değil ve son 12 saat içinde bittiyse ona bağlanır; daha eskiyse hiçbir yolculuğa bağlanmaz ve eski yolculuğun parkı korunur. Elle eklenen yolculuğun hemen ardından açılan pin sayfası, o yolculuk en yeniyse ona doğrudan bağlar (12 saat sınırı aranmaz).

**Konumsuz mod araçları (29 Kasım 2026):** Konum izni olsa da olmasa da her zaman kullanılabilir; konum kapalıyken ana ekranda öne çıkar.
- **Park yerini işaretle:** Kayıtlı park olmasa da haritada nokta seçilerek elle park yazılır (yukarıdaki elle park kuralları). Konum izni yoksa harita mavi nokta göstermez.
- **Yolculuk ekle:** Başlangıç ve bitiş tarih/saati zorunlu, mesafe (km) isteğe bağlı; rota yoktur. Onaylı ve "Elle eklendi" etiketli kaydedilir (`trips.source = 'manual'`), istatistiğe girer. Bitiş başlangıçtan sonra ve şimdiden ileride olamaz; süre en çok 24 saat, mesafe en çok 2000 km. Başka bir yolculukla (sürmekte olan dahil) zaman olarak çakışamaz; sürüş sırasında eklenemez. Listede başlangıç zamanına göre yerine girer (`trips.listOrder`). Kaydedince, yolculuk en yeniyse park pini sayfası açılır (atlanabilir).
- Elle eklenen yolculuk silinebilir; bölünemez (rotası yok), birleştirilemez ve "Benim aracım değildi" yapılamaz (yanlışsa silinir). Tek silme ve "Geçmişi sil" onu da kapsar; saklama süresi yalnızca rotaları sildiği için ona dokunmaz.

**Otopark notu (31 Aralık 2026, kullanıcı onayı):** Güncel parka ana ekrandan kısa bir not yazılabilir (ör. "B2, mavi kolon, 47"; en çok 80 karakter, tek satır). Not o parka aittir: yeni park notsuz başlar, sürüşte önceki parkın notu değiştirilemez (güncel park o sırada hâlâ öncekidir, not yanlış parka giderdi); olası parkta ("Park ediliyor") yazılan not süren yolculukta bekler, park yazılınca aynı işlemde ona geçer, araç gerçekten yola devam edince (sürüş hızında iyi bir GPS noktası; yalnızca "araçta" bildirimi yetmez), park 40 m'den uzağa yazılınca ya da yolculuk parksız bitince silinir (31 Aralık 2026, kullanıcı onayı; bilinen sınır: GPS'siz otoparkta not yazıp başka kata geçince araç hareketi görülemez, not kalır ve elle düzeltilir), "Park yerini düzelt" aynı parkı en çok 500 m taşıdığında not korunur (daha uzağı başka bir yerdir, not silinir), park silinince not da silinir; önceki parkların notu listede salt okunur görünür. Not kişisel serbest metindir: yalnızca veritabanında durur; bildirime, widget'a, "Son kararlar"a, sensör kaydına ve loga yazılmaz, ağa gönderilmez. Fotoğraf bilinçli olarak yok (kamera izni ister).

**Kat tahmini, 1. adım: ölçüm (31 Aralık 2026, kullanıcı onayı):** Kapalı otoparkta aracın kaç metre indiğini ya da çıktığını bulmak için basınç sensörü artık GPS'in açık olduğu sürece (olası sürüş, sürüş, olası park) çalışır; önceki "yalnızca olası parkta açık" kuralının yerine geçer. Ölçülen: yürümenin başladığı andaki göreli yükseklik ile o ana kadarki son iyi (≤ 20 m) GPS noktasındaki yükseklik arasındaki fark. Bu adımda ekranda kat gösterilmez; otomatik park yazılınca fark "Son kararlar"a 0,1 m duyarlıkla yazılır (yürüme hiç görülmediyse, çok kısa yolculukta ya da ölçüm yoksa yazılmaz). Park algılaması değişmez: durum makinesi yükseklik okumalarını eskisi gibi yalnızca olası parkta alır. Yeni izin gerekmez. Ekranda "girişten yaklaşık 2 kat aşağıda" gösterimi, sahadan 3–4 otopark ölçümü doğru çıktıktan sonra ayrıca kararlaştırılır.

## Teknik kararlar

Algılama ve veri yazımı tamamen Swift'te; React Native yalnızca arayüz. Uygulama arka planda uyandığında JS tarafı hazır olmayabilir.

| Karar | Seçim | Gerekçe |
| --- | --- | --- |
| Arayüz | React Native + Expo (dev client) + TypeScript | Windows'ta geliştirme; EAS ile bulutta iOS derlemesi |
| Tasarım sistemi | `@expo/ui` (SwiftUI bileşenleri) + kendi token'larımız (renk, tipografi, boşluk, köşe) ve küçük bir CarCrumb bileşen seti | iOS'a yerli görünüm; Dynamic Type, karanlık mod ve erişilebilirlik sistemden gelir. Ekranlar doğrudan stil değeri yazmaz, token ve bileşen kullanır (24 Kasım 2026) |
| Native modül | Swift, Expo Modules API | Core Location, Core Motion, AVAudioSession, CMAltimeter erişimi |
| Minimum iOS | 18 | `CLServiceSession` ve teşhis bayrakları; iOS 17 desteği bakım yükünü artırır |
| Veritabanı | SQLite (GRDB, WAL), **tek yazıcı Swift** | İki yazıcı arka planda bozulma riski; JS native modül üzerinden okur |
| Dosya koruması | `completeUntilFirstUserAuthentication` | Kilitli telefonda arka planda yazabilmek için |
| Durum makinesi | Saf fonksiyon: `reduce(state, event, now) -> (state, [Effect])` | Sensör kayıtlarıyla deterministik test |
| Derleme | TestFlight: EAS derleme aracı GitHub Actions'ın Mac'inde (`testflight.yml`, elle başlatılır); EAS Build (bulut) yedek ve cihaz içi geliştirme derlemeleri için | Mac gerekmez. EAS ücretsiz planı ayda 15 iOS derlemesiyle sınırlı; herkese açık repoda GitHub'ın standart Mac'leri ücretsiz (31 Aralık 2026, kullanıcı isteği) |

**Test stratejisi:** Teşhis'teki "Sensör kaydı" anahtarı açıkken (her derlemede) gerçek iPhone'daki ham sensör akışı (konum, motion activity, ses rotası) JSON olarak dışa aktarılır. Bu kayıtlar CI'da durum makinesine tekrar oynatılır; her saha senaryosu kalıcı bir regresyon testine dönüşür.

Zorunlu senaryo seti: normal sürüş, trafik ışığı ve 2 dk sıkışık trafik, park edip yürüme, kapalı otopark, otobüs, taksi, benzin istasyonu, telefonu araçta unutma, zorla kapatılmış uygulama.

## App Store ve izinler

Arka plan konumu uygulamanın kendisi olduğu için gerekçemiz güçlü; reddedilme riski izin akışının biçiminde ve konumsuz modda.

| Kural | Gereklilik | Bizim çözümümüz |
| --- | --- | --- |
| 2.5.4 Arka plan konumu | Temel işlevle doğrudan ilgili olmalı; "While Using"in neden yetmediği gösterilmeli | Demo videosu: telefon cepte, uygulama kapalı, yolculuk ve park otomatik kaydediliyor |
| 5.1.5 Konum servisleri | Konum kapalıyken uygulama işlevsiz olmamalı | Konumsuz mod: manuel park pini, manuel yolculuk, geçmiş |
| 5.1.1(iv) Ön izin ekranı | Açıklamadan sonra her zaman sistem izin penceresine geçilmeli; "Şimdi değil" butonu olamaz | Tek butonlu açıklama ekranları; reddetme sistem penceresinde |
| 5.1.1 Privacy manifest | `PrivacyInfo.xcprivacy` zorunlu | Proje iskeletine baştan eklenecek |
| Gizlilik etiketi | Gerçek davranışla tutarlı olmalı | "Data Not Collected"; analitik ve crash SDK'ları bu beyana göre seçilecek |

**İzin akışı (26 Kasım 2026):** Sırayla "While Using", hareket, ardından ayrı bir açıklama ekranıyla "Always" yükseltmesi istenir; her biri tek butonlu açıklama ekranı. Always ilk algılamaya bırakılmaz: While Using ile iOS uygulamayı arka planda uyandırmadığı için o an çoğu kullanıcıda hiç gelmez. iOS yükseltme penceresini bir kez gösterir; reddeden kullanıcıya ana ekranda Ayarlar'a yönlendiren kart gösterilir. Konum Servisleri kapalıysa ya da hareket algılama yoksa ilgili adım atlanır. Dördüncü adım (22 Aralık 2026, "Park bildirimi"): bildirim izni, yine tek butonlu ("Devam") açıklama ekranından doğrudan sistem penceresiyle; yalnızca konum izni verildiyse gösterilir (konumsuz modda park algılanmaz, bildirimin anlamı yoktur), yalnızca bir kez sorulur ve sorulduğu "soruldu" işaretiyle kaydedilir.

**Diller (22 Aralık 2026, kullanıcı kararı):** Uygulama 10 dilde: Türkçe (kaynak dil), İngilizce, Almanca, Fransızca, İspanyolca, İtalyanca, Portekizce (Brezilya), Arapça, Japonca, Basitleştirilmiş Çince (`tr`, `en`, `de`, `fr`, `es`, `it`, `pt-BR`, `ar`, `ja`, `zh-Hans`). Dili cihaz dili belirler; uygulama içinde ayrı dil seçimi yoktur. Cihaz dili bunlardan biri değilse İngilizce gösterilir (`CFBundleDevelopmentRegion: en`). Kapsam: arayüz, iOS izin pencereleri (`InfoPlist.strings`), park bildirimi (`Localizable.strings`; Swift okur, JS çalışmadan da doğru dilde) ve her dil için ayrı mağaza sayfası. Kaynak: arayüz metinleri `src/i18n/<dil>.ts` (ana dosya `tr.ts`), iOS izin ve bildirim metinleri `locales/<dil>.json` (Expo `locales`), mağaza metinleri `docs/store/listings.json`. Arapça sağdan sola (RTL) desteklenir. Bildirim metinleri her dilde de konum bilgisi içermez.

**Sade ana ekran (28 Aralık 2026, kullanıcı kararı):** Ana ekranda park yeri küçük bir haritada gösterilir; altında park zamanı ve tek ana düğme ("Aracıma git") vardır. "Park yerini düzelt" tam ekran park haritasının altındadır; park yoksa ya da konum kapalıysa ana ekranda kalır (29 Aralık 2026). Park zamanı ilk 12 saat "2 saat önce · 14:32", sonra gün ve saat olarak yazılır (29 Aralık 2026). Son üç yolculuk ana ekranda, tümü "Tüm yolculuklar"da. Ayarlar sağ üstte simge, Teşhis Ayarlar'ın altında, "Yolculuk ekle" yolculuk listesinde (konum kapalıyken ana ekranda öne çıkmaya devam eder). Yolculuk listesi günlere bölünür; gün başlığında toplam mesafe ve süre yazar. Toplama yalnızca onaylı ve bitmiş yolculuklar girer; birinin mesafesi bilinmiyorsa yalnızca süre yazılır. Yolculuk sayfasında saatler, süre ve mesafe tek satırda özetlenir (29 Aralık 2026). Algılama durumu yalnızca bir şey olurken (hareket, sürüş, park ediliyor) gösterilir. Yolculuk sayfasında "Belirsiz" ve "Kurtarılan" için doğrudan "Bu senin aracın mıydı?" sorulur; böl, birleştir, sil ve onaylı yolculukta "Benim aracım değildi" kapalı "Düzenle" altında durur. Hiçbir özellik kaldırılmadı; "Olası park" ve tahmini yer açıklamaları kalır.

**Tam ekran harita (28 Aralık 2026, kullanıcı isteği):** Ana ekrandaki küçük park haritası sabit kalır ki üzerinde kaydırınca sayfa kaysın; dokununca ya da köşesindeki simge düğmesiyle (VoiceOver'da "Tam ekran harita"; 29 Aralık 2026) gezilebilen, yakınlaştırılabilen tam ekran harita açılır (konum izni varsa mavi nokta da görünür). Yolculuk sayfasındaki rota haritasının köşesinde de aynı düğme vardır. Tam ekran park haritası ve elle park seçme haritası uygulama arka plandayken kaldırılır (mavi noktayı izleyip karo istemesin); dönüşte park yerinden yeniden açılır.

**Yürüyüş rotası:** Park konumu yalnızca kullanıcı "Aracıma git" (ya da önceki bir parkta "Bu parka rota") düğmesine dokununca Apple Haritalar uygulamasına aktarılır (`maps://`); CarCrumb kendisi hiçbir sunucuya veri göndermez. Ana ekrandaki park haritası, ekran her açıldığında MapKit'in park çevresindeki bölgenin karolarını Apple'dan istemesi demektir (rota haritasıyla aynı; işaretin kendisi gönderilmez, ama istenen bölge parkın yaklaşık yerini belli eder). Bu yüzden ana ekran haritası yalnızca uygulama ön plandayken çizilir ve güncellenir; arka planda yazılan park için karo istenmez. Uygulama değiştirici görüntüsünde haritanın görünebilmesi kabul edildi. Gizlilik etiketi "Data Not Collected" olarak kalır.

**Google Haritalar seçeneği (28 Aralık 2026, kullanıcı kararı):** Ayarlar → "Yol tarifi"nden "Aracıma git"in açacağı uygulama Apple Haritalar (varsayılan) ya da Google Haritalar seçilir. Google için resmî bağlantı kullanılır (`https://www.google.com/maps/dir/?api=1…`): ücretsizdir, API anahtarı ve SDK gerektirmez; uygulama yüklü değilse tarayıcı açılır. Park konumu yalnızca kullanıcı Google'ı seçip düğmeye dokununca Google'a geçer; seçimin altında yazar. Uygulama içi haritalar Apple MapKit olarak kalır: Google Maps SDK'nın temel haritası ücretsiz olsa da IP adresi ve takma kimlik topladığı için gizlilik etiketini değiştirir, ayrıca API anahtarı ister.

**CarPlay:** Önce widget (bkz. Kapsam ve yol haritası). Driving Task uygulaması yapılırsa: kategori Driving Task. Ana şablon dahil en fazla iki şablon; konum bulucu olamaz ve özel harita kullanamaz. Rolü yolculuk durumu, iş/kişisel etiketleme ve "Buraya park ettim" düğmesiyle sınırlı.

## İş modeli ve marka

Temel özellikler ücretsiz, abonelik yok; ileride tek seferlik bir "Pro" satın alımı. Sunucu olmadığı için sabit işletme maliyeti sıfır.

- **Pro içeriği (v2):** Çoklu araç, km raporu dışa aktarma, iCloud senkronizasyonu.
- **Fiyat referansı:** Trips ayda 4,99 USD, yılda 39,99 USD, ömür boyu 49,99 USD. Türkiye için daha düşük yerelleştirilmiş fiyat. Kesin fiyat açık soru.

**İsim: CarCrumb.** "DriveMate" App Store'da en az iki uygulamada kullanılıyor ve bırakıldı. CarCrumb için App Store'da ya da marka kayıtlarında birebir eşleşme bulunmadı. Tek çakışma riski, aynı isimde geliştirme aşamasındaki bir oto meraklısı arşiv sitesi ([portföy sayfası](https://palmerlarson.com/projects/carcrumb/)); kayıtlı bir şirket olarak görünmüyor.

Kalan kontroller:

- [ ] `carcrumb.com` ve `carcrumb.app` domain müsaitliği
- [ ] TÜRKPATENT, EUIPO ve USPTO'da 9. sınıf (yazılım) marka araması
- [ ] App Store Connect'te isim rezervasyonu
- [ ] Sosyal medya kullanıcı adları

## Geliştirme süreci ve araçlar

Kodu Claude Code ajanları yazar; Tech Lead ana oturumdur ve alt ajanları koordine eder. GitHub Actions'ta AI incelemesi yok; CI yalnızca derleme ve test için.

**Ajan ekibi** (`.claude/agents/`):

| Ajan | Görev | Kod değiştirir mi |
| --- | --- | --- |
| Tech Lead (ana oturum) | İşi böler, sonuçları birleştirir, son karar | Evet |
| ios-native | Swift modülü, durum makinesi, sensörler, config plugin | Evet |
| qa | Test yazar ve çalıştırır, senaryo doğrulama | Sadece test |
| reviewer | Mimari, durum makinesi, thread güvenliği | Hayır |
| security | Konum sızıntısı, loglar, dosya koruması, izinler | Hayır |

`/review` komutu reviewer, qa ve security'yi paralel çalıştırır ve ONAY ya da DÜZELTME GEREKLİ kararı verir.

**Topluluk skill'leri:**

| Araç | Karar | Ne zaman |
| --- | --- | --- |
| Superpowers | Kur: ana iş akışı (beyin fırtınası, TDD, alt ajanlarla geliştirme) | Proje başlarken |
| Ponytail | Kur; algılama motorunda kestirmeler sorgulanarak | Proje başlarken |
| Matt Pocock `git-guardrails` | Sadece bu hook; tehlikeli git komutlarını engeller | Proje başlarken |
| Cloudflare Security Audit | Bir kez çalıştır | Yayından önce |
| Graphify | Bekle | Kod tabanı ~50+ dosyayı geçince |
| Diagram Design | Bekle | Mimari dokümanları için |
| Impeccable | Bekle | Sadece tanıtım web sitesi için |
| Addy Agent Skills, Matt Pocock (tam paket) | Kurma: Superpowers'la çakışır | — |
| Hallmark, Taste Skill | Kurma: web (HTML/CSS) odaklı, React Native'e aktarılamaz | — |
| Anatomy | Kurma: konuyla ilgisiz | — |
| Claudex Loop | Kurma: Codex CLI ve OpenAI aboneliği ister | Gerekirse kritik planlar için |

Görselleştirme isteğe bağlı: Pixel Agents, ajanları piksel ofis karakterleri olarak gösterir.

## Riskler ve açık konular

En büyük risk teknik: iOS'un arka plan davranışı belgelerde anlatıldığı kadar güvenilir değil. İlk saha testi bunu ölçmek için tasarlanmalı.

| Risk | Etki | Önlem |
| --- | --- | --- |
| iOS 26'da zorla kapatılan uygulama yeniden başlatılmıyor ([forum raporu](https://developer.apple.com/forums/thread/826964)) | Yolculuk ve park kaçar | Park noktası geofence'ı; kurtarma modu; kullanıcıya onboarding'de tek cümle; ilk saha testi bu senaryo |
| iOS 18'de yeniden başlatmada `insufficientlyInUse` bayrağı ([forum](https://developer.apple.com/forums/thread/765063)) | Canlı konum güncellemeleri gelmez | Teşhis ekranında görünür kıl; `CLServiceSession` ile oturum yönetimi |
| Core Motion `automotive` güveni araçtayken bile düşük kalabiliyor | Yolculuk geç başlar ya da kaçar | Tek başına kullanılmaz; hız ve araç bağlantısıyla birleştirilir |
| Otobüs ve taksi araç gibi görünür | Yanlış yolculuk, yanlış park | Araç bağlantısı yoksa "belirsiz" kayıt; park yalnızca düşük güvenle ("Olası park") yazılır, önceki park alternatif olarak kalır; geofence yalnızca uyandırıcı olarak bu parka taşınır (22 Aralık 2026) |
| Kapalı otoparkta GPS kaybı | Park noktası yanlış | Son güvenilir nokta + doğruluk değeri; kat tahmini (v1.1) |
| "Always" izni reddi | Otomatik mod çalışmaz | Konumsuz mod; bağlamlı yükseltme isteği |

Açık sorular:

- [ ] Pro fiyatı ve Türkiye yerelleştirmesi
- [ ] Durma eşiğinin varsayılan değeri (saha verisiyle belirlenecek)
- [ ] Park geofence yarıçapı (öneri ~150 m, sahada doğrulanacak)
- [x] Harita: Apple MapKit, `expo-maps` ile (26 Kasım 2026). Ücretsiz, API anahtarı yok; rota çizgisi cihazda çizilir, CarCrumb rota noktalarını hiçbir sunucuya göndermez. Harita gösterilirken MapKit görünen bölgenin karolarını Apple'dan ister (Apple Haritalar kullanımıyla aynı; Apple çerçevesi olduğu için "Data Not Collected" beyanını değiştirmez). Google Maps SDK gizlilik etiketini değiştireceği için seçilmedi.
- [ ] Test için kullanılacak iPhone ve iOS sürümleri
