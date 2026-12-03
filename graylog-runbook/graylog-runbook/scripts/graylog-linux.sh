#!/bin/bash
# Подключение Linux-хоста к Graylog через rsyslog: события безопасности (входы, sudo) и ошибки ядра.
# Запуск: sudo ./graylog-linux.sh
GRAYLOG_IP="192.0.2.10"
GRAYLOG_PORT="514"
CONF="/etc/rsyslog.d/90-graylog.conf"

if [ "$(id -u)" -ne 0 ]; then echo "Запустите через sudo"; exit 1; fi

if ! command -v rsyslogd >/dev/null 2>&1; then
  echo "rsyslog не установлен. Установите (apt install rsyslog или dnf install rsyslog) и запустите скрипт снова."
  exit 1
fi

# другие файлы, которые уже шлют на Graylog (чтобы не было дублей)
for f in $(grep -ls "$GRAYLOG_IP" /etc/rsyslog.d/* 2>/dev/null | grep -v "$CONF"); do
  echo "ВНИМАНИЕ: $f тоже отправляет на Graylog, проверьте дубли"
done

[ -f "$CONF" ] && cp "$CONF" "$CONF.bak.$(date +%F-%H%M)"
cat > "$CONF" <<EOT
# Graylog: события безопасности (входы, sudo) и ошибки ядра
auth,authpriv.* @@${GRAYLOG_IP}:${GRAYLOG_PORT};RSYSLOG_SyslogProtocol23Format
kern.err @@${GRAYLOG_IP}:${GRAYLOG_PORT};RSYSLOG_SyslogProtocol23Format
EOT

# отключить склейку одинаковых сообщений (иначе пачка неудачных входов превращается в одну строку)
sed -i 's/^\$RepeatedMsgReduction[[:space:]]\+on/$RepeatedMsgReduction off/' /etc/rsyslog.conf

# SELinux (AlmaLinux и др.)
if command -v getenforce >/dev/null 2>&1 && [ "$(getenforce)" = "Enforcing" ]; then
  setsebool -P rsyslog_use_network 1 && echo "SELinux: rsyslog_use_network включён"
fi

if ! rsyslogd -N1 >/dev/null 2>&1; then
  echo "ОШИБКА в конфиге rsyslog:"; rsyslogd -N1; exit 1
fi

systemctl enable rsyslog >/dev/null 2>&1
systemctl restart rsyslog
sleep 1
echo "rsyslog: $(systemctl is-active rsyslog)"

if timeout 3 bash -c "</dev/tcp/${GRAYLOG_IP}/${GRAYLOG_PORT}" 2>/dev/null; then
  echo "Связь с Graylog: OK"
else
  echo "Связь с Graylog: НЕТ (проверьте сеть и фаервол)"
fi

logger -p authpriv.notice "graylog-setup: тест с $(hostname)"
echo "Тестовое сообщение отправлено"
