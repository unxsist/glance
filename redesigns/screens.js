// The site's frame strips contain one 320 × 240 image per timestep.
const pages = [
  ['pulse', 'Pulse'], ['agents', 'Agents'], ['deck', 'Key deck'],
  ['playing', 'Music'], ['overhead', 'Overhead'], ['orbital', 'Clock']
];
const steps = document.querySelector('.steps');
const screenImage = document.querySelector('.screen');
const choices = pages.map(([id, name], i) => {
  const button = document.createElement('button');
  button.setAttribute('aria-label', name);
  button.innerHTML = `<small>0${i + 1}</small>${name}`;
  if (steps.classList.contains('dots')) button.replaceChildren();
  button.addEventListener('click', () => showPage(i));
  steps.append(button);
  return button;
});
let page;
const motion = matchMedia('(prefers-reduced-motion: reduce)');
let animation;
function showPage(index) {
  page = (index + pages.length) % pages.length;
  const [id, name] = pages[page];
  choices.forEach((choice, i) => choice.setAttribute('aria-pressed', i === page));
  document.getElementById('counter').textContent = '0' + (page + 1) + ' / 0' + pages.length;
  document.getElementById('current').textContent = name;
  screenImage.alt = name + ' preview';
  const loop = ['overhead', 'orbital', 'pulse'].includes(id) && !motion.matches;
  animation?.cancel();
  screenImage.src = '../docs/site/screens/' + id + (loop ? '.webp' : '.png');
  if (loop) {
    animation = screenImage.animate([
      {transform: 'translateY(0)'}, {transform: 'translateY(-100%)'}
    ], {duration:6000, iterations:Infinity, easing:'steps(60)'});
  }
}
document.querySelectorAll('[data-next]').forEach(button => button.addEventListener('click', () => showPage(page + 1)));
document.querySelectorAll('[data-prev]').forEach(button => button.addEventListener('click', () => showPage(page - 1)));
motion.addEventListener('change', () => showPage(page));
showPage(Number(steps.dataset.start || 0));

// Project a flat screen into the four corners of the Pod's LCD in the source render.
const plane = document.querySelector('.projection');
if (plane) {
  const corners = [[228,108], [605,60], [709,344], [324,415]];
  const [[x0,y0],[x1,y1],[x2,y2],[x3,y3]] = corners;
  const dx = x0-x1+x2-x3, dy = y0-y1+y2-y3;
  const det = (x1-x2)*(y3-y2) - (x3-x2)*(y1-y2);
  const g = (dx*(y3-y2) - dy*(x3-x2)) / det;
  const h = ((x1-x2)*dy - (y1-y2)*dx) / det;
  new ResizeObserver(([entry]) => {
    const s = entry.contentRect.width / 895;
    const matrix = [
      s*(x1-x0+g*x1)/320, s*(y1-y0+g*y1)/320, 0, g/320,
      s*(x3-x0+h*x3)/240, s*(y3-y0+h*y3)/240, 0, h/240,
      0,0,1,0, s*x0,s*y0,0,1
    ];
    plane.style.transform = 'matrix3d(' + matrix.join(',') + ')';
  }).observe(plane.parentElement);
}
