const menu = document.querySelector('.menu');
const nav = document.querySelector('header nav');
function toggleMenu(open) {
  nav.classList.toggle('open', open);
  menu.setAttribute('aria-expanded', open);
  menu.textContent = open ? '×' : '☰';
}
menu.addEventListener('click', () => toggleMenu(!nav.classList.contains('open')));
document.addEventListener('click', event => {
  if (!menu.contains(event.target) && nav.classList.contains('open')) toggleMenu(false);
});
document.addEventListener('keydown', event => {
  if (event.key === 'Escape' && nav.classList.contains('open')) {
    toggleMenu(false);
    menu.focus();
  }
});

const models = ['Pod', 'Console', 'Terminal', 'Radio', 'Link'];
const caseList = document.querySelector('.case-list');
if (caseList) {
  for (const name of models) {
    const id = name.toLowerCase();
    caseList.insertAdjacentHTML('beforeend', `<a href="../docs/cases/${id}/index.html">
      <img src="assets/${id}.webp" alt="" loading="lazy">
      <span class="row">${name}<span aria-hidden="true">↗</span></span>
    </a>`);
  }
}

const release = 'https://github.com/unxsist/glance/releases/latest';
const packages = [
  ['macOS', 'Apple Silicon · macOS 26+ · .tar.gz', 'macos.tar.gz'],
  ['Windows', '64-bit · .exe', 'windows-x64-setup.exe'],
  ['Linux', 'Debian or Ubuntu · amd64 · .deb', 'linux-amd64.deb']
];
document.body.insertAdjacentHTML('beforeend', `
  <dialog id="download" aria-labelledby="download-title">
    <div class="row"><h2 id="download-title">Get Glance</h2><button class="dismiss" aria-label="Close">×</button></div>
    <p>The free desktop app includes the firmware. Try a virtual board before plugging one in.</p>
    ${packages.map(([os, details, file]) => `<a class="row file" href="${release}/download/Glance-desktop-${file}">
      <span><strong>${os}</strong><small>${details}</small></span><span class="arrow" aria-hidden="true">↓</span>
    </a>`).join('')}
    <p><a href="../docs/guide/desktop-app/index.html">Installation guide</a> &nbsp;·&nbsp; <a href="${release}">All downloads ↗</a></p>
  </dialog>
  <dialog id="demo" aria-labelledby="demo-title">
    <div class="row"><h2 id="demo-title">Glance desktop tour</h2><button class="dismiss" aria-label="Close">×</button></div>
    <video controls playsinline preload="none" poster="../docs/site/img/app/app-tour-poster.webp" aria-label="Glance desktop app walkthrough" src="../docs/site/media/app-tour.mp4"></video>
  </dialog>`);
for (const dialog of document.querySelectorAll('dialog')) {
  const video = dialog.querySelector('video');
  dialog.querySelector('.dismiss').addEventListener('click', () => dialog.close());
  dialog.addEventListener('close', () => video?.pause());
  dialog.addEventListener('click', e => {
    if (e.target === dialog && !dialog.matches(':hover')) dialog.close();
  });
  for (const trigger of document.querySelectorAll('[data-open="' + dialog.id + '"]')) {
    trigger.addEventListener('click', () => {
      dialog.showModal();
      video?.play().catch(() => {});
    });
  }
}
