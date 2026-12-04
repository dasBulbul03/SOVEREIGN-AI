# SOVEREIGN-AI LGTM Observability, Trivy Operator & OpenCost FinOps

Deploy the monitoring stack onto any `k3d`, `kind`, or AWS `k3s` cluster:

```bash
kubectl apply -k deploy/k8s/overlays/local-k3d
kubectl apply -k deploy/monitoring
```

Install **Trivy Operator** (exports `trivy_image_vulnerabilities` directly into Prometheus/Grafana):

```bash
helm repo add aqua https://aquasecurity.github.io/helm-charts
helm repo update
helm upgrade --install trivy-operator aqua/trivy-operator \
  --namespace trivy-system --create-namespace \
  --set="trivy.ignoreUnfixed=true" \
  --set="serviceMonitor.enabled=false"
```

Open **Grafana** locally:

```bash
kubectl -n monitoring port-forward svc/grafana 3001:3000
# Login: admin / admin (change immediately outside local testing)
```

Pre-provisioned dashboards:
1. `SOVEREIGN-AI — Golden Signals & Logs` (Prometheus + Loki)
2. `SOVEREIGN-AI — DevSecOps & Sovereignty Posture` (Egress enforcement + Trivy CVEs + Audit events)
3. `SOVEREIGN-AI — FinOps Cluster Allocation` (OpenCost namespace cost & CPU allocation)
