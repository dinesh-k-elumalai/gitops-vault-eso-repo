#!/bin/bash
# migrate-sealed-secret.sh - Migrate SealedSecrets to ExternalSecrets + Vault
set -euo pipefail

NAMESPACE=""
DRY_RUN="true"
BACKUP_DIR="./migration-backups"

usage() {
  cat <<EOF
Usage: $0 --namespace <namespace> [--execute]

Migrate SealedSecrets to ExternalSecrets with Vault backend.

Options:
  --namespace <ns>    Namespace containing SealedSecrets
  --execute           Actually perform migration (default: dry-run)
  --help              Show this help message

Example:
  # Dry run (default)
  $0 --namespace production

  # Execute migration
  $0 --namespace production --execute
EOF
  exit 1
}

while [[ $# -gt 0 ]]; do
  case $1 in
    --namespace)
      NAMESPACE="$2"
      shift 2
      ;;
    --execute)
      DRY_RUN="false"
      shift
      ;;
    --help)
      usage
      ;;
    *)
      echo "Unknown option: $1"
      usage
      ;;
  esac
done

if [ -z "$NAMESPACE" ]; then
  echo "Error: --namespace is required"
  usage
fi

echo "🔄 Migrating SealedSecrets in namespace: $NAMESPACE"
echo "Mode: $([ "$DRY_RUN" = "true" ] && echo "DRY RUN" || echo "EXECUTE")"
echo ""

# Create backup directory
mkdir -p "$BACKUP_DIR/$NAMESPACE"

# Get all SealedSecrets in namespace
SEALED_SECRETS=$(kubectl get sealedsecrets -n "$NAMESPACE" -o jsonpath='{.items[*].metadata.name}')

if [ -z "$SEALED_SECRETS" ]; then
  echo "No SealedSecrets found in namespace $NAMESPACE"
  exit 0
fi

echo "Found SealedSecrets: $SEALED_SECRETS"
echo ""

VAULT_POD=$(kubectl get pods -n vault -l app.kubernetes.io/name=vault -o jsonpath='{.items[0].metadata.name}')

for SEALED_SECRET in $SEALED_SECRETS; do
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo "Processing: $SEALED_SECRET"
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

  # Backup SealedSecret
  echo "📦 Creating backup..."
  kubectl get sealedsecret "$SEALED_SECRET" -n "$NAMESPACE" -o yaml > "$BACKUP_DIR/$NAMESPACE/$SEALED_SECRET-sealedsecret.yaml"

  # Get the actual Secret created by SealedSecret
  SECRET_NAME=$(kubectl get sealedsecret "$SEALED_SECRET" -n "$NAMESPACE" -o jsonpath='{.spec.template.metadata.name}')
  
  if [ -z "$SECRET_NAME" ]; then
    SECRET_NAME="$SEALED_SECRET"
  fi

  # Extract secret data
  echo "🔓 Extracting secret data..."
  kubectl get secret "$SECRET_NAME" -n "$NAMESPACE" -o json > "$BACKUP_DIR/$NAMESPACE/$SECRET_NAME-secret.json"

  # Parse secret data
  SECRET_DATA=$(kubectl get secret "$SECRET_NAME" -n "$NAMESPACE" -o jsonpath='{.data}')
  SECRET_KEYS=$(kubectl get secret "$SECRET_NAME" -n "$NAMESPACE" -o jsonpath='{.data}' | jq -r 'keys[]')

  echo "Secret keys: $SECRET_KEYS"

  if [ "$DRY_RUN" = "false" ]; then
    # Write to Vault
    echo "📝 Writing to Vault..."
    VAULT_PATH="secret/$NAMESPACE/$SECRET_NAME"

    # Build vault kv put command
    VAULT_CMD="vault kv put $VAULT_PATH"
    
    for KEY in $SECRET_KEYS; do
      VALUE=$(kubectl get secret "$SECRET_NAME" -n "$NAMESPACE" -o jsonpath="{.data.$KEY}" | base64 -d)
      VAULT_CMD="$VAULT_CMD $KEY=\"$VALUE\""
    done

    # Execute vault command
    kubectl exec -n vault "$VAULT_POD" -- sh -c "$VAULT_CMD"

    # Create ExternalSecret manifest
    echo "📄 Creating ExternalSecret manifest..."
    
    cat > "$BACKUP_DIR/$NAMESPACE/$SECRET_NAME-externalsecret.yaml" <<EOF
apiVersion: external-secrets.io/v1beta1
kind: ExternalSecret
metadata:
  name: $SECRET_NAME
  namespace: $NAMESPACE
  annotations:
    migrated-from: sealedsecret/$SEALED_SECRET
    migration-date: $(date -u +"%Y-%m-%dT%H:%M:%SZ")
spec:
  refreshInterval: 1h
  secretStoreRef:
    name: vault-backend
    kind: SecretStore
  target:
    name: $SECRET_NAME
    creationPolicy: Owner
  data:
EOF

    # Add each key to ExternalSecret
    for KEY in $SECRET_KEYS; do
      cat >> "$BACKUP_DIR/$NAMESPACE/$SECRET_NAME-externalsecret.yaml" <<EOF
  - secretKey: $KEY
    remoteRef:
      key: $NAMESPACE/$SECRET_NAME
      property: $KEY
EOF
    done

    # Apply ExternalSecret
    echo "✅ Applying ExternalSecret..."
    kubectl apply -f "$BACKUP_DIR/$NAMESPACE/$SECRET_NAME-externalsecret.yaml"

    # Wait for ExternalSecret to sync
    echo "⏳ Waiting for ExternalSecret to sync..."
    sleep 10

    # Verify the new secret matches
    echo "🔍 Verifying migration..."
    NEW_SECRET_DATA=$(kubectl get secret "$SECRET_NAME" -n "$NAMESPACE" -o jsonpath='{.data}')
    
    if [ "$SECRET_DATA" = "$NEW_SECRET_DATA" ]; then
      echo "✅ Verification successful! Secrets match."
      
      # Delete SealedSecret (after confirmation)
      read -p "Delete SealedSecret $SEALED_SECRET? (y/N): " -n 1 -r
      echo
      if [[ $REPLY =~ ^[Yy]$ ]]; then
        kubectl delete sealedsecret "$SEALED_SECRET" -n "$NAMESPACE"
        echo "🗑️  Deleted SealedSecret: $SEALED_SECRET"
      else
        echo "⚠️  Keeping SealedSecret for now"
      fi
    else
      echo "❌ Verification failed! Secrets don't match."
      echo "Keeping both SealedSecret and ExternalSecret for manual inspection"
    fi

  else
    echo "🔍 DRY RUN - Would write to Vault: secret/$NAMESPACE/$SECRET_NAME"
    echo "🔍 DRY RUN - Would create ExternalSecret: $SECRET_NAME"
  fi

  echo ""
done

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "Migration Summary"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "Namespace: $NAMESPACE"
echo "Processed: $(echo $SEALED_SECRETS | wc -w) SealedSecrets"
echo "Backups: $BACKUP_DIR/$NAMESPACE/"
echo ""

if [ "$DRY_RUN" = "true" ]; then
  echo "⚠️  This was a DRY RUN. No changes were made."
  echo "Run with --execute to perform actual migration."
else
  echo "✅ Migration completed!"
  echo ""
  echo "Next steps:"
  echo "  1. Verify all applications are working"
  echo "  2. Monitor for 24-48 hours"
  echo "  3. Remove remaining SealedSecrets if everything is stable"
  echo "  4. Update Git repository with new ExternalSecret manifests"
fi
