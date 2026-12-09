-- 개인 식별자와 메시지 본문은 반환하지 않고 운영 현황만 집계한다.
with devices as (
  select d.owner, d.token is not null as registered, t.owner is not null as test
  from mobit_ops.push_device d left join mobit_ops.holding_push_test_installation t using(owner)
  where not d.retired
), tracking as (
  select d.test, count(distinct d.owner) as devices, count(*) as holdings
  from devices d join mobit_ops.holding_watch w using(owner)
  where d.registered and not w.closed and not w.paused group by d.test
), jobs as (
  select j.jobid, j.jobname as name, j.schedule, j.active from cron.job j
  where starts_with(j.jobname,'mobit-')
), runs as (
  select j.name, r.status, r.runid, r.start_time, r.end_time,
    case when j.name='mobit-cleanup-cron-history' and r.status='succeeded'
      then substring(r.return_message from '^DELETE ([0-9]+)$')::bigint end as deleted
  from jobs j join cron.job_run_details r using(jobid)
  where coalesce(r.end_time,r.start_time) >= now()-interval '7 days'
), latest as (
  select distinct on(name) * from runs order by name,runid desc
)
select jsonb_build_object(
  'at',now(), 'day',(now() at time zone 'Asia/Seoul')::date,
  'registered',(select count(*) from devices where registered and not test),
  'tracking',coalesce((select devices from tracking where not test),0),
  'holdings',coalesce((select holdings from tracking where not test),0),
  'testTracking',coalesce((select devices from tracking where test),0),
  'push',public.mobit_holding_push_report(now()),
  'dbBytes',(select sum(pg_database_size(datname)) from pg_database),
  'edge',coalesce((select jsonb_object_agg(report_day,edge_calls) from mobit_ops.usage_daily
    where report_day >= (now() at time zone 'Asia/Seoul')::date-29),'{}'::jsonb),
  'zone',coalesce(nullif(current_setting('cron.timezone',true),''),'GMT'),
  'jobs',coalesce((select jsonb_agg(jsonb_build_object(
    'name',j.name, 'schedule',j.schedule, 'active',j.active,'last',l.start_time,'status',l.status,
    'deleted',l.deleted,'runs',coalesce(n.runs,0),'failed',coalesce(n.failed,0)) order by j.name)
    from jobs j left join latest l using(name) left join (
      select name,count(*) as runs,count(*) filter(where status='failed') as failed from runs
      where coalesce(start_time,end_time) >= now()-interval '24 hours' group by name
    ) n using(name)), '[]'::jsonb),
  'hasCleanup',to_regprocedure('public.mobit_cleanup_report(timestamp with time zone)') is not null,
  'coin',(select jsonb_build_object('at',c.submitted_at,'http',r.status_code)
    from mobit_ops.coin_refresh c left join net._http_response r on r.id=c.request_id where c.singleton),
  'weekly',(select jsonb_build_object('at',p.submitted_minute,'http',r.status_code)
    from mobit_ops.push_run p left join net._http_response r on r.id=p.request_id where p.singleton),
  'market',(select jsonb_build_object('rules',(select count(*) from mobit_ops.price_rule),
    'last',max(slot)) from mobit_ops.price_sample),
  'community',(select jsonb_build_object('seen',count(*),'pending',count(*) filter(where not done))
    from mobit_ops.community_alert_post)
) as dashboard;
