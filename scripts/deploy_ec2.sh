#!/usr/bin/env bash
set -euo pipefail

# Expected environment variables (injected by GitHub Actions SSM wrapper):
: "${NEW_IMAGE:?NEW_IMAGE is required}"
: "${APP_VERSION:?APP_VERSION is required}"
: "${AWS_REGION:?AWS_REGION is required}"
: "${CW_LOG_GROUP:?CW_LOG_GROUP is required}"
: "${APP_ENV:?APP_ENV is required}"

CONTAINER_NAME="devops-task-app"
BACKUP_NAME="devops-task-app-previous"

echo "[deploy] Pulling new image: ${NEW_IMAGE}"
docker pull "${NEW_IMAGE}"

PREVIOUS_IMAGE=""
if docker inspect "${CONTAINER_NAME}" >/dev/null 2>&1; then
  PREVIOUS_IMAGE=$(docker inspect --format='{{.Config.Image}}' "${CONTAINER_NAME}")
  echo "[deploy] Current running image: ${PREVIOUS_IMAGE}"
  docker rm -f "${BACKUP_NAME}" >/dev/null 2>&1 || true
  docker stop "${CONTAINER_NAME}"
  docker rename "${CONTAINER_NAME}" "${BACKUP_NAME}"
fi

echo "[deploy] Starting new container..."
docker run -d \
  --name "${CONTAINER_NAME}" \
  --restart unless-stopped \
  --read-only \
  --tmpfs /tmp:size=64M,noexec,nosuid \
  --security-opt no-new-privileges:true \
  --memory 256m \
  --cpus 0.5 \
  -p 8080:8080 \
  -e PORT=8080 \
  -e LOG_LEVEL=INFO \
  -e ENVIRONMENT="${APP_ENV}" \
  -e APP_VERSION="${APP_VERSION}" \
  --log-driver awslogs \
  --log-opt awslogs-region="${AWS_REGION}" \
  --log-opt awslogs-group="${CW_LOG_GROUP}" \
  --log-opt awslogs-stream="${CONTAINER_NAME}" \
  "${NEW_IMAGE}"

echo "[deploy] Running smoke test against http://127.0.0.1:8080/health..."
HEALTHY=false
for i in $(seq 1 10); do
  if curl -fsS http://127.0.0.1:8080/health >/dev/null 2>&1; then
    HEALTHY=true
    echo "[deploy] Smoke test passed on attempt ${i}"
    break
  fi
  echo "[deploy] Attempt ${i}/10 failed, retrying in 2s..."
  sleep 2
done

if [ "${HEALTHY}" = "true" ]; then
  echo "[deploy] Deployment succeeded! Removing previous container backup."
  docker rm -f "${BACKUP_NAME}" >/dev/null 2>&1 || true
  curl -fsS http://127.0.0.1:8080/
  exit 0
fi

echo "[rollback] Smoke test failed! Rolling back to previous version..."
docker logs "${CONTAINER_NAME}" || true
docker rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true

if docker inspect "${BACKUP_NAME}" >/dev/null 2>&1; then
  docker rename "${BACKUP_NAME}" "${CONTAINER_NAME}"
  docker start "${CONTAINER_NAME}"
  sleep 3
  if curl -fsS http://127.0.0.1:8080/health >/dev/null 2>&1; then
    echo "[rollback] Successfully rolled back to ${PREVIOUS_IMAGE}"
  else
    echo "[rollback] WARNING: Rollback container failed health check!"
  fi
fi
exit 1
