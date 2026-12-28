#!/usr/bin/env bash
# Kiểm thử scripts/release/check-image.sh trên image nhỏ build tại chỗ (cần Docker). Giá trị giả sinh lúc chạy. Tự xóa image.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
temp="$(mktemp -d)"
prefix="flex-check-image-test-$$"
trap 'docker images -q --filter "reference=$prefix-*" | xargs -r docker rmi -f >/dev/null 2>&1 || true; rm -rf "$temp"' EXIT
fail() { echo "HỎNG: $1" >&2; exit 1; }
fake="fake-$(openssl rand -hex 16)"

build() { # <tên> [dòng Dockerfile thêm]; file nằm sẵn trong $temp/<tên>/app
  mkdir -p "$temp/$1/app"
  printf 'FROM alpine:3.20\nCOPY app /app\n%s\n' "${2:-}" > "$temp/$1/Dockerfile"
  docker build -q -t "$prefix-$1" "$temp/$1" >/dev/null
}
put() { mkdir -p "$(dirname "$temp/$1")"; printf '%s' "$2" > "$temp/$1"; }
expect() { # <tên> <mã thoát> [dòng phải có]
  local rc=0 out
  out="$(bash "$repo/scripts/release/check-image.sh" "$prefix-$1" 2>&1)" || rc=$?
  [ "$rc" = "$2" ] || fail "$1: mã thoát $rc, mong đợi $2"$'\n'"$out"
  [ -z "${3:-}" ] || grep -qF -- "$3" <<< "$out" || fail "$1: thiếu dòng '$3'"$'\n'"$out"
  if grep -qF -- "$fake" <<< "$out"; then fail "$1: in ra giá trị"; fi
}

put clean/app/appsettings.json $'\xef\xbb\xbf{\n  // chú thích\n  "ConnectionStrings": { "Default": "", "Redis": "127.0.0.1:6379,abortConnect=false" },\n  "JwtSettings": { "SecretKey": "", "Issuer": "a" },\n  "TokenEncryption": { "Key": "CHANGE_ME" },\n  "Db": "Host=a;Password=CHANGE_ME", "Url": "https://example.invalid/x",\n}'
put clean/app/App.deps.json "{\"libraries\":{\"Microsoft.IdentityModel.Tokens/8.0\":\"$fake\"}}"
build clean; expect clean 0

put nested/app/config/appsettings.json "{\"Meta\":{\"AppSecret\":\"$fake\"},\"Keys\":[\"$fake\"]}"
build nested
expect nested 1 'VI PHẠM: app/config/appsettings.json > Meta:AppSecret'
expect nested 1 'VI PHẠM: app/config/appsettings.json > Keys:0'

put conn/app/appsettings.json "{\"ConnectionStrings\":{\"Default\":\"Host=db;Password=$fake\",\"Redis\":\"r:6379,password=$fake\",\"Mq\":\"amqp://u:$fake@mq\"}}"
build conn
for name in Default Redis Mq; do expect conn 1 "VI PHẠM: app/appsettings.json > ConnectionStrings:$name"; done

build env "ENV Jwt__SecretKey=$fake"; expect env 1 'VI PHẠM: env > Jwt__SecretKey'

put pem/app/certs/server.pem "$fake"
put pem/app/.env "X=$fake"
build pem
expect pem 1 'VI PHẠM: app/certs/server.pem > file'
expect pem 1 'VI PHẠM: app/.env > file'

put broken/app/appsettings.json '{'
build broken; expect broken 2

rc=0; bash "$repo/scripts/release/check-image.sh" >/dev/null 2>&1 || rc=$?; [ "$rc" = 2 ] || fail "thiếu tham số"
rc=0; bash "$repo/scripts/release/check-image.sh" "$prefix-khong-co" >/dev/null 2>&1 || rc=$?; [ "$rc" = 2 ] || fail "image không tồn tại"

echo 'Kiểm tra image trước khi công bố: kiểm thử đạt.'
