# Production Deployment Guide

This guide covers deploying External Secrets Operator with HashiCorp Vault in a production environment.

## Pre-Production Checklist

### Infrastructure Requirements

- [ ] Kubernetes cluster v1.24+ (3+ nodes recommended)
- [ ] Persistent storage for Vault data (10GB+ per node)
- [ ] Network policies configured
- [ ] TLS certificates for Vault (from trusted CA)
- [ ] Backup solution for Vault data
- [ ] Monitoring stack (Prometheus + Grafana)
- [ ] Log aggregation (ELK/Loki)

### Security Requirements

- [ ] RBAC policies reviewed and approved
- [ ] Vault audit logging enabled
- [ ] Network segmentation implemented
- [ ] Secrets rotation policy defined
- [ ] Incident response plan documented
- [ ] Disaster recovery procedures tested

## Production Architecture

### Recommended Topology

```
┌─────────────────────────────────────────────────────────────┐
│                    Production Cluster                        │
│                                                              │
│  ┌──────────────┐  ┌──────────────┐  ┌──────────────┐      │
│  │  Vault-0     │  │  Vault-1     │  │  Vault-2     │      │
│  │  (Leader)    │  │  (Standby)   │  │  (Standby)   │      │
│  │  + PVC       │  │  + PVC       │  │  + PVC       │      │
│  └──────────────┘  └──────────────┘  └──────────────┘      │
│         │                 │                 │               │
│         └─────────────────┴─────────────────┘               │
│                      Raft Consensus                         │
│                                                              │
│  ┌────────────────────────────────────────────────┐        │
│  │      External Secrets Operator (3 replicas)    │        │
│  └────────────────────────────────────────────────┘        │
│                                                              │
│  ┌───────────────┐  ┌───────────────┐  ┌──────────────┐   │
│  │  App NS-1     │  │  App NS-2     │  │  App NS-N    │   │
│  │  ExternalSec  │  │  ExternalSec  │  │  ExternalSec │   │
│  │  + K8s Secret │  │  + K8s Secret │  │  + K8s Secret│   │
│  └───────────────┘  └───────────────┘  └──────────────┘   │
└─────────────────────────────────────────────────────────────┘
```

### High Availability Configuration

**Vault HA (3 nodes minimum)**
- Raft integrated storage
- Auto-unseal with cloud KMS (AWS KMS, GCP KMS, Azure Key Vault)
- Automated snapshots every 6 hours
- Cross-region replication for DR

**ESO HA (3 replicas minimum)**
- Pod anti-affinity across nodes
- PodDisruptionBudget (minAvailable: 2)
- Resource limits enforced
- HPA for auto-scaling based on load

## Step-by-Step Deployment

### 1. Deploy Vault in HA Mode

```bash
# Review and customize values
cp examples/production/vault-ha-values.yaml /tmp/vault-prod-values.yaml
vim /tmp/vault-prod-values.yaml

# Deploy Vault
helm install vault hashicorp/vault \
  --namespace vault \
  --create-namespace \
  --values /tmp/vault-prod-values.yaml \
  --wait

# Initialize Vault (SAVE OUTPUT SECURELY!)
kubectl exec -n vault vault-0 -- vault operator init \
  -key-shares=5 \
  -key-threshold=3 \
  -format=json > vault-init-keys.json

# CRITICAL: Store vault-init-keys.json in secure location
# - Password manager
# - Hardware security module
# - Split keys across multiple trusted individuals

# Unseal all Vault instances
for i in 0 1 2; do
  for key in $(jq -r '.unseal_keys_b64[]' vault-init-keys.json | head -3); do
    kubectl exec -n vault vault-$i -- vault operator unseal $key
  done
done

# Join Raft peers
kubectl exec -n vault vault-1 -- vault operator raft join \
  https://vault-0.vault-internal:8200

kubectl exec -n vault vault-2 -- vault operator raft join \
  https://vault-0.vault-internal:8200

# Verify cluster status
kubectl exec -n vault vault-0 -- vault status
kubectl exec -n vault vault-0 -- vault operator raft list-peers
```

### 2. Configure Vault for Production

```bash
# Set root token from initialization
export VAULT_TOKEN=$(jq -r '.root_token' vault-init-keys.json)

# Enable audit logging
kubectl exec -n vault vault-0 -- vault audit enable file \
  file_path=/vault/audit/audit.log

# Enable KV v2 secrets engine
kubectl exec -n vault vault-0 -- vault secrets enable -path=secret kv-v2

# Configure Kubernetes auth
./vault-config/enable-k8s-auth.sh

# Create namespace-specific policies
for ns in production staging development; do
  kubectl exec -n vault vault-0 -- vault policy write ${ns}-policy - <<EOF
path "secret/data/${ns}/*" {
  capabilities = ["read", "list"]
}
path "secret/metadata/${ns}/*" {
  capabilities = ["read", "list"]
}
EOF

  # Create Vault role per namespace
  kubectl exec -n vault vault-0 -- vault write auth/kubernetes/role/${ns} \
    bound_service_account_names=external-secrets \
    bound_service_account_namespaces=${ns} \
    policies=${ns}-policy \
    ttl=1h \
    max_ttl=24h
done
```

### 3. Deploy External Secrets Operator

```bash
# Install with production settings
helm install external-secrets external-secrets/external-secrets \
  --namespace external-secrets-system \
  --create-namespace \
  --set installCRDs=true \
  --set replicaCount=3 \
  --set podDisruptionBudget.enabled=true \
  --set podDisruptionBudget.minAvailable=2 \
  --set resources.requests.cpu=200m \
  --set resources.requests.memory=256Mi \
  --set resources.limits.cpu=1000m \
  --set resources.limits.memory=1Gi \
  --set serviceMonitor.enabled=true \
  --set webhook.create=true \
  --set affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution[0].labelSelector.matchLabels.app\\.kubernetes\\.io/name=external-secrets \
  --set affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution[0].topologyKey=kubernetes.io/hostname \
  --wait
```

### 4. Configure Monitoring

```bash
# Apply Prometheus rules
kubectl apply -f monitoring/prometheus/rules.yaml

# Import Grafana dashboard
kubectl apply -f monitoring/grafana/eso-vault-dashboard.json

# Verify ServiceMonitor
kubectl get servicemonitor -n external-secrets-system
```

### 5. Set Up Backup and DR

**Vault Snapshots (automated)**

```bash
# Create CronJob for automated snapshots
kubectl apply -f - <<EOF
apiVersion: batch/v1
kind: CronJob
metadata:
  name: vault-snapshot
  namespace: vault
spec:
  schedule: "0 */6 * * *"  # Every 6 hours
  jobTemplate:
    spec:
      template:
        spec:
          serviceAccountName: vault
          containers:
          - name: snapshot
            image: hashicorp/vault:1.15.0
            command:
            - /bin/sh
            - -c
            - |
              vault operator raft snapshot save /snapshots/vault-snapshot-\$(date +%Y%m%d-%H%M%S).snap
              # Upload to S3/GCS/Azure Storage
              aws s3 cp /snapshots/vault-snapshot-*.snap s3://vault-backups/
          volumeMounts:
          - name: snapshots
            mountPath: /snapshots
          restartPolicy: OnFailure
          volumes:
          - name: snapshots
            emptyDir: {}
EOF
```

**Disaster Recovery Testing**

```bash
# Test snapshot restore (in DR cluster)
vault operator raft snapshot restore vault-snapshot-latest.snap

# Verify data integrity
vault kv list secret/
```

## Production Configuration Examples

### SecretStore with mTLS

```yaml
apiVersion: external-secrets.io/v1beta1
kind: SecretStore
metadata:
  name: vault-backend-production
  namespace: production
spec:
  provider:
    vault:
      server: "https://vault.vault.svc.cluster.local:8200"
      path: "secret"
      version: "v2"
      caBundle: <base64-ca-cert>
      auth:
        kubernetes:
          mountPath: "kubernetes"
          role: "production"
          serviceAccountRef:
            name: "external-secrets"
          secretRef:
            name: "vault-client-cert"
            key: "tls.crt"
```

### ExternalSecret with Templates

```yaml
apiVersion: external-secrets.io/v1beta1
kind: ExternalSecret
metadata:
  name: database-credentials
  namespace: production
spec:
  refreshInterval: 1h
  secretStoreRef:
    name: vault-backend-production
    kind: SecretStore
  target:
    name: postgres-creds
    creationPolicy: Owner
    template:
      engineVersion: v2
      metadata:
        labels:
          app: myapp
          environment: production
        annotations:
          created-by: external-secrets-operator
      data:
        # Template connection string
        DATABASE_URL: |
          postgresql://{{ .username }}:{{ .password }}@{{ .host }}:{{ .port }}/{{ .database }}?sslmode=require
        # Individual fields
        DB_USERNAME: "{{ .username }}"
        DB_PASSWORD: "{{ .password }}"
        DB_HOST: "{{ .host }}"
        DB_PORT: "{{ .port }}"
        DB_NAME: "{{ .database }}"
  data:
  - secretKey: username
    remoteRef:
      key: production/postgres
      property: username
  - secretKey: password
    remoteRef:
      key: production/postgres
      property: password
  - secretKey: host
    remoteRef:
      key: production/postgres
      property: host
  - secretKey: port
    remoteRef:
      key: production/postgres
      property: port
  - secretKey: database
    remoteRef:
      key: production/postgres
      property: database
```

## Security Hardening

### Network Policies

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: vault-network-policy
  namespace: vault
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/name: vault
  policyTypes:
  - Ingress
  - Egress
  ingress:
  # Only from ESO and internal cluster
  - from:
    - namespaceSelector:
        matchLabels:
          name: external-secrets-system
    - namespaceSelector:
        matchLabels:
          name: vault
    ports:
    - protocol: TCP
      port: 8200
    - protocol: TCP
      port: 8201
  egress:
  # Allow Vault cluster communication
  - to:
    - namespaceSelector:
        matchLabels:
          name: vault
    ports:
    - protocol: TCP
      port: 8200
    - protocol: TCP
      port: 8201
  # Allow DNS
  - to:
    - namespaceSelector:
        matchLabels:
          name: kube-system
    ports:
    - protocol: UDP
      port: 53
```

### Pod Security Standards

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: vault
  labels:
    pod-security.kubernetes.io/enforce: restricted
    pod-security.kubernetes.io/audit: restricted
    pod-security.kubernetes.io/warn: restricted
```

### RBAC for ESO

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: external-secrets
  namespace: production
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: external-secrets
  namespace: production
rules:
- apiGroups: [""]
  resources: ["secrets"]
  verbs: ["get", "list", "watch", "create", "update", "patch"]
- apiGroups: [""]
  resources: ["serviceaccounts/token"]
  verbs: ["create"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: external-secrets
  namespace: production
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: external-secrets
subjects:
- kind: ServiceAccount
  name: external-secrets
  namespace: production
```

## Performance Tuning

### Vault Configuration

```hcl
# vault-config.hcl
storage "raft" {
  path = "/vault/data"
  
  # Performance tuning
  max_entry_size = 1048576
  autopilot_reconcile_interval = "10s"
}

listener "tcp" {
  address = "[::]:8200"
  tls_cert_file = "/vault/tls/tls.crt"
  tls_key_file = "/vault/tls/tls.key"
  
  # Connection limits
  tls_max_version = "tls13"
  tls_cipher_suites = "TLS_AES_256_GCM_SHA384,TLS_CHACHA20_POLY1305_SHA256"
}

# API rate limiting
api_rate_limit {
  rate_limit = 1000
  burst = 2000
}

# Telemetry
telemetry {
  prometheus_retention_time = "60s"
  disable_hostname = true
  unauthenticated_metrics_access = false
}
```

### ESO Tuning for Scale

```yaml
# values.yaml for ESO
replicaCount: 5  # For 500+ ExternalSecrets

resources:
  requests:
    cpu: 500m
    memory: 512Mi
  limits:
    cpu: 2000m
    memory: 2Gi

# Concurrent reconciliation
env:
- name: CONCURRENT_RECONCILES
  value: "10"

# HPA for auto-scaling
autoscaling:
  enabled: true
  minReplicas: 3
  maxReplicas: 10
  targetCPUUtilizationPercentage: 70
```

## Operational Procedures

### Secret Rotation

```bash
# 1. Update secret in Vault
kubectl exec -n vault vault-0 -- vault kv put secret/production/database \
  password=new-password-123

# 2. Verify ExternalSecret syncs (within refreshInterval)
kubectl get externalsecret database-credentials -n production -w

# 3. For immediate rotation, annotate
kubectl annotate externalsecret database-credentials -n production \
  force-sync=$(date +%s) --overwrite

# 4. Verify applications pick up new secret
kubectl rollout restart deployment/myapp -n production
```

### Scaling Operations

```bash
# Scale Vault (add node)
kubectl scale statefulset vault -n vault --replicas=4

# Join new node to Raft
kubectl exec -n vault vault-3 -- vault operator raft join \
  https://vault-0.vault-internal:8200

# Scale ESO
helm upgrade external-secrets external-secrets/external-secrets \
  --namespace external-secrets-system \
  --reuse-values \
  --set replicaCount=5
```

## Monitoring and Alerts

### Critical Metrics

Monitor these metrics continuously:
- `vault_core_unsealed` - Vault seal status
- `external_secrets_sync_calls_error` - ESO sync failures
- `external_secrets_sync_duration_seconds` - Sync latency
- `vault_token_lookup_total` - Authentication rate

### Alert Thresholds

```yaml
# Critical (page on-call)
- VaultSealed (immediate)
- VaultNoLeader (5 minutes)
- ExternalSecretSyncFailure (5 minutes)

# Warning (ticket)
- HighTokenLookupFailures (10 minutes)
- ExternalSecretHighSyncDuration (15 minutes)
- ExternalSecretStale (2 hours)
```

## Compliance and Audit

### Audit Log Analysis

```bash
# Extract successful secret access
kubectl exec -n vault vault-0 -- cat /vault/audit/audit.log | \
  jq 'select(.type=="response" and .request.operation=="read")' | \
  jq '{time: .time, path: .request.path, user: .auth.display_name}'

# Monitor failed authentication attempts
kubectl exec -n vault vault-0 -- cat /vault/audit/audit.log | \
  jq 'select(.error != null and .request.path | contains("auth"))'
```

### Compliance Reporting

Generate monthly reports:
- Secret access patterns
- Rotation compliance
- Authentication failures
- Configuration changes

## Troubleshooting Runbooks

See [troubleshooting.md](troubleshooting.md) for detailed runbooks.

## Support and Escalation

### L1 Support (Operations Team)
- Restart ESO controller
- Force secret refresh
- Check basic connectivity

### L2 Support (Platform Team)
- Vault unseal operations
- RBAC configuration
- Network policy updates

### L3 Support (Security Team)
- Vault policy changes
- Certificate rotation
- Audit log analysis
- Security incident response
