# Прошивка BL616 для USB-клавиатуры

Для **Sipeed Tang Nano 20K версии 3923**. Для версии 3921 не подходит.

| файл | что это |
|---|---|
| `fpga_companion_nano20k_v3923_f12.bin` | FPGA Companion v1.4.37, которая передаёт F12 в ПЛИС |
| `flash_companion_f12.ini` | настройка для BLFlashCube: записать её по адресу `0x40000` |
| `LICENSE.txt` | лицензия FPGA Companion, Apache 2.0 |

Это [FPGA Companion](https://github.com/MiSTle-Dev/FPGA-Companion) проекта
MiSTle-Dev, файл `fpga_companion_nano20k_v3923.bin` из
[выпуска v1.4.37](https://github.com/MiSTle-Dev/FPGA-Companion/releases/tag/v1.4.37).
Изменено в нём одно: клавиша меню заменена с F12 (`0x45`) на код `0xFF`,
которого у клавиатур нет. Это четыре константы, меняет их
`tools/companion_f12.py` из исходников Спектрума. Без этого F12, то есть
NMI, до машины не доходит; остальные клавиши работают и с обычной прошивкой.

## Если FPGA Companion на плату ещё не ставили

Сначала нужна обычная установка из того же выпуска: файл
`flash_nano20k_v3923.ini` записывает и первую ступень (Partner, адрес `0x0`),
и саму Companion. Без первой ступени эта прошивка не запустится.

## Запись

1. Отключить плату, зажать **UPDATE** и, не отпуская, подключить её прямо к
   компьютеру, без хаба. Появится новый COM-порт.
2. В [BLFlashCube](https://github.com/bouffalolab/bouffalo_sdk/tree/master/tools/bflb_tools/bouffalo_flash_cube)
   выбрать `flash_companion_f12.ini` из этой папки и этот порт. В списке
   должна быть одна строка, с адресом `0x40000`. Нажать Download.
3. Отключить плату и подключить через хаб с питанием, уже без кнопки.

Вернуть обычную прошивку: те же шаги с `flash_nano20k_v3923.ini` из выпуска.

SHA-256 файла `.bin`:
`eae58d94f2762d0a969d878bf23d9256c1415ab88be4082044fdcad86cd486de`
