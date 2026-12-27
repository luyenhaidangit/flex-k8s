#!/usr/bin/env bash
# Trả lại bản trước khi bản mới không đạt kiểm tra: ghi tag vào Git (push-image.sh) rồi xác nhận qua URL công khai (verify.sh).
# Ưu tiên bản đang chạy trước khi triển khai; không có hoặc chính là bản lỗi thì dùng tag ghi trong Git trước đó.
# Cách dùng: bash scripts/release/rollback.sh <app> <tag lỗi> <tag cũ trong Git> <bản đang chạy trước đó, có thể rỗng>
# In ra stdout: outcome=<kết quả>. Workflow deploy.yml gọi khi bước kiểm tra lỗi.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
app="${1:-}" tag="${2:-}" old_tag="${3:-}" before="${4:-}"

target="$old_tag"
if [[ "$before" =~ ^sha-[0-9a-f]{12}$ && "$before" != "$tag" ]]; then target="$before"; fi
if [ "$target" = "$tag" ]; then
  echo "outcome=Không có bản khác để quay về; tag vẫn là \`$tag\`."
  exit 0
fi

bash "$here/push-image.sh" "$app" "$target" rollback >&2
if [ -z "$before" ]; then
  echo "outcome=Thất bại, chưa có bản tốt trước đó. Đã trả tag về \`$target\`."
elif bash "$here/verify.sh" "$app" "$target" >&2; then
  echo "outcome=Đã quay về bản cũ \`$target\` và kiểm tra đạt."
else
  echo "outcome=Đã trả tag về \`$target\` nhưng CHƯA xác nhận được bản cũ chạy lại; cần xem Argo CD."
fi
