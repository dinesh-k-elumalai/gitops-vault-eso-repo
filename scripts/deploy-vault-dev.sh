#!/bin/bash
# deploy-vault-dev.sh - Deploy Vault in development mode
set -euo pipefail

VAULT_VERSION="${VAULT_VERSION:-1.15.0}"
NAMESPACE="vault"

echo "🔐 Deploying Vault ${VAULT_VERSION} in development mode..."

# Add HashiCorp Helm repository
helm repo add hashicorp https://helm.releases.hashicorp.com
helm repo update

# Install Vault in dev mode
helm install vault hashicorp/vault \
  --namespace ${NAMESPACE} \
  --set server.dev.enabled=true \
  --set server.dev.devRootToken="root" \
  --set ui.enabled=true \
  --set ui.serviceType="NodePort" \
  --set injector.enabled=false \
  --wait

# Wait for Vault pod to be ready
echo "⏳ Waiting for Vault to be ready..."
kubectl wait --for=condition=Ready \
  pod -l app.kubernetes.io/name=vault \
  -n ${NAMESPACE} \
  --timeout=300s

# Get Vault pod name
VAULT_POD=$(kubectl get pods -n ${NAMESPACE} -l app.kubernetes.io/name=vault -o jsonpath='{.items[0].metadata.name}')

# Enable KV v2 secrets engine
echo "📝 Enabling KV v2 secrets engine..."
kubectl exec -n ${NAMESPACE} ${VAULT_POD} -- vault secrets enable -path=secret kv-v2

# Create initial test secret
echo "🔑 Creating test secret..."
kubectl exec -n ${NAMESPACE} ${VAULT_POD} -- vault kv put secret/demo/database \
  username=admin \
  password=supersecret123 \
  host=postgres.example.com \
  port=5432

# Enable audit logging
echo "📊 Enabling audit logging..."
kubectl exec -n ${NAMESPACE} ${VAULT_POD} -- vault audit enable file file_path=/vault/audit/audit.log

# Display access information
echo ""
echo "✅ Vault deployed successfully!"
echo ""
echo "Access information:"
echo "  Root Token: root"
echo "  Vault Address: http://localhost:8200"
echo ""
echo "Port forward to access Vault UI:"
echo "  kubectl port-forward -n vault service/vault-ui 8200:8200"
echo ""
echo "Set environment variables:"
echo "  export VAULT_ADDR=http://localhost:8200"
echo "  export VAULT_TOKEN=root"
