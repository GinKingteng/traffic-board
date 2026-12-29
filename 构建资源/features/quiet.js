/* 页面减负：把各模块的介绍/说明段落隐藏，并在标题旁放一个带完整说明的「?」。 */
(function () {
  'use strict';
  var CONFIG = {
    clipboard: { title: '.clb-title', hide: ['.clb-desc', '.clb-hint', '.clb-field-hint'] },
    capture: { title: '.cap-title', hide: ['.cap-desc', '.cap-note', '.cap-card-desc'] },
    recorder: { title: '.rec-hero h2', hide: ['.rec-kicker', '.rec-hero-main > p', '.rec-card-head > p', '.rec-foot'] },
    calendar: { title: '.cal-title', hide: ['.cal-sub', '.cal-event-form-hint'] },
    translate: { title: '.tbt-title', hide: ['.tbt-sub'] },
    netspeed: { title: '.ns-hero h2', hide: ['.ns-kicker', '.ns-hero-title > p', '.ns-rate-hint'] },
    cleaner: { title: '.cl-hero h2', hide: ['.cl-kicker', '.cl-hero-main > p', '.cl-card-head p', '.cl-filter-hint'] }
  };
  function ensureHelp(title) {
    var row = title.parentNode && title.parentNode.classList && title.parentNode.classList.contains('tb-title-row') ? title.parentNode : null;
    if (!row) {
      row = document.createElement('div'); row.className = 'tb-title-row';
      title.parentNode.insertBefore(row, title);
      row.appendChild(title);
    }
    var btn = row.querySelector(':scope > .tb-quiet-help');
    if (!btn) {
      btn = document.createElement('button');
      btn.type = 'button'; btn.className = 'tb-quiet-help'; btn.textContent = '?';
      btn.setAttribute('aria-label', '说明');
      row.appendChild(btn);
    }
    btn.setAttribute('aria-haspopup', 'true');
    btn.setAttribute('aria-expanded', 'false');
    btn.setAttribute('aria-controls', 'tbHelpPop');
    return btn;
  }
  var pop = null;
  function closeHelp() {
    if (!pop) return;
    if (pop._owner) { try { pop._owner.setAttribute('aria-expanded', 'false'); } catch (e) {} }
    pop.remove(); pop = null;
  }
  function showHelp(btn) {
    closeHelp();
    var text = btn.title || btn.getAttribute('aria-label') || '说明';
    pop = document.createElement('div');
    pop.id = 'tbHelpPop';
    pop.className = 'tb-help-pop';
    pop.setAttribute('role', 'tooltip');
    pop.textContent = text;
    pop.dataset.forHelp = '1';
    document.body.appendChild(pop);
    try { btn.setAttribute('aria-expanded', 'true'); } catch (e) {}
    var r = btn.getBoundingClientRect();
    var top = r.bottom + 6;
    var left = Math.max(8, Math.min(window.innerWidth - pop.offsetWidth - 8, r.left - 8));
    if (top + pop.offsetHeight > window.innerHeight - 8) top = Math.max(8, r.top - pop.offsetHeight - 6);
    pop.style.left = left + 'px'; pop.style.top = top + 'px';
    pop._owner = btn;
  }
  document.addEventListener('click', function (e) {
    var btn = e.target && e.target.closest ? e.target.closest('.tb-quiet-help') : null;
    if (btn) {
      e.preventDefault(); e.stopPropagation();
      if (pop && pop._owner === btn) { closeHelp(); return; }
      showHelp(btn);
      return;
    }
    if (!(e.target && e.target.closest && e.target.closest('.tb-help-pop'))) closeHelp();
  }, true);
  document.addEventListener('keydown', function (e) {
    if ((e.key === 'Escape' || e.key === 'Esc') && pop) {
      e.preventDefault(); e.stopPropagation();
      closeHelp();
    }
  }, true);
  window.addEventListener('resize', closeHelp);

  window.TBQuiet = {
    apply: function (id, root) {
      if (!root || !CONFIG[id]) return;
      var title = root.querySelector(CONFIG[id].title);
      if (!title) return;
      var texts = [];
      CONFIG[id].hide.forEach(function (sel) {
        Array.prototype.forEach.call(root.querySelectorAll(sel), function (n) {
          var t = (n.textContent || '').trim();
          if (t && texts.indexOf(t) < 0) texts.push(t);
          n.classList.add('tb-quiet-hidden');
        });
      });
      var btn = ensureHelp(title);
      var text = texts.join('\n');
      if (text.length > 1200) text = text.slice(0, 1197) + '…';
      btn.title = text || '说明';
      btn.setAttribute('aria-label', text ? text.slice(0, 80) : '说明');
    }
  };
})();
