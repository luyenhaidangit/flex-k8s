#!/usr/bin/env bash
# Ghi tag bằng set-image.sh, commit rồi push lên main; bị xung đột thì lấy main mới nhất và làm lại, tối đa 5 lần.
# Chạy trong bản checkout riêng của workflow deploy.yml (bỏ mọi thay đổi chưa push), không chạy trong thư mục làm việc.
# Cách dùng: RELEASE_ACTOR=<người kích hoạt> bash scripts/release/push-image.sh <app> <tag> <ci|manual|rollback> [seq]
# In ra stdout như set-image.sh (result=, old_tag=).
set -euo pipefail

root="${RELEASE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
set_image="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/set-image.sh"
cd "$root"
app="${1:-}" tag="${2:-}" source="${3:-}" seq="${4:-}"

for attempt in 1 2 3 4 5; do
  git fetch -q origin main
  git checkout -q -f -B main origin/main
  out="$(RELEASE_ROOT="$root" bash "$set_image" "$app" "$tag" "$source" "$seq")"
  if [ "$(sed -n 's/^result=//p' <<< "$out")" != updated ]; then
    printf '%s\n' "$out"
    exit 0
  fi
  git commit -q -m "deploy($app): $tag" \
    -m "Tag cũ: $(sed -n 's/^old_tag=//p' <<< "$out")
Nguồn: $source${seq:+ (lượt $seq)}
Người kích hoạt: ${RELEASE_ACTOR:-không rõ}" -- "manifests/$app/deployment.yaml"
  if git push -q origin HEAD:main; then
    printf '%s\n' "$out"
    exit 0
  fi
  echo "Push bị từ chối (lần $attempt), lấy main mới nhất rồi thử lại." >&2
  sleep "$attempt"
done
echo "LỖI: không push được sau 5 lần." >&2
exit 1
