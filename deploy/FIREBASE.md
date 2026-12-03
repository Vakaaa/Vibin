# Firebase FCM: подключение backend

Подготовлено 4 декабря 2026. Firebase-проект Android-клиента: **vibin-b0db5**, package **uz.vibin.vibin**. Код отправителя FCM уже реализован. Этот документ и overlay подготовлены локально; применение на сервере и реальная доставка пока не подтверждены. Сборку приложения и развёртывание выполняет коллега.

4 декабря предоставленный пользователем серверный ключ проверен локально: формат RSA и project_id совпадают; авторизация Google OAuth через существующий backend-адаптер прошла. FCM HTTP v1 принял запрос `validate_only=true` с ответом HTTP 200. Это подтверждает доступ к API и проверку тестового payload без доставки. Проверка использовала служебную тему вместо токена устройства; получение уведомления телефоном и работа удалённого контейнера ещё не проверены. Приватный ключ и access token в репозиторий не добавлялись.

## 1. Получить серверный ключ

В [Firebase Console → Project settings → Service accounts](https://console.firebase.google.com/project/vibin-b0db5/settings/serviceaccounts/adminsdk) выбрать **Generate new private key → Generate key**. Если подходящий ключ уже есть, использовать его. Сохранить JSON вне репозитория, например `C:\Users\LENOVO\.secrets\vibin-firebase-service-account.json`.

Это отдельный секрет, а не клиентский `google-services.json`. Не добавлять его в Git, Docker image, приложение, документацию или чат. Для передачи коллеге использовать согласованный защищённый канал либо предложить коллеге создать ключ в этом проекте со своим доступом.

В Project settings → Cloud Messaging убедиться, что **Firebase Cloud Messaging API (V1)** включён. Учётной записи нужно право `cloudmessaging.messages.create` (например, роль Firebase Cloud Messaging API Admin). Ключ должен содержать `type=service_account` и `project_id=vibin-b0db5`; приватную часть не выводить в лог.

## 2. Установить ключ на сервере

На сервере коллега размещает ключ вне `/opt/vibin`, например в `/etc/vibin/firebase-service-account.json`. Образ API запускается от пользователя `node` (UID/GID 1000); файл должен быть доступен ему для чтения.

Пример после защищённой загрузки ключа в `/secure/upload/firebase-service-account.json` (заменить исходный путь на реальный):

```bash
sudo install -d -m 0700 /etc/vibin
sudo install -o root -g 1000 -m 0640 /secure/upload/firebase-service-account.json /etc/vibin/firebase-service-account.json
```

Compose монтирует файловый secret только в `api`, для чтения, по пути `/run/secrets/firebase-service-account.json`. При обычном Docker Compose это файловое монтирование, а не зашифрованное хранилище секретов; права исходного файла важны. Для rootless Docker или user namespace mapping потребуется согласовать владельца с фактическими UID контейнера. Мигратору ключ не передаётся.

## 3. Включить FCM без изменения других настроек стенда

Получить из GitHub версию с `deploy/compose.fcm.yaml` и добавить в существующий `/opt/vibin/deploy/.env` две строки (не заменять DB_PASSWORD/AUTH_SECRET и остальные настройки):

```dotenv
COMPOSE_FILE=compose.yaml:compose.fcm.yaml
FCM_SERVICE_ACCOUNT_HOST_FILE=/etc/vibin/firebase-service-account.json
```

Двоеточие — разделитель COMPOSE_FILE на Linux-сервере. На Windows при локальной проверке использовать `docker compose -f deploy/compose.yaml -f deploy/compose.fcm.yaml ...` и нужный `--env-file` явно. Корневой Compose предназначен для локальной имитации push и этим overlay не изменяется.

Из `/opt/vibin/deploy`:

```bash
docker compose config --quiet
docker compose run --rm --no-deps api node -e 'const fs=require("node:fs");const c=JSON.parse(fs.readFileSync(process.env.FCM_SERVICE_ACCOUNT_FILE,"utf8"));if(c.type!=="service_account"||c.project_id!=="vibin-b0db5")throw Error("Wrong Firebase credentials");if(require("node:crypto").createPrivateKey(c.private_key).asymmetricKeyType!=="rsa")throw Error("Invalid Firebase key");console.log("Firebase key readable; project matches")'
docker compose up -d --build --no-deps --wait api
docker compose ps api
curl -fsS https://vibin.5-223-55-57.sslip.io/health/ready
```

Команды предполагают уже работающий стенд с актуальными миграциями и существующим API-образом. При первом развёртывании сначала выполнить основной [README](README.md), а для обновления схемы — обычный `update.sh`. Overlay выставляет `PUSH_PROVIDER=fcm`, путь к ключу внутри контейнера и `NOTIFICATION_WORKER_ENABLED=true` только для API. Переменная COMPOSE_FILE сохраняет overlay для последующих запусков `update.sh`; одноразовый запуск с `-f` без этой настройки может привести к отключению FCM при следующем обновлении.

Проверка ключа подтверждает только формат, проект и доступность файла. Readiness проверяет базу и миграции, но не OAuth, разрешения Firebase или доставку на телефон.

## 4. Проверить отправку с коллегой

Коллега собирает Android-приложение с клиентским `google-services.json` этого же проекта и API origin стенда. Пользователь входит и включает «Уведомления» в профиле. Затем проверить приглашение и сообщение между двумя аккаунтами, фон, открытие по нажатию и выход из аккаунта по [сценарию Android](../apps/mobile/FIREBASE_ANDROID.md#5-проверить-на-двух-аккаунтах).

Для диагностики запуска просмотреть `docker compose logs --tail=100 api`. Ошибка `FCM service-account file is missing or invalid` означает проблему файла/прав/формата. Ошибки отдельных отправок хранятся в `vibin.notification_jobs.last_error`, а не обязательно в логах. Агрегированная проверка без пользовательских данных:

```bash
docker compose exec -T db psql -U vibin -d vibin -c "SELECT status, last_error, count(*) FROM vibin.notification_jobs WHERE channel = 'push' GROUP BY status, last_error ORDER BY status, last_error;"
```

`PROVIDER_AUTH` означает проблему авторизации или прав, `TOKEN_UNREGISTERED` — неактуальный токен устройства. Не публиковать ключи, access tokens или FCM registration tokens. Принятие запроса FCM само по себе не подтверждает показ уведомления.

## Отключение

Убрать COMPOSE_FILE из `deploy/.env` и пересоздать API: `docker compose up -d --no-deps --wait api`. Базовый файл вернёт `PUSH_PROVIDER=disabled` и удалит монтирование ключа. Базу и тома не удалять. Если COMPOSE_FILE также задан в оболочке, снять и его. Задания, обработанные при отключённом провайдере, не являются отложенной рассылкой: backend помечает их cancelled.

Источники: [авторизация FCM HTTP v1](https://firebase.google.com/docs/cloud-messaging/send/v1-api), [секреты Compose](https://docs.docker.com/compose/how-tos/use-secrets/).
