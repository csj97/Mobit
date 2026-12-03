const postKey = /^[-_A-Za-z0-9]{20}$/;
const promptPrefix = "이 메시지에 답장하면 해당 글에 관리자 답변이 등록됩니다.";
const defaultDatabase = "https://mobit-68833-default-rtdb.firebaseio.com";

export function replyButtons(posts, earlier) {
  const rows = posts.map(({ id }, index) => [{ text: `${index + 1}번 글에 답변하기`, callback_data: "reply:" + id }]);
  if (earlier) rows.push([{ text: "이전 글 보기", callback_data: "older:" + earlier }]);
  return { inline_keyboard: rows };
}

async function botApi(env, send, method, payload) {
  const token = env.get("MOBIT_TELEGRAM_BOT_TOKEN");
  const response = await send("https://api.telegram.org/bot" + token + "/" + method, {
    method: "POST", redirect: "error", signal: AbortSignal.timeout(10000),
    headers: { "Content-Type": "application/json" }, body: JSON.stringify(payload),
  });
  if (!response.ok) throw new Error("telegram");
  const result = await response.json();
  if (result.ok !== true) throw new Error("telegram");
  return result.result;
}

// 봇을 교체하면 이전 봇의 웹훅도 즉시 무효화된다.
async function webhookToken(env) {
  const secret = env.get("MOBIT_TELEGRAM_WEBHOOK_SECRET");
  const bot = env.get("MOBIT_TELEGRAM_BOT_TOKEN");
  if (!secret || !bot) return null;
  const bytes = new TextEncoder().encode(secret + ":" + bot);
  return hex(await crypto.subtle.digest("SHA-256", bytes));
}

function hex(buffer) {
  return Array.from(new Uint8Array(buffer), value => value.toString(16).padStart(2, "0")).join("");
}

export async function registerWebhook(env, send) {
  const url = new URL("/functions/v1/notify-community/telegram", env.get("SUPABASE_URL")).href;
  const secret = await webhookToken(env);
  if (!secret) throw new Error("configuration");
  const info = await botApi(env, send, "getWebhookInfo", {});
  if (info.url && info.url !== url) throw new Error("other-webhook");
  await botApi(env, send, "setWebhook", { url, secret_token: secret,
    allowed_updates: ["message", "callback_query"], max_connections: 1, drop_pending_updates: !info.url });
  if ((await botApi(env, send, "getWebhookInfo", {})).url !== url) throw new Error("telegram");
}

async function publish(env, send, message, id, content) {
  const database = env.get("MOBIT_DATABASE_URL") || defaultDatabase;
  const entry = { content, createdAt: message.date * 1000 };
  let body = entry;
  let etag = "null_etag";
  if (!id) {
    // 재전송도 같은 글에 도달하며 공개 DB 키에는 관리자 채팅 ID를 남기지 않는다.
    const identity = [env.get("MOBIT_TELEGRAM_BOT_TOKEN").split(":")[0], message.chat.id, message.message_id, message.date];
    const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(JSON.stringify(identity)));
    id = "~tg-" + hex(digest);
  }
  const url = new URL("/mobit_community/" + id + ".json", database);
  const options = { redirect: "error", signal: AbortSignal.timeout(12000) };
  const isReply = postKey.test(id);
  if (isReply) {
    // 부모 글 삭제나 게시판에서 먼저 작성한 답변과 경합하면 덮어쓰지 않는다.
    const response = await send(url, { ...options, headers: { "X-Firebase-ETag": "true" } });
    if (response.status === 401 || response.status === 403) return "Firebase가 원문 조회를 거부했어요. 게시판 접근 권한을 확인해 주세요.";
    if (!response.ok) throw new Error("firebase");
    const post = await response.json();
    if (!post || typeof post.content !== "string") return "원문이 삭제되어 답변을 등록할 수 없어요.";
    if (post.adminReply) return "이미 관리자 답변이 등록된 글이에요.";
    etag = response.headers.get("etag");
    if (!etag) throw new Error("firebase");
    body = { ...post, adminReply: entry };
  }
  const saved = await send(url, { ...options, method: "PUT",
    headers: { "Content-Type": "application/json", "if-match": etag }, body: JSON.stringify(body) });
  if (saved.status === 412) return isReply ? "원문 또는 답변이 변경됐어요. 게시판을 확인해 주세요." : "이미 등록된 글이에요.";
  if (saved.status === 401 || saved.status === 403) return "Firebase가 게시를 거부했어요. 게시판 쓰기 권한을 확인해 주세요.";
  if (!saved.ok) throw new Error("firebase");
  return isReply ? "커뮤니티에 관리자 답변을 등록했어요." : "커뮤니티에 새 글을 등록했어요.";
}

async function listPosts(env, send, say, before) {
  const url = new URL("/mobit_community.json", env.get("MOBIT_DATABASE_URL") || defaultDatabase);
  // 관리자 새 글(~tg-)은 제외하고, 기준 글과 다음 페이지 존재 여부까지 한 번에 조회한다.
  url.search = new URLSearchParams({ orderBy: '"$key"', endAt: JSON.stringify(before || "z".repeat(21)), limitToLast: "7" });
  const response = await send(url, { redirect: "error", signal: AbortSignal.timeout(10000) });
  if (!response.ok) throw new Error("firebase");
  const entries = Object.entries(await response.json() ?? {}).filter(([key, post]) =>
    key !== before && postKey.test(key) && typeof post?.content === "string").sort(([a], [b]) => a < b ? 1 : -1);
  const posts = entries.slice(0, 5).map(([id, post]) => ({ id, content: post.content }));
  if (!posts.length) return say("조회할 커뮤니티 글이 없어요.");
  const lines = posts.map((post, index) => `${index + 1}. ${Array.from(post.content).slice(0, 300).join("")}`);
  await say(lines.join("\n\n"), { reply_markup: replyButtons(posts, entries.length > 5 && posts.at(-1).id) });
}

export async function telegramWebhook(request, env, send = fetch) {
  if (request.method !== "POST") return new Response(null, { status: 405 });
  const secret = await webhookToken(env);
  if (!secret || request.headers.get("X-Telegram-Bot-Api-Secret-Token") !== secret) return new Response(null, { status: 401 });
  const update = await request.json().catch(() => null);
  const callback = update?.callback_query;
  const message = callback?.message ?? update?.message;
  const sender = callback?.from ?? message?.from;
  const chat = env.get("MOBIT_TELEGRAM_CHAT_ID");
  const botId = env.get("MOBIT_TELEGRAM_BOT_TOKEN")?.split(":")[0];
  const ok = () => new Response(null, { status: 200 });
  if (!botId || !/^[1-9]\d*$/.test(chat ?? "")) return new Response(null, { status: 503 });
  if (message?.chat?.type !== "private" || String(message.chat.id) !== chat || String(sender?.id) !== chat || sender?.is_bot) return ok();
  const say = (text, extra = {}) => botApi(env, send, "sendMessage", { chat_id: chat, text, ...extra });
  try {
    if (callback) {
      const action = /^(reply|older):([-_A-Za-z0-9]{20})$/.exec(callback.data);
      if (!action || String(message.from?.id) !== botId ||
          !message.reply_markup?.inline_keyboard?.some(row => row.some(button => button.callback_data === callback.data))) return ok();
      // 오래된 콜백의 스피너 해제 실패는 글 선택 처리와 독립적이다.
      await botApi(env, send, "answerCallbackQuery", { callback_query_id: callback.id }).catch(() => console.warn("텔레그램 버튼 응답 확인 실패"));
      const [, type, id] = action;
      if (type === "reply") {
        const url = new URL("/mobit_community/" + id + "/content.json", env.get("MOBIT_DATABASE_URL") || defaultDatabase);
        const response = await send(url, { redirect: "error", signal: AbortSignal.timeout(10000) });
        if (!response.ok) throw new Error("firebase");
        const content = await response.json();
        if (typeof content !== "string") await say("원문이 삭제되어 답변을 등록할 수 없어요.");
        else await say(`${promptPrefix}\n글 번호 ${id}\n\n${Array.from(content).slice(0, 300).join("")}`,
          { reply_markup: { force_reply: true, input_field_placeholder: "관리자 답변 작성" } });
      } else {
        await listPosts(env, send, say, id);
      }
      return ok();
    }
    if (typeof message.text !== "string" || !Number.isSafeInteger(message.message_id) || !Number.isSafeInteger(message.date)) return ok();
    if (message.forward_origin) return ok();
    if (message.text.trim() === "/posts" && !message.reply_to_message) {
      await listPosts(env, send, say);
      return ok();
    }
    const reply = message.reply_to_message;
    const expected = reply?.text?.split("\n");
    const id = String(reply?.from?.id) === botId && !reply?.forward_origin && expected?.length >= 2 && expected[0] === promptPrefix
      ? /^글 번호 ([-_A-Za-z0-9]{20})$/.exec(expected[1])?.[1] : null;
    const command = !reply && /^\/post(?:\s+([\s\S]*))?$/.exec(message.text);
    if (!command && !id) {
      await say("새 글은 /post 내용 으로 보내고, 답변은 오전 요약이나 /posts 목록에서 ‘답변하기’를 선택하세요.");
      return ok();
    }
    const content = (command ? command[1] ?? "" : message.text).trim();
    if (!content) await say("게시할 내용을 입력해 주세요.");
    else await say(await publish(env, send, message, command ? null : id, content));
    return ok();
  } catch {
    console.error("커뮤니티 텔레그램 업데이트 처리 실패");
    return new Response(null, { status: 503 });
  }
}
