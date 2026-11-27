# Независимые тексты и обложки

`LMContentClient` использует только прямой HTTPS к Яндексу через существующий
TLS-транспорт. Токен Keychain добавляется исключительно к запросу
`api.music.yandex.net/tracks/<numeric-id>/lyrics`. Запрашивается LRC; отсутствие
LRC (404, отсутствующая ссылка или пустой текст) вызывает один запрос TEXT.
Отсутствие обоих форматов возвращается как ошибка, без бесконечных повторов.
TLS/авторизационные ошибки не обходятся сменой сервера или отключением проверки.

Подпись запроса реализована заново по публично описанному протоколу:
HMAC-SHA256 над конкатенацией числового track ID и Unix timestamp, затем base64
и экранирование query. Использована публичная протокольная константа Android,
а не пользовательский OAuth-секрет. Источники протокола:

- [sign_request.py](https://github.com/MarshalX/yandex-music-api/blob/main/yandex_music/utils/sign_request.py)
- [tracks.py](https://github.com/MarshalX/yandex-music-api/blob/main/yandex_music/_client/tracks.py)
- [track_lyrics.py](https://github.com/MarshalX/yandex-music-api/blob/main/yandex_music/track/track_lyrics.py)

Ссылка downloadUrl не получает Authorization. Поддерживается только HTTPS к
точному `music-lyrics.s3-private.mds.yandex.net`, явно присутствующему в
[primary fixture](https://github.com/MarshalX/yandex-music-api/blob/main/tests/test_track_lyrics.py).
Если Яндекс сменит CDN, приложение выдаст ошибку до проверки нового домена.
Редиректы по-прежнему не разрешены.

Обложки получаются с точного `avatars.yandex.net`, без токена. Значение `%%`
в coverUri заменяется на `200x200` согласно
[Track.get_cover_url](https://github.com/MarshalX/yandex-music-api/blob/main/yandex_music/track/track.py).
Клиент возвращает NSData; декодирование UIImage относится к интерфейсу.
Максимальный принимаемый размер обложки 2 MiB, текста 1 MiB. Форматы изображения
и размеры после распаковки должна проверять UI-часть перед показом.

Foundation-парсер LRC понимает несколько временных меток у строки, сотые и
тысячные секунды, metadata, глобальный offset и стабильную сортировку. Положительный
offset сдвигает показ раньше (с вычитанием), отрицательный — позже; отрицательный
итог обрезается до нуля. Такую трактовку использует
[Subtitld LRC reader](https://subtitld.org/formats/lrc). Некорректные временные теги
не превращаются в число; при отсутствии меток возвращается обычный текст.
Лимиты размера, количества строк/меток и числовых значений защищают старый телефон
от неограниченного роста коллекций и переполнения.

`python3 tools/run_host_content_tests.py` компилирует настоящий LMContentClient.m
на GNUstep с fixture transport/credentials. HMAC-адаптер использует независимую
системную OpenSSL; ожидаемый вектор вычислен Python hashlib. Проверяются parser,
HTTP-запросы, разделение OAuth/CDN, fallback и hostile URL, а не UIKit или реальный
аккаунт Яндекса. Живой authenticated endpoint и iPhone пока не проверены.

Фактически выполнены 59 content-контрактов на GNUstep, ноль ошибок. Реальный
LMContentClient.m также скомпилирован для ARMv7 с iPhoneOS6.1 SDK. Показ изображения,
синхронное выделение строки и перемотка интерфейса проверяются отдельно на iOS.
