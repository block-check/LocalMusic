# Ресурсы интерфейса

Исходные IPA хранятся на уровень выше Git-проекта: `../original-1.1.60.ipa`
и `../yandex-music-260-ios5.ipa`. В Git нет исходных IPA; выбранные картинки
находятся в `App/Assets/`, иконки приложения — в `App/`.


По запросу пользователя взяты выбранные PNG из предоставленного им файла
`yandex-music-260-ios5.ipa`. SHA256 источника:
`c464806d04c805e493f6566eb28cd3e1be10577c1f2ac1c78be9ecd1fa24345d`.

Основной агент визуально просмотрел контактный лист иконок и оба листа из
80 кандидатов 2026-11-27. В выбранных изображениях нежелательный текст или
водяные знаки не замечены. Это проверка изображений; она ничего не утверждает
о поведении исполняемого файла приложения-источника.

Скопированы 52 исходных PNG: четыре иконки приложения и 24 пары ресурсов
обычного/Retina-разрешения. Их байты, PNG-метаданные, CgBI и встроенные профили
сохранены без изменений. Соответствия ZIP-элементов назначениям, размеры и
SHA256 каждого файла находятся в [asset-manifest.json](asset-manifest.json).

| Группа | Ресурсы, каждый с обычной и `@2x` версией | Назначение |
|---|---|---|
| Иконки | `Icon`, `Icon-Small` | `App/`, 57/114 и 29/58 пикселей |
| Воспроизведение | `player_play`, `player_pause`, `player_prev`, `player_next` и их `_pressed` варианты | `App/Assets/` |
| Повтор | `player_repeat_off`, `player_repeat_on`, `player_repeat_track` | `App/Assets/` |
| Перемешивание | `player_shuffle_off`, `player_shuffle_on` | `App/Assets/` |
| Обложка и загрузка | `cover_placeholder`, `download_icon` | `App/Assets/` |
| Главная вкладка | `main_page_icon`, `main_page_icon_active` | `App/Assets/` |
| Поиск | `find_icon`, `find_icon_activ` | `App/Assets/` |
| Плейлисты | `pl_icon`, `pl_icon_activ`, `player_list` | `App/Assets/` |
| Радио | `radio_icon`, `radio_icon_activ` | `App/Assets/` |

`about_icon`, неподдерживаемые AirPlay/like/dislike, неиспользуемые настройки,
фоновые и остальные ресурсы не импортированы. Исполняемый код, динамические
библиотеки и сторонние загрузчики из IPA не копируются.

Импорт повторяется командой:

```bash
python3 tools/import_legacy_assets.py ../yandex-music-260-ios5.ipa --install-reviewed
```

Инструмент сверяет SHA256 источника, ограничивает размеры ZIP/PNG, проверяет
CRC всех PNG-чанков, границы и размеры изображения; разрешены только явно
выбранные PNG в корне `Payload/*.app/`. `extractall` не используется.

Для визуального просмотра CgBI были отдельно декодированы в стандартные PNG:
raw DEFLATE, все пять PNG-фильтров, перестановка BGR/BGRA и снятие premultiplied
alpha. Эти файлы лежат в игнорируемой Git директории `audit/asset-previews/` и
не поставляются приложению. Контактные листы находятся в
`audit/asset-icon-contact.png`, `audit/asset-contact-1.png` и
`audit/asset-contact-2.png`. Оригинальные ресурсы в приложении не перекодированы.

Проверки декодера и безопасного чтения ZIP:

```bash
python3 -m unittest discover -s tests -p test_asset_import.py -v
```
