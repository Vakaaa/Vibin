#!/usr/bin/env bash
# Обновить стенд до последнего main и перезапустить (миграции применяются автоматически).
set -euo pipefail
cd "$(dirname "$0")"
git -C .. pull --ff-only
docker compose up -d --build
docker compose ps
curl -fsS "https://$(grep '^PUBLIC_HOST=' .env | cut -d= -f2)/health/ready" && echo
