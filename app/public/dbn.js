// Kopiowanie identyfikatorów po kliknięciu
document.querySelectorAll('.kopiuj').forEach(el => {
  el.addEventListener('click', () => {
    navigator.clipboard.writeText(el.innerText).then(() => {
      el.classList.add('skopiowano');
      setTimeout(() => el.classList.remove('skopiowano'), 500);
    }).catch(() => alert('Nie udało się skopiować tekstu.'));
  });
});

// Zaznacz wszystkie wpisy na stronie
const wszystkie = document.getElementById('zaznacz-wszystkie');
if (wszystkie) {
  wszystkie.addEventListener('change', () => {
    document.querySelectorAll('input.zaznacz').forEach(c => { c.checked = wszystkie.checked; });
  });
}

// Potwierdzenie przed usunięciem
document.querySelectorAll('[data-potwierdz]').forEach(b => {
  b.addEventListener('click', e => {
    if (!confirm(b.dataset.potwierdz)) e.preventDefault();
  });
});

// Weryfikacja aktualnych rekordów BIB: najwyżej 4 zapytania naraz
(() => {
  const kolejka = [...document.querySelectorAll('.weryfikacja[data-url]')];
  const nastepny = () => {
    const el = kolejka.shift();
    if (!el) return;
    fetch(el.dataset.url, { credentials: 'same-origin' })
      .then(r => r.ok ? r.text() : Promise.reject(new Error('HTTP ' + r.status)))
      .then(html => { el.innerHTML = html; })
      .catch(e => { el.innerHTML = '<span class="weryfikacja-wynik nieznany">Nie udało się sprawdzić rekordu (' + e.message + ').</span>'; })
      .finally(nastepny);
  };
  for (let i = 0; i < 4; i++) nastepny();
})();

// Zamknięcie wpisu, którego błąd już poprawiono (serwer sprawdza rekord ponownie)
document.addEventListener('click', e => {
  const b = e.target.closest('button.zamknij-naprawione');
  if (!b) return;
  const pole = b.closest('.weryfikacja');
  b.disabled = true;
  b.textContent = 'Zamykam…';
  const dane = new FormData();
  dane.append('csrf_token', b.dataset.csrf);
  fetch(b.dataset.url, { method: 'POST', body: dane, credentials: 'same-origin' })
    .then(r => r.text().then(t => r.ok ? t : Promise.reject(new Error(t || 'HTTP ' + r.status))))
    .then(html => {
      pole.innerHTML = html;
      if (pole.querySelector('.zamknieto')) pole.closest('.wpis').classList.add('zamkniety');
    })
    .catch(err => {
      b.disabled = false;
      b.textContent = 'Zamknij naprawione';
      alert('Nie udało się zamknąć wpisu: ' + err.message);
    });
});
