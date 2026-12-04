"""읽기 전용 대시보드 RPC와 매일 18:30 KST 관측값 보관 작업을 설치한다."""
from pathlib import Path
from supabase_deploy import SupabaseProject

BASE = Path(__file__).resolve().parent
FOLDER = BASE / "dashboard"

if __name__ == "__main__":
    project = SupabaseProject("bxuirfkxptypevhfnqrx")
    setup = (FOLDER / "install.sql").read_text().replace("__OVERVIEW_SQL__", (FOLDER / "overview.sql").read_text())
    # Management API는 파라미터화된 한 문장만 허용하므로 설치를 한 트랜잭션에 묶는다.
    job = """
    select coalesce(nullif(current_setting('cron.timezone',true),''),'GMT') into zone;
    if zone='Asia/Seoul' then schedule_at := '30 18 * * *';
    elsif zone in ('UTC','GMT','Etc/UTC','Etc/GMT') then schedule_at := '30 9 * * *';
    else raise exception '지원하지 않는 Cron 시간대 %',zone; end if;
    select jobid into job_id from cron.job where jobname=job_name and username=current_user;
    if found then perform cron.alter_job(job_id, schedule := schedule_at, command := task);
    else perform cron.schedule(job_name,schedule_at,task); end if;
    """
    try:
        project.sql("""do $setup$ declare
          zone text; schedule_at text; job_id bigint;
          job_name constant text := 'mobit-dashboard-daily';
          task constant text := 'select mobit_ops.save_dashboard_day()';
          begin perform pg_advisory_xact_lock(hashtextextended(job_name,0));
          """ + setup + job + "\nend $setup$;")
        project.sql((BASE / "cron-history.sql").read_text())
        result = project.sql("select active from cron.job where jobname='mobit-dashboard-daily' and username=current_user")
        print("대시보드 조회 준비 완료 · 매일 18:30 KST 관측 " + ("활성" if result[0]["active"] else "중지"))
    except (OSError, ValueError, RuntimeError) as error:
        raise SystemExit(str(error)) from None
