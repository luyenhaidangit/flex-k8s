#!/usr/bin/env bash
# Ghi phiên bản mong muốn của một ứng dụng vào manifests/<app>/deployment.yaml (dòng `image:` và annotation flex.io/release-seq).
# Chỉ sửa file, không commit, không đụng cluster. Workflow deploy.yml gọi qua scripts/release/push-image.sh.
# Cách dùng: bash scripts/release/set-image.sh <app> <tag> <ci|manual|rollback> [seq]
#   ci       : bắt buộc có seq; nhỏ hơn số đang ghi thì bỏ qua (bản cũ về muộn không ghi đè bản mới).
#   manual   : người vận hành chọn tag; giữ nguyên release-seq.
#   rollback : trả lại tag trước đó khi kiểm tra không đạt; nhận cả tag kiểu cũ (ví dụ 1.0.4-dev); giữ nguyên release-seq.
# In ra stdout: result=updated|unchanged|skipped và old_tag=<tag đang ghi trước khi sửa>.
set -euo pipefail

cd "${RELEASE_ROOT:-$(dirname "${BASH_SOURCE[0]}")/../..}"

app="${1:-}" tag="${2:-}" source="${3:-}" seq="${4:-}"

case "$app" in
  flex-auth-service | flex-api-gateway | flex-microfrontend | flex-agent-service) ;;
  *) echo "LỖI: ứng dụng không hợp lệ." >&2; exit 2 ;;
esac
case "$source" in
  ci)
    [[ "$seq" =~ ^[1-9][0-9]{0,9}$ ]] || { echo "LỖI: nguồn ci cần seq là số nguyên dương." >&2; exit 2; }
    tag_pattern='^sha-[0-9a-f]{12}$' ;;
  manual) tag_pattern='^sha-[0-9a-f]{12}$' ;;
  rollback) tag_pattern='^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$' ;;
  *) echo "LỖI: nguồn phải là ci, manual hoặc rollback." >&2; exit 2 ;;
esac
[[ "$tag" =~ $tag_pattern ]] || { echo "LỖI: tag không hợp lệ." >&2; exit 2; }

file="manifests/$app/deployment.yaml"
image="luyenhaidangit/$app"
old_tag="$(sed -nE "s|^ +image: $image:([^ ]+).*|\1|p" "$file")"
old_seq="$(sed -nE 's|^ +flex\.io/release-seq: "([0-9]+)".*|\1|p' "$file")"
# Đúng một dòng mỗi loại; khác đi thì manifest đã đổi cấu trúc, dừng thay vì sửa nhầm.
[[ "$old_tag" =~ ^[^[:space:]]+$ && "$old_seq" =~ ^[0-9]+$ ]] \
  || { echo "LỖI: $file cần đúng một dòng image của $image và một annotation flex.io/release-seq." >&2; exit 1; }

if [ "$source" = ci ] && [ "$seq" -lt "$old_seq" ]; then
  printf 'result=skipped\nold_tag=%s\n' "$old_tag"
  exit 0
fi

new_seq="$old_seq"
[ "$source" != ci ] || new_seq="$seq"
if [ "$tag" = "$old_tag" ] && [ "$new_seq" = "$old_seq" ]; then
  printf 'result=unchanged\nold_tag=%s\n' "$old_tag"
  exit 0
fi

sed -i -E \
  -e "s|^( +image: $image:)[^ ]+|\1$tag|" \
  -e "s|^( +flex\.io/release-seq: )\"[0-9]+\"|\1\"$new_seq\"|" "$file"
printf 'result=updated\nold_tag=%s\n' "$old_tag"
