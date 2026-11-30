/* Antenna for LG webOS: Movies & Series.
 * The provider's own movies and series (Xtream VOD), a title page with seasons and episodes, and a movie player
 * with pause, seek, resume, subtitles and audio tracks. A phone can also send a movie here ("Play on TV"): then
 * the TV reports what it is doing to the phone every 2 seconds, and the phone's answer carries its remote's
 * button presses (pause, seek, subtitles, stop). app.js creates this with its helpers (window.AntennaVod(kit)). */
(function () {
  'use strict';

  window.AntennaVod = function (K) {
    var $ = K.$, el = K.el, store = K.store, S = K.S, dbg = K.dbg, toast = K.toast;
    var ST = K.stremio;   // stremio.js: the Stremio account and add-ons
    var SCREENS = ['vod', 'vtitle', 'vplayer'];

    // ---------------------------------------------------------------- names, years, times
    function cleanName(raw) {
      var n = String(raw || '').trim();
      n = n.replace(/^\s*\|?[A-Z0-9]{2,4}\|\s*/, '').replace(/^\s*\[[A-Z0-9]{2,4}\]\s*/, '').replace(/^\s*[A-Z]{2,3}\s+-\s+/, '');
      return n.replace(/\s{2,}/g, ' ').trim() || String(raw || '').trim();
    }
    function splitYear(name) {
      var m = /^(.*?)[\s\-–]*[\(\[]?((?:19|20)\d{2})[\)\]]?\s*$/.exec(name);
      return m && m[1].trim() ? { name: m[1].trim(), year: m[2] } : { name: name, year: '' };
    }
    function hms(sec) {
      sec = Math.max(0, Math.floor(sec || 0));
      var h = Math.floor(sec / 3600), m = Math.floor(sec / 60) % 60, s = sec % 60;
      return (h ? h + ':' + (m < 10 ? '0' : '') : '') + m + ':' + (s < 10 ? '0' : '') + s;
    }
    function mins(sec) { var m = Math.round((sec || 0) / 60); return m >= 60 ? Math.floor(m / 60) + ' h ' + (m % 60) + ' min' : m + ' min'; }
    function initial(name) { return (String(name).match(/[A-Za-z0-9]/) || ['?'])[0].toUpperCase(); }
    function posterBox(box, url, name) {
      box.innerHTML = '';
      box.textContent = '';
      if (!url) { box.appendChild(el('span', 'pi', initial(name))); return; }
      var img = new Image();
      img.onerror = function () { if (img.parentNode) box.removeChild(img); box.appendChild(el('span', 'pi', initial(name))); };
      img.src = url;
      box.appendChild(img);
    }

    // ---------------------------------------------------------------- the provider's catalogue
    var D = { cats: {}, items: {}, all: {}, allLoading: {} };
    function src() { return S.source; }
    function api(action, extra) { return K.xt(src(), action, extra); }
    function loadCats(kind) {
      if (D.cats[kind]) return Promise.resolve(D.cats[kind]);
      return K.getJSON(api(kind === 'movie' ? 'get_vod_categories' : 'get_series_categories'), 40000).then(function (a) {
        var list = (Array.isArray(a) ? a : []).map(function (c) { return { id: String(c.category_id), name: String(c.category_name || 'Other') }; });
        D.cats[kind] = list;
        dbg(kind, 'categories:', list.length);
        return list;
      });
    }
    function visibleCats(kind) {
      return (D.cats[kind] || []).filter(function (c) { return !(S.hideAdult && K.isAdult(c.name)); });
    }
    function adultCatSet(kind) {
      var a = {};
      (D.cats[kind] || []).forEach(function (c) { if (K.isAdult(c.name)) a[c.id] = 1; });
      return a;
    }
    function toItem(kind, o) {
      var name = cleanName(o.name), y = splitYear(name);
      if (kind === 'movie') {
        return { kind: 'movie', id: o.stream_id, name: y.name, year: y.year || String(o.year || ''), icon: o.stream_icon || '',
          cat: String(o.category_id), ext: o.container_extension || 'mp4', rating: o.rating ? String(o.rating) : '', added: +o.added || 0 };
      }
      return { kind: 'series', id: o.series_id, name: y.name, year: y.year || String(o.releaseDate || o.release_date || '').slice(0, 4),
        icon: o.cover || '', cat: String(o.category_id), rating: o.rating ? String(o.rating) : '', plot: o.plot || '', added: +o.last_modified || 0 };
    }
    function loadCat(kind, catId) {
      var key = kind + '|' + catId;
      if (D.items[key]) return Promise.resolve(D.items[key]);
      var action = kind === 'movie' ? 'get_vod_streams' : 'get_series';
      return K.getJSON(api(action, '&category_id=' + encodeURIComponent(catId)), 60000).then(function (a) {
        var list = (Array.isArray(a) ? a : []).filter(function (o) { return (kind === 'movie' ? o.stream_id : o.series_id) != null; })
          .map(function (o) { return toItem(kind, o); });
        D.items[key] = list;
        dbg(kind, 'category', catId, ':', list.length, 'titles; first', list[0] ? list[0].name + ' (' + (list[0].ext || '') + ')' : 'none');
        return list;
      });
    }
    // Search needs everything: loaded once, on the first search, and kept small
    function loadAll(kind) {
      if (D.all[kind]) return Promise.resolve(D.all[kind]);
      if (D.allLoading[kind]) return D.allLoading[kind];
      var action = kind === 'movie' ? 'get_vod_streams' : 'get_series';
      D.allLoading[kind] = K.getJSON(api(action), 120000).then(function (a) {
        var adult = adultCatSet(kind);
        var list = (Array.isArray(a) ? a : []).filter(function (o) { return (kind === 'movie' ? o.stream_id : o.series_id) != null; })
          .map(function (o) { return toItem(kind, o); });
        D.all[kind] = { list: list, adult: adult };
        D.allLoading[kind] = null;
        return D.all[kind];
      }, function (e) { D.allLoading[kind] = null; throw e; });
      return D.allLoading[kind];
    }

    // ---------------------------------------------------------------- where you left off (this TV, this account)
    function posKey(p) { return p.kind === 'movie' ? 'm' + p.id : 'e' + p.epId; }
    function positions() { return src() ? store.get('vpos.' + src().id, {}) : {}; }
    function savedPos(p) { var e = positions()[posKey(p)]; return e && e.t > 30 && (!e.d || e.t < e.d * 0.95) ? e.t : 0; }
    function savePos(p, t, d, final) {
      // A Stremio title's progress goes to the Stremio account (Continue watching on every device)
      if (p.kind === 'stremio') { if (ST && p.st) ST.recordProgress(p.st.meta, p.st.videoId, p.st.nextId, t, d, !!final); return; }
      if (!src() || p.sent) return;
      var all = positions(), k = posKey(p), keys;
      var done = d > 0 && t >= d * 0.95;
      if (done) delete all[k]; else all[k] = { t: Math.floor(t), d: Math.floor(d || 0), at: Date.now() };
      keys = Object.keys(all);
      if (keys.length > 400) {
        keys.sort(function (a, b) { return all[a].at - all[b].at; });
        keys.slice(0, keys.length - 400).forEach(function (x) { delete all[x]; });
      }
      store.set('vpos.' + src().id, all);
      // Continue watching: one entry per movie or series, the series at its last episode
      var cw = continueList().filter(function (c) { return !(c.kind === p.kind && c.id === p.id); });
      if (!(done && p.kind === 'movie')) {
        cw.unshift({ kind: p.kind, id: p.id, name: p.itemName, icon: p.icon, ext: p.ext, year: p.year,
          ep: p.kind === 'series' ? { id: p.epId, ext: p.ext, season: p.season, num: p.num, title: p.epTitle } : null,
          t: done ? 0 : Math.floor(t), d: Math.floor(d || 0), done: done, at: Date.now() });
      }
      if (cw.length > 40) cw.length = 40;
      store.set('cw.' + src().id, cw);
    }
    function continueList() { return src() ? store.get('cw.' + src().id, []) : []; }

    // ---------------------------------------------------------------- a poster grid that draws only what is on screen
    function GridView(host, cols, cellW, rowH, build, handlers) {
      this.host = host; this.cols = cols; this.cellW = cellW; this.rowH = rowH; this.build = build; this.h = handlers || {};
      this.inner = el('div', 'lv-inner');
      host.innerHTML = '';
      host.appendChild(this.inner);
      this.items = []; this.sel = 0; this.top = 0; this.rows = {}; this.active = false;
      var self = this, moved = false;
      host.addEventListener('wheel', function (e) {
        e.preventDefault();
        self.top = Math.max(0, Math.min(self.maxTop(), self.top + (e.deltaY > 0 ? 1 : -1) * self.rowH));
        self.render();
      }, { passive: false });
      host.addEventListener('mousemove', function () { moved = true; });
      host.addEventListener('mouseover', function (e) {
        var c = e.target.closest && e.target.closest('.g-cell');
        if (c && moved && self.h.hover) self.h.hover(+c.getAttribute('data-i'));
      });
      host.addEventListener('click', function (e) {
        var c = e.target.closest && e.target.closest('.g-cell');
        if (c && self.h.pick) self.h.pick(+c.getAttribute('data-i'));
      });
    }
    GridView.prototype.rowCount = function () { return Math.ceil(this.items.length / this.cols); };
    GridView.prototype.viewH = function () { return this.host.clientHeight || 800; };
    GridView.prototype.maxTop = function () { return Math.max(0, this.rowCount() * this.rowH - this.viewH()); };
    GridView.prototype.setItems = function (items, sel) {
      this.items = items;
      this.inner.innerHTML = '';
      this.rows = {};
      this.inner.style.height = this.rowCount() * this.rowH + 'px';
      this.top = 0;
      this.setSel(sel || 0);
    };
    GridView.prototype.setSel = function (i) {
      var n = this.items.length;
      this.sel = n ? Math.max(0, Math.min(n - 1, i)) : 0;
      var y = Math.floor(this.sel / this.cols) * this.rowH, vh = this.viewH();
      if (y < this.top) this.top = y;
      else if (y + this.rowH > this.top + vh) this.top = y + this.rowH - vh;
      this.top = Math.max(0, Math.min(this.maxTop(), this.top));
      this.render();
    };
    GridView.prototype.setActive = function (b) { this.active = b; this.render(); };
    GridView.prototype.render = function () {
      var rh = this.rowH, vh = this.viewH(), cols = this.cols;
      var first = Math.max(0, Math.floor(this.top / rh) - 1), last = Math.min(this.rowCount() - 1, Math.ceil((this.top + vh) / rh) + 1);
      var k, r, c, i, row;
      for (k in this.rows) {
        if (+k < first || +k > last) { if (this.rows[k].parentNode) this.rows[k].parentNode.removeChild(this.rows[k]); delete this.rows[k]; }
      }
      for (r = first; r <= last; r++) {
        row = this.rows[r];
        if (!row) {
          row = el('div', 'g-row');
          row.style.top = r * rh + 'px';
          row.style.height = rh + 'px';
          for (c = 0; c < cols; c++) {
            i = r * cols + c;
            if (i >= this.items.length) break;
            var cell = this.build(this.items[i], i);
            cell.classList.add('g-cell');
            cell.setAttribute('data-i', i);
            cell.style.left = c * this.cellW + 'px';
            row.appendChild(cell);
          }
          this.inner.appendChild(row);
          this.rows[r] = row;
        }
        for (c = 0; c < row.children.length; c++) {
          row.children[c].classList.toggle('sel', +row.children[c].getAttribute('data-i') === this.sel && this.active);
        }
      }
      this.inner.style.transform = 'translateY(' + (-this.top) + 'px)';
    };

    // ---------------------------------------------------------------- browse movies or series
    var B = { kind: 'movie', rail: null, grid: null, railItems: [], railIdx: 0, pane: 'rail', key: '', items: [], query: '', timer: null, req: 0 };

    function hasProvider() { return S.source && S.source.kind === 'xtream'; }
    function goLinks(kind) {
      var out = [];
      [['movie', 'Go to Movies'], ['series', 'Go to Series'], ['stremio', 'Go to Stremio']].forEach(function (g) {
        if (g[0] !== kind && (g[0] === 'stremio' ? !!ST : hasProvider())) out.push({ k: 'go:' + g[0], name: g[1] });
      });
      return out;
    }
    function railFor(kind) {
      if (kind === 'stremio') return stremioRail();
      var a = [{ k: 'search', name: 'Search' }];
      var cw = continueList().filter(function (c) { return c.kind === kind && !c.done; });
      if (cw.length) a.push({ k: 'continue', name: 'Continue watching', n: cw.length });
      a = a.concat(goLinks(kind));
      a.push({ k: 'live', name: 'Back to Live TV' });
      a.push({ k: '_sep', name: 'CATEGORIES' });
      visibleCats(kind).forEach(function (c) { a.push({ k: 'c:' + c.id, name: c.name }); });
      return a;
    }
    function buildRailRow(it) {
      if (it.k.charAt(0) === '_') return el('div', 'lv-row rail-sep', it.name);
      var r = el('div', 'lv-row rail-row' + (it.k === B.key ? ' cur' : ''));
      r.appendChild(el('span', 'nm', it.name));
      if (it.n != null) r.appendChild(el('span', 'n', String(it.n)));
      return r;
    }
    function buildCell(it) {
      var c = el('div', 'p-cell');
      var box = el('div', 'p-img');
      posterBox(box, it.icon, it.name);
      c.appendChild(box);
      if (it.progress) { var bar = el('div', 'p-bar'), f = el('i'); f.style.width = it.progress + '%'; bar.appendChild(f); c.appendChild(bar); }
      c.appendChild(el('div', 'p-name', it.name));
      c.appendChild(el('div', 'p-sub', it.sub || [it.year, it.rating && it.rating !== '0' ? '★ ' + it.rating : ''].filter(Boolean).join('  ·  ')));
      return c;
    }
    function setupBrowse() {
      if (B.rail) return;
      B.rail = new K.ListView($('vrailList'), 84, buildRailRow, {
        pick: function (i) { B.railIdx = i; railOk(); },
        hover: function (i) { if (B.railItems[i] && B.railItems[i].k.charAt(0) !== '_') { setPane('rail'); B.railIdx = i; B.rail.setSel(i); } }
      });
      B.grid = new GridView($('vGrid'), 6, 226, 430, buildCell, {
        pick: function (i) { B.grid.setSel(i); openItem(B.items[i]); },
        hover: function (i) { setPane('grid'); B.grid.setSel(i); }
      });
      var q = $('vq');
      q.addEventListener('input', function () {
        B.query = q.value;
        clearTimeout(B.timer);
        B.timer = setTimeout(function () { openKey('search', true); }, 350);
      });
      q.addEventListener('keydown', function (e) {
        if (e.keyCode === 13) { e.preventDefault(); q.blur(); if (B.items.length) setPane('grid'); }
        else if (e.keyCode === 461 || e.keyCode === 27) { e.preventDefault(); q.blur(); q.classList.remove('on'); setPane('rail'); }
      });
    }
    function open(kind) {
      if (ST) ST.stopLink();
      if (kind === 'stremio') { openStremio(); return; }
      setupBrowse();
      B.kind = kind;
      $('vKind').textContent = kind === 'movie' ? 'Movies' : 'Series';
      K.show('vod', true);
      B.railItems = [{ k: '_sep', name: 'LOADING…' }];
      B.rail.setItems(B.railItems, 0);
      B.grid.setItems([], 0);
      $('vTitle').textContent = kind === 'movie' ? 'Movies' : 'Series';
      $('vCount').textContent = '';
      empty('Loading the categories…');
      loadCats(kind).then(function () {
        if (B.kind !== kind) return;
        B.railItems = railFor(kind);
        var start = store.get('vcat.' + src().id + '.' + kind, '');
        var at = indexOfRail(start);
        if (at < 0) at = indexOfRail('continue');
        if (at < 0) { for (var i = 0; i < B.railItems.length; i++) if (B.railItems[i].k.indexOf('c:') === 0) { at = i; break; } }
        if (at < 0) at = 0;
        B.railIdx = at;
        B.rail.setItems(B.railItems, at);
        openKey(B.railItems[at].k);
        setPane(B.items.length ? 'grid' : 'rail');
      }).catch(function (e) {
        dbg('vod categories failed:', String(e.message || e));
        B.railItems = railFor(kind);
        B.rail.setItems(B.railItems, 0);
        empty(kind === 'movie' ? "Couldn't load the movies: " + K.friendly(e) : "Couldn't load the series: " + K.friendly(e));
        setPane('rail');
      });
    }
    function indexOfRail(k) {
      for (var i = 0; i < B.railItems.length; i++) if (B.railItems[i].k === k) return i;
      return -1;
    }
    function setPane(p) {
      B.pane = p;
      B.rail.setActive(p === 'rail');
      B.grid.setActive(p === 'grid');
    }
    function empty(text) {
      var e = $('vEmpty');
      e.textContent = text || '';
      e.style.display = text ? 'block' : 'none';
    }
    function showItems(items, title, keepSel) {
      B.items = items;
      $('vTitle').textContent = title;
      $('vCount').textContent = items.length ? items.length + (items.length === 1 ? ' title' : ' titles') : '';
      B.grid.setItems(items, keepSel ? B.grid.sel : 0);
    }
    function openKey(key, keepSel) {
      var kind = B.kind, req = ++B.req;
      B.key = key;
      for (var k in B.rail.rows) { var it = B.railItems[+k]; if (it) B.rail.rows[k].classList.toggle('cur', it.k === key); }
      if (key !== 'search') $('vq').classList.remove('on');
      if (kind === 'stremio') { stremioKey(key, keepSel, req); return; }
      if (key === 'continue') {
        store.set('vcat.' + src().id + '.' + kind, key);
        var cw = continueList().filter(function (c) { return c.kind === kind && !c.done; }).map(function (c) {
          return { kind: c.kind, id: c.id, name: c.name, icon: c.icon, ext: c.ext, year: c.year, resume: c,
            progress: c.d ? Math.min(100, c.t / c.d * 100) : 0,
            sub: c.ep ? 'S' + c.ep.season + ' · E' + c.ep.num + (c.t ? '  ·  ' + hms(c.t) : '') : (c.t ? 'At ' + hms(c.t) : '') };
        });
        empty(cw.length ? '' : 'Nothing started yet.');
        showItems(cw, 'Continue watching', keepSel);
        return;
      }
      if (key === 'search') {
        var q = K.norm(B.query).trim();
        if (!q) { showItems([], 'Search'); empty(kind === 'movie' ? 'Type the name of a movie.' : 'Type the name of a series.'); return; }
        empty(D.all[kind] ? '' : 'Searching every ' + (kind === 'movie' ? 'movie' : 'series') + '… (the first search takes a moment)');
        loadAll(kind).then(function (all) {
          if (req !== B.req) return;
          var out = [];
          for (var i = 0; i < all.list.length && out.length < 300; i++) {
            var it = all.list[i];
            if (S.hideAdult && all.adult[it.cat]) continue;
            if (K.norm(it.name).indexOf(q) >= 0) out.push(it);
          }
          empty(out.length ? '' : 'Nothing matches "' + B.query + '".');
          showItems(out, 'Search', keepSel);
        }).catch(function (e) { if (req === B.req) empty("Couldn't search: " + K.friendly(e)); });
        return;
      }
      if (key.indexOf('c:') !== 0) return;
      var catId = key.slice(2), cat = visibleCats(kind).filter(function (c) { return c.id === catId; })[0];
      store.set('vcat.' + src().id + '.' + kind, key);
      showItems([], cat ? cat.name : '');
      empty('Loading…');
      loadCat(kind, catId).then(function (list) {
        if (req !== B.req) return;
        empty(list.length ? '' : 'Nothing in this category.');
        showItems(list, cat ? cat.name : '', keepSel);
      }).catch(function (e) { if (req === B.req) empty("Couldn't load this category: " + K.friendly(e)); });
    }
    function railOk() {
      var it = B.railItems[B.railIdx];
      if (!it || it.k.charAt(0) === '_') return;
      if (it.k.indexOf('go:') === 0) { open(it.k.slice(3)); return; }
      if (it.k === 'signin') { showSignIn(); return; }
      if (it.k === 'live') { K.goLive(); return; }
      if (it.k === 'search') {
        var q = $('vq');
        q.classList.add('on');
        q.value = B.query;
        openKey('search', true);
        q.focus();
        return;
      }
      if (it.k !== B.key) openKey(it.k);
      if (B.items.length) setPane('grid');
    }
    function moveRail(d) {
      var i = B.railIdx + d;
      while (B.railItems[i] && B.railItems[i].k.charAt(0) === '_') i += d;
      if (!B.railItems[i]) return;
      B.railIdx = i;
      B.rail.setSel(i);
      var it = B.railItems[i];
      clearTimeout(B.timer);
      if (it.k === 'continue' || it.k === 'library' || it.k.indexOf('c:') === 0 || it.k.indexOf('sc:') === 0) B.timer = setTimeout(function () { openKey(it.k); }, 220);
    }
    function browseKey(k) {
      if (B.pane === 'rail') {
        if (k === 'up') moveRail(-1);
        else if (k === 'down') moveRail(1);
        else if (k === 'ok' || k === 'right') railOk();
        else if (k === 'back') { if (ST) ST.stopLink(); K.goLive(); }
        return;
      }
      var g = B.grid, cols = g.cols, n = B.items.length;
      if (k === 'up') { if (g.sel >= cols) g.setSel(g.sel - cols); }
      else if (k === 'down') { if (g.sel + cols < n) g.setSel(g.sel + cols); else if (Math.floor(g.sel / cols) < Math.floor((n - 1) / cols)) g.setSel(n - 1); }
      else if (k === 'left') { if (g.sel % cols === 0) setPane('rail'); else g.setSel(g.sel - 1); }
      else if (k === 'right') { if (g.sel % cols < cols - 1 && g.sel + 1 < n) g.setSel(g.sel + 1); }
      else if (k === 'chup') g.setSel(g.sel - cols * 2);
      else if (k === 'chdn') g.setSel(Math.min(n - 1, g.sel + cols * 2));
      else if (k === 'ok' && n) openItem(B.items[g.sel]);
      else if (k === 'back') setPane('rail');
    }

    // ---------------------------------------------------------------- Stremio: your Continue watching, Library and add-on catalogs
    function stremioRail() {
      var live = { k: 'live', name: 'Back to Live TV' };
      if (!ST.signedIn) return [{ k: 'signin', name: 'Sign in to Stremio' }].concat(goLinks('stremio'), [live]);
      var a = [{ k: 'search', name: 'Search' }];
      var cw = ST.continueWatching(), lib = ST.libraryItems();
      if (cw.length) a.push({ k: 'continue', name: 'Continue watching', n: cw.length });
      if (lib.length) a.push({ k: 'library', name: 'Library', n: lib.length });
      a = a.concat(goLinks('stremio'));
      a.push(live);
      a.push({ k: '_sep', name: 'CATALOGS' });
      B.catalogs = ST.boardCatalogs();
      var names = {};
      B.catalogs.forEach(function (c) { var k = c.name + c.type; names[k] = (names[k] || 0) + 1; });
      B.catalogs.forEach(function (c, i) {
        var n = c.name + '  ·  ' + (c.type === 'series' ? 'Series' : 'Movies');
        if (names[c.name + c.type] > 1) n += '  (' + c.addon.name + ')';
        a.push({ k: 'sc:' + i, name: n });
      });
      return a;
    }
    function openStremio() {
      setupBrowse();
      B.kind = 'stremio';
      $('vKind').textContent = 'Stremio';
      K.show('vod', true);
      B.grid.setItems([], 0);
      B.items = [];
      $('vTitle').textContent = 'Stremio';
      $('vCount').textContent = '';
      if (!ST.signedIn) {
        B.railItems = stremioRail();
        B.railIdx = 0;
        B.rail.setItems(B.railItems, 0);
        setPane('rail');
        showSignIn();
        return;
      }
      B.railItems = [{ k: '_sep', name: 'LOADING…' }];
      B.rail.setItems(B.railItems, 0);
      empty('Loading your Stremio…');
      (ST.loaded ? Promise.resolve() : ST.refresh()).then(function () {
        if (B.kind !== 'stremio') return;
        B.railItems = stremioRail();
        var at = indexOfRail(store.get('vcat.stremio', ''));
        if (at < 0) at = indexOfRail('continue');
        if (at < 0) at = indexOfRail('library');
        if (at < 0) { for (var i = 0; i < B.railItems.length; i++) if (B.railItems[i].k.indexOf('sc:') === 0) { at = i; break; } }
        if (at < 0) at = 0;
        B.railIdx = at;
        B.rail.setItems(B.railItems, at);
        openKey(B.railItems[at].k);
        setPane('rail');
      }).catch(function (e) {
        dbg('stremio failed:', String(e.message || e));
        B.railItems = stremioRail();
        B.rail.setItems(B.railItems, 0);
        setPane('rail');
        if (!ST.signedIn) showSignIn(); else empty("Couldn't load your Stremio: " + (e.message || e));
      });
    }
    function showSignIn() {
      B.items = [];
      B.grid.setItems([], 0);
      $('vTitle').textContent = 'Sign in to Stremio';
      $('vCount').textContent = '';
      empty('Getting a sign-in code…');
      ST.startLink(function (code, link) {
        $('vTitle').textContent = 'Code  ' + code;
        empty('On your phone, open ' + String(link).replace(/^https?:\/\//, '') + ' and type the code ' + code + '.  ' +
          'Or send any movie or channel from Antenna on your iPhone: the TV signs in to Stremio with it.');
      }, function () {
        toast('Signed in to Stremio', 2500);
        openStremio();
      }, function (e) { empty(String(e.message || e)); });
    }
    function episodeLabel(vid) {
      var p = String(vid || '').split(':');
      return p.length >= 3 && +p[p.length - 2] >= 0 && +p[p.length - 1] > 0 ? 'S' + (+p[p.length - 2]) + ' · E' + (+p[p.length - 1]) : '';
    }
    function stItem(m, extra) {
      extra = extra || {};
      return { kind: 'stremio', id: m.id, type: m.type, name: m.name, icon: m.poster || '', year: m.year || '', rating: m.rating || '', meta: m,
        sub: extra.sub, progress: extra.progress || 0 };
    }
    function libToItem(it, withProgress) {
      var st = it.state || {}, off = +st.timeOffset || 0, dur = +st.duration || 0, lab = episodeLabel(st.video_id);
      var m = { id: it._id, type: it.type, name: it.name, poster: it.poster || '' };
      if (!withProgress) return stItem(m, { sub: it.type === 'series' ? 'Series' : 'Movie' });
      return stItem(m, { progress: dur ? Math.min(100, off / dur * 100) : 0,
        sub: [lab, dur && off > 1 ? Math.max(1, Math.round((dur - off) / 60000)) + ' min left' : ''].filter(Boolean).join('  ·  ') });
    }
    function stremioKey(key, keepSel, req) {
      if (key === 'continue' || key === 'library') {
        store.set('vcat.stremio', key);
        var list = key === 'continue' ? ST.continueWatching().map(function (x) { return libToItem(x, true); }) : ST.libraryItems().map(function (x) { return libToItem(x, false); });
        empty(list.length ? '' : 'Nothing here yet.');
        showItems(list, key === 'continue' ? 'Continue watching' : 'Library', keepSel);
        return;
      }
      if (key === 'search') {
        var q = B.query.trim();
        if (q.length < 2) { showItems([], 'Search'); empty('Type the name of a movie or a series.'); return; }
        empty('Searching your add-ons…');
        ST.search(q).then(function (metas) {
          if (req !== B.req) return;
          empty(metas.length ? '' : 'Nothing matches "' + q + '".');
          showItems(metas.map(function (m) { return stItem(m); }), 'Search', keepSel);
        }).catch(function (e) { if (req === B.req) empty("Couldn't search: " + (e.message || e)); });
        return;
      }
      if (key.indexOf('sc:') !== 0) return;
      var c = B.catalogs[+key.slice(3)];
      if (!c) return;
      store.set('vcat.stremio', key);
      showItems([], c.name);
      empty('Loading…');
      ST.catalog(c).then(function (metas) {
        if (req !== B.req) return;
        empty(metas.length ? '' : 'Nothing in this catalog.');
        showItems(metas.map(function (m) { return stItem(m); }), c.name + '  ·  ' + (c.type === 'series' ? 'Series' : 'Movies'), keepSel);
      }).catch(function (e) { if (req === B.req) empty("Couldn't load this catalog: " + (e.message || e)); });
    }

    // ---------------------------------------------------------------- a title's page
    var T = { item: null, info: null, zone: 'btns', btns: [], btn: 0, seasons: [], season: 0, eps: null, epList: [], from: 'vod', req: 0,
      src: null, srcList: [], srcReq: 0, srcFor: null };

    function openItem(it) {
      if (!it) return;
      if (it.kind === 'stremio') { openStremioItem(it); return; }
      $('vtitle').classList.remove('sources');
      T.item = it; T.info = null; T.zone = 'btns'; T.btn = 0; T.seasons = []; T.epList = []; T.from = S.screen === 'vtitle' ? T.from : S.screen;
      var req = ++T.req;
      $('tName').textContent = it.name;
      $('tMeta').textContent = [it.year, it.rating && it.rating !== '0' ? '★ ' + it.rating : ''].filter(Boolean).join('   ·   ');
      $('tPlot').textContent = it.plot || '';
      posterBox($('tPoster'), it.icon, it.name);
      setBackdrop(it.icon);
      $('vtitle').classList.toggle('series', it.kind === 'series');
      $('tSeasons').innerHTML = '';
      if (T.eps) T.eps.setItems([], 0);
      K.show('vtitle', true);
      paintButtons();
      var action = it.kind === 'movie' ? 'get_vod_info&vod_id=' + it.id : 'get_series_info&series_id=' + it.id;
      K.getJSON(api(action.split('&')[0], '&' + action.split('&')[1]), 30000).then(function (j) {
        if (req !== T.req) return;
        T.info = j || {};
        var info = T.info.info || {};
        var plot = info.plot || info.description || it.plot || '';
        $('tPlot').textContent = plot;
        var genre = info.genre || '', dur = +info.duration_secs || 0;
        $('tMeta').textContent = [it.year || String(info.releasedate || info.releaseDate || '').slice(0, 4), genre, dur ? mins(dur) : '',
          it.rating && it.rating !== '0' ? '★ ' + it.rating : ''].filter(Boolean).join('   ·   ');
        var back = (info.backdrop_path && info.backdrop_path[0]) || info.cover_big || info.movie_image || info.cover || it.icon;
        if (back) setBackdrop(back);
        if (!it.icon && (info.movie_image || info.cover)) posterBox($('tPoster'), info.movie_image || info.cover, it.name);
        if (it.kind === 'movie' && T.info.movie_data && T.info.movie_data.container_extension) it.ext = T.info.movie_data.container_extension;
        if (it.kind === 'series') buildSeasons();
        paintButtons();
        dbg('title page:', it.kind, it.name, '| buttons:', T.btns.map(function (b) { return b.label; }).join(' / '), it.kind === 'series' ? '| seasons ' + T.seasons.length : '');
      }).catch(function (e) {
        dbg('title info failed:', String(e.message || e));
        if (req !== T.req) return;
        if (it.kind === 'series') $('tPlot').textContent = "Couldn't load the episodes: " + K.friendly(e) + ' Press OK to try again.';
        T.failed = true;
        paintButtons();
      });
    }
    // A Stremio title: details from the add-ons, then a source picked from the add-ons' list
    function openStremioItem(it) {
      T.item = it; T.info = null; T.zone = 'btns'; T.btn = 0; T.seasons = []; T.epList = []; T.failed = false; T.stMeta = it.meta || null;
      var req = ++T.req;
      $('tName').textContent = it.name;
      $('tMeta').textContent = [it.year, it.rating ? '★ ' + it.rating : ''].filter(Boolean).join('   ·   ');
      $('tPlot').textContent = '';
      posterBox($('tPoster'), it.icon, it.name);
      setBackdrop(it.icon);
      $('vtitle').classList.toggle('series', it.type === 'series');
      $('vtitle').classList.remove('sources');
      $('tSeasons').innerHTML = '';
      if (T.eps) T.eps.setItems([], 0);
      K.show('vtitle', true);
      paintButtons();
      ST.meta({ id: it.id, type: it.type }).then(function (d) {
        if (req !== T.req) return;
        if (!d) { T.failed = true; $('tPlot').textContent = "Couldn't find this title's details in your add-ons."; paintButtons(); return; }
        var m = d.meta;
        T.stMeta = m;
        $('tName').textContent = m.name;
        $('tMeta').textContent = [m.year, m.genres.slice(0, 3).join(', '), m.runtime, m.rating ? '★ ' + m.rating : ''].filter(Boolean).join('   ·   ');
        $('tPlot').textContent = m.description;
        if (m.background) setBackdrop(m.background);
        if (!it.icon && m.poster) posterBox($('tPoster'), m.poster, m.name);
        if (it.type === 'series') buildStremioSeasons(d.videos);
        paintButtons();
      }).catch(function (e) {
        if (req !== T.req) return;
        T.failed = true;
        $('tPlot').textContent = "Couldn't load this title: " + (e.message || e);
        paintButtons();
      });
    }
    function buildStremioSeasons(videos) {
      var by = {}, list = [];
      videos.forEach(function (v, i) {
        var sn = v.season || 0;
        (by[sn] = by[sn] || []).push({ vid: v.id, epId: v.id, num: v.episode || i + 1, season: sn, title: v.title, plot: v.overview, dur: 0, image: v.thumbnail });
      });
      var keys = Object.keys(by).map(Number).sort(function (a, b) { return a - b; });
      if (keys.length > 1) keys = keys.filter(function (k) { return k > 0; }).concat(keys.indexOf(0) >= 0 ? [0] : []);
      keys.forEach(function (k) { list.push({ n: k, eps: by[k].sort(function (a, b) { return a.num - b.num; }) }); });
      T.seasons = list;
      var up = stUpNext();
      T.season = 0;
      if (up) for (var i = 0; i < list.length; i++) if (list[i].n === up.ep.season) T.season = i;
      paintSeasons();
      showEpisodes(up ? indexOfEp(up.ep) : 0);
    }
    function stLib() { var lib = ST.libItem(T.item.id); return (lib && lib.state) || {}; }
    function stEps() { var out = []; T.seasons.forEach(function (s) { if (s.n > 0 || T.seasons.length === 1) out = out.concat(s.eps); }); return out; }
    // Where Stremio says you are in this series (any device), else the first episode
    function stUpNext() {
      var eps = stEps(), st = stLib();
      if (!eps.length) return null;
      for (var i = 0; i < eps.length; i++) {
        if (eps[i].vid === st.video_id) {
          var t = +st.timeOffset || 0, d = +st.duration || 0;
          return { ep: eps[i], t: t > 30000 && (!d || t < d * 0.95) ? t / 1000 : 0 };
        }
      }
      return { ep: eps[0], t: 0 };
    }
    function stResume(vid) {
      var st = stLib(), t = +st.timeOffset || 0, d = +st.duration || 0;
      return (st.video_id === vid || (!st.video_id && vid === T.item.id)) && t > 30000 && (!d || t < d * 0.95) ? t / 1000 : 0;
    }
    function stNextEp(ep) {
      var eps = stEps();
      for (var i = 0; i < eps.length; i++) if (eps[i].vid === ep.vid) return eps[i + 1] || null;
      return null;
    }
    function epOk(ep) { if (ep.vid) showSources(ep, stResume(ep.vid)); else playEpisode(ep, true); }

    // The sources every add-on has for this movie or episode
    // A torrent server on the home network (Stremio's own, e.g. on a NAS): Settings, Torrent server
    function nas() { return String(store.get('torrentServer', '') || '').replace(/\/+$/, ''); }
    var nasState = { ok: null, at: 0 };
    function checkNas() {
      if (!nas() || Date.now() - nasState.at < 60000) return;
      nasState.at = Date.now();
      var x = new XMLHttpRequest();
      x.open('GET', nas() + '/settings', true);
      x.timeout = 3000;
      x.onload = function () { nasState.ok = x.status === 200; };
      x.onerror = x.ontimeout = function () { nasState.ok = false; dbg('torrent server not answering'); };
      x.send();
    }
    function srcKind(s) {
      if (s.url && !s.headers && /^https?:/i.test(s.url)) return 'tv';
      if (s.infoHash && nas() && nasState.ok !== false) return 'nas';
      if (s.infoHash || (s.url && s.headers)) return 'phone';
      return 'none';
    }
    function buildSrcRow(x) {
      var s = x.s, r = el('div', 'lv-row src-row' + (x.kind === 'none' ? ' dim' : ''));
      var body = el('div', 'src-body');
      body.appendChild(el('div', 'src-t', (s.addon + '  ·  ' + String(s.name || '').replace(/\n/g, ' ')).trim()));
      body.appendChild(el('div', 'src-s', String(s.title || '').replace(/\n/g, '  ·  ')));
      r.appendChild(body);
      if (x.last) r.appendChild(el('div', 'src-tag last', 'Last played'));
      if (x.nas != null) r.appendChild(el('div', 'src-tag ' + (x.nas >= 0.98 ? 'done' : 'part'), x.nas >= 0.98 ? '✓ Downloaded' : 'NAS ' + Math.round(x.nas * 100) + '%'));
      r.appendChild(el('div', 'src-tag ' + (x.kind === 'nas' ? 'tv' : x.kind),
        x.kind === 'tv' ? 'Plays on the TV' : x.kind === 'nas' ? 'Plays on the TV · NAS' : x.kind === 'phone' ? 'Through your phone' : 'Opens elsewhere'));
      return r;
    }
    function showSources(ep, startAt) {
      checkNas();
      var it = T.item, vid = ep ? ep.vid : it.id, req = ++T.srcReq, counts = { tv: 0, nas: 0, phone: 0, none: 0 };
      T.srcFor = { ep: ep, startAt: startAt || 0, vid: vid };
      T.srcList = [];
      T.srcBack = T.zone === 'eps' ? 'eps' : 'btns';
      $('vtitle').classList.add('sources');
      var what = ep ? 'S' + ep.season + ' · E' + ep.num : 'this movie';
      $('tSrcHead').textContent = 'Looking for sources for ' + what + '…';
      if (!T.src) {
        T.src = new K.ListView($('tSrc'), 104, buildSrcRow, {
          pick: function (i) { T.zone = 'src'; T.src.setSel(i); pickSource(T.srcList[i]); },
          hover: function (i) { T.zone = 'src'; T.src.setSel(i); T.src.setActive(true); }
        });
      }
      T.src.setItems([], 0);
      T.zone = 'src';
      T.src.setActive(true);
      paintButtons();
      ST.sources(it.type, vid, function (addon, list) {
        if (req !== T.srcReq || !list) return;
        var lastKey = store.get('lastSrc.' + vid, '');
        list.forEach(function (s) { var k = srcKind(s); counts[k]++; T.srcList.push({ s: s, kind: k, last: !!lastKey && srcKey(s) === lastKey }); });
        sortSources();
        T.src.setItems(T.srcList, T.src.sel);
        T.src.setActive(T.zone === 'src');
        $('tSrcHead').textContent = T.srcList.length + ' sources for ' + what + ' so far…';
      }).then(function (n) {
        if (req !== T.srcReq) return;
        markDownloaded(req);
        $('tSrcHead').textContent = !n ? 'None of your add-ons has sources for ' + what + '.'
          : !T.srcList.length ? 'No sources found for ' + what + '.'
          : T.srcList.length + ' sources for ' + what + ':  ' + (counts.tv + counts.nas) + ' play on the TV' + (counts.phone ? ',  ' + counts.phone + ' through your phone' : '');
      });
    }
    // Already downloaded: the sources the NAS still holds, and the one played last for this title, come first
    function srcKey(s) { return s.infoHash ? 'h:' + String(s.infoHash).toLowerCase() + ':' + (s.fileIdx != null ? s.fileIdx : '') : 'u:' + (s.url || ''); }
    function sortSources() {
      var order = { tv: 0, nas: 0, phone: 1, none: 2 };
      function rank(x) { return (x.last ? 0 : 10) + (x.nas >= 0.98 ? 0 : x.nas != null ? 3 : 6) + order[x.kind] * 100; }
      T.srcList.sort(function (a, b) { return rank(a) - rank(b); });
      if (T.src) { T.src.setItems(T.srcList, T.src.sel); T.src.setActive(T.zone === 'src'); }
    }
    function markDownloaded(req) {
      var base = nas();
      if (!base || nasState.ok === false) return;
      var x = new XMLHttpRequest();
      x.open('GET', base + '/stats.json', true);
      x.timeout = 4000;
      x.onload = function () {
        if (req !== T.srcReq) return;
        var all = null;
        try { all = JSON.parse(x.responseText); } catch (e) {}
        if (!all) return;
        var held = {};
        Object.keys(all).forEach(function (h) { if (all[h] && all[h].files) held[h.toLowerCase()] = all[h].files; });
        var pending = 0;
        T.srcList.forEach(function (item) {
          var s = item.s;
          if (!s.infoHash) return;
          var files = held[String(s.infoHash).toLowerCase()];
          if (!files) return;
          var idx = pickFile(files, s, T.srcFor && T.srcFor.ep);
          if (idx < 0) return;
          pending++;
          var y = new XMLHttpRequest();
          y.open('GET', base + '/' + String(s.infoHash).toLowerCase() + '/' + idx + '/stats.json', true);
          y.timeout = 4000;
          y.onload = function () {
            var j = null;
            try { j = JSON.parse(y.responseText); } catch (e) {}
            if (j && j.streamProgress != null) item.nas = +j.streamProgress;
            if (--pending === 0 && req === T.srcReq) sortSources();
          };
          y.onerror = y.ontimeout = function () { if (--pending === 0 && req === T.srcReq) sortSources(); };
          y.send();
        });
      };
      x.send();
    }
    function rememberSource(s) { if (T.srcFor) store.set('lastSrc.' + T.srcFor.vid, srcKey(s)); }

    function closeSources() {
      T.srcReq++;
      $('vtitle').classList.remove('sources');
      T.zone = T.srcBack || 'btns';
      paintSeasons();
      paintButtons();
    }
    function pickSource(x) {
      if (!x) return;
      if (x.kind === 'tv' || x.kind === 'nas') rememberSource(x.s);
      if (x.kind === 'tv') playStremio(x.s);
      else if (x.kind === 'nas') playViaNas(x.s);
      else if (x.kind === 'phone') askPhone(x.s);
      else toast('This source only opens outside Antenna. Pick another one.', 3000);
    }
    function stMetaNow() {
      var it = T.item;
      return T.stMeta || { id: it.id, type: it.type, name: it.name, poster: it.icon };
    }
    function playStremio(s) {
      var m = stMetaNow(), f = T.srcFor, next = f.ep ? stNextEp(f.ep) : null;
      var sub = f.ep ? 'S' + f.ep.season + ' · E' + f.ep.num + (f.ep.title ? '  ·  ' + f.ep.title : '') : (m.year || '');
      start({ kind: 'stremio', url: s.url, title: m.name, sub: sub, icon: m.poster, startAt: f.startAt || 0, back: 'vtitle',
        st: { meta: { id: m.id, type: m.type, name: m.name, poster: m.poster || '' }, videoId: f.vid, nextId: next ? next.vid : null, ep: f.ep, group: s.group, addon: s.addon } });
      var url = s.url;
      ST.subtitles(m.type, f.vid, s.filename, s.size).then(function (subs) {
        if (!V.p || V.p.url !== url) return;
        var per = {};
        subs.forEach(function (x) {
          per[x.lang] = (per[x.lang] || 0) + 1;
          if (per[x.lang] > 2 || V.subs.length >= 12) return;
          var name = langName(x.lang) || x.lang || 'Subtitles';
          V.subs.push({ key: 'x' + V.subs.length, label: per[x.lang] > 1 ? name + ' ' + per[x.lang] : name, url: x.url, lang: x.lang });
        });
        report();
      });
    }
    // A torrent through the home torrent server: it downloads (over its own VPN, if it has one) and streams here
    var VIDEO_EXT = /\.(mkv|mp4|m4v|avi|mov|webm|ts|m2ts|wmv|mpg|mpeg|flv)$/i;
    function pickFile(files, s, ep) {
      if (s.fileIdx != null && files[s.fileIdx]) return s.fileIdx;
      var vids = [];
      files.forEach(function (f, i) { var n = f.name || f.path || ''; if (VIDEO_EXT.test(n)) vids.push({ i: i, n: n, len: +f.length || 0 }); });
      if (!vids.length) return -1;
      if (ep && ep.season != null && ep.num) {
        var re = new RegExp('s0*' + ep.season + '[ ._-]*e0*' + ep.num + '(?!\\d)', 'i'), re2 = new RegExp('(^|\\D)' + ep.season + 'x0*' + ep.num + '(?!\\d)', 'i');
        var m = vids.filter(function (v) { return re.test(v.n) || re2.test(v.n); });
        if (m.length) vids = m;
      }
      vids.sort(function (a, b) { return b.len - a.len; });
      return vids[0].i;
    }
    // Torrent search through the NAS's VPN finds nothing from DHT alone, so public trackers always go with it
    // (the phone's torrent engine adds the same ones)
    var TRACKERS = ['udp://tracker.opentrackr.org:1337/announce', 'udp://open.stealth.si:80/announce', 'udp://tracker.torrent.eu.org:451/announce',
      'udp://exodus.desync.com:6969/announce', 'udp://explodie.org:6969', 'udp://open.demonii.com:1337/announce',
      'udp://tracker.openbittorrent.com:6969/announce', 'udp://tracker.dler.org:6969/announce'];
    function playViaNas(s, retried) {
      var base = nas(), f = T.srcFor, hash = String(s.infoHash).toLowerCase();
      $('tSrcHead').textContent = retried ? 'Trying the NAS again…' : 'Starting the torrent on your NAS…';
      if (!retried) toast('Starting on your NAS…', 4000);
      var sources = (s.sources || []).slice(), seen = {};
      TRACKERS.forEach(function (t) { sources.push('tracker:' + t); });
      sources.push('dht:' + hash);
      sources = sources.filter(function (x) { if (seen[x]) return false; seen[x] = 1; return true; });
      var x = new XMLHttpRequest();
      x.open('POST', base + '/' + hash + '/create', true);
      x.setRequestHeader('Content-Type', 'application/json');
      x.timeout = 30000;
      function stuck(why) {
        dbg('nas torrent', hash.slice(0, 8), why);
        if (!retried) {
          // A torrent the server already holds keeps the peer sources it started with: drop it and start over
          var r = new XMLHttpRequest();
          r.open('GET', base + '/' + hash + '/remove', true);
          r.timeout = 8000;
          r.onload = r.onerror = r.ontimeout = function () { playViaNas(s, true); };
          r.send();
          return;
        }
        toast("Your NAS couldn't find people sharing this one. Pick another source.", 6000);
        $('tSrcHead').textContent = 'No one is sharing that source right now. Pick another one.';
      }
      x.onload = function () {
        var j = null;
        try { j = JSON.parse(x.responseText); } catch (e) {}
        var files = (j && j.files) || [];
        if (!files.length) { stuck('no files'); return; }
        var idx = pickFile(files, s, f.ep);
        if (idx < 0) { toast("Couldn't find the video in that torrent. Pick another source.", 5000); $('tSrcHead').textContent = 'No video in that torrent.'; return; }
        var file = files[idx] || {};
        dbg('nas torrent', hash.slice(0, 8), 'file', idx, String(file.name || file.path || '').slice(0, 60));
        playStremio({ url: base + '/' + hash + '/' + idx, addon: s.addon, group: s.group, filename: file.name || s.filename, size: +file.length || s.size, raw: s.raw });
      };
      x.ontimeout = function () { stuck('timed out'); };
      x.onerror = function () {
        // The server itself didn't answer (NAS off): the phone can still do it
        nasState.ok = false; nasState.at = Date.now();
        toast("Your NAS didn't answer. Trying your phone instead.", 4000);
        askPhone(s);
      };
      x.send(JSON.stringify({ torrent: { infoHash: hash }, peerSearch: { sources: sources, min: 40, max: 150 } }));
    }

    // Torrents (and sources that need their own request headers) download on the phone, which streams them here
    function askPhone(s) {
      var phones = store.get('phones', []), m = stMetaNow(), f = T.srcFor;
      if (!phones.length) {
        toast('Torrents download on your iPhone. Send any movie or channel from Antenna on the iPhone once, so the TV knows it, then try again.', 7000);
        return;
      }
      var body = JSON.stringify({ meta: { id: m.id, type: m.type, name: m.name, poster: m.poster || '' }, videoId: f.vid, stream: s.raw,
        startAt: Math.round((f.startAt || 0) * 1000) });
      toast('Asking your phone…', 4000);
      var i = 0;
      (function tryNext() {
        if (i >= phones.length) { toast("Couldn't reach your phone. Open Antenna on it (same Wi-Fi) and try again.", 6000); return; }
        var ph = phones[i++], x = new XMLHttpRequest();
        x.open('GET', ph.url + '/torrent?d=' + encodeURIComponent(body), true);
        x.timeout = 5000;
        x.onload = function () {
          var j = null;
          try { j = JSON.parse(x.responseText); } catch (e) {}
          if (j && j.ok) { toast('Starting on ' + (ph.name || 'your phone') + '. Keep Antenna open there.', 7000); $('tSrcHead').textContent = 'Starting the torrent on ' + (ph.name || 'your phone') + '…'; }
          else if (j && j.error) toast(j.error, 6000);
          else tryNext();
        };
        x.onerror = x.ontimeout = tryNext;
        x.send();
      })();
    }

    function setBackdrop(url) {
      var b = $('tBack');
      b.style.backgroundImage = url ? 'url("' + String(url).replace(/"/g, '%22') + '")' : 'none';
    }
    function buildSeasons() {
      var eps = (T.info && T.info.episodes) || {}, seasons = [];
      var list = Array.isArray(eps) ? { 1: eps } : eps;
      Object.keys(list).forEach(function (s) {
        var arr = (list[s] || []).map(function (e) {
          var info = e.info || {};
          return { epId: String(e.id), num: +e.episode_num || 0, season: +e.season || +s || 0, title: e.title || ('Episode ' + e.episode_num),
            ext: e.container_extension || 'mp4', plot: info.plot || '', dur: +info.duration_secs || 0, image: info.movie_image || '' };
        }).sort(function (a, b) { return a.num - b.num; });
        if (arr.length) seasons.push({ n: +s || (arr[0] && arr[0].season) || 0, eps: arr });
      });
      seasons.sort(function (a, b) { return a.n - b.n; });
      T.seasons = seasons;
      // Start on the season of the episode to watch next
      var up = upNext();
      T.season = 0;
      if (up) for (var i = 0; i < seasons.length; i++) if (seasons[i].n === up.ep.season) T.season = i;
      paintSeasons();
      showEpisodes(up ? indexOfEp(up.ep) : 0);
    }
    function indexOfEp(ep) {
      var list = T.seasons[T.season] ? T.seasons[T.season].eps : [];
      for (var i = 0; i < list.length; i++) if (list[i].epId === ep.epId) return i;
      return 0;
    }
    function allEps() { var out = []; T.seasons.forEach(function (s) { out = out.concat(s.eps); }); return out; }
    // The episode to watch next: the one left half way, else the one after the last finished, else the first
    function upNext() {
      var eps = allEps();
      if (!eps.length) return null;
      var pos = positions(), best = null, i;
      var cw = continueList().filter(function (c) { return c.kind === 'series' && c.id === T.item.id; })[0];
      if (cw && cw.ep) {
        for (i = 0; i < eps.length; i++) {
          if (eps[i].epId === String(cw.ep.id)) {
            if (cw.done) return eps[i + 1] ? { ep: eps[i + 1], t: 0 } : { ep: eps[0], t: 0 };
            var p = pos['e' + eps[i].epId];
            return { ep: eps[i], t: p && p.t > 30 ? p.t : 0 };
          }
        }
      }
      for (i = 0; i < eps.length; i++) { var e = pos['e' + eps[i].epId]; if (e && e.t > 30) { best = { ep: eps[i], t: e.t }; break; } }
      return best || { ep: eps[0], t: 0 };
    }
    function paintSeasons() {
      var box = $('tSeasons');
      box.innerHTML = '';
      T.seasons.forEach(function (s, i) {
        var c = el('div', 'chip' + (i === T.season ? ' cur' : '') + (T.zone === 'seasons' && i === T.season ? ' focus' : ''), s.n ? 'Season ' + s.n : 'Episodes');
        c.addEventListener('click', function () { T.season = i; T.zone = 'seasons'; paintSeasons(); showEpisodes(0); paintButtons(); });
        box.appendChild(c);
      });
    }
    function buildEpRow(e) {
      var r = el('div', 'lv-row ep-row');
      r.appendChild(el('div', 'ep-n', String(e.num || '')));
      var body = el('div', 'ep-body');
      body.appendChild(el('div', 'ep-t', e.title.replace(/^.*?\bS\d+\s*E\d+\s*[-–:]\s*/i, '') || e.title));
      var pos = positions()['e' + e.epId];
      if (e.vid) { var st = stLib(); pos = st.video_id === e.vid && +st.timeOffset > 30000 ? { t: st.timeOffset / 1000, d: (+st.duration || 0) / 1000 } : null; }
      var sub = [e.dur ? mins(e.dur) : '', pos && pos.t > 30 ? 'At ' + hms(pos.t) : ''].filter(Boolean).join('  ·  ');
      body.appendChild(el('div', 'ep-s', sub || e.plot));
      if (pos && pos.d) { var bar = el('div', 'ch-bar'), f = el('i'); f.style.width = Math.min(100, pos.t / pos.d * 100) + '%'; bar.appendChild(f); body.appendChild(bar); }
      r.appendChild(body);
      return r;
    }
    function showEpisodes(sel) {
      if (!T.eps) {
        T.eps = new K.ListView($('tEps'), 112, buildEpRow, {
          pick: function (i) { T.zone = 'eps'; T.eps.setSel(i); epOk(T.seasons[T.season].eps[i]); },
          hover: function (i) { T.zone = 'eps'; T.eps.setSel(i); T.eps.setActive(true); paintButtons(); }
        });
      }
      T.epList = T.seasons[T.season] ? T.seasons[T.season].eps : [];
      T.eps.setItems(T.epList, sel || 0);
      T.eps.setActive(T.zone === 'eps');
    }
    function paintButtons() {
      var it = T.item, box = $('tBtns'), b = [];
      if (!it) return;
      if (it.kind === 'stremio') {
        if (it.type === 'series' && T.seasons.length) {
          var su = stUpNext();
          if (su) b.push({ label: (su.t ? 'Resume ' : 'Play ') + 'S' + su.ep.season + ' · E' + su.ep.num + (su.t ? '  ·  ' + hms(su.t) : ''),
            act: function () { showSources(su.ep, su.t); } });
        } else if (it.type !== 'series' && !T.failed) {
          var rt = stResume(it.id);
          if (rt) b.push({ label: 'Resume  ·  ' + hms(rt), act: function () { showSources(null, rt); } });
          b.push({ label: rt ? 'Play from the start' : 'Play', act: function () { showSources(null, 0); } });
        } else if (T.failed) b.push({ label: 'Try again', act: function () { openStremioItem(it); } });
      } else if (it.kind === 'movie') {
        var at = savedPos({ kind: 'movie', id: it.id });
        if (at) b.push({ label: 'Resume  ·  ' + hms(at), act: function () { playMovie(it, at); } });
        b.push({ label: at ? 'Play from the start' : 'Play', act: function () { playMovie(it, 0); } });
      } else if (T.seasons.length) {
        var up = upNext();
        if (up) b.push({ label: (up.t ? 'Resume ' : 'Play ') + 'S' + up.ep.season + ' · E' + up.ep.num + (up.t ? '  ·  ' + hms(up.t) : ''),
          act: function () { playEpisode(up.ep, false); } });
      } else if (T.failed) {
        b.push({ label: 'Try again', act: function () { openItem(it); } });
      }
      T.btns = b;
      if (T.btn >= b.length) T.btn = Math.max(0, b.length - 1);
      box.innerHTML = '';
      b.forEach(function (x, i) {
        var e = el('div', 'tbtn' + (i === 0 ? ' primary' : '') + (T.zone === 'btns' && i === T.btn ? ' focus' : ''), x.label);
        e.addEventListener('click', function () { T.zone = 'btns'; T.btn = i; x.act(); });
        box.appendChild(e);
      });
      if (T.eps) T.eps.setActive(T.zone === 'eps');
    }
    function titleKey(k) {
      if (T.zone === 'src') {
        if (k === 'back' || k === 'left') closeSources();
        else if (k === 'up') { if (T.src.sel > 0) T.src.setSel(T.src.sel - 1); }
        else if (k === 'down') T.src.setSel(T.src.sel + 1);
        else if (k === 'chup') T.src.setSel(T.src.sel - T.src.visibleCount());
        else if (k === 'chdn') T.src.setSel(T.src.sel + T.src.visibleCount());
        else if (k === 'ok') pickSource(T.srcList[T.src.sel]);
        return;
      }
      if (k === 'back') { K.show('vod', true); refreshBrowse(); return; }
      var hasSeasons = T.item && (T.item.kind === 'series' || T.item.type === 'series') && T.seasons.length;
      if (T.zone === 'btns') {
        if (k === 'left') { T.btn = Math.max(0, T.btn - 1); paintButtons(); }
        else if (k === 'right') { T.btn = Math.min(T.btns.length - 1, T.btn + 1); paintButtons(); }
        else if (k === 'down' && hasSeasons) { T.zone = T.seasons.length > 1 ? 'seasons' : 'eps'; paintSeasons(); paintButtons(); }
        else if (k === 'ok' && T.btns[T.btn]) T.btns[T.btn].act();
      } else if (T.zone === 'seasons') {
        if (k === 'left' && T.season > 0) { T.season--; paintSeasons(); showEpisodes(0); }
        else if (k === 'right' && T.season < T.seasons.length - 1) { T.season++; paintSeasons(); showEpisodes(0); }
        else if (k === 'up') { T.zone = 'btns'; paintSeasons(); paintButtons(); }
        else if (k === 'down' || k === 'ok') { T.zone = 'eps'; paintSeasons(); paintButtons(); }
      } else if (T.zone === 'eps') {
        if (k === 'up') { if (T.eps.sel > 0) T.eps.setSel(T.eps.sel - 1); else { T.zone = T.seasons.length > 1 ? 'seasons' : 'btns'; paintSeasons(); paintButtons(); } }
        else if (k === 'down') T.eps.setSel(T.eps.sel + 1);
        else if (k === 'chup') T.eps.setSel(T.eps.sel - T.eps.visibleCount());
        else if (k === 'chdn') T.eps.setSel(T.eps.sel + T.eps.visibleCount());
        else if (k === 'ok' && T.epList[T.eps.sel]) epOk(T.epList[T.eps.sel]);
        else if (k === 'left' && T.seasons.length > 1 && T.season > 0) { T.season--; paintSeasons(); showEpisodes(0); }
        else if (k === 'right' && T.seasons.length > 1 && T.season < T.seasons.length - 1) { T.season++; paintSeasons(); showEpisodes(0); }
      }
    }
    function refreshBrowse() {
      if (!B.rail) return;
      B.railItems = railFor(B.kind);
      var keep = indexOfRail(B.key);
      B.railIdx = keep >= 0 ? keep : Math.min(B.railIdx, B.railItems.length - 1);
      B.rail.setItems(B.railItems, B.railIdx);
      if (B.key === 'continue') openKey('continue', true);
      else B.grid.setItems(B.items, B.grid.sel);
      setPane(B.items.length ? 'grid' : 'rail');
    }

    // ---------------------------------------------------------------- play
    function movieURL(id, ext) {
      var s = src();
      return s.server + '/movie/' + encodeURIComponent(s.user) + '/' + encodeURIComponent(s.pass) + '/' + id + '.' + (ext || 'mp4');
    }
    function episodeURL(id, ext) {
      var s = src();
      return s.server + '/series/' + encodeURIComponent(s.user) + '/' + encodeURIComponent(s.pass) + '/' + id + '.' + (ext || 'mp4');
    }
    function playMovie(it, at) {
      start({ kind: 'movie', id: it.id, itemName: it.name, icon: it.icon, ext: it.ext, year: it.year,
        url: movieURL(it.id, it.ext), title: it.name, sub: it.year || '', startAt: at || 0, back: 'vtitle' });
    }
    function playEpisode(ep, fromList) {
      var it = T.item;
      var at = fromList ? savedPos({ kind: 'series', epId: ep.epId }) : (upNext() && upNext().ep.epId === ep.epId ? upNext().t : 0);
      start({ kind: 'series', id: it.id, itemName: it.name, icon: it.icon, year: it.year, epId: ep.epId, ext: ep.ext,
        season: ep.season, num: ep.num, epTitle: ep.title, url: episodeURL(ep.epId, ep.ext), title: it.name,
        sub: 'S' + ep.season + ' · E' + ep.num + '  ·  ' + (ep.title.replace(/^.*?\bS\d+\s*E\d+\s*[-–:]\s*/i, '') || ep.title),
        startAt: at || 0, back: 'vtitle' });
    }
    function nextEpisodeOf(p) {
      if (p.kind === 'stremio') return p.st && p.st.ep && T.item && T.item.id === p.st.meta.id ? stNextEp(p.st.ep) : null;
      if (p.kind !== 'series' || p.sent || !T.item || T.item.id !== p.id) return null;
      var eps = allEps();
      for (var i = 0; i < eps.length; i++) if (eps[i].epId === p.epId) return eps[i + 1] || null;
      return null;
    }

    // ---------------------------------------------------------------- the movie player
    var V = { p: null, active: false, osdTimer: null, seekTo: null, seekTimer: null, seekCount: 0, seekLast: 0, loadTimer: null,
      panel: false, panelRows: [], panelIdx: 0, subs: [], subOn: '', state: 'loading', step: '', error: '', lastSave: 0,
      link: null, linkTimer: null, linkFails: 0, returnTo: null, ended: false, nextTimer: null, nextLeft: 0, muted: false };
    var vid = null;

    function start(p) {
      var wasLive = S.screen === 'player';
      // Where Back goes afterwards: for a phone's movie, the screen it interrupted
      var here = S.screen === 'vplayer' && V.p ? (V.returnTo || V.p.back || 'browse') : wasLive ? 'browse' : (S.screen || 'browse');
      if (V.p) finish(false, true);
      if (wasLive) K.leaveLive();
      V.returnTo = p.sent ? here : null;
      V.p = p; V.active = true; V.ended = false; V.error = ''; V.attempt = 0; V.lastPos = 0; V.focus = 'pp'; V.step = p.step || ''; V.subOn = ''; V.subs = []; V.audioKey = ''; V.probe = null;
      V.state = 'loading'; V.lastSave = Date.now();
      clearNext();
      hideErr();
      closePanel();
      $('vName').textContent = p.title || '';
      $('vSub').textContent = p.sub || '';
      K.show('vplayer', true);
      setSpin(true);
      paintOSD();
      showOSD(true);
      // Subtitles a phone sent: listed now, fetched when picked
      (p.subs || []).forEach(function (s, i) { V.subs.push({ key: 'x' + i, label: s.label || s.lang || ('Subtitles ' + (i + 1)), url: s.url, lang: s.lang || '' }); });
      dbg('vod play', p.kind || 'sent', p.title, p.startAt ? 'from ' + hms(p.startAt) : '', String(p.url).replace(/\/(movie|series)\/[^\/]+\/[^\/]+\//, '/$1/…/…/'));
      while (vid.firstChild) vid.removeChild(vid.firstChild);
      setSource(p.url);
      V.pendingStart = p.startAt || 0;
      var pr = vid.play();
      if (pr && pr.catch) pr.catch(function (e) { dbg('vod play() blocked:', e && e.name); });
      clearTimeout(V.loadTimer);
      V.loadTimer = setTimeout(function () { if (V.state === 'loading') fail('no picture after 40 s'); }, 40000);
      V.link = p.link || null;
      V.linkFails = 0;
      if (V.link) { report(); clearInterval(V.linkTimer); V.linkTimer = setInterval(report, 2000); }
    }
    function setSpin(on) { $('vspin').style.display = on ? 'block' : 'none'; }
    // HLS (some add-ons' sources) plays natively on the TV; hls.js steps in where it doesn't
    function setSource(url) {
      probe(url);   // asked first: a video that's loading can hold every connection to the same server
      if (V.hls) { try { V.hls.destroy(); } catch (e) {} V.hls = null; }
      var hlsUrl = /\.m3u8(\?|$)/i.test(url);
      if (hlsUrl && !(vid.canPlayType && vid.canPlayType('application/vnd.apple.mpegurl')) && window.Hls && window.Hls.isSupported()) {
        V.hls = new window.Hls({ maxBufferLength: 30 });
        V.hls.on(window.Hls.Events.ERROR, function (ev, d) { if (d && d.fatal) fail('hls ' + d.type + '/' + d.details); });
        V.hls.loadSource(url);
        V.hls.attachMedia(vid);
      } else vid.src = url;
    }
    // What's inside the file (audio tracks with language, codec and channels), asked of the NAS's server: the TV's
    // own player doesn't always list a file's tracks
    function probe(url) {
      var base = nas(), my = V.p;
      V.probe = null;
      if (!base || /\.m3u8(\?|$)/i.test(url) || !/^https?:/i.test(url)) return;
      var x = new XMLHttpRequest();
      x.open('GET', base + '/hlsv2/probe?mediaURL=' + encodeURIComponent(url), true);
      x.timeout = 25000;
      x.onload = function () {
        if (V.p !== my) return;
        var j = null;
        try { j = JSON.parse(x.responseText); } catch (e) {}
        if (!j || !j.streams) return;
        V.probe = { audio: j.streams.filter(function (t) { return t.track === 'audio'; }) };
        dbg('probe: audio', V.probe.audio.length);
        if (V.panel) openPanelKeep();
      };
      x.send();
    }
    function audioLabel(t, i) {
      var ch = t.channels ? (t.channels >= 8 ? '7.1' : t.channels >= 6 ? '5.1' : t.channels === 2 ? 'Stereo' : t.channels === 1 ? 'Mono' : t.channels + 'ch') : '';
      var codec = { eac3: 'Dolby Digital+', ac3: 'Dolby Digital', truehd: 'Dolby TrueHD', dts: 'DTS', aac: 'AAC', opus: 'Opus', flac: 'FLAC', mp3: 'MP3' }[t.codec] || (t.codec ? String(t.codec).toUpperCase() : '');
      var name = langName(t.language) || ('Audio ' + (i + 1));
      var seen = {};
      return [name, t.title, ch, codec].filter(function (x) { var k = String(x || '').toLowerCase(); if (!k || seen[k]) return false; seen[k] = 1; return true; }).join(' · ');
    }
    function stopVideo() {
      if (V.hls) { try { V.hls.destroy(); } catch (e) {} V.hls = null; }
      clearTimeout(V.loadTimer);
      try { vid.pause(); } catch (e) {}
      vid.removeAttribute('src');
      while (vid.firstChild) vid.removeChild(vid.firstChild);
      try { vid.load(); } catch (e) {}
    }
    // Leaves the player. `replaced`: another movie takes over at once (no "stopped" for the phone, no screen change).
    function finish(back, replaced) {
      var p = V.p;
      if (!p) return;
      if (!V.error && vid.currentTime > 5) savePos(p, V.ended ? (vid.duration || vid.currentTime) : vid.currentTime, vid.duration || 0, true);
      if (V.link && !replaced) { V.state = 'stopped'; report(); }
      clearInterval(V.linkTimer);
      V.link = null;
      clearTimeout(V.seekTimer); V.seekTo = null;
      clearNext();
      stopVideo();
      V.p = null; V.active = false;
      setSpin(false);
      hideErr();
      closePanel();
      if (replaced) return;
      var to = V.returnTo || p.back || 'vtitle';
      V.returnTo = null;
      if (to === 'vtitle' && T.item) { K.show('vtitle', true); paintButtons(); if (T.eps) T.eps.setItems(T.epList, T.eps.sel); }
      else if (to === 'vod' && B.rail) { K.show('vod', true); refreshBrowse(); }
      else K.goBack(to);
    }
    // A movie that stalls or loses its connection carries on from where it was (live TV does the same)
    function recover(why) {
      if (Date.now() - (V.recoveredAt || 0) > 60000) V.attempt = 0;
      V.attempt = (V.attempt || 0) + 1;
      var at = V.lastPos || vid.currentTime || (V.p && V.p.startAt) || 0, p = V.p;
      dbg('vod reconnect', V.attempt, why, 'at', hms(at));
      V.state = 'loading'; V.step = 'Reconnecting…';
      setSpin(true);
      showOSD(true);
      report();
      stopVideo();
      setTimeout(function () {
        if (!V.active || V.p !== p) return;
        setSource(p.url);
        V.pendingStart = at;
        var pr = vid.play();
        if (pr && pr.catch) pr.catch(function () {});
        clearTimeout(V.loadTimer);
        V.loadTimer = setTimeout(function () { if (V.state === 'loading') fail('no picture after reconnecting'); }, 40000);
      }, 1500 * V.attempt);
    }
    function fail(reason) {
      if (!V.active) return;
      var code0 = vid.error ? vid.error.code : 0;
      if (code0 !== 4 && (V.attempt || 0) < 4 && (V.lastPos > 5 || reason === 'stalled')) { recover(reason); return; }
      dbg('vod fail:', reason);
      clearTimeout(V.loadTimer);
      setSpin(false);
      V.state = 'error';
      var code = vid.error ? vid.error.code : 0, ext = String(V.p.url).split('?')[0].split('.').pop().toLowerCase();
      var why = code === 4 ? "This TV can't play this file" + (ext && ext.length <= 4 ? ' (' + ext.toUpperCase() + ')' : '') + '. Try another source.'
        : code === 2 ? 'The connection to the video was lost.' : "The video didn't start.";
      V.error = why;
      showErr("Can't play this", why + (V.p.sent ? '' : ' Press OK to try again.'));
      report();
    }
    function showErr(title, text) {
      var e = $('vErr');
      e.querySelector('h2').textContent = title;
      e.querySelector('p').textContent = text;
      e.style.display = 'block';
      showOSD(true);
    }
    function hideErr() { $('vErr').style.display = 'none'; }

    // ---- the controls: a timeline to point at and click, and a row of buttons (also reachable with the arrows)
    var ICON = {
      play: '<svg viewBox="0 0 24 24"><path d="M8 5v14l11-7z" fill="currentColor"/></svg>',
      pause: '<svg viewBox="0 0 24 24"><path d="M7 5h4v14H7zM13 5h4v14h-4z" fill="currentColor"/></svg>',
      back: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 12a8 8 0 1 0 2.3-5.7"/><path d="M4 3v4h4"/></svg>',
      fwd: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M20 12a8 8 0 1 1-2.3-5.7"/><path d="M20 3v4h-4"/></svg>',
      subs: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><rect x="3" y="5" width="18" height="14" rx="3"/><path d="M7 12h4M13 12h4M7 15.5h7"/></svg>',
      next: '<svg viewBox="0 0 24 24"><path d="M5 5v14l10-7zM16 5h3v14h-3z" fill="currentColor"/></svg>',
      stop: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round"><path d="M15 5l-7 7 7 7"/></svg>'
    };
    var BTNS = [
      { id: 'stop', icon: 'stop', label: 'Back', wide: true },
      { sp: true },
      { id: 'back30', icon: 'back', n: '30', label: '30 s' },
      { id: 'back10', icon: 'back', n: '10', label: '10 s' },
      { id: 'pp', big: true },
      { id: 'fwd10', icon: 'fwd', n: '10', label: '10 s' },
      { id: 'fwd30', icon: 'fwd', n: '30', label: '30 s' },
      { sp: true },
      { id: 'subs', icon: 'subs', label: 'Subtitles · Audio', wide: true },
      { id: 'next', icon: 'next', label: 'Next episode', wide: true }
    ];
    function buildControls() {
      var box = $('vCtl');
      box.innerHTML = '';
      BTNS.forEach(function (b) {
        if (b.sp) { box.appendChild(el('div', 'sp')); return; }
        var e = el('div', 'vbtn' + (b.big ? ' big' : '') + (b.wide ? ' wide' : ''));
        e.id = 'vb-' + b.id;
        e.innerHTML = b.big ? ICON.play : ICON[b.icon] + (b.n ? '<span class="n">' + b.n + '</span>' : '');
        if (b.label && !b.n) e.appendChild(el('span', 'lb', b.label));
        e.addEventListener('mouseenter', function () { V.focus = b.id; paintFocus(); showOSD(); });
        e.addEventListener('click', function (ev) { ev.stopPropagation(); V.focus = b.id; ctl(b.id); });
        box.appendChild(e);
      });
    }
    function btnIds() {
      return BTNS.filter(function (b) { return b.id && !$('vb-' + b.id).classList.contains('off'); }).map(function (b) { return b.id; });
    }
    function paintFocus() {
      $('vBarWrap').classList.toggle('focus', V.focus === 'bar');
      BTNS.forEach(function (b) { if (b.id) $('vb-' + b.id).classList.toggle('focus', V.focus === b.id); });
    }
    function ctl(id) {
      if (!V.active) return;
      var t = vid.currentTime || 0;
      if (id === 'pp') togglePause();
      else if (id === 'back10') seekTo(t - 10);
      else if (id === 'back30') seekTo(t - 30);
      else if (id === 'fwd10') seekTo(t + 10);
      else if (id === 'fwd30') seekTo(t + 30);
      else if (id === 'subs') openPanel();
      else if (id === 'next') { var nx = nextEpisodeOf(V.p); if (nx) { clearNext(); playNext(nx); } return; }
      else if (id === 'stop') { finish(true); return; }
      showOSD(vid.paused);
    }
    function barFraction(ev) {
      var r = $('vBarWrap').getBoundingClientRect();
      return Math.max(0, Math.min(1, (ev.clientX - r.left) / Math.max(1, r.width)));
    }
    function initControls() {
      buildControls();
      var wrap = $('vBarWrap'), tip = $('vTip'), drag = false;
      function preview(ev) {
        var d = vid.duration;
        if (!isFinite(d) || !d) return;
        var f = barFraction(ev);
        tip.style.display = 'block';
        tip.style.left = (f * 100) + '%';
        tip.textContent = hms(f * d);
        if (drag) { V.seekTo = f * d; paintOSD(); }
      }
      wrap.addEventListener('mouseenter', function () { V.focus = 'bar'; paintFocus(); });
      wrap.addEventListener('mousemove', function (ev) { preview(ev); showOSD(true); });
      wrap.addEventListener('mouseleave', function () { if (!drag) tip.style.display = 'none'; showOSD(); });
      wrap.addEventListener('mousedown', function (ev) {
        var d = vid.duration;
        if (!isFinite(d) || !d) return;
        ev.preventDefault();
        drag = true;
        wrap.classList.add('drag');
        clearTimeout(V.seekTimer);
        V.seekTo = barFraction(ev) * d;
        preview(ev);
      });
      document.addEventListener('mouseup', function () {
        if (!drag) return;
        drag = false;
        wrap.classList.remove('drag');
        $('vTip').style.display = 'none';
        commitSeek();
      });
      wrap.addEventListener('click', function (ev) { ev.stopPropagation(); });
      // Moving the pointer brings the controls back; clicking the picture itself pauses or plays
      $('vplayer').addEventListener('mousemove', function () { if (V.active && !V.panel) showOSD(); });
      vid.addEventListener('click', function () { if (V.active && !V.panel) togglePause(); });
    }

    function paintOSD() {
      var d = vid.duration || 0, t = V.seekTo != null ? V.seekTo : vid.currentTime || 0;
      var ok = isFinite(d) && d > 0;
      $('vNow').textContent = hms(t);
      $('vDur').textContent = ok ? hms(d) : '';
      $('vFill').style.width = ok ? Math.min(100, t / d * 100) + '%' : '0';
      $('vKnob').style.left = ok ? Math.min(100, t / d * 100) + '%' : '0';
      var pp = $('vb-pp');
      if (pp) {
        var showPause = !vid.paused && V.state !== 'ended' && V.state !== 'error';
        if (pp._st !== showPause) { pp._st = showPause; pp.innerHTML = showPause ? ICON.pause : ICON.play; }
        $('vb-next').classList.toggle('off', !(V.p && nextEpisodeOf(V.p)));
        paintFocus();
      }
      var buf = 0;
      try { if (vid.buffered && vid.buffered.length) buf = vid.buffered.end(vid.buffered.length - 1); } catch (e) {}
      $('vBuf').style.width = ok ? Math.min(100, buf / d * 100) + '%' : '0';
      $('vState').textContent = V.seekTo != null ? (V.seekTo > (vid.currentTime || 0) ? '▶▶ ' : '◀◀ ') + hms(V.seekTo)
        : V.state === 'paused' ? 'Paused' : V.state === 'loading' ? (V.step || 'Loading…') : V.state === 'ended' ? 'Finished' : '';
    }
    function osdOn() { return $('vosd').classList.contains('on'); }
    function showOSD(sticky) {
      paintOSD();
      $('vosd').classList.add('on');
      clearTimeout(V.osdTimer);
      if (!sticky && V.state === 'playing') V.osdTimer = setTimeout(function () {
        if (V.state === 'playing' && !$('vBarWrap').classList.contains('drag')) { $('vosd').classList.remove('on'); V.focus = 'pp'; }
      }, 5000);
    }
    function togglePause() {
      if (V.state === 'error' || !V.active) return;
      if (vid.paused) { var pr = vid.play(); if (pr && pr.catch) pr.catch(function () {}); } else vid.pause();
      showOSD(vid.paused);
    }
    // Arrow presses add up (10 s, then 30 s, then a minute per press) and the jump happens when they stop
    function nudge(dir, big) {
      if (!V.active || V.state === 'error') return;
      var now = Date.now();
      V.seekCount = now - V.seekLast < 900 ? V.seekCount + 1 : 0;
      V.seekLast = now;
      var step = big ? 30 : V.seekCount > 12 ? 60 : V.seekCount > 5 ? 30 : 10;
      var d = vid.duration || 0, from = V.seekTo != null ? V.seekTo : vid.currentTime || 0;
      V.seekTo = Math.max(0, from + dir * step);
      if (d && isFinite(d)) V.seekTo = Math.min(d - 2, V.seekTo);
      showOSD(true);
      clearTimeout(V.seekTimer);
      V.seekTimer = setTimeout(commitSeek, 750);
    }
    function commitSeek() {
      if (V.seekTo == null) return;
      var t = V.seekTo;
      V.seekTo = null;
      seekTo(t);
    }
    function seekTo(t) {
      try { vid.currentTime = Math.max(0, t); } catch (e) { dbg('seek failed', e && e.message); }
      if (V.ended) { V.ended = false; clearNext(); var pr = vid.play(); if (pr && pr.catch) pr.catch(function () {}); }
      showOSD(vid.paused);
    }

    // Subtitles and audio
    function srtToVtt(text) {
      var t = String(text).replace(/^\uFEFF/, '').replace(/\r/g, '');
      if (/^WEBVTT/.test(t)) return t;
      return 'WEBVTT\n\n' + t.replace(/(\d\d:\d\d:\d\d),(\d\d\d)/g, '$1.$2').replace(/^\d+\s*\n(?=\d\d:\d\d)/gm, '');
    }
    function tracksOf(list) { var out = []; if (list) for (var i = 0; i < list.length; i++) out.push(list[i]); return out; }
    function subtitleChoices() {
      var out = [{ key: 'off', label: 'Off' }];
      tracksOf(vid.textTracks).forEach(function (t, i) {
        if (t._antenna) return;
        if (t.kind !== 'subtitles' && t.kind !== 'captions') return;
        out.push({ key: 'in' + i, label: t.label || langName(t.language) || ('Track ' + (i + 1)) });
      });
      V.subs.forEach(function (s) { out.push({ key: s.key, label: s.label }); });
      return out;
    }
    // Every audio track, even when there's only one (so it's clear what's playing). Switching uses the TV's own track
    // list (or hls.js's); the NAS's probe adds names, and lists the tracks when the TV doesn't.
    function audioChoices() {
      var a = tracksOf(vid.audioTracks), pr = (V.probe && V.probe.audio) || [];
      if (V.hls && V.hls.audioTracks && V.hls.audioTracks.length) {
        return V.hls.audioTracks.map(function (t, i) { return { key: 'h' + i, label: t.name || langName(t.lang) || ('Audio ' + (i + 1)), on: V.hls.audioTrack === i }; });
      }
      if (a.length) {
        return a.map(function (t, i) {
          var p = a.length === pr.length ? pr[i] : null;
          return { key: 'a' + i, label: p ? audioLabel(p, i) : (t.label || langName(t.language) || ('Audio ' + (i + 1))), on: !!t.enabled };
        });
      }
      return pr.map(function (t, i) { return { key: 'p' + i, label: audioLabel(t, i), on: i === 0 && pr.length === 1 }; });
    }
    function langName(code) {
      var c = String(code || '').toLowerCase(), names = { en: 'English', eng: 'English', fr: 'French', fre: 'French', fra: 'French', es: 'Spanish',
        spa: 'Spanish', de: 'German', ger: 'German', deu: 'German', it: 'Italian', ita: 'Italian', pt: 'Portuguese', por: 'Portuguese',
        ar: 'Arabic', ara: 'Arabic', nl: 'Dutch', dut: 'Dutch', ja: 'Japanese', jpn: 'Japanese' };
      return names[c] || (code ? String(code).toUpperCase() : '');
    }
    function setSubtitle(key) {
      tracksOf(vid.textTracks).forEach(function (t) { t.mode = 'disabled'; });
      V.subOn = key === 'off' ? '' : key;
      if (key === 'off') { report(); return; }
      if (key.indexOf('in') === 0) {
        var t = tracksOf(vid.textTracks)[+key.slice(2)];
        if (t) t.mode = 'showing';
        report();
        return;
      }
      var s = V.subs.filter(function (x) { return x.key === key; })[0];
      if (!s) return;
      if (s.track) { s.track.mode = 'showing'; report(); return; }
      toast('Loading subtitles…', 2000);
      K.getText(s.url, 20000).then(function (text) {
        var url = URL.createObjectURL(new Blob([srtToVtt(text)], { type: 'text/vtt' }));
        var tr = document.createElement('track');
        tr.kind = 'subtitles'; tr.label = s.label; tr.srclang = s.lang || 'und'; tr.src = url;
        vid.appendChild(tr);
        s.track = tr.track;
        tr.track._antenna = true;
        tr.track.mode = V.subOn === key ? 'showing' : 'disabled';
        report();
      }).catch(function (e) { toast("Couldn't load those subtitles", 2500); dbg('subtitles failed:', String(e.message || e)); });
    }
    function setAudio(key) {
      var n = +key.slice(1);
      if (key[0] === 'h' && V.hls) V.hls.audioTrack = n;
      else if (key[0] === 'a') tracksOf(vid.audioTracks).forEach(function (t, i) { t.enabled = i === n; });
      else if (key[0] === 'p' && V.probe && V.probe.audio.length > 1) toast("The TV's player doesn't let this file switch audio tracks", 3500);
      report();
    }
    function openPanel() {
      var rows = [], subs = subtitleChoices(), aud = audioChoices();
      rows.push({ head: 'Subtitles' });
      subs.forEach(function (s) { rows.push({ label: s.label, on: (V.subOn || 'off') === s.key, act: function () { setSubtitle(s.key); } }); });
      rows.push({ head: 'Audio' });
      if (aud.length) aud.forEach(function (a) { rows.push({ label: a.label, on: a.on, act: function () { setAudio(a.key); } }); });
      else rows.push({ label: V.probe ? 'Built into the video' : 'Checking the audio tracks…', on: !!V.probe, act: function () {} });
      V.panel = true; V.panelRows = rows;
      V.panelIdx = 1;
      for (var i = 0; i < rows.length; i++) if (rows[i].on) { V.panelIdx = i; break; }
      paintPanel();
      $('vpanel').classList.add('on');
      showOSD(true);
    }
    function paintPanel() {
      var box = $('vpanelList');
      box.innerHTML = '';
      V.panelRows.forEach(function (r, i) {
        if (r.head) { box.appendChild(el('div', 'pn-head', r.head)); return; }
        var e = el('div', 'pn-row' + (i === V.panelIdx ? ' focus' : '') + (r.on ? ' on' : ''), r.label);
        e.addEventListener('click', function () { V.panelIdx = i; r.act(); setTimeout(openPanelKeep, 300); });
        e.addEventListener('mouseenter', function () { if (V.panelIdx !== i) { V.panelIdx = i; markPanelFocus(); } });
        box.appendChild(e);
      });
      markPanelFocus(true);
    }
    // Keeps the focused row in view as the arrows move through a long list (the Magic Remote's wheel scrolls it too)
    function markPanelFocus(scroll) {
      var rows = $('vpanelList').children, n = 0, focused = null;
      for (var j = 0; j < V.panelRows.length; j++) {
        var e = rows[j]; if (!e) break;
        if (e.classList.contains('pn-row')) { var f = j === V.panelIdx; e.classList.toggle('focus', f); if (f) focused = e; }
        n++;
      }
      if (!focused || !scroll) return;
      var box = $('vpanel'), top = focused.offsetTop, bot = top + focused.offsetHeight;
      if (top - 80 < box.scrollTop) box.scrollTop = Math.max(0, top - 80);
      else if (bot + 80 > box.scrollTop + box.clientHeight) box.scrollTop = bot + 80 - box.clientHeight;
    }
    function openPanelKeep() { if (!V.panel) return; var i = V.panelIdx; openPanel(); V.panelIdx = i; paintPanel(); }
    function closePanel() { V.panel = false; $('vpanel').classList.remove('on'); }
    function panelKey(k) {
      var n = V.panelRows.length, i;
      if (k === 'up') { for (i = V.panelIdx - 1; i >= 0; i--) if (!V.panelRows[i].head) { V.panelIdx = i; break; } paintPanel(); }
      else if (k === 'down') { for (i = V.panelIdx + 1; i < n; i++) if (!V.panelRows[i].head) { V.panelIdx = i; break; } paintPanel(); }
      else if (k === 'ok') { var r = V.panelRows[V.panelIdx]; if (r && r.act) { r.act(); setTimeout(openPanelKeep, 300); } }
      else if (k === 'back' || k === 'left' || k === 'right') { closePanel(); showOSD(); }
    }

    // The end: the next episode of a series picked on this TV starts by itself after a countdown
    function onEnded() {
      V.ended = true;
      V.state = 'ended';
      setSpin(false);
      if (V.p) savePos(V.p, vid.duration || vid.currentTime, vid.duration || 0, true);
      report();
      var next = V.p && nextEpisodeOf(V.p);
      if (next) {
        V.nextLeft = 10;
        $('vnext').classList.add('on');
        paintNext(next);
        V.nextTimer = setInterval(function () {
          V.nextLeft--;
          if (V.nextLeft <= 0) { clearNext(); playNext(next); } else paintNext(next);
        }, 1000);
      } else {
        showOSD(true);
        if (!V.p.sent) setTimeout(function () { if (V.ended && V.active) finish(true); }, 4000);
      }
    }
    // The next episode: for Stremio, a source from the same add-on and quality, when one plays on the TV
    function playNext(next) {
      if (!next.vid) { playEpisode(next, true); return; }
      var p = V.p, grp = p && p.st && p.st.group, addon = p && p.st && p.st.addon, found = null, same = null, any = null;
      toast('Finding S' + next.season + ' · E' + next.num + '…', 4000);
      ST.sources(T.item.type, next.vid, function (a, list) {
        (list || []).forEach(function (s) {
          var k = srcKind(s);
          if (k !== 'tv' && k !== 'nas') return;
          if (!found && grp && s.group === grp) found = s;
          if (!same && s.addon === addon) same = s;
          if (!any) any = s;
        });
      }).then(function () {
        var s = found || same || any;
        T.srcFor = { ep: next, startAt: 0, vid: next.vid };
        if (s && !s.url && s.infoHash) playViaNas(s);
        else if (s) playStremio(s);
        else { finish(true); showSources(next, 0); }
      });
    }
    function paintNext(next) {
      $('vnextT').textContent = 'Up next  ·  S' + next.season + ' · E' + next.num;
      $('vnextS').textContent = 'Starts in ' + V.nextLeft + ' s  ·  OK to play now  ·  Back to stop';
    }
    function clearNext() { clearInterval(V.nextTimer); V.nextTimer = null; $('vnext').classList.remove('on'); }

    function playerKey(k) {
      if (V.panel) { panelKey(k); return; }
      if (V.nextTimer) {
        if (k === 'ok') { var next = nextEpisodeOf(V.p); clearNext(); if (next) playNext(next); }
        else if (k === 'back' || k === 'stop') { clearNext(); finish(true); }
        return;
      }
      if (V.state === 'error') {
        if (k === 'ok' && V.p && !V.p.sent) { var p = V.p; p.startAt = vid.currentTime || p.startAt; start(p); }
        else if (k === 'back' || k === 'stop' || k === 'ok') finish(true);
        return;
      }
      // Media keys work the same whatever is on screen
      if (k === 'playpause') { togglePause(); return; }
      if (k === 'play') { if (vid.paused) togglePause(); return; }
      if (k === 'pause') { if (!vid.paused) togglePause(); return; }
      if (k === 'rew') { V.focus = 'bar'; nudge(-1, true); return; }
      if (k === 'ff') { V.focus = 'bar'; nudge(1, true); return; }
      if (k === 'back' || k === 'stop') { if (osdOn() && V.state === 'playing') { $('vosd').classList.remove('on'); return; } finish(true); return; }
      if (k === 'yellow') { openPanel(); return; }
      if (k === 'blue') { K.toggleDebug(); return; }
      // Controls hidden: ◀ ▶ jump right away, OK pauses, ▲ ▼ show the buttons
      if (!osdOn()) {
        if (k === 'left' || k === 'right') { V.focus = 'bar'; nudge(k === 'left' ? -1 : 1); }
        else if (k === 'ok') { V.focus = 'pp'; togglePause(); }
        else if (k === 'up' || k === 'down') { V.focus = 'pp'; showOSD(); }
        return;
      }
      // Controls showing: ▲ ▼ move between the timeline and the buttons, ◀ ▶ seek or move, OK presses
      if (V.focus === 'bar') {
        if (k === 'left' || k === 'right') nudge(k === 'left' ? -1 : 1);
        else if (k === 'down') { V.focus = 'pp'; showOSD(); }
        else if (k === 'ok') { if (V.seekTo != null) { clearTimeout(V.seekTimer); commitSeek(); } else togglePause(); }
        else showOSD();
        return;
      }
      var ids = btnIds(), i = ids.indexOf(V.focus);
      if (i < 0) { V.focus = 'pp'; i = ids.indexOf('pp'); }
      if (k === 'left') { V.focus = ids[Math.max(0, i - 1)]; showOSD(); }
      else if (k === 'right') { V.focus = ids[Math.min(ids.length - 1, i + 1)]; showOSD(); }
      else if (k === 'up') { V.focus = 'bar'; showOSD(); }
      else if (k === 'ok') ctl(V.focus);
      else showOSD();
    }

    // ---------------------------------------------------------------- the phone that sent the movie
    // GET <link>/report?s=<what the TV is doing>; the answer is {"cmds":[{"action":"pause"}, …]}
    function stateBody() {
      var st = V.state, d = vid && isFinite(vid.duration) ? vid.duration : 0;
      return { state: st, pos: Math.floor((vid.currentTime || 0) * 1000), dur: Math.floor(d * 1000), step: st === 'loading' ? (V.step || 'Starting') : '',
        error: V.error || '', muted: !!vid.muted,
        subs: subtitleChoices().map(function (s) { return { key: s.key, label: s.label, on: (V.subOn || 'off') === s.key }; }),
        audio: audioChoices() };
    }
    function report() {
      if (!V.link) return;
      var body = stateBody();
      var link = V.link, x = new XMLHttpRequest();
      x.open('GET', link + '/report?s=' + encodeURIComponent(JSON.stringify(body)), true);
      x.timeout = 4000;
      x.onload = function () {
        V.linkFails = 0;
        if (x.status !== 200) return;
        var j = null;
        try { j = JSON.parse(x.responseText); } catch (e) {}
        if (j && j.cmds && j.cmds.length && V.link === link) j.cmds.forEach(command);
      };
      x.onerror = x.ontimeout = function () { if (++V.linkFails === 5) dbg('the phone stopped answering'); };
      x.send();
    }
    function command(c) {
      var a = c && c.action;
      if (!a || !V.active) return;
      dbg('phone:', a);
      if (a === 'pause') togglePause();
      else if (a === 'play') { if (vid.paused) togglePause(); }
      else if (a === 'back10' || a === 'back30' || a === 'fwd10' || a === 'fwd30') {
        var s = (a.indexOf('30') > 0 ? 30 : 10) * (a.indexOf('back') === 0 ? -1 : 1);
        seekTo((vid.currentTime || 0) + s);
      }
      else if (a === 'seekTo' && c.position != null) seekTo(+c.position / 1000);
      else if (a === 'subtitle' && c.key) setSubtitle(String(c.key));
      else if (a === 'audio' && c.key) setAudio(String(c.key));
      else if (a === 'mute') { vid.muted = !vid.muted; report(); }
      else if (a === 'stop') { V.returnTo = V.returnTo || 'browse'; finish(true); }
      else if (a === 'step' && V.state === 'loading') { V.step = String(c.text || ''); paintOSD(); }
      else if (a === 'next') { var nx = nextEpisodeOf(V.p); if (nx) { clearNext(); playNext(nx); } }
    }

    function initVideo() {
      vid = $('vvideo');
      vid.addEventListener('loadedmetadata', function () {
        // The TV can drop a jump made this early, so it's checked again once the picture starts
        if (V.pendingStart) { try { vid.currentTime = V.pendingStart; } catch (e) {} }
        dbg('vod metadata', vid.videoWidth + 'x' + vid.videoHeight, hms(vid.duration), 'text tracks', vid.textTracks ? vid.textTracks.length : '-',
          'audio tracks', vid.audioTracks ? vid.audioTracks.length : '-');
      });
      vid.addEventListener('playing', function () {
        if (!V.active) return;
        V.recoveredAt = Date.now();
        if (V.pendingStart) {
          // The TV's player reports the jump, then starts from the beginning anyway: look again shortly after
          var want = V.pendingStart, p0 = V.p;
          V.pendingStart = 0;
          [0, 1500, 4000].forEach(function (ms) {
            setTimeout(function () {
              if (V.p !== p0 || !V.active) return;
              // (a jump lands on the keyframe before it, up to ~10 s early: only a real restart from the top counts)
              if (want > 20 && (vid.currentTime || 0) < want - 15) { try { vid.currentTime = want; } catch (e) {} dbg('resume again at', hms(want), '(after', ms, 'ms)'); }
            }, ms);
          });
        }
        clearTimeout(V.loadTimer);
        setSpin(false);
        hideErr();
        V.state = 'playing'; V.error = ''; V.step = '';
        showOSD();
        report();
      });
      vid.addEventListener('pause', function () { if (V.active && !V.ended && V.state !== 'error') { V.state = 'paused'; showOSD(true); report(); } });
      vid.addEventListener('waiting', function () { if (V.active && V.state !== 'paused') setSpin(true); });
      vid.addEventListener('seeked', function () { if (V.active && !vid.paused) setSpin(false); paintOSD(); });
      vid.addEventListener('timeupdate', function () {
        if (!V.active) return;
        if (vid.currentTime > 0 && V.state === 'playing') V.lastPos = vid.currentTime;
        if ($('vosd').classList.contains('on')) paintOSD();
        if (Date.now() - V.lastSave > 10000 && vid.currentTime > 5) { V.lastSave = Date.now(); savePos(V.p, vid.currentTime, vid.duration || 0); }
      });
      vid.addEventListener('ended', function () { if (V.active) onEnded(); });
      vid.addEventListener('error', function () { if (V.active && (vid.getAttribute('src') || V.hls)) fail('media error ' + (vid.error ? vid.error.code + ' ' + (vid.error.message || '') : '')); });
      initControls();
      // Stall watchdog: playing, not paused, and the picture hasn't moved for 15 s
      var lastT = -1, still = 0;
      setInterval(function () {
        if (!V.active || V.state !== 'playing' || vid.paused || V.seekTo != null) { still = 0; lastT = -1; return; }
        if (vid.currentTime === lastT) { if (++still >= 5) { still = 0; recover('stalled'); } }
        else { still = 0; lastT = vid.currentTime; }
      }, 3000);
    }

    // ---------------------------------------------------------------- what app.js uses
    initVideo();
    return {
      screens: SCREENS,
      handles: function (screen) { return SCREENS.indexOf(screen) >= 0; },
      busy: function () { return V.active; },
      open: open,
      openTitle: function (i) { if (B.items[i]) openItem(B.items[i]); },
      pressFirst: function () { if (S.screen === 'vtitle' && T.btns[0]) T.btns[0].act(); },
      key: function (k) {
        if (S.screen === 'vod') browseKey(k);
        else if (S.screen === 'vtitle') titleKey(k);
        else if (S.screen === 'vplayer') playerKey(k);
      },
      // Sent by a phone: { url, title, sub, poster, startAt (ms), link, subs: [{lang, label, url}] }
      launch: function (v) {
        if (!v || !v.url) return;
        start({ sent: true, url: v.url, title: v.title || 'Movie', sub: v.sub || '', icon: v.poster || '', startAt: (+v.startAt || 0) / 1000,
          link: v.link || null, subs: v.subs || [], step: v.step || '' });
      },
      // Another phone request (a live channel) takes the screen
      stop: function () { if (V.active) { V.returnTo = 'browse'; finish(false, true); } },
      noteScreen: function (name) { if (V.active) V.returnTo = name; },
      onHidden: function () {
        if (!V.active) return;
        if (!vid.paused) vid.pause();
        if (vid.currentTime > 5) savePos(V.p, vid.currentTime, vid.duration || 0);
      },
      stremio: ST,
      // For a phone that didn't start this movie: what's playing, and its remote's presses
      hasLink: function () { return !!V.link; },
      phoneState: function () {
        if (!V.active || !V.p) return null;
        var b = stateBody(), p = V.p;
        b.id = (p.st && p.st.videoId) || String(p.epId || p.id || '');
        b.type = p.kind === 'series' || (p.st && p.st.meta && p.st.meta.type === 'series') ? 'series' : 'movie';
        b.title = p.title || '';
        b.subtitle = p.sub || '';
        b.poster = p.icon || '';
        b.hasNext = !!nextEpisodeOf(p);
        return b;
      },
      phoneCommand: function (c) { command(c); },
      reset: function () { D = { cats: {}, items: {}, all: {}, allLoading: {} }; B.key = ''; T.item = null; }
    };
  };
})();
