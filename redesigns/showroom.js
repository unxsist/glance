const carousel = document.querySelector('.carousel');
const items = Array.from(carousel.querySelectorAll('.model'));
let selected = models.indexOf('Terminal');
const positions = items.map((item, index) => {
  const button = document.createElement('button');
  button.setAttribute('aria-label', models[index]);
  button.onclick = () => select(index);
  document.querySelector('.positions').append(button);
  item.addEventListener('click', () => {
    if (selected === index) document.querySelector('.case-link').click();
    else select(index);
  });
  return button;
});

function select(index) {
  const n = items.length;
  selected = (index + n) % n;
  items.forEach((item, i) => {
    // Wrapping the index keeps one neighbor visible on each side.
    const delta = (n + i - selected + 2) % n - 2;
    item.dataset.offset = delta;
    item.tabIndex = delta === 0 ? 0 : -1;
    item.setAttribute('aria-label', delta === 0 ? 'Open ' + models[i] + ' print guide' : 'Show ' + models[i]);
    item.setAttribute('aria-hidden', Math.abs(delta) > 1);
    positions[i].setAttribute('aria-pressed', delta === 0);
  });
  document.getElementById('counter').textContent = '0' + (selected + 1) + ' / 0' + n;
  document.getElementById('name').textContent = models[selected];
  document.querySelector('.case-link').href = '../docs/cases/' + items[selected].dataset.case + '/index.html';
}
carousel.querySelector('.prev').onclick = () => select(selected - 1);
carousel.querySelector('.next').onclick = () => select(selected + 1);
carousel.addEventListener('keydown', event => {
  if (!['ArrowRight', 'ArrowLeft'].includes(event.key)) return;
  event.preventDefault();
  select(selected + (event.key === 'ArrowRight' ? 1 : -1));
  if (event.target.classList.contains('model')) items[selected].focus({preventScroll: true});
});
let start;
carousel.addEventListener('touchstart', event => {start = event.touches[0]}, {passive: true});
carousel.addEventListener('touchend', event => {
  if (!start) return;
  const dx = event.changedTouches[0].clientX - start.clientX;
  const dy = event.changedTouches[0].clientY - start.clientY;
  if (Math.abs(dx) > Math.max(50, Math.abs(dy) * 1.6)) select(selected + (dx > 0 ? -1 : 1));
  start = null;
}, {passive: true});
select(selected);
