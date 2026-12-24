// Pro 0.1은 편집 이벤트를 노출하지 않아 번들에 포함된 9.8 엔진의 편집 메서드에 연결한다.
function chartEngine() {
  const pane = document.querySelector(".klinecharts-pro-widget[k-line-chart-id]");
  pane.id = pane.getAttribute("k-line-chart-id");
  return klinecharts.init(pane);
}

// Pro 설정 창에서 바꾸는 항목만 저장한다. 테마 색상과 가격축의 현재 범위는 제외한다.
const preferenceFields = [
  "candle.type", "candle.priceMark.last.show", "candle.priceMark.high.show",
  "candle.priceMark.low.show", "indicator.lastValueMark.show", "yAxis.type",
  "yAxis.reverse", "grid.show"
];

function chartPreferences(styles) {
  const result = {};
  for (const field of preferenceFields) {
    const path = field.split(".");
    const value = path.reduce((source, key) => source?.[key], styles);
    if (typeof value !== "boolean" && typeof value !== "string") continue;
    let target = result;
    for (const key of path.slice(0, -1)) {
      target[key] ??= {};
      target = target[key];
    }
    target[path.at(-1)] = value;
  }
  return result;
}

function bindChartPreferences(engine, interval) {
  const apply = engine.setStyles.bind(engine);
  let lastSaved;
  function restore(json) {
    if (!json) return;
    try {
      // Pro의 기본값 복원 기준이 사용자 설정으로 바뀌지 않게 엔진에만 적용한다.
      apply(chartPreferences(JSON.parse(json)));
      lastSaved = json;
    } catch {
      console.warn("Invalid KLineChart preferences");
    }
  }
  restore(settings.chartPreferences);
  engine.setStyles = styles => {
    const result = apply(styles);
    if (typeof styles !== "object" || !Object.keys(chartPreferences(styles)).length) return result;
    const preferences = JSON.stringify(chartPreferences(engine.getStyles()));
    if (preferences !== lastSaved) {
      lastSaved = preferences;
      window.webkit.messageHandlers.tradeChart.postMessage({ action: "savePreferences", interval, preferences })
        .catch(() => {
          if (lastSaved === preferences) lastSaved = null;
          console.warn("KLineChart preferences save failed");
        });
    }
    return result;
  };
  return restore;
}

// 경계 밖의 점도 원래 봉의 칸 수를 절대 시각으로 바꿔 다른 주기에서 재사용한다.
function drawingTime(anchor, offset, interval) {
  if (interval === "1M") {
    const date = new Date(anchor);
    return date.setUTCMonth(date.getUTCMonth() + offset);
  }
  return anchor + offset * (candleEnd(anchor, interval) - anchor);
}

function mergeLegacyDrawings(legacy) {
  const drawings = new Map();
  for (const [interval, json] of Object.entries(legacy)) {
    try {
      for (const drawing of JSON.parse(json)) {
        if (!drawing?.id || !Array.isArray(drawing.points)) continue;
        // 서로 다른 문서에서 같은 ID가 발급됐어도 양쪽 작도를 보존한다.
        while (drawings.has(drawing.id)) drawing.id += "_" + interval;
        drawing.points = drawing.points.map(point => point.anchor == null ? point : {
          timestamp: drawingTime(point.anchor, point.offset, interval), value: point.value
        });
        drawings.set(drawing.id, JSON.stringify(drawing));
      }
    } catch (error) {
      console.error("Invalid chart drawings", interval, error);
    }
  }
  return Object.fromEntries(drawings);
}

async function loadChartLayout(interval) {
  const bridge = window.webkit.messageHandlers.tradeChart;
  const stored = await bridge.postMessage({ action: "load", interval });
  if (stored.legacyDrawings && Object.keys(stored.legacyDrawings).length) {
    stored.drawings = await bridge.postMessage({
      action: "migrateDrawings", interval, drawings: mergeLegacyDrawings(stored.legacyDrawings)
    });
  }
  return {
    visibility: stored.visibility,
    indicators: stored.indicators ? JSON.parse(stored.indicators) : [
      { name: "MA", main: true }, { name: "VOL", main: false }
    ],
    drawings: Object.values(stored.drawings ?? {}).map(json => JSON.parse(json))
  };
}

// 9.8 엔진은 조회 범위 밖의 시각을 양 끝 봉에 붙인다. 과거 봉 추가 시에도 원래 시각으로 다시 배치한다.
function bindDrawingTimeScale(engine, interval) {
  const scale = engine.getChartStore().getTimeScaleStore();
  const indexForTime = scale.timestampToDataIndex.bind(scale);
  scale.timestampToDataIndex = timestamp => {
    const bars = engine.getDataList();
    if (!bars.length || (timestamp >= bars[0].timestamp && timestamp <= bars.at(-1).timestamp)) {
      return indexForTime(timestamp);
    }
    const edge = timestamp < bars[0].timestamp ? 0 : bars.length - 1;
    const anchor = bars[edge].timestamp;
    if (interval === "1M") {
      const start = new Date(anchor);
      const end = new Date(timestamp);
      return edge + (end.getUTCFullYear() - start.getUTCFullYear()) * 12 + end.getUTCMonth() - start.getUTCMonth();
    }
    return edge + Math.floor((timestamp - anchor) / (candleEnd(anchor, interval) - anchor));
  };
}

function restoreChartLayout(engine, layout, interval) {
  bindDrawingTimeScale(engine, interval);
  const candlePane = "candle_pane";
  // 주 지표와 보조 지표에 같은 이름이 있어도 편집값은 서로 독립적이다.
  const key = (name, main) => (main ? "main:" : "sub:") + name;
  const preferences = new Map(layout.indicators.map(item => [key(item.name, item.main), item]));
  const savedIndicator = (name, main) => preferences.get(key(name, main));
  const paneForIndicator = new Map();
  for (const [pane, indicators] of engine.getIndicatorByPaneId()) {
    for (const { name } of indicators.values()) {
      if (pane !== candlePane) paneForIndicator.set(name, pane);
      const saved = savedIndicator(name, pane === candlePane);
      if (saved) engine.overrideIndicator(indicatorOptions(engine, saved), pane);
    }
  }

  function savePoint({ timestamp, dataIndex, value }) {
    const bars = engine.getDataList();
    if (Number.isFinite(timestamp)) return { timestamp, value };
    if (bars[dataIndex]) return { timestamp: bars[dataIndex].timestamp, value };
    const edge = dataIndex < 0 ? 0 : bars.length - 1;
    return { timestamp: drawingTime(bars[edge].timestamp, dataIndex - edge, interval), value };
  }

  function getIndicators() {
    const remaining = new Map(preferences);
    const result = [];
    for (const [pane, indicators] of engine.getIndicatorByPaneId()) {
      for (const { name, calcParams, visible, extendData } of indicators.values()) {
        const main = pane === candlePane;
        const item = { name, main, calcParams, visible, lines: extendData?.lines };
        preferences.set(key(name, main), item);
        remaining.delete(key(name, main));
        result.push(item);
      }
    }
    // 체크를 해제한 지표도 편집한 선과 기간은 다시 추가할 때 사용한다.
    for (const item of remaining.values()) {
      if (item.lines) result.push({ ...item, selected: false });
    }
    return result;
  }

  // 비활성 보조 지표의 선은 패널이 다시 생길 때까지 원본으로 보관한다.
  const hiddenDrawings = new Map();
  function getDrawings() {
    const result = new Map(hiddenDrawings);
    for (const overlay of engine.getChartStore().getOverlayStore().getInstances()) {
      const { id, name, groupId, paneId, visible, lock, mode, styles, points } = overlay;
      const indicator = engine.getIndicatorByPaneId(paneId)?.keys().next().value;
      if (paneId !== candlePane && !indicator) continue;
      result.set(id, JSON.stringify({
        id, name, groupId, indicator: paneId === candlePane ? null : indicator,
        visible, lock, mode, styles, points: points.map(savePoint)
      }));
    }
    return result;
  }

  const lastSaved = {};
  function saveChanges() {
    const indicators = JSON.stringify(getIndicators());
    const drawings = getDrawings();
    const changed = {};
    if (indicators !== lastSaved.indicators) changed.indicators = indicators;
    const edits = new Map();
    for (const [id, json] of drawings) {
      if (json !== lastSaved.drawings.get(id)) edits.set(id, json);
    }
    for (const id of lastSaved.drawings.keys()) {
      if (!drawings.has(id)) edits.set(id, "");
    }
    if (edits.size) changed.drawings = Object.fromEntries(edits);
    if (Object.keys(changed).length) {
      const previous = lastSaved.drawings;
      lastSaved.indicators = indicators;
      lastSaved.drawings = drawings;
      window.webkit.messageHandlers.tradeChart.postMessage({ action: "save", interval, ...changed })
        .catch(error => {
          if (lastSaved.indicators === changed.indicators) delete lastSaved.indicators;
          if (lastSaved.drawings === drawings) lastSaved.drawings = previous;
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

  const createOverlay = engine.createOverlay.bind(engine);
  const removeOverlay = engine.removeOverlay.bind(engine);
  for (const drawing of layout.drawings) {
    const { indicator, ...options } = drawing;
    const pane = indicator ? paneForIndicator.get(indicator) : candlePane;
    if (pane) createOverlay(trackDrawing(options), pane);
    else hiddenDrawings.set(drawing.id, JSON.stringify(drawing));
  }
  lastSaved.indicators = JSON.stringify(getIndicators());
  lastSaved.drawings = getDrawings();

  engine.createOverlay = (options, pane) => {
    const track = item => trackDrawing(typeof item === "string" ? { name: item } : item);
    const id = createOverlay(Array.isArray(options) ? options.map(track) : track(options), pane);
    saveChanges();
    return id;
  };
  const createIndicator = engine.createIndicator.bind(engine);
  engine.createIndicator = (options, stack, pane, callback) => {
    const item = typeof options === "string" ? { name: options } : options;
    const saved = savedIndicator(item.name, pane?.id === candlePane);
    const next = saved?.lines ? { ...indicatorOptions(engine, saved), visible: true, ...item } : item;
    const id = createIndicator(next, stack, pane, callback);
    if (id && id !== candlePane) {
      for (const [drawingId, json] of hiddenDrawings) {
        const { indicator, ...drawing } = JSON.parse(json);
        if (indicator === item.name && createOverlay(trackDrawing(drawing), id)) hiddenDrawings.delete(drawingId);
      }
    }
    saveChanges();
    return id;
  };
  const removeIndicator = engine.removeIndicator.bind(engine);
  engine.removeIndicator = (pane, name) => {
    removeIndicator(pane, name);
    // 엔진은 보조 패널을 없애도 이전 패널 ID에 연결된 작도는 남겨 둔다.
    if (pane !== candlePane && !engine.getDrawPaneById(pane)) {
      for (const { id } of engine.getChartStore().getOverlayStore().getInstances(pane)) {
        if (lastSaved.drawings.has(id)) hiddenDrawings.set(id, lastSaved.drawings.get(id));
        removeOverlay(id);
      }
    }
    saveChanges();
  };
  for (const method of ["overrideIndicator", "overrideOverlay", "removeOverlay"]) {
    const original = engine[method].bind(engine);
    engine[method] = (...args) => {
      const result = original(...args);
      saveChanges();
      return result;
    };
  }
  bindIndicatorEditor(engine, savedIndicator);
}
