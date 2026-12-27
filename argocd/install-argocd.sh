#!/usr/bin/env bash
# Cài Argo CD vào cluster hiện tại bằng file khai báo trong argocd/install/ (Kustomize, đã pin version), rồi cài External Secrets Operator
# (argocd/platform/) và áp hai Application 'flex', 'flex-apps'.
# Cách dùng:
#   bash argocd/install-argocd.sh
# Chạy lại nhiều lần an toàn (kubectl apply): đổi version hoặc patch trong argocd/install/ rồi chạy lại để nâng cấp.
# - Cần kết nối được cluster; thay đổi cluster thật: namespace argocd, CRD, Deployment/StatefulSet của Argo CD, namespace external-secrets, các Application.
# - Cần Secret openbao-reader (job Jenkins common/openbao-sync ghi) để ESO đọc được OpenBao; chưa có thì script vẫn chạy và cảnh báo.
# - Không tạo/đổi mật khẩu admin: Argo CD tự sinh Secret argocd-initial-admin-secret, script chỉ in lệnh để lấy.

set -euo pipefail
cd "$(dirname "$0")/.."

command -v kubectl >/dev/null 2>&1 || { echo "!! Thiếu 'kubectl'." >&2; exit 1; }
kubectl --request-timeout=5s get nodes >/dev/null 2>&1 || { echo "!! Không kết nối được cluster." >&2; exit 1; }

echo ">> Cluster: $(kubectl config current-context)"

echo ">> apply argocd/install (server-side: CRD của Argo CD quá lớn cho client-side apply)"
kubectl apply --server-side -k argocd/install

# Application cần CRD đã sẵn sàng, nếu không lần cài đầu sẽ lỗi 'no matches for kind Application'.
echo ">> Chờ CRD applications.argoproj.io"
kubectl wait --for=condition=Established crd/applications.argoproj.io --timeout=60s

echo ">> Chờ Argo CD khởi động"
for res in deployment/argocd-server deployment/argocd-repo-server deployment/argocd-redis deployment/argocd-notifications-controller statefulset/argocd-application-controller; do
  if ! kubectl -n argocd rollout status "$res" --timeout=300s; then
    echo "!! $res chưa sẵn sàng. Xem: kubectl -n argocd get pods; kubectl -n argocd logs $res --tail=30" >&2
    exit 1
  fi
done

echo ">> apply argocd/platform (External Secrets Operator), chờ CRD và controller"
kubectl apply -f argocd/platform/
ready=false
for _ in {1..60}; do
  if kubectl wait --for=condition=Established crd/externalsecrets.external-secrets.io crd/clustersecretstores.external-secrets.io --timeout=5s >/dev/null 2>&1 \
    && kubectl -n external-secrets rollout status deployment/external-secrets --timeout=5s >/dev/null 2>&1; then ready=true; break; fi
  sleep 5
done
if [ "$ready" = false ]; then
  echo "!! External Secrets Operator chưa sẵn sàng. Xem: kubectl -n argocd get application external-secrets; kubectl -n external-secrets get pods" >&2
  exit 1
fi

echo ">> apply argocd/application.yaml (Application flex, flex-apps)"
kubectl apply -f argocd/application.yaml

echo ">> apply manifests/flex-secret-store"
kubectl apply -f manifests/flex-secret-store/

# Email cảnh báo: công tắc là replicas của argocd-notifications-controller trong argocd/install/kustomization.yaml.
if [ "$(kubectl -n argocd get deployment argocd-notifications-controller -o jsonpath='{.spec.replicas}')" = 0 ]; then
  kubectl -n argocd delete externalsecret argocd-notifications --ignore-not-found
  kubectl -n argocd annotate application flex-apps \
    notifications.argoproj.io/subscribe.on-health-degraded.email- \
    notifications.argoproj.io/subscribe.on-sync-failed.email- >/dev/null
  echo ">> Email cảnh báo: TẮT. Theo dõi lỗi trên giao diện Argo CD."
else
  kubectl apply -f argocd/notifications/
  if kubectl -n argocd wait --for=condition=Ready externalsecret/argocd-notifications --timeout=60s >/dev/null 2>&1; then
    # Địa chỉ người nhận không đặt trong repo công khai: đọc từ Secret (nguồn OpenBao) rồi gắn vào Application. Không in ra.
    recipient="$(kubectl -n argocd get secret argocd-notifications-secret -o jsonpath='{.data.recipient}' | base64 -d)"
    kubectl -n argocd annotate application flex-apps --overwrite \
      "notifications.argoproj.io/subscribe.on-health-degraded.email=$recipient" \
      "notifications.argoproj.io/subscribe.on-sync-failed.email=$recipient" >/dev/null
    echo ">> Email cảnh báo: BẬT, đã gắn người nhận cho flex-apps."
  else
    echo "!! CẢNH BÁO: email cảnh báo đã bật nhưng chưa đọc được secret 'notification' từ OpenBao nên CHƯA gửi được." >&2
    echo "   Kiểm tra: kubectl -n external-secrets get secret openbao-reader; kubectl -n argocd describe externalsecret argocd-notifications" >&2
    echo "   Sửa xong chạy lại script này." >&2
  fi
fi

cat <<'EOF'
>> Xong. Việc cần làm một lần sau khi cài:
   - Lấy mật khẩu admin ban đầu (không in ra ở đây):
       kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
   - Áp route của nginx k8s (location /argocd): bash restart.sh nginx. Rồi mở https://flex.luyenhaidangit.pro/argocd,
     đăng nhập 'admin', đổi mật khẩu,
     rồi xóa secret khởi tạo: kubectl -n argocd delete secret argocd-initial-admin-secret
   - Tạm thời chưa qua Nginx: kubectl -n argocd port-forward svc/argocd-server 8080:80 (mở http://localhost:8080/argocd).
EOF
