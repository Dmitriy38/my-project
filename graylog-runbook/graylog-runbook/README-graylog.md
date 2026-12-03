# Graylog: централизованный сбор и анализ логов (runbook)

Развёртывание Graylog 7.2 в Docker Compose на виртуальной машине Hyper-V для сбора логов с сетевого оборудования
(MikroTik), Linux- и Windows-серверов (включая контроллеры домена) с алертами в Telegram.

**Задача:** видеть, кто и что менял в инфраструктуре (правила firewall, учётные записи и группы AD, входы по SSH
и RDP), и получать оповещение о подозрительных событиях (перебор паролей, очистка журнала, отключение логирования).

**Масштаб:** 18 маршрутизаторов MikroTik, около 17 Windows-серверов (2 контроллера домена), около 8 Linux-хостов.
Статус: пилот на тестовой ВМ, подключение источников идёт поэтапно (см. раздел «Статус»).

## Содержание
1. [Архитектура](#архитектура)
2. [Структура репозитория](#структура-репозитория)
3. [Установка сервера](#установка-сервера)
4. [Подключение источников](#подключение-источников)
5. [Аудит Windows и Active Directory (GPO)](#аудит-windows-и-active-directory-gpo)
6. [Алерты и уведомления в Telegram](#алерты-и-уведомления-в-telegram)
7. [Бэкап и восстановление](#бэкап-и-восстановление)
8. [Проблемы и решения](#проблемы-и-решения)
9. [Безопасность и ограничения](#безопасность-и-ограничения)
10. [Статус и планы](#статус-и-планы)

## Архитектура
```mermaid
flowchart LR
  MT["MikroTik x18<br/>syslog UDP"] -->|514| G
  LX["Linux<br/>rsyslog TCP"] -->|514| G
  WIN["Windows и контроллеры домена<br/>Sidecar + Winlogbeat"] -->|5044 Beats| G
  subgraph VM["ВМ Hyper-V, Ubuntu 24.04, Docker Compose"]
    G["Graylog 7.2"] --> DN[("Data Node / OpenSearch")]
    G --> M[("MongoDB 7")]
    G -->|HTTP Notification| R["tg-relay (Python)"]
  end
  R -->|Bot API| TG["Telegram"]
```

Ключевая идея: Graylog сам ни на какие хосты не ходит (в отличие от опроса SNMP в Zabbix), он **принимает** логи.
Поэтому на каждом источнике нужно включить отправку:

| Источник | Как попадает в Graylog |
|---|---|
| MikroTik | встроенный syslog, настраивается Ansible-плейбуком |
| Linux | `rsyslog` (скрипт `graylog-linux.sh`) |
| Windows | Graylog Sidecar управляет Winlogbeat, конфигурация хранится в Graylog |

Стек: Graylog 7.2, Graylog Data Node 7.2 (OpenSearch внутри), MongoDB 7.0, Docker Compose,
Ansible (коллекции `community.routeros`, `ansible.netcommon`), Graylog Sidecar 1.5.6 (Winlogbeat 8.19).

## Структура репозитория
```
graylog-runbook/
├── README.md
├── docker/            docker-compose.yml, docker-compose.override.yml (tg-relay), .env.example
├── relay/relay.py     переходник Graylog -> Telegram (разбор событий Windows, защита от дублей)
├── ansible/           логирование MikroTik, NTP, часовой пояс, тест доставки
├── windows/           скрипт запуска для GPO (Sidecar), конфигурации Winlogbeat
├── scripts/           graylog-linux.sh (rsyslog), graylog-backup.sh (бэкап)
└── docs/              alerts.md (все алерты), restore.md (восстановление)
```
В файлах вместо реальных адресов стоит `192.0.2.10` (документационный адрес), его нужно заменить.

## Установка сервера
**Требования:** ВМ с Ubuntu 24.04, для пилота 6 vCPU, 12 ГБ ОЗУ (статическая, Dynamic Memory выключить),
диск 70 ГБ, статический IP (или резервирование в DHCP). Для Hyper-V Gen 2: шаблон Secure Boot
`Microsoft UEFI Certificate Authority`.

1. Установить Docker из официального репозитория и задать параметр OpenSearch:
   ```bash
   echo "vm.max_map_count=262144" | sudo tee /etc/sysctl.d/99-graylog.conf
   sudo sysctl --system
   ```
2. Подготовить каталог и секреты (пароль вводится скрыто):
   ```bash
   mkdir -p ~/graylog/relay && cd ~/graylog
   cp /путь/к/репозиторию/docker/* . && cp /путь/к/репозиторию/relay/relay.py relay/
   cp .env.example .env && chmod 600 .env
   sed -i "s|^GRAYLOG_PASSWORD_SECRET=.*|GRAYLOG_PASSWORD_SECRET=$(openssl rand -hex 48)|" .env
   read -s -p "Пароль admin: " P; echo
   sed -i "s|^GRAYLOG_ROOT_PASSWORD_SHA2=.*|GRAYLOG_ROOT_PASSWORD_SHA2=$(echo -n "$P" | sha256sum | cut -d' ' -f1)|" .env; unset P
   ```
   В `.env` вписать также `TELEGRAM_BOT_TOKEN` и `TELEGRAM_CHAT_ID`. В `docker-compose.yml` указать IP ВМ.
3. Запуск:
   ```bash
   docker compose config -q && docker compose up -d
   ```
4. **Первый вход (мастер Data Node):** временный пароль `admin` находится в логах (`docker compose logs graylog`).
   В мастере: создать CA, политика обновления сертификатов (автоматически, 30 дней), выдать сертификаты,
   затем «Resume startup».
5. **Хранение логов:** System → Indices → набор индексов по умолчанию. Задать срок хранения под размер диска
   (на пилоте 2-3 дня), иначе диск заполнится.
6. **Входы (System → Inputs):** Syslog UDP, Syslog TCP (порт 1514, на хосте он проброшен с 514) и Beats (5044).
   В мастере создаются потоки: `network-syslog`, `syslog-tcp`, `windows-events`. Часовой пояс у Syslog UDP:
   `Asia/Irkutsk` (RouterOS шлёт время без пояса).
7. Проверка: `logger -n IP_ВМ -P 514 -d "test"` с любой машины, сообщение видно в Search.

## Подключение источников
### MikroTik (Ansible)
```bash
ansible-galaxy collection install community.routeros ansible.netcommon
cp ansible/inventory.ini.example inventory.ini        # группа [mikrotiks]
ansible-playbook -i inventory.ini ansible/mikrotik-ntp.yml
ansible-playbook -i inventory.ini ansible/mikrotik-timezone.yml
ansible-playbook -i inventory.ini ansible/mikrotik-logging.yml --limit router_1   # сначала один роутер
ansible-playbook -i inventory.ini ansible/mikrotik-logging.yml
ansible-playbook -i inventory.ini ansible/mikrotik-test-log.yml                   # проверка доставки
```
Плейбук создаёт в `System → Logging` действие `graylog` (удалённый syslog) и правила для топиков
`account, system, critical, error, warning`. В RouterOS 7 параметр `bsd-syslog` заменён на `remote-log-format`.
Топики firewall и info намеренно не включены: слишком шумные. Изменение правил firewall при этом видно
(пишется как `system,info`). Время на роутерах должно быть точным, подробности в разделе «Проблемы и решения».

### Linux (rsyslog)
```bash
sudo ./scripts/graylog-linux.sh
```
Скрипт отправляет только события безопасности (`auth,authpriv`: входы, sudo) и ошибки ядра, отключает склейку
одинаковых сообщений rsyslog, на SELinux включает `rsyslog_use_network`, проверяет связь и шлёт тестовое
сообщение. Запускать можно вручную или раздавать через Ansible-модуль `script`.

### Windows (Sidecar + Winlogbeat)
1. В Graylog создать токен: System → Sidecars → «Create or reuse a token for the graylog-sidecar user».
2. Конфигурации Winlogbeat (System → Sidecars → Configuration) лежат в `windows/`:
   `winlogbeat-default.yml` для рядовых серверов (метка `default`, назначается автоматически) и
   `winlogbeat-dc.yml` для контроллеров (метка `dc`). Для контроллера в `sidecar.yml` задаётся `tags: [ dc ]`.
   `winlogbeat-srv.yml`  для обычных серверов (метка `srv`, собирает только нужное без лишнего шума).
   
3. Установка на серверы через GPO: скрипт `windows/install_graylog_sidecar.bat` добавляется в
   Конфигурация компьютера → Сценарии → Запуск. Установщик кладётся на сетевую папку с правом чтения для
   `Компьютеры домена`, в политике включить «Всегда ждать сеть при запуске». Политику привязывать только к
   OU с рядовыми серверами, без контроллеров. Первую установку проверить на одном сервере.

## Аудит Windows и Active Directory (GPO)
Graylog собирает только то, что Windows записала в журнал, поэтому аудит нужно включить на источниках.
На рядовых серверах достаточно стандартных политик (входы, управление учётками и группами).
Для контроллеров отдельная GPO на OU Domain Controllers (фильтр безопасности: нужные контроллеры):

- Конфигурация расширенной политики аудита → Вход учётной записи: «Проверка учётных данных» и
  «Служба проверки подлинности Kerberos»: только **Отказ**.
- Доступ к службе каталогов: «Изменение службы каталогов»: **Успех**.
- Явно задать подкатегории управления учётными записями и группами, входа в систему и изменения политики аудита
  (см. «Проблемы и решения»).
- Журнал событий: размер журнала Security 512 МБ.

События, которые собираются на контроллерах: 4625, 4771, 4776 (неудачные входы), 4720-4726 (учётки),
4727-4735 и 4754-4758 (группы), 4719 (смена аудита), 4740 (блокировка), 5136 (изменения объектов), 1102 (очистка журнала).

## Алерты и уведомления в Telegram
Список алертов, запросы и пороги: [docs/alerts.md](docs/alerts.md).

**Почему нужен переходник.** Стандартное HTTP-уведомление Graylog отправляет фиксированный JSON, а Telegram ждёт
свой формат (`chat_id`, `text`). Контейнер `tg-relay` (`relay/relay.py`) принимает запрос Graylog и:
- разбирает тексты событий Windows (блоки «Субъект», «Член», «Группа») и показывает кто, кого и в какую группу;
- сводит MikroTik-сообщения к одной строке с учёткой, адресом и командой;
- отправляет в Telegram с повторными попытками (до 6) и защитой от дублей на 3 минуты;
- переводит время в часовой пояс Иркутска (UTC+8, правится в начале файла).

Бот создаётся через @BotFather, его токен и `chat_id` группы задаются в `.env`.

## Бэкап и восстановление
```bash
./scripts/graylog-backup.sh      # без sudo, от пользователя из группы docker
```
Скрипт сохраняет конфиги compose, дамп MongoDB (все настройки) и тома Docker, удаляет копии старше 30 дней.
Запуск по расписанию (`crontab -e`): `0 23 * * 6 /bin/bash /home/greylog/graylog/graylog-backup.sh >> /home/greylog/backup-graylog.log 2>&1`.
Параметр `WITH_LOGS="no"` исключает сами логи (без остановки Graylog). Восстановление: [docs/restore.md](docs/restore.md).

## Проблемы и решения
| Симптом | Причина | Решение |
|---|---|---|
| Алерты от роутеров не приходят, сообщения в Search есть | Часы или часовой пояс роутера отличаются: окно алерта идёт по времени сообщения | `mikrotik-ntp.yml`, `mikrotik-timezone.yml` |
| Алерт ни разу не сработал (`Last Matched: Never`) | Выбран не тот поток или ошибка в запросе (`ADN` вместо `AND`, несовместимые условия `source:A AND source:B`) | Проверить поток и запрос через Replay search |
| Уведомление приходит 5 раз подряд | Окно поиска 5 минут при запуске раз в минуту без паузы | Окно 2 минуты + защита от дублей в `relay.py` (при окне, равном интервалу, дублей нет, но события на стыке могут теряться) |
| `Unknown` у Sidecar после удаления токена | Токен прописан в `sidecar.yml` на каждой машине | Подставить новый `server_api_token` и перезапустить службу; старый токен удалять после замены |
| Скрипт GPO не отработал после применения политики | Сценарии запуска берутся из списка предыдущей загрузки | `gpupdate /force` и перезагрузка |
| Sidecar установлен, но не виден, в логе `lookup ...: no such host` | Обрезан `-SERVERURL` в скрипте установки | Исправить адрес в `sidecar.yml` и скрипте |
| После включения аудита на контроллере пропали события учёток и групп | Переопределение подкатегориями отключило категории из `Default Domain Controllers Policy` | Явно задать подкатегории (учётные записи, группы, вход, смена политики аудита) в своей GPO |
| На контроллере `auditpol` показывает старые значения, хотя GPO применена | В объекте GPO не зарегистрировано расширение аудита (`gPCMachineExtensionNames`) | Сделать `Backup-GPO`, затем дописать пару `[{F3CCC681-B74C-4060-9F26-CD84525DCA2A}{0F3F3735-573D-9804-99E4-AB2A69BA5FD4}]` в атрибут |
| `message repeated 5 times` вместо отдельных неудачных входов | rsyslog склеивает повторы | `$RepeatedMsgReduction off` (делает `graylog-linux.sh`) |
| Много строк от мониторинга (`sudo` Zabbix каждую секунду) | Попадают события `auth,authpriv` | Фильтр в rsyslog (пример ниже) |
| В логе relay `nonnumeric port` | Испорчен адрес API: в нём токен вклеился в имя хоста | Должно быть `https://api.telegram.org/bot<TOKEN>/sendMessage` |
| `required file not found` при запуске `.sh` | Windows-переводы строк (CRLF) | `sed -i 's/\r$//' файл.sh` |

Пример фильтра шума в `/etc/rsyslog.d/90-graylog.conf`:
```
if (($syslogfacility-text == 'auth' or $syslogfacility-text == 'authpriv') and not ($msg contains 'pam_unix(sudo:session)' or $msg contains 'zabbix : PWD')) then {
    action(type="omfwd" target="192.0.2.10" port="514" protocol="tcp" template="RSYSLOG_SyslogProtocol23Format")
}
```

## Безопасность и ограничения
- Токены, `.env` и архивы бэкапа не коммитить (в репозитории есть `.gitignore`). В GPO-скрипте токен лежит открытым
  текстом: ограничить чтение папки, при утечке создать новый токен и заменить его на машинах до удаления старого.
- Приём логов в пилоте идёт без шифрования (syslog и Beats по открытым портам), веб-интерфейс по HTTP.
  Для боевой установки нужен reverse proxy с TLS и шифрование передачи.
- Сами логи чувствительны (имена, адреса, команды): доступ к Graylog ограничить.
- Graylog Open не содержит готовых правил детектирования (Sigma), а по таблице редакций вендора ряд функций
  (SSO, аудит действий пользователей Graylog, снапшоты) доступен только в платных версиях: правила пишутся вручную.

## Статус и планы
**Работает:** приём логов с MikroTik (настройка Ansible), Windows-серверов и контроллеров через Sidecar,
тестовых Linux-хостов; алерты и уведомления в Telegram; бэкап по расписанию.

**В работе и планах:** поэтапная установка Sidecar на остальные серверы и скрипта на остальные Linux-хосты;
проверка восстановления на отдельной ВМ; алерт на блокировку учётных записей (4740); перенос в ЦОД с
DNS-именем вместо IP, TLS и расширением диска.
