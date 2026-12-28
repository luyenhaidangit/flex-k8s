#!/usr/bin/env bash
# Kiểm tra qua URL công khai rằng phiên bản mong muốn đang chạy và đăng nhập còn phản hồi đúng. Không sửa dữ liệu nghiệp vụ.
# flex-agent-service cần thêm: đăng nhập tài khoản release-check rồi đọc được danh sách Agent.
# Cách dùng:
#   bash scripts/release/verify.sh <app> <tag>       chờ tới khi đạt hoặc hết giờ
#   bash scripts/release/verify.sh --current <app>   in phiên bản đang chạy (rỗng nếu endpoint chưa có)
# Biến: BASE_URL, VERIFY_TIMEOUT (giây, mặc định 180), VERIFY_INTERVAL (giây, mặc định 5),
#       RELEASE_CHECK_PASSWORD (bắt buộc khi kiểm tra flex-agent-service).
# Mã thoát: 0 đạt; 10 phiên bản chưa đúng; 11 phiên bản đúng nhưng đăng nhập phản hồi sai; 2 sai tham số.
set -euo pipefail

BASE_URL="${BASE_URL:-https://flex.luyenhaidangit.pro}"
PASSES=5 # số lần liên tiếp phải thấy đúng phiên bản, để không nhầm lúc Pod cũ và mới cùng phục vụ
LOGIN_TRIES=6 # phiên bản đã ổn định mà đăng nhập vẫn hỏng chừng này lần liên tiếp thì kết luận lỗi, không đợi hết giờ

version_path() {
  case "$1" in
    flex-microfrontend) echo /version.json ;;
    flex-api-gateway) echo /api/version ;;
    flex-auth-service) echo /api/auth/version ;;
    flex-agent-service) echo /api/v1/agents/version ;;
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

# Đăng nhập rồi đọc danh sách Agent: chứng tỏ đường đi qua web, database và khóa ký đăng nhập đều đúng.
# Mật khẩu và token đi qua stdin để không xuất hiện trong danh sách tiến trình.
agent_responds() {
  local password token
  password="${RELEASE_CHECK_PASSWORD//\\/\\\\}"
  password="${password//\"/\\\"}"
  token="$(printf '{"userName":"release-check","password":"%s"}' "$password" \
    | curl -s --max-time 10 -X POST "$BASE_URL/api/auth/login" -H 'Content-Type: application/json' --data-binary @- 2>/dev/null \
    | sed -nE 's/.*"accessToken"[[:space:]]*:[[:space:]]*"([A-Za-z0-9_.-]+)".*/\1/p' || true)"
  [ -n "$token" ] || return 1
  [ "$(printf 'header = "Authorization: Bearer %s"\n' "$token" \
    | curl -s --max-time 10 -K - -o /dev/null -w '%{http_code}' "$BASE_URL/api/v1/agents" 2>/dev/null)" = 200 ]
}

if [ "${1:-}" = --current ]; then
  path="$(version_path "${2:-}")"
  # Mạng chập chờn một lần không được hiểu nhầm là chưa có bản nào chạy.
  for _ in 1 2 3; do
    version="$(current_version "$path")"
    [ -z "$version" ] || break
    sleep "${VERIFY_INTERVAL:-5}"
  done
  echo "$version"
  exit 0
fi

path="$(version_path "${1:-}")"
tag="${2:-}"
[ -n "$tag" ] || { echo "LỖI: thiếu tag." >&2; exit 2; }
check=login_responds passed="đăng nhập phản hồi đúng" failed="đăng nhập không phản hồi đúng"
if [ "$1" = flex-agent-service ]; then
  [ -n "${RELEASE_CHECK_PASSWORD:-}" ] || { echo "LỖI: thiếu RELEASE_CHECK_PASSWORD." >&2; exit 2; }
  check=agent_responds passed="đọc được danh sách Agent" failed="không đọc được danh sách Agent bằng phiên đăng nhập kiểm tra"
fi

# 180 giây: đủ cho bản tốt (đo được tới khoảng 110 giây, cộng tối đa khoảng 30 giây Argo CD nhận commit), còn lại dành cho quay về.
deadline=$((SECONDS + ${VERIFY_TIMEOUT:-180}))
passes=0
login_failures=0
failure=10
while true; do
  if [ "$(current_version "$path")" = "$tag" ]; then
    passes=$((passes + 1))
    if [ "$passes" -ge "$PASSES" ]; then
      failure=11
      if "$check"; then
        echo "Đạt: $1 đang chạy $tag, $passed."
        exit 0
      fi
      login_failures=$((login_failures + 1))
      [ "$login_failures" -lt "$LOGIN_TRIES" ] || break
    fi
  else
    passes=0
    login_failures=0
    failure=10
  fi
  [ "$SECONDS" -lt "$deadline" ] || break
  sleep "${VERIFY_INTERVAL:-5}"
done
if [ "$failure" = 11 ]; then
  echo "KHÔNG ĐẠT: $1 đã chạy $tag nhưng $failed." >&2
else
  echo "KHÔNG ĐẠT: $1 chưa chạy $tag ổn định trong thời gian cho phép." >&2
fi
exit "$failure"
