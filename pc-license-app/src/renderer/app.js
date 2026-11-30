'use strict';

const api = window.licenseDesk;
const $ = (id) => document.getElementById(id);
const state = { slides: [], identity: null, busy: false, destination: null };

function notify(message, good = false) {
  const element = $('notice');
  element.textContent = message;
  element.classList.toggle('ok', good);
  element.hidden = !message;
  if (message) element.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
}

function explain(error) {
  return String(error?.message || error).replace(/^Error invoking remote method '[^']+': Error: /, '');
}

async function run(action) {
  try { notify(''); await action(); } catch (error) { notify(explain(error)); }
}

function parseTime(input) {
  const parts = input.trim().split(':');
  if (parts.length < 2 || parts.length > 3 || parts.some((part) => !/^\d{1,3}$/.test(part))) {
    throw new Error('Enter slide time as mm:ss or hh:mm:ss.');
  }
  const [seconds, minutes, hours] = parts.map(Number).reverse();
  if (seconds > 59 || minutes > 59 || (hours || 0) > 999) throw new Error('A slide time is outside the supported range.');
  return ((hours || 0) * 3600 + minutes * 60 + seconds) * 1000;
}

function formatTime(milliseconds) {
  const total = Math.floor(milliseconds / 1000);
  const hour = Math.floor(total / 3600);
  const minute = Math.floor((total % 3600) / 60);
  const second = total % 60;
  return hour ? `${hour}:${String(minute).padStart(2, '0')}:${String(second).padStart(2, '0')}`
    : `${String(minute).padStart(2, '0')}:${String(second).padStart(2, '0')}`;
}

function renderSlides() {
  $('slides-list').replaceChildren();
  $('slides-empty').hidden = state.slides.length > 0;
  $('slide-count').textContent = `${state.slides.length} slide${state.slides.length === 1 ? '' : 's'}`;
  state.slides.forEach((slide, position) => {
    const row = document.createElement('div');
    row.className = 'slide-row';
    const number = document.createElement('span');
    number.className = 'slide-index'; number.textContent = String(position + 1).padStart(2, '0');
    const filename = document.createElement('span');
    filename.className = 'slide-name'; filename.textContent = slide.name; filename.title = slide.path;
    const label = document.createElement('span'); label.className = 'time-label'; label.textContent = 'AT';
    const time = document.createElement('input');
    time.className = 'slide-time'; time.value = slide.time; time.setAttribute('aria-label', `Time for ${slide.name}`);
    time.addEventListener('input', () => { slide.time = time.value; });
    const actions = document.createElement('div'); actions.className = 'slide-actions';
    for (const [text, offset, title] of [['↑', -1, 'Move earlier'], ['↓', 1, 'Move later']]) {
      const button = document.createElement('button'); button.type = 'button'; button.textContent = text; button.title = title;
      button.disabled = position + offset < 0 || position + offset >= state.slides.length;
      button.addEventListener('click', () => {
        [state.slides[position], state.slides[position + offset]] = [state.slides[position + offset], state.slides[position]];
        renderSlides();
      });
      actions.append(button);
    }
    const remove = document.createElement('button'); remove.type = 'button'; remove.title = 'Remove slide'; remove.textContent = '×';
    remove.addEventListener('click', () => { state.slides.splice(position, 1); renderSlides(); });
    actions.append(remove);
    row.append(number, filename, label, time, actions);
    $('slides-list').append(row);
  });
}

function showIdentity(status) {
  state.identity = status;
  $('setup-box').hidden = status.hasIdentity;
  $('identity-info').hidden = !status.hasIdentity;
  $('identity-badge').textContent = status.hasIdentity ? 'KEY READY' : 'SETUP NEEDED';
  $('identity-badge').classList.toggle('ready', status.hasIdentity);
  if (status.hasIdentity) {
    $('public-key').textContent = status.publicKey;
    $('public-key').title = status.publicKey;
    $('key-path').textContent = `Back up both issuer files · ${status.keyFile} · ${status.publicFile}`;
  }
}

$('create-key').addEventListener('click', () => run(async () => {
  showIdentity(await api.createIdentity($('new-passphrase').value));
  $('new-passphrase').value = '';
  notify('Instructor identity created. Back up both issuer-private.pem and issuer-public.txt, then build the Android app with the public key shown here.', true);
}));
$('copy-key').addEventListener('click', () => run(async () => {
  await api.copyText(state.identity.publicKey);
  notify('Public key copied. Pass it to the Android build command, not to students.', true);
}));
$('check-code').addEventListener('click', () => run(async () => {
  const result = await api.inspectRegistration($('registration').value);
  $('registration-status').textContent = `Valid code · device ${result.deviceId}`;
  $('registration-status').classList.add('checked');
  notify(`Registration code accepted. Device ID: ${result.deviceId}`, true);
}));
$('registration').addEventListener('input', () => {
  $('registration-status').textContent = 'Their private device key never leaves their phone.';
  $('registration-status').classList.remove('checked');
});
$('choose-video').addEventListener('click', () => run(async () => {
  const video = await api.selectVideo();
  if (video) $('video-name').textContent = video.name;
}));
$('choose-slides').addEventListener('click', () => run(async () => {
  const available = await api.selectSlides();
  const existing = new Set(state.slides.map((item) => item.index));
  for (const slide of available) {
    if (!existing.has(slide.index)) {
      state.slides.push({ ...slide, time: formatTime(state.slides.length * 2 * 60 * 1000) });
    }
  }
  renderSlides();
}));
$('choose-destination').addEventListener('click', () => run(async () => {
  const proposedId = $('course-id').value.trim();
  state.destination = await api.selectDestination(/^[a-z0-9_-]+$/.test(proposedId) ? `${proposedId}.stcourse` : 'new-course.stcourse');
  if (state.destination) $('destination').textContent = state.destination;
}));
api.onProgress((progress) => {
  $('progress-stage').textContent = progress.stage;
  $('progress-percent').textContent = `${Math.round(progress.fraction * 100)}%`;
  $('progress-bar').style.width = `${Math.min(100, Math.max(0, progress.fraction * 100))}%`;
});
$('issue').addEventListener('click', () => run(async () => {
  if (state.busy) return;
  if (!state.identity?.hasIdentity) throw new Error('Create your instructor identity first.');
  if (!state.destination) throw new Error('Choose a destination for the encrypted course file.');
  if (!state.slides.length) throw new Error('Add at least one slide image.');
  const slides = state.slides.map((slide) => ({ index: slide.index, atMs: parseTime(slide.time) }));
  state.busy = true;
  $('issue').disabled = true;
  $('progress-wrap').hidden = false;
  $('success').hidden = true;
  try {
    const result = await api.issueCourse({
      registrationCode: $('registration').value.trim(),
      courseId: $('course-id').value.trim(), title: $('course-title').value.trim(),
      expiryDate: $('expiry').value, passphrase: $('passphrase').value, slides,
    });
    $('passphrase').value = '';
    $('success').textContent = `Ready for device ${result.deviceId}. Send ${result.destinationPath} to the student. Only their registered app can open it.`;
    $('success').hidden = false;
    $('destination').textContent = 'Choose another destination for a new bundle';
    state.destination = null;
    notify('Course encrypted, signed and exported successfully.', true);
  } finally {
    state.busy = false;
    $('issue').disabled = false;
  }
}));
run(async () => showIdentity(await api.issuerStatus()));
