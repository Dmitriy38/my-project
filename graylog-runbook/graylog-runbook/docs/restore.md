# Восстановление Graylog (перенос на новую ВМ или после поломки)

> Архивы содержат пароли и токены (`.env`, база настроек). Хранить как секрет.

## Что в бэкапе (`scripts/graylog-backup.sh`)
| Файл | Содержимое |
|---|---|
| `graylog-configs-ДАТА.tar.gz` | папка с `docker-compose.yml`, `docker-compose.override.yml`, `.env`, `relay/` |
| `graylog-mongo-ДАТА.archive.gz` | все настройки: входы, потоки, алерты, уведомления, пользователи, токены, Sidecar |
| `graylog-vol-graylog-data-ДАТА.tar.gz` | служебные данные сервера Graylog |
| `graylog-vol-datanode-ДАТА.tar.gz` | логи и сертификаты Data Node (только при `WITH_LOGS="yes"`) |
| `graylog-versions-ДАТА.txt` | версии образов на момент бэкапа |

> Полное восстановление на отдельной ВМ ещё не отрабатывалось, шаги ниже составлены по устройству
> стека. Проверку нужно сделать до того, как на бэкап начнут полагаться.

## Шаги
1. **Новая ВМ:** Ubuntu 24.04, не меньше 12 ГБ ОЗУ. Лучше выдать тот же IP, тогда источники перенастраивать не нужно.
   Установить Docker и задать параметр OpenSearch:
   ```bash
   echo "vm.max_map_count=262144" | sudo tee /etc/sysctl.d/99-graylog.conf
   sudo sysctl --system
   ```
2. **Файлы бэкапа** (одной даты) положить в `/tmp/restore/`.
3. **Конфиги:**
   ```bash
   tar xzf /tmp/restore/graylog-configs-*.tar.gz -C /home/greylog/
   ```
   Если IP новый, поправить `GRAYLOG_HTTP_EXTERNAL_URI` в `docker-compose.yml`.
4. **Создать контейнеры и тома без запуска:**
   ```bash
   cd /home/greylog/graylog && docker compose create
   ```
5. **Тома** (если архивы есть):
   ```bash
   docker run --rm -v graylog_graylog-data:/data -v /tmp/restore:/backup python:3.12-alpine sh -c "cd /data && tar xzf /backup/graylog-vol-graylog-data-*.tar.gz"
   docker run --rm -v graylog_datanode-data:/data -v /tmp/restore:/backup python:3.12-alpine sh -c "cd /data && tar xzf /backup/graylog-vol-datanode-*.tar.gz"
   ```
6. **Настройки (MongoDB):**
   ```bash
   docker compose up -d mongodb && sleep 15
   docker compose exec -T mongodb mongorestore --archive --gzip --drop < /tmp/restore/graylog-mongo-*.archive.gz
   ```
7. **Запуск:** `docker compose up -d`. Первый запуск Data Node занимает несколько минут.
   Если Data Node не поднялся (особенно без архива его тома), открыть в интерфейсе раздел Data Nodes:
   возможно, потребуется заново выдать сертификат.
8. **Если IP сменился:**
   - MikroTik: `/system logging action set [find name=graylog] remote=НОВЫЙ_IP` (плейбук `mikrotik-logging.yml`
     существующее действие не обновляет).
   - Linux: заменить IP в `/etc/rsyslog.d/90-graylog.conf`, `systemctl restart rsyslog`.
   - Windows: адрес Beats хранится в конфигурациях Sidecar в Graylog (меняется один раз), а `server_url` в
     `sidecar.yml` лежит на каждой машине. Поэтому проще оставить IP или завести DNS-имя для Graylog.
9. **Проверка:** вход в веб-интерфейс, все входы `Running`, Sidecar-агенты `Running`, свежие сообщения в Search,
   тестовый алерт (`/log warning message=graylog-test` на роутере) дошёл в Telegram.
