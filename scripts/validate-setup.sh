#!/bin/bash
# validate-setup.sh - Validate ESO + Vault installation
set -euo pipefail

echo "🔍 Validating GitOps Vault + ESO Setup"
echo "========================================"
echo ""

ERRORS=0
WARNINGS=0

# Color codes
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

check_pass() {
  echo -e "${GREEN}✓${NC} $1"
}

check_fail() {
  echo -e "${RED}✗${NC} $1"
  ((ERRORS++))
}

check_warn() {
  echo -e "${YELLOW}⚠${NC} $1"
  ((WARNINGS++))
}

# Check Kubernetes cluster
echo "Checking Kubernetes cluster..."
if kubectl cluster-info &>/dev/null; then
  check_pass "Kubernetes cluster is accessible"
else
  check_fail "Cannot connect to Kubernetes cluster"
  exit 1
fi

# Check namespaces
echo ""
echo "Checking namespaces..."
for ns in vault external-secrets-system demo; do
  if kubectl get namespace $ns &>/dev/null; then
    check_pass "Namespace $ns exists"
  else
    check_fail "Namespace $ns does not exist"
  fi
done

# Check Vault deployment
echo ""
echo "Checking Vault..."
if kubectl get pods -n vault -l app.kubernetes.io/name=vault &>/dev/null; then
  VAULT_PODS=$(kubectl get pods -n vault -l app.kubernetes.io/name=vault --no-headers 2>/dev/null | wc -l)
  if [ "$VAULT_PODS" -gt 0 ]; then
    check_pass "Vault pods are running ($VAULT_PODS found)"
    
    # Check if Vault is unsealed
    VAULT_POD=$(kubectl get pods -n vault -l app.kubernetes.io/name=vault -o jsonpath='{.items[0].metadata.name}')
    if kubectl exec -n vault $VAULT_POD -- vault status &>/dev/null; then
      check_pass "Vault is unsealed and accessible"
    else
      check_warn "Vault may be sealed or not initialized"
    fi
  else
    check_fail "No Vault pods found"
  fi
else
  check_fail "Vault is not deployed"
fi

# Check ESO deployment
echo ""
echo "Checking External Secrets Operator..."
if kubectl get deployment -n external-secrets-system -l app.kubernetes.io/name=external-secrets &>/dev/null; then
  ESO_READY=$(kubectl get deployment -n external-secrets-system -l app.kubernetes.io/name=external-secrets -o jsonpath='{.items[0].status.readyReplicas}' 2>/dev/null || echo "0")
  ESO_DESIRED=$(kubectl get deployment -n external-secrets-system -l app.kubernetes.io/name=external-secrets -o jsonpath='{.items[0].status.replicas}' 2>/dev/null || echo "0")
  
  if [ "$ESO_READY" -eq "$ESO_DESIRED" ] && [ "$ESO_READY" -gt 0 ]; then
    check_pass "ESO controller is running ($ESO_READY/$ESO_DESIRED replicas ready)"
  else
    check_fail "ESO controller not ready ($ESO_READY/$ESO_DESIRED replicas ready)"
  fi
else
  check_fail "External Secrets Operator is not deployed"
fi

# Check CRDs
echo ""
echo "Checking CRDs..."
for crd in externalsecrets.external-secrets.io secretstores.external-secrets.io clustersecretstores.external-secrets.io; do
  if kubectl get crd $crd &>/dev/null; then
    check_pass "CRD $crd exists"
  else
    check_fail "CRD $crd not found"
  fi
done

# Check Vault Kubernetes auth
echo ""
echo "Checking Vault authentication..."
if [ "$VAULT_PODS" -gt 0 ]; then
  VAULT_POD=$(kubectl get pods -n vault -l app.kubernetes.io/name=vault -o jsonpath='{.items[0].metadata.name}')
  
  if kubectl exec -n vault $VAULT_POD -- vault auth list 2>/dev/null | grep -q kubernetes; then
    check_pass "Vault Kubernetes auth method is enabled"
  else
    check_warn "Vault Kubernetes auth method not enabled"
  fi
  
  # Check if demo role exists
  if kubectl exec -n vault $VAULT_POD -- vault read auth/kubernetes/role/demo &>/dev/null; then
    check_pass "Vault role 'demo' exists"
  else
    check_warn "Vault role 'demo' not found"
  fi
fi

# Check SecretStore
echo ""
echo "Checking SecretStore..."
if kubectl get secretstore -n demo vault-backend &>/dev/null; then
  check_pass "SecretStore 'vault-backend' exists in demo namespace"
  
  # Check SecretStore status
  SECRETSTORE_READY=$(kubectl get secretstore -n demo vault-backend -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || echo "Unknown")
  if [ "$SECRETSTORE_READY" = "True" ]; then
    check_pass "SecretStore is Ready"
  else
    check_warn "SecretStore is not Ready (status: $SECRETSTORE_READY)"
  fi
else
  check_warn "SecretStore 'vault-backend' not found in demo namespace"
fi

# Check ExternalSecrets
echo ""
echo "Checking ExternalSecrets..."
EXTERNALSECRETS=$(kubectl get externalsecret -n demo --no-headers 2>/dev/null | wc -l)
if [ "$EXTERNALSECRETS" -gt 0 ]; then
  check_pass "Found $EXTERNALSECRETS ExternalSecret(s) in demo namespace"
  
  # Check their status
  kubectl get externalsecret -n demo --no-headers 2>/dev/null | while read name rest; do
    STATUS=$(kubectl get externalsecret -n demo $name -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || echo "Unknown")
    if [ "$STATUS" = "True" ]; then
      check_pass "ExternalSecret '$name' is Ready"
    else
      check_warn "ExternalSecret '$name' is not Ready (status: $STATUS)"
    fi
  done
else
  check_warn "No ExternalSecrets found in demo namespace"
fi

# Check if secrets were created
echo ""
echo "Checking synced Kubernetes Secrets..."
SYNCED_SECRETS=$(kubectl get secret -n demo -l created-by=external-secrets-operator --no-headers 2>/dev/null | wc -l)
if [ "$SYNCED_SECRETS" -gt 0 ]; then
  check_pass "Found $SYNCED_SECRETS secret(s) created by ESO"
else
  check_warn "No secrets created by ESO found"
fi

# Summary
echo ""
echo "========================================"
echo "Validation Summary"
echo "========================================"
echo ""

if [ $ERRORS -eq 0 ] && [ $WARNINGS -eq 0 ]; then
  echo -e "${GREEN}✓ All checks passed!${NC}"
  echo ""
  echo "Your GitOps Vault + ESO setup is working correctly."
  exit 0
elif [ $ERRORS -eq 0 ]; then
  echo -e "${YELLOW}⚠ Validation completed with $WARNINGS warning(s)${NC}"
  echo ""
  echo "Setup is functional but some optional components may need attention."
  exit 0
else
  echo -e "${RED}✗ Validation failed with $ERRORS error(s) and $WARNINGS warning(s)${NC}"
  echo ""
  echo "Please review the errors above and refer to the troubleshooting guide:"
  echo "  docs/troubleshooting.md"
  exit 1
fi
