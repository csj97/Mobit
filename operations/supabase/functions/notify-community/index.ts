import { notifyCommunity } from "./notify.mjs";
import { telegramWebhook } from "./telegram.mjs";

Deno.serve(request => new URL(request.url).pathname.endsWith("/telegram")
  ? telegramWebhook(request, Deno.env)
  : notifyCommunity(request, Deno.env));
