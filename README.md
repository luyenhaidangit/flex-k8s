# flex-k8s

Cấu hình môi trường Kubernetes cho Flex platform. Repo này chứa manifest YAML thuần (không dùng Kustomize/Helm) và script vận hành; ngoại lệ duy nhất là `argocd/install/` dùng Kustomize để cài Argo CD bản đã pin version. Mã nguồn service nằm ở các repo riêng.

> Trạng thái: đã viết manifest cho bộ dịch vụ nền tảng (`nginx`, `flex-api-gateway`, `flex-auth-service`, `flex-microfrontend`) và PostgreSQL; nginx chuyển `/` tới giao diện web, `/api/` tới gateway. Chưa apply lên cluster nào (xem mục "Triển khai bộ dịch vụ nền tảng").

## Cài công cụ (Ubuntu/WSL2)

```bash
bash scripts/server/bootstrap.sh            # kiểm tra và cài phần còn thiếu (systemd, user, Docker)
bash scripts/server/bootstrap.sh --check    # chỉ kiểm tra, không thay đổi
```

Cấu hình mạng WSL2 trên Windows (`networkingMode=mirrored`, `dnsTunneling=true`) do `flex-workstation` quản lý: template ở `scripts/windows/.wslconfig`, áp dụng bởi `scripts\bootstrap.ps1`, kiểm tra bằng `scripts\windows\SYNC_WINDOWS.cmd -Check` (đều ở root workstation). Sau khi áp dụng cần `wsl --shutdown` để có hiệu lực. Các lệnh cài công cụ bên dưới chạy trong WSL.

Cluster là k3s 1 node, cài bằng `flex-environment/setup/04-init-k3s.sh` (kèm `kubectl`), không nằm trong repo này.

## Xem nhanh thông tin cluster

```bash
bash scripts/cluster-info.sh                # cluster, node, namespace, deployment/pod/service của namespace hiện tại
bash scripts/cluster-info.sh -A             # workload ở mọi namespace (hoặc truyền tên namespace)
```

Chỉ đọc, không thay đổi cluster.

## Cài Argo CD

Argo CD cài vào namespace `argocd` của cluster k3s 1 node, khai báo hoàn toàn bằng file (không tạo namespace hay sửa cấu hình bằng tay):

```text
argocd/install/          # Kustomize: namespace + install.yaml chính thức v3.5.7 + patch của Flex
argocd/install-argocd.sh # script cài: apply install + chờ sẵn sàng + apply Application
argocd/application.yaml  # Application 'flex' (đồng bộ manifests/, sync thủ công)
```

```bash
kubectl kustomize argocd/install | head        # chỉ render, không đụng cluster (cần mạng để tải install.yaml)
bash argocd/install-argocd.sh                  # apply install + chờ sẵn sàng + apply Application
```

Patch của Flex: bản non-HA; UI chạy HTTP thuần dưới path `/argocd` (`server.insecure`, `server.rootpath`, `server.basehref`); Service `argocd-server` giữ ClusterIP; tắt dex, notifications và applicationset (`replicas: 0`) cho nhẹ node.

Truy cập: `https://flex.luyenhaidangit.pro/argocd`. Đường đi: Nginx Docker (flex-environment, đã chuyển mọi path vào NodePort `30080`, không cần sửa) → Nginx trong k8s (`manifests/nginx/configmap.yaml`, `location /argocd`) → Service `argocd-server.argocd`. **Chỉ host `flex.luyenhaidangit.pro` được vào `/argocd`; `api.luyenhaidangit.pro` cũng đi vào cùng NodePort nhưng nginx k8s trả 404 theo `Host` (map `$argocd_allowed`).** **Thứ tự:** cài Argo CD trước (`install-argocd.sh`), rồi mới `bash restart.sh nginx` để áp route; nginx k8s phân giải tên Service lúc khởi động, thiếu `argocd-server` thì pod nginx mới CrashLoop (rolling update giữ pod cũ phục vụ). Chưa qua Nginx thì dùng `kubectl -n argocd port-forward svc/argocd-server 8080:80` rồi mở `http://localhost:8080/argocd`.

Sau khi cài, một lần: lấy mật khẩu admin ban đầu (`kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d`), đăng nhập, đổi mật khẩu rồi xóa secret khởi tạo. Mật khẩu không nằm trong Git. CLI qua Nginx cần `argocd login flex.luyenhaidangit.pro --grpc-web --grpc-web-root-path /argocd`.

Lưu ý:

- Chính sách truy cập UI (hiện tại, mục đích học): cho phép mọi IP vào `/argocd`, chỉ có đăng nhập admin bảo vệ (Argo CD không có MFA sẵn). Rủi ro còn lại: Argo CD có quyền triển khai lên cluster.
- Kế hoạch: sau này chỉ cấp truy cập `/argocd` cho các IP được phép (allowlist theo IP) ở Nginx Docker của `flex-environment`. Chưa thực hiện, chưa có cấu hình nào cho việc này.
- Không mở thêm NodePort mới; NodePort `30080` hiện có vẫn cần firewall không cho Internet vào.
- Application `flex` sync thủ công: `restart.sh` và Argo CD cùng ghi vào cluster nên chưa bật `automated`/`selfHeal` cho tới khi chốt cách xử lý (ConfigMap đổi không tự restart pod, annotation `restartedAt` của `rollout restart`).
- Nâng version: đổi tag `v3.5.7` trong `argocd/install/kustomization.yaml`, đọc release notes, kiểm tra lại thứ tự `ports[0]` của `argocd-server` rồi chạy lại script.

## Cập nhật nhanh sau khi sửa manifest

Sửa file trong `manifests/` (ví dụ đổi tag image từ Jenkins `1.0.<BUILD_NUMBER>-dev`, đổi ConfigMap), rồi chạy:

```bash
bash restart.sh                      # apply mọi manifests/<app>/*.yaml
bash restart.sh nginx                # chỉ manifests/nginx/
bash restart.sh flex-api-gateway     # chỉ manifests/flex-api-gateway/
```

Deployment đổi thì k8s tự rolling update; ConfigMap đổi thì script `rollout restart` đúng deployment cùng label `app` rồi chờ `rollout status`. Yêu cầu tên Deployment trùng label `app` của ConfigMap. Rollout lỗi thì script in log, rollback bằng `kubectl rollout undo deployment/<tên>`.

## Tạo Secret cho gateway

`flex-api-gateway` đọc `JwtSettings__SecretKey` từ Secret `flex-api-gateway-secret` (nạp qua `secretRef`). Secret không nằm trong repo; tạo trên cluster **trước** khi apply manifest, nếu không Pod kẹt `CreateContainerConfigError`.

```bash
bash set-secret.sh flex-api-gateway-secret JwtSettings__SecretKey   # hỏi giá trị (không hiện ký tự)
bash restart.sh flex-api-gateway                                    # lần đầu: apply Deployment dùng secretRef
```

`set-secret.sh [-n <namespace>] <secret-name> KEY [KEY...]` dùng cho cả thêm mới lẫn cập nhật:

- Giá trị lấy từ biến môi trường cùng tên KEY, không có thì hỏi trên terminal. Giá trị đi qua stdin, không nằm trong tham số lệnh.
- Secret chưa có thì tạo; đã có thì `kubectl patch --type merge` chỉ đổi các KEY được truyền, các key khác giữ nguyên.
- Dữ liệu Secret đổi thì `rollout restart` deployment tên bỏ hậu tố `-secret` (`flex-api-gateway-secret` -> `flex-api-gateway`) và chờ `rollout status`; không đổi thì không restart. Rollout lỗi thì in log, rollback bằng `kubectl rollout undo deployment/<tên>`.
- Từ chối giá trị rỗng, còn là `REPLACE_ME*`, chứa xuống dòng, hoặc `JwtSettings__SecretKey` ngắn hơn 32 ký tự. Cần kubectl hỗ trợ `patch --patch-file` (khoảng 1.22 trở lên).
- Chạy không có terminal (CI): đặt biến môi trường trước, ví dụ `JwtSettings__SecretKey="$KEY" bash set-secret.sh flex-api-gateway-secret JwtSettings__SecretKey`.

Lưu ý:

- Khóa phải trùng khóa `flex-auth-service` dùng để ký token, nếu không gateway từ chối mọi token.
- Kiểm tra tên key (không in giá trị): `kubectl get secret flex-api-gateway-secret -o jsonpath='{.data}' | jq 'keys'`.
- Không lưu hoặc dán output `kubectl get secret -o yaml`: base64 không phải mã hóa.

## Giới hạn truy cập gateway

`manifests/flex-api-gateway/networkpolicy.yaml` có NetworkPolicy `flex-api-gateway-allow-nginx`: chỉ pod `app=nginx` trong namespace `default` được vào cổng 8080 của gateway. `kubectl port-forward` và probe vẫn dùng được. NetworkPolicy không lọc được traffic vào NodePort `30080` từ bên ngoài (nguồn bị SNAT thành IP node), phần đó vẫn do firewall host đảm nhiệm.

## Chạy thử nginx của Flex

```bash
kubectl apply -f manifests/nginx/
kubectl get pods,svc -l app=nginx
curl -i http://localhost:30080/             # NodePort trên host; nginx Docker (flex-environment) proxy tới đây
```

Rollback: `kubectl rollout undo deployment/nginx`. Dọn dẹp: `kubectl delete -f manifests/nginx/`.

## PostgreSQL

`manifests/postgres/` dựng **một** PostgreSQL 16 (1 pod, không replica) cho nhiều database; chỉ có database trống, không áp schema hay dữ liệu cũ, không sao lưu (mất PVC `postgres-data` là mất dữ liệu). Đã viết manifest, **chưa triển khai** lên cluster nào.

Thứ tự lần đầu (mật khẩu nguồn ở OpenBao secret `postgres`, thêm khóa theo `flex-environment/mounts/openbao/secrets.list`):

```bash
# Tạo Secret trước, nếu không Pod kẹt CreateContainerConfigError: chạy job Jenkins infra/k8s-secret-sync (mục "Đồng bộ Secret postgres từ OpenBao" bên dưới).
# Thủ công thay thế: bash set-secret.sh postgres-secret POSTGRES_PASSWORD HNX_DB_PASSWORD AUTH_DB_PASSWORD AGENT_DB_PASSWORD FLEX_IDENTITY_DB_PASSWORD
bash restart.sh postgres                                                                                   # apply PVC, Service, NetworkPolicy, Deployment và chờ Ready
bash scripts/postgres-bootstrap.sh                                                                         # tạo database/role, chạy lại an toàn
```

| Database | Role sở hữu | Khóa Secret chứa mật khẩu |
| --- | --- | --- |
| `flex_exchange_hnx` | `hnx` | `HNX_DB_PASSWORD` |
| `aspnetidentity` | `aspnetidentity` | `AUTH_DB_PASSWORD` |
| `agentdb` | `agentdb` | `AGENT_DB_PASSWORD` |
| `flex_identity` | `flex_identity` | `FLEX_IDENTITY_DB_PASSWORD` |
| `flex_core` | `flex_core_migrator` | `FLEX_CORE_DB_PASSWORD` |

Để cấp phát riêng `flex_core`, đặt khóa `flex_core_db_password` ở OpenBao `flex/postgres`. Chạy `common/k8s-secret-sync` với `INCLUDE_FLEX_CORE` và `APPLY`, sau đó chạy `bash scripts/postgres-bootstrap.sh --flex-core` trên context đã xác nhận. Chế độ này giữ nguyên mật khẩu của role đã tồn tại. Việc thay mật khẩu sau này cần cập nhật cả role và nguồn OpenBao.

Tài khoản quản trị `postgres` dùng khóa `POSTGRES_PASSWORD`. Ánh xạ khóa OpenBao (secret `postgres`) sang khóa Secret K8s: `admin_password` → `POSTGRES_PASSWORD`, `hnx_db_password` → `HNX_DB_PASSWORD`, `aspnetidentity_db_password` → `AUTH_DB_PASSWORD`, `agentdb_password` → `AGENT_DB_PASSWORD`, `flex_identity_db_password` → `FLEX_IDENTITY_DB_PASSWORD`.

- Kết nối trong cluster: `postgres:5432`. Chỉ pod gắn nhãn `postgres-access: "true"` được vào (NetworkPolicy `postgres-allow-clients`). Từ máy dev (DataGrip, app chạy local): endpoint cố định `<IP-server>:30432` qua Service `postgres-nodeport` (NodePort). NetworkPolicy không lọc được NodePort từ ngoài, nên firewall host phải chỉ cho IP/VPN được phép vào cổng `30432` (kiểm tra từ máy khác: `nc -zv -w 5 <IP-server> 30432` phải `timed out` với IP không được phép). Image postgres chưa bật TLS: không để cổng này đi qua Internet, dùng VPN hoặc SSH tunnel cho tới khi có TLS. Debug đột xuất vẫn dùng được `kubectl port-forward svc/postgres 5432:5432`.
- Mỗi role chỉ `CONNECT` được database của mình. Đổi mật khẩu: sửa giá trị ở OpenBao rồi chạy job `infra/k8s-secret-sync` với `APPLY` bật (job không khởi động lại Pod), hoặc sửa Secret bằng `set-secret.sh` (tự restart Deployment); sau đó khởi động lại Deployment `postgres` nếu Pod chưa nhận Secret mới và chạy lại `scripts/postgres-bootstrap.sh` để đồng bộ role.
- Deployment dùng `strategy: Recreate`: cập nhật có gián đoạn ngắn. Rollback: `kubectl rollout undo deployment/postgres`. **Không xóa PVC** khi chưa xác nhận.
- Image official tin kết nối loopback; kiểm tra quyền truy cập phải dùng pod thử có nhãn trên, kết nối TCP tới Service, không dùng `kubectl exec ... psql` trong pod postgres.
- NetworkPolicy và StorageClass `local-path` chưa kiểm chứng trên cluster thật.

### Đồng bộ Secret postgres từ OpenBao

Job Jenkins `infra/k8s-secret-sync` (script `flex-environment/jenkins/k8s-secret-sync.sh`) đọc các khóa mật khẩu được khai báo trong bảng ở trên từ OpenBao `flex/postgres` rồi tạo hoặc cập nhật Secret `postgres-secret` trong namespace `default` (một chiều OpenBao → cụm). Chạy tay, không có lịch:

- `APPLY` tắt (mặc định): chỉ báo từng key `chưa có Secret`, `thiếu key`, `khớp` hoặc `lệch`, không ghi gì.
- `APPLY` bật: tạo Secret nếu chưa có, hoặc chỉ vá key lệch (key khác trong Secret giữ nguyên). Chạy lại khi đã khớp thì báo "không đổi".
- Từ chối ghi và nêu tên khóa khi còn `CHANGE_ME`, `REPLACE_ME*`, rỗng hoặc có xuống dòng; không ghi một phần.
- Job **không** khởi động lại Pod và **không** đổi mật khẩu trong database: Pod đang chạy chỉ nhận Secret mới sau khi bạn khởi động lại, và `scripts/postgres-bootstrap.sh` là bước riêng.
- Quyền trong cụm: ServiceAccount `jenkins-secret-sync` (`manifests/jenkins-secret-sync/`) chỉ `get/patch/update` Secret `postgres-secret` và `create` Secret trong `default` (Kubernetes không giới hạn `create` theo tên); không có quyền trên Deployment, Pod hay namespace khác.

Cách nhanh: trên server k3s chạy `sudo bash scripts/k3s-sync-kubeconfig.sh` trong repo `flex-environment`, script dựng kubeconfig và ghi thẳng vào OpenBao (khối lệnh dưới là bản thủ công tương đương).

Tạo kubeconfig cho ServiceAccount (làm một lần, sau khi Sync `manifests/jenkins-secret-sync/`; chạy trên server k3s, không ghi kết quả vào tệp lâu dài hay log):

```bash
TOKEN="$(kubectl -n default get secret jenkins-secret-sync-token -o jsonpath='{.data.token}' | base64 -d)"
CA="$(kubectl -n default get secret jenkins-secret-sync-token -o jsonpath='{.data.ca\.crt}')"
cat <<EOF | base64 -w0; echo
apiVersion: v1
kind: Config
clusters:
- name: k3s
  cluster:
    server: https://host.docker.internal:6443
    tls-server-name: kubernetes
    certificate-authority-data: ${CA}
users:
- name: jenkins-secret-sync
  user:
    token: ${TOKEN}
contexts:
- name: jenkins-secret-sync
  context: {cluster: k3s, user: jenkins-secret-sync, namespace: default}
current-context: jenkins-secret-sync
EOF
unset TOKEN CA
```

Chuỗi base64 in ra là giá trị của khóa `k3s_sync_kubeconfig` (secret `jenkins`) ở UI OpenBao; dán vào đó rồi xóa màn hình terminal. `host.docker.internal` chỉ phân giải được trong container Jenkins (compose `extra_hosts`), và `tls-server-name: kubernetes` để chứng chỉ API server khớp tên. Thu hồi quyền: xóa Secret `jenkins-secret-sync-token` hoặc ServiceAccount rồi tạo lại và dán kubeconfig mới.

## Triển khai bộ dịch vụ nền tảng

Luồng: trình duyệt → nginx Docker (TLS, `flex-environment`) → NodePort `30080` → nginx k8s. Trong nginx k8s, `/` đi tới `flex-microfrontend`, `/api/` tới `flex-api-gateway`, gateway chuyển `/api/auth/**` tới `flex-auth-service` (Service cổng `8080`), auth lưu người dùng ở database `aspnetidentity` của PostgreSQL. Đặc tả: `specs/000046-core-services-bootstrap` ở `flex-workstation`.

**Điều kiện tiên quyết:** PostgreSQL đã chạy và đã có database/role `aspnetidentity` (mục "PostgreSQL"); schema `aspnetidentity` đã áp bằng Liquibase của `flex-database` (`aspnetidentity/changelog`, release `1.2.0` xóa hai tài khoản mẫu `admin`, `admin2`); image `flex-auth-service` và `flex-api-gateway` đã build qua Jenkins (tag `1.0.<BUILD_NUMBER>-dev` ghi vào `image:` của Deployment tương ứng); image `flex-microfrontend` đã build và push (build tay lần đầu, bên dưới).

Thứ tự triển khai (mỗi bước chờ Ready rồi mới sang bước sau):

```bash
# 1. Secret (giá trị lấy từ biến môi trường, không gõ vào lệnh; nguồn ở OpenBao secret `auth-service`, `postgres`)
bash set-secret.sh flex-auth-service-secret ConnectionStrings__DefaultConnection JwtSettings__SecretKey BootstrapAdmin__Password
bash set-secret.sh flex-api-gateway-secret JwtSettings__SecretKey          # cùng giá trị khóa ký với auth, tối thiểu 32 ký tự

# 2. Dịch vụ (auth trước, gateway sau, giao diện web, nginx cuối)
bash restart.sh flex-auth-service
bash restart.sh flex-api-gateway
bash restart.sh flex-microfrontend
bash restart.sh nginx
```

Khóa của `flex-auth-service-secret` (chỉ tên, không ghi giá trị):

| Khóa | Nội dung | Nguồn |
| --- | --- | --- |
| `ConnectionStrings__DefaultConnection` | Chuỗi kết nối `Host=postgres;Port=5432;Database=aspnetidentity;Username=aspnetidentity;Password=<mật khẩu>` | Mật khẩu: OpenBao `postgres` / `aspnetidentity_db_password` (cùng giá trị `AUTH_DB_PASSWORD` của `postgres-secret`) |
| `JwtSettings__SecretKey` | Khóa ký token, tối thiểu 32 ký tự, trùng với gateway | OpenBao `auth-service` / `jwt_secret_key` |
| `BootstrapAdmin__Password` | Mật khẩu admin đầu tiên (thiếu khóa này thì auth không tạo admin) | OpenBao `auth-service` / `bootstrap_admin_password` |

`flex-api-gateway-secret` chỉ có `JwtSettings__SecretKey`. Thêm khóa OpenBao mới bằng job Jenkins `infra/openbao-sync` (khai báo ở `flex-environment/mounts/openbao/secrets.list`), rồi điền giá trị thật ở giao diện OpenBao. Tên admin đầu tiên (`BootstrapAdmin__UserName`, `BootstrapAdmin__Email`) nằm trong `manifests/flex-auth-service/configmap.yaml`. Auth tạo admin khi khởi động nếu chưa có người dùng nào thuộc vai trò `Admin`; chạy lại không tạo trùng và không ghi đè mật khẩu. Tạo lại admin đầu tiên: xóa mọi người dùng thuộc vai trò `Admin` (có sao lưu), đặt lại `BootstrapAdmin__Password` bằng `set-secret.sh` (tự restart auth).

RabbitMQ chưa triển khai trong cluster: auth vẫn khởi động và đăng nhập được, sự kiện đăng nhập nằm ở `outbox_messages` (trạng thái `Pending`) cho tới khi có broker.

Build và đẩy image giao diện web (build tay lần đầu, chưa có Jenkins), chạy trong `flex-microfrontend`:

```bash
docker build -t luyenhaidangit/flex-microfrontend:1.0.0-dev .
docker push luyenhaidangit/flex-microfrontend:1.0.0-dev
```

Kiểm tra tình trạng cả bộ (chỉ đọc):

```bash
bash scripts/cluster-info.sh                                    # deployment, pod, service
kubectl get pods -l 'app in (flex-auth-service,flex-api-gateway,flex-microfrontend,nginx)'
kubectl describe pod -l app=<tên>                               # dịch vụ không khỏe: xem Events và trạng thái probe
```

Dừng cả bộ (theo thứ tự từ ngoài vào trong) và bật lại (thứ tự ngược lại: auth, gateway, giao diện web, nginx); không xóa PVC `postgres-data`:

```bash
for d in nginx flex-microfrontend flex-api-gateway flex-auth-service; do kubectl scale deployment/$d --replicas=0; done
for d in flex-auth-service flex-api-gateway flex-microfrontend nginx; do kubectl scale deployment/$d --replicas=1 && kubectl rollout status deployment/$d; done
```

Chạy lại `bash restart.sh <app>` là an toàn (apply lặp lại, không tạo trùng dữ liệu). Hồi phục một dịch vụ: `kubectl rollout restart deployment/<tên>`. Rollback: `kubectl rollout undo deployment/<tên>`; nginx thì khôi phục ConfigMap về bản trước rồi `bash restart.sh nginx`.

Nginx dùng biến + `resolver` cho `/` (như `/argocd`): giao diện web chưa chạy hoặc đang restart thì chỉ `/` trả 502, `/api/` và nginx vẫn chạy.

## NodePort đã dùng

Mỗi NodePort mở thêm một cổng trên node; mở thêm cổng phải hỏi chủ repo và có firewall allowlist. Ghi vào bảng khi thêm để không trùng. Quy ước hiện có: `30` + ba chữ số cuối của cổng gốc (đệm số 0), dải hợp lệ 30000-32767.

| NodePort | Service | Mục đích | Firewall |
| --- | --- | --- | --- |
| `30080` | `nginx` | nginx Docker (flex-environment) proxy tới nginx k8s | Không cho Internet vào |
| `30432` | `postgres-nodeport` | PostgreSQL cho máy dev (DataGrip, app local) | Chỉ IP/VPN được phép |

## Cấu trúc

```text
manifests/           # Manifest YAML thuần, mỗi app một thư mục, áp dụng bằng kubectl apply -f manifests/<app>/
  nginx/             # <kind>.yaml: configmap, service, deployment
  postgres/          # pvc, service, deployment, networkpolicy
  flex-api-gateway/  # configmap, service, deployment, networkpolicy
  flex-auth-service/ # configmap, service, deployment, networkpolicy
  flex-microfrontend/ # service, deployment, networkpolicy
scripts/             # Script vận hành (non-interactive, fail-fast)
docs/                # Tài liệu setup và vận hành
```

## Bài học kinh nghiệm

### Cây Argo CD hiện quá nhiều ReplicaSet (nginx có 8 `rs`, chỉ 1 cái chạy pod)

- **Nguyên nhân:** mỗi lần đổi `spec.template` (image, env, probe, `kubectl rollout restart`...) Deployment tạo ReplicaSet mới và giữ bản cũ để rollback, tối đa `revisionHistoryLimit` (mặc định 10). Hành vi bình thường, không phải lỗi.
- **Xử lý:** đặt `revisionHistoryLimit` trong manifest rồi sync (dev/test `2`, staging `3`, prod `3–5`; không đặt `0` vì mất `rollout undo`). Không xoá RS bằng tay trên Argo CD.
- **Kiểm tra:** `kubectl rollout history deployment/nginx`. Nếu RS tăng dù không sửa gì, tìm annotation tự đổi mỗi lần render (`checksum/config`, timestamp) trong template.

## Việc cần quyết định tiếp

- Danh sách workload cần đưa lên K8s (xem `../flex-environment/docker-compose.*.yml`).
