# AGENTS.md

`flex-k8s` là repo cấu hình Kubernetes cho Flex platform. Repo này nằm trong `flex-workstation/` và là Git repo độc lập. Mọi dự án app (gateway, auth, frontend, ...) triển khai ở đây; dịch vụ dùng chung toàn công ty (nginx, Jenkins, OpenBao, ...) nằm ở `flex-environment`.

## Ngôn ngữ

- Dùng tiếng Việt có dấu trong trả lời, tài liệu và ghi chú.
- Giữ nguyên định danh kỹ thuật (tên file, resource, command) bằng English.

## Lệnh

```bash
kubectl apply --dry-run=client -R -f manifests/   # validate tĩnh, chạy trước mọi thay đổi
bash restart.sh <app>                             # hạ tầng: apply manifests/<app>/ rồi rollout restart nếu cần (không tham số: mọi thư mục hạ tầng; từ chối thư mục của flex-apps)
bash set-secret.sh <secret> KEY [KEY...]          # tạo/cập nhật Secret không do ESO quản lý
bash tests/release.test.sh                        # test scripts/release/
bash tests/auth-db-access.test.sh                 # test SQL quyền của auth (cần Docker trên CI/server dev, không dùng Docker Desktop local)
bash tests/agent-db-access.test.sh                # test SQL quyền của Agent (cần Docker trên CI/server dev, không dùng Docker Desktop local)
bash tests/check-image.test.sh                    # test kiểm tra image trước khi công bố (cần Docker trên CI/server dev, không dùng Docker Desktop local)
bash scripts/cluster-info.sh [-A|<namespace>]     # chỉ đọc
```

Chi tiết vận hành từng dịch vụ nằm trong `README.md`.

## Quy tắc làm việc

- Trước khi sửa, đọc `flex-devops-engineering` (skill ở `../.agents/skills/`).
- Manifest là YAML thuần trong `manifests/<app>/`, mỗi resource một file tên theo kind, không số (`configmap.yaml`, `service.yaml`, `deployment.yaml`, `networkpolicy.yaml`, `pvc.yaml`, `ingress.yaml`); chỉ tạo file cho resource thật sự có.
- Tên app = tên thư mục = tên Deployment = label `app` (`restart.sh` dựa vào đây). Mẫu chuẩn: `manifests/flex-microfrontend/deployment.yaml`.
- Không dùng Kustomize/Helm trừ khi người dùng yêu cầu. Ngoại lệ đã được yêu cầu: `argocd/install/` dùng Kustomize để cài Argo CD bản pin version; `argocd/platform/` dùng Helm chart ghim phiên bản do Argo CD render.
- Image pin version cụ thể; không dùng `latest`. Mọi Deployment khai báo `revisionHistoryLimit` rõ ràng (hiện là `2`).
- Bốn ứng dụng (`flex-auth-service`, `flex-api-gateway`, `flex-microfrontend`, `flex-agent-service`) thuộc Application `flex-apps`; chỉ `deploy.yml` sửa dòng `image:` và annotation `flex.io/release-seq` của chúng. Chỉ `dev` tự triển khai. Thêm thư mục ứng dụng thì sửa cả `exclude` và `include` trong `argocd/application.yaml`.
- Bí mật ứng dụng khai báo bằng `externalsecret.yaml` đọc từ OpenBao; mỗi Secret chỉ có một nơi ghi. Chặn giá trị ngắn bằng `index .khoá N`, không dùng `slice` (ESO thay bằng hàm khác). Khi thêm khóa OpenBao mới (chưa có sẵn), khai báo tại `../flex-environment/mounts/openbao/secrets.list` (theo `../flex-environment/.claude/rules/openbao.md`) để job `common/openbao-sync` tạo khóa trước; không tạo khóa mới thủ công trên UI OpenBao.
- `.github/workflows/app-build.yml` được các repo ứng dụng gọi ở `@main`: đổi đầu vào phải giữ tương thích; không để luồng `publish: false` nhận secret.
- Tên file không quyết định thứ tự apply (`kubectl apply -f <thư mục>` theo chữ cái, Argo CD theo kind; Kubernetes tự reconcile). Chỉ `Namespace`/CRD bắt buộc có trước: đặt tên `00-namespace.yaml`.
- Không commit secret/kubeconfig; không chạy lệnh làm thay đổi cluster (`kubectl apply/delete`, `helm install`) khi chưa được yêu cầu rõ.
- Mỗi thay đổi cluster phải có kế hoạch rollback trước khi áp dụng.
- Phân biệt rõ "đã viết manifest" với "đã triển khai".
- Khi đổi cấu trúc hoặc lệnh vận hành, cập nhật `README.md`/`docs/`.
- Giữ `.github/workflows/database-ci.yml` lọc đúng `paths:` (`manifests/postgres/deployment.yaml`, `.github/workflows/database-ci.yml`) và gọi `database/flex-database-ci` qua `/buildWithParameters` kèm `TRIGGER_REPO` và `TRIGGER_COMMIT`.
- Sau khi tạo hoặc sửa `*.sh`: `git add --chmod=+x <file>`, kiểm tra `git ls-files -s <file>` phải là `100755` (Git trên Windows không lưu quyền thực thi).

## Hỏi trước khi làm

- Đổi NodePort hoặc mở thêm cổng ra ngoài node.
- Bật `automated`/`selfHeal` cho Argo CD Application.
- Thêm Helm/Kustomize ngoài `argocd/install/` và `argocd/platform/`.
- Xóa PVC hoặc bất kỳ resource chứa dữ liệu (`postgres-data`).
- Có từ hai cách hợp lý với đánh đổi thật (ví dụ đổi `strategy`, thêm Ingress thay vì đi qua nginx k8s).
