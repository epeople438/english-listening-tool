/* =============================================================
   English Listening — player app
   - Custom audio controls
   - Script / PDF tabs
   - Listening modes: free / loop / AB / blind / dictation
   - Keyboard shortcuts
   - Progress persistence (localStorage)
   - Swift bridge (WKScriptMessageHandler) for creator actions
   ============================================================= */

'use strict';

// ---------------- Bridge ----------------
const Bridge = (() => {
  const pending = new Map();
  const listeners = new Map();
  let seq = 0;

  const hasNative = !!(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.bridge);

  function send(action, payload = {}) {
    if (!hasNative) {
      return Promise.reject(new Error('bridge_unavailable'));
    }
    const reqId = ++seq;
    return new Promise((resolve, reject) => {
      pending.set(reqId, { resolve, reject });
      try {
        window.webkit.messageHandlers.bridge.postMessage({ action, payload, reqId });
      } catch (e) {
        pending.delete(reqId);
        reject(e);
      }
    });
  }

  function on(event, cb) {
    if (!listeners.has(event)) listeners.set(event, new Set());
    listeners.get(event).add(cb);
    return () => listeners.get(event).delete(cb);
  }

  // Swift calls these:
  window.bridge = {
    hasNative,
    send, on,
    _resolve(reqId, ok, data) {
      const p = pending.get(reqId);
      if (!p) return;
      pending.delete(reqId);
      ok ? p.resolve(data) : p.reject(new Error((data && data.message) || 'bridge_error'));
    },
    _emit(event, data) {
      const ls = listeners.get(event);
      if (ls) ls.forEach(fn => { try { fn(data); } catch (e) { console.warn(e); } });
    }
  };

  return { send, on, hasNative };
})();

// ---------------- State ----------------
const ctx = window.__GROUP__ || { id: 'default', name: 'Library' };
const lessons = Array.isArray(window.LESSONS) ? window.LESSONS : [];

const state = {
  currentLesson: null,
  cues: [],        // [{start,end,text,textZh}]
  activeIdx: -1,
  subMode: 'en',   // en | bi | zh | off
  listenMode: 'free', // free | loop | ab | blind | dictation
  ab: { a: null, b: null },
  speed: 1.0,
  trackEl: null,
  wasPlayingBeforeSeek: false,
};

const PROGRESS_KEY = `ELT.progress.${ctx.id}`;
const PREF_KEY = `ELT.pref.${ctx.id}`;

function loadProgress() {
  try { return JSON.parse(localStorage.getItem(PROGRESS_KEY) || '{}'); } catch { return {}; }
}
function saveProgress(map) {
  try { localStorage.setItem(PROGRESS_KEY, JSON.stringify(map)); } catch {}
}
function loadPrefs() {
  try { return JSON.parse(localStorage.getItem(PREF_KEY) || '{}'); } catch { return {}; }
}
function savePrefs(p) {
  try { localStorage.setItem(PREF_KEY, JSON.stringify(p)); } catch {}
}
const progressMap = loadProgress();
const prefs = loadPrefs();

// ---------------- DOM ----------------
const $ = sel => document.querySelector(sel);
const $$ = sel => Array.from(document.querySelectorAll(sel));

const audio = $('#audio');
const elList = $('#lessonList');
const elListEmpty = $('#libraryEmpty');
const elSearch = $('#search');

const elTitle = $('#currentTitle');
const elMeta = $('#currentMeta');
const elHero = $('.cue-hero');
const elCue = $('#currentCue');
const elCueZh = $('#currentCueZh');
const elCueList = $('#cueList');
const elCueEmpty = $('#cueEmpty');

const progressTrack = $('#progressTrack');
const progressFill = $('#progressFill');
const progressBuffer = $('#progressBuffer');
const progressThumb = $('#progressThumb');
const abA = $('#abMarkA');
const abB = $('#abMarkB');
const tCur = $('#tCur');
const tDur = $('#tDur');

const btnPlay = $('#btnPlay');
const iconPlay = $('#iconPlay');
const iconPause = $('#iconPause');
const btnBack10 = $('#btnBack10');
const btnFwd10 = $('#btnFwd10');
const btnPrevCue = $('#btnPrevCue');
const btnNextCue = $('#btnNextCue');
const btnSpeed = $('#btnSpeed');
const speedPop = $('#speedPop');
const elVolume = $('#volume');
const modeStatus = $('#modeStatus');

const tabPdf = $('#tabPdf');
const pdfFrame = $('#pdfFrame');
const pdfEmpty = $('#pdfEmpty');

// ---------------- Utilities ----------------
const clamp = (n, a, b) => Math.max(a, Math.min(b, n));

function fmtTime(sec) {
  if (!isFinite(sec) || sec < 0) return '00:00';
  const m = Math.floor(sec / 60);
  const s = Math.floor(sec % 60);
  return `${String(m).padStart(2,'0')}:${String(s).padStart(2,'0')}`;
}

function withPdfViewParams(url) {
  if (!url) return url;
  const fitParams = 'zoom=page-width&view=FitH&pagemode=none';
  const parts = url.split('#');
  if (parts.length === 1) return `${url}#${fitParams}`;
  const base = parts[0];
  const hash = parts.slice(1).join('#');
  if (/(\b|&)zoom=/.test(hash)) return url;
  return hash.trim() ? `${base}#${hash}&${fitParams}` : `${base}#${fitParams}`;
}

function splitBiLine(txt) {
  // Bilingual VTT usually: "English line\n中文翻译" per cue.
  const raw = (txt || '').replace(/\r/g, '');
  const parts = raw.split('\n').map(s => s.trim()).filter(Boolean);
  if (parts.length >= 2) {
    const last = parts[parts.length - 1];
    const head = parts.slice(0, -1).join(' ');
    const hasCJK = /[\u4e00-\u9fff]/.test(last);
    if (hasCJK && head) return { en: head, zh: last };
  }
  return { en: raw.replace(/\n+/g, ' ').trim(), zh: '' };
}

// ---------------- Theme ----------------
function applyTheme(t) {
  const theme = (t === 'dark') ? 'dark' : 'light';
  document.body.setAttribute('data-theme', theme);
  prefs.theme = theme;
  savePrefs(prefs);
}

// ---------------- Lesson list ----------------
function lessonProgressPercent(id) {
  const p = progressMap[id];
  if (!p || !p.duration) return 0;
  return clamp(Math.round((p.pos / p.duration) * 100), 0, 100);
}

function renderLessonList(filter = '') {
  const q = filter.trim().toLowerCase();
  elList.innerHTML = '';

  if (lessons.length === 0) {
    elListEmpty.classList.remove('hidden');
    return;
  }
  elListEmpty.classList.add('hidden');

  const filtered = lessons.filter(l =>
    (l.title || '').toLowerCase().includes(q) ||
    (l.id || '').toLowerCase().includes(q)
  );

  filtered.forEach(l => {
    const item = document.createElement('div');
    item.className = 'lesson-item';
    item.dataset.id = l.id;

    const title = document.createElement('div');
    title.className = 'lesson-title';
    title.textContent = l.title || l.id;

    const meta = document.createElement('div');
    meta.className = 'lesson-meta';
    const badges = [];
    if (l.vtt_bi) badges.push('中英');
    else if (l.vtt_en) badges.push('英字幕');
    if (l.pdf) badges.push('PDF');
    meta.innerHTML = badges.map(b => `<span class="badge">${b}</span>`).join('');

    const pct = lessonProgressPercent(l.id);
    if (pct > 0) {
      const prog = document.createElement('div');
      const done = progressMap[l.id]?.finished;
      prog.className = 'lesson-progress' + (done ? ' done' : '');
      prog.innerHTML = `<span style="width:${done ? 100 : pct}%"></span>`;
      item.appendChild(title);
      item.appendChild(meta);
      item.appendChild(prog);
    } else {
      item.appendChild(title);
      item.appendChild(meta);
    }

    item.addEventListener('click', () => selectLesson(l));
    elList.appendChild(item);
  });

  if (state.currentLesson) {
    const cur = elList.querySelector(`.lesson-item[data-id="${CSS.escape(state.currentLesson.id)}"]`);
    if (cur) cur.classList.add('active');
  }
}

function highlightLessonItem(lesson) {
  const prev = elList.querySelector('.lesson-item.active');
  if (prev) prev.classList.remove('active');
  const cur = elList.querySelector(`.lesson-item[data-id="${CSS.escape(lesson.id)}"]`);
  if (cur) {
    cur.classList.add('active');
    cur.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
  }
}

// ---------------- Cues / subtitles ----------------
function clearTrack() {
  state.cues = [];
  state.activeIdx = -1;
  elCueList.innerHTML = '';
  elCueEmpty.classList.remove('hidden');
  updateHeroCue(-1);
  if (state.trackEl) { state.trackEl.remove(); state.trackEl = null; }
  for (const tt of audio.textTracks) tt.mode = 'disabled';
}

function buildCueList() {
  elCueList.innerHTML = '';
  elCueEmpty.classList.toggle('hidden', state.cues.length > 0);

  state.cues.forEach((c, idx) => {
    const div = document.createElement('div');
    div.className = 'cue-item';
    div.dataset.idx = String(idx);

    const t = document.createElement('div');
    t.className = 'cue-time';
    t.textContent = `${fmtTime(c.start)} — ${fmtTime(c.end)}`;

    const b = document.createElement('div');
    b.className = 'cue-body';
    if (c.textZh) {
      b.innerHTML = `<span class="en">${escapeHtml(c.text)}</span><span class="zh">${escapeHtml(c.textZh)}</span>`;
    } else {
      b.textContent = c.text || '';
    }

    div.appendChild(t);
    div.appendChild(b);

    div.addEventListener('click', (ev) => {
      const shift = ev.shiftKey;
      audio.currentTime = c.start + 0.01;
      audio.play().catch(() => {});
      if (shift) {
        setListenMode('loop');
      }
    });
    elCueList.appendChild(div);
  });
}

function escapeHtml(s) {
  return String(s).replace(/[&<>"']/g, ch => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[ch]));
}

function scrollActiveIntoView() {
  const item = elCueList.querySelector('.cue-item.active');
  if (!item) return;
  const c = elCueList;
  const cRect = c.getBoundingClientRect();
  const iRect = item.getBoundingClientRect();
  const delta = (iRect.top - cRect.top) - (cRect.height / 2) + (iRect.height / 2);
  if (Math.abs(delta) < 8) return;
  c.scrollBy({ top: delta, behavior: 'smooth' });
}

function updateHeroCue(idx) {
  elHero.classList.toggle('blind', state.listenMode === 'blind');
  elHero.classList.toggle('dict', state.listenMode === 'dictation');

  if (idx < 0 || idx >= state.cues.length) {
    elCue.classList.add('dim');
    elCue.textContent = state.cues.length ? '准备开始 · 点播放或选择句子' : '这一课还没有生成字幕';
    elCueZh.textContent = '';
    return;
  }
  const c = state.cues[idx];
  elCue.classList.remove('dim');

  // blind: hide EN, show ZH; dictation: hide both (css handles)
  if (state.listenMode === 'blind') {
    elCue.textContent = c.text || '';
    elCueZh.textContent = c.textZh || '';
  } else if (state.subMode === 'off') {
    elCue.textContent = '';
    elCueZh.textContent = '';
  } else if (state.subMode === 'zh') {
    elCue.textContent = c.textZh || c.text || '';
    elCueZh.textContent = '';
  } else if (state.subMode === 'bi') {
    elCue.textContent = c.text || '';
    elCueZh.textContent = c.textZh || '';
  } else {
    elCue.textContent = c.text || '';
    elCueZh.textContent = '';
  }
}

function setActive(idx) {
  if (idx === state.activeIdx) return;
  const prev = elCueList.querySelector('.cue-item.active');
  if (prev) prev.classList.remove('active');
  state.activeIdx = idx;
  if (idx >= 0) {
    const item = elCueList.querySelector(`.cue-item[data-idx="${idx}"]`);
    if (item) item.classList.add('active');
    scrollActiveIntoView();
  }
  updateHeroCue(idx);
}

function attachVtt(url, lang) {
  clearTrack();
  if (!url) { updateHeroCue(-1); return; }

  const track = document.createElement('track');
  track.kind = 'subtitles';
  track.label = lang;
  track.srclang = lang === 'zh' ? 'zh' : 'en';
  track.src = url;
  audio.appendChild(track);
  state.trackEl = track;

  setTimeout(() => {
    const tt = track.track;
    tt.mode = 'hidden';

    const started = Date.now();
    const t = setInterval(() => {
      if (tt.cues && tt.cues.length > 0) {
        clearInterval(t);
        const raw = Array.from(tt.cues).map(c => ({
          start: c.startTime,
          end: c.endTime,
          text: c.text || '',
        }));
        state.cues = raw.map(c => {
          if (lang === 'bi') {
            const { en, zh } = splitBiLine(c.text);
            return { start: c.start, end: c.end, text: en, textZh: zh };
          }
          return { start: c.start, end: c.end, text: c.text.replace(/\n+/g, ' ').trim(), textZh: '' };
        });
        buildCueList();
        updateHeroCue(-1);
      } else if (Date.now() - started > 6000) {
        clearInterval(t);
      }
    }, 80);
  }, 40);
}

function applySubtitleSource() {
  if (!state.currentLesson) return;
  const L = state.currentLesson;
  const mode = state.subMode;
  if (mode === 'off') { clearTrack(); return; }

  // Always prefer bilingual for richer data, then project down.
  if (L.vtt_bi) {
    attachVtt(L.vtt_bi, 'bi');
  } else if (mode === 'zh') {
    attachVtt(L.vtt_en || '', 'en'); // no zh-only → show whatever we have
  } else {
    attachVtt(L.vtt_en || '', 'en');
  }
}

// ---------------- Playback ----------------
function setLesson(lesson) {
  state.currentLesson = lesson;
  elTitle.textContent = lesson.title || lesson.id;

  const pct = lessonProgressPercent(lesson.id);
  const finished = progressMap[lesson.id]?.finished;
  const metaBits = [];
  if (lesson.vtt_bi) metaBits.push('中英字幕');
  else if (lesson.vtt_en) metaBits.push('仅英字幕');
  else metaBits.push('暂无字幕');
  if (lesson.pdf) metaBits.push('含讲义');
  if (pct > 0) metaBits.push(finished ? '已听完' : `已听 ${pct}%`);
  elMeta.textContent = metaBits.join(' · ');

  audio.src = lesson.audio || '';
  audio.load();

  // PDF tab
  const hasPdf = !!lesson.pdf;
  tabPdf.disabled = !hasPdf;
  if (hasPdf) {
    const url = withPdfViewParams(lesson.pdf);
    pdfFrame.src = url;
    pdfFrame.classList.remove('hidden');
    pdfEmpty.classList.add('hidden');
  } else {
    pdfFrame.removeAttribute('src');
    pdfFrame.classList.add('hidden');
    pdfEmpty.classList.remove('hidden');
    if (activeTab === 'pdf') switchTab('script');
  }

  applySubtitleSource();
  clearAB();

  // Restore position
  const saved = progressMap[lesson.id];
  if (saved && saved.pos && saved.duration && saved.pos < saved.duration - 2) {
    audio.addEventListener('loadedmetadata', () => {
      audio.currentTime = saved.pos;
    }, { once: true });
  }

  highlightLessonItem(lesson);
}

function selectLesson(lesson) {
  setLesson(lesson);
  audio.play().catch(() => {});
}

function togglePlay() {
  if (!state.currentLesson) return;
  if (audio.paused) audio.play().catch(() => {});
  else audio.pause();
}

function updatePlayIcon() {
  iconPlay.classList.toggle('hidden', !audio.paused);
  iconPause.classList.toggle('hidden', audio.paused);
}

function binSearchCue(t) {
  const cs = state.cues;
  let lo = 0, hi = cs.length - 1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    const c = cs[mid];
    if (t >= c.start && t < c.end) return mid;
    if (t < c.start) hi = mid - 1;
    else lo = mid + 1;
  }
  return -1;
}

function jumpToCue(delta) {
  if (!state.cues.length) return;
  let idx;
  if (state.activeIdx >= 0) idx = state.activeIdx + delta;
  else idx = binSearchCue(audio.currentTime) + delta;
  idx = clamp(idx, 0, state.cues.length - 1);
  const c = state.cues[idx];
  if (c) {
    audio.currentTime = c.start + 0.01;
    audio.play().catch(() => {});
  }
}

// ---------------- Listening modes ----------------
function setListenMode(m) {
  state.listenMode = m;
  $$('.mode-chip[data-mode]').forEach(el => el.classList.toggle('active', el.dataset.mode === m));
  if (m !== 'ab') clearAB();
  updateModeStatus();
  updateHeroCue(state.activeIdx);
}

function setSubMode(m) {
  state.subMode = m;
  prefs.subMode = m;
  savePrefs(prefs);
  $$('.mode-chip[data-sub]').forEach(el => el.classList.toggle('active', el.dataset.sub === m));
  applySubtitleSource();
}

function updateModeStatus() {
  const bits = [];
  if (state.listenMode === 'loop') bits.push('⟳ 当前句循环');
  if (state.listenMode === 'ab') {
    if (state.ab.a == null && state.ab.b == null) bits.push('A-B：按 B 设 A 点');
    else if (state.ab.b == null) bits.push(`A=${fmtTime(state.ab.a)} · 再按 B 设 B 点`);
    else bits.push(`A-B ${fmtTime(state.ab.a)}→${fmtTime(state.ab.b)}`);
  }
  if (state.listenMode === 'blind') bits.push('盲听：英文已隐藏');
  if (state.listenMode === 'dictation') bits.push('听写：字幕全部隐藏');
  modeStatus.textContent = bits.join('  ');
}

function clearAB() {
  state.ab.a = null;
  state.ab.b = null;
  abA.classList.add('hidden');
  abB.classList.add('hidden');
}

function toggleABPoint() {
  if (state.listenMode !== 'ab') setListenMode('ab');
  const t = audio.currentTime;
  if (state.ab.a == null) {
    state.ab.a = t;
  } else if (state.ab.b == null) {
    if (t <= state.ab.a + 0.2) { /* too close, reset A */ state.ab.a = t; }
    else state.ab.b = t;
  } else {
    // reset cycle
    state.ab.a = t;
    state.ab.b = null;
  }
  renderABMarkers();
  updateModeStatus();
}

function renderABMarkers() {
  const dur = audio.duration || 0;
  if (!dur) { abA.classList.add('hidden'); abB.classList.add('hidden'); return; }
  if (state.ab.a != null) {
    abA.style.left = (state.ab.a / dur * 100) + '%';
    abA.classList.remove('hidden');
  } else abA.classList.add('hidden');
  if (state.ab.b != null) {
    abB.style.left = (state.ab.b / dur * 100) + '%';
    abB.classList.remove('hidden');
  } else abB.classList.add('hidden');
}

// ---------------- Progress bar ----------------
function renderProgress() {
  const dur = audio.duration || 0;
  if (!dur) { progressFill.style.width = '0%'; return; }
  progressFill.style.width = (audio.currentTime / dur * 100) + '%';
  progressThumb.style.left = (audio.currentTime / dur * 100) + '%';
  tCur.textContent = fmtTime(audio.currentTime);
  tDur.textContent = fmtTime(dur);
}

function renderBuffer() {
  const dur = audio.duration || 0;
  if (!dur || !audio.buffered.length) return;
  const end = audio.buffered.end(audio.buffered.length - 1);
  progressBuffer.style.width = (end / dur * 100) + '%';
}

// Drag seek
(function bindProgressDrag() {
  let dragging = false;
  function pctFromEvent(e) {
    const r = progressTrack.getBoundingClientRect();
    const x = (e.clientX ?? (e.touches && e.touches[0].clientX) ?? 0) - r.left;
    return clamp(x / r.width, 0, 1);
  }
  function seek(e) {
    const dur = audio.duration || 0;
    if (!dur) return;
    audio.currentTime = pctFromEvent(e) * dur;
  }
  progressTrack.addEventListener('mousedown', (e) => {
    dragging = true;
    progressTrack.classList.add('dragging');
    state.wasPlayingBeforeSeek = !audio.paused;
    if (state.wasPlayingBeforeSeek) audio.pause();
    seek(e);
  });
  window.addEventListener('mousemove', (e) => { if (dragging) seek(e); });
  window.addEventListener('mouseup', () => {
    if (!dragging) return;
    dragging = false;
    progressTrack.classList.remove('dragging');
    if (state.wasPlayingBeforeSeek) audio.play().catch(() => {});
  });
})();

// ---------------- Persistence ----------------
let lastSavedAt = 0;
function persistPlayback() {
  if (!state.currentLesson) return;
  const now = Date.now();
  if (now - lastSavedAt < 1500) return;
  lastSavedAt = now;
  const id = state.currentLesson.id;
  const dur = audio.duration || 0;
  const pos = audio.currentTime || 0;
  const finished = dur > 0 && pos >= dur - 2;
  progressMap[id] = { pos, duration: dur, finished, at: now };
  saveProgress(progressMap);
}

// ---------------- Audio event handlers ----------------
audio.addEventListener('play', updatePlayIcon);
audio.addEventListener('pause', updatePlayIcon);
audio.addEventListener('loadedmetadata', () => { renderProgress(); renderBuffer(); renderABMarkers(); });
audio.addEventListener('progress', renderBuffer);
audio.addEventListener('ended', () => {
  persistPlayback();
  updatePlayIcon();
});

audio.addEventListener('timeupdate', () => {
  renderProgress();
  persistPlayback();

  // Mode: AB
  if (state.listenMode === 'ab' && state.ab.a != null && state.ab.b != null) {
    if (audio.currentTime >= state.ab.b) {
      audio.currentTime = state.ab.a + 0.001;
    }
  }

  // Mode: loop (single cue)
  if (state.listenMode === 'loop' && state.activeIdx >= 0) {
    const c = state.cues[state.activeIdx];
    if (c && audio.currentTime >= c.end - 0.02) {
      audio.currentTime = c.start + 0.001;
    }
  }

  // Cue highlight
  if (state.cues.length) setActive(binSearchCue(audio.currentTime));
});

// Update the current lesson's progress bar in the sidebar every ~8s
// without re-rendering the whole list (which would disturb search focus).
setInterval(() => {
  if (!state.currentLesson) return;
  const el = elList.querySelector(`.lesson-item[data-id="${CSS.escape(state.currentLesson.id)}"] .lesson-progress > span`);
  const pct = lessonProgressPercent(state.currentLesson.id);
  if (el) el.style.width = pct + '%';
}, 8000);

// ---------------- Tabs ----------------
let activeTab = 'script';
function switchTab(name) {
  activeTab = name;
  $$('.tab').forEach(t => t.classList.toggle('active', t.dataset.tab === name));
  $$('.tab-panel').forEach(p => p.classList.toggle('active', p.dataset.tab === name));
}
$$('.tab').forEach(t => t.addEventListener('click', () => {
  if (t.disabled) return;
  switchTab(t.dataset.tab);
}));

// ---------------- Modal & Toast ----------------
const modalRoot = $('#modalRoot');
const modalTitle = $('#modalTitle');
const modalBody = $('#modalBody');
const modalFoot = $('#modalFoot');
const toastRoot = $('#toastRoot');

function toast(msg, kind = 'info', ms = 2400) {
  const el = document.createElement('div');
  el.className = 'toast ' + (kind === 'ok' ? 'ok' : kind === 'err' ? 'err' : '');
  el.textContent = msg;
  toastRoot.appendChild(el);
  setTimeout(() => { el.style.opacity = '0'; el.style.transition = 'opacity .3s'; }, ms - 300);
  setTimeout(() => el.remove(), ms);
}

function closeModal() {
  modalRoot.classList.add('hidden');
  modalBody.innerHTML = '';
  modalFoot.innerHTML = '';
}
modalRoot.addEventListener('click', (e) => {
  if (e.target.classList.contains('modal-backdrop')) closeModal();
});

function openModal({ title, bodyHTML, buttons }) {
  modalTitle.textContent = title || '';
  modalBody.innerHTML = bodyHTML || '';
  modalFoot.innerHTML = '';
  (buttons || []).forEach(b => {
    const btn = document.createElement('button');
    btn.className = 'act ' + (b.primary ? 'primary' : b.danger ? 'danger' : 'ghost');
    btn.textContent = b.label;
    btn.addEventListener('click', () => b.onClick && b.onClick());
    modalFoot.appendChild(btn);
  });
  modalRoot.classList.remove('hidden');
  const firstInput = modalBody.querySelector('input,textarea');
  if (firstInput) setTimeout(() => firstInput.focus(), 50);
}

// ---------------- Group popover ----------------
const groupPop = $('#groupPop');
const gpList = $('#gpList');

async function refreshGroupPill() {
  if (!Bridge.hasNative) {
    $('#groupName').textContent = ctx.name || '—';
    return;
  }
  try {
    const { groups, currentId } = await Bridge.send('listGroups');
    const cur = groups.find(g => g.id === currentId) || groups[0];
    if (cur) {
      $('#groupName').textContent = cur.name;
      const pending = Math.max(0, (cur.mp3Count || 0) - (cur.lessonCount || 0));
      const parts = [];
      parts.push(`${cur.lessonCount || 0} 课`);
      if (pending > 0) parts.push(`${pending} 待处理`);
      $('#groupStats').textContent = parts.join(' · ');
    }
  } catch {}
}

async function openGroupPop() {
  if (!Bridge.hasNative) {
    toast('独立 HTML 预览模式，无法管理资料组', 'info');
    return;
  }
  try {
    const { groups, currentId } = await Bridge.send('listGroups');
    gpList.innerHTML = '';
    groups.forEach(g => {
      const row = document.createElement('div');
      row.className = 'gp-item' + (g.id === currentId ? ' current' : '');
      row.innerHTML = `<span class="gp-item-name">${escapeHtml(g.name)}</span>
        <span class="gp-item-stats">${g.lessonCount || 0}</span>`;
      row.addEventListener('click', async () => {
        hideGroupPop();
        try { await Bridge.send('switchGroup', { id: g.id }); } catch (e) { toast(e.message, 'err'); }
      });
      gpList.appendChild(row);
    });
    groupPop.classList.remove('hidden');
  } catch (e) { toast(e.message, 'err'); }
}
function hideGroupPop() { groupPop.classList.add('hidden'); }

document.addEventListener('click', (e) => {
  const pill = $('#groupBtn');
  if (!groupPop.contains(e.target) && !pill.contains(e.target)) hideGroupPop();
  if (!speedPop.contains(e.target) && !btnSpeed.contains(e.target)) speedPop.classList.add('hidden');
});

$('#groupBtn').addEventListener('click', (e) => {
  e.stopPropagation();
  if (groupPop.classList.contains('hidden')) openGroupPop(); else hideGroupPop();
});

$('#gpNew').addEventListener('click', () => {
  hideGroupPop();
  openModal({
    title: '新建资料组',
    bodyHTML: `
      <p>给这个组起个名字（例如 <b>Podcast</b> / <b>VOA</b> / <b>Courses</b>）。新组默认为空，后续通过顶栏按钮导入素材。</p>
      <input type="text" id="grpName" placeholder="例如：Podcast" />
    `,
    buttons: [
      { label: '取消', onClick: closeModal },
      { label: '创建', primary: true, onClick: async () => {
          const name = ($('#grpName').value || '').trim();
          if (!name) { toast('请先填写名称', 'err'); return; }
          try {
            await Bridge.send('createGroup', { name });
            closeModal();
          } catch (e) { toast(e.message, 'err'); }
        } }
    ]
  });
});
$('#gpImport').addEventListener('click', async () => {
  hideGroupPop();
  try { await Bridge.send('importPack'); } catch (e) { toast(e.message, 'err'); }
});
$('#gpReveal').addEventListener('click', async () => {
  hideGroupPop();
  try { await Bridge.send('revealInFinder'); } catch (e) { toast(e.message, 'err'); }
});
$('#gpDelete').addEventListener('click', () => {
  hideGroupPop();
  openModal({
    title: '删除当前资料组？',
    bodyHTML: `<p>将删除该组内的 MP3 / PDF / 字幕 / 课程索引，<b>不可恢复</b>。确认继续？</p>`,
    buttons: [
      { label: '取消', onClick: closeModal },
      { label: '确认删除', danger: true, primary: true, onClick: async () => {
          try { await Bridge.send('deleteCurrentGroup'); closeModal(); } catch (e) { toast(e.message, 'err'); }
        } }
    ]
  });
});

// ---------------- Toolbar actions ----------------
$('#actAddMp3').addEventListener('click', async () => {
  if (!Bridge.hasNative) return toast('预览模式不可用', 'err');
  try {
    const r = await Bridge.send('importMP3');
    if (r && r.count > 0) {
      toast(`已导入 ${r.count} 个 MP3`, 'ok');
      refreshGroupPill();
    }
  } catch (e) { toast(e.message, 'err'); }
});
$('#actAddPdf').addEventListener('click', async () => {
  if (!Bridge.hasNative) return toast('预览模式不可用', 'err');
  try {
    const r = await Bridge.send('importPDF');
    if (r && r.count > 0) toast(`已导入 ${r.count} 个 PDF`, 'ok');
  } catch (e) { toast(e.message, 'err'); }
});
$('#actGenerate').addEventListener('click', async () => {
  if (!Bridge.hasNative) return toast('预览模式不可用', 'err');
  TaskCenter.open(true);
  try {
    await Bridge.send('generateSubtitles');
  } catch (e) { toast(e.message, 'err'); }
});
$('#actExport').addEventListener('click', async () => {
  if (!Bridge.hasNative) return toast('预览模式不可用', 'err');
  try { await Bridge.send('exportPack'); } catch (e) { toast(e.message, 'err'); }
});
$('#actImportPack').addEventListener('click', async () => {
  if (!Bridge.hasNative) return toast('预览模式不可用', 'err');
  try { await Bridge.send('importPack'); } catch (e) { toast(e.message, 'err'); }
});

// ---------------- Task Center ----------------
const TaskCenter = (() => {
  const panel = $('#taskCenter');
  const fab = $('#tcFab');
  const fabCount = $('#tcFabCount');
  const listEl = $('#tcList');
  const summaryEl = $('#tcSummary');
  const rawLog = $('#tcRawLog');
  const byId = new Map();
  let rawBuf = '';

  function open(clear = false) {
    panel.classList.remove('hidden');
    fab.classList.add('hidden');
    if (clear) { listEl.innerHTML = ''; rawLog.textContent = ''; rawBuf = ''; byId.clear(); summaryEl.textContent = '准备中…'; }
  }
  function minimize() {
    panel.classList.add('hidden');
    const active = Array.from(byId.values()).filter(t => t.state === 'running').length;
    if (active > 0) { fab.classList.remove('hidden'); fabCount.textContent = active; }
    else fab.classList.add('hidden');
  }
  function close() {
    panel.classList.add('hidden');
    fab.classList.add('hidden');
  }

  function render(it) {
    let row = byId.get(it.id);
    if (!row) {
      row = document.createElement('div');
      row.className = 'tc-item';
      row.innerHTML = `<span class="dot"></span><span class="name"></span><span class="state"></span>`;
      listEl.appendChild(row);
      byId.set(it.id, row);
      row.nameEl = row.querySelector('.name');
      row.stateEl = row.querySelector('.state');
    }
    row.className = 'tc-item ' + (it.state || '');
    row.state = it.state;
    row.nameEl.textContent = it.name;
    row.stateEl.textContent = it.detail || stateLabel(it.state);
  }
  function stateLabel(s) {
    return {running: '处理中…', ok: '完成', fail: '失败', skip: '跳过', queued: '排队中'}[s] || '';
  }
  function appendLog(line) {
    rawBuf += line;
    if (rawBuf.length > 100000) rawBuf = rawBuf.slice(-80000);
    rawLog.textContent = rawBuf;
    rawLog.scrollTop = rawLog.scrollHeight;
  }
  function setSummary(text) { summaryEl.textContent = text; }

  $('#tcMin').addEventListener('click', minimize);
  $('#tcClose').addEventListener('click', close);
  fab.addEventListener('click', () => open(false));

  return { open, minimize, close, render, appendLog, setSummary };
})();

// Parse submaker.sh log lines into per-file items.
function parseLogLine(line) {
  const clean = line.replace(/\x1b\[[0-9;]*m/g, '');
  // [hh:mm:ss] [EN] file.mp3 -> foo.en.vtt
  let m = clean.match(/\[(EN|ZH\/BI)\]\s+(.+?)(?:\s+->\s+|\s+->\s+|\s*$)/);
  if (m) {
    const stage = m[1];
    const name = m[2].replace(/\s+->.*$/, '').trim();
    const id = name;
    TaskCenter.render({ id, name, state: 'running', detail: stage === 'EN' ? '英文字幕生成中…' : '中英翻译中…' });
    return;
  }
  m = clean.match(/\[SKIP (EN|ZH\/BI)\]\s+(.+?)\s+\(/);
  if (m) {
    const name = m[2];
    const id = name;
    TaskCenter.render({ id, name, state: 'skip', detail: m[1] === 'EN' ? '英文已存在' : '中英已存在' });
    return;
  }
  m = clean.match(/ERROR:\s+(?:whisper failed for|missing English VTT for)\s+(.+?)\./);
  if (m) {
    const name = m[1];
    TaskCenter.render({ id: name, name, state: 'fail', detail: '失败' });
    return;
  }
  m = clean.match(/English VTT OK:\s+(\d+).*Chinese OK:\s+(\d+).*Bilingual OK:\s+(\d+).*Failed:\s+(\d+)/);
  if (m) {
    TaskCenter.setSummary(`完成 · 英文 ${m[1]} · 中文 ${m[2]} · 中英 ${m[3]} · 失败 ${m[4]}`);
    return;
  }
  if (/Starting batch:\s+(\d+)/.test(clean)) {
    TaskCenter.setSummary(clean.match(/Starting batch:\s+\d+\s+mp3/)[0]);
  }
}

Bridge.on('taskLog', (payload) => {
  const line = payload.line || '';
  TaskCenter.appendLog(line);
  line.split('\n').forEach(parseLogLine);
});
Bridge.on('taskComplete', (payload) => {
  if (payload && payload.ok) {
    toast('字幕生成完成', 'ok');
    TaskCenter.setSummary(payload.summary || '全部完成');
    // Reload page to pick up new lessons.js
    setTimeout(() => location.reload(), 600);
  } else {
    toast(`字幕生成失败：${payload?.message || ''}`, 'err');
    TaskCenter.setSummary('失败：' + (payload?.message || ''));
  }
});
Bridge.on('groupChanged', () => { location.reload(); });
Bridge.on('toast', (payload) => toast(payload.message, payload.kind || 'info'));

// ---------------- Speed popover ----------------
btnSpeed.addEventListener('click', (e) => {
  e.stopPropagation();
  speedPop.classList.toggle('hidden');
});
$$('.speed-opt').forEach(el => el.addEventListener('click', () => {
  const v = parseFloat(el.dataset.v);
  state.speed = v;
  audio.playbackRate = v;
  btnSpeed.textContent = v.toFixed(v < 1 ? 2 : 1) + '×';
  $$('.speed-opt').forEach(x => x.classList.toggle('active', x === el));
  speedPop.classList.add('hidden');
}));

// Volume
elVolume.addEventListener('input', () => { audio.volume = parseFloat(elVolume.value); prefs.vol = audio.volume; savePrefs(prefs); });

// Player buttons
btnPlay.addEventListener('click', togglePlay);
btnBack10.addEventListener('click', () => { audio.currentTime = clamp(audio.currentTime - 5, 0, audio.duration || 1e9); });
btnFwd10.addEventListener('click', () => { audio.currentTime = clamp(audio.currentTime + 5, 0, audio.duration || 1e9); });
btnPrevCue.addEventListener('click', () => jumpToCue(-1));
btnNextCue.addEventListener('click', () => jumpToCue(1));

// Subtitle + mode chips
$$('.mode-chip[data-sub]').forEach(el => el.addEventListener('click', () => setSubMode(el.dataset.sub)));
$$('.mode-chip[data-mode]').forEach(el => el.addEventListener('click', () => setListenMode(el.dataset.mode)));

// Search
elSearch.addEventListener('input', () => renderLessonList(elSearch.value));

// Theme toggle
$('#btnTheme').addEventListener('click', () => {
  const now = document.body.getAttribute('data-theme') === 'dark' ? 'light' : 'dark';
  applyTheme(now);
});

// Help modal
$('#btnHelp').addEventListener('click', () => {
  openModal({
    title: '快捷键 & 精听模式',
    bodyHTML: `
      <div class="kbd-grid">
        <kbd>Space</kbd><span>播放 / 暂停</span>
        <kbd>←</kbd><span>后退 5 秒</span>
        <kbd>→</kbd><span>前进 5 秒</span>
        <kbd>J</kbd><span>上一句</span>
        <kbd>L</kbd><span>下一句</span>
        <kbd>R</kbd><span>切换「单句循环」</span>
        <kbd>B</kbd><span>设 A / B 点（自动进入 A-B 复读）</span>
        <kbd>N</kbd><span>清除 A-B 点</span>
        <kbd>S</kbd><span>切换字幕：英 → 中英 → 中 → 隐</span>
        <kbd>1</kbd> <kbd>2</kbd> <kbd>3</kbd><span>倍速 1.0× / 1.25× / 1.5×</span>
        <kbd>T</kbd><span>切换深 / 浅色主题</span>
        <kbd>?</kbd><span>本帮助</span>
      </div>
      <p style="margin-top:14px;color:var(--ink-mute);font-size:12px">提示：点击脚本里任一句可从那句开始播放；Shift + 点击 = 单句循环。</p>
    `,
    buttons: [{ label: '知道了', primary: true, onClick: closeModal }]
  });
});

// ---------------- Keyboard ----------------
document.addEventListener('keydown', (e) => {
  if (!modalRoot.classList.contains('hidden') && e.key === 'Escape') { closeModal(); return; }
  const tag = (e.target && e.target.tagName) || '';
  if (tag === 'INPUT' || tag === 'TEXTAREA' || e.isComposing) return;

  switch (e.key) {
    case ' ': case 'Spacebar': e.preventDefault(); togglePlay(); break;
    case 'ArrowLeft': audio.currentTime = clamp(audio.currentTime - 5, 0, audio.duration || 1e9); break;
    case 'ArrowRight': audio.currentTime = clamp(audio.currentTime + 5, 0, audio.duration || 1e9); break;
    case 'j': case 'J': jumpToCue(-1); break;
    case 'l': case 'L': jumpToCue(1); break;
    case 'r': case 'R': setListenMode(state.listenMode === 'loop' ? 'free' : 'loop'); break;
    case 'b': case 'B': toggleABPoint(); break;
    case 'n': case 'N': clearAB(); updateModeStatus(); renderABMarkers(); break;
    case 's': case 'S': {
      const order = ['en', 'bi', 'zh', 'off'];
      const idx = order.indexOf(state.subMode);
      setSubMode(order[(idx + 1) % order.length]);
      break;
    }
    case '1': applySpeed(1.0); break;
    case '2': applySpeed(1.25); break;
    case '3': applySpeed(1.5); break;
    case 't': case 'T':
      applyTheme(document.body.getAttribute('data-theme') === 'dark' ? 'light' : 'dark');
      break;
    case '?':
      $('#btnHelp').click(); break;
  }
});
function applySpeed(v) {
  state.speed = v; audio.playbackRate = v;
  btnSpeed.textContent = v.toFixed(v < 1 ? 2 : 1) + '×';
  $$('.speed-opt').forEach(x => x.classList.toggle('active', parseFloat(x.dataset.v) === v));
}

// ---------------- Init ----------------
function initPrefs() {
  applyTheme(prefs.theme || 'light');
  if (prefs.subMode) setSubMode(prefs.subMode); else setSubMode('en');
  if (typeof prefs.vol === 'number') { audio.volume = prefs.vol; elVolume.value = String(prefs.vol); }
  applySpeed(1.0);
}

function init() {
  initPrefs();
  renderLessonList('');
  if (lessons.length > 0) {
    // Prefer last lesson; else first.
    let startLesson = lessons[0];
    let bestAt = 0;
    for (const l of lessons) {
      const p = progressMap[l.id];
      if (p && p.at && p.at > bestAt && !p.finished) { startLesson = l; bestAt = p.at; }
    }
    setLesson(startLesson);
  } else {
    // empty state — guide user
    elTitle.textContent = ctx.name || 'English Listening';
    elMeta.textContent = Bridge.hasNative ? '通过右上角按钮导入 MP3 并生成字幕' : '预览模式';
    updateHeroCue(-1);
  }
  refreshGroupPill();
}

init();
