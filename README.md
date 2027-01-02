# flex-k8s

Cấu hình môi trường Kubernetes cho Flex platform. Repo này chứa manifest YAML thuần (không dùng Kustomize/Helm) và script vận hành; hai ngoại lệ: `argocd/install/` dùng Kustomize để cài Argo CD và `argocd/platform/` dùng Helm chart ghim phiên bản do Argo CD render. Mã nguồn service nằm ở các repo riêng.

> Trạng thái: có manifest cho bộ dịch vụ nền tảng (`nginx`, `flex-api-gateway`, `flex-auth-service`, `flex-microfrontend`, `flex-agent-service`) và PostgreSQL; nginx chuyển `/` tới giao diện web, `/api/` tới gateway. Đang chạy trên server dev (k3s 1 node) từ 2026-12-27; dựng cluster mới thì theo mục "Triển khai bộ dịch vụ nền tảng". `flex-agent-service` đã viết manifest, chưa triển khai (spec `000059`).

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
argocd/platform/         # External Secrets Operator (Helm chart ghim phiên bản)
argocd/notifications/    # Bí mật gửi email, chỉ áp khi bật email cảnh báo
argocd/application.yaml  # Application 'flex' (hạ tầng, sync tay) và 'flex-apps' (ba ứng dụng và bí mật)
```

```bash
kubectl kustomize argocd/install | head        # chỉ render, không đụng cluster (cần mạng để tải install.yaml)
bash argocd/install-argocd.sh                  # apply install, External Secrets Operator, hai Application, người nhận email
```

Patch của Flex: bản non-HA; UI chạy HTTP thuần dưới path `/argocd` (`server.insecure`, `server.rootpath`, `server.basehref`); Service `argocd-server` giữ ClusterIP; tắt dex và applicationset (`replicas: 0`) cho nhẹ node; đọc Git mỗi 15 giây; email khi `flex-apps` hỏng hoặc đồng bộ lỗi có thể bật, **mặc định tắt**.

Truy cập: `https://flex.luyenhaidangit.pro/argocd`. Đường đi: Nginx Docker (flex-environment, đã chuyển mọi path vào NodePort `30080`, không cần sửa) → Nginx trong k8s (`manifests/nginx/configmap.yaml`, `location /argocd`) → Service `argocd-server.argocd`. **Chỉ host `flex.luyenhaidangit.pro` được vào `/argocd`; `api.luyenhaidangit.pro` cũng đi vào cùng NodePort nhưng nginx k8s trả 404 theo `Host` (map `$argocd_allowed`).** **Thứ tự:** cài Argo CD trước (`install-argocd.sh`), rồi mới `bash restart.sh nginx` để áp route; nginx k8s phân giải tên Service lúc khởi động, thiếu `argocd-server` thì pod nginx mới CrashLoop (rolling update giữ pod cũ phục vụ). Chưa qua Nginx thì dùng `kubectl -n argocd port-forward svc/argocd-server 8080:80` rồi mở `http://localhost:8080/argocd`.

Sau khi cài, một lần: lấy mật khẩu admin ban đầu (`kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d`), đăng nhập, đổi mật khẩu rồi xóa secret khởi tạo. Mật khẩu không nằm trong Git. CLI qua Nginx cần `argocd login flex.luyenhaidangit.pro --grpc-web --grpc-web-root-path /argocd`.

Lưu ý:

- Chính sách truy cập UI (hiện tại, mục đích học): cho phép mọi IP vào `/argocd`, chỉ có đăng nhập admin bảo vệ (Argo CD không có MFA sẵn). Rủi ro còn lại: Argo CD có quyền triển khai lên cluster.
- Kế hoạch: sau này chỉ cấp truy cập `/argocd` cho các IP được phép (allowlist theo IP) ở Nginx Docker của `flex-environment`. Chưa thực hiện, chưa có cấu hình nào cho việc này.
- Không mở thêm NodePort mới; NodePort `30080` hiện có vẫn cần firewall không cho Internet vào.
- Application `flex` (nginx, postgres, jenkins-secret-sync, openbao-reader) luôn sync tay. `flex-apps` tự đồng bộ (`automated`), `prune` và `selfHeal` tắt. ConfigMap đổi không tự restart Pod: bấm Restart trên Argo CD.
- Ngay sau khi áp lần đầu, `flex` báo các ứng dụng đã chuyển sang `flex-apps` là cần prune. **Không bấm Prune**: Sync `flex-apps` một lần thì trạng thái này hết.
- **Bật email cảnh báo**: điền ba khóa `notification` ở OpenBao, đổi `replicas` của `argocd-notifications-controller` trong `argocd/install/kustomization.yaml` từ 0 thành 1, chạy lại `install-argocd.sh`. Tắt: đổi về 0 rồi chạy lại. Khi tắt không cần khóa nào; lỗi chỉ hiện trên giao diện Argo CD. Email GitHub gửi khi workflow triển khai lỗi không phụ thuộc công tắc này.
- Đổi người nhận email (`notification` / `recipient` ở OpenBao) thì chạy lại `install-argocd.sh`: địa chỉ được gắn vào Application, không ghi vào repo công khai.
- Nâng version: đổi tag `v3.5.7` trong `argocd/install/kustomization.yaml`, đọc release notes, kiểm tra lại thứ tự `ports[0]` của `argocd-server` rồi chạy lại script.

## Cập nhật nhanh sau khi sửa manifest

Dùng cho hạ tầng (`nginx`, `postgres`, `jenkins-secret-sync`, `openbao-reader`). Các thư mục của `flex-apps` bị script từ chối, vì áp từ bản clone cũ sẽ hạ phiên bản: đi theo mục "Phát hành ứng dụng". Sửa file trong `manifests/` rồi chạy:

```bash
bash restart.sh nginx                # chỉ manifests/nginx/
```

Deployment đổi thì k8s tự rolling update; ConfigMap đổi thì script `rollout restart` đúng deployment cùng label `app` rồi chờ `rollout status`. Yêu cầu tên Deployment trùng label `app` của ConfigMap. Rollout lỗi thì script in log, rollback bằng `kubectl rollout undo deployment/<tên>`.

## Phát hành ứng dụng

Áp dụng cho `flex-auth-service`, `flex-api-gateway`, `flex-microfrontend`, `flex-agent-service`. Chỉ môi trường `dev` tự triển khai.

```text
merge vào main → GitHub Actions của repo ứng dụng: test, build, push sha-<12 ký tự commit>
  → deploy.yml của repo này: ghi tag vào manifests/<app>/deployment.yaml
  → Argo CD (flex-apps) đồng bộ → kiểm tra qua URL công khai trong 3 phút
      └ không đạt: ghi lại tag cũ, workflow báo lỗi, GitHub gửi email cho người kích hoạt
```

- **Xem phiên bản đang chạy**: `/version.json` (giao diện), `/api/version` (gateway), `/api/auth/version` (auth), `/api/v1/agents/version` (agent) tại `https://flex.luyenhaidangit.pro`.
- **Quay lại bản cũ**: GitHub → Actions → *Deploy dev* → Run workflow, chọn ứng dụng, nhập tag cũ (lấy trong lịch sử commit `deploy(<app>): ...`), giữ `source=manual`. Không build lại. Lần merge kế tiếp sẽ triển khai bản mới như thường.
- **Migration database** đi trước, bằng pipeline của `flex-database`, và phải tương thích với bản ứng dụng liền trước: quay lại bản cũ không hoàn tác migration.
- **Sửa tay trên cluster** chỉ dành cho sự cố khẩn cấp và phải đưa lại vào Git ngay sau đó. Argo CD báo lệch nhưng không tự ghi đè; lần đồng bộ sau sẽ ghi đè.
- Không sửa tay dòng `image:` và annotation `flex.io/release-seq` của bốn ứng dụng.
- **Kiểm tra sau triển khai của Agent** đăng nhập bằng tài khoản `release-check` (Auth tự tạo, không vai trò) rồi đọc danh sách Agent; cần secret `RELEASE_CHECK_PASSWORD` của repo này, thiếu thì `deploy.yml` dừng trước khi ghi tag.
- **Image của Agent** được `scripts/release/check-image.sh` kiểm tra trước khi push: cấu hình còn giá trị mật khẩu, token, khóa thì dừng.

Kiểm thử script: `bash tests/release.test.sh`, `bash tests/auth-db-access.test.sh`, `bash tests/agent-db-access.test.sh`, `bash tests/check-image.test.sh` (ba bài sau cần Docker).

## Đổi bí mật

> Mục này chỉ áp dụng cho khóa đã có trên OpenBao. Để thêm khóa mới, khai báo vào `flex-environment/mounts/openbao/secrets.list` rồi chạy job Jenkins `common/openbao-sync` trước khi điền giá trị thật ở UI OpenBao.

Nhập giá trị ở OpenBao, External Secrets Operator tự cập nhật Secret trong cluster (chu kỳ 2 phút). Pod đang chạy **giữ giá trị cũ** tới khi được khởi động lại; lần cài đầu thì Pod tự chạy khi Secret xuất hiện.

1. Nhập giá trị ở OpenBao (đổi nhiều khóa thì nhập hết rồi mới làm bước 3).
2. Trên Argo CD, mở `flex-apps`, chờ ExternalSecret xanh và vừa đồng bộ. Đổi `db_password` thì chờ **cả hai** `flex-auth-service-secret` và `flex-auth-db-secret`: chúng đồng bộ riêng, restart sớm thì Auth và database dùng hai mật khẩu khác nhau. Tương tự với `flex-agent-service-secret` và `flex-agent-db-secret`.
3. Mở Deployment cần đổi, chọn **Restart**. Pod mới sẵn sàng rồi Pod cũ mới dừng.

| Khóa ở OpenBao | Khởi động lại | Lưu ý |
| --- | --- | --- |
| `auth-service` / `jwt_secret_key` | Auth, Gateway và Agent, cùng một lần | Mọi người phải đăng nhập lại. Tối thiểu 32 ký tự. Xong thì chạy *Deploy dev* cho `flex-agent-service` với tag đang chạy để xác nhận phiên đăng nhập |
| `auth-service` / `db_password` | Auth, **ngay khi** đã đồng bộ | CronJob đổi mật khẩu trong database trong 2 phút; chậm restart thì kết nối mới bị từ chối. Tối thiểu 12 ký tự |
| `auth-service` / `bootstrap_admin_password` | Không cần | Chỉ dùng khi chưa có admin nào, không đổi mật khẩu admin đã có. Tối thiểu 12 ký tự |
| `auth-service` / `release_check_password` | Auth | Chép lại sang secret `RELEASE_CHECK_PASSWORD` của `flex-k8s`. Tối thiểu 12 ký tự |
| `agent-service` / `db_password` | Agent, **ngay khi** đã đồng bộ | CronJob đổi mật khẩu trong database trong 2 phút. Tối thiểu 12 ký tự |
| `agent-service` / `token_encryption_key` | Agent | 64 ký tự hex (`openssl rand -hex 32`). Các kênh đã kết nối phải kết nối lại |
| `agent-service` / `redis_connection_string` | Agent | Chuỗi kết nối `StackExchange.Redis` (tối thiểu 16 ký tự), dùng cho phiên/hạn mức Guest Chat |
| `notification` / `smtp_username`, `smtp_password` | Không cần | Chỉ dùng khi bật email cảnh báo. Gmail cần App Password. Tối thiểu 10 ký tự |
| `notification` / `recipient` | Không cần | Chạy lại `bash argocd/install-argocd.sh` |

Giá trị trống, quá ngắn hoặc còn `CHANGE_ME` bị từ chối: ExternalSecret đỏ, Secret cũ giữ nguyên. Xem khóa nào sai (log không chứa giá trị): `kubectl -n external-secrets logs deploy/external-secrets | grep 'at key'`. OpenBao bị khóa thì cũng đỏ và Secret cũ vẫn dùng được; sau khi mở khóa có thể chờ vài phút vì ESO giãn dần khoảng thử lại.

`postgres-secret` vẫn đồng bộ bằng job Jenkins (mục "Đồng bộ Secret postgres từ OpenBao"). Không dùng `set-secret.sh` cho các Secret do ESO quản lý: giá trị sẽ bị ghi đè. Không xóa ExternalSecret khi ứng dụng còn chạy vì Secret bị xóa theo.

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

`manifests/postgres/` dựng **một** PostgreSQL 16 (1 pod, không replica) cho nhiều database; chỉ có database trống, không áp schema hay dữ liệu cũ, không sao lưu (mất PVC `postgres-data` là mất dữ liệu). Đang chạy trên server dev.

Thứ tự lần đầu (mật khẩu nguồn ở OpenBao secret `postgres`, thêm khóa theo `flex-environment/mounts/openbao/secrets.list`):

```bash
# Tạo Secret trước, nếu không Pod kẹt CreateContainerConfigError: chạy job Jenkins common/k8s-secret-sync (mục "Đồng bộ Secret postgres từ OpenBao" bên dưới).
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
- Mỗi role chỉ `CONNECT` được database của mình. Đổi mật khẩu: sửa giá trị ở OpenBao rồi chạy job `common/k8s-secret-sync` với `APPLY` bật (job không khởi động lại Pod), hoặc sửa Secret bằng `set-secret.sh` (tự restart Deployment); sau đó khởi động lại Deployment `postgres` nếu Pod chưa nhận Secret mới và chạy lại `scripts/postgres-bootstrap.sh` để đồng bộ role.
- Deployment dùng `strategy: Recreate`: cập nhật có gián đoạn ngắn. Rollback: `kubectl rollout undo deployment/postgres`. **Không xóa PVC** khi chưa xác nhận.
- Image official tin kết nối loopback; kiểm tra quyền truy cập phải dùng pod thử có nhãn trên, kết nối TCP tới Service, không dùng `kubectl exec ... psql` trong pod postgres.
- NetworkPolicy và StorageClass `local-path` chưa kiểm chứng trên cluster thật.

### Đồng bộ Secret postgres từ OpenBao

Job Jenkins `common/k8s-secret-sync` (script `flex-environment/jenkins/k8s-secret-sync.sh`) đọc các khóa mật khẩu được khai báo trong bảng ở trên từ OpenBao `flex/postgres` rồi tạo hoặc cập nhật Secret `postgres-secret` trong namespace `default` (một chiều OpenBao → cụm). Chạy tay, không có lịch:

- `APPLY` tắt (mặc định): chỉ báo từng key `chưa có Secret`, `thiếu key`, `khớp` hoặc `lệch`, không ghi gì.
- `APPLY` bật: tạo Secret nếu chưa có, hoặc chỉ vá key lệch (key khác trong Secret giữ nguyên). Chạy lại khi đã khớp thì báo "không đổi".
- Từ chối ghi và nêu tên khóa khi còn `CHANGE_ME`, `REPLACE_ME*`, rỗng hoặc có xuống dòng; không ghi một phần.
- Job **không** khởi động lại Pod và **không** đổi mật khẩu trong database: Pod đang chạy chỉ nhận Secret mới sau khi bạn khởi động lại, và `scripts/postgres-bootstrap.sh` là bước riêng.
- Quyền trong cụm: ServiceAccount `jenkins-secret-sync` (`manifests/jenkins-secret-sync/`) chỉ `get/patch/update` Secret `postgres-secret` và `create` Secret trong `default` (Kubernetes không giới hạn `create` theo tên); không có quyền trên Deployment hay Pod. Ngoài `default`, ServiceAccount này chỉ có `get/patch` Secret `external-secrets/openbao-reader` (`manifests/openbao-reader/`, dùng cho job `common/openbao-sync`; cần namespace `external-secrets` có sẵn).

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

Luồng: trình duyệt → nginx Docker (TLS, `flex-environment`) → NodePort `30080` → nginx k8s. Trong nginx k8s, `/` đi tới `flex-microfrontend`, `/api/` tới `flex-api-gateway`, gateway chuyển `/api/auth/**` tới `flex-auth-service` và `/api/v1/agents/**`, `/api/channels/**` tới `flex-agent-service` (Service cổng `8080`), auth lưu người dùng ở database `flex_core` của PostgreSQL bằng role `flex_auth_app` (chỉ đọc, ghi dữ liệu). Đặc tả: `specs/000046-core-services-bootstrap`, `specs/000057-automate-app-cicd`, `specs/000059-deploy-agent-service` ở `flex-workstation`.

**Lần đầu trên một cluster:**

1. PostgreSQL đã chạy, có database `flex_core` (`scripts/postgres-bootstrap.sh --flex-core`) và schema do pipeline của `flex-database` áp.
2. Chạy `bash argocd/install-argocd.sh`. Script cài External Secrets Operator qua Application `external-secrets` và chờ Operator sẵn sàng trước khi tạo hai Application `flex` và `flex-apps`.
3. Sync Application `flex` để tạo Secret `openbao-reader` cùng Role và RoleBinding trong namespace `external-secrets`. Có thể kiểm tra Secret đã tồn tại bằng `kubectl -n external-secrets get secret openbao-reader`. Jenkins chỉ có quyền cập nhật Secret này sau khi nó được tạo.
4. Cấu hình credential `k3s-secret-sync-kubeconfig` theo mục [Đồng bộ Secret postgres từ OpenBao](#đồng-bộ-secret-postgres-từ-openbao), rồi chạy job Jenkins `common/openbao-sync` để tạo các khóa còn thiếu trong OpenBao và ghi token vào `openbao-reader`. Kiểm tra log job xác nhận Secret đã được ghi hoặc token đã trùng. Điền giá trị thật cho các khóa cần dùng theo mục [Đổi bí mật](#đổi-bí-mật).
5. Chạy `kubectl get externalsecret -A`. Xác nhận các `ExternalSecret` của `flex-apps` đã xuất hiện và đều có `Ready=True`. Nếu bật email cảnh báo, chạy lại `bash argocd/install-argocd.sh` sau khi các khóa `notification` đã sẵn sàng để script gắn người nhận.
6. Trên GitHub, bốn repo ứng dụng có secret `DOCKERHUB_USERNAME`, `DOCKERHUB_TOKEN`, `DEPLOY_DISPATCH_TOKEN` (fine-grained token chỉ trên `flex-k8s`, quyền Actions: Read and write). Bản gốc để chép ở OpenBao: `dockerhub/username`, `dockerhub/access_token`, `github_actions/deploy_dispatch_token`; đổi token thì sửa ở đó rồi chép lại vào cả bốn repo. Repo `flex-k8s` có secret `RELEASE_CHECK_PASSWORD`.
7. Các image đầu đã có trên Docker Hub và tag đã ghi vào manifest; bật `automated` cho `flex-apps` trong `argocd/application.yaml` rồi áp lại.

`manifests/flex-auth-db/` có CronJob 2 phút một lần tạo role `flex_auth_app`, đồng bộ mật khẩu và quyền. Pod auth chờ đăng nhập được database rồi mới khởi động. Tên admin đầu tiên (`BootstrapAdmin__UserName`, `BootstrapAdmin__Email`) nằm trong `manifests/flex-auth-service/configmap.yaml`. Auth tạo admin khi khởi động nếu chưa có người dùng nào thuộc vai trò `Admin`; chạy lại không tạo trùng và không ghi đè mật khẩu.

`manifests/flex-agent-db/` làm tương tự cho role `flex_agent_app`, nhưng chỉ cấp quyền trên 8 bảng của Agent. **Thêm bảng Agent mới thì thêm vào câu `GRANT` trong `manifests/flex-agent-db/configmap.yaml`.** Redis và Ollama chưa triển khai: quản lý Agent dùng được, kết nối kênh và trò chuyện báo lỗi.

Bỏ dịch vụ Agent: đưa giao diện web về tag cũ, bỏ `flex-agent-service/*` và `flex-agent-db/*` khỏi `include` của `flex-apps` (giữ trong `exclude` của `flex`), rồi `kubectl scale deployment/flex-agent-service --replicas=0`.

RabbitMQ chưa triển khai trong cluster: auth vẫn khởi động và đăng nhập được, sự kiện đăng nhập nằm ở `outbox_messages` (trạng thái `Pending`) cho tới khi có broker.

Kiểm tra tình trạng cả bộ (chỉ đọc):

```bash
bash scripts/cluster-info.sh                                    # deployment, pod, service
kubectl get pods -l 'app in (flex-auth-service,flex-api-gateway,flex-agent-service,flex-microfrontend,nginx)'
kubectl describe pod -l app=<tên>                               # dịch vụ không khỏe: xem Events và trạng thái probe
```

Dừng cả bộ (theo thứ tự từ ngoài vào trong) và bật lại (thứ tự ngược lại: auth, agent, gateway, giao diện web, nginx); không xóa PVC `postgres-data`:

```bash
for d in nginx flex-microfrontend flex-api-gateway flex-agent-service flex-auth-service; do kubectl scale deployment/$d --replicas=0; done
for d in flex-auth-service flex-agent-service flex-api-gateway flex-microfrontend nginx; do kubectl scale deployment/$d --replicas=1 && kubectl rollout status deployment/$d; done
```

Hồi phục một dịch vụ: bấm Restart trên Argo CD hoặc `kubectl rollout restart deployment/<tên>`. Quay lại bản cũ của ứng dụng: mục "Phát hành ứng dụng"; nginx thì khôi phục ConfigMap về bản trước rồi `bash restart.sh nginx`.

Nginx dùng biến + `resolver` cho `/` (như `/argocd`): giao diện web chưa chạy hoặc đang restart thì chỉ `/` trả 502, `/api/` và nginx vẫn chạy.

## NodePort đã dùng

Mỗi NodePort mở thêm một cổng trên node; mở thêm cổng phải hỏi chủ repo và có firewall allowlist. Ghi vào bảng khi thêm để không trùng. Quy ước hiện có: `30` + ba chữ số cuối của cổng gốc (đệm số 0), dải hợp lệ 30000-32767.

| NodePort | Service | Mục đích | Firewall |
| --- | --- | --- | --- |
| `30080` | `nginx` | nginx Docker (flex-environment) proxy tới nginx k8s | Không cho Internet vào |
| `30432` | `postgres-nodeport` | PostgreSQL cho máy dev (DataGrip, app local) | Chỉ IP/VPN được phép |

## Cấu trúc

```text
manifests/           # Manifest YAML thuần, mỗi app một thư mục; hạ tầng áp bằng restart.sh <app>, thư mục của flex-apps do Argo CD áp
  nginx/             # <kind>.yaml: configmap, service, deployment
  postgres/          # pvc, service, deployment, networkpolicy
  flex-api-gateway/  # configmap, service, deployment, networkpolicy, externalsecret
  flex-auth-service/ # configmap, service, deployment, networkpolicy, externalsecret
  flex-auth-db/      # role database của auth: configmap (SQL), cronjob, externalsecret
  flex-secret-store/ # kho OpenBao cho ESO
  flex-microfrontend/ # service, deployment, networkpolicy
scripts/             # Script vận hành (non-interactive, fail-fast); scripts/release/ do deploy.yml gọi
tests/               # Kiểm thử script và SQL
docs/                # Tài liệu setup và vận hành
```

## Bài học kinh nghiệm

### Cây Argo CD hiện quá nhiều ReplicaSet (nginx có 8 `rs`, chỉ 1 cái chạy pod)

- **Nguyên nhân:** mỗi lần đổi `spec.template` (image, env, probe, `kubectl rollout restart`...) Deployment tạo ReplicaSet mới và giữ bản cũ để rollback, tối đa `revisionHistoryLimit` (mặc định 10). Hành vi bình thường, không phải lỗi.
- **Xử lý:** đặt `revisionHistoryLimit` trong manifest rồi sync (dev/test `2`, staging `3`, prod `3–5`; không đặt `0` vì mất `rollout undo`). Không xoá RS bằng tay trên Argo CD.
- **Kiểm tra:** `kubectl rollout history deployment/nginx`. Nếu RS tăng dù không sửa gì, tìm annotation tự đổi mỗi lần render (`checksum/config`, timestamp) trong template.

## Việc cần quyết định tiếp

- Danh sách workload cần đưa lên K8s (xem `../flex-environment/docker-compose.*.yml`).
