create table if not exists mobit_ops.usage_daily (
  report_day date primary key,
  edge_calls bigint not null check (edge_calls >= 0)
);

create or replace function public.mobit_usage_report(p_day date, p_calls bigint, p_preview boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  database_bytes bigint;
begin
  select sum(pg_database_size(datname)) into database_bytes from pg_database;
  if not p_preview then
    delete from mobit_ops.usage_daily where report_day < p_day - 29;
    if p_calls is not null then
      insert into mobit_ops.usage_daily values (p_day, p_calls)
        on conflict (report_day) do update set edge_calls=excluded.edge_calls;
    end if;
  end if;
  return (select jsonb_build_object('database_bytes',database_bytes,'days',count(*),'calls',coalesce(sum(edge_calls),0))
    from mobit_ops.usage_daily where report_day between p_day - 29 and p_day);
end $$;
revoke all on function public.mobit_usage_report(date,bigint,boolean) from public,anon,authenticated;
grant execute on function public.mobit_usage_report(date,bigint,boolean) to service_role;

create or replace function public.mobit_cleanup_report(p_end timestamptz)
returns jsonb language sql stable security definer set search_path='' as $report$
  with scheduled as (
    select ((p_end at time zone 'Asia/Seoul')::date + time '04:00') at time zone 'Asia/Seoul' as slot
  ), jobs(kind, name) as (values
    ('holdings','mobit-cleanup-closed-holdings'), ('history','mobit-cleanup-cron-history')
  )
  select jsonb_object_agg(jobs.kind, jsonb_build_object(
    'status', case when run.end_time > p_end then 'running'
      when run.status is not null then run.status when j.jobid is null then 'unconfigured'
      when not j.active then 'paused' when p_end < slot then 'scheduled' else 'missing' end,
    'deleted', case when run.status='succeeded' and run.end_time <= p_end then
      case when jobs.kind='history' then substring(run.return_message from '^DELETE ([0-9]+)$')::bigint
        else (select h.deleted_count from mobit_ops.holding_cleanup_run h
          where h.backend_pid=run.job_pid and h.recorded_at between run.start_time and run.end_time
          order by h.recorded_at desc limit 1) end
      end))
  from jobs cross join scheduled
  left join cron.job j on j.jobname=jobs.name and j.username=current_user
  left join lateral (
    select d.status,d.return_message,d.job_pid,d.start_time,d.end_time from cron.job_run_details d
    where d.jobid=j.jobid and d.username=j.username and coalesce(d.start_time,d.end_time) between slot and p_end
    order by coalesce(d.start_time,d.end_time),d.runid limit 1
  ) run on true;
$report$;
revoke all on function public.mobit_cleanup_report(timestamptz) from public,anon,authenticated;
grant execute on function public.mobit_cleanup_report(timestamptz) to service_role;
notify pgrst,'reload schema';

create or replace function mobit_ops.enqueue_usage_report(endpoint text) returns bigint
language sql set search_path='' as $$
  select net.http_post(url:=endpoint,headers:=jsonb_build_object('Authorization','Bearer '||decrypted_secret,
    'Content-Type','application/json'),body:='{"mode":"usage"}'::jsonb,timeout_milliseconds:=60000)
  from vault.decrypted_secrets where name='mobit_community_cron_token';
$$;
revoke all on function mobit_ops.enqueue_usage_report(text) from public,anon,authenticated;
