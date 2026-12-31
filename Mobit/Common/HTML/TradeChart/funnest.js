"use strict";

const container = document.getElementById("chart");
const statusBox = document.getElementById("status");
const bridge = window.webkit.messageHandlers.tradeChart;
const candleStatus = createCandleStatus("#chart .fnc-toolbar", () => subscription?.refresh());
let settings;
let widget;
let starting = false;
let subscription;
let lastLayout;
let lastIndicators;
let lastPreferences;

function showError(message) {
  statusBox.querySelector("p").textContent = message;
  statusBox.querySelector("button").textContent = settings.retry;
  statusBox.hidden = false;
}

async function fetchBars(interval, count, before) {
  const request = { action: "candles", interval, count, before: before ?? null };
  // 2초마다 갱신하는 최신 봉은 제외하고, 현재 봉 목록보다 앞선 요청만 prefetch로 구분한다.
  if (settings.logCandles && interval === settings.interval && (before != null || !widget)) {
    const chart = widget?.chart;
    const oldest = chart?.currentResolution === interval ? chart.bars[0]?.time : null;
    if (oldest == null) request.phase = "initial";
    else if (before === oldest) request.phase = "prefetch";
  }
  const json = await bridge.postMessage(request);
  return JSON.parse(json).map(({ timestamp, ...bar }) => ({ time: timestamp, ...bar }));
}

// 요청이 취소되거나 중복 봉이 제거될 수 있으므로 엔진이 실제로 보유한 수를 기록한다.
function logCandlePages(chart) {
  let previous;
  chart.on("dataChange", () => {
    const interval = chart.currentResolution;
    const oldest = chart.bars[0]?.time;
    if (!oldest || (previous?.interval === interval && previous.oldest === oldest)) return;
    previous = { interval, oldest };
    bridge.postMessage({ action: "candlesApplied", interval, total: chart.bars.length });
  });
}

// 캔들 전용 API에서만 갱신한다. 이전 요청이 끝난 뒤 다음 조회를 예약한다.
function subscribeBars(info, interval, onBar, _onResetCache, onConnection) {
  let timer;
  let fetching = false;
  const current = { pause, refresh };
  subscription = current;
  const isCurrent = () => settings.active && subscription === current && !widget.chart.replay.active;

  function pause() {
    clearTimeout(timer);
    candleStatus.pause();
  }

  async function refresh() {
    clearTimeout(timer);
    if (!settings.active || fetching || subscription !== current) return;
    fetching = true;
    try {
      // 과거 재생 중인 차트를 실시간 데이터로 덮어쓰지 않는다.
      if (!isCurrent()) return;
      const update = await fetchCandleUpdate(
        widget.chart.bars.at(-1)?.time ?? -Infinity,
        count => fetchBars(interval, count),
        isCurrent
      );
      if (!update || !isCurrent()) return;
      if (update.replace) {
        widget.chart.setData(update.bars);
      } else {
        for (const bar of update.bars) onBar(bar);
      }
      candleStatus.confirmed();
      onConnection?.({ status: "connected" });
    } catch {
      if (isCurrent()) onConnection?.({ status: "reconnecting" });
    } finally {
      fetching = false;
      if (isCurrent()) {
        candleStatus.finish();
        timer = setTimeout(refresh, refreshDelay);
      }
    }
  }

  candleStatus.confirmed();
  if (settings.active) timer = setTimeout(refresh, refreshDelay);
  return () => {
    if (subscription !== current) return;
    pause();
    subscription = null;
  };
}

function makeDatafeed(initial, firstInterval) {
  const precision = initial.at(-1).close >= 1000 ? 0 : 8;
  return {
    async resolveSymbol(symbol) {
      return {
        symbol, name: symbol, exchange: settings.exchange, type: "crypto",
        timezone: "Asia/Seoul", session: "24x7", supportedResolutions: settings.intervals,
        pricePrecision: precision, tickSize: 10 ** -precision, volumePrecision: 8
      };
    },
    async getBars(info, interval, { to, countBack }) {
      const count = Math.min(countBack || pageSize, pageSize);
      // 엔진의 to는 포함 경계이고 거래소의 to는 제외 경계다.
      const before = Math.floor(to / 1000) * 1000 + 1000;
      let bars;
      if (initial && interval === firstInterval) {
        bars = initial;
        initial = null;
      } else {
        try {
          bars = await fetchBars(interval, count, before);
        } catch (error) {
          if (settings.active && interval === settings.interval && !subscription) showError(settings.error);
          throw error;
        }
      }
      if (!bars.length && interval === settings.interval && !subscription) showError(settings.empty);
      return { bars: bars.filter(bar => bar.time <= to), noMoreData: bars.length < count };
    },
    subscribeBars
  };
}

function saveIndicators(indicators) {
  const shared = JSON.stringify(indicators);
  if (shared === lastIndicators) return;
  lastIndicators = shared;
  bridge.postMessage({ action: "saveIndicators", layout: shared }).catch(() => {
    if (lastIndicators === shared) lastIndicators = null;
    console.warn("Funnest indicator save failed");
  });
}

// 화면 배율·스크롤 위치·패널 높이는 제외하고 설정 메뉴의 값만 공유한다.
function chartPreferences({ chartType, settings, defaultsRev }) {
  return { chartType, settings, defaultsRev };
}

function savePreferences(state) {
  const preferences = JSON.stringify(chartPreferences(state));
  if (preferences === lastPreferences) return;
  lastPreferences = preferences;
  bridge.postMessage({ action: "savePreferences", preferences }).catch(() => {
    if (lastPreferences === preferences) lastPreferences = null;
    console.warn("Funnest preferences save failed");
  });
}

function saveLayout() {
  if (!widget?.chart.currentResolution || lastIndicators === undefined) return;
  const state = widget.save();
  savePreferences(state);
  const { indicators, version, drawings } = state;
  saveIndicators(indicators);
  const layout = JSON.stringify({ version, drawings });
  if (layout === lastLayout) return;
  lastLayout = layout;
  bridge.postMessage({ action: "save", layout }).catch(() => {
    if (lastLayout === layout) lastLayout = null;
    console.warn("Funnest layout save failed");
  });
}

function validIndicators(items) {
  return Array.isArray(items) && items.every(item => item?.type && item.params);
}

function readLayout(json, validate = value => value && typeof value === "object" && !Array.isArray(value)) {
  if (json == null) return null;
  try {
    const value = JSON.parse(json);
    if (validate(value)) return value;
  } catch {
    console.warn("Invalid Funnest layout");
  }
  return null;
}

async function restoreLayout(saved) {
  const market = readLayout(saved);
  const shared = readLayout(settings.sharedIndicators, validIndicators);
  const preferences = readLayout(settings.chartPreferences);
  // 처음 연 기존 종목의 설정만 공통값으로 옮기고, 저장된 빈 지표 목록도 우선한다.
  const initial = widget.save();
  const source = preferences ?? (market?.settings || market?.chartType ? market : initial);
  const indicators = shared ?? (validIndicators(market?.indicators) ? market.indicators : initial.indicators);
  try {
    await widget.chart.load({
      ...initial, ...chartPreferences(source), indicators, drawings: market?.drawings ?? {}
    }, { symbol: false });
  } catch {
    console.warn("Funnest layout restore failed");
    if (shared !== null) widget.chart.setIndicators(shared);
  }
  const current = widget.save();
  if (settings.sharedIndicators == null && current.indicators.length) saveIndicators(current.indicators);
  else lastIndicators = JSON.stringify(current.indicators);
  if (source === market) savePreferences(current);
  else lastPreferences = JSON.stringify(chartPreferences(current));
}

async function startChart() {
  if (starting) return;
  starting = true;
  const interval = settings.interval;
  try {
    const [bars, saved] = await Promise.all([
      fetchBars(interval, pageSize), bridge.postMessage({ action: "load" }),
      document.fonts.ready
    ]);
    if (!settings.active || interval !== settings.interval) return;
    if (!bars.length) {
      showError(settings.empty);
      return;
    }
    widget = Funnest.createTradingChart(container, {
      datafeed: makeDatafeed(bars, interval), symbol: settings.symbol, resolution: interval,
      locale: settings.locale === "ko-KR" ? "ko" : "en", displayTimezone: "Asia/Seoul",
      colorScheme: settings.theme,
      theme: { up: settings.rise, down: settings.fall, fontFamily: "MobitChart, -apple-system, sans-serif" },
      searchHotkey: false, symbolLogo: false, legendValues: "crosshair",
      historyBatchSize: pageSize, pauseWhenHidden: false, attribution: true
    });
    if (settings.logCandles) logCandlePages(widget.chart);
    widget.chart.on("replayChange", ({ active }) => {
      if (active) subscription?.pause();
      else if (settings.active && subscription) {
        candleStatus.resume();
        subscription.refresh();
      }
    });
    await restoreLayout(saved);
    widget.chart.on("stateChange", saveLayout);
    if (settings.labels) mountPortfolio(widget);
  } catch {
    if (settings.active && interval === settings.interval) showError(settings.error);
  } finally {
    starting = false;
    if (!widget && settings.active && interval !== settings.interval) startChart();
  }
}

window.updateChart = function(next) {
  const previous = settings;
  settings = next;
  if (next.labels) updatePortfolioTheme(next);
  document.documentElement.lang = next.locale;
  document.documentElement.style.colorScheme = next.theme;
  document.documentElement.dataset.theme = next.theme;
  document.documentElement.classList.toggle("expanded", next.fullScreen);
  if (!next.active) {
    subscription?.pause();
    saveLayout();
    return;
  }
  if (!widget) {
    statusBox.hidden = true;
    startChart();
    return;
  }
  // 다른 종목에서 변경한 설정만 반영하고 현재 작도와 확대 위치는 유지한다.
  if (!previous.active && next.chartPreferences !== lastPreferences) {
    const preferences = readLayout(next.chartPreferences);
    if (preferences?.settings && preferences.chartType) {
      widget.chart.setSettings(preferences.settings);
      widget.chart.setChartType(preferences.chartType);
      lastPreferences = JSON.stringify(chartPreferences(widget.save()));
    }
  }
  if (!previous.active && next.sharedIndicators !== lastIndicators) {
    const shared = readLayout(next.sharedIndicators, validIndicators);
    if (shared !== null) {
      widget.chart.setIndicators(shared);
      lastIndicators = JSON.stringify(widget.chart.getIndicators());
    }
  }
  widget.setColorScheme(next.theme);
  widget.setTheme({ up: next.rise, down: next.fall });
  if (previous.interval !== next.interval || (!previous.active && !subscription)) {
    statusBox.hidden = true;
    widget.setSymbol(next.symbol, next.interval);
  } else if (!previous.active && !widget.chart.replay.active) {
    candleStatus.resume();
    subscription.refresh();
  }
};

// iPhone에서는 같은 웹뷰를 상위 뷰 컨트롤러로 옮겨 차트 상태를 유지한다.
container.addEventListener("click", event => {
  if (!event.target.closest(".fnc-btn-fullscreen")) return;
  event.preventDefault();
  event.stopPropagation();
  bridge.postMessage({ action: "fullScreen" });
}, true);
statusBox.querySelector("button").onclick = () => location.reload();
window.addEventListener("pagehide", () => {
  saveLayout();
  widget?.destroy();
  widget = null;
});
