# RateHelper v5.1.1

*(25 Aralık 2026)*

## Öne çıkanlar

Bu sürüm **veri güvenliği, sayaç doğruluğu ve Android kararlılığı** odaklı bir bakım güncellemesidir; ekran düzeni ve Cloudflare Worker arka ucu değişmemiştir.

- **Güvenli sayaç senkronizasyonu (baloncuk ↔ ana ekran):** Vardiya sayaçları, dokunuş geçmişi ve çökme günlüğü için isolate'ler arası dosya kilidi eklendi. Baloncuk, ana ekran, direksiyon tuşu ve bildirim panelinden aynı anda gelen dokunuşlar artık birbirini ezmiyor.
- **Otomatik hafta geçişi (Pazartesi 04:00 Europe/Warsaw):** Sürücü yalnızca baloncuktan çalışsa veya ana ekranı gece boyunca açık bıraksa bile bitmiş hafta arşive alınıp yeni hafta temiz başlıyor. **Kazanç ve yakıt fişleri eskisi gibi Pazartesi 00:00'da sıfırlanmaya devam eder.**
- **Dokunuş kaybetmeyen Geri Al (Undo):** Geri Al artık tüm eski durumu geri yüklemek yerine yalnızca ana ekranda yapılan son değişikliği geri alıyor; arada baloncuktan gelen dokunuşlar korunuyor.
- **Daha güvenli yedek geri yükleme:** Geri yükleme sırasında geçerli hafta damgası doğru yazılıyor ve eski bekleyen haftalar temizleniyor; yarım kalan bir geri yüklemede işlem öncesi tam durum (`weekStartMs` ve bekleyen haftalar dahil) kurtarılıyor. GitHub ağ izinleri geri yüklemede üzerine yazılmıyor.
- **Daha hassas kazanç hesapları ve bozuk kayıt koruması:** Kuruş yuvarlaması düzeltildi (eski haftalarda ±1 grosz fark görülebilir) ve okunamayan bozuk kayıtlar karantinaya alınıyor. Form üst sınırları ve yakıt fişi silme sonrası Geri Al davranışı iyileştirildi.
- **Daha kararlı baloncuk ve direksiyon kontrolü:** Açık baloncuk yeniden açıldığında yeni görünümü kapatan hata giderildi, null/hatalı IPC argümanlarına karşı koruma eklendi, bildirimde monokrom ikon ve `FLAG_IMMUTABLE` uygulama açma intent'i kullanıldı. Direksiyon/bildirim dokunuşlarında geç ACK telafisi ve erişilebilirlik servisi dinleyici sızıntısı düzeltildi.
- **Akıcı Android ve Android 8/9 uyumluluğu:** Yedek dosyaları, ekran görüntüsü kopyalama ve APK doğrulama işlemleri ana thread dışına (`BackgroundIo`) alındı. Android 8 `longVersionCode` çökmesi giderildi, Android 9 için APK imza fallback'i eklendi, konum iptali provider başına ayrı `CancellationSignal` ile düzeltildi ve pil optimizasyonu ayar ekranı açılışı sağlamlaştırıldı.
- **Cihaz ABI'sine uygun OTA güncelleme:** Güncelleyici artık cihazın mimarisine uygun APK'yı seçiyor (`arm64-v8a` / `armeabi-v7a` / `x86_64` → `universal`) ve ABI uyuşmazlığını (`abi_mismatch`) ayırt ediyor. `apk_sha256` isteğe bağlı kalmaya devam ediyor. Kullanılmayan `url_launcher` bağımlılığı kaldırıldı.

## Sürücüler için notlar

- **Sunucu değişikliği gerekmez:** v5.1.0 kullanıyorsan ORLEN yakıt fiyatları, hata bildirimi ve anket mevcut arka uçla aynen çalışır.
- **Veriler korunur:** Güncelleme sırasında sayaçlar, haftalık arşiv, kazançlar, fişler ve ayarlar silinmez.
- **Yedek dosyası şifreli değildir:** Dışa aktarılan JSON dosyasını hassas veri gibi sakla.
