# LyngView

[English](README.md) · **Polski**

LyngView to aplikacja na Apple TV, która wyświetla informacje o odtwarzaniu na wzmacniaczu **Lyngdorf TDAI-2210** i pozwala sterować odtwarzaczem pilotem. Dźwięk odtwarza wzmacniacz; Apple TV pokazuje metadane i wysyła polecenia przez sieć lokalną.

LyngView jest niezależnym, nieoficjalnym projektem. Nie jest powiązany z Lyngdorf Audio ani Steinway Lyngdorf. Producenci nie zapewniają wsparcia dla aplikacji. Znaki towarowe należą do ich właścicieli.

## Wymagania i instalacja

- Apple TV z tvOS 17 lub nowszym.
- Lyngdorf TDAI-2210 dostępny w tej samej sieci lokalnej co Apple TV.
- Do instalacji z tego repozytorium: Mac z Xcode, sparowane Apple TV i podpisywanie aplikacji własnym zespołem deweloperskim.

Opisana metoda instalacji to uruchomienie aplikacji z Xcode na własnym Apple TV. Szczegółowe kroki znajdują się w [przewodniku instalacji i budowania](docs/development.md#apple-tv-installation). Ten sam przewodnik opisuje uruchomienie w symulatorze.

## Język aplikacji

LyngView używa polskiego, gdy pierwszy preferowany język Apple TV jest polski. Dla angielskiego i wszystkich pozostałych języków używa angielskiego, również gdy polski jest dalej na liście preferencji. Aplikacja uwzględnia zmianę języka przy uruchomieniu lub powrocie do aktywnego stanu. Nie ma osobnego przełącznika języka.

Format liczb wynika z ustawień regionu. Tytuły, wykonawcy oraz nazwy presetów i wejść ze wzmacniacza zachowują oryginalną treść.

Poniższe instrukcje używają polskich nazw przycisków.

## Pierwsze połączenie

1. Uruchom LyngView. Aplikacja próbuje połączyć się z `tdai2210.local`.
2. Jeśli wzmacniacz ma inny adres, otwórz **Ustawienia → Połączenie → Zmień adres** albo przycisk **Połączenie** widoczny bez połączenia.
3. Wpisz nazwę hosta lub adres IPv4, np. `tdai2210.local` albo `192.168.1.50`, bez `http://` i numeru portu. Zatwierdź połączenie.
4. Uruchom odtwarzanie na wzmacniaczu, np. przez Spotify Connect, lub wybierz zapisany preset w LyngView.

Podczas stabilnego odtwarzania przez Spotify Connect pasek postępu przesuwa się lokalnie. LyngView sprawdza pozycję co 5 sekund i nadal nasłuchuje zmian utworu. Przewinięcie z telefonu może być widoczne z kilkusekundowym opóźnieniem.

Adres wzmacniacza jest zapamiętywany. Zakres metadanych i dostępne przyciski zależą od wybranego źródła.

## Obsługa pilotem

Strzałki przenoszą fokus między elementami, przycisk wyboru wykonuje akcję, a **Back/Menu** wraca z otwartego widoku.

### Utwory i przewijanie

Ekran eksponuje okładkę, tytuł i wykonawcę. Podstawowe sterowanie używa ikon; presety i informacje pokazują krótki podpis po ustawieniu fokusu. Pełne metadane i parametry źródła otwiera ikona **Informacje**. **Pauza/Wznów**, **Następny** i **Poprzedni** są dostępne, gdy pozwalają na nie źródło i aktualny stan odtwarzania. Przycisk **Play/Pause** pilota wykonuje główną dostępną akcję na ekranie odtwarzania; nie steruje odtwarzaczem w otwartych panelach.

Gdy źródło nie podaje tytułu, ekran pokazuje stan odtwarzania, wykonawcę i podpisany album, jeśli są dostępne. Nazwa albumu lub playlisty nie zastępuje utworu. Bez okładki opis jest wyśrodkowany. Układ C przeznacza do czterech wierszy na długie tytuły. Pełne dane znajdziesz w **Informacjach**. Strzałka u dołu panelu wskazuje dalszą treść.

Gdy sterowanie znika po zatrzymaniu, fokus wraca do **Presetów**. Jeśli lista jest pusta, uruchom muzykę w aplikacji źródłowej.

Jeśli źródło obsługuje przewijanie:

1. Ustaw fokus na pasku postępu.
2. Strzałkami lewo/prawo wybierz pozycję w krokach po 10 sekund.
3. Zatwierdź przyciskiem wyboru. Opuszczenie paska anuluje niezapisany wybór.

W trakcie odtwarzania wybrane przesunięcie podąża za muzyką: **+10 s** oznacza dziesięć sekund do przodu w chwili zatwierdzenia, nie w chwili naciśnięcia strzałki. Podczas pauzy wybierasz stałą pozycję. Dymek pokazuje cel i różnicę w sekundach, a turkusowy znacznik bieżącą pozycję. Zmiana utworu, pauza, wznowienie lub osiągnięcie celu anuluje wybór. Gdy przestają napływać świeże dane pozycji, pasek zatrzymuje się i anuluje wybór. Przewijanie wraca po odebraniu aktualnej pozycji.

### Spokojne słuchanie

Po 8 sekundach odtwarzania bez użycia pilota znikają przyciski i liczniki czasu. Okładka, tytuł i wykonawca nie zmieniają położenia. Radio bez czasu trwania ma oznaczenie **Na żywo**. Pierwsza strzałka lub przycisk wyboru tylko odsłania sterowanie, bez komendy ani przewijania. Fokus wraca do poprzedniej dostępnej akcji. Dedykowany **Play/Pause** pilota nadal wykonuje główną akcję; **Back/Menu** zachowuje zwykłe działanie.

Na rozpoznanym wejściu zewnętrznym, np. TV ARC, przyciski również znikają po 8 sekundach, jeśli wzmacniacz podał pełny stan. Wejście, dostępny format, profil, głośność i wyciszenie pozostają na ekranie. Sam wybór wejścia nie blokuje wygaszacza tvOS.

W **Ustawienia → Wygląd odtwarzania → Podczas odsłuchu** najedź na opcję, aby przeczytać jej opis. **Minimalne** pokazuje tytuł i wykonawcę. Gdy brakuje tytułu, główne miejsce zajmuje wykonawca, a jeśli i jego brakuje — nazwa albumu z oznaczeniem „Album”. Układ ten pozostaje także po utracie połączenia, przy ostatnich znanych danych. **Standardowe** dodaje album i cienki pasek postępu u dołu ekranu, a **Hi-Fi** (domyślnie) także format źródła i profil wzmacniacza. Jeśli album powtarza tytuł i wykonawcę, jego pełna nazwa pozostaje w **Informacjach**.

W układzie kinowym przy czterowierszowym tytule wykonawcy mogą zająć dwa wiersze, jeśli jest na to miejsce. Album znajdziesz wtedy w **Informacjach**, razem z pełnym tytułem i listą wykonawców.

Gdy lista wykonawców jest za długa, aplikacja skraca ją między nazwami, a pojedynczą długą nazwę między słowami. Pełny tekst pozostaje dostępny w **Informacjach** i w VoiceOver.

Wejście, głośność i wyciszenie pozostają widoczne w każdym wariancie, jeśli wzmacniacz je udostępnia. Komunikat o braku lub niepełnych danych wzmacniacza pozostaje przy źródle również po ukryciu sterowania. Szczegóły błędu znajdziesz w **Diagnostyce**.

Po zmianie głośności lub wyciszenia przez dwie sekundy widać nowy stan również nad otwartym panelem. Podczas przewijania oraz gdy dół ekranu zajmuje komunikat lub pasek postępu bez przycisków, wskaźnik pojawia się w nagłówku. Nie przejmuje fokusu pilota i przyciemnia się razem z ekranem.

Podczas odtwarzania utworu lub radia LyngView wstrzymuje automatyczne uruchamianie wygaszacza tvOS na głównym ekranie odtwarzania. Po pauzie, zatrzymaniu, utracie połączenia, otwarciu panelu lub wyjściu z aplikacji znów obowiązują ustawienia systemowe.

W **Wyglądzie odtwarzania** tryb wieczorny przyciemnia informacje o utworze i ogranicza jasność okładki oraz tła. Po ukryciu sterowania szczególnie jasne okładki dodatkowo przygasają. Ochrona OLED działa niezależnie od wygaszacza tvOS. Przyciemnia ekran po 3 i 10 minutach bezczynności, także podczas pauzy. Przy włączonej opcji **Zwiększ kontrast** tekst zachowuje jasność, a ochrona OLED nie przyciemnia ekranu. Po 10 minutach nadal delikatnie przesuwa treść, chyba że włączono ograniczenie ruchu.

Pauza, błąd lub otwarty panel utrzymują przyciski na ekranie. Powrót z Home zaczyna nowy, widoczny okres. Zmiana utworu lub grafiki nie udaje użycia pilota i nie przerywa spokojnego słuchania.

Gdy błąd odtwarzania ma długi opis, ekran pokazuje krótki komunikat. Pełny tekst znajdziesz w **Ustawienia → Diagnostyka → Odtwarzacz**.

### Presety i radio

**Presety** pokazują tylko zapisane pozycje z 20 slotów (0–19), w dwóch kolumnach i z oryginalnymi numerami. Po otwarciu fokus trafia na aktywny preset lub pierwszą dostępną pozycję. Obrys wskazuje fokus pilota, a głośnik oznacza odtwarzane źródło. Zatwierdź kartę, aby uruchomić preset. Panel pobiera całą listę przy otwarciu i odświeża ją co 4 sekundy podczas przeglądania. Zmiany slotów 0–9 są też śledzone na bieżąco. **Odśwież** pozwala pobrać listę od razu. Aplikacja nie zapisuje ani nie usuwa presetów.

Strzałki nad i pod listą wskazują, w którą stronę można przewinąć presety. Nie trzeba ich wybierać pilotem.

Odświeżenie listy zachowuje fokus na wskazanym numerze, nawet gdy karta zmieni wiersz. Jeśli preset zniknie, fokus trafia na najbliższy zapisany numer, a przy pustej liście na **Odśwież**. Na końcu lewej kolumny strzałka w dół prowadzi do **Odśwież**, a na końcu prawej do **Zamknij**. Strzałka w górę z obu przycisków wraca do ostatnio wskazanego presetu.

Jeśli lista się nie wczyta, wybierz **Odśwież**. Szczegóły błędu znajdziesz w **Ustawienia → Diagnostyka → Zapisane presety**. Po utracie połączenia panel nie pokazuje liczby presetów ani komunikatu o pustej liście. Fokus przechodzi na **Zamknij**.

Gdy długie nazwy stacji mają wspólny początek, kafelki skracają go tak, aby pokazać różnice. Jeśli nazwa nie mieści się na kafelku, obok przycisków panelu pojawia się jej trzywierszowy podgląd. Dłuższy tekst zaczyna się przewijać po 1,5 sekundy. Gdy wszystkie nazwy mieszczą się na kafelkach, więcej miejsca zostaje na listę stacji.

Gdy radio podaje tytuł i wykonawcę, nazwa stacji pozostaje w nagłówku lub obok oznaczenia **Na żywo**, jeśli źródło ją udostępnia.

Dla zapisanych stacji airable:

- **Poprzednia stacja / Następna stacja** przełączają cyklicznie zapisane stacje w kolejności slotów, pomijając treści nieradiowe. Przy jednej stacji oba przyciski są ukryte.
- **Zatrzymaj** kończy transmisję, a **Wznów** ponownie uruchamia tę samą stację na żywo.
- Po zatrzymaniu przez LyngView można wyjść do Home i wrócić do działającej aplikacji, zachowując możliwość wznowienia. Po zamknięciu procesu albo zmianie hosta, źródła lub wejścia wybierz preset ponownie.

Radio bez długości utworu pokazuje **Na żywo**. Aplikacja czeka na zmiany metadanych i presetów bez odpytywania o pozycję transmisji. Wznowienie uruchamia bieżącą transmisję, bez powrotu do miejsca zatrzymania.

### Panel informacji

**Informacje** pokazują utwór i tor sygnałowy. Format materiału źródłowego i format wejścia wzmacniacza to osobne odczyty, nie pomiar sygnału po korekcji. Przewiń w dół, aby zobaczyć szczegóły. Po utracie połączenia zachowane dane są oznaczone jako ostatnio znane.

**Ustawienia** otworzysz ikoną koła zębatego na ekranie odtwarzania lub przyciskiem pod treścią panelu **Informacje**. Powrót przywraca fokus w miejscu wejścia. **Wróć**, **Gotowe** i **Anuluj** cofają o jeden poziom.

| Pozycja | Funkcja |
| --- | --- |
| **Wygląd odtwarzania** | Przejdź między miniaturami w lewo lub w prawo i zatwierdź układ. Wybór jest zapamiętywany i dostępny również bez połączenia. |
| **Tryb odtwarzania** | Dostępne dla źródła tryby shuffle/repeat i ich kombinacje. |
| **Połączenie** | Stan połączenia, adres wzmacniacza i osobna opcja **Zmień adres**. |
| **Diagnostyka** | Stan połączenia, model i firmware, możliwości odtwarzacza, wejście, głośność, mute, RoomPerfect i Voicing. Liczniki pokazują ruch HTTP i TCP oraz błędy z ostatniej minuty. Czas odpowiedzi obejmuje też oczekiwanie na zdarzenia. |

Przy stanie **Połączenie częściowe** otwórz **Ustawienia → Połączenie**. Pod adresem zobaczysz, których danych brakuje. Naciśnij środek pilota, aby przejść do **Diagnostyki** bez zmiany adresu. Na wejściu zewnętrznym aplikacja nie wymaga aktywnego odtwarzacza HTTP.

Gdy wzmacniacz przestanie odpowiadać, w **Połączeniu** wybierz **Połącz ponownie**. Jeśli adres ma nieprawidłowy format, aplikacja wskaże **Zmień adres**. Szczegóły błędu połączenia znajdziesz w **Diagnostyce**.

W **Informacjach** długi opis źródła ma trzywierszowy podgląd obok tytułu. Pełny tekst znajdziesz pod parametrami w sekcji **Źródło**.

W **Informacjach** i **Diagnostyce** strzałki nad i pod treścią wskazują, w którą stronę możesz przewinąć ekran. Po ostatnim fragmencie strzałka w dół przenosi fokus na **Ustawienia** w Informacjach lub **Wróć** w Diagnostyce.

## Ograniczenia i rozwiązywanie problemów

Zgodność sprawdzano na **TDAI-2210 z firmware 1.1.8**. Inny firmware jest oznaczany w diagnostyce jako niezweryfikowany. Działanie wcześniejszej wersji podstawowego widoku i sterowania potwierdzono na fizycznym Apple TV; nowy wygląd i spokojne słuchanie wymagają osobnego odbioru na telewizorze; pozostałe zakresy i granice sprawdzeń opisuje [status weryfikacji](docs/testing.md#verification-status).
Aplikacja odbiera stan wzmacniacza przez WebSocket (port 80). Dla wejść niestreamingowych, np. TV ARC, wstrzymuje odpytywanie odtwarzacza HTTP, chyba że otworzysz presety. Po zmianie na źródło streamingowe automatycznie wznawia odczyty. Jeśli WebSocket nie działa, aplikacja korzysta z TCP (port 84) i HTTP (port 8080).


Aplikacja nie zmienia zasilania, wejścia, głośności ani ustawień sprzętu. Parametry audio dotyczą zasobu raportowanego przez odtwarzacz, a nie formatu wyjściowego czy wewnętrznego przetwarzania wzmacniacza. Brakujące wartości pozostają niedostępne. Metadane nie są gwarantowane dla HDMI i wejść analogowych; radio może udostępniać grafikę stacji zamiast okładki utworu.

| Problem | Co sprawdzić |
| --- | --- |
| **Brak połączenia** | Sprawdź adres w **Połączenie** oraz dostęp obu urządzeń do tej samej sieci. Jeśli nazwa hosta nie działa, spróbuj adresu IPv4. Po kolejnych błędach aplikacja wydłuża odstęp między próbami do 30 sekund. Wybierz **Połącz ponownie**, żeby spróbować od razu. |
| **Brak metadanych lub okładki** | Czy wzmacniacz odtwarza oraz czy jego interfejs pokazuje te dane dla bieżącego źródła. |
| **Nieaktywny przycisk lub brak przewijania** | Źródło może nie obsługiwać tej akcji albo stan może być nieaktualny. Powód niedostępnego przewijania można sprawdzić w **Diagnostyka**. |
| **Nieruchomy pasek** | Odtwarzanie może być wstrzymane lub dane pozycji nie napływają. Sprawdź stan wzmacniacza i ostatnią pozycję w **Diagnostyka**. |
| **Brak podglądu ustawień wzmacniacza** | Podgląd ma osobne połączenie i może być niedostępny mimo działających metadanych. W **Diagnostyka** wybierz **Odśwież podgląd** i sprawdź komunikat błędu. |

## Dalsza dokumentacja

- [Instalacja, środowisko i budowanie](docs/development.md).
- [Procedura testów i status weryfikacji](docs/testing.md).
- [Zasady współpracy](CONTRIBUTING.md) i [zgłaszanie problemów z bezpieczeństwem](SECURITY.md).
- [Licencja MIT](LICENSE).
