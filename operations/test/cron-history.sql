-- 빈 PostgreSQL에서 psql -v ON_ERROR_STOP=1 -f operations/test/cron-history.sql
begin;
create schema cron;
create table cron.job(jobid bigserial primary key, jobname text, username text default current_user,
  schedule text, command text, active boolean default true, unique(jobname, username));
create table cron.job_run_details(runid int primary key, jobid bigint, username text, end_time timestamptz);
create function cron.schedule(text,text,text) returns bigint language sql as $$
  insert into cron.job(jobname,schedule,command) values($1,$2,$3) returning jobid
$$;
create function cron.alter_job(jobid bigint, schedule text, command text) returns void language sql as $$
  update cron.job j set schedule=$2,command=$3 where j.jobid=$1
$$;
set local cron.timezone = 'GMT';
\ir ../cron-history.sql
do $$begin
  if (select schedule from cron.job where active) is distinct from '0 19 * * *' then raise exception 'UTC schedule'; end if;
end$$;
update cron.job set active=false;
set local cron.timezone = 'Asia/Seoul';
\ir ../cron-history.sql
do $qa$
declare
  task cron.job;
  holding_job bigint;
  other_job bigint;
  old timestamptz := now()-interval '8 days';
begin
  select * into strict task from cron.job;
  if task.active or task.schedule <> '0 4 * * *' then raise exception 'redeploy or KST schedule'; end if;
  holding_job := cron.schedule('mobit-holding-alerts','* * * * *','select 1');
  other_job := cron.schedule('unrelated','* * * * *','select 1');
  insert into cron.job_run_details values (1,holding_job,current_user,old),(2,task.jobid,current_user,old),
    (3,holding_job,current_user,now()-interval '7 days'),(4,holding_job,current_user,null),
    (5,other_job,current_user,old),(6,holding_job,'another_owner',old),(7,holding_job,current_user,now());
  execute task.command;
  execute task.command;
  if (select array_agg(runid order by runid) from cron.job_run_details) is distinct from array[3,4,5,6,7]
    then raise exception 'cleanup scope'; end if;
end $qa$;
set local cron.timezone = 'UTC';
\ir ../holding-cleanup-schedule.sql
do $$begin
  if not exists(select from cron.job where jobname='mobit-cleanup-closed-holdings' and active
      and schedule='0 19 * * *' and command='select mobit_ops.cleanup_closed_holdings()') then raise exception 'cleanup UTC'; end if;
end$$;
update cron.job set active=false where jobname='mobit-cleanup-closed-holdings';
set local cron.timezone = 'Asia/Seoul';
\ir ../holding-cleanup-schedule.sql
do $$begin
  if not exists(select from cron.job where jobname='mobit-cleanup-closed-holdings' and not active
      and schedule='0 4 * * *') then raise exception 'cleanup KST redeploy'; end if;
end$$;
-- 운영 일보는 해당 날짜의 두 예약 실행만 조회하고 삭제 수가 없는 과거 실행도 구분한다.
create schema mobit_ops;
create role anon;
create role authenticated;
create role service_role;
create schema vault;
create table vault.decrypted_secrets(name text,decrypted_secret text);
create schema net;
create function net.http_post(url text, headers jsonb, body jsonb, timeout_milliseconds integer)
returns bigint language sql as $$select 1::bigint$$;
alter table cron.job_run_details add column start_time timestamptz, add column job_pid integer,
  add column status text, add column return_message text;
\ir ../holding-cleanup.sql
\ir ../usage-report.sql
do $report$
declare
  slot timestamptz := '2026-12-04 04:00+09';
  cutoff timestamptz := '2026-12-04 18:30+09';
  result jsonb;
begin
  if has_function_privilege('authenticated','public.mobit_cleanup_report(timestamptz)','execute')
    then raise exception 'cleanup report exposed'; end if;
  update cron.job set active=true where jobname like 'mobit-cleanup-%';
  insert into cron.job_run_details(runid,jobid,username,start_time,end_time,job_pid,status,return_message)
    select 10,jobid,current_user,slot,slot+interval '2 seconds',42,'succeeded','1 row'
      from cron.job where jobname='mobit-cleanup-closed-holdings'
    union all select 11,jobid,current_user,slot,slot+interval '1 second',43,'succeeded','DELETE 1350'
      from cron.job where jobname='mobit-cleanup-cron-history';
  insert into mobit_ops.holding_cleanup_run values(slot-interval '1 day',42,8),(slot,41,5);
  result := public.mobit_cleanup_report(cutoff);
  if result is distinct from '{"holdings":{"status":"succeeded","deleted":null},"history":{"status":"succeeded","deleted":1350}}'::jsonb
    then raise exception 'legacy result or wrong count %', result; end if;
  insert into mobit_ops.holding_cleanup_run values(slot+interval '1 second',42,7);
  if public.mobit_cleanup_report(cutoff)#>>'{holdings,deleted}' is distinct from '7'
    then raise exception 'matching holding count'; end if;
  update cron.job_run_details set return_message='DELETE 0' where runid=11;
  update mobit_ops.holding_cleanup_run set deleted_count=0 where backend_pid=42;
  result := public.mobit_cleanup_report(cutoff);
  if result#>>'{history,deleted}' is distinct from '0' or result#>>'{holdings,deleted}' is distinct from '0'
    then raise exception 'valid zero'; end if;
  if public.mobit_cleanup_report(slot-interval '1 second')#>>'{history,status}' is distinct from 'scheduled'
    or public.mobit_cleanup_report(slot)#>>'{holdings,status}' is distinct from 'running'
    or public.mobit_cleanup_report(cutoff+interval '1 day')#>>'{history,status}' is distinct from 'missing'
    then raise exception 'KST report boundaries'; end if;
  update cron.job_run_details set status='failed',start_time=null where runid=10;
  update cron.job set active=false where jobname='mobit-cleanup-cron-history';
  result := public.mobit_cleanup_report(cutoff);
  if result->'holdings' is distinct from '{"status":"failed","deleted":null}'::jsonb
    or result#>>'{history,status}' is distinct from 'succeeded'
    or public.mobit_cleanup_report(cutoff+interval '1 day')#>>'{history,status}' is distinct from 'paused'
    then raise exception 'failure or pause'; end if;
end $report$;
rollback;
