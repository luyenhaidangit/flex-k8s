#!/usr/bin/env bash
# Kiểm tra qua URL công khai rằng phiên bản mong muốn đang chạy và đăng nhập còn phản hồi đúng. Chỉ đọc.
# Cách dùng:
#   bash scripts/release/verify.sh <app> <tag>       chờ tới khi đạt hoặc hết giờ
#   bash scripts/release/verify.sh --current <app>   in phiên bản đang chạy (rỗng nếu endpoint chưa có)
# Biến: BASE_URL, VERIFY_TIMEOUT (giây, mặc định 300), VERIFY_INTERVAL (giây, mặc định 5).
# Mã thoát: 0 đạt; 10 phiên bản chưa đúng; 11 phiên bản đúng nhưng đăng nhập phản hồi sai; 2 sai tham số.
set -euo pipefail

BASE_URL="${BASE_URL:-https://flex.luyenhaidangit.pro}"
PASSES=5 # số lần liên tiếp phải thấy đúng phiên bản, để không nhầm lúc Pod cũ và mới cùng phục vụ

version_path() {
  case "$1" in
    flex-microfrontend) echo /version.json ;;
    flex-api-gateway) echo /api/version ;;
    flex-auth-service) echo /api/auth/version ;;
    *) echo "LỖI: ứng dụng không hợp lệ." >&2; return 2 ;;
  esac
}

# FE trả index.html (HTTP 200) khi chưa có version.json nên phải khớp đúng dạng JSON, không chỉ xem mã HTTP.
current_version() {
  curl -sf --max-time 10 "$BASE_URL$1" 2>/dev/null \
    | sed -nE 's/^[[:space:]]*\{[[:space:]]*"version"[[:space:]]*:[[:space:]]*"([A-Za-z0-9_.-]+)"[[:space:]]*\}[[:space:]]*$/\1/p' || true
}

# Tài khoản không tồn tại phải nhận HTTP 400 INVALID_CREDENTIALS: chứng tỏ Gateway, Auth và database đều phản hồi.
login_responds() {
  local response
  response="$(curl -s --max-time 10 -w '\n%{http_code}' -X POST "$BASE_URL/api/auth/login" \
    -H 'Content-Type: application/json' -d '{"userName":"release-check-khong-ton-tai","password":"release-check"}' 2>/dev/null || true)"
  [ "${response##*$'\n'}" = 400 ] && [[ "$response" == *INVALID_CREDENTIALS* ]]
}

if [ "${1:-}" = --current ]; then
  path="$(version_path "${2:-}")"
  current_version "$path"
  exit 0
fi

path="$(version_path "${1:-}")"
tag="${2:-}"
[ -n "$tag" ] || { echo "LỖI: thiếu tag." >&2; exit 2; }

deadline=$((SECONDS + ${VERIFY_TIMEOUT:-300}))
passes=0
failure=10
while true; do
  if [ "$(current_version "$path")" = "$tag" ]; then
    passes=$((passes + 1))
    if [ "$passes" -ge "$PASSES" ]; then
      failure=11
      if login_responds; then
        echo "Đạt: $1 đang chạy $tag, đăng nhập phản hồi đúng."
        exit 0
      fi
    fi
  else
    passes=0
    failure=10
  fi
  [ "$SECONDS" -lt "$deadline" ] || break
  sleep "${VERIFY_INTERVAL:-5}"
done
if [ "$failure" = 11 ]; then
  echo "KHÔNG ĐẠT: $1 đã chạy $tag nhưng đăng nhập không phản hồi đúng." >&2
else
  echo "KHÔNG ĐẠT: $1 chưa chạy $tag ổn định trong thời gian cho phép." >&2
fi
exit "$failure"
