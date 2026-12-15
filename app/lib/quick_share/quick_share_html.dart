import 'dart:convert';

/// Escapes HTML special characters (`&`, `<`, `>`, `"`, `'`) for safe rendering.
String escapeHtmlEntities(String raw) {
  return raw
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');
}

/// Escapes JSON text so it cannot break out of an inline `<script>` tag
/// (neutralizes `</script>`, `<!--`, and JS line separators).
String escapeJsonForInlineScript(String jsonText) {
  return jsonText
      .replaceAll('</', r'<\/')
      .replaceAll('<!--', r'<\!--')
      .replaceAll('\u2028', r'\u2028')
      .replaceAll('\u2029', r'\u2029');
}

/// Builds a self-contained, zero-CDN mobile-friendly HTML5 page for LinkSend LAN Quick Share.
String buildQuickShareHtml({
  required String mode,
  required String token,
  required List<Map<String, dynamic>> files,
}) {
  final safeMode = mode == 'upload' ? 'upload' : 'download';
  final isDownload = safeMode == 'download';
  final safeFiles = files
      .map(
        (f) => <String, dynamic>{
          'index': f['index'],
          'name': (f['name'] ?? '').toString(),
          'size': f['size'] ?? 0,
        },
      )
      .toList();

  final modeJson = escapeJsonForInlineScript(jsonEncode(safeMode));
  final tokenJson = escapeJsonForInlineScript(jsonEncode(token));
  final filesJson = escapeJsonForInlineScript(jsonEncode(safeFiles));

  return '''<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
<title>LinkSend 临时快传</title>
<style>
  :root{--bg:#f5f7fb;--card:#fff;--pri:#2563eb;--txt:#111827;--sub:#6b7280;--bd:#e5e7eb}
  *{box-sizing:border-box;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif}
  body{margin:0;padding:16px;background:var(--bg);color:var(--txt)}
  .wrap{max-width:520px;margin:0 auto}
  .hdr{text-align:center;margin:12px 0 20px}
  .hdr h1{font-size:20px;margin:0 0 6px}
  .hdr p{font-size:13px;color:var(--sub);margin:0}
  .card{background:var(--card);border-radius:14px;padding:16px;box-shadow:0 2px 10px rgba(0,0,0,.05)}
  .item{display:flex;align-items:center;justify-content:space-between;padding:12px 0;border-bottom:1px solid var(--bd);gap:12px}
  .item:last-child{border-bottom:none}
  .meta{min-width:0;flex:1}
  .name{font-size:14px;font-weight:600;word-break:break-all}
  .size{font-size:12px;color:var(--sub);margin-top:3px}
  .btn{background:var(--pri);color:#fff;border:none;border-radius:8px;padding:8px 14px;font-size:13px;text-decoration:none;cursor:pointer;white-space:nowrap}
  .btn:disabled{opacity:.5}
  .drop{display:block;border:2px dashed #93c5fd;border-radius:12px;padding:28px 16px;text-align:center;background:#eff6ff;cursor:pointer}
  .bar-bg{height:8px;background:var(--bd);border-radius:4px;overflow:hidden;margin-top:14px;display:none}
  .bar{height:100%;width:0;background:var(--pri);transition:width .15s}
  #msg{font-size:13px;color:var(--sub);margin-top:10px;text-align:center}
  .done-list{margin-top:12px;padding-left:18px;font-size:13px;color:var(--txt)}
</style>
</head>
<body>
<div class="wrap">
  <div class="hdr">
    <h1>LinkSend 局域网快传</h1>
    <p>${isDownload ? '点击下方按钮保存原图或文件，无需安装 App' : '选择相册原图或文件，直接传回电脑/手机'}</p>
  </div>
  <div class="card" id="app"></div>
</div>
<script>
const MODE = $modeJson;
const TOKEN = $tokenJson;
const FILES = $filesJson;
const escHtml = s => String(s)
  .replace(/&/g, '&amp;')
  .replace(/</g, '&lt;')
  .replace(/>/g, '&gt;')
  .replace(/"/g, '&quot;')
  .replace(/'/g, '&#39;');
const fmt = b => b < 1024 ? b + ' B' : b < 1048576 ? (b/1024).toFixed(1)+' KB' : (b/1048576).toFixed(2)+' MB';
const app = document.getElementById('app');

if (MODE === 'download') {
  if (!FILES.length) {
    app.innerHTML = '<p style="text-align:center;color:#6b7280">暂无可下载文件</p>';
  } else {
    app.innerHTML = FILES.map(f =>
      '<div class="item"><div class="meta"><div class="name">' +
      escHtml(f.name) + '</div><div class="size">' + fmt(f.size) +
      '</div></div><a class="btn" href="/s/' + encodeURIComponent(TOKEN) + '/dl/' + Number(f.index) + '">下载</a></div>'
    ).join('');
  }
} else {
  app.innerHTML =
    '<label class="drop" for="fi"><strong>点击选择文件 / 相册原图</strong><br><span style="font-size:12px;color:#6b7280">支持多选，不压缩画质</span></label>' +
    '<input id="fi" type="file" multiple style="display:none">' +
    '<div class="bar-bg" id="bb"><div class="bar" id="b"></div></div><div id="msg"></div><ul class="done-list" id="dl"></ul>';
  const fi = document.getElementById('fi'), bb = document.getElementById('bb'), b = document.getElementById('b'), msg = document.getElementById('msg'), dl = document.getElementById('dl');
  fi.onchange = () => {
    if (!fi.files.length) return;
    const fd = new FormData();
    for (const f of fi.files) fd.append('file', f, f.name);
    bb.style.display = 'block'; b.style.width = '0%'; msg.textContent = '正在上传...';
    const xhr = new XMLHttpRequest();
    xhr.open('POST', '/s/' + encodeURIComponent(TOKEN) + '/upload');
    xhr.upload.onprogress = e => {
      if (e.lengthComputable) {
        const pct = Math.round(e.loaded * 100 / e.total);
        b.style.width = pct + '%';
        msg.textContent = '上传中 ' + pct + '%';
      }
    };
    xhr.onload = () => {
      if (xhr.status === 200) {
        b.style.width = '100%';
        msg.textContent = '上传成功！已送达 LinkSend';
        try {
          const res = JSON.parse(xhr.responseText);
          if (res && Array.isArray(res.files)) {
            res.files.forEach(name => {
              const li = document.createElement('li');
              li.textContent = name;
              dl.appendChild(li);
            });
          }
        } catch (_) {}
        fi.value = '';
      } else {
        msg.textContent = '上传失败 (' + xhr.status + ')';
      }
    };
    xhr.onerror = () => msg.textContent = '网络中断，请确认在同一局域网';
    xhr.send(fd);
  };
}
</script>
</body>
</html>''';
}
