#!/bin/bash
# deploy-vault-ha.sh - Deploy Vault in HA mode with Raft storage
set -euo pipefail

VAULT_VERSION="${VAULT_VERSION:-1.15.0}"
NAMESPACE="vault"
REPLICAS=3

echo "🔐 Deploying Vault ${VAULT_VERSION} in HA mode (${REPLICAS} replicas)..."

# Add HashiCorp Helm repository
helm repo add hashicorp https://helm.releases.hashicorp.com
helm repo update

# Create values file for HA deployment
cat > /tmp/vault-ha-values.yaml <<EOF
global:
  enabled: true
  tlsDisable: false

injector:
  enabled: false

server:
  image:
    repository: hashicorp/vault
    tag: ${VAULT_VERSION}

  # HA configuration using Raft
  ha:
    enabled: true
    replicas: ${REPLICAS}
    raft:
      enabled: true
      setNodeId: true
      config: |
        ui = true
        listener "tcp" {
          tls_disable = 0
          address = "[::]:8200"
          cluster_address = "[::]:8201"
          tls_cert_file = "/vault/userconfig/vault-tls/tls.crt"
          tls_key_file = "/vault/userconfig/vault-tls/tls.key"
        }

        storage "raft" {
          path = "/vault/data"
          retry_join {
            leader_api_addr = "https://vault-0.vault-internal:8200"
            leader_ca_cert_file = "/vault/userconfig/vault-tls/ca.crt"
          }
          retry_join {
            leader_api_addr = "https://vault-1.vault-internal:8200"
            leader_ca_cert_file = "/vault/userconfig/vault-tls/ca.crt"
          }
          retry_join {
            leader_api_addr = "https://vault-2.vault-internal:8200"
            leader_ca_cert_file = "/vault/userconfig/vault-tls/ca.crt"
          }
        }

        service_registration "kubernetes" {}

        # Telemetry
        telemetry {
          prometheus_retention_time = "30s"
          disable_hostname = true
        }

  # Resource requests/limits
  resources:
    requests:
      memory: 256Mi
      cpu: 250m
    limits:
      memory: 512Mi
      cpu: 500m

  # Persistent volume claims
  dataStorage:
    enabled: true
    size: 10Gi
    storageClass: null
    accessMode: ReadWriteOnce

  # Audit storage
  auditStorage:
    enabled: true
    size: 10Gi
    storageClass: null
    accessMode: ReadWriteOnce

  # Service configuration
  service:
    enabled: true
    type: ClusterIP
    port: 8200
    targetPort: 8200

  # Ingress (optional)
  ingress:
    enabled: false
    # Configure if needed for external access

  # Health checks
  readinessProbe:
    enabled: true
    path: /v1/sys/health?standbyok=true&sealedcode=204&uninitcode=204
  livenessProbe:
    enabled: true
    path: /v1/sys/health?standbyok=true
    initialDelaySeconds: 60

  # Pod disruption budget
  disruption:
    enabled: true
    maxUnavailable: 1

  # Affinity rules
  affinity: |
    podAntiAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        - labelSelector:
            matchLabels:
              app.kubernetes.io/name: vault
              app.kubernetes.io/instance: vault
          topologyKey: kubernetes.io/hostname

ui:
  enabled: true
  serviceType: LoadBalancer

# Service monitor for Prometheus
serverTelemetry:
  serviceMonitor:
    enabled: false
    selectors: {}
EOF

# Generate TLS certificates (self-signed for demo)
echo "🔒 Generating TLS certificates..."
./scripts/generate-vault-tls.sh

# Install Vault
echo "📦 Installing Vault..."
helm install vault hashicorp/vault \
  --namespace ${NAMESPACE} \
  --create-namespace \
  --values /tmp/vault-ha-values.yaml \
  --wait

# Wait for all pods to be ready
echo "⏳ Waiting for Vault pods to be ready..."
kubectl wait --for=condition=Ready \
  pod -l app.kubernetes.io/name=vault \
  -n ${NAMESPACE} \
  --timeout=600s || true

echo ""
echo "✅ Vault HA deployment initiated!"
echo ""
echo "⚠️  IMPORTANT: Initialize and unseal Vault"
echo ""
echo "1. Initialize Vault (first node):"
echo "   kubectl exec -n vault vault-0 -- vault operator init"
echo ""
echo "2. Save the unseal keys and root token securely!"
echo ""
echo "3. Unseal all Vault nodes (repeat for vault-0, vault-1, vault-2):"
echo "   kubectl exec -n vault vault-0 -- vault operator unseal <key1>"
echo "   kubectl exec -n vault vault-0 -- vault operator unseal <key2>"
echo "   kubectl exec -n vault vault-0 -- vault operator unseal <key3>"
echo ""
echo "4. Check cluster status:"
echo "   kubectl exec -n vault vault-0 -- vault status"
echo ""
echo "5. Join other nodes to Raft cluster:"
echo "   kubectl exec -n vault vault-1 -- vault operator raft join https://vault-0.vault-internal:8200"
echo "   kubectl exec -n vault vault-2 -- vault operator raft join https://vault-0.vault-internal:8200"
echo ""
echo "Access Vault UI:"
echo "   kubectl port-forward -n vault service/vault-ui 8200:8200"
echo "   https://localhost:8200"
