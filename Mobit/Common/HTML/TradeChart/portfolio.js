"use strict";

// 계좌 데이터는 사용자 작도 목록과 분리하고, 차트 문서가 닫히면 함께 폐기한다.
const portfolio = { trades: [], position: null };
let renderPortfolio;

window.updatePortfolio = (field, value) => {
  if (!settings?.active || !settings.labels) return;
  const previous = portfolio[field];
  portfolio[field] = value;
  // 시세만 바뀐 경우 마커를 교체하지 않아 진행 중인 터치를 보존한다.
  const metricsOnly = field === "position" && previous && value &&
    previous.entry.value === value.entry.value && previous.liquidation?.value === value.liquidation?.value &&
    previous.side === value.side && previous.direction === value.direction;
  renderPortfolio?.(metricsOnly);
};

function updatePortfolioTheme(next) {
  if (!next.active) {
    document.getElementById("trade-dialog").close();
    document.getElementById("trade-options").replaceChildren();
    portfolio.trades = [];
    portfolio.position = null;
  }
  renderPortfolio?.();
}

// 체결이 없는 구간은 인접 봉에 합치지 않는다. 월봉의 길이는 시작일에 따라 달라진다.
function candleEnd(start, interval) {
  switch (interval) {
    case "1M": {
      const date = new Date(start);
      return date.setUTCMonth(date.getUTCMonth() + 1);
    }
    case "1W": return start + 7 * 86400000;
    case "1D": return start + 86400000;
    default: return start + Number(interval) * 60000;
  }
}

// Funnest는 직전 봉에 체결을 배치하므로, 거래가 없는 구간과 아직 없는 새 봉은 제외한다.
function executionMarkers(bars, interval, visibility) {
  if (!bars.length || (!visibility.buy && !visibility.sell)) return [];
  const markers = [];
  let i = 0;
  for (const trade of portfolio.trades) {
    const side = trade.buy ? "buy" : "sell";
    if (!visibility[side] || trade.time < bars[0].time) continue;
    while (i + 1 < bars.length && bars[i + 1].time <= trade.time) i++;
    if (trade.time < candleEnd(bars[i].time, interval)) {
      markers.push({ time: trade.time, side, price: trade.fillPrice, quantity: trade.fillQuantity });
    }
  }
  return markers;
}

function mountPortfolio({ chart, slots }) {
  const { labels, futures, symbol, visibility: saved } = settings;
  const [asset, currency] = symbol.split("/");
  const names = { ...labels, rate: futures ? labels.roe : labels.rate };
  const visibility = futures ? { entry: true, liquidation: true } : { buy: true, sell: true, average: true };
  Object.assign(visibility, { pnl: false, rate: false, quantity: false });
  for (const key of Object.keys(visibility)) {
    if (typeof saved?.[key] === "boolean") visibility[key] = saved[key];
  }

  const bar = document.getElementById("trade-bar");
  const summary = document.getElementById("trade-summary");
  const metrics = document.getElementById("trade-metrics");
  const dialog = document.getElementById("trade-dialog");
  const options = document.getElementById("trade-options");
  const title = document.getElementById("trade-title");
  slots.footer.append(bar, dialog);
  bar.hidden = false;
  bar.querySelector("button").textContent = labels.display;
  bar.querySelector("button").onclick = showOptions;
  dialog.querySelector("button").textContent = labels.close;
  dialog.querySelector("button").onclick = () => dialog.close();

  function showOptions() {
    title.textContent = labels.display;
    options.replaceChildren();
    for (const key of Object.keys(visibility)) {
      const row = document.createElement("label");
      const toggle = document.createElement("input");
      toggle.type = "checkbox";
      toggle.name = key;
      toggle.checked = visibility[key];
      toggle.onchange = async () => {
        visibility[key] = toggle.checked;
        renderPortfolio();
        try {
          await bridge.postMessage({ action: "visibility", visibility });
        } catch {
          toggle.checked = !toggle.checked;
          visibility[key] = toggle.checked;
          renderPortfolio();
          title.textContent = settings.error;
        }
      };
      row.append(names[key], toggle);
      options.append(row);
    }
    dialog.showModal();
  }

  const clock = new Intl.DateTimeFormat(settings.locale, {
    timeZone: "Asia/Seoul", year: "numeric", month: "2-digit", day: "2-digit",
    hour: "2-digit", minute: "2-digit", second: "2-digit", hourCycle: "h23"
  });
  function showTrades(trades) {
    title.textContent = trades[0].buy ? labels.buy : labels.sell;
    options.replaceChildren();
    for (const trade of trades) {
      const row = document.createElement("div");
      row.textContent = clock.format(trade.time) + " KST\n" +
        labels.price + " " + trade.price + " " + currency + " · " +
        labels.filled + " " + trade.quantity + " " + asset;
      options.append(row);
    }
    dialog.showModal();
    dialog.scrollTop = 0;
  }

  function renderMetrics() {
    const position = chart.replay.active ? null : portfolio.position;
    const items = [];
    for (const key of ["pnl", "rate", "quantity"]) {
      if (!position || !visibility[key]) continue;
      const unit = key === "quantity" ? asset : key === "pnl" ? currency : "";
      const item = document.createElement("span");
      item.className = key;
      item.textContent = names[key] + " " + (position[key] == null ? "—" : position[key] + " " + unit);
      items.push(item);
    }
    metrics.replaceChildren(...items);
  }

  function renderSummary() {
    const items = [];
    for (const key of ["buy", "sell", "average", "entry", "liquidation"]) {
      if (!visibility[key]) continue;
      const fills = key === "buy" || key === "sell";
      const item = document.createElement(fills ? "button" : "span");
      item.className = key;
      item.textContent = names[key];
      if (fills) {
        item.disabled = !portfolio.trades.some(trade => trade.buy === (key === "buy"));
        item.setAttribute("aria-haspopup", "dialog");
        item.onclick = () => showTrades(portfolio.trades.filter(trade => trade.buy === (key === "buy")).reverse());
      }
      items.push(item);
    }
    summary.replaceChildren(...items);
  }

  // 원장에 기록한 값은 차트의 마지막 체결가나 자체 손익 계산으로 대체하지 않는다.
  const colors = {};
  const levels = chart.addOverlay({
    render({ painter, coords, palette }) {
      const position = portfolio.position;
      const { height, plotWidth } = coords;
      if (!position || chart.replay.active || height < 24 || plotWidth < 12) return;
      const lines = [];
      for (const key of futures ? ["entry", "liquidation"] : ["average"]) {
        const level = key === "liquidation" ? position.liquidation : position.entry;
        if (!visibility[key] || !level) continue;
        const y = coords.priceToY(level.value);
        if (Number.isFinite(y)) lines.push({ key, level, y });
      }
      // 축 밖의 가격은 화살표로 구분하고, 고배율로 가까워진 두 라벨은 분리한다.
      lines.sort((a, b) => a.y - b.y);
      const last = chart.bars.at(-1);
      const currentY = last && chart.settings.lastPriceLine ? coords.priceToY(last.close) : NaN;
      let minimum = height > 100 ? 36 : 12;
      lines.forEach(({ key, level, y }, index) => {
        const color = colors[key];
        const edge = y < 0 ? "↑ " : y > height ? "↓ " : "";
        const name = (key === "entry" ? position.side + " · " : "") + names[key];
        const label = [
          { text: name, fg: color, bg: palette.background, border: color, padding: 5 },
          { text: edge + level.text, fg: settings.theme === "dark" && key !== "entry" ? "#111" : "#fff", bg: color, padding: 5 }
        ];
        const bottom = height - 12 - (lines.length - index - 1) * 23;
        let top = Math.max(minimum, Math.min(y, bottom));
        // Funnest가 맨 마지막에 그리는 현재가 점선이 가격 숫자를 관통하지 않도록 한다.
        if (Math.abs(top - currentY) < 12) {
          if (currentY + 14 <= bottom) top = currentY + 14;
          else if (currentY - 14 >= minimum) top = currentY - 14;
        }
        minimum = top + 23;
        if (!edge) painter.line(0, y, plotWidth, y, color, 1, [4, 3]);
        // 가격축과 캔들 위의 최근 체결을 가리지 않게 왼쪽에 배치한다.
        painter.ctx.font = "bold 11px MobitChart, -apple-system, sans-serif";
        const width = painter.pillWidth(label);
        painter.ctx.save();
        painter.ctx.translate(5, top);
        painter.ctx.scale(Math.min(1, (plotWidth - 6) / width), 1);
        painter.pill(label, 0, 0);
        painter.ctx.restore();
      });
    }
  });

  let range;
  function refreshMarkers(force) {
    if (futures) return;
    const bars = chart.bars;
    const interval = chart.currentResolution;
    const next = [interval, bars.length, bars[0]?.time, bars.at(-1)?.time].join("/");
    if (!force && next === range) return;
    range = next;
    chart.setExecutions(chart.replay.active ? [] : executionMarkers(bars, interval, visibility));
  }

  // 현재 봉 안에서 가격만 바뀌면 체결 내역은 다시 순회하지 않는다.
  if (!futures) {
    chart.setTradingLabels({ marker: "letter" });
    chart.on("dataChange", () => refreshMarkers(false));
    chart.on("symbolChange", () => refreshMarkers(true));
  }
  // 과거 봉 재생 중에는 현재 포지션을 과거 시점의 포지션처럼 보이지 않게 한다.
  let replaying = false;
  chart.on("replayChange", ({ active }) => {
    if (replaying === active) return;
    replaying = active;
    renderPortfolio();
  });
  renderPortfolio = metricsOnly => {
    renderMetrics();
    if (metricsOnly) return;
    const dark = settings.theme === "dark";
    colors.buy = settings.rise;
    colors.sell = settings.fall;
    colors.entry = portfolio.position?.direction === "short" ? colors.sell : colors.buy;
    colors.average = dark ? "#a990ff" : "#6841c9";
    colors.liquidation = dark ? "#ffab56" : "#ae5000";
    for (const [key, color] of Object.entries(colors)) bar.style.setProperty("--" + key, color);
    renderSummary();
    refreshMarkers(true);
    levels.redraw();
  };
  renderPortfolio();
}
