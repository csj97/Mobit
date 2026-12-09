"""모의비트 운영 지표를 읽고 날짜별 관측값을 보관하는 로컬 전용 서버."""
import argparse
import json
import os
import sqlite3
import threading
from datetime import date, datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

BASE = Path(__file__).resolve().parent
PROJECT = "bxuirfkxptypevhfnqrx"
GA_PROPERTY = "495693742"
KST = timezone(timedelta(hours=9))
INTERVAL = 300
READ_SQL = (BASE / "overview.sql").read_text()


def remote(url, token, payload, extra_headers=None):
    req = Request(url, data=json.dumps(payload).encode(), headers={
        "Authorization": "Bearer " + token, "Content-Type": "application/json", **(extra_headers or {})})
    with urlopen(req, timeout=30) as response:
        return json.load(response)


def database_query(token, sql):
    rows = remote(f"https://api.supabase.com/v1/projects/{PROJECT}/database/query/read-only",
                  token, {"query": sql})
    return rows[0]["dashboard"]


def read_supabase(token, local_only=False):
    installed = database_query(token, "select to_regprocedure('public.mobit_dashboard()') is not null as dashboard")
    if not installed:
        if not local_only:
            raise DashboardNotInstalled()
        # 기존 배포 토큰은 지정된 집계 SELECT에만 사용하고 외부 입력을 SQL로 받지 않는다.
        url = f"https://api.supabase.com/v1/projects/{PROJECT}/database/query"
        snapshot = remote(url, token, {"query": READ_SQL})[0]["dashboard"]
        if snapshot["hasCleanup"]:
            snapshot["cleanup"] = remote(url, token, {"query": "select public.mobit_cleanup_report(now()) as dashboard"})[0]["dashboard"]
        return snapshot
    return database_query(token, "select public.mobit_dashboard() as dashboard")


class DashboardNotInstalled(Exception):
    pass


def read_analytics():
    # Google 인증 라이브러리는 GA4를 연결할 때만 필요하다.
    import google.auth
    from google.auth.transport.requests import Request as AuthRequest
    creds, _ = google.auth.default(scopes=["https://www.googleapis.com/auth/analytics.readonly"])
    creds.refresh(AuthRequest())
    def matches(field, value):
        return {"filter": {"fieldName": field, "stringFilter": {"matchType": "EXACT", "value": value}}}
    report = remote(f"https://analyticsdata.googleapis.com/v1beta/properties/{GA_PROPERTY}:runReport",
                    creds.token, {
        "dateRanges": [{"startDate": "29daysAgo", "endDate": "today"}], "dimensions": [{"name": "date"}],
        "metrics": [{"name": "totalUsers"}, {"name": "eventCount"}],
        "dimensionFilter": {"andGroup": {"expressions": [
            matches("eventName", "push_open"), matches("customEvent:campaign_id", "holding_return")]}}
    }, {"x-goog-user-project": creds.quota_project_id} if creds.quota_project_id else {})
    days = {}
    for row in report.get("rows", []):
        day = datetime.strptime(row["dimensionValues"][0]["value"], "%Y%m%d").date().isoformat()
        users, events = (int(field["value"]) for field in row["metricValues"])
        days[day] = {"users": users, "opens": events}
    return {"days": days, "at": datetime.now(KST).isoformat(), "zone": report.get("metadata", {}).get("timeZone"),
            "threshold": report.get("metadata", {}).get("subjectToThresholding", False)}


class Monitor:
    def __init__(self, folder, token=None, analytics=False, local_only=False):
        folder.mkdir(parents=True, exist_ok=True)
        self.path = folder / "metrics.sqlite3"
        with self.connect() as db:
            db.execute("create table if not exists daily(day text primary key, snapshot text not null)")
            db.execute("create table if not exists analytics(id integer primary key, report text not null)")
        self.token = token
        self.analytics = analytics
        self.local_only = local_only
        self.lock = threading.Lock()
        self.refresh_lock = threading.Lock()
        self.errors = {}
        self.last_ga = None

    def connect(self):
        return sqlite3.connect(self.path, timeout=10)

    def save(self, data):
        current = dict(data)
        archive = current.pop("archive", [])
        today = date.fromisoformat(current["day"])
        with self.connect() as db:
            for item in [*archive, current]:
                db.execute("""insert into daily values (?,?) on conflict(day) do update set snapshot=excluded.snapshot
                    where julianday(json_extract(excluded.snapshot,'$.at')) >= julianday(json_extract(daily.snapshot,'$.at'))""",
                    (item["day"], json.dumps(item)))
            db.execute("delete from daily where day < ?", ((today-timedelta(days=89)).isoformat(),))

    def refresh(self, new_token=None):
        with self.refresh_lock:
            token = new_token or self.token
            if token:
                try:
                    data = read_supabase(token, self.local_only)
                    self.save(data)
                    with self.lock:
                        self.token = token
                        self.errors.pop("db", None)
                except DashboardNotInstalled:
                    with self.lock:
                        self.errors["db"] = "운영 DB에 대시보드가 설치되지 않았습니다. 연결 안내의 최초 설정을 실행하세요."
                    if new_token:
                        return False
                except (HTTPError, URLError, TimeoutError, ValueError, KeyError, IndexError, OSError) as exc:
                    message = f"Supabase 조회 실패 · HTTP {exc.code}" if isinstance(exc, HTTPError) else "Supabase 연결 또는 응답을 확인하세요."
                    with self.lock:
                        self.errors["db"] = message
                    if new_token:
                        return False
            if self.analytics and (self.last_ga is None or datetime.now(KST)-self.last_ga >= timedelta(minutes=30)):
                try:
                    report = read_analytics()
                    with self.connect() as db:
                        db.execute("insert or replace into analytics values (1,?)", (json.dumps(report),))
                    self.last_ga = datetime.now(KST)
                    with self.lock:
                        self.errors.pop("ga", None)
                except Exception as exc:
                    # 인증 예외 원문에는 토큰, Google 응답 또는 파일 경로가 들어갈 수 있다.
                    with self.lock:
                        self.errors["ga"] = ("GA4 조회 실패 · " + (f"HTTP {exc.code}" if isinstance(exc, HTTPError)
                            else type(exc).__name__) + " · 인증, Data API, campaign_id 맞춤 측정기준을 확인하세요.")
            return True

    def state(self):
        with self.connect() as db:
            snapshots = [json.loads(row[0]) for row in db.execute("select snapshot from daily order by day")]
            ga = db.execute("select report from analytics where id=1").fetchone()
        history = []
        edge = {}
        for snap in snapshots:
            edge.update(snap.get("edge", {}))
            history.append({k: snap.get(k) for k in ("day","at","tracking","holdings","dbBytes","push","cleanup")})
        with self.lock:
            return {"current": snapshots[-1] if snapshots else None, "history": history, "edge": edge,
                    "ga": json.loads(ga[0]) if ga else None, "connected": bool(self.token),
                    "localOnly": self.local_only, "gaConfigured": self.analytics, "errors": dict(self.errors)}


class Handler(BaseHTTPRequestHandler):
    def reply(self, status, content, mime="application/json"):
        data = content if isinstance(content, bytes) else json.dumps(content, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", mime + "; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Security-Policy", "default-src 'self'; script-src 'self'; style-src 'self'; connect-src 'self'; frame-ancestors 'none'; form-action 'self'")
        self.end_headers()
        self.wfile.write(data)

    def local(self):
        hosts = {f"{host}:{self.server.server_port}" for host in ("127.0.0.1", "localhost")}
        return self.headers.get("Host") in hosts

    def do_GET(self):
        if not self.local():
            return self.reply(403, {})
        if self.path == "/icon.png":
            return self.reply(200, (BASE.parents[1] / "design/icon/MobitAppIcon-1024.png").read_bytes(), "image/png")
        if self.path == "/snapshot.sql":
            return self.reply(200, READ_SQL.encode(), "text/plain")
        if self.path == "/api/state":
            return self.reply(200, self.server.monitor.state())
        files = {"/": ("index.html","text/html"), "/dashboard.css": ("dashboard.css","text/css"),
                 "/dashboard.js": ("dashboard.js","text/javascript")}
        if self.path not in files:
            return self.reply(404, {})
        filename, mime = files[self.path]
        self.reply(200, (BASE / filename).read_bytes(), mime)

    def do_POST(self):
        if not self.local() or self.headers.get("Origin") != "http://" + self.headers["Host"]:
            return self.reply(403, {})
        if self.path not in ("/api/connect", "/api/refresh"):
            return self.reply(404, {})
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if not 0 <= size <= 4096 or self.headers.get_content_type() != "application/json":
                return self.reply(400, {})
            body = json.loads(self.rfile.read(size))
            token = body.get("token") if self.path == "/api/connect" else None
            if self.path == "/api/connect" and (not isinstance(token,str) or not token.strip()):
                return self.reply(400, {})
        except (ValueError, AttributeError):
            return self.reply(400, {})
        ok = self.server.monitor.refresh(token.strip() if token else None)
        self.reply(200 if ok else 400, self.server.monitor.state())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8789)
    parser.add_argument("--data-dir", type=Path, default=Path.home() / "Library/Application Support/Mobit Operations")
    parser.add_argument("--ga", action="store_true", help="Google 기본 인증으로 GA4 열람 추이 수집")
    parser.add_argument("--local-only", action="store_true", help="서버 설치 없이 기존 배포 토큰으로 지정된 집계 SELECT 실행")
    args = parser.parse_args()
    monitor = Monitor(args.data_dir, os.getenv("SUPABASE_ACCESS_TOKEN"), args.ga or bool(os.getenv("GOOGLE_APPLICATION_CREDENTIALS")), args.local_only)
    server = ThreadingHTTPServer(("127.0.0.1",args.port), Handler)
    server.monitor = monitor
    stop = threading.Event()
    def collect():
        while not stop.is_set():
            monitor.refresh()
            stop.wait(INTERVAL)
    threading.Thread(target=collect, daemon=True).start()
    print(f"모의비트 운영 대시보드  http://127.0.0.1:{server.server_port}  ·  종료 Ctrl+C", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        stop.set()
        server.server_close()


if __name__ == "__main__":
    main()
