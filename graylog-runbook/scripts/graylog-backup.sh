#!/bin/bash
# Бэкап Graylog: настройки (MongoDB), конфиги docker compose, тома Docker.
# Хранение: BACKUP_DIR, старые файлы удаляются через KEEP_DAYS дней.

set -u
umask 077

COMPOSE_DIR="/home/greylog/graylog"
BACKUP_DIR="/home/greylog/backup-graylog"
KEEP_DAYS=30

# yes = копировать ещё и сами логи и сертификаты Data Node. На время копирования
#       Graylog и Data Node останавливаются (приём логов приостанавливается).
# no  = только настройки, остановки нет, но логи в бэкап не попадают.
WITH_LOGS="yes"

PROJECT="$(basename "$COMPOSE_DIR")"
DATE=$(date +%Y%m%d_%H%M%S)
HELPER_IMAGE="python:3.12-alpine"   # уже скачан для tg-relay, нужен только ради tar
FAIL=0
STOPPED=0

mkdir -p "$BACKUP_DIR"
cd "$COMPOSE_DIR" || { echo "Нет папки $COMPOSE_DIR"; exit 1; }

cleanup() {
  if [ "$STOPPED" -eq 1 ]; then
    echo "[$(date +%F_%T)] Запуск Data Node и Graylog..."
    docker compose start datanode graylog
  fi
}
trap cleanup EXIT

backup_volume() {
  local vol="$1" name="$2" out="graylog-vol-$2-$DATE.tar.gz"
  if docker volume inspect "$vol" >/dev/null 2>&1; then
    docker run --rm -v "$vol":/data:ro -v "$BACKUP_DIR":/backup "$HELPER_IMAGE" \
      sh -c "tar czf /backup/$out -C /data . && chown $(id -u):$(id -g) /backup/$out && chmod 600 /backup/$out" \
      || { echo "ОШИБКА: не удалось скопировать том $vol"; FAIL=1; }
  else
    echo "Том $vol не найден, пропускаю"
  fi
}

echo "[$DATE] 1/4 Конфиги compose (.env, docker-compose*.yml, relay)"
tar czf "$BACKUP_DIR/graylog-configs-$DATE.tar.gz" -C "$(dirname "$COMPOSE_DIR")" "$PROJECT" \
  || { echo "ОШИБКА: не удалось заархивировать конфиги"; FAIL=1; }
docker compose images > "$BACKUP_DIR/graylog-versions-$DATE.txt" 2>&1

echo "[$DATE] 2/4 Настройки Graylog (MongoDB): входы, потоки, алерты, пользователи, Sidecar"
MONGO_FILE="$BACKUP_DIR/graylog-mongo-$DATE.archive.gz"
if docker compose exec -T mongodb mongodump --quiet --archive --gzip --db=graylog > "$MONGO_FILE" && [ -s "$MONGO_FILE" ]; then
  echo "    готово: $(du -h "$MONGO_FILE" | cut -f1)"
else
  echo "ОШИБКА: mongodump не отработал"
  rm -f "$MONGO_FILE"
  FAIL=1
fi

echo "[$DATE] 3/4 Тома Docker"
if [ "$WITH_LOGS" = "yes" ]; then
  echo "    остановка Graylog и Data Node на время копирования"
  STOPPED=1
  docker compose stop graylog datanode
  backup_volume "${PROJECT}_graylog-data" "graylog-data"
  backup_volume "${PROJECT}_datanode-data" "datanode"
else
  backup_volume "${PROJECT}_graylog-data" "graylog-data"
fi

echo "[$DATE] 4/4 Удаление бэкапов старше $KEEP_DAYS дней"
find "$BACKUP_DIR" -type f \( -name 'graylog-*.tar.gz' -o -name 'graylog-*.archive.gz' -o -name 'graylog-versions-*.txt' \) -mtime +"$KEEP_DAYS" -delete

echo "Файлы этого бэкапа:"
ls -lh "$BACKUP_DIR"/*"$DATE"* 2>/dev/null

if [ "$FAIL" -ne 0 ]; then
  echo "[$DATE] Бэкап завершён С ОШИБКАМИ, смотри сообщения выше"
  exit 1
fi
echo "[$DATE] Бэкап успешно завершён. Файлы сохранены в $BACKUP_DIR"
