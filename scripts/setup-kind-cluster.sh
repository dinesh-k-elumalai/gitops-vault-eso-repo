#!/bin/bash
# setup-kind-cluster.sh - Create local Kubernetes cluster with KinD
set -euo pipefail

CLUSTER_NAME="${CLUSTER_NAME:-vault-eso-demo}"
K8S_VERSION="${K8S_VERSION:-v1.28.0}"

echo "🚀 Creating KinD cluster: ${CLUSTER_NAME}"

# Create cluster configuration
cat <<EOF > /tmp/kind-config.yaml
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: ${CLUSTER_NAME}
nodes:
- role: control-plane
  image: kindest/node:${K8S_VERSION}
  extraPortMappings:
  - containerPort: 8200
    hostPort: 8200
    protocol: TCP
  - containerPort: 30080
    hostPort: 30080
    protocol: TCP
- role: worker
  image: kindest/node:${K8S_VERSION}
- role: worker
  image: kindest/node:${K8S_VERSION}
EOF

# Create cluster
kind create cluster --config /tmp/kind-config.yaml

# Wait for cluster to be ready
echo "⏳ Waiting for cluster to be ready..."
kubectl wait --for=condition=Ready nodes --all --timeout=300s

# Create namespaces
echo "📦 Creating namespaces..."
kubectl create namespace vault
kubectl create namespace external-secrets-system
kubectl create namespace demo

# Label nodes for specific workloads
kubectl label nodes ${CLUSTER_NAME}-worker zone=us-east-1a
kubectl label nodes ${CLUSTER_NAME}-worker2 zone=us-east-1b

echo "✅ KinD cluster created successfully!"
echo ""
echo "Next steps:"
echo "  1. Deploy Vault: ./scripts/deploy-vault-dev.sh"
echo "  2. Install ESO: ./scripts/install-eso.sh"
echo "  3. Configure authentication: ./vault-config/enable-k8s-auth.sh"
