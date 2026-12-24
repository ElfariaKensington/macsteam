// Runtime Steam UI web patches executed in SharedJSContext via CDP.
// Uses Steam's live runtime stores, SteamClient IPC, LocalizationManager, and DOM
// instead of patching steamui/ files or parsing minified JS/CSS bundles.
(() => {
    'use strict';

    const STYLE_ID = 'macsteam-web-patches-style';
    const HIDE_ATTR = 'data-macsteam-hide';
    const CLOUD_ERROR_DISPLAY_STATUSES = new Set([34, 35]); // CloudOutOfSync, CloudSyncFailed
    const CLOUD_ERROR_NOTIF_TYPES = new Set([15, 16]);      // CloudSyncFailure, CloudSyncConflict

    function localize(key, fallback) {
        try {
            if (typeof window.LocalizationManager?.LocalizeString === 'function') {
                const value = window.LocalizationManager.LocalizeString(key);
                if (typeof value === 'string' && value.length > 0 && value !== key) {
                    return value;
                }
            }
        } catch (_) {}
        return fallback;
    }

    function normalizeText(value) {
        return String(value || '')
            .replace(/<\d+>|<\/\d+>/g, '')
            .replace(/\s+/g, ' ')
            .trim();
    }

    function buildTemplateMatcher(template) {
        const clean = normalizeText(template);
        if (!clean) return null;
        const idx = clean.indexOf('%1$s');
        if (idx < 0) {
            return (text) => text === clean || text.startsWith(clean);
        }
        const prefix = clean.slice(0, idx).trim();
        const suffix = clean.slice(idx + 4).trim();
        return (text) => {
            if (prefix && !text.startsWith(prefix)) return false;
            if (suffix && !text.includes(suffix)) return false;
            return Boolean(prefix || suffix);
        };
    }

    function getStrings() {
        const inShared = localize('#AppDetails_InSharedLibrary', 'From the library of %1$s');
        const sharedPreferred = localize('#AppDetails_SharedPreferred', 'Shared from your Steam Family member %1$s');
        const oldSharingWarning = normalizeText(
            localize(
                '#FamilyGroup_OldSharingWarning',
                'This legacy library sharing feature will be retired in early 2025. Create or join a <1>Steam Family</1> to keep sharing your games.'
            )
        );
        const whatsNewTitle = normalizeText(localize('#LibraryHome_NewUpdates', "What's New"));
        const whatsNewEmpty = normalizeText(
            localize('#LibraryHome_WhatsNew_Empty', "Here you'll find news and updates for your friends, library, and Steam.")
        );
        const recentGames = normalizeText(localize('#LibraryHome_RecentGames', 'Recent Games'));
        const allGames = normalizeText(localize('#LibraryHome_AllGames', 'All Games'));
        const cloudStatusTitle = normalizeText(localize('#AppDetails_SectionTitle_CloudStatus', 'Cloud Status'));
        const steamCloudSection = normalizeText(localize('#AppProperties_SteamCloudSection', 'Steam Cloud'));

        const cloudErrorLabels = new Set();
        for (const [key, fallback] of [
            ['#AppDetails_CloudStatus_OutOfSync', 'Out of sync'],
            ['#AppDetails_CloudStatus_SyncFailed', 'Unable to sync'],
            ['#AppDetails_CloudStatus_Conflict', 'File conflict'],
            ['#AppDetails_CloudStatus_Pending', 'Cloud sync pending'],
            ['#AppDetails_CloudStatus_UnableToSync', 'Unable to sync'],
        ]) {
            const label = normalizeText(localize(key, fallback));
            if (label && !label.startsWith('#')) cloudErrorLabels.add(label);
        }

        return {
            matchInShared: buildTemplateMatcher(inShared),
            matchSharedPreferred: buildTemplateMatcher(sharedPreferred),
            oldSharingWarning,
            whatsNewTitle,
            whatsNewEmpty,
            recentGames,
            allGames,
            cloudStatusTitle,
            steamCloudSection,
            cloudErrorLabels: Array.from(cloudErrorLabels),
        };
    }

    function isCloudErrorNotif(notif) {
        return Boolean(notif && CLOUD_ERROR_NOTIF_TYPES.has(Number(notif.eType)));
    }

    function isPropertiesPopup(popup) {
        const name = String(popup?.m_strName || '');
        if (/properties/i.test(name)) return true;
        try {
            const href = String(popup?.window?.location?.href || '');
            if (href.includes('createflags=4114')) return true;
        } catch (_) {}
        return false;
    }

    function filterInPlace(arr, pred) {
        if (!Array.isArray(arr)) return false;
        let removed = false;
        for (let i = arr.length - 1; i >= 0; i--) {
            if (!pred(arr[i])) {
                arr.splice(i, 1);
                removed = true;
            }
        }
        return removed;
    }

    function ensureState() {
        if (window.__macsteamWebPatches && window.__macsteamWebPatches.__version === 1) {
            return window.__macsteamWebPatches;
        }

        const state = {
            __version: 1,
            hideWhatsNew: false,
            hideCloudErrors: false,
            overviewPatched: false,
            notifPatched: false,
            gameActionPatched: false,
            popupHooked: false,
            attachedDocs: new WeakSet(),
            docs: new Set(),
            scheduledDocs: new WeakSet(),
        };

        function ensureStyle(doc) {
            if (!doc || !doc.head) return;
            if (doc.getElementById(STYLE_ID)) return;
            const style = doc.createElement('style');
            style.id = STYLE_ID;
            style.textContent = `[${HIDE_ATTR}]{display:none!important;}`;
            doc.head.appendChild(style);
        }

        function setHidden(el, reason) {
            if (!el || typeof el.setAttribute !== 'function') return;
            if (el.getAttribute(HIDE_ATTR) !== reason) {
                el.setAttribute(HIDE_ATTR, reason);
            }
        }

        function clearHiddenReason(doc, reason) {
            if (!doc || typeof doc.querySelectorAll !== 'function') return;
            const selector = `[${HIDE_ATTR}="${reason}"]`;
            for (const el of doc.querySelectorAll(selector)) {
                el.removeAttribute(HIDE_ATTR);
            }
        }

        function findSharedRowTarget(el, maxTextLen) {
            let cur = el;
            for (let depth = 0; depth < 4 && cur; depth++) {
                const cls = String(cur.className || '');
                const text = normalizeText(cur.textContent);
                if (text.length > maxTextLen) break;
                if (/\bPanel\b/.test(cls)) return cur;
                cur = cur.parentElement;
            }
            return el;
        }

        function findWhatsNewContainer(el, strings) {
            let target = el;
            let cur = el.parentElement;
            for (let depth = 0; depth < 6 && cur; depth++) {
                if (cur.tagName === 'BODY' || cur.tagName === 'HTML') break;
                const text = normalizeText(cur.textContent);
                if (
                    (strings.recentGames && text.includes(strings.recentGames)) ||
                    (strings.allGames && text.includes(strings.allGames))
                ) {
                    break;
                }
                if (cur.children && cur.children.length > 8) break;
                if (typeof cur.getBoundingClientRect === 'function') {
                    const rect = cur.getBoundingClientRect();
                    if (rect && rect.height > 900) break;
                }
                const win = cur.ownerDocument?.defaultView || window;
                if (typeof win.getComputedStyle === 'function') {
                    const oy = win.getComputedStyle(cur).overflowY;
                    if (oy === 'auto' || oy === 'scroll') break;
                }
                target = cur;
                cur = cur.parentElement;
            }
            return target;
        }

        function findCloudPlayBarWrapper(el, cloudTitle) {
            // Steam's PlayBar Cloud column wraps the visible item plus invisible width
            // placeholders, all carrying the same Cloud Status label under one parent div.
            let item = el;
            let cur = el.parentElement;
            for (let depth = 0; depth < 5 && cur; depth++) {
                if (cur.tagName === 'BODY' || cur.tagName === 'HTML') break;
                const kids = Array.from(cur.children || []);
                if (kids.length >= 2) {
                    let matchingKids = 0;
                    for (const kid of kids) {
                        if (normalizeText(kid.textContent).includes(cloudTitle)) {
                            matchingKids++;
                        }
                    }
                    if (matchingKids >= 2 && matchingKids === kids.length) {
                        return cur;
                    }
                }
                if (normalizeText(cur.textContent).length <= 160) {
                    item = cur;
                }
                cur = cur.parentElement;
            }
            return item;
        }

        function hasCloudErrorText(text, strings) {
            for (const label of strings.cloudErrorLabels) {
                if (text.includes(label)) return true;
            }
            return false;
        }

        function scanDocument(doc, allowSharedRowHide) {
            if (!doc || !doc.body) return;
            ensureStyle(doc);

            const strings = getStrings();

            if (!state.hideWhatsNew) {
                clearHiddenReason(doc, 'whats-new');
            }
            if (!state.hideCloudErrors) {
                clearHiddenReason(doc, 'cloud-error');
            }

            const elements = doc.querySelectorAll('div, span, p, h1, h2, h3, button');
            for (const el of elements) {
                const rawText = el.textContent;
                if (!rawText) continue;
                const text = normalizeText(rawText);
                if (!text || text.length > 320) continue;

                // 1. Shared library owner row & legacy sharing notice (never inside Properties).
                if (allowSharedRowHide) {
                    if (
                        text.length <= 160 &&
                        ((strings.matchInShared && strings.matchInShared(text)) ||
                            (strings.matchSharedPreferred && strings.matchSharedPreferred(text)))
                    ) {
                        const target = findSharedRowTarget(el, 220);
                        setHidden(target, 'shared-library');
                        continue;
                    }
                    if (
                        strings.oldSharingWarning &&
                        text.includes(strings.oldSharingWarning) &&
                        text.length <= strings.oldSharingWarning.length + 60
                    ) {
                        const target = findSharedRowTarget(el, strings.oldSharingWarning.length + 80);
                        setHidden(target, 'old-sharing-warning');
                        continue;
                    }
                }

                // 2. What's New shelf (only when HideWhatsNew is enabled).
                if (state.hideWhatsNew) {
                    if (
                        (strings.whatsNewTitle && text === strings.whatsNewTitle && el.children.length <= 2) ||
                        (strings.whatsNewEmpty && text === strings.whatsNewEmpty && el.children.length <= 2)
                    ) {
                        const container = findWhatsNewContainer(el, strings);
                        setHidden(container, 'whats-new');
                        continue;
                    }
                }

                // 3. PlayBar Cloud Status error column & Gamepad Cloud sync problem row.
                if (state.hideCloudErrors) {
                    if (
                        strings.cloudStatusTitle &&
                        text.includes(strings.cloudStatusTitle) &&
                        text.length <= 140 &&
                        hasCloudErrorText(text, strings)
                    ) {
                        const wrapper = findCloudPlayBarWrapper(el, strings.cloudStatusTitle);
                        setHidden(wrapper, 'cloud-error');
                        continue;
                    }
                    if (
                        strings.steamCloudSection &&
                        text.startsWith(strings.steamCloudSection) &&
                        text.length <= 140 &&
                        hasCloudErrorText(text, strings)
                    ) {
                        const row = findSharedRowTarget(el, 160);
                        setHidden(row, 'cloud-error');
                        continue;
                    }
                }
            }
        }

        function scheduleScan(doc, allowSharedRowHide) {
            if (!doc || state.scheduledDocs.has(doc)) return;
            state.scheduledDocs.add(doc);
            const run = () => {
                state.scheduledDocs.delete(doc);
                try {
                    scanDocument(doc, allowSharedRowHide);
                } catch (_) {}
            };
            const win = doc.defaultView || window;
            if (typeof win.requestAnimationFrame === 'function') {
                win.requestAnimationFrame(run);
            } else {
                setTimeout(run, 16);
            }
        }

        function attachDocument(doc, allowSharedRowHide) {
            if (!doc || !doc.body) return;
            const entry = { doc, allowSharedRowHide };
            if (!state.attachedDocs.has(doc)) {
                state.attachedDocs.add(doc);
                state.docs.add(entry);
                const Observer = doc.defaultView?.MutationObserver || window.MutationObserver;
                if (typeof Observer === 'function') {
                    const observer = new Observer(() => scheduleScan(doc, allowSharedRowHide));
                    observer.observe(doc.body, { childList: true, subtree: true, characterData: true });
                }
            }
            scanDocument(doc, allowSharedRowHide);
        }

        function attachPopup(popup) {
            const doc = popup?.window?.document;
            if (!doc) return;
            const allowSharedRowHide = !isPropertiesPopup(popup);
            if (doc.body) {
                attachDocument(doc, allowSharedRowHide);
            } else if (typeof doc.addEventListener === 'function') {
                doc.addEventListener('DOMContentLoaded', () => attachDocument(doc, allowSharedRowHide), { once: true });
            }
        }

        function hookPopups() {
            const pm = window.g_PopupManager;
            if (pm && typeof pm.GetPopups === 'function') {
                for (const popup of Array.from(pm.GetPopups() || [])) {
                    attachPopup(popup);
                }
                if (!state.popupHooked && typeof pm.AddPopupCreatedCallback === 'function') {
                    state.popupHooked = true;
                    pm.AddPopupCreatedCallback((popup) => attachPopup(popup));
                }
            } else if (typeof document !== 'undefined' && document.body) {
                attachDocument(document, true);
            }
        }

        function hookOverviewDisplayStatus() {
            if (state.overviewPatched) return;
            const apps = window.appStore?.allApps;
            if (!Array.isArray(apps) || apps.length === 0) return;
            const proto = Object.getPrototypeOf(apps[0]);
            if (!proto) return;
            const desc = Object.getOwnPropertyDescriptor(proto, 'display_status');
            if (!desc || typeof desc.get !== 'function' || !desc.configurable) return;
            const origGet = desc.get;
            Object.defineProperty(proto, 'display_status', {
                configurable: true,
                enumerable: desc.enumerable,
                get() {
                    const raw = origGet.call(this);
                    if (state.hideCloudErrors && CLOUD_ERROR_DISPLAY_STATUSES.has(raw)) {
                        const installed = Boolean(this.installed || this.most_available_per_client_data?.installed);
                        return installed ? 11 : 9;
                    }
                    return raw;
                },
            });
            state.overviewPatched = true;
        }

        function purgeCloudNotifications() {
            const ns = window.NotificationStore;
            if (!ns || !state.hideCloudErrors) return;
            const keep = (item) => !isCloudErrorNotif(item);
            const trayChanged = filterInPlace(ns.m_rgNotificationTray, keep);
            filterInPlace(ns.m_rgNotificationToasts, keep);
            filterInPlace(ns.m_rgPendingToasts, keep);
            if (trayChanged && typeof ns.m_cbkNotificationTray?.Dispatch === 'function') {
                try {
                    ns.m_cbkNotificationTray.Dispatch(ns.m_rgNotificationTray);
                } catch (_) {}
            }
        }

        function hookNotifications() {
            if (state.notifPatched) return;
            const ns = window.NotificationStore;
            if (!ns) return;

            if (typeof ns.BShowToast === 'function') {
                const orig = ns.BShowToast.bind(ns);
                ns.BShowToast = function (notif, ...rest) {
                    if (state.hideCloudErrors && isCloudErrorNotif(notif)) return false;
                    return orig(notif, ...rest);
                };
            }
            if (typeof ns.OnNewNotificationReceived === 'function') {
                const orig = ns.OnNewNotificationReceived.bind(ns);
                ns.OnNewNotificationReceived = function (notif, ...rest) {
                    if (state.hideCloudErrors && isCloudErrorNotif(notif)) {
                        purgeCloudNotifications();
                        return;
                    }
                    return orig(notif, ...rest);
                };
            }
            if (typeof ns.GetNotificationsInTray === 'function') {
                const orig = ns.GetNotificationsInTray.bind(ns);
                ns.GetNotificationsInTray = function (...rest) {
                    const items = orig(...rest);
                    if (!state.hideCloudErrors || !Array.isArray(items)) return items;
                    return items.filter((item) => !isCloudErrorNotif(item));
                };
            }
            if (typeof ns.GetCurrentToastNotification === 'function') {
                const orig = ns.GetCurrentToastNotification.bind(ns);
                ns.GetCurrentToastNotification = function (...rest) {
                    const current = orig(...rest);
                    if (state.hideCloudErrors && isCloudErrorNotif(current)) return null;
                    return current;
                };
            }
            if (typeof ns.DispatchNextToast === 'function') {
                const orig = ns.DispatchNextToast.bind(ns);
                ns.DispatchNextToast = function (...rest) {
                    if (state.hideCloudErrors) purgeCloudNotifications();
                    return orig(...rest);
                };
            }
            if (ns.m_cbkNotificationTray && typeof ns.m_cbkNotificationTray.Dispatch === 'function') {
                const cbk = ns.m_cbkNotificationTray;
                const origDispatch = cbk.Dispatch.bind(cbk);
                cbk.Dispatch = function (tray, ...rest) {
                    if (state.hideCloudErrors && Array.isArray(tray)) {
                        filterInPlace(tray, (item) => !isCloudErrorNotif(item));
                    }
                    return origDispatch(tray, ...rest);
                };
            }
            state.notifPatched = true;
        }

        function hookGameActionCloudContinue() {
            if (state.gameActionPatched) return;
            const apps = window.SteamClient?.Apps;
            if (!apps || typeof apps.RegisterForGameActionUserRequest !== 'function' ||
                typeof apps.ContinueGameAction !== 'function') {
                return;
            }
            apps.RegisterForGameActionUserRequest((gameActionID, _gameID, taskName, taskDetails) => {
                if (!state.hideCloudErrors) return;
                if (taskName !== 'SynchronizingCloud' && taskName !== 'SynchronizingControllerConfig') return;
                if (taskDetails === 'cloudconflict' || taskDetails === 'syncfailed') {
                    apps.ContinueGameAction(gameActionID, 'IgnoreCloud');
                } else if (taskDetails === 'pendingcloudsessions') {
                    apps.ContinueGameAction(gameActionID, 'IgnorePendingCloudSessions');
                }
            });
            state.gameActionPatched = true;
        }

        state.configure = function (cfg) {
            state.hideWhatsNew = Boolean(cfg && cfg.hideWhatsNew);
            state.hideCloudErrors = Boolean(cfg && cfg.hideCloudErrors);

            hookOverviewDisplayStatus();
            hookNotifications();
            hookGameActionCloudContinue();
            hookPopups();

            if (state.hideCloudErrors) {
                purgeCloudNotifications();
            }

            for (const entry of Array.from(state.docs)) {
                try {
                    if (entry.doc.defaultView && entry.doc.defaultView.closed) {
                        state.docs.delete(entry);
                        continue;
                    }
                    scanDocument(entry.doc, entry.allowSharedRowHide);
                } catch (_) {
                    state.docs.delete(entry);
                }
            }

            const ready = state.overviewPatched && state.notifPatched && state.gameActionPatched && state.docs.size > 0;
            return {
                status: ready ? 'installed' : 'pending',
                hideWhatsNew: state.hideWhatsNew,
                hideCloudErrors: state.hideCloudErrors,
                overviewPatched: state.overviewPatched,
                notifPatched: state.notifPatched,
                gameActionPatched: state.gameActionPatched,
                docsAttached: state.docs.size,
            };
        };

        window.__macsteamWebPatches = state;
        return state;
    }

    ensureState();
})();
