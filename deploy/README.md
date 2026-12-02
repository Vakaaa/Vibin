# Тестовый стенд Vibin на своём сервере

Один сервер (проверено под Ubuntu 24.04, Hetzner, 4 ГБ RAM) с Docker: PostgreSQL + PostGIS, миграции, API, Mailpit и Caddy с автоматическим HTTPS.
Домен не нужен: адрес вида `203-0-113-5.sslip.io` указывает на IP сервера, и Let's Encrypt выдаёт на него сертификат.

Это **тестовый стенд**, не production-запуск: почта не уходит наружу (коды смотрим в Mailpit), push выключен, бэкапы — вручную.

## 1. Подготовка сервера (один раз)

```bash
ssh root@<IP>
apt update && apt -y upgrade
curl -fsSL https://get.docker.com | sh
ufw allow OpenSSH && ufw allow 80/tcp && ufw allow 443/tcp && ufw allow 443/udp && ufw --force enable
```

Если в Hetzner Cloud включён свой Firewall — открыть там те же порты 22, 80, 443.

## 2. Код и настройки

```bash
git clone https://github.com/Vakaaa/Vibin.git /opt/vibin
cd /opt/vibin/deploy
cp .env.example .env

IP=$(curl -4 -s https://ifconfig.me)
sed -i "s|^PUBLIC_HOST=.*|PUBLIC_HOST=$(echo $IP | tr . -).sslip.io|" .env
sed -i "s|^DB_PASSWORD=.*|DB_PASSWORD=$(openssl rand -hex 24)|" .env
sed -i "s|^AUTH_SECRET=.*|AUTH_SECRET=$(openssl rand -hex 32)|" .env
HASH=$(docker run --rm caddy:2 caddy hash-password --plaintext 'ПРИДУМАЙ_ПАРОЛЬ')
sed -i "s|^MAIL_UI_HASH=.*|MAIL_UI_HASH='$HASH'|" .env
chmod 600 .env
cat .env | grep PUBLIC_HOST
```

## 3. Запуск

```bash
docker compose up -d --build
docker compose ps
curl https://$(grep ^PUBLIC_HOST= .env | cut -d= -f2)/health/ready
```

Ожидаемый ответ: `{"status":"ok","checks":{"database":"up","postgis":"up","migrations":"up"}}`. Первый запуск со сборкой занимает 3–5 минут; сертификат выдаётся при первом обращении.

| Что | Адрес |
|---|---|
| API для приложения | `https://<PUBLIC_HOST>` → `flutter run --dart-define=API_ORIGIN=https://<PUBLIC_HOST>` |
| Коды подтверждения почты | `https://mail.<PUBLIC_HOST>` (логин `vibin`, пароль из шага 2) |
| Здоровье | `https://<PUBLIC_HOST>/health/ready` |

Swagger (`/docs`) в production-режиме выключен самим backend — пользоваться `docs/api/openapi.json` из репозитория.

## 4. Обновление

```bash
/opt/vibin/deploy/update.sh
```

Скрипт делает `git pull`, пересобирает контейнеры (миграции применяются сами) и проверяет `/health/ready`.

## Полезное

```bash
docker compose logs -f api                                   # логи API
docker compose exec db pg_dump -U vibin vibin > backup.sql   # ручной бэкап базы
docker compose down                                          # остановить (данные сохраняются в volumes)
```

## Ограничения стенда

- Лимит авторизации считается по IP. Пока backend не доверяет заголовку `X-Forwarded-For` от Caddy, все пользователи стенда делят один лимит **60 запросов входа/регистрации за 15 минут**. Нужна правка backend (см. `apps/mobile/BACKEND_REQUESTS.md`).
- Push выключен (`PUSH_PROVIDER=disabled`): приложение получает события через Socket.IO, пока открыто.
- Аватары и база — в Docker volumes этого сервера.
