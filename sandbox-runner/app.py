import base64
import hmac
import io
import os
import re
import tarfile
import time
import uuid
from contextlib import suppress
from pathlib import Path, PurePosixPath
from typing import Any

import docker
import requests
from docker.errors import DockerException
from fastapi import FastAPI, Header, HTTPException
from pydantic import BaseModel, ConfigDict, Field, field_validator

app = FastAPI(title="SOVEREIGN AI Sandbox Controller", docs_url=None, redoc_url=None)
TOKEN = os.environ.get("SANDBOX_RUNNER_TOKEN", "sandbox-dev-token")
IMAGE = os.environ.get("SANDBOX_IMAGE", "sovereignforge-sandbox-python:day4")
BACKEND = os.environ.get("SANDBOX_BACKEND", "docker").strip().lower()
K8S_NAMESPACE = os.environ.get("SANDBOX_K8S_NAMESPACE", "sovereign-sandbox")
K8S_API = os.environ.get("KUBERNETES_API_URL", "https://kubernetes.default.svc").rstrip("/")
K8S_TOKEN_PATH = Path("/var/run/secrets/kubernetes.io/serviceaccount/token")
K8S_CA_PATH = Path("/var/run/secrets/kubernetes.io/serviceaccount/ca.crt")
MAX_FILES = 200
MAX_INPUT_BYTES = 10 * 1024 * 1024
MAX_K8S_CONFIGMAP_BYTES = 900 * 1024
COMMANDS = {
    "pytest": ["python", "-m", "pytest", "-q"],
    "unittest": ["python", "-m", "unittest", "discover", "-v"],
    "compile": [
        "python",
        "-c",
        (
            "from pathlib import Path\n"
            "paths=sorted(Path('.').rglob('*.py'))\n"
            "for path in paths:\n"
            " compile(path.read_text(encoding='utf-8'), str(path), 'exec')\n"
            "print(f'Syntax verified: {len(paths)} Python file(s)')"
        ),
    ],
    "run": [
        "python",
        "-c",
        (
            "from pathlib import Path\n"
            "import runpy\n"
            "paths=sorted(Path('/work').rglob('*.py'))\n"
            "assert len(paths) == 1, 'standalone execution requires exactly one Python file'\n"
            "runpy.run_path(str(paths[0]), run_name='__main__')"
        ),
    ],
    "network_probe": [
        "python",
        "-c",
        (
            "import urllib.request\n"
            "try:\n urllib.request.urlopen('https://example.com', timeout=3)\n"
            "except Exception as exc:\n"
            " print('EGRESS_BLOCKED:'+type(exc).__name__); raise SystemExit(0)\n"
            "print('EGRESS_AVAILABLE'); raise SystemExit(9)"
        ),
    ],
    "timeout_probe": ["python", "-c", "import time; time.sleep(30)"],
}


class InputFile(BaseModel):
    model_config = ConfigDict(extra="forbid")
    path: str = Field(min_length=1, max_length=500)
    content: str

    @field_validator("path")
    @classmethod
    def safe_path(cls, value: str) -> str:
        path = PurePosixPath(value)
        if path.is_absolute() or ".." in path.parts or any(not part for part in path.parts):
            raise ValueError("unsafe path")
        if re.search(r"[\x00-\x1f]", value):
            raise ValueError("unsafe path")
        return value


class RunRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    command: str
    files: list[InputFile] = Field(min_length=1, max_length=MAX_FILES)
    timeout_seconds: int = Field(ge=2, le=120)
    memory_mb: int = Field(ge=64, le=512)
    cpu_count: float = Field(ge=0.25, le=2)
    pids_limit: int = Field(ge=16, le=128)
    max_output_bytes: int = Field(ge=1_000, le=500_000)

    @field_validator("command")
    @classmethod
    def known_command(cls, value: str) -> str:
        if value not in COMMANDS:
            raise ValueError("command is not allowlisted")
        return value


def container_options(request: RunRequest, volume_name: str) -> dict[str, object]:
    return {
        "image": IMAGE,
        "command": COMMANDS[request.command],
        "working_dir": "/tmp" if request.command == "run" else "/work",
        "network_mode": "none",
        "network_disabled": True,
        "user": "65532:65532",
        "read_only": True,
        "mem_limit": f"{request.memory_mb}m",
        "nano_cpus": int(request.cpu_count * 1_000_000_000),
        "pids_limit": request.pids_limit,
        "cap_drop": ["ALL"],
        "security_opt": ["no-new-privileges:true"],
        "tmpfs": {"/tmp": "rw,noexec,nosuid,size=32m"},
        "volumes": {volume_name: {"bind": "/work", "mode": "ro"}},
        "environment": {
            "PYTHONDONTWRITEBYTECODE": "1",
            "HOME": "/tmp",
            "SANDBOX_CWD": "/tmp" if request.command == "run" else "/work",
        },
        "labels": {"sovereign-ai.sandbox": "day4"},
        "detach": True,
        "stdin_open": False,
        "tty": False,
    }


def input_archive(files: list[InputFile]) -> bytes:
    stream = io.BytesIO()
    total = 0
    with tarfile.open(fileobj=stream, mode="w") as archive:
        for item in files:
            try:
                content = base64.b64decode(item.content, validate=True)
            except ValueError as exc:
                raise HTTPException(422, "Invalid file encoding") from exc
            total += len(content)
            if total > MAX_INPUT_BYTES:
                raise HTTPException(413, "Sandbox input is too large")
            info = tarfile.TarInfo(item.path)
            info.size = len(content)
            info.mode = 0o444
            info.uid = info.gid = 65532
            info.mtime = 0
            archive.addfile(info, io.BytesIO(content))
        ready = b"ready\n"
        info = tarfile.TarInfo(".sovereign-ready")
        info.size = len(ready)
        info.mode = 0o444
        info.uid = info.gid = 65532
        info.mtime = 0
        archive.addfile(info, io.BytesIO(ready))
    return stream.getvalue()


def bounded_output(content: bytes, limit: int) -> tuple[str, bool]:
    truncated = len(content) > limit
    return content[:limit].decode("utf-8", errors="replace"), truncated


def _k8s_auth() -> tuple[dict[str, str], str | bool]:
    if not K8S_TOKEN_PATH.is_file():
        raise HTTPException(503, "Kubernetes ServiceAccount token unavailable")
    token = K8S_TOKEN_PATH.read_text(encoding="utf-8").strip()
    verify: str | bool = str(K8S_CA_PATH) if K8S_CA_PATH.is_file() else True
    return {"Authorization": f"Bearer {token}", "Content-Type": "application/json"}, verify


def build_k8s_sandbox_manifests(
    request: RunRequest, run_id: str
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Build an immutable ConfigMap + PSS-restricted Kubernetes Job without docker.sock."""
    binary_data: dict[str, str] = {}
    items: list[dict[str, str]] = []
    total = 0
    for idx, item in enumerate(request.files):
        try:
            decoded = base64.b64decode(item.content, validate=True)
        except ValueError as exc:
            raise HTTPException(422, "Invalid file encoding") from exc
        total += len(decoded)
        if total > MAX_K8S_CONFIGMAP_BYTES:
            raise HTTPException(413, "Sandbox input exceeds Kubernetes ConfigMap limit")
        key = f"file-{idx}"
        binary_data[key] = base64.b64encode(decoded).decode("ascii")
        items.append({"key": key, "path": item.path})

    binary_data["ready"] = base64.b64encode(b"ready\n").decode("ascii")
    items.append({"key": "ready", "path": ".sovereign-ready"})

    cm_name = f"sovereign-sandbox-in-{run_id}"
    job_name = f"sovereign-sandbox-{run_id}"
    cpu_millicores = f"{int(request.cpu_count * 1000)}m"
    mem_limit = f"{request.memory_mb}Mi"
    work_cwd = "/tmp" if request.command == "run" else "/work"

    configmap = {
        "apiVersion": "v1",
        "kind": "ConfigMap",
        "metadata": {
            "name": cm_name,
            "namespace": K8S_NAMESPACE,
            "labels": {"sovereign-ai.sandbox": "k8s-job", "run-id": run_id},
        },
        "binaryData": binary_data,
    }

    job = {
        "apiVersion": "batch/v1",
        "kind": "Job",
        "metadata": {
            "name": job_name,
            "namespace": K8S_NAMESPACE,
            "labels": {"sovereign-ai.sandbox": "k8s-job", "run-id": run_id},
        },
        "spec": {
            "backoffLimit": 0,
            "activeDeadlineSeconds": request.timeout_seconds,
            "ttlSecondsAfterFinished": 60,
            "template": {
                "metadata": {
                    "labels": {"sovereign-ai.sandbox": "k8s-job", "run-id": run_id},
                },
                "spec": {
                    "restartPolicy": "Never",
                    "automountServiceAccountToken": False,
                    "securityContext": {
                        "runAsNonRoot": True,
                        "runAsUser": 65532,
                        "runAsGroup": 65532,
                        "fsGroup": 65532,
                        "seccompProfile": {"type": "RuntimeDefault"},
                    },
                    "containers": [
                        {
                            "name": "sandbox",
                            "image": IMAGE,
                            "args": COMMANDS[request.command],
                            "workingDir": work_cwd,
                            "env": [
                                {"name": "PYTHONDONTWRITEBYTECODE", "value": "1"},
                                {"name": "HOME", "value": "/tmp"},
                                {"name": "SANDBOX_CWD", "value": work_cwd},
                            ],
                            "securityContext": {
                                "allowPrivilegeEscalation": False,
                                "readOnlyRootFilesystem": True,
                                "capabilities": {"drop": ["ALL"]},
                            },
                            "resources": {
                                "requests": {"cpu": "100m", "memory": "64Mi"},
                                "limits": {"cpu": cpu_millicores, "memory": mem_limit},
                            },
                            "volumeMounts": [
                                {"name": "work", "mountPath": "/work", "readOnly": True},
                                {"name": "tmp", "mountPath": "/tmp"},
                            ],
                        }
                    ],
                    "volumes": [
                        {
                            "name": "work",
                            "configMap": {
                                "name": cm_name,
                                "defaultMode": 0o444,
                                "items": items,
                            },
                        },
                        {
                            "name": "tmp",
                            "emptyDir": {"sizeLimit": "32Mi"},
                        },
                    ],
                },
            },
        },
    }
    return configmap, job


def run_in_kubernetes(request: RunRequest) -> dict[str, object]:
    headers, verify = _k8s_auth()
    run_id = uuid.uuid4().hex[:12]
    configmap, job = build_k8s_sandbox_manifests(request, run_id)
    cm_name = configmap["metadata"]["name"]
    job_name = job["metadata"]["name"]
    started = time.perf_counter()
    timed_out = False

    try:
        cm_resp = requests.post(
            f"{K8S_API}/api/v1/namespaces/{K8S_NAMESPACE}/configmaps",
            headers=headers,
            json=configmap,
            verify=verify,
            timeout=10,
        )
        cm_resp.raise_for_status()

        job_resp = requests.post(
            f"{K8S_API}/apis/batch/v1/namespaces/{K8S_NAMESPACE}/jobs",
            headers=headers,
            json=job,
            verify=verify,
            timeout=10,
        )
        job_resp.raise_for_status()

        deadline = time.monotonic() + request.timeout_seconds + 15
        pod_name: str | None = None
        exit_code: int | None = None
        status = "timed_out"

        while time.monotonic() < deadline:
            pods_resp = requests.get(
                f"{K8S_API}/api/v1/namespaces/{K8S_NAMESPACE}/pods",
                headers=headers,
                params={"labelSelector": f"job-name={job_name}"},
                verify=verify,
                timeout=5,
            )
            pods_resp.raise_for_status()
            pods = pods_resp.json().get("items", [])
            if pods:
                pod = pods[0]
                pod_name = pod["metadata"]["name"]
                pod_status = pod.get("status", {})
                phase = pod_status.get("phase")
                if phase in {"Succeeded", "Failed"}:
                    statuses = pod_status.get("containerStatuses", [])
                    terminated = statuses[0].get("state", {}).get("terminated", {}) if statuses else {}
                    if terminated.get("reason") == "DeadlineExceeded":
                        timed_out = True
                        status = "timed_out"
                        exit_code = None
                    else:
                        exit_code = int(terminated.get("exitCode", 0 if phase == "Succeeded" else 1))
                        status = "completed"
                    break
            time.sleep(0.25)
        else:
            timed_out = True
            status = "timed_out"

        logs_raw = b""
        if pod_name:
            log_resp = requests.get(
                f"{K8S_API}/api/v1/namespaces/{K8S_NAMESPACE}/pods/{pod_name}/log",
                headers=headers,
                verify=verify,
                timeout=5,
            )
            if log_resp.ok:
                logs_raw = log_resp.content

        stdout, truncated = bounded_output(logs_raw, request.max_output_bytes)
        return {
            "status": status,
            "command": request.command,
            "exit_code": exit_code,
            "stdout": stdout,
            "stderr": "",
            "duration_ms": int((time.perf_counter() - started) * 1000),
            "timed_out": timed_out,
            "output_truncated": truncated,
            "network_mode": "k8s-networkpolicy-none",
            "container_id": f"{K8S_NAMESPACE}/{job_name}",
        }
    except requests.RequestException as exc:
        raise HTTPException(503, "Kubernetes sandbox execution failed") from exc
    finally:
        with suppress(requests.RequestException):
            requests.delete(
                f"{K8S_API}/apis/batch/v1/namespaces/{K8S_NAMESPACE}/jobs/{job_name}",
                headers=headers,
                params={"propagationPolicy": "Background"},
                verify=verify,
                timeout=5,
            )
        with suppress(requests.RequestException):
            requests.delete(
                f"{K8S_API}/api/v1/namespaces/{K8S_NAMESPACE}/configmaps/{cm_name}",
                headers=headers,
                verify=verify,
                timeout=5,
            )


def run_in_docker(request: RunRequest) -> dict[str, object]:
    client = docker.from_env()
    container = None
    materializer = None
    volume = None
    started = time.perf_counter()
    timed_out = False
    try:
        volume = client.volumes.create(
            name=f"sovereign-sandbox-{uuid.uuid4().hex}",
            labels={"sovereign-ai.sandbox": "day4"},
        )
        materializer = client.containers.create(
            image=IMAGE,
            entrypoint=["sleep"],
            command=["30"],
            network_mode="none",
            network_disabled=True,
            cap_drop=["ALL"],
            security_opt=["no-new-privileges:true"],
            volumes={volume.name: {"bind": "/work", "mode": "rw"}},
            labels={"sovereign-ai.materializer": "day4"},
        )
        materializer.start()
        if not materializer.put_archive("/work", input_archive(request.files)):
            raise HTTPException(500, "Could not materialize sandbox input")
        materializer.remove(force=True)
        materializer = None

        options = container_options(request, volume.name)
        options["name"] = f"sovereign-sandbox-{uuid.uuid4().hex[:12]}"
        container = client.containers.create(**options)
        container.start()
        try:
            wait_result = container.wait(timeout=request.timeout_seconds)
            exit_code = int(wait_result.get("StatusCode", 1))
            status = "completed"
        except (requests.exceptions.ReadTimeout, requests.exceptions.ConnectionError):
            timed_out = True
            status = "timed_out"
            exit_code = None
            container.kill()
        stdout_raw = container.logs(stdout=True, stderr=False)
        stderr_raw = container.logs(stdout=False, stderr=True)
        stdout, stdout_truncated = bounded_output(stdout_raw, request.max_output_bytes)
        stderr, stderr_truncated = bounded_output(stderr_raw, request.max_output_bytes)
        return {
            "status": status,
            "command": request.command,
            "exit_code": exit_code,
            "stdout": stdout,
            "stderr": stderr,
            "duration_ms": int((time.perf_counter() - started) * 1000),
            "timed_out": timed_out,
            "output_truncated": stdout_truncated or stderr_truncated,
            "network_mode": "none",
            "container_id": container.id,
        }
    except DockerException as exc:
        raise HTTPException(503, "Sandbox execution failed") from exc
    finally:
        if materializer is not None:
            with suppress(DockerException):
                materializer.remove(force=True)
        if container is not None:
            with suppress(DockerException):
                container.remove(force=True)
        if volume is not None:
            with suppress(DockerException):
                volume.remove(force=True)


@app.get("/health")
def health() -> dict[str, str]:
    if BACKEND == "kubernetes":
        headers, verify = _k8s_auth()
        try:
            resp = requests.get(
                f"{K8S_API}/apis/batch/v1/namespaces/{K8S_NAMESPACE}/jobs",
                headers=headers,
                params={"limit": 1},
                verify=verify,
                timeout=3,
            )
            resp.raise_for_status()
            return {"status": "ready", "backend": "kubernetes", "sandbox_image": IMAGE}
        except requests.RequestException as exc:
            raise HTTPException(503, "Kubernetes sandbox namespace unavailable") from exc
    try:
        docker.from_env().ping()
        return {"status": "ready", "backend": "docker", "sandbox_image": IMAGE}
    except DockerException as exc:
        raise HTTPException(503, "Docker engine unavailable") from exc


@app.post("/v1/run")
def run(request: RunRequest, x_sandbox_token: str = Header(default="")) -> dict[str, object]:
    if not hmac.compare_digest(x_sandbox_token, TOKEN):
        raise HTTPException(401, "Unauthorized")
    if BACKEND == "kubernetes":
        return run_in_kubernetes(request)
    return run_in_docker(request)
