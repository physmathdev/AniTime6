# AniTime6 — AniTime для iOS 6

Полностью переписанный с нуля порт **AniTime 1.0.3** (Havoc / `xyz.cypwn.anitime`)
для iOS 6.0–6.1.6 (armv7 / armv7s).

Из исходного `.deb` перенесены оригинальные аниме-девочки и анимации:
`animated/0.gif … 9.gif`, `colon.gif`, `dot.gif` и `static/*.gif`.
На iOS 6 они декодируются через `ImageIO` (`CGImageSource`), а кадры
проигрываются через `CAKeyframeAnimation` с оригинальными задержками каждого
кадра GIF (у AniTime они неравномерные: например, первый кадр `0.gif`
держится 1.5 с, а `7.gif` — 5 секунд).

## Что изменено по сравнению с прошлой версией

- Старая нарисованная графика удалена полностью. Используются только
  оригинальные GIF-спрайты AniTime: одна девочка на каждую цифру.
- **Верхняя полоса iOS 6 возвращена.** `topBar` и `headerContainerView`
  принудительно остаются видимыми. Скрываются только штатные текстовые
  часы/дата (`TPLCDTextView`, `timeLabel`, `dateAndTetheringLabel`).
- Аниме-часы рисуются поверх верхней полосы, поэтому полоса видна как фон,
  а штатные часы её не перекрывают.
- Часы стали больше: базовая высота цифры теперь **72 pt** вместо 64 pt.
- Версия пакета: **1.0.0**.
- **Добавлены настройки в Settings → AniTime6**:
  - Enabled;
  - Animation Style: Animated / Static;
  - Clock Size: Small / Compact / Normal;
  - Digit Spacing: Very Tight / Tight / Normal / Wide;
  - Hide Date;
  - Time Format: 24-Hour / 12-Hour.
  Изменения применяются сразу, без respring.
- Сохранена локализованная строка даты над часами
  (`Суббота, 19 декабря` для русского языка).

## Файлы

```
Tweak.xm                    — весь код твика (MRC, iOS 6 SDK target)
Makefile / control          — сборка Theos
build.sh                    — сборка + перепаковка .deb
bin/rsync                   — минимальный rsync-shim (rsync не установлен)
prefs/                      — PreferenceLoader-бандл AniTime6Preferences
layout/Library/Application Support/AniTime6/
    animated/0..9.gif       — оригинальные анимированные спрайты AniTime
    animated/colon.gif      — двоеточие
    animated/dot.gif        — точка (из комплекта AniTime)
    static/0..9.gif         — статичные спрайты AniTime
    static/colon.gif, dot.gif
layout/Library/PreferenceLoader/Preferences/AniTime6.plist
layout/DEBIAN/postinst      — killall -9 SpringBoard после установки
layout/DEBIAN/postrm        — killall -9 SpringBoard после удаления
art/preview.png             — макет с верхней полосой iOS 6
art/preview.gif             — анимированное превью с реальными GIF AniTime
packages/com.physmath.anitime6_1.0.0_iphoneos-arm.deb
```

## Установка

1. Скопировать `.deb` в `/var/mobile/Media/Cydia/AutoInstall/`.
2. Открыть Cydia один раз — она установит пакет, `postinst` перезапустит
   SpringBoard.
3. Заблокировать экран.

Или вручную по SSH:

```sh
dpkg -i com.physmath.anitime6_1.0.0_iphoneos-arm.deb
killall -9 SpringBoard
```

Удаление:

```sh
dpkg -r com.physmath.anitime6
killall -9 SpringBoard
```

Пакет объявляет `Conflicts`/`Replaces` для старого `com.physmath.animelockclock`.

## Настройки

Открыть **Settings → AniTime6**. Значения по умолчанию:

| Параметр | Значение |
| --- | --- |
| Enabled | on |
| Animation Style | Animated |
| Clock Size | Normal |
| Digit Spacing | Normal |
| Hide Date | off |
| Time Format | 24-Hour |

Настройки хранятся в
`/var/mobile/Library/Preferences/com.physmath.anitime6.plist`.
Если нужно менять их вручную, после правки plist выполните
`killall -9 SpringBoard`.

## Сборка

```bash
./build.sh
```

Theos: `$THEOS` (по умолчанию `$HOME/TubeReplacerFix/theos`).
`rsync` в системе нет, поэтому `build.sh` добавляет `bin/rsync` в `PATH`
(мини-шим для копирования ресурсов Theos), а затем сам перепаковывает `.deb`
с `layout/Library`, `postinst` и prefs-бандлом.

## Как это работает на iOS 6

- Хук на `SBAwayView` (`layoutSubviews` / `didMoveToWindow`) создаёт
  `ATClockView` поверх верхней полосы.
- `ATClockView` содержит `UILabel` с датой, четыре `ATDigitView` и
  `ATDigitView` для двоеточия.
- `ATGIF` один раз читает GIF через `CGImageSourceCreateWithData`,
  вытаскивает кадры `CGImageSourceCreateImageAtIndex` и задержки из
  `kCGImagePropertyGIFUnclampedDelayTime` / `kCGImagePropertyGIFDelayTime`.
- `ATDigitView` анимирует `contents` слоя через дискретный
  `CAKeyframeAnimation` с `keyTimes`, поэтому сохраняется оригинальный
  тайминг кадров и бесшовное зацикливание.
- При смене минуты меняются только изменившиеся цифры (с задержкой 0.04 с
  между разрядами). Остальные продолжают свою GIF-анимацию без сброса.
- Анимации останавливаются при уходе `SBAwayView` из окна (разблокировка)
  и запускаются снова при блокировке.
- Настройки из Settings применяются через Darwin-уведомление
  `com.physmath.anitime6/preferences.changed`; кэш GIF и layout
  пересобираются на лету.
- Размер часов по умолчанию: высота 72 pt, ширина цифры 32.4 pt, ширина
  двоеточия 16.56 pt; группа центрируется по ширине экрана.