#!/bin/sh
# Calico CRD v1 -> v3 migration for rke2-calico.
#
# rke2 truncates server/manifests/rke2-calico-crd-v3.yaml to a placeholder
# while the v1 chart is deployed, so the pristine copy under
# <data-dir>/data/<digest>/charts/ is used. <digest> is taken from the
# <data-dir>/bin symlink, which always points at the running release.
set -eu

DATA_DIR="${MIGRATION_DATA_DIR:-/opt/calico-migration}"
RKE2_DATA_DIR="${RKE2_DATA_DIR:-/var/lib/rancher/rke2}"
MIGRATION_CRD="${DATA_DIR}/manifests/migration.projectcalico.org_datastoremigrations.yaml"
OPERATOR_TIMEOUT="${OPERATOR_TIMEOUT:-10m}"
FIELD_MANAGER="rke2-calico-migration"

[ -f "$MIGRATION_CRD" ] || { echo "ERROR: embedded manifest not found: $MIGRATION_CRD"; exit 1; }

# Locate the bundled rke2-calico-crd-v3 HelmChart manifest (override with CRD_CHART_MANIFEST).
if [ -z "${CRD_CHART_MANIFEST:-}" ]; then
  binLink="${RKE2_DATA_DIR}/bin"
  [ -L "$binLink" ] || { echo "ERROR: ${binLink} is not a symlink; is the rke2 data dir mounted at ${RKE2_DATA_DIR}?"; exit 1; }
  # The link target is a host path (<host-data-dir>/data/<digest>/bin); only the
  # digest is reused so the mount point does not have to match the host path.
  digest=$(basename "$(dirname "$(readlink "$binLink")")")
  CRD_CHART_MANIFEST="${RKE2_DATA_DIR}/data/${digest}/charts/rke2-calico-crd-v3.yaml"
fi
[ -f "$CRD_CHART_MANIFEST" ] || { echo "ERROR: rke2-calico-crd-v3 manifest not found: $CRD_CHART_MANIFEST"; exit 1; }
if ! grep -q '^kind: HelmChart' "$CRD_CHART_MANIFEST" || ! grep -q '^  chartContent: ' "$CRD_CHART_MANIFEST"; then
  echo "ERROR: $CRD_CHART_MANIFEST is not a HelmChart with chartContent (this rke2 release may not bundle rke2-calico-crd-v3)"
  exit 1
fi
CRD_CHART_NAMESPACE=$(sed -n 's/^  namespace: *"\{0,1\}\([^"]*\)"\{0,1\} *$/\1/p' "$CRD_CHART_MANIFEST" | head -n1)
CRD_CHART_NAMESPACE="${CRD_CHART_NAMESPACE:-kube-system}"
CRD_CHART_URL=$(sed -n 's/^ *helm.cattle.io\/chart-url: *"\{0,1\}\([^"]*\)"\{0,1\} *$/\1/p' "$CRD_CHART_MANIFEST" | head -n1)

echo "Calico ${CALICO_VERSION:-unknown}, rke2-bundled CRD chart: ${CRD_CHART_URL:-unknown} (${CRD_CHART_MANIFEST})"

echo "Waiting for tigera-operator rollout..."
kubectl rollout status deployment/tigera-operator -n tigera-operator --timeout="${OPERATOR_TIMEOUT}"
kubectl wait --for=condition=Available tigerastatus/calico --timeout="${OPERATOR_TIMEOUT}"

echo "Installing v3 Calico CRDs from the rke2-bundled chart..."
# Server-side apply: avoids storing the large chartContent a second time in
# the last-applied-configuration annotation.
kubectl apply --server-side --force-conflicts --field-manager="${FIELD_MANAGER}" -f "$CRD_CHART_MANIFEST"

echo "Waiting for the v3 CRD chart installation..."
chartJob=""
attempts=0
while [ "$attempts" -lt 120 ]; do
  chartJob=$(kubectl get helmchart rke2-calico-crd-v3 -n "${CRD_CHART_NAMESPACE}" -o jsonpath='{.status.jobName}')
  if [ -n "$chartJob" ]; then
    break
  fi
  attempts=$((attempts + 1))
  sleep 5
done
if [ -z "$chartJob" ]; then
  echo "ERROR: Timed out waiting for the v3 CRD chart install job to be created."
  exit 1
fi
kubectl wait --for=condition=complete "job/${chartJob}" -n "${CRD_CHART_NAMESPACE}" --timeout=10m

echo "Installing the embedded DatastoreMigration API..."
kubectl apply --force-conflicts --server-side --field-manager="${FIELD_MANAGER}" -f "$MIGRATION_CRD"
kubectl wait --for=condition=Established crd/datastoremigrations.migration.projectcalico.org --timeout=2m

echo "Starting DatastoreMigration..."
kubectl apply -f - <<EOF
apiVersion: migration.projectcalico.org/v1
kind: DatastoreMigration
metadata:
  name: v1-to-v3
spec:
  type: APIServerToCRDs
EOF

attempts=0
while [ "$attempts" -lt 360 ]; do
  PHASE=$(kubectl get datastoremigration v1-to-v3 -o jsonpath='{.status.phase}')
  echo "Migration phase: ${PHASE}"
  if [ "$PHASE" = "Complete" ]; then
    echo "Migration complete. Preserve the migration resource and legacy CRDs until release ownership is coordinated."
    exit 0
  elif [ "$PHASE" = "WaitingForConflictResolution" ] || [ "$PHASE" = "Failed" ]; then
    echo "ERROR: Migration needs attention. Inspect: kubectl get datastoremigration v1-to-v3 -o yaml"
    exit 1
  fi
  attempts=$((attempts + 1))
  sleep 5
done
echo "ERROR: Timed out waiting for migration; the migration resource has been retained for inspection."
exit 1
