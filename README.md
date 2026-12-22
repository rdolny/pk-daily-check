# pk-daily-check

Codzienna kontrola jakości rekordów MARC 21 z połączonych katalogów (PK) Biblioteki Narodowej.

Skrypt `pk-daily-check.pl` pobiera z [data.bn.org.pl](https://data.bn.org.pl) pełne zrzuty rekordów wzorcowych (`AUT`) i bibliograficznych (`BIB`), szuka w nich typowych błędów i porównuje listę rekordów z poprzednim przebiegiem. Błędy zapisuje do bazy MySQL (z opcją `--baza`), a wyniki do plików TSV w katalogu z datą przebiegu. Zrzuty czyta bezpośrednio w formacie ISO 2709, bez dzielenia na pliki i konwersji na XML, więc błędny tag nie przerywa pracy i nie wyłącza pozostałych kontroli.

Jest następcą `pk-daily.pl` (osobne repozytorium) i na razie działa równolegle z nim. Oba skrypty korzystają z tej samej tabeli `dbn`.

## Uruchamianie

```sh
./pk-daily-check.pl --local          # próba na ostatnim pobranym zrzucie, baza bez zmian
./pk-daily-check.pl --baza           # pobranie danych i zapis do bazy
./pk-daily-check.pl --plik bibs.marc --typ BIB
./pk-daily-check.pl --help           # wszystkie opcje
prove t/                          # testy
```

| Opcja | Znaczenie |
|---|---|
| `--baza` | zapisuje błędy do bazy i zamyka naprawione wpisy; bez tej opcji baza nie jest zmieniana |
| `--typ AUT\|BIB` | tylko jeden typ rekordów |
| `--local` | ostatni zrzut z `/home/rd/polaczone-katalogi` zamiast pobierania |
| `--plik ŚCIEŻKA` | gotowy plik ISO 2709 (wymaga `--typ`) |
| `--limit N` | najwyżej N rekordów każdego typu |
| `--procesy N` | liczba procesów (domyślnie: liczba rdzeni) |
| `--roznica N` | rok wydania późniejszy o co najmniej N lat (2) |
| `--od-roku RRRR` | do bazy tylko lata wydania od RRRR (2026) |
| `--karencja N` | nie dodaje błędów z rekordów z ostatnich N dni (15) |
| `--wymus-zamkniecie` | zamyka naprawione wpisy mimo blokady |
| `--a0b0` | błędy rekordów spoza BN (`a0`, `b0`) także do bazy; bez tej opcji tylko TSV |

**Bez `--baza` skrypt tylko czyta bazę i niczego w niej nie zmienia.** Błędy, które zostałyby dodane, mają w pliku `*-bledy.tsv` stan `nowy`. Nie można uruchomić dwóch przebiegów naraz (blokada `kontrola/.lock`).

## Wymagania

- Perl 5.36 lub nowszy oraz moduły. W Debianie:

  ```sh
  apt install libdbi-perl libdbd-mysql-perl libmarc-record-perl \
    libmarc-xml-perl libio-socket-ssl-perl lbzip2
  ```

  `lbzip2` jest potrzebny tylko z opcją `--local`.

- Katalog `/home/rd/polaczone-katalogi` z pobranymi zrzutami (`auts-all.marc.bz2`, `bibs-all.marc.bz2`), jeśli używasz `--local`.
- Plik `/home/rd/tt/tt.cfg` z danymi dostępu do bazy: trzy kolumny rozdzielone tabulatorami (sekcja, klucz, wartość). Skrypt używa sekcji `dbn` z kluczami `name`, `user` i `pass`.
- Baza MySQL z tabelą `dbn` (kolumny m.in. `id`, `bnid`, `mms`, `haslo`, `tworca`, `enter`, `tag`, `code`, `info`, `insdate`, `xml`, `donedate`, `skipdate`). Repozytorium nie zawiera schematu tabeli.

Ścieżki są wpisane na stałe na początku skryptu (`$KATALOG`, `$ARCHIWUM`, `$CFG`); przy przenoszeniu trzeba je zmienić.

## Kontrole

W porównaniu z `pk-daily.pl`:

- nowy błąd `dolar w podpolu` trafia do bazy; musi być na liście `info` w aplikacji obsługującej zgłoszenia;
- nowe błędy znaków (`błędne kodowanie znaków`, `znak kontrolny`, `znak niewidoczny`, `nietypowa spacja`) także trafiają do bazy i muszą być na tej liście; opis niżej;
- rekordy BN (`a1`, `b1`) są sprawdzane wszystkimi kontrolami także przy polu 008 o złej długości, a sam błąd `długość 008` trafia do bazy; rekordy spoza BN (`a0`, `b0`) – zob. „Zakres rekordów”;
- rok wydania jest odczytywany z 008 dla wszystkich typów dat, a jeśli 008 nie budzi zastrzeżeń, także z 260 $c;
- z opcją `--baza` otwarte wpisy, których błędu nie ma już w danych, dostają `donedate`. Wpisy pomijane (`skipdate`) pozostają bez zmian.

Rekordy, których data utworzenia (pole 008) przypada na ostatnie 15 dni (`--karencja`), łącznie z dniem bieżącym, nie dostają nowych wpisów w bazie; ich błędy mają w TSV stan `karencja`.

Skrypt nie zamyka wpisów, jeśli przebieg jest niepełny (`--limit`, `--plik`), nie ma wcześniejszego przebiegu do porównania, rekordów jest o ponad 5% mniej niż poprzednio albo do zamknięcia byłoby ponad 20% otwartych wpisów (ten warunek działa od 50 otwartych wpisów). `--wymus-zamkniecie` znosi trzy ostatnie ograniczenia.

### Zakres rekordów

| Rekordy | Pole 008 | Kontrole | Do bazy |
|---|---|---|---|
| BN: `a1…`, `b1…` | dowolne | wszystkie; zła długość 008 to błąd `długość 008` | tak |
| pozostałe: `a0…`, `b0…` | 40 znaków | wszystkie oprócz wskaźników | tylko z `--a0b0` |
| pozostałe: `a0…`, `b0…` | inna długość | tylko pola 100 i 700 oraz 024 w AUT (i `długość 008`) | tylko z `--a0b0`; `długość 008` nigdy |

Wyjątek: błędy ORCID z rekordów `a0` trafiają do bazy zawsze (zob. „Identyfikatory zewnętrzne”).

Pole 008 o długości 41 ze spacją na końcu jest traktowane jak poprawne: tę spację dokłada eksport data.bn.org.pl, w Almie (isoalma) rekord ma 40 znaków.

Bez `--a0b0` błędy rekordów `a0`/`b0` mają w TSV stan `tylko TSV`. Inne identyfikatory (np. `b2…`) są sprawdzane jak `a0`/`b0` i zgłaszane jako `nietypowy identyfikator`. Rekordów `a0`/`b0` jest w zrzutach wielokrotnie więcej niż `a1`/`b1` (w grudniu 2026: 1,7 mln AUT i 14,2 mln BIB wobec 1,1 i 2,5 mln), więc przebieg BIB trwa dłużej, a pliki `*-lista*.tsv` są większe.

Weryfikacja w aplikacji zamienia `^` na końcu etykiety i pól kontrolnych z isoalma na spacje (tak isoalma zapisuje końcowe spacje, np. w 008).

### Identyfikatory zewnętrzne (AUT)

ORCID w polu 024 jest rozpoznawany po treści `$a`, bo `$2` bywa błędne (`doi`, `viaf`, `oricd`).

| Błąd | Co wykrywa | Dokąd trafia |
|---|---|---|
| `powtórzony ORCID` | ten sam poprawny ORCID w kilku rekordach (wpis przy każdym z nich) | baza, także `a0` |
| `błędny ORCID` | zły format, zła cyfra kontrolna albo numer spoza zakresu nadawanego przez ORCID (np. `0000-0000-0000-0001`) | baza, także `a0` |
| `kilka ORCID w rekordzie` | różne poprawne numery w jednym rekordzie | baza, także `a0` |
| `ORCID poza hasłem osobowym` | ORCID w rekordzie bez pola 100 | baza, także `a0` |
| `nietypowy zapis ORCID` | poprawny numer w zapisie innym niż `https://orcid.org/…` | TSV |
| `błędne źródło w 024$2` | `$2` niezgodne z treścią (`orcid`, `viaf`, `isni`, `wikidata`) | TSV |
| `powtórzony VIAF`, `ISNI`, `Wikidata`, `ISSN`, `dawny numer` | ta sama wartość w kilku rekordach (ISSN z 020/022, dawny numer `a…` z 035) | TSV |

Błędy ORCID z rekordów `a0` trafiają do bazy bez opcji `--a0b0`. Wspólny ISSN bywa poprawny (seria i podseria).

Powtórzenia są szukane po analizie równoległej, bo procesy nie widzą nawzajem swoich rekordów. Przy ORCID jest ocena grupy na podstawie nazwisk z pól 100 i 400: `prawdopodobny dublet`, `różne osoby` (numer przypisany błędnie, często przez skopiowanie rekordu), `niejasne` albo `numer w wielu rekordach` (co najmniej 4). To tylko wskazówka: błędne pole 400 może dać mylną ocenę. Wpis jest zamykany, gdy numer przestaje się powtarzać. Rekordy z okresu karencji nie dostają wpisu, ale są wymienione przy pozostałych rekordach grupy.

### Niewłaściwe znaki

| Błąd | Co wykrywa | Dokąd trafia |
|---|---|---|
| `błędne kodowanie znaków` | bajty spoza UTF-8, znak zastępczy U+FFFD, znaki sterujące U+0080–U+009F, znaki prywatne, litery odczytane w innym kodowaniu (`SzkoÅ‚a`) | baza |
| `znak kontrolny` | tabulator, nowa linia i inne znaki U+0000–U+001F oraz U+007F | baza |
| `znak niewidoczny` | m.in. spacja o zerowej szerokości, miękki łącznik, BOM, znaki kierunku pisma | baza |
| `nietypowa spacja` | twarda spacja i spacje typograficzne | baza |

Błędy w polach lokalnych (9XX) trafiają tylko do TSV. Nie są zgłaszane znaki użyte poprawnie: znaki kierunku w podpolu z tekstem hebrajskim lub arabskim, łączniki liter (U+200C, U+200D) w pismach, które ich wymagają, para U+0098 i U+009C (część pomijana przy sortowaniu) ani spacja ideograficzna w tekście chińskim, japońskim i koreańskim.

W `*-bledy.tsv` i w XML zapisanym w bazie przy tych błędach niewłaściwy znak jest zastąpiony kodem, np. `e-book.[U+200B]`, bo inaczej nie byłoby go widać. Hasło i twórca są zapisywane bez znaków kontrolnych i niewidocznych. Skrypt nie poprawia samych rekordów.

### Wskaźniki

Błąd `błędny wskaźnik` (na razie **tylko TSV**, tylko rekordy BN `a1`/`b1` – w rekordach `b0` byłoby ok. 6,6 mln błędów, głównie drugi wskaźnik `#` i `9` w 6XX): wartość pierwszego albo drugiego wskaźnika pola danych spoza dopuszczalnych w MARC 21 (np. `245 1x`, `500 1#` – wskaźnik nieokreślony musi być spacją) albo pole bez wskaźników. W szczegółach: który wskaźnik, jaka wartość i jakie są dozwolone, np. `ind1 '3' (dozwolone: #012)`.

Dopuszczalne wartości są w tabeli `%WSKAZNIKI`, wygenerowanej z zestawień pól Library of Congress ([BIB](https://www.loc.gov/marc/bibliographic/ecbdlist.html), [AUT](https://www.loc.gov/marc/authority/ecadlist.html)) bez wartości i pól wycofanych (`[OBSOLETE]`). Nie są sprawdzane pola kontrolne, pola z cyfrą 9, pola spoza tabeli (zgłasza je `tag spoza MARC`) ani pola, których wskaźniki zależą od pola powiązanego (880). Po aktualizacji formatu tabelę odświeża:

```sh
narzedzia/wskazniki-loc.pl > /tmp/wskazniki.txt   # i podmienić zawartość %WSKAZNIKI
```

Nową kontrolę dodaje się jako funkcję wpisaną na listę `%KONTROLE`. Jeśli jej błędy mają trafiać do bazy, nazwę trzeba też dopisać do `%INFO_BAZY` i do aplikacji.

## Pliki wynikowe

Wyniki trafiają do `kontrola/RRRR-MM-DD/`, a z niepełnych przebiegów do `kontrola/RRRR-MM-DD-proba/`. Nazwy plików zaczynają się od `AUT-` lub `BIB-`.

| Plik | Kolumny |
|---|---|
| `*-bledy.tsv` | data z 008, twórca, id, pole, podpole, błąd, stan (`nowy`, `w bazie`, `karencja`, `tylko TSV`), szczegóły |
| `*-naprawione.tsv` | id wpisu w bazie, id rekordu, pole, podpole, błąd, data dodania, data zgłoszenia, powód |
| `AUT-powtorzone.tsv` | grupy rekordów ze wspólnym identyfikatorem: rodzaj, wartość, ocena (ORCID), id, mms, data z 008, twórca, hasło; korzysta z niego aplikacja |
| `*-lista.tsv` | lista rekordów (dawniej `*-ff158.tsv`): id, data z 008, twórca; także rekordy z ostatnich 15 dni |
| `*-lista-deleted.tsv` | rekordy z poprzedniego przebiegu, których dziś nie ma: id, data z 008, twórca |
| `*-lista-common.tsv` | rekordy obecne w obu przebiegach: id, data z 008, twórca (dzisiejsze) |
| `*-lista-added.tsv` | rekordy nowe względem poprzedniego przebiegu: id, data z 008, twórca |
| `*-lista-changed.tsv` | rekordy wspólne, którym zmieniła się data z 008: id, data z 008 poprzednia, data z 008 dzisiejsza, twórca (dzisiejszy) |

Twórca to instytucja z pola 040 ($c, a gdy go brak – $a). Daty z 008 mają format RRMMDD.

Po każdym pełnym przebiegu pliki `*-lista*.tsv` (i dawne `*-ff158.tsv`) z katalogów sprzed co najmniej 7 dni, także próbnych, są pakowane gzipem (`pigz`) do `*.tsv.gz`; pliki błędów i naprawionych zostają bez zmian. Do porównania skrypt odczyta też spakowaną listę, gdyby przez tydzień nie było przebiegu. Rozpakowanie: `gzip -dc kontrola/RRRR-MM-DD/BIB-lista.tsv.gz | less`.

Porównywana jest lista z ostatniego wcześniejszego pełnego przebiegu (zwykle wczorajszego); w przebiegach sprzed zmiany nazwy jest to `*-ff158.tsv`. Rekordy są porównywane tylko po id; zmiana samego twórcy nie trafia do `changed`. Wszystkie cztery pliki powstają przy każdym porównaniu, także puste.

## Na przełomie roku

Domyślna wartość `--od-roku` (2026) jest wpisana w `%opcje` na początku skryptu; jeśli ma odpowiadać bieżącemu rokowi, trzeba ją zmienić albo podawać opcję przy uruchomieniu.

## Aplikacja do obsługi zgłoszeń (`app/`)

Nowa wersja aplikacji do przeglądania błędów z tabeli `dbn` (następca `/home/rd/tt/dbn`), w Mojolicious. W budowie; działa na obecnym schemacie tabeli.

```sh
cd app
cp dbn_app.conf.example dbn_app.conf   # uzupełnić secrets
morbo script/dbn-app                     # serwer deweloperski, http://127.0.0.1:3000
prove -l t/                              # testy (SQLite, bez prawdziwej bazy)
```

Logowanie kontem czytelnika Koha (tabela `borrowers`). Strona logowania pokazuje bez logowania ogólną statystykę (jak stara aplikacja): stan wpisów wg typu błędu dla AUT i BIB oraz wszystkie wpisy wg twórcy i stanu, bez linków do listy. Dane dostępu do baz `dbn` i `koha` są w `/home/rd/tt/tt.cfg`.

Stan wpisu wynika z kolumn: `lockbor` (kto wybrał), `reqdate` (zgłoszone), `skipdate` (pomijane), `donedate` (zrobione). Triage to wpisy niewybrane i niezamknięte; wpisy zamknięte przez skrypt (`donedate` bez `lockbor`) do niego nie trafiają. Każdy operator zmienia tylko wpisy wolne albo własne.

Domyślnie lista pokazuje jeden wpis na stronie (do wyboru 1, 5, 10, 20, 50, 100). Filtry, sortowanie, liczba wpisów na stronie i pola „rekord MARC” i „mail” są zapisywane w sesji (ciasteczko, 7 dni) i przechodzą między zakładkami; „Wyczyść filtry” je usuwa. Pozycja na liście (offset) zależy od zakładki i nie jest zapamiętywana.

### Uruchomienie produkcyjne (Apache, `/dbn/`)

Serwer hypnotoad (prefork, 4 procesy) na `127.0.0.1:8090` jako usługa systemd, a Apache przekazuje do niego `https://katalog.sbsw.pl/dbn/`. Stara aplikacja (`/cgi-bin/dbn.pl`) działa nadal. Ustawienia produkcyjne są w `app/dbn_app.production.conf` (poza gitem), nakładanym na `dbn_app.conf` tylko w trybie production: `secure_cookie => 1`, `prefiks => '/dbn'`, `log`, `hypnotoad`. Morbo nadal używa samego `dbn_app.conf`.

Pliki w `app/deploy/`:

- `dbn-app.service`: usługa systemd (`Type=forking`, użytkownik `rd`);
- `apache-dbn.conf`: `ProxyPass` dla `/dbn/`, kopiowany do `/etc/apache2/dbn-app.conf` i włączany (`Include`) w vhoście `katalog.sbsw.pl` (443) w `katalog.conf`;
- `logrotate-dbn-app`: rotacja `app/log/production.log` (co tydzień, rok wstecz).

```sh
sudo cp app/deploy/dbn-app.service /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now dbn-app
sudo cp app/deploy/apache-dbn.conf /etc/apache2/dbn-app.conf   # i Include w <VirtualHost *:443>
sudo apache2ctl configtest && sudo systemctl reload apache2
sudo cp app/deploy/logrotate-dbn-app /etc/logrotate.d/dbn-app
```

Po zmianach w kodzie lub szablonach stron: `sudo systemctl reload dbn-app` (hypnotoad podmienia procesy bez przerwy). Szablony maili są czytane przy każdym użyciu i reload nie jest potrzebny. Log: `app/log/production.log` (logowania, zmiany stanu z nazwą osoby i numerami wpisów, zamknięcia naprawionych).

### Statystyka (`/statystyka`)

Filtry: typ (AUT/BIB), twórca (z podpowiedziami; jak w liście przez LIKE, np. `WA%`), błąd i okres (domyślnie od pierwszego wpisu do dziś). Twórca i błąd zawężają wszystkie zestawienia; nazwa twórcy w tabeli twórców otwiera jego statystykę, a linki do listy przenoszą twórcę i błąd. Okres węższy niż całe dane zawęża podsumowanie (dodane, z nich otwarte, w Triage), stan wg typu błędu, twórców i „kilka błędów w tym samym polu” do wpisów **dodanych** w okresie, a linki do listy przenoszą zakres dat (filtry listy „dodane od/do”). Wykres z tabelą dzienną, „zamknięte w okresie”, średni czas zamknięcia i operatorzy dotyczą wszystkich wpisów (zamknięte liczone wg daty zamknięcia).

- **Podsumowanie:** otwarte wpisy, w Triage, zamknięte w okresie, średnia liczba dni od dodania do zamknięcia.
- **Otwarte wpisy dzień po dniu:** wykres i tabela dni ze zmianami (dodane, zrobione, zamknięte bez wyboru, pominięte). Liczone z dat w tabeli `dbn`; wpisy usunięte z bazy nie są uwzględniane.
- **Stan wg typu błędu**, osobno AUT i BIB: Triage, Wybrane, Zgłoszone, Pomijane, Zrobione, Zamknięte bez wyboru (`donedate` bez `lockbor`: skrypt albo „Zamknij naprawione”). Liczby z Triage prowadzą do listy.
- **Wpisy w Triage wg twórcy** (20 największych, reszta rozwijana), z linkami do listy.
- **Operatorzy** (imię i nazwisko z Koha; przy powtórzonych nazwach numer czytelnika) i **kilka błędów w tym samym polu** (jak „duplikaty” w starej aplikacji).

Linki do listy zachowują sortowanie i liczbę wpisów z sesji, a filtry wpisów zastępują wskazanymi.

### Weryfikacja aktualnego rekordu

Zrzut jest przetwarzany kilka–kilkanaście godzin po wykonaniu, więc błąd mógł już zostać poprawiony. Przy każdym wpisie (BIB i AUT) aplikacja pobiera aktualny rekord z `https://isoalma.bn.org.pl/cgi-bin/marc?mmsid=MMS` i sprawdza go tymi samymi kontrolami co `pk-daily-check.pl` (skrypt jest wczytywany jako biblioteka). Wynik: błąd nadal występuje, błędu już nie ma, rekordu nie ma w katalogu albo nie da się sprawdzić. Obok jest aktualny rekord z podświetlonym polem.

- Permalink OMNIS (`katalogi.bn.org.pl/permalink/…`) nie nadaje się do pobierania: zwraca stronę Primo bez danych rekordu.
- isoalma zwraca tekst: `TAG WW _kwartość`, kolejne podpola w osobnych wierszach z siedmioma spacjami na początku, wiersze zakończone CRLF. W 001 jest MMS, w 009 identyfikator BN (w zrzucie odwrotnie). Znak nowej linii w treści pola dzieli wiersz; wiersz, który nie pasuje do wzoru, jest dołączany do poprzedniej wartości.
- Rekordy wzorcowe: isoalma ma w 001 MMS, nie ma 009, a identyfikator BN jest w 035 `(PL)a…`; aplikacja odtwarza postać ze zrzutu (001 = identyfikator BN, 009 = MMS) i pomija pola lokalne 9XX (910, 999), których w zrzucie nie ma.
- DBN (`https://dbn.bn.org.pl/data-bn/authorities/ID?fileType=MARC`, przycisk „Pobierz rekord”) zwraca rekord w tej samej postaci co zrzut, ale ze stanem z ostatniego nocnego eksportu `data.bn.org.pl` (pole 005 to godzina eksportu). isoalma podaje stan bieżący z Almy, dlatego jest używana dla obu typów.
- `powtórzony ORCID`: aplikacja pobiera też pozostałe rekordy z grupy (z ostatniego `AUT-powtorzone.tsv`, opcja `kontrola` w konfiguracji), po kolei, do pierwszego, który nadal ma ten numer. Wpis można zamknąć dopiero, gdy numeru nie ma w żadnym z nich. Pozostałe rekordy są też wypisane przy wpisie i w mailu.
- Pola zasobów BIB (852–878) mają w isoalma inną postać niż w zrzucie, a pola lokalne 9XX są różne w obu źródłach: błędów w nich nie da się sprawdzić. Pole 005 też się różni (w zrzucie to data eksportu), więc nie służy do porównań.
- Gdy błędu już nie ma (albo rekordu nie ma w katalogu), obok wyniku jest przycisk „Zamknij naprawione”. Serwer sprawdza wtedy rekord jeszcze raz i dopiero gdy błędu nie ma, ustawia `donedate` (jak skrypt przy zamykaniu naprawionych; `lockbor` bez zmian). Zamknąć można wpis wolny albo własny; zamknięcie trafia do logu aplikacji z nazwą osoby.
- Rekordy są pobierane w tle po wyświetleniu strony (najwyżej 4 naraz); pobrany rekord jest pamiętany przez 10 minut.

### Szablony maili (`app/maile/`)

Każdy typ błędu ma plik z szablonem maila do BN: nazwa błędu małymi literami, bez polskich znaków, z `-` zamiast spacji i znaków specjalnych, np. `cyfry w 100$a` → `cyfry-w-100-a.txt`. Gdy pliku brak, używany jest `_domyslny.txt`. Test `app/t/maile.t` sprawdza, czy każdy typ z `%INFO_BAZY` ma swój szablon, więc nowy błąd w skrypcie wymaga też nowego szablonu.

Pierwszy wiersz to `Temat: …`, po pustym wierszu treść. Wiersz `---` oddziela część o konkretnym rekordzie (pole, znaki) od objaśnienia i prośby; w mailu pojedynczym jest usuwany, a w zbiorczym pozwala nie powtarzać objaśnień. Szablon to Mojo::Template: `<%= … %>` wstawia wartość, wiersz zaczynający się od `%` jest kodem Perla. Dostępne zmienne:

| Zmienna | Zawartość |
|---|---|
| `$w` | wpis z tabeli `dbn`, np. `$w->{bnid}`, `$w->{tag}`, `$w->{code}`, `$w->{haslo}`, `$w->{enter}` |
| `$aut` | 1 dla rekordu wzorcowego, 0 dla bibliograficznego |
| `$w_rekordzie` | „w rekordzie wzorcowym „hasło” (id)” albo „w rekordzie bibliograficznym id (tytuł)” |
| `$pola` | wiersze pola z błędem, tylko te, których błąd dotyczy |
| `$pola_xml` | te same pola z podziałem na podpola: `tag`, `ind1`, `ind2`, `podpola` (`code`, `tekst`, `blad` – 1 przy podpolu z błędem); szablon `dolar-w-podpolu.txt` wypisuje je jak MARCXML |
| `$pole` | funkcja: `$pole->('008')` zwraca wiersze danego pola |
| `$pola_040` | wiersze pola 040; każdy szablon wypisuje je pod polami z błędem jako „Pole 040 rekordu:” (informacja dla BN, która biblioteka utworzyła rekord). Puste, gdy błąd dotyczy samego 040, i w mailu zbiorczym – tam 040 jest raz przy każdym rekordzie |
| `$rekord` | cały rekord jako tekst |
| `$znaki` | niewłaściwe znaki z `$pola`, np. `U+00A0 (twarda spacja)` |
| `$grupy` | przy `powtórzony ORCID`: grupy z `numer`, `ocena` i `inne` (`bnid`, `mms`, `tworca`, `haslo` pozostałych rekordów) |
| `$podpis` | imię i nazwisko zalogowanej osoby |
| `$zbiorczy` | 1, gdy treść trafia do maila zbiorczego (wtedy `$w_rekordzie` to „w tym rekordzie”) |

Zmiany w szablonach działają od razu, bez restartu aplikacji. W aplikacji mail jest pod każdym wpisem (pole „mail” w filtrach rozwija wszystkie). Link „Otwórz w programie pocztowym” zawiera treść, jeśli adres nie przekracza 1800 znaków; dłuższą treść trzeba skopiować.

#### Mail zbiorczy

Kilka wpisów w jednym mailu, na b.systemowy@bn.org.pl:

- **wszystkie błędy rekordu:** link „mail ze wszystkimi błędami rekordu (N)” przy wpisie, gdy rekord ma więcej niż jeden otwarty wpis;
- **zaznaczone wpisy:** przycisk „Mail zbiorczy z zaznaczonych” w zakładkach Triage, Wybrane i Zgłoszone.

Do maila trafiają tylko otwarte wpisy wolne albo własne (bez pomijanych, zamkniętych i wybranych przez inne osoby), najwyżej 200. Treść każdego błędu pochodzi z jego szablonu, bez powitania („Dzień dobry,”) i ostatniego wiersza z podpisem; objaśnienie (część po `---`) powtarzające się dosłownie przy kilku błędach trafia raz na koniec, z dopiskiem „Dotyczy rekordów 1 i 2 (typ błędu)”, pomijanym, gdy objaśnienie dotyczy wszystkich błędów w mailu. Ramkę maila (temat, wstęp, numeracja rekordów, objaśnienia, podpis) określa `maile/_zbiorczy.txt` ze zmiennymi `$rekordy` (`nr`, `w_rekordzie`, `aut`, `bnid`, `mms`, `haslo`, `tworca`, `bledy` – lista treści), `$ile_bledow`, `$tematy` (różne tematy maili pojedynczych), `$objasnienia` (`tekst`, `rekordy`, `pola`, `bledy`), `$wspolne` i `$podpis`.

Pod mailem przycisk „Oznacz jako zgłoszone”: wolne wpisy zostają wybrane, a wszystkie (własne, otwarte) dostają dzisiejszą datę zgłoszenia.

Ta sama akcja jest w karcie Triage („Oznacz jako zgłoszony” przy wpisie i „Oznacz zaznaczone jako zgłoszone” u góry listy) – dla maili wysłanych bezpośrednio z triage: wpis dostaje `lockbor` operatora i datę zgłoszenia, więc przechodzi od razu do karty Zgłoszone.
