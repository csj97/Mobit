"use strict";
const el = id => document.getElementById(id);
const number = value => Number.isFinite(value) ? value.toLocaleString("ko-KR") : "—";
const kst = stamp => stamp ? new Intl.DateTimeFormat("ko-KR", {
  timeZone:"Asia/Seoul", month:"2-digit", day:"2-digit", hour:"2-digit", minute:"2-digit", hour12:false
}).format(new Date(stamp)) : "—";
const todayKST = () => new Date(Date.now()+9*3600000).toISOString().slice(0,10);
function make(tag, text, className) {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  if (className) node.className = className;
  return node;
}
const metricDefs = {
  tracking:["감시 기기","대","보유 건이 있고 푸시 토큰이 등록된 일반 기기 · 날짜별 마지막 관측"],
  holdings:["보유 건","건","일반 기기에서 서버가 수익률을 감시 중인 보유 건 · 날짜별 마지막 관측"],
  recipients:["접수 기기","대","관측 시각 직전 24시간 FCM이 접수한 일반 기기 · 같은 설치는 한 번만 집계"],
  accepted:["발송 접수","건","관측 시각 직전 24시간 FCM이 접수한 보유자산 알림 · 테스트폰 제외"],
  users:["열람 사용자","명","GA4 날짜별 보유자산 알림 열람 사용자 · 테스트폰 포함"],
  opens:["열람 횟수","회","GA4 날짜별 push_open · holding_return · 테스트폰 포함"],
  edge:["Edge 호출","회","모의비트 프로젝트의 일별 호출 · 한국 시간 18:30 마감"],
  db:["DB 용량","MB","날짜별 마지막 관측 시점의 DB 크기 · 십진 MB"],
};
const jobs = {
  "mobit-refresh-coins":"거래소 코인 정보 갱신","mobit-weekly-push":"월요일 투자 현황 푸시",
  "mobit-weekly-push-sat":"토요일 투자 현황 푸시","mobit-price-alerts":"시장 급등락 감시",
  "mobit-holding-alerts":"보유자산 수익률 감시","mobit-cleanup-cron-history":"Cron 실행 기록 정리",
  "mobit-cleanup-closed-holdings":"종료 보유 건 정리","mobit-community-alerts":"커뮤니티 새 글 알림",
  "mobit-usage-report":"텔레그램 운영 일보","mobit-dashboard-daily":"대시보드 일별 기록"
};
const statusLabels = {succeeded:"성공",failed:"실패",running:"실행 중",starting:"시작 중",scheduled:"실행 예정",
  missing:"실행 기록 없음",paused:"일시 중지",unconfigured:"미등록",sending:"요청 중",connecting:"연결 중"};
let state = {}, days = 30, metric = "tracking", series = [], plot = {};
function valuesByDay() {
  const result = new Map();
  function assign(day, values) { result.set(day, {...result.get(day),...values}); }
  for (const row of state.history || []) assign(row.day,{
    tracking:row.tracking, holdings:row.holdings, accepted:row.push?.other_count, recipients:row.push?.other_devices,
    db:Number.isFinite(row.dbBytes) ? Math.round(row.dbBytes / 100000)/10 : null
  });
  for (const [day,count] of Object.entries(state.edge || {})) assign(day,{edge:count});
  for (const [day,counts] of Object.entries(state.ga?.days || {})) assign(day,counts);
  return result;
}
function renderChart() {
  const lookup = valuesByDay();
  const last = Date.parse(todayKST()+"T00:00:00Z");
  series = Array.from({length:days},(_,i)=>{
    const day = new Date(last-(days-i-1)*86400000).toISOString().slice(0,10);
    return {day, value:lookup.get(day)?.[metric] ?? null};
  });
  const [title,unit,note] = metricDefs[metric];
  el("metricNote").textContent = note + (["users","opens"].includes(metric) && state.ga?.zone ? " · "+state.ga.zone : "");
  el("dailyTitle").textContent=title+" ("+unit+")";
  el("daily").replaceChildren(...series.slice().reverse().map(p=>{
    const row=make("tr");row.append(make("td",p.day),make("td",number(p.value)));return row;
  }));
  document.querySelectorAll("[data-days]").forEach(b=>b.setAttribute("aria-pressed",Number(b.dataset.days)===days));
  document.querySelectorAll("[data-metric]").forEach(b=>b.setAttribute("aria-pressed",b.dataset.metric===metric));
  draw();
}
function draw() {
  const canvas=el("chart"), width=canvas.clientWidth, height=canvas.clientHeight;
  if (!width || !series.length) return;
  const scale=window.devicePixelRatio||1;
  canvas.width=Math.round(width*scale);canvas.height=Math.round(height*scale);
  const ctx=canvas.getContext("2d");ctx.scale(scale,scale);
  const values=series.map(p=>p.value).filter(Number.isFinite);
  const max=Math.max(1,...values), step=10**Math.floor(Math.log10(max));
  const top=Math.ceil(max/step)*step;
  const x0=48, x1=width-24, y0=18, y1=height-28;
  const x=i=>x0+(x1-x0)*i/(series.length-1), y=v=>y1-(y1-y0)*v/top;
  plot={x0,x1};
  ctx.font="12px -apple-system, sans-serif";ctx.fillStyle="#616b80";ctx.textAlign="right";
  for (let i=0;i<=4;i++) {
    const v=top*i/4;ctx.beginPath();ctx.strokeStyle="#e8eaf2";ctx.moveTo(x0,y(v));ctx.lineTo(x1,y(v));ctx.stroke();
    if (Number.isInteger(v)||metric==="db") ctx.fillText(number(Math.round(v*10)/10),x0-7,y(v)+4);
  }
  ctx.textAlign="center";
  for (const i of [0,Math.floor((series.length-1)/2),series.length-1]) ctx.fillText(series[i].day.slice(5),x(i),height-5);
  ctx.strokeStyle="#7054ce";ctx.lineWidth=2.5;ctx.beginPath();
  let previous=false;
  series.forEach((p,i)=>{
    if (!Number.isFinite(p.value)) {previous=false;return;}
    if(previous) ctx.lineTo(x(i),y(p.value));else ctx.moveTo(x(i),y(p.value));
    previous=true;
  });
  ctx.stroke();ctx.fillStyle="#7054ce";
  series.forEach((p,i)=>{if(Number.isFinite(p.value)){ctx.beginPath();ctx.arc(x(i),y(p.value),3.6,0,Math.PI*2);ctx.fill();}});
  if(!values.length) {
    ctx.fillStyle="#525b70";ctx.font="15px -apple-system, sans-serif";
    ctx.fillText(["users","opens"].includes(metric)&&!state.ga?"GA4 연결 후 열람 추이를 표시합니다":"이 기간에 기록된 관측값이 없습니다",(x0+x1)/2,(y0+y1)/2);
  }
  el("tooltip").hidden=true;
}
function card(title, value, unit, hint) {
  const node=make("article",undefined,"card"), n=make("strong",number(value));
  n.append(make("span",unit));node.append(make("h3",title),n,make("span",hint,"note"));return node;
}
function stat(label,value) {
  const node=make("div",undefined,"statline");node.append(make("span",label),make("b",value));return node;
}
function quota(name, value, limit, unit, detail) {
  const box=make("div",undefined,"usageitem"), label=make("div",undefined,"barlabel"), progress=make("progress");
  label.append(make("span",name),make("b",number(value)+" / "+number(limit)+" "+unit));
  progress.max=limit;progress.value=value??0;progress.hidden=value==null;progress.setAttribute("aria-label",name);
  box.append(label,progress,make("small",detail));return box;
}
function cleanupLine(run) {
  if (!run) return "기록 없음";
  if (run.status==="succeeded") return Number.isFinite(run.deleted)?number(run.deleted)+"건 삭제":"완료 · 건수 미기록";
  return statusLabels[run.status]||"상태 미확인";
}
function article(title,detail) {
  const node=make("article");node.append(make("h3",title),make("p",detail));return node;
}
function httpInfo(item) {
  if(!item) return "요청 기록 없음";
  return kst(item.at)+" KST · "+(item.http?"HTTP "+item.http:"응답 기록 없음");
}
function render() {
  const s=state.current, ga=state.ga;
  const stale=s&&Date.now()-Date.parse(s.at)>10*60000;
  el("connection").textContent=state.connected&&!state.errors?.db&&!stale?"Supabase 연결됨":s?"저장된 관측값":"데이터 연결 대기";
  el("updated").textContent=s?kst(s.at)+" KST 기준":"첫 조회 전";
  const messages=Object.values(state.errors||{});
  if(!state.connected) messages.push(s?"자동 갱신을 시작하려면 데이터 연결에서 토큰을 입력하세요.":"데이터 연결에서 Supabase를 연결하면 운영 지표가 표시됩니다.");
  if(s?.push?.test_registered===false) messages.push("테스트폰이 등록되지 않아 일반 기기 집계에 포함될 수 있습니다.");
  el("warning").hidden=!messages.length;el("warning").textContent=messages.join("  /  ");
  const gaDay=ga?.zone ? new Intl.DateTimeFormat("sv-SE",{timeZone:ga.zone}).format(new Date()):todayKST();
  const today=ga?.days?.[gaDay];
  el("cards").replaceChildren(card("감시 중인 기기",s?.tracking,"대","테스트폰 제외 · 익명 설치 기준"),
    card("감시 중인 보유 건",s?.holdings,"건","현물 및 모의 선물"),
    card("FCM 발송 접수",s?.push?.other_count,"건","직전 24시간 · 일반 기기 "+number(s?.push?.other_devices)+"대"),
    card("푸시를 열어본 사용자",today?.users,"명",ga?"GA4 오늘 · 테스트폰 포함":"GA4 연결 필요"));
  const mb=s?Math.round(s.dbBytes/1e5)/10:null;
  const end=Date.parse(todayKST()+"T00:00:00Z");
  const edge=Object.entries(state.edge||{}).filter(([d])=>Date.parse(d+"T00:00:00Z")>=end-29*86400000 && Date.parse(d+"T00:00:00Z")<=end);
  el("usage").replaceChildren(quota("DB 저장 공간",mb,500,"MB",mb==null?"조회 전":"무료 한도의 "+(mb/5).toFixed(1)+"%"),
    quota("관측된 Edge 호출",edge.length?edge.reduce((n,[,v])=>n+v,0):null,500000,"회","최근 30일 중 "+edge.length+"일 기록 · 조직 청구 주기와 다를 수 있음"));
  const cleanup=s?.cleanup||{};
  function legacy(name) {
    const job=s?.jobs.find(j=>j.name===name);
    if(!job?.last || new Date(Date.parse(job.last)+9*3600000).toISOString().slice(0,10)!==s.day) return null;
    return job;
  }
  el("cleanup").replaceChildren(stat("종료된 보유 건",cleanupLine(cleanup.holdings||legacy("mobit-cleanup-closed-holdings"))),
    stat("Cron 실행 기록",cleanupLine(cleanup.history||legacy("mobit-cleanup-cron-history"))));
  el("cronNote").textContent="일정 시간대 "+(s?.zone||"—")+" · 최근 24시간 · 외부 요청을 넣는 작업은 큐 등록 결과";
  const jobRows=(s?.jobs||[]).map(j=>{
    const row=make("tr"), label=make("td",jobs[j.name]||j.name);label.title=j.name;
    const status=make("td"), badge=make("span",j.active?(statusLabels[j.status]||"기록 없음"):"일시 중지",
      "status "+(j.active&&j.status==="succeeded"?"good":j.status==="failed"?"bad":""));
    status.append(badge);row.append(label,make("td",j.schedule),make("td",kst(j.last)),status,make("td",number(j.runs)+" / "+number(j.failed)));return row;
  });
  if(!jobRows.length){const row=make("tr"),cell=make("td","조회된 예약 작업이 없습니다.");cell.colSpan=5;row.append(cell);jobRows.push(row);}
  el("jobs").replaceChildren(...jobRows);
  el("services").replaceChildren(article("코인 정보 갱신",s?httpInfo(s.coin):"조회 전"),article("정기 투자 현황 푸시",s?httpInfo(s.weekly):"조회 전"),
    article("시장 급등락 감시","감시 규칙 "+number(s?.market?.rules)+"종 · 최신 시세 "+kst(s?.market?.last)),
    article("커뮤니티 텔레그램","확인한 글 "+number(s?.community?.seen)+"건 · 처리 대기 "+number(s?.community?.pending)+"건"),
    article("개인 보유자산 알림","등록 일반 기기 "+number(s?.registered)+"대 · 감시 중인 테스트폰 "+number(s?.testTracking)+"대 · 테스트폰 FCM 접수 "+number(s?.push?.test_devices)+"대 / "+number(s?.push?.test_count)+"건 (24시간)"),
    article("푸시 수신과 열람",ga?"GA4 마지막 조회 "+kst(ga.at)+" KST · "+(ga.threshold?"소규모 집계 제한 가능":"테스트폰 포함"):"FCM 접수와 별도로 열람은 GA4 연결 후 확인할 수 있습니다. iOS 실제 수신 대수는 현재 수집하지 않습니다."));
  el("setupHint").textContent=state.localOnly?"이 모드에서는 기존 모의비트 배포용 토큰으로 운영 집계만 조회합니다.":"모의비트 프로젝트의 Database → Read 토큰을 입력하세요. 최초 한 번 python3 operations/deploy-dashboard.py 로 집계 함수를 설치하세요.";
  el("gaHint").textContent=state.gaConfigured?"GA4 연결이 설정됐습니다. 열람 집계는 30분 간격으로 조회합니다.":"GA4 조회 권한과 Google 기본 인증을 연결한 뒤 서버를 --ga 옵션으로 실행하세요. 설정 순서는 operations/README.md에 있습니다.";
  renderChart();
}
async function load(url="/api/state", options) {
  const response=await fetch(url,options);
  const data=await response.json();
  if("current" in data){state=data;render();}
  if(!response.ok) throw new Error(data.errors?.db||"요청을 처리하지 못했습니다.");
}
function failure(error){el("warning").hidden=false;el("warning").textContent="갱신 실패 · "+error.message;}
for(const [key,[name]] of Object.entries(metricDefs)){
  const button=make("button",name);button.dataset.metric=key;button.onclick=()=>{metric=key;renderChart();};el("metrics").append(button);
}
document.querySelectorAll("[data-days]").forEach(b=>b.onclick=()=>{days=Number(b.dataset.days);renderChart();});
el("chart").onpointermove=e=>{
  if(!series.length||!plot.x1)return;
  const i=Math.max(0,Math.min(series.length-1,Math.round((e.offsetX-plot.x0)/(plot.x1-plot.x0)*(series.length-1))));
  const p=series[i];el("tooltip").hidden=false;el("tooltip").textContent=p.day+" · "+(p.value==null?"관측값 없음":number(p.value)+metricDefs[metric][1]);
};
el("chart").onpointerleave=()=>el("tooltip").hidden=true;
const post=body=>({method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(body)});
el("connect").onclick=()=>{el("feedback").textContent="";el("settings").showModal();};
el("settings").onclose=()=>el("token").value="";
el("auth").onsubmit=async e=>{
  e.preventDefault();const submit=e.target.querySelector("button");submit.disabled=true;el("feedback").textContent="연결 확인 중…";
  try{await load("/api/connect",post({token:el("token").value}));el("settings").close();}
  catch(error){el("feedback").textContent=error.message;}finally{submit.disabled=false;el("token").value="";}
};
el("reload").onclick=async()=>{
  el("reload").disabled=true;
  try{await load("/api/refresh",post({}));}catch(error){failure(error);}finally{el("reload").disabled=false;}
};
new ResizeObserver(draw).observe(el("chart"));
load().catch(failure);
setInterval(()=>{if(!document.hidden)load().catch(failure);},60000);
