# Алерты Graylog

Все алерты отправляют уведомление в Telegram через `tg-relay` (HTTP Notification на `http://tg-relay:8080/`).
Для алертов без паузы (Grace Period 0) окно поиска сделано **2 минуты при запуске раз в минуту**, чтобы события
не терялись на стыке окон, а повторы убирает `relay.py` (запоминает отправленные события на 3 минуты).

## Сетевое оборудование (MikroTik)
| Алерт | Запрос (поток `network-syslog`) | Условие | Пауза |
|---|---|---|---|
| Неудачный вход | `"login failure"` | Filter | 0 |
| Изменения в firewall | `("rule changed" OR "rule added" OR "rule removed") AND NOT "log rule"` | Filter | 0 |
| Изменены правила логирования | `"log rule"` | Filter | 0 |

Последний алерт показывает попытку отключить отправку логов (так заметают следы).

## Linux
| Алерт | Запрос (поток с syslog Linux) | Условие | Пауза |
|---|---|---|---|
| Перебор SSH-паролей | `"Failed password"` | Aggregation: `count() >= 5`, группировка по `source` | 10 мин |

## Windows и Active Directory (поток `windows-events`)
| Алерт | Запрос | Условие | Пауза |
|---|---|---|---|
| Перебор паролей, рядовые серверы | `winlogbeat_winlog_event_id:4625 AND NOT source:<DC1> AND NOT source:<DC2>` | `count() >= 5`, группировка по `winlogbeat_winlog_event_data_TargetUserName` | 10 мин |
| Перебор паролей, контроллеры | `(source:<DC1> OR source:<DC2>) AND (winlogbeat_event_code:4625 OR winlogbeat_event_code:4771)` | то же | 10 мин |
| AD: создана учётная запись | `winlogbeat_winlog_event_id:4720` | Filter | 0 |
| AD: удалена учётная запись | `winlogbeat_winlog_event_id:4726` | Filter | 0 |
| AD: изменения групп | `winlogbeat_winlog_event_id:(4727 OR 4728 OR 4729 OR 4730 OR 4731 OR 4732 OR 4733 OR 4734 OR 4754 OR 4756 OR 4757 OR 4758)` | Filter | 0 |
| AD: очищен журнал | `winlogbeat_winlog_event_id:1102` | Filter | 0 |

Имена контроллеров (`<DC1>`, `<DC2>`) в запросах пишутся с экранированием дефисов: `source:dc\-01`.
Запланировано: блокировка учётной записи (4740), `sudo` на Linux.

## Как выглядит уведомление
```
⚠ Graylog: AD: изменения групп
Время (Иркутск): 01.12.2026 08:23:45
🖥️ Хост: DC-02
➖ Удалён из группы
👤 Кто: admin_user
🎯 Кого: Ivan Ivanov
👥 Группа: TestGroup
```
Разбор текста событий Windows (блоки «Субъект», «Член», «Группа») выполняет `relay/relay.py`.
