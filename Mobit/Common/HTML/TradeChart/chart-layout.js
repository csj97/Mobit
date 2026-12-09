// Pro 0.1은 편집 이벤트를 노출하지 않아 번들에 포함된 9.8 엔진의 편집 메서드에 연결한다.
function chartEngine() {
  const pane = document.querySelector(".klinecharts-pro-widget[k-line-chart-id]");
  pane.id = pane.getAttribute("k-line-chart-id");
  return klinecharts.init(pane);
}

async function loadChartLayout(interval) {
  const stored = await window.webkit.messageHandlers.chartLayout.postMessage({ action: "load", interval });
  return {
    indicators: stored.indicators ? JSON.parse(stored.indicators) : [
      { name: "MA", main: true }, { name: "VOL", main: false }
    ],
    drawings: stored.drawings ? JSON.parse(stored.drawings) : []
  };
}

function restoreChartLayout(engine, layout, interval) {
  const candlePane = "candle_pane";
  const paneForIndicator = new Map();
  for (const [pane, indicators] of engine.getIndicatorByPaneId()) {
    for (const { name } of indicators.values()) {
      if (pane !== candlePane) paneForIndicator.set(name, pane);
      const saved = layout.indicators.find(item => item.name === name && item.main === (pane === candlePane));
      if (saved) engine.overrideIndicator({ name, calcParams: saved.calcParams, visible: saved.visible }, pane);
    }
  }

  // 봉 경계 밖에 찍은 점은 경계 봉의 시각과 상대 칸 수로 보관한다.
  function savePoint({ timestamp, dataIndex, value }) {
    const bars = engine.getDataList();
    if (Number.isFinite(timestamp)) return { timestamp, value };
    if (bars[dataIndex]) return { timestamp: bars[dataIndex].timestamp, value };
    const edge = dataIndex < 0 ? 0 : bars.length - 1;
    return { anchor: bars[edge].timestamp, offset: dataIndex - edge, value };
  }

  function restorePoint(point) {
    if (point.anchor == null) return { ...point };
    const bars = engine.getDataList();
    const anchorIndex = bars.findIndex(bar => bar.timestamp >= point.anchor);
    const dataIndex = (anchorIndex < 0 ? bars.length - 1 : anchorIndex) + point.offset;
    return { dataIndex, timestamp: bars[dataIndex]?.timestamp, value: point.value };
  }

  function getIndicators() {
    const result = [];
    for (const [pane, indicators] of engine.getIndicatorByPaneId()) {
      for (const { name, calcParams, visible } of indicators.values()) {
        result.push({ name, main: pane === candlePane, calcParams, visible });
      }
    }
    return result;
  }

  function getDrawings() {
    const result = [];
    for (const overlay of engine.getChartStore().getOverlayStore().getInstances()) {
      const { id, name, groupId, paneId, visible, lock, mode, styles, points } = overlay;
      const indicator = engine.getIndicatorByPaneId(paneId).keys().next().value;
      if (paneId !== candlePane && !indicator) continue;
      result.push({
        id, name, groupId, indicator: paneId === candlePane ? null : indicator,
        visible, lock, mode, styles, points: points.map(savePoint)
      });
    }
    return result;
  }

  const lastSaved = {};
  function saveChanges() {
    const next = { indicators: JSON.stringify(getIndicators()), drawings: JSON.stringify(getDrawings()) };
    const changed = {};
    for (const key of Object.keys(next)) {
      if (next[key] !== lastSaved[key]) changed[key] = next[key];
    }
    if (Object.keys(changed).length) {
      Object.assign(lastSaved, changed);
      window.webkit.messageHandlers.chartLayout.postMessage({ action: "save", interval, ...changed })
        .catch(error => {
          for (const key of Object.keys(changed)) {
            if (lastSaved[key] === changed[key]) delete lastSaved[key];
          }
          console.error("Chart layout save failed", error);
        });
    }
  }

  function trackDrawing(options) {
    return {
      groupId: "drawing_tools", ...options,
      onDrawEnd: saveChanges, onPressedMoveEnd: saveChanges,
      // 엔진이 삭제 콜백을 호출한 뒤 목록에서 도형을 제거한다.
      onRemoved: () => queueMicrotask(saveChanges)
    };
  }

  for (const { indicator, points, ...options } of layout.drawings) {
    const pane = indicator ? paneForIndicator.get(indicator) : candlePane;
    if (pane) engine.createOverlay(trackDrawing({ ...options, points: points.map(restorePoint) }), pane);
  }
  lastSaved.indicators = JSON.stringify(getIndicators());
  lastSaved.drawings = JSON.stringify(getDrawings());

  const createOverlay = engine.createOverlay.bind(engine);
  engine.createOverlay = (options, pane) => {
    const track = item => trackDrawing(typeof item === "string" ? { name: item } : item);
    const id = createOverlay(Array.isArray(options) ? options.map(track) : track(options), pane);
    saveChanges();
    return id;
  };
  for (const method of ["createIndicator", "overrideIndicator", "removeIndicator", "overrideOverlay", "removeOverlay"]) {
    const original = engine[method].bind(engine);
    engine[method] = (...args) => {
      const result = original(...args);
      saveChanges();
      return result;
    };
  }
}
