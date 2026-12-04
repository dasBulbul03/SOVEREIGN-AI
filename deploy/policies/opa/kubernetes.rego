package sovereign.kubernetes

import rego.v1

# 1. Never allow docker.sock or hostPath mounts inside sovereign-* workloads
deny contains msg if {
  input.kind in ["Deployment", "StatefulSet", "DaemonSet", "Job"]
  startswith(input.metadata.namespace, "sovereign-")
  some vol in object.get(input.spec.template.spec, "volumes", [])
  vol.hostPath
  msg := sprintf("%s/%s mounts forbidden hostPath (%s)", [input.kind, input.metadata.name, vol.hostPath.path])
}

# 2. Never allow :latest tags in SOVEREIGN-AI application tiers
deny contains msg if {
  input.kind in ["Deployment", "StatefulSet"]
  startswith(input.metadata.namespace, "sovereign-")
  some c in input.spec.template.spec.containers
  endswith(c.image, ":latest")
  msg := sprintf("%s/%s container %s uses mutable :latest tag", [input.kind, input.metadata.name, c.name])
}

# 3. Require readOnlyRootFilesystem on network/sandbox boundary services
boundary_services := {"api-ingress", "api-worker", "ollama-gateway", "sandbox-runner", "frontend"}

deny contains msg if {
  input.kind == "Deployment"
  input.metadata.name in boundary_services
  some c in input.spec.template.spec.containers
  not c.securityContext.readOnlyRootFilesystem
  msg := sprintf("Boundary deployment %s container %s must set readOnlyRootFilesystem=true", [input.metadata.name, c.name])
}

# 4. Require memory limits on all SOVEREIGN-AI workloads (FinOps governance)
deny contains msg if {
  input.kind in ["Deployment", "StatefulSet"]
  startswith(input.metadata.namespace, "sovereign-")
  some c in input.spec.template.spec.containers
  not c.resources.limits.memory
  msg := sprintf("%s/%s container %s is missing resources.limits.memory", [input.kind, input.metadata.name, c.name])
}
