(function () {
  'use strict';

  /* ---------- Demo mirror ---------- */

  var app = document.getElementById('app');
  var screen = document.getElementById('screen');
  var radios = document.querySelectorAll('.modes input');
  var buttons = app.querySelectorAll('.dock button');

  // Crop and transparency are independent in the app, and so they are in the
  // mirror's own controls. The picker below shows one of three at a time.
  var crop = 'face', clear = false, swapTimer;

  function render() {
    if (app.dataset.crop !== crop) {
      app.classList.add('swap');
      clearTimeout(swapTimer);
      swapTimer = setTimeout(function () { app.classList.remove('swap'); }, 320);
    }
    app.dataset.crop = crop;
    app.toggleAttribute('data-clear', clear);
    var shown = clear ? 'clear' : crop;
    radios.forEach(function (r) { r.checked = r.value === shown; });
    buttons.forEach(function (b) {
      b.classList.toggle('on', b.dataset.set === 'clear' ? clear : b.dataset.set === crop);
    });
  }

  radios.forEach(function (r) {
    r.addEventListener('change', function () {
      clear = r.value === 'clear';
      crop = r.value === 'eyes' ? 'eyes' : 'face';
      render();
    });
  });

  buttons.forEach(function (b) {
    b.addEventListener('click', function () {
      if (b.dataset.set === 'clear') clear = !clear; else crop = b.dataset.set;
      render();
    });
  });

  // The hit area is the visible mirror, which is shorter than .app in eyes mode.
  var mirror = app.querySelector('.mirror');
  mirror.addEventListener('pointerenter', function () { app.classList.add('hover'); });
  mirror.addEventListener('pointerleave', function () { if (!drag) app.classList.remove('hover'); });

  /* Dragging: along the top edge only, and it docks if dropped near the notch. */
  var x = 0, drag = null;

  function place(next) {
    var limit = (screen.clientWidth - app.offsetWidth) / 2;
    x = Math.max(-limit, Math.min(limit, next));
    app.style.setProperty('--x', x + 'px');
  }

  mirror.addEventListener('pointerdown', function (e) {
    if (e.button !== 0 || e.target.closest('button')) return;
    drag = { id: e.pointerId, from: e.clientX, x: x, moved: false };
  });
  window.addEventListener('pointermove', function (e) {
    if (!drag || e.pointerId !== drag.id) return;
    var dx = e.clientX - drag.from;
    if (!drag.moved && Math.abs(dx) < 3) return;
    if (!drag.moved) {
      drag.moved = true;
      mirror.setPointerCapture(e.pointerId);
      app.classList.add('drag', 'free');
    }
    place(drag.x + dx);
  });
  function drop(e) {
    if (!drag || e.pointerId !== drag.id) return;
    var moved = drag.moved;
    drag = null;
    app.classList.remove('drag');
    if (!mirror.matches(':hover')) app.classList.remove('hover');
    if (!moved) return;
    if (Math.abs(x) < app.offsetWidth * 0.75) {
      app.classList.remove('free');
      place(0);
    }
  }
  window.addEventListener('pointerup', drop);
  window.addEventListener('pointercancel', drop);
  window.addEventListener('resize', function () { place(x); });

  render();

  /* ---------- The eyes at the bottom watch the pointer ---------- */

  var eyes = document.getElementById('eyes');
  var pupils = eyes.querySelectorAll('.pupil');
  var centres = [51, 149];

  window.addEventListener('pointermove', function (e) {
    var r = eyes.getBoundingClientRect();
    if (r.bottom < 0 || r.top > window.innerHeight) return;
    var k = 200 / r.width;
    pupils.forEach(function (p, i) {
      var dx = (e.clientX - r.left) * k - centres[i];
      var dy = (e.clientY - r.top) * k - 58;
      var pull = Math.min(1, Math.hypot(dx, dy) / 120), a = Math.atan2(dy, dx);
      p.setAttribute('transform', 'translate(' + Math.cos(a) * 19 * pull + ' ' + Math.sin(a) * 26 * pull + ')');
    });
  }, { passive: true });

  if (!window.matchMedia('(prefers-reduced-motion: reduce)').matches) {
    eyes.addEventListener('animationend', function () { eyes.classList.remove('blink'); });
    setInterval(function () { eyes.classList.add('blink'); }, 4200);
  }
})();
