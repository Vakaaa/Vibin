# Тестовый стенд Vibin на сервере с другими проектами

Стенд встаёт **за уже работающий Caddy** сервера и не трогает остальные проекты:
свой прокси не запускается, порты 80/443 и firewall не меняются, наружу ничего не публикуется.
Внутри: PostgreSQL + PostGIS, миграции, API (`NODE_ENV=development`, Swagger и push выключены), Mailpit для кодов подтверждения.
Почему не production: там backend требует TLS от SMTP, а Mailpit работает без него — коды не отправлялись бы.

Это **тестовый стенд**: почта не уходит наружу (коды смотрим в Mailpit), push по умолчанию выключен, бэкапы — вручную. Для отправки Android push подготовлена [инструкция Firebase](FIREBASE.md) и отдельная конфигурация `compose.fcm.yaml`.

## 1. Узнать сеть и Caddyfile существующего Caddy

```bash
CADDY=cosmo_caddy   # имя контейнера Caddy
docker inspect $CADDY --format '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}'
docker inspect $CADDY --format '{{range .Mounts}}{{.Source}} -> {{.Destination}}{{"\n"}}{{end}}'
```

Первая команда — имя сети (пойдёт в `EDGE_NETWORK`). Вторая — где лежит Caddyfile на сервере (строка `... -> /etc/caddy/Caddyfile`).

## 2. Код и настройки

```bash
git clone -b main https://github.com/Vakaaa/Vibin.git /opt/vibin
cd /opt/vibin/deploy
cp .env.example .env
IPD=$(curl -4 -s https://ifconfig.me | tr . -)
sed -i "s|^PUBLIC_HOST=.*|PUBLIC_HOST=vibin.$IPD.sslip.io|" .env
sed -i "s|^MAIL_HOST=.*|MAIL_HOST=vibin-mail.$IPD.sslip.io|" .env
sed -i "s|^EDGE_NETWORK=.*|EDGE_NETWORK=<имя сети из шага 1>|" .env
sed -i "s|^DB_PASSWORD=.*|DB_PASSWORD=$(openssl rand -hex 24)|" .env
sed -i "s|^AUTH_SECRET=.*|AUTH_SECRET=$(openssl rand -hex 32)|" .env
chmod 600 .env
docker compose up -d --build
```

Первая сборка — 3–5 минут.

## 3. Подключить к Caddy

1. Хеш пароля для Mailpit: `docker exec cosmo_caddy caddy hash-password --plaintext 'ПАРОЛЬ'`.
2. Сделать копию Caddyfile существующего Caddy, затем добавить в конец блок из `deploy/Caddyfile.snippet`, подставив `<IP>` (через дефисы) и `<HASH>`.
3. Проверить и перезагрузить без остановки других сайтов:

```bash
docker exec cosmo_caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
docker exec cosmo_caddy caddy reload  --config /etc/caddy/Caddyfile --adapter caddyfile
curl https://vibin.$IPD.sslip.io/health/ready
```

Ожидаемый ответ: `{"status":"ok","checks":{"database":"up","postgis":"up","migrations":"up"}}`.

| Что | Адрес |
|---|---|
| API для приложения | `https://vibin.<IP>.sslip.io` → `flutter run --dart-define=API_ORIGIN=https://vibin.<IP>.sslip.io` |
| Коды подтверждения | `https://vibin-mail.<IP>.sslip.io` (логин `vibin`) |

## 4. Обновление

PR #2 включён в `main` коммитом `0f52cdb`. Слияние PR само по себе не обновляет работающий сервер. Скрипт `update.sh` выполняет `git pull --ff-only` текущей ветки, а не переключает её на `main`.

Если сервер ранее клонирован из `deploy/staging`, сначала проверьте `git -C /opt/vibin status --short`. При локальных изменениях сохраните и разберите их до переключения; не используйте принудительный сброс. Для чистого дерева один раз выполните:

```bash
git -C /opt/vibin fetch origin
git -C /opt/vibin switch main
git -C /opt/vibin pull --ff-only origin main
```

Если локальной ветки `main` нет и Git не создал её автоматически, используйте `git -C /opt/vibin switch --track origin/main`. После переключения:

```bash
/opt/vibin/deploy/update.sh
```

После пересборки контейнеру может требоваться время до готовности. Если завершающий curl сообщает ошибку, проверьте `docker compose ps` и логи API/мигратора, затем повторите проверку `/health/ready`.

## Полностью удалить стенд

```bash
cd /opt/vibin/deploy && docker compose down -v --rmi local   # контейнеры, тома (база, аватары), образы Vibin
cd / && rm -rf /opt/vibin
```

Затем убрать два блока `vibin…sslip.io` из Caddyfile и сделать `caddy reload`. Другие проекты не затрагиваются.

## Ограничения стенда

- За прокси backend видит у всех один IP: лимит входа/регистрации **60 запросов / 15 минут общий** на всех тестировщиков, пока backend не включит `trust proxy` (см. `apps/mobile/BACKEND_REQUESTS.md`, п. 11).
- Без включения [FCM-конфигурации](FIREBASE.md) push выключен: события приходят через Socket.IO, пока приложение открыто.
