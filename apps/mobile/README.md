# Vibin — мобильное приложение (Flutter)

Клиент для backend из корня репозитория (API 0.8.0). План и архитектура — [PLAN.md](PLAN.md), что нужно от backend — [BACKEND_REQUESTS.md](BACKEND_REQUESTS.md).

## Первый запуск

Нужны Flutter 3.27+ (Dart 3.5+), Android Studio или Xcode.

```bash
cd apps/mobile
flutter create . --platforms=android,ios --org uz.vibin --project-name vibin   # создаст android/ и ios/, lib/ не трогает
flutter pub get
flutter analyze
```

После `flutter create` добавь разрешения (ниже), затем:

```bash
# Android-эмулятор + backend на этом же компьютере (npm run dev / docker compose):
flutter run --dart-define=API_ORIGIN=http://10.0.2.2:3000
# iOS-симулятор:
flutter run --dart-define=API_ORIGIN=http://127.0.0.1:3000
# Реальный телефон — тестовый стенд (коды почты: https://vibin-mail.5-223-55-57.sslip.io):
flutter run --dart-define=API_ORIGIN=https://vibin.5-223-55-57.sslip.io
```

Коды подтверждения почты в локальном окружении смотреть в Mailpit: http://127.0.0.1:8025.

## Разрешения платформ

**Android** — `android/app/src/main/AndroidManifest.xml`, внутри `<manifest>`:

```xml
<uses-permission android:name="android.permission.INTERNET"/>
<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"/>
<uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION"/>
```

Для http (не https) в локальной разработке — в `<application>` добавить `android:usesCleartextTraffic="true"` (не для релиза).
`minSdkVersion` в `android/app/build.gradle` — не ниже 23 (flutter_secure_storage).

**iOS** — `ios/Runner/Info.plist`:

```xml
<key>NSLocationWhenInUseUsageDescription</key>
<string>Vibin показывает людей с похожими вкусами рядом. Другие видят только «рядом», не точку.</string>
<key>NSPhotoLibraryUsageDescription</key>
<string>Чтобы выбрать фото профиля.</string>
<key>NSCameraUsageDescription</key>
<string>Чтобы сделать фото профиля.</string>
```

Для http в разработке — `NSAppTransportSecurity` → `NSAllowsLocalNetworking = YES`.
`ios/Podfile`: `platform :ios, '15.0'` или выше (MapLibre 0.28+ — `15.5`), тот же Deployment Target в Xcode.
Для `flutter run --profile` добавь в `ios/Flutter/Release.xcconfig`:
`#include? "Pods/Target Support Files/Pods-Runner/Pods-Runner.profile.xcconfig"`.

Карта — MapLibre (векторная, 2.5D: наклон 50°, поворот 45°, объёмные здания), стиль в
`lib/features/radar/map_style.dart`, тайлы и шрифты — OpenFreeMap (без ключа), данные © OpenStreetMap.
После добавления/обновления плагина: `cd ios && pod install --repo-update`.

## Как устроено

| Слой | Файл |
|---|---|
| Адрес API | `lib/core/config.dart` (`--dart-define=API_ORIGIN`) |
| REST (все 42 операции + refresh) | `lib/core/api/api_client.dart` |
| Ошибки по `code` backend | `lib/core/api/api_error.dart` |
| Socket.IO `/realtime` | `lib/core/realtime/realtime_client.dart` |
| Геопозиция (своя, каждые 25 с при активном поиске) | `lib/core/location/location_service.dart` |
| Цвета, шрифты, движение | `lib/core/theme/vibin_theme.dart` |
| Стрит-кит (бумага, зерно 12 к/с, маркер) и 3D | `lib/core/widgets/street.dart`, `depth.dart` |
| Экраны | `lib/features/*` |

Правила интеграции (из `FRONTEND_API_GUIDE.md`), которые соблюдает клиент:
- токены только в Keychain/Keystore; один общий refresh при нескольких 401; после refresh переподключается сокет;
- `Idempotency-Key` для доступности/приглашений/жалоб, при повторе — тот же ключ;
- `clientMessageId` создаётся один раз на сообщение и переиспользуется при повторе;
- после переподключения сокета диалоги и приглашения перечитываются через REST, пропуски сообщений — через `afterSequence`;
- координаты других людей не показываются: точки на радаре декоративные, на карте — только своя позиция.

## Известные ограничения

- Push (FCM) не подключён: нужен Firebase-проект — см. BACKEND_REQUESTS.md, п. 5.
- Процент совпадения/легендарка: пока backend не отдаёт `matchScore`/`rarity`, редкость временно считается по числу общих интересов (`DiscoveryCard.fromJson`).
- Код писался без локальной сборки Flutter — первая проверка `flutter analyze` на машине разработчика.
