#!/bin/bash
# setup-demo-secrets.sh - Create demo secrets in Vault
set -euo pipefail

VAULT_NAMESPACE="vault"

echo "🔑 Creating demo secrets in Vault..."

# Get Vault pod name
VAULT_POD=$(kubectl get pods -n ${VAULT_NAMESPACE} -l app.kubernetes.io/name=vault -o jsonpath='{.items[0].metadata.name}')

# Create database credentials
echo "📝 Creating database credentials..."
kubectl exec -n ${VAULT_NAMESPACE} ${VAULT_POD} -- vault kv put secret/demo/database \
  username=dbadmin \
  password=supersecret123 \
  host=postgres.demo.svc.cluster.local \
  port=5432

# Create API credentials
echo "📝 Creating API credentials..."
kubectl exec -n ${VAULT_NAMESPACE} ${VAULT_POD} -- vault kv put secret/demo/api \
  api_key=ak_live_1234567890abcdef \
  api_secret=sk_live_0987654321fedcba

# Create TLS certificate (dummy for demo)
echo "📝 Creating TLS certificate..."
kubectl exec -n ${VAULT_NAMESPACE} ${VAULT_POD} -- vault kv put secret/demo/tls \
  certificate="-----BEGIN CERTIFICATE-----
MIIDXTCCAkWgAwIBAgIJAKL0UG+mRkSvMA0GCSqGSIb3DQEBCwUAMEUxCzAJBgNV
BAYTAkFVMRMwEQYDVQQIDApTb21lLVN0YXRlMSEwHwYDVQQKDBhJbnRlcm5ldCBX
aWRnaXRzIFB0eSBMdGQwHhcNMjQwMTAxMDAwMDAwWhcNMjUwMTAxMDAwMDAwWjBF
MQswCQYDVQQGEwJBVTETMBEGA1UECAwKU29tZS1TdGF0ZTEhMB8GA1UECgwYSW50
ZXJuZXQgV2lkZ2l0cyBQdHkgTHRkMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIB
CgKCAQEA0PBz6bRZLbY...
-----END CERTIFICATE-----" \
  private_key="-----BEGIN PRIVATE KEY-----
MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQDQ8HPptFkttiGz
qR7MXq3u4g8rJ2lKCWVZ...
-----END PRIVATE KEY-----"

# Create app configuration (all keys example)
echo "📝 Creating app configuration..."
kubectl exec -n ${VAULT_NAMESPACE} ${VAULT_POD} -- vault kv put secret/demo/app-config \
  redis_url=redis://redis.demo.svc.cluster.local:6379 \
  feature_flags='{"new_ui":true,"beta_api":false}' \
  max_connections=100 \
  timeout_seconds=30

# Enable versioning and show versions
echo "📊 Checking secret versions..."
kubectl exec -n ${VAULT_NAMESPACE} ${VAULT_POD} -- vault kv metadata get secret/demo/database

# Create a second version to demonstrate versioning
echo "🔄 Creating second version of database secret..."
kubectl exec -n ${VAULT_NAMESPACE} ${VAULT_POD} -- vault kv put secret/demo/database \
  username=dbadmin \
  password=newsupersecret456 \
  host=postgres.demo.svc.cluster.local \
  port=5432

echo ""
echo "✅ Demo secrets created successfully!"
echo ""
echo "Created secrets:"
echo "  - secret/demo/database (2 versions)"
echo "  - secret/demo/api"
echo "  - secret/demo/tls"
echo "  - secret/demo/app-config"
echo ""
echo "View secrets:"
echo "  kubectl exec -n vault ${VAULT_POD} -- vault kv get secret/demo/database"
echo ""
echo "List all demo secrets:"
echo "  kubectl exec -n vault ${VAULT_POD} -- vault kv list secret/demo"
