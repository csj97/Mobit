const periods = {
  "1": { multiplier: 1, timespan: "minute", text: "1m" },
  "3": { multiplier: 3, timespan: "minute", text: "3m" },
  "5": { multiplier: 5, timespan: "minute", text: "5m" },
  "10": { multiplier: 10, timespan: "minute", text: "10m" },
  "15": { multiplier: 15, timespan: "minute", text: "15m" },
  "30": { multiplier: 30, timespan: "minute", text: "30m" },
  "60": { multiplier: 1, timespan: "hour", text: "1h" },
  "240": { multiplier: 4, timespan: "hour", text: "4h" },
  "1D": { multiplier: 1, timespan: "day", text: "1D" },
  "1W": { multiplier: 1, timespan: "week", text: "1W" },
  "1M": { multiplier: 1, timespan: "month", text: "1M" }
};
const statusBox = document.querySelector("#status");
const candleStatus = createCandleStatus("#chart .klinecharts-pro-period-bar", refreshLatest);
let settings;
let chart;
let starting = false;
let refreshTimer;
let refreshing = false;
let oldest;
let latest;
let updateBar;
let restorePreferences;
let historyFailed = false;
let loadingHistory = false;

function bindFullScreen() {
  // Pro 0.1.1의 마지막 도구는 브라우저 전체화면 대신 앱의 모달을 연다.
  const button = document.querySelector("#chart .klinecharts-pro-period-bar > .tools:last-child");
  if (!button) return;
  button.id = "chart-fullscreen";
  button.setAttribute("role", "button");
  button.setAttribute("aria-label", button.textContent);
  button.tabIndex = 0;
  button.addEventListener("click", event => {
    event.stopImmediatePropagation();
    if (!settings.active || settings.fullScreen) return;
    window.webkit.messageHandlers.tradeChart.postMessage({ action: "fullScreen", interval: settings.interval })
      .catch(() => showStatus(settings.error));
  }, true);
  button.addEventListener("keydown", event => {
    if (event.key === "Enter" || event.key === " ") {
      event.preventDefault();
      button.click();
    }
  });
}

function showStatus(message) {
  statusBox.hidden = !message;
  statusBox.querySelector("span").textContent = message || "";
  statusBox.querySelector("button").textContent = settings.retry;
}
statusBox.querySelector("button").onclick = () => location.reload();

async function fetchPage(count, before) {
  const json = await window.webkit.messageHandlers.tradeChart.postMessage({
    action: "candles",
    interval: settings.interval, count, before: before ?? null
  });
  return JSON.parse(json).filter(bar => before == null || bar.timestamp < before);
}

function scheduleRefresh(delay = refreshDelay) {
  clearTimeout(refreshTimer);
  if (settings.active && updateBar && !refreshing) {
    refreshTimer = setTimeout(refreshLatest, delay);
  }
}

async function refreshLatest() {
  if (!settings.active || !updateBar || refreshing) return;
  clearTimeout(refreshTimer);
  refreshing = true;
  try {
    const callback = updateBar;
    const isCurrent = () => settings.active && callback === updateBar;
    const update = await fetchCandleUpdate(latest, fetchPage, isCurrent);
    if (!update || !isCurrent()) return;
    if (update.replace) {
      // Pro가 이전 범위의 과거 봉을 추가하는 동안에는 다음 갱신에서 교체한다.
      if (loadingHistory) {
        candleStatus.finish();
        return;
      }
      oldest = update.bars[0].timestamp;
      chartEngine().applyNewData(update.bars, true);
      historyFailed = false;
    } else {
      for (const bar of update.bars) callback(bar);
    }
    latest = update.bars.at(-1).timestamp;
    candleStatus.confirmed();
    if (!historyFailed) showStatus();
  } catch {
    // 최신 봉은 자동 재시도를 유지하고 지연 기준을 넘긴 경우에만 안내한다.
    candleStatus.finish();
  } finally {
    refreshing = false;
    scheduleRefresh();
  }
}

// 9.8.12의 터치 경로에는 마우스 드래그의 가격축 배율 계산이 빠져 있다.
function bindChartAxisTouch(engine) {
  const root = engine.getDom();
  const candlePane = engine.getDom("candle_pane");
  if (!root || !candlePane || !engine.getDrawPaneById || !engine.adjustPaneViewport) return;

  const store = engine.getChartStore();
  const overlays = store.getOverlayStore();
  const zoomLimit = 20;
  let drag = null;
  function cancelDrag() { drag = null; }

  // 거래량 지표를 다시 추가하면 패널 ID가 달라지므로 터치한 시점에 찾는다.
  function touchedPane(target) {
    if (candlePane.contains(target)) return "candle_pane";
    for (const [id, indicators] of engine.getIndicatorByPaneId()) {
      if (indicators.has("VOL") && engine.getDom(id, "yAxis")?.contains(target)) return id;
    }
  }

  root.addEventListener("touchstart", event => {
    cancelDrag();
    if (!settings.active || event.touches.length !== 1) return;
    const paneId = touchedPane(event.target);
    if (!paneId) return;
    const axis = engine.getDrawPaneById(paneId)?.getAxisComponent?.();
    const axisView = engine.getDom(paneId, "yAxis");
    if (!axisView || !axis?.setRange || !axis.getScrollZoomEnabled()) return;
    const zoom = axisView.contains(event.target);
    // 본문은 수동 배율에서만 이동하며 작도와 십자선 조작이 우선이다.
    if (!zoom && (axis.getAutoCalcTickFlag() || overlays.isDrawing() || event.target.closest("button"))) return;
    const touch = event.touches[0];
    const { from, to, range } = axis.getRange();
    const height = axisView.clientHeight;
    if (height && range > 0) {
      drag = {
        axis, axisView, volume: paneId !== "candle_pane",
        zoom, height, range, started: false, center: (from + to) / 2, x: touch.clientX, y: touch.clientY,
        autoRange: zoom ? axis.calcRange().range : range
      };
    }
  }, { passive: true });

  root.addEventListener("touchmove", event => {
    if (!drag) return;
    if (!settings.active || event.touches.length !== 1 || drag.axisView.clientHeight !== drag.height) return cancelDrag();
    const { axis } = drag;
    const touch = event.touches[0];
    const dy = touch.clientY - drag.y;
    // 엔진의 5px 탭 허용 범위를 벗어난 첫 방향으로만 드래그를 판정한다.
    if (!drag.started) {
      const dx = Math.abs(touch.clientX - drag.x);
      if (dx + Math.abs(dy) < 5) return;
      if (dx > Math.abs(dy)) return cancelDrag();
      drag.started = true;
    }
    let { range, center } = drag;
    if (drag.zoom) {
      // 차트 높이의 절반을 움직이면 두 배로 확대하거나 축소한다.
      const next = range * 2 ** (2 * dy / drag.height);
      range = Math.max(drag.autoRange / zoomLimit, Math.min(drag.autoRange * zoomLimit, next));
      // 거래량은 0의 화면 위치를 유지한 채 막대 높이만 조절한다.
      if (drag.volume) center *= range / drag.range;
    } else {
      if (overlays.getPressedInstanceInfo().instance || overlays.isDrawing() ||
          store.getTooltipStore().getCrosshair().paneId) return cancelDrag();
      center += (axis.isReverse() ? -dy : dy) * range / drag.height;
    }
    const from = center - range / 2;
    const to = center + range / 2;
    const realFrom = axis.convertToRealValue(from);
    const realTo = axis.convertToRealValue(to);
    if (!Number.isFinite(realTo - realFrom) || realTo <= realFrom) return;
    axis.setRange({ from, to, range, realFrom, realTo, realRange: realTo - realFrom });
    engine.adjustPaneViewport(false, true, true, true);
  }, { passive: true });
  root.addEventListener("touchend", cancelDrag);
  root.addEventListener("touchcancel", cancelDrag);
}

function makeDatafeed(initial, layout) {
  return {
    searchSymbols: async () => [],
    async getHistoryKLineData() {
      if (initial) {
        const firstPage = initial;
        initial = null;
        return firstPage;
      }
      loadingHistory = true;
      try {
        const older = await fetchPage(pageSize, oldest);
        if (older.length) oldest = older[0].timestamp;
        return older;
      } catch {
        historyFailed = true;
        showStatus(settings.error);
        return [];
      } finally {
        loadingHistory = false;
      }
    },
    subscribe(symbol, period, callback) {
      if (layout) {
        const engine = chartEngine();
        restorePreferences = bindChartPreferences(engine, settings.interval);
        restoreChartLayout(engine, layout, settings.interval);
        bindChartAxisTouch(engine);
        // 웹뷰를 새 뷰 컨트롤러로 옮기거나 다시 붙일 때 실제 차트 영역을 기준으로 갱신한다.
        new ResizeObserver(() => engine.resize()).observe(document.querySelector("#chart .klinecharts-pro-widget"));
        if (settings.labels) mountPortfolio(engine, layout.visibility);
        layout = null;
      }
      updateBar = callback;
      candleStatus.confirmed();
      scheduleRefresh();
    },
    unsubscribe() {
      clearTimeout(refreshTimer);
      candleStatus.pause();
      updateBar = null;
    }
  };
}

function marketStyles() {
  const bar = {
    upColor: settings.rise, upBorderColor: settings.rise, upWickColor: settings.rise,
    downColor: settings.fall, downBorderColor: settings.fall, downWickColor: settings.fall
  };
  return {
    candle: { bar, tooltip: { showRule: "follow_cross", showType: "rect" }, priceMark: { last: { upColor: settings.rise, downColor: settings.fall } } },
    indicator: { tooltip: { showRule: "follow_cross" }, bars: [{ upColor: settings.rise, downColor: settings.fall, noChangeColor: "#888888" }] }
  };
}

async function startChart() {
  starting = true;
  try {
    const [bars, layout] = await Promise.all([fetchPage(pageSize), loadChartLayout(settings.interval)]);
    if (!settings.active) return;
    if (!bars.length) {
      showStatus(settings.empty);
      return;
    }
    oldest = bars[0].timestamp;
    latest = bars[bars.length - 1].timestamp;
    const price = bars[bars.length - 1].close;
    const selected = layout.indicators.filter(item => item.selected !== false);
    chart = new klinechartspro.KLineChartPro({
      container: document.getElementById("chart"),
      symbol: {
        ticker: settings.symbol, shortName: settings.symbol,
        pricePrecision: price >= 1000 ? 0 : 8, volumePrecision: 8
      },
      period: periods[settings.interval], periods: [],
      mainIndicators: selected.filter(item => item.main).map(item => item.name),
      subIndicators: selected.filter(item => !item.main).map(item => item.name),
      drawingBarVisible: false,
      theme: settings.theme, locale: settings.locale, timezone: "Asia/Seoul",
      watermark: "", styles: marketStyles(), datafeed: makeDatafeed(bars, layout)
    });
    bindFullScreen();
    showStatus();
  } catch {
    if (settings.active) showStatus(settings.error);
  } finally {
    starting = false;
  }
}

window.updateChart = function(next) {
  const previous = settings;
  settings = next;
  document.documentElement.lang = next.locale;
  document.documentElement.style.colorScheme = next.theme;
  document.documentElement.dataset.theme = next.theme;
  document.documentElement.classList.toggle("expanded", next.fullScreen);
  if (next.labels) updatePortfolioTheme(next);
  // 비활성 탭에서도 테마가 바뀔 수 있으므로 마지막 요청 대신 실제 차트 테마와 비교한다.
  const themeChanged = chart && (chart.getTheme() !== next.theme || previous.rise !== next.rise || previous.fall !== next.fall);
  if (themeChanged) {
    chart.setTheme(next.theme);
    // Pro의 setStyles는 현재 캔들 유형까지 기본값으로 기록한다.
    chartEngine().setStyles(marketStyles());
  }
  if (themeChanged || !previous?.active) restorePreferences?.(next.chartPreferences);
  if (!next.active) {
    document.getElementById("indicator-editor").close();
    clearTimeout(refreshTimer);
    candleStatus.pause();
    return;
  }
  if (!chart) {
    if (!starting) startChart();
    return;
  }
  if (!previous.active) {
    window.dispatchEvent(new Event("resize"));
    candleStatus.resume();
    scheduleRefresh(0);
  }
};
