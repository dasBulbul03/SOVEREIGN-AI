from collections import defaultdict
from threading import Lock

LATENCY_BUCKETS: tuple[float, ...] = (0.01, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0)


def _escape_label(value: str) -> str:
    return value.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def _normalize_path(path: str) -> str:
    """Keep metric cardinality bounded by collapsing UUID/ID segments."""
    parts = path.split("/")
    normalized: list[str] = []
    for part in parts:
        if (len(part) >= 32 and "-" in part) or part.isdigit():
            normalized.append("{id}")
        else:
            normalized.append(part)
    return "/".join(normalized)


class MetricsRegistry:
    """Thread-safe in-memory Prometheus metrics collector for the FastAPI runtime."""

    def __init__(self) -> None:
        self._lock = Lock()
        self._request_counts: dict[tuple[str, str, int], int] = defaultdict(int)
        self._latency_buckets: dict[tuple[str, str, float], int] = defaultdict(int)
        self._latency_sum: dict[tuple[str, str], float] = defaultdict(float)
        self._latency_count: dict[tuple[str, str], int] = defaultdict(int)

    def observe_http(
        self, method: str, path: str, status_code: int, duration_seconds: float
    ) -> None:
        norm_path = _normalize_path(path)
        with self._lock:
            self._request_counts[(method, norm_path, status_code)] += 1
            self._latency_sum[(method, norm_path)] += duration_seconds
            self._latency_count[(method, norm_path)] += 1
            for bound in LATENCY_BUCKETS:
                if duration_seconds <= bound:
                    self._latency_buckets[(method, norm_path, bound)] += 1

    def snapshot(
        self,
    ) -> tuple[
        dict[tuple[str, str, int], int],
        dict[tuple[str, str, float], int],
        dict[tuple[str, str], float],
        dict[tuple[str, str], int],
    ]:
        with self._lock:
            return (
                dict(self._request_counts),
                dict(self._latency_buckets),
                dict(self._latency_sum),
                dict(self._latency_count),
            )


metrics_registry = MetricsRegistry()


def format_prometheus_text(
    *,
    egress_enforced: bool,
    last_egress_blocked: int,
    tasks_by_status: dict[str, int],
    models_enabled: int,
    audit_by_type: dict[str, int],
) -> str:
    req_counts, buckets, lat_sum, lat_count = metrics_registry.snapshot()
    lines: list[str] = [
        "# HELP sovereign_http_requests_total Total HTTP requests handled by api-worker.",
        "# TYPE sovereign_http_requests_total counter",
    ]
    for (method, path, status), count in sorted(req_counts.items()):
        lines.append(
            f'sovereign_http_requests_total{{method="{_escape_label(method)}",'
            f'path="{_escape_label(path)}",status="{status}"}} {count}'
        )

    lines.extend(
        [
            "# HELP sovereign_http_request_duration_seconds HTTP request latency in seconds.",
            "# TYPE sovereign_http_request_duration_seconds histogram",
        ]
    )
    for (method, path), total_count in sorted(lat_count.items()):
        m = _escape_label(method)
        p = _escape_label(path)
        for bound in LATENCY_BUCKETS:
            b_count = buckets.get((method, path, bound), 0)
            lines.append(
                f'sovereign_http_request_duration_seconds_bucket{{method="{m}",'
                f'path="{p}",le="{bound}"}} {b_count}'
            )
        lines.append(
            f'sovereign_http_request_duration_seconds_bucket{{method="{m}",'
            f'path="{p}",le="+Inf"}} {total_count}'
        )
        lines.append(
            f'sovereign_http_request_duration_seconds_sum{{method="{m}",'
            f'path="{p}"}} {lat_sum.get((method, path), 0.0):.6f}'
        )
        lines.append(
            f'sovereign_http_request_duration_seconds_count{{method="{m}",'
            f'path="{p}"}} {total_count}'
        )

    lines.extend(
        [
            "# HELP sovereign_egress_enforced Outbound internet egress enforcement active (1=yes).",
            "# TYPE sovereign_egress_enforced gauge",
            f"sovereign_egress_enforced {1 if egress_enforced else 0}",
            "# HELP sovereign_last_egress_probe_blocked Result of latest egress probe (1=blocked).",
            "# TYPE sovereign_last_egress_probe_blocked gauge",
            f"sovereign_last_egress_probe_blocked {last_egress_blocked}",
            "# HELP sovereign_models_enabled_total Number of enabled local models in registry.",
            "# TYPE sovereign_models_enabled_total gauge",
            f"sovereign_models_enabled_total {models_enabled}",
            "# HELP sovereign_tasks_by_status Durable tasks grouped by execution status.",
            "# TYPE sovereign_tasks_by_status gauge",
        ]
    )
    for task_status, count in sorted(tasks_by_status.items()):
        lines.append(
            f'sovereign_tasks_by_status{{status="{_escape_label(task_status)}"}} {count}'
        )

    lines.extend(
        [
            "# HELP sovereign_audit_events_by_type Security and audit events grouped by type.",
            "# TYPE sovereign_audit_events_by_type counter",
        ]
    )
    for event_type, count in sorted(audit_by_type.items()):
        lines.append(
            f'sovereign_audit_events_by_type{{event_type="{_escape_label(event_type)}"}} {count}'
        )

    return "\n".join(lines) + "\n"
