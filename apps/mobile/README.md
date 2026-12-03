# Vibin — мобильное приложение (Flutter)

Обновлено: 3 декабря 2026. Клиент находится в `main` вместе с backend API 0.8.0; версия мобильного пакета — 0.1.0+1. Проекты `android/` и `ios/` уже добавлены. [Архитектура и статус](PLAN.md), [открытые запросы к backend](BACKEND_REQUESTS.md), [серверный контракт](../../FRONTEND_API_GUIDE.md).

Android push: [пошаговая настройка Firebase и проверка доставки](FIREBASE_ANDROID.md). Клиентская интеграция и `google-services.json` добавлены локально; фактическая доставка требует сборки APK и включённого FCM на backend.

## Требования и первая проверка

Для подключения Firebase обновлены требования `pubspec.yaml`: Flutter ≥ 3.44.0 и Dart ≥ 3.12.0 < 4.0.0. Это ограничения манифеста, а не подтверждённая матрица сборок. Для Android нужны SDK/эмулятор и JDK 17; `minSdk = 24`. Для iOS нужны macOS, Xcode и CocoaPods; Podfile и Xcode project настроены на iOS 15.5 (требование MapLibre 0.28).

`pubspec.lock` создан локально: `maplibre_gl` 0.28.1, `firebase_core` 5.2.0, `firebase_messaging` 17.1.0. Файл нужно сохранять вместе с приложением для воспроизводимых зависимостей. Старый `ios/Podfile.lock` содержит MapLibre plugin 0.27.0 и нативный MapLibre 6.28.0; перед iOS-сборкой понадобится согласовать Pods и deployment target с новыми зависимостями. iOS в этой задаче не проверялся.

Из корня репозитория:

```bash
cd apps/mobile
flutter doctor
flutter pub get
flutter analyze
flutter test
flutter devices
```

Обычный запуск не требует повторного создания Android/iOS проектов. В Git, однако, не сохранены Android Gradle wrapper (`gradlew`, `gradlew.bat`, `gradle-wrapper.jar`): они исключены в `android/.gitignore`. Если Flutter не восстановил их при сборке и сообщает об отсутствии wrapper, в чистом рабочем дереве выполните `flutter create . --platforms=android --org uz.vibin --project-name vibin`, затем проверьте `git diff`: сохраните существующие applicationId, minSdk, разрешения и ProGuard. Не заменяйте настроенный iOS-проект шаблоном.

Для iOS после `flutter pub get`:

```bash
cd ios
pod install
cd ..
```

При ошибке устаревших спецификаций CocoaPods повторите с `pod install --repo-update`. Profile-подключение CocoaPods уже есть в `ios/Flutter/Release.xcconfig`. Для физического iPhone настройте Signing & Capabilities в `ios/Runner.xcworkspace`.

## Запуск с API

Для телефона или эмулятора можно использовать тестовый HTTPS-стенд:

```bash
flutter run --dart-define=API_ORIGIN=https://vibin.5-223-55-57.sslip.io
```

`API_ORIGIN` — origin без `/api/v1` и завершающего `/`: REST-префикс и Socket.IO namespace добавляет клиент. 3 декабря health стенда проверен успешно. Конфигурация сервера включена в `main` через [PR #2](https://github.com/Vakaaa/Vibin/pull/2), коммит `0f52cdb`; инструкция — [deploy/README.md](../../deploy/README.md). Это тестовый стенд, не подтверждённый production.

Коды почты: [Mailpit стенда](https://vibin-mail.5-223-55-57.sslip.io) с отдельным доступом. Письма не доставляются во внешние ящики; гостям демо нужны доступ к коду или заранее подготовленные подтверждённые аккаунты. Секреты доступа не хранятся в документации.

Для локального backend следуйте [корневому README](../../README.md). Адреса разработки:

```bash
# Android-эмулятор, backend на этом же компьютере:
flutter run --dart-define=API_ORIGIN=http://10.0.2.2:3000
# iOS-симулятор на Mac с backend:
flutter run --dart-define=API_ORIGIN=http://127.0.0.1:3000
```

Эти HTTP-команды требуют разрешения незашифрованного локального трафика. В сохранённых манифестах нет Android `usesCleartextTraffic` и iOS ATS-исключения. Для Android разрешайте HTTP только в debug-конфигурации; для iOS настройте подходящее ATS-исключение разработки. Для обычного теста используйте HTTPS-стенд. У физического телефона `127.0.0.1` — сам телефон, а не компьютер; локальный Compose публикует порты только на loopback.

Для аватаров `PUBLIC_BASE_URL` на backend тоже должен быть доступен устройству: например, `http://10.0.2.2:3000` для Android-эмулятора. Корневой Compose задаёт его явно внутри сервиса `api`; изменение только `.env` не переопределит это значение. Локальные коды писем доступны на компьютере в http://127.0.0.1:8025.

## Что реализовано

- Авторизация по email/паролю, подтверждение почты, сброс, онбординг и редактирование профиля/интересов/аватара.
- Радар, доступность, радиусы, приглашения, карточка человека, экран легендарного совпадения.
- Чаты, история, прочтение, восстановление REST после переподключения Socket.IO, блокировки, жалобы, отметка встречи и удаление аккаунта.
- MapLibre: векторная карта со своей позицией и радиусом, наклон 50°, поворот 45°, объёмные здания. Данные/тайлы и шрифты OpenFreeMap/OpenStreetMap; карте нужен интернет. Позиции других людей на радаре декоративные, API их координаты не выдаёт.
- GPS-поток при активной доступности, отправка позиции каждые 25 секунд и при достижении нужной точности; распознавание приблизительной геопозиции iOS. Поиск при закрытом приложении не гарантируется.

Разрешения геопозиции уже есть в AndroidManifest и Info.plist; iOS также содержит описания доступа к камере и галерее. Правила ProGuard MapLibre добавлены. Android release сейчас подписывается debug-ключом — перед публикацией нужна отдельная release-подпись.

## Структура и правила интеграции

| Назначение | Файл |
| --- | --- |
| Origin API и интервал GPS | `lib/core/config.dart` |
| REST и единый refresh | `lib/core/api/api_client.dart` |
| Сессия в защищённом хранилище | `lib/core/auth/session_store.dart` |
| Ошибки backend | `lib/core/api/api_error.dart` |
| Socket.IO `/realtime`, path `/socket.io` | `lib/core/realtime/realtime_client.dart` |
| Геопозиция и отправка | `lib/core/location/location_service.dart` |
| Темы и общие виджеты | `lib/core/theme/`, `lib/core/widgets/` |
| Экраны | `lib/features/` |
| Тесты моделей | `test/models_test.dart` |

Backend OpenAPI содержит 44 операции, включая health; мобильный ApiClient реализует бизнес-запросы и refresh. Сам факт наличия метода регистрации устройства не подключает Firebase.

Токены хранятся через `flutter_secure_storage`; при параллельных 401 используется общий refresh, затем переподключается сокет. Повтор мутации сохраняет исходный `Idempotency-Key`, повтор сообщения — `clientMessageId`. После reconnect клиент перечитывает состояние через REST; пропуски чата восстанавливаются через `afterSequence`.

## Проверки и ограничения

3 декабря в Windows workspace установлен локальный Flutter 3.50.1 / Dart 3.14.0 (`.cache/android-push/flutter`, в системный PATH не добавлен). `flutter pub get` выполнен; `flutter test --no-pub` — 17/17, включая 13 новых проверок push. `flutter analyze --no-pub` не нашёл ошибок, но завершился с кодом 1: 2 предупреждения неиспользуемых параметров существующего экрана авторизации и 39 информационных замечаний, включая deprecated API нового Flutter. Android SDK ещё устанавливается; APK и реальная доставка не проверены. GitHub workflow проверяет backend, но не Flutter. Пилот двух телефонов ранее выявил задержки GPS в помещении; полная проверка Android/iOS остаётся необходимой.

- Android Firebase Messaging SDK и обработчики добавлены; клиентская конфигурация проекта `vibin-b0db5` проверена на совпадение package `uz.vibin.vibin`. Нужны разрешение уведомлений в профиле, сборка APK и серверный `PUSH_PROVIDER=fcm` с credentials того же проекта. В конфигурации удалённого стенда push пока выключен. iOS push не подключён; реальная доставка ещё не проверена.
- Backend не отдаёт `matchScore`/`rarity`. Редкость временно определяется в `DiscoveryCard.fromJson`: 3+ общих интереса и `nearby` → legendary, 3+ вне nearby → epic, 2 → rare, иначе common. Это не серверный процент совместимости.
- Пороги GPS остаются 25/50/100/100 м для радиусов 50/100/300/1000 м; плохая точность исключает из поиска. Предложение смягчить их пока не реализовано.
- Внешняя почта, trust proxy, дополнительные поля API и интеграция push отслеживаются в [BACKEND_REQUESTS.md](BACKEND_REQUESTS.md).
