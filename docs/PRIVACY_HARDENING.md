# Проверка приватности, 6 декабря 2026

Рабочая ветка `fix/privacy-hardening`, отдельный worktree `FullGram-privacy`. Исходная ветка `release/next` и её незакоммиченные изменения не изменялись. Ghost Mode не менялся. Push, релиз и развёртывание Worker не выполнялись.

## Сверка релиза

- Удалённая и локальная `release/next`: `d6df46c5ace2c31effab135ebe17091aa6250b77`.
- Реальный тег `build-3861`: `1e9b31f3c2bfed70d126c9c6da59bf2ccdbaade7`, `Revise README for clarity and additional details`. Это другой коммит; нельзя считать тег точным снимком ветки выпуска. Тег не изменён.
- Загружен публичный `Telegram.ipa` из assets `build-3861`. SHA-256: `8e51fac6170b8fe28db3ae8cdc53b7eddedac6a30cae711ed54025eb657d7a29`, совпадает с digest GitHub asset. В извлечённом Info.plist: версия `13.3`, build `3861`, `NSAllowsArbitraryLoads = true`.
- В исходниках тега также включён глобальный ATS override. Текущая ветка содержит проверки заявленных плагином прав `net`/`clipboard`/`chat`, но не явного пользовательского согласия. Наличие конкретных защит в бинарнике IPA без исполнения/анализа машинного кода не доказано. Успешный workflow для d6df46c5ac сам по себе не доказывает соответствие тега этому коммиту.

## Исправления

Отдельное явное согласие на чувствительные действия всех плагинов, по умолчанию false; переход с предыдущих версий не выдаёт согласие автоматически. Пользователь может разрешить, отказаться или отозвать доступ в настройках плагинов. Движок проверяет актуальное согласие и включённость системы при каждом чувствительном вызове. Метаданные `@permission`, включая `all`/`*`, не обходят согласие. Права и согласие нужны одновременно. Защищены сеть, чтение/запись буфера, чтение данных чата, отправка и установка черновика. Повторная проверка стоит перед отложенными уведомлениями отправки/черновика и записью буфера. HTTP sink дополнительно проверяет согласие и принимает только HTTPS. Тестовая песочница чувствительные операции не выполняет.

Отзыв запрещает новые действия, но не отменяет уже переданные сети или Telegram операции. Согласие общее, не индивидуальное на каждый плагин. Отдельные права профиля не переработаны в этой задаче. Lua/Python/Rust используют общий host API; полноценная проверка всех VM на устройстве остаётся обязательной.

Убран глобальный `NSAllowsArbitraryLoads` из трёх plist (основное приложение, Bazel и Watch), шаблона Telegram/BUILD; в Watch project.yml значение false. Доменные исключения без доказанной необходимости не добавлены. Возможная регрессия HTTP-страниц, медиа и локальных AI endpoint должна быть проверена на iPhone; при необходимости следует добавить узкое исключение для конкретной функции, а не возвращать глобальный override.

## Что получает Worker

По клиентскому коду и обработчикам Worker:

| Функция | Передаваемые данные и назначение |
| --- | --- |
| `/auth/session` | Числовой peerId, deviceSecret, при подключении proof; авторизация и привязка устройства. DeviceSecret передаётся по HTTPS, на сервере используется его хеш. Удалять его без замены протокола нельзя. |
| Telegram WebApp / бот | initData с Telegram-полями и подписью для проверки, адресованные боту сообщения/команды и данные отправителя. Подписанные поля initData нельзя удалить перед проверкой подписи. |
| Бета-доступ | ID, код приглашения, хеш устройства, статусы/даты; необходимы для ограничения и отзыва доступа. |
| Косметика | ID, frameId/customFrameUrl, profileEffectId, nickColor/nickGlow; при загрузке — imageBase64 и ext. Это необходимые поля синхронизации; URL и выбранная косметика становятся частью облачного каталога. |
| Администрирование | Выбранные ID/username для выдачи бейджей, данные NFT, визуальной экономики и публикации плагинов. Эти username являются целями админских операций и сохранены. |
| Сеть | Cloudflare принимает IP и HTTP-метаданные на инфраструктурном уровне. Этот патч не меняет настройки логирования Cloudflare и сроки хранения провайдера. |

Подтверждённое лишнее хранение: `username` в `beta_users_v1`. Проверки доступа и список бета-пользователей используют ID; username не нужен. Убрана передача этого поля из обработчиков бота/WebApp в redeemBetaInvite, убрано его добавление в запись. Перед каждым сохранением бета-таблицы поле также удаляется из старых записей. Это не немедленная миграция production KV: старые данные исчезнут только после будущей записи обновлённым Worker. Деплой не выполнялся. Получение username в исходном Telegram update/initData остаётся неизбежным для этих протоколов; утверждать, что Worker больше не получает username вообще, нельзя.

## Выполненные проверки на Windows

- `python -m unittest discover -s tools -p test_privacy_hardening.py -v`: 3 проверки исходников — ATS, живые проверки согласия в host API, явный UI отказа/отзыва. Это не runtime-тесты Swift.
- `node --test tools/cloudflare-worker/test/auth.test.mjs tools/cloudflare-worker/test/privacy.test.mjs`: 4 теста — авторизация/привязка устройства, legacy sessions, размер тела запроса, удаление username при сохранении с сохранением статуса доступа.
- `python tools/ci_checks.py`: все доступные проверки прошли.
- `git diff --check`: без ошибок.
- Swift/Xcode/iOS-сборка на Windows не выполнялись.

## Проверка на iPhone до выпуска

Для Lua/Python/Rust проверить network/clipboard/send/draft: свежая установка, обновление со старой версии, отказ, разрешение, отзыв без перезагрузки VM, фоновые хуки; отдельно отмену отложенного действия при отзыве. Убедиться, что при блокировке не появляются сетевые запросы, системное чтение буфера и сообщения. Проверить оба имени каждого API (плоское и namespaced), `all`/`*`, выключение системы плагинов и тестовую песочницу. Проверить существующие права и обычные нечувствительные функции.

Проверить авторизацию Worker, подключение нового устройства и отказ чужому устройству, косметику/рамки, бета-активацию/отзыв и админский список. Проверить HTTP/HTTPS браузер, медиа, AI endpoint, Watch; извлечь ATS из нового IPA. Для Worker нужен отдельный тестовый deployment, не production.

## Тестовый IPA без публикации

На Mac с подходящим Xcode и зависимостями из versions.json, в этом worktree, после инициализации submodules подготовить локальную конфигурацию API/bundle ID (секреты не коммитить). Использовать конфигурацию проекта для своего аккаунта:

```sh
python3 build-system/Make/Make.py --cacheDir="$HOME/fullgram-bazel-cache" build \
  --xcodeManagedCodesigning --disableProvisioningProfiles --skipDsym \
  --configurationPath=build-input/active-configuration.json \
  --configuration=release_arm64 --buildNumber=3862 \
  --outputBuildArtifactsPath=build/privacy-artifacts
```

Файл `active-configuration.json` должен существовать и быть подготовлен для вашего окружения (CI генерирует его, в чистом checkout он не гарантирован). IPA из этого режима требует подходящей подписи для установки на iPhone. Локальная команда не создаёт GitHub Release. Альтернатива после отдельного разрешения на push: workflow_dispatch с `configuration=release_arm64`, `create_release=false`; текущая задача push не разрешает и он не выполнялся. Наличие файла в workflow не заменяет проверку встроенного Info.plist после сборки.


## Изменённые файлы

- `submodules/Display/Source/FullGramPluginManager.swift`
- `submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/FullGramPluginsScreen.swift`
- `tools/cloudflare-worker/src/index.js`
- `Telegram/BUILD`, `Telegram/Telegram-iOS/Info.plist`, `Telegram/Telegram-iOS/InfoBazel.plist`
- `Telegram/WatchApp/project.yml`, `Telegram/WatchApp/tgwatch Watch App/Info.plist`
- `README.md`, `docs/PLUGIN_API.md`, `docs/PRIVACY_HARDENING.md`
- `tools/test_privacy_hardening.py`, `tools/cloudflare-worker/test/privacy.test.mjs`


### Точная команда GitHub Actions для этой ветки

После отдельного разрешения на push и появления ветки `fix/privacy-hardening` на GitHub:

```sh
gh workflow run build.yml --repo shermanko/FullGram --ref fix/privacy-hardening -f configuration=release_arm64 -f create_release=false -f skip_cache=false
```

В интерфейсе: Actions → Build FullGram → Run workflow → выбрать `fix/privacy-hardening` → `release_arm64` → снять `Create GitHub Release with Telegram.ipa` → Run workflow. Флаг по умолчанию true, его нужно явно отключить. Скачать `FullGram-ipa` из Artifacts успешного запуска. Push в `fix/**` сам не запускает этот workflow; workflow_dispatch разрешает build, а `inputs.create_release=false` исключает шаг Create GitHub Release. Без публикации ветки на GitHub эта команда не соберёт локальные изменения; в текущей задаче push и dispatch не выполняются. Для локального Mac использовать команду выше.
