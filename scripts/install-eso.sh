#!/bin/bash
# install-eso.sh - Install External Secrets Operator
set -euo pipefail

ESO_VERSION="${ESO_VERSION:-0.9.9}"
NAMESPACE="external-secrets-system"

echo "🔄 Installing External Secrets Operator ${ESO_VERSION}..."

# Add External Secrets Helm repository
helm repo add external-secrets https://charts.external-secrets.io
helm repo update

# Install External Secrets Operator
helm install external-secrets external-secrets/external-secrets \
  --namespace ${NAMESPACE} \
  --create-namespace \
  --set installCRDs=true \
  --set replicaCount=3 \
  --set podDisruptionBudget.enabled=true \
  --set podDisruptionBudget.minAvailable=1 \
  --set resources.requests.cpu=100m \
  --set resources.requests.memory=128Mi \
  --set resources.limits.cpu=500m \
  --set resources.limits.memory=512Mi \
  --set serviceMonitor.enabled=false \
  --set webhook.create=true \
  --wait

# Wait for all pods to be ready
echo "⏳ Waiting for ESO pods to be ready..."
kubectl wait --for=condition=Ready \
  pod -l app.kubernetes.io/name=external-secrets \
  -n ${NAMESPACE} \
  --timeout=300s

# Verify installation
echo "🔍 Verifying ESO installation..."
kubectl get deployment -n ${NAMESPACE}
kubectl get pods -n ${NAMESPACE}

# Check CRDs
echo "📋 Installed CRDs:"
kubectl get crd | grep external-secrets.io

echo ""
echo "✅ External Secrets Operator installed successfully!"
echo ""
echo "Next steps:"
echo "  1. Configure Vault authentication: ./vault-config/enable-k8s-auth.sh"
echo "  2. Create SecretStore: kubectl apply -f examples/local-kind/secret-store.yaml"
echo "  3. Deploy example: kubectl apply -f examples/local-kind/"
