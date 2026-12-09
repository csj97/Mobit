import assert from "node:assert/strict";
import { test } from "node:test";
import { notifyCommunity } from "../supabase/functions/notify-community/notify.mjs";
import { usageReport } from "../supabase/functions/notify-community/usage.mjs";

const env = new Map(Object.entries({ MOBIT_COMMUNITY_CRON_TOKEN: "cron-fixture", MOBIT_TELEGRAM_BOT_TOKEN: "bot-fixture",
  MOBIT_TELEGRAM_CHAT_ID: "123", MOBIT_USAGE_LOG_TOKEN: "logs-fixture",
  SUPABASE_SERVICE_ROLE_KEY: "service-fixture", SUPABASE_URL: "https://db.example" }));
const request = (mode, token = "cron-fixture") => new Request("https://example.test", {
  method: "POST", headers: { Authorization: "Bearer " + token }, body: JSON.stringify({ mode }),
});

test("개인 채팅으로 지정한 새 글만 전송하고 삭제된 글은 건너뛴다", async () => {
  const ids = ["A".repeat(20), "B".repeat(20)];
  const finished = [];
  const messages = [];
  let run;
  const send = async (url, options) => {
    const address = new URL(url);
    if (address.search === "?shallow=true") return Response.json(Object.fromEntries(ids.map(id => [id, true])));
    if (address.pathname.endsWith("/mobit_claim_community_digest")) {
      const claim = JSON.parse(options.body);
      assert.deepEqual(claim.p_ids, ids);
      run = claim.p_run;
      return Response.json(claim.p_initialize ? { total: 0, preview_ids: [] } : { total: ids.length, preview_ids: ids });
    }
    if (address.pathname.endsWith("/content.json")) return Response.json(address.pathname.includes(ids[0]) ? "💬".repeat(305) : null);
    if (address.pathname.endsWith("/sendMessage")) {
      const payload = JSON.parse(options.body);
      assert.equal(payload.chat_id, "123");
      assert.equal(payload.parse_mode, undefined);
      assert.ok(payload.text.includes("💬".repeat(300) + "…"));
      assert.ok(payload.text.endsWith("https://csj97.github.io/Mobit/"));
      assert.match(payload.text, /새 글 1건/);
      assert.match(payload.text, /1\. 💬/);
      assert.deepEqual(payload.reply_markup.inline_keyboard, [[{ text: "1번 글에 답변하기", callback_data: "reply:" + ids[0] }]]);
      messages.push(payload);
      return Response.json({ ok: true });
    }
    assert.ok(address.pathname.endsWith("/mobit_finish_community_digest"));
    const receipt = JSON.parse(options.body);
    assert.equal(receipt.p_run, run);
    finished.push(receipt.p_run);
    return new Response(null, { status: 204 });
  };
  assert.equal((await notifyCommunity(request("initialize"), env, send)).status, 200);
  assert.deepEqual(messages, []);
  const interactive = new Map(env).set("MOBIT_TELEGRAM_WEBHOOK_SECRET", "fixture");
  assert.equal((await notifyCommunity(request("poll"), interactive, send)).status, 200);
  assert.equal(messages.length, 1);
  assert.deepEqual(finished, [run]);
});

test("인증 실패와 텔레그램 거절에 성공 기록을 남기지 않는다", async () => {
  assert.equal((await notifyCommunity(request("poll", "wrong"), env, () => assert.fail())).status, 401);
  const id = "A".repeat(20);
  const calls = [];
  const response = await notifyCommunity(request("poll"), env, async url => {
    const path = new URL(url).pathname;
    calls.push(path);
    if (path.endsWith("/mobit_community.json")) return Response.json({ [id]: true });
    if (path.endsWith("/mobit_claim_community_digest")) return Response.json({ total: 1, preview_ids: [id] });
    if (path.endsWith("/content.json")) return Response.json("새 글");
    assert.ok(path.endsWith("/sendMessage"));
    return new Response(null, { status: 429 });
  });
  assert.equal(response.status, 502);
  assert.deepEqual(await response.json(), { stage: "telegram" });
  assert.equal(calls.length, 4);
});

test("새 글이 없으면 발송하지 않고 8건이면 목록을 한 번 조회해 한 건으로 요약한다", async () => {
  for (const count of [0, 8]) {
    const ids = Array.from({ length: count }, (_, i) => String(i).padStart(20, "A"));
    let lists = 0, reads = 0, sends = 0, finishes = 0;
    const response = await notifyCommunity(request("poll"), env, async (url, options) => {
      const path = new URL(url).pathname;
      if (path.endsWith("/mobit_community.json")) {
        lists++;
        return Response.json(Object.fromEntries(ids.map(id => [id, true])));
      }
      if (path.endsWith("/mobit_claim_community_digest")) return Response.json({ total: count, preview_ids: ids.slice(-5).reverse() });
      if (path.endsWith("/content.json")) {
        reads++;
        return Response.json("의견");
      }
      if (path.endsWith("/sendMessage")) {
        sends++;
        assert.match(JSON.parse(options.body).text, /새 글 8건[\s\S]*외 3건/);
        return Response.json({ ok: true });
      }
      assert.ok(path.endsWith("/mobit_finish_community_digest"));
      finishes++;
      return new Response(null, { status: 204 });
    });
    assert.equal(response.status, 200);
    assert.deepEqual([lists, reads, sends, finishes], count ? [1, 5, 1, 1] : [1, 0, 0, 0]);
  }
});

test("관리자 테스트는 저장된 개인 채팅에 한 번만 보내고 텔레그램 메시지 번호를 확인한다", async () => {
  const post = token => new Request("https://example.test", {
    method: "POST", headers: { Authorization: "Bearer " + token },
    body: JSON.stringify({ mode: "test", chat_id: "other", text: "custom" }),
  });
  assert.equal((await notifyCommunity(post("wrong"), env, () => assert.fail())).status, 401);
  const message = { message_id: 37, chat: { id: 123, type: "private" } };
  for (const [reply, status] of [[{ ok: true, result: message }, 200], [{ ok: false }, 502],
    [{ ok: true }, 502], [{ ok: true, result: { ...message, chat: { id: 321, type: "private" } } }, 502]]) {
    let calls = 0;
    const response = await notifyCommunity(post("cron-fixture"), env, async (url, options) => {
      calls++;
      assert.equal(String(url), "https://api.telegram.org/botbot-fixture/sendMessage");
      const payload = JSON.parse(options.body);
      assert.equal(payload.chat_id, "123");
      assert.equal(payload.parse_mode, undefined);
      assert.equal(payload.text, "[테스트] 모의비트 커뮤니티 관리자 알림입니다.");
      return Response.json(reply);
    });
    assert.equal(calls, 1);
    assert.equal(response.status, status);
    if (status === 200) assert.deepEqual(await response.json(), { mode: "test", message_id: 37 });
  }
});

test("사용량 보고는 기존 개인 채팅에만 발송하고 미리보기에서는 기록하거나 발송하지 않는다", async () => {
  for (const preview of [false, true]) {
    const sent = [];
    let windowEnd;
    const mode = preview ? "usage-preview" : "usage";
    const response = await notifyCommunity(request(mode), env, async (url, options) => {
      const address = new URL(url);
      if (address.hostname === "api.supabase.com") {
        windowEnd = address.searchParams.get("iso_timestamp_end");
        assert.match(address.searchParams.get("sql"), /WHERE source = 'function_edge_logs'/);
        assert.equal(Date.parse(address.searchParams.get("iso_timestamp_end")) -
          Date.parse(address.searchParams.get("iso_timestamp_start")), 86400000);
        if (!preview) assert.match(address.searchParams.get("iso_timestamp_end"), /T09:30:00.000Z$/);
        return Response.json({ result: [{ calls: "12000" }] });
      }
      if (address.pathname.endsWith("/mobit_usage_report")) {
        const params = JSON.parse(options.body);
        assert.equal(params.p_calls, 12000);
        assert.equal(params.p_preview, preview);
        return Response.json({ database_bytes: 350000000, days: 2, calls: 24000 });
      }
      if (address.pathname.endsWith("/mobit_cleanup_report")) {
        assert.deepEqual(JSON.parse(options.body), { p_end: windowEnd });
        return Response.json({ holdings: { status: "succeeded", deleted: 0 }, history: { status: "succeeded", deleted: 1234 } });
      }
      if (address.pathname.endsWith("/mobit_holding_push_report")) {
        assert.deepEqual(JSON.parse(options.body), { p_end: windowEnd });
        return Response.json({ test_registered: true, test_devices: 1, test_count: 2, other_devices: 7, other_count: 12 });
      }
      assert.match(address.pathname, /sendMessage$/);
      assert.equal(JSON.parse(options.body).chat_id, "123");
      assert.equal(JSON.parse(options.body).parse_mode, "HTML");
      sent.push(JSON.parse(options.body).text);
      return Response.json({ ok: true });
    });
    assert.equal(response.status, 200);
    assert.equal(sent.length, preview ? 0 : 1);
    if (!preview) {
      assert.ok(sent[0].includes("<b>새벽 4시 DB 정리</b>\n종료된 보유 건  ·  <b>0건 삭제</b>\nCron 실행 기록  ·  <b>1,234건 삭제</b>"));
      assert.match(sent[0], /DB 사용량이 무료 한도의 70%/);
      assert.ok(sent[0].includes("<blockquote><b>70.0%</b>   ▰▰▰▰▰▰▰▰▱▱▱▱\n무료 500 MB 중 350.0 MB 사용</blockquote>"));
      assert.ok(sent[0].includes("최근 30일 중 기록이 있는 <b>2일간 합계는 24,000회</b>예요."));
      assert.match(sent[0], /기록된 호출은 월 무료 한도의 4.8%/);
      assert.match(sent[0], /30일에 약 <b>360,000회<\/b>로,\n월 무료 한도 50만 회의 <b>72\.0%<\/b>예요\./);
      assert.match(sent[0], /⚠ 30일 예상 호출/);
      assert.match(sent[0], /일반 기기  7대 · 12건   <code>━{6}/);
      assert.match(sent[0], /테스트폰  1대 · 2건   <code>━</);
      assert.ok(sent[0].includes("최근 24시간 합계 <b>8대 · 14건</b>\n<i>Firebase가 발송 요청을 접수한 알림</i>\n\n일반 기기"));
    }
  }
});

test("로그가 없거나 잘못되면 0회와 조회 실패를 구분하고 실제 누적 경고를 보낸다", async () => {
  for (const raw of [0, null, ""]) {
    let text;
    const response = await notifyCommunity(request("usage"), env, async (url, options) => {
      const address = new URL(url);
      if (address.hostname === "api.supabase.com") return Response.json({ result: [{ calls: raw }] });
      if (address.pathname.endsWith("/mobit_usage_report")) {
        assert.equal(JSON.parse(options.body).p_calls, raw === 0 ? 0 : null);
        return Response.json({ database_bytes: 1234, days: 28, calls: 350000 });
      }
      if (address.pathname.endsWith("/mobit_cleanup_report") || address.pathname.endsWith("/mobit_holding_push_report")) return new Response(null, { status: 503 });
      text = JSON.parse(options.body).text;
      return Response.json({ ok: true });
    });
    assert.equal(response.status, 200);
    assert.match(text, raw === 0 ? /최근 24시간 동안 <b>0회/ : /최근 24시간 사용량을 확인하지 못했습니다/);
    assert.match(text, /⚠ 기록된 호출 수/);
    assert.match(text, /푸시 접수 집계 조회 실패/);
    assert.match(text, /정리 결과를 조회하지 못했습니다/);
  }
});

test("사용량 배포 검증은 토큰·쿼리·DB 실패를 구분하고 응답 원문을 노출하지 않는다", async () => {
  const missingToken = new Map(env);
  missingToken.delete("MOBIT_USAGE_LOG_TOKEN");
  const cases = [
    [missingToken, [], { stage: "usage-logs", reason: "missing-log-token" }],
    [env, [new Response("logs-fixture", { status: 403 })], { stage: "usage-logs", upstream_status: 403 }],
    [env, [Response.json({ error: "logs-fixture" })], { stage: "usage-logs", reason: "logs-query" }],
    [env, [Response.json({ result: [] })], { stage: "usage-logs", reason: "logs-response" }],
    [env, [Response.json({ result: [{ calls: 0 }] }), new Response(null, { status: 404 })],
      { stage: "mobit_usage_report", upstream_status: 404 }],
  ];
  for (const [settings, replies, expected] of cases) {
    const response = await notifyCommunity(request("usage-preview"), settings, async () => {
      assert.ok(replies.length);
      return replies.shift();
    });
    assert.equal(response.status, 502);
    assert.deepEqual(await response.json(), expected);
    assert.equal(replies.length, 0);
  }
});

test("즉시 보고는 현재 KST와 직전 24시간을 표시하고 읽기 전용 집계 후 한 건의 접수 번호를 반환한다", async () => {
  const paths = [];
  let time;
  let reportDay;
  const response = await notifyCommunity(request("usage-now"), env, async (url, options) => {
    const address = new URL(url);
    paths.push(address.pathname.split("/").pop());
    if (address.hostname === "api.supabase.com") {
      const end = Date.parse(address.searchParams.get("iso_timestamp_end"));
      assert.ok(Math.abs(Date.now() - end) < 61000);
      assert.equal(end - Date.parse(address.searchParams.get("iso_timestamp_start")), 86400000);
      time = new Date(end + 9 * 3600000).toISOString().slice(0, 16).replace("T", " ");
      reportDay = new Date(end - (time.slice(11) < "18:30" ? 86400000 : 0) + 9 * 3600000).toISOString().slice(0, 10);
      return Response.json({ result: [{ calls: 321 }] });
    }
    const body = JSON.parse(options.body);
    if (address.pathname.endsWith("/mobit_usage_report")) {
      assert.deepEqual(body, { p_calls: 321, p_day: reportDay, p_preview: true });
      return Response.json({ database_bytes: 10000000, days: 0, calls: 0 });
    }
    if (address.pathname.endsWith("/mobit_cleanup_report")) {
      assert.equal(new Date(Date.parse(body.p_end) + 9 * 3600000).toISOString().slice(0, 16).replace("T", " "), time);
      return Response.json({ holdings: {status: "failed"}, history: {status: "succeeded", deleted: null} });
    }
    if (address.pathname.endsWith("/mobit_holding_push_report")) {
      assert.equal(new Date(Date.parse(body.p_end) + 9 * 3600000).toISOString().slice(0, 16).replace("T", " "), time);
      return Response.json({ test_registered: true, test_devices: 0, test_count: 0, other_devices: 0, other_count: 0 });
    }
    assert.ok(body.text.includes("종료된 보유 건  ·  ⚠️ 실행 실패\nCron 실행 기록  ·  완료 · 삭제 건수 기록 없음"));
    assert.equal(body.parse_mode, "HTML");
    assert.ok(body.text.includes("최근 24시간 발송 요청 <b>0건</b>\n<i>일반 기기와 테스트폰 합계 · Firebase 접수 기준</i>"));
    assert.equal(body.chat_id, "123");
    assert.ok(body.text.includes(time + " KST"));
    assert.match(body.text, /아직 일별 기록이 없어/);
    assert.match(body.text, /최근 24시간 동안 <b>321회/);
    return Response.json({ ok: true, result: { message_id: 17, chat: { type: "private", id: 123 } } });
  });
  assert.deepEqual(paths, ["logs", "mobit_usage_report", "mobit_cleanup_report", "mobit_holding_push_report", "sendMessage"]);
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { mode: "usage-now", message_id: 17 });
});

test("DB 막대는 100%에서 멈추고 즉시 보고 누적은 마지막 18:30 마감일까지 읽는다", async () => {
  for (const [time, day, bytes, bar, rate] of [
    ["2026-12-01T00:00:00+09:00", "2026-11-30", 0, "▱".repeat(12), "0.0%"],
    ["2026-12-01T18:29:59+09:00", "2026-11-30", 125000000, "▰".repeat(3) + "▱".repeat(9), "25.0%"],
    ["2026-12-01T18:30:00+09:00", "2026-12-01", 500000000, "▰".repeat(12), "100.0%"],
    ["2026-12-01T18:31:00+09:00", "2026-12-01", 625000000, "▰".repeat(12), "125.0%"],
  ]) {
    const report = await usageReport(env, async () => Response.json({result: [{calls: 123}]}), async (name, payload) => {
      if (name === "mobit_usage_report") {
        assert.deepEqual(payload, { p_day: day, p_calls: 123, p_preview: true });
        return Response.json({ database_bytes: bytes, days: 30, calls: 0 });
      }
      return Response.json({ test_registered: true, test_devices: 0, test_count: 0, other_devices: 0, other_count: 0 });
    }, true, Date.parse(time));
    assert.ok(report.includes("<b>" + rate + "</b>   " + bar));
    assert.ok(report.includes("최근 30일 중 기록이 있는 <b>30일간 합계는 0회</b>예요."));
  }
});

test("작은 사용률도 운영 일보에서 0%와 구분하고 세부 링크는 맨 아래에 표시한다", async () => {
  for (const [calls, rate] of [[82, "0.016%"], [1, "0.001% 미만"]]) {
    const report = await usageReport(env, async () => Response.json({ result: [{ calls: 40 }] }), async name => {
      if (name === "mobit_usage_report") return Response.json({ database_bytes: 37200000, days: 7, calls });
      return Response.json({ test_registered: true, test_devices: 0, test_count: 0, other_devices: 0, other_count: 0 });
    }, false, Date.parse("2026-12-03T18:30:00+09:00"));
    assert.ok(report.startsWith("<b>모의비트 운영 일보</b>\n2026-12-03 18:30 KST 기준"));
    assert.ok(report.includes(`기록된 호출은 월 무료 한도의 ${rate}`));
    if (calls === 82) {
      assert.ok(report.includes([
        "최근 24시간 동안 <b>40회</b> 호출됐어요.",
        "최근 30일 중 기록이 있는 <b>7일간 합계는 82회</b>예요.",
        "이 7일의 평균 속도가 이어지면 30일에 약 <b>351회</b>로,",
        "월 무료 한도 50만 회의 <b>0.07%</b>예요."
      ].join("\n")));
    }
    assert.ok(report.endsWith('<a href="https://supabase.com/dashboard/org/_/usage">이번 청구 기간의 조직 전체 사용량 보기 ↗</a>'));
  }
});
