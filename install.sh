#!/usr/bin/env bash
set -euo pipefail

GITHUB_REPO="${GITHUB_REPO:-theurs/psiphon-for-gemini-proxy}"
GITHUB_BRANCH="${GITHUB_BRANCH:-main}"
RAW_BASE="https://raw.githubusercontent.com/${GITHUB_REPO}/${GITHUB_BRANCH}"
RELEASE_BASE="https://github.com/${GITHUB_REPO}/releases/latest/download"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || echo "")"

REGION="GB"
SOCKS_PORT="8086"
SINGBOX_LISTEN=""
SINGBOX_CONFIG="/etc/sing-box/config.json"
UNINSTALL=0

info() { echo "[INFO] $*"; }
ok()   { echo "[OK]   $*"; }
err()  { echo "[ERR]  $*" >&2; exit 1; }

usage() {
  cat <<'HELP'
Установка psiphon-tunnel-core + watchdog для Gemini (и опционально интеграция с sing-box).

Использование:
  ./install.sh [флаги]

Флаги:
  --region GB                   Стартовая страна (по умолчанию: GB; пул: GB,US,FR,FI,NO)
  --port 8086                   Локальный порт SOCKS5 Psiphon на 127.0.0.1 (по умолчанию: 8086)
  --sing-box-listen IP:PORT     Добавить SOCKS5 inbound в sing-box (например 10.8.3.2:1090)
  --sing-box-config PATH        Путь к конфигу sing-box (по умолчанию: /etc/sing-box/config.json)
  --uninstall                   Удалить Psiphon, watchdog и юниты systemd (sing-box не трогает)
  -h, --help                    Показать справку
HELP
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --region) REGION="${2^^}"; shift 2 ;;
    --port) SOCKS_PORT="$2"; shift 2 ;;
    --sing-box-listen) SINGBOX_LISTEN="$2"; shift 2 ;;
    --sing-box-config) SINGBOX_CONFIG="$2"; shift 2 ;;
    --uninstall) UNINSTALL=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) err "Неизвестный параметр: $1 (см. --help)" ;;
  esac
done

[[ "$EUID" -eq 0 ]] || err "Запустите от root."

if [[ "$UNINSTALL" -eq 1 ]]; then
  info "Удаление служб и файлов Psiphon..."
  systemctl disable --now psiphon-watchdog.timer psiphon-watchdog.service psiphon-tunnel.service 2>/dev/null || true
  rm -f \
    /etc/systemd/system/psiphon-tunnel.service \
    /etc/systemd/system/psiphon-watchdog.service \
    /etc/systemd/system/psiphon-watchdog.timer \
    /usr/local/bin/psiphon-tunnel-core \
    /usr/local/bin/psiphon-watchdog.sh \
    /run/psiphon-watchdog.lock
  rm -rf /var/lib/psiphon
  systemctl daemon-reload
  ok "Удалено. Если настраивали sing-box, уберите socks-psiphon-in и psiphon-out вручную."
  exit 0
fi

[[ "$REGION" =~ ^[A-Z]{2}$ ]] || err "Некорректный код страны: $REGION"
[[ "$SOCKS_PORT" =~ ^[0-9]+$ ]] && (( SOCKS_PORT >= 1024 && SOCKS_PORT <= 65535 )) || err "Некорректный порт: $SOCKS_PORT"

if [[ -n "$SINGBOX_LISTEN" ]]; then
  [[ "$SINGBOX_LISTEN" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}:[0-9]{1,5}$ ]] \
    || err "Некорректный формат --sing-box-listen (нужно IP:PORT, например 10.8.3.2:1090)"
fi

case "$(uname -m)" in
  x86_64|amd64)  ARCH="amd64" ;;
  aarch64|arm64) ARCH="arm64" ;;
  *) err "Неподдерживаемая архитектура: $(uname -m)" ;;
esac

info "[1/5] Проверка зависимостей..."
NEED=()
command -v curl >/dev/null 2>&1 || NEED+=(curl)
command -v python3 >/dev/null 2>&1 || NEED+=(python3)
command -v flock >/dev/null 2>&1 || NEED+=(util-linux)
[[ -d /etc/ssl/certs ]] || NEED+=(ca-certificates)
if [[ ${#NEED[@]} -gt 0 ]]; then
  apt-get update -qq
  apt-get install -y -qq "${NEED[@]}"
fi

download_asset() {
  local filename="$1" dest="$2" from_release="${3:-1}"
  if [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/$filename" ]]; then
    cp -f "$SCRIPT_DIR/$filename" "$dest"
    return 0
  fi
  if [[ "$from_release" -eq 1 ]]; then
    if curl -fsSL --connect-timeout 10 -o "$dest" "${RELEASE_BASE}/${filename}" 2>/dev/null; then
      return 0
    fi
  fi
  curl -fsSL --connect-timeout 10 -o "$dest" "${RAW_BASE}/${filename}" 2>/dev/null
}

info "[2/5] Установка psiphon-tunnel-core (${ARCH}) и конфига..."
systemctl stop psiphon-watchdog.timer psiphon-tunnel.service 2>/dev/null || true
mkdir -p /usr/local/bin /var/lib/psiphon

BIN_NAME="psiphon-tunnel-core-${ARCH}"
TMP_BIN="$(mktemp)"
trap 'rm -f "$TMP_BIN" "${TMP_SUMS:-}"' EXIT

if [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/$BIN_NAME" ]]; then
  cp -f "$SCRIPT_DIR/$BIN_NAME" "$TMP_BIN"
  info "Использован локальный $BIN_NAME"
else
  curl -fsSL --connect-timeout 10 -o "$TMP_BIN" "${RELEASE_BASE}/${BIN_NAME}" \
    || err "Не удалось скачать ${RELEASE_BASE}/${BIN_NAME}"
  TMP_SUMS="$(mktemp)"
  if curl -fsSL --connect-timeout 10 -o "$TMP_SUMS" "${RELEASE_BASE}/SHA256SUMS" 2>/dev/null; then
    EXPECTED="$(awk -v f="$BIN_NAME" '$2 == f {print $1}' "$TMP_SUMS")"
    ACTUAL="$(sha256sum "$TMP_BIN" | awk '{print $1}')"
    [[ -n "$EXPECTED" && "$EXPECTED" == "$ACTUAL" ]] || err "Не совпала SHA256 для $BIN_NAME"
    ok "SHA256 проверена"
  fi
fi
install -m 755 "$TMP_BIN" /usr/local/bin/psiphon-tunnel-core

download_asset "psiphon.config.template" /var/lib/psiphon/psiphon.config 0 \
  || err "Не удалось получить psiphon.config.template"

python3 - /var/lib/psiphon/psiphon.config "$REGION" "$SOCKS_PORT" <<'PY'
import json, os, sys
p, region, port = sys.argv[1], sys.argv[2], int(sys.argv[3])
d = json.load(open(p, "r", encoding="utf-8"))
d["EgressRegion"] = region
d["DeviceRegion"] = region
d["DisableLocalHTTPProxy"] = True
d.pop("LocalHttpProxyPort", None)
d.pop("ListenInterface", None)
d["LocalSocksProxyPort"] = port
d["EmitDiagnosticNotices"] = False
d.pop("EstablishTunnelTimeoutSeconds", None)
t = p + ".tmp"
with open(t, "w", encoding="utf-8") as f:
    json.dump(d, f, indent=2)
os.chmod(t, 0o600)
os.replace(t, p)
PY
rm -rf /var/lib/psiphon/ca.psiphon.PsiphonTunnel.tunnel-core

info "[3/5] Установка watchdog и юнитов systemd..."
cat <<'EOF' > /usr/local/bin/psiphon-watchdog.sh
#!/usr/bin/env bash
export LC_ALL=C

PROXY="127.0.0.1:8086"
SERVICE="psiphon-tunnel.service"
CONFIG_FILE="/var/lib/psiphon/psiphon.config"
CACHE_DIR="/var/lib/psiphon/ca.psiphon.PsiphonTunnel.tunnel-core"
LOCK_FILE="/run/psiphon-watchdog.lock"
REGIONS=("GB" "US" "FR" "FI" "NO")
MAX_TTFB="6.0"
UA="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

exec 9>"$LOCK_FILE"
if [[ $# -gt 0 ]]; then
  flock -w 20 9 || { echo "Watchdog занят проверкой, повторите позже."; exit 1; }
else
  flock -n 9 || exit 0
fi

get_current_region() {
  python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("EgressRegion",""))' "$CONFIG_FILE" 2>/dev/null
}

set_region() {
  python3 - "$CONFIG_FILE" "$1" <<'PY'
import json, os, sys
p, r = sys.argv[1], sys.argv[2]
d = json.load(open(p))
d["EgressRegion"] = r
d["DeviceRegion"] = r
t = p + ".tmp"
with open(t, "w", encoding="utf-8") as f:
    json.dump(d, f, indent=2)
os.chmod(t, 0o600)
os.replace(t, p)
PY
}

next_region() {
  local cur="$1" i
  for i in "${!REGIONS[@]}"; do
    if [[ "${REGIONS[$i]}" == "$cur" ]]; then
      echo "${REGIONS[$(( (i + 1) % ${#REGIONS[@]} ))]}"
      return
    fi
  done
  echo "${REGIONS[0]}"
}

get_ip_meta() {
  local raw parsed
  CUR_IP="unknown"
  CUR_CC="??"
  CUR_ORG=""

  raw=$(curl --socks5-hostname "$PROXY" -s -m 5 "http://ip-api.com/json/?fields=query,countryCode,org,as" 2>/dev/null)
  parsed=$(python3 -c 'import json, sys
try:
    d = json.loads(sys.stdin.read())
    if d.get("query"):
        print(d["query"]); print(d.get("countryCode","??")); print(d.get("as") or d.get("org",""))
except Exception:
    pass' <<< "$raw")

  if [[ -z "$parsed" ]]; then
    raw=$(curl --socks5-hostname "$PROXY" -s -m 5 https://ipinfo.io/json 2>/dev/null)
    parsed=$(python3 -c 'import json, sys
try:
    d = json.loads(sys.stdin.read())
    if d.get("ip"):
        print(d["ip"]); print(d.get("country","??")); print(d.get("org",""))
except Exception:
    pass' <<< "$raw")
  fi

  if [[ -n "$parsed" ]]; then
    { read -r CUR_IP; read -r CUR_CC; read -r CUR_ORG; } <<< "$parsed"
  fi
}

check_once() {
  local res code ttfb eff_url gl
  res=$(curl --socks5-hostname "$PROXY" -A "$UA" -L -o /dev/null -s -m 12 \
    -w "%{http_code} %{time_starttransfer} %{url_effective}" \
    https://gemini.google.com/app 2>/dev/null)

  read -r code ttfb eff_url <<< "$res"

  if [[ "$eff_url" == *"/sorry/"* || "$code" == "429" || "$code" == "403" ]]; then
    REASON="грязный IP (HTTP=$code, URL=$eff_url)"
    return 1
  fi

  if [[ "$eff_url" == *"unsupported"* || "$eff_url" == *"/faq"* ]]; then
    REASON="региональная заглушка Gemini"
    return 1
  fi

  if [[ "$code" != "200" ]]; then
    REASON="Gemini недоступен (HTTP=${code:-timeout})"
    return 1
  fi

  if awk -v t="${ttfb:-99}" -v m="$MAX_TTFB" 'BEGIN { exit !(t > m) }'; then
    REASON="высокий TTFB=${ttfb}s (выше ${MAX_TTFB}s)"
    return 1
  fi

  gl=$(curl --socks5-hostname "$PROXY" -A "$UA" -L -b "SOCS=CAI" -s -m 8 https://www.youtube.com/premium 2>/dev/null \
    | grep -o '"INNERTUBE_CONTEXT_GL":"[A-Z]*"' | head -n 1 | cut -d'"' -f4)

  if [[ "$gl" == "RU" ]]; then
    REASON="Google определил регион как RU"
    return 1
  fi

  get_ip_meta
  if [[ "${CUR_ORG,,}" == *"ovh"* ]]; then
    REASON="подсеть OVH ($CUR_IP)"
    return 1
  fi

  OK_INFO="OK: HTTP=$code, TTFB=${ttfb}s, GL=${gl:-unknown}, IP=${CUR_IP} (${CUR_CC}${CUR_ORG:+, $CUR_ORG})"
  return 0
}

switch_node() {
  local target="$1"
  systemctl stop "$SERVICE"
  set_region "$target"
  rm -rf "$CACHE_DIR"
  systemctl start "$SERVICE"

  local _
  for _ in $(seq 1 10); do
    sleep 1
    if curl --socks5-hostname "$PROXY" -s -m 2 -o /dev/null http://cp.cloudflare.com/generate_204 2>/dev/null; then
      break
    fi
  done
}

rotate_until_clean() {
  local reason="$1" forced="$2"
  local old_reg old_ip target attempt max_attempts=5

  old_reg=$(get_current_region)
  get_ip_meta
  old_ip="$CUR_IP"

  [[ -n "$forced" ]] && max_attempts=1
  target="${forced:-$(next_region "$old_reg")}"

  for attempt in $(seq 1 "$max_attempts"); do
    echo "[$(date '+%F %T')] Попытка $attempt/$max_attempts: $old_reg ($old_ip) -> $target ($reason)"
    switch_node "$target"
    if check_once; then
      echo "[$(date '+%F %T')] Успешно: $OK_INFO"
      return 0
    fi
    echo "[$(date '+%F %T')] Не подошло ($target): $REASON"
    target=$(next_region "$target")
  done

  echo "[$(date '+%F %T')] Не удалось найти чистую ноду за $max_attempts попыток ($REASON)"
  return 1
}

case "${1:-}" in
  --status)
    if check_once; then
      echo "OK [$(get_current_region)] $OK_INFO"
      exit 0
    else
      echo "FAIL [$(get_current_region)] $REASON"
      exit 1
    fi
    ;;
  --rotate)
    rotate_until_clean "ручная ротация" ""
    exit $?
    ;;
  --region)
    [[ -z "${2:-}" ]] && { echo "Укажите код страны, например: --region GB"; exit 1; }
    rotate_until_clean "ручной выбор региона" "${2^^}"
    exit $?
    ;;
esac

if check_once; then
  echo "[$(date '+%F %T')] [$(get_current_region)] $OK_INFO"
  exit 0
fi

sleep 5
if check_once; then
  echo "[$(date '+%F %T')] Восстановилось со 2-й попытки ($OK_INFO)"
  exit 0
fi

rotate_until_clean "$REASON" ""
EOF

python3 - /usr/local/bin/psiphon-watchdog.sh "$SOCKS_PORT" <<'PY'
import re, sys
p, port = sys.argv[1], sys.argv[2]
txt = open(p, encoding="utf-8").read()
txt = re.sub(r'^PROXY=.*', f'PROXY="127.0.0.1:{port}"', txt, flags=re.M)
open(p, "w", encoding="utf-8").write(txt)
PY
chmod 700 /usr/local/bin/psiphon-watchdog.sh

cat <<'EOF' > /etc/systemd/system/psiphon-tunnel.service
[Unit]
Description=Psiphon Tunnel Core (Local SOCKS5)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=/var/lib/psiphon
ExecStart=/usr/local/bin/psiphon-tunnel-core -config /var/lib/psiphon/psiphon.config
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

cat <<'EOF' > /etc/systemd/system/psiphon-watchdog.service
[Unit]
Description=Psiphon Gemini Health Check & Auto-Rotation
After=psiphon-tunnel.service

[Service]
Type=oneshot
TimeoutStartSec=180
ExecStart=/usr/local/bin/psiphon-watchdog.sh
EOF

cat <<'EOF' > /etc/systemd/system/psiphon-watchdog.timer
[Unit]
Description=Run Psiphon Watchdog every 5 minutes

[Timer]
OnBootSec=45s
OnUnitActiveSec=5min
Unit=psiphon-watchdog.service

[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable --now psiphon-tunnel.service
systemctl enable --now psiphon-watchdog.timer

if [[ -n "$SINGBOX_LISTEN" ]]; then
  info "[4/5] Настройка sing-box (${SINGBOX_LISTEN} -> 127.0.0.1:${SOCKS_PORT})..."
  command -v sing-box >/dev/null 2>&1 || err "sing-box не найден."
  [[ -f "$SINGBOX_CONFIG" ]] || err "Не найден конфиг: $SINGBOX_CONFIG"

  SB_IP="${SINGBOX_LISTEN%:*}"
  SB_PORT="${SINGBOX_LISTEN##*:}"
  BAK="${SINGBOX_CONFIG}.bak"
  cp -a "$SINGBOX_CONFIG" "$BAK"

  python3 - "$SINGBOX_CONFIG" "$SB_IP" "$SB_PORT" "$SOCKS_PORT" <<'PY'
import json, os, sys
cfg, sb_ip, sb_port, ps_port = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
with open(cfg, "r", encoding="utf-8") as f:
    d = json.load(f)

inb = {
    "type": "socks",
    "tag": "socks-psiphon-in",
    "listen": sb_ip,
    "listen_port": sb_port,
}
for i, item in enumerate(d.setdefault("inbounds", [])):
    if item.get("tag") == "socks-psiphon-in":
        d["inbounds"][i] = inb
        break
else:
    d["inbounds"].append(inb)

outb = {
    "type": "socks",
    "tag": "psiphon-out",
    "server": "127.0.0.1",
    "server_port": ps_port,
    "version": "5",
}
for i, item in enumerate(d.setdefault("outbounds", [])):
    if item.get("tag") == "psiphon-out":
        d["outbounds"][i] = outb
        break
else:
    d["outbounds"].append(outb)

rules = d.setdefault("route", {}).setdefault("rules", [])
if not any(r.get("inbound") == "socks-psiphon-in" for r in rules):
    new_rules = [
        {"inbound": "socks-psiphon-in", "network": "udp", "action": "reject"},
        {"inbound": "socks-psiphon-in", "outbound": "psiphon-out"},
    ]
    idx = next(
        (i for i, r in enumerate(rules) if isinstance(r.get("inbound"), list) and "socks-direct-in" in r["inbound"]),
        len(rules),
    )
    rules[idx:idx] = new_rules

t = cfg + ".tmp"
with open(t, "w", encoding="utf-8") as f:
    json.dump(d, f, indent=2)
    f.write("\n")
os.replace(t, cfg)
PY

  if sing-box check -c "$SINGBOX_CONFIG"; then
    if [[ "$SB_IP" != 127.* ]]; then
      echo "net.ipv4.ip_nonlocal_bind = 1" > /etc/sysctl.d/99-nonlocal-bind.conf
      sysctl --system >/dev/null
    fi
    systemctl restart sing-box
    ok "sing-box обновлён и перезапущен (бэкап: $BAK)"
  else
    mv "$BAK" "$SINGBOX_CONFIG"
    err "sing-box check не прошёл, конфиг откачен из $BAK"
  fi
else
  info "[4/5] Настройка sing-box пропущена (передайте --sing-box-listen IP:PORT при необходимости)."
fi

info "[5/5] Ожидание поднятия туннеля и проверка..."
for _ in $(seq 1 12); do
  sleep 1
  if curl --socks5-hostname "127.0.0.1:${SOCKS_PORT}" -s -m 2 -o /dev/null http://cp.cloudflare.com/generate_204 2>/dev/null; then
    break
  fi
done

/usr/local/bin/psiphon-watchdog.sh --status || true
ok "Готово! Локальный SOCKS5: 127.0.0.1:${SOCKS_PORT}"
[[ -n "$SINGBOX_LISTEN" ]] && ok "Прокси в sing-box: ${SINGBOX_LISTEN}"