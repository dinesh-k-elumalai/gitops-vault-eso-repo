#!/bin/bash
# enable-k8s-auth.sh - Configure Vault Kubernetes authentication
set -euo pipefail

VAULT_NAMESPACE="vault"
ESO_NAMESPACE="external-secrets-system"
DEMO_NAMESPACE="demo"

echo "🔐 Configuring Vault Kubernetes authentication..."

# Get Vault pod name
VAULT_POD=$(kubectl get pods -n ${VAULT_NAMESPACE} -l app.kubernetes.io/name=vault -o jsonpath='{.items[0].metadata.name}')

# Get Kubernetes API server URL
K8S_HOST=$(kubectl config view --raw --minify --flatten -o jsonpath='{.clusters[0].cluster.server}')

# Get service account token and CA cert
SA_SECRET_NAME=$(kubectl get sa -n ${ESO_NAMESPACE} external-secrets -o jsonpath='{.secrets[0].name}' 2>/dev/null || echo "")

if [ -z "$SA_SECRET_NAME" ]; then
  echo "Creating service account token secret..."
  kubectl apply -f - <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: external-secrets-token
  namespace: ${ESO_NAMESPACE}
  annotations:
    kubernetes.io/service-account.name: external-secrets
type: kubernetes.io/service-account-token
EOF
  SA_SECRET_NAME="external-secrets-token"
  sleep 5
fi

SA_JWT_TOKEN=$(kubectl get secret -n ${ESO_NAMESPACE} ${SA_SECRET_NAME} -o jsonpath='{.data.token}' | base64 -d)
SA_CA_CRT=$(kubectl get secret -n ${ESO_NAMESPACE} ${SA_SECRET_NAME} -o jsonpath='{.data.ca\.crt}' | base64 -d)

# Enable Kubernetes auth method
echo "📝 Enabling Kubernetes auth method in Vault..."
kubectl exec -n ${VAULT_NAMESPACE} ${VAULT_POD} -- vault auth enable kubernetes 2>/dev/null || echo "Kubernetes auth already enabled"

# Configure Kubernetes auth
echo "⚙️  Configuring Kubernetes auth backend..."
kubectl exec -n ${VAULT_NAMESPACE} ${VAULT_POD} -- vault write auth/kubernetes/config \
  token_reviewer_jwt="${SA_JWT_TOKEN}" \
  kubernetes_host="${K8S_HOST}" \
  kubernetes_ca_cert="${SA_CA_CRT}" \
  disable_local_ca_jwt=true

# Create Vault policy for demo namespace
echo "📋 Creating Vault policies..."
kubectl exec -n ${VAULT_NAMESPACE} ${VAULT_POD} -- vault policy write demo-policy - <<EOF
path "secret/data/demo/*" {
  capabilities = ["read", "list"]
}

path "secret/metadata/demo/*" {
  capabilities = ["read", "list"]
}
EOF

# Create Vault role for ESO in demo namespace
echo "🎭 Creating Vault role for demo namespace..."
kubectl exec -n ${VAULT_NAMESPACE} ${VAULT_POD} -- vault write auth/kubernetes/role/demo \
  bound_service_account_names=external-secrets \
  bound_service_account_namespaces=${DEMO_NAMESPACE} \
  policies=demo-policy \
  ttl=1h

# Create service account in demo namespace
echo "👤 Creating service account in demo namespace..."
kubectl create namespace ${DEMO_NAMESPACE} --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f - <<EOF
apiVersion: v1
kind: ServiceAccount
metadata:
  name: external-secrets
  namespace: ${DEMO_NAMESPACE}
EOF

# Test authentication
echo "🧪 Testing Vault authentication..."
kubectl exec -n ${VAULT_NAMESPACE} ${VAULT_POD} -- vault read auth/kubernetes/role/demo

echo ""
echo "✅ Vault Kubernetes authentication configured successfully!"
echo ""
echo "Configuration details:"
echo "  Auth Method: kubernetes"
echo "  Role: demo"
echo "  Policy: demo-policy"
echo "  Namespaces: ${DEMO_NAMESPACE}"
echo "  Service Account: external-secrets"
echo ""
echo "Next steps:"
echo "  1. Create SecretStore: kubectl apply -f examples/local-kind/secret-store.yaml"
echo "  2. Create ExternalSecret: kubectl apply -f examples/local-kind/external-secret.yaml"
