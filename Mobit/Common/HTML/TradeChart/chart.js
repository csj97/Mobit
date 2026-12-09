const periods = {
  "15": { multiplier: 15, timespan: "minute", text: "15m" },
  "60": { multiplier: 1, timespan: "hour", text: "1h" },
  "240": { multiplier: 4, timespan: "hour", text: "4h" },
  "1D": { multiplier: 1, timespan: "day", text: "1D" },
  "1W": { multiplier: 1, timespan: "week", text: "1W" },
  "1M": { multiplier: 1, timespan: "month", text: "1M" }
};
const pageSize = 200;
const refreshDelay = 5000;
const statusBox = document.querySelector("#status");
let settings;
let chart;
let starting = false;
let refreshTimer;
let refreshing = false;
let oldest;
let latest;
let updateBar;
let historyFailed = false;

document.documentElement.classList.toggle("can-expand", Boolean(document.fullscreenEnabled || document.webkitFullscreenEnabled));

function showStatus(message) {
  statusBox.hidden = !message;
  statusBox.querySelector("span").textContent = message || "";
  statusBox.querySelector("button").textContent = settings.retry;
}
statusBox.querySelector("button").onclick = () => location.reload();

async function fetchPage(count, before) {
  const json = await window.webkit.messageHandlers.candles.postMessage({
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
  if (!settings.active || refreshing) return;
  refreshing = true;
  try {
    // 재접속 중 지난 봉도 마지막으로 그린 봉부터 시간순으로 보완한다.
    let bars = await fetchPage(2);
    while (bars.length && bars[0].timestamp > latest && settings.active) {
      const older = await fetchPage(pageSize, bars[0].timestamp);
      if (!older.length) break;
      bars = older.concat(bars);
    }
    if (!settings.active) return;
    for (const bar of bars) {
      if (bar.timestamp < latest) continue;
      updateBar(bar);
      latest = bar.timestamp;
    }
    if (!historyFailed) showStatus();
  } catch {
    if (settings.active) showStatus(settings.error);
  } finally {
    refreshing = false;
    scheduleRefresh();
  }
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
      try {
        const older = await fetchPage(pageSize, oldest);
        if (older.length) oldest = older[0].timestamp;
        return older;
      } catch {
        historyFailed = true;
        showStatus(settings.error);
        return [];
      }
    },
    subscribe(symbol, period, callback) {
      if (layout) {
        restoreChartLayout(chartEngine(), layout, settings.interval);
        layout = null;
      }
      updateBar = callback;
      scheduleRefresh();
    },
    unsubscribe() {
      clearTimeout(refreshTimer);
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
    chart = new klinechartspro.KLineChartPro({
      container: document.getElementById("chart"),
      symbol: {
        ticker: settings.symbol, shortName: settings.symbol,
        pricePrecision: price >= 1000 ? 0 : 8, volumePrecision: 8
      },
      period: periods[settings.interval], periods: [],
      mainIndicators: layout.indicators.filter(item => item.main).map(item => item.name),
      subIndicators: layout.indicators.filter(item => !item.main).map(item => item.name),
      drawingBarVisible: false,
      theme: settings.theme, locale: settings.locale, timezone: "Asia/Seoul",
      watermark: "", styles: marketStyles(), datafeed: makeDatafeed(bars, layout)
    });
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
  if (!next.active) {
    clearTimeout(refreshTimer);
    return;
  }
  if (!chart) {
    if (!starting) startChart();
    return;
  }
  if (previous.theme !== next.theme || previous.rise !== next.rise || previous.fall !== next.fall) {
    chart.setTheme(next.theme);
    chart.setStyles(marketStyles());
  }
  if (!previous.active) {
    window.dispatchEvent(new Event("resize"));
    scheduleRefresh(0);
  }
};
