"use strict";

const pageSize = 200;
const refreshDelay = 2000;

// 차트마다 하나의 안내 영역을 두고 과거 봉 조회와 실시간 갱신 상태를 분리한다.
function createCandleStatus(toolbarSelector, retry) {
  const delayLimit = 10000;
  const failureLimit = 30000;
  const clock = new Intl.DateTimeFormat("en-GB", {
    timeZone: "Asia/Seoul", hour: "2-digit", minute: "2-digit", second: "2-digit"
  });
  const banner = document.createElement("aside");
  banner.className = "candle-status";
  banner.hidden = true;
  banner.innerHTML = `
    <svg aria-hidden="true" width="18" height="18" viewBox="0 0 24 24" fill="none"
         stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path/></svg>
    <div role="status" aria-atomic="true"><strong></strong><span></span></div>
    <button type="button"><span></span></button>`;
  const icons = {
    delayed: "M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M12 7v5l3 2",
    retrying: "M21 12a9 9 0 1 1-2.6-6.4L21 8m0-6v6h-6",
    failed: "M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M12 7v6m0 4h.01"
  };
  const button = banner.querySelector("button");
  let lastCheck;
  let delayTimer;
  let failureTimer;
  let warning;

  function show(state) {
    if (!settings.active || !lastCheck) return;
    const labels = settings.refreshLabels;
    if (!banner.isConnected) document.querySelector(toolbarSelector)?.after(banner);
    banner.dataset.state = state;
    banner.querySelector("path").setAttribute("d", icons[state]);
    banner.querySelector("strong").textContent = labels[state];
    banner.querySelector('[role="status"] span').textContent = labels.last + " " + clock.format(lastCheck);
    button.querySelector("span").textContent = labels.retry;
    button.hidden = state === "retrying";
    banner.hidden = false;
  }

  button.onclick = () => {
    if (!settings.active || banner.hidden || button.hidden) return;
    show("retrying");
    retry();
  };

  function pause() {
    clearTimeout(delayTimer);
    clearTimeout(failureTimer);
    delayTimer = null;
    warning = null;
    banner.hidden = true;
  }

  function resume() {
    // 화면을 떠난 시간은 지연에 포함하지 않고 마지막 정상 확인 시각은 그대로 둔다.
    if (!settings.active || delayTimer || !lastCheck) return;
    delayTimer = setTimeout(() => {
      warning = "delayed";
      show(warning);
    }, delayLimit);
    failureTimer = setTimeout(() => {
      warning = "failed";
      show(warning);
    }, failureLimit);
  }

  function confirmed() {
    // 무체결 종목도 정상 응답이면 봉 시각이나 가격 변화와 관계없이 확인 시각을 갱신한다.
    lastCheck = new Date();
    pause();
    resume();
  }

  function finish() {
    if (warning && button.hidden) show(warning);
  }

  window.addEventListener("pagehide", pause);
  return { confirmed, pause, resume, finish };
}

// 무체결 구간을 시간으로 추정하지 않고 마지막 봉이 최신 페이지에 포함되는지 확인한다.
async function fetchCandleUpdate(lastTime, fetchLatest, isCurrent) {
  const time = bar => bar.timestamp ?? bar.time;
  let bars = await fetchLatest(2);
  if (!isCurrent()) return;
  if (!bars.length || !Number.isFinite(time(bars.at(-1))) || time(bars.at(-1)) < lastTime) {
    throw new Error("Missing latest candle");
  }
  if (time(bars[0]) > lastTime) {
    // 빈 응답이나 이전 시점의 응답으로 화면을 교체하지 않는다.
    const page = await fetchLatest(pageSize);
    if (!isCurrent()) return;
    if (!page.length || !Number.isFinite(time(page.at(-1))) || time(page.at(-1)) < time(bars.at(-1)) ||
        (Number.isFinite(lastTime) && page.length < pageSize && time(page[0]) > lastTime)) {
      throw new Error("Incomplete candle page");
    }
    bars = page;
  }
  if (time(bars[0]) > lastTime) return { bars, replace: true };
  return { bars: bars.filter(bar => time(bar) >= lastTime), replace: false };
}
