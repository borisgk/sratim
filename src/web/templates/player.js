        // =========================================================================
        // Sratim Web Player Engine
        // Modular architecture: Core, Subtitles, Audio, Streaming, Casting, UI
        // =========================================================================

        // --- DOM Elements & Injected Constants ---
        const video = document.getElementById('video');
        const playpause = document.getElementById('playpause');
        const seekbar = document.getElementById('seekbar');
        const seekfill = document.getElementById('seekfill');
        const timeCurrent = document.getElementById('time-current');
        const btnFullscreen = document.getElementById('fullscreen');
        const btnCast = document.getElementById('castbtn');
        const btnStopCast = document.getElementById('stopcastbtn');
        const castingOverlay = document.getElementById('casting-overlay');
        const castingDeviceName = document.getElementById('casting-device-name');
        const castingMediaTitle = document.getElementById('casting-media-title');
        const playerWrapper = document.querySelector('.player-wrapper');
        const controls = document.getElementById('controls');
        const btnBack = document.getElementById('back-btn');
        const topBar = document.getElementById('player-top-bar');
        const playerTitle = document.getElementById('player-title');
        const btnAudio = document.getElementById('audiobtn');
        const audioMenu = document.getElementById('audio-menu');
        const btnSubtitles = document.getElementById('subtitlesbtn');
        const subtitlesMenu = document.getElementById('subtitles-menu');
        const subtitleOverlay = document.getElementById('subtitle-overlay');
        const resumeToast = document.getElementById('resume-toast');
        const resumeToastText = document.getElementById('resume-toast-text');
        const resumeStartOverBtn = document.getElementById('resume-start-over-btn');
        const resumeToastDismiss = document.getElementById('resume-toast-dismiss');
        const btnNextEp = document.getElementById('next-ep-btn');
        const btnAutoplay = document.getElementById('autoplay-btn');
        const upNextCard = document.getElementById('up-next-card');
        const upNextStatus = document.getElementById('up-next-status');
        const upNextDismiss = document.getElementById('up-next-dismiss');
        const upNextThumb = document.getElementById('up-next-thumb');
        const upNextBadge = document.getElementById('up-next-badge');
        const upNextTitle = document.getElementById('up-next-title');
        const upNextProgress = document.getElementById('up-next-progress');
        const upNextProgressFill = document.getElementById('up-next-progress-fill');
        const upNextPlayBtn = document.getElementById('up-next-play-btn');
        const upNextCancelBtn = document.getElementById('up-next-cancel-btn');
        const upNextAutoplayToggle = document.getElementById('up-next-autoplay-toggle');

        const DURATION = __DURATION__;
        const MEDIA_QUERY = '__MEDIA_QUERY__';
        const codecStr = '__CODEC_STR__';
        const AUDIO_TRACKS = __AUDIO_TRACKS_JSON__;
        const SUBTITLE_TRACKS = __SUBTITLE_TRACKS_JSON__;
        const START_POSITION = __START_POSITION__;
        const MEDIA_TITLE = '__MEDIA_TITLE__';
        const SERVER_LAN_IP = '__SERVER_LAN_IP__';
        const RETURN_URL = '__RETURN_URL__';
        const CSRF_TOKEN = '__CSRF_TOKEN__';
        const PLAY_TOKEN = '__PLAY_TOKEN__';
        const PLAY_TOKEN_PARAM = PLAY_TOKEN ? `&token=${encodeURIComponent(PLAY_TOKEN)}` : '';
        const NEXT_EPISODE = __NEXT_EPISODE_JSON__;

        const svgPlay = '<svg viewBox="0 0 24 24" fill="currentColor" width="20" height="20"><path d="M8 5v14l11-7z"/></svg>';
        const svgPause = '<svg viewBox="0 0 24 24" fill="currentColor" width="20" height="20"><path d="M6 19h4V5H6v14zm8-14v14h4V5h-4z"/></svg>';
        const svgFullscreen = '<svg viewBox="0 0 24 24" fill="currentColor" width="20" height="20"><path d="M7 14H5v5h5v-2H7v-3zm-2-4h2V7h3V5H5v5zm12 7h-3v2h5v-5h-2v3zM14 5v2h3v3h2V5h-5z"/></svg>';
        const svgExitFullscreen = '<svg viewBox="0 0 24 24" fill="currentColor" width="20" height="20"><path d="M5 16h3v3h2v-5H5v2zm3-8H5v2h5V5H8v3zm6 11h2v-3h3v-2h-5v5zm2-11V5h-2v5h5V8h-3z"/></svg>';

        // --- Core State ---
        let currentSeekTime = 0;
        let currentAudioIdx = -1;
        let currentSubtitleIdx = -1;
        let abortController = null;
        let currentObjectUrl = null;
        let currentMediaSource = null;
        let currentSourceBuffer = null;
        let pendingSeekTime = null;
        let seekDebounceTimeout = null;
        let lastReportedPosition = -100;
        let streamDisconnected = false;
        let isReconnecting = false;
        let lastReconnectTime = 0;

        function getAbsoluteTime() {
            if (pendingSeekTime !== null) {
                return pendingSeekTime;
            }
            if (video.readyState < 1) {
                return currentSeekTime;
            }
            return currentSeekTime + video.currentTime;
        }

        function showFormatError(msg) {
            const overlay = document.getElementById('error-overlay');
            const msgEl = document.getElementById('error-message');
            if (msgEl && msg) msgEl.textContent = msg;
            if (overlay) overlay.classList.remove('hidden');
        }

        function hideFormatError() {
            const overlay = document.getElementById('error-overlay');
            if (overlay) overlay.classList.add('hidden');
        }

        function formatTime(seconds) {
            const total = Math.max(0, Math.floor(Number.isFinite(seconds) ? seconds : 0));
            const h = Math.floor(total / 3600);
            const m = Math.floor((total % 3600) / 60);
            const s = total % 60;
            if (h > 0 || DURATION >= 3600) {
                return String(h).padStart(2, '0') + ':' + String(m).padStart(2, '0') + ':' + String(s).padStart(2, '0');
            }
            return m + ':' + String(s).padStart(2, '0');
        }

        function formatResumeTime(seconds) {
            const total = Math.max(0, Math.floor(seconds));
            const h = Math.floor(total / 3600);
            const m = Math.floor((total % 3600) / 60);
            const s = total % 60;
            if (h > 0) {
                return h + ':' + (m < 10 ? '0' : '') + m + ':' + (s < 10 ? '0' : '') + s;
            }
            return m + ':' + (s < 10 ? '0' : '') + s;
        }

        const ResumeToast = {
            hideTimer: null,
            show(position) {
                if (!resumeToast || !resumeToastText || !(position > 0)) return;
                resumeToastText.textContent = 'Resumed at ' + formatResumeTime(position);
                resumeToast.classList.remove('hidden');
                this.scheduleHide(8000);
            },
            scheduleHide(delayMs) {
                if (this.hideTimer) clearTimeout(this.hideTimer);
                this.hideTimer = setTimeout(() => this.hide(), delayMs);
            },
            pauseHide() {
                if (this.hideTimer) {
                    clearTimeout(this.hideTimer);
                    this.hideTimer = null;
                }
            },
            hide() {
                this.pauseHide();
                if (resumeToast) resumeToast.classList.add('hidden');
            },
            restartFromBeginning() {
                this.hide();
                pendingSeekTime = null;
                seekfill.style.width = '0%';
                timeCurrent.innerText = formatTime(0);
                WatchTracker.sendEvent('seek', 0);

                if (CastController.isCasting && CastController.castSession) {
                    CastController.startCastAbsoluteTime = 0;
                    const mediaUrl = CastController.getStreamUrl(0);
                    const mediaInfo = new chrome.cast.media.MediaInfo(mediaUrl, 'video/mp4');
                    mediaInfo.streamType = chrome.cast.media.StreamType.BUFFERED;
                    mediaInfo.duration = DURATION;
                    mediaInfo.metadata = new chrome.cast.media.GenericMediaMetadata();
                    mediaInfo.metadata.title = MEDIA_TITLE;
                    const request = new chrome.cast.media.LoadRequest(mediaInfo);
                    request.currentTime = 0;
                    CastController.castSession.loadMedia(request).catch(err => console.error('Cast restart failed:', err));
                } else {
                    StreamEngine.loadVideo(0);
                }
            },
            init() {
                if (!resumeToast) return;
                resumeToast.addEventListener('mouseenter', () => this.pauseHide());
                resumeToast.addEventListener('focusin', () => this.pauseHide());
                resumeToast.addEventListener('mouseleave', () => {
                    if (!resumeToast.classList.contains('hidden')) this.scheduleHide(3000);
                });
                resumeToast.addEventListener('focusout', () => {
                    if (!resumeToast.classList.contains('hidden')) this.scheduleHide(3000);
                });
                if (resumeToastDismiss) {
                    resumeToastDismiss.addEventListener('click', (e) => {
                        e.stopPropagation();
                        this.hide();
                    });
                }
                if (resumeStartOverBtn) {
                    resumeStartOverBtn.addEventListener('click', (e) => {
                        e.stopPropagation();
                        this.restartFromBeginning();
                    });
                }
            }
        };

        const UpNextManager = {
            STORAGE_KEY: 'sratim_autoplay_next',
            COUNTDOWN_SECS: 10,
            PREVIEW_REMAINING_SECS: 30,
            PREVIEW_RATIO: 0.95,
            autoPlayEnabled: true,
            dismissed: false,
            shown: false,
            countdownTimer: null,
            countdownEndsAt: 0,
            isAdvancing: false,

            formatEpCode(ep) {
                return 'S' + String(ep.season).padStart(2, '0') + 'E' + String(ep.episode).padStart(2, '0');
            },

            announce(msg) {
                if (typeof document.ariaNotify === 'function') {
                    try {
                        document.ariaNotify(msg);
                    } catch (_) {}
                }
            },

            loadAutoPlayPref() {
                try {
                    const saved = localStorage.getItem(this.STORAGE_KEY);
                    if (saved === '0' || saved === 'false') return false;
                    if (saved === '1' || saved === 'true') return true;
                } catch (_) {}
                return true;
            },

            syncAutoPlayUI() {
                if (upNextAutoplayToggle) {
                    upNextAutoplayToggle.checked = this.autoPlayEnabled;
                }
                if (btnAutoplay) {
                    btnAutoplay.setAttribute('aria-checked', this.autoPlayEnabled ? 'true' : 'false');
                    btnAutoplay.classList.toggle('active', this.autoPlayEnabled);
                    const label = 'Auto-play next episode: ' + (this.autoPlayEnabled ? 'On' : 'Off');
                    btnAutoplay.title = label;
                    btnAutoplay.setAttribute('aria-label', label);
                }
            },

            setAutoPlay(enabled) {
                this.autoPlayEnabled = Boolean(enabled);
                try {
                    localStorage.setItem(this.STORAGE_KEY, this.autoPlayEnabled ? '1' : '0');
                } catch (_) {}
                this.syncAutoPlayUI();
                if (!this.autoPlayEnabled) {
                    this.cancelCountdown();
                } else if (video.ended && this.shown && !this.dismissed && !CastController.isCasting) {
                    this.startCountdown();
                }
            },

            showCard(isEnded) {
                if (!NEXT_EPISODE || !upNextCard || this.isAdvancing) return;
                const code = this.formatEpCode(NEXT_EPISODE);
                const title = NEXT_EPISODE.title || code;

                if (upNextBadge) upNextBadge.textContent = code;
                if (upNextTitle) upNextTitle.textContent = title;
                if (upNextThumb) {
                    if (NEXT_EPISODE.still_url) {
                        upNextThumb.src = NEXT_EPISODE.still_url;
                        upNextThumb.classList.remove('hidden');
                    } else {
                        upNextThumb.removeAttribute('src');
                        upNextThumb.classList.add('hidden');
                    }
                }
                if (!this.shown) {
                    this.shown = true;
                    if (upNextStatus) upNextStatus.textContent = 'Up Next';
                    if (upNextProgress) upNextProgress.classList.add('hidden');
                    if (upNextProgressFill) upNextProgressFill.style.width = '0%';
                    upNextCard.classList.remove('hidden');
                    this.announce('Up Next: ' + code + ' ' + title + '. Actions available.');
                } else {
                    upNextCard.classList.remove('hidden');
                }

                if (isEnded && this.autoPlayEnabled) {
                    this.startCountdown();
                }
            },

            hideCard(returnFocus = false) {
                this.cancelCountdown();
                const hadFocus = upNextCard && upNextCard.contains(document.activeElement);
                this.shown = false;
                if (upNextCard) upNextCard.classList.add('hidden');
                if (returnFocus && hadFocus && btnNextEp && btnNextEp.style.display !== 'none') {
                    btnNextEp.focus();
                }
            },

            dismiss() {
                this.dismissed = true;
                this.hideCard(true);
            },

            startCountdown() {
                if (!NEXT_EPISODE || this.isAdvancing || this.countdownTimer) return;
                const totalMs = this.COUNTDOWN_SECS * 1000;
                this.countdownEndsAt = Date.now() + totalMs;
                if (upNextProgress) upNextProgress.classList.remove('hidden');
                const tick = () => {
                    const remainingMs = Math.max(0, this.countdownEndsAt - Date.now());
                    const secsLeft = Math.ceil(remainingMs / 1000);
                    const pct = Math.min(100, ((totalMs - remainingMs) / totalMs) * 100);
                    if (upNextStatus) {
                        upNextStatus.textContent = secsLeft > 0 ? ('Playing next in ' + secsLeft + 's') : 'Starting next episode...';
                    }
                    if (upNextProgressFill) upNextProgressFill.style.width = pct + '%';
                    if (remainingMs <= 0) {
                        this.advanceToNext();
                    }
                };
                tick();
                this.countdownTimer = setInterval(tick, 200);
            },

            cancelCountdown() {
                if (this.countdownTimer) {
                    clearInterval(this.countdownTimer);
                    this.countdownTimer = null;
                }
                if (upNextProgress) upNextProgress.classList.add('hidden');
                if (upNextProgressFill) upNextProgressFill.style.width = '0%';
                if (upNextStatus) upNextStatus.textContent = 'Up Next';
            },

            onTimeUpdate(actualTime) {
                if (!NEXT_EPISODE || CastController.isCasting || !(DURATION > 0) || this.isAdvancing) return;
                const remaining = DURATION - actualTime;
                const ratio = actualTime / DURATION;
                const nearEnd = (DURATION > 15 && actualTime >= 5) &&
                    (remaining <= this.PREVIEW_REMAINING_SECS || ratio >= this.PREVIEW_RATIO);
                if (nearEnd) {
                    if (!this.dismissed && !this.shown) {
                        this.showCard(false);
                    }
                } else if (remaining > this.PREVIEW_REMAINING_SECS + 5 && ratio < 0.92) {
                    this.dismissed = false;
                    if (this.shown) {
                        this.hideCard(false);
                    }
                }
            },

            onEnded() {
                const finalPos = DURATION > 0 ? DURATION : getAbsoluteTime();
                WatchTracker.sendEvent('stop', finalPos);
                if (topBar) topBar.classList.remove('inactive');
                if (controls) controls.classList.remove('inactive');
                playerWrapper.classList.remove('hide-cursor');
                if (!NEXT_EPISODE || CastController.isCasting || this.dismissed) return;
                this.showCard(true);
            },

            onCastStateChanged(isCasting) {
                if (isCasting) {
                    this.cancelCountdown();
                    this.hideCard(false);
                }
            },

            advanceToNext() {
                if (!NEXT_EPISODE || this.isAdvancing) return;
                this.isAdvancing = true;
                this.cancelCountdown();

                const finalPos = (video.ended && DURATION > 0)
                    ? DURATION
                    : (CastController.isCasting ? CastController.getPosition() : getAbsoluteTime());

                try {
                    if (video && !video.paused) video.pause();
                    if (abortController) abortController.abort();
                } catch (_) {}

                WatchTracker.sendEvent('stop', finalPos);

                if (CastController.isCasting && window.cast && window.cast.framework) {
                    try {
                        CastController.disconnectHandled = true;
                        cast.framework.CastContext.getInstance().endCurrentSession(true);
                    } catch (_) {}
                }

                const nextUrl = '/player?episode_id=' + encodeURIComponent(String(NEXT_EPISODE.id)) + '&start=0';
                try {
                    window.location.assign(nextUrl);
                } catch (_) {
                    window.location.href = nextUrl;
                }
            },

            init() {
                if (!NEXT_EPISODE) return;

                this.autoPlayEnabled = this.loadAutoPlayPref();
                if (upNextAutoplayToggle && !('switch' in HTMLInputElement.prototype)) {
                    upNextAutoplayToggle.classList.add('switch-fallback');
                }

                const code = this.formatEpCode(NEXT_EPISODE);
                const label = 'Next: ' + code + ' — ' + (NEXT_EPISODE.title || code);
                if (btnNextEp) {
                    btnNextEp.style.display = 'flex';
                    btnNextEp.title = label;
                    btnNextEp.setAttribute('aria-label', label);
                    btnNextEp.addEventListener('click', (e) => {
                        e.stopPropagation();
                        this.advanceToNext();
                    });
                }

                if (btnAutoplay) {
                    btnAutoplay.style.display = 'flex';
                    btnAutoplay.addEventListener('click', (e) => {
                        e.stopPropagation();
                        this.setAutoPlay(!this.autoPlayEnabled);
                    });
                }

                this.syncAutoPlayUI();

                if (upNextThumb) {
                    upNextThumb.addEventListener('error', () => {
                        upNextThumb.classList.add('hidden');
                    });
                }
                if (upNextCard) {
                    upNextCard.addEventListener('click', (e) => e.stopPropagation());
                }
                if (upNextPlayBtn) {
                    upNextPlayBtn.addEventListener('click', (e) => {
                        e.stopPropagation();
                        this.advanceToNext();
                    });
                }
                if (upNextCancelBtn) {
                    upNextCancelBtn.addEventListener('click', (e) => {
                        e.stopPropagation();
                        if (this.countdownTimer) {
                            this.cancelCountdown();
                        } else {
                            this.dismiss();
                        }
                    });
                }
                if (upNextDismiss) {
                    upNextDismiss.addEventListener('click', (e) => {
                        e.stopPropagation();
                        this.dismiss();
                    });
                }
                if (upNextAutoplayToggle) {
                    upNextAutoplayToggle.addEventListener('change', (e) => {
                        this.setAutoPlay(e.target.checked);
                    });
                }
            }
        };

        // =========================================================================
        // 1. Watch Tracking & Analytics Service
        // =========================================================================
        const WatchTracker = {
            async sendEvent(eventType, position) {
                try {
                    const bodyParams = {};
                    const [k, v] = MEDIA_QUERY.split('=');
                    bodyParams[k] = parseInt(v);

                    const body = JSON.stringify({
                        ...bodyParams,
                        event: eventType,
                        position: parseFloat(position),
                        duration: parseFloat(DURATION)
                    });

                    const keepalive = (eventType === 'stop');
                    await fetch('/api/watch/event', {
                        method: 'POST',
                        headers: {
                            'Content-Type': 'application/json',
                            'X-CSRF-Token': CSRF_TOKEN,
                        },
                        body: body,
                        keepalive: keepalive
                    });
                } catch (e) {
                    console.error('Error logging watch event:', e);
                }
            }
        };

        // =========================================================================
        // 2. Subtitle Manager (defined in subtitles.js)
        // =========================================================================
        const SubtitleManager = createSubtitleManager({
            subtitleOverlay,
            subtitlesMenu,
            btnSubtitles,
            audioMenu,
            subtitleTracks: SUBTITLE_TRACKS,
            mediaQuery: MEDIA_QUERY,
            playToken: PLAY_TOKEN,
            getAbsoluteTime,
            getCurrentTrackId: () => currentSubtitleIdx,
            setCurrentTrackId: (id) => { currentSubtitleIdx = id; },
        });

        // =========================================================================
        // 3. Audio Track Manager
        // =========================================================================
        const AudioManager = {
            initUI() {
                if (!AUDIO_TRACKS || AUDIO_TRACKS.length <= 1) return;

                btnAudio.style.display = 'flex';
                AUDIO_TRACKS.forEach((track, i) => {
                    const btn = document.createElement('button');
                    btn.className = 'audio-track-btn';
                    btn.innerText = track.label || `Track ${track.id}`;
                    if (i === 0) btn.classList.add('active');

                    btn.onclick = () => {
                        if (currentAudioIdx === track.id) return;
                        currentAudioIdx = track.id;
                        audioMenu.classList.add('hidden');
                        document.querySelectorAll('.audio-track-btn').forEach(b => b.classList.remove('active'));
                        btn.classList.add('active');

                        if (CastController.isCasting && CastController.castSession) {
                            CastController.switchAudio();
                        } else {
                            StreamEngine.loadVideo(getAbsoluteTime());
                        }
                    };
                    audioMenu.appendChild(btn);
                });

                btnAudio.addEventListener('click', (e) => {
                    e.stopPropagation();
                    if (typeof subtitlesMenu !== 'undefined') subtitlesMenu.classList.add('hidden');
                    audioMenu.classList.toggle('hidden');
                });

                document.addEventListener('click', (e) => {
                    if (!audioMenu.contains(e.target) && e.target !== btnAudio) {
                        audioMenu.classList.add('hidden');
                    }
                });
            }
        };

        // =========================================================================
        // 4. Stream Engine (MSE & Backpressure Buffer Management)
        // =========================================================================
        const StreamEngine = {
            isTimeInBuffer(relativeTime) {
                if (!currentSourceBuffer || relativeTime < 0) return false;
                try {
                    for (let i = 0; i < currentSourceBuffer.buffered.length; i++) {
                        if (relativeTime >= currentSourceBuffer.buffered.start(i) &&
                            relativeTime <= currentSourceBuffer.buffered.end(i)) {
                            return true;
                        }
                    }
                } catch (e) {}
                return false;
            },

            seek(targetTime) {
                if (seekDebounceTimeout) {
                    clearTimeout(seekDebounceTimeout);
                    seekDebounceTimeout = null;
                }
                pendingSeekTime = targetTime;
                const relativeTime = targetTime - currentSeekTime;
                if (relativeTime >= 0 && this.isTimeInBuffer(relativeTime)) {
                    video.currentTime = relativeTime;
                    pendingSeekTime = null;
                } else {
                    this.loadVideo(targetTime);
                }
            },

            seekDebounced(targetTime) {
                if (seekDebounceTimeout) {
                    clearTimeout(seekDebounceTimeout);
                }
                const relativeTime = targetTime - currentSeekTime;
                if (relativeTime >= 0 && this.isTimeInBuffer(relativeTime)) {
                    video.currentTime = relativeTime;
                    pendingSeekTime = null;
                    return;
                }
                seekDebounceTimeout = setTimeout(() => {
                    seekDebounceTimeout = null;
                    this.loadVideo(targetTime);
                }, 150);
            },

            async fetchAndAppend(sourceBuffer, startTime, signal, autoPlay = true) {
                let onUpdateEnd = null;
                try {
                    const audioParam = currentAudioIdx >= 0 ? `&audio=${currentAudioIdx}` : '';
                    const response = await fetch(`/stream?${MEDIA_QUERY}&start=${startTime}${audioParam}${PLAY_TOKEN_PARAM}`, { signal });
                    if (!response.ok) {
                        if (response.status === 502 || response.status === 503 || response.status === 504) {
                            console.warn(`Gateway error ${response.status} from proxy. Scheduling auto-reconnect.`);
                            streamDisconnected = true;
                            return;
                        }
                        const errMsg = await response.text();
                        showFormatError(errMsg || 'This media format is not supported for native playback.');
                        return;
                    }
                    if (window.__onStreamResponse) {
                        window.__onStreamResponse(response);
                    }
                    const actualStartHeader = response.headers.get('x-actual-start-time');
                    if (actualStartHeader) {
                        currentSeekTime = parseFloat(actualStartHeader);
                        SubtitleManager.updateOverlay();
                    }
                    const reader = response.body.getReader();

                    let queue = [];
                    let isAppending = false;
                    let hasInitializedPlayback = false;
                    let isQuotaExceeded = false;
                    let maxCapacity = 210; // Upper capacity ceiling in seconds
                    let isRefilling = true;
                    let lastRefillEndTime = Date.now();
                    let bufferAtRefillEnd = 0;
                    window.__bufferTarget = maxCapacity;

                    let isEvicting = false;
                    let streamFinished = false;
                    function tryEndOfStream() {
                        if (!streamFinished || signal.aborted || queue.length > 0 || isAppending || isEvicting) return;
                        if (!sourceBuffer || sourceBuffer.updating) return;
                        if (currentMediaSource && currentMediaSource.readyState === 'open') {
                            try {
                                currentMediaSource.endOfStream();
                            } catch (e) {}
                        }
                    }

                    function evictOldBuffer(aggressive = false) {
                        if (isEvicting || !sourceBuffer || sourceBuffer.updating || isAppending || sourceBuffer.buffered.length === 0) return false;
                        const bufferedEnd = sourceBuffer.buffered.end(sourceBuffer.buffered.length - 1);
                        const forwardAhead = bufferedEnd - video.currentTime;
                        // Keep >= 12s behind currentTime so MSE coded-frame removal never evicts an active 10s GOP
                        // (e.g. x264 keyint=250). Only tighten to 4s if forward buffer is critically low (<6s) on 4K streams.
                        const retainPast = aggressive ? (forwardAhead < 6 ? 4 : 12) : 30;
                        const minThreshold = aggressive ? 2 : 5;
                        const evictUpTo = video.currentTime - retainPast;
                        if (evictUpTo > minThreshold && sourceBuffer.buffered.start(0) < evictUpTo - minThreshold) {
                            isEvicting = true;
                            try {
                                sourceBuffer.remove(0, evictUpTo);
                                return true;
                            } catch (e) {
                                isEvicting = false;
                            }
                        }
                        return false;
                    }

                    function processQueue() {
                        if (isAppending || queue.length === 0 || signal.aborted || sourceBuffer.updating) {
                            tryEndOfStream();
                            return;
                        }
                        isAppending = true;

                        let totalLen = 0;
                        for (let q of queue) totalLen += q.length;
                        let combined = new Uint8Array(totalLen);
                        let offset = 0;
                        for (let q of queue) {
                            combined.set(q, offset);
                            offset += q.length;
                        }
                        queue = [];

                        try {
                            sourceBuffer.appendBuffer(combined);
                            isQuotaExceeded = false;
                        } catch (e) {
                            if (e.name === 'QuotaExceededError') {
                                queue.unshift(combined);
                                isAppending = false;
                                isQuotaExceeded = true;
                                const evicted = evictOldBuffer(true);
                                if (sourceBuffer.buffered.length > 0) {
                                    const currentAhead = sourceBuffer.buffered.end(sourceBuffer.buffered.length - 1) - video.currentTime;
                                    // Adapt capacity to actual device quota limit (allow <25s on high-bitrate 4K streams)
                                    maxCapacity = Math.max(8, Math.floor(currentAhead - 2));
                                    window.__bufferTarget = maxCapacity;
                                    bufferAtRefillEnd = currentAhead;
                                    isRefilling = false;
                                    lastRefillEndTime = Date.now();
                                    if (window.__onStreamState) window.__onStreamState('Paced');
                                }
                                if (!evicted && !signal.aborted) {
                                    setTimeout(processQueue, 500);
                                }
                            } else {
                                isAppending = false;
                                console.error('Append error:', e);
                            }
                        }
                    }

                    onUpdateEnd = () => {
                        isAppending = false;
                        if (signal.aborted) return;
                        if (isEvicting) {
                            isEvicting = false;
                            processQueue();
                            return;
                        }
                        if (!hasInitializedPlayback && sourceBuffer.buffered.length > 0) {
                            hasInitializedPlayback = true;
                            video.currentTime = 0;
                            pendingSeekTime = null;
                            if (autoPlay) {
                                video.play().catch(e => console.error("Play failed:", e));
                            } else {
                                video.pause();
                                playpause.innerHTML = svgPlay;
                            }
                        }
                        evictOldBuffer(false);
                        processQueue();

                        // When reading is paused and all queued chunks are appended into MSE, top-up is complete
                        if (!isRefilling && queue.length === 0 && !isAppending && sourceBuffer.buffered.length > 0) {
                            const end = sourceBuffer.buffered.end(sourceBuffer.buffered.length - 1);
                            bufferAtRefillEnd = end - video.currentTime;
                            lastRefillEndTime = Date.now();
                            if (window.__onStreamState) {
                                window.__onStreamState('Paced');
                            }
                        }
                        tryEndOfStream();
                    };
                    sourceBuffer.addEventListener('updateend', onUpdateEnd);

                    while (!signal.aborted) {
                        // Double-buffering: throttle pre-reading to max 2 chunks while MSE is appending
                        if (isQuotaExceeded || queue.length >= 2) {
                            await new Promise(r => setTimeout(r, 20));
                            continue;
                        }

                        if (sourceBuffer.buffered.length > 0) {
                            const end = sourceBuffer.buffered.end(sourceBuffer.buffered.length - 1);
                            const bufferAhead = end - video.currentTime;

                            if (isRefilling) {
                                // Stop fetching once buffer reaches capacity
                                if (bufferAhead >= maxCapacity) {
                                    isRefilling = false;
                                    if (queue.length === 0 && !isAppending && (!sourceBuffer || !sourceBuffer.updating)) {
                                        bufferAtRefillEnd = bufferAhead;
                                        lastRefillEndTime = Date.now();
                                        if (window.__onStreamState) {
                                            window.__onStreamState('Paced');
                                        }
                                    }
                                }
                            } else {
                                const timeSinceRefill = Date.now() - lastRefillEndTime;
                                const bufferConsumed = bufferAtRefillEnd - bufferAhead;
                                const refillFloor = Math.min(15, Math.max(4, Math.floor(maxCapacity * 0.5)));
                                const isBufferFullAndPaused = video.paused && bufferAhead >= (maxCapacity - 3);

                                // Refill trigger (when not paused with full buffer):
                                // 1. Exactly 15s elapsed since last refill
                                // 2. Rapid consumption: buffer consumed >= refillFloor (e.g. 2x playback speed)
                                // 3. Safety floor: buffer dropped to <= refillFloor
                                if (!isBufferFullAndPaused && bufferAhead < maxCapacity && (timeSinceRefill >= 15000 || bufferConsumed >= refillFloor || bufferAhead <= refillFloor)) {
                                    isRefilling = true;
                                    if (window.__onStreamState) {
                                        window.__onStreamState('Streaming');
                                    }
                                }
                            }

                            if (!isRefilling) {
                                await new Promise(r => setTimeout(r, 200));
                                continue;
                            }
                        }

                        const { done, value } = await reader.read();
                        if (done) {
                            const bufferedEnd = sourceBuffer.buffered.length > 0
                                ? currentSeekTime + sourceBuffer.buffered.end(sourceBuffer.buffered.length - 1)
                                : currentSeekTime + (video.currentTime || 0);
                            const isPremature = !signal.aborted && DURATION > 0 && (bufferedEnd < DURATION - 5);
                            if (isPremature) {
                                console.warn(`Stream connection closed prematurely at buffered end ${bufferedEnd.toFixed(1)}s (total ${DURATION}s). Marked for auto-reconnect.`);
                                streamDisconnected = true;
                            } else if (!signal.aborted) {
                                streamFinished = true;
                                tryEndOfStream();
                            }
                            break;
                        }

                        if (window.__onStreamChunk && value) {
                            window.__onStreamChunk(value.byteLength);
                        }

                        queue.push(value);
                        if (!isAppending) processQueue();
                    }
                    if (window.__onStreamState) window.__onStreamState('Idle');
                } catch (e) {
                    if (e.name !== 'AbortError') {
                        console.error('Fetch error:', e);
                        const currentPos = currentSeekTime + (video.currentTime || 0);
                        const isPremature = !signal.aborted && (DURATION <= 0 || (currentPos < DURATION - 5));
                        if (isPremature) {
                            console.warn(`Stream connection lost at ${currentPos.toFixed(1)}s due to network error. Marked for auto-reconnect.`);
                            streamDisconnected = true;
                        }
                    }
                } finally {
                    if (onUpdateEnd) {
                        try {
                            sourceBuffer.removeEventListener('updateend', onUpdateEnd);
                        } catch (e) {}
                    }
                }
            },

            attemptReconnect() {
                if (isReconnecting || (abortController && abortController.signal.aborted)) return;
                const now = Date.now();
                if (now - lastReconnectTime < 2500) return;
                lastReconnectTime = now;

                const absTime = getAbsoluteTime();
                if (DURATION > 0 && absTime >= DURATION - 5) {
                    streamDisconnected = false;
                    return;
                }

                console.log(`StreamEngine: Auto-reconnecting stream from ${absTime.toFixed(1)}s`);
                isReconnecting = true;
                streamDisconnected = false;
                const wasPlaying = !video.paused;
                this.loadVideo(absTime, 0, wasPlaying);
            },

            loadVideo(startTime, retryCount, autoPlay = true) {
                hideFormatError();
                streamDisconnected = false;
                isReconnecting = false;
                if (seekDebounceTimeout) {
                    clearTimeout(seekDebounceTimeout);
                    seekDebounceTimeout = null;
                }
                pendingSeekTime = startTime;
                retryCount = retryCount || 0;

                if (currentSubtitleIdx !== -1) {
                    SubtitleManager.updateOverlay();
                }

                if (abortController) abortController.abort();
                abortController = new AbortController();
                const signal = abortController.signal;

                // Reuse existing open MediaSource to prevent tearing down the audio device / decoder context
                if (currentMediaSource && currentMediaSource.readyState === 'open' && currentSourceBuffer) {
                    const doSeek = () => {
                        if (signal.aborted) return;
                        video.pause();
                        try {
                            currentSourceBuffer.abort();
                        } catch (e) {}

                        const startNewStream = () => {
                            if (signal.aborted) return;
                            currentSeekTime = startTime;
                            this.fetchAndAppend(currentSourceBuffer, startTime, signal, autoPlay);
                        };

                        if (currentSourceBuffer.buffered.length > 0) {
                            const onRemoved = () => {
                                currentSourceBuffer.removeEventListener('updateend', onRemoved);
                                if (signal.aborted) return;
                                startNewStream();
                            };
                            currentSourceBuffer.addEventListener('updateend', onRemoved);
                            try {
                                currentSourceBuffer.remove(0, 1000000);
                            } catch (e) {
                                currentSourceBuffer.removeEventListener('updateend', onRemoved);
                                startNewStream();
                            }
                        } else {
                            startNewStream();
                        }
                    };

                    if (currentSourceBuffer.updating) {
                        const onEnd = () => {
                            currentSourceBuffer.removeEventListener('updateend', onEnd);
                            if (signal.aborted) return;
                            doSeek();
                        };
                        currentSourceBuffer.addEventListener('updateend', onEnd);
                    } else {
                        doSeek();
                    }
                    if (autoPlay) {
                        playpause.innerHTML = svgPause;
                    }
                    return;
                }

                if (!MediaSource.isTypeSupported(codecStr)) {
                    console.error('Browser does not support codec via MSE:', codecStr);
                    showFormatError(`Your browser does not support this video format (${codecStr}).`);
                    return;
                }

                if (currentObjectUrl) URL.revokeObjectURL(currentObjectUrl);

                const ms = new MediaSource();
                currentMediaSource = ms;
                currentObjectUrl = URL.createObjectURL(ms);

                ms.addEventListener('sourceopen', () => {
                    if (signal.aborted) return;
                    if (ms.readyState !== 'open') {
                        console.error('MediaSource readyState is', ms.readyState, '- retrying');
                        if (retryCount < 3) {
                            setTimeout(() => StreamEngine.loadVideo(startTime, retryCount + 1, autoPlay), 100);
                        }
                        return;
                    }
                    const sb = ms.addSourceBuffer(codecStr);
                    currentSourceBuffer = sb;
                    currentSeekTime = startTime;
                    this.fetchAndAppend(sb, startTime, signal, autoPlay);
                });

                video.src = currentObjectUrl;
                if (autoPlay) {
                    playpause.innerHTML = svgPause;
                }
            },

            detach() {
                streamDisconnected = false;
                isReconnecting = false;
                if (seekDebounceTimeout) {
                    clearTimeout(seekDebounceTimeout);
                    seekDebounceTimeout = null;
                }
                pendingSeekTime = null;
                video.pause();
                video.src = '';
                video.removeAttribute('src');
                video.load();
                if (currentObjectUrl) {
                    URL.revokeObjectURL(currentObjectUrl);
                    currentObjectUrl = null;
                }
                if (abortController) {
                    abortController.abort();
                    abortController = null;
                }
                currentMediaSource = null;
                currentSourceBuffer = null;
            }
        };

        // =========================================================================
        // 5. Cast Receiver & Session Controller
        // =========================================================================
        const CastController = {
            isCasting: false,
            castSession: null,
            remotePlayer: null,
            remotePlayerController: null,
            startCastAbsoluteTime: 0,
            disconnectHandled: false,

            getPosition() {
                if (this.isCasting && this.remotePlayer && typeof this.remotePlayer.currentTime === 'number') {
                    return this.startCastAbsoluteTime + this.remotePlayer.currentTime;
                }
                return getAbsoluteTime();
            },

            getStreamUrl(castPosition) {
                let host = window.location.origin;
                if (window.location.hostname === 'localhost' || window.location.hostname === '127.0.0.1') {
                    if (SERVER_LAN_IP && SERVER_LAN_IP.length > 0) {
                        const portStr = window.location.port ? (':' + window.location.port) : '';
                        host = 'http://' + SERVER_LAN_IP + portStr;
                    } else {
                        let savedIp = localStorage.getItem('sratim_cast_ip');
                        if (!savedIp) {
                            savedIp = prompt('Casting from localhost requires your PC\'s local IP address on your Wi-Fi network (e.g. 192.168.1.100):', '');
                            if (savedIp) {
                                localStorage.setItem('sratim_cast_ip', savedIp.trim());
                            }
                        }
                        if (savedIp) {
                            const portStr = window.location.port ? (':' + window.location.port) : '';
                            host = 'http://' + savedIp.trim() + portStr;
                        }
                    }
                }
                let url = host + '/stream?' + MEDIA_QUERY + '&start=' + Math.floor(castPosition) + PLAY_TOKEN_PARAM;
                if (currentAudioIdx >= 0) {
                    url += '&audio=' + currentAudioIdx;
                }
                return url;
            },

            switchAudio() {
                const resumeTime = this.getPosition();
                this.startCastAbsoluteTime = resumeTime;
                const mediaUrl = this.getStreamUrl(resumeTime);
                const mediaInfo = new chrome.cast.media.MediaInfo(mediaUrl, 'video/mp4');
                mediaInfo.streamType = chrome.cast.media.StreamType.BUFFERED;
                mediaInfo.duration = DURATION;
                mediaInfo.metadata = new chrome.cast.media.GenericMediaMetadata();
                mediaInfo.metadata.title = MEDIA_TITLE;
                const request = new chrome.cast.media.LoadRequest(mediaInfo);
                request.currentTime = 0;
                this.castSession.loadMedia(request).catch(e => console.error("Cast audio switch failed:", e));
            },

            async start() {
                const castPosition = getAbsoluteTime();
                this.startCastAbsoluteTime = castPosition;

                if (window.cast && window.cast.framework) {
                    const castContext = cast.framework.CastContext.getInstance();
                    try {
                        await castContext.requestSession();
                        this.castSession = castContext.getCurrentSession();

                        const deviceName = (this.castSession.getCastDevice() && this.castSession.getCastDevice().friendlyName) || 'TV Device';
                        castingDeviceName.innerText = deviceName;
                        castingMediaTitle.innerText = MEDIA_TITLE;

                        const mediaUrl = this.getStreamUrl(castPosition);
                        const mediaInfo = new chrome.cast.media.MediaInfo(mediaUrl, 'video/mp4');
                        mediaInfo.streamType = chrome.cast.media.StreamType.BUFFERED;
                        mediaInfo.duration = DURATION;
                        mediaInfo.metadata = new chrome.cast.media.GenericMediaMetadata();
                        mediaInfo.metadata.title = MEDIA_TITLE;

                        const request = new chrome.cast.media.LoadRequest(mediaInfo);
                        request.currentTime = 0;
                        await this.castSession.loadMedia(request);

                        this.onConnected();
                        WatchTracker.sendEvent('start', castPosition);
                    } catch (e) {
                        console.error('Google Cast failed or cancelled:', e);
                        if (video.remote && typeof video.remote.prompt === 'function') {
                            video.remote.prompt().catch(err => console.log('Remote playback prompt cancelled:', err));
                        }
                    }
                } else if (video.remote && typeof video.remote.prompt === 'function') {
                    video.remote.prompt().catch(err => console.log('Remote playback prompt cancelled:', err));
                } else {
                    alert('Casting is not supported on this browser/device. Make sure you are using Chrome or Edge on the same Wi-Fi network as your TV.');
                }
            },

            stop() {
                const lastCastTime = this.getPosition();
                this.disconnectHandled = true;
                if (window.cast && window.cast.framework) {
                    const castContext = cast.framework.CastContext.getInstance();
                    castContext.endCurrentSession(true);
                }
                this.onDisconnected(lastCastTime);
                setTimeout(() => { this.disconnectHandled = false; }, 500);
            },

            onConnected() {
                this.isCasting = true;
                this.disconnectHandled = false;
                StreamEngine.detach();
                btnCast.classList.add('active');
                castingOverlay.classList.remove('hidden');
                UpNextManager.onCastStateChanged(true);
            },

            onDisconnected(resumeTime) {
                this.isCasting = false;
                btnCast.classList.remove('active');
                castingOverlay.classList.add('hidden');
                UpNextManager.onCastStateChanged(false);
                const targetTime = (typeof resumeTime === 'number') ? resumeTime : this.getPosition();
                StreamEngine.loadVideo(targetTime);
            },

            init() {
                btnCast.addEventListener('click', () => {
                    if (this.isCasting) {
                        this.stop();
                    } else {
                        this.start();
                    }
                });

                btnStopCast.addEventListener('click', () => this.stop());

                window.__onGCastApiAvailable = (isAvailable) => {
                    if (isAvailable && window.cast && window.cast.framework) {
                        const castContext = cast.framework.CastContext.getInstance();
                        castContext.setOptions({
                            receiverApplicationId: chrome.cast.media.DEFAULT_MEDIA_RECEIVER_APP_ID,
                            autoJoinPolicy: chrome.cast.AutoJoinPolicy.ORIGIN_SCOPED
                        });

                        this.remotePlayer = new cast.framework.RemotePlayer();
                        this.remotePlayerController = new cast.framework.RemotePlayerController(this.remotePlayer);

                        this.remotePlayerController.addEventListener(
                            cast.framework.RemotePlayerEventType.IS_CONNECTED_CHANGED,
                            () => {
                                if (this.remotePlayer.isConnected) {
                                    this.onConnected();
                                } else if (!this.disconnectHandled) {
                                    this.onDisconnected();
                                }
                            }
                        );

                        this.remotePlayerController.addEventListener(
                            cast.framework.RemotePlayerEventType.CURRENT_TIME_CHANGED,
                            () => {
                                if (this.isCasting && typeof this.remotePlayer.currentTime === 'number') {
                                    const actualTime = this.startCastAbsoluteTime + this.remotePlayer.currentTime;
                                    const percentage = (actualTime / DURATION) * 100;
                                    seekfill.style.width = percentage + '%';
                                    timeCurrent.innerText = formatTime(actualTime);
                                    if (Math.abs(actualTime - lastReportedPosition) >= 10) {
                                        lastReportedPosition = actualTime;
                                        WatchTracker.sendEvent('progress', actualTime);
                                    }
                                }
                            }
                        );

                        this.remotePlayerController.addEventListener(
                            cast.framework.RemotePlayerEventType.IS_PAUSED_CHANGED,
                            () => {
                                if (this.isCasting) {
                                    playpause.innerHTML = this.remotePlayer.isPaused ? svgPlay : svgPause;
                                }
                            }
                        );
                    }
                };
            }
        };

        // =========================================================================
        // 6. UI Controls & Keyboard Shortcuts
        // =========================================================================


        function initControls() {
            function togglePlayPause() {
                if (CastController.isCasting && CastController.remotePlayerController) {
                    CastController.remotePlayerController.playOrPause();
                } else {
                    if (video.paused) {
                        video.play();
                        playpause.innerHTML = svgPause;
                    } else {
                        video.pause();
                        playpause.innerHTML = svgPlay;
                    }
                }
            }

            video.addEventListener('play', () => {
                playpause.innerHTML = svgPause;
                UpNextManager.cancelCountdown();
                WatchTracker.sendEvent('start', getAbsoluteTime());
                if (streamDisconnected) {
                    const remainingBuffer = (currentSourceBuffer && currentSourceBuffer.buffered.length > 0)
                        ? (currentSourceBuffer.buffered.end(currentSourceBuffer.buffered.length - 1) - video.currentTime)
                        : 0;
                    if (remainingBuffer <= 10) {
                        StreamEngine.attemptReconnect();
                    }
                }
            });

            video.addEventListener('pause', () => {
                playpause.innerHTML = svgPlay;
            });

            const handleStreamStall = () => {
                if (streamDisconnected && !isReconnecting) {
                    StreamEngine.attemptReconnect();
                } else if (!isReconnecting && currentSourceBuffer) {
                    const remaining = (currentSourceBuffer.buffered.length > 0)
                        ? (currentSourceBuffer.buffered.end(currentSourceBuffer.buffered.length - 1) - video.currentTime)
                        : 0;
                    if (remaining <= 0.5) {
                        const absTime = getAbsoluteTime();
                        if (DURATION <= 0 || absTime < DURATION - 5) {
                            StreamEngine.attemptReconnect();
                        }
                    }
                }
            };
            video.addEventListener('waiting', handleStreamStall);
            video.addEventListener('stalled', handleStreamStall);

            setInterval(() => {
                if (streamDisconnected && !isReconnecting && !video.paused) {
                    const remainingBuffer = (currentSourceBuffer && currentSourceBuffer.buffered.length > 0)
                        ? (currentSourceBuffer.buffered.end(currentSourceBuffer.buffered.length - 1) - video.currentTime)
                        : 0;
                    if (remainingBuffer <= 4 || video.readyState < 3) {
                        StreamEngine.attemptReconnect();
                    }
                }
            }, 2000);



            video.addEventListener('seeked', () => {
                SubtitleManager.updateOverlay();
            });

            video.addEventListener('timeupdate', () => {
                const actualTime = getAbsoluteTime();
                const percentage = DURATION > 0 ? Math.min(100, Math.max(0, (actualTime / DURATION) * 100)) : 0;
                seekfill.style.width = percentage + '%';
                timeCurrent.innerText = formatTime(actualTime);
                SubtitleManager.updateOverlay();

                if (Math.abs(actualTime - lastReportedPosition) >= 10) {
                    lastReportedPosition = actualTime;
                    WatchTracker.sendEvent('progress', actualTime);
                }

                UpNextManager.onTimeUpdate(actualTime);

                if (streamDisconnected && !isReconnecting) {
                    const remainingBuffer = (currentSourceBuffer && currentSourceBuffer.buffered.length > 0)
                        ? (currentSourceBuffer.buffered.end(currentSourceBuffer.buffered.length - 1) - video.currentTime)
                        : 0;
                    if (remainingBuffer <= 4) {
                        StreamEngine.attemptReconnect();
                    }
                }
            });

            playpause.addEventListener('click', (e) => {
                e.stopPropagation();
                togglePlayPause();
            });

            seekbar.addEventListener('click', (e) => {
                ResumeToast.hide();
                const rect = seekbar.getBoundingClientRect();
                const percentage = (e.clientX - rect.left) / rect.width;
                const seekTo = Math.max(0, Math.floor(percentage * DURATION));
                WatchTracker.sendEvent('seek', seekTo);

                if (CastController.isCasting && CastController.castSession) {
                    CastController.startCastAbsoluteTime = seekTo;
                    seekfill.style.width = (percentage * 100) + '%';
                    timeCurrent.innerText = formatTime(seekTo);
                    const mediaUrl = CastController.getStreamUrl(seekTo);
                    const mediaInfo = new chrome.cast.media.MediaInfo(mediaUrl, 'video/mp4');
                    mediaInfo.streamType = chrome.cast.media.StreamType.BUFFERED;
                    mediaInfo.duration = DURATION;
                    mediaInfo.metadata = new chrome.cast.media.GenericMediaMetadata();
                    mediaInfo.metadata.title = MEDIA_TITLE;
                    const request = new chrome.cast.media.LoadRequest(mediaInfo);
                    request.currentTime = 0;
                    CastController.castSession.loadMedia(request).catch(err => console.error("Cast seek failed:", err));
                } else {
                    seekfill.style.width = (percentage * 100) + '%';
                    timeCurrent.innerText = formatTime(seekTo);
                    StreamEngine.seek(seekTo);
                }
            });

            btnFullscreen.addEventListener('click', () => {
                if (!document.fullscreenElement) {
                    playerWrapper.requestFullscreen().catch(err => console.error(err));
                } else {
                    document.exitFullscreen();
                }
            });

            document.addEventListener('fullscreenchange', () => {
                if (document.fullscreenElement) {
                    btnFullscreen.innerHTML = svgExitFullscreen;
                } else {
                    btnFullscreen.innerHTML = svgFullscreen;
                }
            });

            let isNavigatingBack = false;

            function executeNavigation() {
                if (isNavigatingBack) return;
                isNavigatingBack = true;

                try {
                    if (video && !video.paused) {
                        video.pause();
                    }
                    if (abortController) {
                        abortController.abort();
                    }
                } catch (_) {}

                const targetUrl = (RETURN_URL && RETURN_URL !== '/' && RETURN_URL !== '')
                    ? RETURN_URL
                    : (document.referrer && document.referrer.includes(window.location.host) && !document.referrer.includes('/player'))
                        ? document.referrer
                        : (RETURN_URL || '/');

                try {
                    window.location.assign(targetUrl);
                } catch (_) {
                    window.location.href = targetUrl;
                }

                // Resilient fallback in case browser delayed navigation during transitions
                setTimeout(() => {
                    try {
                        window.location.href = targetUrl;
                    } catch (_) {}
                }, 100);
            }

            async function handleBack() {
                try {
                    WatchTracker.sendEvent('stop', getAbsoluteTime());
                } catch (e) {
                    console.warn('WatchTracker sendEvent error:', e);
                }

                if (document.fullscreenElement) {
                    let navigated = false;
                    const finish = () => {
                        if (!navigated) {
                            navigated = true;
                            executeNavigation();
                        }
                    };

                    // Safety timeout: never let exitFullscreen hang navigation longer than 150ms
                    const timer = setTimeout(finish, 150);

                    try {
                        await document.exitFullscreen();
                    } catch (_) {
                    } finally {
                        clearTimeout(timer);
                        finish();
                    }
                } else {
                    executeNavigation();
                }
            }

            if (btnBack) {
                btnBack.addEventListener('click', (e) => {
                    e.stopPropagation();
                    e.preventDefault();
                    handleBack();
                });
                btnBack.addEventListener('pointerdown', (e) => {
                    e.stopPropagation();
                });
            }

            // Inactivity & auto-hide handling
            let inactivityTimeout = null;
            function resetInactivityTimer() {
                if (topBar) topBar.classList.remove('inactive');
                if (controls) controls.classList.remove('inactive');
                playerWrapper.classList.remove('hide-cursor');
                if (inactivityTimeout) {
                    clearTimeout(inactivityTimeout);
                    inactivityTimeout = null;
                }
                if (!video.paused && !video.ended && !CastController.isCasting) {
                    inactivityTimeout = setTimeout(() => {
                        if (!audioMenu.classList.contains('hidden') ||
                            !subtitlesMenu.classList.contains('hidden') ||
                            (upNextCard && (upNextCard.matches(':hover') || upNextCard.contains(document.activeElement)))) {
                            return;
                        }
                        if (topBar) topBar.classList.add('inactive');
                        if (controls) controls.classList.add('inactive');
                        playerWrapper.classList.add('hide-cursor');
                    }, 3000);
                }
            }

            playerWrapper.addEventListener('mousemove', resetInactivityTimer);
            playerWrapper.addEventListener('pointerdown', resetInactivityTimer);
            if (topBar) {
                topBar.addEventListener('mouseenter', () => {
                    if (topBar) topBar.classList.remove('inactive');
                    if (controls) controls.classList.remove('inactive');
                    playerWrapper.classList.remove('hide-cursor');
                    if (inactivityTimeout) {
                        clearTimeout(inactivityTimeout);
                        inactivityTimeout = null;
                    }
                });
                topBar.addEventListener('mousemove', (e) => {
                    e.stopPropagation();
                    if (topBar) topBar.classList.remove('inactive');
                    if (controls) controls.classList.remove('inactive');
                    playerWrapper.classList.remove('hide-cursor');
                    if (inactivityTimeout) {
                        clearTimeout(inactivityTimeout);
                        inactivityTimeout = null;
                    }
                });
                topBar.addEventListener('mouseleave', resetInactivityTimer);
            }
            if (controls) {
                controls.addEventListener('mouseenter', () => {
                    if (topBar) topBar.classList.remove('inactive');
                    if (controls) controls.classList.remove('inactive');
                    playerWrapper.classList.remove('hide-cursor');
                    if (inactivityTimeout) {
                        clearTimeout(inactivityTimeout);
                        inactivityTimeout = null;
                    }
                });
                controls.addEventListener('mousemove', (e) => {
                    e.stopPropagation();
                    if (topBar) topBar.classList.remove('inactive');
                    if (controls) controls.classList.remove('inactive');
                    playerWrapper.classList.remove('hide-cursor');
                    if (inactivityTimeout) {
                        clearTimeout(inactivityTimeout);
                        inactivityTimeout = null;
                    }
                });
                controls.addEventListener('mouseleave', resetInactivityTimer);
            }
            video.addEventListener('play', resetInactivityTimer);
            video.addEventListener('pause', () => {
                if (topBar) topBar.classList.remove('inactive');
                if (controls) controls.classList.remove('inactive');
                playerWrapper.classList.remove('hide-cursor');
                if (inactivityTimeout) {
                    clearTimeout(inactivityTimeout);
                    inactivityTimeout = null;
                }
            });

            video.addEventListener('ended', () => {
                if (inactivityTimeout) {
                    clearTimeout(inactivityTimeout);
                    inactivityTimeout = null;
                }
                UpNextManager.onEnded();
            });

            playerWrapper.addEventListener('click', (e) => {
                if (e.target.closest('#controls') ||
                    e.target.closest('#player-top-bar') ||
                    e.target.closest('#resume-toast') ||
                    e.target.closest('#up-next-card') ||
                    e.target.closest('#audio-menu') ||
                    e.target.closest('#subtitles-menu') ||
                    e.target.closest('#casting-overlay') ||
                    e.target.closest('#error-overlay') ||
                    e.target.closest('.stats-panel')) {
                    return;
                }
                togglePlayPause();
            });

            playerWrapper.addEventListener('dblclick', (e) => {
                if (e.target.closest('#controls') ||
                    e.target.closest('#player-top-bar') ||
                    e.target.closest('#resume-toast') ||
                    e.target.closest('#up-next-card') ||
                    e.target.closest('#audio-menu') ||
                    e.target.closest('#subtitles-menu')) {
                    return;
                }
                e.preventDefault();
                if (!document.fullscreenElement) {
                    playerWrapper.requestFullscreen().catch(err => console.error(err));
                } else {
                    document.exitFullscreen();
                }
            });

            document.addEventListener('keydown', (e) => {
                if (e.target.tagName === 'INPUT' || e.target.tagName === 'TEXTAREA') return;

                if (e.key === 'Backspace') {
                    e.preventDefault();
                    handleBack();
                } else if (e.key === 'Escape' && !document.fullscreenElement) {
                    if (typeof SysadminStats !== 'undefined' && SysadminStats.isOpen) return;
                    if (typeof audioMenu !== 'undefined' && !audioMenu.classList.contains('hidden')) {
                        audioMenu.classList.add('hidden');
                        return;
                    }
                    if (typeof subtitlesMenu !== 'undefined' && !subtitlesMenu.classList.contains('hidden')) {
                        subtitlesMenu.classList.add('hidden');
                        return;
                    }
                    if (upNextCard && !upNextCard.classList.contains('hidden')) {
                        UpNextManager.dismiss();
                        return;
                    }
                    e.preventDefault();
                    handleBack();
                } else if (e.shiftKey && (e.key === 'N' || e.key === 'n')) {
                    if (NEXT_EPISODE) {
                        e.preventDefault();
                        UpNextManager.advanceToNext();
                    }
                } else if (e.key === 'ArrowRight' || e.key === 'ArrowLeft') {
                    e.preventDefault();
                    const delta = e.key === 'ArrowRight' ? 10 : -10;
                    const baseTime = pendingSeekTime !== null ? pendingSeekTime : getAbsoluteTime();
                    const upper = DURATION > 0 ? DURATION : Number.MAX_SAFE_INTEGER;
                    const seekTo = Math.max(0, Math.min(upper, Math.floor(baseTime + delta)));
                    ResumeToast.hide();
                    pendingSeekTime = seekTo;
                    seekfill.style.width = (DURATION > 0 ? Math.min(100, (seekTo / DURATION) * 100) : 0) + '%';
                    timeCurrent.innerText = formatTime(seekTo);
                    WatchTracker.sendEvent('seek', seekTo);

                    if (CastController.isCasting && CastController.castSession) {
                        CastController.startCastAbsoluteTime = seekTo;
                        const mediaUrl = CastController.getStreamUrl(seekTo);
                        const mediaInfo = new chrome.cast.media.MediaInfo(mediaUrl, 'video/mp4');
                        mediaInfo.streamType = chrome.cast.media.StreamType.BUFFERED;
                        mediaInfo.duration = DURATION;
                        mediaInfo.metadata = new chrome.cast.media.GenericMediaMetadata();
                        mediaInfo.metadata.title = MEDIA_TITLE;
                        const request = new chrome.cast.media.LoadRequest(mediaInfo);
                        request.currentTime = 0;
                        CastController.castSession.loadMedia(request).catch(err => console.error("Cast seek failed:", err));
                        pendingSeekTime = null;
                    } else {
                        StreamEngine.seekDebounced(seekTo);
                    }
                } else if (e.key === ' ') {
                    e.preventDefault();
                    togglePlayPause();
                } else if (e.key === 'f' || e.key === 'F') {
                    if (!document.fullscreenElement) {
                        playerWrapper.requestFullscreen().catch(err => console.error(err));
                    } else {
                        document.exitFullscreen();
                    }
                }
            });

            let stopSent = false;
            const handleStop = () => {
                if (stopSent || UpNextManager.isAdvancing) return;
                stopSent = true;
                WatchTracker.sendEvent('stop', getAbsoluteTime());
            };
            window.addEventListener('beforeunload', handleStop);
            window.addEventListener('pagehide', handleStop);
        }

        // =========================================================================
        // 7. Player Bootstrap
        // =========================================================================
        SubtitleManager.initUI();
        AudioManager.initUI();
        CastController.init();
        ResumeToast.init();
        UpNextManager.init();
        initControls();

        // Auto-select Forced subtitle track if available
        if (SUBTITLE_TRACKS && SUBTITLE_TRACKS.length > 0) {
            const forcedTrack = SUBTITLE_TRACKS.find(t => (t.label && t.label.toLowerCase().includes('forced')));
            if (forcedTrack) {
                SubtitleManager.setTrack(forcedTrack.id);
            }
        }

        StreamEngine.loadVideo(START_POSITION);
        if (START_POSITION > 0) {
            ResumeToast.show(START_POSITION);
        }
