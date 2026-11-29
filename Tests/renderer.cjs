'use strict';
// Run the actual bundled renderer and drive its UI listeners/native event boundary.
const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
class Element {
  constructor(tag = 'div') {
    this.tagName = tag.toUpperCase(); this.children = []; this.listeners = {}; this.attributes = {};
    this.hidden = false; this.value = ''; this.disabled = false; this.className = ''; this._text = '';
    this.scrollHeight = 100; this.scrollTop = 0; this.clientHeight = 100; this.isConnected = true;
    this.classList = { add: name => { this.className += ` ${name}`; }, toggle: (name, yes) => { this.className = this.className.split(' ').filter(v => v !== name).join(' ') + (yes ? ` ${name}` : ''); } };
  }
  set textContent(value) { this._text = value; this.children = []; }
  get textContent() { return this._text + this.children.map(child => child.textContent).join(''); }
  addEventListener(type, fn) { this.listeners[type] = fn; }
  setAttribute(key, value) { this.attributes[key] = value; }
  removeAttribute(key) { delete this.attributes[key]; if (key === 'src') delete this.src; }
  append(...children) { this.children.push(...children); }
  replaceChildren(...children) { this._text = ''; this.children = children; }
  contains(element) { return this === element || this.children.some(c => c.contains?.(element)); }
  matches(selector) { return selector === '.code-block-header button' && this.tagName === 'BUTTON'; }
  querySelectorAll(selector) {
    const found = [];
    const walk = element => { for (const child of element.children || []) { if (selector === '.code-block-header button' && child.tagName === 'BUTTON') found.push(child); walk(child); } };
    walk(this); return found;
  }
  focus() { document.activeElement = this; }
  click() { if (!this.disabled) this.listeners.click?.({ target: this }); }
}
const html = fs.readFileSync('Resources/index.html', 'utf8');
assert(!/settingsModal|mode-tab|sample-card|languageSelect|newSessionButton/.test(html), 'Persistent settings/demo controls removed');
const elements = Object.fromEntries([...html.matchAll(/<(\w+)\b[^>]*\bid="([^"]+)"[^>]*>/g)].map(m => { const el = new Element(m[1]); el.hidden = /\bhidden\b/.test(m[0]); return [m[2], el]; }));
elements.transcript.append(elements.welcomeState);
const messages = [], timers = new Map(); let timerId = 0;
const document = { getElementById: id => elements[id], activeElement: elements.problemInput, listeners: {}, addEventListener(type, fn) { this.listeners[type] = fn; }, createElement: tag => new Element(tag), createTextNode: text => ({ textContent: text }) };
const window = { webkit: { messageHandlers: { native: { postMessage: message => messages.push(message) } } }, setTimeout: fn => { timers.set(++timerId, fn); return timerId; }, clearTimeout: id => timers.delete(id) };
vm.runInNewContext(fs.readFileSync('Resources/app.js', 'utf8'), { document, window, console });
const event = (type, payload) => window.nativeEvent(type, payload);
const flush = () => { const pending = [...timers.values()]; timers.clear(); pending.forEach(fn => fn()); };
const send = text => { elements.problemInput.value = text; elements.problemInput.listeners.keydown({ metaKey: true, key: 'Enter', preventDefault() {} }); };
const last = action => messages.findLast(m => m.action === action);
const currentID = () => last('submit').requestId;
const status = () => elements.statusText.textContent;
const turns = () => elements.transcript.children.filter(e => e.className?.includes('turn '));
const idle = () => assert.equal(elements.submitButton.attributes['aria-label'], 'Send message');
const running = () => assert.equal(elements.submitButton.attributes['aria-label'], 'Stop response');
assert.equal(last('ready').action, 'ready');
assert.equal(elements.fastButton.attributes['aria-pressed'], 'true');
elements.thinkButton.click(); assert.equal(elements.thinkButton.attributes['aria-pressed'], 'true');
elements.fastButton.click(); assert.equal(elements.fastButton.attributes['aria-pressed'], 'true');
const localCommandsStart = messages.length;
send('/fast'); send('/think'); send('/language TypeScript');
assert.equal(messages.length, localCommandsStart, 'Mode/language commands never invoke capture or submit');
assert.equal(elements.thinkButton.attributes['aria-pressed'], 'true');
send('first question');
let id = currentID(); running();
assert.equal(elements.fastButton.disabled, true);
elements.fastButton.click(); assert.equal(elements.thinkButton.attributes['aria-pressed'], 'true', 'Busy mode cannot race the request snapshot');
assert.equal(last('submit').mode, 'think'); assert.equal(last('submit').language, 'TypeScript');
assert(id.length < 128 && id.length > 10);
event('started', { id: 'stale', status: 'Stale takeover' });
event('delta', { id: 'stale', text: 'stale code' });
event('requestCapture', { id: 'stale', dataURL: 'data:image/jpeg;base64,c3RhbGU=', source: 'automatic' });
event('status', { id: 'stale', message: 'stale status' }); flush();
assert.equal(turns()[0].children.length, 0, 'Stale capture cannot attach to a current turn');
assert(!status().includes('stale'));
assert(!elements.transcript.textContent.includes('stale')); running();
event('error', { id, message: 'Use HTTPS, except HTTP is allowed for localhost.' });
idle(); assert.equal(elements.fastButton.disabled, false); assert.match(elements.transcript.textContent, /HTTPS/); assert.equal(elements.problemInput.value, 'first question', 'Error preserves draft');
send('second question'); const second = currentID(); assert.notEqual(second, id);
event('requestCapture', { id: second, dataURL: 'data:image/jpeg;base64,YXV0bzE=', source: 'automatic', ocrOnly: false });
assert.equal(turns()[2].children[0].children[0].src, 'data:image/jpeg;base64,YXV0bzE=');
assert.equal(elements.capturePreview.hidden, true, 'Automatic capture is request context, not a pending override');
event('started', { id, status: 'old start' }); event('done', { id, text: 'old done' }); running();
event('error', { message: 'Capture permission unavailable' }); running(); assert.match(status(), /permission/);
event('delta', { id: second, text: '# Answer\n<script>alert(1)</script>\n```python\nprint("safe")\n```' }); flush();
assert(elements.transcript.textContent.includes('<script>alert(1)</script>'), 'HTML is rendered as text');
assert(!JSON.stringify(elements.transcript.children, (k, v) => k === 'listeners' ? undefined : v).includes('"tagName":"SCRIPT"'));
event('done', { id: second }); idle();
assert.equal(elements.problemInput.value, ''); assert.equal(turns().length, 4, 'Multi-turn transcript retained');
const copy = turns().at(-1).querySelectorAll('.code-block-header button')[0]; copy.click(); assert.equal(last('copy').text, 'print("safe")');
send('third question'); const third = currentID();
send('ordinary busy draft'); running(); assert.equal(currentID(), third, 'Busy text cannot create a second request');
send('/help'); running(); assert.match(status(), /Stop the current response/);
send('/capture'); running(); assert.equal(last('capture'), undefined);
elements.submitButton.click(); assert.equal(last('cancel').id, third);
event('canceled', { id: third, text: 'Partial answer' }); idle(); assert.match(elements.transcript.textContent, /Partial answer/);
send('/new'); idle(); assert.equal(last('newSession').action, 'newSession'); assert.equal(turns().length, 0);
event('delta', { id: third, text: 'late after reset' }); event('started', { id: third }); idle(); assert(!elements.transcript.textContent.includes('late after reset'));
send('/capture'); assert.equal(last('capture').action, 'capture');
event('error', { message: 'Allow Clarity in Screen Recording settings.' }); assert.match(status(), /Screen Recording/); idle();
event('capture', { dataURL: 'data:image/svg+xml;base64,YQ==' }); assert.match(status(), /could not be displayed/);
event('settings', { provider: 'ollama' });
event('capture', { dataURL: 'data:image/jpeg;base64,YQ==' });
assert.match(status(), /next message only/, 'Pending attachment makes no stale provider claim'); assert.equal(elements.capturePreview.hidden, false);
send('/clear'); assert.equal(elements.capturePreview.hidden, true); assert.equal(elements.captureImage.src, undefined);
event('capture', { dataURL: 'data:image/jpeg;base64,YQ==' });
send('screenshot question'); id = currentID(); running(); assert.equal(elements.removeCaptureButton.disabled, true);
assert.equal(turns()[0].children.length, 0, 'Submitted caption waits for authoritative native metadata');
elements.removeCaptureButton.click(); assert.equal(last('removeCapture'), undefined, 'Busy attachment cannot disappear');
event('error', { id, message: 'Image model unavailable; choose a vision model using external setup.' }); idle(); assert.equal(elements.capturePreview.hidden, false, 'Failed request retains attachment');
elements.removeCaptureButton.click(); assert.equal(last('removeCapture').action, 'removeCapture');
event('captureRemoved'); assert.equal(elements.capturePreview.hidden, true); assert.equal(elements.captureImage.src, undefined);
// Hot provider changes in either direction: only ID-correlated native metadata controls the caption.
for (const [prior, actual] of [['ollama', 'openai'], ['openai', 'ollama']]) {
  event('settings', { provider: prior });
  event('capture', { dataURL: 'data:image/jpeg;base64,aG90' });
  send('hot provider manual attachment'); id = currentID();
  assert.equal(turns().at(-2).children.length, 0);
  event('settings', { provider: actual });
  event('requestCapture', { id: 'stale', dataURL: 'data:image/jpeg;base64,aG90', source: 'manual', ocrOnly: actual === 'ollama' });
  assert.equal(turns().at(-2).children.length, 0, 'Stale disclosure cannot annotate a new submission');
  event('requestCapture', { id, dataURL: 'data:image/jpeg;base64,aG90', source: 'manual', ocrOnly: actual === 'ollama' });
  assert.equal(turns().at(-2).children.length, 1);
  assert.equal(turns().at(-2).textContent.includes('extracted text only'), actual === 'ollama');
  event('started', { id }); event('captureRemoved'); event('done', { id, text: 'Synthetic answer' });
}
// A manual override is consumed only once native has accepted it; transcript keeps its image.
event('capture', { dataURL: 'data:image/jpeg;base64,bWFudWFs' });
send('use manual once'); id = currentID();
event('requestCapture', { id, dataURL: 'data:image/jpeg;base64,bWFudWFs', source: 'manual', ocrOnly: true });
event('started', { id }); event('captureRemoved');
assert.equal(elements.capturePreview.hidden, true);
assert.equal(turns().at(-2).children.length, 1, 'Manual requestCapture replaces its existing figure rather than duplicating');
assert.match(turns().at(-2).textContent, /extracted text only/);
event('done', { id, text: 'Solved.' });
send('fresh next screen'); id = currentID();
assert.equal(turns().at(-2).children.length, 0, 'Consumed screenshot is never implicitly reused');
event('requestCapture', { id, dataURL: 'data:image/jpeg;base64,YXV0bzI=', source: 'automatic', ocrOnly: false });
assert.equal(turns().at(-2).children[0].children[0].src, 'data:image/jpeg;base64,YXV0bzI=');
event('canceled', { id }); idle();
const commandCount = messages.length; send('/help'); send('/language Python'); send('/new');
assert.equal(messages.length, commandCount + 1, 'Only /new sends a native context-reset action');
assert.equal(messages.at(-1).action, 'newSession');
send('/not-a-command'); assert.match(status(), /Unknown command/); assert.equal(elements.problemInput.value, '/not-a-command');
const before = messages.length; document.listeners.keydown({ key: 'Escape', preventDefault() {} }); assert.equal(messages[before].action, 'collapse');
send('cancel with escape'); id = currentID(); document.listeners.keydown({ key: 'Escape', preventDefault() {} }); assert.equal(last('cancel').id, id);
event('canceled', { id }); event('focus'); assert.equal(document.activeElement, elements.problemInput);
elements.fastButton.click(); send('fast capture permission test'); id = currentID();
assert.equal(last('submit').mode, 'fast', 'Fast click selects actual request mode');
event('error', { id, message: 'Screen recording permission is required to capture this screen.' }); idle();
assert.match(status(), /permission/); assert.equal(elements.fastButton.disabled, false);
elements.thinkButton.click(); send('think retry'); id = currentID();
assert.equal(last('submit').mode, 'think', 'Think click selects actual request mode');
event('canceled', { id }); idle();
// Both reset aliases clear every request phase without submission/capture or stale callbacks.
const handler = window.webkit.messageHandlers.native;
const assertFresh = () => {
  idle(); assert.equal(turns().length, 0); assert.equal(elements.transcript.children.length, 1);
  assert.equal(elements.welcomeState.hidden, false); assert.equal(elements.problemInput.value, '');
  assert.equal(elements.capturePreview.hidden, true); assert.equal(elements.captureImage.src, undefined);
  assert.equal(elements.statusLine.hidden, true); assert.equal(document.activeElement, elements.problemInput);
  assert.equal(elements.transcript.scrollTop, 0); assert.equal(elements.fastButton.disabled, false);
};
for (const alias of ['/clear', '/new']) {
  for (const phase of ['idle', 'preparing', 'streaming']) {
    event('capture', { dataURL: 'data:image/jpeg;base64,YQ==' });
    let stale;
    if (phase !== 'idle') {
      send('before reset'); stale = currentID();
      if (phase === 'streaming') { event('started', { id: stale }); event('delta', { id: stale, text: 'queued partial' }); }
    }
    const count = messages.length;
    handler.postMessage = message => {
      messages.push(message);
      if (message.action === 'newSession') {
        event('canceled', { id: stale, text: 'synchronous cancellation' });
        event('captureRemoved'); event('status', { message: 'Native reset complete' });
      }
    };
    if (phase === 'streaming') { elements.problemInput.value = `  ${alias}  `; elements.submitButton.click(); }
    else send(`  ${alias}  `);
    handler.postMessage = message => messages.push(message);
    assert.equal(messages.length, count + 1); assert.equal(messages.at(-1).action, 'newSession');
    assertFresh();
    for (const type of ['started', 'delta', 'done', 'error', 'canceled', 'requestCapture', 'status', 'context'])
      event(type, { id: stale || 'old-id', text: 'late content', message: 'late error', status: 'late start', dataURL: 'data:image/jpeg;base64,YQ==' });
    flush(); assertFresh();
    send('after reset'); const fresh = currentID(); assert.notEqual(fresh, stale);
    assert.equal(last('submit').mode, 'think'); assert.equal(last('submit').language, 'Python');
    event('done', { id: fresh, text: 'Clean answer' });
    assert.equal(turns().length, 2); assert.equal(turns()[1].textContent, 'Clean answer');
  }
}
// Failed reset dispatch keeps draft, attachment, transcript, correlation and queued rendering.
for (const failure of ['missing', 'throwing']) {
  event('capture', { dataURL: 'data:image/jpeg;base64,YQ==' });
  send('work to preserve'); const prior = currentID(); event('delta', { id: prior, text: 'preserved partial' });
  const oldTurns = [...turns()], count = messages.length;
  if (failure === 'missing') delete window.webkit.messageHandlers.native;
  else handler.postMessage = () => { throw new Error('bridge unavailable'); };
  send('/clear'); running(); assert.equal(messages.length, count);
  assert.deepEqual(turns(), oldTurns); assert.equal(elements.problemInput.value, '/clear');
  assert.equal(elements.capturePreview.hidden, false); assert.equal(elements.captureImage.src, 'data:image/jpeg;base64,YQ==');
  assert.match(status(), failure === 'missing' ? /Open Clarity/ : /could not receive/);
  flush(); assert.match(turns().at(-1).textContent, /preserved partial/);
  window.webkit.messageHandlers.native = handler; handler.postMessage = message => messages.push(message);
  event('delta', { id: prior, text: ' continued' }); event('done', { id: prior }); idle();
  assert.match(turns().at(-1).textContent, /preserved partial continued/);
  send('/clear'); assertFresh();
}
event('settings', { provider: 'chatgpt' }); assertFresh();
event('status', { message: '' }); assertFresh();
send('finish quietly'); id = currentID(); event('done', { id, text: 'Done' });
assert.equal(status(), ''); assert.equal(elements.statusLine.hidden, true);
event('error', { message: 'Useful error' }); event('settings', { provider: 'chatgpt' });
assert.equal(status(), 'Useful error'); assert.equal(elements.statusLine.hidden, false);
assert(!fs.readFileSync('Resources/app.js', 'utf8').includes('Using ChatGPT plan'));
assert(html.includes('/clear (/new alias)'));
// Context commands cross native without becoming screenshot/model submissions.
send('/clear'); const contextStart = messages.length;
for (const command of ['/context', '/context design', '/context auto', '/context add proplane Explicit background note', '/context invalid']) {
  send(command); assert.equal(messages.at(-1).action, 'context'); assert.equal(messages.at(-1).text, command);
}
assert.equal(messages.length, contextStart + 5); assert.equal(turns().length, 0);
// Native acknowledgments alone clear successful command drafts; rejection keeps editable input.
send('/context add proplane keep rejected note'); const rejectedCommand = last('context');
assert.equal(elements.problemInput.value, '/context add proplane keep rejected note');
event('contextCommandResult', { id: rejectedCommand.id, ok: false, message: 'Secret-like text rejected.' });
assert.equal(elements.problemInput.value, '/context add proplane keep rejected note'); assert.match(status(), /rejected/);
send('/context design'); const acceptedCommand = last('context');
event('contextCommandResult', { id: rejectedCommand.id, ok: true, message: 'stale ack' });
assert.equal(elements.problemInput.value, '/context design');
event('contextCommandResult', { id: acceptedCommand.id, ok: true, message: 'Context: design.' }); assert.equal(elements.problemInput.value, '');
send('/context coding'); const clearedCommand = last('context'); send('/clear');
event('contextCommandResult', { id: clearedCommand.id, ok: false, message: 'late failure' }); assertFresh();
event('status', { message: 'Context: auto. Background available.' }); assert.match(status(), /Background available/);
send('/help'); assert.match(elements.transcript.textContent, /saved notes stay/i); assert.match(elements.transcript.textContent, /selected provider|your provider/);
// Correlation is installed before native can synchronously acknowledge a command.
handler.postMessage = message => { messages.push(message); if (message.action === 'context') event('contextCommandResult', { id: message.id, ok: true, message: 'Context accepted.' }); };
send('/context coding'); assert.equal(elements.problemInput.value, ''); assert.equal(status(), 'Context accepted.');
handler.postMessage = message => messages.push(message);
// Missing/throwing bridges preserve context command drafts.
for (const failure of ['missing', 'throwing']) {
  const count = messages.length;
  if (failure === 'missing') delete window.webkit.messageHandlers.native;
  else handler.postMessage = () => { throw new Error('bridge unavailable'); };
  send('/context coding'); assert.equal(messages.length, count); assert.equal(elements.problemInput.value, '/context coding');
  assert.match(status(), failure === 'missing' ? /Open Clarity/ : /could not receive/);
  window.webkit.messageHandlers.native = handler; handler.postMessage = message => messages.push(message);
}
send('/clear'); event('capture', { dataURL: 'data:image/jpeg;base64,YQ==' }); send(''); id = currentID();
assert.equal(last('submit').text, 'Help with the task in this screenshot.');
assert.match(turns()[0].textContent, /Help with the task/);
const busyContextCount = messages.length; send('/context proplane'); assert.equal(messages.length, busyContextCount); assert.match(status(), /Stop the current response/);
event('context', { id: 'stale', task: 'design', status: 'stale provenance', sourceNames: ['wrong.md'] });
event('context', { id, task: 'proplane', status: 'Grounded in saved background', sourceNames: ['overview.md', '<script>source</script>'] });
event('delta', { id, text: 'Answer body' }); flush();
assert.match(turns().at(-1).textContent, /Sources: overview.md, <script>source<\/script>/);
assert(!turns().at(-1).textContent.includes('wrong.md'));
event('done', { id }); assert.match(turns().at(-1).textContent, /Grounded in saved background/);
send('/clear'); event('context', { id, task: 'proplane', sourceNames: ['late.md'] }); assertFresh();
send('fresh context'); id = currentID(); event('done', { id, text: 'No prior sources' }); assert.equal(turns().at(-1).textContent, 'No prior sources');
send('/clear');
// Optional real ProviderClient JSONL traces, e.g. invalid endpoint/mode or same-model Ollama Think.
// Only remap native correlation IDs to the ID generated by this submission.
for (const fixture of process.argv.slice(2)) {
  const records = fs.readFileSync(fixture, 'utf8').trim().split('\n').filter(Boolean).map(line => { const record = JSON.parse(line); return record.payload ? { type: record.type, ...record.payload } : record; });
  assert(records.length && records.at(-1).type === 'error', 'Fixture must terminate in a real native error');
  send('replay native validation'); id = currentID();
  for (const record of records) { assert.equal(typeof record.id, 'string'); const { type, ...payload } = record; event(type, { ...payload, id }); }
  idle(); assert.equal(elements.problemInput.value, 'replay native validation');
  assert.match(elements.transcript.textContent, new RegExp(records.at(-1).message.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')));
  send('retry after native error'); id = currentID(); running(); event('canceled', { id }); idle();
}
// Three workspace buttons are distinct from Fast/Think and commit on native acknowledgment.
send('/clear'); event('workspace', { mode:'coding' }); elements.problemInput.value = 'An unsent behavioral question';
elements.behavioralButton.click(); const switchCommand = last('context');
assert.equal(switchCommand.text, '/context interview'); assert.equal(elements.codingButton.attributes['aria-pressed'], 'true');
assert.equal(elements.behavioralButton.disabled, true);
event('contextCommandResult', { id:switchCommand.id, ok:true, mode:'interview', message:'Behavioral ready' });
assert.equal(elements.problemInput.value, 'An unsent behavioral question'); assert.equal(elements.behavioralButton.attributes['aria-pressed'], 'true');
assert.match(elements.captureHint.textContent, /Text only/);
send('Tell me about ownership'); id=currentID(); assert.match(turns().at(-1).textContent, /interview context/);
assert.equal(elements.designButton.disabled,true); elements.designButton.click(); assert.equal(last('context').id,switchCommand.id);
event('done',{id,text:'I owned the workflow.'}); send('/clear');
assert.equal(elements.behavioralButton.attributes['aria-pressed'],'true','Clear retains acknowledged workspace');
elements.problemInput.value='keep this draft';elements.designButton.click();const designSwitch=last('context');
event('contextCommandResult',{id:designSwitch.id,ok:false,message:'Native rejected switch'});
assert.equal(elements.problemInput.value,'keep this draft');assert.equal(elements.behavioralButton.attributes['aria-pressed'],'true');
elements.designButton.click();event('contextCommandResult',{id:last('context').id,ok:true,mode:'design'});
assert.equal(elements.designButton.attributes['aria-pressed'],'true');assert.equal(elements.problemInput.value,'keep this draft');
// One explicit play/pause control; recent context is attached natively at Send.
assert(!/id="(?:audioSource|audioStart|audioStop|audioDetails|audioTranscript|audioUse|audioClear)"/.test(html));
assert(!messages.some(m=>m.action==='audioStart'),'No automatic recording');
elements.audioToggle.click();assert.equal(last('audioStart').source,'both');
event('audioStatus',{state:'requesting',source:'both',recentCharacters:0});assert.equal(elements.audioToggle.attributes['aria-label'],'Pause transcription');assert.equal(elements.audioToggle.disabled,false);
elements.audioToggle.click();assert(last('audioStop'),'Permission requests can be paused');
event('audioStatus',{state:'recording',source:'both',recentCharacters:38});assert.match(elements.audioStatus.textContent,/Mic \+ Mac.*30s/);
event('audioTranscript',{text:'PRIVATE LIVE WORDS'});assert(!elements.transcript.textContent.includes('PRIVATE LIVE WORDS'),'Live words are not shown or copied into the composer');
send('');id=currentID();assert.equal(last('submit').text,'','Audio-only submission delegates authoritative snapshot to native');
event('requestAudioContext',{id:'stale',characters:38});assert(!turns().at(-2).textContent.includes('audio included'));
event('requestAudioContext',{id,characters:38});assert.match(turns().at(-2).textContent,/Up to 30s audio included/);
assert.equal(elements.audioToggle.disabled,false,'Pause remains available during model response');elements.audioToggle.click();assert(last('audioStop'));
event('done',{id,text:'A synthetic audio answer'});
event('audioStatus',{state:'stopping',source:'both',recentCharacters:38});assert.equal(elements.audioToggle.disabled,true);
event('audioStatus',{state:'idle',source:'microphone',recentCharacters:0});assert.match(elements.audioStatus.textContent,/Mic only.*paused/);assert.equal(elements.audioToggle.attributes['aria-label'],'Start transcription');
let beforeEmpty=messages.filter(m=>m.action==='submit').length;send('');assert.equal(messages.filter(m=>m.action==='submit').length,beforeEmpty,'Empty paused composer without recent context is not sent');
event('audioStatus',{state:'recording',source:'system',recentCharacters:0});assert.match(elements.audioStatus.textContent,/Mac only/);send('');id=currentID();event('error',{id,message:'No recent speech is available.'});assert.match(status(),/No recent speech/);
event('audioStatus',{state:'error',message:'Enable the requested audio permission.',recentCharacters:0});assert.match(elements.audioStatus.textContent,/Audio unavailable/);assert.match(status(),/Enable the requested/);assert.equal(elements.audioToggle.disabled,false);
event('audioStatus',{state:'idle',source:'both',recentCharacters:0});send('/clear');
event('settings',{provider:'chatgpt',chatgptState:'disconnected'});
assert.match(elements.providerLabel.textContent,/not connected/);assert.equal(elements.connectionButton.textContent,'Connect ChatGPT');
elements.connectionButton.click();assert(last('connectionMenu'),'Connection recovery is reachable');
event('settings',{provider:'chatgpt',chatgptState:'needs-models'});assert.match(elements.providerLabel.textContent,/refresh models/);
event('settings',{provider:'chatgpt',chatgptState:'ready'});assert.equal(elements.providerLabel.textContent,'ChatGPT connected');
send('A synthetic busy request');id=currentID();const beforeConnection=messages.filter(m=>m.action==='connectionMenu').length;elements.connectionButton.click();assert.equal(messages.filter(m=>m.action==='connectionMenu').length,beforeConnection);event('done',{id,text:'Fixture'});send('/clear');
flush();
console.log('renderer: multi-turn, commands, safe code/copy, early errors, stale starts, retry, cancel, reset, attachment consumption, auto-capture context, mode toggles and focus passed');
