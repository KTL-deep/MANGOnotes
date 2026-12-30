(() => {
  'use strict';
  const root = document.documentElement;
  const $ = (selector) => document.querySelector(selector);
  const all = (selector) => [...document.querySelectorAll(selector)];
  const read = (key) => { try { return localStorage.getItem('mango-site-' + key); } catch { return null; } };
  const write = (key, value) => { try { localStorage.setItem('mango-site-' + key, value); } catch {} };
  const systemDark = window.matchMedia('(prefers-color-scheme: dark)');
  const platform = /Android/i.test(navigator.userAgent) ? 'android' :
    /Windows/i.test(navigator.userAgent) ? 'windows' : '';
  let language = read('language');
  if (language !== 'ru' && language !== 'en') language = /^ru\b/i.test(navigator.language || '') ? 'ru' : 'en';
  let theme = read('theme');
  if (theme !== 'light' && theme !== 'dark') theme = systemDark.matches ? 'dark' : 'light';
  let preview = platform === 'android' ? 'android' : 'windows';
  let guide = platform === 'android' ? 'android' : 'setup';
  const translate = (en, ru) => language === 'ru' ? ru : en;
  const strings = all('[data-ru]').map((node) => [node, node.textContent, node.dataset.ru]);
  const attrs = [
    ...all('[data-ru-label]').map((node) => [node, 'aria-label', node.getAttribute('aria-label'), node.dataset.ruLabel]),
    ...all('[data-ru-alt]').map((node) => [node, 'alt', node.getAttribute('alt'), node.dataset.ruAlt]),
  ];
  const themeToggle = $('#theme-toggle');
  const stage = $('#screen-stage');
  const previewImage = $('#preview-image');
  const editorImage = $('#android-editor-image');
  const editorOpen = $('#editor-preview-open');
  const previewOpen = $('#preview-open');
  const previewCaption = $('#preview-caption-link');

  function updateThemeButton() {
    const dark = theme === 'dark';
    const label = dark ? translate('Switch to light theme', 'Включить светлую тему') :
      translate('Switch to dark theme', 'Включить тёмную тему');
    themeToggle.setAttribute('aria-pressed', String(dark));
    themeToggle.setAttribute('aria-label', label);
    themeToggle.title = label;
  }

  function updatePreview() {
    const android = preview === 'android';
    const src = 'assets/workspace-' + preview + '-' + theme + '.png';
    previewImage.src = src;
    previewImage.width = android ? 780 : 1440;
    previewImage.height = android ? 1688 : 900;
    previewImage.alt = android ? translate('MANGOnotes notes list on Android with synthetic examples', 'Список демонстрационных заметок MANGOnotes на Android') :
      translate('MANGOnotes Windows workspace with synthetic example notes', 'Рабочее пространство MANGOnotes на Windows с демонстрационными заметками');
    previewOpen.href = src;
    previewCaption.href = src;
    stage.classList.toggle('android', android);
    editorOpen.hidden = !android;
    if (android) {
      editorImage.src = 'assets/editor-android-' + theme + '.png';
      editorOpen.href = editorImage.src;
    }
    all('[data-preview]').forEach((button) => button.setAttribute('aria-pressed', String(button.dataset.preview === preview)));
  }

  function setLanguage(next, persist) {
    language = next;
    root.lang = next;
    for (const [node, en, ru] of strings) node.textContent = translate(en, ru);
    for (const [node, attribute, en, ru] of attrs) node.setAttribute(attribute, translate(en, ru));
    document.title = translate('MANGOnotes — Make room for your ideas', 'MANGOnotes — Заметки в твоём ритме');
    all('[data-lang]').forEach((button) => button.setAttribute('aria-pressed', String(button.dataset.lang === language)));
    if ($('#copy-status')) $('#copy-status').textContent = '';
    updateThemeButton();
    updatePreview();
    if (persist) write('language', next);
  }

  function setTheme(next, persist) {
    theme = next;
    root.dataset.theme = next;
    updateThemeButton();
    updatePreview();
    if (persist) write('theme', next);
  }

  function setGuide(next) {
    guide = next;
    all('[data-guide]').forEach((button) => button.setAttribute('aria-pressed', String(button.dataset.guide === guide)));
    all('[data-guide-panel]').forEach((panel) => { panel.hidden = panel.dataset.guidePanel !== guide; });
  }

  async function copyChecksum(button) {
    const code = document.getElementById(button.dataset.copy);
    const value = code.textContent.trim();
    try {
      if (!navigator.clipboard || !navigator.clipboard.writeText) throw new Error('Clipboard unavailable');
      await navigator.clipboard.writeText(value);
    } catch {
      const field = document.createElement('textarea');
      field.value = value;
      field.style.position = 'fixed';
      field.style.left = '-9999px';
      field.setAttribute('readonly', '');
      document.body.appendChild(field);
      field.select();
      let copied = false;
      try { copied = document.execCommand('copy'); } catch {}
      field.remove();
      button.focus();
      if (!copied) {
        const range = document.createRange();
        range.selectNodeContents(code);
        const selection = window.getSelection();
        selection.removeAllRanges();
        selection.addRange(range);
        $('#copy-status').textContent = translate('Checksum selected. Press Ctrl+C or copy it from the selection.', 'Контрольная сумма выделена. Нажми Ctrl+C или скопируй выделенный текст.');
        return;
      }
    }
    $('#copy-status').textContent = translate('SHA-256 checksum copied.', 'Контрольная сумма SHA-256 скопирована.');
  }

  all('[data-lang]').forEach(button => button.addEventListener('click', () => setLanguage(button.dataset.lang, true)));
  themeToggle.addEventListener('click', () => setTheme(theme === 'dark' ? 'light' : 'dark', true));
  systemDark.addEventListener('change', (event) => {
    if (!read('theme')) setTheme(event.matches ? 'dark' : 'light', false);
  });
  all('[data-preview]').forEach(button => button.addEventListener('click', () => { preview = button.dataset.preview; updatePreview(); }));
  all('[data-guide]').forEach(button => button.addEventListener('click', () => setGuide(button.dataset.guide)));
  all('[data-copy]').forEach(button => button.addEventListener('click', () => copyChecksum(button)));
  all('.download-card[data-platform]').forEach(card => {
    const recommended = card.dataset.platform === platform;
    card.classList.toggle('is-recommended', recommended);
    card.querySelector('.recommended').hidden = !recommended;
  });
  setLanguage(language, false);
  setTheme(theme, false);
  setGuide(guide);
})();
