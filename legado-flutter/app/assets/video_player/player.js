/*
 * Legado WebView 播放页逻辑（bridge v1）。
 *
 * 只接收内核回环地址，不接触任何站点凭证；全部控件在 Web 页内，
 * 避免 Flutter 平台视图覆盖层与手势竞争。
 */
(function () {
  'use strict';

  var video = document.getElementById('video');
  var topBar = document.getElementById('topBar');
  var bottomBar = document.getElementById('bottomBar');
  var spinner = document.getElementById('spinner');
  var errorBox = document.getElementById('errorBox');
  var errorText = document.getElementById('errorText');
  var seek = document.getElementById('seek');
  var timeLabel = document.getElementById('time');
  var btnPlay = document.getElementById('btnPlay');
  var btnSpeed = document.getElementById('btnSpeed');
  var btnQuality = document.getElementById('btnQuality');
  var btnBack = document.getElementById('btnBack');
  var btnEpisodes = document.getElementById('btnEpisodes');
  var btnRetry = document.getElementById('btnRetry');
  var btnReloadStream = document.getElementById('btnReloadStream');
  var sheet = document.getElementById('sheet');
  var sheetTitle = document.getElementById('sheetTitle');
  var sheetList = document.getElementById('sheetList');
  var btnCloseSheet = document.getElementById('btnCloseSheet');
  var touchLayer = document.getElementById('touchLayer');
  var titleLabel = document.getElementById('title');

  var BRIDGE = 'videoBridge';
  var SPEEDS = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0];
  var speedIndex = 2;
  var hls = null;
  var entryUrl = '';
  var format = 'hls';
  var startAtSec = 0;
  var streams = [];
  var currentStreamIndex = 0;
  var autoRetry = 0;
  var fatalError = false;
  var seeking = false;
  var controlsVisible = true;
  var hideTimer = null;
  var lastProgressAt = 0;
  var lastTapAt = 0;
  var tapTimer = null;

  function emit(type, extra) {
    if (!window.flutter_inappwebview || !window.flutter_inappwebview.callHandler) return;
    var payload = { v: 1, type: type };
    if (extra) {
      for (var k in extra) {
        if (Object.prototype.hasOwnProperty.call(extra, k)) payload[k] = extra[k];
      }
    }
    try {
      window.flutter_inappwebview.callHandler(BRIDGE, payload);
    } catch (e) {}
  }

  function fmtTime(sec) {
    if (!isFinite(sec) || sec < 0) sec = 0;
    var s = Math.floor(sec);
    var h = Math.floor(s / 3600);
    var m = Math.floor((s % 3600) / 60);
    var r = s % 60;
    var mm = m < 10 ? '0' + m : '' + m;
    var rr = r < 10 ? '0' + r : '' + r;
    return h > 0 ? h + ':' + mm + ':' + rr : mm + ':' + rr;
  }

  function showControls(visible) {
    controlsVisible = visible;
    var cls = visible ? 'bar' : 'bar faded';
    topBar.className = cls + ' top';
    bottomBar.className = cls + ' bottom';
    if (hideTimer) clearTimeout(hideTimer);
    if (visible && !video.paused && !fatalError) {
      hideTimer = setTimeout(function () { showControls(false); }, 4000);
    }
  }

  function emitState() {
    emit('state', {
      playing: !video.paused && !video.ended,
      buffering: video.readyState < 3 && !video.paused && !fatalError,
      ended: video.ended
    });
    spinner.className = (video.readyState < 3 && !video.paused && !fatalError)
      ? 'spinner' : 'spinner hidden';
  }

  function emitProgress(force) {
    var now = Date.now();
    if (!force && now - lastProgressAt < 1000) return;
    lastProgressAt = now;
    var ahead = 0;
    try {
      if (video.buffered.length > 0) {
        for (var i = 0; i < video.buffered.length; i++) {
          if (video.buffered.start(i) <= video.currentTime + 0.5 &&
              video.buffered.end(i) >= video.currentTime) {
            ahead = video.buffered.end(i) - video.currentTime;
            break;
          }
        }
      }
    } catch (e) {}
    emit('progress', {
      positionSec: isFinite(video.currentTime) ? video.currentTime : 0,
      durationSec: isFinite(video.duration) ? video.duration : 0,
      bufferedAheadSec: ahead
    });
    if (!seeking && isFinite(video.duration) && video.duration > 0) {
      seek.value = String(Math.round((video.currentTime / video.duration) * 1000));
    }
    timeLabel.textContent = fmtTime(video.currentTime) + ' / ' + fmtTime(video.duration);
  }

  function showError(code, stage, message, retryable) {
    fatalError = true;
    errorText.textContent = message || ('播放失败（' + (code || 'MEDIA_NET') + '）');
    errorBox.className = 'errorBox';
    spinner.className = 'spinner hidden';
    showControls(true);
    emit('error', {
      code: code || 'MEDIA_NET',
      stage: stage || 'decode',
      message: message || '',
      retryable: retryable !== false
    });
  }

  function clearError() {
    fatalError = false;
    autoRetry = 0;
    errorBox.className = 'errorBox hidden';
  }

  function destroyHls() {
    if (hls) {
      try { hls.destroy(); } catch (e) {}
      hls = null;
    }
  }

  function tryPlay() {
    var p = video.play();
    if (p && typeof p.catch === 'function') {
      p.catch(function () { emitState(); });
    }
  }

  function attachHls(url, atSec) {
    destroyHls();
    if (typeof Hls === 'undefined' || !Hls.isSupported()) {
      attachNative(url, atSec);
      return;
    }
    hls = new Hls({
      autoStartLoad: false,
      lowLatencyMode: false,
      fragLoadingMaxRetry: 3,
      manifestLoadingMaxRetry: 2,
      levelLoadingMaxRetry: 2,
      enableWorker: true
    });

    hls.on(Hls.Events.MANIFEST_PARSED, function (evt, data) {
      clearError();
      buildLevelSheet(data.levels);
      hls.startLoad(atSec || 0);
      if (atSec > 0) {
        video.addEventListener('loadedmetadata', function once() {
          video.removeEventListener('loadedmetadata', once);
          try { video.currentTime = atSec; } catch (e) {}
        });
      }
      video.playbackRate = SPEEDS[speedIndex];
      tryPlay();
    });

    hls.on(Hls.Events.LEVEL_SWITCHED, function (evt, data) {
      var level = hls.levels[data.level];
      if (level) {
        emit('quality', {
          label: level.name || (level.height ? (level.height + 'P') : ('L' + data.level)),
          level: data.level
        });
      }
      refreshSheetSelection();
    });

    hls.on(Hls.Events.ERROR, function (evt, data) {
      if (!data || !data.fatal) return;
      var code = mediaErrorCode(data);
      var stage = data.type === 'manifestError' ? 'playlist'
        : (data.type === 'keyError' ? 'key' : 'segment');
      var terminal = code === 'STREAM_EXPIRED' || code === 'MEDIA_URL_FORBIDDEN' ||
        code === 'MEDIA_PLAYLIST_HTML' || code === 'MEDIA_PLAYLIST_INVALID' ||
        code === 'MEDIA_UNSUPPORTED_CRYPT' || code === 'MEDIA_UNSUPPORTED_BYTERANGE' ||
        code === 'MEDIA_UNSUPPORTED_FORMAT';
      if (!terminal && autoRetry < 2) {
        autoRetry++;
        if (data.type === 'manifestError') hls.loadSource(entryUrl);
        else hls.startLoad();
        return;
      }
      showError(
        code,
        stage,
        '播放中断：' + (data.details || data.type || code) +
          (terminal ? '（请重新取流或换线路）' : ''),
        !terminal
      );
    });

    hls.loadSource(url);
    hls.attachMedia(video);
  }

  function attachNative(url, atSec) {
    video.addEventListener('loadedmetadata', function once() {
      video.removeEventListener('loadedmetadata', once);
      if (atSec > 0) {
        try { video.currentTime = atSec; } catch (e) {}
      }
      video.playbackRate = SPEEDS[speedIndex];
      tryPlay();
    });
    video.src = url;
  }

  function mediaErrorCode(data) {
    try {
      var nd = data.networkDetails;
      if (nd && typeof nd.getResponseHeader === 'function') {
        var header = nd.getResponseHeader('X-Legado-Media-Error');
        if (header) return header;
      }
    } catch (e) {}
    if (data.response && data.response.code >= 400) {
      return data.response.code === 403 || data.response.code === 410
        ? 'STREAM_EXPIRED' : ('MEDIA_HTTP_' + data.response.code);
    }
    if (data.type === 'mediaError') return 'MEDIA_CODEC';
    return 'MEDIA_NET';
  }

  var levelItems = [];
  function buildLevelSheet(levels) {
    levelItems = [];
    if (levels && levels.length > 1) {
      for (var i = 0; i < levels.length; i++) {
        var lv = levels[i];
        levelItems.push({
          kind: 'level',
          index: i,
          label: lv.name || (lv.height ? (lv.height + 'P') : ('码率 ' + Math.round(lv.bitrate / 1000) + 'k'))
        });
      }
    }
    if (streams && streams.length > 1) {
      for (var j = 0; j < streams.length; j++) {
        var st = streams[j];
        levelItems.push({
          kind: 'stream',
          index: st.index !== undefined ? st.index : j,
          label: st.label || ('线路 ' + (j + 1))
        });
      }
    }
    if (levelItems.length === 0) {
      btnQuality.className = 'textBtn hidden';
    } else {
      btnQuality.className = 'textBtn';
    }
  }

  function refreshSheetSelection() {
    if (sheet.className.indexOf('hidden') >= 0) return;
    var children = sheetList.children;
    for (var i = 0; i < children.length; i++) {
      var item = levelItems[Number(children[i].getAttribute('data-i'))];
      var active = (item && item.kind === 'level' && hls && hls.currentLevel === item.index) ||
        (item && item.kind === 'stream' && item.index === currentStreamIndex);
      children[i].className = active ? 'sheetItem active' : 'sheetItem';
    }
  }

  function openQualitySheet() {
    if (levelItems.length === 0) return;
    sheetTitle.textContent = '清晰度 / 线路';
    sheetList.innerHTML = '';
    for (var i = 0; i < levelItems.length; i++) {
      (function (idx) {
        var item = levelItems[idx];
        var row = document.createElement('div');
        row.setAttribute('data-i', String(idx));
        row.textContent = (item.kind === 'stream' ? '线路 · ' : '') + item.label;
        row.onclick = function () {
          sheet.className = 'sheet hidden';
          if (item.kind === 'level' && hls) {
            hls.currentLevel = item.index;
            emit('quality', {
              label: item.label,
              level: item.index
            });
          } else if (item.kind === 'stream') {
            emit('selectStream', { index: item.index });
          }
        };
        sheetList.appendChild(row);
      })(i);
    }
    refreshSheetSelection();
    sheet.className = 'sheet';
    showControls(true);
  }

  function command(cmd) {
    if (!cmd || typeof cmd !== 'object') return;
    var type = cmd.type;
    if (type === 'load' || type === 'reload') {
      clearError();
      entryUrl = cmd.entryUrl || '';
      format = cmd.format || 'hls';
      startAtSec = Number(cmd.startAtSec) || 0;
      streams = cmd.streams || [];
      currentStreamIndex = Number(cmd.selectedIndex) || 0;
      if (cmd.title) titleLabel.textContent = cmd.title;
      if (cmd.rate !== undefined) {
        var ri = SPEEDS.indexOf(Number(cmd.rate));
        speedIndex = ri >= 0 ? ri : 2;
      }
      video.pause();
      video.removeAttribute('src');
      video.load();
      autoRetry = 0;
      seek.value = '0';
      emitProgress(true);
      if (!entryUrl) return;
      if (format === 'hls') attachHls(entryUrl, startAtSec);
      else attachNative(entryUrl, startAtSec);
      return;
    }
    if (type === 'play') { clearError(); tryPlay(); return; }
    if (type === 'pause') { video.pause(); return; }
    if (type === 'seek') {
      var target = Number(cmd.positionSec) || 0;
      if (isFinite(video.duration) && video.duration > 0) {
        if (hls && target > video.currentTime + 30) hls.startLoad(target);
        try { video.currentTime = Math.min(target, video.duration); } catch (e) {}
      }
      emitProgress(true);
      return;
    }
    if (type === 'setRate') {
      var r = SPEEDS.indexOf(Number(cmd.rate));
      if (r >= 0) speedIndex = r;
      video.playbackRate = SPEEDS[speedIndex];
      btnSpeed.textContent = SPEEDS[speedIndex].toFixed(2).replace(/0$/, '') + 'x';
      return;
    }
    if (type === 'setVolume') {
      video.volume = cmd.volume === undefined ? 1 : Math.max(0, Math.min(1, Number(cmd.volume)));
      video.muted = cmd.muted === true;
      return;
    }
    if (type === 'selectStream') {
      currentStreamIndex = Number(cmd.index) || 0;
      return;
    }
    if (type === 'destroy') {
      destroyHls();
      video.pause();
      video.removeAttribute('src');
      video.load();
    }
  }

  btnPlay.onclick = function () {
    if (video.paused) { clearError(); tryPlay(); } else video.pause();
    showControls(true);
  };
  btnSpeed.onclick = function () {
    speedIndex = (speedIndex + 1) % SPEEDS.length;
    video.playbackRate = SPEEDS[speedIndex];
    btnSpeed.textContent = SPEEDS[speedIndex].toFixed(2).replace(/0$/, '') + 'x';
    showControls(true);
  };
  btnQuality.onclick = openQualitySheet;
  btnBack.onclick = function () { emit('back'); };
  btnEpisodes.onclick = function () { emit('episodes'); };
  btnRetry.onclick = function () { emit('retry'); };
  btnReloadStream.onclick = function () { emit('reloadStream'); };
  btnCloseSheet.onclick = function () { sheet.className = 'sheet hidden'; showControls(true); };

  seek.addEventListener('input', function () {
    seeking = true;
    if (isFinite(video.duration) && video.duration > 0) {
      timeLabel.textContent = fmtTime((Number(seek.value) / 1000) * video.duration) +
        ' / ' + fmtTime(video.duration);
    }
  });
  seek.addEventListener('change', function () {
    seeking = false;
    var target = (Number(seek.value) / 1000) * (isFinite(video.duration) ? video.duration : 0);
    command({ type: 'seek', positionSec: target });
    showControls(true);
  });

  video.addEventListener('play', emitState);
  video.addEventListener('playing', emitState);
  video.addEventListener('pause', emitState);
  video.addEventListener('waiting', emitState);
  video.addEventListener('timeupdate', function () { emitProgress(false); });
  video.addEventListener('progress', function () { emitProgress(false); });
  video.addEventListener('durationchange', function () { emitProgress(true); });
  video.addEventListener('ended', function () {
    emitState();
    emitProgress(true);
    emit('ended');
  });
  video.addEventListener('error', function () {
    if (hls) return; // hls.js 会自己上报致命错误
    var code = video.error && video.error.code === 4 ? 'MEDIA_CODEC' : 'MEDIA_NET';
    showError(code, 'decode', '视频解码或加载失败', code !== 'MEDIA_CODEC');
  });

  touchLayer.addEventListener('click', function () {
    var now = Date.now();
    if (now - lastTapAt < 300) {
      if (tapTimer) clearTimeout(tapTimer);
      lastTapAt = 0;
      command({ type: 'seek', positionSec: video.currentTime - 10 });
      return;
    }
    lastTapAt = now;
    tapTimer = setTimeout(function () { showControls(!controlsVisible); }, 300);
  });
  document.addEventListener('contextmenu', function (e) { e.preventDefault(); });
  document.addEventListener('gesturestart', function (e) { e.preventDefault(); });

  window.VideoBridge = { command: command, emit: emit };
  btnSpeed.textContent = SPEEDS[speedIndex].toFixed(2).replace(/0$/, '') + 'x';
  showControls(true);
  emit('ready');
})();
