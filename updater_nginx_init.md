# Updater GTClient na nginx — odtworzenie i migracja VPS

## Cel i stan potwierdzony

Instrukcja dla administratora i kolejnego modelu pracującego nad projektem. Opisuje odtworzenie updatera bez Apache oraz zależności, których trzeba pilnować przy migracji.

2026-11-04 po migracji Apache → nginx przywrócono API i pobieranie plików. Użytkownik potwierdził działanie aktualizacji w kliencie. Strona działa jako Next.js za reverse proxy na `127.0.0.1:3000`; updater działa osobno przez PHP-FPM i statyczne pliki nginx.

Nie zakładaj, że ustawienia przykładowego `tools/api/updater.php` odpowiadają produkcji. Repozytorium zawiera domyślne ścieżki Windows i adres localhost. Podczas odtwarzania trzeba dostosować kopię skryptu na VPS.

## Architektura i ścieżki

| Element | Wartość w działającym wdrożeniu |
| --- | --- |
| VPS / użytkownik SSH | `57.128.226.48` / `ubuntu` |
| API wpisane w `init.lua` | `http://57.128.226.48/api/updater.php` |
| Skrypt API na VPS | `/var/www/client-updater/updater.php` |
| Pliki do pobrania na VPS | `/var/www/myaac/client_files` |
| Publiczny katalog plików | `http://57.128.226.48/client_files` |
| Konfiguracja nginx | `/etc/nginx/sites-enabled/gothic-tales-website` (może być symlinkiem) |
| Cache API | `sys_get_temp_dir()/gothic-client-checksums.txt`, ważny 60 sekund |
| Lokalna paczka Windows | `C:\Users\apoll\client_files` |
| Ta sama paczka w WSL | `/mnt/c/Users/apoll/client_files` |
| Klucz SSH | `~/.ssh/vpsKey` użytkownika WSL |
| Deploy | `deploy_resync_with_cache.bat` |

Nazwa `myaac` w ścieżce jest historyczna. Nie oznacza, że do updatera potrzebne jest MyAAC.

Przepływ:

1. `init.lua` uruchamia moduł `modules/updater`.
2. `Updater.check()` wysyła POST z JSON-em do `Services.updater`.
3. PHP oblicza sumy CRC32 plików i zwraca manifest JSON.
4. Klient porównuje manifest z lokalnymi sumami, pobiera zmienione pliki i sprawdza sumy pobranych danych.
5. Klient stosuje aktualizację; zmiany podstawowych modułów lub EXE mogą wymagać restartu.

To HTTP, bez opcode protokołu gry. Zachowaj kompatybilność gry z wersją 1098.

### Kontrakt API i ograniczenia klienta

Przykładowe żądanie:

```json
{"version":0,"build":"","os":"windows","platform":"WIN32-WGL","args":{}}
```

Przykładowa odpowiedź (sumy są ilustracyjne):

```json
{
  "url": "http://57.128.226.48/client_files",
  "files": {"/init.lua": "12345678"},
  "keepFiles": false,
  "binary": {"file": "/otclient_x64.exe", "checksum": "abcdef12"}
}
```

- `url` nie kończy się ukośnikiem, a ścieżki plików zaczynają się od `/`: Lua składa adres przez `url .. file`.
- Sumy to `hash_file("crc32b", ...)`, zapis szesnastkowy bez początkowych zer; dla samych zer wynik to `0`.
- `files` obejmuje `init.lua`, `data`, `modules`, `mods`. EXE jest zwracane osobno według `platform`.
- `keepFiles` wpływa na zachowanie modułu, ale nie zakładaj, że jest gwarancją usuwania wszystkich starych plików: sprawdź aktualną implementację `updateFiles()`.
- `src/framework/net/protocolhttp.cpp` szuka dokładnie `Content-Length: `; dla HTTP POST z kontrolą długości brak nagłówka powoduje błąd. Parser nie dekoduje transferu `chunked` i nie obsługuje przekierowań HTTP.
- API ma zwracać bezpośrednio `200 OK` i czysty JSON z `Content-Length`. Skrypt PHP ustawia długość odpowiedzi. `gzip off` zapobiega zmianie sposobu przesyłania odpowiedzi przez nginx. Samo wyłączenie `chunked_transfer_encoding` nie gwarantuje obecności `Content-Length`.
- Błędy i ostrzeżenia PHP nie mogą być dopisywane do JSON-a. Sprawdzaj logi FPM, jeśli dekodowanie odpowiedzi zawodzi.

## Dlaczego updater przestał działać

Po migracji nginx kierował wszystkie adresy przez `location /` do Next.js. Żądanie `/api/updater.php` trafiało do strony i zwracało HTML z kodem 404. Nie było skryptu API ani PHP-FPM. Dawny katalog docelowy deploya nie istniał.

Znaleziono starą paczkę w `/home/ubuntu/client_files` (kwiecień 2026). Podkatalogi miały prawa `700`, więc nginx nie mógł ich odczytać. Paczka posłużyła do odtworzenia, ale przed normalnym użyciem trzeba wdrożyć aktualne pliki.

## Odtworzenie od zera

Komendy oznaczone VPS wykonuj w Bash na serwerze Ubuntu. Podane IP jest adresem dotychczasowego wdrożenia: na nowym VPS najpierw przeczytaj sekcję migracji i dostosuj adresy. Nie nadpisuj konfiguracji strony w ciemno — dodaj poniższe lokalizacje do właściwego bloku `server`.

### 1. VPS: pakiety i katalogi

```bash
sudo apt update
sudo apt install nginx php-fpm php-cli rsync
sudo install -d -m 755 /var/www/myaac/client_files /var/www/client-updater
```

Jeśli stara paczka istnieje i chcesz ją wykorzystać:

```bash
sudo cp -a /home/ubuntu/client_files/. /var/www/myaac/client_files/
sudo chown -R www-data:www-data /var/www/myaac/client_files
sudo find /var/www/myaac/client_files -type d -exec chmod 755 {} +
sudo find /var/www/myaac/client_files -type f -exec chmod 644 {} +
```

Przy instalacji od zera zasil katalog aktualną paczką przez deploy opisany dalej. Nie publikuj pustego manifestu. Katalog publiczny jest przeznaczony tylko na paczkę klienta — nie umieszczaj w nim kluczy, konfiguracji VPS ani kodu backendu.

### 2. Windows / PowerShell: prześlij API

```powershell
wsl -d Ubuntu -- bash -lc 'scp -i ~/.ssh/vpsKey /mnt/d/VBoxShared/GTClient/tools/api/updater.php ubuntu@57.128.226.48:/home/ubuntu/updater.php'
```

Ścieżkę repozytorium i host dostosuj do komputera. Użyj `~` wewnątrz WSL, nie zakładaj nazwy użytkownika `/home/apoll`. Takie założenie spowodowało błąd podczas odtwarzania. `Permission denied (publickey)` lub pytanie o hasło przy braku klucza wymaga sprawdzenia `whoami` i `ls -la ~/.ssh` w WSL.

### 3. VPS: zainstaluj i skonfiguruj API

```bash
sudo install -m 644 /home/ubuntu/updater.php /var/www/client-updater/updater.php
sudoedit /var/www/client-updater/updater.php
```

W sekcji CONFIG ustaw:

```php
$files_dir = "/var/www/myaac/client_files";
$files_url = "http://57.128.226.48/client_files";
$files_and_dirs = array("init.lua", "data", "modules", "mods");
$checksum_file = "gothic-client-checksums.txt";
$checksum_update_interval = 60;
```

W `$binaries` ustaw nazwę faktycznie publikowanego EXE dla wszystkich czterech wariantów Windows: `WIN32-WGL`, `WIN32-EGL`, `WIN32-WGL-GCC`, `WIN32-EGL-GCC`.

**Ważna różnica:** stara paczka miała `otclient.exe`, więc podczas naprawy API skonfigurowano na tę nazwę. Obecny `build_with_cache.bat` kopiuje EXE jako `GothicTales.exe` i `otclient_x64.exe`. Przy wdrożeniu z obecnego skryptu ustaw wszystkie cztery wpisy na **`otclient_x64.exe`**. Brak pasującego EXE może skutkować poprawnym manifestem zasobów bez pola `binary`; samo działanie aktualizacji Lua nie dowodzi aktualizacji EXE.

```bash
php -l /var/www/client-updater/updater.php
ls -lah /var/www/myaac/client_files/*.exe
```

Unikalna nazwa cache ogranicza ryzyko pomieszania manifestów kilku instalacji na jednym VPS.

### 4. VPS: PHP-FPM i nginx

Ustal wersję usługi i rzeczywisty socket; nie wpisuj na stałe wersji PHP z poprzedniego serwera:

```bash
systemctl list-unit-files --type=service | grep -E 'php.*fpm'
sudo find /run/php -maxdepth 1 -type s -name 'php*-fpm.sock'
```

Jeśli usługa nie działa, uruchom właściwą przez `sudo systemctl enable --now NAZWA_USLUGI`. Samo `php -v` sprawdza CLI i nie dowodzi działania FPM.

Przed edycją wykonaj kopię rzeczywistego pliku konfiguracji poza `sites-enabled`, aby nginx nie wczytał jej jako drugiej konfiguracji:

```bash
config_file="$(readlink -f /etc/nginx/sites-enabled/gothic-tales-website)"
sudo cp -a "$config_file" "/root/gothic-tales-website.backup-$(date +%Y%m%d-%H%M%S)"
sudoedit "$config_file"
```

Do istniejącego bloku `server` dodaj poniższe lokalizacje. Zastąp `SOCKET_PHP_FPM` rzeczywistą ścieżką, np. `/run/php/php8.5-fpm.sock`:

```nginx
location = /api/updater.php {
    include fastcgi_params;
    fastcgi_param SCRIPT_FILENAME /var/www/client-updater/updater.php;
    fastcgi_pass unix:SOCKET_PHP_FPM;
    fastcgi_buffering on;
    gzip off;
}

location ^~ /client_files/ {
    alias /var/www/myaac/client_files/;
    autoindex off;
    gzip off;

    location ~ /\. {
        deny all;
    }
}
```

Oba końcowe ukośniki w `location /client_files/` i `alias .../` są celowe. API ma dokładne dopasowanie, aby nie trafiało do Next.js. Pliki są statyczne, bez uruchamiania PHP. Ukryte pliki nie są publicznie dostępne.

Zachowaj dotychczasowy blok strony:

```nginx
location / {
    proxy_pass http://127.0.0.1:3000;
    proxy_http_version 1.1;
    proxy_set_header Host $http_host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_cache off;
}
```

```bash
sudo nginx -t && sudo systemctl reload nginx
```

Ruch TCP na porcie 80 musi docierać do nginx (firewall VPS i dostawcy). Przy innym sposobie hostowania strony zachowaj jej konfigurację; updater wymaga jedynie dwóch własnych lokalizacji.

### 5. Windows: opublikuj aktualną paczkę

Sprawdź zmienne w `deploy_resync_with_cache.bat`: `VPS_USER`, `VPS_HOST`, `LOCAL_DIR`, `WEB_DIR`, `WSL_SSH_KEY`. `LOCAL_DIR` musi odpowiadać `TARGET_DIR` w `build_with_cache.bat`.

```powershell
cd D:\VBoxShared\GTClient
.\deploy_resync_with_cache.bat
```

Skrypt buduje klienta z cache CWM, przygotowuje paczkę, potem wykonuje rsync przez WSL. Używa `--delete`, `--rsync-path='sudo rsync'`, właściciela `www-data:www-data` i praw `D755,F644`. Sprawdź katalog docelowy przed uruchomieniem: rsync usuwa z niego pliki nieobecne lokalnie. SSH musi działać, a zdalny `sudo rsync` musi dać się uruchomić bez interaktywnego pytania o hasło w tej sesji. Nie rozwiązuj tego przez udostępnianie pełnego sudo bez oceny istniejącej konfiguracji uprawnień.

Sprawdź wynik deploya i nazwę EXE na VPS. Następnie odczekaj 60 sekund na wygaśnięcie cache manifestu. Nie zmieniaj plików w trakcie testu aktualizacji.

## Weryfikacja po odtworzeniu i każdym istotnym wdrożeniu

VPS (testuj również z innego komputera, żeby sprawdzić publiczną dostępność):

```bash
curl -sS --max-time 60 \
  -D /tmp/updater-headers.txt \
  -o /tmp/updater-response.json \
  -H 'Content-Type: application/json' \
  --data '{"version":0,"build":"","os":"windows","platform":"WIN32-WGL","args":{}}' \
  http://57.128.226.48/api/updater.php

cat /tmp/updater-headers.txt
php -r '
$d = json_decode(file_get_contents("/tmp/updater-response.json"), true, 512, JSON_THROW_ON_ERROR);
echo "URL: ", $d["url"] ?? "BRAK", PHP_EOL;
echo "Pliki: ", count($d["files"] ?? []), PHP_EOL;
echo "Binary: ", json_encode($d["binary"] ?? null), PHP_EOL;
'

curl -sS -I http://57.128.226.48/client_files/init.lua
```

Oczekuj `200 OK`, `Content-Length`, czystego JSON-a, właściwego publicznego `url`, niepustej listy `files` oraz `binary` dla publikowanej platformy Windows. Dokładna liczba plików i sumy zmieniają się przy deployu. Pierwsza naprawiona paczka miała 1585 plików i `/otclient.exe`; nie traktuj tych wartości jako wymagań.

Następnie uruchom starszą testową kopię klienta, sprawdź pobieranie, ewentualny restart i ponowne uruchomienie bez kolejnej niepotrzebnej aktualizacji. Sprawdź logowanie do gry (1098). Aktualizację EXE sprawdź osobno, jeśli zmieniono binarkę. Dopiero test w kliencie potwierdza pełne działanie.

## Migracja na nowy VPS / inny adres

1. Odtwórz API, pliki i nginx na nowym serwerze, przetestuj je przed wyłączeniem starego.
2. Zaktualizuj `VPS_HOST` / użytkownika / klucz w deployu, `$files_url` w API oraz `Services.updater` w `init.lua`. `Services.status`, `Services.websites` i `Servers_init` mają własne adresy — oceń je przy migracji całej usługi, nie mieszaj ich z samą naprawą updatera.
3. **Stare klienty mają zapisane stare IP.** Zmiana `init.lua` w repozytorium nie sprawi, że skontaktują się z nowym VPS. Potrzebują dostępu do dotychczasowego API, aby w ogóle pobrać nowy `init.lua`.
4. Jeśli stary serwer nadal działa, można na nim tymczasowo utrzymać stare API z `$files_url` wskazującym nowy serwer. W jego katalogu manifestu muszą być te same aktualne pliki, które pobiera się z nowego serwera, w tym `init.lua` z nowym adresem. Zachowaj zgodność sum. Alternatywnie zastosuj transparentny reverse proxy starego endpointu do nowego i zweryfikuj odpowiedzi rzeczywistym klientem.
5. Nie stosuj przekierowania 301/302 jako mechanizmu migracji tego klienta. Jeśli stare IP jest utracone i nie da się zachować jego obsługi, potrzebna będzie ręczna aktualizacja / nowa paczka dla graczy.
6. Przy przyszłym przejściu na domenę rozważ stały adres updatera, ale najpierw dostarcz go istniejącym klientom przez działający stary endpoint. HTTPS i przekierowania sprawdź z aktualnym parserem klienta przed zmianą produkcji.

## Diagnostyka

| Objaw | Co sprawdzić |
| --- | --- |
| 404 i HTML Next.js | Brak dokładnego `location = /api/updater.php`, zły blok `server` lub konfiguracja niewczytana |
| 502 | Usługa PHP-FPM, socket, uprawnienia nginx do socketu |
| `Content-Length not found` | Nagłówki API, gzip, chunked, odpowiedź błędu zamiast manifestu |
| Błąd JSON | Zapisana odpowiedź, ostrzeżenia PHP, HTML z proxy |
| 403 przy pobieraniu | Prawa wszystkich katalogów po drodze, szczególnie stare katalogi `700` |
| 404 przy pobieraniu | `alias`, zawartość paczki, publiczne `url` i ścieżki manifestu |
| Brak aktualizacji EXE | `$binaries`, `platform` z żądania i faktyczna nazwa pliku |
| Stare sumy / checksum mismatch | Upływ 60 s cache, zakończony deploy, identyczne pliki na hostach API i pobierania |
| Deploy nie działa | Klucz użytkownika WSL, rsync, zdalne sudo, poprawny `WEB_DIR` |

Przydatne komendy VPS:

```bash
sudo nginx -T
sudo tail -n 100 /var/log/nginx/error.log
systemctl list-units --type=service | grep -E 'php.*fpm'
# Podstaw nazwę znalezionej usługi:
sudo journalctl -u php8.5-fpm --since '15 minutes ago' --no-pager
namei -l /var/www/myaac/client_files/init.lua
sudo grep -nE 'files_dir|files_url|checksum_file|otclient' /var/www/client-updater/updater.php
```

Cache znajduje się w katalogu tymczasowym procesu FPM. Przy `PrivateTmp` systemd może to być inna przestrzeń niż `/tmp` widziane z powłoki. Najprościej odczekać 60 sekund; usunięcie pliku z powłoki nie zawsze usuwa cache FPM.

## Wskazówki dla kolejnego modelu

- Najpierw sprawdź bieżące pliki, konfigurację VPS i odpowiedź API. Ta instrukcja dokumentuje działające odtworzenie, ale adres, PHP, nazwa EXE i ścieżki mogą się zmienić.
- Nie zakładaj, że nginx wymaga zmiany kodu klienta. Najpierw sprawdź endpoint, ścieżki i nagłówki.
- Nie zastępuj całej konfiguracji strony tylko po to, żeby dodać updater. Zachowaj pozostałe lokalizacje, TLS i ustawienia hostingu.
- Nie publikuj starszej paczki nad nowszym klientem: obecny mechanizm porównuje sumy, a nie chroni przed downgrade'em według wersji wydania.
- Zmiany zdalnej kopii PHP nie zmieniają przykładowego pliku w repozytorium. Przy reinstalacji ponownie zastosuj konfigurację z tej instrukcji.
- Nie deklaruj pełnego sukcesu na podstawie samego HTTP 200. Zweryfikuj JSON, pliki, pole `binary` i rzeczywistą aktualizację klienta.
- Źródła do sprawdzenia: `init.lua`, `modules/updater/updater.lua`, `modules/corelib/http.lua`, `src/framework/net/protocolhttp.cpp`, `tools/api/updater.php`, `build_with_cache.bat`, `deploy_resync_with_cache.bat`.
