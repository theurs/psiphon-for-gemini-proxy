# psiphon-for-gemini-proxy

Локальный SOCKS5-прокси на базе официального `psiphon-tunnel-core` с автоматической проверкой и ротацией нод под Google Gemini (без Telegram-бота и Docker). Опционально пробрасывается в `sing-box` на заданный IP:PORT (например, адрес в сети Nebula).

## Быстрая установка

Только Psiphon + watchdog (`127.0.0.1:8086`):

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/theurs/psiphon-for-gemini-proxy/main/install.sh)
```

С автонастройкой `sing-box` на адрес Nebula (`10.8.3.2:1090`):

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/theurs/psiphon-for-gemini-proxy/main/install.sh) \
  --sing-box-listen 10.8.3.2:1090
```

Удаление (конфиг `sing-box` не затрагивается):

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/theurs/psiphon-for-gemini-proxy/main/install.sh) --uninstall
```

## Управление

```bash
/usr/local/bin/psiphon-watchdog.sh --status
/usr/local/bin/psiphon-watchdog.sh --rotate
/usr/local/bin/psiphon-watchdog.sh --region US
journalctl -u psiphon-watchdog.service -n 20 --no-pager
```

Проверка через прокси:

```bash
curl --socks5-hostname 127.0.0.1:8086 \
  -A "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36" \
  -L -o /dev/null -s -m 12 \
  -w "HTTP=%{http_code} TTFB=%{time_starttransfer}s URL=%{url_effective}\n" \
  https://gemini.google.com/app
```

## Бинарники

Свежие статические бинарники `amd64` и `arm64` автоматически собираются через GitHub Actions (`.github/workflows/build.yml`) из официальной ветки `staging-client` репозитория `Psiphon-Labs/psiphon-tunnel-core` и публикуются в **Releases (`latest`)** с `SHA256SUMS`.

### Ручная сборка

Нужен Go с поддержкой `GOTOOLCHAIN=auto` (≥ 1.21; `psiphon-tls` требует точную версию Go из `go.mod`, иначе падает с `panic`):

```bash
git clone --branch staging-client --depth 1 https://github.com/Psiphon-Labs/psiphon-tunnel-core.git /tmp/psiphon-src
cd /tmp/psiphon-src
GOTOOLCHAIN=auto CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o ./psiphon-tunnel-core ./ConsoleClient
./psiphon-tunnel-core -version
```

## Что учтено

- `ListenInterface` в `psiphon-tunnel-core` принимает **имя интерфейса**, а не IP — поэтому Psiphon всегда слушает `127.0.0.1:8086`, а наружу прокси отдаёт `sing-box`.
- Лишний HTTP-прокси отключён через `DisableLocalHTTPProxy: true`.
- В `sing-box` для inbound добавляется `"action": "reject"` на `network: "udp"`, т.к. Psiphon работает только по TCP.
- Для привязки к IP Nebula до старта интерфейса включается `net.ipv4.ip_nonlocal_bind = 1`.
- Watchdog проверяет раз в 5 минут (`MAX_TTFB=6.0`, пул `GB, US, FR, FI, NO`; `AT/DE` и подсети `OVH` часто отдают `403`, `ip-api.com` проверяется раньше `ipinfo.io`).
- После смены региона готовность туннеля проверяется лёгким `http://cp.cloudflare.com/generate_204`.
```
