create table if not exists mobit_ops.holding_cleanup_run (
  recorded_at timestamptz not null, backend_pid integer not null, deleted_count bigint not null check (deleted_count >= 0)
);
revoke all on mobit_ops.holding_cleanup_run from public, anon, authenticated;

create or replace function mobit_ops.cleanup_closed_holdings() returns void
language plpgsql security invoker set search_path='' as $cleanup$
declare
  device_owner uuid;
  removed_for_owner bigint;
  removed_total bigint := 0;
begin
  -- 동기화가 같은 기기 행을 FOR SHARE로 잠그므로 정리 도중 이전 요청이 보유 건을 다시 삽입할 수 없다.
  for device_owner in select d.owner from mobit_ops.push_device d
    where exists(select from mobit_ops.holding_watch h where h.owner=d.owner and h.closed)
    order by d.owner for update of d
  loop
    with removed as (
      delete from mobit_ops.holding_watch where owner=device_owner and closed returning owner,holding
    )
    insert into mobit_ops.closed_holding(owner,holding) select owner,holding from removed;
    get diagnostics removed_for_owner = row_count;
    removed_total := removed_total + removed_for_owner;
  end loop;
  -- 삭제와 같은 트랜잭션에 건수를 남겨 롤백된 삭제는 보고서에 포함되지 않게 한다.
  delete from mobit_ops.holding_cleanup_run where recorded_at < now() - interval '7 days';
  insert into mobit_ops.holding_cleanup_run(recorded_at, backend_pid, deleted_count)
    values(clock_timestamp(), pg_backend_pid(), removed_total);
end $cleanup$;
revoke all on function mobit_ops.cleanup_closed_holdings() from public,anon,authenticated;
