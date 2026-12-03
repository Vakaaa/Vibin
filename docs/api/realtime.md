# Socket.IO — действующий контракт

API 0.8.0. Контракт событий не изменён на этапе 8. Сервер `socket.io@4.8.4`, проверенный JS-клиент `socket.io-client@4.8.4`. Протокол Socket.IO 4.x / Engine.IO 4; обычный WebSocket-клиент не совместим. В Flutter используется `socket_io_client: ^3.0.2`, реализация — [realtime_client.dart](../../apps/mobile/lib/core/realtime/realtime_client.dart). Клиент выбирает WebSocket и дедуплицирует события по `eventId`. Отдельный воспроизводимый прогон Dart-клиента на Android/iOS пока не зафиксирован; серверные JS-проверки его не заменяют.

Подключение к origin API, namespace `/realtime`, транспортный path `/socket.io`. Префикс `/api/v1` здесь не используется. WebSocket и HTTP polling проверены. Для браузера Origin должен входить в CORS_ORIGINS; native-клиент без Origin допускается, но всегда требует токен.

```javascript
import { io } from 'socket.io-client';
const socket = io('http://127.0.0.1:3000/realtime', {
  path: '/socket.io',
  auth: { accessToken },
  transports: ['websocket'],
  autoConnect: false
});
// Register handlers BEFORE connecting. Each handler merges by message ID/sequence.
socket.on('message.created', envelope => handleMessage(envelope.data.message));
socket.on('conversation.read', envelope => refreshOwnReadState(envelope.data));
socket.on('conversation.updated', envelope => reloadConversation(envelope.data.conversationId));
socket.on('connect', () => recoverThroughRest());
socket.connect();
```

Функции обработки в примере — места интеграции клиента, не готовый frontend. Команды отправки сообщений и прочтения идут только через REST. Команд join/subscribe/send по сокету нет; отправка произвольного клиентского события отключает соединение. Сервер сам проверяет членство и направляет данные только разрешённым устройствам.

## События

Оболочка: `{eventId: UUID, version: 1, occurredAt: ISO8601, data: object}`.

| Событие | data | Получатель |
| --- | --- | --- |
| `message.created` | `{message: Message}` — тот же Message, что в REST | Все подключённые устройства обоих участников |
| `conversation.updated` | `{conversationId}` | Оба участника после сообщения, блокировки/разблокировки или удаления аккаунта; перечитать REST |
| `invitation.created` | `{invitationId}` | Оба участника: перечитать входящие/исходящие через REST |
| `invitation.updated` | `{invitationId,status,conversationId}` | Оба участника при accepted/declined/cancelled; conversationId может быть null |
| `conversation.read` | `{conversationId,lastReadSequence,unreadCount,totalUnreadCount}` | Только устройства пользователя, отметившего прочтение |

`message.created.eventId` равен ID сообщения; повтор REST с тем же clientMessageId не создаёт сообщение и повторно не публикует событие. Остальные eventId — независимые UUID. `conversation.read` не является уведомлением собеседнику «он прочитал»: в этом MVP это синхронизация собственных устройств.

События приглашений создаются в PostgreSQL вместе с действием, отправляются обработчиком с повторной проверкой статуса, срока, сессии и блокировок. eventId стабилен при повторах; очередь не воспроизводит события offline-клиенту после подключения. Просроченное pending не отправляется; отдельного события expired нет, нужен REST/таймер клиента. Push-адаптер и очередь реализованы; реальная FCM/APNs доставка не проверена. Блокировки и удаление участника публикуют conversation.updated только с ID; жалобы и отметки встречи событий не создают.

## Восстановление и порядок

1. Хранить последний **непрерывно полученный** sequence по каждому диалогу. Одного максимума недостаточно: событие 12 не доказывает получение 11.
2. Обработчики подключить до соединения. При connect обновить список диалогов через REST, затем загрузить пропуски `GET .../messages?afterSequence=N&limit=50`.
3. Пока `hasMore=true`, продолжать с `nextAfterSequence`. Объединять историю и события по message.id/sequence, выводить по sequence. При обнаружении разрыва опять запрашивать пропуски.
4. HTTP-отправку после сетевого сбоя повторять с исходными clientMessageId **и текстом**. Новый UUID означает новое сообщение. 201 — новая запись, 200 — сохранённый повтор, 409 — ключ использован с другим текстом.
5. При otherUser.isDeleted=true очистить все сохранённые тексты этого автора и превью; перечитать историю с tombstone-сообщениями (text=null, isDeleted=true). afterSequence не обновляет старый кэш! Игнорировать поздние пакеты с текстом уже удалённого автора. Проверять состояние при reconnect, поскольку событие удаления тоже может потеряться.
6. `lastReadSequence` применять через max локального и полученного значения. Счётчики из старого события могут устареть; при reconnect/сомнениях перечитать REST.

Доставка событий чата best effort: сбой процесса после commit до emit теряет событие, но не сообщение. Для чата нет durable-очереди событий, их автоматического replay или гарантии «ровно один раз». Параллельные HTTP-запросы могут опубликовать события не в порядке sequence; сортировка/восстановление обязательны. Встроенный Socket.IO connection-state recovery не включён, чтобы не воспроизводить старые приватные пакеты после смены прав. Для приглашений используется очередь этапа 7, но это тоже не гарантирует получение клиентом: отсутствие подключённых сокетов завершает задание. После reconnect обновить приглашения через REST.

## Авторизация, блокировки, лимиты

На handshake проверяется текущий accessToken. Непринятый handshake даёт `connect_error` с `data.code=UNAUTHORIZED`; не выводить/логировать сам токен. На сервере сохраняется только его хеш. Перед каждым исходящим событием заново проверяются срок/отзыв/ротация сессии, членство в диалоге и блокировки. Неактивные соединения перепроверяются раз в 5 секунд и отключаются при недействующей сессии. Уже переданный по сети пакет отозвать невозможно.

После refresh старый сокет недействителен: установить новый `socket.auth = {accessToken: newAccessToken}` и заново подключиться, затем восстановить данные через REST. При `io server disconnect` автоматическое переподключение Socket.IO не заменяет этот шаг. При logout очистить клиентский кэш и закрыть сокет.

При блокировке в любую сторону message.created и conversation.read подавляются; история REST остаётся доступна участникам, sendingAllowed=false, отправка (включая повтор) даёт 403. Отметка прочтения остаётся разрешена, но её событие тоже подавлено — свои устройства обновляют REST. conversation.updated с одним ID разрешён даже при блокировке/удалении собеседника: он позволяет получить новое sendingAllowed/isDeleted через REST. Удалившийся пользователь теряет все сессии и отключается от сокета.

Один экземпляр API, без Redis и общего Socket.IO adapter. Максимум 5 одновременных соединений на пользователя, handshake с валидным токеном — 30/мин, входящий пакет — до 16 KiB. У HTTP отдельные PostgreSQL-лимиты: запросы чата 120/мин, отправка 60/мин, прочтение 60/мин. Несколько экземпляров API и большие нагрузки ещё не проверены.

Официальные источники: [инициализация](https://socket.io/docs/v4/server-initialization/), [middleware](https://socket.io/docs/v4/middlewares/), [параметры сервера](https://socket.io/docs/v4/server-options/), [гарантии доставки](https://socket.io/docs/v4/delivery-guarantees/).
