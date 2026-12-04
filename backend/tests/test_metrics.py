from collections.abc import Generator

import httpx
import pytest
from sqlalchemy import create_engine
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

from app.api.dependencies import get_settings
from app.core.config import Settings
from app.db.base import Base
from app.db.session import get_db
from app.ingress_gateway import app as ingress_app
from app.main import app


@pytest.fixture
def metrics_client() -> Generator[httpx.ASGITransport, None, None]:
    engine = create_engine(
        "sqlite+pysqlite://",
        connect_args={"check_same_thread": False},
        poolclass=StaticPool,
    )
    testing_session = sessionmaker(bind=engine, expire_on_commit=False)
    Base.metadata.create_all(engine)

    def override_db() -> Generator[Session, None, None]:
        with testing_session() as session:
            yield session

    app.dependency_overrides[get_db] = override_db
    app.dependency_overrides[get_settings] = lambda: Settings(app_egress_enforced=True)
    try:
        yield httpx.ASGITransport(app=app)
    finally:
        app.dependency_overrides.clear()
        Base.metadata.drop_all(engine)
        engine.dispose()


@pytest.mark.asyncio
async def test_metrics_endpoint_exposes_prometheus_format(
    metrics_client: httpx.ASGITransport,
) -> None:
    async with httpx.AsyncClient(transport=metrics_client, base_url="http://test") as client:
        health_resp = await client.get("/api/v1/health")
        assert health_resp.status_code == 200
        metrics_resp = await client.get("/metrics")

    assert metrics_resp.status_code == 200
    assert "text/plain" in metrics_resp.headers["content-type"]
    body = metrics_resp.text
    assert "sovereign_egress_enforced 1" in body
    assert 'sovereign_http_requests_total{method="GET",path="/api/v1/health",status="200"}' in body


@pytest.mark.asyncio
async def test_metrics_is_not_exposed_via_ingress_gateway() -> None:
    transport = httpx.ASGITransport(app=ingress_app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        response = await client.get("/metrics")
    assert response.status_code == 404
