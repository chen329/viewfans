"use strict";
// View Fans の Web 版(iPhone・PC 用の簡易ビューワー)。閲覧・ダウンロード・アップロード。

const $ = (id) => document.getElementById(id);
const state = { folder: null, folders: [], items: [], favorites: false, favoriteCount: 0,
                stats: null, selecting: false, selected: new Set(), viewer: -1 };

async function api(path, opts = {}) {
  const res = await fetch(path, { credentials: "same-origin", ...opts });
  if (res.status === 401) { showLogin(); throw new Error("ログインが必要です"); }
  if (!res.ok) {
    let msg = `HTTP ${res.status}`;
    try { msg = (await res.json()).detail || msg; } catch (_) {}
    throw new Error(msg);
  }
  return res.json();
}

// ---- ログイン ----

function showLogin() {
  $("app").hidden = true;
  $("login").hidden = false;
  $("token").focus();
}

$("login-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  $("login-error").textContent = "";
  try {
    await api("/api/login", { method: "POST", headers: { "Content-Type": "application/json" },
                              body: JSON.stringify({ token: $("token").value }) });
    $("token").value = "";
    $("login").hidden = true;
    route();
  } catch (err) {
    $("login-error").textContent = err.message;
  }
});

$("logout").onclick = async () => {
  await fetch("/api/logout", { method: "POST" });
  showLogin();
};

// ---- 画面の切り替え(#/ が最上位、#/f/<id> がフォルダ、#/fav がお気に入り、#/stats/time|count が統計) ----

window.addEventListener("hashchange", route);

async function route() {
  const m = location.hash.match(/^#\/f\/(\d+)/);
  const id = m ? Number(m[1]) : null;
  const favorites = location.hash.startsWith("#/fav");
  const sm = location.hash.match(/^#\/stats(?:\/(time|count))?/);
  closeViewer(false);
  setSelecting(false);
  if (sm) {
    const kind = sm[1] || "time";
    try {
      const r = await api(`/api/ranking?kind=${kind}&limit=20`);
      Object.assign(state, { folder: null, folders: [], items: r.items, favorites: false, stats: kind });
      $("login").hidden = true;
      $("app").hidden = false;
      render();
    } catch (err) {
      if ($("login").hidden) alert(err.message);
    }
    return;
  }
  state.stats = null;
  try {
    const [folders, folder, stats] = await Promise.all([
      favorites ? Promise.resolve([]) : api("/api/folders" + (id ? `?parent_id=${id}` : "")),
      id ? api(`/api/folders/${id}`) : Promise.resolve(null),
      !id && !favorites ? api("/api/stats") : Promise.resolve(null),
    ]);
    let items = [];
    const base = favorites ? "/api/favorites" : id ? `/api/folders/${id}/items` : null;
    if (base) {
      for (let offset = 0; ; ) {
        const page = await api(`${base}?offset=${offset}&limit=1000`);
        items = items.concat(page.items);
        offset += page.items.length;
        if (!page.items.length || offset >= page.total) break;
      }
    }
    Object.assign(state, { folder, folders, items, favorites, favoriteCount: stats ? stats.favorites : state.favoriteCount });
    $("login").hidden = true;
    $("app").hidden = false;
    render();
  } catch (err) {
    if ($("login").hidden) alert(err.message);
  }
}

// ---- 列数(フォルダごと・縦横別に保存) ----

function colsKey() {
  const orient = innerWidth > innerHeight ? "landscape" : "portrait";
  return `cols.${state.favorites ? "fav" : state.folder ? state.folder.id : "root"}.${orient}`;
}
function getCols() {
  const v = Number(localStorage.getItem(colsKey()));
  if (v) return v;
  return innerWidth > innerHeight ? (innerWidth > 900 ? 8 : 6) : (innerWidth > 600 ? 5 : 3);
}
function setCols(n) {
  n = Math.min(20, Math.max(1, n));
  localStorage.setItem(colsKey(), n);
  applyCols();
}
function applyCols() {
  const n = getCols();
  document.documentElement.style.setProperty("--cols", n);
  $("cols").value = n;
  // 大きく表示するときは中間サイズに差し替える
  const big = innerWidth / n * devicePixelRatio > 660;
  document.querySelectorAll(".tile img[data-id]").forEach((img) => {
    const want = `/api/images/${img.dataset.id}/${big ? "medium" : "thumb"}`;
    if (!img.src.endsWith(want)) img.src = want;
  });
}
$("cols").oninput = (e) => setCols(Number(e.target.value));
$("cols-minus").onclick = () => setCols(getCols() - 1);
$("cols-plus").onclick = () => setCols(getCols() + 1);
window.addEventListener("resize", applyCols);

// ---- グリッド ----

/// タイルに映る範囲(アプリの表示位置の調整と同じ計算)
function placeImage(img, w, h, x = 0.5, y = 0.5, zoom = 1) {
  if (!w || !h) { Object.assign(img.style, { width: "100%", height: "100%", left: 0, top: 0, objectFit: "cover" }); return; }
  const s = 1 / Math.min(w, h) * Math.max(1, zoom);
  const W = w * s, H = h * s;
  const left = Math.min(0, Math.max(1 - W, 0.5 - x * W));
  const top = Math.min(0, Math.max(1 - H, 0.5 - y * H));
  Object.assign(img.style, { width: W * 100 + "%", height: H * 100 + "%", left: left * 100 + "%", top: top * 100 + "%" });
}

function tileImg(imageId) {
  const img = document.createElement("img");
  img.loading = "lazy";
  img.decoding = "async";
  img.alt = "";
  if (imageId) {
    img.dataset.id = imageId;
    img.src = `/api/images/${imageId}/thumb`;
  }
  return img;
}

function render() {
  const f = state.folder;
  document.body.classList.toggle("stats-mode", !!state.stats);
  $("stats-tabs").hidden = !state.stats;
  $("stats").hidden = !state.stats;
  $("grid").hidden = !!state.stats;
  $("stats-btn").hidden = !!(f || state.favorites || state.stats);
  if (state.stats) { renderStats(); return; }
  $("title").textContent = state.favorites ? "お気に入り" : f ? f.name : "View Fans";
  $("back").style.visibility = f || state.favorites ? "visible" : "hidden";
  $("upload-btn").hidden = !f;
  $("select-btn").hidden = !state.items.length;
  const grid = $("grid");
  grid.replaceChildren();
  for (const sub of state.folders) {
    const t = document.createElement("div");
    t.className = "tile folder";
    const img = tileImg(sub.cover_image_id);
    if (sub.cover_image_id) img.onload = () => placeImage(img, img.naturalWidth, img.naturalHeight,
                                                         sub.cover_crop_x, sub.cover_crop_y, sub.cover_crop_zoom);
    placeImage(img, 0, 0);
    const label = document.createElement("div");
    label.className = "label";
    label.innerHTML = `<b></b><span></span>`;
    label.querySelector("b").textContent = sub.name;
    label.querySelector("span").textContent = (sub.child_count ? `📁 ${sub.child_count}  ` : "") + `🖼 ${sub.item_count}`;
    t.append(img, label);
    t.onclick = () => { if (!state.selecting) location.hash = `#/f/${sub.id}`; };
    grid.append(t);
  }
  if (!f && !state.favorites) {
    const t = document.createElement("div");
    t.className = "tile special";
    t.innerHTML = `<div class="icon">♡</div><div class="label"><b>お気に入り</b><span></span></div>`;
    t.querySelector("span").textContent = `${state.favoriteCount} 枚`;
    t.onclick = () => { location.hash = "#/fav"; };
    grid.append(t);
  }
  state.items.forEach((it, i) => {
    const t = document.createElement("div");
    t.className = "tile image" + (it.favorite ? " fav" : "");
    t.dataset.item = it.id;
    const img = tileImg(it.image_id);
    placeImage(img, it.width, it.height, it.crop_x, it.crop_y, it.crop_zoom);
    const check = document.createElement("div");
    check.className = "check";
    t.append(img, check);
    t.onclick = () => state.selecting ? toggle(it.id, t) : openViewer(i);
    grid.append(t);
  });
  $("empty").textContent = state.favorites ? "お気に入りはありません" : "空のフォルダ";
  $("empty").hidden = state.folders.length + state.items.length > 0 || (!f && !state.favorites);
  applyCols();
}

// ---- 統計(閲覧時間・開いた回数の上位20件) ----

function duration(sec) {
  const t = Math.round(sec), h = Math.floor(t / 3600), m = Math.floor(t % 3600 / 60), s = t % 60;
  return h ? `${h}時間${m}分` : m ? `${m}分${s}秒` : `${s}秒`;
}

function renderStats() {
  $("title").textContent = "統計";
  $("back").style.visibility = "visible";
  $("upload-btn").hidden = true;
  $("select-btn").hidden = true;
  $("empty").hidden = true;
  document.querySelectorAll("#stats-tabs button").forEach((b) => b.classList.toggle("on", b.dataset.kind === state.stats));
  const list = $("stats");
  list.replaceChildren();
  if (!state.items.length) {
    $("empty").textContent = "まだ記録がありません";
    $("empty").hidden = false;
  }
  state.items.forEach((it, i) => {
    const row = document.createElement("div");
    row.className = "rank";
    const no = document.createElement("span");
    no.className = "no" + (i < 3 ? " top" : "");
    no.textContent = i + 1;
    const thumb = document.createElement("div");
    thumb.className = "tile";
    const img = tileImg(it.image_id);
    placeImage(img, it.width, it.height, it.crop_x, it.crop_y, it.crop_zoom);
    thumb.append(img);
    const name = document.createElement("div");
    name.className = "name";
    name.innerHTML = "<b></b><span></span>";
    name.querySelector("b").textContent = it.original_name || "名前なし";
    name.querySelector("span").textContent = it.folder_name || "";
    const val = document.createElement("div");
    val.className = "val";
    val.innerHTML = "<b></b><span></span>";
    const time = duration(it.view_seconds), count = `${it.view_count} 回`;
    val.querySelector("b").textContent = state.stats === "time" ? time : count;
    val.querySelector("span").textContent = state.stats === "time" ? count : time;
    row.append(no, thumb, name, val);
    row.onclick = () => openViewer(i);
    list.append(row);
  });
}
document.querySelectorAll("#stats-tabs button").forEach((b) => {
  b.onclick = () => { location.hash = `#/stats/${b.dataset.kind}`; };
});
$("stats-btn").onclick = () => { location.hash = "#/stats/time"; };

$("back").onclick = () => {
  if (state.stats) { location.hash = "#/"; return; }
  const p = !state.favorites && state.folder && state.folder.parent_id;
  location.hash = p ? `#/f/${p}` : "#/";
};

// ---- 選択とダウンロード ----

function setSelecting(on) {
  state.selecting = on;
  state.selected.clear();
  document.body.classList.toggle("selecting", on);
  $("selectbar").hidden = !on;
  document.querySelectorAll(".tile.selected").forEach((t) => t.classList.remove("selected"));
  updateSelCount();
}
function toggle(id, tile) {
  if (state.selected.has(id)) state.selected.delete(id); else state.selected.add(id);
  tile.classList.toggle("selected", state.selected.has(id));
  updateSelCount();
}
function updateSelCount() {
  $("sel-count").textContent = `${state.selected.size} 枚を選択`;
  $("sel-download").disabled = state.selected.size === 0;
}
$("select-btn").onclick = () => setSelecting(!state.selecting);
$("sel-done").onclick = () => setSelecting(false);
$("sel-all").onclick = () => {
  const all = state.selected.size === state.items.length;
  state.selected = new Set(all ? [] : state.items.map((it) => it.id));
  document.querySelectorAll(".tile.image").forEach((t) =>
    t.classList.toggle("selected", state.selected.has(Number(t.dataset.item))));
  updateSelCount();
};
$("sel-download").onclick = () => {
  const ids = state.items.filter((it) => state.selected.has(it.id)).map((it) => it.id);
  if (ids.length === 1) { location.href = `/api/items/${ids[0]}/download`; return; }
  const form = $("zip-form");
  form.elements.namedItem("ids").value = ids.join(",");
  form.elements.namedItem("name").value = state.favorites ? "お気に入り" : state.folder ? state.folder.name : "viewfans";
  form.submit();
};

// ---- アップロード(1枚ずつ順番に送る) ----

$("upload-btn").onclick = () => $("file").click();
$("file").onchange = (e) => { upload([...e.target.files]); e.target.value = ""; };

let dragDepth = 0;
window.addEventListener("dragenter", (e) => {
  if (!state.folder || !e.dataTransfer.types.includes("Files")) return;
  dragDepth++;
  $("drop").hidden = false;
});
window.addEventListener("dragleave", () => { if (--dragDepth <= 0) { dragDepth = 0; $("drop").hidden = true; } });
window.addEventListener("dragover", (e) => { if (state.folder) e.preventDefault(); });
window.addEventListener("drop", (e) => {
  e.preventDefault();
  dragDepth = 0;
  $("drop").hidden = true;
  if (state.folder) upload([...e.dataTransfer.files].filter((f) => f.type.startsWith("image/") || /\.(heic|heif|webp)$/i.test(f.name)));
});

async function upload(files) {
  if (!files.length || !state.folder) return;
  const fid = state.folder.id;
  let added = 0, dup = 0;
  const failed = [];
  $("progress").hidden = false;
  for (let i = 0; i < files.length; i++) {
    $("progress-text").textContent = `アップロード中 ${i} / ${files.length}`;
    $("progress-bar").style.width = `${i / files.length * 100}%`;
    const body = new FormData();
    body.append("file", files[i], files[i].name);
    try {
      const r = await api(`/api/folders/${fid}/items`, { method: "POST", body });
      if (r.duplicate) dup++; else added++;
    } catch (err) {
      failed.push(`${files[i].name}: ${err.message}`);
    }
  }
  $("progress-bar").style.width = "100%";
  $("progress-text").textContent = `保存 ${added} 枚` + (dup ? `、保存済み ${dup} 枚` : "") + (failed.length ? `、失敗 ${failed.length} 枚` : "");
  if (failed.length) alert("失敗した画像:\n" + failed.join("\n"));
  setTimeout(() => { $("progress").hidden = true; }, 4000);
  if (state.folder && state.folder.id === fid) route();
}

// ---- 閲覧の記録(拡大表示で見た回数と時間。1秒未満は数えず、1回30分まで) ----

const views = {
  item: null, started: 0, acc: 0,
  pending: JSON.parse(localStorage.getItem("views.pending") || "{}"),
  outgoing: JSON.parse(localStorage.getItem("views.outgoing") || "null"),
  sending: false,
  save() {
    localStorage.setItem("views.pending", JSON.stringify(this.pending));
    if (this.outgoing) localStorage.setItem("views.outgoing", JSON.stringify(this.outgoing));
    else localStorage.removeItem("views.outgoing");
  },
  begin(id) {
    this.end();
    this.item = id;
    this.acc = 0;
    this.started = document.visibilityState === "visible" ? Date.now() : 0;
  },
  pause() {
    if (this.started) { this.acc += (Date.now() - this.started) / 1000; this.started = 0; }
  },
  resume() {
    if (this.item !== null && !this.started && document.visibilityState === "visible") this.started = Date.now();
  },
  end() {
    this.pause();
    if (this.item === null) return;
    const sec = Math.min(this.acc, 1800), id = this.item;
    this.item = null;
    this.acc = 0;
    if (sec < 1) return;
    const e = this.pending[id] || { count: 0, seconds: 0 };
    e.count += 1;
    e.seconds += sec;
    this.pending[id] = e;
    this.save();
  },
  async flush(keepalive = false) {
    if (this.sending) return;
    this.sending = true;
    try {
      for (;;) {
        if (!this.outgoing) {
          const ids = Object.keys(this.pending);
          if (!ids.length) return;
          this.outgoing = { batch_id: crypto.randomUUID(),
                            views: ids.map((id) => ({ id: Number(id), ...this.pending[id] })) };
          this.pending = {};
          this.save();
        }
        const res = await fetch("/api/items/views", { method: "POST", credentials: "same-origin", keepalive,
                                                      headers: { "Content-Type": "application/json" },
                                                      body: JSON.stringify(this.outgoing) });
        if (!res.ok) return;  // 送れなかった束は同じ ID のまま次の機会に再送する
        this.outgoing = null;
        this.save();
      }
    } catch (_) {
      // 通信できないときは次の機会に再送する
    } finally {
      this.sending = false;
    }
  },
};
document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "visible") views.resume();
  else { views.pause(); views.flush(true); }
});

// ---- 拡大表示 ----

function openViewer(i) {
  state.viewer = i;
  $("viewer").hidden = false;
  showViewer();
}
function showViewer() {
  const it = state.items[state.viewer];
  if (!it) return;
  if (views.item !== it.id) views.begin(it.id);
  const img = $("viewer-img");
  img.src = `/api/images/${it.image_id}/medium`;
  const original = new Image();
  original.onload = () => { if (state.items[state.viewer] === it) img.src = original.src; };
  original.src = `/api/images/${it.image_id}/original`;
  $("v-count").textContent = `${state.viewer + 1} / ${state.items.length}`;
  $("v-download").href = `/api/items/${it.id}/download`;
  $("v-fav").textContent = it.favorite ? "♥" : "♡";
  $("v-fav").title = it.favorite ? "お気に入りから外す" : "お気に入りに追加";
  $("v-prev").disabled = state.viewer === 0;
  $("v-next").disabled = state.viewer === state.items.length - 1;
}
function step(d) {
  const n = state.viewer + d;
  if (n < 0 || n >= state.items.length) return;
  state.viewer = n;
  showViewer();
}
async function toggleFavorite() {
  const it = state.items[state.viewer];
  if (!it) return;
  const on = !it.favorite;
  try {
    await api("/api/items/favorite", { method: "POST", headers: { "Content-Type": "application/json" },
                                      body: JSON.stringify({ ids: [it.id], favorite: on }) });
  } catch (err) { alert(err.message); return; }
  it.favorite = on;
  const tile = document.querySelector(`.tile.image[data-item="${it.id}"]`);
  if (tile) tile.classList.toggle("fav", on);
  showViewer();
}
$("v-fav").onclick = toggleFavorite;

function closeViewer(allowReload = true) {
  // お気に入りの一覧で外したものは、閉じたときに一覧から消す
  const reload = allowReload && state.viewer >= 0
    && ((state.favorites && state.items.some((it) => !it.favorite)) || state.stats);
  const wasOpen = state.viewer >= 0;
  views.end();
  state.viewer = -1;
  $("viewer").hidden = true;
  $("viewer-img").removeAttribute("src");
  if (wasOpen) views.flush().then(() => { if (reload) route(); });
}
$("v-close").onclick = () => closeViewer();
$("v-prev").onclick = () => step(-1);
$("v-next").onclick = () => step(1);
document.addEventListener("keydown", (e) => {
  if ($("viewer").hidden) return;
  if (e.key === "Escape") closeViewer();
  if (e.key === "ArrowLeft") step(-1);
  if (e.key === "ArrowRight") step(1);
  if (e.key === "f") toggleFavorite();
});
// スマホ: 左右のスワイプで前後、下スワイプで閉じる(拡大中は無視)
let touch = null;
$("viewer").addEventListener("touchstart", (e) => {
  touch = e.touches.length === 1 && (!visualViewport || visualViewport.scale <= 1.01)
    ? { x: e.touches[0].clientX, y: e.touches[0].clientY } : null;
}, { passive: true });
$("viewer").addEventListener("touchend", (e) => {
  if (!touch) return;
  const dx = e.changedTouches[0].clientX - touch.x, dy = e.changedTouches[0].clientY - touch.y;
  touch = null;
  if (Math.abs(dx) > 50 && Math.abs(dx) > Math.abs(dy)) step(dx < 0 ? 1 : -1);
  else if (dy > 80 && dy > Math.abs(dx)) closeViewer();
});

views.flush();
route();
