// KLineChart 9.8.12의 기본 계산값. 지표를 추가하기 전이나 기본값 복원 시에도 같은 구성을 사용한다.
const indicatorDefaults = {
  MA: [5, 10, 30, 60], EMA: [6, 12, 20], VOL: [5, 10, 20], RSI: [6, 12, 24],
  BIAS: [6, 12, 24], WR: [6, 10, 14], SMA: [12, 2], BOLL: [20, 2], SAR: [2, 2, 20],
  BBI: [3, 6, 12, 24], MACD: [12, 26, 9], KDJ: [9, 3, 3], BRAR: [26], CCI: [20],
  DMI: [14, 6], CR: [26, 10, 20, 40, 60], PSY: [12, 6], DMA: [10, 50, 10],
  TRIX: [12, 9], OBV: [30], VR: [26, 6], MTM: [12, 6], EMV: [14, 9], ROC: [12, 6],
  PVT: [], AO: [5, 34]
};

// 기간별로 선이 생성되는 지표와 달리 고정 지표의 출력 선은 계산 인자와 개수가 다르다.
const fixedIndicatorLines = {
  BOLL: ["UP", "MID", "DN"], MACD: ["DIF", "DEA"], KDJ: ["K", "D", "J"],
  BRAR: ["BR", "AR"], DMI: ["PDI", "MDI", "ADX", "ADXR"], CR: ["CR", "MA1", "MA2", "MA3", "MA4"],
  DMA: ["DMA", "AMA"], PSY: ["PSY", "MA"], TRIX: ["TRIX", "MA"], OBV: ["OBV", "MA"],
  VR: ["VR", "MA"], MTM: ["MTM", "MA"], EMV: ["EMV", "MA"], ROC: ["ROC", "MA"],
  SMA: ["SMA"], BBI: ["BBI"], CCI: ["CCI"], PVT: ["PVT"], SAR: [], AO: []
};

function indicatorOptions(engine, { name, visible, calcParams, lines }) {
  const options = { name, visible, calcParams };
  if (!lines) return options;
  // 꺼둔 기간과 색은 보존하고, 실제 계산에 참여하는 선과 스타일 순서를 일치시킨다.
  options.extendData = { lines };
  const active = lines.filter(line => line.enabled);
  if (active.length) {
    // 9.8은 실선도 구간을 이어 그릴 때 dashedValue를 참조하므로 엔진 기본 스타일을 유지한다.
    const defaults = engine.getStyles().indicator.lines;
    options.styles = {
      lines: active.map(({ color, size, style }, index) => ({
        ...defaults[index % defaults.length], color, size, style
      }))
    };
  }
  return options;
}

// Pro가 테마 전환 때 다시 만드는 십자선 톱니바퀴도 목록과 같은 편집기를 연다.
function useIndicatorSettingsIcon(engine) {
  const icons = engine.getStyles().indicator.tooltip.icons;
  if (!icons.some(icon => icon.id === "setting")) return;
  const updated = icons.map(icon => icon.id === "setting" ? { ...icon, id: "mobitSettings" } : icon);
  engine.setStyles({ indicator: { tooltip: { icons: updated } } });
}

function bindIndicatorEditor(engine, savedIndicator) {
  const labels = settings.indicatorLabels;
  const dialog = document.getElementById("indicator-editor");
  const form = dialog.querySelector("form");
  const values = form.querySelector(".parameters");
  const lines = form.querySelector(".lines");
  const error = form.querySelector("[role=alert]");
  const close = form.querySelector(".close");
  const restore = form.querySelector(".restore");
  const apply = form.querySelector("[type=submit]");
  const root = document.querySelector(".klinecharts-pro-period-bar").parentElement;
  root.append(dialog);
  close.setAttribute("aria-label", labels.close);
  close.onclick = () => dialog.close();
  restore.textContent = labels.reset;
  form.querySelector(".visibility span").textContent = labels.show;
  form.noValidate = true;
  form.oninput = () => { error.textContent = ""; };
  dialog.onclose = () => {
    if (dialog.open) return;
    form.onsubmit = null;
    restore.onclick = null;
  };

  function findPane(name, main) {
    for (const [id, indicators] of engine.getIndicatorByPaneId()) {
      if ((id === "candle_pane") === main && indicators.has(name)) return id;
    }
  }

  function element(type, text) {
    const node = document.createElement(type);
    if (text != null) node.textContent = text;
    return node;
  }

  function numberInput(label, value, decimal = false) {
    const input = element("input");
    input.type = "number";
    input.inputMode = decimal ? "decimal" : "numeric";
    input.min = input.step = decimal ? "0.01" : "1";
    input.required = true;
    input.value = value;
    input.setAttribute("aria-label", label);
    return input;
  }

  function picker(label, choices, selected) {
    const select = element("select");
    select.setAttribute("aria-label", label);
    for (const [value, text] of choices) select.add(new Option(text, value));
    select.value = selected;
    return select;
  }

  function edit(name, main, row) {
    const defaults = indicatorDefaults[name];
    const fixed = fixedIndicatorLines[name];
    const pane = findPane(name, main);
    const saved = savedIndicator(name, main);
    const base = engine.getStyles().indicator.lines;
    const parameters = {
      BOLL: [labels.period, labels.deviation], MACD: [labels.fast, labels.slow, labels.signal],
      DMA: [labels.fast, labels.slow, labels.signal], AO: [labels.fast, labels.slow],
      SAR: [labels.start, labels.step, labels.maximum], SMA: [labels.period, labels.weight],
      KDJ: [labels.period, "K", "D"]
    };
    form.querySelector("strong").textContent = name + " · " + (main ? labels.main : labels.sub);
    apply.textContent = pane ? labels.apply : labels.add;

    // 입력 중인 값은 폼에만 두고 적용하기 전에는 차트와 저장값을 바꾸지 않는다.
    function render(item) {
      const params = item?.calcParams ?? defaults;
      const previous = item?.lines ?? [];
      form.elements.visible.checked = item?.visible ?? true;
      error.textContent = "";
      values.replaceChildren();
      lines.replaceChildren();
      if (fixed) {
        defaults.forEach((value, i) => {
          const title = parameters[name]?.[i] ?? (defaults.length === 1 ? labels.period : labels.period + " " + (i + 1));
          const field = element("label", title);
          field.append(numberInput(title, params[i] ?? value, name === "BOLL" && i === 1));
          values.append(field);
        });
      }
      if (fixed?.length === 0) return;
      const headings = fixed ? [labels.line] : [labels.enabled, labels.period];
      const header = element("div");
      header.className = "columns";
      for (const text of [...headings, labels.color, labels.width, labels.style]) header.append(element("span", text));
      lines.classList.toggle("variable", !fixed);
      lines.append(header);
      let activeIndex = 0;
      for (let i = 0; i < (fixed?.length ?? 5); i++) {
        const style = previous[i] ?? base[i % base.length];
        const title = fixed?.[i] ?? (name === "VOL" ? "MA" : name) + (i + 1);
        const fields = element("div");
        fields.className = "line";
        const color = element("input");
        color.type = "color";
        color.value = style.color;
        color.setAttribute("aria-label", title + " " + labels.color);
        const width = picker(title + " " + labels.width, [1, 2, 3, 4].map(size => [size, size + "px"]), style.size);
        const pattern = picker(title + " " + labels.style, [["solid", labels.solid], ["dashed", labels.dashed]], style.style);
        if (fixed) {
          fields.append(element("span", title));
        } else {
          const toggle = element("input");
          toggle.type = "checkbox";
          toggle.setAttribute("aria-label", title + " " + labels.show);
          toggle.checked = previous[i]?.enabled ?? (i < params.length);
          const period = numberInput(title + " " + labels.period,
            (toggle.checked ? params[activeIndex++] : style.period) ?? defaults[i] ?? [5, 20, 60, 120, 200][i]);
          toggle.onchange = () => {
            for (const input of [period, color, width, pattern]) input.disabled = !toggle.checked;
          };
          toggle.onchange();
          fields.append(toggle, period);
        }
        fields.append(color, width, pattern);
        lines.append(fields);
      }
    }

    render(pane ? saved : { ...saved, visible: true });
    restore.onclick = () => render();
    form.onsubmit = event => {
      event.preventDefault();
      const invalid = form.querySelector("input:invalid");
      if (invalid) {
        error.textContent = labels.invalid;
        invalid.focus();
        return;
      }
      const styles = Array.from(lines.querySelectorAll(".line"), fields => {
        const [width, pattern] = fields.querySelectorAll("select");
        const line = {
          enabled: fields.querySelector("[type=checkbox]")?.checked ?? true,
          color: fields.querySelector("[type=color]").value, size: Number(width.value), style: pattern.value
        };
        if (!fixed) line.period = fields.querySelector("[type=number]").valueAsNumber;
        return line;
      });
      const calcParams = fixed ? Array.from(values.querySelectorAll("input"), input => input.valueAsNumber)
        : styles.filter(line => line.enabled).map(line => line.period);
      if (!fixed && !calcParams.length && name !== "VOL") {
        error.textContent = labels.required;
        return;
      }
      // 미선택 지표는 Pro의 기존 행을 통해 추가해 체크 상태와 패널을 함께 갱신한다.
      if (!pane) row?.click();
      const target = findPane(name, main);
      if (!target) {
        error.textContent = labels.failed;
        return;
      }
      const options = indicatorOptions(engine, { name, calcParams, lines: styles, visible: form.elements.visible.checked });
      engine.overrideIndicator(options, target);
      dialog.close();
    };
    dialog.showModal();
    form.querySelector("section").scrollTop = 0;
  }

  useIndicatorSettingsIcon(engine);
  engine.subscribeAction(klinecharts.ActionType.OnTooltipIconClick, ({ iconId, indicatorName, paneId }) => {
    if (iconId === "mobitSettings" && indicatorDefaults[indicatorName]) {
      edit(indicatorName, paneId === "candle_pane");
    }
  });

  // Pro 0.1.1은 선택할 때 해당 그룹의 행을 교체하므로 새로 생긴 행에만 버튼을 붙인다.
  const listSelector = ".klinecharts-pro-indicator-modal-list";
  function decorate(list) {
    let main = true;
    for (const row of list.children) {
      if (row.classList.contains("title")) {
        main = row === list.firstElementChild;
        continue;
      }
      if (!row.classList.contains("row") || row.querySelector(".indicator-gear")) continue;
      const name = row.textContent.trim().match(/^[A-Z]+/)?.[0];
      if (!indicatorDefaults[name]) continue;
      const isMain = main;
      const button = element("button");
      button.type = "button";
      button.className = "indicator-gear";
      button.dataset.indicator = name;
      button.dataset.group = main ? "main" : "sub";
      button.setAttribute("aria-label", [labels[button.dataset.group], name, labels.settings].join(" "));
      button.setAttribute("aria-haspopup", "dialog");
      button.append(document.getElementById("indicator-gear-icon").content.cloneNode(true));
      button.onclick = event => {
        event.stopPropagation();
        edit(name, isMain, row);
      };
      row.append(button);
    }
  }
  new MutationObserver(records => {
    for (const record of records) {
      if (record.target.closest?.(".klinecharts-pro-content, #trade-bar, #indicator-editor")) continue;
      if (record.target.matches?.(listSelector) || Array.from(record.addedNodes).some(node =>
        node.nodeType === 1 && (node.matches(listSelector) || node.querySelector(listSelector)))) {
        const list = root.querySelector(listSelector);
        if (list) decorate(list);
        break;
      }
    }
  }).observe(root, { childList: true, subtree: true });
}
