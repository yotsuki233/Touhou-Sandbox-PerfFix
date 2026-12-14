#!/usr/bin/env python3
"""Automated self-check & benchmark suite for Touhou-Sandbox-PerfFix.

Runs in an isolated temporary APPDATA directory (never touches real user saves):
  1. Static hygiene checks (0 .remap, 0 mod_api, pure Tab indentation)
  2. Headless Godot 4.7.2 check (0 Parse Error / 0 SCRIPT ERROR / mod_analyzer audit / PromptBuilder contract / hot-disable)
  3. Real windowed GPU UI functional + performance test at 2560x1440 (2.5x tablet oversampling sim)
     in BOTH Vanilla and Built-in Beautify modes, exercising real Button.pressed signals.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

from build_pck import build_pck_v2, collect_source_files

REPO_ROOT = Path(__file__).resolve().parent.parent
TMP_ROOT = REPO_ROOT / ".bench_tmp"

VERIFY_HARNESS_GD = r'''extends Node

var _out: PackedStringArray = PackedStringArray()
var _errors: PackedStringArray = PackedStringArray()

func _log(s: String) -> void:
	print(s)
	_out.append(s)

func _fail(s: String) -> void:
	_log("FAIL: " + s)
	_errors.append(s)

func _ready() -> void:
	call_deferred("_run")

func _find_btn_by_text(root: Node, needle: String) -> Button:
	if root == null or not is_instance_valid(root):
		return null
	var queue: Array[Node] = [root]
	while not queue.is_empty():
		var cur: Node = queue.pop_front()
		if cur is Button and (cur as Button).visible and not cur.is_queued_for_deletion():
			if (cur as Button).text.contains(needle):
				return cur as Button
		for ch: Node in cur.get_children():
			queue.append(ch)
	return null

func _measure_emit(label: String, fn: Callable) -> Dictionary:
	await get_tree().process_frame
	var t0: int = Time.get_ticks_usec()
	fn.call()
	var c_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0
	var f0: int = Time.get_ticks_usec()
	await get_tree().process_frame
	var f1_ms: float = float(Time.get_ticks_usec() - f0) / 1000.0
	var f0b: int = Time.get_ticks_usec()
	await get_tree().process_frame
	var f2_ms: float = float(Time.get_ticks_usec() - f0b) / 1000.0
	_log("  %-34s | call=%6.2fms + F1=%5.1fms = %6.1fms (F2=%.1fms)" % [label, c_ms, f1_ms, c_ms + f1_ms, f2_ms])
	return {"call": c_ms, "f1": f1_ms, "total": c_ms + f1_ms}

func _run() -> void:
	var mode: String = OS.get_environment("MPF_CHECK_MODE")
	var main_sc: Node = null
	for _w: int in range(80):
		await get_tree().process_frame
		var cs: Node = get_tree().current_scene
		if cs != null and cs.has_method("_toggle_api"):
			main_sc = cs
			break
	if main_sc == null:
		_fail("main scene did not load")
		_finish()
		return

	var root_w: Window = get_tree().root
	var mpf: Node = root_w.get_node_or_null("TouhouSandboxPerfFix")
	if mpf == null:
		_fail("TouhouSandboxPerfFix autoload missing!")
		_finish()
		return

	# Wait for deferred init & prewarm
	for _i: int in range(12):
		await get_tree().process_frame

	_log("=== VERIFY MODE: " + mode + " ===")
	_log("Drawer status: " + str(mpf.call("get_mod_drawer_status")))

	if mode == "headless":
		# 1. Built-in mod_analyzer security & metadata audit
		var ma_scr: Resource = ResourceLoader.load("res://scripts/framework/mod_analyzer.gd")
		if ma_scr is Script:
			var ma: RefCounted = (ma_scr as Script).new()
			var pck_path: String = OS.get_environment("MPF_PCK_PATH")
			var insp: Dictionary = ma.call("inspect_pck", pck_path, pck_path.get_file())
			_log("mod_analyzer.inspect_pck: valid=%s tier=%s core_hook=%s meta=%s v%s" % [
				str(insp.get("valid_pck")), str(insp.get("tier_label")),
				str(insp.get("has_core_hook")), str(insp.get("meta_name")), str(insp.get("meta_version"))
			])
			if not bool(insp.get("valid_pck", false)):
				_fail("inspect_pck invalid_pck")
			var pck_bytes: PackedByteArray = FileAccess.get_file_as_bytes(pck_path)
			var audit: Dictionary = ma.call("audit_pck_bytes", pck_bytes)
			_log("mod_analyzer.audit_pck_bytes: level=%s badge=%s summary=%s" % [
				str(audit.get("level")), str(audit.get("badge")), str(audit.get("summary"))
			])
			if str(audit.get("level", "")) != "safe":
				_fail("audit_pck_bytes not safe: " + str(audit))

		# 2. PromptBuilder system & turn input contract check
		var pb: Node = root_w.get_node_or_null("PromptBuilder")
		if pb == null:
			_fail("PromptBuilder missing")
		else:
			var sys_p: String = str(pb.call("build_system_prompt", "测试"))
			_log("PromptBuilder.build_system_prompt len=%d has_affection_deltas=%s" % [sys_p.length(), str(sys_p.contains("affection_deltas"))])
			if sys_p.length() < 200 or not sys_p.contains("affection_deltas"):
				_fail("build_system_prompt degraded!")
			var turn_s: String = str(pb.call("build_turn_input", "测试"))
			var parsed: Variant = JSON.parse_string(turn_s)
			_log("PromptBuilder.build_turn_input valid_json=%s len=%d" % [str(parsed is Dictionary), turn_s.length()])
			if not (parsed is Dictionary):
				_fail("build_turn_input invalid JSON!")

		# 3. Hot-disable check via _fw_disabled_mods
		root_w.set_meta("_fw_disabled_mods", {"TouhouSandboxPerfFix": true})
		mpf.set("_mpf_poll_acc", 1.0)
		await get_tree().process_frame
		await get_tree().process_frame
		var st_dis: Dictionary = mpf.call("get_mod_drawer_status")
		_log("After hot-disable: status=%s font_active=%s" % [str(st_dis), str(mpf.get("_mpf_font_active"))])
		if bool(mpf.get("_mpf_font_active")):
			_fail("hot-disable did not restore font fallback!")
		root_w.set_meta("_fw_disabled_mods", {})
		mpf.set("_mpf_poll_acc", 1.0)
		await get_tree().process_frame
		await get_tree().process_frame
		if not bool(mpf.get("_mpf_font_active")):
			_fail("re-enable did not reactivate font fallback!")

		_finish()
		return

	# Windowed GPU functional + benchmark tests!
	# Simulate high-res tablet (2.5x natural oversampling) by checking oversampling cap AND testing!
	var forced_ov: String = OS.get_environment("MPF_FORCE_OV")
	if forced_ov != "":
		root_w.set("oversampling_override", float(forced_ov))
		await get_tree().process_frame

	_log("win=%s vp=%s ov_override=%s font_desc=%s l2_active=%s" % [
		str(DisplayServer.window_get_size()),
		str(root_w.get_visible_rect().size),
		str(root_w.get("oversampling_override")),
		str(mpf.get("_mpf_font_desc")),
		str(mpf.get("_mpf_l2_active")),
	])

	var rs: ScrollContainer = main_sc.get("_right_scroll") as ScrollContainer
	var orig_rp: VBoxContainer = main_sc.get("right_panel") as VBoxContainer

	_log("\n--- 1. Creation Screen -> Settings (Real Button Signals) ---")
	var api_b: Button = _find_btn_by_text(orig_rp, "API 接口")
	if api_b == null:
		_fail("Could not find API settings button on creation screen")
		_finish()
		return
	await _measure_emit("1st Click API Settings (build)", func() -> void: api_b.pressed.emit())
	if not bool(main_sc.get("_api_open")):
		_fail("_api_open not true after clicking api_btn")
	var back_b: Button = _find_btn_by_text(rs, "取消返回")
	if back_b == null:
		_fail("Could not find Cancel button in Settings")
		_finish()
		return
	await _measure_emit("1st Click Cancel (cache hide)", func() -> void: back_b.pressed.emit())
	if bool(main_sc.get("_api_open")) or not orig_rp.visible:
		_fail("Failed to restore creation panel on cancel")

	await _measure_emit("2nd Click API Settings (CACHE HIT)", func() -> void: api_b.pressed.emit())
	var hits_now: int = int(mpf.get("_mpf_l2_api_hits"))
	_log("    L2 cache hits = %d" % hits_now)
	if hits_now < 1:
		_fail("Expected L2 API cache hit >= 1!")
	back_b = _find_btn_by_text(rs, "取消返回")
	await _measure_emit("2nd Click Cancel (CACHE HIDE)", func() -> void: back_b.pressed.emit())

	# Test edit-then-cancel invalidation (no ghost edits!)
	api_b.pressed.emit()
	await get_tree().process_frame
	var url_ed: LineEdit = main_sc.get("_url_edit") as LineEdit
	if url_ed != null:
		url_ed.text = "https://dirty-temp.example"
		url_ed.text_changed.emit(url_ed.text)
	back_b = _find_btn_by_text(rs, "取消返回")
	back_b.pressed.emit()
	await get_tree().process_frame
	# Reopen: because user edited before cancel, cache MUST rebuild clean with empty URL!
	api_b.pressed.emit()
	await get_tree().process_frame
	var url_ed2: LineEdit = main_sc.get("_url_edit") as LineEdit
	if url_ed2 != null and url_ed2.text == "https://dirty-temp.example":
		_fail("Ghost canceled edit persisted in cached API panel!")
	else:
		_log("  PASS: Canceled edit cleanly invalidated cache (no ghost state)")

	# Test Android Back button closing cached API panel!
	# Note: in portrait_ui_mode, 1st GO_BACK closes _drawer_open, 2nd GO_BACK closes _api_open.
	main_sc.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	await get_tree().process_frame
	if bool(main_sc.get("_api_open")):
		main_sc.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
		await get_tree().process_frame
	await get_tree().process_frame
	if bool(main_sc.get("_api_open")) or not orig_rp.visible:
		_fail("Android GO_BACK did not cleanly close cached API panel!")
	else:
		_log("  PASS: Android GO_BACK cleanly restored original panel")

	# Test clicking Save inside cached API panel!
	var api_b_save_test: Button = _find_btn_by_text(orig_rp, "API 接口")
	api_b_save_test.pressed.emit()
	await get_tree().process_frame
	var save_cfg_btn: Button = _find_btn_by_text(rs, "保存并启用")
	if save_cfg_btn == null:
		_fail("Could not find Save Config button inside cached Settings")
	else:
		save_cfg_btn.pressed.emit()
		await get_tree().process_frame
		await get_tree().process_frame
		if bool(main_sc.get("_api_open")) or not orig_rp.visible:
			_fail("Save Config did not cleanly close cached Settings and show orig_rp")
		else:
			_log("  PASS: Save Config inside cached Settings cleanly restored orig_rp")

	# Switch to in-game state
	var gs: Node = root_w.get_node_or_null("GameState")
	gs.set("character_created", true)
	gs.set("player_name", "测试旅人")
	gs.set("current_node", "hakurei_shrine")
	main_sc.call("refresh_ui")
	for _i: int in range(6):
		await get_tree().process_frame

	_log("\n--- 2. In-Game Menus (Real Button Signals) ---")
	var ig_api_b: Button = _find_btn_by_text(orig_rp, "API 接口")
	await _measure_emit("IG: 1st Settings click", func() -> void: ig_api_b.pressed.emit())
	back_b = _find_btn_by_text(rs, "取消返回")
	await _measure_emit("IG: 1st Cancel click", func() -> void: back_b.pressed.emit())
	await _measure_emit("IG: 2nd Settings click (CACHE HIT)", func() -> void: ig_api_b.pressed.emit())
	back_b = _find_btn_by_text(rs, "取消返回")
	await _measure_emit("IG: 2nd Cancel click", func() -> void: back_b.pressed.emit())

	var save_b: Button = _find_btn_by_text(orig_rp, "存档菜单")
	if save_b == null:
		_fail("Could not find Save button in-game")
	else:
		await _measure_emit("IG: Save modal open (deferred GPU)", func() -> void: save_b.pressed.emit())
		var sml: Node = main_sc.get("_save_modal_layer") as Node
		if sml == null or not is_instance_valid(sml):
			_fail("Save modal did not open")
		else:
			var cls_b: Button = _find_btn_by_text(sml, "关闭")
			if cls_b != null:
				await _measure_emit("IG: Save modal close (fast)", func() -> void: cls_b.pressed.emit())
			# Also test actually saving into slot 1 + verifying thumbnail written!
			save_b.pressed.emit()
			await get_tree().process_frame
			await get_tree().process_frame
			sml = main_sc.get("_save_modal_layer") as Node
			var slot_btn: Button = _find_btn_by_text(sml, "存入此槽")
			if slot_btn != null:
				slot_btn.pressed.emit()
				for _k: int in range(5):
					await get_tree().process_frame
				var tpath: String = str(gs.call("get_slot_thumb_path", 1))
				var spath: String = str(gs.call("get_slot_path", 1))
				if FileAccess.file_exists(spath) and FileAccess.file_exists(tpath):
					_log("  PASS: Deferred save slot 1 JSON & clean thumbnail both written!")
				else:
					_fail("Slot 1 save or thumb missing: save=%s thumb=%s" % [str(FileAccess.file_exists(spath)), str(FileAccess.file_exists(tpath))])

	var load_b: Button = _find_btn_by_text(orig_rp, "读档菜单")
	if load_b != null:
		await _measure_emit("IG: Load modal open", func() -> void: load_b.pressed.emit())
		var sml2: Node = main_sc.get("_save_modal_layer") as Node
		var cls_b2: Button = _find_btn_by_text(sml2, "关闭")
		if cls_b2 != null:
			await _measure_emit("IG: Load modal close (fast)", func() -> void: cls_b2.pressed.emit())

	await _measure_emit("IG: Voice cast (Tab 1)", func() -> void: main_sc.call("_open_voice_modal", 1))
	await _measure_emit("IG: Voice close", func() -> void: main_sc.call("_close_voice_modal", false))

	_log("Final Drawer status: " + str(mpf.call("get_mod_drawer_status")))
	_finish()

func _finish() -> void:
	if _errors.is_empty():
		_log("ALL CHECKS PASSED")
	else:
		_log("ERRORS: " + str(_errors.size()))
	var out_p: String = OS.get_environment("MPF_CHECK_OUT")
	if out_p != "":
		var f: FileAccess = FileAccess.open(out_p, FileAccess.WRITE)
		if f != null:
			f.store_string("\n".join(_out) + "\n")
			f.close()
	get_tree().quit(0 if _errors.is_empty() else 1)
'''


def static_hygiene_check(src_dir: Path) -> bool:
    ok = True
    remap_cnt = 0
    mod_api_cnt = 0
    for root, _, fns in os.walk(src_dir):
        for fn in fns:
            p = Path(root) / fn
            if fn.endswith(".remap"):
                remap_cnt += 1
            if fn.endswith(".gd"):
                txt = p.read_text(encoding="utf-8")
                if "mod_api" in txt:
                    mod_api_cnt += 1
                for idx, line in enumerate(txt.splitlines(), 1):
                    if line.startswith(" "):
                        print(f"FAIL: Space indentation in {p}:{idx}")
                        ok = False
    print(f"Static hygiene: .remap={remap_cnt}, mod_api={mod_api_cnt}, tab_indent_ok={ok}")
    return ok and remap_cnt == 0 and mod_api_cnt == 0


def run_godot_check(
    exe: Path,
    pck_path: Path,
    tag: str,
    launch_mode: str,
    check_mode: str,
    extra_args: list[str],
    force_ov: str = "",
) -> bool:
    appdata = TMP_ROOT / f"appdata_{tag}"
    if appdata.exists():
        shutil.rmtree(appdata, ignore_errors=True)
    mods_dir = appdata / "Godot" / "app_userdata" / "幻想乡沙盒" / "mods"
    mods_dir.mkdir(parents=True, exist_ok=True)

    # Copy actual built mod pck + temporary harness pck
    shutil.copy2(pck_path, mods_dir / pck_path.name)
    harness_pck = mods_dir / "z_verify_harness.pck"
    build_pck_v2(harness_pck, [("mods/autoloads/ZVerifyHarness.gd", VERIFY_HARNESS_GD.encode("utf-8"))])

    cfg = {
        "version": 1,
        "launch_mode": launch_mode,
        "skip_launcher": True,
        "enable_mods": True,
        "enable_mod_manager_ui": False,
        "always_show_mod_manager": False,
        "mod_order": [pck_path.name, harness_pck.name],
        "mod_enabled": {pck_path.name: True, harness_pck.name: True},
        "force_open_once": False,
    }
    (mods_dir / "_launcher_config.json").write_text(json.dumps(cfg, indent=2), encoding="utf-8")

    out_txt = TMP_ROOT / f"out_{tag}.txt"
    if out_txt.exists():
        out_txt.unlink()

    env = os.environ.copy()
    env["APPDATA"] = str(appdata)
    env["MPF_CHECK_MODE"] = check_mode
    env["MPF_CHECK_OUT"] = str(out_txt)
    env["MPF_PCK_PATH"] = str(pck_path.resolve())
    if force_ov:
        env["MPF_FORCE_OV"] = force_ov
    if tag == "portrait_phone_sim":
        (appdata / "Godot" / "app_userdata" / "幻想乡沙盒" / "api_config.json").write_text(
            json.dumps({"portrait_ui_mode": True, "ui_font_size": 20, "ui_scale_factor": 1.0}),
            encoding="utf-8",
        )

    print(f"\n>>> [{tag}] running {exe.name} {extra_args}")
    try:
        r = subprocess.run([str(exe)] + extra_args, env=env, capture_output=True, text=True, timeout=30)
    except subprocess.TimeoutExpired as exc:
        print(f"TIMEOUT in [{tag}]!")
        if exc.stdout:
            print("STDOUT tail:", exc.stdout[-1200:] if isinstance(exc.stdout, str) else exc.stdout.decode("utf-8", "replace")[-1200:])
        if exc.stderr:
            print("STDERR:", exc.stderr[:2000] if isinstance(exc.stderr, str) else exc.stderr.decode("utf-8", "replace")[:2000])
        return False
    stderr_err = [l for l in r.stderr.splitlines() if "Parse Error" in l or "SCRIPT ERROR" in l or l.startswith("ERROR:")]
    if stderr_err:
        print("STDERR ERRORS:")
        for l in stderr_err[:20]:
            print(" ", l)
    if out_txt.exists():
        content = out_txt.read_text(encoding="utf-8")
        print(content)
        return r.returncode == 0 and not stderr_err and "ALL CHECKS PASSED" in content
    else:
        print("NO OUTPUT FILE! rc=", r.returncode)
        print("STDOUT tail:", r.stdout[-1200:])
        print("STDERR tail:", r.stderr[-1200:])
        return False


def _find_default_exe() -> str:
    parent = REPO_ROOT.parent
    matches = sorted(parent.glob("Touhou_*Sandbox*.exe"))
    if matches:
        return str(matches[-1])
    return str(parent / "Touhou_Sandbox.exe")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--exe",
        default=_find_default_exe(),
        help="Path to Touhou Sandbox Windows executable",
    )
    args = parser.parse_args()
    exe = Path(args.exe).resolve()
    if not exe.exists():
        print(f"ERROR: Game executable not found: {exe}", file=sys.stderr)
        return 1

    if not static_hygiene_check(REPO_ROOT / "src"):
        return 1

    # Build fresh pck into dist/
    meta = json.loads((REPO_ROOT / "src" / "mod_meta.json").read_text(encoding="utf-8"))
    pck_path = REPO_ROOT / "dist" / f"TouhouSandboxPerfFix_v{meta['version']}.pck"
    build_pck_v2(pck_path, collect_source_files(REPO_ROOT / "src"))
    print(f"Built test PCK: {pck_path} ({pck_path.stat().st_size} bytes)")

    all_ok = True
    try:
        all_ok &= run_godot_check(exe, pck_path, "headless", "vanilla", "headless", ["--headless"])
        all_ok &= run_godot_check(
            exe, pck_path, "vanilla_2560_ov15", "vanilla", "windowed",
            ["--windowed", "--resolution", "2560x1440"], force_ov="1.5"
        )
        all_ok &= run_godot_check(
            exe, pck_path, "beautify_2560_ov15", "beautify", "windowed",
            ["--windowed", "--resolution", "2560x1440"], force_ov="1.5"
        )
        all_ok &= run_godot_check(
            exe, pck_path, "portrait_phone_sim", "vanilla", "windowed",
            ["--windowed", "--resolution", "720x1280"]
        )
    finally:
        shutil.rmtree(TMP_ROOT, ignore_errors=True)

    print("\n========================================")
    print("SELF-CHECK SUITE:", "PASSED" if all_ok else "FAILED")
    return 0 if all_ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
