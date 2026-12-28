#!/usr/bin/env bash
# Kiểm thử SQL của manifests/flex-agent-db/configmap.yaml trên PostgreSQL tạm trong Docker (cùng image với cluster). Tự xóa container.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
image="$(sed -nE 's/^ +image: (postgres:[^ ]+).*/\1/p' "$repo/manifests/postgres/deployment.yaml")"
name="flex-agent-db-test-$$"
trap 'docker rm -f "$name" >/dev/null 2>&1 || true' EXIT
fail() { echo "HỎNG: $1" >&2; exit 1; }

sql="$(awk '/^  access\.sql: \|/ {on=1; next} on {sub(/^    /, ""); print}' "$repo/manifests/flex-agent-db/configmap.yaml")"
[ -n "$sql" ] || fail "không đọc được access.sql"

admin_password="$(openssl rand -hex 12)"
docker run -d --name "$name" --memory 256m -e POSTGRES_PASSWORD="$admin_password" "$image" -c log_statement=all >/dev/null
# Kết nối TCP: image chỉ mở TCP sau khi khởi tạo xong, và loopback qua socket không kiểm tra mật khẩu.
host="$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$name")"
as() { # <role> <mật khẩu> [tham số psql...]
  local role="$1" password="$2"; shift 2
  docker exec -i -e PGPASSWORD="$password" -e APP_DB_PASSWORD="${APP_DB_PASSWORD:-}" "$name" psql -X -q -At -v ON_ERROR_STOP=1 -h "$host" -U "$role" "$@"
}
for _ in {1..60}; do as postgres "$admin_password" -d postgres -c 'SELECT 1' </dev/null >/dev/null 2>&1 && break; sleep 0.5; done

as postgres "$admin_password" -d postgres <<'SQL'
CREATE ROLE flex_core_migrator LOGIN PASSWORD 'migrator-test-only';
CREATE DATABASE flex_core OWNER flex_core_migrator;
REVOKE CONNECT, TEMPORARY ON DATABASE flex_core FROM PUBLIC;
SQL
admin() { as postgres "$admin_password" -d flex_core -c "$1" </dev/null; }
migrator() { as flex_core_migrator migrator-test-only -d flex_core -c "$1" </dev/null; }
admin 'GRANT CREATE ON SCHEMA public TO flex_core_migrator'
tables='agents agent_avatars agent_publish_locations conversation message meta_account_connections instagram_page_connections facebook_page_connections'
for table in $tables users databasechangelog databasechangeloglock; do
  migrator "CREATE TABLE $table (id INT, name TEXT)"
done

apply() { APP_DB_PASSWORD="$1" as postgres "$admin_password" -d flex_core <<< "$sql"; }
app() { as flex_agent_app "$1" -d flex_core -c "$2" </dev/null; }
first="p1'\"; \$x\\y-first" second='second-password-22'

apply "$first"
apply "$first" # chạy lại không lỗi
for table in $tables; do
  app "$first" "INSERT INTO $table VALUES (1, 'a'); UPDATE $table SET name = 'b'; SELECT name FROM $table; DELETE FROM $table" \
    | grep -qx b || fail "đọc ghi bảng $table"
done

apply "$second"
if app "$first" 'SELECT 1' >/dev/null 2>&1; then fail "mật khẩu cũ vẫn dùng được"; fi
app "$second" 'SELECT 1' >/dev/null || fail "mật khẩu mới"

for denied in 'SELECT * FROM users' 'SELECT * FROM databasechangelog' 'DELETE FROM databasechangeloglock' 'CREATE TABLE hack (id INT)' \
  'ALTER TABLE agents ADD COLUMN x INT' 'DROP TABLE agents' 'TRUNCATE agents' 'CREATE ROLE hack' 'CREATE TEMP TABLE t (id INT)'; do
  if app "$second" "$denied" >/dev/null 2>&1; then fail "phải từ chối: $denied"; fi
done

# Thiếu một bảng thì cả lượt thất bại và quyền đang có giữ nguyên.
admin 'ALTER TABLE message RENAME TO message_moved'
if apply "$second" >/dev/null 2>&1; then fail "thiếu bảng phải lỗi"; fi
app "$second" 'SELECT * FROM agents' >/dev/null || fail "quyền cũ phải giữ nguyên"

# Mật khẩu không xuất hiện trong log của PostgreSQL dù log_statement=all.
if docker logs "$name" 2>&1 | grep -qF -e 'second-password-22' -e 'y-first'; then fail "mật khẩu lộ trong log"; fi

echo 'Quyền database của Agent: kiểm thử đạt.'
