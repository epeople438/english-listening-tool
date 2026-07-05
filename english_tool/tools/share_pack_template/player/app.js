const lessons = (window.LESSONS || []);
const elList = document.getElementById('lessonList');
const elSearch = document.getElementById('search');
const elTitle = document.getElementById('currentTitle');

const audio = document.getElementById('audio');
const elMode = document.getElementById('subtitleMode');
const elSpeed = document.getElementById('speed');
const btnBack10 = document.getElementById('back10');
const btnFwd10 = document.getElementById('fwd10');

const elTheme = document.getElementById('theme');
const btnTogglePdf = document.getElementById('togglePdf');

const elCurrentCue = document.getElementById('currentCue');
const elCueList = document.getElementById('cueList');

const grid = document.getElementById('grid');
const pdfPanel = document.getElementById('pdfPanel');
const pdfFrame = document.getElementById('pdfFrame');
const openPdf = document.getElementById('openPdf');

let currentLesson = null;
let cues = [];
let activeIdx = -1;
let trackEl = null;

function clamp(n, a, b) { return Math.max(a, Math.min(b, n)); }

function withPdfViewParams(url) {
  if (!url) return url;
  const fitParams = 'zoom=page-width&view=FitH&pagemode=none';
  const parts = url.split('#');
  if (parts.length === 1) {
    return `${url}#${fitParams}`;
  }
  const base = parts[0];
  const hash = parts.slice(1).join('#');
  if (/(\b|&)zoom=/.test(hash)) {
    return url;
  }
  if (!hash.trim()) {
    return `${base}#${fitParams}`;
  }
  return `${base}#${hash}&${fitParams}`;
}

function setTheme(theme) {
  const t = (theme === 'light') ? 'light' : 'dark';
  document.body.setAttribute('data-theme', t);
  elTheme.value = t;
  try { localStorage.setItem('theme', t); } catch {}
}

function setPdfVisible(visible) {
  const v = !!visible;
  if (v) {
    pdfPanel.classList.remove('hidden');
    grid.classList.remove('pdf-hidden');
  } else {
    pdfPanel.classList.add('hidden');
    grid.classList.add('pdf-hidden');
  }
  try { localStorage.setItem('showPdf', v ? '1' : '0'); } catch {}
}

function formatTime(sec) {
  if (!isFinite(sec)) return "00:00";
  const m = Math.floor(sec / 60);
  const s = Math.floor(sec % 60);
  return `${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}`;
}

function clearTrack() {
  cues = [];
  activeIdx = -1;
  elCueList.innerHTML = '';
  elCurrentCue.textContent = (elMode.value === 'off') ? '' : '准备开始精听...';

  if (trackEl) {
    trackEl.remove();
    trackEl = null;
  }
  for (const tt of audio.textTracks) tt.mode = "disabled";
}

function buildCueList() {
  elCueList.innerHTML = '';
  cues.forEach((c, idx) => {
    const div = document.createElement('div');
    div.className = 'cue-item';
    div.dataset.idx = String(idx);

    const t = document.createElement('div');
    t.className = 'cue-time';
    t.textContent = `${formatTime(c.start)} - ${formatTime(c.end)}`;

    const b = document.createElement('div');
    b.className = 'cue-body';
    b.textContent = c.text || '';

    div.appendChild(t);
    div.appendChild(b);

    div.addEventListener('click', () => {
      audio.currentTime = c.start + 0.01;
      audio.play().catch(() => {});
    });

    elCueList.appendChild(div);
  });
}

function scrollActiveItemIntoCenter(item) {
  // Avoid scrollIntoView (it can scroll the whole page in some layouts).
  const c = elCueList;
  const cRect = c.getBoundingClientRect();
  const iRect = item.getBoundingClientRect();
  const delta = (iRect.top - cRect.top) - (cRect.height / 2) + (iRect.height / 2);
  if (Math.abs(delta) < 8) return;

  c.scrollBy({ top: delta, behavior: 'smooth' });
}

function setActive(idx) {
  if (idx === activeIdx) return;

  const prev = elCueList.querySelector('.cue-item.active');
  if (prev) prev.classList.remove('active');

  activeIdx = idx;

  if (idx < 0 || idx >= cues.length) {
    elCurrentCue.textContent = (elMode.value === 'off') ? '' : '准备开始精听...';
    return;
  }

  const cur = cues[idx];
  elCurrentCue.textContent = (elMode.value === 'off') ? '' : (cur.text || '');

  const item = elCueList.querySelector(`.cue-item[data-idx="${idx}"]`);
  if (item) {
    item.classList.add('active');
    scrollActiveItemIntoCenter(item);
  }
}

function attachTrack(vttSrc) {
  clearTrack();
  if (!vttSrc) return;

  trackEl = document.createElement('track');
  trackEl.kind = 'subtitles';
  trackEl.label = 'sub';
  trackEl.srclang = 'en';
  trackEl.src = vttSrc;
  audio.appendChild(trackEl);

  // Load cues from browser textTrack
  setTimeout(() => {
    const tt = trackEl.track;
    tt.mode = 'hidden'; // we render ourselves

    const start = Date.now();
    const timer = setInterval(() => {
      if (tt.cues && tt.cues.length > 0) {
        clearInterval(timer);
        cues = Array.from(tt.cues).map(c => ({
          start: c.startTime,
          end: c.endTime,
          text: (c.text || '').replace(/\n+/g, ' ').trim()
        }));
        buildCueList();
        setActive(-1);
      } else if (Date.now() - start > 6000) {
        clearInterval(timer);
      }
    }, 100);
  }, 50);
}

function applySubtitleMode() {
  if (!currentLesson) return;
  const mode = elMode.value;

  if (mode === 'off') {
    clearTrack();
    return;
  }

  const src = (mode === 'bi') ? currentLesson.vtt_bi : currentLesson.vtt_en;
  attachTrack(src);
}

function setLesson(lesson) {
  currentLesson = lesson;
  elTitle.textContent = lesson.title || lesson.id;

  // audio
  audio.src = lesson.audio || '';
  audio.load();

  // pdf
  const hasPdf = !!lesson.pdf;
  btnTogglePdf.disabled = !hasPdf;

  if (hasPdf) {
    const pdfUrl = withPdfViewParams(lesson.pdf);
    pdfFrame.src = pdfUrl;
    openPdf.href = pdfUrl;
    openPdf.style.visibility = 'visible';
  } else {
    pdfFrame.removeAttribute('src');
    openPdf.href = '#';
    openPdf.style.visibility = 'hidden';
    setPdfVisible(false);
  }

  applySubtitleMode();
}

function renderLessonList(filter = '') {
  const q = filter.trim().toLowerCase();
  elList.innerHTML = '';

  const filtered = lessons.filter(l => {
    const t = (l.title || '').toLowerCase();
    const id = (l.id || '').toLowerCase();
    return t.includes(q) || id.includes(q);
  });

  filtered.forEach((l) => {
    const div = document.createElement('div');
    div.className = 'lesson-item';
    div.dataset.id = l.id;

    const t = document.createElement('div');
    t.textContent = l.title || l.id;

    const s = document.createElement('div');
    s.className = 'small';
    s.textContent = l.id || '';

    div.appendChild(t);
    div.appendChild(s);

    div.addEventListener('click', () => {
      const prev = elList.querySelector('.lesson-item.active');
      if (prev) prev.classList.remove('active');
      div.classList.add('active');
      setLesson(l);
    });

    elList.appendChild(div);
  });

  // Keep active highlighted if it exists in filtered list
  if (currentLesson) {
    const cur = elList.querySelector(`.lesson-item[data-id="${CSS.escape(currentLesson.id)}"]`);
    if (cur) cur.classList.add('active');
  }
}

// Events
elMode.addEventListener('change', applySubtitleMode);

elSpeed.addEventListener('change', () => {
  audio.playbackRate = parseFloat(elSpeed.value);
});

btnBack10.addEventListener('click', () => {
  audio.currentTime = clamp(audio.currentTime - 10, 0, audio.duration || 1e9);
});

btnFwd10.addEventListener('click', () => {
  audio.currentTime = clamp(audio.currentTime + 10, 0, audio.duration || 1e9);
});

audio.addEventListener('timeupdate', () => {
  if (!cues.length) return;
  const t = audio.currentTime;

  // Binary search for cue
  let lo = 0, hi = cues.length - 1, found = -1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    const c = cues[mid];
    if (t >= c.start && t < c.end) { found = mid; break; }
    if (t < c.start) hi = mid - 1;
    else lo = mid + 1;
  }
  setActive(found);
});

elSearch.addEventListener('input', () => renderLessonList(elSearch.value));

elTheme.addEventListener('change', () => setTheme(elTheme.value));

btnTogglePdf.addEventListener('click', () => {
  const visible = !pdfPanel.classList.contains('hidden');
  setPdfVisible(!visible);
});

// Init
audio.playbackRate = parseFloat(elSpeed.value);

// theme preference
try {
  const saved = localStorage.getItem('theme');
  if (saved) setTheme(saved);
} catch {
  setTheme('dark');
}

// pdf default hidden (extension feature)
try {
  const showPdf = localStorage.getItem('showPdf') === '1';
  setPdfVisible(showPdf);
} catch {
  setPdfVisible(false);
}

if (!Array.isArray(lessons) || lessons.length === 0) {
  elList.innerHTML = '<div style="padding:12px;color:#94a3b8;font-size:13px;">未检测到 lessons.js。请先运行根目录 run.command 生成 lessons.js。</div>';
} else {
  renderLessonList('');
  // default mode: English
  elMode.value = 'en';

  // select first lesson
  const first = lessons[0];
  setLesson(first);
  const firstEl = elList.querySelector(`.lesson-item[data-id="${CSS.escape(first.id)}"]`);
  if (firstEl) firstEl.classList.add('active');
}
