#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const scriptPath = path.resolve(__dirname, '../../macsteam-app/Sources/MacsteamApp/Resources/steamui-patches.js');
const source = fs.readFileSync(scriptPath, 'utf8');

class FakeElement {
    constructor(tagName, doc, className = '', text = '') {
        this.tagName = tagName.toUpperCase();
        this.ownerDocument = doc;
        this.className = className;
        this.children = [];
        this.parentElement = null;
        this.attributes = new Map();
        this._text = text;
        this.id = '';
    }
    appendChild(child) {
        child.parentElement = this;
        this.children.push(child);
        return child;
    }
    setAttribute(name, value) {
        this.attributes.set(name, String(value));
        if (name === 'id') this.id = String(value);
    }
    getAttribute(name) {
        return this.attributes.has(name) ? this.attributes.get(name) : null;
    }
    removeAttribute(name) {
        this.attributes.delete(name);
    }
    get textContent() {
        if (this.children.length === 0) return this._text;
        return this._text + this.children.map(c => c.textContent).join('');
    }
    set textContent(v) {
        this._text = String(v);
        this.children = [];
    }
    getBoundingClientRect() {
        return { width: 400, height: 120 };
    }
    matchesSelector(sel) {
        const attrEq = /^\[([^=\]]+)="([^"]*)"\]$/.exec(sel);
        if (attrEq) return this.getAttribute(attrEq[1]) === attrEq[2];
        const tags = sel.split(',').map(s => s.trim().toUpperCase());
        return tags.includes(this.tagName);
    }
    querySelectorAll(sel) {
        const out = [];
        const walk = (node) => {
            for (const kid of node.children) {
                if (kid.matchesSelector(sel)) out.push(kid);
                walk(kid);
            }
        };
        walk(this);
        return out;
    }
    getElementById(id) {
        if (this.id === id) return this;
        for (const kid of this.children) {
            const hit = kid.getElementById(id);
            if (hit) return hit;
        }
        return null;
    }
}

function makeDoc(href = 'about:blank?createflags=18') {
    const doc = {
        defaultView: null,
        createElement(tag) { return new FakeElement(tag, doc); },
        querySelectorAll(sel) { return doc.root.querySelectorAll(sel); },
        getElementById(id) { return doc.root.getElementById(id); },
    };
    doc.root = new FakeElement('html', doc);
    doc.head = doc.root.appendChild(new FakeElement('head', doc));
    doc.body = doc.root.appendChild(new FakeElement('body', doc));
    const observers = [];
    doc.defaultView = {
        closed: false,
        location: { href },
        requestAnimationFrame(fn) { fn(); },
        getComputedStyle() { return { overflowY: 'visible' }; },
        MutationObserver: class {
            constructor(cb) { this.cb = cb; observers.push(this); }
            observe() {}
        },
        _triggerMutation() { observers.forEach(o => o.cb()); },
    };
    return doc;
}

function createHarness(localeOverrides = {}) {
    const strings = Object.assign({
        '#AppDetails_InSharedLibrary': 'From the library of %1$s',
        '#AppDetails_SharedPreferred': 'Shared from your Steam Family member %1$s',
        '#FamilyGroup_OldSharingWarning': 'This legacy library sharing feature will be retired in early 2025. Create or join a <1>Steam Family</1> to keep sharing your games.',
        '#LibraryHome_NewUpdates': "What's New",
        '#LibraryHome_WhatsNew_Empty': "Here you'll find news and updates for your friends, library, and Steam.",
        '#LibraryHome_RecentGames': 'Recent Games',
        '#LibraryHome_AllGames': 'All Games',
        '#AppDetails_SectionTitle_CloudStatus': 'Cloud Status',
        '#AppProperties_SteamCloudSection': 'Steam Cloud',
        '#AppDetails_CloudStatus_OutOfSync': 'Out of sync',
        '#AppDetails_CloudStatus_SyncFailed': 'Unable to sync',
        '#AppDetails_CloudStatus_Conflict': 'File conflict',
    }, localeOverrides);

    class AppOverview {
        constructor(id, installed, rawStatus) {
            this.appid = id;
            this.installed = installed;
            this.most_available_per_client_data = { installed, display_status: rawStatus };
        }
        get display_status() {
            return this.most_available_per_client_data.display_status;
        }
    }

    const apps = [
        new AppOverview(100, true, 34),   // installed + CloudOutOfSync
        new AppOverview(101, false, 35),  // uninstalled + CloudSyncFailed
        new AppOverview(102, true, 11),   // installed + normal
        new AppOverview(103, false, 9),   // uninstalled + normal
    ];

    const trayDispatched = [];
    const notifStore = {
        m_rgNotificationTray: [{ eType: 15, id: 1 }, { eType: 19, id: 2 }, { eType: 16, id: 3 }],
        m_rgNotificationToasts: [{ eType: 16, id: 4 }, { eType: 17, id: 5 }],
        m_rgPendingToasts: [{ eType: 15, id: 6 }],
        m_cbkNotificationTray: { Dispatch(tray) { trayDispatched.push(tray.map(x => x.eType)); } },
        BShowToast(notif) { return true; },
        OnNewNotificationReceived(notif) { this.m_rgNotificationTray.push(notif); },
        GetNotificationsInTray() { return this.m_rgNotificationTray; },
        GetCurrentToastNotification() { return this.m_rgNotificationToasts[0] || null; },
        DispatchNextToast() { return this.m_rgNotificationToasts[0] || null; },
    };

    const userReqListeners = [];
    const continuedActions = [];
    const popups = [];
    const popupCallbacks = [];

    const mainDoc = makeDoc('about:blank?createflags=18');
    const propsDoc = makeDoc('about:blank?createflags=4114');
    popups.push({ m_strName: 'SP Desktop_uid0', window: Object.assign(mainDoc.defaultView, { document: mainDoc }) });
    popups.push({ m_strName: 'AppProperties_100', window: Object.assign(propsDoc.defaultView, { document: propsDoc }) });

    const sandbox = {
        console,
        setTimeout,
        clearTimeout,
        LocalizationManager: { LocalizeString: (k) => strings[k] || k },
        appStore: { allApps: apps },
        NotificationStore: notifStore,
        SteamClient: {
            Apps: {
                RegisterForGameActionUserRequest(cb) { userReqListeners.push(cb); return { unregister() {} }; },
                ContinueGameAction(id, choice) { continuedActions.push([id, choice]); },
            },
        },
        g_PopupManager: {
            GetPopups() { return popups; },
            AddPopupCreatedCallback(cb) { popupCallbacks.push(cb); },
        },
    };
    sandbox.window = sandbox;
    vm.createContext(sandbox);
    vm.runInContext(source, sandbox);

    return {
        sandbox, apps, notifStore, trayDispatched, userReqListeners, continuedActions,
        mainDoc, propsDoc, popups,
        addPopup(name, doc) {
            const p = { m_strName: name, window: Object.assign(doc.defaultView, { document: doc }) };
            popups.push(p);
            popupCallbacks.forEach(cb => cb(p));
        },
    };
}

// 1. Test Shared Library row, OldSharingWarning, Properties safety, What's New, and PlayBar Cloud DOM.
{
    const h = createHarness();
    const { mainDoc, propsDoc } = h;

    // Library DOM: SharedLibrary owner row + OldSharingWarning
    const sharedWrap = mainDoc.body.appendChild(new FakeElement('div', mainDoc));
    const ownerRow = sharedWrap.appendChild(new FakeElement('div', mainDoc, 'base Panel', 'From the library of FriendA'));
    const oldWarn = sharedWrap.appendChild(new FakeElement('div', mainDoc, 'base Panel',
        'This legacy library sharing feature will be retired in early 2025. Create or join a Steam Family to keep sharing your games.'));

    // Properties DOM: must NOT be hidden even if text mentions shared library
    const propRow = propsDoc.body.appendChild(new FakeElement('div', propsDoc, 'Panel', 'From the library of FriendA'));

    // Library Home: What's New + Recent Games siblings under feed
    const homeFeed = mainDoc.body.appendChild(new FakeElement('div', mainDoc, 'HomeFeed'));
    const whatsNewShelf = homeFeed.appendChild(new FakeElement('div', mainDoc, 'WhatsNewSection'));
    whatsNewShelf.appendChild(new FakeElement('div', mainDoc, 'Header', "What's New"));
    whatsNewShelf.appendChild(new FakeElement('div', mainDoc, 'Carousel', 'Event 1'));
    const recentShelf = homeFeed.appendChild(new FakeElement('div', mainDoc, 'RecentSection'));
    recentShelf.appendChild(new FakeElement('div', mainDoc, 'Header', 'Recent Games'));

    // PlayBar: Cloud error column with invisible width placeholders vs healthy Cloud column
    const playBar = mainDoc.body.appendChild(new FakeElement('div', mainDoc, 'PlayBar'));
    const errCol = playBar.appendChild(new FakeElement('div', mainDoc, 'CloudCol'));
    errCol.appendChild(new FakeElement('div', mainDoc, 'Item', 'Cloud Status Out of sync'));
    errCol.appendChild(new FakeElement('div', mainDoc, 'Placeholder', 'Cloud Status Up to date'));
    errCol.appendChild(new FakeElement('div', mainDoc, 'Placeholder', 'Cloud Status Syncing'));

    const okCol = playBar.appendChild(new FakeElement('div', mainDoc, 'CloudColOk'));
    okCol.appendChild(new FakeElement('div', mainDoc, 'Item', 'Cloud Status Up to date'));

    // Gamepad Cloud problem row vs healthy row
    const gamepadErr = mainDoc.body.appendChild(new FakeElement('div', mainDoc, 'Panel', 'Steam Cloud: Unable to sync'));
    const gamepadOk = mainDoc.body.appendChild(new FakeElement('div', mainDoc, 'Panel', 'Steam Cloud: Up to date'));

    // Initial config: both toggles OFF (SharedLibrary + OldSharingWarning still hidden!)
    let res = h.sandbox.__macsteamWebPatches.configure({ hideWhatsNew: false, hideCloudErrors: false });
    assert.equal(res.status, 'installed');
    assert.equal(ownerRow.getAttribute('data-macsteam-hide'), 'shared-library');
    assert.equal(oldWarn.getAttribute('data-macsteam-hide'), 'old-sharing-warning');
    assert.equal(propRow.getAttribute('data-macsteam-hide'), null, 'Properties window must never be hidden');
    assert.equal(whatsNewShelf.getAttribute('data-macsteam-hide'), null);
    assert.equal(errCol.getAttribute('data-macsteam-hide'), null);
    assert.equal(h.apps[0].display_status, 34);
    assert.equal(h.apps[1].display_status, 35);
    assert.equal(h.notifStore.BShowToast({ eType: 15 }), true);

    // Enable both HideWhatsNew and HideCloudErrors
    res = h.sandbox.__macsteamWebPatches.configure({ hideWhatsNew: true, hideCloudErrors: true });
    assert.equal(res.status, 'installed');
    assert.equal(whatsNewShelf.getAttribute('data-macsteam-hide'), 'whats-new');
    assert.equal(recentShelf.getAttribute('data-macsteam-hide'), null, 'Recent Games shelf must remain visible');
    assert.equal(errCol.getAttribute('data-macsteam-hide'), 'cloud-error', 'Error Cloud column + placeholders collapse');
    assert.equal(okCol.getAttribute('data-macsteam-hide'), null, 'Healthy Cloud column stays visible');
    assert.equal(gamepadErr.getAttribute('data-macsteam-hide'), 'cloud-error');
    assert.equal(gamepadOk.getAttribute('data-macsteam-hide'), null);

    // display_status mapping (installed -> 11, uninstalled -> 9, others unchanged)
    assert.equal(h.apps[0].display_status, 11);
    assert.equal(h.apps[1].display_status, 9);
    assert.equal(h.apps[2].display_status, 11);
    assert.equal(h.apps[3].display_status, 9);

    // Notification suppression (15/16 suppressed, 17/19 preserved)
    assert.equal(h.notifStore.BShowToast({ eType: 15 }), false);
    assert.equal(h.notifStore.BShowToast({ eType: 16 }), false);
    assert.equal(h.notifStore.BShowToast({ eType: 19 }), true);
    assert.deepEqual(h.notifStore.GetNotificationsInTray().map(n => n.eType), [19]);
    assert.equal(h.notifStore.GetCurrentToastNotification().eType, 17);
    h.notifStore.OnNewNotificationReceived({ eType: 15, id: 99 });
    assert.deepEqual(h.notifStore.GetNotificationsInTray().map(n => n.eType), [19]);

    // GameActionUserRequest auto-continue (never KeepLocal/KeepRemote)
    assert.equal(h.userReqListeners.length, 1);
    const emitReq = h.userReqListeners[0];
    emitReq(1, '570', 'SynchronizingCloud', 'cloudconflict');
    emitReq(2, '570', 'SynchronizingCloud', 'syncfailed');
    emitReq(3, '570', 'SynchronizingControllerConfig', 'pendingcloudsessions');
    emitReq(4, '570', 'ShowEula', 'eula');
    assert.deepEqual(h.continuedActions, [
        [1, 'IgnoreCloud'],
        [2, 'IgnoreCloud'],
        [3, 'IgnorePendingCloudSessions'],
    ]);

    // Live toggle OFF restores What's New, PlayBar Cloud errors, display_status, and launch dialogs
    h.sandbox.__macsteamWebPatches.configure({ hideWhatsNew: false, hideCloudErrors: false });
    assert.equal(whatsNewShelf.getAttribute('data-macsteam-hide'), null);
    assert.equal(errCol.getAttribute('data-macsteam-hide'), null);
    assert.equal(gamepadErr.getAttribute('data-macsteam-hide'), null);
    assert.equal(h.apps[0].display_status, 34);
    assert.equal(h.apps[1].display_status, 35);
    emitReq(5, '570', 'SynchronizingCloud', 'cloudconflict');
    assert.equal(h.continuedActions.length, 3, 'No auto-continue when HideCloudErrors is off');
}

// 2. Test non-English locale + dynamically created popup window (Big Picture / second window)
{
    const h = createHarness({
        '#AppDetails_InSharedLibrary': 'De la bibliothèque de %1$s',
        '#LibraryHome_NewUpdates': 'Nouveautés',
    });
    h.sandbox.__macsteamWebPatches.configure({ hideWhatsNew: true, hideCloudErrors: true });

    const newDoc = makeDoc('about:blank?createflags=22');
    const shared = newDoc.body.appendChild(new FakeElement('div', newDoc, 'Panel', 'De la bibliothèque de Alice'));
    const newsWrap = newDoc.body.appendChild(new FakeElement('div', newDoc));
    const news = newsWrap.appendChild(new FakeElement('div', newDoc, 'Shelf'));
    news.appendChild(new FakeElement('div', newDoc, 'Title', 'Nouveautés'));
    const recent = newsWrap.appendChild(new FakeElement('div', newDoc, 'Recent', 'Recent Games'));

    h.addPopup('SP Gamepad_uid1', newDoc);
    assert.equal(shared.getAttribute('data-macsteam-hide'), 'shared-library');
    assert.equal(news.getAttribute('data-macsteam-hide'), 'whats-new');
    assert.equal(recent.getAttribute('data-macsteam-hide'), null);
}

console.log('Steam UI web patches: passed (shared-library, old-warning, Properties safety, What\'s New, Cloud display_status/notifications/launch/PlayBar, locale, dynamic popups, live toggle)');
