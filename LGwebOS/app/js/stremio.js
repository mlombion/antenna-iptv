/* Antenna for LG webOS: the Stremio account and add-ons, used the way Stremio's own apps use them
 * (a port of Shared/Stremio/StremioCore.swift and StremioStore.swift). vod.js draws the screens. */
(function () {
  'use strict';

  window.AntennaStremio = function (K) {
    var store = K.store, dbg = K.dbg;
    var CFG = window.ANTENNA_CFG || {};
    // A dev build can point at Tools/mock_stremio.py (LG_DEV_STREMIO); a release build has no such setting
    var API = CFG.stremioApi || 'https://api.strem.io/api/', LINK = CFG.stremioLink || 'https://link.stremio.com/api/v2/';
    var SHOWN = { movie: 1, series: 1 };
    var A = { key: store.get('stremio.key', ''), email: store.get('stremio.email', ''), addons: [], library: [], loaded: false, dirty: {}, lastPush: 0 };

    // ---------------------------------------------------------------- plumbing
    function xhr(method, url, body, timeout) {
      return new Promise(function (resolve, reject) {
        var x = new XMLHttpRequest();
        x.open(method, url, true);
        x.timeout = timeout || 20000;
        if (body) x.setRequestHeader('Content-Type', 'application/json');
        x.onload = function () {
          var j = null;
          try { j = JSON.parse(x.responseText); } catch (e) {}
          if (x.status >= 200 && x.status < 300 && j) resolve(j); else reject(new Error(j ? 'HTTP ' + x.status : 'Unexpected answer'));
        };
        x.onerror = function () { reject(new Error("Can't reach Stremio. Check the TV's internet connection.")); };
        x.ontimeout = function () { reject(new Error('Stremio took too long to answer.')); };
        x.send(body ? JSON.stringify(body) : null);
      });
    }
    function call(method, body) {
      return xhr('POST', API + method, body).then(function (o) {
        if (o.error) {
          var m = o.error.message || 'error', out = o.error.code === 1 || /session/i.test(m);
          var e = new Error(out ? 'Your Stremio sign-in expired. Sign in again.' : 'Stremio: ' + m);
          e.signedOut = out;
          throw e;
        }
        return o.result;
      });
    }
    function enc(s) { return encodeURIComponent(s).replace(/[!'()*]/g, function (c) { return '%' + c.charCodeAt(0).toString(16).toUpperCase(); }); }

    // ---------------------------------------------------------------- add-ons
    function strings(v) { return Array.isArray(v) ? v.filter(function (x) { return typeof x === 'string' && x; }) : []; }
    function parseAddon(d) {
      var m = d && d.manifest;
      if (!m || !d.transportUrl) return null;
      var a = { url: d.transportUrl, id: m.id || d.transportUrl, name: m.name || m.id || 'Add-on', types: strings(m.types),
        prefixes: m.idPrefixes ? strings(m.idPrefixes) : null, resources: [], catalogs: [],
        adult: !!(m.behaviorHints && m.behaviorHints.adult), needsConfig: !!(m.behaviorHints && m.behaviorHints.configurationRequired) };
      (m.resources || []).forEach(function (r) {
        if (typeof r === 'string') a.resources.push({ name: r, types: null, prefixes: null });
        else if (r && r.name) a.resources.push({ name: r.name, types: r.types ? strings(r.types) : null, prefixes: r.idPrefixes ? strings(r.idPrefixes) : null });
      });
      (m.catalogs || []).forEach(function (c) {
        var extras = (c.extra || []).filter(function (e) { return e && e.name; }).map(function (e) { return { name: e.name, required: !!e.isRequired }; });
        var req = strings(c.extraRequired);
        strings(c.extraSupported).forEach(function (n) { if (!extras.some(function (e) { return e.name === n; })) extras.push({ name: n, required: req.indexOf(n) >= 0 }); });
        a.catalogs.push({ addon: a, type: c.type || '', id: c.id || '', name: c.name || c.id || '', extras: extras,
          key: a.id + '/' + (c.type || '') + '/' + (c.id || '') });
      });
      return a;
    }
    function provides(a, resource, type, id) {
      if (a.needsConfig) return false;
      var r = a.resources.filter(function (x) { return x.name === resource; })[0];
      if (!r || (r.types || a.types).indexOf(type) < 0) return false;
      var p = r.prefixes || a.prefixes || [];
      return !p.length || p.some(function (x) { return id.indexOf(x) === 0; });
    }
    function addonURL(a, resource, type, id, extra) {
      var base = a.url.replace(/\/manifest\.json$/, '');
      var tail = extra && extra.length ? '/' + extra.map(function (e) { return enc(e[0]) + '=' + enc(e[1]); }).join('&') : '';
      return base + '/' + resource + '/' + enc(type) + '/' + enc(id) + tail + '.json';
    }
    function visible() { return A.addons.filter(function (a) { return !(S().hideAdult && a.adult); }); }
    function S() { return K.S; }
    function needsInput(c) { return c.extras.some(function (e) { return e.required; }); }
    function searchOnly(c) { return c.extras.every(function (e) { return !e.required || e.name === 'search'; }); }

    // ---------------------------------------------------------------- titles
    function meta(o, type) {
      if (!o || !o.id) return null;
      return { id: String(o.id), type: o.type || type || 'movie', name: o.name || String(o.id), poster: o.poster || '', background: o.background || '',
        description: o.description || '', year: String(o.releaseInfo || o.year || ''), rating: o.imdbRating ? String(o.imdbRating) : '',
        genres: strings(o.genres).length ? strings(o.genres) : strings(o.genre), runtime: o.runtime || '' };
    }
    function video(o) {
      if (!o || !o.id) return null;
      return { id: String(o.id), title: o.title || o.name || String(o.id), season: o.season != null ? +o.season : null,
        episode: o.episode != null ? +o.episode : (o.number != null ? +o.number : null), overview: o.overview || o.description || '',
        released: o.released || '', thumbnail: o.thumbnail || '' };
    }
    function stream(o, addonName) {
      if (!o) return null;
      var h = o.behaviorHints || {};
      return { raw: o, addon: addonName, name: o.name || '', title: o.title || o.description || '', url: o.url || '', infoHash: o.infoHash || '',
        ytId: o.ytId || '', external: o.externalUrl || '', fileIdx: o.fileIdx, sources: strings(o.sources || o.announce),
        group: h.bingeGroup || '', filename: h.filename || '', size: +h.videoSize || 0,
        headers: h.proxyHeaders && h.proxyHeaders.request ? h.proxyHeaders.request : null };
    }

    // ---------------------------------------------------------------- the library (Continue watching)
    function libItem(id) { for (var i = 0; i < A.library.length; i++) if (A.library[i]._id === id) return A.library[i]; return null; }
    function mtime(it) { return Date.parse(it._mtime || '') || 0; }
    function n(st, k) { return Math.round(+st[k] || 0); }
    function continueWatching() {
      return A.library.filter(function (it) {
        var st = it.state || {};
        return it.type !== 'other' && (!it.removed || it.temp) && n(st, 'timeOffset') > 0;
      }).sort(function (a, b) { return mtime(b) - mtime(a); }).slice(0, 40);
    }
    function libraryItems() {
      return A.library.filter(function (it) { return !it.removed && !it.temp; }).sort(function (a, b) { return mtime(b) - mtime(a); });
    }
    // Stremio's own progress rules, so Continue watching and "watched" match the official apps
    function recordProgress(m, videoId, nextVideoId, time, duration, final) {
      if (!A.key) return;
      var t = Math.round(time * 1000), d = Math.round(duration * 1000);
      if (!(t > 0 && d > 0)) return;
      var now = new Date().toISOString();
      var it = libItem(m.id) || { _id: m.id, name: m.name, type: m.type, poster: m.poster || null, posterShape: 'poster', removed: true, temp: true,
        _ctime: now, state: { lastWatched: now, timeWatched: 0, timeOffset: 0, overallTimeWatched: 0, timesWatched: 0, flaggedWatched: 0,
          duration: 0, video_id: null, watched: null, noNotif: false }, behaviorHints: { defaultVideoId: null, featuredVideoId: null, hasScheduledVideos: false } };
      it = JSON.parse(JSON.stringify(it));
      var st = it.state = it.state || {};
      st.lastWatched = now;
      if (st.video_id !== videoId) {
        st.overallTimeWatched = n(st, 'overallTimeWatched') + n(st, 'timeWatched');
        st.timeWatched = 0; st.flaggedWatched = 0; st.timeOffset = 0; st.video_id = videoId;
      }
      var delta = t - n(st, 'timeOffset');
      if (delta > 0 && delta <= 60000) { st.timeWatched = n(st, 'timeWatched') + delta; st.overallTimeWatched = n(st, 'overallTimeWatched') + delta; }
      st.timeOffset = t;
      st.duration = d;
      if (n(st, 'timeWatched') > d * 0.7 && !n(st, 'flaggedWatched')) { st.flaggedWatched = 1; st.timesWatched = n(st, 'timesWatched') + 1; }
      if (final && t > d * 0.9) {
        if (nextVideoId) { st.overallTimeWatched = n(st, 'overallTimeWatched') + n(st, 'timeWatched'); st.video_id = nextVideoId; st.timeOffset = 1; st.timeWatched = 0; st.flaggedWatched = 0; }
        else st.timeOffset = 0;
      }
      it._mtime = now;
      A.library = A.library.filter(function (x) { return x._id !== it._id; }).concat([it]);
      A.dirty[it._id] = 1;
      push(final);
    }
    // Sends changes at most every 90 s while watching, as Stremio does
    function push(force) {
      if (!A.key || (!force && Date.now() - A.lastPush < 90000)) return;
      var ids = Object.keys(A.dirty);
      if (!ids.length) return;
      A.lastPush = Date.now();
      var changes = ids.map(libItem).filter(Boolean);
      A.dirty = {};
      call('datastorePut', { authKey: A.key, collection: 'libraryItem', changes: changes }).catch(function (e) {
        ids.forEach(function (id) { A.dirty[id] = 1; });
        dbg('stremio progress not saved:', String(e.message || e));
      });
    }

    // ---------------------------------------------------------------- account
    function setKey(key, email) {
      A.key = key || ''; A.email = email || '';
      store.set('stremio.key', A.key);
      store.set('stremio.email', A.email);
      A.loaded = false; A.addons = []; A.library = [];
    }
    function refresh() {
      if (!A.key) return Promise.reject(new Error('Not signed in to Stremio'));
      return Promise.all([
        call('addonCollectionGet', { type: 'AddonCollectionGet', authKey: A.key, update: true }),
        call('datastoreGet', { authKey: A.key, collection: 'libraryItem', ids: [], all: true })
      ]).then(function (r) {
        A.addons = ((r[0] && r[0].addons) || []).map(parseAddon).filter(Boolean);
        var fetched = (r[1] || []).filter(function (x) { return x && x._id && x.state; });
        // keep changes made here that haven't reached the account yet
        var unsent = A.library.filter(function (x) { return A.dirty[x._id]; });
        A.library = fetched.map(function (it) {
          var u = unsent.filter(function (x) { return x._id === it._id && mtime(x) > mtime(it); })[0];
          return u || it;
        }).concat(unsent.filter(function (u) { return !fetched.some(function (f) { return f._id === u._id; }); }));
        A.loaded = true;
        dbg('stremio:', A.addons.length, 'add-ons,', A.library.length, 'library items');
      }).catch(function (e) {
        if (e.signedOut) setKey('', '');
        throw e;
      });
    }
    // Sign in with a code: Stremio's page (on a phone) handles the account; this waits for it
    var linkTimer = null;
    function startLink(onCode, onDone, onError) {
      stopLink();
      xhr('GET', LINK + 'create?type=Create').then(function (o) {
        var r = o && o.result;
        if (!r || !r.code) throw new Error("Stremio didn't give a sign-in code. Try again in a moment.");
        onCode(r.code, r.link || 'https://link.stremio.com');
        var tries = 0;
        linkTimer = setInterval(function () {
          if (++tries > 100) { stopLink(); onError(new Error('The code expired. Press OK for a new one.')); return; }
          xhr('GET', LINK + 'read?type=Read&code=' + encodeURIComponent(r.code)).then(function (o2) {
            var key = o2 && o2.result && o2.result.authKey;
            if (!key || !linkTimer) return;
            stopLink();
            return call('getUser', { type: 'GetUser', authKey: key }).then(function (u) {
              setKey(key, (u && u.email) || 'your Stremio account');
              onDone();
            }, function (e) { onError(new Error("Signed in, but Stremio didn't answer: " + (e.message || e) + ' Press OK to try again.')); });
          }).catch(function () {});
        }, 3000);
      }).catch(onError);
    }
    function stopLink() { clearInterval(linkTimer); linkTimer = null; }

    // ---------------------------------------------------------------- what the screens ask for
    function boardCatalogs() {
      var out = [];
      visible().forEach(function (a) { a.catalogs.forEach(function (c) { if (!needsInput(c) && SHOWN[c.type]) out.push(c); }); });
      return out;
    }
    function catalog(c, search, skip) {
      var extra = [];
      if (search) extra.push(['search', search]);
      if (skip) extra.push(['skip', String(skip)]);
      return xhr('GET', addonURL(c.addon, 'catalog', c.type, c.id, extra)).then(function (o) {
        return (o.metas || []).map(function (x) { return meta(x, c.type); }).filter(Boolean);
      });
    }
    function search(q) {
      var cats = [];
      visible().forEach(function (a) { a.catalogs.forEach(function (c) { if (SHOWN[c.type] && c.extras.some(function (e) { return e.name === 'search'; }) && searchOnly(c)) cats.push(c); }); });
      return Promise.all(cats.map(function (c) { return catalog(c, q).catch(function () { return []; }); })).then(function (lists) {
        var seen = {}, out = [];
        lists.forEach(function (l) { l.forEach(function (m) { if (!seen[m.id]) { seen[m.id] = 1; out.push(m); } }); });
        return out;
      });
    }
    function metaDetail(m) {
      var list = visible().filter(function (a) { return provides(a, 'meta', m.type, m.id); });
      var i = 0;
      function next() {
        if (i >= list.length) return Promise.resolve(null);
        var a = list[i++];
        return xhr('GET', addonURL(a, 'meta', m.type, m.id)).then(function (o) {
          if (!o || !o.meta) return next();
          return { meta: meta(o.meta, m.type), videos: (o.meta.videos || []).map(video).filter(Boolean) };
        }, next);
      }
      return next();
    }
    // Every add-on with sources for this title: onGroup(addonName, streams | null) as each answers
    function sources(type, videoId, onGroup) {
      var list = visible().filter(function (a) { return provides(a, 'stream', type, videoId); });
      return Promise.all(list.map(function (a) {
        return xhr('GET', addonURL(a, 'stream', type, videoId), null, 30000).then(function (o) {
          var s = (o.streams || []).map(function (x) { return stream(x, a.name); }).filter(Boolean);
          onGroup(a.name, s);
        }, function () { onGroup(a.name, null); });
      })).then(function () { return list.length; });
    }
    function subtitles(type, videoId, filename, size) {
      var extra = [];
      if (filename) extra.push(['filename', filename]);
      if (size) extra.push(['videoSize', String(size)]);
      var list = visible().filter(function (a) { return provides(a, 'subtitles', type, videoId); });
      return Promise.all(list.map(function (a) {
        return xhr('GET', addonURL(a, 'subtitles', type, videoId, extra), null, 12000).then(function (o) { return o.subtitles || []; }, function () { return []; });
      })).then(function (lists) {
        var out = [];
        lists.forEach(function (l) { l.forEach(function (s) { if (s && s.url) out.push({ lang: s.lang || '', url: s.url }); }); });
        return out;
      });
    }

    return {
      get signedIn() { return !!A.key; }, get email() { return A.email; }, get loaded() { return A.loaded; },
      setKey: setKey, refresh: refresh, startLink: startLink, stopLink: stopLink,
      boardCatalogs: boardCatalogs, catalog: catalog, search: search, meta: metaDetail, sources: sources, subtitles: subtitles,
      continueWatching: continueWatching, libraryItems: libraryItems, libItem: libItem, recordProgress: recordProgress, push: push,
      signOut: function () { setKey('', ''); }
    };
  };
})();
