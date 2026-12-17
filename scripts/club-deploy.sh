#!/bin/bash
# Runs on the k3s server through SSM Run Command (scripts/ssm-run.sh). It is
# shipped in the deploy bundle s3://<bucket>/deploy/<sha>/ next to the
# manifests, installed to /usr/local/bin and then run:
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
{ cat /etc/club/cluster.env; echo "APP_VERSION=${SHA:0:12}"; echo "GIT_SHA=$SHA"; } > "$DIR/config.env"
kubectl -n "$NS" create configmap club-config --from-env-file="$DIR/config.env" \
  --dry-run=client -o yaml | kubectl apply -f -
# Pods read the ConfigMap only at start; the hash in the pod template rolls
# them when the configuration changes.
HASH=$(cat "$DIR/config.env" /dev/null | sha256sum | cut -c1-16)

for f in "$DIR"/*.yaml; do
  sed "s|__IMAGE__|$IMAGE|g; s|__CONFIG_HASH__|$HASH|g" "$f" | kubectl apply -f -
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

# Pod-level metrics for the dashboard (ready pods, HPA replicas, restarts),
# published every minute from the k3s server. Installed on every deploy so a
# rebuilt server gets it back.
PREFIX=${PREFIX_PATH#/}
cat > /usr/local/bin/club-pod-metrics <<EOF
#!/bin/bash
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
PUT() { aws cloudwatch put-metric-data --region $AWS_DEFAULT_REGION --namespace "$PREFIX/Kubernetes" --dimensions Deployment=club-events "\$@"; }
READY=\$(kubectl -n $NS get deployment club-events -o jsonpath='{.status.readyReplicas}')
HPA=\$(kubectl -n $NS get hpa club-events -o jsonpath='{.status.currentReplicas}')
RESTARTS=\$(kubectl -n $NS get pods -o jsonpath='{range .items[*]}{.status.containerStatuses[0].restartCount}{"\n"}{end}' | awk '{s+=\$1} END {print s+0}')
PUT --metric-name ReadyPods --value "\${READY:-0}"
PUT --metric-name HpaReplicas --value "\${HPA:-0}"
PUT --metric-name PodRestarts --value "\$RESTARTS"
EOF
chmod 0750 /usr/local/bin/club-pod-metrics
echo "* * * * * root /usr/local/bin/club-pod-metrics >/dev/null 2>&1" > /etc/cron.d/club-pod-metrics
