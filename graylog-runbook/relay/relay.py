import json, os, re, time, threading, urllib.request
from datetime import datetime, timezone, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TOKEN = os.environ.get("TELEGRAM_BOT_TOKEN", "")
CHAT = os.environ.get("TELEGRAM_CHAT_ID", "")
IRK = timezone(timedelta(hours=8))

def local(ts):
    try:
        dt = datetime.fromisoformat(str(ts).replace("Z", "+00:00"))
        return dt.astimezone(IRK).strftime("%d.%m.%Y %H:%M:%S")
    except Exception:
        return str(ts)

def send_bg(text):
    def run():
        data = json.dumps({"chat_id": CHAT, "text": text[:4000]}).encode()
        for i in range(6):
            try:
                req = urllib.request.Request(
                    f"https://api.telegram.org/bot{TOKEN}/sendMessage",
                    data=data, headers={"Content-Type": "application/json"})
                urllib.request.urlopen(req, timeout=10).read()
                return
            except Exception as e:
                print("ОШИБКА отправки (попытка %d): %s" % (i + 1, e), flush=True)
                time.sleep(5)
    threading.Thread(target=run, daemon=True).start()

def blocks(text):
    res, cur = {}, None
    for line in text.splitlines():
        s = line.strip()
        if not s:
            continue
        if s.endswith(":") and not line[:1].isspace():
            cur = s[:-1].strip()
            res.setdefault(cur, {})
        elif cur is not None and ":" in s:
            k, v = s.split(":", 1)
            res[cur].setdefault(k.strip(), v.strip())
    return res

def cn(x):
    mm = re.match(r"CN=([^,]+)", x or "")
    return mm.group(1) if mm else (x or "-")

def find_block(blk, word):
    for k, v in blk.items():
        if word in k.lower():
            return v
    return {}

def fmt(d):
    ev = d.get("event", {})
    lines = ["⚠ Graylog: " + str(d.get("event_definition_title", "")),
             "Время (Иркутск): " + local(ev.get("timestamp", ""))]
    for b in d.get("backlog", [])[:3]:
        if not isinstance(b, dict):
            lines.append("• " + str(b))
            continue
        host = str(b.get("source", "-"))
        m = b.get("message", "")
        if isinstance(m, dict):
            m = m.get("message") or json.dumps(m, ensure_ascii=False)
        m = str(m).strip()
        first = m.splitlines()[0].strip() if m else ""
        low = first.lower()
        blk = blocks(m)
        who = blk.get("Субъект", {}).get("Имя учетной записи", "")
        flds = b.get("fields", {}) if isinstance(b.get("fields"), dict) else {}

        member_blk = blk.get("Член") or blk.get("Участник")
        group_blk = next((v for k, v in blk.items() if "Имя группы" in v), None)
        if member_blk and group_blk:
            if "добавлен" in low:
                action = "➕ Добавлен в группу"
            elif "удален" in low or "удалён" in low:
                action = "➖ Удалён из группы"
            else:
                action = first
            member = cn(member_blk.get("Имя учетной записи", ""))
            lines += ["🖥️ Хост: " + host, action,
                      "👤 Кто: " + (who or "-"),
                      "🎯 Кого: " + member,
                      "👥 Группа: " + group_blk.get("Имя группы", "-")]
        elif group_blk and "групп" in low:
            if "создана" in low:
                action = "🆕 Создана группа"
            elif "удалена" in low:
                action = "🗑️ Удалена группа"
            else:
                action = first
            lines += ["🖥️ Хост: " + host, action,
                      "👤 Кто: " + (who or "-"),
                      "👥 Группа: " + group_blk.get("Имя группы", "-")]
        elif "журнал аудита был очищен" in low:
            lines += ["🖥️ Хост: " + host, "🧹 Журнал аудита очищен",
                      "👤 Кто: " + (who or "-")]
        elif "заблокирована" in low:
            locked = find_block(blk, "заблокирована").get("Имя учетной записи", "-")
            caller = find_block(blk, "дополнительные").get("Имя вызывающего компьютера", "")
            lines += ["🖥️ Хост: " + host, "🔒 Учётка заблокирована",
                      "🎯 Кого: " + locked]
            if caller:
                lines.append("💻 С компьютера: " + caller)
        elif flds.get("creator") and flds.get("target"):
            lines += ["🖥️ Хост: " + host,
                      "👤 Кто: " + str(flds["creator"]),
                      "🎯 Кого: " + str(flds["target"])]
        elif "Создана учетная запись" in m or "Удалена учетная запись" in m:
            names = re.findall(r"Имя учетной записи:\s*([^\r\n]+)", m)
            lines.append("🖥️ Хост: " + host)
            if len(names) >= 2:
                lines.append("👤 Кто: " + names[0].strip())
                lines.append("🎯 Кого: " + names[1].strip())
            else:
                lines.append("• " + first[:200])
        elif "не удалось выполнить вход" in low or "сбой предварительной проверки" in low:
            target = find_block(blk, "не удалось выполнить вход").get("Имя учетной записи", "-")
            if target == "-":
                target = find_block(blk, "учетной записи").get("Имя учетной записи", "-")
            net = find_block(blk, "сети")
            ip = net.get("Сетевой адрес источника") or net.get("Адрес клиента") or "-"
            if ip.lower().startswith("::ffff:"):
                ip = ip[7:]
            ws = net.get("Имя рабочей станции", "")
            lines += ["🖥️ Хост: " + host,
                      "🚫 Неудачный вход",
                      "👤 Пользователь: " + target]
            if ip and ip not in ("-", "127.0.0.1", "::1"):
                lines.append("🌐 IP: " + ip + (f" ({ws})" if ws and ws != "-" else ""))
        else:
            if "\n" in m:
                lines.append("🖥️ Хост: " + host)
                lines.append("• " + first[:200])
            else:
                lines.append("• " + m[:400])
    return "\n".join(lines)



_seen = {}
_lock = threading.Lock()
TTL = 180

def item_key(b):
    if isinstance(b, dict):
        return str(b.get("id") or (b.get("source"), b.get("timestamp"), str(b.get("message"))[:300]))
    return str(b)

def is_new(key):
    now = time.time()
    with _lock:
        for k in [k for k, t in _seen.items() if now - t > TTL]:
            del _seen[k]
        if key in _seen:
            return False
        _seen[key] = now
        return True

class H(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b"ok")
    def do_POST(self):
        try:
            n = int(self.headers.get("Content-Length", 0))
            d = json.loads(self.rfile.read(n) or b"{}")
            items = d.get("backlog") or []
            if not items:
                ek = str(d.get("event", {}).get("id", ""))
                if not ek or is_new("ev:" + ek):
                    send_bg(fmt(d))
            else:
                for b in items:
                    if is_new(item_key(b)):
                        single = dict(d)
                        single["backlog"] = [b]
                        send_bg(fmt(single))
            self.send_response(200)
        except Exception as e:
            print("ERROR:", e, flush=True)
            self.send_response(500)
        self.end_headers()

if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 8080), H).serve_forever()
