        // =========================================================================
        // Subtitle Renderer & Manager (XSS-safe WebVTT / HTML formatting)
        // =========================================================================
        const SubtitleRenderer = {
            ALLOWED_TAGS: new Set(['i', 'em', 'b', 'strong', 'u', 's', 'br', 'ruby', 'rt', 'rp']),
            UNWRAP_TAGS: new Set(['p', 'div']),
            SANITIZER_CONFIG: {
                elements: ['html', 'body', 'i', 'em', 'b', 'strong', 'u', 's', 'br', 'ruby', 'rt', 'rp', 'font', 'span'],
                attributes: ['color', 'class', 'lang'],
                replaceWithChildrenElements: ['p', 'div'],
            },

            formatVttClasses(classSuffix) {
                if (!classSuffix) return '';
                const tokens = classSuffix
                    .split('.')
                    .filter((t) => /^[a-zA-Z0-9_-]+$/.test(t))
                    .map((t) => `vtt-${t}`);
                return tokens.join(' ');
            },

            normalizeCueMarkup(rawText) {
                if (!rawText) return '';
                let s = String(rawText);

                // Strip WebVTT karaoke timestamp tags (e.g. <00:01:23.456>).
                s = s.replace(/<\d{2}:\d{2}(?::\d{2})?\.\d{3}>/g, '');

                // Collapse <br> followed by a literal newline so white-space: pre-line avoids double blank lines.
                s = s.replace(/<br\s*\/?>[ \t]*\r?\n/gi, '\n');

                // Convert WebVTT class spans <c.yellow.bold>...</c> -> <span class="vtt-yellow vtt-bold">...</span>.
                s = s.replace(/<c((?:\.[a-zA-Z0-9_-]+)*)(?=\s|>)[^>]*>/gi, (_, cls) => {
                    const classes = this.formatVttClasses(cls);
                    return classes ? `<span class="${classes}">` : '<span>';
                });
                s = s.replace(/<\/c\s*>/gi, '</span>');

                // Convert WebVTT voice spans <v.cls Speaker>...</v> -> <span>...</span> (hide speaker annotation).
                s = s.replace(/<v((?:\.[a-zA-Z0-9_-]+)*)(?=\s|>)[^>]*>/gi, (_, cls) => {
                    const classes = this.formatVttClasses(cls);
                    return classes ? `<span class="${classes}">` : '<span>';
                });
                s = s.replace(/<\/v\s*>/gi, '</span>');

                // Convert WebVTT language spans <lang xx>...</lang> -> <span lang="xx">...</span>.
                s = s.replace(/<lang(?:\.[a-zA-Z0-9_-]+)*\s+([a-zA-Z0-9-]+)[^>]*>/gi, '<span lang="$1">');
                s = s.replace(/<lang\s*>/gi, '<span>');
                s = s.replace(/<\/lang\s*>/gi, '</span>');

                return s;
            },

            sanitizeColor(rawColor) {
                if (typeof rawColor !== 'string') return null;
                const val = rawColor.trim();
                if (!val || val.length > 32) return null;

                const hexMatch = val.match(/^#?([0-9a-fA-F]{3}|[0-9a-fA-F]{4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$/);
                if (hexMatch) {
                    return `#${hexMatch[1]}`;
                }

                if (/^[a-zA-Z]{3,20}$/.test(val)) {
                    if (typeof CSS !== 'undefined' && typeof CSS.supports === 'function') {
                        if (!CSS.supports('color', val)) return null;
                    }
                    return val.toLowerCase();
                }

                return null;
            },

            parseInertDocument(normalizedHtml) {
                if (typeof Document !== 'undefined' && 'parseHTML' in Document) {
                    return Document.parseHTML(normalizedHtml, { sanitizer: this.SANITIZER_CONFIG });
                }
                return new DOMParser().parseFromString(normalizedHtml, 'text/html');
            },

            appendSanitizedChildren(sourceNode, targetParent, doc) {
                if (!sourceNode || !sourceNode.childNodes) return;
                for (const node of sourceNode.childNodes) {
                    if (node.nodeType === 3) {
                        targetParent.appendChild(doc.createTextNode(node.nodeValue || ''));
                    } else if (node.nodeType === 1) {
                        const tag = node.tagName.toLowerCase();
                        if (this.ALLOWED_TAGS.has(tag)) {
                            const el = doc.createElement(tag);
                            if (tag !== 'br') {
                                this.appendSanitizedChildren(node, el, doc);
                            }
                            targetParent.appendChild(el);
                        } else if (tag === 'font') {
                            const span = doc.createElement('span');
                            const color = this.sanitizeColor(node.getAttribute('color'));
                            if (color) {
                                span.style.color = color;
                            }
                            this.appendSanitizedChildren(node, span, doc);
                            targetParent.appendChild(span);
                        } else if (tag === 'span') {
                            const span = doc.createElement('span');
                            const clsAttr = node.getAttribute('class');
                            if (clsAttr) {
                                const safeClasses = clsAttr
                                    .split(/\s+/)
                                    .filter((c) => /^vtt-[a-zA-Z0-9_-]+$/.test(c));
                                if (safeClasses.length > 0) {
                                    span.setAttribute('class', safeClasses.join(' '));
                                }
                            }
                            const langAttr = node.getAttribute('lang');
                            if (langAttr && /^[a-zA-Z0-9-]+$/.test(langAttr.trim())) {
                                span.setAttribute('lang', langAttr.trim());
                            }
                            this.appendSanitizedChildren(node, span, doc);
                            targetParent.appendChild(span);
                        } else if (this.UNWRAP_TAGS.has(tag)) {
                            this.appendSanitizedChildren(node, targetParent, doc);
                        }
                        // All other elements are dropped with their content.
                    }
                }
            },

            renderCues(cueTexts, doc = document) {
                const frag = doc.createDocumentFragment();
                for (let i = 0; i < cueTexts.length; i++) {
                    if (i > 0) {
                        frag.appendChild(doc.createTextNode('\n'));
                    }
                    const normalized = this.normalizeCueMarkup(cueTexts[i]);
                    const parsed = this.parseInertDocument(normalized);
                    if (parsed && parsed.body) {
                        this.appendSanitizedChildren(parsed.body, frag, doc);
                    }
                }
                return frag;
            },
        };

        function createSubtitleManager({
            subtitleOverlay,
            subtitlesMenu,
            btnSubtitles,
            audioMenu,
            subtitleTracks,
            mediaQuery,
            playToken,
            getAbsoluteTime,
            getCurrentTrackId,
            setCurrentTrackId,
        }) {
            return {
                activeCues: [],
                abortController: null,
                _fetchGen: 0,
                _lastCueKey: '',

                parseVttTime(timeStr) {
                    if (!timeStr) return 0;
                    const clean = timeStr.trim().split(/\s+/)[0];
                    const parts = clean.split(':');
                    let hours = 0, mins = 0, secs = 0;
                    if (parts.length === 3) {
                        hours = parseFloat(parts[0]);
                        mins = parseFloat(parts[1]);
                        secs = parseFloat(parts[2]);
                    } else if (parts.length === 2) {
                        mins = parseFloat(parts[0]);
                        secs = parseFloat(parts[1]);
                    }
                    return (hours * 3600) + (mins * 60) + (secs || 0);
                },

                updateOverlay() {
                    if (!subtitleOverlay) return;
                    if (getCurrentTrackId() === -1 || !this.activeCues || this.activeCues.length === 0) {
                        if (this._lastCueKey !== '') {
                            this._lastCueKey = '';
                            subtitleOverlay.classList.add('hidden');
                            subtitleOverlay.replaceChildren();
                        }
                        return;
                    }

                    const absTime = getAbsoluteTime();
                    const active = this.activeCues.filter((c) => absTime >= c.start && absTime <= c.end);

                    if (active.length > 0) {
                        const cueKey = active.map((c) => `${c.start}:${c.end}:${c.text}`).join('\x00');
                        if (cueKey !== this._lastCueKey) {
                            this._lastCueKey = cueKey;
                            subtitleOverlay.replaceChildren(SubtitleRenderer.renderCues(active.map((c) => c.text)));
                        }
                        subtitleOverlay.classList.remove('hidden');
                    } else if (this._lastCueKey !== '') {
                        this._lastCueKey = '';
                        subtitleOverlay.classList.add('hidden');
                        subtitleOverlay.replaceChildren();
                    }
                },

                setTrack(trackId) {
                    if (getCurrentTrackId() === trackId && this.activeCues && this.activeCues.length > 0) {
                        this.updateOverlay();
                        return;
                    }

                    setCurrentTrackId(trackId);
                    const fetchId = ++this._fetchGen;
                    this._lastCueKey = '';

                    document.querySelectorAll('.sub-track-btn[data-track-id]').forEach((b) => {
                        b.classList.toggle('active', String(b.dataset.trackId) === String(trackId));
                    });

                    if (trackId === -1) {
                        this.activeCues = [];
                        if (subtitleOverlay) {
                            subtitleOverlay.classList.add('hidden');
                            subtitleOverlay.replaceChildren();
                        }
                        btnSubtitles.classList.remove('active');
                        if (this.abortController) this.abortController.abort();
                        return;
                    }

                    btnSubtitles.classList.add('active');
                    this.activeCues = [];
                    if (subtitleOverlay) {
                        subtitleOverlay.classList.add('hidden');
                        subtitleOverlay.replaceChildren();
                    }

                    if (this.abortController) this.abortController.abort();
                    this.abortController = new AbortController();

                    const parseBlocks = (blocks) => {
                        for (const block of blocks) {
                            const lines = block.trim().split(/\r?\n/);
                            for (let i = 0; i < lines.length; i++) {
                                if (lines[i].includes('-->')) {
                                    const times = lines[i].split('-->');
                                    const start = this.parseVttTime(times[0]);
                                    const end = this.parseVttTime(times[1]);
                                    const text = lines.slice(i + 1).join('\n').trim();
                                    if (text) {
                                        this.activeCues.push({ start, end, text });
                                    }
                                    break;
                                }
                            }
                        }
                    };

                    const tokenParam = playToken ? `&token=${encodeURIComponent(playToken)}` : '';
                    const subUrl = `/subtitles?${mediaQuery}&track=${trackId}${tokenParam}`;
                    fetch(subUrl, { signal: this.abortController.signal })
                        .then(async (r) => {
                            if (!r.ok || !r.body || this._fetchGen !== fetchId) return;
                            const reader = r.body.getReader();
                            const decoder = new TextDecoder('utf-8');
                            let buffer = '';
                            while (true) {
                                const { done, value } = await reader.read();
                                if (this._fetchGen !== fetchId) return;
                                if (value) {
                                    buffer += decoder.decode(value, { stream: true });
                                    const blocks = buffer.split(/\r?\n\r?\n/);
                                    buffer = blocks.pop();
                                    parseBlocks(blocks);
                                    this.updateOverlay();
                                }
                                if (done) {
                                    buffer += decoder.decode();
                                    if (buffer.trim()) {
                                        parseBlocks(buffer.split(/\r?\n\r?\n/));
                                        this.updateOverlay();
                                    }
                                    break;
                                }
                            }
                        })
                        .catch((e) => {
                            if (e.name !== 'AbortError') console.error('Subtitle fetch error:', e);
                        });
                },

                initUI() {
                    btnSubtitles.style.display = 'flex';

                    if (subtitleTracks && subtitleTracks.length > 0) {
                        const offBtn = document.createElement('button');
                        offBtn.className = 'sub-track-btn active';
                        offBtn.dataset.trackId = '-1';
                        offBtn.textContent = 'Off';
                        offBtn.onclick = () => {
                            this.setTrack(-1);
                            subtitlesMenu.classList.add('hidden');
                        };
                        subtitlesMenu.appendChild(offBtn);

                        subtitleTracks.forEach((track) => {
                            const btn = document.createElement('button');
                            btn.className = 'sub-track-btn';
                            btn.dataset.trackId = String(track.id);

                            let btnText = track.label || `Subtitle ${track.id}`;
                            if (track.language && track.language !== 'und' && track.label !== track.language) {
                                btnText = `[${track.language.toUpperCase()}] ${btnText}`;
                            }
                            btn.textContent = btnText;

                            btn.onclick = () => {
                                this.setTrack(track.id);
                                subtitlesMenu.classList.add('hidden');
                            };
                            subtitlesMenu.appendChild(btn);
                        });
                    } else {
                        const noSubBtn = document.createElement('button');
                        noSubBtn.className = 'sub-track-btn';
                        noSubBtn.style.opacity = '0.5';
                        noSubBtn.style.cursor = 'default';
                        noSubBtn.textContent = 'No subtitles found';
                        subtitlesMenu.appendChild(noSubBtn);
                    }

                    btnSubtitles.addEventListener('click', (e) => {
                        e.stopPropagation();
                        if (typeof audioMenu !== 'undefined') audioMenu.classList.add('hidden');
                        subtitlesMenu.classList.toggle('hidden');
                    });

                    document.addEventListener('click', (e) => {
                        if (!subtitlesMenu.contains(e.target) && e.target !== btnSubtitles) {
                            subtitlesMenu.classList.add('hidden');
                        }
                    });
                },
            };
        }
