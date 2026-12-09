create table if not exists mobit_ops.dashboard_daily (
  day date primary key, snapshot jsonb not null
);

create or replace function mobit_ops.dashboard_overview() returns jsonb
language sql stable set search_path='' as $overview$
__OVERVIEW_SQL__
$overview$;

create or replace function mobit_ops.dashboard_current() returns jsonb
language plpgsql stable set search_path='' as $current$
declare
  snapshot jsonb := mobit_ops.dashboard_overview();
  cleanup jsonb;
begin
  if (snapshot->>'hasCleanup')::boolean then
    execute 'select public.mobit_cleanup_report(now())' into cleanup;
    snapshot := snapshot || jsonb_build_object('cleanup',cleanup);
  end if;
  return snapshot;
end $current$;

create or replace function mobit_ops.save_dashboard_day() returns void
language plpgsql set search_path='' as $save$
declare
  snapshot jsonb := mobit_ops.dashboard_current();
  today date := (snapshot->>'day')::date;
begin
  insert into mobit_ops.dashboard_daily values(today,snapshot)
    on conflict(day) do update set snapshot=excluded.snapshot;
  delete from mobit_ops.dashboard_daily where day < today-89;
end $save$;

-- 읽기 전용 운영 토큰에는 집계 함수 실행만 허용한다.
create or replace function public.mobit_dashboard() returns jsonb
language sql stable security definer set search_path='' as $report$
  select mobit_ops.dashboard_current() || jsonb_build_object('archive',
    coalesce((select jsonb_agg(snapshot order by day) from mobit_ops.dashboard_daily
      where day >= (now() at time zone 'Asia/Seoul')::date-89),'[]'::jsonb));
$report$;
revoke all on function mobit_ops.dashboard_overview(), mobit_ops.dashboard_current(),
  mobit_ops.save_dashboard_day(), public.mobit_dashboard() from public,anon,authenticated;
grant execute on function public.mobit_dashboard() to supabase_read_only_user;
