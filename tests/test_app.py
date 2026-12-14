"""Unit tests for the Flask DevOps assessment application."""

from __future__ import annotations

import json
import logging

import pytest

from app.app import JsonLogFormatter, create_app


@pytest.fixture()
def client(monkeypatch: pytest.MonkeyPatch):
    monkeypatch.setenv("ENVIRONMENT", "test")
    monkeypatch.setenv("LOG_LEVEL", "DEBUG")
    monkeypatch.setenv("APP_VERSION", "1.2.3-test")
    monkeypatch.setenv("PORT", "8080")
    test_app = create_app()
    test_app.config["TESTING"] = True
    with test_app.test_client() as test_client:
        yield test_client


def test_root_endpoint(client):
    resp = client.get("/")
    assert resp.status_code == 200
    data = resp.get_json()
    assert data == {
        "message": "Hello from DevOps Task!",
        "status": "running",
        "version": "1.2.3-test",
    }


def test_health_endpoint(client):
    resp = client.get("/health")
    assert resp.status_code == 200
    data = resp.get_json()
    assert data["status"] == "healthy"
    assert data["environment"] == "test"
    assert data["version"] == "1.2.3-test"


def test_metrics_endpoint_exposes_prometheus_metrics(client):
    # Generate a normal request and a 404 error so all counters/histograms populate
    client.get("/")
    not_found = client.get("/does-not-exist")
    assert not_found.status_code == 404

    resp = client.get("/metrics")
    assert resp.status_code == 200
    body = resp.data.decode("utf-8")
    assert "http_requests_total" in body
    assert "http_errors_total" in body
    assert "http_request_duration_seconds_bucket" in body


def test_json_log_formatter():
    formatter = JsonLogFormatter(environment="staging", version="1.0.0")
    record = logging.LogRecord(
        name="devops_task_app",
        level=logging.INFO,
        pathname=__file__,
        lineno=1,
        msg="sample_event",
        args=(),
        exc_info=None,
    )
    record.extra_fields = {"path": "/", "status": 200}
    parsed = json.loads(formatter.format(record))

    assert parsed["level"] == "INFO"
    assert parsed["message"] == "sample_event"
    assert parsed["environment"] == "staging"
    assert parsed["version"] == "1.0.0"
    assert parsed["path"] == "/"
    assert parsed["status"] == 200
    assert "timestamp" in parsed
