# XUIGeofilesUpdater

## Описание

Автоматическое ежедневное обновление файлов GeoIP и GeoSite для 3X-UI. Проверяет загруженные файлы и перезапускает Xray только при изменениях.

Обновляются `geoip.dat`, `geosite.dat` и варианты `_IR`/`_RU`.

Поддерживаемые системы: Linux; root, systemd, cron, 3X-UI.

## Установка

```bash
sudo bash -c 's=$(curl -fsSL https://raw.githubusercontent.com/sngvy/XUIGeofilesUpdater/main/XUIGeofilesUpdater.sh) && [[ -n $s ]] && bash <(printf "%s\n" "$s")'
```

## Настройка

- **Расписание:** время ежедневного обновления в формате ЧЧ:ММ.

## Удаление

```bash
sudo bash -c 's=$(curl -fsSL https://raw.githubusercontent.com/sngvy/XUIGeofilesUpdater/main/XUIGeofilesUpdater.sh) && [[ -n $s ]] && bash <(printf "%s\n" "$s") --uninstall'
```

Удаляются обновлятор, его расписание и резервные копии. Рабочие геофайлы и панель 3X-UI сохраняются.

## Файлы и службы

| Путь | Назначение |
|---|---|
| `/usr/local/bin/xui-geofiles-update.sh` | Обновление файлов GeoIP/GeoSite |
| `/var/backups/xui-geofiles/` | Последние три успешные резервные копии геофайлов, а также копии для восстановления при ошибках |

| Служба | Назначение |
|---|---|
| `crontab root` | Запуск по расписанию |
| `x-ui.service` | Служба панели 3X-UI |

## Диагностика

```bash
# Расписание обновлений
sudo crontab -l

# Журнал обновлений
sudo journalctl -t xui-geofiles

# Состояние панели
systemctl status x-ui.service
```
