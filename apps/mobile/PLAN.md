# План мобильного клиента Vibin (Flutter)

Дизайн-источник: холст «Vibin — дизайн» (claude.ai artifact). Backend-контракт: `FRONTEND_API_GUIDE.md`, `docs/api/openapi.json`, `docs/api/realtime.md`.

## Архитектура

```
lib/
  main.dart, app.dart              — точка входа, MaterialApp.router, темы
  core/
    config.dart                    — API_ORIGIN (--dart-define)
    providers.dart                 — Riverpod: api, realtime, auth, профиль, каталог интересов
    api/api_client.dart            — все 44 REST-операции, Bearer, единый refresh, ApiError
    realtime/realtime_client.dart  — Socket.IO /realtime, дедупликация по eventId
    models/models.dart             — DTO по openapi
    theme/vibin_theme.dart         — цвета (тёмная / песочная светлая), шрифты, радиусы, движение
    widgets/street.dart            — бумага, зерно 12 к/с, рваные края, скотч, растр, маркер, стикеры
    widgets/depth.dart             — наклон за пальцем/гироскопом, параллакс, пластилиновая звёздочка
    widgets/common.dart            — кнопки, аватар, чипы интересов, таббар, состояния загрузки/ошибки
  features/
    auth/        — вход, регистрация, код из письма, сброс пароля
    onboarding/  — привет, имя + интересы, геолокация
    radar/       — главная: доступность, сонар, discovery, карта со своей точкой
    match/       — карточка человека, приглашения (входящие/исходящие), легендарный мэтч
    chats/       — список диалогов, чат
    profile/     — профиль, интересы, аватар, тема, блокировки, удаление, выход
```

Правила движения: физика (карточки, сонар, переходы) — плавно, пружины; рисунок (зерно, маркер, клочки) — 12 к/с.
Текст на пастельных карточках — всегда тёмный.

## Этапы

| # | Этап | Кто | Статус |
|---|---|---|---|
| 0 | Ядро (конфиг, модели, API, сокет, тема, виджеты, роутер) | Claude | в работе |
| 1 | Вход и онбординг | субагент → проверка | — |
| 2 | Радар, карта, приглашения, легендарка | субагент → проверка | — |
| 3 | Чаты, профиль, безопасность | субагент → проверка | — |
| 4 | Сверка с backend, README, push в `feature/mobile` | Claude | — |

## Запуск

```bash
cd apps/mobile
flutter create . --platforms=android,ios --org uz.vibin   # один раз: создаст android/ и ios/, lib/ не трогает
flutter pub get
flutter run --dart-define=API_ORIGIN=http://10.0.2.2:3000   # Android-эмулятор + локальный backend
```

Разрешения после `flutter create` — см. README.md (геолокация, камера/галерея для аватара).
Список доработок backend — `BACKEND_REQUESTS.md`.
