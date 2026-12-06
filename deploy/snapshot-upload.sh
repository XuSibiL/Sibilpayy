#!/usr/bin/env bash
# ============================================================================
# snapshot-upload.sh — آپلودِ خودکارِ بستهٔ سرور به یک ریپوی **خصوصی** در گیت‌هاب
#
#   چرا گیت‌هاب و چرا خصوصی:
#     * سرویس‌های عمومی (0x0.st / litterbox / file.io) از سرورهای ایران معمولاً
#       بسته یا فیلترند — همان‌جا بود که آپلودِ خودکارِ قبلی شکست خورد.
#     * github.com از سرور تو در دسترس است (همان‌جا که raw.githubusercontent.com
#       جواب داد).
#     * ریپو **خصوصی** ساخته می‌شود، پس حتی اگر لینک جایی بیفتد، فقط با توکنِ
#       خودت باز می‌شود. فایل هم AES-256 است — دو لایه.
#
#   اجرا:
#       GH_TOKEN=ghp_xxx bash snapshot-upload.sh /root/sibilpay-snapshot-....tar.gz.enc
#
#   اگر فایل را ندهی، آخرین بستهٔ /root را خودش پیدا می‌کند:
#       GH_TOKEN=ghp_xxx bash snapshot-upload.sh
#
#   هیچ رمزی داخل اسکریپت نوشته نمی‌شود؛ توکن فقط از محیط خوانده می‌شود.
# ============================================================================
set -uo pipefail

FILE="${1:-}"
TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
REPO="${SNAPSHOT_REPO:-sibilpay-server-snapshots}"
API="https://api.github.com"
UP="https://uploads.github.com"

say() { printf '%s\n' "$*"; }
die() { say "✗ $*"; exit 1; }

[ -n "$TOKEN" ] || die "توکن نداد. مثال: GH_TOKEN=ghp_xxx bash snapshot-upload.sh $FILE"
[ -n "$FILE" ] || FILE="$(ls -t /root/sibilpay-snapshot-*.enc /root/sibilpay-snapshot-*.tar.gz 2>/dev/null | head -1)"
[ -n "$FILE" ] && [ -f "$FILE" ] || die "فایلی پیدا نشد. مسیرش را بده."
command -v curl >/dev/null || die "curl نصب نیست."

SIZE_H="$(du -h "$FILE" | cut -f1)"
SHA="$(sha256sum "$FILE" | cut -d' ' -f1)"
say "فایل : $FILE"
say "سایز : $SIZE_H"
say "sha256: $SHA"

api() {  # api METHOD PATH [DATA]
  local method="$1" path="$2" data="${3:-}"
  curl -fsS -X "$method" "$API$path" \
    -H "Authorization: Bearer $TOKEN" \
    -H "Accept: application/vnd.github+json" \
    -H "Content-Type: application/json" \
    ${data:+-d "$data"}
}

# ---------------------------------------------------------------- ۱) مالک
OWNER="$(api GET /user | sed -n 's/.*"login"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)"
[ -n "$OWNER" ] || die "توکن معتبر نیست."
say "مالک : $OWNER"

# ---------------------------------------------------------------- ۲) ریپوی خصوصی
if api GET "/repos/$OWNER/$REPO" >/dev/null 2>&1; then
  say "→ ریپوی خصوصی از قبل هست: $OWNER/$REPO"
else
  say "→ ساختِ ریپوی خصوصی $OWNER/$REPO"
  resp="$(api POST /user/repos "{\"name\":\"$REPO\",\"private\":true,\"auto_init\":true,\"description\":\"server snapshots (encrypted) — temporary\"}")" \
    || die "ساختِ ریپو نشد (توکن scope=repo دارد؟)"
  printf '%s' "$resp" | grep -q '"full_name"' || die "پاسخِ گیت‌هاب برای ساختِ ریپو غیرمنتظره بود."
fi

# ---------------------------------------------------------------- ۳) انتشار
TAG="snap-$(date +%Y%m%d-%H%M%S)"
HOST="$(hostname -s 2>/dev/null || hostname)"
BODY="snapshot from $HOST at $(date -Is)\\n\\nsha256: $SHA\\nsize: $SIZE_H\\nencrypted: aes-256-cbc"
say "→ ساختِ انتشار $TAG"
REL="$(api POST "/repos/$OWNER/$REPO/releases" \
      "{\"tag_name\":\"$TAG\",\"name\":\"$TAG\",\"body\":\"$BODY\",\"draft\":false,\"prerelease\":true}")" \
  || die "ساختِ انتشار نشد."
REL_ID="$(printf '%s' "$REL" | sed -n 's/.*"id"[[:space:]]*:[[:space:]]*\([0-9]\+\).*/\1/p' | head -1)"
[ -n "$REL_ID" ] || die "شناسهٔ انتشار پیدا نشد."

# ---------------------------------------------------------------- ۴) آپلود
NAME="$(basename "$FILE")"
say "→ آپلود (تا چند دقیقه طول می‌کشد)…"
ASSET_JSON="$(curl -sS -X POST "$UP/repos/$OWNER/$REPO/releases/$REL_ID/assets?name=$NAME" \
    -H "Authorization: Bearer $TOKEN" \
    -H "Accept: application/vnd.github+json" \
    -H "Content-Type: application/octet-stream" \
    --data-binary @"$FILE" 2>&1)" || true

ASSET_URL="$(printf '%s' "$ASSET_JSON" | sed -n 's/.*"browser_download_url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)"
ASSET_SIZE="$(printf '%s' "$ASSET_JSON" | sed -n 's/.*"size"[[:space:]]*:[[:space:]]*\([0-9]\+\).*/\1/p' | head -1)"
LOCAL_SIZE="$(stat -c %s "$FILE" 2>/dev/null || wc -c < "$FILE")"

say ""
if [ -n "$ASSET_URL" ] && [ "${ASSET_SIZE:-0}" = "$LOCAL_SIZE" ]; then
  say "═══════════════════════════════════════════════════════════"
  say "  ✔ آپلود کامل شد و سایز روی سرور تأیید شد"
  say "  انتشار : https://github.com/$OWNER/$REPO/releases/tag/$TAG"
  say "  فایل   : $ASSET_URL"
  say "  api    : $API/repos/$OWNER/$REPO/releases/assets/<id>"
  say "  sha256 : $SHA"
  say "═══════════════════════════════════════════════════════════"
  say "لینک را در چت بفرست (رمز را جدا). یا فقط بگو «آپلود شد» —"
  say "من با همان توکن خودم برمی‌دارم، لینک عمومی لازم نیست."
  exit 0
fi

say "✗ آپلودِ گیت‌هاب نشد."
say "پاسخ: $(printf '%s' "$ASSET_JSON" | head -c 400)"
say ""
say "→ تلاش با سرویس‌های جایگزین…"
try_host() {
  local url="$1" out="$2"
  printf '  %-28s ' "$(echo "$url" | cut -d/ -f3)"
  local res
  res="$(curl -sS --max-time 600 -A "Mozilla/5.0" $out "$url" 2>/dev/null | tr -d '\r')" || true
  if printf '%s' "$res" | grep -qE '^https?://'; then
    say "✔ $res"
    LAST_LINK="$res"
    return 0
  fi
  say "✗"
  return 1
}
LAST_LINK=""
try_host "https://bashupload.com/$NAME" "-T" \
  || try_host "https://temp.sh/$NAME" "-T" \
  || try_host "https://0x0.st" "-F file=@$FILE"

if [ -n "$LAST_LINK" ]; then
  say ""
  say "لینک: $LAST_LINK"
  say "sha256: $SHA"
  exit 0
fi

say ""
say "هیچ مسیری جواب نداد. فایل سالم است و دست‌نخورده سرِ جایش:"
say "  $FILE"
say "دستی آپلودش کن (مثلاً از مرورگرِ گوشی/کامپیوتر) و لینک را بفرست."
exit 1
