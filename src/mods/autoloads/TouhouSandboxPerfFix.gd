extends Node

const MPF_MOD_ID: String = "TouhouSandboxPerfFix"
const MPF_VERSION: String = "1.0.0"

const MPF_MOBILE_OV_TRIGGER: float = 1.65
const MPF_MOBILE_OV_CAP: float = 1.5
const MPF_DESKTOP_OV_TRIGGER: float = 2.1
const MPF_DESKTOP_OV_CAP: float = 1.75

const MPF_PREWARM_TEXT_A: String = "幻想乡沙盒设置界面模型接口显示布局横屏分栏竖屏单手抽屉正文字体大小标准默认推荐手机整体缩放紧凑放大超大开启关闭角色好感度数值变动可视化纯文字自由对战弹幕战按钮多线恋情修罗场虚弱抱恙探病严守人设底线位置提示省精简上下文记忆孕期时长子女成长周期拼接差分立绘同行人数上限白昼夜间背景音乐"
const MPF_PREWARM_TEXT_B: String = "自定义接口地址拉取最新可用列表篇幅文风叙事自由度引导流式打字机配音声线导入预设查看调试日志版本热更新官方网盘本地补丁还原底包内置启动器绘卷美化社区总控工作室保存启用全部配置取消返回存档读档槽位空白记录覆盖存入读取进度导出全文剪贴板属性境界随身行囊委托待办备忘记事本关闭确认"
const MPF_PREWARM_EMOJI: String = "⚙📱🔤🔍💞✍💘🤒🛡🧭🍃🤰🌱🖼👥🌞🌙💡🔗🔄🧩📏⚡🎙📥🧾📦☁🧹🚀🎨✅↩💾📂📋📤🗑📊🎒📓🔊🔉🔇✨📜🔒🎭👤🌏🏡🧚👹📍🎲⛩🏘🌫🍄🕰⛰🌲🕒🌅☀🌇🔓➔👋🏃💬🔥📌🕊⚠❌ℹ🔔▶◀✕"

var _mpf_orig_fallbacks: Array[Font] = []
var _mpf_orig_fb_saved: bool = false
var _mpf_cjk_font: Font = null
var _mpf_emoji_font: Font = null
var _mpf_font_active: bool = false
var _mpf_font_desc: String = "未初始化"

var _mpf_ov_active: bool = false
var _mpf_ov_applied_val: float = 0.0
var _mpf_last_natural_ov: float = 1.0

var _mpf_main_sc: Node = null
var _mpf_orig_rp: VBoxContainer = null
var _mpf_right_scroll: ScrollContainer = null
var _mpf_api_panel: VBoxContainer = null
var _mpf_api_sig: String = ""
var _mpf_api_dirty: bool = true
var _mpf_api_form_edited: bool = false
var _mpf_l2_api_hits: int = 0
var _mpf_l2_save_hits: int = 0
var _mpf_l2_active: bool = false
var _mpf_scan_queued: bool = false
var _mpf_prewarm_done: bool = false
var _mpf_prewarm_lines: Array[TextLine] = []
var _mpf_disabled_last: bool = false
var _mpf_poll_acc: float = 0.0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_mpf_install_font_fallbacks()
	call_deferred("_mpf_late_init")


func _exit_tree() -> void:
	var tree: SceneTree = get_tree()
	if tree != null:
		if tree.node_added.is_connected(_mpf_on_tree_node_added):
			tree.node_added.disconnect(_mpf_on_tree_node_added)
		if tree.root != null and tree.root.size_changed.is_connected(_mpf_on_viewport_size_changed):
			tree.root.size_changed.disconnect(_mpf_on_viewport_size_changed)
	_mpf_restore_engine_defaults()


func _process(delta: float) -> void:
	_mpf_poll_acc += delta
	if _mpf_poll_acc < 0.25:
		return
	_mpf_poll_acc = 0.0

	var disabled_now: bool = _mpf_is_disabled()
	if disabled_now != _mpf_disabled_last:
		_mpf_disabled_last = disabled_now
		if disabled_now:
			_mpf_restore_engine_defaults()
			_mpf_release_api_cache()
		else:
			_mpf_install_font_fallbacks()
			_mpf_apply_oversampling_cap()
			_mpf_sync_main_scene_binding()
		return
	if disabled_now:
		return

	_mpf_sync_main_scene_binding()
	_mpf_reconcile_api_panel_state()


func get_mod_drawer_status() -> Dictionary:
	if _mpf_is_disabled():
		return {"text": "已暂停", "alert": false}
	var parts: PackedStringArray = PackedStringArray()
	if _mpf_font_active:
		parts.append("字体链")
	if _mpf_ov_active:
		parts.append("超采样%.2fx" % _mpf_ov_applied_val)
	if _mpf_l2_active:
		parts.append("缓存命中%d" % _mpf_l2_api_hits)
	if parts.is_empty():
		return {"text": "待命中", "alert": false}
	return {"text": " · ".join(parts), "alert": false}


func _mpf_is_disabled() -> bool:
	var tree: SceneTree = get_tree()
	if tree == null or tree.root == null:
		return false
	if not tree.root.has_meta("_fw_disabled_mods"):
		return false
	var dm: Variant = tree.root.get_meta("_fw_disabled_mods")
	if dm is Dictionary:
		var d: Dictionary = dm as Dictionary
		if bool(d.get(MPF_MOD_ID, false)) or bool(d.get(name, false)):
			return true
	return false


func _mpf_late_init() -> void:
	var tree: SceneTree = get_tree()
	if tree == null or tree.root == null:
		return
	if not tree.node_added.is_connected(_mpf_on_tree_node_added):
		tree.node_added.connect(_mpf_on_tree_node_added)
	if not tree.root.size_changed.is_connected(_mpf_on_viewport_size_changed):
		tree.root.size_changed.connect(_mpf_on_viewport_size_changed)

	if _mpf_is_disabled():
		_mpf_disabled_last = true
		_mpf_restore_engine_defaults()
		return

	_mpf_apply_oversampling_cap()
	_mpf_sync_main_scene_binding()
	call_deferred("_mpf_start_prewarm_async")


func _mpf_restore_engine_defaults() -> void:
	var fb_font: Font = ThemeDB.fallback_font
	if fb_font != null and _mpf_orig_fb_saved:
		fb_font.fallbacks = _mpf_orig_fallbacks.duplicate()
	_mpf_font_active = false

	var tree: SceneTree = get_tree()
	if tree != null and tree.root != null and ("oversampling_override" in tree.root):
		if _mpf_ov_active:
			tree.root.set("oversampling_override", 0.0)
	_mpf_ov_active = false
	_mpf_ov_applied_val = 0.0


# ==============================================================================
# Layer 1A: Cross-Platform CJK + Emoji Font Fallback Chain (Zero-Invasive)
# ==============================================================================

func _mpf_try_load_font_file(path: String) -> FontFile:
	if path.strip_edges() == "":
		return null
	var ff: FontFile = FontFile.new()
	if ff.load_dynamic_font(path) == OK:
		return ff
	return null


func _mpf_build_font_chain() -> void:
	if _mpf_cjk_font != null or _mpf_emoji_font != null:
		return

	var loaded_paths: Dictionary = {}

	# 1) CJK font via Godot native OS font resolver (Windows DirectWrite / Android /etc/fonts.xml)
	var cjk_paths: PackedStringArray = OS.get_system_font_path_for_text(
		"sans-serif", "幻想乡东方沙盒设置中文测试", "zh_CN", "Hans"
	)
	for fp: String in cjk_paths:
		if fp != "" and not loaded_paths.has(fp):
			var ff: FontFile = _mpf_try_load_font_file(fp)
			if ff != null:
				_mpf_cjk_font = ff
				loaded_paths[fp] = true
				break

	# 2) Emoji font via Godot native OS font resolver
	var emo_paths: PackedStringArray = OS.get_system_font_path_for_text(
		"sans-serif", "⚙📱🎨💾📂🎙🔄✅", "", ""
	)
	for ep: String in emo_paths:
		if ep != "" and not loaded_paths.has(ep):
			var ff_e: FontFile = _mpf_try_load_font_file(ep)
			if ff_e != null:
				_mpf_emoji_font = ff_e
				loaded_paths[ep] = true
				break

	if _mpf_emoji_font == null:
		for emo_name: String in ["Noto Color Emoji", "Segoe UI Emoji", "Apple Color Emoji"]:
			var ep2: String = OS.get_system_font_path(emo_name)
			if ep2 != "" and not loaded_paths.has(ep2):
				var ff_e2: FontFile = _mpf_try_load_font_file(ep2)
				if ff_e2 != null:
					_mpf_emoji_font = ff_e2
					loaded_paths[ep2] = true
					break

	# 3) Universal SystemFont fallbacks if direct FontFile load was unavailable
	if _mpf_cjk_font == null:
		var sf_cjk: SystemFont = SystemFont.new()
		sf_cjk.font_names = PackedStringArray([
			"Noto Sans CJK SC", "Noto Sans SC", "MiSans", "HarmonyOS Sans SC",
			"Microsoft YaHei", "PingFang SC", "Droid Sans Fallback", "sans-serif"
		])
		_mpf_cjk_font = sf_cjk

	if _mpf_emoji_font == null:
		var sf_emo: SystemFont = SystemFont.new()
		sf_emo.font_names = PackedStringArray([
			"Noto Color Emoji", "Segoe UI Emoji", "Apple Color Emoji"
		])
		_mpf_emoji_font = sf_emo

	if _mpf_cjk_font != null and _mpf_emoji_font != null:
		_mpf_cjk_font.fallbacks = [_mpf_emoji_font] as Array[Font]

	var cjk_tag: String = "FontFile" if _mpf_cjk_font is FontFile else "SystemFont"
	var emo_tag: String = "FontFile" if _mpf_emoji_font is FontFile else "SystemFont"
	_mpf_font_desc = "CJK:%s + Emoji:%s" % [cjk_tag, emo_tag]


func _mpf_install_font_fallbacks() -> void:
	var fb_font: Font = ThemeDB.fallback_font
	if fb_font == null:
		return
	if not _mpf_orig_fb_saved:
		_mpf_orig_fallbacks = fb_font.fallbacks.duplicate()
		_mpf_orig_fb_saved = true

	_mpf_build_font_chain()

	var next_fbs: Array[Font] = fb_font.fallbacks.duplicate()
	if _mpf_cjk_font != null and not next_fbs.has(_mpf_cjk_font):
		next_fbs.append(_mpf_cjk_font)
	if _mpf_emoji_font != null and not next_fbs.has(_mpf_emoji_font):
		next_fbs.append(_mpf_emoji_font)
	fb_font.fallbacks = next_fbs
	_mpf_font_active = true
	print("【TouhouSandboxPerfFix v%s】已固化字体回退链 (%s)" % [MPF_VERSION, _mpf_font_desc])


func _mpf_start_prewarm_async() -> void:
	if _mpf_prewarm_done or _mpf_is_disabled():
		return
	if DisplayServer.get_name() == "headless":
		_mpf_prewarm_done = true
		return
	_mpf_prewarm_done = true

	var tree: SceneTree = get_tree()
	if tree == null:
		return
	for _i: int in range(4):
		await tree.process_frame
	if _mpf_is_disabled():
		return

	var base_font: Font = ThemeDB.fallback_font
	if base_font == null:
		return
	var ui_sz: int = 15
	var ai_node: Node = _mpf_get_ai_client()
	if ai_node != null and ("ui_font_size" in ai_node):
		ui_sz = clampi(int(ai_node.get("ui_font_size")) - 1, 13, 22)

	var chunks: Array[String] = [MPF_PREWARM_TEXT_A, MPF_PREWARM_TEXT_B, MPF_PREWARM_EMOJI]
	for chunk: String in chunks:
		if _mpf_is_disabled():
			break
		var tl: TextLine = TextLine.new()
		tl.add_string(chunk, base_font, ui_sz)
		tl.get_size()
		_mpf_prewarm_lines.append(tl)
		await tree.process_frame
	_mpf_prewarm_lines.clear()


# ==============================================================================
# Layer 1B: Smart High-DPI Oversampling Cap (Eliminates 2.5x+ Tablet Cliff)
# ==============================================================================

func _mpf_on_viewport_size_changed() -> void:
	if not _mpf_is_disabled():
		call_deferred("_mpf_apply_oversampling_cap")


func _mpf_apply_oversampling_cap() -> void:
	var tree: SceneTree = get_tree()
	if tree == null or tree.root == null:
		return
	var root_w: Window = tree.root
	if not ("oversampling_override" in root_w):
		return
	if DisplayServer.get_name() == "headless":
		return

	var win_sz: Vector2i = DisplayServer.window_get_size()
	var vp_sz: Vector2 = root_w.get_visible_rect().size
	if win_sz.x <= 0 or win_sz.y <= 0 or vp_sz.x <= 1.0 or vp_sz.y <= 1.0:
		return

	var natural_ov: float = maxf(float(win_sz.x) / vp_sz.x, float(win_sz.y) / vp_sz.y)
	_mpf_last_natural_ov = natural_ov

	var is_mobile: bool = OS.has_feature("mobile") or (OS.get_name() in ["Android", "iOS"])
	var trigger: float = MPF_MOBILE_OV_TRIGGER if is_mobile else MPF_DESKTOP_OV_TRIGGER
	var cap_val: float = MPF_MOBILE_OV_CAP if is_mobile else MPF_DESKTOP_OV_CAP

	if natural_ov > trigger:
		var cur_ov: float = float(root_w.get("oversampling_override"))
		if not is_equal_approx(cur_ov, cap_val):
			root_w.set("oversampling_override", cap_val)
			print("【TouhouSandboxPerfFix】高分屏超采样封顶: 自然%.2fx -> %.2fx (win=%s, vp=%s)" % [natural_ov, cap_val, str(win_sz), str(vp_sz)])
		_mpf_ov_active = true
		_mpf_ov_applied_val = cap_val
	else:
		if _mpf_ov_active:
			root_w.set("oversampling_override", 0.0)
			_mpf_ov_active = false
			_mpf_ov_applied_val = 0.0


# ==============================================================================
# Layer 1C + Layer 2: Tree Observer & Zero-set_script Adaptive Menu Optimizations
# ==============================================================================

func _mpf_on_tree_node_added(node: Node) -> void:
	if _mpf_is_disabled() or node == null or not is_instance_valid(node):
		return

	# Layer 1C: Disable costly OptionButton fit_to_longest_item inside constrained menus
	if node is OptionButton:
		var ob: OptionButton = node as OptionButton
		var in_constrained: bool = (
			(is_instance_valid(_mpf_orig_rp) and _mpf_orig_rp.is_ancestor_of(ob))
			or (is_instance_valid(_mpf_api_panel) and _mpf_api_panel.is_ancestor_of(ob))
			or _mpf_is_in_voice_or_save_modal(ob)
		)
		if in_constrained:
			if ob.fit_to_longest_item:
				ob.fit_to_longest_item = false
			if not ob.clip_text:
				ob.clip_text = true
			if ob.text_overrun_behavior != TextServer.OVERRUN_TRIM_ELLIPSIS:
				ob.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS

	# Layer 2: Watch right_panel rebuilds to hook API / Save buttons cleanly
	if is_instance_valid(_mpf_orig_rp) and _mpf_orig_rp.is_ancestor_of(node):
		if node is Button and not _mpf_scan_queued:
			_mpf_scan_queued = true
			call_deferred("_mpf_scan_right_panel_buttons")
		if is_instance_valid(_mpf_api_panel) and _mpf_api_panel.visible:
			call_deferred("_mpf_reconcile_api_panel_state")

	# Layer 2: Watch save modal creation to hook close & deferred thumbnail capture
	if is_instance_valid(_mpf_main_sc) and node.get_parent() == _mpf_main_sc:
		call_deferred("_mpf_check_save_modal_hook", node)


func _mpf_is_in_voice_or_save_modal(node: Node) -> bool:
	if not is_instance_valid(_mpf_main_sc):
		return false
	var vml_v: Variant = _mpf_main_sc.get("_voice_modal_layer")
	if vml_v is Node and is_instance_valid(vml_v) and (vml_v as Node).is_ancestor_of(node):
		return true
	var sml_v: Variant = _mpf_main_sc.get("_save_modal_layer")
	if sml_v is Node and is_instance_valid(sml_v) and (sml_v as Node).is_ancestor_of(node):
		return true
	return false


func _mpf_sync_main_scene_binding() -> void:
	var tree: SceneTree = get_tree()
	if tree == null:
		return
	var cs: Node = tree.current_scene
	if cs == null or not is_instance_valid(cs):
		return
	if cs == _mpf_main_sc:
		return

	# Reset previous scene refs
	_mpf_release_api_cache()
	_mpf_main_sc = cs
	_mpf_orig_rp = null
	_mpf_right_scroll = null
	_mpf_l2_active = false

	# Feature-detect main.gd interface (auto-degrades to Layer 1 on incompatible future versions)
	var has_api: bool = cs.has_method("_toggle_api") and cs.has_method("_build_api_panel") and ("_api_open" in cs) and ("right_panel" in cs) and ("_right_scroll" in cs)
	if not has_api:
		return

	var rp_v: Variant = cs.get("right_panel")
	var rs_v: Variant = cs.get("_right_scroll")
	if not (rp_v is VBoxContainer) or not (rs_v is ScrollContainer):
		return
	if not is_instance_valid(rp_v) or not is_instance_valid(rs_v):
		return

	_mpf_orig_rp = rp_v as VBoxContainer
	_mpf_right_scroll = rs_v as ScrollContainer
	_mpf_l2_active = true
	_mpf_apply_oversampling_cap()
	_mpf_sync_beautify_theme_font()
	call_deferred("_mpf_scan_right_panel_buttons")


func _mpf_sync_beautify_theme_font() -> void:
	var tree: SceneTree = get_tree()
	if tree == null or tree.root == null or _mpf_cjk_font == null:
		return
	var b_node: Node = tree.root.get_node_or_null("GensokyoFrameworkBridge")
	if b_node == null or not is_instance_valid(b_node):
		return
	if not ("_washi_theme" in b_node):
		return
	var wt_v: Variant = b_node.get("_washi_theme")
	if wt_v is Theme:
		var wt: Theme = wt_v as Theme
		if wt.default_font == null:
			wt.default_font = ThemeDB.fallback_font


func _mpf_release_api_cache() -> void:
	if is_instance_valid(_mpf_api_panel):
		if is_instance_valid(_mpf_orig_rp) and is_instance_valid(_mpf_right_scroll):
			if _mpf_orig_rp.get_parent() == _mpf_right_scroll:
				_mpf_right_scroll.move_child(_mpf_orig_rp, 0)
			_mpf_orig_rp.visible = true
		_mpf_api_panel.queue_free()
	_mpf_api_panel = null
	_mpf_api_sig = ""
	_mpf_api_dirty = true
	_mpf_api_form_edited = false


func _mpf_ensure_api_panel() -> VBoxContainer:
	if is_instance_valid(_mpf_api_panel) and _mpf_api_panel.get_parent() == _mpf_right_scroll:
		return _mpf_api_panel
	if not is_instance_valid(_mpf_right_scroll) or not is_instance_valid(_mpf_orig_rp):
		return null
	if is_instance_valid(_mpf_api_panel):
		_mpf_api_panel.queue_free()
	var box: VBoxContainer = VBoxContainer.new()
	box.name = "_MpfApiPanelCache"
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.visible = false
	if _mpf_orig_rp.has_theme_constant_override("separation"):
		box.add_theme_constant_override("separation", _mpf_orig_rp.get_theme_constant("separation"))
	_mpf_right_scroll.add_child(box)
	_mpf_api_panel = box
	_mpf_api_dirty = true
	return _mpf_api_panel


func _mpf_scan_right_panel_buttons() -> void:
	_mpf_scan_queued = false
	if _mpf_is_disabled() or not _mpf_l2_active:
		return
	if not is_instance_valid(_mpf_main_sc) or not is_instance_valid(_mpf_orig_rp):
		return

	var stack: Array[Node] = [_mpf_orig_rp]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		if cur is Button and not cur.is_queued_for_deletion():
			_mpf_try_hook_button(cur as Button)
		for ch: Node in cur.get_children():
			stack.append(ch)


func _mpf_try_hook_button(btn: Button) -> void:
	if btn.has_meta(&"_mpf_btn_hooked"):
		return
	var conns: Array = btn.pressed.get_connections()
	for conn_v: Variant in conns:
		if not (conn_v is Dictionary):
			continue
		var conn: Dictionary = conn_v as Dictionary
		var cb_v: Variant = conn.get("callable")
		if not (cb_v is Callable):
			continue
		var cb: Callable = cb_v as Callable
		if not cb.is_valid() or cb.get_object() != _mpf_main_sc:
			continue
		var mname: StringName = cb.get_method()
		var bargs: Array = cb.get_bound_arguments()
		if mname == &"_toggle_api" and bargs.size() == 1 and bool(bargs[0]) == true:
			btn.pressed.disconnect(cb)
			btn.pressed.connect(_mpf_on_open_api_pressed)
			btn.set_meta(&"_mpf_btn_hooked", "api_open")
			return
		if mname == &"_open_save_menu" and bargs.size() == 1 and str(bargs[0]) == "save":
			if _mpf_main_sc.has_method("_build_save_load_modal") and ("_save_modal_layer" in _mpf_main_sc) and ("_save_menu_mode" in _mpf_main_sc):
				btn.pressed.disconnect(cb)
				btn.pressed.connect(_mpf_on_open_save_pressed)
				btn.set_meta(&"_mpf_btn_hooked", "save_open")
				return


func _mpf_get_ai_client() -> Node:
	var tree: SceneTree = get_tree()
	if tree == null or tree.root == null:
		return null
	return tree.root.get_node_or_null("AI" + "Client")


func _mpf_compute_api_sig() -> String:
	var tree: SceneTree = get_tree()
	var root_n: Node = tree.root if tree != null else null
	var ai: Node = _mpf_get_ai_client()
	var pb: Node = root_n.get_node_or_null("PatchBoot") if root_n != null else null
	var parts: PackedStringArray = PackedStringArray()
	parts.append(str(int(DisplayServer.window_get_mode())))
	parts.append(str(root_n.get_node_or_null("ModManagerUI") != null) if root_n != null else "0")
	parts.append(str(root_n.get_node_or_null("GensokyoFrameworkBridge") != null) if root_n != null else "0")
	if pb != null and ("active_version" in pb) and ("loaded_patch_info" in pb):
		parts.append(str(pb.get("active_version")))
		parts.append(str(pb.get("loaded_patch_info")))
	if is_instance_valid(_mpf_main_sc) and ("_fetched_models" in _mpf_main_sc):
		var fm_v: Variant = _mpf_main_sc.get("_fetched_models")
		if fm_v is Array:
			parts.append("fm:" + str((fm_v as Array).size()))
	if ai != null:
		var keys: Array[String] = [
			"base_url", "model_name", "portrait_ui_mode", "ui_font_size", "ui_scale_factor",
			"show_affection_ui", "text_only_combat", "harem_mode", "enable_player_ailment",
			"strict_affection_bounds", "show_area_presence_radar", "banquet_focus_slim",
			"pregnancy_days_setting", "child_growth_days_setting", "layered_portrait_mode",
			"max_companions", "day_bgm_path", "night_bgm_path", "narrative_style_mode",
			"jailbreak_mode", "enable_prefill", "enable_streaming", "custom_headers_text",
			"custom_jailbreak_prompt",
		]
		for k: String in keys:
			if k in ai:
				parts.append(str(ai.get(k)))
	return "|".join(parts)


func _mpf_notify_beautify_right_changed() -> void:
	var tree: SceneTree = get_tree()
	if tree == null or tree.root == null:
		return
	var b_node: Node = tree.root.get_node_or_null("GensokyoFrameworkBridge")
	if b_node != null and is_instance_valid(b_node):
		if "_last_right_sig" in b_node:
			b_node.set("_last_right_sig", "")
		if "_right_needs_restyle" in b_node:
			b_node.set("_right_needs_restyle", true)


func _mpf_on_open_api_pressed() -> void:
	if _mpf_is_disabled() or not _mpf_l2_active or not is_instance_valid(_mpf_main_sc):
		if is_instance_valid(_mpf_main_sc) and _mpf_main_sc.has_method("_toggle_api"):
			_mpf_main_sc.call("_toggle_api", true)
		return

	var api_box: VBoxContainer = _mpf_ensure_api_panel()
	if api_box == null or not is_instance_valid(_mpf_orig_rp) or not is_instance_valid(_mpf_right_scroll):
		_mpf_main_sc.call("_toggle_api", true)
		return

	_mpf_main_sc.set("_api_open", true)
	if "_bag_open" in _mpf_main_sc:
		_mpf_main_sc.set("_bag_open", false)
	if "_stats_open" in _mpf_main_sc:
		_mpf_main_sc.set("_stats_open", false)
	if "_save_menu_mode" in _mpf_main_sc:
		_mpf_main_sc.set("_save_menu_mode", "")

	var ai_n: Node = _mpf_get_ai_client()
	if ai_n != null and ("portrait_ui_mode" in ai_n) and bool(ai_n.get("portrait_ui_mode")):
		if _mpf_main_sc.has_method("_set_drawer_open"):
			_mpf_main_sc.call("_set_drawer_open", true)

	var cur_sig: String = _mpf_compute_api_sig()
	var can_reuse: bool = (not _mpf_api_dirty) and (not _mpf_api_form_edited) and (api_box.get_child_count() > 0) and (cur_sig == _mpf_api_sig)

	_mpf_orig_rp.visible = false
	_mpf_right_scroll.move_child(api_box, 0)
	api_box.visible = true
	_mpf_right_scroll.scroll_vertical = 0

	if can_reuse:
		_mpf_l2_api_hits += 1
		_mpf_notify_beautify_right_changed()
		return

	# Cache miss: clear old api_box children and build directly into api_box
	for ch: Node in api_box.get_children():
		api_box.remove_child(ch)
		ch.queue_free()

	api_box.custom_minimum_size.x = _mpf_orig_rp.custom_minimum_size.x
	_mpf_main_sc.set("right_panel", api_box)
	_mpf_main_sc.call("_build_api_panel")
	_mpf_main_sc.set("right_panel", _mpf_orig_rp)

	if _mpf_main_sc.has_method("_apply_mobile_scroll_pass"):
		_mpf_main_sc.call_deferred("_apply_mobile_scroll_pass", api_box)

	_mpf_api_sig = cur_sig
	_mpf_api_dirty = false
	_mpf_api_form_edited = false
	_mpf_wire_api_panel_controls(api_box)
	_mpf_notify_beautify_right_changed()


func _mpf_wire_api_panel_controls(api_box: VBoxContainer) -> void:
	var stack: Array[Node] = [api_box]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		if cur is OptionButton:
			var ob: OptionButton = cur as OptionButton
			ob.fit_to_longest_item = false
			ob.clip_text = true
			ob.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			ob.item_selected.connect(_mpf_on_api_form_edited_int)
		elif cur is CheckBox:
			(cur as CheckBox).toggled.connect(_mpf_on_api_form_edited_bool)
		elif cur is LineEdit:
			(cur as LineEdit).text_changed.connect(_mpf_on_api_form_edited_str)
		elif cur is TextEdit:
			(cur as TextEdit).text_changed.connect(_mpf_on_api_form_edited_void)
		elif cur is Button:
			var btn: Button = cur as Button
			var hooked_cancel: bool = false
			for conn_v: Variant in btn.pressed.get_connections():
				if not (conn_v is Dictionary):
					continue
				var conn: Dictionary = conn_v as Dictionary
				var cb_v: Variant = conn.get("callable")
				if not (cb_v is Callable):
					continue
				var cb: Callable = cb_v as Callable
				if cb.is_valid() and cb.get_object() == _mpf_main_sc and cb.get_method() == &"_toggle_api":
					var bargs: Array = cb.get_bound_arguments()
					if bargs.size() == 1 and bool(bargs[0]) == false:
						btn.pressed.disconnect(cb)
						btn.pressed.connect(_mpf_on_close_api_pressed)
						hooked_cancel = true
						break
			if not hooked_cancel:
				var bt: String = btn.text
				if bt.contains("保存") and bt.contains("配置"):
					btn.pressed.connect(_mpf_on_api_save_or_rebuild_pressed)
				elif bt.contains("画面显示") or bt.contains("拉取") or bt.contains("BGM") or bt.contains("还原底包"):
					btn.pressed.connect(_mpf_mark_api_dirty)
		for ch: Node in cur.get_children():
			stack.append(ch)


func _mpf_on_api_form_edited_int(_v: int) -> void:
	_mpf_api_form_edited = true


func _mpf_on_api_form_edited_bool(_v: bool) -> void:
	_mpf_api_form_edited = true


func _mpf_on_api_form_edited_str(_v: String) -> void:
	_mpf_api_form_edited = true


func _mpf_on_api_form_edited_void() -> void:
	_mpf_api_form_edited = true


func _mpf_mark_api_dirty() -> void:
	_mpf_api_dirty = true


func _mpf_on_api_save_or_rebuild_pressed() -> void:
	_mpf_api_dirty = true
	_mpf_api_form_edited = false
	if is_instance_valid(_mpf_api_panel):
		_mpf_api_panel.visible = false
	if is_instance_valid(_mpf_orig_rp) and is_instance_valid(_mpf_right_scroll):
		if _mpf_orig_rp.get_parent() == _mpf_right_scroll:
			_mpf_right_scroll.move_child(_mpf_orig_rp, 0)
		_mpf_orig_rp.visible = true
		_mpf_right_scroll.scroll_vertical = 0
	_mpf_notify_beautify_right_changed()


func _mpf_on_close_api_pressed() -> void:
	if not is_instance_valid(_mpf_main_sc):
		return
	_mpf_main_sc.set("_api_open", false)
	if is_instance_valid(_mpf_api_panel):
		_mpf_api_panel.visible = false
	if is_instance_valid(_mpf_orig_rp) and is_instance_valid(_mpf_right_scroll):
		if _mpf_orig_rp.get_parent() == _mpf_right_scroll:
			_mpf_right_scroll.move_child(_mpf_orig_rp, 0)
		_mpf_orig_rp.visible = true
		_mpf_right_scroll.scroll_vertical = 0
		_mpf_notify_beautify_right_changed()
	else:
		_mpf_main_sc.call("_toggle_api", false)


func _mpf_reconcile_api_panel_state() -> void:
	if not is_instance_valid(_mpf_api_panel) or not _mpf_api_panel.visible:
		return
	if not is_instance_valid(_mpf_main_sc):
		return
	var api_open_now: bool = bool(_mpf_main_sc.get("_api_open"))
	if not api_open_now:
		_mpf_api_panel.visible = false
		if is_instance_valid(_mpf_orig_rp) and is_instance_valid(_mpf_right_scroll):
			if _mpf_orig_rp.get_parent() == _mpf_right_scroll:
				_mpf_right_scroll.move_child(_mpf_orig_rp, 0)
			_mpf_orig_rp.visible = true
			_mpf_right_scroll.scroll_vertical = 0
		_mpf_notify_beautify_right_changed()
		return

	# If an async callback (e.g. models_fetched) rebuilt orig_rp with new API UI, yield to it cleanly
	if is_instance_valid(_mpf_orig_rp) and _mpf_orig_rp.get_child_count() > 0:
		var first_ch: Node = _mpf_orig_rp.get_child(0)
		if first_ch is Label and (first_ch as Label).text.contains("API 接口"):
			_mpf_api_dirty = true
			_mpf_api_panel.visible = false
			if is_instance_valid(_mpf_right_scroll):
				_mpf_right_scroll.move_child(_mpf_orig_rp, 0)
			_mpf_orig_rp.visible = true
			_mpf_notify_beautify_right_changed()


# ==============================================================================
# Layer 2B: Fast Save/Load Modal (Defer GPU Readback & Skip Redundant Rebuilds)
# ==============================================================================

func _mpf_on_open_save_pressed() -> void:
	if _mpf_is_disabled() or not is_instance_valid(_mpf_main_sc):
		if is_instance_valid(_mpf_main_sc) and _mpf_main_sc.has_method("_open_save_menu"):
			_mpf_main_sc.call("_open_save_menu", "save")
		return

	# Skip synchronous GPU->CPU _grab_clean_stage_image() stall on modal open!
	if "_cached_stage_thumb" in _mpf_main_sc:
		_mpf_main_sc.set("_cached_stage_thumb", null)
	_mpf_main_sc.set("_save_menu_mode", "save")
	var was_api: bool = bool(_mpf_main_sc.get("_api_open"))
	_mpf_main_sc.set("_api_open", false)
	var old_layer_v: Variant = _mpf_main_sc.get("_save_modal_layer")
	if old_layer_v is Node and is_instance_valid(old_layer_v):
		(old_layer_v as Node).queue_free()
		_mpf_main_sc.set("_save_modal_layer", null)
	_mpf_main_sc.call("_build_save_load_modal")
	_mpf_l2_save_hits += 1
	if was_api and _mpf_main_sc.has_method("_rebuild_map_buttons"):
		_mpf_main_sc.call("_rebuild_map_buttons")


func _mpf_check_save_modal_hook(node: Node) -> void:
	if _mpf_is_disabled() or not is_instance_valid(node) or not is_instance_valid(_mpf_main_sc):
		return
	var sml_v: Variant = _mpf_main_sc.get("_save_modal_layer")
	if not (sml_v is Node) or (sml_v as Node) != node:
		return
	if node.has_meta(&"_mpf_save_modal_hooked"):
		return
	node.set_meta(&"_mpf_save_modal_hooked", true)

	var is_save_mode: bool = str(_mpf_main_sc.get("_save_menu_mode")) == "save"
	var stack: Array[Node] = [node]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		if cur is Button:
			var b: Button = cur as Button
			for conn_v: Variant in b.pressed.get_connections():
				if not (conn_v is Dictionary):
					continue
				var conn: Dictionary = conn_v as Dictionary
				var cb_v: Variant = conn.get("callable")
				if not (cb_v is Callable):
					continue
				var cb: Callable = cb_v as Callable
				if not cb.is_valid() or cb.get_object() != _mpf_main_sc:
					continue
				var mn: StringName = cb.get_method()
				var ba: Array = cb.get_bound_arguments()
				# Close button: skip redundant _rebuild_map_buttons() when closing modal
				if mn == &"_open_save_menu" and ba.size() == 1 and str(ba[0]) == "":
					b.pressed.disconnect(cb)
					b.pressed.connect(_mpf_close_save_modal_fast)
				# Slot save button: capture thumbnail cleanly AFTER modal closes
				elif is_save_mode and mn == &"_on_slot_selected" and ba.size() == 1:
					var slot_idx: int = int(ba[0])
					b.pressed.connect(_mpf_capture_slot_thumb_deferred.bind(slot_idx))
		for ch: Node in cur.get_children():
			stack.append(ch)


func _mpf_close_save_modal_fast() -> void:
	if not is_instance_valid(_mpf_main_sc):
		return
	_mpf_main_sc.set("_save_menu_mode", "")
	var sml_v: Variant = _mpf_main_sc.get("_save_modal_layer")
	if sml_v is Node and is_instance_valid(sml_v):
		(sml_v as Node).queue_free()
		_mpf_main_sc.set("_save_modal_layer", null)


func _mpf_capture_slot_thumb_deferred(slot: int) -> void:
	if _mpf_is_disabled() or not is_instance_valid(_mpf_main_sc):
		return
	if not _mpf_main_sc.has_method("_grab_clean_stage_image"):
		return
	var tree: SceneTree = get_tree()
	if tree == null or tree.root == null:
		return
	# Wait 1 frame so _save_modal_layer is completely gone before grabbing clean stage
	await tree.process_frame
	await RenderingServer.frame_post_draw
	if not is_instance_valid(_mpf_main_sc):
		return
	var gs: Node = tree.root.get_node_or_null("GameState")
	if gs == null or not gs.has_method("get_slot_thumb_path"):
		return
	var thumb_v: Variant = _mpf_main_sc.call("_grab_clean_stage_image")
	if thumb_v is Image:
		var thumb: Image = thumb_v as Image
		if not thumb.is_empty():
			var tpath: String = str(gs.call("get_slot_thumb_path", slot))
			if tpath != "":
				thumb.save_jpg(tpath, 0.85)
