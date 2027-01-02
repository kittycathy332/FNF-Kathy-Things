// StagePlugin: GIF 动图（软编码，无需修改引擎源码）
// 编辑器与 PlayState 共用本脚本：
//   - 编辑器里添加本对象后，会自动弹出 Windows 文件选择窗口选择 .gif
//   - 选中后自动复制到 当前模组/images/gifs/<文件名>.gif
//   - stage JSON 的 props.gif 只保存相对模组根目录的路径，例如 "images/gifs/abc.gif"
//   - 渲染时用 sys.io.File 直接读取、GifDecoder 解码、GifPlayer 逐帧更新
// 重新选择 GIF：按住 Shift 点击舞台里的 GIF；或把插件面板里的“GIF 路径”输入框清空。

import lime.ui.FileDialog;
import sys.io.File as F;
import sys.FileSystem as FS;
import flixel.FlxG as G;
import flixel.graphics.FlxGraphic;
import com.yagp.GifDecoder;
import com.yagp.GifPlayer;
import backend.Mods;
import backend.Paths as P;

var _gif = null;
var _player = null;
var _loadedRel = '';
var _dialog = null;
var _dialogOpen = false;
var _pendingAutoPick = false;
var _isEditor = false;

function logMsg(msg) {
	trace('[gifPlugin] ' + Std.string(msg));
}

function currentModDir() {
	var mod = Mods.currentModDirectory;
	return (mod != null && mod.length > 0) ? Std.string(mod) : '';
}

function invalidChars() {
	return ['<', '>', ':', '"', '/', '\\', '|', '?', '*'];
}

function isSpaceCh(ch) {
	return ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r';
}

// 不依赖 StringTools 的 inline 静态方法（HScript 反射取不到 inline 函数）
function trimStr(s) {
	var i = 0;
	var j = s.length;
	while (i < j && isSpaceCh(s.charAt(i))) i++;
	while (j > i && isSpaceCh(s.charAt(j - 1))) j--;
	return s.substr(i, j - i);
}

function startsWithStr(s, p) {
	return p.length <= s.length && s.substr(0, p.length) == p;
}

function endsWithStr(s, p) {
	return p.length <= s.length && s.substr(s.length - p.length, p.length) == p;
}

function replaceAll(s, sub, by) {
	if (sub.length == 0) return s;
	var out = '';
	var idx = s.indexOf(sub);
	while (idx >= 0) {
		out += s.substr(0, idx) + by;
		s = s.substr(idx + sub.length);
		idx = s.indexOf(sub);
	}
	return out + s;
}

function sanitizeName(name) {
	var out = trimStr(Std.string(name));
	for (ch in invalidChars()) out = replaceAll(out, ch, '_');
	if (out.length == 0) out = 'imported.gif';
	if (!endsWithStr(out.toLowerCase(), '.gif')) out = out + '.gif';
	return out;
}

// 统一成正斜杠、去掉开头的 / 与 ./；若误填了带盘符的绝对路径，尝试折算成相对 mods/ 的路径
function normalizeRel(raw) {
	if (raw == null) return '';
	var s = trimStr(Std.string(raw));
	if (s.length == 0) return '';
	s = replaceAll(s, '\\', '/');
	if (s.length > 1 && s.charAt(1) == ':') {
		var idx = s.indexOf('/mods/');
		if (idx >= 0) s = s.substr(idx + 6);
	}
	while (s.length > 0 && s.charAt(0) == '/') s = s.substr(1);
	while (startsWithStr(s, './')) s = s.substr(2);
	return s;
}

// 相对路径解析顺序：当前模组 → mods 根目录 → assets/shared → assets
function resolveRel(rel) {
	var mod = currentModDir();
	if (mod.length > 0) {
		var p = P.mods(mod + '/' + rel);
		if (FS.exists(p) && !FS.isDirectory(p)) return p;
	}
	var p2 = P.mods(rel);
	if (FS.exists(p2) && !FS.isDirectory(p2)) return p2;
	var p3 = 'assets/shared/' + rel;
	if (FS.exists(p3) && !FS.isDirectory(p3)) return p3;
	var p4 = 'assets/' + rel;
	if (FS.exists(p4) && !FS.isDirectory(p4)) return p4;
	return null;
}

function disposeGif() {
	if (_player != null) {
		try { _player.dispose(true); } catch (e:Dynamic) {}
		_player = null;
	}
	_gif = null;
	_loadedRel = '';
}

function setPlaceholder() {
	// 编辑器里给一个可见占位块（点击它可重新选 GIF）；游玩时保持透明不可见
	if (_isEditor) {
		sprite.makeGraphic(160, 100, 0xFF2E86DE);
		sprite.updateHitbox();
	} else {
		sprite.makeGraphic(1, 1, 0x00000000);
		sprite.updateHitbox();
	}
}

function refreshGif() {
	var rel = normalizeRel(props.gif);
	if (rel.length == 0) {
		disposeGif();
		setPlaceholder();
		return false;
	}
	var full = resolveRel(rel);
	if (full == null) {
		disposeGif();
		setPlaceholder();
		logMsg('找不到 GIF 文件: ' + rel + '（当前模组: ' + currentModDir() + '）');
		return false;
	}
	try {
		var bytes = F.getBytes(full);
		var gif = GifDecoder.parseBytes(bytes);
		var player = new GifPlayer(gif);
		if (player == null || player.data == null) {
			logMsg('GIF 解码失败: ' + rel);
			disposeGif();
			setPlaceholder();
			return false;
		}
		disposeGif();
		_gif = gif;
		_player = player;
		_loadedRel = rel;
		sprite.loadGraphic(FlxGraphic.fromBitmapData(player.data, false, null, false));
		sprite.updateHitbox();
		return true;
	} catch (e:Dynamic) {
		disposeGif();
		setPlaceholder();
		logMsg('无法加载 GIF: ' + rel + ' -> ' + Std.string(e));
		return false;
	}
}

function refreshEditorUI() {
	if (!_isEditor) return;
	try {
		if (game != null) game.updateSelectedUI();
	} catch (e:Dynamic) {}
}

function openPicker() {
	if (_dialogOpen) return;
	_dialogOpen = true;
	try {
		var dlg = new FileDialog();
		_dialog = dlg;
		dlg.onCancel.add(function() {
			_dialog = null;
			_dialogOpen = false;
		});
		dlg.onSelect.add(function(path) {
			_dialog = null;
			_dialogOpen = false;
			onPicked(path);
		});
		var startDir = null;
		var mod = currentModDir();
		if (mod.length > 0) {
			var md = P.mods(mod + '/');
			if (FS.exists(md)) startDir = md;
		}
		var ok = dlg.browse(null, '*.gif', startDir, '选择要导入的 GIF');
		if (!ok) {
			_dialog = null;
			_dialogOpen = false;
		}
	} catch (e:Dynamic) {
		_dialog = null;
		_dialogOpen = false;
		logMsg('打开文件选择窗口失败: ' + Std.string(e));
	}
}

function onPicked(rawPath) {
	if (rawPath == null) return;
	var src = replaceAll(Std.string(rawPath), '\\', '/');
	if (src.length == 0) return;
	var slash = src.lastIndexOf('/');
	var fileName = slash >= 0 ? src.substr(slash + 1) : src;
	if (!endsWithStr(fileName.toLowerCase(), '.gif')) {
		logMsg('已忽略非 GIF 文件: ' + fileName);
		return;
	}
	var safeName = sanitizeName(fileName);
	var relDir = 'images/gifs/';
	var mod = currentModDir();
	var destDir = (mod.length > 0) ? P.mods(mod + '/' + relDir) : P.mods(relDir);
	try {
		if (!FS.exists(destDir)) FS.createDirectory(destDir);
		var dest = destDir + safeName;
		var same = replaceAll(dest, '\\', '/').toLowerCase() == src.toLowerCase();
		if (!same) {
			var bytes = F.getBytes(src);
			F.saveBytes(dest, bytes);
		}
		var rel = relDir + safeName;
		props.gif = rel;
		refreshGif();
		refreshEditorUI();
		logMsg('已导入 GIF: ' + rel + '（模组: ' + (mod.length > 0 ? mod : '(mods 根目录)') + '）');
	} catch (e:Dynamic) {
		logMsg('复制 GIF 失败: ' + Std.string(e));
	}
}

function onCreate(context) {
	_isEditor = (context != null && context.isEditor == true);
	_dialog = null;
	_dialogOpen = false;
	_pendingAutoPick = false;
	if (normalizeRel(props.gif).length == 0) {
		disposeGif();
		setPlaceholder();
		if (_isEditor) _pendingAutoPick = true;
	} else {
		refreshGif();
	}
}

function onPropsChanged(key, context) {
	if (context != null) _isEditor = (context.isEditor == true);
	if (key == 'gif') {
		var rel = normalizeRel(props.gif);
		if (rel.length == 0) {
			var hadGif = _loadedRel.length > 0;
			disposeGif();
			setPlaceholder();
			if (_isEditor && hadGif) _pendingAutoPick = true;
		} else {
			refreshGif();
		}
	}
}

function onUpdate(elapsed, context) {
	_isEditor = (context != null && context.isEditor == true);

	if (_pendingAutoPick) {
		_pendingAutoPick = false;
		if (_isEditor && !_dialogOpen) openPicker();
	}

	// 编辑器内：点击空占位块 或 Shift+点击已加载的 GIF 可重新选择文件
	if (_isEditor && !_dialogOpen && G.state != null && G.state.subState == null && G.mouse != null) {
		if (G.mouse.justPressed && G.mouse.overlaps(sprite, G.camera)) {
			if (_loadedRel.length == 0 || G.keys.pressed.SHIFT) openPicker();
		}
	}

	if (_player != null && !_dialogOpen) {
		var playing = true;
		if (props.playing == false) playing = false;
		else if (props.playing != null && Std.string(props.playing).toLowerCase() == 'false') playing = false;
		if (playing) {
			var sp = 1.0;
			if (props.speed != null) {
				var parsed = Std.parseFloat(Std.string(props.speed));
				if (parsed == parsed && parsed > 0) sp = parsed;
			}
			var dt = elapsed;
			if (dt < 0) dt = 0;
			if (dt > 0.25) dt = 0.25;
			_player.update(dt * sp);
		}
	}
}

function onDestroy() {
	_dialog = null;
	_dialogOpen = false;
	disposeGif();
}
