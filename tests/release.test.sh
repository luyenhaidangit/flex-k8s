#!/usr/bin/env bash
# Kiểm thử scripts/release/*.sh và restart.sh trong thư mục tạm, với Git remote cục bộ và máy chủ HTTP giả. Không cần cluster hay mạng.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
temp="$(mktemp -d)"
server_pid=""
trap '[ -z "$server_pid" ] || kill "$server_pid" 2>/dev/null || true; rm -rf "$temp"' EXIT
fail() { echo "HỎNG: $1" >&2; exit 1; }
field() { sed -n "s/^$1=//p"; }

A=sha-aaaaaaaaaaaa B=sha-bbbbbbbbbbbb C=sha-cccccccccccc
new_root() { mkdir -p "$temp/$1"; cp -r "$repo/manifests" "$temp/$1/"; }
set_image() { RELEASE_ROOT="$temp/work" bash "$repo/scripts/release/set-image.sh" "$@"; }
file() { echo "$temp/work/manifests/$1/deployment.yaml"; }

# --- set-image.sh ---
new_root work
for app in flex-auth-service flex-api-gateway flex-microfrontend flex-agent-service; do
  original="$(cat "$(file $app)")"
  old="$(sed -nE "s|^ +image: luyenhaidangit/$app:([^ ]+).*|\1|p" "$(file $app)")"
  base="$(sed -nE 's|^ +flex\.io/release-seq: "([0-9]+)".*|\1|p' "$(file $app)")"
  out="$(set_image $app $A ci $((base + 7)))"
  [ "$(field result <<< "$out")" = updated ] && [ "$(field old_tag <<< "$out")" = "$old" ] || fail "$app: cập nhật từ ci"
  grep -Eq "^ +image: luyenhaidangit/$app:$A( |$)" "$(file $app)" || fail "$app: image"
  grep -Eq "flex.io/release-seq: \"$((base + 7))\"" "$(file $app)" || fail "$app: release-seq"
  changed="$(diff <(printf '%s\n' "$original") "$(file $app)" | grep -c '^>' || true)"
  [ "$changed" = 2 ] || fail "$app: đổi $changed dòng, mong đợi 2"
done

app=flex-auth-service
seq_now="$(sed -nE 's|^ +flex\.io/release-seq: "([0-9]+)".*|\1|p' "$(file $app)")"
before="$(sha256sum "$(file $app)")"
[ "$(set_image $app $A ci "$seq_now" | field result)" = unchanged ] || fail "chạy lại cùng tag"
[ "$(set_image $app $B ci $((seq_now - 1)) | field result)" = skipped ] || fail "seq cũ phải bỏ qua"
for bad in "flex-khac $A ci 9" "../x $A ci 9" "$app latest ci 9" "$app sha-XYZ ci 9" "$app $A;id ci 9" "$app $A ci" "$app $A ci 0" \
  "$app $A ci abc" "$app $A auto 9" "$app 1.0.4-dev manual" "$app a|b rollback"; do
  read -r -a args <<< "$bad"
  if set_image "${args[@]}" >/dev/null 2>&1; then fail "phải từ chối: $bad"; fi
done
[ "$(sha256sum "$(file $app)")" = "$before" ] || fail "tham số sai hoặc bỏ qua không được sửa file"

# Quay lại có chủ đích: nhận tag cũ, giữ release-seq; ci mới hơn sau đó vẫn triển khai được.
[ "$(set_image $app $C manual | field result)" = updated ] || fail "manual"
grep -q "release-seq: \"$seq_now\"" "$(file $app)" || fail "manual phải giữ release-seq"
[ "$(set_image $app $B ci $((seq_now + 1)) | field result)" = updated ] || fail "ci sau manual"
[ "$(set_image $app 1.0.4-dev rollback | field result)" = updated ] || fail "rollback về tag kiểu cũ"
grep -q "release-seq: \"$((seq_now + 1))\"" "$(file $app)" || fail "rollback phải giữ release-seq"

# Manifest mất annotation thì dừng, không sửa nửa vời.
sed -i '/release-seq/d' "$(file $app)"
if set_image $app $A ci 99 >/dev/null 2>&1; then fail "thiếu annotation phải lỗi"; fi

# --- push-image.sh: push bị xung đột thì lấy bản mới rồi thử lại ---
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
new_root seed
git init -q --bare -b main "$temp/remote.git"
git -C "$temp/seed" init -q -b main
git -C "$temp/seed" add -A
git -C "$temp/seed" commit -q -m seed
git -C "$temp/seed" remote add origin "$temp/remote.git"
git -C "$temp/seed" push -q origin main
git clone -q "$temp/remote.git" "$temp/clone"
# Hook của remote từ chối đúng lần push đầu, giống khi ứng dụng khác vừa push trước.
cat > "$temp/remote.git/hooks/pre-receive" <<HOOK
#!/bin/sh
[ -e "$temp/rejected" ] && exit 0
touch "$temp/rejected"; exit 1
HOOK
chmod +x "$temp/remote.git/hooks/pre-receive"
out="$(RELEASE_ROOT="$temp/clone" RELEASE_ACTOR=tester bash "$repo/scripts/release/push-image.sh" flex-api-gateway $A ci 50 2>/dev/null)"
[ "$(field result <<< "$out")" = updated ] && [ -e "$temp/rejected" ] || fail "push thử lại"
message="$(git -C "$temp/remote.git" log -1 --format=%B main)"
for text in "deploy(flex-api-gateway): $A" "Tag cũ: " "Nguồn: ci (lượt 50)" "Người kích hoạt: tester"; do
  [[ "$message" == *"$text"* ]] || fail "commit thiếu: $text"
done
[ "$(git -C "$temp/remote.git" rev-list --count main)" = 2 ] || fail "chỉ được thêm một commit"
out="$(RELEASE_ROOT="$temp/clone" bash "$repo/scripts/release/push-image.sh" flex-api-gateway $A ci 50)"
[ "$(field result <<< "$out")" = unchanged ] && [ "$(git -C "$temp/remote.git" rev-list --count main)" = 2 ] || fail "chạy lại không được thêm commit"

# --- verify.sh ---
cat > "$temp/server.js" <<'JS'
const fs = require('fs');
const [dir] = process.argv.slice(2);
const read = (name) => { try { return fs.readFileSync(`${dir}/${name}`, 'utf8'); } catch { return ''; } };
const server = require('http').createServer((req, res) => {
  if (req.url === '/api/auth/login' && req.method === 'POST') {
    let text = '';
    req.on('data', (chunk) => { text += chunk; });
    req.on('end', () => {
      // Tài khoản release-check: đúng mật khẩu mới được token. Tài khoản khác: theo file "login".
      const request = JSON.parse(text);
      let [status, body] = read('login').split('|');
      if (request.userName === 'release-check') {
        const accepted = request.password === read('password');
        [status, body] = accepted ? ['200', '{"data":{"accessToken":"test-token"}}'] : ['400', '{"errorCode":"INVALID_CREDENTIALS"}'];
      }
      res.writeHead(Number(status)); res.end(body);
    });
    return;
  }
  if (req.url === '/api/v1/agents') {
    const accepted = req.headers.authorization === 'Bearer test-token';
    res.writeHead(accepted ? Number(read('agents')) : 401); return res.end();
  }
  const mode = read('version');
  if (!mode) { res.writeHead(200); return res.end('<!doctype html><title>Flex</title>'); }
  // "xen kẽ": hai Pod cùng phục vụ, phiên bản không ổn định.
  const list = mode.split(','); const n = (server.count = (server.count || 0) + 1);
  res.writeHead(200); res.end(JSON.stringify({ version: list[n % list.length] }));
});
server.listen(0, '127.0.0.1', () => fs.writeFileSync(`${dir}/port`, String(server.address().port)));
JS
node "$temp/server.js" "$temp" & server_pid=$!
for _ in {1..50}; do [ -s "$temp/port" ] && break; sleep 0.1; done
BASE_URL="http://127.0.0.1:$(cat "$temp/port")"
export BASE_URL VERIFY_TIMEOUT=2 VERIFY_INTERVAL=0.1
verify() { local rc=0; bash "$repo/scripts/release/verify.sh" "$@" >/dev/null 2>&1 || rc=$?; echo "$rc"; }
state() { printf '%s' "$1" > "$temp/version"; printf '%s' "$2" > "$temp/login"; }
OK='400|{"errorCode":"INVALID_CREDENTIALS"}'
for app in flex-auth-service flex-api-gateway flex-microfrontend; do
  state $A "$OK"; [ "$(VERIFY_TIMEOUT=60 verify $app $A)" = 0 ] || fail "$app: phải đạt"
done
state $B "$OK"; [ "$(verify flex-auth-service $A)" = 10 ] || fail "sai phiên bản"
state "$A,$B" "$OK"; [ "$(verify flex-auth-service $A)" = 10 ] || fail "phiên bản chưa ổn định"
state $A '502|'; [ "$(VERIFY_TIMEOUT=8 verify flex-auth-service $A)" = 11 ] || fail "đăng nhập trả 5xx"
state $A '400|{"errorCode":"KHAC"}'; [ "$(VERIFY_TIMEOUT=8 verify flex-auth-service $A)" = 11 ] || fail "mã lỗi khác"
state '' "$OK"; [ "$(verify flex-microfrontend $A)" = 10 ] || fail "trang index không phải phiên bản"
[ -z "$(bash "$repo/scripts/release/verify.sh" --current flex-microfrontend)" ] || fail "chưa có bản tốt thì in rỗng"
state $B "$OK"; [ "$(bash "$repo/scripts/release/verify.sh" --current flex-microfrontend)" = $B ] || fail "in phiên bản đang chạy"
[ "$(verify flex-khac $A)" = 2 ] || fail "app lạ"
# Đúng phiên bản mà đăng nhập hỏng liên tục thì thoát sớm, không đợi hết giờ.
state $A '502|'; SECONDS=0
[ "$(VERIFY_TIMEOUT=60 verify flex-auth-service $A)" = 11 ] && [ "$SECONDS" -lt 30 ] || fail "đăng nhập hỏng phải thoát sớm"
# Endpoint chập chờn một lần thì --current thử lại, không báo nhầm là chưa có bản tốt.
state ",$B" "$OK"
for _ in 1 2; do [ "$(bash "$repo/scripts/release/verify.sh" --current flex-microfrontend)" = $B ] || fail "--current phải thử lại"; done

# --- flex-agent-service: xác nhận bằng phiên đăng nhập của release-check ---
# Mật khẩu có ký tự đặc biệt để chắc chắn được đưa vào JSON đúng cách.
agent_password='Test "only" \\ password'
printf '%s' "$agent_password" > "$temp/password"
export RELEASE_CHECK_PASSWORD="$agent_password"
agents() { printf '%s' "$1" > "$temp/agents"; }
state $A "$OK"; agents 200
[ "$(VERIFY_TIMEOUT=60 verify flex-agent-service $A)" = 0 ] || fail "agent: phải đạt"
for status in 401 500; do
  agents $status; [ "$(VERIFY_TIMEOUT=8 verify flex-agent-service $A)" = 11 ] || fail "agent: danh sách trả $status"
done
agents 200
[ "$(RELEASE_CHECK_PASSWORD=sai VERIFY_TIMEOUT=8 verify flex-agent-service $A)" = 11 ] || fail "agent: đăng nhập kiểm tra bị từ chối"
[ "$(RELEASE_CHECK_PASSWORD= verify flex-agent-service $A)" = 2 ] || fail "agent: thiếu RELEASE_CHECK_PASSWORD"
for status in 200 500; do
  agents $status
  out="$(VERIFY_TIMEOUT=8 bash "$repo/scripts/release/verify.sh" flex-agent-service $A 2>&1 || true)"
  [[ "$out" != *test-token* && "$out" != *password* ]] || fail "agent: đầu ra chứa token hoặc mật khẩu"
done
agents 200
state '' "$OK"; [ -z "$(bash "$repo/scripts/release/verify.sh" --current flex-agent-service)" ] || fail "agent: chưa có bản tốt thì in rỗng"
state $B "$OK"
agent_declared() { git -C "$temp/remote.git" show main:manifests/flex-agent-service/deployment.yaml | sed -nE 's|^ +image: luyenhaidangit/flex-agent-service:([^ ]+).*|\1|p'; }
out="$(VERIFY_TIMEOUT=60 RELEASE_ROOT="$temp/clone" bash "$repo/scripts/release/rollback.sh" flex-agent-service $A $C $B 2>/dev/null | field outcome)"
[[ "$out" == "Đã quay về bản cũ"* ]] && [ "$(agent_declared)" = $B ] || fail "agent: phải quay về bản cũ"

# --- rollback.sh: về bản đang chạy trước khi triển khai, không phải tag ghi trong Git nếu hai bên lệch nhau ---
rollback() { RELEASE_ROOT="$temp/clone" bash "$repo/scripts/release/rollback.sh" "$@" 2>/dev/null | field outcome; }
declared() { git -C "$temp/remote.git" show main:manifests/flex-api-gateway/deployment.yaml | sed -nE 's|^ +image: luyenhaidangit/flex-api-gateway:([^ ]+).*|\1|p'; }
state $B "$OK"
[[ "$(VERIFY_TIMEOUT=60 rollback flex-api-gateway $A $C $B)" == "Đã quay về bản cũ"* ]] && [ "$(declared)" = $B ] || fail "phải về bản đang chạy"
[[ "$(rollback flex-api-gateway $B $C "")" == *"chưa có bản tốt"* ]] && [ "$(declared)" = $C ] || fail "chưa có bản tốt thì trả tag trong Git"
[[ "$(rollback flex-api-gateway $C $A $B)" == *$B* ]] && [ "$(declared)" = $B ] || fail "về bản đang chạy lần hai"
[[ "$(rollback flex-api-gateway $B $A $B)" == *"CHƯA xác nhận"* ]] && [ "$(declared)" = $A ] || fail "bản đang chạy chính là bản lỗi thì dùng tag trong Git"
commits="$(git -C "$temp/remote.git" rev-list --count main)"
[[ "$(rollback flex-api-gateway $A $A $A)" == *"Không có bản khác"* ]] && [ "$(git -C "$temp/remote.git" rev-list --count main)" = "$commits" ] || fail "không có bản khác thì không ghi Git"
BASE_URL=http://127.0.0.1:1 VERIFY_TIMEOUT=1; export BASE_URL VERIFY_TIMEOUT
[ "$(verify flex-api-gateway $A)" = 10 ] || fail "không kết nối được"

# --- restart.sh: không áp các thư mục do flex-apps quản lý ---
mkdir "$temp/bin"
printf '#!/bin/sh\n[ "$1" != apply ] || echo "$3" >> "%s/applied"\n' "$temp" > "$temp/bin/kubectl"
chmod +x "$temp/bin/kubectl"
restart() { PATH="$temp/bin:$PATH" bash "$repo/restart.sh" "$@" >/dev/null 2>&1; }
restart || fail "restart.sh không tham số"
[ "$(cut -d/ -f2 "$temp/applied" | sort -u | tr '\n' ' ')" = "jenkins-secret-sync nginx openbao-reader postgres " ] || fail "restart.sh chỉ được áp hạ tầng"
: > "$temp/applied"
for app in flex-agent-service flex-agent-db flex-auth-service flex-auth-db flex-api-gateway flex-microfrontend flex-secret-store flex-auth-service/ ./flex-auth-service; do
  if restart $app; then fail "restart.sh phải từ chối $app"; fi
done
[ ! -s "$temp/applied" ] || fail "từ chối thì không được áp gì"
restart nginx && [ -s "$temp/applied" ] || fail "restart.sh nginx"

echo 'Phát hành (set-image, push-image, verify, rollback, restart): kiểm thử đạt.'
