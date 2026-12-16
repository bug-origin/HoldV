// Motion (motion.dev) loaded via ESM with fast timeout + clean WAAPI fallback when offline/slow
let mAnimate = null;
let mInView = null;

async function loadMotion() {
  try {
    const mod = await Promise.race([
      import('https://cdn.jsdelivr.net/npm/motion@12.23.24/+esm'),
      new Promise((_, reject) => window.setTimeout(() => reject(new Error('motion-timeout')), 1500))
    ]);
    mAnimate = mod.animate;
    mInView = mod.inView;
  } catch (_) {
    mAnimate = (el, keyframes, opts = {}) => {
      if (!el || !el.animate) return { stop() {}, finished: Promise.resolve() };
      const dur = Math.round((opts.duration || 0.28) * 1000);
      const delay = Math.round((opts.delay || 0) * 1000);
      const anim = el.animate(keyframes, {
        duration: dur,
        delay,
        easing: 'cubic-bezier(0.23, 1, 0.32, 1)',
        fill: 'both'
      });
      return { stop: () => anim.cancel(), finished: anim.finished.catch(() => {}) };
    };
    mInView = (target, cb) => {
      const els = typeof target === 'string' ? document.querySelectorAll(target) : [target];
      const io = new IntersectionObserver((entries) => {
        entries.forEach((entry) => {
          if (entry.isIntersecting) {
            cb(entry.target);
            io.unobserve(entry.target);
          }
        });
      }, { threshold: 0.12 });
      els.forEach((el) => el && io.observe(el));
    };
  }
}

const EASE_OUT = [0.23, 1, 0.32, 1];
const reducedMotionQuery = window.matchMedia('(prefers-reduced-motion: reduce)');
const isReduced = () => reducedMotionQuery.matches;

/* ==========================================================================
   1. Localized Copy (EN Default / ZH-CN for /zh/) & Fixed-Width Kinetic Tokens
   ========================================================================== */
const IS_ZH = /^zh/i.test(document.documentElement.lang || '');

const COPY_EN = {
  hudTap: 'Tap',
  hudHold: 'Hold 0.22s',
  hudDoubleTap: 'Double-tap ×2',
  hudCycle1: 'Keep ⌘ held',
  hudCycle2: 'Tap V ×2',
  hudCycle3: 'Tap V ×3 · Release ⌘',
  tagTap: 'Short tap ⌘V',
  tagHold: 'Hold ⌘V history',
  tagCycle: 'Hold ⌘ + tap V cycle',
  tagRepeat: 'Double-tap ⌘V repeat',
  tagSearch: 'Type to search OCR',
  tagDrag: 'Drag to any input or canvas',
  tagSecret: 'Auto-mask secrets',
  tagMore: 'More to explore',
  s1App: 'Notes · Release.md',
  s1Label: 'Input field',
  s1Prefix: 'Latest build: ',
  s1Calm: 'Use ⌘V exactly as you always have. Zero popup, zero delay, instant native paste.',
  s1Step1: 'Cursor focuses the input field',
  s1Step2: 'Instant native paste with zero popup',
  s2App: 'Xcode · Theme.swift',
  s2Label: 'Code editor',
  s2Prefix: 'let brandBlue = ',
  s2SearchPlaceholder: 'Search text, code, colors, OCR…',
  s2Row0Sub: 'Xcode · Swift · Just now',
  s2Row1Sub: 'Figma · Color · 2m ago',
  s2Row2Sub: 'Screenshot · OCR indexed',
  s2PrevTitle: 'HoldV Cobalt swatch',
  s2Step1: 'Hold 0.22s to open frosted glass at your caret',
  s2Step2: 'Hover any row for live swatch and code preview',
  s2Step3: 'Click once to paste as glass folds away',
  s3cApp: 'Terminal · deploy.sh',
  s3cLabel: 'Terminal',
  s3cPrefix: '$ ',
  s3cPrevTitle: 'Cycle like ⌘Tab, zero mouse',
  s3cPrevHint: 'Keep ⌘ down, tap V to step, release to paste',
  s3cStep1: 'Keep holding ⌘ once the list opens',
  s3cStep2: 'Tap V repeatedly to step through history like ⌘Tab',
  s3cStep3: 'Release ⌘ to paste hands-free with zero mouse',
  s3rApp: 'Slack · #qa-testing',
  s3rLabel: 'Message input',
  s3rPrefix: 'Check: ',
  s3rRow0Sub: 'Slack · Text · Just now',
  s3rRow1Sub: 'Xcode · JSON · 1m ago',
  s3rRow2Sub: 'Figma · Color · 3m ago',
  s3rPrevTitle: 'Quick Peek',
  s3rPrevMeta: '7 chars',
  s3rPrevHint: 'Press ⌘V ×2 to open or close repeat count',
  s3rDockLabel: 'Repeat Paste',
  s3rDockHint: '⌘V ×2 · Adaptive top 3',
  s3rCustom: 'Custom…',
  s3rStep1: 'Double-tap ⌘V inside the popup to open the Repeat Count dock',
  s3rStep2: 'Adaptive top-3 presets (5 / 10 / 100) + custom count up to 999×',
  s3rStep3: 'Click a count or press Enter to repeat-paste cleanly (⌘V ×2 again closes)',
  s4sApp: 'Messages · Expense',
  s4sLabel: 'Chat input',
  s4sPrefix: 'Invoice ID: ',
  s4sOcrRowSub: 'Screenshot · Vision OCR matched 0419',
  s4sPrevTitle: 'On-device Vision OCR match',
  s4sSvgSub: 'Vision OCR · 100% Offline',
  s4sPrevFooter: 'Indexes screenshots, video frames, and PDF text completely offline.',
  s4sStep1: 'Hold ⌘V and start typing immediately',
  s4sStep2: 'Type 0419 to match screenshot text via offline Vision OCR',
  s4sStep3: 'Click once to paste straight into chat',
  s5dApp: 'Figma · Poster Canvas.fig',
  s5dImgSub: 'Image · 1920 × 1080 · 340 KB',
  s5dCanvasTitle: 'Figma / Doc canvas',
  s5dHintWait: 'Ready for drop',
  s5dHintDrop: 'Release to place +',
  s5dHintDone: 'Image placed',
  s5dEmpty: 'Drop images or files straight from HoldV history',
  s5dStep1: 'Hold ⌘V to locate any image you copied earlier',
  s5dStep2: 'Drag images/files into Figma or Finder — or drop text straight into any input box',
  s5dStep3: 'Drop to place full-res artwork or focus & paste text automatically (⌥ plain text)',
  s6App: 'Cursor · .env.local',
  s6Label: 'Environment file',
  s6Prefix: 'OPENAI_API_KEY=',
  s6RowSub: 'API Key · Masked in list & preview',
  s6OtpName: 'OTP Code ••••••',
  s6OtpSub: 'SMS OTP · Masked',
  s6PrevTitle: 'Privacy mask active',
  s6PrevMeta: 'Screen-share safe',
  s6PrevHint: 'Middle characters stay hidden in UI, restored cleanly on paste',
  s6PrevBadge: '100% local protection',
  s6Step1: 'API keys and OTP codes auto-mask in list & preview',
  s6Step2: 'Click to paste and automatically restore the real value',
  s7App: 'HoldV · 100% Native macOS',
  s7Title: 'More scenes to explore',
  s7Sub: 'Packed with thoughtful native details inside just 3.1 MB',
  s7Cta: 'Download free to explore all →',
  s7Step1: 'Notch Island, Vision cutout & redact, code format & fold, 600% zoom, PDF & archive tools…',
  s7Tiles: [
    { k: '{ }', name: 'Format & fold code', desc: 'JSON, SQL, HTML & Swift' },
    { k: '6×', name: 'Pinch zoom & drag', desc: 'Images & videos up to 600%' },
    { k: 'B64', name: 'Base64 → Image', desc: 'Convert & paste in 1 click' },
    { k: '⇥', name: 'Drag text to input', desc: 'Works in any browser or chat' },
    { k: 'QR', name: 'QR & Live Text', desc: 'Copy image text & phone scan' },
    { k: '✦', name: 'Notch & Vision AI', desc: '120Hz Island, cutout & redact' }
  ]
};

const COPY_ZH = {
  hudTap: '短按',
  hudHold: '长按 0.22s',
  hudDoubleTap: '连按两次 ×2',
  hudCycle1: '保持按住 ⌘',
  hudCycle2: '连按 V ×2',
  hudCycle3: '连按 V ×3 · 松开 ⌘',
  tagTap: '短按 ⌘V 正常粘贴',
  tagHold: '长按 ⌘V 剪贴板历史',
  tagCycle: '按住 ⌘ 连按 V 切换',
  tagRepeat: '双击 ⌘V 重复粘贴',
  tagSearch: '离线截图 OCR 搜索',
  tagDrag: '拖入任意输入框或画布',
  tagSecret: '敏感密钥自动打码',
  tagMore: '更多原生离线能力',
  s1App: '备忘录 · Release.md',
  s1Label: '输入框',
  s1Prefix: '最新版本：',
  s1Calm: '像平时一样短按 ⌘V 即可照常粘贴。零弹窗打扰、零延迟、原生直出。',
  s1Step1: '光标聚焦到任意输入框',
  s1Step2: '零弹窗无延迟，照常完成原生粘贴',
  s2App: 'Xcode · Theme.swift',
  s2Label: '代码编辑器',
  s2Prefix: 'let brandBlue = ',
  s2SearchPlaceholder: '搜索文字、代码、颜色、截图 OCR…',
  s2Row0Sub: 'Xcode · Swift · 刚刚',
  s2Row1Sub: 'Figma · 颜色 · 2 分钟前',
  s2Row2Sub: '截图 · 已建立离线 OCR 索引',
  s2PrevTitle: 'HoldV 钴蓝色卡',
  s2Step1: '长按 0.22 秒在输入光标旁弹出磨砂历史',
  s2Step2: '悬停任意条目，实时展开色卡与代码预览',
  s2Step3: '单击即刻粘贴，磨砂浮窗丝滑收起',
  s3cApp: '终端 · deploy.sh',
  s3cLabel: '终端',
  s3cPrefix: '$ ',
  s3cPrevTitle: '像 ⌘Tab 连续切换，全程免鼠标',
  s3cPrevHint: '按住 ⌘ 不放，连按 V 切换条目，松开即贴',
  s3cStep1: '呼出列表后继续按住 ⌘ 不放',
  s3cStep2: '连续轻按 V 像 ⌘Tab 一样顺次切换历史',
  s3cStep3: '松开 ⌘ 免鼠标直接完成粘贴',
  s3rApp: '企业微信 / Slack · #测试群',
  s3rLabel: '消息输入框',
  s3rPrefix: '确认：',
  s3rRow0Sub: '聊天 · 纯文本 · 刚刚',
  s3rRow1Sub: 'Xcode · JSON · 1 分钟前',
  s3rRow2Sub: 'Figma · 颜色 · 3 分钟前',
  s3rPrevTitle: '快速预览',
  s3rPrevMeta: '7 个字符',
  s3rPrevHint: '双击 ⌘V 随时展开或收起重复粘贴面板',
  s3rDockLabel: '重复粘贴',
  s3rDockHint: '⌘V ×2 · 智能常用前 3',
  s3rCustom: '自定义…',
  s3rStep1: '在历史弹窗内双击 ⌘V 打开重复粘贴面板',
  s3rStep2: '智能记住常用次数（5 / 10 / 100）并支持自定义最高 999 次',
  s3rStep3: '点击次数或按回车一键连贴（再双击 ⌘V 关闭）',
  s4sApp: '信息 · 报销单据',
  s4sLabel: '聊天输入框',
  s4sPrefix: '发票单号：',
  s4sOcrRowSub: '截图 · Vision OCR 命中 0419',
  s4sPrevTitle: '本机 Apple Vision OCR 命中',
  s4sSvgSub: 'Vision OCR · 100% 本地离线',
  s4sPrevFooter: '完全在本机离线索引截图文字、视频关键帧与 PDF/Office 文档正文。',
  s4sStep1: '长按 ⌘V 后直接敲字即可即时搜索',
  s4sStep2: '输入 0419 通过离线 Vision OCR 秒搜截图里的单号',
  s4sStep3: '单击一次直接粘贴到聊天框',
  s5dApp: 'Figma · 海报画布.fig',
  s5dImgSub: '图片 · 1920 × 1080 · 340 KB',
  s5dCanvasTitle: 'Figma / 文档画布',
  s5dHintWait: '可随时拖入',
  s5dHintDrop: '松手放置图片 +',
  s5dHintDone: '已置入画布',
  s5dEmpty: '直接从 HoldV 历史拖入图片或文件',
  s5dStep1: '长按 ⌘V 找到刚才复制的高清图片',
  s5dStep2: '将图片/文件原生拖入 Figma 或访达，或把文字直接拖进任意输入框',
  s5dStep3: '松手即置入原图，或自动聚焦粘贴文字（按住 ⌥ 去格式）',
  s6App: 'Cursor · .env.local',
  s6Label: '环境变量文件',
  s6Prefix: 'OPENAI_API_KEY=',
  s6RowSub: 'API Key · 列表与预览自动打码',
  s6OtpName: '验证码 ••••••',
  s6OtpSub: '短信验证码 · 已打码隐藏',
  s6PrevTitle: '隐私打码保护中',
  s6PrevMeta: '共享屏幕防泄密',
  s6PrevHint: '中间字符在界面中自动隐藏，粘贴时自动还原真实原文',
  s6PrevBadge: '100% 本机隐私保护',
  s6Step1: 'API Key 与短信验证码在列表和预览中自动打码',
  s6Step2: '点击粘贴时自动还原真实密钥，录屏分享更安心',
  s7App: 'HoldV · 100% 纯原生 macOS',
  s7Title: '更多实用细节等你探索',
  s7Sub: '仅 3.1 MB 体积，浓缩全套原生本地效率工具',
  s7Cta: '免费下载体验全部功能 →',
  s7Step1: '120Hz 刘海灵动岛、离线抠图与隐私打码、代码格式化折叠、600% 缩放、PDF 与压缩包工具…',
  s7Tiles: [
    { k: '{ }', name: '代码格式化与折叠', desc: 'JSON、SQL、HTML 与 Swift' },
    { k: '6×', name: '捏合缩放与拖拽', desc: '图片和视频最高 600% 缩放' },
    { k: 'B64', name: 'Base64 → 图片', desc: '一键还原并粘贴真实图片' },
    { k: '⇥', name: '文字直拖输入框', desc: '适配浏览器、微信与 IDE' },
    { k: 'QR', name: '二维码与实况文本', desc: '划词复制图片文字与扫码' },
    { k: '✦', name: '灵动岛与视觉魔棒', desc: '120Hz 刘海岛、抠图与打码' }
  ]
};

const COPY = IS_ZH ? COPY_ZH : COPY_EN;

const KINETIC_TOKENS = IS_ZH
  ? [
      { word: '代码', bg: '#E4F0FF', fg: '#165CE6', tilt: -1.8 },
      { word: '颜色', bg: '#F2E9FF', fg: '#7335D6', tilt: 1.6 },
      { word: '截图', bg: '#E2F8EE', fg: '#0B7A54', tilt: -1.4 },
      { word: '链接', bg: '#E3F4FC', fg: '#09699C', tilt: 1.8 },
      { word: '文件', bg: '#FEF3DC', fg: '#A85800', tilt: -1.5 }
    ]
  : [
      { word: 'Code', bg: '#E4F0FF', fg: '#165CE6', tilt: -1.8 },
      { word: 'Colors', bg: '#F2E9FF', fg: '#7335D6', tilt: 1.6 },
      { word: 'Shots', bg: '#E2F8EE', fg: '#0B7A54', tilt: -1.4 },
      { word: 'Links', bg: '#E3F4FC', fg: '#09699C', tilt: 1.8 },
      { word: 'Files', bg: '#FEF3DC', fg: '#A85800', tilt: -1.5 }
    ];

const SCENES = ['tap', 'hold', 'cycle', 'repeat', 'search', 'drag', 'secret', 'more'];

const SCENE_TAG_KEYS = {
  tap: 'tagTap',
  hold: 'tagHold',
  cycle: 'tagCycle',
  repeat: 'tagRepeat',
  search: 'tagSearch',
  drag: 'tagDrag',
  secret: 'tagSecret',
  more: 'tagMore'
};

function sampleArtSVG(uid) {
  return `
  <svg viewBox="0 0 320 180" preserveAspectRatio="xMidYMid slice" fill="none" aria-hidden="true">
    <defs>
      <linearGradient id="artSky-${uid}" x1="0" y1="0" x2="320" y2="180" gradientUnits="userSpaceOnUse">
        <stop offset="0%" stop-color="#DCEBFF"/>
        <stop offset="55%" stop-color="#7CB2FF"/>
        <stop offset="100%" stop-color="#2574FF"/>
      </linearGradient>
      <linearGradient id="artRidge-${uid}" x1="160" y1="70" x2="160" y2="180" gradientUnits="userSpaceOnUse">
        <stop offset="0%" stop-color="#1E3A8A" stop-opacity="0.72"/>
        <stop offset="100%" stop-color="#14161B" stop-opacity="0.92"/>
      </linearGradient>
    </defs>
    <rect width="320" height="180" fill="url(#artSky-${uid})"/>
    <circle cx="246" cy="48" r="24" fill="#FFFFFF" fill-opacity="0.88"/>
    <path d="M0 132 C58 88, 114 96, 174 126 C224 150, 272 108, 320 120 L320 180 L0 180 Z" fill="#FFFFFF" fill-opacity="0.34"/>
    <path d="M0 152 C74 106, 142 122, 212 102 C258 88, 290 104, 320 116 L320 180 L0 180 Z" fill="url(#artRidge-${uid})"/>
  </svg>`;
}

/* ==========================================================================
   2. State & DOM References
   ========================================================================== */
let latestDmgUrl = 'https://github.com/bug-origin/HoldV/releases/download/v1.3.0/HoldV-1.3.0-arm64.dmg';

async function syncLatestRelease() {
  try {
    const res = await fetch('https://api.github.com/repos/bug-origin/HoldV/releases/latest', {
      headers: { Accept: 'application/vnd.github+json' }
    });
    if (!res.ok) return;
    const data = await res.json();
    const dmg = (data.assets || []).find((a) => typeof a.name === 'string' && a.name.endsWith('.dmg'));
    if (!dmg || !dmg.browser_download_url) return;
    latestDmgUrl = dmg.browser_download_url;
    document.querySelectorAll('[data-download-link]').forEach((a) => {
      a.setAttribute('href', latestDmgUrl);
      a.setAttribute('download', dmg.name);
    });
    const sizeMB = (dmg.size / 1048576).toFixed(1);
    const tag = typeof data.tag_name === 'string' && data.tag_name ? data.tag_name : 'v1.3.0';
    const meta = document.getElementById('heroMeta');
    if (meta) {
      meta.textContent = IS_ZH
        ? `${tag} · ${sizeMB} MB · macOS 14+ · Apple 芯片 · Apple 公证 · 简体中文 / EN`
        : `${tag} · ${sizeMB} MB · macOS 14+ · Apple Silicon · Apple Notarized · EN & 中文`;
    }
  } catch (_) {}
}

let currentScene = 'tap';
let tokenIdx = 0;
let sceneRunId = 0;
let activeTimers = new Set();
let activeSceneAnims = [];
let activeTokenAnim = null;
let pointerPos = { x: 420, y: 180 };

const siteHeader = document.getElementById('siteHeader');
const kineticTokenEl = document.getElementById('kineticToken');
const kineticWordEl = document.getElementById('kineticWord');
const stageDotsEl = document.getElementById('stageDots');
const stageCaptionEl = document.getElementById('stageCaption');
const stageMenuIcon = document.getElementById('stageMenuIcon');
const stageViewport = document.getElementById('stageViewport');
const stageCanvas = document.getElementById('stageCanvas');
const stageSceneTag = document.getElementById('stageSceneTag');
const stageStepText = document.getElementById('stageStepText');
const keyHud = document.getElementById('keyHud');
const keyHudPill = document.getElementById('keyHudPill');
const keyHudFill = document.getElementById('keyHudFill');
const keyHudTag = document.getElementById('keyHudTag');
const hudCapCmd = document.getElementById('hudCapCmd');
const hudCapV = document.getElementById('hudCapV');
const demoPointer = document.getElementById('demoPointer');
const pointerRipple = document.getElementById('pointerRipple');
const closingIconBtn = document.getElementById('closingIconBtn');

/* ==========================================================================
   3. Cancellation-Safe Choreography Helpers
   ========================================================================== */
const CANCELLED = Symbol('SCENE_CANCELLED');

function trackAnim(anim) {
  if (anim) activeSceneAnims.push(anim);
  return anim;
}

function stopCurrentScene() {
  sceneRunId += 1;
  activeTimers.forEach((id) => window.clearTimeout(id));
  activeTimers.clear();
  activeSceneAnims.forEach((a) => {
    try { if (a && a.stop) a.stop(); } catch (_) {}
  });
  activeSceneAnims = [];
  stageDotsEl.querySelectorAll('.stage-dot-fill').forEach((bar) => {
    bar.style.transform = 'scaleX(0)';
  });
  keyHud.style.opacity = '0';
  keyHudFill.style.transform = 'scaleX(0)';
  keyHudPill.classList.remove('is-pressed');
  hudCapCmd.classList.remove('is-locked');
  hudCapV.classList.remove('is-bouncing');
  demoPointer.classList.remove('is-pressing');
}

function hidePointer() {
  if (demoPointer.getAnimations) {
    demoPointer.getAnimations().forEach((a) => {
      try { a.cancel(); } catch (_) {}
    });
  }
  demoPointer.style.opacity = '0';
}

function wait(ms, runId) {
  return new Promise((resolve, reject) => {
    if (runId !== sceneRunId) { reject(CANCELLED); return; }
    const id = window.setTimeout(() => {
      activeTimers.delete(id);
      if (runId !== sceneRunId) reject(CANCELLED);
      else resolve();
    }, ms);
    activeTimers.add(id);
  });
}

function assertAlive(runId) {
  if (runId !== sceneRunId) throw CANCELLED;
}

function pulseMenuIcon() {
  stageMenuIcon.classList.add('is-pulsing');
  window.clearTimeout(pulseMenuIcon._t);
  pulseMenuIcon._t = window.setTimeout(() => stageMenuIcon.classList.remove('is-pulsing'), 520);
}

function getRelativePoint(el, fx = 0.5, fy = 0.5) {
  if (!el) return { x: 240, y: 120 };
  const vp = stageViewport.getBoundingClientRect();
  const r = el.getBoundingClientRect();
  return {
    x: r.left - vp.left + r.width * fx,
    y: r.top - vp.top + r.height * fy
  };
}

async function movePointerTo(el, fx, fy, duration, runId) {
  assertAlive(runId);
  if (isReduced() || !mAnimate) return;
  const pt = getRelativePoint(el, fx, fy);
  const startOp = Number(demoPointer.style.opacity) || 0;
  demoPointer.style.opacity = '1';
  const a = trackAnim(
    mAnimate(
      demoPointer,
      {
        opacity: [startOp, 1],
        transform: [`translate3d(${pointerPos.x}px, ${pointerPos.y}px, 0)`, `translate3d(${pt.x}px, ${pt.y}px, 0)`]
      },
      { duration, ease: EASE_OUT }
    )
  );
  pointerPos = pt;
  await wait(duration * 1000, runId);
  return a;
}

async function clickPointerAt(runId) {
  assertAlive(runId);
  if (isReduced() || !mAnimate) return;
  demoPointer.classList.add('is-pressing');
  trackAnim(
    mAnimate(
      pointerRipple,
      { opacity: [0.75, 0], transform: ['scale(0.55)', 'scale(2.15)'] },
      { duration: 0.36, ease: EASE_OUT }
    )
  );
  await wait(120, runId);
  demoPointer.classList.remove('is-pressing');
}

async function playShortTapHUD(runId) {
  assertAlive(runId);
  keyHudTag.textContent = COPY.hudTap;
  keyHudFill.style.transform = 'scaleX(0)';
  keyHudPill.classList.remove('is-pressed');

  if (!mAnimate || isReduced()) {
    keyHud.style.opacity = '1';
    await wait(500, runId);
    keyHud.style.opacity = '0';
    return;
  }

  trackAnim(
    mAnimate(
      keyHud,
      { opacity: [0, 1], transform: ['translateX(-50%) translateY(8px) scale(0.94)', 'translateX(-50%) translateY(0px) scale(1)'] },
      { type: 'spring', duration: 0.22, bounce: 0.16 }
    )
  );
  await wait(180, runId);

  keyHudPill.classList.add('is-pressed');
  trackAnim(mAnimate(keyHudFill, { opacity: [0.8, 0], transform: ['scaleX(1)', 'scaleX(1)'] }, { duration: 0.20, ease: EASE_OUT }));
  await wait(150, runId);
  keyHudPill.classList.remove('is-pressed');
  await wait(240, runId);

  trackAnim(
    mAnimate(
      keyHud,
      { opacity: 0, transform: 'translateX(-50%) translateY(5px) scale(0.96)' },
      { duration: 0.16, ease: EASE_OUT }
    )
  );
  await wait(150, runId);
}

async function playHoldProgressHUD(runId, keepOpen = false) {
  assertAlive(runId);
  keyHudTag.textContent = COPY.hudHold;
  keyHudFill.style.opacity = '1';
  keyHudFill.style.transform = 'scaleX(0)';
  keyHudPill.classList.remove('is-pressed');
  hudCapCmd.classList.remove('is-locked');
  hudCapV.classList.remove('is-bouncing');

  if (!mAnimate || isReduced()) {
    keyHud.style.opacity = '1';
    keyHudFill.style.transform = 'scaleX(1)';
    await wait(550, runId);
    if (!keepOpen) keyHud.style.opacity = '0';
    return;
  }

  trackAnim(
    mAnimate(
      keyHud,
      { opacity: [0, 1], transform: ['translateX(-50%) translateY(8px) scale(0.94)', 'translateX(-50%) translateY(0px) scale(1)'] },
      { type: 'spring', duration: 0.22, bounce: 0.14 }
    )
  );
  await wait(170, runId);

  keyHudPill.classList.add('is-pressed');
  trackAnim(
    mAnimate(
      keyHudFill,
      { transform: ['scaleX(0)', 'scaleX(1)'] },
      { duration: 0.62, ease: 'linear' }
    )
  );
  await wait(640, runId);

  if (keepOpen) {
    hudCapCmd.classList.add('is-locked');
    keyHudTag.textContent = COPY.hudCycle1;
    return;
  }

  keyHudPill.classList.remove('is-pressed');
  await wait(120, runId);
  trackAnim(
    mAnimate(
      keyHud,
      { opacity: 0, transform: 'translateX(-50%) translateY(5px) scale(0.96)' },
      { duration: 0.16, ease: EASE_OUT }
    )
  );
}

async function hideHoldHUD(runId) {
  assertAlive(runId);
  keyHudPill.classList.remove('is-pressed');
  hudCapCmd.classList.remove('is-locked');
  hudCapV.classList.remove('is-bouncing');
  if (!mAnimate || isReduced()) {
    keyHud.style.opacity = '0';
    return;
  }
  trackAnim(
    mAnimate(
      keyHud,
      { opacity: 0, transform: 'translateX(-50%) translateY(5px) scale(0.96)' },
      { duration: 0.16, ease: EASE_OUT }
    )
  );
  await wait(120, runId);
}

async function playDoubleTapHUD(runId) {
  assertAlive(runId);
  keyHudTag.textContent = COPY.hudDoubleTap;
  keyHudFill.style.opacity = '0.9';
  keyHudFill.style.transform = 'scaleX(0)';
  keyHudPill.classList.remove('is-pressed');
  hudCapCmd.classList.add('is-locked');
  hudCapV.classList.remove('is-bouncing');

  if (!mAnimate || isReduced()) {
    keyHud.style.opacity = '1';
    await wait(500, runId);
    keyHud.style.opacity = '0';
    return;
  }

  trackAnim(
    mAnimate(
      keyHud,
      { opacity: [0, 1], transform: ['translateX(-50%) translateY(8px) scale(0.94)', 'translateX(-50%) translateY(0px) scale(1)'] },
      { type: 'spring', duration: 0.22, bounce: 0.14 }
    )
  );
  await wait(140, runId);

  // Tap 1
  keyHudPill.classList.add('is-pressed');
  hudCapV.classList.add('is-bouncing');
  trackAnim(mAnimate(keyHudFill, { transform: ['scaleX(0)', 'scaleX(0.5)'] }, { duration: 0.14, ease: EASE_OUT }));
  await wait(140, runId);
  keyHudPill.classList.remove('is-pressed');
  hudCapV.classList.remove('is-bouncing');
  await wait(110, runId);

  // Tap 2
  keyHudPill.classList.add('is-pressed');
  hudCapV.classList.add('is-bouncing');
  trackAnim(mAnimate(keyHudFill, { transform: ['scaleX(0.5)', 'scaleX(1)'] }, { duration: 0.16, ease: EASE_OUT }));
  await wait(150, runId);
  keyHudPill.classList.remove('is-pressed');
  hudCapV.classList.remove('is-bouncing');
  hudCapCmd.classList.remove('is-locked');
  await wait(180, runId);

  trackAnim(
    mAnimate(
      keyHud,
      { opacity: 0, transform: 'translateX(-50%) translateY(5px) scale(0.96)' },
      { duration: 0.16, ease: EASE_OUT }
    )
  );
}

function startDotProgress(sceneName, durationSec) {
  if (isReduced() || !mAnimate) return;
  const btn = stageDotsEl.querySelector(`.stage-dot-btn[data-scene="${sceneName}"]`);
  const bar = btn ? btn.querySelector('.stage-dot-fill') : null;
  if (!bar) return;
  trackAnim(
    mAnimate(
      bar,
      { transform: ['scaleX(0)', 'scaleX(1)'] },
      { duration: durationSec, ease: 'linear' }
    )
  );
}

/* ==========================================================================
   4. Seven Autonomous Scenes (Calm, Readable Sweet-Spot Cadence)
   ========================================================================== */

// Scene 1: Short tap ⌘V -> zero-popup instant paste (~3.2s)
async function runSceneTap(runId) {
  stageCaptionEl.textContent = COPY.s1App;
  stageStepText.textContent = COPY.s1Step1;
  startDotProgress('tap', 3.2);

  stageCanvas.innerHTML = `
    <div class="scene-input-shell" id="s1Input">
      <span class="scene-input-label">${COPY.s1Label}</span>
      <div class="scene-input-line">
        <span class="scene-prefix">${COPY.s1Prefix}</span>
        <span class="scene-pasted" id="s1Pasted"></span>
        <span class="scene-caret" id="s1Caret" style="opacity:0"></span>
      </div>
    </div>
    <p class="tap-calm-note">${COPY.s1Calm}</p>`;

  const inputBox = document.getElementById('s1Input');
  const pastedEl = document.getElementById('s1Pasted');
  const caretEl = document.getElementById('s1Caret');

  if (isReduced()) {
    inputBox.classList.add('is-focused');
    caretEl.style.opacity = '1';
    pastedEl.textContent = 'HoldV-1.3.0-arm64.dmg';
    stageStepText.textContent = COPY.s1Step2;
    return;
  }

  await wait(120, runId);
  await movePointerTo(inputBox, 0.36, 0.62, 0.46, runId);
  await clickPointerAt(runId);
  inputBox.classList.add('is-focused');
  caretEl.style.opacity = '1';

  await wait(180, runId);
  stageStepText.textContent = COPY.s1Step2;
  const tapPromise = playShortTapHUD(runId);
  await wait(290, runId);

  pastedEl.textContent = 'HoldV-1.3.0-arm64.dmg';
  trackAnim(
    mAnimate(
      pastedEl,
      { opacity: [0, 1], transform: ['scale(0.94)', 'scale(1)'] },
      { type: 'spring', duration: 0.28, bounce: 0.18 }
    )
  );
  pulseMenuIcon();
  await tapPromise;
  await wait(1350, runId);
}

// Scene 2: Hold ⌘V -> frosted-glass history + live color preview (~4.5s)
async function runSceneHold(runId) {
  stageCaptionEl.textContent = COPY.s2App;
  stageStepText.textContent = COPY.s2Step1;
  startDotProgress('hold', 4.55);

  stageCanvas.innerHTML = `
    <div class="scene-input-shell is-focused" id="s2Input">
      <span class="scene-input-label">${COPY.s2Label}</span>
      <div class="scene-input-line">
        <span class="scene-prefix is-mono">${COPY.s2Prefix}</span>
        <span class="scene-pasted" id="s2Pasted"></span>
        <span class="scene-caret"></span>
      </div>
    </div>

    <div class="demo-popover" id="s2Popover">
      <div class="misty-list">
        <div class="misty-search-bar">
          <svg viewBox="0 0 16 16" fill="none"><circle cx="7.2" cy="7.2" r="4.6" stroke="currentColor" stroke-width="1.4"/><path d="M10.8 10.8L13.8 13.8" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/></svg>
          <span class="search-placeholder">${COPY.s2SearchPlaceholder}</span>
        </div>
        <div class="demo-row is-active" id="s2Row0">
          <div class="demo-row-lead">
            <span class="demo-glyph">{ }</span>
            <div class="demo-row-text">
              <span class="demo-row-name">RoundedRectangle(cornerRadius: 20)</span>
              <span class="demo-row-sub">${COPY.s2Row0Sub}</span>
            </div>
          </div>
        </div>
        <div class="demo-row" id="s2Row1">
          <div class="demo-row-lead">
            <span class="demo-glyph"><span class="demo-swatch" style="background:#2574FF"></span></span>
            <div class="demo-row-text">
              <span class="demo-row-name">#2574FF</span>
              <span class="demo-row-sub">${COPY.s2Row1Sub}</span>
            </div>
          </div>
        </div>
        <div class="demo-row" id="s2Row2">
          <div class="demo-row-lead">
            <span class="demo-glyph">◫</span>
            <div class="demo-row-text">
              <span class="demo-row-name">Receipt_INV-0419.png</span>
              <span class="demo-row-sub">${COPY.s2Row2Sub}</span>
            </div>
          </div>
        </div>
      </div>

      <aside class="misty-preview" id="s2Preview">
        <div class="prev-head">
          <span class="prev-title">${COPY.s2PrevTitle}</span>
          <span class="prev-meta">HEX / RGB / HSL</span>
        </div>
        <div class="prev-swatch-hero"><span>HoldV Cobalt</span><span>#2574FF</span></div>
        <div>
          <div class="prev-kv"><span class="prev-kv-k">HEX</span><span class="prev-kv-v">#2574FF</span></div>
          <div class="prev-kv"><span class="prev-kv-k">RGB</span><span class="prev-kv-v">rgb(37, 116, 255)</span></div>
          <div class="prev-kv"><span class="prev-kv-k">HSL</span><span class="prev-kv-v">hsl(218, 100%, 57%)</span></div>
        </div>
      </aside>
    </div>`;

  const popover = document.getElementById('s2Popover');
  const preview = document.getElementById('s2Preview');
  const row0 = document.getElementById('s2Row0');
  const row1 = document.getElementById('s2Row1');
  const pastedEl = document.getElementById('s2Pasted');

  if (isReduced()) {
    popover.classList.add('is-shown');
    preview.classList.add('is-shown');
    row0.classList.remove('is-active');
    row1.classList.add('is-active');
    return;
  }

  await wait(120, runId);
  await playHoldProgressHUD(runId);

  popover.classList.add('is-shown');
  trackAnim(
    mAnimate(
      popover,
      { opacity: [0, 1], transform: ['translateY(-8px) scale(0.96)', 'translateY(0px) scale(1)'] },
      { type: 'spring', duration: 0.30, bounce: 0.14 }
    )
  );
  await wait(300, runId);

  stageStepText.textContent = COPY.s2Step2;
  await movePointerTo(row1, 0.55, 0.5, 0.46, runId);
  row0.classList.remove('is-active');
  row1.classList.add('is-active');
  preview.classList.add('is-shown');
  trackAnim(
    mAnimate(
      preview,
      { opacity: [0, 1], transform: ['translateX(-8px) scale(0.975)', 'translateX(0px) scale(1)'] },
      { type: 'spring', duration: 0.28, bounce: 0.12 }
    )
  );
  await wait(900, runId);

  stageStepText.textContent = COPY.s2Step3;
  row1.classList.add('is-clicked');
  await clickPointerAt(runId);
  row1.classList.remove('is-clicked');

  trackAnim(
    mAnimate(
      popover,
      { opacity: 0, transform: 'translateY(-6px) scale(0.97)' },
      { duration: 0.16, ease: EASE_OUT }
    )
  );
  await wait(130, runId);

  pastedEl.innerHTML = '<span class="demo-swatch" style="background:#2574FF;width:11px;height:11px"></span><span>#2574FF</span>';
  trackAnim(
    mAnimate(
      pastedEl,
      { opacity: [0, 1], transform: ['scale(0.94)', 'scale(1)'] },
      { type: 'spring', duration: 0.28, bounce: 0.2 }
    )
  );
  pulseMenuIcon();
  await wait(1350, runId);
}

// Scene 3: Keep holding ⌘ and tap V to cycle & blind-paste like ⌘Tab (~4.4s)
async function runSceneCycle(runId) {
  hidePointer();
  stageCaptionEl.textContent = COPY.s3cApp;
  stageStepText.textContent = COPY.s3cStep1;
  startDotProgress('cycle', 4.45);

  stageCanvas.innerHTML = `
    <div class="scene-input-shell is-focused">
      <span class="scene-input-label">${COPY.s3cLabel}</span>
      <div class="scene-input-line">
        <span class="scene-prefix is-mono">${COPY.s3cPrefix}</span>
        <span class="scene-pasted" id="s3cPasted"></span>
        <span class="scene-caret"></span>
      </div>
    </div>

    <div class="demo-popover" id="s3cPopover">
      <div class="misty-list">
        <div class="demo-row is-active" id="s3cRow0">
          <div class="demo-row-lead">
            <span class="demo-glyph">&gt;_</span>
            <div class="demo-row-text">
              <span class="demo-row-name">git status -sb</span>
              <span class="demo-row-sub">Terminal · Shell</span>
            </div>
          </div>
          <span class="cycle-row-key">⌘1</span>
        </div>
        <div class="demo-row" id="s3cRow1">
          <div class="demo-row-lead">
            <span class="demo-glyph">&gt;_</span>
            <div class="demo-row-text">
              <span class="demo-row-name">swift test --parallel</span>
              <span class="demo-row-sub">Terminal · Swift</span>
            </div>
          </div>
          <span class="cycle-row-key">⌘2</span>
        </div>
        <div class="demo-row" id="s3cRow2">
          <div class="demo-row-lead">
            <span class="demo-glyph">&gt;_</span>
            <div class="demo-row-text">
              <span class="demo-row-name">./scripts/build_app.sh --release</span>
              <span class="demo-row-sub">Terminal · Release</span>
            </div>
          </div>
          <span class="cycle-row-key">⌘3</span>
        </div>
      </div>

      <aside class="misty-preview is-shown" id="s3cPreview">
        <div class="prev-head">
          <span class="prev-title">${COPY.s3cPrevTitle}</span>
          <span class="prev-meta">Shell</span>
        </div>
        <div class="secret-shield-box">
          <div class="secret-masked-code" id="s3cPrevCmd">git status -sb</div>
          <div class="prev-meta">${COPY.s3cPrevHint}</div>
        </div>
      </aside>
    </div>`;

  const popover = document.getElementById('s3cPopover');
  const rows = [
    document.getElementById('s3cRow0'),
    document.getElementById('s3cRow1'),
    document.getElementById('s3cRow2')
  ];
  const prevCmd = document.getElementById('s3cPrevCmd');
  const pastedEl = document.getElementById('s3cPasted');
  const cmds = ['git status -sb', 'swift test --parallel', './scripts/build_app.sh --release'];

  if (isReduced()) {
    popover.classList.add('is-shown');
    rows[0].classList.remove('is-active');
    rows[2].classList.add('is-active');
    prevCmd.textContent = cmds[2];
    pastedEl.textContent = cmds[2];
    stageStepText.textContent = COPY.s3cStep3;
    return;
  }

  await wait(120, runId);
  await playHoldProgressHUD(runId, true);

  popover.classList.add('is-shown');
  trackAnim(
    mAnimate(
      popover,
      { opacity: [0, 1], transform: ['translateY(-8px) scale(0.96)', 'translateY(0px) scale(1)'] },
      { type: 'spring', duration: 0.28, bounce: 0.14 }
    )
  );
  await wait(340, runId);

  stageStepText.textContent = COPY.s3cStep2;
  hudCapV.classList.add('is-bouncing');
  keyHudTag.textContent = COPY.hudCycle2;
  rows[0].classList.remove('is-active');
  rows[1].classList.add('is-active');
  prevCmd.textContent = cmds[1];
  await wait(150, runId);
  hudCapV.classList.remove('is-bouncing');
  await wait(380, runId);

  hudCapV.classList.add('is-bouncing');
  keyHudTag.textContent = COPY.hudCycle3;
  rows[1].classList.remove('is-active');
  rows[2].classList.add('is-active');
  prevCmd.textContent = cmds[2];
  await wait(150, runId);
  hudCapV.classList.remove('is-bouncing');
  await wait(460, runId);

  stageStepText.textContent = COPY.s3cStep3;
  await hideHoldHUD(runId);
  trackAnim(
    mAnimate(
      popover,
      { opacity: 0, transform: 'translateY(-6px) scale(0.97)' },
      { duration: 0.16, ease: EASE_OUT }
    )
  );
  await wait(110, runId);

  pastedEl.textContent = cmds[2];
  trackAnim(
    mAnimate(
      pastedEl,
      { opacity: [0, 1], transform: ['scale(0.94)', 'scale(1)'] },
      { type: 'spring', duration: 0.28, bounce: 0.2 }
    )
  );
  pulseMenuIcon();
  await wait(1350, runId);
}

// Scene 4: Double-tap ⌘V -> Adaptive Repeat Count companion card below Quick Peek (~4.8s)
async function runSceneRepeat(runId) {
  stageCaptionEl.textContent = COPY.s3rApp;
  stageStepText.textContent = COPY.s3rStep1;
  startDotProgress('repeat', 4.85);

  stageCanvas.innerHTML = `
    <div class="scene-input-shell is-focused">
      <span class="scene-input-label">${COPY.s3rLabel}</span>
      <div class="scene-input-line">
        <span class="scene-prefix">${COPY.s3rPrefix}</span>
        <span class="scene-pasted" id="s3rPasted"></span>
        <span class="scene-caret"></span>
      </div>
    </div>

    <div class="demo-popover" id="s3rPopover">
      <div class="misty-list">
        <div class="misty-search-bar">
          <svg viewBox="0 0 16 16" fill="none"><circle cx="7.2" cy="7.2" r="4.6" stroke="currentColor" stroke-width="1.4"/><path d="M10.8 10.8L13.8 13.8" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/></svg>
          <span class="search-placeholder">${COPY.s2SearchPlaceholder}</span>
        </div>
        <div class="demo-row is-active" id="s3rRow0">
          <div class="demo-row-lead">
            <span class="demo-glyph">Aa</span>
            <div class="demo-row-text">
              <span class="demo-row-name">LGTM ✅</span>
              <span class="demo-row-sub">${COPY.s3rRow0Sub}</span>
            </div>
          </div>
          <span class="cycle-row-key">⌘1</span>
        </div>
        <div class="demo-row">
          <div class="demo-row-lead">
            <span class="demo-glyph">{ }</span>
            <div class="demo-row-text">
              <span class="demo-row-name">{"status":"ok","version":"1.2.0"}</span>
              <span class="demo-row-sub">${COPY.s3rRow1Sub}</span>
            </div>
          </div>
          <span class="cycle-row-key">⌘2</span>
        </div>
        <div class="demo-row">
          <div class="demo-row-lead">
            <span class="demo-glyph"><span class="demo-swatch" style="background:#2574FF"></span></span>
            <div class="demo-row-text">
              <span class="demo-row-name">#2574FF</span>
              <span class="demo-row-sub">${COPY.s3rRow2Sub}</span>
            </div>
          </div>
          <span class="cycle-row-key">⌘3</span>
        </div>
      </div>

      <div class="popover-right-col">
        <aside class="misty-preview is-shown" id="s3rPreview">
          <div class="prev-head">
            <span class="prev-title">${COPY.s3rPrevTitle}</span>
            <span class="prev-meta">${COPY.s3rPrevMeta}</span>
          </div>
          <div class="secret-shield-box">
            <div class="secret-masked-code">LGTM ✅</div>
            <div class="prev-meta">${COPY.s3rPrevHint}</div>
          </div>
        </aside>

        <div class="repeat-dock" id="s3rDock">
          <div class="repeat-dock-head">
            <span class="repeat-dock-label">${COPY.s3rDockLabel}</span>
            <span class="repeat-dock-hint">${COPY.s3rDockHint}</span>
          </div>
          <div class="repeat-chips">
            <span class="repeat-chip" id="s3rChip5">5×</span>
            <span class="repeat-chip">10×</span>
            <span class="repeat-chip">100×</span>
            <span class="repeat-custom">${COPY.s3rCustom}</span>
          </div>
        </div>
      </div>
    </div>`;

  const popover = document.getElementById('s3rPopover');
  const dock = document.getElementById('s3rDock');
  const chip5 = document.getElementById('s3rChip5');
  const pastedEl = document.getElementById('s3rPasted');

  if (isReduced()) {
    popover.classList.add('is-shown');
    dock.classList.add('is-shown');
    chip5.classList.add('is-picked');
    pastedEl.textContent = 'LGTM ✅ ×5';
    stageStepText.textContent = COPY.s3rStep3;
    return;
  }

  await wait(120, runId);
  popover.classList.add('is-shown');
  trackAnim(
    mAnimate(
      popover,
      { opacity: [0, 1], transform: ['translateY(-8px) scale(0.96)', 'translateY(0px) scale(1)'] },
      { type: 'spring', duration: 0.28, bounce: 0.14 }
    )
  );
  await wait(260, runId);

  await playDoubleTapHUD(runId);

  stageStepText.textContent = COPY.s3rStep2;
  dock.classList.add('is-shown');
  trackAnim(
    mAnimate(
      dock,
      { opacity: [0, 1], transform: ['translateY(-10px) scale(0.96)', 'translateY(0px) scale(1)'] },
      { type: 'spring', duration: 0.30, bounce: 0.16 }
    )
  );
  await wait(520, runId);

  stageStepText.textContent = COPY.s3rStep3;
  await movePointerTo(chip5, 0.5, 0.5, 0.44, runId);
  chip5.classList.add('is-picked');
  await clickPointerAt(runId);
  await wait(140, runId);

  trackAnim(
    mAnimate(
      dock,
      { opacity: 0, transform: 'translateY(-8px) scale(0.96)' },
      { duration: 0.14, ease: EASE_OUT }
    )
  );
  trackAnim(
    mAnimate(
      popover,
      { opacity: 0, transform: 'translateY(-6px) scale(0.97)' },
      { duration: 0.16, delay: 0.03, ease: EASE_OUT }
    )
  );
  await wait(170, runId);

  pastedEl.textContent = 'LGTM ✅  LGTM ✅  LGTM ✅  LGTM ✅  LGTM ✅';
  trackAnim(
    mAnimate(
      pastedEl,
      { opacity: [0, 1], transform: ['scale(0.94)', 'scale(1)'] },
      { type: 'spring', duration: 0.28, bounce: 0.2 }
    )
  );
  pulseMenuIcon();
  await wait(1400, runId);
}

// Scene 5: Type to search screenshot OCR offline (~4.75s)
async function runSceneSearch(runId) {
  stageCaptionEl.textContent = COPY.s4sApp;
  stageStepText.textContent = COPY.s4sStep1;
  startDotProgress('search', 4.8);

  stageCanvas.innerHTML = `
    <div class="scene-input-shell is-focused">
      <span class="scene-input-label">${COPY.s4sLabel}</span>
      <div class="scene-input-line">
        <span class="scene-prefix">${COPY.s4sPrefix}</span>
        <span class="scene-pasted" id="s3Pasted"></span>
        <span class="scene-caret"></span>
      </div>
    </div>

    <div class="demo-popover" id="s3Popover">
      <div class="misty-list">
        <div class="misty-search-bar">
          <svg viewBox="0 0 16 16" fill="none"><circle cx="7.2" cy="7.2" r="4.6" stroke="currentColor" stroke-width="1.4"/><path d="M10.8 10.8L13.8 13.8" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/></svg>
          <span class="search-typed" id="s3Query"></span>
          <span class="search-placeholder" id="s3Ph">${COPY.s2SearchPlaceholder}</span>
        </div>
        <div class="demo-row" id="s3Extra1">
          <div class="demo-row-lead">
            <span class="demo-glyph">{ }</span>
            <div class="demo-row-text">
              <span class="demo-row-name">RoundedRectangle(cornerRadius: 20)</span>
              <span class="demo-row-sub">Xcode · Swift</span>
            </div>
          </div>
        </div>
        <div class="demo-row" id="s3Extra2">
          <div class="demo-row-lead">
            <span class="demo-glyph"><span class="demo-swatch" style="background:#2574FF"></span></span>
            <div class="demo-row-text">
              <span class="demo-row-name">#2574FF</span>
              <span class="demo-row-sub">Figma · Color</span>
            </div>
          </div>
        </div>
        <div class="demo-row" id="s3OcrRow">
          <div class="demo-row-lead">
            <span class="demo-glyph">◫</span>
            <div class="demo-row-text">
              <span class="demo-row-name">Receipt_INV-0419.png</span>
              <span class="demo-row-sub">${COPY.s4sOcrRowSub}</span>
            </div>
          </div>
        </div>
      </div>

      <aside class="misty-preview" id="s3Preview">
        <div class="prev-head">
          <span class="prev-title">${COPY.s4sPrevTitle}</span>
          <span class="prev-meta">PNG · 184 KB</span>
        </div>
        <svg viewBox="0 0 320 112" width="100%" height="112" fill="none" aria-hidden="true">
          <rect width="320" height="112" rx="12" fill="#F6F8FC" stroke="#E4E8F0"/>
          <rect x="18" y="24" width="44" height="44" rx="11" fill="#16171B"/>
          <g transform="translate(40 52) rotate(21.486)"><rect x="-4" y="-17" width="8" height="22" rx="4" fill="#2574FF"/></g>
          <g transform="translate(40 52) rotate(-21.486)"><rect x="-5" y="-18" width="10" height="24" rx="5" fill="#16171B"/><rect x="-4" y="-17" width="8" height="22" rx="4" fill="#FFFFFF"/></g>
          <text x="78" y="44" fill="#14161B" font-family="-apple-system, sans-serif" font-size="14" font-weight="600">Receipt · INV-0419</text>
          <text x="78" y="66" fill="#535A6B" font-family="ui-monospace, monospace" font-size="11.5">${COPY.s4sSvgSub}</text>
          <rect x="74" y="28" width="154" height="22" rx="5" fill="#2574FF" fill-opacity="0.16" stroke="#2574FF" stroke-opacity="0.55"/>
        </svg>
        <div class="prev-meta">${COPY.s4sPrevFooter}</div>
      </aside>
    </div>`;

  const popover = document.getElementById('s3Popover');
  const preview = document.getElementById('s3Preview');
  const qEl = document.getElementById('s3Query');
  const phEl = document.getElementById('s3Ph');
  const extra1 = document.getElementById('s3Extra1');
  const extra2 = document.getElementById('s3Extra2');
  const ocrRow = document.getElementById('s3OcrRow');
  const pastedEl = document.getElementById('s3Pasted');

  if (isReduced()) {
    popover.classList.add('is-shown');
    preview.classList.add('is-shown');
    phEl.style.display = 'none';
    qEl.textContent = '0419';
    extra1.style.display = 'none';
    extra2.style.display = 'none';
    ocrRow.classList.add('is-active');
    return;
  }

  await wait(120, runId);
  await playHoldProgressHUD(runId);

  popover.classList.add('is-shown');
  trackAnim(
    mAnimate(
      popover,
      { opacity: [0, 1], transform: ['translateY(-8px) scale(0.96)', 'translateY(0px) scale(1)'] },
      { type: 'spring', duration: 0.28, bounce: 0.12 }
    )
  );
  await wait(260, runId);

  stageStepText.textContent = COPY.s4sStep2;
  phEl.style.display = 'none';
  for (const ch of ['0', '4', '1', '9']) {
    qEl.textContent += ch;
    await wait(105, runId);
  }

  extra1.style.display = 'none';
  extra2.style.display = 'none';
  ocrRow.classList.add('is-active');
  preview.classList.add('is-shown');
  trackAnim(
    mAnimate(
      preview,
      { opacity: [0, 1], transform: ['translateX(-8px) scale(0.975)', 'translateX(0px) scale(1)'] },
      { type: 'spring', duration: 0.28, bounce: 0.12 }
    )
  );
  await wait(860, runId);

  stageStepText.textContent = COPY.s4sStep3;
  await movePointerTo(ocrRow, 0.52, 0.5, 0.44, runId);
  ocrRow.classList.add('is-clicked');
  await clickPointerAt(runId);
  ocrRow.classList.remove('is-clicked');

  trackAnim(
    mAnimate(
      popover,
      { opacity: 0, transform: 'translateY(-6px) scale(0.97)' },
      { duration: 0.16, ease: EASE_OUT }
    )
  );
  await wait(120, runId);

  pastedEl.textContent = 'INV-0419';
  trackAnim(
    mAnimate(
      pastedEl,
      { opacity: [0, 1], transform: ['scale(0.94)', 'scale(1)'] },
      { type: 'spring', duration: 0.28, bounce: 0.2 }
    )
  );
  pulseMenuIcon();
  await wait(1350, runId);
}

// Scene 5: Drag image straight out of HoldV history into Figma/Doc (~4.6s)
async function runSceneDrag(runId) {
  stageCaptionEl.textContent = COPY.s5dApp;
  stageStepText.textContent = COPY.s5dStep1;
  startDotProgress('drag', 4.65);

  stageCanvas.innerHTML = `
    <div class="drag-image-scene">
      <div class="drag-list-panel" id="s4List">
        <div class="misty-search-bar">
          <svg viewBox="0 0 16 16" fill="none"><circle cx="7.2" cy="7.2" r="4.6" stroke="currentColor" stroke-width="1.4"/><path d="M10.8 10.8L13.8 13.8" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/></svg>
          <span class="search-placeholder">${COPY.s2SearchPlaceholder}</span>
        </div>
        <div class="demo-row" id="s4Row0">
          <div class="demo-row-lead">
            <span class="demo-glyph">{ }</span>
            <div class="demo-row-text">
              <span class="demo-row-name">RoundedRectangle(cornerRadius: 20)</span>
              <span class="demo-row-sub">Xcode · Swift</span>
            </div>
          </div>
        </div>
        <div class="demo-row is-active" id="s4ImgRow">
          <div class="demo-row-lead">
            <span class="thumb-mini">${sampleArtSVG('thumb')}</span>
            <div class="demo-row-text">
              <span class="demo-row-name">Hero_Banner.png</span>
              <span class="demo-row-sub">${COPY.s5dImgSub}</span>
            </div>
          </div>
        </div>
        <div class="demo-row" id="s4Row2">
          <div class="demo-row-lead">
            <span class="demo-glyph"><span class="demo-swatch" style="background:#2574FF"></span></span>
            <div class="demo-row-text">
              <span class="demo-row-name">#2574FF</span>
              <span class="demo-row-sub">Figma · Color</span>
            </div>
          </div>
        </div>
      </div>

      <div class="target-drop-canvas" id="s4DropBox">
        <div class="target-canvas-head">
          <span class="target-canvas-title">${COPY.s5dCanvasTitle}</span>
          <span class="target-canvas-hint" id="s4DropHint">${COPY.s5dHintWait}</span>
        </div>
        <div class="target-drop-body" id="s4DropBody">
          <span class="target-placeholder">${COPY.s5dEmpty}</span>
        </div>
      </div>
    </div>

    <div class="drag-ghost-card" id="s4Ghost" aria-hidden="true">
      <div class="drag-ghost-img">${sampleArtSVG('ghost')}</div>
      <span class="drag-ghost-plus">+</span>
    </div>`;

  const listPanel = document.getElementById('s4List');
  const imgRow = document.getElementById('s4ImgRow');
  const dropBox = document.getElementById('s4DropBox');
  const dropHint = document.getElementById('s4DropHint');
  const dropBody = document.getElementById('s4DropBody');
  const ghost = document.getElementById('s4Ghost');

  const droppedMarkup = `
    <div class="dropped-art-card" id="s4PlacedArt">
      <div class="dropped-art-frame">${sampleArtSVG('placed')}</div>
      <div class="dropped-art-meta">
        <span class="dropped-art-name">Hero_Banner.png</span>
        <span>1920 × 1080 · PNG</span>
      </div>
    </div>`;

  if (isReduced()) {
    listPanel.classList.add('is-shown');
    dropBox.classList.add('is-dropped');
    dropHint.textContent = COPY.s5dHintDone;
    dropBody.innerHTML = droppedMarkup;
    return;
  }

  await wait(120, runId);
  await playHoldProgressHUD(runId);

  listPanel.classList.add('is-shown');
  trackAnim(
    mAnimate(
      listPanel,
      { opacity: [0, 1], transform: ['translateY(-8px) scale(0.96)', 'translateY(0px) scale(1)'] },
      { type: 'spring', duration: 0.30, bounce: 0.14 }
    )
  );
  await wait(280, runId);

  await movePointerTo(imgRow, 0.45, 0.5, 0.44, runId);
  demoPointer.classList.add('is-pressing');
  imgRow.classList.add('is-clicked');
  await wait(120, runId);

  stageStepText.textContent = COPY.s5dStep2;
  const fromPt = getRelativePoint(imgRow, 0.45, 0.5);
  const toPt = getRelativePoint(dropBody, 0.5, 0.5);

  ghost.style.opacity = '1';
  listPanel.classList.add('is-dimmed');
  trackAnim(
    mAnimate(
      ghost,
      {
        opacity: [0.35, 1],
        transform: [
          `translate3d(${fromPt.x}px, ${fromPt.y}px, 0) scale(0.75) rotate(-4deg)`,
          `translate3d(${toPt.x}px, ${toPt.y}px, 0) scale(1.02) rotate(1.2deg)`
        ]
      },
      { duration: 0.76, ease: EASE_OUT }
    )
  );
  trackAnim(
    mAnimate(
      demoPointer,
      { transform: [`translate3d(${fromPt.x}px, ${fromPt.y}px, 0)`, `translate3d(${toPt.x}px, ${toPt.y}px, 0)`] },
      { duration: 0.76, ease: EASE_OUT }
    )
  );
  pointerPos = toPt;

  await wait(400, runId);
  dropBox.classList.add('is-over');
  dropHint.textContent = COPY.s5dHintDrop;
  await wait(380, runId);

  demoPointer.classList.remove('is-pressing');
  imgRow.classList.remove('is-clicked');
  ghost.style.opacity = '0';
  dropBox.classList.remove('is-over');
  dropBox.classList.add('is-dropped');
  dropHint.textContent = COPY.s5dHintDone;
  stageStepText.textContent = COPY.s5dStep3;

  dropBody.innerHTML = droppedMarkup;
  const placed = document.getElementById('s4PlacedArt');
  if (placed) {
    trackAnim(
      mAnimate(
        placed,
        { opacity: [0, 1], transform: ['scale(0.92)', 'scale(1)'] },
        { type: 'spring', duration: 0.38, bounce: 0.18 }
      )
    );
  }
  trackAnim(
    mAnimate(
      listPanel,
      { opacity: 0.72, transform: 'scale(0.985)' },
      { duration: 0.22, ease: EASE_OUT }
    )
  );
  pulseMenuIcon();
  await wait(1450, runId);
}

// Scene 6: Auto-mask sensitive API keys in UI, restore automatically on paste (~4.4s)
async function runSceneSecret(runId) {
  stageCaptionEl.textContent = COPY.s6App;
  stageStepText.textContent = COPY.s6Step1;
  startDotProgress('secret', 4.45);

  const lockSVG = `<svg width="14" height="14" viewBox="0 0 16 16" fill="none" aria-hidden="true"><rect x="3.25" y="7" width="9.5" height="6.5" rx="2" stroke="currentColor" stroke-width="1.4"/><path d="M5.5 7V5.25a2.5 2.5 0 0 1 5 0V7" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/></svg>`;
  stageCanvas.innerHTML = `
    <div class="scene-input-shell is-focused">
      <span class="scene-input-label">${COPY.s6Label}</span>
      <div class="scene-input-line">
        <span class="scene-prefix is-mono">${COPY.s6Prefix}</span>
        <span class="scene-pasted" id="s6Pasted"></span>
        <span class="scene-caret"></span>
      </div>
    </div>

    <div class="demo-popover" id="s6Popover">
      <div class="misty-list">
        <div class="demo-row is-active" id="s6SecretRow">
          <div class="demo-row-lead">
            <span class="demo-glyph">${lockSVG}</span>
            <div class="demo-row-text">
              <span class="demo-row-name">sk-proj-••••••••••••9xK2</span>
              <span class="demo-row-sub">${COPY.s6RowSub}</span>
            </div>
          </div>
        </div>
        <div class="demo-row">
          <div class="demo-row-lead">
            <span class="demo-glyph">${lockSVG}</span>
            <div class="demo-row-text">
              <span class="demo-row-name">${COPY.s6OtpName}</span>
              <span class="demo-row-sub">${COPY.s6OtpSub}</span>
            </div>
          </div>
        </div>
        <div class="demo-row">
          <div class="demo-row-lead">
            <span class="demo-glyph">{ }</span>
            <div class="demo-row-text">
              <span class="demo-row-name">export NODE_ENV=production</span>
              <span class="demo-row-sub">Cursor · Shell</span>
            </div>
          </div>
        </div>
      </div>

      <aside class="misty-preview" id="s6Preview">
        <div class="prev-head">
          <span class="prev-title">${COPY.s6PrevTitle}</span>
          <span class="prev-meta">${COPY.s6PrevMeta}</span>
        </div>
        <div class="secret-shield-box">
          <div class="secret-masked-code">sk-proj-••••••••••••9xK2</div>
          <div class="secret-status-line">
            <span class="secret-dot"></span>
            <span>${COPY.s6PrevBadge}</span>
          </div>
        </div>
        <div class="prev-meta">${COPY.s6PrevHint}</div>
      </aside>
    </div>`;

  const popover = document.getElementById('s6Popover');
  const preview = document.getElementById('s6Preview');
  const secretRow = document.getElementById('s6SecretRow');
  const pastedEl = document.getElementById('s6Pasted');

  if (isReduced()) {
    popover.classList.add('is-shown');
    preview.classList.add('is-shown');
    pastedEl.classList.add('is-restored');
    pastedEl.textContent = 'sk-proj-7f2a8c4e9xK2';
    stageStepText.textContent = COPY.s6Step2;
    return;
  }

  await wait(120, runId);
  await playHoldProgressHUD(runId);

  popover.classList.add('is-shown');
  preview.classList.add('is-shown');
  trackAnim(
    mAnimate(
      popover,
      { opacity: [0, 1], transform: ['translateY(-8px) scale(0.96)', 'translateY(0px) scale(1)'] },
      { type: 'spring', duration: 0.30, bounce: 0.14 }
    )
  );
  await wait(920, runId);

  stageStepText.textContent = COPY.s6Step2;
  await movePointerTo(secretRow, 0.52, 0.5, 0.44, runId);
  secretRow.classList.add('is-clicked');
  await clickPointerAt(runId);
  secretRow.classList.remove('is-clicked');

  trackAnim(
    mAnimate(
      popover,
      { opacity: 0, transform: 'translateY(-6px) scale(0.97)' },
      { duration: 0.16, ease: EASE_OUT }
    )
  );
  await wait(120, runId);

  pastedEl.classList.add('is-restored');
  pastedEl.textContent = 'sk-proj-7f2a8c4e9xK2';
  trackAnim(
    mAnimate(
      pastedEl,
      { opacity: [0, 1], transform: ['scale(0.94)', 'scale(1)'] },
      { type: 'spring', duration: 0.28, bounce: 0.2 }
    )
  );
  pulseMenuIcon();
  await wait(1400, runId);
}

// Scene 7: More scenes to explore (~4.9s)
async function runSceneMore(runId) {
  stageCaptionEl.textContent = COPY.s7App;
  stageStepText.textContent = COPY.s7Step1;
  startDotProgress('more', 4.95);

  stageCanvas.innerHTML = `
    <div class="more-scene-wrap">
      <div class="more-scene-head" id="s7Head">
        <h3 class="more-scene-title">${COPY.s7Title}</h3>
        <p class="more-scene-sub">${COPY.s7Sub}</p>
      </div>
      <div class="more-grid" id="s7Grid">
        ${COPY.s7Tiles
          .map(
            (tile, i) => `
          <div class="more-tile" id="s7Tile${i}" style="opacity:0">
            <span class="more-tile-key">${tile.k}</span>
            <div class="more-tile-text">
              <span class="more-tile-name">${tile.name}</span>
              <span class="more-tile-desc">${tile.desc}</span>
            </div>
          </div>`
          )
          .join('')}
      </div>
      <a class="more-cta-link" data-download-link href="${latestDmgUrl}" download>${COPY.s7Cta}</a>
    </div>`;

  const tileEls = Array.from(stageCanvas.querySelectorAll('.more-tile'));
  if (isReduced()) {
    tileEls.forEach((el) => { el.style.opacity = '1'; });
    return;
  }

  tileEls.forEach((el, idx) => {
    trackAnim(
      mAnimate(
        el,
        { opacity: [0, 1], transform: ['translateY(10px) scale(0.96)', 'translateY(0px) scale(1)'] },
        { type: 'spring', duration: 0.34, bounce: 0.14, delay: idx * 0.06 }
      )
    );
  });
  await wait(620, runId);

  await movePointerTo(tileEls[2], 0.55, 0.52, 0.48, runId);
  tileEls[2].classList.add('is-lit');
  await wait(760, runId);
  tileEls[2].classList.remove('is-lit');

  await movePointerTo(tileEls[4], 0.55, 0.52, 0.48, runId);
  tileEls[4].classList.add('is-lit');
  await wait(760, runId);
  tileEls[4].classList.remove('is-lit');

  await movePointerTo(tileEls[0], 0.55, 0.52, 0.46, runId);
  tileEls[0].classList.add('is-lit');
  await wait(1200, runId);
}

/* ==========================================================================
   5. Scene Orchestrator & Minimal Bottom Dots/Progress Nav
   ========================================================================== */
async function playScene(sceneName, direction = 0) {
  stopCurrentScene();
  currentScene = sceneName;
  const runId = sceneRunId;

  stageDotsEl.querySelectorAll('.stage-dot-btn').forEach((btn) => {
    const active = btn.dataset.scene === sceneName;
    btn.classList.toggle('is-active', active);
    btn.setAttribute('aria-selected', String(active));
  });

  if (stageSceneTag && SCENE_TAG_KEYS[sceneName]) {
    stageSceneTag.textContent = COPY[SCENE_TAG_KEYS[sceneName]];
  }

  if (direction !== 0 && mAnimate && !isReduced()) {
    const dx = direction > 0 ? 14 : -14;
    trackAnim(
      mAnimate(
        stageCanvas,
        { opacity: [0.3, 1], transform: [`translateX(${dx}px)`, 'translateX(0px)'] },
        { duration: 0.20, ease: EASE_OUT }
      )
    );
  }

  try {
    if (sceneName === 'tap') await runSceneTap(runId);
    else if (sceneName === 'hold') await runSceneHold(runId);
    else if (sceneName === 'cycle') await runSceneCycle(runId);
    else if (sceneName === 'repeat') await runSceneRepeat(runId);
    else if (sceneName === 'search') await runSceneSearch(runId);
    else if (sceneName === 'drag') await runSceneDrag(runId);
    else if (sceneName === 'secret') await runSceneSecret(runId);
    else await runSceneMore(runId);

    if (!isReduced() && runId === sceneRunId) {
      const nextIdx = (SCENES.indexOf(sceneName) + 1) % SCENES.length;
      playScene(SCENES[nextIdx], 1);
    }
  } catch (err) {
    if (err !== CANCELLED) console.error(err);
  }
}

stageDotsEl.addEventListener('click', (e) => {
  const btn = e.target.closest('.stage-dot-btn');
  if (!btn || !btn.dataset.scene) return;
  const prevIdx = SCENES.indexOf(currentScene);
  const nextIdx = SCENES.indexOf(btn.dataset.scene);
  playScene(btn.dataset.scene, nextIdx >= prevIdx ? 1 : -1);
});

stageDotsEl.addEventListener('keydown', (e) => {
  if (e.key !== 'ArrowRight' && e.key !== 'ArrowLeft') return;
  e.preventDefault();
  const idx = SCENES.indexOf(currentScene);
  const delta = e.key === 'ArrowRight' ? 1 : -1;
  const nextIdx = (idx + delta + SCENES.length) % SCENES.length;
  const nextScene = SCENES[nextIdx];
  playScene(nextScene, delta);
  const nextBtn = stageDotsEl.querySelector(`.stage-dot-btn[data-scene="${nextScene}"]`);
  if (nextBtn) nextBtn.focus();
});

/* ==========================================================================
   6. Hero Wave, Fixed-Width Kinetic Token & Scroll Reveals
   ========================================================================== */
function runHeroChoreography() {
  if (!mAnimate || isReduced()) return;
  const lead = document.querySelector('[data-anim="hero-lead"]');
  const sub = document.querySelector('[data-anim="hero-sub"]');
  const cta = document.querySelector('[data-anim="hero-cta"]');
  const stage = document.querySelector('[data-anim="hero-stage"]');

  if (lead) mAnimate(lead, { opacity: [0, 1], transform: ['translateY(14px)', 'translateY(0px)'] }, { duration: 0.48, ease: EASE_OUT });
  if (sub) mAnimate(sub, { opacity: [0, 1], transform: ['translateY(10px)', 'translateY(0px)'] }, { duration: 0.42, delay: 0.06, ease: EASE_OUT });
  if (cta) mAnimate(cta, { opacity: [0, 1], transform: ['translateY(8px)', 'translateY(0px)'] }, { duration: 0.40, delay: 0.11, ease: EASE_OUT });
  if (stage) mAnimate(stage, { opacity: [0, 1], transform: ['translateY(14px) scale(0.985)', 'translateY(0px) scale(1)'] }, { duration: 0.50, delay: 0.15, ease: EASE_OUT });
}

function setupScrollReveals() {
  if (!mInView || !mAnimate || isReduced()) return;

  const head = document.querySelector('[data-anim="scroll-head"]');
  if (head) {
    mInView(head, () => {
      mAnimate(head, { opacity: [0.01, 1], transform: ['translateY(12px)', 'translateY(0px)'] }, { duration: 0.42, ease: EASE_OUT });
    }, { amount: 0.25 });
  }

  const grid = document.getElementById('virtuesGrid');
  if (grid) {
    const delays = [0, 0.05, 0.09, 0.125];
    mInView(grid, () => {
      grid.querySelectorAll('[data-anim="virtue-cell"]').forEach((cell, i) => {
        mAnimate(cell, { opacity: [0.01, 1], transform: ['translateY(14px)', 'translateY(0px)'] }, { duration: 0.42, delay: delays[i] ?? 0.12, ease: EASE_OUT });
      });
    }, { amount: 0.18 });
  }

  const shortcutsHead = document.querySelectorAll('[data-anim="scroll-shortcuts-head"]');
  if (shortcutsHead.length) {
    mInView(shortcutsHead[0], () => {
      shortcutsHead.forEach((el, i) => {
        mAnimate(el, { opacity: [0.01, 1], transform: ['translateY(12px)', 'translateY(0px)'] }, { duration: 0.40, delay: i * 0.05, ease: EASE_OUT });
      });
    }, { amount: 0.25 });
  }

  const shortcutsGrid = document.getElementById('shortcutsGrid');
  if (shortcutsGrid) {
    mInView(shortcutsGrid, () => {
      shortcutsGrid.querySelectorAll('[data-anim="shortcut-cell"]').forEach((cell, i) => {
        mAnimate(cell, { opacity: [0.01, 1], transform: ['translateY(12px)', 'translateY(0px)'] }, { duration: 0.38, delay: Math.min(i * 0.04, 0.24), ease: EASE_OUT });
      });
    }, { amount: 0.14 });
  }

  const closing = document.querySelector('[data-anim="closing-card"]');
  if (closing) {
    mInView(closing, () => {
      mAnimate(closing, { opacity: [0.01, 1], transform: ['translateY(14px) scale(0.985)', 'translateY(0px) scale(1)'] }, { duration: 0.46, ease: EASE_OUT });
    }, { amount: 0.2 });
  }
}

function renderKineticToken(animateSwap = false) {
  const tk = KINETIC_TOKENS[tokenIdx];
  kineticTokenEl.style.backgroundColor = tk.bg;
  kineticTokenEl.style.color = tk.fg;

  if (!animateSwap || !mAnimate || isReduced()) {
    kineticWordEl.textContent = tk.word;
    kineticTokenEl.style.transform = `rotate(${tk.tilt}deg)`;
    return;
  }

  if (activeTokenAnim && activeTokenAnim.stop) activeTokenAnim.stop();
  kineticWordEl.textContent = tk.word;
  mAnimate(
    kineticWordEl,
    { opacity: [0, 1], transform: ['translateY(14px)', 'translateY(0px)'] },
    { duration: 0.26, ease: EASE_OUT }
  );
  activeTokenAnim = mAnimate(
    kineticTokenEl,
    { transform: [`rotate(${tk.tilt * -0.5}deg) scale(0.96)`, `rotate(${tk.tilt}deg) scale(1)`] },
    { type: 'spring', duration: 0.42, bounce: 0.22 }
  );
}

kineticTokenEl.addEventListener('click', () => {
  tokenIdx = (tokenIdx + 1) % KINETIC_TOKENS.length;
  renderKineticToken(true);
});

window.setInterval(() => {
  if (document.hidden || isReduced()) return;
  tokenIdx = (tokenIdx + 1) % KINETIC_TOKENS.length;
  renderKineticToken(true);
}, 2600);

/* ==========================================================================
   7. Utilities & Bootstrap
   ========================================================================== */
const onScroll = () => siteHeader.classList.toggle('is-scrolled', window.scrollY > 12);
window.addEventListener('scroll', onScroll, { passive: true });
onScroll();

closingIconBtn.addEventListener('click', () => {
  pulseMenuIcon();
  if (mAnimate && !isReduced()) {
    mAnimate(
      closingIconBtn,
      { transform: ['scale(0.92) rotate(-7deg)', 'scale(1) rotate(0deg)'] },
      { type: 'spring', duration: 0.44, bounce: 0.3 }
    );
  }
});

function updateClock() {
  const el = document.getElementById('stageClock');
  if (!el) return;
  const d = new Date();
  el.textContent = `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
}
updateClock();
window.setInterval(updateClock, 30000);

renderKineticToken(false);
syncLatestRelease();
loadMotion().then(() => {
  runHeroChoreography();
  setupScrollReveals();
  playScene('tap', 0);
});
