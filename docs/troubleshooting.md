# Troubleshooting Guide

Common issues and their solutions when running External Secrets Operator with HashiCorp Vault.

## Table of Contents

1. [ESO Not Syncing Secrets](#eso-not-syncing-secrets)
2. [Vault Authentication Failures](#vault-authentication-failures)
3. [Secrets Not Updating After Rotation](#secrets-not-updating-after-rotation)
4. [Performance Issues](#performance-issues)
5. [Certificate/TLS Problems](#certificatetls-problems)

---

## ESO Not Syncing Secrets

### Symptom
ExternalSecret status shows errors, Kubernetes Secret not created.

### Diagnosis

```bash
# Check ExternalSecret status
kubectl get externalsecret -n <namespace>
kubectl describe externalsecret <name> -n <namespace>

# Check ESO controller logs
kubectl logs -n external-secrets-system \
  -l app.kubernetes.io/name=external-secrets -f

# Verify SecretStore status
kubectl get secretstore <name> -n <namespace> -o yaml
```

### Common Causes & Solutions

**1. SecretStore Not Ready**

```bash
# Check SecretStore conditions
kubectl get secretstore vault-backend -n demo -o jsonpath='{.status.conditions}'
```

Solution: Ensure Vault is accessible and authentication is properly configured.

**2. Invalid Vault Path**

Error: `secret not found at path`

Solution: Verify the secret exists in Vault:
```bash
kubectl exec -n vault vault-0 -- vault kv get secret/demo/database
```

**3. Insufficient Vault Permissions**

Error: `permission denied`

Solution: Check Vault policy allows read access:
```bash
kubectl exec -n vault vault-0 -- vault policy read demo-policy
```

Update policy if needed:
```bash
vault policy write demo-policy - <<EOF
path "secret/data/demo/*" {
  capabilities = ["read", "list"]
}
path "secret/metadata/demo/*" {
  capabilities = ["read", "list"]
}
EOF
```

---

## Vault Authentication Failures

### Symptom
ESO controller logs show authentication errors, SecretStore status is not Ready.

### Diagnosis

```bash
# Test Vault login manually from ESO pod
ESO_POD=$(kubectl get pods -n external-secrets-system \
  -l app.kubernetes.io/name=external-secrets -o jsonpath='{.items[0].metadata.name}')

kubectl exec -n external-secrets-system $ESO_POD -- sh -c '
  SA_TOKEN=$(cat /var/run/secrets/kubernetes.io/serviceaccount/token)
  curl -k -X POST https://vault.vault.svc.cluster.local:8200/v1/auth/kubernetes/login \
    -d "{\"jwt\": \"$SA_TOKEN\", \"role\": \"demo\"}"
'
```

### Common Causes & Solutions

**1. Kubernetes Auth Not Configured**

Solution: Configure Kubernetes auth in Vault:
```bash
./vault-config/enable-k8s-auth.sh
```

**2. Invalid Service Account Token**

Error: `invalid service account token`

Solution: Recreate service account token secret:
```bash
kubectl delete secret external-secrets-token -n demo
kubectl apply -f - <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: external-secrets-token
  namespace: demo
  annotations:
    kubernetes.io/service-account.name: external-secrets
type: kubernetes.io/service-account-token
EOF
```

**3. Wrong Role Binding**

Error: `namespace not authorized`

Solution: Verify Vault role bindings:
```bash
kubectl exec -n vault vault-0 -- vault read auth/kubernetes/role/demo
```

Update if namespace or service account is wrong:
```bash
kubectl exec -n vault vault-0 -- vault write auth/kubernetes/role/demo \
  bound_service_account_names=external-secrets \
  bound_service_account_namespaces=demo \
  policies=demo-policy \
  ttl=1h
```

**4. Kubernetes API Server Unreachable**

Error: `failed to validate token with Kubernetes`

Solution: Verify Vault can reach Kubernetes API:
```bash
# From Vault pod
kubectl exec -n vault vault-0 -- sh -c '
  KUBECONFIG=/vault/userconfig/vault-k8s-auth/kubeconfig \
  kubectl get nodes
'
```

---

## Secrets Not Updating After Rotation

### Symptom
Secret rotated in Vault, but Kubernetes Secret still contains old value.

### Diagnosis

```bash
# Check last sync time
kubectl get externalsecret <name> -n <namespace> -o yaml | grep -A 5 status

# Check refresh interval
kubectl get externalsecret <name> -n <namespace> -o yaml | grep refreshInterval

# Force immediate sync
kubectl annotate externalsecret <name> -n <namespace> \
  force-sync=$(date +%s) --overwrite
```

### Common Causes & Solutions

**1. Refresh Interval Too Long**

Solution: Reduce refresh interval for critical secrets:
```yaml
spec:
  refreshInterval: 5m  # Instead of 1h or 24h
```

**2. ESO Controller Lagging**

Solution: Check controller resource usage and logs:
```bash
kubectl top pod -n external-secrets-system
kubectl logs -n external-secrets-system -l app.kubernetes.io/name=external-secrets --tail=100
```

Increase resources if needed:
```yaml
resources:
  requests:
    cpu: 200m
    memory: 256Mi
  limits:
    cpu: 1000m
    memory: 1Gi
```

**3. Vault Caching Issues**

Solution: Verify you're reading latest version:
```bash
# Check secret version
kubectl exec -n vault vault-0 -- vault kv get -version=latest secret/demo/database

# List all versions
kubectl exec -n vault vault-0 -- vault kv metadata get secret/demo/database
```

**4. Application Not Reloading Secrets**

Solution: Applications need to reload environment variables. Options:
- Deploy with Reloader to auto-restart pods on secret changes
- Implement file-based secret mounting with inotify
- Add pod annotation to force restart:
```yaml
template:
  metadata:
    annotations:
      checksum/secret: {{ include (print $.Template.BasePath "/secret.yaml") . | sha256sum }}
```

---

## Performance Issues

### Symptom
Slow secret synchronization, high API call rate to Vault.

### Diagnosis

```bash
# Check sync duration metrics
kubectl exec -n monitoring prometheus-0 -- promtool query instant \
  'http://localhost:9090' \
  'external_secrets_sync_duration_seconds'

# Count ExternalSecrets
kubectl get externalsecret -A --no-headers | wc -l

# Check Vault load
kubectl exec -n vault vault-0 -- vault monitor -log-level=debug
```

### Solutions

**1. Optimize Refresh Intervals**

Implement tiered refresh strategy:
```yaml
# Critical secrets - 15 minutes
spec:
  refreshInterval: 15m

# Important secrets - 1 hour  
spec:
  refreshInterval: 1h

# Static secrets - 24 hours
spec:
  refreshInterval: 24h
```

**2. Use ClusterSecretStore for Shared Secrets**

Instead of SecretStore per namespace:
```yaml
apiVersion: external-secrets.io/v1beta1
kind: ClusterSecretStore
metadata:
  name: vault-backend-cluster
spec:
  provider:
    vault:
      server: "http://vault.vault.svc.cluster.local:8200"
      # ... configuration
```

**3. Scale ESO Controller**

Increase replicas for better distribution:
```bash
helm upgrade external-secrets external-secrets/external-secrets \
  --namespace external-secrets-system \
  --reuse-values \
  --set replicaCount=5
```

**4. Enable Vault Caching**

Configure Vault agent caching if using agent mode.

---

## Certificate/TLS Problems

### Symptom
TLS handshake errors, certificate validation failures.

### Diagnosis

```bash
# Test TLS connection to Vault
kubectl run -it --rm debug --image=curlimages/curl --restart=Never -- \
  curl -v https://vault.vault.svc.cluster.local:8200/v1/sys/health

# Check certificate expiration
kubectl exec -n vault vault-0 -- vault operator key-status
```

### Solutions

**1. Self-Signed Certificate Not Trusted**

Solution: Add CA certificate to ESO controller:
```yaml
spec:
  provider:
    vault:
      server: "https://vault.vault.svc.cluster.local:8200"
      caBundle: <base64-encoded-ca-cert>
      # OR disable verification (NOT for production)
      # caProvider:
      #   type: "Secret"
      #   name: "vault-ca"
      #   key: "ca.crt"
```

**2. Certificate Expired**

Solution: Rotate Vault certificates:
```bash
./scripts/rotate-vault-certs.sh
```

**3. Hostname Mismatch**

Error: `x509: certificate is valid for vault, not vault.vault.svc.cluster.local`

Solution: Regenerate certificate with correct SANs:
```bash
# Include all possible names
openssl req -new -x509 -days 365 \
  -subj "/CN=vault" \
  -addext "subjectAltName=DNS:vault,DNS:vault.vault,DNS:vault.vault.svc,DNS:vault.vault.svc.cluster.local" \
  -keyout vault.key -out vault.crt
```

---

## Quick Reference Commands

### Force Secret Refresh
```bash
kubectl annotate externalsecret <name> -n <namespace> force-sync=$(date +%s) --overwrite
```

### View ESO Controller Logs
```bash
kubectl logs -n external-secrets-system -l app.kubernetes.io/name=external-secrets -f --tail=100
```

### Test Vault Connectivity
```bash
kubectl run -it --rm vault-test --image=hashicorp/vault:latest --restart=Never -- \
  vault status -address=http://vault.vault.svc.cluster.local:8200
```

### Check All ExternalSecret Status
```bash
kubectl get externalsecret -A -o custom-columns=\
NAMESPACE:.metadata.namespace,\
NAME:.metadata.name,\
STORE:.spec.secretStoreRef.name,\
READY:.status.conditions[?(@.type=='Ready')].status,\
MESSAGE:.status.conditions[?(@.type=='Ready')].message
```

### Verify Secret Synchronization
```bash
# Get secret from Vault
kubectl exec -n vault vault-0 -- vault kv get secret/demo/database

# Get corresponding K8s secret
kubectl get secret postgres-creds -n demo -o yaml
```

---

## Getting Help

If issues persist:

1. Enable debug logging in ESO controller:
   ```bash
   kubectl set env deployment/external-secrets -n external-secrets-system LOG_LEVEL=debug
   ```

2. Collect diagnostics:
   ```bash
   ./scripts/collect-diagnostics.sh
   ```

3. Check GitHub issues:
   - [External Secrets Operator Issues](https://github.com/external-secrets/external-secrets/issues)
   - [Vault Issues](https://github.com/hashicorp/vault/issues)

4. Review documentation:
   - [ESO Docs](https://external-secrets.io/)
   - [Vault Docs](https://www.vaultproject.io/docs)
