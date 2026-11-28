# FreeStyle Libre 3 / 3 Plus: можно ли подключить напрямую

Вопрос: подключается ли xDrip4iOS к Libre 3 / 3 Plus напрямую (NFC + Bluetooth) или только как «последователь» через облако LibreLinkUp? Ответ основан только на исходном коде xDrip4iOS **7.2.1, коммит `f7447f1`** (11.11.2026), клон в `../xdripswift-reference`. Пути ниже указаны относительно папки `xDrip/` этого клона.

Libre 3 в GlucoDiary **не реализован**. Этот документ нужен, чтобы решить, делать ли это.

## Короткий ответ

**Да, напрямую, но с двумя внешними условиями.** В xDrip4iOS 7.2.1 два независимых пути для Libre 3:

1. **Прямое подключение** — `CGMLibre3Transmitter` (`BluetoothTransmitter/CGM/Libre/Libre3/CGMLibre3Transmitter.swift`, около 6 000 строк в папке `Libre3/`). Один раз NFC, затем Bluetooth; показания глюкозы идут без интернета.
2. **Последователь LibreLinkUp** — `Managers/LibreLinkUp/LibreLinkUpFollowManager.swift` (строка 372: «must be a Libre 3 (or Libre 3 Plus) sensor»). Данные из облака Abbott. Для GlucoDiary запрещено требованием «no Abbott cloud, no LibreLinkUp».

Прямое подключение в коде помечено как экспериментальное: «Experimental import: use the account that started this sensor…» (`Storyboards/en.lproj/Libre3.strings`, строка 8). Протокольная часть почти целиком взята из проекта RoundWhiteDiscKit (лицензия MIT, `Libre3/license.md`).

## Что нужно прямому подключению

### 1. «Удостоверение приложения» — скачивается из интернета

Libre 3 шифрует связь (ECDH на кривой P-256, AES-CCM, рукопожатие из шести фаз: `Protocol/Pairing/Libre3PairingFlow.swift`, `Libre3SessionKey.swift`). Сенсор принимает только телефон, предъявивший сертификат, которому сенсор доверяет: 162-байтный сертификат и закрытый ключ P-256 (`Libre3PhoneCert.swift`, `Libre3SessionKey.swift`, `Libre3AppIdentity`).

- **В приложение не входят:** «Certificate supplied at runtime, this application bundles no app identity» (`Libre3PhoneCert.swift:12`).
- **Скачиваются при первом подключении** из сети Arweave: `https://arweave.net/…` или `https://turbo-gateway.com/…` (`Libre3IdentityStore.swift:22`, загрузка — строка 106 и далее). Файл сжат LZMA, проверяется по SHA-256, вшитому в код (`Libre3IdentitySource.current`), и хранится в связке ключей только этого устройства (`Libre3CredentialStore.swift:87`, `AfterFirstUnlockThisDeviceOnly`).
- **После скачивания работает без сети:** «Saved sensor connections work offline» (`Libre3.strings`).
- **Происхождение:** код не говорит, откуда эти ключи. Раз сенсор Abbott их принимает, это ключевой материал, который сенсор считает принадлежащим приложению Abbott. Мы не можем проверить, как он получен и законно ли его использовать. Если Abbott заменит сертификаты в новых сенсорах, понадобится новая загрузка; в коде для этого есть версии («Check for a newer credential version…»).

### 2. «Receiver ID» — привязка сенсора к приложению

Сенсор запоминает 32-битный Receiver ID того приложения, которое его запустило, и отказывает другому (NFC-ошибка `0xB1`, `Libre3ReceiverID.swift:83–90`). Отсюда два сценария (`Libre3NFCActivationModels.swift:161–162`):

- **Новый, ещё не запущенный сенсор:** приложение само запускает его (`activateFreshSensor`) со своим Receiver ID. Срок работы начинается с этого момента. После этого сенсор привязан к этому приложению; приложение Abbott его уже не подключит. Receiver ID нужно сохранить: «Reinstalling the app or restoring a backup does not restore its device-only credentials».
- **Сенсор, уже запущенный в приложении Abbott:** нужен Receiver ID этого приложения. Он вычисляется из **LibreView Account ID** (UUID учётной записи Abbott). Способ вычисления разный для приложений «FreeStyle Libre 3» и «Libre by Abbott» (`Libre3ReceiverID.Derivation`). Account ID можно ввести вручную или узнать входом в **облако LibreView**: `POST https://api.libreview.io/llu/auth/login` с e-mail и паролем (`Libre3AccountLookup.swift:37`). Вход необязателен, но без него нужно знать свой Account ID.

### 3. Значения глюкозы

Сенсор Libre 3 сам передаёт готовые значения в мг/дл и тренд (`Protocol/DataPlane/Libre3RealtimeGlucoseReading.swift`: `readingMgDL`, `currentGlucoseMgDL`, `trendKind`). Локальный алгоритм калибровки, как для Libre 2, не нужен. Есть догрузка истории (`Libre3HistoricalBackfill.swift`) и счётчик минут работы (`lifeCount`). Он подходит как `sensorMinute` в `SensorReading`.

### 4. Тесты и проверка

Тесты xDrip4iOS для Libre 3 (`xDrip Tests/Libre3/`, ~1 600 строк) используют **синтетические** данные: «Entirely synthetic certificates and secrets, no sensor capture or vendor app identity» (`Libre3Phase6ResponseTests.swift:129`). Записанных данных реального сенсора, как 176 кадров Libre 2, нет. По комментарию в коде на живом сенсоре проверен **американский** Libre 3 Plus (прошивка 1.4.2.30, 19.08.2026, `Libre3ReceiverID.swift`). Про европейский Libre 3 Plus в коде ничего не сказано.

## Что это значит для GlucoDiary

| Требование GlucoDiary | Libre 2 Plus EU (сейчас) | Libre 3 по образцу xDrip4iOS |
|---|---|---|
| Без сети для данных глюкозы | да | показания — да; **но первая настройка скачивает ключи из Arweave** |
| Без облака Abbott | да | да, если Account ID ввести вручную; вход в LibreView — облако Abbott |
| Ключи шифрования | вычисляются из данных сенсора | **чужие закрытые ключи «как у приложения Abbott»**, происхождение неизвестно |
| Сенсор, запущенный в приложении Abbott | подключается одним NFC-сканированием | нужен Account ID / Receiver ID исходной учётной записи |
| Новый сенсор | запускается приложением Abbott | можно запустить из GlucoDiary, но тогда сенсор навсегда привязан к GlucoDiary |
| Записанные данные для тестов | есть (176 кадров) | нет, только синтетические |
| Лицензия | GPL-3.0 | GPL-3.0 + MIT (RoundWhiteDiscKit), совместимо |

Главные препятствия:
1. **Сетевой доступ.** Загрузка ключей — сетевой запрос. Требование «Ask me before … adding any network access» означает, что без вашего явного согласия это делать нельзя. Встроить ключи в исходный код GlucoDiary тоже плохо: xDrip4iOS сознательно этого не делает, а GlucoDiary публикуется под GPL с исходниками.
2. **Юридический и практический риск.** Подключение держится на ключах, которые сенсор принимает как ключи приложения Abbott. Abbott может отозвать или сменить их в новых партиях сенсоров, и тогда подключение перестанет работать без предупреждения.
3. **Нет записанных данных** для проверки расшифровки, в отличие от Libre 2.

## Как добавить Libre3Source, если решите

Архитектура это допускает: протокол `GlucoseSource` (`GlucoDiary/Sensor/GlucoseSource.swift`).

- **Без изменений:** дневник (`DiaryStore.swift`, `diary-v1.json`), отчёты (`ReportsView.swift`), хранилище показаний (`SensorReadingStore`, `sensor-readings-v1/`) и тревоги (`SensorAlarms.swift`). Они работают с `SensorReading(date, mgdl, serial, sensorMinute, source)` и не знают о типе сенсора.
- **Новое:** папка `GlucoDiary/Sensor/Libre3/`. В ней перенесённые из xDrip4iOS `Protocol/` (Pairing, BLE, Crypto, DataPlane), `Libre3IdentityStore`, `Libre3CredentialStore`, `Libre3NFCActivation*`, а также `Libre3Source: GlucoseSource` с `identifier = "libre3"`, `source = "libre3"` в показаниях, `sensorMinute = lifeCount`. Без `Libre3AccountLookup` (облако Abbott): Account ID только вручную.
- **Небольшие изменения:**
  - `SensorManager`: выбор активного источника, сейчас там один `Libre2PlusEUSource`.
  - `SensorSettingsSection`: выбор «Libre 2 Plus» / «Libre 3» перед «Подключить сенсор», поле Account ID и показ Receiver ID для восстановления.
  - Entitlements: связка ключей уже доступна, новых возможностей не нужно, кроме сетевого доступа.
- **Объём:** порядка 4–5 тыс. строк перенесённого кода плюс интерфейс и тесты.

## Рекомендация

Пока **не делать**. Прямое подключение Libre 3 в xDrip4iOS вышло в ноябре 2026 года, оно экспериментальное и требует сетевой загрузки ключей неизвестного происхождения. Это противоречит требованиям GlucoDiary «без сети» и «спросить перед сетевым доступом». Разумно вернуться к вопросу, когда:
- выйдут следующие версии xDrip4iOS, и будет видно, стабилен ли путь и не отозваны ли ключи;
- появятся записанные данные реального европейского Libre 3 Plus для тестов;
- вы явно решите, допустима ли одна сетевая загрузка ключей при первой настройке.

До тех пор GlucoDiary поддерживает только FreeStyle Libre 2 Plus (EU).
