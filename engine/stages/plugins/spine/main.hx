// StagePlugin: Spine 角色（纯插件，零引擎源码改动）
// 复用引擎后端 SpineAssetTools.parseWithConvert：
//   - 支持 3.8 / 4.1 / 4.2 / 4.3 实时内存转换与 break-fix 解析
//   - 复用 SpineViewerTextureLoader 的 PMA 反预乘修复
// 渲染：SkeletonSprite 是 FlxObject（mesh 渲染），无法塞进 sprite.pixels，
//       因此创建后 add 到 FlxG.state，每帧由 onUpdate 同步锚点变换。
// 资源路径：相对当前模组根目录，例如 "images/spines/SpeakiMaid.atlas"、".skel"。

import flixel.FlxG as G;
import backend.Mods;
import backend.Paths as P;
import sys.io.File as F;
import sys.FileSystem as FS;
import spine.atlas.TextureAtlas;
import spine.attachments.AtlasAttachmentLoader;
import spine.animation.AnimationStateData;
import spine.flixel.NoCullSkeletonSprite;
import spineflixel.SpineViewerTextureLoader;
import backend.spine.SpineAssetTools as SAT;

var _ctx = null;
var _spr = null;
var _loadedAtlas = '';
var _loadedSkel = '';
var _atlas = null;

function logMsg(msg) {
	var line = '[spineStagePlugin] ' + Std.string(msg);
	try {
		if (G != null && G.log != null) G.log.add(line);
	} catch (e:Dynamic) {}
	trace(line);
}

function currentModDir() {
	var mod = Mods.currentModDirectory;
	return (mod != null && mod.length > 0) ? Std.string(mod) : '';
}

function normalizeRel(raw) {
	if (raw == null) return '';
	var s = Std.string(raw);
	s = replaceAll(s, '\\', '/');
	if (s.length > 1 && s.charAt(1) == ':') {
		var idx = s.indexOf('/mods/');
		if (idx >= 0) s = s.substr(idx + 6);
	}
	while (s.length > 0 && s.charAt(0) == '/') s = s.substr(1);
	while (s.length > 1 && s.charAt(0) == '.' && s.charAt(1) == '/') s = s.substr(2);
	return s;
}

function replaceAll(s, sub, by) {
	var out = '';
	var rest = Std.string(s);
	while (true) {
		var i = rest.indexOf(sub);
		if (i < 0) return out + rest;
		out += rest.substr(0, i) + by;
		rest = rest.substr(i + sub.length);
	}
}

function dirname(path) {
	var i = path.lastIndexOf('/');
	return (i >= 0) ? path.substr(0, i) : '';
}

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

function spineTag() {
	return 100000 + sprite.ID;
}

function disposeSpine() {
	// 重载插件时引擎只清 HScript 实例、不会触发 onDestroy，
	// 因此按 ID 扫描 FlxG.state，清掉上一次 onCreate 留下的骨架实例。
	var tag = spineTag();
	try {
		var members = G.state.members;
		if (members != null) {
			var snapshot = members.copy();
			for (m in snapshot) {
				if (m != null && m.ID == tag) {
					G.state.remove(m);
					if (m == _spr) _spr = null;
					try { m.destroy(); } catch (e2:Dynamic) {}
				}
			}
		}
	} catch (e:Dynamic) {}
	if (_spr != null) {
		try { G.state.remove(_spr); } catch (e:Dynamic) {}
		try { _spr.destroy(); } catch (e:Dynamic) {}
		_spr = null;
	}
	// 释放 atlas 页纹理：SpineViewerTextureLoader 用了 destroyOnNoUse=false，
	// 不主动 dispose 会在重载/改属性/重进关卡时不断累积 BitmapData。
	if (_atlas != null) {
		try {
			for (page in _atlas.pages) {
				if (page != null && page.texture != null) {
					try { page.texture.destroy(); } catch (e3:Dynamic) {}
				}
			}
			_atlas.dispose();
		} catch (e:Dynamic) {}
		_atlas = null;
	}
}

function syncTransform() {
	if (_spr == null) return;
	var s:Float = (props.charScale != null) ? Std.parseFloat(Std.string(props.charScale)) : 1.0;
	var ox:Float = (props.offsetX != null) ? Std.parseFloat(Std.string(props.offsetX)) : 0;
	var oy:Float = (props.offsetY != null) ? Std.parseFloat(Std.string(props.offsetY)) : 0;
	_spr.x = sprite.x + ox;
	_spr.y = sprite.y + oy;
	_spr.scaleX = sprite.scale.x * s;
	_spr.scaleY = sprite.scale.y * s;
	_spr.flipX = sprite.flipX;
	_spr.flipY = sprite.flipY;
	_spr.alpha = sprite.alpha;
	_spr.scrollFactor.x = sprite.scrollFactor.x;
	_spr.scrollFactor.y = sprite.scrollFactor.y;
	_spr.cameras = sprite.cameras;
}

function playAnimByName(spr, wanted) {
	if (spr == null) return '';
	var list = spr.skeleton.data.animations;
	var target = (wanted != null && Std.string(wanted).length > 0) ? Std.string(wanted) : 'Idle_1';
	var found = null;
	var first = null;
	if (list != null) {
		for (a in list) {
			if (first == null) first = a;
			if (a.name == target) {
				found = a;
				break;
			}
		}
	}
	if (found == null) found = first;
	if (found == null) return '';
	spr.state.setAnimation(0, found, true);
	return found.name;
}

function loadSpine() {
	disposeSpine();
	var atlasRel = normalizeRel(props.atlas);
	var skelRel = normalizeRel(props.skeleton);
	if (atlasRel.length < 1 || skelRel.length < 1) {
		logMsg('atlas / skeleton 路径为空，等待在 PLUGIN 标签填写');
		return;
	}

	var atlasPath = resolveRel(atlasRel);
	var skelPath = resolveRel(skelRel);
	if (atlasPath == null || skelPath == null) {
		logMsg('找不到资源: atlas=' + atlasRel + ' skel=' + skelRel);
		return;
	}

	try {
		var lower = skelPath.toLowerCase();
		var isBinary = (lower.length >= 5 && lower.substr(lower.length - 5) == '.skel');
		logMsg('resolved atlas=' + atlasPath + ' skel=' + skelPath + ' binary=' + Std.string(isBinary));
		var atlasContent = F.getContent(atlasPath);
		var skeletonBytes = isBinary ? F.getBytes(skelPath) : haxe.io.Bytes.ofString(F.getContent(skelPath));
		var baseDir = dirname(atlasPath);

		var loader = new SpineViewerTextureLoader(baseDir);
		var atlas = new TextureAtlas(atlasContent, loader);
		_atlas = atlas;
		var attachmentLoader = new AtlasAttachmentLoader(atlas);
		var parsed = SAT.parseWithConvert(atlasContent, skeletonBytes, isBinary, attachmentLoader);
		var stateData = new AnimationStateData(parsed.data);
		_spr = new NoCullSkeletonSprite(parsed.data, stateData);
		try { _spr.ID = spineTag(); } catch (e:Dynamic) {}
		_spr.active = true;
		G.state.add(_spr);

		var played = playAnimByName(_spr, props.anim);
		logMsg('setAnimation OK: ' + played);

		var skin = (props.skin != null) ? Std.string(props.skin) : '';
		if (skin.length > 0) {
			try { _spr.skeleton.setSkinByName(skin); } catch (e3:Dynamic) {}
		}

		_loadedAtlas = atlasRel;
		_loadedSkel = skelRel;
		syncTransform();
		logMsg('已加载 ' + skelRel + (parsed.convertedFrom != null ? ' (转换自 ' + parsed.convertedFrom + ')' : ''));
	}
	catch (e:Dynamic) {
		logMsg('加载失败: ' + Std.string(e));
		disposeSpine();
	}
}

function resizeAnchor() {
	var w:Int = (props.boxW != null) ? Std.int(props.boxW) : 160;
	var h:Int = (props.boxH != null) ? Std.int(props.boxH) : 260;
	if (w < 1) w = 1;
	if (h < 1) h = 1;
	if (sprite.pixels == null || sprite.pixels.width != w || sprite.pixels.height != h)
		sprite.makeGraphic(w, h, 0x00000000);
}

function onCreate(context) {
	_ctx = context;
	logMsg('onCreate, isEditor=' + Std.string(context.isEditor));
	resizeAnchor();
	loadSpine();
}

function onUpdate(elapsed, context) {
	_ctx = context;
	// _spr.active=true 时 FlxG.state 已自动推进 Spine 动画，这里只同步锚点变换
	resizeAnchor();
	syncTransform();
}

function onPropsChanged(key, context) {
	_ctx = context;
	logMsg('onPropsChanged: ' + Std.string(key));
	if (key == 'boxW' || key == 'boxH') resizeAnchor();
	if (key == 'atlas' || key == 'skeleton' || key == 'anim' || key == 'skin') {
		var atlasRel = normalizeRel(props.atlas);
		var skelRel = normalizeRel(props.skeleton);
		if (atlasRel != _loadedAtlas || skelRel != _loadedSkel) {
			loadSpine();
			return;
		}
		if (key == 'anim' && _spr != null) {
			logMsg('切换动画: ' + playAnimByName(_spr, props.anim));
		}
		if (key == 'skin' && _spr != null) {
			try { _spr.skeleton.setSkinByName(Std.string(props.skin)); } catch (e:Dynamic) {}
		}
	}
	syncTransform();
}

function onDestroy() {
	disposeSpine();
}
