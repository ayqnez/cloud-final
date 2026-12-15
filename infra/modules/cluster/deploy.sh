#!/bin/bash
# Runs on the k3s server through SSM Run Command from CI:
#   club-deploy.sh <image> <git-sha>     deploy that image
#   club-deploy.sh --rollback            undo the last rollout
# Secrets are read from SSM Parameter Store at deploy time and become a
# Kubernetes Secret mounted as files (mode 0400) inside the pods.
set -euo pipefail
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
NS=club-events
conf() { grep "^$1=" /etc/club/cluster.env | cut -d= -f2-; }
BUCKET=$(conf BUCKET)
export AWS_DEFAULT_REGION=$(conf AWS_DEFAULT_REGION)
PREFIX_PATH=$(cat /etc/club/param_path)

if [ "${1:-}" = "--rollback" ]; then
  kubectl -n "$NS" rollout undo deployment/club-events
  kubectl -n "$NS" rollout status deployment/club-events --timeout=300s
  exit 0
fi

IMAGE="$1"
SHA="$2"
DIR="/opt/club/deploy/$SHA"
mkdir -p "$DIR"
aws s3 cp --recursive --only-show-errors "s3://$BUCKET/deploy/$SHA/" "$DIR/"

get() { aws ssm get-parameter --with-decryption --name "$PREFIX_PATH/$1" --query Parameter.Value --output text; }

kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -
kubectl -n "$NS" create secret generic club-secrets \
  --from-literal=SECRET_KEY="$(get app/secret_key)" \
  --from-literal=DB_PASSWORD="$(get db/app_rw_password)" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n "$NS" create configmap club-config --from-env-file=/etc/club/cluster.env \
  --from-literal=APP_VERSION="$SHA" --from-literal=GIT_SHA="$SHA" \
  --dry-run=client -o yaml | kubectl apply -f -

for f in "$DIR"/*.yaml; do
  sed "s|__IMAGE__|$IMAGE|g" "$f" | kubectl apply -f -
done
kubectl -n "$NS" annotate deployment/club-events kubernetes.io/change-cause="deploy $SHA" --overwrite

# Readiness gate: if new pods never become ready the job fails and we roll back.
if ! kubectl -n "$NS" rollout status deployment/club-events --timeout=300s; then
  echo "rollout of $SHA failed, rolling back" >&2
  kubectl -n "$NS" rollout undo deployment/club-events
  kubectl -n "$NS" rollout status deployment/club-events --timeout=300s
  exit 1
fi
kubectl -n "$NS" get pods -o wide
