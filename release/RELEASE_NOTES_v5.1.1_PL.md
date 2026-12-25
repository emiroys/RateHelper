# RateHelper v5.1.1

*(25 grudnia 2026)*

## Najważniejsze zmiany

Aktualizacja skupia się na **bezpieczeństwie danych, dokładności liczników i stabilności Androida** — bez zmian w układzie ekranów ani w backendzie Cloudflare Worker.

- **Bezpieczna synchronizacja liczników (dymek ↔ ekran główny):** dodano blokadę plików między izolatami dla liczników zmiany, historii stuknięć i dziennika awarii. Jednoczesne stuknięcia z dymka, ekranu głównego, kierownicy lub powiadomień nie nadpisują się nawzajem.
- **Automatyczne przejście tygodnia (poniedziałek 04:00 Europe/Warsaw):** liczniki zmiany automatycznie przenoszą zakończony tydzień do archiwum nawet wtedy, gdy kierowca pracuje z samego dymka lub zostawi ekran główny otwarty przez noc. **Rozliczenia zarobków i paragony paliwowe bez zmian resetują się w poniedziałek o 00:00.**
- **Cofanie (Undo) bez utraty stuknięć:** przycisk Cofnij odejmuje teraz tylko ostatnią zmianę wykonaną na ekranie głównym zamiast przywracać cały stary stan — stuknięcia z dymka wykonane chwilę później zostają zachowane.
- **Pewniejsze przywracanie kopii zapasowych:** przywracanie zapisuje poprawny znacznik tygodnia i czyści stare tygodnie oczekujące na archiwizację, a przerwane przywracanie odtwarza pełny stan sprzed operacji (w tym `weekStartMs` i oczekujące tygodnie). Zgody sieciowe GitHub nie są nadpisywane podczas przywracania.
- **Dokładniejsze zarobki i ochrona przed uszkodzonymi danymi:** poprawiono zaokrąglanie kwot (half-away-from-zero, możliwe ±1 grosz różnicy przy przeliczaniu starych tygodni) oraz dodano kwarantannę uszkodzonych wierszy przy odczycie danych. Poprawiono limity pól formularza i cofanie usunięcia paragonu paliwowego.
- **Stabilniejszy dymek i sterowanie z kierownicy:** naprawiono błąd zamykający nowo otwarty dymek przy ponownym `showOverlay`, dodano ochronę przed brakiem argumentów IPC, ikonę monokromatyczną w powiadomieniu oraz `FLAG_IMMUTABLE` dla otwierania aplikacji. Poprawiono opóźnione potwierdzenia (ACK) z kierownicy/powiadomień i wyciek nasłuchiwacza w usłudze ułatwień dostępu.
- **Płynniejszy Android i zgodność z Androidem 8/9:** ciężkie operacje plikowe (kopie zapasowe, zrzuty ekranu, sprawdzanie APK) przeniesiono z głównego wątku do wątku w tle (`BackgroundIo`). Naprawiono awarię `longVersionCode` na Androidzie 8, dodano zapasowe sprawdzanie podpisu APK na Androidzie 9, poprawiono anulowanie zapytań lokalizacji (osobny `CancellationSignal` na każdego dostawcę) i otwieranie ustawień baterii.
- **Aktualizacje OTA dopasowane do ABI urządzenia:** aplikacja wybiera teraz paczkę APK odpowiednią dla architektury telefonu (`arm64-v8a` / `armeabi-v7a` / `x86_64`, z fallbackiem do `universal`) i rozpoznaje niezgodność ABI (`abi_mismatch`). Pole `apk_sha256` pozostaje opcjonalne. Usunięto nieużywaną zależność `url_launcher`.

## Ważne dla kierowców

- **Bez zmian po stronie serwera:** jeśli używasz już v5.1.0, ceny paliw ORLEN, zgłaszanie błędów i ankieta działają na dotychczasowym backendzie bez dodatkowej konfiguracji.
- **Aktualizacja zachowuje dane:** wszystkie liczniki, archiwum tygodni, zarobki, paragony i ustawienia pozostają po instalacji.
- **Ostrożnie z kopią zapasową:** plik eksportu JSON nadal nie jest zaszyfrowany — traktuj go jak dane wrażliwe.
