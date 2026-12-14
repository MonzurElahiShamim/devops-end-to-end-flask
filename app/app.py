"""Production-ready Flask web service for the DevOps Engineer Assessment Task."""

from __future__ import annotations

import json
import logging
import os
import signal
import sys
import time
from datetime import datetime, timezone
from typing import Any

from flask import Flask, Response, g, jsonify, request
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest

# Prometheus metrics
HTTP_REQUESTS_TOTAL = Counter(
    "http_requests_total",
    "Total number of HTTP requests",
    ["method", "endpoint", "status"],
)
HTTP_ERRORS_TOTAL = Counter(
    "http_errors_total",
    "Total number of HTTP error responses (4xx and 5xx)",
    ["method", "endpoint", "status"],
)
HTTP_REQUEST_DURATION_SECONDS = Histogram(
    "http_request_duration_seconds",
    "HTTP request latency in seconds",
    ["method", "endpoint"],
    buckets=(0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0),
)


class JsonLogFormatter(logging.Formatter):
    """Formats log records as single-line JSON for stdout ingestion."""

    def __init__(self, environment: str, version: str) -> None:
        super().__init__()
        self.environment = environment
        self.version = version

    def format(self, record: logging.LogRecord) -> str:
        log_entry: dict[str, Any] = {
            "timestamp": datetime.now(timezone.utc).isoformat(),
            "level": record.levelname,
            "logger": record.name,
            "message": record.getMessage(),
            "service": "devops-task-app",
            "environment": self.environment,
            "version": self.version,
        }
        extra_fields = getattr(record, "extra_fields", None)
        if isinstance(extra_fields, dict):
            log_entry.update(extra_fields)
        if record.exc_info:
            log_entry["exception"] = self.formatException(record.exc_info)
        return json.dumps(log_entry, default=str)


def configure_logging(log_level: str, environment: str, version: str) -> logging.Logger:
    """Configure structured JSON logging to stdout."""
    logger = logging.getLogger("devops_task_app")
    logger.setLevel(getattr(logging, log_level.upper(), logging.INFO))
    logger.handlers.clear()

    handler = logging.StreamHandler(sys.stdout)
    handler.setFormatter(JsonLogFormatter(environment=environment, version=version))
    logger.addHandler(handler)
    logger.propagate = False
    return logger


def create_app() -> Flask:
    """Application factory reading all configuration from environment variables."""
    app = Flask(__name__)

    environment = os.getenv("ENVIRONMENT", "development")
    log_level = os.getenv("LOG_LEVEL", "INFO")
    app_version = os.getenv("APP_VERSION", "1.0.0")
    port = int(os.getenv("PORT", "8080"))

    app.config.update(
        ENVIRONMENT=environment,
        LOG_LEVEL=log_level,
        APP_VERSION=app_version,
        PORT=port,
    )

    logger = configure_logging(log_level=log_level, environment=environment, version=app_version)
    app.logger.handlers = logger.handlers
    app.logger.setLevel(logger.level)
    app.logger.propagate = False

    @app.before_request
    def start_timer() -> None:
        g.request_start_time = time.perf_counter()

    @app.after_request
    def record_metrics_and_log(response: Response) -> Response:
        duration = time.perf_counter() - getattr(g, "request_start_time", time.perf_counter())
        endpoint = request.url_rule.rule if request.url_rule else "unknown"
        status_str = str(response.status_code)

        # Avoid inflating application metrics with Prometheus scrape requests
        if endpoint != "/metrics":
            HTTP_REQUESTS_TOTAL.labels(
                method=request.method,
                endpoint=endpoint,
                status=status_str,
            ).inc()
            HTTP_REQUEST_DURATION_SECONDS.labels(
                method=request.method,
                endpoint=endpoint,
            ).observe(duration)

            if response.status_code >= 400:
                HTTP_ERRORS_TOTAL.labels(
                    method=request.method,
                    endpoint=endpoint,
                    status=status_str,
                ).inc()

            log_fn = logger.error if response.status_code >= 500 else (
                logger.warning if response.status_code >= 400 else logger.info
            )
            log_fn(
                "http_request_completed",
                extra={
                    "extra_fields": {
                        "method": request.method,
                        "path": request.path,
                        "endpoint": endpoint,
                        "status": response.status_code,
                        "duration_ms": round(duration * 1000, 3),
                        "remote_addr": request.remote_addr,
                    }
                },
            )

        return response

    @app.route("/", methods=["GET"])
    def index() -> tuple[Response, int]:
        return (
            jsonify(
                {
                    "message": "Hello from DevOps Task!",
                    "status": "running",
                    "version": app.config["APP_VERSION"],
                }
            ),
            200,
        )

    @app.route("/health", methods=["GET"])
    def health() -> tuple[Response, int]:
        return (
            jsonify(
                {
                    "status": "healthy",
                    "environment": app.config["ENVIRONMENT"],
                    "version": app.config["APP_VERSION"],
                }
            ),
            200,
        )

    @app.route("/metrics", methods=["GET"])
    def metrics() -> Response:
        return Response(generate_latest(), mimetype=CONTENT_TYPE_LATEST)

    @app.errorhandler(404)
    def not_found(_error: Exception) -> tuple[Response, int]:
        return jsonify({"error": "Not Found", "path": request.path}), 404

    @app.errorhandler(500)
    def internal_error(error: Exception) -> tuple[Response, int]:
        logger.exception("unhandled_server_error", exc_info=error)
        return jsonify({"error": "Internal Server Error"}), 500

    return app


app = create_app()


def _register_signal_handlers(logger: logging.Logger) -> None:
    """Handle SIGTERM/SIGINT cleanly when running directly."""

    def _handle_shutdown(signum: int, _frame: Any) -> None:
        sig_name = signal.Signals(signum).name
        logger.info("shutdown_signal_received", extra={"extra_fields": {"signal": sig_name}})
        sys.exit(0)

    signal.signal(signal.SIGTERM, _handle_shutdown)
    signal.signal(signal.SIGINT, _handle_shutdown)


if __name__ == "__main__":
    _register_signal_handlers(logging.getLogger("devops_task_app"))
    app.run(host="0.0.0.0", port=app.config["PORT"])
