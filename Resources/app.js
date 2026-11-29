(() => {
  'use strict';
  const $ = (id) => document.getElementById(id);
  const ui = { transcript: $('transcript'), welcome: $('welcomeState'), input: $('problemInput'), submit: $('submitButton'), sendIcon: $('sendIcon'), stopIcon: $('stopIcon'), status: $('statusLine'), statusText: $('statusText'), preview: $('capturePreview'), image: $('captureImage'), remove: $('removeCaptureButton'), fast: $('fastButton'), think: $('thinkButton'), captureHint: $('captureHint') };
  let mode = 'fast', language = 'Python', activeRequest = null, activeAnswer = null, activeUser = null, activeAttachment = null;
  let markdown = '', screenshotDataURL = '', renderTimer = null, submittedDraft = '', requestCounter = 0, contextFeedback = '';
  let pendingContextCommand = null, workspace = 'coding', importing = false;
  const workspaceButtons = { coding: $('codingButton'), interview: $('behavioralButton'), design: $('designButton') };
  const importButton = $('importInterviewButton'), providerLabel = $('providerLabel'), connectionButton = $('connectionButton');
  let audioState = 'idle', recentAudioCharacters = 0;
  const audioUI = { toggle:$('audioToggle'), status:$('audioStatus'), play:$('audioPlayIcon'), pause:$('audioPauseIcon') };
  function updateAudio() {
    if (!audioUI.toggle) return;
    const active = ['requesting','recording'].includes(audioState);
    audioUI.toggle.disabled = audioState === 'stopping';
    audioUI.toggle.setAttribute('aria-pressed', String(active));
    audioUI.toggle.setAttribute('aria-label', active ? 'Pause transcription' : 'Start transcription');
    audioUI.toggle.title = active ? 'Pause transcription' : 'Start Mic + Mac audio transcription';
    if (audioUI.play) audioUI.play.hidden = active;
    if (audioUI.pause) audioUI.pause.hidden = !active;
  }
  const busy = () => activeRequest !== null;
  const bridge = (action, payload = {}) => {
    const handler = window.webkit?.messageHandlers?.native;
    if (!handler) { setStatus('Open Clarity to send messages.', true); return false; }
    try { handler.postMessage({ action, ...payload }); return true; }
    catch { setStatus('The app could not receive this action. Try again.', true); return false; }
  };
  function setStatus(message, error = false) {
    ui.statusText.textContent = message;
    ui.status.hidden = !message;
    ui.status.classList.toggle('error', error);
  }
  function updateControls() {
    updateAudio();
    ui.sendIcon.hidden = busy(); ui.stopIcon.hidden = !busy();
    ui.submit.setAttribute('aria-label', busy() ? 'Stop response' : 'Send message');
    ui.submit.title = busy() ? 'Stop response · Escape' : 'Send · ⌘Enter';
    ui.remove.disabled = busy();
    ui.fast.disabled = busy() || importing; ui.think.disabled = busy() || importing;
    for (const [name, button] of Object.entries(workspaceButtons)) { if (!button) continue; button.disabled = busy() || importing || Boolean(pendingContextCommand); button.setAttribute('aria-pressed', String(name === workspace)); }
    if (importButton) importButton.disabled = busy() || importing || Boolean(pendingContextCommand);
    if (connectionButton) connectionButton.disabled = busy() || importing || Boolean(pendingContextCommand);
    ui.fast.setAttribute('aria-pressed', String(mode === 'fast'));
    ui.think.setAttribute('aria-pressed', String(mode === 'think'));
    ui.captureHint.textContent = screenshotDataURL ? 'Attached region overrides the next capture.' : workspace === 'interview' ? 'Text only · /capture attaches a region.' : 'Captures this screen when you send.';
  }
  function clearTranscript(keepDraft = true) {
    clearRenderTimer(); activeAnswer = null; activeUser = null; activeAttachment = null;
    markdown = ''; contextFeedback = ''; screenshotDataURL = ''; submittedDraft = '';
    ui.image.removeAttribute('src'); ui.preview.hidden = true;
    ui.transcript.replaceChildren(ui.welcome); ui.welcome.hidden = false;
    if (!keepDraft) ui.input.value = '';
  }
  function selectWorkspace(next) {
    if (busy() || importing || pendingContextCommand || next === workspace) return;
    const id = `workspace-${Date.now().toString(36)}-${++requestCounter}`;
    pendingContextCommand = { id, draft: ui.input.value, clearDraft: false, switchWorkspace: true };
    updateControls();
    if (!bridge('context', { text: `/context ${next}`, id })) { pendingContextCommand = null; updateControls(); }
  }
  function setMode(next) {
    if (busy() || importing) return;
    mode = next; updateControls();
  }
  function attachRequestImage(dataURL, source, ocrOnly) {
    if (!activeUser || typeof dataURL !== 'string' || !/^data:image\/(png|jpeg|webp);base64,/.test(dataURL)) return;
    if (!activeAttachment) { activeAttachment = document.createElement('figure'); activeAttachment.className = 'request-capture'; activeUser.append(activeAttachment); }
    const img = document.createElement('img'); img.src = dataURL; img.alt = source === 'manual' ? 'Submitted problem region' : 'Screen captured for this message'; img.className = 'submitted-image';
    const caption = document.createElement('figcaption'); caption.textContent = `${source === 'manual' ? 'Attached region' : 'Screen captured for this message'}${ocrOnly ? ' · extracted text only; diagrams may be missed' : ''}`;
    activeAttachment.replaceChildren(img, caption);
  }
  function appendTurn(role, text) {
    ui.welcome.hidden = true;
    const article = document.createElement('article');
    article.className = `turn ${role}`;
    article.setAttribute('aria-label', role === 'user' ? 'You' : 'Assistant');
    if (text) article.textContent = text;
    ui.transcript.append(article);
    return article;
  }
  function scrollToLatest() { ui.transcript.scrollTop = ui.transcript.scrollHeight; }
  function note(text) {
    ui.welcome.hidden = true;
    const p = document.createElement('p'); p.className = 'chat-note'; p.textContent = text;
    ui.transcript.append(p); scrollToLatest();
  }
  function appendInline(parent, text) {
    const pattern = /(`[^`]+`|\*\*[^*]+\*\*|\*[^*]+\*|_[^_]+_)/g;
    let offset = 0;
    let match;
    while ((match = pattern.exec(text))) {
      if (match.index > offset) parent.append(document.createTextNode(text.slice(offset, match.index)));
      const token = match[0];
      let element;
      if (token.startsWith('`')) element = document.createElement('code');
      else if (token.startsWith('**')) element = document.createElement('strong');
      else element = document.createElement('em');
      element.textContent = token.startsWith('**') ? token.slice(2, -2) : token.slice(1, -1);
      parent.append(element);
      offset = match.index + token.length;
    }
    if (offset < text.length) parent.append(document.createTextNode(text.slice(offset)));
  }

  function makeCodeBlock(language, code) {
    const wrapper = document.createElement('pre');
    const header = document.createElement('div');
    header.className = 'code-block-header';
    const label = document.createElement('span');
    label.textContent = (language || 'CODE').toUpperCase().slice(0, 20);
    const copy = document.createElement('button');
    copy.type = 'button';
    copy.textContent = 'Copy code';
    copy.setAttribute('aria-label', `Copy ${language || 'code'} block`);
    copy.addEventListener('click', () => copyText(code, copy));
    header.append(label, copy);
    const codeElement = document.createElement('code');
    codeElement.textContent = code;
    wrapper.append(header, codeElement);
    return wrapper;
  }

  function renderMarkdown(source, streaming = false) {
    const answer = activeAnswer;
    if (!answer) return;
    const focusedCopy = answer.contains(document.activeElement) && document.activeElement.matches('.code-block-header button')
      ? [...answer.querySelectorAll('.code-block-header button')].indexOf(document.activeElement) : -1;
    answer.replaceChildren();
    const lines = source.replace(/\r\n?/g, '\n').split('\n');
    let i = 0;
    while (i < lines.length) {
      const line = lines[i];
      const fence = line.match(/^\s*```\s*([^\s`]*)\s*$/);
      if (fence) {
        const language = fence[1] || 'code';
        const codeLines = [];
        i++;
        while (i < lines.length && !/^\s*```\s*$/.test(lines[i])) codeLines.push(lines[i++]);
        const closed = i < lines.length;
        if (closed) i++;
        answer.append(makeCodeBlock(language, codeLines.join('\n') + (streaming && !closed ? '' : '')));
        continue;
      }
      if (!line.trim()) { i++; continue; }
      const heading = line.match(/^\s*(#{1,3})\s+(.+)$/);
      if (heading) {
        const el = document.createElement(`h${heading[1].length}`);
        appendInline(el, heading[2]); answer.append(el); i++; continue;
      }
      if (/^\s*(---+|___+|\*\*\*+)\s*$/.test(line)) { answer.append(document.createElement('hr')); i++; continue; }
      if (/^\s*>/.test(line)) {
        const quote = document.createElement('blockquote');
        while (i < lines.length && /^\s*>/.test(lines[i])) {
          const p = document.createElement('p'); appendInline(p, lines[i++].replace(/^\s*>\s?/, '')); quote.append(p);
        }
        answer.append(quote); continue;
      }
      const listMatch = line.match(/^\s*(?:([-+*])|(\d+)[.)])\s+(.+)$/);
      if (listMatch) {
        const ordered = Boolean(listMatch[2]);
        const list = document.createElement(ordered ? 'ol' : 'ul');
        while (i < lines.length) {
          const item = lines[i].match(/^\s*(?:([-+*])|(\d+)[.)])\s+(.+)$/);
          if (!item || Boolean(item[2]) !== ordered) break;
          const li = document.createElement('li'); appendInline(li, item[3]); list.append(li); i++;
        }
        answer.append(list); continue;
      }
      const paragraphLines = [line]; i++;
      while (i < lines.length && lines[i].trim() && !/^\s*(?:#{1,3}\s|```|>|([-+*]|\d+[.)])\s)/.test(lines[i])) paragraphLines.push(lines[i++]);
      const p = document.createElement('p'); appendInline(p, paragraphLines.join(' ')); answer.append(p);
    }
    if (focusedCopy >= 0) answer.querySelectorAll('.code-block-header button')[focusedCopy]?.focus();
    if (contextFeedback) {
      const provenance = document.createElement('p'); provenance.className = 'chat-note'; provenance.textContent = contextFeedback; answer.append(provenance);
    }
    if (streaming) {
      const cursor = document.createElement('span'); cursor.className = 'stream-cursor'; cursor.setAttribute('aria-hidden', 'true'); answer.append(cursor);
    }
  }

  function copyText(text, button) {
    if (!text || !bridge('copy', { text })) return;
    const original = button.textContent; button.textContent = 'Copied';
    window.setTimeout(() => { if (button.isConnected) button.textContent = original; }, 1400);
  }
  function clearRenderTimer() { if (renderTimer) window.clearTimeout(renderTimer); renderTimer = null; }
  function finishRequest(message, error = false) {
    clearRenderTimer();
    renderMarkdown(markdown);
    activeAnswer?.setAttribute('aria-busy', 'false');
    if (!markdown && activeAnswer) activeAnswer.textContent = message;
    else if (error || message === 'Response stopped.') {
      const p = document.createElement('p'); p.className = error ? 'turn-error' : 'chat-note'; p.textContent = message; activeAnswer?.append(p);
    }
    if (error && activeAnswer) activeAnswer.classList.add('failed');
    activeRequest = null; activeAnswer = null; activeUser = null; activeAttachment = null; updateControls();
    setStatus(error ? message : '');
  }
  function matchesRequest(payload) { return busy() && payload.id === activeRequest; }
  const resetsChat = text => text === '/clear' || text === '/new';
  let resetting = false;
  function resetChat() {
    // Suspend correlation/rendering before native cancellation can call back synchronously.
    // Keep visible state intact until dispatch succeeds, so bridge failures lose no work.
    const previousRequest = activeRequest, pendingRender = renderTimer !== null;
    activeRequest = null; clearRenderTimer(); resetting = true;
    const sent = bridge('newSession');
    resetting = false;
    if (!sent) {
      activeRequest = previousRequest;
      if (pendingRender) renderTimer = window.setTimeout(() => {
        renderTimer = null;
        if (busy()) renderMarkdown(markdown, true);
      }, 50);
      return;
    }
    activeAnswer = null; activeUser = null; activeAttachment = null;
    pendingContextCommand = null; markdown = ''; contextFeedback = ''; submittedDraft = ''; screenshotDataURL = '';
    ui.input.value = ''; ui.image.removeAttribute('src'); ui.preview.hidden = true;
    ui.transcript.replaceChildren(ui.welcome); ui.welcome.hidden = false;
    ui.transcript.scrollTop = 0; setStatus(''); updateControls(); ui.input.focus();
  }
  function command(text) {
    if (!text.startsWith('/')) return false;
    if (resetsChat(text)) { resetChat(); return true; }
    if (busy()) { setStatus('Stop the current response before using a command.'); return true; }
    if (text === '/fast' || text === '/think') { setMode(text.slice(1)); note(`${mode === 'fast' ? 'Fast' : 'Think'} mode.`); }
    else if (/^\/language\s+\S/.test(text)) {
      const next = text.replace(/^\/language\s+/, '').trim();
      if (next.length > 100 || /[\r\n]/.test(next)) { setStatus('Use /language followed by a language under 100 characters.', true); return true; }
      language = next; note(`Language: ${language}.`);
    } else if (text === '/capture') {
      if (screenshotDataURL) { setStatus('Remove the attached screenshot before capturing another.'); return true; }
      if (!bridge('capture')) return true;
      setStatus('Choose a screen region.'); ui.input.value = ''; return true;
    } else if (/^\/context(?:\s|$)/.test(text)) {
      const previous = pendingContextCommand;
      const id = `context-${Date.now().toString(36)}-${++requestCounter}`;
      pendingContextCommand = { id, draft: ui.input.value, clearDraft: true, switchWorkspace: /^\/context\s+(?:auto|proplane|coding|design|interview)$/.test(text) };
      updateControls();
      if (!bridge('context', { text, id })) { pendingContextCommand = previous; updateControls(); }
      return true;
    } else if (text === '/help') { note('Commands: /fast · /think · /language Python · /context auto|proplane|coding|design|interview · /context (status) · /context add proplane|design TEXT · /clear (/new alias) · /capture. Clear resets conversation and retains your workspace; saved notes stay. Relevant saved excerpts accompany applicable questions to your provider. Command Enter sends; Escape stops or collapses.'); }
    else { setStatus('Unknown command. Use /fast, /think, /language Python, /clear (/new alias), /capture, /context, or /help.', true); return true; }
    ui.input.value = ''; setStatus(''); return true;
  }
  function submit() {
    const draft = ui.input.value, text = draft.trim();
    if (command(text)) return;
    if (busy() || importing || pendingContextCommand) return;
    if (!text && !screenshotDataURL && recentAudioCharacters <= 0 && audioState !== 'recording') { ui.input.focus(); return; }
    if (text.length > 60000) { setStatus('Keep your message under 60,000 characters.', true); return; }
    pendingContextCommand = null; submittedDraft = draft; markdown = ''; contextFeedback = '';
    // Correlate before crossing native: validation may fail synchronously, before started.
    activeRequest = `chat-${Date.now().toString(36)}-${++requestCounter}-${Math.random().toString(36).slice(2, 10)}`;
    activeUser = appendTurn('user', text || (screenshotDataURL ? 'Help with the task in this screenshot.' : 'Answer the latest question from recent audio.')); activeAttachment = null;
    activeAnswer = appendTurn('assistant'); activeAnswer.textContent = screenshotDataURL ? 'Preparing attached region…' : workspace === 'interview' ? 'Preparing interview context…' : 'Capturing this screen…'; activeAnswer.setAttribute('aria-busy', 'true');
    updateControls(); setStatus(''); scrollToLatest();
    if (!bridge('submit', { text: text || (screenshotDataURL ? 'Help with the task in this screenshot.' : ''), language, mode, requestId: activeRequest })) finishRequest('The app is unavailable. Open Clarity and try again.', true);
  }
  function stop() { if (busy()) bridge('cancel', { id: activeRequest }); }
  function handleEvent(type, payload = {}) {
    if (resetting) return;
    switch (type) {
      case 'contextCommandResult': {
        if (!pendingContextCommand || payload.id !== pendingContextCommand.id) return;
        const pending = pendingContextCommand; pendingContextCommand = null;
        if (payload.ok === true) {
          if (pending.switchWorkspace && typeof payload.mode === 'string') { if (workspace !== payload.mode) clearTranscript(true); workspace = payload.mode; }
          if (pending.clearDraft !== false && ui.input.value === pending.draft) ui.input.value = '';
        }
        updateControls();
        setStatus(payload.message || (payload.ok === true ? 'Context updated.' : 'Context command failed.'), payload.ok !== true);
        break;
      }
      case 'audioStatus': {
        audioState = typeof payload.state === 'string' ? payload.state : 'idle';
        recentAudioCharacters = Math.max(0, Number(payload.recentCharacters) || 0);
        const source = payload.source === 'microphone' ? 'Mic only' : payload.source === 'system' ? 'Mac only' : 'Mic + Mac';
        const label = audioState === 'recording' ? `${source} · last 30s` : audioState === 'requesting' ? 'Starting audio…' : audioState === 'stopping' ? 'Pausing…' : audioState === 'error' ? 'Audio unavailable · retry' : `${source} · paused`;
        if (audioUI.status) { audioUI.status.textContent = label; audioUI.status.title = payload.message || label; audioUI.status.classList.toggle('error', audioState === 'error'); }
        if (audioState === 'error') setStatus(payload.message || 'Audio transcription is unavailable. Try starting again.', true);
        updateAudio(); break;
      }
      case 'requestAudioContext':
        if (matchesRequest(payload) && activeUser && Number(payload.characters) > 0) {
          const note = document.createElement('p'); note.className = 'audio-context-note'; note.textContent = 'Up to 30s audio included'; activeUser.append(note);
        }
        break;
      case 'workspace':
        if (typeof payload.mode === 'string') workspace = payload.mode;
        updateControls(); break;
      case 'settings':
        if (providerLabel) providerLabel.textContent = payload.provider === 'chatgpt' ? ({ ready:'ChatGPT connected', connecting:'Connecting to ChatGPT…', 'needs-models':'ChatGPT · refresh models', disconnected:'ChatGPT · not connected' }[payload.chatgptState] || 'ChatGPT · check connection') : `Provider: ${payload.provider || 'configured'}`;
        if (connectionButton) connectionButton.textContent = payload.chatgptState === 'disconnected' ? 'Connect ChatGPT' : 'ChatGPT connection';
        break;
      case 'importState': importing = payload.busy === true; updateControls(); break;
      case 'interviewImported': clearTranscript(true); setStatus(payload.message || 'Interview prep imported.'); break;
      case 'requestCapture':
        if (!matchesRequest(payload)) return;
        attachRequestImage(payload.dataURL, payload.source, payload.ocrOnly === true);
        break;
      case 'started':
        if (!matchesRequest(payload)) return;
        if (payload.status && !markdown) activeAnswer.textContent = payload.status;
        break;
      case 'context': {
        if (!matchesRequest(payload)) return;
        const names = Array.isArray(payload.sourceNames) ? payload.sourceNames.filter(name => typeof name === 'string').slice(0, 32) : [];
        const task = typeof payload.task === 'string' ? payload.task : '';
        const detail = typeof payload.status === 'string' ? payload.status : '';
        contextFeedback = [task ? `Context: ${task}` : '', detail, names.length ? `Sources: ${names.join(', ')}` : ''].filter(Boolean).join(' · ');
        if (markdown) renderMarkdown(markdown, true);
        else if (contextFeedback) setStatus(contextFeedback);
        break;
      }
      case 'delta':
        if (!matchesRequest(payload)) return;
        markdown += typeof payload.text === 'string' ? payload.text : '';
        if (!renderTimer) renderTimer = window.setTimeout(() => {
          renderTimer = null;
          const follow = ui.transcript.scrollHeight - ui.transcript.scrollTop - ui.transcript.clientHeight < 100;
          if (busy()) renderMarkdown(markdown, true);
          if (follow) scrollToLatest();
        }, 50);
        break;
      case 'done':
        if (!matchesRequest(payload)) return;
        if (!markdown && typeof payload.text === 'string') markdown = payload.text;
        if (ui.input.value === submittedDraft) ui.input.value = '';
        finishRequest(markdown ? 'Response complete.' : 'The model returned an empty response. Try again.');
        break;
      case 'error':
        if (!payload.id) { setStatus(payload.message || 'The action failed. Try again.', true); return; }
        if (!matchesRequest(payload)) return;
        if (!markdown && typeof payload.text === 'string') markdown = payload.text;
        finishRequest(payload.message || 'The request failed. Check external model setup and try again.', true);
        break;
      case 'canceled':
        if (!matchesRequest(payload)) return;
        if (typeof payload.text === 'string' && payload.text) markdown = payload.text;
        finishRequest('Response stopped.');
        break;
      case 'capture':
        if (typeof payload.dataURL !== 'string' || !/^data:image\/(png|jpeg|webp);base64,/.test(payload.dataURL)) { setStatus('The captured image could not be displayed.', true); return; }
        screenshotDataURL = payload.dataURL; ui.image.src = screenshotDataURL; ui.preview.hidden = false;
        setStatus('Screenshot attached for your next message only.'); updateControls(); ui.input.focus(); break;
      case 'captureRemoved':
        screenshotDataURL = ''; ui.image.removeAttribute('src'); ui.preview.hidden = true; updateControls(); setStatus(''); break;
      case 'status':
        if (payload.id && !matchesRequest(payload)) return;
        setStatus(payload.message || '', Boolean(payload.error)); break;
      case 'focus': ui.input.focus(); break;
      default: break;
    }
  }
  window.nativeEvent = (type, payload) => handleEvent(type, payload || {});
  $('collapseButton').addEventListener('click', () => bridge('collapse'));
  for (const [name, button] of Object.entries(workspaceButtons)) button?.addEventListener('click', () => selectWorkspace(name));
  connectionButton?.addEventListener('click', () => { if (!busy() && !importing && !pendingContextCommand) bridge('connectionMenu'); });
  audioUI.toggle?.addEventListener('click', () => {
    if (audioState === 'stopping') return;
    bridge(['requesting','recording'].includes(audioState) ? 'audioStop' : 'audioStart', { source:'both' });
  });
  importButton?.addEventListener('click', () => { if (!busy() && !importing) bridge('importInterview'); });
  ui.fast.addEventListener('click', () => setMode('fast'));
  ui.think.addEventListener('click', () => setMode('think'));
  ui.submit.addEventListener('click', () => busy() && !resetsChat(ui.input.value.trim()) ? stop() : submit());
  ui.remove.addEventListener('click', () => { if (!busy()) bridge('removeCapture'); });
  ui.input.addEventListener('keydown', (event) => { if ((event.metaKey || event.ctrlKey) && event.key === 'Enter') { event.preventDefault(); submit(); } });
  document.addEventListener('keydown', (event) => { if (event.key === 'Escape') { event.preventDefault(); if (busy()) stop(); else bridge('collapse'); } });
  updateControls(); bridge('ready');
})();
