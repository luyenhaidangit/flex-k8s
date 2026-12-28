#!/usr/bin/env bash
# Kiểm tra image trước khi công bố: cấu hình và biến môi trường không được chứa giá trị nhạy cảm, /app không chứa file khóa.
# Chỉ in đường dẫn file và tên khóa, không in giá trị. Không chạy container.
# Cách dùng: bash scripts/release/check-image.sh <image>
# Mã thoát: 0 không có vi phạm; 1 có vi phạm; 2 sai tham số hoặc không đọc được image.
set -uo pipefail

die() { echo "LỖI: $1" >&2; exit 2; }
[ $# -eq 1 ] && [ -n "$1" ] || die "cách dùng: check-image.sh <image>"
temp="$(mktemp -d)" || die "không tạo được thư mục tạm"
container=""
trap '[ -z "$container" ] || docker rm -f "$container" >/dev/null 2>&1; rm -rf "$temp"' EXIT

env_json="$(docker image inspect --format '{{json .Config.Env}}' "$1" 2>/dev/null)" || die "không đọc được image $1"
container="$(docker create "$1" 2>/dev/null)" || die "không tạo được container từ $1"
# MSYS_NO_PATHCONV: Git Bash trên Windows không được đổi đường dẫn trong container.
MSYS_NO_PATHCONV=1 docker cp "$container:/app" - 2>/dev/null | tar -x -C "$temp" || die "không đọc được /app của $1"

printf '%s' "$env_json" > "$temp/env.json"
node - "$temp" <<'JS'
const fs = require('fs');
const path = require('path');
const root = process.argv[2];
const sensitive = /password|secret|token|key/i;
const embedded = /(?:password|pwd)\s*=\s*("[^"]*"|'[^']*'|[^;,]*)|\/\/[^/\s:@]+:([^/\s@]+)@/gi;
const allowed = (value) => value === '' || value === 'CHANGE_ME';
const hasPassword = (value) => [...value.matchAll(embedded)]
  .some((match) => !allowed((match[1] ?? match[2]).replace(/^["']|["']$/g, '')));
const violations = [];
const check = (file, keys, value) => {
  if (value === null || typeof value !== 'object') {
    const name = [...keys].reverse().find((key) => !/^\d+$/.test(key)) ?? '';
    if (typeof value === 'string' && ((sensitive.test(name) && !allowed(value)) || hasPassword(value))) {
      violations.push(`${file} > ${keys.join(':')}`);
    }
    return;
  }
  for (const [key, child] of Object.entries(value)) check(file, [...keys, key], child);
};
// .NET đọc được JSON có chú thích và dấu phẩy thừa.
const parse = (text) => JSON.parse(text.replace(/^\uFEFF/, '')
  .replace(/("(?:\\.|[^"\\])*")|\/\/[^\n]*|\/\*[\s\S]*?\*\//g, (_, string) => string ?? '')
  .replace(/("(?:\\.|[^"\\])*")|,(?=\s*[}\]])/g, (_, string) => string ?? ''));
const walk = (directory) => {
  for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
    const full = path.join(directory, entry.name);
    const file = path.relative(root, full).split(path.sep).join('/');
    if (entry.isDirectory()) { walk(full); continue; }
    if (/^\.env(\.|$)|\.(pem|key|pfx)$/i.test(entry.name)) violations.push(`${file} > file`);
    // deps.json và runtimeconfig.json là mô tả gói do .NET sinh, khóa trong đó là tên thư viện.
    else if (/\.json$/i.test(entry.name) && !/\.(deps|runtimeconfig)\.json$|staticwebassets/i.test(entry.name)) {
      let document;
      try { document = parse(fs.readFileSync(full, 'utf8')); } catch {
        console.error(`LỖI: không đọc được JSON ${file}`);
        process.exit(2);
      }
      check(file, [], document);
    }
  }
};
walk(path.join(root, 'app'));
for (const line of JSON.parse(fs.readFileSync(path.join(root, 'env.json'), 'utf8')) ?? []) {
  const at = line.indexOf('=');
  check('env', [line.slice(0, at)], line.slice(at + 1));
}
for (const violation of violations) console.log(`VI PHẠM: ${violation}`);
process.exit(violations.length ? 1 : 0);
JS
rc=$?
[ "$rc" -le 1 ] || exit 2
[ "$rc" = 1 ] || echo "Đạt: $1 không chứa giá trị nhạy cảm."
exit "$rc"
