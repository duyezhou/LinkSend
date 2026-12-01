/// Embedded HTTPS + WebSocket browser remote desktop client (SubnetDesk Web Remote Access).
String buildRemoteWebPortalHtml({
  required String deviceAlias,
  required bool controlAllowed,
}) {
  final safeTitle = deviceAlias.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
  final modeBadge = controlAllowed ? '完全控制模式' : '仅观看模式';
  return '''<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width,initial-scale=1.0">
<title>$safeTitle · 浏览器远程接入</title>
<style>
  :root { color-scheme: dark; }
  * { box-sizing: border-box; margin: 0; padding: 0; }
  body { background: #0f172a; color: #e2e8f0; font-family: system-ui, -apple-system, sans-serif; height: 100vh; display: flex; flex-direction: column; overflow: hidden; }
  header { background: #1e293b; border-bottom: 1px solid #334155; padding: 8px 14px; display: flex; align-items: center; gap: 10px; flex-wrap: wrap; z-index: 10; }
  .brand { font-weight: 700; font-size: 15px; color: #38bdf8; }
  .badge { font-size: 12px; padding: 2px 8px; border-radius: 99px; background: #334155; color: #cbd5e1; }
  .spacer { flex: 1; }
  button, select, input { background: #334155; color: #f8fafc; border: 1px solid #475569; border-radius: 6px; padding: 5px 10px; font-size: 13px; cursor: pointer; }
  button:hover { background: #475569; }
  #loginOverlay { position: fixed; inset: 0; background: rgba(15,23,42,0.94); display: flex; align-items: center; justify-content: center; z-index: 50; }
  .card { background: #1e293b; border: 1px solid #334155; border-radius: 14px; padding: 24px; width: 340px; display: flex; flex-direction: column; gap: 14px; box-shadow: 0 20px 50px rgba(0,0,0,0.5); }
  .card h2 { font-size: 18px; }
  .card input { width: 100%; padding: 9px 12px; cursor: text; }
  .primary { background: #0284c7; border-color: #0284c7; font-weight: 600; padding: 9px; }
  .primary:hover { background: #0369a1; }
  .err { color: #f87171; font-size: 13px; min-height: 18px; }
  #stage { flex: 1; display: flex; align-items: center; justify-content: center; overflow: hidden; background: #020617; position: relative; }
  canvas { max-width: 100%; max-height: 100%; object-fit: contain; outline: none; cursor: ${controlAllowed ? 'crosshair' : 'default'}; }
</style>
</head>
<body>
<header>
  <span class="brand">$safeTitle</span>
  <span class="badge">$modeBadge</span>
  <span id="statusText" class="badge">未连接</span>
  <div class="spacer"></div>
  <select id="displaySel" title="切换显示器"></select>
  <select id="qualitySel" title="画质">
    <option value="high">高清</option>
    <option value="balanced" selected>均衡</option>
    <option value="smooth">流畅</option>
  </select>
  ${controlAllowed ? '<button id="btnBack">返回</button><button id="btnHome">主页</button><button id="btnLock">锁屏</button>' : ''}
  <button id="btnFs">全屏</button>
</header>
<div id="stage">
  <canvas id="screen" tabindex="0"></canvas>
</div>
<div id="loginOverlay">
  <form class="card" id="loginForm">
    <h2>连接至 $safeTitle</h2>
    <p style="font-size:13px;color:#94a3b8;">请输入被控端在「设置 → 远程控制」中配置的访问密码。</p>
    <input type="password" id="pwd" placeholder="访问密码" autocomplete="current-password" required />
    <div class="err" id="errBox"></div>
    <button type="submit" class="primary">安全连接 (TLS)</button>
  </form>
</div>
<script>
const controlAllowed = ${controlAllowed ? 'true' : 'false'};
const canvas = document.getElementById('screen');
const ctx = canvas.getContext('2d');
const statusText = document.getElementById('statusText');
const displaySel = document.getElementById('displaySel');
const qualitySel = document.getElementById('qualitySel');
let ws = null;
let dragging = false;

document.getElementById('loginForm').addEventListener('submit', async (e) => {
  e.preventDefault();
  const pwd = document.getElementById('pwd').value;
  const errBox = document.getElementById('errBox');
  errBox.textContent = '';
  try {
    const res = await fetch('/api/unidesk/v1/web-auth', {
      method: 'POST',
      headers: {'Content-Type': 'application/json'},
      body: JSON.stringify({password: pwd})
    });
    const data = await res.json();
    if (!res.ok || !data.token) {
      errBox.textContent = data.error || '认证失败';
      return;
    }
    document.getElementById('loginOverlay').style.display = 'none';
    connectWs(data.token);
  } catch (err) {
    errBox.textContent = '网络请求失败: ' + err;
  }
});

function connectWs(webToken) {
  const proto = location.protocol === 'https:' ? 'wss:' : 'ws:';
  ws = new WebSocket(proto + '//' + location.host + '/api/unidesk/v1/ws?webToken=' + encodeURIComponent(webToken));
  ws.binaryType = 'arraybuffer';
  ws.onopen = () => {
    statusText.textContent = '已连接';
    ws.send(JSON.stringify({type: 'start_desktop', quality: qualitySel.value, displayIndex: 0}));
    canvas.focus();
  };
  ws.onclose = () => { statusText.textContent = '连接已断开'; };
  ws.onmessage = async (ev) => {
    if (typeof ev.data === 'string') {
      const msg = JSON.parse(ev.data);
      if (msg.type === 'displays' && Array.isArray(msg.displays)) {
        displaySel.innerHTML = '';
        msg.displays.forEach(d => {
          const opt = document.createElement('option');
          opt.value = d.index;
          opt.textContent = d.name + ' (' + d.width + 'x' + d.height + ')';
          displaySel.appendChild(opt);
        });
      }
      return;
    }
    const blob = new Blob([ev.data], {type: 'image/jpeg'});
    const bmp = await createImageBitmap(blob);
    if (canvas.width !== bmp.width || canvas.height !== bmp.height) {
      canvas.width = bmp.width;
      canvas.height = bmp.height;
    }
    ctx.drawImage(bmp, 0, 0);
    bmp.close();
  };
}

function normCoords(e) {
  const r = canvas.getBoundingClientRect();
  return {
    x: Math.max(0, Math.min(1, (e.clientX - r.left) / Math.max(1, r.width))),
    y: Math.max(0, Math.min(1, (e.clientY - r.top) / Math.max(1, r.height)))
  };
}

if (controlAllowed) {
  canvas.addEventListener('contextmenu', e => e.preventDefault());
  canvas.addEventListener('mousedown', e => {
    canvas.focus();
    dragging = true;
    const p = normCoords(e);
    const btn = e.button === 2 ? 'right' : (e.button === 1 ? 'middle' : 'left');
    ws && ws.send(JSON.stringify({type: 'mouse', action: 'down', x: p.x, y: p.y, button: btn}));
  });
  canvas.addEventListener('mousemove', e => {
    if (!ws) return;
    const p = normCoords(e);
    ws.send(JSON.stringify({type: 'mouse', action: dragging ? 'drag' : 'move', x: p.x, y: p.y, button: 'left'}));
  });
  window.addEventListener('mouseup', e => {
    if (!dragging || !ws) return;
    dragging = false;
    const p = normCoords(e);
    const btn = e.button === 2 ? 'right' : (e.button === 1 ? 'middle' : 'left');
    ws.send(JSON.stringify({type: 'mouse', action: 'up', x: p.x, y: p.y, button: btn}));
  });
  canvas.addEventListener('wheel', e => {
    e.preventDefault();
    if (!ws) return;
    const p = normCoords(e);
    ws.send(JSON.stringify({type: 'mouse', action: 'scroll', x: p.x, y: p.y, deltaX: e.deltaX, deltaY: -e.deltaY}));
  }, {passive: false});
  canvas.addEventListener('keydown', e => {
    e.preventDefault();
    if (!ws) return;
    ws.send(JSON.stringify({type: 'key', key: e.key, down: true}));
  });
  canvas.addEventListener('keyup', e => {
    e.preventDefault();
    if (!ws) return;
    ws.send(JSON.stringify({type: 'key', key: e.key, down: false}));
  });
  document.getElementById('btnBack')?.addEventListener('click', () => ws?.send(JSON.stringify({type: 'sys_action', action: 'back'})));
  document.getElementById('btnHome')?.addEventListener('click', () => ws?.send(JSON.stringify({type: 'sys_action', action: 'home'})));
  document.getElementById('btnLock')?.addEventListener('click', () => ws?.send(JSON.stringify({type: 'sys_action', action: 'lockScreen'})));
}

displaySel.addEventListener('change', () => {
  ws?.send(JSON.stringify({type: 'config_desktop', displayIndex: parseInt(displaySel.value, 10), quality: qualitySel.value}));
});
qualitySel.addEventListener('change', () => {
  ws?.send(JSON.stringify({type: 'config_desktop', displayIndex: parseInt(displaySel.value || '0', 10), quality: qualitySel.value}));
});
document.getElementById('btnFs').addEventListener('click', () => {
  if (!document.fullscreenElement) document.documentElement.requestFullscreen();
  else document.exitFullscreen();
});
</script>
</body>
</html>''';
}
