#!/usr/bin/env bash
# Tạo (hoặc đồng bộ) tài khoản quản trị, database và tài khoản sở hữu cho từng service trên PostgreSQL trong cluster.
# Chạy sau khi deployment/postgres đã Ready. Chạy lại nhiều lần an toàn: chỉ tạo cái chưa có, không xóa gì.
# Cách dùng:
#   bash scripts/postgres-bootstrap.sh
#   PG_SECRET=<tên-secret> bash scripts/postgres-bootstrap.sh   # chỉ để thử; mặc định postgres-secret
# - Mật khẩu đọc từ Secret (key POSTGRES_PASSWORD, HNX_DB_PASSWORD, AUTH_DB_PASSWORD, AGENT_DB_PASSWORD, FLEX_IDENTITY_DB_PASSWORD), tạo bằng set-secret.sh.
# - Thiếu hoặc rỗng key nào thì dừng trước khi đổi bất cứ thứ gì; không có mật khẩu mặc định.
# - Mật khẩu đi qua stdin vào biến môi trường trong container, không nằm trong tham số lệnh và không được in ra.
# - Mỗi bước in một dòng nhật ký: <thời điểm UTC> <bước> <kết quả> (không chứa mật khẩu).
# - ALTER ROLE ... PASSWORD đồng bộ mật khẩu role theo Secret ở mỗi lần chạy (chủ đích: Secret là nguồn đúng).

set -euo pipefail

PG_SECRET="${PG_SECRET:-postgres-secret}"
PG_APP_LABEL="app=postgres"

# Database | role sở hữu | key mật khẩu trong Secret (xem specs/000044-postgres-database-deployment/contracts/connection-contract.md)
DATABASES=(
  "flex_exchange_hnx hnx HNX_DB_PASSWORD"
  "aspnetidentity aspnetidentity AUTH_DB_PASSWORD"
  "agentdb agentdb AGENT_DB_PASSWORD"
  "flex_identity flex_identity FLEX_IDENTITY_DB_PASSWORD"
)
ADMIN_KEY="POSTGRES_PASSWORD"
CORE_ONLY=false
case "${1:-}" in
  "") ;;
  --flex-core)
    CORE_ONLY=true
    DATABASES=("flex_core flex_core_migrator FLEX_CORE_DB_PASSWORD")
    ;;
  *) echo "Cách dùng: bash scripts/postgres-bootstrap.sh [--flex-core]" >&2; exit 1 ;;
esac
NAME_PATTERN='^[a-z_][a-z0-9_]*$' # tên database/role hợp lệ (chữ thường, số, gạch dưới)

log() { printf '%s %s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2"; }
fail() { log "$1" "LỖI: $2" >&2; exit 1; }

# Giá trị một key trong Secret (rỗng nếu thiếu); chỉ dùng để kiểm tra và đưa vào stdin, không in.
secret_value() {
  kubectl get secret "$PG_SECRET" -o "jsonpath={.data.$1}" 2>/dev/null | base64 -d 2>/dev/null || true
}

command -v kubectl >/dev/null 2>&1 || fail "kiểm-tra" "thiếu 'kubectl'."
command -v base64 >/dev/null 2>&1 || fail "kiểm-tra" "thiếu 'base64'."
kubectl --request-timeout=5s get nodes >/dev/null 2>&1 || fail "kiểm-tra" "không kết nối được cluster."

log "bắt-đầu" "operator=$(whoami) context=$(kubectl config current-context 2>/dev/null || echo unknown) secret=$PG_SECRET"

# Kiểm tra đủ mọi key trước khi đổi bất cứ thứ gì.
kubectl get secret "$PG_SECRET" >/dev/null 2>&1 || fail "kiểm-tra-secret" "không có Secret '$PG_SECRET' (tạo bằng set-secret.sh)."
missing=()
for key in "$ADMIN_KEY" $(printf '%s\n' "${DATABASES[@]}" | awk '{print $3}'); do
  [ -n "$(secret_value "$key")" ] || missing+=("$key")
done
[ "${#missing[@]}" -eq 0 ] || fail "kiểm-tra-secret" "thiếu hoặc rỗng key trong Secret '$PG_SECRET': ${missing[*]}. Chưa thay đổi gì."
log "kiểm-tra-secret" "đủ key"

for entry in "${DATABASES[@]}"; do
  read -r db user _ <<<"$entry"
  [[ "$db" =~ $NAME_PATTERN && "$user" =~ $NAME_PATTERN ]] || fail "kiểm-tra-tên" "tên không hợp lệ: database='$db' role='$user'."
done

POD="$(kubectl get pod -l "$PG_APP_LABEL" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
[ -n "$POD" ] || fail "tìm-pod" "không có pod nào có label '$PG_APP_LABEL'. Chạy 'bash restart.sh postgres' trước."
kubectl wait --for=condition=Ready "pod/$POD" --timeout=60s >/dev/null 2>&1 || fail "chờ-pod" "pod '$POD' chưa Ready."
log "pod-sẵn-sàng" "$POD"

# Chạy SQL (stdin) với mật khẩu ở dòng đầu stdin -> biến PW trong container -> \getenv. Tham số: tên database, tên role, key mật khẩu.
run_sql() {
  local db="$1" user="$2" key="$3" sql="$4"
  { printf '%s\n' "$(secret_value "$key")"; printf '%s\n' "$sql"; } \
    | kubectl exec -i "$POD" -c postgres -- sh -c \
      'IFS= read -r PW; export PW; exec psql -U postgres -d postgres -X -q -v ON_ERROR_STOP=1 -v dbname="$0" -v dbuser="$1" -f -' \
      "$db" "$user"
}

# Đồng bộ mật khẩu tài khoản quản trị theo Secret (POSTGRES_PASSWORD chỉ có tác dụng ở lần khởi tạo đầu của image).
if [ "$CORE_ONLY" = false ]; then
run_sql "postgres" "postgres" "$ADMIN_KEY" "$(cat <<'SQL'
\getenv pw PW
SELECT format('ALTER ROLE %I PASSWORD %L', :'dbuser', :'pw') \gexec
SQL
)"
log "role:postgres" "đồng bộ mật khẩu quản trị"
fi

for entry in "${DATABASES[@]}"; do
  read -r db user key <<<"$entry"
  if [ "$CORE_ONLY" = true ]; then
    run_sql "$db" "$user" "$key" "$(cat <<'SQL'
\getenv pw PW
SELECT pg_advisory_lock(946201, 1);
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'dbuser', :'pw')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'dbuser') \gexec
SELECT NOT EXISTS (
  SELECT FROM pg_roles
  WHERE rolname = :'dbuser' AND (NOT rolcanlogin OR rolsuper OR rolcreaterole OR rolcreatedb OR rolreplication OR rolbypassrls)
) AND NOT EXISTS (
  SELECT FROM pg_auth_members m JOIN pg_roles r ON r.oid = m.member WHERE r.rolname = :'dbuser'
) AND NOT EXISTS (
  SELECT FROM pg_database d JOIN pg_roles r ON r.oid = d.datdba
  WHERE d.datname = :'dbname' AND r.rolname <> :'dbuser'
) AS compatible \gset
\if :compatible
\else
\echo Database hoặc role có quyền sở hữu không khớp với bootstrap flex_core.
SELECT 1/0;
\endif
SELECT format('CREATE DATABASE %I OWNER %I', :'dbname', :'dbuser')
WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'dbname') \gexec
SELECT format('REVOKE CONNECT, TEMPORARY ON DATABASE %I FROM PUBLIC', :'dbname') \gexec
SQL
)"
    log "database:$db" "đã xác minh owner và quyền kết nối"
    continue
  fi
  run_sql "$db" "$user" "$key" "$(cat <<'SQL'
\getenv pw PW
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'dbuser', :'pw')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'dbuser') \gexec
SELECT format('ALTER ROLE %I LOGIN PASSWORD %L', :'dbuser', :'pw') \gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'dbname', :'dbuser')
WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'dbname') \gexec
SELECT format('ALTER DATABASE %I OWNER TO %I', :'dbname', :'dbuser') \gexec
SELECT format('REVOKE CONNECT ON DATABASE %I FROM PUBLIC', :'dbname') \gexec
SELECT format('GRANT CONNECT ON DATABASE %I TO %I', :'dbname', :'dbuser') \gexec
SQL
)"
  log "role:$user" "đảm bảo tồn tại và đồng bộ mật khẩu"
  log "database:$db" "đảm bảo tồn tại, owner=$user, chỉ $user được CONNECT"
done

log "hoàn-tất" "${#DATABASES[@]} database"
