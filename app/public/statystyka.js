// Wykres liczby otwartych wpisów dzień po dniu (SVG, jedna seria)
(() => {
  const fig = document.getElementById('wykres-otwarte');
  const zrodlo = document.getElementById('dane-przeplywu');
  if (!fig || !zrodlo) return;
  const dane = JSON.parse(zrodlo.textContent);
  const plotno = fig.querySelector('.wykres-plotno');
  const dymek = fig.querySelector('.wykres-podpowiedz');
  const NS = 'http://www.w3.org/2000/svg';
  const fmt = n => n.toLocaleString('pl-PL');
  const el = (nazwa, atr = {}) => {
    const e = document.createElementNS(NS, nazwa);
    for (const [k, v] of Object.entries(atr)) e.setAttribute(k, v);
    return e;
  };
  const okragla = max => {
    if (max <= 0) return 1;
    const p = Math.pow(10, Math.floor(Math.log10(max)));
    for (const k of [1, 2, 2.5, 5, 10]) if (k * p >= max) return k * p;
    return 10 * p;
  };
  let wybrany = dane.length - 1;

  function rysuj() {
    plotno.textContent = '';
    if (!dane.length) { plotno.textContent = 'Brak danych w tym okresie.'; return; }
    const W = Math.max(plotno.clientWidth, 320), H = 260;
    const m = { l: 64, r: 16, t: 12, b: 28 };
    const w = W - m.l - m.r, h = H - m.t - m.b;
    const ymax = okragla(Math.max(...dane.map(d => d.otwarte)));
    const x = i => m.l + (dane.length === 1 ? w / 2 : (i / (dane.length - 1)) * w);
    const y = v => m.t + h - (v / ymax) * h;
    const svg = el('svg', { width: W, height: H, viewBox: `0 0 ${W} ${H}`, role: 'img',
      'aria-label': 'Liczba otwartych wpisów na koniec dnia' });

    // Siatka i oś Y
    for (let k = 0; k <= 4; k++) {
      const v = ymax * k / 4, yy = y(v);
      svg.append(el('line', { x1: m.l, x2: m.l + w, y1: yy, y2: yy, class: k ? 'siatka' : 'os' }));
      const t = el('text', { x: m.l - 8, y: yy + 4, 'text-anchor': 'end', class: 'etykieta' });
      t.textContent = fmt(v);
      svg.append(t);
    }
    // Oś X: pierwsze dni miesięcy (albo poniedziałki przy krótkim okresie)
    const krotki = dane.length <= 45;
    dane.forEach((d, i) => {
      const dz = new Date(d.dzien + 'T12:00:00');
      if (krotki ? dz.getDay() !== 1 : dz.getDate() !== 1) return;
      const t = el('text', { x: x(i), y: H - 8, 'text-anchor': 'middle', class: 'etykieta' });
      t.textContent = krotki ? `${dz.getDate()}.${String(dz.getMonth() + 1).padStart(2, '0')}`
                             : dz.toLocaleDateString('pl-PL', { month: 'short', year: 'numeric' });
      svg.append(t);
      svg.append(el('line', { x1: x(i), x2: x(i), y1: m.t + h, y2: m.t + h + 4, class: 'os' }));
    });

    svg.append(el('path', { d: dane.map((d, i) => `${i ? 'L' : 'M'}${x(i).toFixed(1)},${y(d.otwarte).toFixed(1)}`).join(''),
      class: 'linia' }));

    // Warstwa podpowiedzi
    const pion = el('line', { y1: m.t, y2: m.t + h, class: 'pion', visibility: 'hidden' });
    const punkt = el('circle', { r: 4, class: 'punkt', visibility: 'hidden' });
    const pole = el('rect', { x: m.l, y: m.t, width: w, height: h, fill: 'transparent' });
    svg.append(pion, punkt, pole);
    plotno.append(svg);

    const pokaz = i => {
      wybrany = Math.max(0, Math.min(dane.length - 1, i));
      const d = dane[wybrany], xx = x(wybrany), yy = y(d.otwarte);
      for (const e of [pion, punkt]) e.setAttribute('visibility', 'visible');
      pion.setAttribute('x1', xx); pion.setAttribute('x2', xx);
      punkt.setAttribute('cx', xx); punkt.setAttribute('cy', yy);
      dymek.textContent = '';
      const wartosc = document.createElement('strong');
      wartosc.textContent = fmt(d.otwarte);
      const opis = document.createElement('span');
      opis.textContent = ' otwartych';
      const dzien = document.createElement('div');
      dzien.className = 'dymek-dzien';
      dzien.textContent = new Date(d.dzien + 'T12:00:00').toLocaleDateString('pl-PL', { day: 'numeric', month: 'long', year: 'numeric' });
      const zmiany = document.createElement('div');
      zmiany.className = 'dymek-zmiany';
      zmiany.textContent = `dodane ${fmt(d.dodane)} · zamknięte ${fmt(d.zrobione + d.zamkniete)} · pominięte ${fmt(d.pominiete)}`;
      dymek.append(dzien, wartosc, opis, zmiany);
      dymek.hidden = false;
      const szer = dymek.offsetWidth;
      dymek.style.left = `${plotno.offsetLeft + Math.min(Math.max(xx - szer / 2, 0), W - szer)}px`;
      dymek.style.top = `${plotno.offsetTop + Math.max(yy - dymek.offsetHeight - 14, 0)}px`;
    };
    const ukryj = () => {
      for (const e of [pion, punkt]) e.setAttribute('visibility', 'hidden');
      dymek.hidden = true;
    };
    pole.addEventListener('pointermove', e => {
      const r = svg.getBoundingClientRect();
      const px = e.clientX - r.left - m.l;
      pokaz(Math.round(dane.length === 1 ? 0 : (px / w) * (dane.length - 1)));
    });
    pole.addEventListener('pointerleave', ukryj);
    fig.onfocus = () => pokaz(wybrany);
    fig.onblur = ukryj;
    fig.onkeydown = e => {
      if (e.key === 'ArrowLeft') { pokaz(wybrany - 1); e.preventDefault(); }
      if (e.key === 'ArrowRight') { pokaz(wybrany + 1); e.preventDefault(); }
    };
  }
  fig.tabIndex = 0;
  rysuj();
  let czekaj;
  window.addEventListener('resize', () => { clearTimeout(czekaj); czekaj = setTimeout(rysuj, 150); });
})();
