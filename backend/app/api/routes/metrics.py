from fastapi import APIRouter, Response
from sqlalchemy import func, select
from sqlalchemy.exc import SQLAlchemyError

from app.api.dependencies import AppSettings, DatabaseSession
from app.core.metrics import format_prometheus_text
from app.db.models import AuditEvent, RegisteredModel, Task

router = APIRouter(tags=["observability"])


@router.get("/metrics", include_in_schema=False)
def prometheus_metrics(session: DatabaseSession, settings: AppSettings) -> Response:
    """Internal-only Prometheus metrics endpoint (never exposed via api-ingress)."""
    tasks_by_status: dict[str, int] = {}
    audit_by_type: dict[str, int] = {}
    models_enabled = 0
    last_egress_blocked = 0

    try:
        task_rows = session.execute(
            select(Task.status, func.count(Task.id)).group_by(Task.status)
        ).all()
        tasks_by_status = {str(status): int(count) for status, count in task_rows}

        models_enabled = int(
            session.scalar(
                select(func.count(RegisteredModel.id)).where(RegisteredModel.enabled.is_(True))
            )
            or 0
        )

        audit_rows = session.execute(
            select(AuditEvent.event_type, func.count(AuditEvent.id)).group_by(AuditEvent.event_type)
        ).all()
        audit_by_type = {str(event_type): int(count) for event_type, count in audit_rows}

        latest_probe = session.scalar(
            select(AuditEvent)
            .where(AuditEvent.event_type == "egress_test")
            .order_by(AuditEvent.occurred_at.desc())
            .limit(1)
        )
        if latest_probe is not None and latest_probe.payload.get("status") == "blocked":
            last_egress_blocked = 1
    except SQLAlchemyError:
        pass

    payload = format_prometheus_text(
        egress_enforced=settings.app_egress_enforced,
        last_egress_blocked=last_egress_blocked,
        tasks_by_status=tasks_by_status,
        models_enabled=models_enabled,
        audit_by_type=audit_by_type,
    )
    return Response(content=payload, media_type="text/plain; version=0.0.4; charset=utf-8")
