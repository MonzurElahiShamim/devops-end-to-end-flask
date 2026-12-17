# syntax=docker/dockerfile:1.7

# ---- Stage 1: Builder ----
FROM python:3.12.15-alpine3.23 AS builder

WORKDIR /build

RUN python -m venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"

COPY app/requirements.txt ./requirements.txt
RUN pip install --no-cache-dir --upgrade pip==24.3.1 \
    && pip install --no-cache-dir -r requirements.txt

# ---- Stage 2: Minimal Runtime ----
FROM python:3.12.15-alpine3.23 AS runtime

ARG APP_VERSION="1.0.0"
ARG VCS_REF="dev"
ARG BUILD_DATE="unknown"

LABEL org.opencontainers.image.title="devops-task-app" \
      org.opencontainers.image.description="Production-ready Flask service for DevOps Engineer Assessment Task" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${VCS_REF}" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.source="https://github.com/MonzurElahiShamim/devops-end-to-end-flask"

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PATH="/opt/venv/bin:$PATH" \
    PORT="8080" \
    LOG_LEVEL="INFO" \
    ENVIRONMENT="production" \
    APP_VERSION="${APP_VERSION}"

# Create non-root user and group (UID/GID 10001)
RUN addgroup -g 10001 -S appgroup \
    && adduser -u 10001 -S -G appgroup -h /app -s /sbin/nologin appuser

WORKDIR /app

COPY --from=builder --chown=appuser:appgroup /opt/venv /opt/venv
COPY --chown=appuser:appgroup app/ ./app/

USER appuser

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD python -c "import os, sys, urllib.request; port = os.getenv('PORT', '8080'); resp = urllib.request.urlopen(f'http://127.0.0.1:{port}/health', timeout=3); sys.exit(0 if resp.status == 200 else 1)"

# exec ensures gunicorn is PID 1 and receives SIGTERM directly for graceful shutdown
CMD ["sh", "-c", "exec gunicorn --bind 0.0.0.0:${PORT:-8080} --workers 1 --threads 4 --graceful-timeout 30 --timeout 60 app.app:app"]
