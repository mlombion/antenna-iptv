/* Antenna IPTV for LG webOS.
 * Live TV from an Xtream Codes subscription or an M3U playlist, driven by the TV remote.
 * Movies & Series live in vod.js. No build step: the TV runs these files as they are. */
(function () {
  'use strict';

  var CFG = window.ANTENNA_CFG || {};
  var VERSION = CFG.version || '0.1.0';
  var FREE_URL = 'https://iptv-org.github.io/iptv/index.m3u';
  var CACHE_MINUTES = 30;

  var $ = function (id) { return document.getElementById(id); };
  function el(tag, cls, text) {
    var e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text != null) e.textContent = text;
    return e;
  }

  // ---------------------------------------------------------------- log
  var debugOn = false, logLines = [];
  function dbg() {
    var msg = Array.prototype.slice.call(arguments).join(' ');
    logLines.push(new Date().toTimeString().slice(0, 8) + ' ' + msg);
    if (logLines.length > 30) logLines.shift();
    try { console.log('[antenna] ' + msg); } catch (e) {}
    if (CFG.logUrl) {
      try { new Image().src = CFG.logUrl + '/log?t=' + Date.now() + '&m=' + encodeURIComponent(msg.slice(0, 900)); } catch (e) {}
    }
    if (debugOn) $('debug').textContent = logLines.join('\n');
  }
  window.addEventListener('error', function (e) {
    dbg('ERROR', e.message, e.filename ? e.filename.split('/').pop() + ':' + e.lineno : '');
  });
  window.addEventListener('unhandledrejection', function (e) {
    dbg('REJECT', String((e.reason && e.reason.message) || e.reason));
  });

  // ---------------------------------------------------------------- storage
  var store = {
    get: function (k, d) {
      try { var v = localStorage.getItem('antenna.' + k); return v == null ? d : JSON.parse(v); } catch (e) { return d; }
    },
    set: function (k, v) {
      try { localStorage.setItem('antenna.' + k, JSON.stringify(v)); } catch (e) { dbg('storage:', k, String(e.message || e).slice(0, 60)); }
    },
    del: function (k) { try { localStorage.removeItem('antenna.' + k); } catch (e) {} }
  };

  // ---------------------------------------------------------------- network
  function getText(url, timeout) {
    return new Promise(function (resolve, reject) {
      var x = new XMLHttpRequest();
      x.open('GET', url, true);
      x.timeout = timeout || 25000;
      x.onload = function () {
        if (x.status >= 200 && x.status < 300) resolve(x.responseText);
        else reject(new Error('HTTP ' + x.status));
      };
      x.onerror = function () { reject(new Error('Network or CORS error')); };
      x.ontimeout = function () { reject(new Error('Timed out')); };
      x.send();
    });
  }
  function getJSON(url, timeout) {
    return getText(url, timeout).then(function (s) {
      try { return JSON.parse(s); } catch (e) { throw new Error('Unexpected reply from the server'); }
    });
  }
  function friendly(e) {
    var m = String((e && e.message) || e);
    if (/CORS|Network/.test(m)) return "Couldn't reach the server. Check the address and that the TV is online.";
    if (/Timed out/.test(m)) return 'The server took too long to answer.';
    return m;
  }

  // ---------------------------------------------------------------- channels
  function makeChannel(id, num, raw, icon, cat, url) {
    var name = String(raw).trim(), q = '', m;
    name = name.replace(/^\s*\|?[A-Z]{2,4}\|\s*/, '').replace(/^\s*\[[A-Z]{2,4}\]\s*/, '');
    if ((m = name.match(/\((\d{3,4}p)\)/i))) { q = m[1].toLowerCase(); name = name.replace(m[0], ''); }
    if (!q && (m = name.match(/\b(4K|UHD|FHD|HD|SD)\b/i))) { q = m[1].toUpperCase(); name = name.replace(m[0], ''); }
    name = name.replace(/\s{2,}/g, ' ').trim();
    return { id: id, num: num | 0, raw: raw, name: name || String(raw).trim(), q: q, icon: icon || '', cat: String(cat), url: url || '' };
  }

  var S = {
    screen: 'login', source: null,
    chans: [], cats: [], byCat: {}, byNum: {}, favs: [], recents: [], favSet: {},
    cat: 'all', zap: [], busy: false
  };

  function srcId(src) {
    var s = src.kind + '|' + (src.server || src.url) + '|' + (src.user || ''), h = 5381, i;
    for (i = 0; i < s.length; i++) h = ((h << 5) + h + s.charCodeAt(i)) | 0;
    return src.kind[0] + (h >>> 0).toString(36);
  }
  function hostOf(u) { var m = /^https?:\/\/([^\/:]+)/i.exec(u || ''); return m ? m[1] : u; }

  // Xtream Codes
  function normServer(raw) {
    var s = String(raw || '').trim();
    if (!s) return null;
    if (!/^https?:\/\//i.test(s)) s = 'http://' + s;
    var m = /^(https?:\/\/[^\/?#\s]+)/i.exec(s);
    return m ? m[1] : null;
  }
  function xt(src, action, extra) {
    var q = 'username=' + encodeURIComponent(src.user) + '&password=' + encodeURIComponent(src.pass);
    if (action) q += '&action=' + action;
    return src.server + '/player_api.php?' + q + (extra || '');
  }
  function loadXtream(src) {
    return getJSON(xt(src), 20000).then(function (a) {
      var u = a && a.user_info;
      if (!u || Array.isArray(a) || !(u.auth === 1 || u.auth === '1' || u.auth === true)) throw new Error('Wrong server, username or password.');
      if (u.status && String(u.status).toLowerCase() !== 'active') throw new Error('This account is ' + u.status + '.');
      src.formats = (u.allowed_output_formats && u.allowed_output_formats.length) ? u.allowed_output_formats : ['m3u8', 'ts'];
      src.maxConnections = parseInt(u.max_connections, 10) || 1;
      dbg('signed in; formats', src.formats.join(','), 'connections', src.maxConnections);
      return Promise.all([getJSON(xt(src, 'get_live_categories'), 40000), getJSON(xt(src, 'get_live_streams'), 90000)]);
    }).then(function (r) {
      var cats = (r[0] || []).map(function (c) { return { id: String(c.category_id), name: String(c.category_name || 'Other') }; });
      var seen = {}, chans = [];
      (r[1] || []).forEach(function (s, i) {
        var id = s.stream_id;
        if (id == null || seen[id]) return;
        seen[id] = 1;
        chans.push(makeChannel(id, s.num || i + 1, s.name || ('Channel ' + id), s.stream_icon, s.category_id, ''));
      });
      return { cats: cats, chans: chans };
    });
  }

  // M3U playlists
  function parseM3U(text) {
    var lines = text.split(/\r?\n/), chans = [], groups = {}, cur = null, n = 0, i, l;
    for (i = 0; i < lines.length; i++) {
      l = lines[i].trim();
      if (!l) continue;
      if (l.indexOf('#EXTINF') === 0) {
        var attrs = {};
        l.replace(/([\w-]+)="([^"]*)"/g, function (_, k, v) { attrs[k.toLowerCase()] = v; return ''; });
        cur = {
          name: l.slice(l.lastIndexOf(',') + 1).trim(),
          icon: attrs['tvg-logo'] || '',
          group: ((attrs['group-title'] || 'Other').split(';')[0] || 'Other').trim() || 'Other'
        };
      } else if (l.charAt(0) !== '#' && cur) {
        n++;
        groups[cur.group] = 1;
        chans.push(makeChannel(n, n, cur.name || ('Channel ' + n), cur.icon, cur.group, l));
        cur = null;
      }
    }
    var cats = Object.keys(groups).sort().map(function (g) { return { id: g, name: g }; });
    return { cats: cats, chans: chans };
  }
  function loadM3U(src) {
    return getText(src.url, 90000).then(function (t) {
      var r = parseM3U(t);
      if (!r.chans.length) throw new Error('That playlist has no channels.');
      return r;
    });
  }

  function loadSource(src) { return src.kind === 'xtream' ? loadXtream(src) : loadM3U(src); }

  function isAdult(name) {
    var n = String(name).toLowerCase();
    return ['adult', 'xxx', '18+', '+18', 'porn'].some(function (w) { return n.indexOf(w) >= 0; });
  }
  function adopt(src, lineup) {
    S.source = src;
    S.lineup = lineup;
    S.hideAdult = store.get('hideAdult', true);
    var adult = {};
    lineup.cats.forEach(function (c) { if (isAdult(c.name)) adult[c.id] = 1; });
    S.chans = S.hideAdult ? lineup.chans.filter(function (c) { return !adult[c.cat]; }) : lineup.chans;
    S.byCat = {}; S.byNum = {};
    S.chans.forEach(function (c) {
      (S.byCat[c.cat] = S.byCat[c.cat] || []).push(c);
      if (!S.byNum[c.num]) S.byNum[c.num] = c;
    });
    S.cats = lineup.cats.filter(function (c) { return S.byCat[c.id] && S.byCat[c.id].length && !(S.hideAdult && adult[c.id]); });
    // Categories the provider didn't name still hold channels
    Object.keys(S.byCat).forEach(function (k) {
      if (!S.cats.some(function (c) { return c.id === k; })) S.cats.push({ id: k, name: k === 'null' || k === 'undefined' || k === '' ? 'Other' : k });
    });
    S.favs = store.get('fav.' + src.id, []);
    S.recents = store.get('recent.' + src.id, []);
    rebuildFavSet();
    var byId = {};
    S.chans.forEach(function (c) { byId[c.id] = c; });
    S.byId = byId;
    S.favs = S.favs.filter(function (id) { return byId[id]; });
    S.recents = S.recents.filter(function (id) { return byId[id]; });
    rebuildFavSet();
    dbg('lineup:', S.chans.length, 'channels,', S.cats.length, 'categories; first is', S.chans[0] ? S.chans[0].id + ' ' + S.chans[0].name : 'none');
  }
  function saveLineup(src, lineup) {
    store.set('lineup.' + src.id, {
      t: Date.now(),
      cats: lineup.cats,
      chans: lineup.chans.map(function (c) { return [c.id, c.num, c.raw, c.icon, c.cat, c.url]; })
    });
  }
  function readCached(src) {
    var c = store.get('lineup.' + src.id, null);
    if (!c || !c.chans) return null;
    return { t: c.t, cats: c.cats, chans: c.chans.map(function (a) { return makeChannel(a[0], a[1], a[2], a[3], a[4], a[5]); }) };
  }

  function rebuildFavSet() { S.favSet = {}; S.favs.forEach(function (id) { S.favSet[id] = 1; }); }
  function isFav(ch) { return !!S.favSet[ch.id]; }
  function toggleFav(ch) {
    var i = S.favs.indexOf(ch.id);
    if (i >= 0) S.favs.splice(i, 1); else S.favs.push(ch.id);
    rebuildFavSet();
    store.set('fav.' + S.source.id, S.favs);
    toast(i >= 0 ? 'Removed from favorites' : 'Added to favorites', 1400);
  }
  function pushRecent(ch) {
    if (ch.sent) return;   // a channel a phone sent from another playlist isn't in this TV's list
    var i = S.recents.indexOf(ch.id);
    if (i >= 0) S.recents.splice(i, 1);
    S.recents.unshift(ch.id);
    if (S.recents.length > 30) S.recents.length = 30;
    store.set('recent.' + S.source.id, S.recents);
  }

  // ---------------------------------------------------------------- guide (now and next)
  var epg = {}, epgQueue = [], epgBusy = 0;
  function unb64(s) {
    if (!s) return '';
    try {
      var t = decodeURIComponent(escape(atob(s)));
      return /[\x00-\x08\x0e-\x1f]/.test(t) ? s : t;
    } catch (e) { return s; }
  }
  function wantEPG(ch) {
    if (!S.source || S.source.kind !== 'xtream') return;
    var c = epg[ch.id];
    if (c && Date.now() - c.t < 5 * 60e3) return;
    if (epgQueue.indexOf(ch) < 0) epgQueue.push(ch);
    pumpEPG();
  }
  function pumpEPG() {
    while (epgBusy < 3 && epgQueue.length) {
      (function (ch) {
        epgBusy++;
        getJSON(xt(S.source, 'get_short_epg', '&stream_id=' + ch.id + '&limit=4'), 12000).then(function (j) {
          var now = Date.now() / 1000;
          var items = ((j && j.epg_listings) || []).map(function (p) {
            return { title: unb64(p.title), start: +p.start_timestamp, end: +p.stop_timestamp };
          }).filter(function (p) { return p.title && p.start && p.end; }).sort(function (a, b) { return a.start - b.start; });
          var cur = null, nxt = null;
          items.forEach(function (p) {
            if (p.start <= now && p.end > now) cur = p;
            else if (p.start > now && !nxt) nxt = p;
          });
          epg[ch.id] = { t: Date.now(), now: cur, next: nxt };
        }).catch(function () {
          epg[ch.id] = { t: Date.now(), now: null, next: null };
        }).then(function () {
          epgBusy--;
          onEPG(ch);
          pumpEPG();
        });
      })(epgQueue.shift());
    }
  }
  function clock(sec) {
    var d = new Date(sec * 1000), h = d.getHours(), m = d.getMinutes();
    return (h < 10 ? '0' : '') + h + ':' + (m < 10 ? '0' : '') + m;
  }
  function progress(p) {
    if (!p) return 0;
    var now = Date.now() / 1000;
    return Math.max(0, Math.min(100, ((now - p.start) / Math.max(1, p.end - p.start)) * 100));
  }

  // ---------------------------------------------------------------- a long list that draws only what is on screen
  function ListView(host, rowH, build, handlers) {
    this.host = host; this.rowH = rowH; this.build = build; this.h = handlers || {};
    this.inner = el('div', 'lv-inner');
    host.innerHTML = '';
    host.appendChild(this.inner);
    this.items = []; this.sel = 0; this.top = 0; this.rows = {}; this.active = false;
    var self = this, moved = false;
    host.addEventListener('wheel', function (e) {
      e.preventDefault();
      self.top = Math.max(0, Math.min(self.maxTop(), self.top + (e.deltaY > 0 ? 1 : -1) * self.rowH * 3));
      self.render();
    }, { passive: false });
    host.addEventListener('mousemove', function () { moved = true; });
    host.addEventListener('mouseover', function (e) {
      var r = e.target.closest && e.target.closest('.lv-row');
      if (r && moved && self.h.hover) self.h.hover(+r.getAttribute('data-i'));
    });
    host.addEventListener('click', function (e) {
      var r = e.target.closest && e.target.closest('.lv-row');
      if (r && self.h.pick) self.h.pick(+r.getAttribute('data-i'));
    });
  }
  ListView.prototype.viewH = function () { return this.host.clientHeight || 700; };
  ListView.prototype.maxTop = function () { return Math.max(0, this.items.length * this.rowH - this.viewH()); };
  ListView.prototype.setItems = function (items, sel) {
    this.items = items;
    this.inner.innerHTML = '';
    this.rows = {};
    this.inner.style.height = items.length * this.rowH + 'px';
    this.top = 0;
    this.setSel(sel || 0);
  };
  ListView.prototype.setSel = function (i) {
    var n = this.items.length;
    this.sel = n ? Math.max(0, Math.min(n - 1, i)) : 0;
    var y = this.sel * this.rowH, vh = this.viewH();
    if (y < this.top) this.top = y;
    else if (y + this.rowH > this.top + vh) this.top = y + this.rowH - vh;
    // keep a little context above the selection
    if (y - this.top < this.rowH && this.top > 0) this.top = Math.max(0, y - this.rowH);
    this.top = Math.max(0, Math.min(this.maxTop(), this.top));
    this.render();
  };
  ListView.prototype.setActive = function (b) { this.active = b; this.render(); };
  ListView.prototype.render = function () {
    var rh = this.rowH, vh = this.viewH();
    var first = Math.max(0, Math.floor(this.top / rh) - 2);
    var last = Math.min(this.items.length - 1, Math.ceil((this.top + vh) / rh) + 2);
    var k, i, r;
    for (k in this.rows) {
      if (+k < first || +k > last) { this.rows[k].parentNode && this.rows[k].parentNode.removeChild(this.rows[k]); delete this.rows[k]; }
    }
    for (i = first; i <= last; i++) {
      r = this.rows[i];
      if (!r) {
        r = this.build(this.items[i], i);
        r.style.top = i * rh + 'px';
        r.style.height = rh + 'px';
        r.setAttribute('data-i', i);
        this.inner.appendChild(r);
        this.rows[i] = r;
      }
      r.classList.toggle('sel', i === this.sel && this.active);
    }
    this.inner.style.transform = 'translateY(' + (-this.top) + 'px)';
  };
  ListView.prototype.visibleCount = function () { return Math.max(1, Math.floor(this.viewH() / this.rowH)); };

  // ---------------------------------------------------------------- small helpers
  var toastTimer;
  function toast(msg, ms) {
    var t = $('toast');
    t.textContent = msg;
    t.style.display = 'block';
    clearTimeout(toastTimer);
    toastTimer = setTimeout(function () { t.style.display = 'none'; }, ms || 2600);
  }
  var ALL_SCREENS = ['login', 'browse', 'player', 'settings', 'vod', 'vtitle', 'vplayer'];
  // A movie a phone sent keeps the screen while the channel list loads behind it (`force` is the movie's own switch)
  function show(name, force) {
    if (!force && VOD && VOD.busy() && S.screen === 'vplayer' && name !== 'vplayer') { VOD.noteScreen(name); return; }
    ALL_SCREENS.forEach(function (n) { $(n).classList.toggle('on', n === name); });
    if (name !== 'login') $('login').classList.remove('loading');
    S.screen = name;
  }
  function setLogo(box, ch) {
    box.innerHTML = '';
    var letter = (ch.name.match(/[A-Za-z0-9]/) || ['?'])[0].toUpperCase();
    if (!ch.icon) { box.textContent = letter; return; }
    var img = new Image();
    img.onerror = function () { box.removeChild(img); box.textContent = letter; };
    img.src = ch.icon;
    box.appendChild(img);
  }
  function exitApp() {
    try { if (window.webOS && window.webOS.platformBack) { window.webOS.platformBack(); return; } } catch (e) {}
    try { window.close(); } catch (e) {}
  }

  // ---------------------------------------------------------------- sign in
  var L = { i: 0, items: ['f-server', 'f-user', 'f-pass', 'b-connect', 'b-free'] };
  function paintLogin() {
    L.items.forEach(function (id, n) { $(id).classList.toggle('focus', n === L.i); });
  }
  function loginMsg(text, ok) {
    var m = $('login-msg');
    m.textContent = text || '';
    m.className = 'msg' + (ok ? ' ok' : '');
  }
  function initLogin() {
    var prev = store.get('login', {});
    if (prev.server) $('in-server').value = prev.server;
    if (prev.user) $('in-user').value = prev.user;
    ['in-server', 'in-user', 'in-pass'].forEach(function (id, n) {
      var inp = $(id);
      inp.addEventListener('keydown', function (e) {
        if (e.keyCode === 13) { e.preventDefault(); inp.blur(); L.i = Math.min(n + 1, 3); paintLogin(); }
        else if (e.keyCode === 461 || e.keyCode === 27) { e.preventDefault(); inp.blur(); paintLogin(); }
      });
      $(L.items[n]).addEventListener('click', function () { L.i = n; paintLogin(); inp.focus(); });
    });
    $('b-connect').addEventListener('click', function () { L.i = 3; paintLogin(); doConnect(); });
    $('b-free').addEventListener('click', function () { L.i = 4; paintLogin(); doFree(); });
  }
  function showLogin(msg) {
    S.source = null;
    show('login');
    $('login').classList.remove('loading');
    L.i = $('in-server').value ? 3 : 0;
    paintLogin();
    loginMsg(msg || '');
  }
  function loginKey(k) {
    if (S.busy) return;
    if (k === 'up') { L.i = Math.max(0, L.i - 1); paintLogin(); }
    else if (k === 'down') { L.i = Math.min(L.items.length - 1, L.i + 1); paintLogin(); }
    else if (k === 'ok') {
      if (L.i < 3) $(['in-server', 'in-user', 'in-pass'][L.i]).focus();
      else if (L.i === 3) doConnect();
      else doFree();
    } else if (k === 'back') exitApp();
  }
  function finishSignIn(src, lineup) {
    saveLineup(src, lineup);
    store.set('source', src);
    adopt(src, lineup);
    S.busy = false;
    enterBrowse();
  }
  function doConnect() {
    var server = normServer($('in-server').value), user = $('in-user').value.trim(), pass = $('in-pass').value;
    if (!server) return loginMsg('Type the server address, for example http://server:8080');
    if (!user || !pass) return loginMsg('Type your username and password.');
    var src = { kind: 'xtream', server: server, user: user, pass: pass, name: hostOf(server) };
    src.id = srcId(src);
    S.busy = true;
    loginMsg('Connecting…', true);
    loadXtream(src).then(function (lineup) {
      store.set('login', { server: server, user: user });
      finishSignIn(src, lineup);
    }).catch(function (e) {
      S.busy = false;
      dbg('sign-in failed:', String(e.message || e));
      loginMsg(friendly(e));
    });
  }
  function doFree() {
    var src = { kind: 'm3u', url: FREE_URL, name: 'Free channels' };
    src.id = srcId(src);
    S.busy = true;
    loginMsg('Loading the free channels (about 11,000)…', true);
    loadM3U(src).then(function (lineup) { finishSignIn(src, lineup); }).catch(function (e) {
      S.busy = false;
      dbg('free list failed:', String(e.message || e));
      loginMsg(friendly(e));
    });
  }

  // ---------------------------------------------------------------- browse
  var B = { rail: null, list: null, pane: 'rail', railItems: [], railIdx: 0, items: [], query: '', searching: false, catTimer: null };

  function norm(s) { return String(s).toLowerCase().normalize ? String(s).toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '') : String(s).toLowerCase(); }

  function railList() {
    var a = [{ k: 'search', name: 'Search' }];
    if (S.source && S.source.kind === 'xtream' && VOD) a.push({ k: 'movies', name: 'Movies' }, { k: 'series', name: 'Series' });
    if (VOD && VOD.stremio) a.push({ k: 'stremio', name: 'Stremio' });
    a = a.concat([
      { k: 'fav', name: 'Favorites', n: S.favs.length },
      { k: 'recent', name: 'Recently watched', n: S.recents.length },
      { k: 'all', name: 'All channels', n: S.chans.length },
      { k: 'settings', name: 'Settings' },
      { k: '_sep', name: 'CATEGORIES' }
    ]);
    S.cats.forEach(function (c) { a.push({ k: c.id, name: c.name, n: (S.byCat[c.id] || []).length }); });
    return a;
  }
  function buildRailRow(it) {
    if (it.k.charAt(0) === '_') return el('div', 'lv-row rail-sep', it.name);
    var r = el('div', 'lv-row rail-row' + (it.k === S.cat ? ' cur' : ''));
    r.appendChild(el('span', 'nm', it.name));
    if (it.n != null) r.appendChild(el('span', 'n', String(it.n)));
    return r;
  }
  function channelsFor(key) {
    if (key === 'fav') return S.favs.map(function (id) { return S.byId[id]; }).filter(Boolean);
    if (key === 'recent') return S.recents.map(function (id) { return S.byId[id]; }).filter(Boolean);
    if (key === 'all') return S.chans;
    if (key === 'search') {
      var q = norm(B.query).trim();
      if (!q) return [];
      var out = [];
      for (var i = 0; i < S.chans.length && out.length < 500; i++) if (norm(S.chans[i].name).indexOf(q) >= 0) out.push(S.chans[i]);
      return out;
    }
    return S.byCat[key] || [];
  }
  function catTitle(key) {
    if (key === 'fav') return 'Favorites';
    if (key === 'recent') return 'Recently watched';
    if (key === 'all') return 'All channels';
    if (key === 'search') return 'Search';
    var c = S.cats.filter(function (x) { return x.id === key; })[0];
    return c ? c.name : 'Channels';
  }
  function buildChRow(ch) {
    var r = el('div', 'lv-row ch-row' + (P.ch && P.ch.id === ch.id ? ' cur' : ''));
    r.appendChild(el('div', 'num', ch.num ? String(ch.num) : ''));
    var logo = el('div', 'ch-logo');
    setLogo(logo, ch);
    r.appendChild(logo);
    var body = el('div', 'ch-body'), nm = el('div', 'ch-name');
    nm.appendChild(el('span', 't', ch.name));
    nm.appendChild(el('span', 'q', ch.q));
    if (isFav(ch)) nm.appendChild(el('span', 'star', '★'));
    var line = el('div', 'ch-epg'), bar = el('div', 'ch-bar'), fill = el('i');
    bar.appendChild(fill);
    body.appendChild(nm); body.appendChild(line); body.appendChild(bar);
    r.appendChild(body);
    r._ch = ch; r._line = line; r._fill = fill; r._bar = bar;
    paintEPG(r, ch);
    wantEPG(ch);
    return r;
  }
  function paintEPG(r, ch) {
    var e = epg[ch.id];
    if (S.source.kind !== 'xtream') {
      r._line.textContent = (S.byCat[ch.cat] && S.cats.length > 1) ? ch.cat : '';
      r._bar.style.visibility = 'hidden';
      return;
    }
    r._line.textContent = e && e.now ? e.now.title : '';
    r._bar.style.visibility = e && e.now ? 'visible' : 'hidden';
    r._fill.style.width = progress(e && e.now) + '%';
  }
  function onEPG(ch) {
    if (B.list) {
      var k;
      for (k in B.list.rows) { var r = B.list.rows[k]; if (r._ch && r._ch.id === ch.id) paintEPG(r, ch); }
    }
    if (S.screen === 'player' && P.ch && P.ch.id === ch.id) updateHUD();
  }

  function enterBrowse() {
    if (!B.rail) {
      B.rail = new ListView($('railList'), 84, buildRailRow, {
        pick: function (i) { B.railIdx = i; railOk(); },
        hover: function (i) { if (B.railItems[i] && B.railItems[i].k.charAt(0) !== '_') { setPane('rail'); B.railIdx = i; B.rail.setSel(i); } }
      });
      B.list = new ListView($('chList'), 108, buildChRow, {
        pick: function (i) { B.list.sel = i; playFromList(i); },
        hover: function (i) { setPane('list'); B.list.setSel(i); }
      });
      var q = $('q');
      q.addEventListener('input', function () { B.query = q.value; openCat('search', true); });
      q.addEventListener('keydown', function (e) {
        if (e.keyCode === 13) { e.preventDefault(); q.blur(); if (B.items.length) setPane('list'); }
        else if (e.keyCode === 461 || e.keyCode === 27) { e.preventDefault(); q.blur(); closeSearch(); setPane('rail'); }
      });
    }
    show('browse');
    B.railItems = railList();
    B.rail.setItems(B.railItems, 0);
    var start = store.get('cat.' + S.source.id, 'all');
    if (start !== 'fav' && start !== 'recent' && start !== 'all' && !S.byCat[start]) start = 'all';
    if (start === 'fav' && !S.favs.length) start = 'all';
    B.railIdx = Math.max(0, indexOfRail(start));
    B.rail.setSel(B.railIdx);
    openCat(start);
    setPane('list');
    runPending();
  }
  function indexOfRail(k) {
    for (var i = 0; i < B.railItems.length; i++) if (B.railItems[i].k === k) return i;
    return -1;
  }
  function setPane(p) {
    B.pane = p;
    B.rail.setActive(p === 'rail');
    B.list.setActive(p === 'list');
  }
  function closeSearch() {
    B.searching = false;
    $('q').classList.remove('on');
  }
  function openCat(key, keepSel) {
    S.cat = key;
    if (key !== 'search') { closeSearch(); store.set('cat.' + S.source.id, key); }
    B.items = channelsFor(key);
    $('catTitle').textContent = catTitle(key);
    $('catCount').textContent = B.items.length ? B.items.length + (B.items.length === 1 ? ' channel' : ' channels') : '';
    var empty = $('empty');
    empty.style.display = B.items.length ? 'none' : 'block';
    empty.textContent = key === 'fav' ? 'No favorites yet. Press the yellow button on a channel to add it.'
      : key === 'recent' ? 'Channels you watch show up here.'
      : key === 'search' ? (B.query ? 'No channel matches "' + B.query + '".' : 'Type to search all channels.')
      : 'No channels here.';
    var sel = 0;
    if (!keepSel && P.ch) { var at = B.items.indexOf(P.ch); if (at >= 0) sel = at; }
    B.list.setItems(B.items, sel);
    // repaint the rail's current marker
    for (var k in B.rail.rows) {
      var it = B.railItems[+k];
      if (it) B.rail.rows[k].classList.toggle('cur', it.k === S.cat);
    }
  }
  function railOk() {
    var it = B.railItems[B.railIdx];
    if (!it || it.k.charAt(0) === '_') return;
    if (it.k === 'settings') { openSettings(); return; }
    if (it.k === 'movies' || it.k === 'series' || it.k === 'stremio') { VOD.open(it.k === 'movies' ? 'movie' : it.k); return; }
    if (it.k === 'search') {
      B.searching = true;
      var q = $('q');
      q.classList.add('on');
      q.value = B.query;
      openCat('search', true);
      q.focus();
      return;
    }
    openCat(it.k);
    if (B.items.length) setPane('list');
  }
  function moveRail(d) {
    var i = B.railIdx + d;
    while (B.railItems[i] && B.railItems[i].k.charAt(0) === '_') i += d;
    if (!B.railItems[i]) return;
    B.railIdx = i;
    B.rail.setSel(i);
    var it = B.railItems[i];
    // The channel list follows the cursor, like the sidebar of a TV app
    clearTimeout(B.catTimer);
    if (it.k !== 'settings' && it.k !== 'search' && it.k !== 'movies' && it.k !== 'series' && it.k !== 'stremio') B.catTimer = setTimeout(function () { openCat(it.k); }, 160);
  }
  function playFromList(i) {
    var ch = B.items[i];
    if (!ch) return;
    S.zap = B.items;
    startPlayer(i);
  }
  function browseKey(k) {
    if (B.pane === 'rail') {
      if (k === 'up') moveRail(-1);
      else if (k === 'down') moveRail(1);
      else if (k === 'ok' || k === 'right') railOk();
      else if (k === 'back') exitApp();
      else if (k === 'blue') toggleDebug();
      return;
    }
    var n = B.items.length;
    if (k === 'up') B.list.setSel(B.list.sel - 1);
    else if (k === 'down') B.list.setSel(B.list.sel + 1);
    else if (k === 'chup') B.list.setSel(B.list.sel - B.list.visibleCount());
    else if (k === 'chdn') B.list.setSel(B.list.sel + B.list.visibleCount());
    else if (k === 'left' || k === 'back') { if (S.cat === 'search') closeSearch(); setPane('rail'); }
    else if (k === 'ok' && n) playFromList(B.list.sel);
    else if (k === 'yellow' && n) {
      var ch = B.items[B.list.sel];
      toggleFav(ch);
      B.railItems = railList();
      var keep = B.railIdx;
      B.rail.setItems(B.railItems, keep);
      if (S.cat === 'fav') { var s = B.list.sel; openCat('fav', true); B.list.setSel(Math.min(s, B.items.length - 1)); }
      else B.list.setItems(B.items, B.list.sel);
      setPane('list');
    } else if (k === 'blue') toggleDebug();
  }

  // ---------------------------------------------------------------- player
  var P = { ch: null, idx: 0, hls: null, attempt: 0, fmts: [], active: false, hudTimer: null, zapTimer: null,
    loadTimer: null, retryTimer: null, digits: '', digitTimer: null, err: false, drawer: false, dlist: null };
  var nativeHls = false;

  function formatsFor(src, ch) {
    if ((ch && ch.url) || src.kind !== 'xtream') return ['url'];
    var allowed = src.formats || ['m3u8', 'ts'], out = [];
    // The TV plays a plain MPEG-TS stream straight away; many providers' HLS fails on its built-in player.
    // So TS goes first, and whichever format last played for this account goes before that.
    ['ts', 'm3u8'].forEach(function (f) { if (allowed.indexOf(f) >= 0) out.push(f); });
    if (!out.length) out = ['ts'];
    var good = store.get('fmt.' + src.id, '');
    if (good && out.indexOf(good) > 0) { out.splice(out.indexOf(good), 1); out.unshift(good); }
    return out;
  }
  function streamURL(ch, fmt) {
    if (ch.url || S.source.kind !== 'xtream') return ch.url;
    return S.source.server + '/live/' + encodeURIComponent(S.source.user) + '/' + encodeURIComponent(S.source.pass) + '/' + ch.id + '.' + fmt;
  }
  function setSpinner(on) { $('spinner').style.display = on ? 'block' : 'none'; }
  function setStatus(text) {
    var s = $('status');
    s.textContent = text || '';
    s.style.display = text ? 'block' : 'none';
  }

  function startPlayer(i) {
    S.zapIdx = i;
    P.idx = i;
    show('player');
    closeDrawer();
    startStream(S.zap[i]);
  }
  function startStream(ch) {
    P.ch = ch;
    P.attempt = 0;
    P.forceHls = false;
    P.fmts = formatsFor(S.source, ch);
    pushRecent(ch);
    wantEPG(ch);
    updateHUD();
    showHUD();
    hideErr();
    load();
  }
  function load() {
    stopMedia();
    var fmt = P.fmts[P.attempt % P.fmts.length];
    var url = streamURL(P.ch, fmt);
    dbg('play', P.ch.name, '(' + fmt + ', try ' + (P.attempt + 1) + ')', url.replace(/\/live\/[^\/]+\/[^\/]+\//, '/live/…/…/'));
    P.active = true;
    setSpinner(true);
    setStatus(P.attempt ? 'Reconnecting…' : '');
    var v = $('video');
    var isHls = /\.m3u8(\?|$)/i.test(url);
    var hlsJs = !!(window.Hls && window.Hls.isSupported());
    // The TV plays HLS itself; hls.js steps in when the TV can't, or when the TV's own player failed on this stream
    P.native = isHls && nativeHls && !P.forceHls;
    if (isHls && hlsJs && !P.native) {
      P.hls = new window.Hls({ lowLatencyMode: false, maxBufferLength: 20, liveSyncDurationCount: 3 });
      P.hls.on(window.Hls.Events.ERROR, function (ev, d) { if (d && d.fatal) fail('hls ' + d.type + '/' + d.details); });
      P.hls.loadSource(url);
      P.hls.attachMedia(v);
    } else {
      v.src = url;
    }
    var pr = v.play();
    if (pr && pr.catch) pr.catch(function (e) { dbg('play() blocked:', e && e.name); });
    clearTimeout(P.loadTimer);
    P.loadTimer = setTimeout(function () { fail('no picture after 20 s'); }, 20000);
  }
  function stopMedia() {
    clearTimeout(P.loadTimer);
    clearTimeout(P.retryTimer);
    P.active = false;
    var v = $('video');
    if (P.hls) { try { P.hls.destroy(); } catch (e) {} P.hls = null; }
    try { v.pause(); } catch (e) {}
    v.removeAttribute('src');
    try { v.load(); } catch (e) {}
  }
  function fail(reason) {
    if (!P.active || S.screen !== 'player') return;
    dbg('fail:', reason, '(try ' + (P.attempt + 1) + ')');
    clearTimeout(P.loadTimer);
    if (P.native && window.Hls && window.Hls.isSupported()) {   // the built-in player gave up: try hls.js once, free of charge
      P.forceHls = true;
      dbg('switching to hls.js');
      clearTimeout(P.retryTimer);
      P.retryTimer = setTimeout(load, 200);
      return;
    }
    P.attempt++;
    if (P.attempt < 4) {
      setStatus('Reconnecting…');
      setSpinner(true);
      clearTimeout(P.retryTimer);
      P.retryTimer = setTimeout(load, 800 * P.attempt);
      return;
    }
    stopMedia();
    setSpinner(false);
    setStatus('');
    showErr("Can't play this channel", 'Press OK to try again, or CH + / CH - for another channel.');
  }
  function showErr(title, text) {
    P.err = true;
    var e = $('playErr');
    e.querySelector('h2').textContent = title;
    e.querySelector('p').textContent = text;
    e.style.display = 'block';
    showHUD(true);
  }
  function hideErr() { P.err = false; $('playErr').style.display = 'none'; }

  function updateHUD() {
    var ch = P.ch;
    if (!ch) return;
    $('hud-num').textContent = ch.num || '';
    $('hud-name').textContent = ch.name;
    $('hud-q').textContent = ch.q;
    setLogo($('hud-logo'), ch);
    $('hud-fav').classList.toggle('on', isFav(ch));
    var e = epg[ch.id];
    $('hud-now').textContent = e && e.now ? e.now.title : (S.source.kind === 'xtream' ? '' : ch.cat);
    $('hud-bar-fill').style.width = progress(e && e.now) + '%';
    $('hud-next').textContent = e && e.next ? 'Next at ' + clock(e.next.start) + '  ·  ' + e.next.title : '';
  }
  function showHUD(sticky) {
    $('hud').classList.add('on');
    clearTimeout(P.hudTimer);
    if (!sticky) P.hudTimer = setTimeout(function () { $('hud').classList.remove('on'); }, 5000);
  }

  function zap(d) {
    var n = S.zap.length;
    if (!n) return;
    closeDrawer();
    P.idx = (P.idx + d + n) % n;
    P.ch = S.zap[P.idx];
    P.attempt = 0;
    stopMedia();
    hideErr();
    setSpinner(true);
    updateHUD();
    showHUD();
    wantEPG(P.ch);
    clearTimeout(P.zapTimer);
    // Wait out quick CH presses so the provider sees one connection, not ten
    P.zapTimer = setTimeout(function () { startStream(S.zap[P.idx]); }, 300);
  }
  function leavePlayer() {
    clearTimeout(P.zapTimer);
    clearTimeout(P.digitTimer);
    P.digits = '';
    $('numEntry').style.display = 'none';
    stopMedia();
    setSpinner(false);
    setStatus('');
    hideErr();
    closeDrawer();
    $('hud').classList.remove('on');
    show('browse');
    var at = B.items.indexOf(P.ch);
    B.list.setItems(B.items, at >= 0 ? at : B.list.sel);
    setPane('list');
    // recents/favorites counts may have changed
    B.railItems = railList();
    B.rail.setItems(B.railItems, B.railIdx);
    B.rail.setSel(B.railIdx);
  }

  // channel drawer
  function openDrawer() {
    if (P.drawer) return;
    P.drawer = true;
    $('drawer').classList.add('on');
    if (!P.dlist) {
      P.dlist = new ListView($('drawerList'), 92, function (ch) {
        var r = el('div', 'lv-row dr-row' + (P.ch && P.ch.id === ch.id ? ' cur' : ''));
        r.appendChild(el('div', 'num', ch.num ? String(ch.num) : ''));
        var logo = el('div', 'ch-logo');
        setLogo(logo, ch);
        r.appendChild(logo);
        r.appendChild(el('div', 'nm', ch.name));
        return r;
      }, {
        pick: function (i) { drawerPlay(i); },
        hover: function (i) { P.dlist.setSel(i); }
      });
    }
    P.dlist.setItems(S.zap, P.idx);
    P.dlist.setActive(true);
    clearTimeout(P.hudTimer);
    $('hud').classList.remove('on');
  }
  function closeDrawer() {
    P.drawer = false;
    $('drawer').classList.remove('on');
  }
  function drawerPlay(i) {
    P.idx = i;
    closeDrawer();
    startStream(S.zap[i]);
  }

  // channel number entry
  function digit(k) {
    P.digits = (P.digits + k).slice(-4);
    var n = $('numEntry');
    n.textContent = P.digits;
    n.style.display = 'block';
    clearTimeout(P.digitTimer);
    P.digitTimer = setTimeout(commitDigits, 1800);
  }
  function commitDigits() {
    clearTimeout(P.digitTimer);
    var num = parseInt(P.digits, 10);
    P.digits = '';
    $('numEntry').style.display = 'none';
    if (!num) return;
    var ch = S.byNum[num];
    if (!ch) { toast('No channel ' + num, 1800); return; }
    var i = S.zap.indexOf(ch);
    if (i < 0) { S.zap = S.chans; i = S.chans.indexOf(ch); }
    closeDrawer();
    P.idx = i;
    startStream(ch);
  }

  function playerKey(k) {
    if (P.err && k === 'ok') { hideErr(); P.attempt = 0; load(); return; }
    if (P.drawer) {
      if (k === 'up') P.dlist.setSel(P.dlist.sel - 1);
      else if (k === 'down') P.dlist.setSel(P.dlist.sel + 1);
      else if (k === 'chup') P.dlist.setSel(P.dlist.sel - P.dlist.visibleCount());
      else if (k === 'chdn') P.dlist.setSel(P.dlist.sel + P.dlist.visibleCount());
      else if (k === 'ok') drawerPlay(P.dlist.sel);
      else if (k === 'back' || k === 'right') closeDrawer();
      return;
    }
    var v = $('video');
    if (k >= '0' && k <= '9' && k.length === 1) { digit(k); return; }
    switch (k) {
      case 'up': case 'down': case 'left': openDrawer(); break;
      case 'chup': zap(1); break;
      case 'chdn': zap(-1); break;
      case 'ok': if (P.digits) commitDigits(); else showHUD(); break;
      case 'back': case 'stop': leavePlayer(); break;
      case 'yellow': toggleFav(P.ch); updateHUD(); showHUD(); break;
      case 'play': try { v.play(); } catch (e) {} break;
      case 'pause': try { v.pause(); } catch (e) {} break;
      case 'playpause': if (v.paused) v.play(); else v.pause(); break;
      case 'blue': toggleDebug(); break;
    }
  }

  // ---------------------------------------------------------------- settings
  var T = { i: 0, items: [] };
  function toggleDebug() {
    debugOn = !debugOn;
    $('debug').classList.toggle('on', debugOn);
    if (debugOn) $('debug').textContent = logLines.join('\n');
  }
  function settingsItems() {
    var src = S.source;
    var about = 'Antenna IPTV ' + VERSION + ' for LG webOS';
    return [
      { label: 'Source', sub: src ? (src.kind === 'xtream' ? src.name + '  ·  ' + (src.maxConnections || 1) + ' connection' + ((src.maxConnections || 1) > 1 ? 's' : '') : src.name) : '' },
      { label: 'Adult categories', sub: S.hideAdult ? 'Hidden' : 'Shown', act: toggleAdult },
      { label: 'Refresh channels', act: refreshLineup },
      { label: 'Torrent server (NAS)', sub: store.get('torrentServer', '') || 'Not set', act: editNas },
      { label: 'Switch source or sign out', act: signOut },
      { label: 'Show debug log', sub: debugOn ? 'On' : 'Off', act: function () { toggleDebug(); paintSettings(); } },
      { label: 'About', sub: about }
    ];
  }
  function paintSettings() {
    var list = $('setList');
    list.innerHTML = '';
    T.items = settingsItems();
    T.items.forEach(function (it, n) {
      var r = el('div', 'set-row' + (n === T.i ? ' focus' : ''));
      r.appendChild(el('span', '', it.label));
      r.appendChild(el('span', 'sub', it.sub || ''));
      r.addEventListener('click', function () { T.i = n; if (it.act) it.act(); else paintSettings(); });
      list.appendChild(r);
    });
    $('set-foot').textContent = 'Back to return to your channels';
  }
  // Stremio's streaming server on the home network (a NAS): torrents picked on the TV play through it
  function editNas() {
    var f = $('f-nas'), inp = $('in-nas');
    f.style.display = 'flex';
    f.classList.add('focus');
    inp.value = store.get('torrentServer', '') || 'http://';
    inp.focus();
  }
  function saveNas(v) {
    var s = String(v || '').trim().replace(/\/+$/, '');
    if (s === 'http:' || s === 'http://') s = '';
    if (s && !/^https?:\/\//i.test(s)) s = 'http://' + s;
    if (s && !/:\d+$/.test(s.replace(/^https?:\/\//i, ''))) s += ':11470';
    store.set('torrentServer', s);
    $('f-nas').style.display = 'none';
    paintSettings();
    toast(s ? 'Torrent server: ' + s : 'Torrent server removed', 2500);
  }
  function openSettings() { T.i = 0; show('settings'); paintSettings(); }
  function settingsKey(k) {
    if (k === 'up') { T.i = Math.max(0, T.i - 1); paintSettings(); }
    else if (k === 'down') { T.i = Math.min(T.items.length - 1, T.i + 1); paintSettings(); }
    else if (k === 'ok') { var it = T.items[T.i]; if (it && it.act) it.act(); }
    else if (k === 'back') show('browse');
  }
  function toggleAdult() {
    store.set('hideAdult', !S.hideAdult);
    adopt(S.source, S.lineup);
    B.railItems = railList();
    B.rail.setItems(B.railItems, 0);
    if (S.cat !== 'all' && S.cat !== 'fav' && S.cat !== 'recent' && !S.byCat[S.cat]) S.cat = 'all';
    openCat(S.cat);
    paintSettings();
  }
  function refreshLineup() {
    var src = S.source;
    toast('Refreshing channels…', 8000);
    loadSource(src).then(function (lineup) {
      saveLineup(src, lineup);
      adopt(src, lineup);
      toast('Channels updated', 2000);
      show('browse');
      enterBrowse();
    }).catch(function (e) { toast(friendly(e), 4000); });
  }
  function signOut() {
    store.del('source');
    stopMedia();
    P.ch = null;
    $('in-pass').value = '';
    showLogin('Signed out.');
  }

  // ---------------------------------------------------------------- opened by a phone ("Play on TV")
  // The phone asks the TV's own remote service to open this app with launch parameters:
  //   { play: { id: <stream id> } }                 a channel of the account this TV is signed in to
  //   { play: { url: <address>, name, logo } }       a channel from a playlist, played as it is
  //   { vod: { url, title, sub, startAt, link, subs } }  a movie or episode (vod.js), with the phone's address to report to
  function launchParams() {
    try {
      var ps = window.PalmSystem || window.webOSSystem;
      if (ps && ps.launchParams) return JSON.parse(ps.launchParams);
    } catch (e) { dbg('launch params unreadable:', String(e.message || e).slice(0, 60)); }
    return {};
  }
  // Every request from a phone says how to reach it (so torrents picked on the TV can stream through it) and
  // carries its Stremio sign-in
  function rememberPhone(ph) {
    var list = store.get('phones', []).filter(function (x) { return x.url !== ph.url && x.name !== ph.name; });
    list.unshift({ url: ph.url, name: ph.name || 'your phone', at: Date.now() });
    store.set('phones', list.slice(0, 4));
  }
  function onLaunch(p) {
    if (p && p.phone && p.phone.url) rememberPhone(p.phone);
    if (p && typeof p.torrentServer === 'string') { store.set('torrentServer', p.torrentServer.replace(/\/+$/, '')); dbg('torrent server set'); }
    if (p && p.stremioKey && VOD && VOD.stremio && !VOD.stremio.signedIn) {
      VOD.stremio.setKey(p.stremioKey, p.stremioEmail || '');
      dbg('signed in to Stremio with the phone\'s account');
    }
    if (p && p.vod && VOD) {
      dbg('movie from a phone:', String(p.vod.title || '').slice(0, 60));
      if (S.booted) VOD.launch(p.vod); else S.pendingVod = p.vod;   // after boot has picked its first screen
      return;
    }
    // Dev builds only (they have a log address): open Movies or Series by itself, for testing on a TV without pressing
    // its buttons. {devOpen: 'movie'|'series', devTitle: <grid index>, devPlay: true}
    if (p && p.devOpen && CFG.logUrl && VOD) {
      var go = function () { if (S.source && S.source.kind === 'xtream') VOD.open(p.devOpen); else setTimeout(go, 1000); };
      setTimeout(go, 1500);
      if (p.devTitle != null) setTimeout(function () { VOD.openTitle(+p.devTitle); }, 9000);
      if (p.devPlay) setTimeout(function () { VOD.pressFirst(); }, 13000);
      return;
    }
    if (!p || !p.play) return;
    if (VOD && VOD.busy()) VOD.stop();
    dbg('opened by a phone:', JSON.stringify(p.play).slice(0, 140).replace(/(user|pass)[^,}]*/g, '$1…'));
    S.pendingPlay = p.play;
    runPending();
  }
  function runPending() {
    var p = S.pendingPlay;
    if (!p || !S.source || !S.chans.length || !B.list) return;   // waits for the channel list to load
    S.pendingPlay = null;
    var ch = null;
    if (p.url) {
      ch = { id: 'sent:' + p.url, num: 0, raw: p.name || '', name: p.name || 'Channel', q: '', icon: p.logo || '', cat: '', url: p.url, sent: true };
      S.zap = [ch];
    } else {
      ch = S.byId[p.id] || null;
      if (ch) S.zap = B.items.indexOf(ch) >= 0 ? B.items : S.chans;
    }
    if (!ch) { toast("That channel isn't in this TV's list. Refresh the channels in Settings.", 5000); return; }
    startPlayer(S.zap.indexOf(ch));
  }

  // ---------------------------------------------------------------- keys and lifecycle
  function keyName(e) {
    switch (e.keyCode) {
      case 37: return 'left'; case 38: return 'up'; case 39: return 'right'; case 40: return 'down';
      case 13: return 'ok';
      case 461: case 27: case 8: case 10009: return 'back';
      case 427: case 33: return 'chup';
      case 428: case 34: return 'chdn';
      case 403: return 'red'; case 404: return 'green'; case 405: return 'yellow'; case 406: return 'blue';
      case 415: return 'play'; case 19: return 'pause'; case 413: return 'stop'; case 179: return 'playpause';
      case 412: return 'rew'; case 417: return 'ff';
    }
    if (e.keyCode >= 48 && e.keyCode <= 57) return String(e.keyCode - 48);
    if (e.keyCode >= 96 && e.keyCode <= 105) return String(e.keyCode - 96);
    if (e.key === 'y') return 'yellow';      // desktop testing
    if (e.key === 'b') return 'blue';
    return '';
  }
  document.addEventListener('keydown', function (e) {
    if (e.target && e.target.tagName === 'INPUT') return;   // the fields handle their own keys
    var k = keyName(e);
    if (!k) return;
    e.preventDefault();
    if (S.screen === 'login') loginKey(k);
    else if (S.screen === 'browse') browseKey(k);
    else if (S.screen === 'player') playerKey(k);
    else if (S.screen === 'settings') settingsKey(k);
    else if (VOD && VOD.handles(S.screen)) VOD.key(k);
  }, true);

  document.addEventListener('webOSRelaunch', function (e) {
    try { if (window.PalmSystem && window.PalmSystem.activate) window.PalmSystem.activate(); } catch (x) {}
    var p = (e && e.detail && (e.detail.play || e.detail.vod)) ? e.detail : launchParams();
    onLaunch(p);
  });

  // Hands the provider its connection back when the app goes to the background
  var resumeCh = null;
  document.addEventListener('visibilitychange', function () {
    if (document.hidden && VOD) VOD.onHidden();
    if (document.hidden) {
      if (S.screen === 'player' && P.active) { resumeCh = P.ch; stopMedia(); dbg('hidden: stream stopped'); }
    } else if (resumeCh && S.screen === 'player') {
      var ch = resumeCh; resumeCh = null;
      dbg('visible: resuming', ch.name);
      startStream(ch);
    } else {
      resumeCh = null;
    }
  });

  // The video's own events
  function initVideo() {
    var v = $('video');
    nativeHls = !!(v.canPlayType && v.canPlayType('application/vnd.apple.mpegurl'));
    v.addEventListener('playing', function () {
      if (!P.active) return;
      clearTimeout(P.loadTimer);
      setSpinner(false);
      setStatus('');
      hideErr();
      var used = P.fmts[P.attempt % P.fmts.length];
      if (used && used !== 'url' && S.source && S.source.id) store.set('fmt.' + S.source.id, used);
      P.attempt = 0;
      dbg('playing', v.videoWidth + 'x' + v.videoHeight, used ? '(' + used + ')' : '');
    });
    v.addEventListener('waiting', function () { if (P.active) setSpinner(true); });
    v.addEventListener('error', function () {
      if (!P.active) return;
      fail('media error ' + (v.error ? v.error.code + (v.error.message ? ' ' + v.error.message : '') : ''));
    });
    v.addEventListener('ended', function () { if (P.active) fail('stream ended'); });
    var last = -1, still = 0;
    setInterval(function () {
      if (S.screen !== 'player' || !P.active || P.err || v.paused || !v.currentTime) { still = 0; return; }
      if (v.currentTime === last) { if (++still >= 4) { still = 0; fail('stalled'); } }
      else { last = v.currentTime; still = 0; }
    }, 3000);
  }

  // ---------------------------------------------------------------- Movies & Series (vod.js)
  var VOD = null;
  function goLive() {
    if (S.source && B.rail) { show('browse', true); B.railItems = railList(); B.rail.setItems(B.railItems, B.railIdx); B.rail.setSel(B.railIdx); setPane('rail'); }
    else if (S.source) show('login', true);
    else showLogin();
  }
  // Where a phone's movie hands the screen back to
  function goBack(name) {
    if (name === 'player' || name === 'browse' || name === 'settings' || !name) {
      if (S.source && B.rail) { show('browse', true); B.list.setItems(B.items, B.list.sel); setPane('list'); }
      else if (S.source) show('login', true);
      else showLogin();
    } else if (name === 'login') {
      if (S.source && B.rail) goBack('browse'); else if (S.source) show('login', true); else showLogin();
    } else show(name, true);
  }
  function makeVod() {
    if (!window.AntennaVod) return null;
    try {
      var stremio = null;
      try { if (window.AntennaStremio) stremio = window.AntennaStremio({ store: store, dbg: dbg, S: S }); } catch (e) { dbg('Stremio failed to start:', String(e.message || e)); }
      return window.AntennaVod({ stremio: stremio, $: $, el: el, store: store, S: S, dbg: dbg, toast: toast, getJSON: getJSON, getText: getText, xt: xt,
        friendly: friendly, isAdult: isAdult, norm: norm, ListView: ListView, show: show, goLive: goLive, goBack: goBack,
        leaveLive: leavePlayer, toggleDebug: toggleDebug });
    } catch (e) { dbg('Movies & Series failed to start:', String(e.message || e)); return null; }
  }

  // ---------------------------------------------------------------- the phones that know this TV
  // While something plays, the TV tells the phones it knows what it is (every 2.5 s), so opening Antenna on a phone
  // makes it the remote straight away; the answers carry that phone's presses. A movie a phone sent reports on its own line.
  var presence = { busy: false };
  function presenceState() {
    if (VOD && VOD.busy()) {
      if (VOD.hasLink()) return null;
      var v = VOD.phoneState();
      return v ? { state: 'vod', vod: v } : null;
    }
    if (S.screen === 'player' && P.ch && !P.ch.sent) {
      var e = epg[P.ch.id];
      return { state: 'live', paused: $('video').paused, playing: { streamId: +P.ch.id || 0, num: P.ch.num || 0, name: P.ch.name, title: e && e.now ? e.now.title : null } };
    }
    return null;
  }
  function phoneCommand(c) {
    var a = c && c.action;
    if (!a) return;
    dbg('phone (remote):', a);
    if (VOD && VOD.busy()) { VOD.phoneCommand(c); return; }
    if (S.screen !== 'player') return;
    var v = $('video');
    if (a === 'stop') leavePlayer();
    else if (a === 'pause') { if (v.paused) { var pr = v.play(); if (pr && pr.catch) pr.catch(function () {}); } else v.pause(); }
    else if (a === 'next') zap(1);
    else if (a === 'previous') zap(-1);
  }
  setInterval(function () {
    var phones = store.get('phones', []);
    if (!phones.length || presence.inflight) return;
    var st = presenceState();
    if (!st) {
      if (!presence.busy) return;
      st = { state: 'idle' };   // say once that it stopped
    }
    presence.busy = st.state !== 'idle';
    var q = encodeURIComponent(JSON.stringify(st));
    presence.inflight = phones.length > 2 ? 2 : phones.length;
    phones.slice(0, 2).forEach(function (ph) {
      var x = new XMLHttpRequest();
      x.open('GET', ph.url + '/state?s=' + q, true);
      x.timeout = 2000;
      x.onload = function () {
        presence.inflight--;
        var j = null;
        try { j = JSON.parse(x.responseText); } catch (e) {}
        if (j && j.cmds) j.cmds.forEach(phoneCommand);
      };
      x.onerror = x.ontimeout = function () { presence.inflight--; };
      x.send();
    });
  }, 2500);

  // ---------------------------------------------------------------- start
  function boot() {
    dbg('Antenna', VERSION, 'starting;', 'native HLS:', !!($('video').canPlayType && $('video').canPlayType('application/vnd.apple.mpegurl')),
      '| fetch:', typeof fetch, '|', navigator.userAgent.replace(/^Mozilla\/5.0 /, '').slice(0, 90));
    initLogin();
    initVideo();
    $('in-nas').addEventListener('keydown', function (e) {
      if (e.keyCode === 13) { e.preventDefault(); $('in-nas').blur(); saveNas($('in-nas').value); }
      else if (e.keyCode === 461 || e.keyCode === 27) { e.preventDefault(); $('in-nas').blur(); $('f-nas').style.display = 'none'; }
    });
    VOD = makeVod();
    if (CFG.logUrl) dbg('launch params:', JSON.stringify(launchParams()).slice(0, 200).replace(/(user|pass)[^,}]*/g, '$1…'), '| movies module:', !!VOD);
    onLaunch(launchParams());   // opened by a phone: remembered until the channel list is ready
    bootScreens();
    S.booted = true;
    if (S.pendingVod) { var v = S.pendingVod; S.pendingVod = null; VOD.launch(v); }
  }
  function bootScreens() {
    var src = store.get('source', null);
    if (src && src.dev && !CFG.dev) { store.del('source'); src = null; }   // a test sign-in never outlives a dev build
    if (!src && CFG.dev && CFG.dev.xtream) {
      // Dev builds only (Tools/package_lg.sh --dev): sign in to a test server by itself so nothing has to be typed
      var d = CFG.dev.xtream;
      src = { kind: 'xtream', server: d.server, user: d.user, pass: d.pass, name: hostOf(d.server) + ' (test)', dev: true };
      src.id = srcId(src);
      store.set('source', src);
    }
    dbg('saved account:', src ? src.kind + (src.dev ? ' (test)' : '') : 'none');
    if (!src) { showLogin(); return; }
    var cached = readCached(src);
    if (cached && Date.now() - cached.t < CACHE_MINUTES * 60e3) {
      adopt(src, cached);
      enterBrowse();
      return;
    }
    show('login');
    $('login').classList.add('loading');
    S.busy = true;
    loginMsg('Loading your channels…', true);
    loadSource(src).then(function (lineup) {
      saveLineup(src, lineup);
      adopt(src, lineup);
      S.busy = false;
      enterBrowse();
    }).catch(function (e) {
      S.busy = false;
      dbg('load failed:', String(e.message || e));
      if (cached) { adopt(src, cached); enterBrowse(); toast('Offline: showing the saved channel list', 4000); }
      else showLogin(friendly(e));
    });
  }

  window.ANTENNA = { S: S, P: P, epg: epg, dbg: dbg };   // for debugging from a browser console
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', boot);
  else boot();
})();
