import base64

import pytest
from app import RunRequest, build_k8s_sandbox_manifests
from fastapi import HTTPException


def test_build_k8s_sandbox_manifests_enforces_restricted_pss() -> None:
    content_b64 = base64.b64encode(b"def test_ok():\n    assert 1 + 1 == 2\n").decode("ascii")
    req = RunRequest(
        command="pytest",
        files=[{"path": "tests/test_sample.py", "content": content_b64}],
        timeout_seconds=30,
        memory_mb=256,
        cpu_count=1.0,
        pids_limit=64,
        max_output_bytes=10000,
    )
    cm, job = build_k8s_sandbox_manifests(req, "abc123")

    assert cm["metadata"]["name"] == "sovereign-sandbox-in-abc123"
    assert "file-0" in cm["binaryData"]
    assert "ready" in cm["binaryData"]

    pod_spec = job["spec"]["template"]["spec"]
    assert pod_spec["automountServiceAccountToken"] is False
    assert pod_spec["securityContext"]["runAsNonRoot"] is True
    assert pod_spec["securityContext"]["runAsUser"] == 65532
    assert pod_spec["securityContext"]["seccompProfile"]["type"] == "RuntimeDefault"

    container = pod_spec["containers"][0]
    assert container["securityContext"]["readOnlyRootFilesystem"] is True
    assert container["securityContext"]["allowPrivilegeEscalation"] is False
    assert container["securityContext"]["capabilities"]["drop"] == ["ALL"]
    assert container["resources"]["limits"]["memory"] == "256Mi"


def test_build_k8s_sandbox_manifests_rejects_oversized_configmap() -> None:
    huge = base64.b64encode(b"x" * (950 * 1024)).decode("ascii")
    req = RunRequest(
        command="compile",
        files=[{"path": "big.py", "content": huge}],
        timeout_seconds=10,
        memory_mb=128,
        cpu_count=0.5,
        pids_limit=32,
        max_output_bytes=5000,
    )
    with pytest.raises(HTTPException) as exc:
        build_k8s_sandbox_manifests(req, "toobig")
    assert exc.value.status_code == 413
