// 계좌 데이터는 사용자 작도 목록과 분리하고, 차트 문서가 닫히면 함께 폐기한다.
const portfolio = { trades: [], position: null };
let renderPortfolio;

window.updatePortfolio = (field, value) => {
  const previous = portfolio[field];
  portfolio[field] = value;
  // 시세만 바뀐 경우 마커를 교체하지 않아 진행 중인 터치를 보존한다.
  const metricsOnly = field === "position" && previous && value &&
    previous.entry.value === value.entry.value && previous.liquidation?.value === value.liquidation?.value &&
    previous.side === value.side && previous.direction === value.direction;
  renderPortfolio?.(metricsOnly);
};

function updatePortfolioTheme(next) {
  const root = document.documentElement;
  root.style.setProperty("--buy", next.rise);
  root.style.setProperty("--sell", next.fall);
  if (!next.active) {
    document.getElementById("trade-dialog").close();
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

function visibleExecutions(engine, visibility) {
  const { from, to } = engine.getVisibleRange();
  const bars = engine.getDataList();
  const trades = portfolio.trades;
  const groups = [];
  if (!bars[from] || !trades.length || (!visibility.buy && !visibility.sell)) return groups;
  // 오래된 내역을 스크롤할 때도 현재 보이는 첫 봉부터 탐색한다.
  let low = 0, high = trades.length;
  while (low < high) {
    const mid = Math.floor((low + high) / 2);
    if (trades[mid].time < bars[from].timestamp) low = mid + 1;
    else high = mid;
  }
  for (let i = from; i < to && bars[i] && low < trades.length; i++) {
    const bar = bars[i];
    const end = Math.min(candleEnd(bar.timestamp, settings.interval), bars[i + 1]?.timestamp ?? Infinity);
    const buy = [], sell = [];
    while (low < trades.length && trades[low].time < end) {
      const trade = trades[low++];
      if (trade.time >= bar.timestamp) (trade.buy ? buy : sell).push(trade);
    }
    if (visibility.buy && buy.length) groups.push({ dataIndex: i, value: bar.low, trades: buy });
    if (visibility.sell && sell.length) groups.push({ dataIndex: i, value: bar.high, trades: sell });
  }
  return groups;
}

function mountPortfolio(engine, saved) {
  const { labels, futures, symbol, interval } = settings;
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
  const container = document.querySelector(".klinecharts-pro-period-bar").parentElement;
  container.append(bar, dialog);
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
          await window.webkit.messageHandlers.chartLayout.postMessage({ action: "save", interval, visibility });
        } catch {
          showStatus(settings.error);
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
  }

  function renderMetrics() {
    const position = portfolio.position;
    const items = [];
    for (const key of ["pnl", "rate", "quantity"]) {
      if (!position || !visibility[key]) continue;
      const unit = key === "quantity" ? asset : key === "pnl" ? currency : "";
      const item = document.createElement("span");
      item.textContent = names[key] + " " + (position[key] == null ? "—" : position[key] + " " + unit);
      items.push(item);
    }
    metrics.replaceChildren(...items);
  }

  function renderSummary() {
    const items = [];
    for (const key of ["buy", "sell", "average", "entry", "liquidation"]) {
      if (!visibility[key]) continue;
      const item = document.createElement("span");
      item.className = key;
      item.textContent = names[key];
      items.push(item);
    }
    summary.replaceChildren(...items);
  }

  const pane = engine.getDom("candle_pane");
  const layer = document.createElement("div");
  layer.className = "trade-layer";
  pane.append(layer);

  function draw() {
    frame = null;
    const { height, width } = engine.getSize("candle_pane");
    const main = engine.getSize("candle_pane", "main");
    if (!settings.active || !height || !width) {
      layer.replaceChildren();
      return;
    }
    const items = [];
    const position = portfolio.position;
    const levels = [];
    const pins = visibleExecutions(engine, visibility).map(group => {
      const { x, y } = engine.convertToPixel(group, { paneId: "candle_pane" });
      return { ...group, x: x + main.left, y, buy: group.trades[0].buy };
    });
    const last = engine.getDataList().at(-1);
    const currentY = last && engine.getStyles().candle.priceMark.last.show
      ? engine.convertToPixel({ value: last.close }, { paneId: "candle_pane" }).y : null;
    for (const key of futures ? ["entry", "liquidation"] : ["average"]) {
      const price = key === "liquidation" ? position?.liquidation : position?.entry;
      if (!visibility[key] || !price) continue;
      const { y } = engine.convertToPixel({ value: price.value }, { paneId: "candle_pane" });
      if (Number.isFinite(y)) levels.push({ key, price, y });
    }
    // 화면 밖 가격은 경계 화살표로 구분하고 근접한 두 라벨은 분리한다.
    levels.sort((a, b) => a.y - b.y);
    const clamp = (value, min, max) => Math.max(min, Math.min(value, max));
    let minimum = 11;
    levels.forEach(({ key, price, y }, index) => {
      const line = document.createElement("div");
      line.className = "trade-level " + key;
      const edge = y < 0 ? "↑ " : y > height ? "↓ " : "";
      if (edge) line.classList.add("outside");
      const top = clamp(y, 0, height);
      const labelY = clamp(y, minimum, height - 11 - 23 * (levels.length - index - 1));
      minimum = labelY + 23;
      line.style.top = top + "px";
      line.style.setProperty("--offset", (labelY - top) + "px");
      const name = document.createElement("span");
      name.textContent = (key === "entry" ? position.side + " · " : "") + names[key];
      // 짧은 화면에서 매수·매도 마커가 평단 이름을 가리지 않도록 옮긴다.
      if (pins.some(pin => pin.x < 94 && Math.abs(pin.y + (pin.buy ? 17 : -17) - labelY) < 22)) {
        name.style.left = "36%";
      }
      const tag = document.createElement("strong");
      tag.textContent = edge + price.text;
      // 방금 체결한 가격이 현재가와 같아도 현재가 라벨은 덮지 않는다.
      if (currentY != null && Math.abs(currentY - labelY) < 21) {
        tag.style.right = (width - main.width - main.left + 3) + "px";
      }
      line.append(name, tag);
      items.push(line);
    });

    for (const { x, y, buy, trades } of pins) {
      if (x < main.left || x > main.left + main.width || y < 0 || y > height) continue;
      const marker = document.createElement("button");
      marker.className = "trade-pin " + (buy ? "buy" : "sell");
      marker.textContent = (buy ? "B" : "S") + (trades.length > 1 ? trades.length : "");
      marker.setAttribute("aria-label", (buy ? labels.buy : labels.sell) + " " + clock.format(trades[0].time));
      marker.style.left = clamp(x, 12, width - 12) + "px";
      marker.style.top = clamp(y + (buy ? 17 : -17), 11, height - 11) + "px";
      marker.onclick = () => showTrades(trades);
      items.push(marker);
    }
    layer.replaceChildren(...items);
  }

  let frame = null;
  function scheduleDraw() {
    if (frame == null) frame = requestAnimationFrame(draw);
  }
  for (const event of ["onZoom", "onScroll", "onDataReady", "onVisibleRangeChange", "onPaneDrag"]) {
    engine.subscribeAction(event, scheduleDraw);
  }
  // 가격축 드래그와 지표 패널 크기 변경은 봉 범위를 변경하지 않을 수 있다.
  for (const event of ["touchmove", "dblclick", "wheel"]) {
    pane.addEventListener(event, scheduleDraw, { passive: true });
  }
  // 모바일 가격축 더블 탭으로 자동 범위가 복원되면 진입선도 다시 맞춘다.
  engine.getDom("candle_pane", "yAxis")?.addEventListener("touchend", scheduleDraw, { passive: true });
  pane.addEventListener("pointermove", event => { if (event.buttons) scheduleDraw(); });
  new ResizeObserver(scheduleDraw).observe(pane);
  renderPortfolio = metricsOnly => {
    renderMetrics();
    if (metricsOnly) return;
    if (futures) document.documentElement.dataset.positionSide = portfolio.position?.direction ?? "";
    renderSummary();
    scheduleDraw();
  };
  renderPortfolio();
}
