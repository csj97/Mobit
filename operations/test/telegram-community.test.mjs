import assert from "node:assert/strict";
import { test } from "node:test";
import { registerWebhook, telegramWebhook } from "../supabase/functions/notify-community/telegram.mjs";

const env = new Map(Object.entries({
  MOBIT_TELEGRAM_BOT_TOKEN: "99:fixture", MOBIT_TELEGRAM_CHAT_ID: "42", MOBIT_TELEGRAM_WEBHOOK_SECRET: "fixture",
  SUPABASE_URL: "https://project.example", MOBIT_DATABASE_URL: "https://firebase.example",
}));
const owner = { id: 42, is_bot: false };
const bot = { id: 99, is_bot: true };
const chat = { id: 42, type: "private" };
const message = { from: owner, chat, date: 1700000000, message_id: 73 };
const postId = "A".repeat(20);

function webhookApi(existing = "") {
  let current = existing;
  const calls = [];
  return { calls, send: async (url, options) => {
    const method = new URL(url).pathname.split("/").at(-1);
    const payload = JSON.parse(options.body);
    calls.push({ method, payload });
    if (method === "getWebhookInfo") return Response.json({ ok: true, result: { url: current } });
    assert.equal(method, "setWebhook");
    current = payload.url;
    return Response.json({ ok: true, result: true });
  } };
}

const api = webhookApi();
await registerWebhook(env, api.send);
const token = api.calls[1].payload.secret_token;
function invoke(update, send, secret = token) {
  const request = new Request("https://project.example/functions/v1/notify-community/telegram", {
    method: "POST", headers: { "X-Telegram-Bot-Api-Secret-Token": secret }, body: JSON.stringify(update),
  });
  return telegramWebhook(request, env, send);
}

// 조건부 쓰기의 사전조건과 결과를 검증하고, 네트워크 요청은 메모리 안에서만 처리한다.
function board() {
  const db = new Map([[postId, { content: "원문", createdAt: 12, other: "보존" }]]);
  const messages = [], writes = [];
  async function send(url, options) {
    const address = new URL(url);
    if (address.host === "api.telegram.org") {
      if (address.pathname.endsWith("/sendMessage")) messages.push(JSON.parse(options.body));
      return Response.json({ ok: true, result: true });
    }
    assert.equal(address.host, "firebase.example");
    if (address.pathname === "/mobit_community.json") {
      const end = JSON.parse(address.searchParams.get("endAt"));
      assert.equal(address.searchParams.get("orderBy"), '"$key"');
      const keys = [...db.keys()].filter(id => id <= end).sort().slice(-Number(address.searchParams.get("limitToLast")));
      return Response.json(Object.fromEntries(keys.map(id => [id, db.get(id)])));
    }
    const [, , key] = address.pathname.split("/");
    const id = key.replace(/\.json$/, "");
    const existing = db.get(id);
    if (address.pathname.endsWith("/content.json")) return Response.json(existing?.content ?? null);
    const etag = existing ? '"current"' : "null_etag";
    if (options.method !== "PUT") {
      assert.equal(options.headers["X-Firebase-ETag"], "true");
      return Response.json(existing ?? null, { headers: { etag } });
    }
    if (options.headers["if-match"] !== etag) return new Response(null, { status: 412 });
    const value = JSON.parse(options.body);
    db.set(id, value);
    writes.push({ id, value });
    return Response.json(value);
  }
  return { send, db, messages, writes };
}

test("웹훅 등록은 최초 연결 이전 요청만 폐기하고 다른 서비스의 웹훅은 보존한다", async () => {
  const config = api.calls[1].payload;
  assert.deepEqual(config.allowed_updates, ["message", "callback_query"]);
  assert.equal(config.url, "https://project.example/functions/v1/notify-community/telegram");
  assert.equal(config.drop_pending_updates, true);
  const own = webhookApi(config.url);
  await registerWebhook(env, own.send);
  assert.equal(own.calls[1].payload.drop_pending_updates, false);
  assert.equal(own.calls[1].payload.secret_token, token);
  const other = webhookApi("https://other.example");
  await assert.rejects(registerWebhook(env, other.send), /other-webhook/);
  assert.equal(other.calls.length, 1);
});

test("웹훅 인증, 관리자 계정, 개인 채팅이 모두 맞아야 게시한다", async () => {
  const noCalls = () => assert.fail("외부 요청 발생");
  const post = { ...message, text: "/post 내용" };
  assert.equal((await invoke({ message: post }, noCalls, "wrong")).status, 401);
  for (const changes of [{ from: { id: 1 } }, { chat: { id: 123, type: "private" } },
    { chat: { ...chat, type: "group" } }, { from: { ...owner, is_bot: true } }, { forward_origin: {} }]) {
    assert.equal((await invoke({ message: { ...post, ...changes } }, noCalls)).status, 200);
  }
  assert.equal((await invoke({ edited_message: post }, noCalls)).status, 200);
});

test("/post는 재전송에도 한 번만 저장하고 별개 메시지는 별도 글로 저장한다", async () => {
  const state = board();
  const post = { ...message, text: "/post  첫 줄\n둘째 줄 " };
  for (const incoming of [post, post, { ...post, message_id: post.message_id + 1 }]) {
    assert.equal((await invoke({ message: incoming }, state.send)).status, 200);
  }
  assert.equal(state.writes.length, 2);
  assert.notEqual(state.writes[0].id, state.writes[1].id);
  assert.match(state.writes[0].id, /^~tg-[0-9a-f]{64}$/);
  assert.deepEqual(state.writes[0].value, { content: "첫 줄\n둘째 줄", createdAt: message.date * 1000 });
  for (const text of ["대화만", "/post "]) await invoke({ message: { ...message, text } }, state.send);
  assert.equal(state.writes.length, 2);
});

test("/posts 목록에서 대상 선택 후 봇 안내에 답장하면 기존 필드를 보존하고 한 번만 답변한다", async () => {
  const state = board();
  for (let i = 0; i < 6; i++) state.db.set(String(i).repeat(20), { content: "질문 " + i });
  await invoke({ message: { ...message, text: "/posts" } }, state.send);
  const list = state.messages.at(-1);
  const buttons = list.reply_markup.inline_keyboard;
  assert.equal(buttons.length, 6);
  assert.equal(buttons[0][0].callback_data, "reply:" + postId);
  const choose = data => invoke({ callback_query: { id: "callback", from: owner, data,
    message: { ...list, chat, from: bot } } }, state.send);
  await choose(buttons.at(-1)[0].callback_data);
  assert.equal(state.messages.at(-1).reply_markup.inline_keyboard.length, 2);
  await choose(buttons[0][0].callback_data);
  const prompt = state.messages.at(-1);
  assert.equal(prompt.reply_markup.force_reply, true);
  assert.match(prompt.text, /원문/);
  const reply = { ...message, text: "답변입니다", reply_to_message: { ...prompt, from: bot } };
  for (const source of [{ ...prompt, from: owner }, { ...prompt, from: bot, forward_origin: {} }])
    await invoke({ message: { ...reply, reply_to_message: source } }, state.send);
  assert.equal(state.writes.length, 0);
  const original = state.db.get(postId);
  await invoke({ message: reply }, state.send);
  await invoke({ message: reply }, state.send);
  assert.deepEqual(state.db.get(postId), { ...original, adminReply: { content: reply.text, createdAt: reply.date * 1000 } });
  assert.equal(state.writes.length, 1);
  state.db.delete(postId);
  await invoke({ message: reply }, state.send);
  assert.equal(state.writes.length, 1);
  assert.match(state.messages.at(-1).text, /삭제/);
  state.db.set(postId, original);
  await invoke({ message: reply }, (url, options) => options.method === "PUT"
    ? new Response(null, { status: 412 }) : state.send(url, options));
  assert.deepEqual(state.db.get(postId), original);
  assert.match(state.messages.at(-1).text, /변경/);
});

test("쓰기 권한 거부는 관리자에게 안내하고 일시 오류는 재전송할 수 있다", async () => {
  const state = board();
  const update = { message: { ...message, text: "/post 안내" } };
  for (const [upstream, status] of [[403, 200], [503, 503]]) {
    const response = await invoke(update, (url, options) => options.method === "PUT"
      ? new Response(null, { status: upstream }) : state.send(url, options));
    assert.equal(response.status, status);
  }
  assert.equal(state.messages.length, 1);
  assert.match(state.messages[0].text, /쓰기 권한/);
});
