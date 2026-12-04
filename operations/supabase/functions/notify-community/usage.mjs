const day = 86_400_000;
const edgeQuota = 500_000;
const dbQuotaMB = 500;
const format = value => value.toLocaleString("ko-KR");
function percent(value, quota) {
  const rate = 100 * value / quota;
  if (rate > 0 && rate < 0.001) return "0.001% 미만";
  if (rate > 0 && rate < 1) return format(Number(rate.toFixed(3))) + "%";
  return rate.toFixed(1) + "%";
}
const isCount = value => Number.isSafeInteger(value) && value >= 0;

function quotaBar(used, quota) {
  // 100% 도달 전에는 마지막 칸을 비워 두고, 작은 양수도 한 칸으로 표시한다.
  const filled = used >= quota ? 12 : used === 0 ? 0 : Math.max(1, Math.min(11, Math.round(12 * used / quota)));
  return "▰".repeat(filled) + "▱".repeat(12 - filled);
}

function holdingChart(result) {
  const { test_devices, test_count, other_devices, other_count, test_registered } = result;
  if (typeof test_registered !== "boolean" || ![test_devices, test_count, other_devices, other_count].every(isCount)
      || test_devices > test_count || other_devices > other_count) throw new Error("invalid-holding-counts");
  const total = `최근 24시간 합계 <b>${format(test_devices + other_devices)}대 · ${format(test_count + other_count)}건</b>\n<i>Firebase가 발송 요청을 접수한 알림</i>`;
  if (!test_registered) return [total, "테스트폰을 등록하면 일반 기기와 구분해 표시합니다."];
  if (test_count + other_count === 0) return ["최근 24시간 발송 요청 <b>0건</b>\n<i>일반 기기와 테스트폰 합계 · Firebase 접수 기준</i>"];
  const maximum = Math.max(test_count, other_count);
  const row = (label, devices, count) => {
    const blocks = count ? Math.max(1, Math.round(count * 6 / maximum)) : 0;
    return `${label}  ${format(devices)}대 · ${format(count)}건` + (blocks ? `   <code>${"━".repeat(blocks)}</code>` : "");
  };
  return [total, "", row("일반 기기", other_devices, other_count), row("테스트폰", test_devices, test_count)];
}

function cleanupResult(run) {
  if (run?.status === "succeeded") {
    return isCount(run.deleted) ? `<b>${format(run.deleted)}건 삭제</b>` : "완료 · 삭제 건수 기록 없음";
  }
  switch (run?.status) {
    case "failed": return "⚠️ 실행 실패";
    case "paused": return "일시 중지";
    case "unconfigured": return "작업 미등록";
    case "scheduled": return "실행 예정";
    case "missing": return "실행 기록 없음";
    case "starting": case "connecting": case "sending": case "running": return "실행 중";
    default: return "상태 확인 불가";
  }
}

export async function usageReport(env, call, rpc, preview, now = Date.now()) {
  // UTC 09:30 = 한국 시간 18:30. 배포 검증 때는 현재 시점까지의 로그를 읽는다.
  const date = new Date(now);
  const slot = Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate(), 9, 30);
  const lastScheduledEnd = slot > now ? slot - day : slot;
  const end = preview ? Math.floor(now / 60000) * 60000 : lastScheduledEnd;
  const kstTime = new Date(end + 9 * 3600000).toISOString().slice(0, 16).replace("T", " ");
  // 일별 저장 기록은 KST 18:30 마감 기준이다. 즉시 조회한 24시간은 기간이 겹쳐 누적에 더하지 않는다.
  const reportDay = new Date(lastScheduledEnd).toISOString().slice(0, 10);
  let calls = null;
  try {
    const token = env.get("MOBIT_USAGE_LOG_TOKEN");
    if (!token) throw Object.assign(new Error(), { reason: "missing-log-token" });
    const ref = new URL(env.get("SUPABASE_URL")).hostname.split(".")[0];
    const url = new URL(`https://api.supabase.com/v1/projects/${ref}/analytics/endpoints/logs`);
    url.searchParams.set("sql", "SELECT count() AS calls FROM logs WHERE source = 'function_edge_logs' AND log_attributes['request.method'] != 'OPTIONS'");
    url.searchParams.set("iso_timestamp_start", new Date(end - day).toISOString());
    url.searchParams.set("iso_timestamp_end", new Date(end).toISOString());
    const response = await (await call(url, { headers: { Authorization: "Bearer " + token } }, 20000)).json();
    const raw = response.result?.[0]?.calls;
    if (response.error) throw Object.assign(new Error(), { reason: "logs-query" });
    if (!(isCount(raw) || (typeof raw === "string" && /^\d+$/.test(raw) && isCount(Number(raw))))) {
      throw Object.assign(new Error(), { reason: "logs-response" });
    }
    calls = Number(raw);
  } catch (error) {
    if (preview) throw error;
  }

  let snapshot;
  try {
    const result = await (await rpc("mobit_usage_report", { p_day: reportDay, p_calls: calls, p_preview: preview })).json();
    if (!isCount(result.database_bytes) || !isCount(result.calls) || !isCount(result.days) || result.days > 30) throw new Error();
    snapshot = result;
  } catch (error) {
    if (preview) throw error;
  }
  const lines = ["<b>모의비트 운영 일보</b>", `${kstTime} KST 기준`, "", "<b>DB 저장 공간</b>"];
  if (snapshot) {
    const mb = snapshot.database_bytes / 1_000_000;
    lines.push(`<blockquote><b>${percent(mb, dbQuotaMB)}</b>   ${quotaBar(mb, dbQuotaMB)}\n` +
      `무료 ${dbQuotaMB} MB 중 ${mb.toFixed(1)} MB 사용</blockquote>`);
    if (mb >= dbQuotaMB * 0.7) lines.push("⚠ DB 사용량이 무료 한도의 70% 이상입니다.");
  } else {
    lines.push("저장 공간과 서버 사용량 합계를 확인하지 못했습니다.");
  }

  lines.push("", "<b>새벽 4시 DB 정리</b>");
  try {
    const response = await rpc("mobit_cleanup_report", { p_end: new Date(end).toISOString() });
    const { holdings, history } = await response.json();
    lines.push(`종료된 보유 건  ·  ${cleanupResult(holdings)}`, `Cron 실행 기록  ·  ${cleanupResult(history)}`);
  } catch (error) {
    if (preview) throw error;
    lines.push("⚠️ 정리 결과를 조회하지 못했습니다.");
  }

  lines.push("", "<b>서버 함수 사용량</b>", calls === null
    ? "최근 24시간 사용량을 확인하지 못했습니다.\n로그 조회 권한을 확인하세요."
    : `최근 24시간 동안 <b>${format(calls)}회</b> 호출됐어요.`);
  if (snapshot?.days) {
    const projected = Math.round(snapshot.calls * 30 / snapshot.days);
    const projectedRate = percent(projected, edgeQuota);
    lines.push(
      `최근 30일 중 기록이 있는 <b>${snapshot.days}일간 합계는 ${format(snapshot.calls)}회</b>예요.`,
      `이 ${snapshot.days}일의 평균 속도가 이어지면 30일에 약 <b>${format(projected)}회</b>로,`,
      `월 무료 한도 ${format(edgeQuota / 10000)}만 회의 <b>${projectedRate}</b>${projectedRate.endsWith("미만") ? "이에요" : "예요"}.`,
      "", `<i>${reportDay} 마감 · 기록된 호출은 월 무료 한도의 ${percent(snapshot.calls, edgeQuota)}</i>`
    );
    if (snapshot.calls >= edgeQuota * 0.7) lines.push("⚠ 기록된 호출 수가 월 무료 한도의 70% 이상입니다.");
    else if (projected >= edgeQuota * 0.7) lines.push("⚠ 30일 예상 호출이 월 무료 한도의 70% 이상입니다.");
  } else if (snapshot) {
    lines.push("아직 일별 기록이 없어 합계와 예상치를 계산할 수 없습니다.");
  }

  lines.push("", "<b>보유자산 알림</b>");
  try {
    const response = await rpc("mobit_holding_push_report", { p_end: new Date(end).toISOString() });
    lines.push(...holdingChart(await response.json()));
  } catch (error) {
    if (error?.upstreamStatus === 404) {
      lines.push("보유자산 푸시 집계 미설정");
    } else {
      if (preview) throw error;
      lines.push("⚠️ 보유자산 푸시 접수 집계 조회 실패");
    }
  }
  lines.push("", '<a href="https://supabase.com/dashboard/org/_/usage">이번 청구 기간의 조직 전체 사용량 보기 ↗</a>');
  return lines.join("\n");
}
