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
